import Foundation

// Real adapters are not implemented yet. Before implementing each one, check the current
// endpoints and response format against CodexBar (github.com/steipete/CodexBar, MIT).

/// Claude Code OAuth token from Keychain → `GET https://api.anthropic.com/api/oauth/usage`
/// (`five_hour` / `seven_day`: `utilization`, `resets_at`). Ultra has no 5-hour window.
public struct ClaudeProvider: Provider {
    public let id = ProviderID.claude
    public init() {}
    public func fetch() async throws -> UsageSnapshot { throw ProviderError.notImplemented }
}

/// Codex CLI auth (`~/.codex/auth.json`) → ChatGPT backend rate limits:
/// primary (5-hour) / secondary (weekly), same data as `/status`.
public struct CodexProvider: Provider {
    public let id = ProviderID.codex
    public init() {}
    public func fetch() async throws -> UsageSnapshot { throw ProviderError.notImplemented }
}

/// Local Antigravity language server (`language_server_macos_arm`): port and `--csrf_token` from
/// process arguments → `POST https://127.0.0.1:{port}/exa.language_server_pb.LanguageServerService/GetUserStatus`.
/// Works only while Antigravity is running. Never use Antigravity's OAuth client.
public struct AntigravityProvider: Provider {
    public let id = ProviderID.antigravity
    public let pool: AntigravityPool
    public init(pool: AntigravityPool) { self.pool = pool }
    public func fetch() async throws -> UsageSnapshot { throw ProviderError.notImplemented }
}
