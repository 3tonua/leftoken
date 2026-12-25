import Foundation
import Testing
import os
@testable import LeftokenCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct AntigravityQuotaSummaryTests {
    let now = Date(timeIntervalSince1970: 1_796_860_000)

    @Test func geminiPool() throws {
        let snapshot = try AntigravityQuotaSummary.decode(fixture("antigravity-quota-summary"))
            .snapshot(pool: .gemini, planName: "Pro", fetchedAt: now)
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .weekly])
        #expect(snapshot.window(.fiveHour)?.remainingPercent == 100)
        #expect(abs((snapshot.weeklyWindow?.remainingPercent ?? 0) - 94.32419) < 0.0001)
        #expect(snapshot.weeklyWindow?.resetsAt == AntigravityQuotaSummary.parseDate("2026-12-16T15:25:19Z"))
        #expect(snapshot.planName == "Pro")
    }

    @Test func claudeGPTPoolFromThirdPartyBuckets() throws {
        let snapshot = try AntigravityQuotaSummary.decode(fixture("antigravity-quota-summary"))
            .snapshot(pool: .claudeGPT, planName: nil, fetchedAt: now)
        #expect(snapshot.window(.fiveHour)?.remainingPercent == 15)
        #expect(snapshot.weeklyWindow?.remainingPercent == 100)
        #expect(snapshot.weeklyWindow?.resetsAt == nil) // untouched bucket has no reset time
    }

    @Test func alternativeShapes() throws {
        // Root-level groups, protobuf oneof for the fraction, no explicit window.
        let json = """
        {"groups":[{"name":"Claude/GPT","buckets":[
          {"id":"third-party_five_hour","remaining":{"case":"remainingFraction","value":0.5}},
          {"id":"tp-week","displayName":"Weekly limit","remainingFraction":0.25,"disabled":true}]}]}
        """
        let summary = try AntigravityQuotaSummary.decode(Data(json.utf8))
        let snapshot = try summary.snapshot(pool: .claudeGPT, planName: nil, fetchedAt: now)
        #expect(snapshot.windows.map(\.kind) == [.fiveHour]) // disabled weekly bucket is skipped
        #expect(snapshot.window(.fiveHour)?.remainingPercent == 50)
    }

    @Test func missingPoolAndErrorCode() throws {
        let geminiOnly = #"{"response":{"groups":[{"displayName":"Gemini","buckets":[{"bucketId":"gemini-5h","remainingFraction":1,"window":"5h"}]}]}}"#
        #expect(throws: ProviderError.self) {
            try AntigravityQuotaSummary.decode(Data(geminiOnly.utf8)).snapshot(pool: .claudeGPT, planName: nil, fetchedAt: now)
        }
        #expect(throws: ProviderError.unexpectedResponse("Antigravity error unauthenticated")) {
            try AntigravityQuotaSummary.decode(Data(#"{"code":"unauthenticated","message":"x"}"#.utf8))
        }
    }

    @Test func planNameFromUserStatus() {
        let json = #"{"userStatus":{"planStatus":{"planInfo":{"planName":"g1-pro","planDisplayName":"Pro"}},"userTier":{"name":"Tier"}}}"#
        #expect(AntigravityUserStatus.planName(Data(json.utf8)) == "Pro")
        #expect(AntigravityUserStatus.planName(Data(#"{"userStatus":{"userTier":{"name":"Free"}}}"#.utf8)) == "Free")
        #expect(AntigravityUserStatus.planName(Data("{}".utf8)) == nil)
    }
}

@Suite struct AntigravityServerTests {
    /// Builds a KERN_PROCARGS2 payload: argc, exec path, padding, args, env, terminator.
    private func procArgs2(_ args: [String], env: [String]) -> Data {
        var data = Data()
        var argc = Int32(args.count).littleEndian
        data.append(Data(bytes: &argc, count: 4))
        data.append(Data("/Applications/Antigravity.app/Contents/Resources/bin/language_server".utf8))
        data.append(contentsOf: [0, 0, 0, 0])
        for item in args + env { data.append(Data(item.utf8)); data.append(0) }
        data.append(0)
        data.append(Data("ptr_munge=".utf8)) // Apple vectors after the terminator are ignored
        return data
    }

    @Test func parsesArgumentsAndEnvironment() throws {
        let data = procArgs2(["language_server", "--app_data_dir", "antigravity", "--flag=a b"],
                             env: ["HOME=/Users/x", "ANTIGRAVITY_SERVER_CSRF_TOKEN=tok-1"])
        let parsed = try #require(DarwinProcesses.parseProcArgs2(data))
        #expect(parsed.arguments == ["language_server", "--app_data_dir", "antigravity", "--flag=a b"])
        #expect(parsed.environment == ["HOME": "/Users/x", "ANTIGRAVITY_SERVER_CSRF_TOKEN": "tok-1"])
    }

    @Test func tokenPrefersArgvThenEnvironment() {
        let argv = DarwinProcesses.ProcArgs(arguments: ["ls", "--csrf_token", "from-argv"],
                                            environment: [AntigravityServer.csrfEnvironmentName: "from-env"])
        #expect(AntigravityServer.csrfToken(argv) == "from-argv")
        let env = DarwinProcesses.ProcArgs(arguments: ["ls", "--csrf_token="], environment: [AntigravityServer.csrfEnvironmentName: "from-env"])
        #expect(AntigravityServer.csrfToken(env) == "from-env")
        #expect(AntigravityServer.csrfToken(.init(arguments: [], environment: [:])) == nil)
        #expect(AntigravityServer.flagValue("--csrf_token", in: ["--csrf_token=abc"]) == "abc")
    }

    @Test func identifiesAntigravityLanguageServer() {
        #expect(AntigravityServer.isCandidate(executablePath: "/Applications/Antigravity.app/Contents/Resources/bin/language_server"))
        #expect(AntigravityServer.isCandidate(executablePath: "/x/language_server_macos_arm"))
        #expect(!AntigravityServer.isCandidate(executablePath: "/usr/bin/node"))
        #expect(AntigravityServer.isAntigravityLanguageServer(
            executablePath: "/Applications/Antigravity.app/Contents/Resources/bin/language_server", arguments: []))
        #expect(AntigravityServer.isAntigravityLanguageServer(
            executablePath: "/opt/ls/language_server", arguments: ["ls", "--app_data_dir", "antigravity"]))
        // Windsurf and other Codeium-based tools run a similar server; don't pick those up.
        #expect(!AntigravityServer.isAntigravityLanguageServer(
            executablePath: "/Applications/Windsurf.app/Contents/Resources/bin/language_server", arguments: ["ls", "--app_data_dir", "windsurf"]))
    }
}

/// Answers per port; records which ports were tried.
private final class PortTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [Int: (Int, Data)]
    private let userStatus: (Int, Data)?
    private let httpOnly: Set<Int>
    private(set) var schemes: [String] = []
    private(set) var tried: [Int] = []
    private(set) var tokens: [String?] = []
    init(_ answers: [Int: (Int, Data)], httpOnly: Set<Int> = [], userStatus: (Int, Data)? = nil) {
        self.answers = answers
        self.httpOnly = httpOnly
        self.userStatus = userStatus
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let port = request.url!.port!
        lock.withLock {
            schemes.append(request.url!.scheme!)
            tried.append(port)
            tokens.append(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token"))
        }
        if httpOnly.contains(port), request.url?.scheme == "https" { throw URLError(.secureConnectionFailed) }
        let override = request.url?.lastPathComponent == "GetUserStatus" ? userStatus : nil
        guard let (status, body) = override ?? answers[port] else { throw URLError(.cannotConnectToHost) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct AntigravityProviderTests {
    let server = AntigravityServer(pid: 42, csrfToken: "csrf", ports: [1000, 2000, 3000])

    @MainActor @Test func statusFailurePreservesHistoryAcrossLaunches() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let summary = try fixture("antigravity-quota-summary")
        let start = try #require(AntigravityQuotaSummary.parseDate("2026-12-09T23:00:00Z"))
        let server = server
        func poll(_ minute: Double, status: Int) async -> UsageStore.ProviderState {
            let time = start + minute * 60
            let user = Data(#"{"userStatus":{"email":"test@example.com"}}"#.utf8)
            let transport = PortTransport([1000: (200, summary)], userStatus: (status, user))
            let provider = AntigravityProvider(pool: .gemini, locate: { server }, transport: transport, now: { time })
            let store = UsageStore(providers: [provider], historyDefaults: defaults, historyNow: time)
            await store.refreshAll()
            return store.state(for: .antigravity)
        }
        _ = await poll(0, status: 200)
        _ = await poll(175, status: 200)
        let partial = await poll(178, status: 503)
        #expect(partial.snapshot?.windows.count == 2)
        #expect(partial.rates.isEmpty && partial.forecastRates.isEmpty)
        let verified = await poll(180, status: 200)
        #expect(verified.rates[.fiveHour]?.interval == 300)
        #expect(verified.forecastRates[.weekly]?.interval == 10800)
    }

    @Test func findsWorkingPortAndRemembersIt() async throws {
        let summary = try fixture("antigravity-quota-summary")
        let transport = PortTransport([2000: (404, Data()), 3000: (200, summary)])
        let server = server
        let provider = AntigravityProvider(pool: .gemini, locate: { server }, transport: transport, now: { .now })

        _ = try await provider.fetch(.automatic)
        // 1000 refused, 2000 wrong service, 3000 answers; plan lookup goes straight to 3000 (no 200 → no plan).
        #expect(transport.tried == [1000, 2000, 3000, 3000])
        #expect(transport.tokens.allSatisfy { $0 == "csrf" })

        let before = transport.tried.count
        _ = try await provider.fetch(.automatic)
        #expect(transport.tried[before] == 3000) // remembered port first
    }

    @Test func remembersHTTPForPlanAndNextFetchUntilProcessChanges() async throws {
        let summary = try fixture("antigravity-quota-summary")
        let transport = PortTransport([2000: (200, summary)], httpOnly: [2000])
        let current = OSAllocatedUnfairLock(initialState: server)
        let provider = AntigravityProvider(pool: .gemini, locate: { current.withLock { $0 } },
                                           transport: transport, now: { .now })

        let snapshot = try await provider.fetch(.automatic)
        #expect(snapshot.windows.count == 2)
        #expect(transport.tried == [1000, 2000, 3000, 2000, 2000])
        #expect(transport.schemes == ["https", "https", "https", "http", "http"])
        _ = try await provider.fetch(.user)
        #expect(transport.tried.dropFirst(5) == [2000, 2000])
        #expect(transport.schemes.dropFirst(5) == ["http", "http"])
        #expect(transport.tokens.allSatisfy { $0 == "csrf" })

        current.withLock { $0.pid += 1 }
        _ = try await provider.fetch(.automatic)
        #expect(transport.schemes[7] == "https")
        #expect(transport.tried[7] == 1000)
    }

    @Test func prefersWorkingHTTPSOverHTTPFallback() async throws {
        let summary = try fixture("antigravity-quota-summary")
        let transport = PortTransport([1000: (200, summary), 2000: (200, summary)], httpOnly: [1000])
        let server = server
        let provider = AntigravityProvider(pool: .gemini, locate: { server }, transport: transport, now: { .now })
        _ = try await provider.fetch(.automatic)
        #expect(transport.tried == [1000, 2000, 2000])
        #expect(transport.schemes == ["https", "https", "https"])
    }

    @Test(arguments: [401, 307])
    func httpStatusDoesNotTriggerDowngrade(status: Int) async {
        let transport = PortTransport([1000: (status, Data())])
        let server = server
        let provider = AntigravityProvider(pool: .gemini, locate: { server }, transport: transport, now: { .now })
        await #expect(throws: ProviderError.http(status: status)) { try await provider.fetch(.user) }
        #expect(transport.schemes == ["https", "https", "https"])
    }

    @Test func notRunning() async {
        let provider = AntigravityProvider(pool: .gemini, locate: { throw ProviderError.notRunning("Antigravity") },
                                           transport: PortTransport([:]), now: { .now })
        await #expect(throws: ProviderError.notRunning("Antigravity")) { try await provider.fetch(.automatic) }
        #expect(ProviderError.notRunning("Antigravity").localizedDescription == "Antigravity is not running")
        #expect(ProviderError.notRunning("Antigravity").recoverySuggestion == "Open Antigravity. Its limits update while it runs.")
    }

    @Test func requestShape() throws {
        let request = AntigravityProvider.request("RetrieveUserQuotaSummary", body: ["forceRefresh": false], endpoint: .init(scheme: .https, port: 5), csrfToken: "t")
        #expect(request.url?.absoluteString == "https://127.0.0.1:5/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")
        #expect(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token") == "t")
    }

    @Test(arguments: ["https://example.com/", "http://example.com/", "http://localhost/", "ftp://127.0.0.1/"])
    func localhostTransportRefusesOtherHostsAndSchemes(url: String) async {
        await #expect(throws: ProviderError.self) {
            try await LocalhostTransport().data(for: URLRequest(url: URL(string: url)!))
        }
    }
}
