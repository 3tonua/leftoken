import Darwin
import Foundation
import os

/// Antigravity limits, read from the app's local language server.
///
/// The server listens on 127.0.0.1 and requires the CSRF token it was started with (argv
/// `--csrf_token` or, in current builds, the `ANTIGRAVITY_SERVER_CSRF_TOKEN` environment variable).
/// Works only while Antigravity is running. We never use Antigravity's OAuth client (ToS risk).
/// Unofficial API, checked against CodexBar (github.com/steipete/CodexBar, MIT) in December 2026.
public final class AntigravityProvider: Provider {
    public let id = ProviderID.antigravity
    public let pool: AntigravityPool

    static let appName = "Antigravity"
    static let servicePath = "/exa.language_server_pb.LanguageServerService/"
    static let keepRunningNote = "Limits update while Antigravity is running."
    static let installHint = "Install Antigravity and sign in. Limits update while it is running."

    private let locate: @Sendable () throws -> AntigravityServer
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    /// The port that answered last time, per server process; avoids probing every port on each poll.
    private let workingPort = OSAllocatedUnfairLock<(pid: pid_t, port: Int)?>(initialState: nil)

    public convenience init(pool: AntigravityPool) {
        self.init(pool: pool, locate: { try AntigravityServer.locate() }, transport: LocalhostTransport(), now: { .now })
    }

    init(
        pool: AntigravityPool,
        locate: @escaping @Sendable () throws -> AntigravityServer,
        transport: any HTTPTransport,
        now: @escaping @Sendable () -> Date
    ) {
        self.pool = pool
        self.locate = locate
        self.transport = transport
        self.now = now
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        let now = now()
        let server = try locate()
        let (port, summaryData) = try await call("RetrieveUserQuotaSummary", body: ["forceRefresh": false], on: server)
        let summary = try AntigravityQuotaSummary.decode(summaryData)
        // Plan name is nice-to-have; ignore failures.
        let plan = (try? await call("GetUserStatus", body: Self.metadataBody, on: server, ports: [port]))
            .flatMap { AntigravityUserStatus.planName($0.1) }
        return try summary.snapshot(pool: pool, planName: plan, fetchedAt: now)
    }

    /// POSTs to the first port that answers with HTTP 200, starting with the one that worked before.
    private func call(
        _ method: String,
        body: [String: Any],
        on server: AntigravityServer,
        ports: [Int]? = nil
    ) async throws -> (port: Int, data: Data) {
        let remembered = workingPort.withLock { $0?.pid == server.pid ? $0?.port : nil }
        var candidates = ports ?? server.ports
        if let remembered, let index = candidates.firstIndex(of: remembered) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        var lastStatus: Int?
        for port in candidates {
            let request = Self.request(method, body: body, port: port, csrfToken: server.csrfToken)
            guard let (data, response) = try? await transport.data(for: request) else { continue }
            if response.statusCode == 200 {
                workingPort.withLock { $0 = (server.pid, port) }
                return (port, data)
            }
            lastStatus = response.statusCode
        }
        if let lastStatus { throw ProviderError.http(status: lastStatus) }
        throw ProviderError.unexpectedResponse("Antigravity's local server did not answer")
    }

    static var metadataBody: [String: Any] { [
        "metadata": ["ideName": "antigravity", "extensionName": "antigravity", "ideVersion": "unknown", "locale": "en"],
    ] }

    static func request(_ method: String, body: [String: Any], port: Int, csrfToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port)\(servicePath)\(method)")!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

extension AntigravityProvider {
    /// Raw response bodies, for diagnostics (`leftoken-probe`). Never prints the token.
    public static func fetchRaw(_ method: String) async throws -> (status: Int, body: Data) {
        let server = try AntigravityServer.locate()
        let body = method == "RetrieveUserQuotaSummary" ? ["forceRefresh": false] : metadataBody
        let transport = LocalhostTransport()
        var last: (Int, Data)?
        for port in server.ports {
            guard let (data, response) = try? await transport.data(
                for: request(method, body: body, port: port, csrfToken: server.csrfToken)) else { continue }
            if response.statusCode == 200 { return (200, data) }
            last = (response.statusCode, data)
        }
        guard let last else { throw ProviderError.unexpectedResponse("no port answered") }
        return last
    }
}
