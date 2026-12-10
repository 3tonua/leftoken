import Foundation

/// Response of `GET https://api.anthropic.com/api/oauth/usage`.
///
/// Only the windows the menu bar shows are decoded; the response carries more (per-model weekly
/// limits, extra usage) that may change without notice. Any window may be `null`
/// (e.g. plans without a 5-hour limit).
struct ClaudeUsageResponse: Decodable, Equatable {
    struct Window: Decodable, Equatable {
        /// Used share in percent, 0…100, rounded to an integer by the API.
        let utilization: Double?
        /// Same, with one decimal (seen since late 2026); preferred when present.
        let utilizationPrecise: Double?
        let resetsAt: String?

        enum CodingKeys: String, CodingKey {
            case utilization
            case utilizationPrecise = "utilization_precise"
            case resetsAt = "resets_at"
        }

        var usedPercent: Double? { utilizationPrecise ?? utilization }
    }

    let fiveHour: Window?
    let sevenDay: Window?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Tolerate unexpected shapes per window instead of failing the whole response.
        fiveHour = try? container.decodeIfPresent(Window.self, forKey: .fiveHour)
        sevenDay = try? container.decodeIfPresent(Window.self, forKey: .sevenDay)
    }

    static func decode(_ data: Data) throws -> ClaudeUsageResponse {
        do {
            return try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)
        } catch {
            throw ProviderError.unexpectedResponse("Claude usage is not JSON")
        }
    }

    func snapshot(planName: String?, fetchedAt: Date) throws -> UsageSnapshot {
        var windows: [UsageWindow] = []
        if let window = fiveHour, let used = window.usedPercent {
            windows.append(.used(used, kind: .fiveHour, resetsAt: window.resetsAt.flatMap(Self.parseDate)))
        }
        if let window = sevenDay, let used = window.usedPercent {
            windows.append(.used(used, kind: .weekly, resetsAt: window.resetsAt.flatMap(Self.parseDate)))
        }
        guard !windows.isEmpty else {
            throw ProviderError.unexpectedResponse("no five_hour or seven_day window")
        }
        return UsageSnapshot(provider: .claude, windows: windows, fetchedAt: fetchedAt, planName: planName)
    }

    /// ISO 8601 with or without fractional seconds, e.g. `2026-12-09T23:00:00.412+00:00`.
    static func parseDate(_ string: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let plain = Date.ISO8601FormatStyle()
        return (try? withFraction.parse(string)) ?? (try? plain.parse(string))
    }
}
