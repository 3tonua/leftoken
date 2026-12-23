import Foundation
import Testing
@testable import LeftokenCore

@Suite struct ProviderDetectionTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("leftoken-detection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    private func detection(keychain: Bool = false, running: Bool = false) -> ProviderDetection {
        ProviderDetection(
            environment: [:],
            homeDirectory: home,
            claudeKeychainItemExists: { keychain },
            antigravityIsRunning: { running },
            applicationDirectories: [home.appendingPathComponent("Applications", isDirectory: true)]
        )
    }

    private func write(_ contents: String, to path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    @Test func nothingInstalled() {
        let results = detection().detectAll()
        #expect(results.map(\.id) == ProviderID.allCases)
        #expect(results.allSatisfy { !$0.isFound && $0.note != nil })
    }

    @Test func claudeFromKeychainItem() {
        #expect(detection(keychain: true).detect(.claude).isFound)
    }

    @Test func claudeFromCredentialsFile() throws {
        try write("{}", to: ".claude/.credentials.json")
        #expect(detection().detect(.claude).isFound)
    }

    @Test func codexSignedInWithChatGPT() throws {
        try write(#"{"tokens":{"access_token":"a.b.c","account_id":"acc"}}"#, to: ".codex/auth.json")
        #expect(detection().detect(.codex) == .init(id: .codex, isFound: true))
    }

    @Test func codexAPIKeyHasNoLimits() throws {
        try write(#"{"OPENAI_API_KEY":"sk-test","tokens":null}"#, to: ".codex/auth.json")
        let result = detection().detect(.codex)
        #expect(!result.isFound)
        #expect(result.note == CodexProvider.apiKeyModeHint)
    }

    @Test func antigravityInstalledButNotRunning() throws {
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("Applications/Antigravity.app"), withIntermediateDirectories: true
        )
        let result = detection().detect(.antigravity)
        #expect(result.isFound)
        #expect(result.note == AntigravityProvider.keepRunningNote)
    }

    @Test func antigravityRunning() {
        #expect(detection(running: true).detect(.antigravity) == .init(id: .antigravity, isFound: true))
    }
}

@Suite struct ProviderSelectionTests {
    @Test func firstLaunch() {
        #expect(!ProviderSelection(stored: nil).needsRecovery)
    }
    @Test func recoverInvalidSelection() {
        for stored in [[], ["obsolete"]] {
            let selection = ProviderSelection(stored: stored)
            #expect(selection.needsRecovery)
            #expect(!selection.ids.isEmpty)
        }
    }
    @Test func protectLastTool() {
        let selection = ProviderSelection(stored: ["claude", "claude", "unknown"])
        #expect(selection.ids == [.claude])
        #expect(!ProviderSelection.canDisable(.claude, in: selection.ids))
        #expect(ProviderSelection.canDisable(.claude, in: [.claude, .codex]))
    }
}
