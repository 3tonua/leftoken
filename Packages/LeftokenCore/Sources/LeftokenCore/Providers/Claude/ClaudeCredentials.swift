import Foundation
import Security

/// Claude Code's OAuth credentials, as Claude Code stores them.
///
/// Read-only: Leftoken never writes or refreshes these. Refreshing would rotate the refresh token
/// and could sign Claude Code out.
struct ClaudeCredentials: Sendable, Equatable {
    var accessToken: String
    var expiresAt: Date?
    var subscriptionType: String?
    var rateLimitTier: String?

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false } // unknown → let the server decide
        return now >= expiresAt
    }

    /// Parses `{"claudeAiOauth": {"accessToken", "expiresAt" (ms), "subscriptionType", "rateLimitTier", …}}`.
    static func parse(_ data: Data) throws -> ClaudeCredentials {
        struct Root: Decodable { let claudeAiOauth: OAuth? }
        struct OAuth: Decodable {
            let accessToken: String?
            let expiresAt: Double?
            let subscriptionType: String?
            let rateLimitTier: String?
        }
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else {
            throw ProviderError.unexpectedResponse("unreadable Claude Code credentials")
        }
        guard let oauth = root.claudeAiOauth,
              let token = oauth.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else {
            throw ProviderError.notAuthenticated(hint: ClaudeProvider.signInHint)
        }
        return ClaudeCredentials(
            accessToken: token,
            expiresAt: oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) },
            subscriptionType: oauth.subscriptionType,
            rateLimitTier: oauth.rateLimitTier
        )
    }

    /// "Max 20x", "Pro", … from `subscriptionType` and `rateLimitTier` (e.g. `default_claude_max_20x`).
    var planName: String? {
        guard let type = subscriptionType?.trimmingCharacters(in: .whitespacesAndNewlines), !type.isEmpty else {
            return nil
        }
        var name = type.prefix(1).uppercased() + type.dropFirst()
        if let tier = rateLimitTier, let multiplier = tier.split(separator: "_").last, multiplier.hasSuffix("x"),
           multiplier.dropLast().allSatisfy(\.isNumber), !multiplier.dropLast().isEmpty {
            name += " \(multiplier)"
        }
        return name
    }
}

/// Where Claude Code keeps its credentials: `$CLAUDE_CONFIG_DIR/.credentials.json` or
/// `~/.claude/.credentials.json` if present, otherwise the login Keychain item "Claude Code-credentials".
struct ClaudeCredentialsReader: Sendable {
    static let keychainService = "Claude Code-credentials"

    var environment: [String: String] = ProcessInfo.processInfo.environment
    var homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser

    /// `allowUI: false` never shows the Keychain prompt: a read that would need it fails with `.keychainDenied`.
    func read(allowUI: Bool = true) throws -> ClaudeCredentials {
        if let data = try? Data(contentsOf: credentialsFileURL) {
            return try ClaudeCredentials.parse(data)
        }
        return try ClaudeCredentials.parse(readKeychain(allowUI: allowUI))
    }

    var credentialsFileURL: URL {
        let base = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        return base.appendingPathComponent(".credentials.json")
    }

    /// May show the system "allow access" prompt the first time (and after every rebuild of an ad-hoc signed app).
    /// Claude Code rewrites this item when it renews its token, which can drop an earlier "Always Allow", so
    /// background reads pass `allowUI: false` and the prompt only comes when the user asks.
    private func readKeychain(allowUI: Bool) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        // The login keychain is a file-based keychain: `kSecUseAuthenticationUIFail` does not stop its access
        // prompt (checked Dec 2026), only the process-wide interaction switch does.
        let status = KeychainInteraction.withInteraction(allowed: allowUI) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw ProviderError.unexpectedResponse("empty Keychain item")
            }
            return data
        case errSecItemNotFound:
            throw ProviderError.notAuthenticated(hint: ClaudeProvider.signInHint)
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNoAccessForItem:
            throw ProviderError.keychainDenied
        default:
            throw ProviderError.unexpectedResponse("Keychain error \(status)")
        }
    }
}

/// Turns Keychain UI off for one call. The switch is process-wide, so calls are serialized.
enum KeychainInteraction {
    private static let lock = NSLock()

    static func withInteraction<T>(allowed: Bool, _ body: () -> T) -> T {
        if allowed { return body() }
        return lock.withLock {
            let legacy: any LegacyKeychainSwitch.Type = LegacySwitch.self
            let previous = legacy.isAllowed
            legacy.isAllowed = false
            defer { legacy.isAllowed = previous }
            return body()
        }
    }
}

/// Indirection that keeps the deprecated (but still the only working) API from warning at every build.
private protocol LegacyKeychainSwitch {
    static var isAllowed: Bool { get set }
}

private enum LegacySwitch: LegacyKeychainSwitch {
    @available(macOS, deprecated: 10.10)
    static var isAllowed: Bool {
        get {
            var allowed: DarwinBoolean = true
            SecKeychainGetUserInteractionAllowed(&allowed)
            return allowed.boolValue
        }
        set { SecKeychainSetUserInteractionAllowed(newValue) }
    }
}
