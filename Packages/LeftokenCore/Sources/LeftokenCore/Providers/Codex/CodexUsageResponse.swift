import Foundation

/// Response of `GET https://chatgpt.com/backend-api/wham/usage` (the data behind Codex's `/status`).
///
/// Only the plan and the two rate-limit windows are decoded. Windows are identified by length,
/// not position: `primary_window` is usually 5 hours and `secondary_window` a week, but plans
/// with a single window exist.
struct CodexUsageResponse: Decodable, Equatable {
    struct Window: Decodable, Equatable {
        let usedPercent: Double?
        /// Unix seconds.
        let resetAt: Double?
        /// Some responses carry a relative value instead.
        let resetAfterSeconds: Double?
        let limitWindowSeconds: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case resetAt = "reset_at"
            case resetAfterSeconds = "reset_after_seconds"
            case limitWindowSeconds = "limit_window_seconds"
        }

        func resetDate(fetchedAt: Date) -> Date? {
            if let resetAt { return Date(timeIntervalSince1970: resetAt) }
            if let resetAfterSeconds { return fetchedAt.addingTimeInterval(resetAfterSeconds) }
            return nil
        }

        /// 5 h → fiveHour, 24 h → daily, 7 d → weekly; nil if the length is missing or unusual.
        var kind: WindowKind? {
            guard let seconds = limitWindowSeconds else { return nil }
            switch Int(seconds.rounded()) {
            case 5 * 3600: return .fiveHour
            case 24 * 3600: return .daily
            case 7 * 24 * 3600: return .weekly
            default: return nil
            }
        }
    }

    struct RateLimit: Decodable, Equatable {
        let primaryWindow: Window?
        let secondaryWindow: Window?

        enum CodingKeys: String, CodingKey {
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            primaryWindow = try? container.decodeIfPresent(Window.self, forKey: .primaryWindow)
            secondaryWindow = try? container.decodeIfPresent(Window.self, forKey: .secondaryWindow)
        }
    }

    let planType: String?
    let rateLimit: RateLimit?

    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        planType = try? container.decodeIfPresent(String.self, forKey: .planType)
        rateLimit = try? container.decodeIfPresent(RateLimit.self, forKey: .rateLimit)
    }

    static func decode(_ data: Data) throws -> CodexUsageResponse {
        do {
            return try JSONDecoder().decode(CodexUsageResponse.self, from: data)
        } catch {
            throw ProviderError.unexpectedResponse("Codex usage is not JSON")
        }
    }

    func snapshot(fetchedAt: Date) throws -> UsageSnapshot {
        let primary = rateLimit?.primaryWindow
        let secondary = rateLimit?.secondaryWindow
        var windows: [UsageWindow] = []
        // Unknown lengths fall back to position: primary = 5 hours, secondary = weekly.
        for (window, fallback) in [(primary, WindowKind.fiveHour), (secondary, .weekly)] {
            guard let window, let used = window.usedPercent else { continue }
            let kind = window.kind ?? fallback
            guard !windows.contains(where: { $0.kind == kind }) else { continue }
            windows.append(.used(used, kind: kind, resetsAt: window.resetDate(fetchedAt: fetchedAt)))
        }
        guard !windows.isEmpty else {
            throw ProviderError.unexpectedResponse("no rate-limit windows")
        }
        windows.sort { $0.kind.isShort && !$1.kind.isShort }
        return UsageSnapshot(provider: .codex, windows: windows, fetchedAt: fetchedAt,
                             planName: Self.planDisplayName(planType))
    }

    /// "plus" → "Plus", "prolite" → "Pro Lite", "free_workspace" → "Free Workspace".
    static func planDisplayName(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let special = ["prolite": "Pro Lite", "k12": "K12"]
        if let name = special[raw.lowercased()] { return name }
        return raw.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
