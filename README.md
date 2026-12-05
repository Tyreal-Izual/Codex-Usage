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

- **Settings (`⌘,`)**: sources, English/Chinese, refresh interval and history rows.
- **Back to limits**: align Codex limits with the top; startup does this once after
  loading. Later refreshes preserve your scroll position.
- **Refresh (`⌘R`)**: collect according to source caches; Radar syncs every four hours.
  **Reconnect** appears after a request waits 12 seconds (excluding system sleep), or immediately after a disconnect.
- **Export**: save the current reports, update times and errors as JSON.
- **Menu bar**: remaining quota with its window; falls back to weekly when needed.
  Closing the window keeps the app running; `⌘Q` quits.

Codex and Claude work independently. Local history needs no capture installation.
Online Codex limits require an existing sign-in; Claude subscription limits need
the optional [capture setup](docs/claude-setup.md).
Use Settings → Check setup / Reconnect collectors for diagnostics.

## Track Codex on SSH hosts

In **Settings → Codex SSH hosts**, add an SSH config alias or `user@host`. The host needs a verified SSH host key, noninteractive key or agent authentication and Python 3.7+ available as `python3` on the remote command path.
In **Settings → Codex SSH hosts → Show usage for**, choose all hosts (the default), this Mac or one SSH host. The app remembers the selection for both the overview and the Codex detail page. The all-host Codex Models header shows local usage plus the additional SSH usage on the right. The row below shows the full token count for the selected scope. The combined model breakdown retains local database history and merges remote counts by thread ID. Token history and daily rows come from the available session logs. All hosts merges sessions by ID and groups daily totals by session start date. Offline hosts retain their last successful snapshot and sync time. After the first scan, the collector parses only changed files. Press `⌘R` to retry immediately.

For JSON output, run `python3 codex_usage.py host-usage --host devbox`. Repeat `--host` for multiple machines.

## Reference

- [Development, configuration and checks](docs/development.md) · [Data scope](docs/development.md#data-boundaries)
- [Radar rules](docs/radar.md) · [Privacy](docs/privacy.md)
- [Legacy CLI](README_OLD.md) · [Legacy web API](WEB_DASHBOARD.md)

The Codex collector derives from [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage).
Frederick Zou independently maintains the native app and additional integrations.
The [MIT license](LICENCE) retains both copyright notices. This is not an official
OpenAI or Anthropic app.
