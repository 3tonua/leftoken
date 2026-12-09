import Foundation

/// Codex CLI's ChatGPT sign-in from `auth.json`.
///
/// Read-only: Metrotoken never refreshes or rewrites it. Refreshing rotates the refresh token
/// and could sign Codex out; Codex refreshes it itself when it runs.
struct CodexCredentials: Sendable, Equatable {
    var accessToken: String
    var accountID: String?
    var expiresAt: Date?

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false } // unknown → let the server decide
        return now >= expiresAt
    }

    /// `{"auth_mode": "chatgpt", "OPENAI_API_KEY": null, "tokens": {"access_token", "id_token", "refresh_token", "account_id"}, "last_refresh"}`
    static func parse(_ data: Data) throws -> CodexCredentials {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.unexpectedResponse("unreadable Codex auth.json")
        }
        let tokens = json["tokens"] as? [String: Any]
        guard let accessToken = (tokens?["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !accessToken.isEmpty
        else {
            if let key = json["OPENAI_API_KEY"] as? String, !key.isEmpty {
                // API-key mode is billed per token; it has no 5-hour/weekly limits.
                throw ProviderError.notAuthenticated(hint: CodexProvider.apiKeyModeHint)
            }
            throw ProviderError.notAuthenticated(hint: CodexProvider.signInHint)
        }

        let storedAccountID = (tokens?["account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let idToken = tokens?["id_token"] as? String
        return CodexCredentials(
            accessToken: accessToken,
            accountID: storedAccountID ?? Self.accountID(fromJWTs: [idToken, accessToken]),
            expiresAt: JWTClaims.expiration(accessToken)
        )
    }

    /// Older auth files may lack `account_id`; the JWTs carry it as `chatgpt_account_id`.
    private static func accountID(fromJWTs tokens: [String?]) -> String? {
        for token in tokens.compactMap({ $0 }) {
            guard let claims = JWTClaims.payload(token) else { continue }
            if let id = claims["chatgpt_account_id"] as? String, !id.isEmpty { return id }
            if let auth = claims["https://api.openai.com/auth"] as? [String: Any],
               let id = auth["chatgpt_account_id"] as? String, !id.isEmpty { return id }
        }
        return nil
    }
}

/// Locates Codex's files: `$CODEX_HOME` or `~/.codex`.
struct CodexHome: Sendable {
    static let defaultBaseURL = "https://chatgpt.com/backend-api"

    var environment: [String: String] = ProcessInfo.processInfo.environment
    var homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser

    var directory: URL {
        if let custom = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    }

    func readCredentials() throws -> CodexCredentials {
        let url = directory.appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: url) else {
            throw ProviderError.notAuthenticated(hint: CodexProvider.signInHint)
        }
        return try CodexCredentials.parse(data)
    }

    /// Usage endpoint, honoring `chatgpt_base_url` in `config.toml` like Codex itself does.
    func usageURL() -> URL {
        let config = try? String(contentsOf: directory.appendingPathComponent("config.toml"), encoding: .utf8)
        return Self.usageURL(baseURL: config.flatMap(Self.chatGPTBaseURL(fromConfig:)))
    }

    static func usageURL(baseURL: String?) -> URL {
        var base = (baseURL?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultBaseURL
        while base.hasSuffix("/") { base.removeLast() }
        if (base.hasPrefix("https://chatgpt.com") || base.hasPrefix("https://chat.openai.com")),
           !base.contains("/backend-api") {
            base += "/backend-api"
        }
        // The ChatGPT backend serves `/wham/usage`; Codex-compatible proxies serve `/api/codex/usage`.
        let path = base.contains("/backend-api") ? "/wham/usage" : "/api/codex/usage"
        return URL(string: base + path) ?? URL(string: defaultBaseURL + "/wham/usage")!
    }

    /// Minimal TOML read of a top-level `chatgpt_base_url = "…"` (before any [table]).
    static func chatGPTBaseURL(fromConfig contents: String) -> String? {
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { return nil } // tables start; top-level keys are over
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "chatgpt_base_url" else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        return nil
    }
}
