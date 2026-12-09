import Foundation

/// Response of the local `LanguageServerService/RetrieveUserQuotaSummary`.
///
/// Quotas come in groups (model families: Gemini, Claude/GPT), each with buckets such as a
/// 5-hour and a weekly limit. Shape seen in December 2026:
/// `{"response": {"groups": [{"displayName", "buckets": [{"bucketId", "displayName", "window",
/// "remainingFraction" | "remaining": {"remainingFraction"}, "resetTime", "disabled"}]}]}}`;
/// the payload may also sit under `summary` or at the root.
struct AntigravityQuotaSummary: Equatable {
    struct Bucket: Equatable {
        var id: String
        var name: String
        var window: String?
        var remainingFraction: Double?
        var resetTime: Date?
        var disabled: Bool
    }

    struct Group: Equatable {
        var name: String
        var buckets: [Bucket]
    }

    var groups: [Group]

    static func decode(_ data: Data) throws -> AntigravityQuotaSummary {
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else {
            throw ProviderError.unexpectedResponse("Antigravity quota summary is not JSON")
        }
        if let code = root.code, !code.isOK {
            throw ProviderError.unexpectedResponse("Antigravity error \(code.description)")
        }
        let groups = (root.response?.groups ?? root.summary?.groups ?? root.groups ?? []).compactMap { group -> Group? in
            let buckets = (group.buckets ?? []).compactMap { bucket -> Bucket? in
                guard let id = (bucket.bucketId ?? bucket.id)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
                    return nil
                }
                return Bucket(
                    id: id,
                    name: bucket.displayName ?? bucket.name ?? id,
                    window: bucket.window,
                    remainingFraction: bucket.remainingFraction ?? bucket.remaining?.remainingFraction,
                    resetTime: bucket.resetTime.flatMap(parseDate),
                    disabled: bucket.disabled ?? false
                )
            }
            guard !buckets.isEmpty else { return nil }
            return Group(name: group.displayName ?? group.name ?? "", buckets: buckets)
        }
        guard !groups.isEmpty else { throw ProviderError.unexpectedResponse("no Antigravity quota groups") }
        return AntigravityQuotaSummary(groups: groups)
    }

    /// The group for a pool: by bucket ids first (stable), then by group name.
    func group(for pool: AntigravityPool) -> Group? {
        groups.first { Self.pool(of: $0) == pool }
    }

    static func pool(of group: Group) -> AntigravityPool? {
        let ids = group.buckets.map { $0.id.lowercased() }
        if ids.contains(where: { $0.contains("gemini") }) { return .gemini }
        if ids.contains(where: { $0.contains("3p") || $0.contains("third-party") || $0.contains("third_party") }) {
            return .claudeGPT
        }
        let name = group.name.lowercased()
        if name.contains("gemini") { return .gemini }
        if name.contains("claude") || name.contains("gpt") { return .claudeGPT }
        return nil
    }

    /// 5-hour or weekly, from the explicit `window` or else the id/name ("…-5h", "…_weekly", "5-hour limit").
    static func kind(of bucket: Bucket) -> WindowKind? {
        let sources = bucket.window.map { [$0] } ?? [bucket.id, bucket.name]
        for source in sources {
            let text = source.lowercased().replacingOccurrences(of: "_", with: "-")
            if ["5h", "5-hour", "five-hour", "five hour", "session"].contains(where: { text == $0 || text.hasSuffix("-" + $0) || text.hasPrefix($0 + " ") || text.contains(" " + $0) }) {
                return .fiveHour
            }
            if text == "weekly" || text.hasSuffix("-weekly") || text.contains("weekly") || text.contains("7d") {
                return .weekly
            }
            if text == "daily" || text.hasSuffix("-daily") || text.contains("daily") {
                return .daily
            }
        }
        return nil
    }

    func snapshot(pool: AntigravityPool, planName: String?, fetchedAt: Date) throws -> UsageSnapshot {
        guard let group = group(for: pool) else {
            throw ProviderError.unexpectedResponse("no \(pool.displayName) quota in Antigravity")
        }
        var windows: [UsageWindow] = []
        for bucket in group.buckets where !bucket.disabled {
            guard let fraction = bucket.remainingFraction, let kind = Self.kind(of: bucket),
                  !windows.contains(where: { $0.kind == kind })
            else { continue }
            windows.append(UsageWindow(kind: kind, remainingPercent: fraction * 100, resetsAt: bucket.resetTime))
        }
        guard !windows.isEmpty else {
            throw ProviderError.unexpectedResponse("\(pool.displayName) quota has no known windows")
        }
        windows.sort { $0.kind.isShort && !$1.kind.isShort }
        return UsageSnapshot(provider: .antigravity, windows: windows, fetchedAt: fetchedAt, planName: planName)
    }

    static func parseDate(_ string: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
        if let date = try? Date.ISO8601FormatStyle().parse(string) { return date }
        return Double(string).map(Date.init(timeIntervalSince1970:))
    }

    // MARK: - Wire format

    private struct Root: Decodable {
        let code: Code?
        let response: Payload?
        let summary: Payload?
        let groups: [GroupPayload]?
    }

    private struct Payload: Decodable {
        let groups: [GroupPayload]?
    }

    private struct GroupPayload: Decodable {
        let displayName: String?
        let name: String?
        let buckets: [BucketPayload]?
    }

    private struct BucketPayload: Decodable {
        let bucketId: String?
        let id: String?
        let displayName: String?
        let name: String?
        let window: String?
        let disabled: Bool?
        let remainingFraction: Double?
        let remaining: Remaining?
        let resetTime: String?
    }

    /// `{"remainingFraction": x}` or a protobuf oneof `{"case": "remainingFraction", "value": x}`.
    private struct Remaining: Decodable {
        let remainingFraction: Double?

        enum CodingKeys: String, CodingKey { case remainingFraction, oneofCase = "case", value }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let fraction = try? container.decodeIfPresent(Double.self, forKey: .remainingFraction) {
                remainingFraction = fraction
            } else if (try? container.decodeIfPresent(String.self, forKey: .oneofCase)) == "remainingFraction" {
                remainingFraction = try? container.decodeIfPresent(Double.self, forKey: .value)
            } else {
                remainingFraction = nil
            }
        }
    }

    /// Connect error code: `0`, `"ok"` or an error name.
    private enum Code: Decodable, CustomStringConvertible {
        case int(Int), string(String)
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Int.self) { self = .int(value) } else { self = .string(try container.decode(String.self)) }
        }
        var isOK: Bool {
            switch self {
            case .int(let value): value == 0
            case .string(let value): ["ok", "success", "0"].contains(value.lowercased())
            }
        }
        var description: String {
            switch self {
            case .int(let value): "\(value)"
            case .string(let value): value
            }
        }
    }
}

/// Plan name from `GetUserStatus` (`userStatus.planStatus.planInfo` / `userStatus.userTier`). Optional.
enum AntigravityUserStatus {
    static func planName(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = root["userStatus"] as? [String: Any] else { return nil }
        let planInfo = (status["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        let candidates = ["planDisplayName", "displayName", "productName", "planName", "planShortName"]
            .compactMap { planInfo?[$0] as? String }
            + [((status["userTier"] as? [String: Any])?["name"] as? String)].compactMap { $0 }
        return candidates.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
}
