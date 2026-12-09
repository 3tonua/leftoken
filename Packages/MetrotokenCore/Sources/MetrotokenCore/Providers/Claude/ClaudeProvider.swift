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
    static let signInHint = "Run `claude` and sign in."
    static let expiredHint = "Open Claude Code to refresh it."
    /// Backoff after HTTP 429 when the server sends no Retry-After.
    static let defaultRateLimitCooldown: TimeInterval = 5 * 60

    private let readCredentials: @Sendable () throws -> ClaudeCredentials
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    private struct State {
        var rateLimitedUntil: Date?
        /// After a denied Keychain prompt, don't prompt again until the user asks.
        var keychainDenied = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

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
        let current = state.withLock { $0 }
        if trigger == .automatic {
            if current.keychainDenied { throw ProviderError.keychainDenied }
            if let until = current.rateLimitedUntil, until > now { throw ProviderError.rateLimited(until: until) }
        }

        let credentials: ClaudeCredentials
        do {
            credentials = try readCredentials()
            state.withLock { $0.keychainDenied = false }
        } catch ProviderError.keychainDenied {
            state.withLock { $0.keychainDenied = true }
            throw ProviderError.keychainDenied
        }
        if credentials.isExpired(now: now) {
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        }

        let (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
        switch response.statusCode {
        case 200:
            state.withLock { $0.rateLimitedUntil = nil }
            return try ClaudeUsageResponse.decode(data).snapshot(planName: credentials.planName, fetchedAt: now)
        case 401:
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        case 429:
            let until = Self.retryAfter(response, now: now) ?? now.addingTimeInterval(Self.defaultRateLimitCooldown)
            state.withLock { $0.rateLimitedUntil = until }
            throw ProviderError.rateLimited(until: until)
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

    /// `Retry-After` as seconds or an HTTP date.
    static func retryAfter(_ response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw), seconds >= 0 { return now.addingTimeInterval(seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: raw)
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
