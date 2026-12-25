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
    var historyAccount: HistoryAccount?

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

/// How Leftoken reads Claude Code's Keychain item.
public enum ClaudeKeychainAccess: String, Sendable, CaseIterable {
    /// Through `/usr/bin/security`, as Claude Code itself does. The tool is always on the item's access list
    /// (Claude Code writes the item with it), so this never prompts, also after Claude Code renews its token.
    case securityTool
    /// Through Security.framework: macOS asks to allow Leftoken, and asks again after Claude Code rewrites the
    /// item when it renews its token, because that drops Leftoken from the item's access list.
    case keychainAPI
}

/// Where Claude Code keeps its credentials: `$CLAUDE_CONFIG_DIR/.credentials.json` or
/// `~/.claude/.credentials.json` if present, otherwise the login Keychain item "Claude Code-credentials".
struct ClaudeCredentialsReader: Sendable {
    static let keychainService = "Claude Code-credentials"
    static let securityToolPath = "/usr/bin/security"

    var environment: [String: String] = ProcessInfo.processInfo.environment
    var homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    var keychainAccess: ClaudeKeychainAccess = .securityTool

    /// `allowUI: false` never shows the Keychain prompt: a read that would need it fails with `.keychainDenied`.
    func read(allowUI: Bool = true) throws -> ClaudeCredentials {
        var credentials = try readSignIn(allowUI: allowUI)
        credentials.historyAccount = historyAccount()
        return credentials
    }

    /// Claude Code keeps the stable account and organization UUIDs outside the rotating OAuth entry.
    private func historyAccount() -> HistoryAccount? {
        struct Config: Decodable {
            struct Account: Decodable { let accountUuid: String; let organizationUuid: String? }
            let oauthAccount: Account
        }
        let base = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? homeDirectory
        guard let data = try? Data(contentsOf: base.appendingPathComponent(".claude.json")),
              let account = try? JSONDecoder().decode(Config.self, from: data).oauthAccount,
              !account.accountUuid.isEmpty else { return nil }
        return HistoryAccount(account.accountUuid + ":" + (account.organizationUuid ?? ""))
    }

    private func readSignIn(allowUI: Bool) throws -> ClaudeCredentials {
        if let data = try? Data(contentsOf: credentialsFileURL) {
            return try ClaudeCredentials.parse(data)
        }
        switch keychainAccess {
        case .securityTool: return try ClaudeCredentials.parse(readWithSecurityTool(allowUI: allowUI))
        case .keychainAPI: return try ClaudeCredentials.parse(readKeychain(allowUI: allowUI))
        }
    }

    var credentialsFileURL: URL {
        let base = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        return base.appendingPathComponent(".credentials.json")
    }

    /// When the credentials last changed (the file's or the Keychain item's modification date), read without
    /// the token, so it never prompts. Claude Code rewrites them when it renews its token. `nil` if unknown.
    enum Stamp: Equatable, Sendable {
        case file(Date)
        case keychain(Date)
    }

    func modificationStamp() -> Stamp? {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: credentialsFileURL.path) {
            return (attributes[.modificationDate] as? Date).map(Stamp.file)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [String: Any] else { return nil }
        return (attributes[kSecAttrModificationDate as String] as? Date).map(Stamp.keychain)
    }

    /// `security find-generic-password -w` prints the item's data. It is on the item's access list, so no prompt;
    /// should one come anyway (an item written some other way), a background read gives up after a few seconds.
    private func readWithSecurityTool(allowUI: Bool) throws -> Data {
        let output = try SecurityTool.run(
            Self.securityToolPath,
            arguments: ["find-generic-password", "-s", Self.keychainService, "-w"],
            timeout: allowUI ? 120 : 10
        )
        switch output.status {
        case 0:
            return Self.decodePassword(output.stdout)
        case SecurityTool.exitStatus(errSecItemNotFound):
            throw ProviderError.notAuthenticated(hint: ClaudeProvider.signInHint)
        case SecurityTool.exitStatus(errSecUserCanceled), SecurityTool.exitStatus(errSecAuthFailed),
             SecurityTool.exitStatus(errSecInteractionNotAllowed), SecurityTool.timedOutStatus:
            throw ProviderError.keychainDenied
        default:
            throw ProviderError.unexpectedResponse("security exited with \(output.status)")
        }
    }

    /// `-w` prints the data as text, or as hex when it is not printable.
    static func decodePassword(_ stdout: Data) -> Data {
        var text = String(decoding: stdout, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        if !text.hasPrefix("{"), text.count.isMultiple(of: 2), !text.isEmpty,
           text.allSatisfy(\.isHexDigit), let bytes = Data(hex: text) {
            return bytes
        }
        return Data(text.utf8)
    }

    /// May show the system "allow access" prompt the first time (and after every rebuild of an ad-hoc signed app).
    /// Claude Code rewrites this item when it renews its token, which drops an earlier "Always Allow", so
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

/// Runs `/usr/bin/security` and collects its output. The output holds the token: never log it.
enum SecurityTool {
    struct Output {
        var status: Int32
        var stdout: Data
    }

    /// Exit status reported when the tool was stopped after its timeout.
    static let timedOutStatus: Int32 = -1

    /// `security` exits with the low byte of the `OSStatus` it got (errSecItemNotFound → 44).
    static func exitStatus(_ status: OSStatus) -> Int32 { Int32(UInt32(bitPattern: status) & 0xFF) }

    static func run(_ path: String, arguments: [String], timeout: TimeInterval) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ProviderError.unexpectedResponse("could not run security")
        }
        // A prompt would keep the tool (and its output) open: stop it after the timeout.
        let watchdog = Watchdog(process)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog.item)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.item.cancel()
        if watchdog.fired { return Output(status: timedOutStatus, stdout: Data()) }
        return Output(status: process.terminationStatus, stdout: data)
    }

    private final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private var _fired = false
        private let process: Process
        private(set) var item: DispatchWorkItem!

        init(_ process: Process) {
            self.process = process
            item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                lock.withLock { _fired = true }
                process.terminate()
            }
        }

        var fired: Bool { lock.withLock { _fired } }
    }
}

private extension Data {
    init?(hex: String) {
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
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
