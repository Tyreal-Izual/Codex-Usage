**English** · [简体中文](README.zh-CN.md)

# MultiAgent-Usage

**Usage for Mac** tracks Codex and Claude output, token usage and estimated API costs on your Mac and selected SSH hosts. See live rates in the menu bar and account limits in the dashboard.

> **Repository renamed.** `Codex-Usage` is now `MultiAgent-Usage`. The app is still `Usage.app`. If you use **v0.3.14 or earlier**, quit with `⌘Q` and upgrade once using the installer or ZIP below. In-app updates work from v0.3.15 onward. Your settings and history stay in place.

## One-command install

On an **Apple silicon Mac running macOS 14.4 or later**, paste this into Terminal.

```sh
curl -qfsSL https://raw.githubusercontent.com/Tyreal-Izual/MultiAgent-Usage/main/install.sh | /bin/sh
```

This runs the [installer](install.sh) from `main`. It downloads the latest stable ZIP and SHA-256 file from GitHub, verifies the archive and app signature, installs Usage and opens it. No `sudo`, Homebrew or separate Python installation is needed. The installer reuses an existing copy in `/Applications` or `~/Applications`. A fresh install uses `/Applications` when writable and `~/Applications` otherwise.

Usage is ad-hoc signed and has not been notarized by Apple. See [Apple’s opening instructions](https://support.apple.com/en-us/102445) if prompted.

**When upgrading from v0.3.2 or earlier**, export a CSV from [Usage history](#usage-history) if any days exist only in your old cache. The first upgrade rebuilds summaries by time zone using available logs.

**In-app updates** are in **Settings → About → Software update**. Automatic checks start enabled. When due, Usage checks GitHub 30 seconds after launch and every six hours thereafter. Click a new release in the menu panel to see its notes. Choose **Update and Restart** to download, verify and replace the running app in its writable folder. You can cancel during download or verification, skip a version or check manually to see a skipped version again. Demo mode disables updates. See [update privacy and limits](docs/privacy.md#installation).

<details>
<summary>Install without opening, choose a folder or pin a release</summary>

Install without starting the app.

```sh
curl -qfsSL https://raw.githubusercontent.com/Tyreal-Izual/MultiAgent-Usage/main/install.sh | /bin/sh -s -- --no-launch
```

Install a specific version in your user Applications folder.

```sh
curl -qfsSL https://raw.githubusercontent.com/Tyreal-Izual/MultiAgent-Usage/main/install.sh | /bin/sh -s -- --dir "$HOME/Applications" --version v0.3.18
```

Use an absolute directory path. `--version` selects the release assets. The installer still comes from `main`. To review the script before running it, save [install.sh](https://raw.githubusercontent.com/Tyreal-Izual/MultiAgent-Usage/main/install.sh) and run `/bin/sh install.sh` from the folder where you saved it.

</details>

[Download for Apple silicon](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/latest/download/Usage-macOS-arm64.zip) · [SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/latest/download/Usage-macOS-arm64.zip.sha256) · [Release notes](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/latest) · [Screenshots](docs/screenshots.md) · [Build from source](docs/development.md#build-and-checks)

![Eight floating meter styles showing simulated rates, performance and cost](docs/images/macos/orb-styles.png)

> **[v0.3.18 · Build 64](CHANGELOG.md#v0318)** corrects Claude response timing and parent estimates during delegated work. A speed with `≈` includes an estimate.

## Download

If you prefer to install manually, use the Apple silicon download above.

To verify a release, download `Usage-macOS-arm64.zip` and `Usage-macOS-arm64.zip.sha256` from the same [release page](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/latest). Run `shasum -a 256 -c Usage-macOS-arm64.zip.sha256` in the download directory. Check that the result ends in `OK`. If you are upgrading, quit the previous version with `⌘Q` before replacing it.

Unzip the verified download, move `Usage.app` to Applications and open it.

## First launch

1. Click the arc in the menu bar to open the [live panel](docs/images/macos/menu-controls-en.png). Choose **Open Usage** at the top left for the dashboard. The gear opens Settings directly and the power button quits the app.
2. In **Settings → General → On manual launch**, choose **Remember last state** (default), **Menu bar only** or **Open main window**. By default, quitting with the dashboard open brings it back next time. Close it before quitting to start in the menu bar. The Dock icon disappears when both the dashboard and Settings close. Floating meters and the cockpit keep their own settings.
3. Check the detected local Codex and Claude installations in **Settings → Data sources**. Codex Radar starts on and Isambard starts off. Either client works independently.

**Launch at login** is off by default. Enable it in **Settings → General** to start Usage in the menu bar when you sign in to your Mac. The dashboard, Dock icon, meters and cockpit stay hidden until you open them from the menu bar. Manual launches keep your saved window preferences. If macOS requires approval, choose **Open Login Items** and allow Usage in System Settings.

**Try it with sample data.** Quit Usage with `⌘Q`, then run this in Terminal. Demo mode leaves account files and saved preferences untouched. Quit and reopen normally to return to your data.

```sh
open -b com.tyreal.codex-usage.mac --args --demo
```

## Daily history on Codex and Claude Code

Open **Codex** or **Claude Code** and scroll to **Daily history**. Choose this Mac, an SSH host or all hosts. [Codex](docs/images/macos/codex-daily-en.png) groups session totals by start date. [Claude Code](docs/images/macos/claude-daily-en.png) groups requests by request date. The headings show which rule applies.

Select total tokens, input, output or the activity count (Codex sessions or Claude requests). The summary and bars cover all loaded dates with a value for that metric. A recorded zero counts toward the average. Missing values and unknown dates do not. Hover for exact values or click a bar to find its row. Use the range menu below the table to jump between pages of seven records. Widen the window for extra columns such as cache reads, cache writes and reasoning output when available.

**Settings → General → Daily history rows** controls how many records to load, from 1 to 365. The default is 30. The separate Usage history page groups completed requests by end date, so totals can differ.

## Usage history

Choose **Usage → [Usage history](docs/images/macos/history-en.jpg)** in the sidebar. Overview remains the default. Filter by Codex, Claude Code or Claude Desktop and choose a preset or a custom range of up to 365 days. Comparisons use the immediately preceding interval of the same length. The default is 30 days.

Switch between daily output, API-equivalent cost and sampled network traffic. Hover to inspect a day. The line shows average output speed for timed requests. Hatching marks today. **Export CSV** saves daily totals for the selected dates and sources. Cost includes subscription usage at estimated API rates and excludes unpriced requests.

The top-right device picker defaults to **All devices** across this Mac and configured SSH hosts. Select this Mac or a single host to isolate it. The source filter, other dashboard pages and the live meter have independent selections.

This page deduplicates completed requests across devices and archives, then groups them by the Mac’s local date. An offline notice identifies hosts with cached data and hosts without fresh data. CSV includes the scope and offline counts. Traffic covers this Mac only and is hidden when viewing a remote host alone. Both Claude clients share a traffic counter. Unsampled dates remain blank.

**Saved days.** Only completed responses enter totals. Unfinished Claude messages appear separately until completed. CSV includes `unfinished_requests` and a `retained_day` flag. If fewer requests remain for a past day, Usage can retain that provider’s whole saved day for the same devices, enabled sources and Mac time zone, even if a host has been offline since the first scan. The comparison combines Claude Code and Desktop. Today follows current logs.

**Time zone changes.** Usage regroups requests by local date when you change time zones. The first scan in each zone uses available logs. Earlier builds saved daily summaries without a time zone. Usage leaves those files untouched and excludes them from the new totals to avoid double counting. Days found only in those files may be absent.

Choose **Rebuild** beside the saved-day notice to replace the saved totals for that device scope, enabled sources and time zone using logs in the loaded date range. Confirm only if you want to discard older saved totals. Original logs are unchanged. Reconnect missing devices first. Removing the application cache also removes these saved totals.

## Use

| In the menu | What to look for |
| --- | --- |
| Menu bar | The combined output rate of selected devices in tokens per second (tok/s). The number updates with the panel closed. Switch to an icon only in Settings. |
| Live chart | Choose 1, 2 or 5 minutes. The default is 2. Hover to inspect a sample. Dashes and hatching mark estimates. |
| Sources | Today's costs, output and speed cover selected devices. Limit bars show the percentage used. The white marker tracks elapsed time. Hover for half a second to inspect a window, click its bar to pin or dismiss. |
| Agent | Solid dots pulse during generation and tool use. Idle parents show a gray ring and idle subtasks a solid gray dot. Both stay still. Hover for details, click to pin the card and click again to dismiss it. Choose score, relative speed or average speed in Settings. |
| Today | Output, input including cache, requests, average speed and peak. **History** shows up to 14 of the most recent local daily rows for the selected client. |
| Network and system | Transfer rates appear during traffic. CPU and memory sampling runs only while the panel is open and the section is enabled. |

**Reading the meter.** A value such as `≈275` includes estimated output. Unmarked speeds use log timestamps and include time to first output. A cockpit row with `+1` already includes one child. Expanding it shows the breakdown. Claude’s xhigh label indicates reasoning effort and has no speed multiplier.

**Speed** combines concurrent output over the last three seconds, including first-token latency. During generation, recent responses inform the estimate. Usage corrects it as token records arrive. Live totals cover the devices selected in Connections and use the request end date in the Mac’s time zone. The chart continues across midnight. A warning flags unreadable complete records. Dashboard totals can differ because of session dates, archives and SSH deduplication. See [data boundaries](docs/development.md#data-boundaries).

**Agent scores** use 1,000 as a reference and up to 20 timed responses from the last 30 minutes. Fewer than three produce `—`. Relative speed compares recent throughput with today's average for that source and model. One bolt in an agent row indicates Fast (including `priority` and `highspeed`), two indicate Superfast (including `ultrafast`). These badges require an explicit tier in the log. The meter’s lightning responds to changes in speed.

## Neon cockpit

![Simulated cockpit with a two-minute Live chart, average and maximum speed](docs/images/macos/ssh-threads-en.png)

**Live** shows the last **2 minutes** by default. Right-click the cockpit and choose **Live chart range** or use **Settings → Floating windows → Neon cockpit → Readouts**. Choose 30 seconds, 1 minute, 2 minutes or 5 minutes. The floating and docked views share the saved range.

<details>
<summary>Layout, full-screen docking and controls</summary>

The dashed line marks the time-weighted **Avg** over the observed part of the chart. **Max** is the highest rate on the visible line. The footer’s **Peak** tracks today's measured high. Hover to see an earlier rate and its age. A new trace fills as readings arrive. Changing the source or contributing devices, losing data or a gap over four seconds starts a fresh trace.

**Manual placement** · With the cockpit enabled, click **Float cockpit** next to Refresh in the full-screen Overview toolbar. Click **Dock cockpit** in the same spot to restore automatic docking. You can also toggle **Auto-dock in full screen** in the cockpit’s context menu or under **Settings → Floating windows → Neon cockpit**. Usage remembers your choice on this Mac.

**Full-screen Overview** · With the cockpit enabled, enter macOS full screen on Overview. The [live cockpit](docs/images/macos/overview-cockpit-en.png) moves between the limits and 30-day history. Limits take about a quarter of the available width. History moves below the cockpit if the display is narrow. With multiple displays, the cockpit stays embedded while full-screen Overview remains visible, even when another app has focus on a different display. Hiding or fully covering the window, switching away from its Space, leaving Overview or exiting full screen restores the floating panel at its saved position. On a single display, switching apps also restores the panel. Desktop opacity, idle fading and click-through apply only when floating. The round meters remain independent.

While you scroll Overview or the docked cockpit is out of view, its decorative animations pause. Rates, rankings and the live trace keep updating. Animations resume once scrolling stops and the cockpit is visible.

Open **Settings → Floating windows → Neon cockpit**. This independent ranking board starts off. Preview the three sizes and day or night appearance without turning it on. The settings sample runs on simulated data. The live board follows the devices selected in Connections. Choose Codex, Claude or both independently of the floating meter.

**SSH thread names.** The cockpit, menu and performance card show the thread name when the remote client provides one. The device label uses **SSH hardware → Display name**. A blank name falls back to the SSH host without its username. The effort level remains visible in [compact rows](docs/images/macos/ssh-threads-small-en.png). Hover for the model and full rate. Duplicate and unnamed threads use a short tag to help tell them apart. Turn off **Settings → Menu bar → Project folders and SSH thread names** to show only the host for remote agents. [How names are handled](docs/privacy.md#local-data-and-previews)

The main cockpit readouts and the ranking show up to four digits for PERF and tok/s without thousands separators. Higher values use a suffix such as `12k`.

Under [**Agent ranking**](docs/images/macos/ranking-en.png), choose the visible row count and the delay before returning to the top. Defaults are 3 rows and 5 seconds. The 280, 340 and 420 pt panels fit up to 3, 5 and 7 rows respectively. A smaller panel temporarily caps the count. Scroll for more agents. The delay is adjustable from 1 to 60 seconds and pauses while a subagent popover is open.

Drag to move, release near an edge to snap and right-click for quick controls. Click a group with `+N` to see subagents. Their speeds already count toward the group. The side gauge can show performance, measured reasoning speed and estimated cost per second. Restore interaction in Settings if click-through is enabled.

The vehicle beside the speed follows the same scale as the floating meter. When space gets tight, it fades into the background behind the readout. The strip fills as speed increases. A gold marker tracks the measured daily peak. A streak marks a pass, and the new leader briefly lights the border gold. To reduce animation, select **Settings → Effects → Soft** or **Off**. The cockpit also respects Reduce Motion.

A badge like `▲2` shows places gained. Large subagent groups open in a scrollable list. Hover over a live scored row or the top score to inspect the contributing agent. Hover over the speed to check whether it includes estimates. When cost cannot yet be measured, the rate shows a dash.

</details>

## Live activity and floating meter

Open [**Settings → Floating windows → Floating meter**](docs/images/macos/meters-en.png) with `⌘,`. Turn on **Enable meters**. Start with one combined meter or use **+** to create another. The picker beside the switch chooses which meter you are editing. Your existing meter keeps its settings when you upgrade.

<details>
<summary>Meter actions, appearance and effects</summary>

| Action | Result |
| --- | --- |
| Right-click → Split by source | Places separate meters near the original. If Desktop has no activity yet, Claude covers both clients. Split Claude again once Desktop has data. |
| Right-click → Duplicate | Copies the dial and readouts. The new meter can be dragged even if the original uses click-through. |
| Right-click → Merge all | Keeps the selected meter’s settings, restores all enabled sources and removes the other layouts after confirmation. |
| Click the unit | Switches between output in tok/s and estimated API-equivalent $/s. Hiding costs under Menu bar locks the display to tok/s. |
| Double-click the dial | Opens the main Usage window. |
| Drag and release | Moves a meter. With snapping enabled it can align with a nearby meter or screen edge. Each display remembers its own position. |
| Hover | Restores a faded meter and shows today’s output or API-equivalent cost plus the number of agents active in the last ten minutes. |

**Readouts.** Each meter can follow a combination of Codex, Claude Code and Claude Desktop. Overlapping selections reuse the same data. The menu bar counts each response once. A dash means the rate is unavailable. A `≥` prefix indicates a partial estimate. The upper lines show agent traffic, all Mac traffic or performance and thinking speed. Turn them off for a simpler dial. They need at least 96 pt on Needle, Reactor, Vehicle and Pilot, or 80 pt on the other styles.

**Appearance.** Choose LED, Spectrum, Needle, Liquid, Reactor, Minimal, Vehicle or Pilot. The animated illustrations are bundled. Choose one of nine title themes or edit the idle label and 13 speed titles. Titles can wait briefly at a threshold while the speed updates immediately.

| Setting | Default behavior |
| --- | --- |
| Visibility and source | The meter starts off. When enabled it combines Codex and Claude. Green indicates Codex, purple covers Claude Code and Claude Desktop. Each family shares one light that pulses during generation and recent output. |
| Appearance | Each meter can follow macOS or use Day or Night. The menu dial follows the primary meter. |
| Size and scale | 140 pt, 100% opacity and automatic scaling. The 36-segment LED dial has 13 active tiers. Size ranges from 64 to 240 pt. |
| Idle behavior | Both timers start together. After two seconds the meter fades to 35% of its normal opacity. After four it hides. Set either timer independently or disable both to keep it visible. |
| Wake-up | Generation and enabled process traffic from selected sources wake the meter. The two transfer rows disappear when traffic stops. |
| Effects | Vivid is the default. Fast changes send arcs from the digits to the rim. Max adds branches. Soft keeps rolling digits without lightning. Off and Reduce Motion use static readings. |

**Automatic scale** starts at zero. The first live rate of at least 0.5 tok/s fills the dial. Each source mix tracks the simultaneous sum across selected devices, including in-flight estimates. The menu, meters and cockpit retain the same 13 tier proportions.

After one hour below full scale, the scale drops by 5 tok/s. It drops by another 5 every 30 minutes, down to 0.5 tok/s. A scale of 200 last reached at 10:00 falls to 195 at 11:00 and 190 at 11:30. Reaching or exceeding the current scale restarts the one-hour timer.

Idle time, sleep and time away count on the next reading. **Fixed** pauses the clock. **Settings → Floating windows → Reset peak** clears the selected mix and its timer. Upgrading from an earlier version keeps your existing limits and starts a fresh one-hour timer on first launch. Daily measured peaks, history and API reports stay independent.

- **Settings → Effects → Preview effects** plays an eight-second simulation of the floating meter and menu dial side by side. Set **Vehicle** to **Automatic** for a speed sweep, or pick a model to watch it in motion at a steady rate. The preview works with the meter disabled and leaves usage totals unchanged.
- Click-through disables hover, clicks and dragging. Turn it off for the selected meter in Settings. **Reset position** moves it to the focused screen. Changing keyboard focus alone leaves the meter in place.
- All Mac traffic can wake a meter for unrelated downloads. Claude Code and Desktop share one process counter. Transfer rows disappear when traffic stops.

</details>

## Costs and network traffic

**Click a price for its breakdown.** A source row shows that source's estimate for today. **Today → API equivalent** combines enabled sources on the selected live devices. Usage multiplies each category's token count by its USD price per million and divides by one million. Uncached input, cache reads, cache writes and output are priced separately. Rounding happens after aggregation.

<details>
<summary>Prices, estimates and network details</summary>

Use **Settings → Prices** to search by model ID, alias or provider. Scroll inside the [table](docs/images/macos/prices-compact-en.png) to browse models. Scroll outside it to reach the other controls in a short window. Switch between Standard, Fast and Ultrafast to see prices, long-context thresholds and temporary rates. Usage checks whether an update is due about one minute after launch and every 24 hours thereafter. You can disable automatic checks or select **Check now**. If an update fails, Usage keeps the last valid cache or [bundled price table](backend/model-prices.json). The next live read after an update reprices today's requests.

Click a price to compare request counts and subtotals by tier. The bundled Agent Speed catalogue covers 214 models from 13 providers. Three models are free, 33 have Fast prices and four have Ultrafast prices. DeepSeek peak and off-peak prices use the UTC completion time. Updates can change this coverage. The recorded request tier takes priority over session settings. Usage treats `priority` as Fast and `superfast` as Ultrafast, applying the applicable rate period at response completion. Missing tier prices are excluded and flagged. Check your provider's statement for actual subscription charges, credits and spending.

| Example | Meaning |
| --- | --- |
| `US$7.46` | Estimated API equivalent of priced requests |
| `≥US$7.46` | Partial total with some unpriced requests |
| `<US$0.01` | Positive estimate below one cent. With unpriced requests too, the label reads `>US$0.00`. |
| `—` | Data unavailable or every request unpriced |

**Model counts.** Usage reads requests recorded by Codex, Claude Code and Claude Desktop on the selected devices. A third-party model such as Kimi or DeepSeek can appear under the client that recorded it. The live and daily history readers deduplicate mirrored requests before grouping by client and canonical model. Separate calls with the same model and token counts still count separately. A catalogue entry alone does not add a reader for a new client. Identified third-party model costs are excluded from Codex and Claude subscription estimates.

Pricing recognizes known provider prefixes, version aliases and context suffixes such as `[1m]`. Unknown versions and unavailable tiers stay unpriced. If the local sample includes multiple identifiable Codex accounts, Usage hides window spend and capacity estimates while keeping provider percentages visible.

**Auto-review estimates.** Usage counts tokens and requests from identifiable ChatGPT guardian reviews. The estimator assigns zero cost to those `codex-auto-review` records from 2026-10-06 UTC onward. Earlier matching records remain unpriced. A model name alone does not qualify.

**Subscription windows.** Each 5h or 7d row shows spend on this Mac and the estimated cap for the provider's reset period. Claude Code and Desktop share the Claude line. SSH hosts can use different accounts, so their activity contributes to daily totals and live speeds only. Deselecting this Mac or disabling costs hides window amounts. A dash indicates insufficient data. A ≥ prefix marks incomplete pricing. These API equivalents can differ from billed amounts and official limits.

**Settings → Network traffic** separates Mac interface rates from agent process samples. Mac rates already include agent traffic and other apps. Both Claude clients share one process counter. Totals cover observed samples and can reset after a source change or a gap. Turn off process sampling to keep only Mac rates and disable network wake-up. Re-enabling it establishes a fresh baseline and excludes traffic while paused.

</details>

## Settings and shortcuts

Usage saves the initial settings on this Mac at first launch and saves changes as you make them. App updates keep saved choices. If an older installation has no saved source list, Usage detects local clients again with Isambard off by default. Public sharing, local simulation and local preview fields start off each time. Demo mode never saves preferences.

Press `⌘,` to open Settings. Use the native toolbar at the top to switch between ten panes. The window fits each pane and scrolls when space runs out. Settings follows the macOS light or dark appearance. Switching panes preserves scroll positions and any unsubmitted SSH host entry.

<details>
<summary>All settings pages and shortcuts</summary>

| Settings page | Controls and information |
| --- | --- |
| General | Language, manual launch behavior, launch at login, automatic refresh, interval (15 seconds by default) and daily history rows (30 by default) |
| Data sources | Codex, Claude, Isambard and Codex Radar switches, log locations and online sources |
| Connections | SSH hosts, live device switches, history scope, setup checks and collector reconnection |
| Menu bar | Rate, chart, agent metric, project names, prices, history, network and system load |
| Floating windows | Independent controls for the [floating meters](docs/images/macos/meters-en.png) and neon cockpit, including source, size and position |
| [Effects](docs/images/macos/effects-en.jpg) | Off, Soft, Vivid, Max and individual vehicle previews |
| [Network traffic](docs/images/macos/network-en.jpg) | Interface rates, process sampling and a shortcut to per-meter readouts |
| [Prices](docs/images/macos/prices-en.jpg) | Daily updates, manual checks and searchable model prices by tier |
| API | Opt-in public reporting, nickname, device ID, local simulation and request inspection. Off at launch. |
| About | Version and build, software updates, source code, privacy and notices |

The [Overview](docs/images/macos/overview-limits-en.png) shows Codex and Claude limits on the left and the last 30 days of usage on the right. The panels stack in narrow windows or when only one provider is enabled. The summary includes all enabled providers on this Mac and configured SSH hosts. Filters on the full history page stay independent. Switch between daily output, cost and local network traffic. Hover over a day for details or over the API cost for the full estimate.

Click the offline count next to **Usage history** to see which devices are missing and which used a saved sync. **Stale** beside Claude Code means the quota snapshot is out of date. When an account reports only a weekly limit, its bar fills the card width. Click a card header for account and capture details. Click **Back to overview** in the toolbar or press `⌘[` to return. Below the summary are Isambard, model statistics, Codex reset credits and Radar. Select **Planned maintenance** to read the schedule. Changed values briefly light up.

**Back to limits** aligns Codex limits with the top. Startup does this once after loading. Refreshes preserve the scroll position. The colored bar shows remaining quota. The white line shows time remaining and moves every 30 seconds without a fetch. A bar past the line means usage is slower than a steady pace. A shorter bar means faster consumption.

- `⌘R` refreshes enabled sources, including SSH hosts, Radar and configured Claude `/usage` capture. **Reconnect** appears after a disconnect or 12 seconds of waiting.
- **Export** saves current reports, update times and errors as JSON. The panel copy button copies only the time, input, output and request count.
- Closing the main window leaves Usage running. Press `⌘Q` to quit. To pause live log reads, close the panel and turn off the menu bar rate, floating meter, neon cockpit and API reporting or simulation. See [privacy and limitations](docs/privacy.md).

</details>

## API reporting and previews

**Public sharing starts off on every launch.** Use **Settings → API** to edit the public nickname and copy the stable `deviceId`. Neither editing nor copying triggers registration. Edit the name while sharing is off. The next confirmed start applies it to the same identity.

Use **Test with sample data** or **Simulate locally** for in-memory verification. Neither mode contacts the leaderboard. Demo mode blocks public sharing.

When an ID link arrives before the window closes, Usage merges the pending copies. Previously sent reports cannot be withdrawn. Only positive corrections are added later. If output rises from 100 to 150 on a completed request, the next report adds 50 tokens and zero requests. Corrections apply to requests already counted in this run and still within the two-minute sampling window. Starting or reconnecting never backfills earlier activity.

**Model reporting.** Local simulation and confirmed public reports recognize all 214 bundled model IDs, including third-party models recorded in Codex and Claude logs. Enable models to include canonical IDs and enable costs to include API equivalents. Raw aliases and private route names stay local. A report lists up to 16 models. If more are active, the top 15 by output are listed separately and the rest are grouped as `other`. A lower service limit takes precedence. The model and client breakdowns describe the same requests as the overall total.

<details>
<summary>Field selection, registration and connection status</summary>

Under **Settings → API → Local preview fields**, select fields and choose **Test with sample data**. For real measurements, start **Simulate locally** and choose **Review local data** after a reporting window. All eight options start off. They cover sources, models and generating counts, requests per client, acceleration, reasoning effort, performance, API-equivalent costs and subscription windows. See [privacy and scope](docs/privacy.md#local-preview-fields). Changing the preview never changes what you share.

Choose what to share in **Settings → API → [Public report fields](docs/images/macos/public-fields-en.png)**. All eight options are off by default. Turn off sharing to change them. Checking client counts, speed modes, effort or performance also checks models. Quotas include a service-specific account tag, the plan and window costs even when cost sharing is off. Your choices stay on this Mac. To try them offline, choose **Copy public selection** under **Local preview fields**, then test with sample data.

To publish, enable **Share for this launch** and confirm the listed fields. Usage checks [Codex Radar](https://deng.codexradar.com/), uses a dedicated Keychain key to identify the device, and sends required aggregates and supported selections for enabled providers across this Mac and all configured SSH hosts. History and meter filters are independent. No historical requests are replayed. **Review requests** shows the last accepted report. A field can be absent if the server does not support it, a packet reaches its size limit, or no fresh data is available. [See what the service receives](docs/privacy.md#public-reporting).

**Device registration.** Usage registers a new device once. After a disconnect, it checks the service and reuses the existing device ID and signing key. Only an explicit `unknown_device` response triggers registration again, at most once per hour. Changing the nickname sends a signed update.

**[Connection counters](docs/images/macos/reconnect-en.png).** Settings → API counts reconnection attempts, identity reuse attempts, registration requests and rate limits for the current sharing session. The initial connection can reuse an identity, so the reuse count can be one higher than the reconnect count. Each new sharing session starts the counters at zero.

A network interruption, DNS error, timeout, temporary server failure or local collector outage leaves the sharing switch on. Status shows the stage, reason and countdown. Retries start at 5 seconds and double up to 5 minutes. Rate limits and server instructions can delay the next attempt further. Certificate, identity, signature and nickname failures stop sharing and require attention.

At most one unsent window waits in memory during a normal acknowledgement. An interruption discards that window and any request with an uncertain outcome. Reconnecting starts a fresh reporting run from a new baseline. There is no backfill. Turning off sharing or quitting cancels retries. Sharing is off again on relaunch.

The menu panel shows **API** in orange when connected and gray when off, connecting or waiting to reconnect. While sharing is enabled, click **API** to stop it, even during a retry. Starting public sharing still requires confirmation in Settings. Closing the window keeps Usage running. Quit with `⌘Q`. Stopping prevents new requests and does not retract previously delivered data. Read the [privacy guide](docs/privacy.md).

</details>

## SSH hardware

In **Settings → Connections → SSH hardware**, select Linux or Windows for each machine you want to monitor. Each host starts off, with an optional local display name. Usage supports up to 16 enabled machines without a separate terminal.

Overview hides SSH hardware until you enable a machine. With four or more enabled, scroll horizontally or use the left and right arrows to browse [one row of device cards](docs/images/macos/ssh-scroll-en.png). Narrow windows show fewer cards at a time. Offline machines keep their place. Use **Configure** in Overview to change the selection.

In [Configure](docs/images/macos/ssh-order-en.png), drag a row by the left handle or click its up and down arrows. Overview updates immediately and remembers the order on this Mac. Turning off a host hides its card and preserves its position. Reordering leaves SSH connections and usage filters unchanged.

[Device cards](docs/images/macos/ssh-hardware-en.png) show the first NVIDIA GPU, VRAM, temperature, power, CPU, RAM and host network rates. A machine participating in the live meter also shows tok/s when available. Click for additional GPUs, core clocks, fans and storage. Missing readings appear as a dash. Old data disappears after three seconds without a sample. Each host reconnects independently.

Linux needs Python 3.7+. Windows hardware monitoring requires PowerShell as the OpenSSH shell. GPU counters require an existing `nvidia-smi`. While expanded on Overview, hardware sampling uses one extra read-only SSH session per enabled host with a one-second target interval. Collapse the panel to pause it independently of usage collection. A separate terminal monitor running at the same time will sample independently.

## Track Codex and Claude Code on SSH hosts

Local history comes directly from session files. Online Codex limits require an existing sign-in. For Claude subscription limits, [configure capture](docs/claude-setup.md). Local speed works independently of subscription limits and Admin API access.

1. Verify the SSH host key and configure noninteractive key or agent authentication. The remote worker requires Python 3.7 or later.
2. Add an SSH alias or `user@host` under **Settings → Connections → SSH hosts**. For LAN access, allow Usage under **System Settings → Privacy & Security → Local Network**.
3. Under **Live token speed**, include this Mac and any combination of SSH hosts. All devices start enabled. At least one must stay selected. The menu combines enabled providers on those devices. Each meter can narrow the set of providers.
4. **History scope** controls the dashboard independently. Account limits, CPU, memory and network sampling stay local.

Under **Settings → Connections**, hover over a device’s round-trip time for the last sync, clock offset and missing log directories. The estimate excludes remote scan time. File updates, discovery and screen polling add latency. The live rate compensates for clock drift. History keeps original event timestamps.

While the meter is active, Usage keeps a single live SSH session per selected host. After the first read it collects changes to recent logs. A known disconnect stops that host’s speed immediately. Usage retries automatically and retains synced requests in memory. Turn off a host’s switch to exclude it from live totals. The minus button removes it from both live and historical collection.

After three seconds without a fresh sample, the cockpit shows **Sync delayed** and holds just that host’s last speed and agents. Other devices keep updating. The reading expires when the original sample is six seconds old or immediately on a confirmed disconnect. Held readings never add tokens to totals or reports.

All hosts shows local usage, additional deduplicated SSH usage and the full total. Codex merges by session ID and Claude by request. After the first scan, the worker parses changed files. Offline hosts retain the last successful snapshot. Press `⌘R` to retry. On Windows with PowerShell, if `python3` opens the Microsoft Store, the worker also checks PATH and the user’s Anaconda and Miniconda installations.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Claude has tokens but no limits | History uses local logs. The limit bars need a [capture snapshot](docs/claude-setup.md). |
| A local command such as `/model` leaves the meter idle | Command messages alone do not start a generation estimate. An expanded prompt that sends a request still counts. |
| The meter vanishes when idle | Disable both timers in **Floating windows → Floating meter → Idle behavior**. An enabled hidden meter still waits for activity. |
| A price or score shows `—` | Check the model and tier in **Prices**. Scores need three timed responses. Tool success requires three known results. |
| No reports after a connection change | Open **Settings → Connections → Check setup**, then reconnect the collectors if necessary. |

## Reference

[Documentation](docs/README.md) · [Mac app](macOS/) · [Collectors and CLI](backend/README.md) · [Tests](tests/) · [Build tools](scripts/)

From a checkout, use the `backend/` prefix for commands such as `python3 backend/codex_usage.py local-usage`. The two root Python launchers keep existing Claude automation working. Installed apps need no configuration changes.

[Development and checks](docs/development.md) · [Radar rules](docs/radar.md) · [CLI and SSH commands](docs/cli.md) · [Legacy web API](docs/web-dashboard.md)

The Codex collector derives from [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage). Frederick Zou independently maintains the native app and additional integrations. The [MIT license](LICENCE) retains both copyright notices. The [vehicle artwork and motion data](macOS/Resources/vehicles.json) come from [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) under MIT. Its design, performance metrics and price data also inform this project. This project is independent of OpenAI and Anthropic.
