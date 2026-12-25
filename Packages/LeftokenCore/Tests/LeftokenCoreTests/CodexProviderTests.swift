import Foundation
import os
import Testing
@testable import LeftokenCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// Unsigned JWT with the given payload (signature is irrelevant to us).
private func jwt(_ payload: [String: Any]) -> String {
    func b64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    let header = b64(Data(#"{"alg":"none"}"#.utf8))
    let body = b64(try! JSONSerialization.data(withJSONObject: payload))
    return "\(header).\(body).sig"
}

@Suite struct CodexCredentialsTests {
    @Test func parsesChatGPTSignIn() throws {
        let access = jwt(["exp": 1_800_000_000])
        let json = """
        {"auth_mode":"chatgpt","OPENAI_API_KEY":null,
         "tokens":{"id_token":"x","access_token":"\(access)","refresh_token":"r","account_id":"acc-1"},
         "last_refresh":"2026-12-08T04:07:27.523895Z"}
        """
        let credentials = try CodexCredentials.parse(Data(json.utf8))
        #expect(credentials.accessToken == access)
        #expect(credentials.accountID == "acc-1")
        #expect(credentials.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func accountIDFallsBackToJWTClaim() throws {
        let id = jwt(["https://api.openai.com/auth": ["chatgpt_account_id": "acc-from-jwt"]])
        let json = #"{"tokens":{"id_token":"\#(id)","access_token":"opaque","refresh_token":"r"}}"#
        let credentials = try CodexCredentials.parse(Data(json.utf8))
        #expect(credentials.accountID == "acc-from-jwt")
        #expect(credentials.expiresAt == nil) // opaque token: let the server decide
    }

    @Test func apiKeyModeHasNoPlanLimits() {
        #expect(throws: ProviderError.notAuthenticated(hint: CodexProvider.apiKeyModeHint)) {
            try CodexCredentials.parse(Data(#"{"auth_mode":"apikey","OPENAI_API_KEY":"sk-x","tokens":null}"#.utf8))
        }
    }

    @Test func homeDirectoryHonorsCodexHome() {
        let custom = CodexHome(environment: ["CODEX_HOME": "/tmp/cx"], homeDirectory: URL(fileURLWithPath: "/Users/x"))
        #expect(custom.directory.path == "/tmp/cx")
        let standard = CodexHome(environment: [:], homeDirectory: URL(fileURLWithPath: "/Users/x"))
        #expect(standard.directory.path == "/Users/x/.codex")
    }

    @Test func usageURLFollowsConfig() throws {
        #expect(try CodexHome.usageURL(baseURL: nil).absoluteString == "https://chatgpt.com/backend-api/wham/usage")
        #expect(try CodexHome.usageURL(baseURL: "https://chatgpt.com/").absoluteString == "https://chatgpt.com/backend-api/wham/usage")

        let config = """
        model = "gpt-6"
        chatgpt_base_url = "https://chat.openai.com" # comment
        [profiles.work]
        chatgpt_base_url = "https://ignored.example"
        """
        #expect(CodexHome.chatGPTBaseURL(fromConfig: config) == "https://chat.openai.com")
        #expect(CodexHome.chatGPTBaseURL(fromConfig: "[x]\nchatgpt_base_url = \"https://ignored\"") == nil)
    }
}

@Suite struct CodexUsageResponseTests {
    let now = Date(timeIntervalSince1970: 1_796_845_413)

    @Test func parsesBothWindows() throws {
        let snapshot = try CodexUsageResponse.decode(fixture("codex-usage")).snapshot(fetchedAt: now)
        #expect(snapshot.planName == "Plus")
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .weekly])
        #expect(snapshot.window(.fiveHour)?.remainingPercent == 98)
        #expect(snapshot.window(.fiveHour)?.resetsAt == Date(timeIntervalSince1970: 1_796_859_415))
        #expect(snapshot.weeklyWindow?.remainingPercent == 51)
    }

    @Test func windowsAreIdentifiedByLengthNotPosition() throws {
        let snapshot = try CodexUsageResponse.decode(fixture("codex-usage-swapped")).snapshot(fetchedAt: now)
        #expect(snapshot.windows.map(\.kind) == [.weekly])
        #expect(snapshot.weeklyWindow?.remainingPercent == 10)
        // Only reset_after_seconds present → relative to fetch time.
        #expect(snapshot.weeklyWindow?.resetsAt == now + 3600)
        #expect(snapshot.planName == "Free Workspace")
    }

    @Test(arguments: [("plus", "Plus"), ("pro", "Pro"), ("prolite", "Pro Lite"), ("k12", "K12")])
    func planNames(raw: String, expected: String) {
        #expect(CodexUsageResponse.planDisplayName(raw) == expected)
    }

    @Test func missingRateLimitIsAnError() {
        #expect(throws: ProviderError.self) {
            try CodexUsageResponse.decode(Data(#"{"plan_type":"plus","rate_limit":null}"#.utf8)).snapshot(fetchedAt: now)
        }
    }
}

private final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(Int, Data)]
    private(set) var requests: [URLRequest] = []
    init(_ responses: [(Int, Data)]) { self.responses = responses }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let next = lock.withLock { requests.append(request); return responses.isEmpty ? nil : responses.removeFirst() }
        guard let (status, body) = next else { throw URLError(.notConnectedToInternet) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    var requestCount: Int { lock.withLock { requests.count } }
}

@Suite struct CodexProviderTests {
    let now = Date(timeIntervalSince1970: 1_796_845_413)
    let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    private func provider(_ credentials: CodexCredentials, _ transport: FakeTransport) -> CodexProvider {
        let now = now, url = url
        return CodexProvider(readCredentials: { credentials }, usageURL: { url }, transport: transport, now: { now })
    }

    @MainActor @Test(arguments: [true, false])
    func restoredHistoryRequiresSameAccount(same: Bool) async throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let start = now
        func launch(_ id: String, used: Int, at time: Date) throws -> UsageStore {
            let json = String(decoding: try fixture("codex-usage"), as: UTF8.self)
                .replacingOccurrences(of: "used_percent\": 49", with: "used_percent\": \(used)")
            let credentials = CodexCredentials(accessToken: "private-token", accountID: id, expiresAt: nil)
            let transport = FakeTransport([(200, Data(json.utf8))])
            let url = self.url
            let codex = CodexProvider(readCredentials: { credentials }, usageURL: { url }, transport: transport, now: { time })
            return UsageStore(providers: [codex], historyDefaults: prefs, historyNow: time)
        }
        let first = try launch("private-account-A", used: 10, at: start)
        await first.refreshAll()
        let bytes = try #require(prefs.data(forKey: "usageHistory.v1.codex"))
        #expect(bytes.range(of: Data("private-account-A".utf8)) == nil)
        #expect(bytes.range(of: Data("private-token".utf8)) == nil)
        let second = try launch(same ? "private-account-A" : "private-account-B", used: 50, at: start + 10800)
        await second.refreshAll()
        let state = second.state(for: .codex)
        #expect(state.snapshot?.weeklyWindow?.remainingPercent == 50)
        #expect(state.forecastRates[.weekly]?.value == (same ? 320 : nil))
    }

    @Test func sharedWorkspaceDistinguishesMembersButIgnoresTokenRenewals() async throws {
        func identity(_ subject: String, issued: Int) async throws -> HistoryAccount? {
            let token = jwt(["sub": subject, "iat": issued])
            let login = CodexCredentials(accessToken: token, accountID: "workspace", expiresAt: nil)
            let transport = FakeTransport([(200, try fixture("codex-usage"))])
            return try await provider(login, transport).fetch(.automatic).historyAccount
        }
        let first = try await identity("first", issued: 1)
        let renewed = try await identity("first", issued: 2)
        let other = try await identity("second", issued: 2)
        #expect(first != nil && first == renewed)
        #expect(first != other)
    }

    @MainActor @Test func accountSwitchClearsHistoryEvenWhenFetchFails() async throws {
        let account = OSAllocatedUnfairLock(initialState: "one")
        let transport = FakeTransport([(200, try fixture("codex-usage")), (403, Data())])
        let now = now, url = url
        let provider = CodexProvider(readCredentials: {
            CodexCredentials(accessToken: "dummy", accountID: account.withLock { $0 }, expiresAt: nil)
        }, usageURL: { url }, transport: transport, now: { now })
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UsageStore(providers: [provider], historyDefaults: defaults)
        await store.refreshAll()
        #expect(defaults.data(forKey: "usageHistory.v1.codex") != nil)
        account.withLock { $0 = "two" }
        await store.refreshAll()
        #expect(store.state(for: .codex).snapshot == nil)
        #expect(defaults.data(forKey: "usageHistory.v1.codex") == nil)
    }

    @Test func sendsTokenAndAccountHeader() async throws {
        let transport = FakeTransport([(200, try fixture("codex-usage"))])
        let credentials = CodexCredentials(accessToken: "secret", accountID: "acc-1", expiresAt: now + 3600)
        _ = try await provider(credentials, transport).fetch(.automatic)
        let request = try #require(transport.requests.first)
        #expect(request.url == url)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "acc-1")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Leftoken/") == true)
    }

    @Test func expiredTokenIsNotSent() async {
        let transport = FakeTransport([])
        let credentials = CodexCredentials(accessToken: "old", accountID: nil, expiresAt: now - 1)
        await #expect(throws: ProviderError.tokenExpired(hint: CodexProvider.expiredHint)) {
            try await provider(credentials, transport).fetch(.automatic)
        }
        #expect(transport.requestCount == 0)
    }

    @Test(arguments: [401, 403])
    func rejectedTokenMeansExpired(status: Int) async {
        let transport = FakeTransport([(status, Data())])
        let credentials = CodexCredentials(accessToken: "t", accountID: nil, expiresAt: nil)
        await #expect(throws: ProviderError.tokenExpired(hint: CodexProvider.expiredHint)) {
            try await provider(credentials, transport).fetch(.automatic)
        }
    }

    @Test func rateLimitBacksOff() async throws {
        let transport = FakeTransport([(429, Data()), (200, try fixture("codex-usage"))])
        let codex = provider(CodexCredentials(accessToken: "t", accountID: nil, expiresAt: nil), transport)
        let until = now + FetchBackoff.defaultRateLimitCooldown
        await #expect(throws: ProviderError.rateLimited(until: until)) { try await codex.fetch(.automatic) }
        await #expect(throws: ProviderError.rateLimited(until: until)) { try await codex.fetch(.automatic) }
        #expect(transport.requestCount == 1)
        _ = try await codex.fetch(.user)
        #expect(transport.requestCount == 2)
    }
}

extension CodexProviderTests {
    @Test(arguments: ["https://proxy.example/v1", "http://chatgpt.com", "https://chatgpt.com.example",
                      "https://chatgpt.com:8443", "https://chatgpt.com/other", "", "https://chatgpt.com?x=1"])
    func unsupportedServerStopsBeforeCredentials(base: String) async {
        let transport = FakeTransport([])
        let codex = CodexProvider(readCredentials: { throw ProviderError.notImplemented },
                                  usageURL: { try CodexHome.usageURL(baseURL: base) },
                                  transport: transport, now: { .now })
        await #expect(throws: ProviderError.unsupportedCodexServer) { try await codex.fetch(.user) }
        #expect(transport.requestCount == 0)
    }

    @Test func acceptedChatGPTHosts() throws {
        for host in ["chatgpt.com", "chat.openai.com"] {
            for suffix in ["", "/", "/backend-api", "/backend-api/"] {
                let endpoint = try CodexHome.usageURL(baseURL: "https://\(host)\(suffix)")
                #expect(endpoint.absoluteString == "https://\(host)/backend-api/wham/usage")
            }
        }
    }

    @Test func redirectIsRejected() async throws {
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let session = URLSessionTransport.makeEphemeralSession()
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let redirect = URLRequest(url: URL(string: "https://example.org")!)
        let result: URLRequest? = await withCheckedContinuation { continuation in
            RejectRedirects().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                         newRequest: redirect) { continuation.resume(returning: $0) }
        }
        #expect(result == nil)
    }
}
