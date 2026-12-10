import Foundation

/// Claude Code subscription limits.
///
/// Reads Claude Code's OAuth token (file or Keychain) and calls
/// `GET https://api.anthropic.com/api/oauth/usage` — the same data as `/usage` in Claude Code.
/// Unofficial endpoint, checked against CodexBar (github.com/steipete/CodexBar, MIT) in December 2026.
public final class ClaudeProvider: Provider {
    public let id = ProviderID.claude

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let betaHeader = "oauth-2025-04-20"
    static let signInHint = "Run `claude` in Terminal and sign in. Metrotoken picks it up within a few minutes."
    /// Claude Code renews its token only while it is used, and Metrotoken never refreshes it itself.
    public static let expiredHint = """
        Claude Code renews it only while you use it. Run `claude` in Terminal and send any message, \
        then click Refresh. Still failing? Run `/login` in Claude Code.
        """

    private let readCredentials: @Sendable () throws -> ClaudeCredentials
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    /// After a denied Keychain prompt or a 429, automatic polls stay quiet until the user asks.
    private let backoff = FetchBackoff()

    public convenience init() {
        let reader = ClaudeCredentialsReader()
        self.init(readCredentials: { try reader.read() }, transport: URLSessionTransport(), now: { .now })
    }

    init(
        readCredentials: @escaping @Sendable () throws -> ClaudeCredentials,
        transport: any HTTPTransport,
        now: @escaping @Sendable () -> Date
    ) {
        self.readCredentials = readCredentials
        self.transport = transport
        self.now = now
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        let now = now()
        try backoff.check(trigger, now: now)

        let credentials: ClaudeCredentials
        do {
            credentials = try readCredentials()
            backoff.recordAccessGranted()
        } catch ProviderError.keychainDenied {
            backoff.recordAccessDenied()
            throw ProviderError.keychainDenied
        }
        if credentials.isExpired(now: now) {
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        }

        let (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
        switch response.statusCode {
        case 200:
            backoff.recordSuccess()
            return try ClaudeUsageResponse.decode(data).snapshot(planName: credentials.planName, fetchedAt: now)
        case 401:
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        case 429:
            throw backoff.recordRateLimit(response, now: now)
        default:
            throw ProviderError.http(status: response.statusCode)
        }
    }

    static func request(token: String) -> URLRequest {
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

extension ClaudeProvider {
    /// Raw response body, for diagnostics (`metrotoken-probe`). Never logs the token.
    public static func fetchRawUsage() async throws -> (status: Int, body: Data) {
        let credentials = try ClaudeCredentialsReader().read()
        let (data, response) = try await URLSessionTransport().data(for: request(token: credentials.accessToken))
        return (response.statusCode, data)
    }
}
