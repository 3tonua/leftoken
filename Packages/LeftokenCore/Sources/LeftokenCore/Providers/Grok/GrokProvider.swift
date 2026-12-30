import Foundation
import os

/// Personal Grok CLI sign-in. Only the CLI can renew its own credentials.
public final class GrokProvider: Provider {
    public let id = ProviderID.grok
    static let signInHint = "Run `grok login --oauth` in Terminal, then click Refresh."
    private let file: URL
    private let transport: any HTTPTransport
    private let renewal: GrokSessionRenewal?
    private let backoff = FetchBackoff()
    private let account = OSAllocatedUnfairLock(initialState: (id: String?.none, revision: UUID()))
    var credentialRevision: UUID { account.withLock { $0.revision } }

    static func authFile(in home: URL) -> URL { home.appendingPathComponent(".grok/auth.json") }

    public convenience init() {
        self.init(file: Self.authFile(in: FileManager.default.homeDirectoryForCurrentUser),
                  transport: URLSessionTransport(allowRedirects: false), renewal: .shared)
    }

    init(file: URL, transport: any HTTPTransport, renewal: GrokSessionRenewal? = nil) {
        self.renewal = renewal
        self.file = file
        self.transport = transport
    }

    private struct Login: Decodable {
        let key: String
        let user_id: String
        let expires_at: String
        let auth_mode: String
        let principal_type: String
        let oidc_issuer: String
    }

    private static func date(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private func request(now: Date) throws -> (request: URLRequest, account: HistoryAccount?) {
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([String: Login].self, from: data) else {
            throw ProviderError.notAuthenticated(hint: Self.signInHint)
        }
        let personal = entries.filter { $0.key.hasPrefix("https://auth.x.ai::") }
        guard personal.count == 1, let login = personal.values.first,
              login.auth_mode == "oidc", login.oidc_issuer == "https://auth.x.ai",
              login.principal_type == "User", !login.user_id.isEmpty,
              !login.key.isEmpty, login.key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ProviderError.notAuthenticated(hint: Self.signInHint)
        }
        account.withLock {
            if let previous = $0.id, previous != login.user_id { $0.revision = UUID() }
            $0.id = login.user_id
        }
        guard let expiry = Self.date(login.expires_at) else {
            throw ProviderError.notAuthenticated(hint: Self.signInHint)
        }
        guard expiry > now else {
            throw ProviderError.tokenExpired(hint: Self.signInHint)
        }
        var request = URLRequest(url: URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!)
        request.setValue("Bearer \(login.key)", forHTTPHeaderField: "Authorization")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "x-xai-token-auth")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return (request, HistoryAccount(login.user_id))
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        let now = Date.now
        try backoff.check(trigger, now: now)
        var rejected: String?
        do {
            let login = try request(now: now)
            rejected = login.request.value(forHTTPHeaderField: "Authorization")
            return try await fetchUsage(login)
        } catch ProviderError.tokenExpired {
            await renewal?.attempt()
            let updated = try request(now: .now)
            guard updated.request.value(forHTTPHeaderField: "Authorization") != rejected else {
                throw ProviderError.tokenExpired(hint: Self.signInHint)
            }
            return try await fetchUsage(updated)
        }
    }

    private func fetchUsage(_ login: (request: URLRequest, account: HistoryAccount?)) async throws -> UsageSnapshot {
        let (body, response) = try await transport.data(for: login.request)
        switch response.statusCode {
        case 200:
            backoff.recordSuccess()
            var snapshot = try Self.snapshot(body, now: .now)
            snapshot.historyAccount = login.account
            return snapshot
        case 401, 403: throw ProviderError.tokenExpired(hint: Self.signInHint)
        case 429: throw backoff.recordRateLimit(response, now: .now)
        default: throw ProviderError.http(status: response.statusCode)
        }
    }

    public static func fetchRawUsage() async throws -> (status: Int, body: Data) {
        let provider = GrokProvider()
        let (body, response) = try await provider.transport.data(for: provider.request(now: .now).request)
        return (response.statusCode, body)
    }

    static func snapshot(_ data: Data, now: Date) throws -> UsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let config = root["config"] as? [String: Any],
              let period = config["currentPeriod"] as? [String: Any],
              period["type"] as? String == "USAGE_PERIOD_TYPE_WEEKLY",
              let startText = period["start"] as? String, let start = date(startText),
              let endText = period["end"] as? String, let end = date(endText),
              start <= now, now < end, abs(end.timeIntervalSince(start) - WindowKind.weekly.duration) < 1 else {
            throw ProviderError.unexpectedResponse("no active Grok weekly limit")
        }

        let used: Double
        if let number = config["creditUsagePercent"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(), (0...100).contains(number.doubleValue) {
            used = number.doubleValue
        } else if config["creditUsagePercent"] == nil, config["productUsage"] == nil,
                  config["isUnifiedBillingUser"] as? Bool == true,
                  config["billingPeriodStart"] as? String == startText,
                  config["billingPeriodEnd"] as? String == endText {
            // A fresh Premium week with 0% used omits the scalar. Require matching period metadata.
            used = 0
        } else {
            throw ProviderError.unexpectedResponse("missing or invalid Grok usage")
        }
        return UsageSnapshot(provider: .grok, windows: [
            UsageWindow(kind: .weekly, remainingPercent: 100 - used, resetsAt: end),
        ], fetchedAt: now)
    }
}
