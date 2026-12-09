import MetrotokenCore

@MainActor
enum ProviderFactory {
    static func make(_ id: ProviderID, settings: AppSettings) -> any Provider {
        if settings.useDemoData { return MockProvider(id: id) }
        switch id {
        case .claude: return ClaudeProvider()
        case .codex: return CodexProvider()
        case .antigravity: return AntigravityProvider(pool: settings.antigravityPool)
        }
    }
}

extension ProviderID {
    /// Placeholder SF Symbols until proper monochrome glyphs are drawn.
    var symbolName: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "arrow.up.circle"
        }
    }
}
