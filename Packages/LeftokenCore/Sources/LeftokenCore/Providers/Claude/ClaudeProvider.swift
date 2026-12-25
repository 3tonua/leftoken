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
        Claude Code renews it only while you use it. Run `claude` in Terminal and send any message: \
        Leftoken picks up the new sign-in at its next update. Still failing? Run `/login` in Claude Code.
        """

    /// `allowUI`: whether the Keychain may show its access prompt.
    private let readCredentials: @Sendable (_ allowUI: Bool) throws -> ClaudeCredentials
    /// When Claude Code last wrote its credentials, read without the token (never prompts).
    private let credentialsModified: @Sendable () -> ClaudeCredentialsReader.Stamp?
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    /// After a denied Keychain prompt or a 429, automatic polls stay quiet until the user asks.
    private let backoff = FetchBackoff()

    private struct CacheState {
        /// Kept in memory only, until it expires or the server rejects it, so the Keychain is read rarely.
        var credentials: ClaudeCredentials?
        /// The first read after launch may prompt even when automatic (the welcome window explains it).
        var hasRead = false
        /// `credentialsModified` at the last read. A newer one means Claude Code renewed its token since.
        var readStamp: ClaudeCredentialsReader.Stamp?
    }
    // A failed fetch after a sign-in change must not expose the previous account's snapshot.
    private let revision = OSAllocatedUnfairLock(initialState: UUID())
    var credentialRevision: UUID { revision.withLock { $0 } }

    private let cache = OSAllocatedUnfairLock(initialState: CacheState())

    public convenience init(keychainAccess: ClaudeKeychainAccess = .securityTool) {
        let reader = ClaudeCredentialsReader(keychainAccess: keychainAccess)
        self.init(
            readCredentials: { try reader.read(allowUI: $0) },
            credentialsModified: { reader.modificationStamp() },
            transport: URLSessionTransport(),
            now: { .now }
        )
    }

    init(
        readCredentials: @escaping @Sendable (_ allowUI: Bool) throws -> ClaudeCredentials,
        credentialsModified: @escaping @Sendable () -> ClaudeCredentialsReader.Stamp? = { nil },
        transport: any HTTPTransport,
        now: @escaping @Sendable () -> Date
    ) {
        self.readCredentials = readCredentials
        self.credentialsModified = credentialsModified
        self.transport = transport
        self.now = now
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        let now = now()
        // Waking up: once Claude Code has renewed its token (it rewrites its credentials), the next poll reads it,
        // even after a denied read. Until then, an expired token is not read again for nothing.
        let stamp = credentialsModified()
        let (hasRead, readStamp) = cache.withLock { ($0.hasRead, $0.readStamp) }
        let renewedSinceRead = hasRead && stamp != readStamp
        if renewedSinceRead {
            cache.withLock { $0.credentials = nil }
            revision.withLock { $0 = UUID() }
            backoff.recordAccessGranted()
        }
        try backoff.check(trigger, now: now)

        var fromCache = true
        var credentials: ClaudeCredentials
        if trigger == .user, stamp == nil, let previous = cache.withLock({ $0.credentials }) {
            cache.withLock { $0.credentials = nil }
            do {
                credentials = try readFresh(trigger, stamp: stamp)
            } catch {
                revision.withLock { $0 = UUID() }
                throw error
            }
            if previous.accessToken != credentials.accessToken { revision.withLock { $0 = UUID() } }
            fromCache = false
        } else if let cached = cache.withLock({ $0.credentials }), !cached.isExpired(now: now) {
            credentials = cached
        } else if let cached = cache.withLock({ $0.credentials }), trigger == .automatic, stamp != nil,
                  !renewedSinceRead {
            credentials = cached // expired, and Claude Code has not written a new one: fails below without a read
        } else {
            credentials = try readFresh(trigger, stamp: stamp)
            fromCache = false
        }
        if credentials.isExpired(now: now) {
            throw ProviderError.tokenExpired(hint: Self.expiredHint)
        }

        var (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
        if response.statusCode == 401, fromCache {
            // Claude Code may have renewed the token since it was cached: read it again and retry once.
            cache.withLock { $0.credentials = nil }
            revision.withLock { $0 = UUID() }
            let fresh = try readFresh(trigger, stamp: credentialsModified())
            if fresh.accessToken != credentials.accessToken, !fresh.isExpired(now: now) {
                credentials = fresh
                (data, response) = try await transport.data(for: Self.request(token: credentials.accessToken))
            }
        }
        switch response.statusCode {
        case 200:
            backoff.recordSuccess()
            var snapshot = try ClaudeUsageResponse.decode(data).snapshot(planName: credentials.planName, fetchedAt: now)
            snapshot.historyAccount = credentials.historyAccount
            return snapshot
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
    /// `stamp`: `credentialsModified()` taken before the read.
    private func readFresh(_ trigger: FetchTrigger, stamp: ClaudeCredentialsReader.Stamp?) throws -> ClaudeCredentials {
        let allowUI = trigger == .user || !cache.withLock { $0.hasRead }
        do {
            let credentials = try readCredentials(allowUI)
            backoff.recordAccessGranted()
            cache.withLock { $0 = CacheState(credentials: credentials, hasRead: true, readStamp: stamp) }
            return credentials
        } catch ProviderError.keychainDenied {
            cache.withLock { $0 = CacheState(credentials: nil, hasRead: true, readStamp: stamp) }
            backoff.recordAccessDenied()
            throw ProviderError.keychainDenied
        } catch {
            cache.withLock { $0.hasRead = true; $0.readStamp = stamp }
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
    public static func fetchRawUsage(keychainAccess: ClaudeKeychainAccess = .securityTool) async throws -> (status: Int, body: Data) {
        let credentials = try ClaudeCredentialsReader(keychainAccess: keychainAccess).read()
        let (data, response) = try await URLSessionTransport().data(for: request(token: credentials.accessToken))
        return (response.statusCode, data)
    }
}
