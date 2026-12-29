# Codex degradation radar

[Quick start](../README.md) · [中文](radar.zh-CN.md) · [Privacy](privacy.md)

The dashboard reads the published total-score panel on the [Codex Radar homepage](https://codexradar.com/#stationmaster-round). Use **Settings → Data sources → Codex Radar** to pause the public feed. It starts enabled.

| Where you see a number | Meaning |
| --- | --- |
| Codex Radar in the dashboard | Community assessment of a model configuration, displayed on a 150-point scale |
| Score in the menu's Agent row | [Local response and tool measurements](development.md#performance-card) with 1,000 as the reference level |
| Menu bar and Neon cockpit | Combined output in tok/s for the selected live devices and sources |
| [Floating meter](../README.md#live-activity-and-floating-meter) | The meter’s output in tok/s or API-equivalent cost per second. The optional performance line shows the highest applicable local agent score. |

The **Prices** pane has its own daily update switch. Pausing Radar leaves that switch unchanged. Radar requests do not upload your local sessions, speeds or agent scores.

The separate [API pane](../README.md#api-reporting-and-previews) controls opt-in speed sharing. It starts off on every launch. Reading the public feed never opts you in.

## Data and display

- The five-task board adds 奶龙. The adapter reads published totals, checks configuration and grading counts, and skips the historical four-task table in the disclosure. Separate cache identifiers distinguish the two benchmarks.
- A card shows two decimals on a fixed **score / 150** bar, with gaps at 50 and 100. Its colored top edge becomes a full outline on hover. `0.00` means a recorded zero and `—` means an unscored configuration.
- The standalone four-task board has one exception. When it omits GPT-6.3 Astra, the adapter can preview a newer round from the [live feed](https://codexradar.com/api/iq-progress/results). **Provisional** and the observation time identify it. The [scoring rules](https://codexradar.com/assets/iq-live-results-contract.mjs) require all four grades. Missing grades display as `—`. A published row supersedes the preview.
- The order is `persistent → ultra → max → xhigh → high → medium → low` when the first tier exists. Earlier boards use six columns. Unsupported cells stay empty. Narrow windows scroll rows together.
- The display separates local sync time from the source test period. Usage converts the latter from Beijing time to the Mac's time zone. A successful sync can return the same round.

## Refresh and cache

While the app runs with the source enabled, a dedicated worker checks every four hours. Routine dashboard polls read the snapshot. Press `⌘R` to fetch now or join a running fetch. Manual checks preserve the next automatic deadline.

Each request has a 20-second socket timeout. The adapter caps homepage data at 4 MiB and provisional results at 16 KiB. Transient errors including HTTP 502, 503 and 504 allow two extra attempts after 1 and 3 seconds. Certificate and parsing errors skip these retries.

If the public feed fails during the same published round, the preview retains its original timestamp. Failed homepage checks keep the last valid snapshot and retry after 15, 30, 60, 120 and then 240 minutes. Pausing or quitting interrupts retry waits. Sleep and offline periods can delay collection. The adapter rejects older, invalid and incomplete panels and retired IQ/RadarBench data. Site layout changes may require an adapter update.

The snapshot lives at `codex_radar_snapshot.json` in the [cache directory](development.md#configuration). To refresh it from a checkout, quit Usage first and reopen it afterward. Choose one of the following commands.

```sh
python3 backend/codex_radar.py --force
# Or use a separate cache file
python3 backend/codex_radar.py --cache /tmp/radar.json --force
```
