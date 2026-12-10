/// Identifies a supported AI tool.
public enum ProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    case claude
    case codex
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }
}

/// Antigravity keeps separate quota pools; the user picks which one the icon shows.
public enum AntigravityPool: String, CaseIterable, Codable, Sendable, Identifiable {
    case gemini
    case claudeGPT

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .claudeGPT: "Claude / GPT"
        }
    }
}
