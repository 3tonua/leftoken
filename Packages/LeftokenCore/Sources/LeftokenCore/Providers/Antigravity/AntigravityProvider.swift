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

    struct Endpoint: Equatable, Sendable {
        enum Scheme: String, Sendable { case https, http }
        let scheme: Scheme
        let port: Int
    }

    private let workingEndpoint = OSAllocatedUnfairLock<(pid: pid_t, endpoint: Endpoint)?>(initialState: nil)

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
        let result = try await call("RetrieveUserQuotaSummary", on: server)
        guard result.status == 200 else { throw ProviderError.http(status: result.status) }
        let summary = try AntigravityQuotaSummary.decode(result.data)
        workingEndpoint.withLock { $0 = (server.pid, result.endpoint) }

        // The plan is optional and must come from the same endpoint as the quotas.
        let status = try? await call("GetUserStatus", on: server, only: result.endpoint)
        let data = status.flatMap { $0.status == 200 ? $0.data : nil }
        let plan = data.flatMap(AntigravityUserStatus.planName)
        var snapshot = try summary.snapshot(pool: pool, planName: plan, fetchedAt: now)
        if let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let user = root["userStatus"] as? [String: Any] {
            snapshot.historyAccount = HistoryAccount(user["email"] as? String)
        }
        return snapshot
    }

    private typealias Result = (endpoint: Endpoint, status: Int, data: Data)

    private func call(_ method: String, on server: AntigravityServer, only: Endpoint? = nil) async throws -> Result {
        let remembered = workingEndpoint.withLock { $0?.pid == server.pid ? $0?.endpoint : nil }
        var candidates = server.ports.map { Endpoint(scheme: .https, port: $0) }
        if let only {
            candidates = [only]
        } else if let remembered, server.ports.contains(remembered.port) {
            candidates.removeAll { $0 == remembered }
            candidates.insert(remembered, at: 0)
        }

        let body = method == "RetrieveUserQuotaSummary" ? ["forceRefresh": false] : Self.metadataBody
        var last: Result?
        while !candidates.isEmpty {
            try Task.checkCancellation()
            let endpoint = candidates.removeFirst()
            let request = Self.request(method, body: body, endpoint: endpoint, csrfToken: server.csrfToken)
            do {
                let (data, response) = try await transport.data(for: request)
                let result: Result = (endpoint, response.statusCode, data)
                if result.status == 200 { return result }
                last = result
            } catch let error as URLError where error.code == .secureConnectionFailed {
                // Antigravity 2.42 may serve plain HTTP. Prefer all HTTPS ports first.
                let fallback = Endpoint(scheme: .http, port: endpoint.port)
                if only == nil, endpoint.scheme == .https, fallback != remembered {
                    candidates.append(fallback)
                }
            } catch {
                try Task.checkCancellation()
            }
        }
        if let last { return last }
        throw ProviderError.unexpectedResponse("Antigravity's local server did not answer")
    }

    static var metadataBody: [String: Any] { [
        "metadata": ["ideName": "antigravity", "extensionName": "antigravity", "ideVersion": "unknown", "locale": "en"],
    ] }

    static func request(_ method: String, body: [String: Any], endpoint: Endpoint, csrfToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(endpoint.scheme.rawValue)://127.0.0.1:\(endpoint.port)\(servicePath)\(method)")!)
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
        let result = try await AntigravityProvider(pool: .gemini).call(method, on: server)
        return (result.status, result.data)
    }
}
