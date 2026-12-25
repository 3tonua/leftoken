import Foundation
import os

/// Codex (ChatGPT plan) limits.
///
/// Reads Codex CLI's sign-in from `~/.codex/auth.json` and calls the ChatGPT backend's
/// `GET /backend-api/wham/usage` — the same data as `/status` in Codex.
/// Unofficial endpoint, checked against CodexBar (github.com/steipete/CodexBar, MIT) in December 2026.
public final class CodexProvider: Provider {
    public let id = ProviderID.codex

    static let signInHint = "Run `codex login` in Terminal and sign in with ChatGPT. Leftoken picks it up within a few minutes."
    static let apiKeyModeHint = "Codex uses an API key, which has no plan limits. Sign in with ChatGPT to see them."
    /// Codex renews its token only while it is used, and Leftoken never refreshes it itself.
    static let expiredHint = """
        Codex renews it only while you use it. Open Codex and send any message, \
        then click Refresh. Still failing? Run `codex login` in Terminal.
        """

    private let readCredentials: @Sendable () throws -> CodexCredentials
    private let usageURL: @Sendable () throws -> URL
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let backoff = FetchBackoff()

    // Detect account switches during this session without writing identifiers to disk.
    private let account = OSAllocatedUnfairLock(initialState: (seen: false, id: HistoryAccount?.none, revision: UUID()))
    var credentialRevision: UUID { account.withLock { $0.revision } }

    public convenience init() {
        let home = CodexHome()
        self.init(
            readCredentials: { try home.readCredentials() },
            usageURL: { try home.usageURL() },
            transport: URLSessionTransport(allowRedirects: false),
            now: { .now }
        )
    }

    init(
        readCredentials: @escaping @Sendable () throws -> CodexCredentials,
        usageURL: @escaping @Sendable () throws -> URL,
        transport: any HTTPTransport,
        now: @escaping @Sendable () -> Date
    ) {
        self.readCredentials = readCredentials
        self.usageURL = usageURL
        self.transport = transport
        self.now = now
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        let now = now()
        try backoff.check(trigger, now: now)

        let url = try usageURL()
        let credentials = try readCredentials()
        // An account can be shared by several workspace members.
        let subject = JWTClaims.payload(credentials.accessToken)?["sub"] as? String
        let identity = HistoryAccount(credentials.accountID.map { $0 + ":" + (subject ?? "") })
        account.withLock {
            if $0.seen && $0.id != identity { $0.revision = UUID() }
            $0.seen = true
            $0.id = identity
        }
        if credentials.isExpired(now: now) {
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        }

        let (data, response) = try await transport.data(for: Self.request(url: url, credentials: credentials))
        switch response.statusCode {
        case 200:
            backoff.recordSuccess()
            var snapshot = try CodexUsageResponse.decode(data).snapshot(fetchedAt: now)
            snapshot.historyAccount = identity
            return snapshot
        case 401, 403:
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        case 429:
            throw backoff.recordRateLimit(response, now: now)
        default:
            throw ProviderError.http(status: response.statusCode)
        }
    }

    static func request(url: URL, credentials: CodexCredentials) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID = credentials.accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

extension CodexProvider {
    /// Raw response body, for diagnostics (`leftoken-probe`). Never logs the token.
    public static func fetchRawUsage() async throws -> (status: Int, body: Data) {
        let home = CodexHome()
        let url = try home.usageURL()
        let credentials = try home.readCredentials()
        let (data, response) = try await URLSessionTransport(allowRedirects: false)
            .data(for: request(url: url, credentials: credentials))
        return (response.statusCode, data)
    }
}
