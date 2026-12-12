import Foundation
import os

/// Claude Code subscription limits.
///
/// Reads Claude Code's OAuth token (file or Keychain) and calls
/// `GET https://api.anthropic.com/api/oauth/usage` — the same data as `/usage` in Claude Code.
/// Unofficial endpoint, checked against CodexBar (github.com/steipete/CodexBar, MIT) in December 2026.
public final class ClaudeProvider: Provider {
    public let id = ProviderID.claude

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let betaHeader = "oauth-2025-04-20"
    static let signInHint = "Run `claude` in Terminal and sign in. Leftoken picks it up within a few minutes."
    /// Claude Code renews its token only while it is used, and Leftoken never refreshes it itself.
    public static let expiredHint = """
        Claude Code renews it only while you use it. Run `claude` in Terminal and send any message, \
        then click Refresh. Still failing? Run `/login` in Claude Code.
        """

    /// `allowUI`: whether the Keychain may show its access prompt.
    private let readCredentials: @Sendable (_ allowUI: Bool) throws -> ClaudeCredentials
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    /// After a denied Keychain prompt or a 429, automatic polls stay quiet until the user asks.
    private let backoff = FetchBackoff()

    private struct CacheState {
        /// Kept in memory only, until it expires or the server rejects it, so the Keychain is read rarely.
        var credentials: ClaudeCredentials?
        /// The first read after launch may prompt even when automatic (the welcome window explains it).
        var hasRead = false
    }
    private let cache = OSAllocatedUnfairLock(initialState: CacheState())

    public convenience init() {
        let reader = ClaudeCredentialsReader()
        self.init(readCredentials: { try reader.read(allowUI: $0) }, transport: URLSessionTransport(), now: { .now })
    }

    init(
        readCredentials: @escaping @Sendable (_ allowUI: Bool) throws -> ClaudeCredentials,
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

        var fromCache = true
        var credentials: ClaudeCredentials
        if let cached = cache.withLock({ $0.credentials }), !cached.isExpired(now: now) {
            credentials = cached
        } else {
            credentials = try readFresh(trigger)
            fromCache = false
        }
        if credentials.isExpired(now: now) {
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        }

        var (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
        if response.statusCode == 401, fromCache {
            // Claude Code may have renewed the token since it was cached: read it again and retry once.
            cache.withLock { $0.credentials = nil }
            let fresh = try readFresh(trigger)
            if fresh.accessToken != credentials.accessToken, !fresh.isExpired(now: now) {
                credentials = fresh
                (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
            }
        }
        switch response.statusCode {
        case 200:
            backoff.recordSuccess()
            return try ClaudeUsageResponse.decode(data).snapshot(planName: credentials.planName, fetchedAt: now)
        case 401:
            cache.withLock { $0.credentials = nil }
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        case 429:
            throw backoff.recordRateLimit(response, now: now)
        default:
            throw ProviderError.http(status: response.statusCode)
        }
    }

    /// Reads the credentials, prompting for Keychain access only when the user asked (or on the first read).
    private func readFresh(_ trigger: FetchTrigger) throws -> ClaudeCredentials {
        let allowUI = trigger == .user || !cache.withLock { $0.hasRead }
        do {
            let credentials = try readCredentials(allowUI)
            backoff.recordAccessGranted()
            cache.withLock { $0 = CacheState(credentials: credentials, hasRead: true) }
            return credentials
        } catch ProviderError.keychainDenied {
            cache.withLock { $0 = CacheState(credentials: nil, hasRead: true) }
            backoff.recordAccessDenied()
            throw ProviderError.keychainDenied
        } catch {
            cache.withLock { $0.hasRead = true }
            throw error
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
    /// Raw response body, for diagnostics (`leftoken-probe`). Never logs the token.
    public static func fetchRawUsage() async throws -> (status: Int, body: Data) {
        let credentials = try ClaudeCredentialsReader().read()
        let (data, response) = try await URLSessionTransport().data(for: request(token: credentials.accessToken))
        return (response.statusCode, data)
    }
}
