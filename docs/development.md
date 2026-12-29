# Development and configuration

[Quick start](../README.md) · [中文指南](../README.zh-CN.md) · [Build and checks](#build-and-checks) · [Data boundaries](#data-boundaries) · [Local meter](#local-meter) · [Privacy](privacy.md)

## Architecture

| Component | Responsibility |
| --- | --- |
| [UsageMac](../macOS/Sources/UsageMac/) | SwiftUI scenes, AppKit panels, settings and dashboard views |
| [DashboardModel](../macOS/Sources/UsageMac/DashboardModel.swift) and [CollectorClient](../macOS/Sources/UsageMac/CollectorClient.swift) | Report state, refresh scheduling, exports, pipe transport and recovery |
| [LocalMonitor](../macOS/Sources/UsageMac/LocalMonitor.swift) and [StatusMenuController](../macOS/Sources/UsageMac/StatusMenuController.swift) | Sampling demand, shared live readings, status item and panel lifecycle |
| [Python backend](../backend/README.md) | Native bridge, collectors, accounting, SSH workers, command-line tools and legacy web assets |
| [Scripts](../scripts/) | Packaging, icons, bundle checks and memory benchmarks |
| [Regression tests](../tests/) and [Swift tests](../macOS/Tests/UsageMacTests/) | Python, JavaScript, Swift and shared protocol fixtures |

Run commands from the checkout root. The Python entry points now live under `backend/`. Workers stay beside their parsers because the Mac app also ships their source for temporary, read-only SSH jobs. The legacy [web assets](../backend/web/) stay out of the native bundle.

### Request identity

A Claude message ID takes precedence over a provisional request ID. When both appear, link the request-only copy to one message. Distinct message IDs remain separate. Repeated final records keep the original completion day. For Codex, the thread and event ordinal link a copy lacking a response ID to its ID-bearing counterpart. Distinct explicit response IDs stay separate. Dashboard session summaries and request-based history use different grouping rules.

The v3 history cache is separate from the read-only v2 fallback. For a closed day, a full scan can replace a larger count only when the aggregate checksum of canonical and provisional keys matches the saved coverage. Incomplete scans and older caches without that evidence retain the larger count. The cache never contains individual request keys.

The API and simulation share the same run baseline. Pending contributions stay keyed by response until the window closes. A late link removes the provisional entry before grouping. After a frame leaves the collector the protocol only permits positive deltas. Within the two-minute eligibility window a correction contributes only positive growth over previously reported counters, with no extra request or performance sample. Intersecting tool and response intervals contribute once per agent, model and source, even across consecutive windows.

### Request lifecycle

`AppDelegate` owns the dashboard model and local monitor. Closing the dashboard keeps the app running. The active helper exchanges JSON lines over stdin and stdout. Request IDs, `days` and `top` are integers. The client decodes replies off the main thread. The main actor accepts only current requests on the current connection.

- **Configuration.** Source changes invalidate pending replies. Edits in a single main-actor turn share one configuration request. Polls wait for acknowledgment. A successful change refreshes affected and interrupted reports. Failed configuration disconnects the helper to prevent polling an outdated host list.
- **Concurrency.** The client keeps one active request and the latest pending replacement per report. Cancellation or timeout leaves the active slot occupied until a reply or disconnect. The helper rejects duplicate work before submission. Its pool has `len(REPORTS) + 5` workers, reserving capacity for manual Radar refresh, `mac-prices`, `mac-live`, `mac-quota` and `mac-history` alongside the ten shared report types. Control requests and automatic Radar snapshot reads bypass the pool.
- **Deadlines.** Reports and manual Radar refresh have 120 seconds. Control requests and probes have 15 seconds. Timers include queue waits and exclude system sleep. Reconnect appears after 12 seconds of waiting or immediately on disconnect. After timeout it remains available until a result or cancellation.
- **Recovery.** A report timeout triggers a shared `hello` probe. A healthy response preserves the session. Failed probes, control timeouts, EOF, process exit and malformed responses end it and fail pending work. Reconnecting clears both slots. Intentional stop is silent.
- **Other entry points.** The Codex CLI menu, direct commands and exports share report collection. Text output and online CSV field previews load the terminal module. The short summary fetches reset credits, rate limits and profile. Full online reports also fetch daily usage and credit events. The optional Claude refresher drains subprocess output and limits cleanup time.

## Configuration

On normal launch, [DefaultSettings](../macOS/Sources/UsageMac/DefaultSettings.swift) fills missing Mac preferences in UserDefaults. The initial dashboard interval is 15 seconds (3–300), with 30 daily rows (1–365). An existing source list, including an empty list, wins. Otherwise the first successful collector handshake selects detected Codex and Claude clients plus Radar, leaves Isambard off, and saves the result. This policy is specific to the Mac app. Demo mode skips setup and writes.

`settingsSchemaVersion` is independent of the release version. Unversioned installations keep their existing keys. The loaders for `localMeter.v1` and `neonCockpit.v1` fill missing options and recover invalid fields independently. The meter also migrates recognized legacy size/opacity pairs while keeping custom pairs. Bump the schema version when a change requires rewriting existing option records, including adding fields that should be saved before the user edits them. Keep public sharing, local simulation and preview selections session-only.

| Variable | Purpose and default |
| --- | --- |
| `CODEX_HOME` | Codex state under `~/.codex` |
| `CLAUDE_CONFIG_DIR`, `CLAUDE_BIN` | Claude state under `~/.claude` and an optional CLI override |
| `CLAUDE_USAGE_SNAPSHOT` | `usage-dashboard.json` in the selected Claude home |
| `CLAUDE_USAGE_STALE_SECONDS` | Snapshot age threshold of 900 seconds, minimum 60 |
| `CLAUDE_USAGE_PROJECT_DIR` | Trusted project for [optional capture](claude-setup.md) |
| `CODEX_USAGE_CACHE_DIR` | Public snapshots and private SSH caches, by default `~/Library/Caches/codex-usage` on macOS |
| `CODEX_USAGE_EXPORT_DIR` | CLI exports default to `~/Downloads/codex-usage`. App exports use a save dialog. |
| `SSL_CERT_FILE` | Optional CA bundle. The default macOS search starts at `/etc/ssl/cert.pem`. |
| `OPENAI_ADMIN_KEY` | Optional organization usage and cost reports |
| `USAGE_PYTHON` | Python executable for builds and source-based tests. Use an absolute path. |
| `USAGE_PROJECT_DIR` | Checkout root for a development executable without a bundled helper |
| `USAGE_DIST_DIR` | Output directory for the build script, default `dist/` |
| `DEVELOPER_DIR` | Optional full Xcode developer directory for [xcode_env.sh](../scripts/xcode_env.sh) |

Finder launches do not inherit an interactive shell's configuration. For custom environment variables, quit Usage and start `dist/Usage.app/Contents/MacOS/UsageMac` in the configured shell. A release build requires its bundled helper.

### Refresh behavior

`⌘R` requests enabled reports, including configured SSH hosts. It bypasses normal report caches, while unchanged files can still reuse parsed metadata. Configured native manual refresh can run Claude `/usage` before reading the snapshot. The independent live sampler follows [meter demand](#local-meter).

| Source | Automatic behavior |
| --- | --- |
| Codex local | 5-second cache |
| Codex online, reset credits and Admin API | 60-second caches |
| Claude | 15-second cache with limits from the saved snapshot |
| SSH usage | 60-second per-host cache and last successful snapshot |
| Isambard | 30-second cache over a five-minute disk cache |
| Radar | Four-hour worker with [separate retry rules](radar.md) |

Interval changes reschedule polling immediately. History edits coalesce for 300 ms and refresh local, configured SSH and enabled Admin reports. A daily row limit slices cached local history without changing totals. For the Admin API, this value controls the lookback and participates in the cache key.

Limit countdowns and snapshot ages update without fetching. Missing values, false and zero stay distinct. Active reset credits sort by expiry and highlight within seven days. Counts come from the service and expiry cues use the Mac clock. Changed limits, model numbers, credits and Radar scores highlight for four seconds. Initial data and clock ticks skip this feedback. Reduce Motion disables the pulse.

## Build and checks

The macOS CI job runs the Python collector with `USAGE_TEST_MODEL_WINDOWS` set to a temporary JSON file. Swift reads the same windows in batches of up to 16 models and writes signed and simulated reports to `USAGE_TEST_PUBLIC_FIXTURES`. [The validator](../scripts/check_report_schema.py) checks all 284 reports against the [pinned Agent Speed v1 schema](../tests/fixtures/report-schema-v1.json) under the [upstream MIT license](../macOS/ThirdParty/AgentSpeed.txt). Only these tests need `jsonschema`. The two-client fixture must have one request per client for every model. On a tag push, the workflow may reuse a successful main run of the exact commit. It always builds the tagged macOS app and verifies its helper and installer. Missing or unsuccessful results trigger the full matrix. Both price implementations use the [same UTC examples](../tests/fixtures/price-windows.json).

Run from the checkout root. Native builds target macOS 14.4. Use full Xcode with SwiftUI macro support and the macOS 15 SDK or newer to compile the availability-gated tab API. Open [Package.swift](../macOS/Package.swift) for Xcode development. Standalone Command Line Tools lack the required plugins. Python 3.10+ supports the shared collectors. Use **Python 3.14 for packaging** to include Zstandard support. CI runs the shared suite on Python 3.10 and 3.14 with Node 22.

### Regression tests

```sh
python3 -B -m unittest discover -v
source scripts/xcode_env.sh
export USAGE_PYTHON="$(command -v python3)"
xcrun swift test --package-path macOS --scratch-path .build/swift
```

Run one module with `python3 -B -m unittest tests.test_report_models`. Test discovery adds the collector directory to the import path. The Python suite includes JavaScript and local loopback tests. [CI](../.github/workflows/tests.yml) rejects skipped tests. Shared collectors and the legacy interfaces run on macOS, Linux and Windows. Swift tests and packaging run on macOS. TLS tests use an untrusted fixture certificate and need no external OpenSSL executable.

### Development build

Quit any running Usage instance before rebuilding or entering demo mode. Development builds reference the checkout and selected interpreter. Switching modes replaces the generated helper directory in the chosen output.

```sh
source scripts/xcode_env.sh
./scripts/build_macos.sh --development
python3 -B scripts/check_bundle.py dist/Usage.app --development
open dist/Usage.app --args --demo
```

### Self-contained build

Select a Python 3.14 environment first. The [build script](../scripts/build_macos.sh) creates a build environment and installs the [pinned packager](../scripts/requirements-build.txt). These examples use the default output directory.

```sh
source scripts/xcode_env.sh
export USAGE_PYTHON="$(command -v python3)"
SDK="$(xcrun --sdk macosx --show-sdk-version)"
./scripts/build_macos.sh
python3 -B scripts/check_bundle.py dist/Usage.app --expect-sdk "$SDK"
codesign --verify --deep --strict dist/Usage.app
```

The build checks the main executable’s Mach-O deployment target against [Info.plist](../macOS/Info.plist) and the selected SDK. The bundle check uses temporary fixtures and simulated SSH hosts. It also checks the bundled price table and the Ultrafast estimate without requesting a price update. It checks the private pipe, SQLite, capture, CLI export and concurrent local activity. Add `--https` only for public HTTPS probes without credentials.

For helper diagnostics, use `dist/Usage.app/Contents/Resources/helper/usage-helper` with `--check` for setup, `--check-tls` for offline CA validation or `--check-https` for public probes. Demo mode skips the helper and preserves preferences.

### Package and verify an Apple silicon release

Build on Apple silicon. Preserve symlinks and check the extracted app with the same SDK used to build it.

```sh
source scripts/xcode_env.sh
SDK="$(xcrun --sdk macosx --show-sdk-version)"
ZIP=dist/Usage-macOS-arm64.zip
ditto -c -k --norsrc --noextattr --noacl --keepParent dist/Usage.app "$ZIP"
(cd dist && shasum -a 256 Usage-macOS-arm64.zip > Usage-macOS-arm64.zip.sha256)
(cd dist && shasum -a 256 -c Usage-macOS-arm64.zip.sha256)
CHECK_DIR="$(mktemp -d)"
ditto -x -k "$ZIP" "$CHECK_DIR"
codesign --verify --deep --strict "$CHECK_DIR/Usage.app"
python3 -B scripts/check_bundle.py "$CHECK_DIR/Usage.app" --expect-sdk "$SDK"
```

Both READMEs use the stable [GitHub Releases](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases) asset name `Usage-macOS-arm64.zip`. Publish `Usage-macOS-arm64.zip.sha256` alongside it. Write the archive basename into the checksum file so verification works after downloading. Confirm the tag resolves to the tested commit and download both published assets to verify the checksum again. Release notes should identify the architecture, SHA-256, ad-hoc signature and notarization status. Include the application license and the bundled helper’s third-party notices.

### One-command installer

The [macOS installer](../install.sh) reads the stable ZIP and its adjacent checksum from GitHub Releases over HTTPS. The script on `main` can serve existing releases without repackaging the application. Keep both asset basenames, the application bundle identifier and the executable name stable. A pinned tag must match the embedded version. The checksum and ZIP share a distribution channel. The checksum detects inconsistent downloads, and the ad-hoc signature checks bundle integrity. Neither establishes an Apple-verified developer identity.

Run these checks on macOS after building the self-contained app.

```sh
/bin/sh -n install.sh
python3 -B scripts/check_installer.py dist/Usage.app
```

The [offline check](../scripts/check_installer.py) packages the signed app in a temporary directory. It substitutes downloads and launch actions in the test process. It covers fresh installation, repeat runs, paths with spaces, a pinned version, platform detection, invalid checksums, a busy app, name conflicts and recovery after a failed replacement. CI runs this check on the native Python 3.14 job.

To test the published assets without launching Usage or replacing your installed copy, run this from a checkout.

```sh
CHECK_DIR="$(mktemp -d)"
/bin/sh install.sh --dir "$CHECK_DIR" --no-launch
codesign --verify --deep --strict "$CHECK_DIR/Usage.app"
```

### In-app updates

[UpdateController](../macOS/Sources/UsageMac/UpdateController.swift) owns the six-hour timer and the manual check in About. Only packaged Apple silicon builds schedule checks. The [release parser](../macOS/Sources/UsageMac/UpdateRelease.swift) requires a newer numeric `vX.Y.Z` tag, one matching archive and one checksum file. Keep the bilingual `### English` and `### 简体中文` headings and bullet lists in the release notes for the inline summary.

[UpdateInstaller](../macOS/Sources/UsageMac/UpdateInstaller.swift) verifies the staged candidate in a private sibling directory. The app exits normally and the [one-shot helper](../macOS/Updater/main.swift) exchanges bundles on the same volume, keeping the original available while launching the replacement. The normal installer and updater share the installation lock. Code signing and the GitHub digest validate integrity within the existing release trust model.

On a Mac with a graphical session, exercise replacement, relaunch and rollback with temporary signed fixtures under a unique bundle ID. No public upload or personal app installation is involved.

```sh
source scripts/xcode_env.sh
python3 -B scripts/check_updater.py
```

### Repository rename

The repository moved from `Tyreal-Izual/Codex-Usage` to `Tyreal-Izual/MultiAgent-Usage` after v0.3.15. Keep the old name unused for redirects. Existing clones can run `git remote set-url origin git@github.com:Tyreal-Izual/MultiAgent-Usage.git`.

Versions v0.3.3–v0.3.14 require the old repository path in both asset URLs. Users on v0.3.14 or earlier should upgrade once using the installer or ZIP. From v0.3.15 the updater checks GitHub repository ID `1291404934`. Both assets must come from the same approved repository path with the expected tag and filenames. The app bundle ID, Keychain service, cache paths, executable and archive names remain unchanged.

### Release checklist

- Match the version and build in [Info.plist](../macOS/Info.plist), both READMEs and the [changelog](../CHANGELOG.md). Update the [report client fallback](../macOS/Sources/UsageMac/MockReport.swift) used outside the application bundle. Verify both paths report the same version.
- Build the tagged source in a clean directory. Include [model-prices.json](../backend/model-prices.json) and [third-party licenses](../macOS/ThirdParty/AgentSpeed.txt). Keep account data, user caches and signing credentials outside the archive.
- Run both test suites, verify the extracted bundle, and check the release digest. Use a new version tag for each public build.

### UI checks

Start with a fresh preferences domain. The status item must work before either window exists. Open Settings from its gear, close it, choose **Open Usage** and open Settings again. The Dock icon should remain until both windows close. Minimize a window and check that its Dock entry stays available. Quit with the dashboard open, relaunch, close it, quit and relaunch again. Check both fixed launch preferences and confirm that demo mode leaves the normal launch choice unchanged.

[Prices](../macOS/Sources/UsageMac/ModelPrices.swift) keeps its native table in a scrollable page with group boxes. A grouped SwiftUI Form can suppress wheel input on a nested Table even when the document is taller than the viewport. [ScrollingTests](../macOS/Tests/UsageMacTests/ScrollingTests.swift) sends wheel events directly to offscreen views and checks that their offsets change. It covers a short Prices page, a wide dashboard table and a long API request preview.

Check all three price tiers, a provider filter, no matches and clearing the filter. Scroll to the last row and back. In a short window, confirm that the update controls can be reached by scrolling outside the table.

The SwiftUI Settings scene uses ten native toolbar tabs. [SettingsFormObserver](../macOS/Sources/UsageMac/SettingsFormObserver.swift) measures the outer form, resizes from the top edge within the current screen and restores its scroll offset. Check dynamic sections, rapid switches, long panes and Reduce Motion.

- Use `--demo` for [screenshots](screenshots.md). Check both languages, keyboard access, dashboard resizing, source changes, close/reopen and quit cleanup. Test export separately with isolated fixtures.
- Check menu open, rapid dismissal, chart hover, weekday resets, agent pinning and both price entry points.
- In the [menu panel](../macOS/Sources/UsageMac/UsageMenu.swift), cycle through Meter only, Cockpit only, both and neither. Verify that the cockpit keeps its docking preference and Live range. At 366 pt both labels should fit in English and Chinese. At 302 pt check the icon buttons and tooltips.
- Use the in-memory transport in [ReportUploadTests](../macOS/Tests/UsageMacTests/ReportUploadTests.swift) to check the API indicator. Color tracks the active reporting run. Stop remains available while consent is active, including during retry delays. Check the icon, label and intervening space. Stopping must cancel retries. Clicking the inactive indicator must never start sharing.
- Test day and night, the 140 pt and 100% defaults, both source lights, hover, dragging, click-through recovery and independent fade/hide timers. Check all eight styles with the [meter settings](../macOS/Sources/UsageMac/OrbEditor.swift).
- Run the [profile tests](../macOS/Tests/UsageMacTests/OrbProfileTests.swift). In demo mode, split before Desktop is present, duplicate a meter and change its size. Confirm the original remains on its display and the menu total is independent of the meter count.
- Verify a unit click changes only that meter. A drag should save its position. A double-click should open the dashboard without changing units. Check that 64 pt dials hide secondary lines and the English and Chinese toolbars keep About visible.
- Preview all four intensities. Check rolling digits, lightning on a jump from 42 to 154 tok/s, quiet idle and Reduce Motion. Stop playback by switching settings pages or closing the window.
- Check all three cockpit sizes with one and both providers, rapid lead changes, a rate crossing 1k and a group with more children than available rows. Check idle, click-through and closing the preview with the panel off. Use only synthetic fixtures for reporting checks.
- Verify that a network-only view leaves a paused log reader paused, process sampling can be disabled and idle network rows disappear.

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

### Dashboard history and SSH

**Codex.** Local daily totals group sessions by start date. Token history reads JSONL session logs. Model totals use SQLite threads when available, so the two views can differ. Local model lists show up to 20 entries and calculate percentages from those displayed rows. The full scoped total includes threads outside the displayed set.

The shared scope in **Settings → Connections** defaults to All hosts. Removing the selected host restores that default. With no configured hosts the app uses local reports. For one host, the overview shows the last successful SSH sync. All hosts uses the newest available local activity or successful SSH timestamp. Failed attempts preserve the prior sync time. An unavailable host without a successful snapshot contributes no usage.

| Path | Merge rule |
| --- | --- |
| Codex token history | Each file contributes its last cumulative usage. For a repeated thread UUID, select the newest usage event, breaking ties by total tokens. Legacy files without a UUID have a host-specific file identity. |
| Codex combined model card | Keep local SQLite history and merge remote JSONL counters by thread UUID, taking the larger cumulative count on overlap. Fall back to session-log models if usable thread identities are unavailable. The header separates local and additional SSH totals. |
| Claude history | For each message/request identity, keep the record with the largest total usage, breaking ties by latest timestamp. Aggregate the winning input, output, cache-read and cache-write counters. Daily rows use the request timestamp in local time. Project grouping uses complete paths. |

SSH workers use Python 3.7+ and the standard library. The Codex worker scans `$CODEX_HOME/sessions` and caches automatic reads per host for 60 seconds. The separate `claude-host-usage` worker scans `$CLAUDE_CONFIG_DIR/projects` with the same noninteractive transport. It returns hashed request identities, timestamps, models and counters for changed files. Ambiguous legacy keys stay scoped to their original host and file when neither IDs nor a reliable session/timestamp pair exist. The collectors track file identity and change time alongside size and modification time, retry failed reads and keep the last successful host snapshot.

## Local meter

The menu, status item and floating meter share a private `mac-live` request. The app sends `live_local` and `live_hosts` from the saved live selection. The helper accepts only configured hosts and defaults to local reads for older callers. Dashboard history scope and JSON exports stay independent. The menu’s History view continues to use local daily reports.

Each selected SSH device runs a temporary Python worker over its own persistent OpenSSH pipe. Mac polls renew an eight-second idle lease. Each poll requests changed session state and new or corrected responses. The menu and cockpit can also request display names for their SSH agents. Reconnects and changes in day or provider selection start a fresh snapshot. At three seconds from the last sample’s request time the device becomes delayed. The local meter can keep its last observed rates and agent phases until that same sample reaches six seconds. Replaying a delayed frame cannot extend this deadline. Held devices stay in the cockpit’s ranking and trace scope. A disconnect, removal, source change or expiry discards the frame. Only fresh devices participate in reporting, and the display buffer never extends the estimated history or raises the automatic scale. Ten seconds without a response on an established stream triggers reconnection, with retry delays capped at 60 seconds. The initial scan has a longer timeout. After a lost connection, a worker waiting for the next poll also expires independently.

Live workers return receive and send timestamps and the names of enabled providers with no log directory. The Mac subtracts remote processing time from the round trip and estimates remote minus local time from the midpoint of each pair. It uses the lowest-latency of eight samples, ignores jitter below 50 ms and realigns existing records when correction changes. Samples over five seconds or with invalid timestamps are excluded. A time correction never changes measured duration. History uses uncorrected event timestamps.

The Mac combines remote and local response identities before computing the chart, counts and API equivalents. The latest state for a matching session and agent wins. Files without stable session identifiers have device-specific fallback keys. Today follows the Mac’s local midnight. During reconnection, measured history remains available in memory, including across idle lease expiration. The live estimate uses online samples only. Model and source fallbacks stay on the originating device. Tool and phase updates alone do not invalidate the measured totals. Editing the host list keeps unaffected connections open. Remote activity never supplies system or process network figures.

| Consumer | Work requested |
| --- | --- |
| Open panel | Full snapshot with recent agents, performance details and 300 one-second chart buckets. CPU and memory are optional. |
| Status readout or floating meter alone | Compact snapshot without agent rows, project names or chart history. An automatically hidden meter still listens for activity. |
| Network settings alone | Interface samples with optional `trafficOnly` process calls. This mode bypasses log parsing when the live reader is paused. |
| No active consumer | The monitor cancels polling and clears its displayed live snapshot. |

The [menu](../macOS/Sources/UsageMac/AgentInspector.swift) and [cockpit](../macOS/Sources/UsageMac/NeonData.swift) share a display name. Resolve SSH hardware display names locally using the full configured target. Strip the username only for the fallback label. Alias edits leave agent identity, data collection and grouping intact. When enabled, the [live transport](../backend/ssh_live.py) resolves menu file keys to cockpit identities and asks the existing [worker](../backend/live_worker.py) for at most 128 names per displayed host. The worker checks the last 4 MiB of Codex `session_index.jsonl` on changes and reads explicit thread, nickname or Claude title metadata. Avoid deriving titles from message text or the Codex database's `title` column, which can contain the first prompt. Resolve names outside usage deltas so a rename does not change grouping, speed samples or daily totals. Attach labels only after constructing the reporting sample. A changed set of requested identities gets a new response buffer so an in-flight SSH response cannot restore stale names. Clear the prior selection before polling a host that is only needed for reporting.

The reader polls about every 500 ms during generation or nonzero speed and every second when idle. It discovers recently changed `.jsonl` and `.jsonl.zst` files every five seconds under Codex `sessions`, `archived_sessions` and Claude `projects`. It reads appended records, resets on file replacement or truncation, and rebuilds measured totals after changes. Python versions without `compression.zstd` skip compressed records and flag incomplete data.

A shared response identity prevents copied logs from doubling totals. For a legacy Codex counter immediately preceding an ID-bearing usage record, identical input and output counts within one second and no intervening request boundary allow the precise record to replace the legacy one. Malformed complete lines flag incomplete files. A partial final line waits for another append. The latest state per session and agent prevents duplicate live readings during archive handoff. The panel shows up to 12 agents active in the last ten minutes. The floating meter’s hover count includes all matching active agents. Claude Desktop can have a distinct token row while sharing Claude’s light and process counter.

[LiveDay](../backend/local_activity.py) accumulates confirmed requests, tier subtotals, measured rates and affected three-second peak windows on append. A replaced response, changed session identity or file inventory, ownership conflict, new day, online scope change or changed pricing triggers a full recomputation. Matching meter and reporting scopes reuse the active index and the last 120 seconds of potentially eligible responses. Report increments and consent remain private to each run. Unfinished Claude messages remain separate from confirmed request totals.

### Claude timing

The first completed usage record fixes the billing timestamp, daily bucket and response identity. For multi-block Claude responses, the meter tracks the last distinct text or tool block separately. Thinking-only records and text preceding an expected tool call do not provide a throughput sample. Only ephemeral block signatures for the current reply are compared locally. SSH sends the optional timing endpoint alongside the existing anonymous counters.

Claude tool results may appear between tool calls of the same reply. They keep its block identity open. A new reply, genuine prompt, API start or turn end closes it. A new tool call in the same reply extends its timing and cancels any inferred generation start. Replayed blocks cannot extend the interval.

With explicit API markers, the reader waits for the next request after tool use. Before the first marker, an ordinary tool result can provide a fallback start for the next reply. For ordinary tool calls without an explicit API start, the live meter and reporter withhold the first timing sample until a distinct later block or a request boundary confirms it. This applies to SSH copies as well, even if the first result has yet to sync. Daily usage still counts once. Delegated calls retain their separate waiting rules. Cockpit tooltips identify in-flight estimates while the numeric readouts stay unprefixed. Charges and token deltas exclude estimates. In the reporting pipeline, a pre-terminal block can wait up to the two-minute eligibility cutoff for its tail. If no tail arrives, the next window counts its usage without measured time. Closed windows cannot be retracted.

### Neon cockpit

[NeonController](../macOS/Sources/UsageMac/NeonController.swift) manages a nonactivating square panel with per-display positions. The dedicated `neonCockpit.v1` preference leaves meter and upload settings independent. [NeonBoard](../macOS/Sources/UsageMac/NeonBoard.swift) and the settings preview share one view. [NeonRanking](../macOS/Sources/UsageMac/NeonData.swift) keeps near ties stable, while [NeonArtwork](../macOS/Sources/UsageMac/NeonArtwork.swift) pauses its effects clock at idle or under Reduce Motion.

[NeonDashboard](../macOS/Sources/UsageMac/NeonDashboard.swift) watches the dashboard window’s full-screen state, visibility, application activation and active Space. Only Overview supplies a dock. The toolbar button, context menu and settings share the `autoDock` preference under `neonCockpit.v1`. Earlier builds default to automatic docking. Manual floating overrides dashboard eligibility without changing the monitor’s sampling demand. The controller transfers its single hosting view between that dock and the floating panel. On a single display, deactivation restores the floating panel. On multiple displays, keyboard focus can move to another app while the full-screen dashboard stays visible on its own Space. The probe checks the window’s visibility and rechecks a possible occlusion after 150 ms to avoid a brief switch during Space transitions. Screen changes and display connections trigger another check. Hiding, minimizing, closing and exiting full screen release the dock immediately. The original size, source and per-display positions survive the move. Desktop-only fading and click-through do not apply inside Overview. A narrower display moves history onto the next row. The dock observes the enclosing Overview clip view. Scrolling suspends decorative motion until 140 ms after the last change and only resumes when the board intersects the viewport. The controller stays attached and continues to process readings and trace updates.

The board is an optional addition to `mac-live`. Compact snapshots omit graph history. A selected board receives its own filtered peak and ranking, including opaque parent links. The main speed, reporting fields and network sampling demand remain independent. The right gauge uses three-second measured intervals for reasoning and cost.

The static deck and grid are separate from the moving edge. The clock integrates a short velocity ramp across samples. One 24-segment strip interpolates the speed, with a separate peak marker. Group performance prefers active members, and a collapsed group already includes its children’s throughput. [NeonTests](../macOS/Tests/UsageMacTests/NeonTests.swift) covers the path seam, idle pause, rank changes, the adjustable ranking viewport, the idle return timer and the in-memory speed trace.

[NeonLiveChart](../macOS/Sources/UsageMac/NeonLiveChart.swift) reads the existing board samples. The controller retains up to five minutes across docking changes. Older preferences and unsupported ranges fall back to 120 seconds. Selecting 30, 60, 120 or 300 seconds changes the display without changing collection or the daily peak. The visible line is clipped at the left edge. Integrating its trapezoids over observed time keeps the average independent of sampling cadence and excludes startup gaps. An unavailable reading, clock reversal, gap over four seconds or changed scope resets the trace. Only the settings preview and demo can seed simulated samples.

The ranking compares current and previous readings, so a sustained lead can pass several groups in one tick. The ranking scrolls independently of the Live chart. It defaults to three rows and a five-second delay. The visible count is capped by panel size, preserving the saved preference and space for the trace. The return deadline uses the last interaction and the current 1–60 second delay. Opening a subagent popover pauses the return. Live samples do not reset the timer. An expansion uses spare space or a scrollable popover. The group and top score retain the contributing member. Only a hovered contributor requests a performance breakdown through `boardDetail`. The card reuses the menu inspector. A change of online device set resets the animation baseline.

### Timing and cost

- The live reader assigns daily usage by local request end date. Claude local command wrappers never start a generation estimate. Expanded custom commands remain eligible even when marked as metadata. Chart buckets retain the rolling five-minute window across midnight. The daily peak excludes seconds before midnight. It distributes measured output across response intervals of up to 15 minutes, with a minimum duration of 0.5 seconds. Live speed sums each interval’s contribution over the last three seconds. Average and peak use measured intervals only.
- For an in-flight estimate, try the latest three timed responses in the session within ten minutes. Fall back to up to ten responses in the last 30 minutes for the same model, then the same source. Dashed hatching marks estimated chart buckets. Relative speed compares up to three recent same-model responses with today’s source/model average, requiring at least three timed requests in the daily baseline.
- [USD rates](../backend/local_prices.py) use [bundled schema 2 data](../backend/model-prices.json) from Agent Speed under its [MIT license](../macOS/ThirdParty/AgentSpeed.txt). The private `mac-prices` report runs separately from live sampling. The UI requests a due check after 60 seconds, then follows the stored 24-hour attempt deadline. Manual checks bypass the interval. Validation covers the schema, currency, model and alias IDs, required rates, thresholds, price periods and version. A validated update replaces the disk cache atomically. A failed update preserves the working table. A new version invalidates the live reader's cached totals.
- The menu sends `includeModels: false` to skip daily model aggregation and serialization. History and API windows remain independent. For older callers the noncompact `mac-live` response includes a `models` breakdown of the same deduplicated requests as `sources`. Never add these two views together. Use the source family and response fingerprint as the identity across hosts and archives. Claude Code and Desktop share a family. Canonical model IDs and catalogue provider IDs are grouping fields, never request identifiers. Daily history uses the same accounting and accepts older records without provider metadata.
- Each response uses its model, service tier, UTC completion timestamp and input length including cache. Use a long-context price only above the stated threshold. A period includes its start and excludes its end. Cache writes can use distinct five-minute and one-hour rates. Missing Fast or Ultrafast rates remain unpriced. Exact aliases take precedence over tier suffixes. Off-peak schedules use UTC weekdays, exceptional dates and half-open time ranges. Free entries have zero cost and still count toward usage. Catalogue rules ship with the app. Daily sync updates prices and aliases for the bundled providers.
- A Codex session must identify an OpenAI guardian review with an account marker for the special `codex-auto-review` rule in [local_prices.py](../backend/local_prices.py). The estimator marks those responses unpriced before 2026-10-06 UTC and zero-cost afterward. It retains counts in both cases. SSH workers forward only the classification flag for this rule.
- Daily costs sum the unrounded categories after deduplication. Unknown prices increment the unpriced count. [CostDetails](../macOS/Sources/UsageMac/CostDetails.swift) distinguishes partial, unavailable and sub-cent estimates. The Admin API reports actual organization data separately.

### SSH hardware

[HardwarePanel](../macOS/Sources/UsageMac/HardwarePanel.swift) requests the latest samples over the private `hardware` action. The [supervisor](../backend/ssh_hardware.py) accepts only already configured hosts and a fixed platform choice. It maintains a separate read-only stream per enabled machine. A slow device driver cannot block the transcript reader. Sampling is independent of the meter, history and public reporting. With four or more enabled hosts, the panel uses one horizontally scrolling row sized for one to three complete cards. Hosts keep their configured order through offline periods. With no enabled hosts, the panel disappears once its configuration popover closes.

The [Linux](../backend/hardware_linux.py) and [PowerShell](../backend/hardware_windows.ps1) collectors adapt [Lab Machine Monitor](https://github.com/Tyreal-Izual/lab-machine-monitor/tree/60f73fc) from the same workspace. Both travel over SSH stdin. Linux uses a five-second heartbeat with a 15-second remote lease. On Windows, PowerShell checks its SSH parent and TCP session while a local guard terminates the SSH child if the helper exits. Windows OpenSSH may buffer short heartbeat writes. The Mac expires unrequested streams after eight seconds. An invalid frame or a 12-second read timeout triggers per-device backoff, capped at 30 seconds. The application packages both source files explicitly. The bundle check substitutes a local SSH fixture and consumes both payloads.

### Daily history on provider pages

[ProviderDailyHistory](../macOS/Sources/UsageMac/ProviderDailyHistory.swift) renders local `daily_usage` or the selected host report’s `daily` array. Codex assigns full sessions to their start date. Claude counts requests by request date and can also provide a local session count. Use the collector’s total directly. Codex cache and reasoning fields are subsets, while Claude includes cache reads and writes in the reported total.

[ProviderDayChart](../macOS/Sources/UsageMac/ProviderDayChart.swift) uses one slot per dated record in ascending order. The summary counts only rows with valid dates and a nonnegative finite metric, including zero. Undated records remain at the end of the newest-first table. A stable row identity links each bar to its seven-row page. Metric changes, hover and paging run locally without a new history scan. [ProviderDailyTests](../macOS/Tests/UsageMacTests/ProviderDailyTests.swift) covers both report shapes, missing values, selection and dense axis labels.

### Usage history page

The [history view](../macOS/Sources/UsageMac/UsageHistoryPage.swift) owns its date and source controls. [History data](../macOS/Sources/UsageMac/HistoryData.swift) drives cards, daily stacks, a separate speed scale, per-model totals and CSV. Date intervals use local calendar days, including both endpoints. The preceding interval always has the same day count.

The private [mac-history report](../backend/usage_history.py) runs in a separate collector slot for [Overview](../macOS/Sources/UsageMac/OverviewHistory.swift) and the history page. Overview shows all enabled sources and configured devices for 30 days with a preceding 30-day comparison. It shares the history page’s book when the period and scope match. Otherwise it uses a separate book to preserve the page filters. Both views check for fresh history every minute when automatic refresh is enabled. The chart selection is independent and changing it does not trigger a collection. Completed responses are deduplicated before grouping by end date, source and model. Speed divides timed output by the sum of measured response durations. Price lookup uses each request’s model, tier, input length, cache fields and completion time. On a cold start a compatible daily cache can be displayed while the logs are checked. Export waits for fresh data. The default scope is `all`. The page can request `local` or `ssh:<configured host>`. The helper rejects unconfigured hosts. [SSH history](../backend/ssh_history.py) runs temporary [read-only workers](../backend/history_worker.py) in parallel with the local scan. The remote reader supports compressed sessions through Python’s built-in zstd module, the installed zstandard package or an existing POSIX zstd executable. Unchanged files are reused within the running helper. The Mac merges response fingerprints before computing totals, durations and costs. An offline host with a usable in-memory snapshot retains its contribution and is marked as cached. Missing hosts are identified and excluded. Daily disk caches are keyed by scope and cannot be added to another device’s rows because they lack request identities. Network traffic always stays local.

The Mac sends its time zone identifier on both cached and live history requests. Use that calendar throughout aggregation, including across SSH waits. Key in-memory summaries and v2 snapshots by calendar as well as device and provider scope. Ignore untagged v1 snapshots because they can contain overlapping days from several zones. A time zone change invalidates pending UI results. For a past date with fewer requests, retain the saved day for the provider family as a unit. Never add cached aggregates to current rows for that family and day. Apply this rule even when a host has never synced. An incomplete scan must not overwrite a complete snapshot, drop a previously covered host or reduce the saved request count. Equal or better coverage uses fresh pricing. This is a coverage heuristic. It cannot reconstruct missing request identities or detect every equal-count substitution. A confirmed rebuild replaces the scope with its loaded range after a complete scan. The CSV appends `unfinished_requests` and `retained_day`.

The existing Mac process sampler contributes nonnegative deltas to a daily ledger. First readings, resets and gaps do not backfill unobserved bytes. The Claude family appears once for traffic even when both clients are selected. An empty CSV traffic field means there were no samples.

### Optional public reporting

[ReportUploader](../macOS/Sources/UsageMac/ReportUploader.swift) starts with sharing off. Only a user confirmation enables [service discovery and HTTPS delivery](../macOS/Sources/UsageMac/RadarTransport.swift). The uploader verifies the pinned service and loads the Keychain key on every connection. It records the device ID, authority, public key fingerprint, registration state, last confirmed name and most recent recovery attempt locally. A new device registers before reporting. For a pre-upgrade key marker without a receipt, the first accepted signed report confirms the existing identity. A failed initial registration stays pending across restarts.

Only an explicit `unknown_device` response to a report or rename schedules a recovery registration. Attempts use the same ID and key and are limited to one per hour. A changed nickname uses signed PATCH. A server-side `username_mismatch` allows one correction before an accepted report. Device conflicts, a different key and invalid signatures require user action.

The API counters reset on each confirmed start. The initial connection can count as an identity reuse, while only subsequent attempts count as reconnects. A reuse attempt is counted before sending the first report, so the acknowledgement count is the delivery indicator.

For a bounded local diagnostic, launch with `USAGE_REPORT_DIAGNOSTICS_SECONDS` set to 1–3600. Sharing still requires confirmation in Settings. During that interval the uploader writes transition names, times, stages and cumulative counters to standard output. The counters track acknowledged reports, reconnection attempts, registration requests, identity reuse attempts and rate limits. This diagnostic omits usernames, usage values, IDs, keys and request bodies.

The uploader tracks consent separately from the current reporting run. One active operation handles connection, delivery or a cancellable wait. Transient errors invalidate the old generation, cancel transport, end collection for that run and discard pending data. Retries start at 5 seconds, double to 300 seconds and respect Retry-After for HTTP 429 and 503, bounded to 5–3600 seconds. A 429 without a usable delay defaults to 60 seconds. An accepted report resets the backoff. Collector readiness is checked before contacting the service. Each reconnection creates a new run ID, resets its sequence and seeds its per-host accounting window, including the three-second rate cutoff. The public sender never retries the old report. Invalid service origins, certificate failures and permanent identity errors require user action.

While connected, the latest unsent window can wait for an acknowledgement. Its maximum age is the smaller of 15 seconds and the service limit. The menu stop button, settings toggle and app termination cancel the retry task and invalidate pending completions.

[ReportCapabilities](../macOS/Sources/UsageMac/RadarTransport.swift) checks the [discovery document](https://deng.codexradar.com/.well-known/agent-speed-report) at each connection. Only the intersection with the confirmed selection is collected. Sources, models and cost use `sections`. Client counts require `modelHarnessRequests: 1`. Speed modes use `executionModes` 1 or 2, with effort available in 2. Performance requires `perfScore: 1` and subscription windows require `quotaEstimate: 1`. Unknown versions stay off. These choices exclude traffic, raw account identifiers and per-window token counts. Review the [v1 report schema](https://github.com/zoefix/agent-speed/blob/main/spec/report-schema.json) for field definitions.

The model IDs for both paths follow [METRICS 11.3](https://github.com/zoefix/agent-speed/blob/7c3a6373a0f688965d553614e3e44c872e9bafeb/spec/METRICS.md#113-model-ids). Use the validated price catalogue plus `local`, `unknown` and `other`. The helper groups finished responses by canonical ID after cross-device deduplication. Each response's cost is rounded to integer micro-USD before it is added to any group. The service limit travels to the collector as `reportMaxModels`. If the number of models exceeds the limit, reserve one slot for the combined tail. The model rows must reconcile with the report delta before signing.

The signed document is limited to the smaller of 16 KiB and the service limit. Oversize reports drop optional groups before signing. Quotas use an account tag scoped to the API origin, with a local random installation value for missing IDs. The first available windows, changed usage percentages, changes to window membership or confidence, a minute of elapsed time or a leaving report can trigger an update. The cadence advances only after acceptance. A reconnect resets it.

### Reporting simulator

The simulator is off by default and has no external reporting transport. A transient run on the private pipe requests all-device metrics without changing the UI scope. [PreviewWindow](../backend/report_preview.py) uses the same measured and estimated three-second rates, ignores stale hosts and seeds the initial and reconnected snapshots. Deltas count only newly completed responses. The mock sends an active window roughly every five seconds, then idle heartbeats before going quiet. No history is backfilled.

The public signer uses the minimal document when the public selection is empty. The local path signs the preview with a temporary identity and verifies it in memory. [Window details](../backend/report_details.py) groups deduplicated increments by canonical model and source. [PreviewDetails](../macOS/Sources/UsageMac/PreviewDetails.swift) applies the relevant selection and a second field allowlist. The local signer rejects public authorities. `--details` verifies the extended fixture against the loopback receiver. To check a real HTTP exchange on loopback with synthetic device fixtures and independent OpenSSL signature verification, run the following on macOS.

```sh
source scripts/xcode_env.sh
python3 -B scripts/check_mock_api.py --out .build/report-review
python3 -B scripts/check_mock_api.py --details --out .build/report-preview
```

### Subscription estimates

[QuotaWindow](../macOS/Sources/UsageMac/QuotaWindow.swift) keeps the menu’s **used** fraction and elapsed marker separate from the dashboard’s remaining quota. The private `mac-quota` report has a dedicated worker slot. The menu requests it when window costs are enabled and this Mac participates. The opt-in local quota preview and confirmed public quota reports use this slot with separate in-memory snapshots, independently of meter filters. [QuotaUsage](../backend/quota_usage.py) reuses the local reader and deduplicates completed requests in an in-memory ledger for the last 14 days. It follows the provider reset boundary, independently of the Mac calendar day. There are no extra vendor requests, SSH queries or persistent files.

Each usable observation divides priced spend at the snapshot time by the provider’s used fraction. Spend after capture updates the numerator displayed as used but cannot inflate the cap. Samples near 0%, at 100%, or missing more than 20% of request prices are omitted. The median uses at most one sample per reset window for the same provider, plan and duration. The displayed range reflects percentage rounding and variation across observed periods. Account estimates and coverage require independent history and complete prices. Multiple locally observed Codex account markers suppress the dollar estimates. With no usable marker, confidence stays low and account-wide extrapolations are withheld. No account marker enters a public report.

### Performance card

The [local implementation](../backend/local_performance.py) uses the most recent 20 timed responses per session within 30 minutes. It requires three valid responses. A weighted geometric mean of available ratios gives 1,000 at the reference level. Missing metrics contribute no weight. This score is independent of [Codex Radar](radar.md).

| Metric | Reference | Weight |
| --- | --- | --- |
| Output throughput | 50 tok/s | 30% |
| Median first-response latency | 5 seconds | 20% |
| Tool calls per active minute | 3 | 15% |
| Reasoning throughput | 20 tok/s | 10% |
| Cache hit ratio | 95% | 10% |
| Typical tool duration | 400 ms | 10% |
| Tool success ratio | 95% | 5% |

Overlapping tool intervals contribute once to active time. Tool duration uses a geometric mean with a 50 ms floor. Success requires at least three known outcomes. A paired Claude tool result without an error flag counts as success. Codex outputs without a recognized status remain unknown. Repeated actions use a process-local signature and successful retries count as recoveries. The comparison badge compares recent output to the same source and model today. See the [reference specification](https://github.com/zoefix/agent-speed/blob/7c3a6373a0f688965d553614e3e44c872e9bafeb/spec/METRICS.md#69-performance-score).

### Rendering and idle behavior

[OrbProfile](../macOS/Sources/UsageMac/OrbProfile.swift) reuses the original primary meter preference keys and stores secondary profiles by stable ID. Each [floating window](../macOS/Sources/UsageMac/OrbWindow.swift) owns its idle timer, pulse and peak baseline. The menu rate and API scope are independent. [Quick controls](../macOS/Sources/UsageMac/OrbMenu.swift) and [Settings](../macOS/Sources/UsageMac/OrbEditor.swift) edit the same profiles. A single click on the unit waits for the system double-click interval. Dragging beyond four points cancels the unit gesture.

The private `mac-live` request carries unique source selections in `orbScopes`. The `orbMetrics` object requests `cost` and `performance` separately for those scopes. The helper ignores metric requests outside the selected scopes. The helper reuses daily buckets for matching cockpit and meter scopes. It returns a separate measured peak for each requested combination. Cost and performance are requested separately for each distinct display scope. Tiny dials which cannot fit performance readouts skip that work. Closing the last meter using a metric drops its demand. Known subtotals survive partially priced windows, and the compact cost label rounds a lower bound down. The compact response excludes project names, agent IDs and full performance details. Machine traffic is sampled only on the Mac. The vehicle and pilot styles require no download.

Automatic scaling tracks a separate limit per source mix. UserDefaults key `liveSpeedPeaks.v3` stores limits, deadlines and a pause time. Values from v1 and v2 get a fresh one-hour timer on migration. At the one-hour deadline the scale drops by 5 tok/s and repeats every 30 minutes. Elapsed steps are applied together before comparing the current speed against the scale. Reaching the scale, including equality, resets the timer. Idle and sleep count. Fixed mode pauses the schedule. Measured daily peaks, demo data and the reporting scale remain independent.

[SpeedScale](../macOS/Sources/UsageMac/SpeedScale.swift) maps the 13 active tiers plus idle. Above the idle cutoff, the lit fraction is `min(1, (speed / fullScale)^0.6)`. A damped spring smooths the gauge. [RollingLabel](../macOS/Sources/UsageMac/RollingLabel.swift) rolls changed digit cells or the full label when its width changes.

[OrbArtwork](../macOS/Sources/UsageMac/OrbArtwork.swift) uses the displayed speed change to trigger inner lightning in Vivid and Max, independently of the smoothed gauge. It suppresses small jitter and resets at idle. The high-speed rim discharge remains separate. [EffectsSettings](../macOS/Sources/UsageMac/EffectsSettings.swift) runs a local eight-second simulation at the configured scale. Choose a single tier to hold a representative speed or Automatic to sweep the dial. Neither mode writes readings into the monitor.

[VehicleArtwork](../macOS/Sources/UsageMac/VehicleArtwork.swift) compiles the bundled [Agent Speed artwork](../macOS/Resources/vehicles.json) once. The file is an unmodified MIT asset. Keep its pinned source and license in [AgentSpeed.txt](../macOS/ThirdParty/AgentSpeed.txt) with any updates. [MeterVehicle](../macOS/Sources/UsageMac/MeterVehicle.swift) draws the menu dial in SwiftUI Canvas. The road, wheel rotation and crank use the same traveled distance. [VehicleArtworkTests](../macOS/Tests/UsageMacTests/VehicleArtworkTests.swift) check orientation, tier mapping, pedal geometry and motion at low frame rates. The bundle check also verifies the 13 model keys and the release notice.

The floating meter starts disabled. Each display stores its own relative offset using a display UUID when available. The last saved display takes precedence on reconnect. An existing meter stays on its current screen while the preferred display is unavailable. Only initial placement and explicit reset use the keyboard-focused screen as a fallback. Fade and hide share the last activity timestamp. Defaults are two seconds to 35% of the configured opacity and four seconds to hide. Hovering restores opacity and leaving restarts both timers unless click-through is enabled. Reduce Motion and Off suppress animations.

Network sampling uses interface deltas about once a second and process counters about every two seconds. The visible network page and menu can share samples. Each uninterrupted process-sampling period uses its own identifier, so resuming after a pause resets counters and discards stale replies. A meter waiting for agent traffic polls enabled processes. The optional Mac traffic readout requests local interface counters independently. [Privacy and limitations](privacy.md) covers grouping, resets and data retention.
