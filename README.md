# Leftoken

Your AI coding limits in the menu bar: 5-hour and weekly quotas for up to three tools at once, with a pace indicator.
The name says what it shows: how much of your tokens is **left**. (Formerly Metrotoken.)

<p align="center"><img src="docs/demo.gif" width="660" alt="A working day in the menu bar: three Leftoken rings drain and reset, with Claude's popover open"></p>

Supports **Claude Code**, **Codex**, **Antigravity** and **Grok**. Choose up to three at once.

## Why

- **Several tools at once.** One icon per tool, up to three, side by side.
- **Both limits at a glance.** The 5-hour and weekly windows share one ring, so you don't have to click to see either.
- **Pace, not just percent.** A dot on the weekly arc shows where you should be if you spread the week evenly,
  so you can tell early whether this week's quota will last.

## Install

With [Homebrew](https://brew.sh), from the `3tonua/tap` tap:

```bash
brew trust 3tonua/tap
brew install 3tonua/tap/leftoken
```

Homebrew 7 and later load apps from third-party taps only after `brew trust` (skip that line on older versions).
Update later with `brew upgrade leftoken`.

Or download `Leftoken-<version>.dmg` from [Releases](https://github.com/3tonua/leftoken/releases/latest),
open it and drag Leftoken to Applications. The app is signed and notarized by Apple.
Requires macOS 14 or later, Apple silicon or Intel.

On first launch a welcome window shows which tools are signed in on this Mac, lets you pick the ones to show
and turn on **Open at login**. After that Leftoken lives in the
menu bar only (no Dock icon). It reads the sign-ins already on that Mac, so sign in to Claude Code and Codex there,
and keep Antigravity running to see its limits. To see the welcome window again, use **Show Welcome…** in Settings.

## How to read the icon

- **Top arc**: the 5-hour window. **Bottom arc**: the weekly window.
- The fill shows what is **left**, from left to right. Green means more than 50% left, yellow 20–50%, red under 20%.
- **White dot** on the weekly arc: how much should be left if you spread usage evenly across the week.
  If the fill stops left of the dot, you are spending faster than that.
- Tools with a single window show one continuous arc.
- Click an icon for exact percentages, reset times and a forecast of when your quota will run out.
  The lightning bolt and needle show recent usage. Hourly rates look back about 5 minutes
  (minimum 3 minutes), daily rates for weekly quotas about 2 hours (minimum 1 hour).
  Until enough samples arrive, **Avg** shows the average since the window began if its start is known.
  Forecasts use longer periods, about 30 minutes for hourly rates (minimum 15 minutes)
  and up to 24 hours for weekly quotas (minimum 3 hours). A forecast can remain visible while
  the needle is at zero. Hover over either reading to see its exact measurement period.
- Each chart shows remaining quota (0–100%) over the full window, from its start to reset.
  The dot marks the latest reading. The dashed line shows steady spending from 100% to 0% at reset.
  Green shading above the dashed line shows spare quota. Red shading below it shows excess spending.
  The horizontal axis shows local clock times for short windows and weekdays for weekly limits.
  Hover over the line to see the nearest reading's local time, remaining quota and difference
  from steady spending in percentage points (pp). A positive value means spare quota.
  Charts need fresh data, a known reset and two readings at different times. The line connects observations,
  so changes during sleep or offline periods may have happened anywhere between readings.
- **Budget** shows how fast you can spend the remaining quota until reset. It uses the same
  measurement time as the forecast and the adaptive dial. Green means within budget,
  yellow up to 25% over, red more than 25% over. Gray means no measured change or no budget yet.
  Rounded provider readings can hide small changes. After a gap of 10 minutes the hourly rate starts over.
- Once a window's reset time passes it shows as full, even before Leftoken has fetched new numbers.
<p align="center"><img src="docs/styles.png" width="536" alt="Display options on a dark and a light menu bar: status ring, color logos, monochrome ring, number with color logos, monochrome number, number with the time until reset, speedometer"></p>

- Three tools offer a choice of logos: Claude Code or Claude, Codex or OpenAI, Antigravity or Gemini.
- The tool logo in the center can be monochrome (following the menu bar, or forced dark or light) or in color. Set this in Settings.
- Choose **Number** in Settings → Appearance → Display mode to show the logo plus the % left (colored by
  status), with or without the % sign. Pick whether it shows the 5-hour or the weekly limit; with the 5-hour one,
  **Switch to weekly** can show the weekly limit instead once it drops to 5–20% left, marked with a small W.
  **Show time until reset** adds it in small type under the number.
- Choose **Speedometer** to see recent usage per hour or per day. The needle has nine positions.
  **Scale colors → Monochrome (match menu bar)** follows the menu bar independently of the logo.
  Hover for the measured rate, budget and scale maximum. Click to see both quotas.
  A dim dial without a needle is waiting for measurements. A full-color red dial without a needle
  means the limit is exhausted. On an error the last reading is dimmed.
  - **Automatic** puts an even pace at the center (20%/h for a 5-hour quota or about 14.3%/day
    for a weekly quota). The scale ends at 60%/h or about 42.9%/day.
  - **Adaptive** centers the needle on the remaining budget and falls back to Automatic without one.
    Both scales use steps of 0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2 and 3 times the center rate.
    Any measurable spending moves the needle at least one step.
  - **Custom** uses a linear scale with separate hourly and daily maximums from 5 to 100. Higher rates pin the needle
    at the right edge. If a tool has only one window, the dial uses that window and its corresponding scale.
- Prefer a quieter look? Set **Ring colors** to Monochrome: the arcs take the logo's color (for example, white),
  and the fill alone shows what is left.

## Updates

Leftoken checks for updates at launch and once a day in the background and downloads them quietly. When one is ready, the popover
and Settings show **Leftoken X is available** with an **Update** button that installs it and relaunches the app.
Turn off **Check for updates automatically** in Settings to check only with **Check Now**. Updates are signed and
come from this repository's GitHub releases. (Leftoken 0.2.0 and earlier have no updater; update those once by hand.)

## Notifications

In Settings → Notifications, pick when to be warned: when 5, 10, 15 or 20% of the **5-hour** limit is left, and
separately for the **weekly** limit. Each alert comes once per window and again only after the window resets.
You can also be notified when a used 5-hour or weekly window resets (separate switches), always or only if 20% or
less was left. The notification names the limit that reset and how much of the other one remains, and also comes
when a provider resets a limit ahead of time. Click a notification to open that tool's details.
macOS asks for permission the first time you turn one on.

## Privacy

Leftoken reads your existing sign-ins (for example, Claude Code's token in the Keychain or `~/.codex/auth.json`)
**only on your Mac**, and sends them only to that tool's own usage endpoint. It never stores your tokens and never sends them anywhere else.
Leftoken never writes credential files. For Grok, the installed CLI can renew its own sign-in as described below.

Leftoken keeps up to 35 minutes of short-window samples and 24 hours of weekly samples for speed and forecasts.
Charts keep readings for the current quota window (up to five hours, a day or a week).
Both histories use local preferences per tool and include percentages, timestamps, reset times, plan and quota pool.
Startup and automatic polling prune older
readings even for disabled tools. To keep accounts separate, Leftoken stores a salted fingerprint
derived from the local sign-in or the existing Antigravity status response. For Claude Code, it reads
the account and organization UUIDs from the local Claude configuration. No email address or raw
account identifier is saved. Without a stable identifier, measurements stay in memory for the session.
If an account lookup temporarily fails, Leftoken keeps verified history separate and resumes it
only after confirming the account. Missing windows retain their history until reset or expiry.
This history stays on your Mac and requires no extra requests.

As of 0.5.2, Codex requests only go to `https://chatgpt.com` or `https://chat.openai.com` at
`/backend-api/wham/usage`. Leftoken rejects redirects and custom servers. If you see **Unsupported Codex server**,
check the top-level `chatgpt_base_url` in Codex’s `config.toml`. Leftoken never edits that file.

Grok uses the personal Grok CLI sign-in in `~/.grok/auth.json` and only contacts
`https://cli-chat-proxy.grok.com/v1/billing?format=credits`, with redirects disabled.
If the token expires or billing returns 401 or 403, Leftoken runs `grok models` in the background
at most once every 10 minutes. This lists models without sending a prompt. The CLI handles renewal,
and Leftoken rereads the file before retrying billing with an updated token.
Automatic renewal requires a native or Universal Grok CLI. On Apple silicon, Leftoken skips
Intel-only binaries to avoid launching Rosetta. It also skips scripts and unrecognized executables.
If no compatible CLI is found, Leftoken can still read usage while the current sign-in is valid.
The single ring shows the weekly allowance shared by Grok and Grok Build. It excludes prepaid credits
and monthly additional spending. For a fresh unified week with matching active billing dates and no
reported usage fields, Leftoken interprets the omitted percentage as zero used.

Antigravity is read from the app's own local server on `127.0.0.1`, so it only updates while Antigravity is running.
Leftoken tries HTTPS first and supports local HTTP on versions such as 2.42 when TLS fails.
It never follows redirects for these requests or uses Antigravity's Google sign-in.

Claude Code keeps its token in the "Claude Code-credentials" Keychain item. By default Leftoken reads it the way
Claude Code itself does, with the system `security` tool, so there is no password prompt, also after Claude Code
renews its sign-in. If you'd rather have macOS ask, set **Settings → General → Claude Code sign-in** to
**Ask macOS for access** and choose **Always Allow** in the prompt (macOS asks again each time Claude Code renews its sign-in).

## Troubleshooting

Click the icon: when something is wrong, the popover says what and how to fix it. A dimmed icon means the numbers
are from the last successful update. Leftoken keeps checking, so fresh numbers return on their own once the cause
is fixed (or click Refresh).

- **Sign-in expired (Claude).** Claude Code renews its sign-in only while you use it, and Leftoken never renews it
  for you. Run `claude` in Terminal and send any message: Leftoken notices the renewed sign-in and updates by itself
  within a few minutes. Still failing? Run `/login` in Claude Code.
- **Sign-in expired (Codex).** Same idea: open Codex and send any message. Still failing? Run `codex login`.
- **Not signed in.** Sign in to the tool on this Mac (`claude`, or `codex login` with ChatGPT).
  A Codex API key has no plan limits to show.
- **Keychain access needed** (only with **Ask macOS for access**). Click Refresh and choose **Always Allow** in the
  macOS prompt. Claude Code rewrites its Keychain item when it renews its sign-in, which undoes an earlier Always Allow;
  Leftoken then waits for your click instead of showing the prompt by itself. The default setting avoids this.
- **Grok sign-in missing or expired.** If automatic renewal fails, run `grok login --oauth` in Terminal with your personal account,
  then click Refresh. Compare the weekly reading with [Grok Billing](https://grok.com/dashboard/billing).
- **Antigravity is not running.** Its limits come from the running app; open Antigravity.
- **No icons in the menu bar.** On a MacBook with a notch, macOS hides menu bar icons that don't fit beside it,
  without telling you. Make room: quit or hide other menu bar apps, or show fewer tools in Settings. ⌘-drag icons
  to reorder them; ones nearer the right edge stay visible longest. On macOS 26 and later, also check that
  Leftoken is allowed in System Settings → Menu Bar.

## Uninstall

With Homebrew, `brew uninstall --zap leftoken` quits the app, removes it and deletes its settings and caches.

By hand: quit Leftoken (the power button in the popover), move it from Applications to the Trash, and delete its
settings and caches: `~/Library/Preferences/com.3tonua.leftoken.plist`, `~/Library/Caches/com.3tonua.leftoken`,
`~/Library/HTTPStorages/com.3tonua.leftoken` and `~/Library/HTTPStorages/com.3tonua.leftoken.binarycookies`.
Leftoken never stores your tokens, so there is nothing else to clean up; the tools' own sign-ins stay as they were.

## Building

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
open Leftoken.xcodeproj
```

Unit tests: `cd Packages/LeftokenCore && swift test`.

Releases: `scripts/release.sh` builds a universal app signed with Developer ID, notarizes it, packages a DMG and a
zip into `dist/` and drafts a GitHub release (one-time setup is described at the top of the script).

The demo GIF and the styles image are rendered by the app's own drawing code with made-up usage:
`scripts/make-demo-gif.sh` (needs `brew install ffmpeg`) writes `docs/demo.gif` and `docs/styles.png`.

## Credits

Data-source research builds on [CodexBar](https://github.com/steipete/CodexBar) (MIT).
Tool logos come from [LobeHub Icons](https://github.com/lobehub/lobe-icons) (MIT). The logos are trademarks of their respective owners and appear here only to identify each tool.

## License

MIT, see [LICENSE](LICENSE).
