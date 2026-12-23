# Leftoken

macOS menu bar app showing AI coding tool usage limits. Named Metrotoken until v0.1.0 (renamed Dec 2026). SwiftUI, macOS 14+, no Dock icon (LSUIElement).
Open source (MIT), portfolio project. Repo: github.com/3tonua/leftoken

> Your AI coding limits in the menu bar: 5-hour and weekly quotas for up to three tools at once, with a pace indicator.

## Why (vs. CodexBar)
- CodexBar shows only one provider in the menu bar; the user uses several.
- Can't see 5h and weekly limits at once; "5h 92%" text format is awkward.
- On a budget plan every percent matters; work is planned around 5-hour windows.

## Icon design (approved — don't change without asking)
- Up to 3 providers, one `NSStatusItem` each.
- Two-arc ring around the provider icon:
  - Top arc = 5h window, ~70% of the circle (SVG coords: 155° → 25° clockwise over the top).
  - Bottom arc = weekly window, ~30% (133° → 47° over the bottom).
  - ~2pt gap between arcs, round line caps.
- Fill = **remaining** %, left to right. Color by status: >50% green, 20–50% yellow, <20% red. Track is gray.
  Optional monochrome ring (setting, user-approved Dec 2026): fill in the icon's color, faint track, pace dot cut out
  with a transparent gap so it stays visible on the fill.
- White dot on bottom arc = expected remaining by elapsed time of the week (pace). Fill left of dot = burning faster than schedule.
  Computed from the weekly window's reset time; no history needed.
- Provider glyph in the center is monochrome (template image); only status uses color.
- Optional number mode (user-approved Dec 2026): no ring, just the glyph + remaining number, `%` sign optional.
  Setting picks the 5h or weekly window; with 5h, an optional "switch to weekly" threshold (5–20% left) shows the
  weekly number instead once it is that low and below the 5h one (`UsageSnapshot.numberWindow`). Tools lacking the
  chosen window show the one they have. The number takes the status color (or the icon color with monochrome
  "ring colors"). When the number switched to weekly by itself, a small "W" precedes it (not when weekly was chosen or
  is the tool's only window). Optional time until reset (setting, off by default): small type under the number
  ("2h14", "3d"; "W 3d" when switched), drawn into the image by `NumberLabel`. A weekly bar under the number was rejected: its width would vary with the digits.
- Click → SwiftUI popover with exact % and time until reset.
- Provider with a single window (weekly-only or daily-only) → one continuous arc.
- Constraints: menu bar height ~24pt, icon ~22pt; width matters on notched MacBooks.

## Data sources (all unofficial, may break → one adapter per provider)
Before implementing any adapter, verify current endpoints/response format against CodexBar sources
(github.com/steipete/CodexBar, MIT). If code is copied, keep its copyright notice.

- **Claude** ✅ implemented (`Providers/Claude/`, verified live Dec 2026):
  credentials from `$CLAUDE_CONFIG_DIR/.credentials.json` or `~/.claude/.credentials.json` if present, else
  login Keychain item `Claude Code-credentials` (JSON `claudeAiOauth{accessToken, expiresAt(ms), subscriptionType,
  rateLimitTier}`) → `GET https://api.anthropic.com/api/oauth/usage` with `anthropic-beta: oauth-2025-04-20`.
  Windows `five_hour` / `seven_day` (`utilization` int %, `utilization_precise` 1-decimal %, `resets_at` ISO 8601
  with microseconds); any may be `null`. Many other keys exist — ignore them.
  Keychain read (`ClaudeKeychainAccess`, setting, user-approved Dec 2026): default `.securityTool` runs
  `/usr/bin/security find-generic-password -s … -w` — Claude Code writes the item with `security add-generic-password -U`
  (checked in 2.1.346), so the tool stays on its ACL and never prompts, while renewal drops our app's "Always Allow".
  `.keychainAPI` = Security.framework with the prompt. Never refresh the token (would rotate Claude Code's refresh
  token) — expired → error. Cache credentials only in memory. Retry a cached 401 once with a changed, valid token.
  Wake-up: each fetch reads the item's modification date (attributes only, no prompt); a change since the last read
  lifts a `.keychainDenied` backoff and re-reads an expired token, otherwise an expired token isn't re-read.
  With `.keychainAPI`, only the first read after launch and `.user` fetches may prompt; other reads use
  `SecKeychainSetUserInteractionAllowed(false)` (`KeychainInteraction`; `kSecUseAuthenticationUIFail` does NOT stop
  file-keychain prompts) and fail as `.keychainDenied` → "click Refresh".
  Invalidate cached credentials when the file or Keychain source or modification date changes.
  429 → back off (Retry-After or 5 min) for automatic polls; manual refresh bypasses. Honest User-Agent works.
- **Codex** ✅ implemented (`Providers/Codex/`, verified live Dec 2026): `$CODEX_HOME/auth.json` or
  `~/.codex/auth.json` (`tokens.access_token`, `tokens.account_id`; expiry from the JWT `exp`; API-key mode has no
  plan limits) → `GET https://chatgpt.com/backend-api/wham/usage` with `ChatGPT-Account-Id` (base URL from
  `chatgpt_base_url` in `config.toml`; only HTTPS on `chatgpt.com` and `chat.openai.com` is supported, with no redirects or custom servers). `rate_limit.primary_window` /
  `secondary_window`: `used_percent` (int), `reset_at` (unix s), `reset_after_seconds`, `limit_window_seconds` —
  identify windows by length (18000 = 5h, 604800 = week), not position. `plan_type` → plan name.
  Same rules as Claude: never refresh/rewrite `auth.json`; 401/403 → "open Codex"; shared `FetchBackoff` for 429.
- **Antigravity** ✅ implemented (`Providers/Antigravity/`, verified live Dec 2026, apps 2.39 and 2.42):
  find the current user's `…/Antigravity.app/Contents/Resources/bin/language_server` (older: `language_server_macos_arm`)
  via libproc (`DarwinProcesses`, no ps/lsof). CSRF token: argv `--csrf_token`, else env
  `ANTIGRAVITY_SERVER_CSRF_TOKEN` (current builds; read via KERN_PROCARGS2). Try each listening TCP port:
  `POST {scheme}://127.0.0.1:{port}/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary`
  body `{"forceRefresh": false}`, headers `Connect-Protocol-Version: 1`, `X-Codeium-Csrf-Token`; remember the
  working scheme and port per PID. Try HTTPS first, then HTTP on ports where TLS failed (2.42).
  Never follow redirects. Self-signed cert is trusted for 127.0.0.1 only (`LocalhostTransport`). Response `response.groups[]`:
  "Gemini Models" (`gemini-5h`, `gemini-weekly`) and "Claude and GPT models" (`3p-5h`, `3p-weekly`), each bucket
  `remainingFraction` 0…1, `resetTime` (absent when untouched), `window` "5h"/"weekly". Pool setting picks the group.
  Plan name from `GetUserStatus` (optional). Not running → `.notRunning`, last data stays dimmed.
  Don't match Windsurf's similar server. **Never use Antigravity's OAuth client** (ToS / ban risk).
- Later: Gemini CLI (daily quota), Grok (weekly pool, no public API), Cursor / Copilot (monthly).

## Architecture
- Swift Package `LeftokenCore`:
  - Models: `UsageSnapshot` → windows (`kind`: fiveHour / weekly / daily, `remainingPercent`, `resetsAt`).
  - `protocol Provider { func fetch() async throws -> UsageSnapshot }`.
  - Adapters: Claude, Codex, Antigravity. Unit tests for response parsing (fixture JSON).
- App target: `NSStatusItem` per provider, ring rendered to `NSImage` via Core Graphics, SwiftUI popover, settings.
- Polling every 1–5 min (setting, default 3) + manual refresh; 429 → `FetchBackoff`; on error keep showing last data, dimmed.
  Also fetched: on popover open if the data is ≥2 min old and the last attempt >30 s ago (`.automatic`, so backoffs hold), and after wake /
  network reconnect (debounced restart of polling). Icons redraw every minute (clock-dependent).
  A 429 while the data is <10 min old is not an error (`ProviderState.quietlyRateLimitedUntil`): no banner,
  no dimming, just "next in …" in the popover footer.
- A window past its `resetsAt` is shown full (`UsageWindow.current(now:)`), even from stale data. Popover forecast:
  `UsageWindow.projection` = average rate since window start (resetsAt − duration), none in the first 5 %.

## Repository layout & commands
- `project.yml` — XcodeGen spec; `Leftoken.xcodeproj` is generated and gitignored.
- `App/` — app target: `StatusBar/` (StatusBarController, StatusItemController, RingRenderer, NumberLabel, ProviderFactory),
  `Popover/`, `Settings/` (AppSettings in UserDefaults, SettingsView).
- `Packages/LeftokenCore/` — models, `Provider` protocol, adapters (`Providers/`), `RingLayout` (pure arc math), `UsageStore`.
- Ring geometry/math lives in Core (`RingLayout`, tested); `RingRenderer` only draws it.
- `Provider.fetch(_ trigger:)`: `.automatic` (polling) may be skipped by backoffs; `.user` (Refresh button) always tries.
- Demo mode (`MockProvider` for every tool) is a Debug-only setting, off by default; release builds ignore it.
- Updates: Sparkle 2 (SPM) behind `App/Updates/Updater`, with no Sparkle windows for scheduled checks: quiet check at launch and
  daily + silent download, then "X is available" + Update in the popover and Settings; Update runs Sparkle's
  immediate-install handler (falls back to Sparkle's window if not downloaded yet). Feed: `appcast.xml` attached to
  each GitHub release (`SUFeedURL` = releases/latest/download/appcast.xml), written and EdDSA-signed by
  `release.sh`; private key in the login Keychain (back up with `generate_keys -x`), public key in project.yml.
  Bump `CURRENT_PROJECT_VERSION` every release (Sparkle compares it). Debug builds don't check automatically.
- Notifications (`App/Notifications/NotificationController`): low-limit alerts per window (thresholds 5/10/15/20%
  left, separate for short and weekly) decided by Core `LimitAlertTracker` (once per window, persisted in
  UserDefaults), plus optional reset reminders scheduled at `resetsAt` (`ResetReminder`; 5h and weekly, separate toggles, kept
  from the last known data even when stale; optionally only if ≤20% was left). The body tells what is left of the other
  limit. Early resets (`ResetReminder.early`) are found by comparing successive fetches; ignored across a plan or
  Antigravity pool change. Low-limit alerts: only fresh data. Demo data never notifies; permission is requested when a setting is turned on. Debug: `--test-notification` posts a sample.
- First launch: `App/Onboarding/` welcome window (tool detection via Core `ProviderDetection`, which never reads a
  token: Keychain check is attributes-only, so no prompt). Status items and polling start only after it closes, so
  the Keychain prompt (only with `.keychainAPI`) follows its explanation. `hasCompletedOnboarding` defaults to true for users with existing
  settings. Settings → Show Welcome… reopens it; Debug: `--show-welcome`.
- Ad-hoc signed debug builds get a new code signature on every build, so macOS asks for Keychain access again.
- Provider glyphs: sources in `Design/provider-icons/` (LobeHub Icons SVGs, wordmarks, webp tiles);
  `scripts/build-icons.sh` (needs `brew install librsvg`) generates `App/Resources/Assets.xcassets/ProviderIcons`.
  Never edit the generated image sets by hand. Mono = template PDF; color = PDF, or PNG @1–3x when the SVG
  uses filters (CoreSVG can't render blur). Assets are looked up by name (`claude`, `claude-color`).
- Logo per tool (setting, `ProviderLogo` in `ProviderFactory.swift`): Claude → Claude Code (`claude`) / Claude
  starburst (`claude-starburst`); Codex → Codex / OpenAI; Antigravity → Antigravity / Gemini. First = default.
  OpenAI has no color logo (LobeHub has none): with the color style it is drawn monochrome (`effectiveStyle`).
- Icon style setting: monochrome (follows menu bar) / dark / light / color — affects only the center glyph;
  ring colors mean status unless the separate "Ring colors: Monochrome" setting is on (then the ring uses the glyph's
  tint; the color logo falls back to the menu bar color).

```bash
xcodegen generate                                   # after adding/removing files or editing project.yml
scripts/build-icons.sh                              # after changing Design/provider-icons
swift scripts/build-app-icon.swift                  # regenerates App/Resources/AppIcon.icon (Icon Composer
                                                    # layers; Xcode derives the .icns for macOS 14–15). Don't edit by hand
scripts/release.sh [--no-upload]                    # version from project.yml; Developer ID (team 337NH89797), notarize
                                                    # (keychain profile "metrotoken"), dist/*.dmg + .zip + appcast.xml,
                                                    # draft GH release
scripts/bump-cask.sh [version]                      # after publishing: point 3tonua/homebrew-tap cask at the release zip
scripts/make-demo-gif.sh                            # README media: docs/demo.gif + docs/styles.png (needs ffmpeg);
                                                    # Debug app `--render-demo <dir>` (App/Demo, offscreen, fake data)
xcodebuild -project Leftoken.xcodeproj -scheme Leftoken build
cd Packages/LeftokenCore && swift test            # unit tests (Swift Testing), fixtures in Tests/…/Fixtures
cd Packages/LeftokenCore && swift run leftoken-probe <claude|codex|antigravity> [--shape]  # live fetch; --shape masks
                                                    # strings except known labels; antigravity: [--gemini] [--status]
```

## Privacy rule
Tokens are only read locally and used for the provider's own endpoint — never sent elsewhere, never stored.
State this explicitly in README.

## Roadmap
1. MVP: Claude, Codex, Antigravity.
2. ✅ README with GIF, signed/notarized release (v0.1.0, Dec 2026), Homebrew cask (`3tonua/tap`).

## Working agreements
- Communicate with the user in Russian; code, comments, commits and docs in English.
- Propose a plan and wait for approval before larger code changes.
