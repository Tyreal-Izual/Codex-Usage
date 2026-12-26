# Privacy and limitations

[English guide](../README.md) · [简体中文](privacy.zh-CN.md) · [Data boundaries](development.md#data-boundaries)

Usage connects the SwiftUI app to its Python helper with private pipes. The native app opens no HTTP listener. The [legacy web server](../WEB_DASHBOARD.md) runs separately.

## Control collection

| Goal | What to do |
| --- | --- |
| Pause the live log reader | Close the menu panel, turn off **Show live tok/s in the menu bar** under **Settings → Menu bar**, and disable the floating meter. An automatically hidden meter still waits for activity. |
| Limit dashboard queries | Disable individual providers under **Data sources**. Turning off **General → Refresh automatically** stops scheduled dashboard polls. Manual refresh, the live meter and Radar have separate triggers. |
| Stop process sampling | Turn off **Network traffic → Sample Codex and Claude processes**. This also disables traffic wake-up. Disable the main network switch to stop interface sampling too. |
| Hide project names | Turn off **Menu bar → Project folder names**. This affects the visible panel. Review JSON exports separately. |
| Stop the app | Quit with `⌘Q`. Closing the window leaves Usage running. Independently installed Claude capture and refresh jobs have [separate removal commands](claude-setup.md#remove-capture-or-scheduling). |

## Local data and previews

- The helper reads usage metadata from Codex and Claude logs and the Codex thread database. It leaves transcripts unchanged. Conversation text is excluded from the UI and exports. Live counters and timing stay in memory. Meter preferences, including position, are saved locally.
- Agent performance uses token counts, timing and tool results. Claude results without an error flag count as successful. Codex outputs without a recognized status remain unknown. Up to 64 recent tool records per session stay in memory. Process-local hashes of tool names and inputs help distinguish retries. Tool arguments, results and hashes stay out of the UI payload. Usage does not send these scores or live speeds to a leaderboard.
- The open menu can sample CPU and memory. The menu and visible **Network traffic** page can sample interface counters about once per second. The network page alone can run with live log reading paused.
- With agent sampling enabled, those views and an enabled meter waiting for network activity request local `nettop` byte counters about every two seconds. Usage groups process names by prefix. Both Claude clients share a counter. Child tools may be missing and unrelated processes with the same prefix may be included. These samples contain no packet contents or destinations. Totals can reset after a gap or source change.
- `--demo` uses synthetic reports, skips the helper and leaves saved settings unchanged. **Preview effects** simulates only the two dials. It leaves ongoing collection and totals unchanged. Selecting a different intensity in normal mode saves that preference.

## Connections and stored files

| Source | What crosses the boundary |
| --- | --- |
| Codex | Read-only queries reuse the signed-in account. Subscription endpoints are unofficial and may change. An optional Admin API key enables organization reports. Diagnostics and exports omit raw HTTP error bodies and invalid JSON excerpts while retaining status codes and parse errors. |
| Claude | The optional status line writes a filtered limits snapshot. Scheduled or configured manual refresh can launch the signed-in CLI and run `/usage`. No prompt is sent. Client startup can invoke configured hooks or network requests. |
| Isambard and Radar | Usage requests public pages without attaching account details or transcripts. HTTPS uses certificate and hostname verification. Setup checks inspect configuration without reading credentials. Optional HTTPS checks contact public endpoints. |
| Model prices | About one minute after launch, the app checks whether a daily price update is due. It fetches the public Agent Speed JSON from raw.githubusercontent.com with cdn.jsdelivr.net as a fallback. The request contains no account, model selection or usage data. Disable automatic checks under **Settings → Prices**. A manual check still works. |
| SSH | Existing OpenSSH settings provide authentication. A read-only Python worker returns usage metadata such as session IDs or hashed request identities, models, timestamps, counters and file signatures. Credentials, project paths and conversation text stay on the remote host. No remote installation is required. |

The default Mac cache is `~/Library/Caches/codex-usage`. Public service snapshots and the private `ssh-usage` and `claude-ssh-usage` subdirectories share this root. The last successful host snapshot supports offline viewing. See [path overrides](development.md#configuration) and [Claude snapshot settings](claude-setup.md).

## Before sharing

The menu copy button writes the time and aggregate input, output and request counts to the clipboard. Dashboard JSON exports include reports, timestamps and errors, and can contain local paths, host names or account metadata. Private `mac-live` readings and the `mac-prices` table are excluded. Review exports and screenshots before sharing. Keep credentials, private caches and account screenshots out of Git.

The file `model-prices-v2.json` stores the validated price table and check times in the cache directory. Usage computes API equivalents locally. Check the provider's statement for actual charges.
