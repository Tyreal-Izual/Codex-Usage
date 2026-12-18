**English** | [简体中文](README.zh-CN.md)

# Usage for Mac

A native SwiftUI dashboard for Codex and Claude Code limits, tokens, models and
sessions, with Isambard status and Codex Radar. **macOS 14.4+ only.**

## Download

[Download Usage for Apple silicon](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest/download/Usage-macOS-arm64.zip) · [Release notes and SHA-256](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest)

Requires an Apple silicon Mac running macOS 14.4 or later. Unzip the download, move **Usage.app** into **Applications**, then open it. One app covers this Mac, your SSH hosts, Codex and Claude Code. Python is included. On macOS 26 and later, the window toolbar uses the system’s Liquid Glass appearance.

The download is ad-hoc signed and has not been notarized by Apple. macOS may ask for approval on first launch. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

For a local build from source, see the [build instructions](docs/development.md#build-and-checks).

## Use

Overview order: **Limits → Isambard → Models → Codex Reset Credits → Radar**.
Codex and Claude limits occupy separate rows; model cards sit side by side when
space permits. Compact cards show reset countdowns, expandable service details and
credit-expiry hints. Headers wrap as needed, and changed numbers briefly highlight.
Select **Planned maintenance** in the Isambard panel to read the schedule in the app.

**Reading the quota bars.** The colored bar shows remaining quota. The white line
shows the fraction of time left until reset. If the bar extends past the line,
you’re using quota more slowly than a steady pace. If it falls short, you’re using
it faster. The line moves left every 30 seconds without extra network requests.

- **Settings (`⌘,`)**: sources, English/Chinese, refresh interval and history rows.
- **Back to limits**: align Codex limits with the top; startup does this once after
  loading. Later refreshes preserve your scroll position.
- **Refresh (`⌘R`)**: immediately check all enabled sources, including Radar and configured Claude Code `/usage`. Automatic polling keeps its existing cache intervals.
  **Reconnect** appears after a request waits 12 seconds (excluding system sleep), or immediately after a disconnect.
- **Export**: save the current reports, update times and errors as JSON.
- **Menu bar**: remaining quota with its window; falls back to weekly when needed.
  Closing the window keeps the app running; `⌘Q` quits.

Codex and Claude work independently. Local history needs no capture installation.
Online Codex limits require an existing sign-in; Claude subscription limits need
the optional [capture setup](docs/claude-setup.md).
Use Settings → Check setup / Reconnect collectors for diagnostics.

## Track Codex and Claude Code on SSH hosts

In **Settings → SSH hosts**, add an SSH alias such as `devbox` or `user@host`. First verify the host key and set up noninteractive SSH authentication with a key or agent. The host needs Python 3.7+.

- On Windows hosts using PowerShell, Usage looks for Python on PATH and in `anaconda3` or `miniconda3` under the user profile if `python3` opens the Microsoft Store.
- For a PC on your LAN, allow **Usage** in **System Settings → Privacy & Security → Local Network** on your Mac.

In **Settings → SSH hosts → Show usage for**, choose all hosts (the default), this Mac or one SSH host. Codex and Claude share this selection across their overview cards and detail pages. Each Models card displays local usage plus the additional SSH usage on the right, with the full deduplicated total below. Codex merges thread counters by ID. Claude merges request snapshots before aggregating input, output, cache-write and cache-read tokens. Its quota windows still come from the local account snapshot.
The collector parses changed files on each remote host and keeps the last successful snapshot for offline use. Press `⌘R` to retry immediately.

For Codex CLI JSON output, run `python3 codex_usage.py host-usage --host devbox`. Repeat `--host` for multiple machines.

## Reference

- [Development, configuration and checks](docs/development.md) · [Data scope](docs/development.md#data-boundaries)
- [Radar rules](docs/radar.md) · [Privacy](docs/privacy.md)
- [Legacy CLI](README_OLD.md) · [Legacy web API](WEB_DASHBOARD.md)

The Codex collector derives from [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage).
Frederick Zou independently maintains the native app and additional integrations.
The [MIT license](LICENCE) retains both copyright notices. This is not an official
OpenAI or Anthropic app.
