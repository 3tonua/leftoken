import Foundation
import os

/// Remembers when automatic polls should stay quiet: after HTTP 429 and after the user denied
/// access to a credential. Manual refreshes (`FetchTrigger.user`) always go through.
final class FetchBackoff: Sendable {
    /// Backoff after HTTP 429 when the server sends no Retry-After.
    static let defaultRateLimitCooldown: TimeInterval = 5 * 60

    private struct State {
        var rateLimitedUntil: Date?
        var accessDenied = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Throws if an automatic fetch should be skipped right now.
    func check(_ trigger: FetchTrigger, now: Date) throws {
        guard trigger == .automatic else { return }
        let current = state.withLock { $0 }
        if current.accessDenied { throw ProviderError.keychainDenied }
        if let until = current.rateLimitedUntil, until > now { throw ProviderError.rateLimited(until: until) }
    }

    func recordAccessDenied() { state.withLock { $0.accessDenied = true } }
    func recordAccessGranted() { state.withLock { $0.accessDenied = false } }
    func recordSuccess() { state.withLock { $0.rateLimitedUntil = nil } }

    /// Records a 429 and returns the error to throw.
    func recordRateLimit(_ response: HTTPURLResponse, now: Date) -> ProviderError {
        let until = Self.retryAfter(response, now: now) ?? now.addingTimeInterval(Self.defaultRateLimitCooldown)
        state.withLock { $0.rateLimitedUntil = until }
        return .rateLimited(until: until)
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

/// Reads claims from a JWT payload without verifying it (we only need hints like `exp`).
enum JWTClaims {
    static func payload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func expiration(_ token: String) -> Date? {
        guard let exp = payload(token)?["exp"] as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }
}
