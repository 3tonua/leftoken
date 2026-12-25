import Foundation
import LeftokenCore

// Usage:
//   swift run leftoken-probe claude          # fetch and print the parsed snapshot
//   swift run leftoken-probe claude --shape  # print the raw response structure with
//                                              # numbers/dates kept and other strings masked
//   swift run leftoken-probe antigravity [--gemini] [--shape [--status]]
// Tokens are never printed.

let args = CommandLine.arguments.dropFirst()
guard let name = args.first, let id = ProviderID(rawValue: name) else {
    print("usage: leftoken-probe <\(ProviderID.allCases.map(\.rawValue).joined(separator: "|"))> [--shape]")
    exit(2)
}

/// Labels that are safe to show (no identities or secrets) and needed to map quotas.
let visibleKeys: Set<String> = ["bucketId", "window", "displayName", "name", "kind", "group", "severity", "plan_type", "planName"]

func describe(_ value: Any, indent: String = "", key: String? = nil) -> String {
    switch value {
    case let dict as [String: Any]:
        let inner = indent + "  "
        let lines = dict.keys.sorted().map { "\(inner)\($0): \(describe(dict[$0]!, indent: inner, key: $0))" }
        return "{\n" + lines.joined(separator: "\n") + "\n\(indent)}"
    case let array as [Any]:
        let inner = indent + "  "
        return "[\(array.count) items]\n" + array.enumerated()
            .map { "\(inner)[\($0.offset)] \(describe($0.element, indent: inner))" }.joined(separator: "\n")
    case let number as NSNumber:
        return "\(number)"
    case let string as String where key.map(visibleKeys.contains) == true:
        return "\"\(string)\""
    case let string as String:
        // Keep timestamps (useful for checking formats); mask everything else.
        return string.first?.isNumber == true && string.contains("T") ? "\"\(string)\"" : "<string \(string.count)>"
    case is NSNull:
        return "null"
    default:
        return "\(type(of: value))"
    }
}

do {
    if args.contains("--shape") {
        let (status, body) = switch id {
        case .claude: try await ClaudeProvider.fetchRawUsage()
        case .codex: try await CodexProvider.fetchRawUsage()
        case .grok: try await GrokProvider.fetchRawUsage()
        case .antigravity: try await AntigravityProvider.fetchRaw(
            args.contains("--status") ? "GetUserStatus" : "RetrieveUserQuotaSummary")
        }
        print("HTTP \(status)")
        if let json = try? JSONSerialization.jsonObject(with: body) {
            print(describe(json))
        } else {
            print("<\(body.count) bytes, not JSON>")
        }
    } else {
        let provider: any Provider = switch id {
        case .claude: ClaudeProvider()
        case .codex: CodexProvider()
        case .grok: GrokProvider()
        case .antigravity: AntigravityProvider(
            pool: args.contains("--gemini") ? .gemini : .claudeGPT)
        }
        let snapshot = try await provider.fetch(.user)
        print("\(id.displayName)\(snapshot.planName.map { " (\($0))" } ?? "")")
        for window in snapshot.windows {
            let reset = window.resetsAt.map { "resets in \(TimeRemainingFormatter.string(until: $0)) (\($0.formatted(date: .abbreviated, time: .shortened)))" } ?? "no reset time"
            let pace = window.expectedRemainingPercent().map { String(format: ", expected %.0f%%", $0) } ?? ""
            print(String(format: "  %-7@ %5.1f%% left, %@%@", window.kind.displayName, window.remainingPercent, reset, pace))
        }
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
