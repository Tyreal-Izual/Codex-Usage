**English** · [简体中文](README.zh-CN.md)

# Usage for Mac

See how fast Codex and Claude are writing in the menu bar. Open the dashboard for remaining limits, model usage and session history. The optional floating meter can follow one source or add their output rates together.

[Download for Apple silicon](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest/download/Usage-macOS-arm64.zip) · [Release notes and SHA-256](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest) · [Screenshots](docs/screenshots.md) · [Build from source](docs/development.md#build-and-checks)

![Day and night meters showing lightning around the digits as simulated output jumps from 42 to 154 tok/s](img/macos/day-night.png)

> **[v0.2.1 · Build 13](CHANGELOG.md#v021)** gives the menu dial [13 animated models](img/macos/vehicles.png). Preview any of them in Settings. Screenshots use demo data. See [what runs locally](docs/privacy.md) before enabling additional sources.

## Download

To verify a release, download `Usage-macOS-arm64.zip` and `Usage-macOS-arm64.zip.sha256` from the same [release page](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest). Run `shasum -a 256 -c Usage-macOS-arm64.zip.sha256` in the download directory. Check that the result ends in `OK`. If you are upgrading, quit the previous version with `⌘Q` before replacing it.

1. On an **Apple silicon Mac running macOS 14.4 or later**, unzip the download and move `Usage.app` to Applications. The release includes Python. The app uses an ad-hoc signature and has not been notarized. See [Apple’s opening instructions](https://support.apple.com/en-us/102445) if macOS prompts you.
2. Open Usage and press `⌘,` for **Settings → Data sources**. On first launch, Usage detects local Codex and Claude installations and enables Isambard and Codex Radar. Either client works independently.
3. Click the arc and rate in the menu bar to open the [live panel](img/macos/menu-en.jpg). Select **Floating meter** in the footer to enable the always-on-top dial. Press `Esc`, click outside or click the menu bar icon again to dismiss the panel.

**Try it with sample data.** Quit Usage with `⌘Q`, then run this in Terminal. Demo mode leaves account files and saved preferences untouched. Quit and reopen normally to return to your data.

```sh
open /Applications/Usage.app --args --demo
```

## Use

| In the menu | What to look for |
| --- | --- |
| Menu bar | The combined local output rate in tokens per second (tok/s). The number updates with the panel closed. Switch to an icon only in Settings. |
| Live chart | Choose 1, 2 or 5 minutes. The default is 2. Hover to inspect a sample. Dashes and hatching mark estimates. |
| Sources | Today's output, estimated costs and available five-hour and weekly limits. The panel shows reset weekdays. The main window keeps the countdowns. |
| Agent | Solid dots pulse during generation and tool use. Idle parents show a gray ring and idle subtasks a solid gray dot. Both stay still. Hover for details, click to pin the card and click again to dismiss it. Choose score, relative speed or average speed in Settings. |
| Today | Output, input including cache, requests, average speed and peak. **History** shows up to 14 of the most recent local daily rows for the selected client. |
| Network and system | Transfer rates appear during traffic. CPU and memory sampling runs only while the panel is open and the section is enabled. |

**Speed** combines concurrent output over the last three seconds, including first-token latency. During generation, recent responses inform the estimate. Usage corrects it as token records arrive. Live totals cover this Mac and use the local request end date. The chart continues across midnight. A warning flags unreadable complete records. Dashboard totals can differ because of session dates, archives and SSH deduplication. See [data boundaries](docs/development.md#data-boundaries).

**Agent scores** use 1,000 as a reference and up to 20 timed responses from the last 30 minutes. Fewer than three produce `—`. Relative speed compares recent throughput with today's average for that source and model. One bolt in an agent row indicates Fast (including `priority` and `highspeed`), two indicate Superfast (including `ultrafast`). These badges require an explicit tier in the log. The meter’s lightning responds to changes in speed.

## Local activity and floating meter

| Setting | Default behavior |
| --- | --- |
| Visibility and source | The meter starts off. When enabled it combines Codex and Claude. Green indicates Codex, purple covers Claude Code and Claude Desktop. Each family shares one light that pulses during generation and recent output. |
| Appearance | Both dials follow macOS. Choose Day or Night to override them. The dashboard keeps its own colors. |
| Size and scale | 140 pt, 100% opacity and 2,000 tok/s full scale. Choose a 36-segment LED dial or a ring. The dial has 13 active speed tiers. At 154 tok/s it lights about eight segments and reads Car. |
| Idle behavior | Both timers start together. After two seconds the meter fades to 35% of its normal opacity. After four it hides. Set either timer independently or disable both to keep it visible. |
| Wake-up | Generation and enabled process traffic from selected sources wake the meter. The two transfer rows disappear when traffic stops. |
| Effects | Vivid is the default. Fast changes send arcs from the digits to the rim. Max adds branches. Soft keeps rolling digits without lightning. Off and Reduce Motion use static readings. |

- **Settings → Effects → Preview effects** plays an eight-second simulation of the floating meter and menu dial side by side. Set **Vehicle** to **Automatic** for a speed sweep, or pick a model to watch it in motion at a steady rate. The preview works with the meter disabled and leaves usage totals unchanged.
- Hover to restore a faded meter, enlarge it by 5% and see today's output and agents active in the last ten minutes. Moving away restarts the idle timers. With motion disabled, the size stays fixed.
- Drag to reposition or right-click to change appearance or turn the meter off. Usage remembers positions separately for each display. Changing keyboard focus leaves the meter in place. **Reset position** moves it to the focused display. Click-through disables hovering and dragging. Use **Settings → Floating meter** to turn off click-through or reset the position.

Existing settings keep custom size and opacity pairs. Older default pairs migrate to 140 pt and 100%. A meter previously set to stay visible keeps that behavior.

## Costs and network traffic

**Click a price for its breakdown.** A source row shows that source's estimate for today. **Today → API equivalent** combines all enabled local sources. Usage multiplies each category's token count by its USD price per million and divides by one million. Uncached input, cache reads, cache writes and output are priced separately. Rounding happens after aggregation.

Use **Settings → Prices** to search by model or provider. Switch between Standard, Fast and Ultrafast to see prices, long-context thresholds and temporary rates. Usage checks whether an update is due about one minute after launch and every 24 hours thereafter. You can disable automatic checks or select **Check now**. If an update fails, Usage keeps the last valid cache or [bundled price table](model-prices.json). The next live read after an update reprices today's requests.

Click a price to compare request counts and subtotals by tier. At launch the bundled table covers 77 models, including 33 with Fast prices and four with Ultrafast prices. Updates can change this coverage. The recorded request tier takes priority over session settings. Usage treats `priority` as Fast and `superfast` as Ultrafast, applying the applicable rate period at response completion. Missing tier prices are excluded and flagged. Check your provider's statement for actual subscription charges, credits and spending.

| Example | Meaning |
| --- | --- |
| `US$7.46` | Estimated API equivalent of priced requests |
| `≥US$7.46` | Partial total with some unpriced requests |
| `<US$0.01` | Positive estimate below one cent. With unpriced requests too, the label reads `>US$0.00`. |
| `—` | Data unavailable or every request unpriced |

**Settings → Network traffic** separates Mac interface rates from agent process samples. Mac rates already include agent traffic and other apps. Both Claude clients share one process counter. Totals cover observed samples and can reset after a source change or a gap. Turn off process sampling to keep only Mac rates and disable network wake-up. Re-enabling it establishes a fresh baseline and excludes traffic while paused.

## Settings and shortcuts

Press `⌘,` to open Settings. Use the native toolbar at the top to switch between nine panes. The window fits each pane and scrolls when space runs out. Settings follows the macOS light or dark appearance. Switching panes preserves scroll positions and any unsubmitted SSH host entry.

| Settings page | Controls and information |
| --- | --- |
| General | English or Chinese, automatic refresh, interval (15 seconds by default) and daily history rows (30 by default) |
| Data sources | Codex, Claude, Isambard and Codex Radar switches, log locations and online sources |
| Connections | SSH hosts, usage scope, setup checks and collector reconnection |
| Menu bar | Rate, chart, agent metric, project names, prices, history, network and system load |
| [Floating meter](img/macos/meter-en.jpg) | Source, appearance, dial, size, scale, snapping, click-through, idle timers and network wake-up |
| [Effects](img/macos/effects-en.jpg) | Off, Soft, Vivid, Max and individual vehicle previews |
| [Network traffic](img/macos/network-en.jpg) | Mac transfers, process counters and the shared network wake-up switch |
| [Prices](img/macos/prices-en.jpg) | Daily updates, manual checks and searchable model prices by tier |
| About | Build, source code, privacy and third-party notices |

The [dashboard](img/macos/overview-en.jpg) orders sections as **Limits → Isambard → Models → Codex Reset Credits → Radar**. Select **Planned maintenance** to read the schedule. Codex and Claude limits each occupy a full row. Model cards sit side by side when space permits. Expand service details, check credit expiry and look for brief highlights when values change.

**Back to limits** aligns Codex limits with the top. Startup does this once after loading. Refreshes preserve the scroll position. The colored bar shows remaining quota. The white line shows time remaining and moves every 30 seconds without a fetch. A bar past the line means usage is slower than a steady pace. A shorter bar means faster consumption.

- `⌘R` refreshes enabled sources, including SSH hosts, Radar and configured Claude `/usage` capture. **Reconnect** appears after a disconnect or 12 seconds of waiting.
- **Export** saves current reports, update times and errors as JSON. The panel copy button copies only the time, input, output and request count.
- Closing the main window leaves Usage running. Press `⌘Q` to quit. To pause live log reads, close the panel and turn off both the menu bar rate and floating meter. See [privacy and limitations](docs/privacy.md).

## Track Codex and Claude Code on SSH hosts

Local history comes directly from session files. Online Codex limits require an existing sign-in. For Claude subscription limits, [configure capture](docs/claude-setup.md). Local speed works independently of subscription limits and Admin API access.

1. Verify the SSH host key and configure noninteractive key or agent authentication. The remote worker requires Python 3.7 or later.
2. Add an SSH alias or `user@host` under **Settings → Connections → SSH hosts**. For LAN access, allow Usage under **System Settings → Privacy & Security → Local Network**.
3. Under **Show usage for**, choose All hosts (default), This Mac or one remote host. Dashboard views for both clients share the saved scope. The live panel and account limits stay local.

All hosts shows local usage, additional deduplicated SSH usage and the full total. Codex merges by session ID and Claude by request. After the first scan, the worker parses changed files. Offline hosts retain the last successful snapshot. Press `⌘R` to retry. On Windows with PowerShell, if `python3` opens the Microsoft Store, the worker also checks PATH and the user’s Anaconda and Miniconda installations.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Claude has tokens but no limits | History uses local logs. The limit bars need a [capture snapshot](docs/claude-setup.md). |
| A local command such as `/model` leaves the meter idle | Command messages alone do not start a generation estimate. An expanded prompt that sends a request still counts. |
| The meter vanishes when idle | Disable both timers in **Floating meter → Idle behavior**. An enabled hidden meter still waits for activity. |
| A price or score shows `—` | Check the model and tier in **Prices**. Scores need three timed responses. Tool success requires three known results. |
| No reports after a connection change | Open **Settings → Connections → Check setup**, then reconnect the collectors if necessary. |

## Reference

[Development and checks](docs/development.md) · [Radar rules](docs/radar.md) · [CLI and SSH commands](README_OLD.md) · [Legacy web API](WEB_DASHBOARD.md)

The Codex collector derives from [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage). Frederick Zou independently maintains the native app and additional integrations. The [MIT license](LICENCE) retains both copyright notices. The [vehicle artwork and motion data](macOS/Resources/vehicles.json) come from [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) under MIT. Its design, performance metrics and price data also inform this project. This project is independent of OpenAI and Anthropic.
