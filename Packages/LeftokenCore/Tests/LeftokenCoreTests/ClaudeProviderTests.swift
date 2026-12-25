import Foundation
import os
import Testing
@testable import LeftokenCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct ClaudeCredentialsTests {
    @Test func parsesClaudeCodePayload() throws {
        let json = """
        {"claudeAiOauth":{"accessToken":" tok ","refreshToken":"r","expiresAt":1800000000000,
          "scopes":["user:inference","user:profile"],"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"}}
        """
        let credentials = try ClaudeCredentials.parse(Data(json.utf8))
        #expect(credentials.accessToken == "tok")
        #expect(credentials.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(credentials.planName == "Max 20x")
    }

    @Test func missingOAuthMeansNotSignedIn() {
        #expect(throws: ProviderError.notAuthenticated(hint: ClaudeProvider.signInHint)) {
            try ClaudeCredentials.parse(Data(#"{"mcpOAuth":{}}"#.utf8))
        }
    }

    @Test(arguments: [
        ("pro", "default_claude_pro", "Pro"),
        ("max", "default_claude_max_5x", "Max 5x"),
        ("team", nil, "Team"),
    ] as [(String, String?, String)])
    func planNames(type: String, tier: String?, expected: String) {
        let credentials = ClaudeCredentials(accessToken: "t", expiresAt: nil, subscriptionType: type, rateLimitTier: tier)
        #expect(credentials.planName == expected)
    }

    @Test func fileTakesPrecedenceAndHonorsConfigDir() {
        let reader = ClaudeCredentialsReader(environment: ["CLAUDE_CONFIG_DIR": "/tmp/cc"], homeDirectory: URL(fileURLWithPath: "/Users/x"))
        #expect(reader.credentialsFileURL.path == "/tmp/cc/.credentials.json")
        let defaultReader = ClaudeCredentialsReader(environment: [:], homeDirectory: URL(fileURLWithPath: "/Users/x"))
        #expect(defaultReader.credentialsFileURL.path == "/Users/x/.claude/.credentials.json")
    }
}

@Suite struct ClaudeUsageResponseTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func parsesBothWindows() throws {
        let snapshot = try ClaudeUsageResponse.decode(fixture("claude-usage")).snapshot(planName: "Pro", fetchedAt: now)
        #expect(snapshot.planName == "Pro")
        let five = try #require(snapshot.window(.fiveHour))
        // Precise utilization wins over the rounded one.
        #expect(abs(five.remainingPercent - 63.4) < 0.0001)
        #expect(five.resetsAt?.timeIntervalSince1970 == 1_796_856_000.099288) // microseconds kept
        let week = try #require(snapshot.weeklyWindow)
        #expect(week.remainingPercent == 38.5)
        #expect(week.resetsAt.map { Int($0.timeIntervalSince1970) } == 1_797_256_800)
    }

    @Test func nullFiveHourGivesWeeklyOnly() throws {
        let snapshot = try ClaudeUsageResponse.decode(fixture("claude-usage-no-five-hour")).snapshot(planName: nil, fetchedAt: now)
        #expect(snapshot.windows.map(\.kind) == [.weekly])
        #expect(snapshot.weeklyWindow?.remainingPercent == 92)
    }

    @Test func dateFormats() {
        #expect(ClaudeUsageResponse.parseDate("2026-12-09T23:00:00.412000+00:00") != nil)
        #expect(ClaudeUsageResponse.parseDate("2026-12-09T23:00:00+02:00") == ClaudeUsageResponse.parseDate("2026-12-09T21:00:00Z"))
        #expect(ClaudeUsageResponse.parseDate("tomorrow") == nil)
    }

    @Test func emptyResponseIsAnError() {
        #expect(throws: ProviderError.self) {
            try ClaudeUsageResponse.decode(Data("{}".utf8)).snapshot(planName: nil, fetchedAt: now)
        }
    }
}

/// Returns canned responses and records requests.
private final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(Int, [String: String], Data)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, [String: String], Data)]) { self.responses = responses }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let next = lock.withLock {
            requests.append(request)
            return responses.isEmpty ? nil : responses.removeFirst()
        }
        guard let (status, headers, body) = next else { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (body, response)
    }

    var requestCount: Int { lock.withLock { requests.count } }
}

private final class CredentialsSource: @unchecked Sendable {
    private let lock = NSLock()
    private var _result: Result<ClaudeCredentials, ProviderError>
    private(set) var reads = 0
    /// `allowUI` of each read.
    private(set) var prompts: [Bool] = []
    init(_ result: Result<ClaudeCredentials, ProviderError>) { _result = result }
    var result: Result<ClaudeCredentials, ProviderError> {
        get { lock.withLock { _result } }
        set { lock.withLock { _result = newValue } }
    }
    func read(allowUI: Bool) throws -> ClaudeCredentials {
        try lock.withLock { reads += 1; prompts.append(allowUI); return try _result.get() }
    }
}

@Suite struct ClaudeProviderTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var validCredentials: ClaudeCredentials {
        ClaudeCredentials(accessToken: "secret", expiresAt: now + 3600, subscriptionType: "pro", rateLimitTier: nil)
    }

    private func provider(_ source: CredentialsSource, _ transport: FakeTransport) -> ClaudeProvider {
        let now = now
        return ClaudeProvider(readCredentials: { try source.read(allowUI: $0) }, transport: transport, now: { now })
    }

    @Test func sendsTokenAndBetaHeader() async throws {
        let transport = FakeTransport([(200, [:], try fixture("claude-usage"))])
        let snapshot = try await provider(CredentialsSource(.success(validCredentials)), transport).fetch(.automatic)
        #expect(snapshot.windows.count == 2)
        let request = try #require(transport.requests.first)
        #expect(request.url == ClaudeProvider.usageURL)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Leftoken/") == true)
    }

    @Test func expiredTokenIsNotSent() async {
        var expired = validCredentials
        expired.expiresAt = now - 1
        let transport = FakeTransport([])
        await #expect(throws: ProviderError.tokenExpired(hint: ClaudeProvider.expiredHint)) {
            try await provider(CredentialsSource(.success(expired)), transport).fetch(.automatic)
        }
        #expect(transport.requestCount == 0)
    }

    @Test func unauthorizedMeansExpired() async {
        let transport = FakeTransport([(401, [:], Data())])
        await #expect(throws: ProviderError.tokenExpired(hint: ClaudeProvider.expiredHint)) {
            try await provider(CredentialsSource(.success(validCredentials)), transport).fetch(.automatic)
        }
    }

    @Test func rateLimitBacksOffAutomaticPollsButNotManualRefresh() async throws {
        let transport = FakeTransport([
            (429, ["Retry-After": "120"], Data()),
            (200, [:], try fixture("claude-usage")),
        ])
        let claude = provider(CredentialsSource(.success(validCredentials)), transport)

        await #expect(throws: ProviderError.rateLimited(until: now + 120)) { try await claude.fetch(.automatic) }
        // Still blocked: no request is made.
        await #expect(throws: ProviderError.rateLimited(until: now + 120)) { try await claude.fetch(.automatic) }
        #expect(transport.requestCount == 1)
        // The user can force it.
        _ = try await claude.fetch(.user)
        #expect(transport.requestCount == 2)
    }

    @Test func deniedKeychainIsNotPromptedAgainAutomatically() async throws {
        let source = CredentialsSource(.failure(.keychainDenied))
        let transport = FakeTransport([(200, [:], try fixture("claude-usage"))])
        let claude = provider(source, transport)

        await #expect(throws: ProviderError.keychainDenied) { try await claude.fetch(.automatic) }
        await #expect(throws: ProviderError.keychainDenied) { try await claude.fetch(.automatic) }
        #expect(source.reads == 1)

        source.result = .success(validCredentials)
        _ = try await claude.fetch(.user)
        #expect(source.reads == 2)
        _ = try? await claude.fetch(.automatic) // allowed again (the transport is empty, so it throws)
        #expect(source.reads == 2) // the token is cached
        #expect(transport.requestCount == 2)
    }

    @Test func tokenIsCachedAndLaterReadsAreSilent() async throws {
        let source = CredentialsSource(.success(validCredentials))
        let transport = FakeTransport([
            (200, [:], try fixture("claude-usage")),
            (200, [:], try fixture("claude-usage")),
            (401, [:], Data()),
            (200, [:], try fixture("claude-usage")),
        ])
        let claude = provider(source, transport)
        _ = try await claude.fetch(.automatic)
        _ = try await claude.fetch(.automatic)
        #expect(source.reads == 1)

        // Claude Code renewed the token: the server rejects the cached one, a silent read gets the new one.
        var renewed = validCredentials
        renewed.accessToken = "renewed"
        source.result = .success(renewed)
        _ = try await claude.fetch(.automatic)
        #expect(source.prompts == [true, false])
        #expect(transport.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
    }

    @Test func expiredCacheIsReadAgain() async throws {
        let transport = FakeTransport([(200, [:], try fixture("claude-usage")), (200, [:], try fixture("claude-usage"))])
        let source = CredentialsSource(.success(validCredentials))
        let clock = OSAllocatedUnfairLock(initialState: now)
        let claude = ClaudeProvider(readCredentials: { try source.read(allowUI: $0) }, transport: transport,
                                    now: { clock.withLock { $0 } })
        _ = try await claude.fetch(.automatic)

        var renewed = validCredentials
        renewed.expiresAt = now + 4 * 3600
        source.result = .success(renewed)
        clock.withLock { $0 = now + 7200 } // the cached token has expired
        _ = try await claude.fetch(.automatic)
        #expect(source.prompts == [true, false])
    }

    @Test func expiredTokenIsReadAgainOnlyAfterClaudeCodeRenewsIt() async throws {
        var expired = validCredentials
        expired.expiresAt = now - 1
        let source = CredentialsSource(.success(expired))
        let stamp = OSAllocatedUnfairLock(initialState: now - 9 * 3600)
        let transport = FakeTransport([(200, [:], try fixture("claude-usage"))])
        let now = now
        let claude = ClaudeProvider(readCredentials: { try source.read(allowUI: $0) },
                                    credentialsModified: { .keychain(stamp.withLock { $0 }) }, transport: transport, now: { now })

        // Overnight: the token has expired and Claude Code has not been used.
        for _ in 0..<3 {
            await #expect(throws: ProviderError.tokenExpired(hint: ClaudeProvider.expiredHint)) {
                try await claude.fetch(.automatic)
            }
        }
        #expect(source.reads == 1)

        // Claude Code renews it: the next poll picks it up by itself.
        source.result = .success(validCredentials)
        stamp.withLock { $0 = now }
        _ = try await claude.fetch(.automatic)
        #expect(source.reads == 2)
        #expect(source.prompts == [true, false])
        #expect(transport.requestCount == 1)
    }

    @Test func deniedReadWakesUpWhenClaudeCodeRewritesItsCredentials() async throws {
        let source = CredentialsSource(.failure(.keychainDenied))
        let stamp = OSAllocatedUnfairLock(initialState: now - 3600)
        let transport = FakeTransport([(200, [:], try fixture("claude-usage"))])
        let now = now
        let claude = ClaudeProvider(readCredentials: { try source.read(allowUI: $0) },
                                    credentialsModified: { .keychain(stamp.withLock { $0 }) }, transport: transport, now: { now })

        await #expect(throws: ProviderError.keychainDenied) { try await claude.fetch(.automatic) }
        await #expect(throws: ProviderError.keychainDenied) { try await claude.fetch(.automatic) }
        #expect(source.reads == 1)

        source.result = .success(validCredentials)
        stamp.withLock { $0 = now }
        _ = try await claude.fetch(.automatic)
        #expect(source.prompts == [true, false])
    }

    @Test func securityToolOutput() {
        #expect(ClaudeCredentialsReader.decodePassword(Data("{\"a\":1}\n".utf8)) == Data("{\"a\":1}".utf8))
        // Non-printable data comes back as hex.
        #expect(ClaudeCredentialsReader.decodePassword(Data("7b7d\n".utf8)) == Data("{}".utf8))
        #expect(SecurityTool.exitStatus(errSecItemNotFound) == 44)
        #expect(SecurityTool.exitStatus(errSecUserCanceled) == 128)
    }

    @Test func retryAfterAsHTTPDate() {
        let response = HTTPURLResponse(url: ClaudeProvider.usageURL, statusCode: 429, httpVersion: nil,
                                       headerFields: ["Retry-After": "Wed, 15 Jan 2027 08:00:00 GMT"])!
        #expect(FetchBackoff.retryAfter(response, now: now) != nil)
    }
}

extension ClaudeProviderTests {
    @Test(arguments: [0, 1, 2, 3])
    func changedSignInReplacesValidCache(scenario: Int) async throws {
        typealias Stamp = ClaudeCredentialsReader.Stamp
        let now = now
        let stamp = OSAllocatedUnfairLock<Stamp?>(initialState: scenario == 3 ? nil : .file(now))
        let source = CredentialsSource(.success(validCredentials))
        let data = try fixture("claude-usage")
        let transport = FakeTransport([(200, [:], data), (200, [:], data)])
        let claude = ClaudeProvider(readCredentials: { try source.read(allowUI: $0) },
                                    credentialsModified: { stamp.withLock { $0 } }, transport: transport, now: { now })
        _ = try await claude.fetch(.automatic)
        var next = validCredentials
        next.accessToken = "new"
        source.result = .success(next)
        stamp.withLock { $0 = [Stamp.file(now + 1), .keychain(now), nil, nil][scenario] }
        _ = try await claude.fetch(scenario == 3 ? .user : .automatic)
        #expect(transport.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer new")
        #expect(source.prompts == [true, scenario == 3])
    }

    @Test @MainActor func renewalPreservesHistoryOnlyForMatchingAccount() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reader = ClaudeCredentialsReader(environment: ["CLAUDE_CONFIG_DIR": folder.path], homeDirectory: folder)
        func writeLogin(_ account: String, token: String) throws {
            let config = #"{"oauthAccount":{"accountUuid":"\#(account)","organizationUuid":"org"}}"#
            let login = #"{"claudeAiOauth":{"accessToken":"\#(token)","subscriptionType":"pro"}}"#
            try Data(config.utf8).write(to: folder.appendingPathComponent(".claude.json"))
            try Data(login.utf8).write(to: reader.credentialsFileURL)
        }
        let t = now
        let clock = OSAllocatedUnfairLock(initialState: t)
        let reset = (t + 86400).ISO8601Format()
        func response(_ used: Int) -> Data {
            Data(#"{"seven_day":{"utilization":\#(used),"resets_at":"\#(reset)"}}"#.utf8)
        }
        let transport = FakeTransport([(200, [:], response(10)), (503, [:], Data()),
                                       (200, [:], response(13)), (200, [:], response(20))])
        let provider = ClaudeProvider(readCredentials: { try reader.read(allowUI: $0) },
                                      credentialsModified: { .file(clock.withLock { $0 }) },
                                      transport: transport, now: { clock.withLock { $0 } })
        let store = UsageStore(providers: [provider])
        try writeLogin("A", token: "first")
        await store.refreshAll()
        try writeLogin("A", token: "renewed")
        clock.withLock { $0 = t + 10800 }
        await store.refreshAll()
        #expect(store.state(for: .claude).snapshot == nil)
        await store.refreshAll()
        #expect(store.state(for: .claude).forecastRates[.weekly]?.value == 24)
        try writeLogin("B", token: "other")
        clock.withLock { $0 = t + 21600 }
        await store.refreshAll()
        #expect(store.state(for: .claude).snapshot?.weeklyWindow?.remainingPercent == 80)
        #expect(store.state(for: .claude).rates.isEmpty)
        #expect(store.state(for: .claude).forecastRates.isEmpty)
    }

    @Test @MainActor func lostCredentialsClearOldLimits() async throws {
        let now = now
        let stamp = OSAllocatedUnfairLock<ClaudeCredentialsReader.Stamp?>(initialState: .file(now))
        let source = CredentialsSource(.success(validCredentials))
        let transport = FakeTransport([(200, [:], try fixture("claude-usage"))])
        let claude = ClaudeProvider(readCredentials: { try source.read(allowUI: $0) },
                                    credentialsModified: { stamp.withLock { $0 } }, transport: transport, now: { now })
        let store = UsageStore(providers: [claude])
        await store.refreshAll()
        #expect(store.state(for: .claude).snapshot != nil)
        stamp.withLock { $0 = nil }
        source.result = .failure(.notAuthenticated(hint: "Sign in"))
        await store.refreshAll()
        #expect(store.state(for: .claude).snapshot == nil)
        #expect(store.state(for: .claude).isStale)
        #expect(transport.requestCount == 1)
    }
}
