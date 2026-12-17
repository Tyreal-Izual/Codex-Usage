# Development and configuration

[Quick start](../README.md) · [中文快速开始](../README.zh-CN.md)

## Architecture

| Path | Responsibility |
| --- | --- |
| `macOS/Sources/UsageMac/` | SwiftUI scenes, layouts/theme, observable state, limit presentation and helper client |
| `native_backend.py` | Private JSON-lines dispatcher: request IDs and one active collection per report |
| `usage_reports.py`, `usage_sources.py`, `usage_common.py` | Report composition, source caches, paths, atomic writes and verified TLS |
| `codex_usage.py`, `claude_usage.py` | CLI entry points, local and online collectors, token aggregation and export |
| `codex_terminal.py` | Codex text reports, terminal formatting, interactive menu helpers and field previews |
| `codex_session_usage.py`, `claude_session_usage.py` | Transcript parsers shared by local collection and standalone SSH workers |
| `ssh_usage.py`, `codex_host_usage.py`, `claude_host_usage.py` | Incremental SSH snapshots, per-host aggregation and cross-host deduplication |
| `codex_radar.py`, `isambard_status.py` | Public-source collection and disk caches |
| `claude_usage_statusline.py`, `claude_usage_refresher.py` | Optional Claude snapshot capture and scheduling |
| `scripts/` | App packaging, icon generation and bundle verification |
| `codex_claude_usage_web.py`, `static/`, `templates/` | Retained web interface; excluded from the native app's UI resources |

The Codex menu, direct commands and exports use the same report collection path.
Only text output and online CSV field previews load the terminal module. The quick
summary fetches reset credits, rate limits and the profile. Full online reports
also fetch daily usage and credit events.

SwiftUI communicates with a persistent Python helper over stdin/stdout.
The file handler decodes replies off the main thread. The main actor accepts
results only for the current connection and request. `AppDelegate` owns the model and starts collection even
without an open window. Preferences live in UserDefaults. Request IDs, `days` and
`top` are JSON integers.

- **Settings and replies:** source changes invalidate pending replies. The client keeps
  one active collection and only the latest waiting replacement per report. Cancellation
  or timeout leaves the helper's slot occupied until the reply arrives. Reconnecting
  clears both slots. Settings changes in one main-actor turn share a configuration
  request. Polls wait for acknowledgement. A successful change refreshes affected
  reports and interrupted requests. A rejected configuration disconnects the helper
  so polling cannot silently continue with the old host list.
- **Deadlines:** reports have 120 seconds, control requests/probes 15 seconds. Reconnect
  appears after 12 seconds of waiting or immediately after disconnection. After a report
  timeout it remains until a later result or cancellation. Timers include client queue
  waits but exclude system sleep (`SuspendingClock`).
- **Recovery:** a report timeout fails that request and starts one shared `hello` probe.
  A healthy reply preserves the connection; failed probes, control timeouts, EOF, process exit or
  malformed replies close the session and fail pending requests. Intentional stop is silent.
- **Isolation:** the helper admits one collection per report and has capacity for all
  ten report types. Duplicates are rejected before submission; late results can fill
  the cache. Control requests and automatic Radar reads bypass the pool. A manual
  Radar fetch has a reserved report slot and the normal report timeout. It can
  join the independent Radar worker when a scheduled fetch is already running.
- **Capture:** the optional Claude refresher drains stdout/stderr while the CLI runs,
  with bounded cleanup after timeout.

## Configuration

| Variable | Purpose / default |
| --- | --- |
| `CODEX_HOME` | Codex state: `~/.codex` |
| `CLAUDE_CONFIG_DIR`, `CLAUDE_BIN` | Claude state (`~/.claude`) and optional executable override |
| `CLAUDE_USAGE_SNAPSHOT` | Limit snapshot: `~/.claude/usage-dashboard.json` |
| `CLAUDE_USAGE_STALE_SECONDS` | Snapshot stale threshold: 900 seconds, minimum 60 |
| `CLAUDE_USAGE_PROJECT_DIR` | Trusted project for the optional refresher |
| `CODEX_USAGE_CACHE_DIR` | Public snapshots and private SSH usage metadata in `~/Library/Caches/codex-usage` |
| `CODEX_USAGE_EXPORT_DIR` | CLI exports: `~/Downloads/codex-usage`; App exports use the save dialog |
| `SSL_CERT_FILE` | Custom CA bundle; otherwise macOS `/etc/ssl/cert.pem` is used |
| `OPENAI_ADMIN_KEY` | Optional organization usage/cost API; not needed for subscriptions |

Finder does not inherit shell variables. To use a custom environment, launch
`dist/Usage.app/Contents/MacOS/UsageMac` from that configured shell. Without saved
preferences, local sources are auto-detected and Isambard/Radar are enabled.

The app’s Refresh button, menu command and ⌘R bypass the caches below and
request all enabled reports, including configured SSH hosts. Claude limits use
the [configured /usage capture](claude-setup.md) before the snapshot is read.
Unchanged transcript files still reuse parsed metadata.

| Source | Automatic cache / refresh |
| --- | --- |
| Codex local | 5 seconds; unchanged transcripts reuse parsed metadata |
| Codex online, Reset Credits, Admin API | 60 seconds |
| Claude | 15 seconds; limits read the captured snapshot |
| Isambard | 30 seconds over a five-minute disk cache |
| Radar | Independent four-hour worker; [retry and validation rules](radar.md) |

Changing the refresh preference reschedules polling immediately; upstream cache expiry
is independent. History rows
limit local daily tables; local totals remain historical. Admin API uses the same
value as its lookback in days. Limit countdowns and snapshot age update without a
fetch. Missing values, false and zero stay distinct.
History-size edits coalesce for 300 ms and refresh local, configured SSH and enabled
Admin reports. Local Codex and Claude reports reuse the same cached snapshot for
different row limits within the source TTL. Slicing daily rows leaves the original
snapshot intact. Admin cache keys include the requested lookback.
Reset credits prioritize active entries by expiry and highlight those due within
seven days. Counts remain server-reported; expiry cues follow the Mac's clock.
Changed limit percentages, model counts/tokens/shares, server credit counts/balance and
Radar scores highlight for four seconds. Initial data and clock ticks do not flash;
Reduce Motion disables the pulse.

## Build and checks

Building from source requires full Xcode 15.3+ and Python 3.10+. Quit Usage before rebuilding or starting demo mode. Open `macOS/Package.swift` in Xcode for development, or run `./scripts/build_macos.sh --development` to build against the checkout’s Python.
Run checks from the checkout root:

```sh
python3 -B -m unittest discover -v
source scripts/xcode_env.sh
xcrun swift test --package-path macOS --scratch-path .build/swift
./scripts/build_macos.sh
python3 -B scripts/check_bundle.py dist/Usage.app
codesign --verify --deep --strict dist/Usage.app
open dist/Usage.app --args --demo
```

The packaged app uses the active Xcode macOS SDK for both compilation and linking. The build checks the main executable's Mach-O load command against that SDK and the minimum OS in `Info.plist`. For releases built with the macOS 27.2 SDK, repeat the check on the **extracted** release app with `python3 scripts/check_bundle.py /path/to/Usage.app --expect-sdk 27.2`. The expected deployment target is 14.4.

The single local app entry is `dist/Usage.app`. Settings select the machine scope inside that app.
For distribution, build in release mode, run the bundle checks above, and archive the app with its symlinks intact. For the Apple silicon release:

```sh
ditto -c -k --norsrc --noextattr --noacl --keepParent dist/Usage.app dist/Usage-macOS-arm64.zip
shasum -a 256 dist/Usage-macOS-arm64.zip
```

Publish the ZIP and its SHA-256 on [GitHub Releases](https://github.com/Tyreal-Izual/Codex-Usage/releases). Both READMEs use the stable asset name `Usage-macOS-arm64.zip`.
Development builds require the checkout and selected Python; release builds bundle
Python. Switching build modes replaces the helper directory completely. Native builds
and tests require full Xcode; standalone Command Line Tools lack the SwiftUI macro
plugins. `scripts/xcode_env.sh` selects Xcode and exports `DEVELOPER_DIR`; set that
variable explicitly for another Xcode installation.

CI runs Python 3.10/3.14 on Linux, macOS and Windows for the shared
collectors and legacy web/CLI. Swift tests and app packaging run only on macOS. Python tests require
loopback access and Node; CI rejects skipped tests. TLS tests use a public, untrusted
fixture certificate without requiring an external OpenSSL executable. Swift tests cover
process failures, reconnect races, targeted history refresh, exports and presentation.
The bundle check uses temporary data and no external service by default. Add
`--https` to check public HTTPS without credentials. Certificate verification stays enabled.

For a built app, `Contents/Resources/helper/usage-helper --check` inspects setup,
`--check-tls` checks CA loading offline, and `--check-https` probes public endpoints.
Demo mode reads no account files, starts no helper and saves no preferences.
UI checks should cover both languages, resizing, keyboard access, source switches,
export and quit cleanup. The first downloadable build uses ad-hoc signing. Its release notes identify the architecture and notarization status.

## Memory checks

Measure repeated Codex scans against a trusted local Git revision with synthetic
session files. The benchmark checks output equality and reports the median of
seven warm scans. It measures peak Python allocations in a separate pass.

```sh
python3 -B scripts/benchmark_memory.py --codex-files 3000 --baseline-ref 00773a2
```

Compare Claude aggregation and cache allocations against the pre-optimization commit,
then build both SwiftUI replay apps with the same options.

```sh
python3 -B scripts/benchmark_memory.py --baseline-ref 4e6ef98
source scripts/xcode_env.sh
python3 -B scripts/benchmark_memory.py --ui-bundle .build/MemoryBefore.app --ui-baseline-ref 4e6ef98
python3 -B scripts/benchmark_memory.py --ui-bundle .build/MemoryAfter.app
```

Open each replay app separately. It refreshes synthetic reports, saves memory samples
beside the bundle and quits. Add `--changing-values --delay-ms 1000` to both builds to
exercise highlights. Assess multi-day growth separately on a running app.

## Data boundaries

Codex daily totals are grouped by session start date, not per-event consumption.
Session totals use JSONL logs; model totals use SQLite threads and can differ.
Local SQLite model lists show the top 20 entries. The share bars and table percentages use those displayed rows.

The overview and Codex detail pages share the scope saved in Settings. It defaults to all hosts and returns to that default when the selected SSH host is removed. The model overview shows the abbreviated local and additional SSH counts at the right of the combined header. The Tokens Used row below shows the full scoped count, including SQLite threads outside the local top-model display limit. The all-host model card keeps the local SQLite thread history and merges remote JSONL counters by thread UUID, retaining the larger cumulative count on overlap. If there is no usable thread database with identities, it falls back to session-log model totals. The separate token history, daily rows and host status counts are based on available session logs. The local and combined token history apply the same UUID deduplication to copied logs.
The overview shows the last successful SSH sync for the selected host. All hosts shows the newest timestamp among local thread activity (or local log usage in log-only mode) and successful SSH syncs. Failed attempts keep the previous sync time.
The Codex SSH worker scans `$CODEX_HOME/sessions` (default `~/.codex/sessions`) using Python 3.7+ and the standard library. Automatic SSH reads are cached per host for 60 seconds. Each file contributes its last recorded cumulative usage. When a UUID appears on several hosts, the snapshot with the newest usage event wins, with total tokens breaking ties. Legacy files without a recoverable UUID use a host-specific file identity. A host without a successful snapshot is marked unavailable and excluded from the combined total.

The independent `claude-host-usage` report uses the same selected SSH hosts and noninteractive transport. The low-priority Python worker scans `$CLAUDE_CONFIG_DIR/projects` (default `~/.claude/projects`). Each changed file returns hashed request identities, timestamps, models and the four usage counters. The collector scopes ambiguous legacy keys to their original host and file when both IDs and a reliable session/timestamp pair are missing. Daily rows use the request timestamp in the dashboard’s local time zone. Offline data comes from the last successful per-host Claude snapshot.

Claude counts each message/request identity once across files, retaining the snapshot
with the greatest total usage (latest timestamp breaks ties). Counters from duplicate
snapshots are not added together. Project grouping uses complete paths. File caches
track identity/change time as well as size/mtime; failed reads are retried, not cached.
