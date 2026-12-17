# Codex degradation radar

[Quick start](../README.md) · [中文](radar.zh-CN.md)

Radar reads the published total-score panel on the
[Codex Radar homepage](https://codexradar.com/#stationmaster-round).
It is enabled by default and can be paused in Settings.

## Data and display

- The five-task board adds 奶龙. The adapter reads published totals, verifies
  the configuration and grading counts, and skips the historical four-task
  table inside the disclosure. The cache distinguishes the two benchmarks.
- Cards use two decimals and a fixed **score / 150** bar, with gaps at 50 and 100.
  A colored top edge becomes a full outline on hover. Zero is `0.00`; an unscored
  configuration is `—`. Old IQ/RadarBench snapshots are not valid fallback data.
- Only on a standalone four-task board missing GPT-6.3 Astra can the app show a newer round from the
  [live feed](https://codexradar.com/api/iq-progress/results). This row is marked **Provisional**
  with its observation time. The [site’s scoring rules](https://codexradar.com/assets/iq-live-results-contract.mjs)
  require all four grades for a total. Missing grades display as `—`. The published row supersedes the preview.
- When present, `persistent` appears before ultra → max → xhigh → high → medium → low.
  Earlier boards keep six columns. Unsupported cells stay empty and narrow windows scroll all rows together.
- Local sync time and the source test period are separate. The latter is converted
  from Beijing time to the Mac's timezone; syncing does not imply a new test round.

## Refresh and cache

The worker requests the homepage every four hours while the app and source are
running. Automatic app polls read the snapshot. Manual refresh fetches the homepage immediately or waits for an ongoing fetch. It never postpones the next scheduled check. Each fetch has a 20-second
socket timeout. The homepage is capped at 4 MiB and the provisional feed at 16 KiB. Transient errors (including HTTP 502/503/504) get
at most two extra attempts after 1 and 3 seconds; certificate/parse errors do not.

If the live feed fails while the published round stays the same, the last preview keeps its original timestamp.
Failed homepage cycles retain the last valid snapshot and retry after 15, 30, 60, 120, then
240 minutes. Invalid, incomplete or older panels cannot replace the cache. Pause/quit
interrupts retry waits; sleep/offline time may delay work. Source HTML changes may
require an adapter update.

The cache is `codex_radar_snapshot.json` under the [public cache directory](development.md#configuration).
For a manual source-checkout update, quit Usage first, then reopen it afterward:

```sh
python3 codex_radar.py --force
# Optional path override:
python3 codex_radar.py --cache /tmp/radar.json --force
```

These are community assessments, not account usage or official model ratings.
