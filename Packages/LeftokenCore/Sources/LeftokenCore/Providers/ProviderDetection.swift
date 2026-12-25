import Foundation
import Security

/// Whether a tool looks set up on this Mac, for the welcome window.
///
/// Never reads a token: the Keychain check asks only whether Claude Code's item exists (its attributes),
/// which macOS answers without the "allow access" prompt.
public struct ProviderDetection: Sendable {
    public struct Result: Sendable, Equatable {
        public var id: ProviderID
        /// Leftoken should be able to show limits (Antigravity: once the app is running).
        public var isFound: Bool
        /// What to do when it is not found, or a short note when it is.
        public var note: String?

        public init(id: ProviderID, isFound: Bool, note: String? = nil) {
            self.id = id
            self.isFound = isFound
            self.note = note
        }
    }

    public var environment: [String: String]
    public var homeDirectory: URL
    var claudeKeychainItemExists: @Sendable () -> Bool
    var antigravityIsRunning: @Sendable () -> Bool
    var applicationDirectories: [URL]

    public init() {
        environment = ProcessInfo.processInfo.environment
        homeDirectory = FileManager.default.homeDirectoryForCurrentUser
        claudeKeychainItemExists = Self.keychainItemExists
        antigravityIsRunning = { (try? AntigravityServer.locate()) != nil }
        applicationDirectories = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    init(
        environment: [String: String],
        homeDirectory: URL,
        claudeKeychainItemExists: @escaping @Sendable () -> Bool,
        antigravityIsRunning: @escaping @Sendable () -> Bool,
        applicationDirectories: [URL]
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.claudeKeychainItemExists = claudeKeychainItemExists
        self.antigravityIsRunning = antigravityIsRunning
        self.applicationDirectories = applicationDirectories
    }

    public func detectAll() -> [Result] {
        ProviderID.allCases.map(detect)
    }

    public func detect(_ id: ProviderID) -> Result {
        switch id {
        case .claude: claude()
        case .codex: codex()
        case .grok:
            grok()
        case .antigravity: antigravity()
        }
    }

    // MARK: - Tools

    private func claude() -> Result {
        let reader = ClaudeCredentialsReader(environment: environment, homeDirectory: homeDirectory)
        let found = FileManager.default.fileExists(atPath: reader.credentialsFileURL.path) || claudeKeychainItemExists()
        return Result(id: .claude, isFound: found, note: found ? nil : ClaudeProvider.signInHint)
    }

    private func grok() -> Result {
        let found = FileManager.default.fileExists(atPath: GrokProvider.authFile(in: homeDirectory).path)
        return Result(id: .grok, isFound: found, note: found ? nil : GrokProvider.signInHint)
    }

    private func codex() -> Result {
        let home = CodexHome(environment: environment, homeDirectory: homeDirectory)
        do {
            _ = try home.readCredentials()
            return Result(id: .codex, isFound: true)
        } catch ProviderError.notAuthenticated(let hint) {
            return Result(id: .codex, isFound: false, note: hint)
        } catch {
            return Result(id: .codex, isFound: false, note: CodexProvider.signInHint)
        }
    }

    private func antigravity() -> Result {
        if antigravityIsRunning() { return Result(id: .antigravity, isFound: true) }
        let installed = applicationDirectories.contains { directory in
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("\(AntigravityProvider.appName).app").path
            )
        }
        return installed
            ? Result(id: .antigravity, isFound: true, note: AntigravityProvider.keepRunningNote)
            : Result(id: .antigravity, isFound: false, note: AntigravityProvider.installHint)
    }

    /// Attributes only, no data: this does not trigger the Keychain access prompt.
    @Sendable static func keychainItemExists() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ClaudeCredentialsReader.keychainService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }
}
