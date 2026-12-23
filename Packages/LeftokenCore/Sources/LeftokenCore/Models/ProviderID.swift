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

/// Missing preferences are a first launch. An empty or obsolete selection needs recovery.
public struct ProviderSelection: Sendable {
    public let ids: [ProviderID]
    public let needsRecovery: Bool

    public init(stored: [String]?) {
        let valid = ProviderID.allCases.filter { stored?.contains($0.rawValue) == true }
        needsRecovery = stored != nil && valid.isEmpty
        ids = valid.isEmpty ? ProviderID.allCases : valid
    }

    public static func canDisable(_ id: ProviderID, in ids: [ProviderID]) -> Bool {
        ids.contains { $0 != id }
    }
}
