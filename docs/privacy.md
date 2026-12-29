# Privacy and limitations

[English guide](../README.md) · [简体中文](privacy.zh-CN.md) · [Data boundaries](development.md#data-boundaries)

Usage connects the SwiftUI app to its Python helper with private pipes. The native app opens no HTTP listener. The [legacy web server](web-dashboard.md) runs separately.

## Installation

The optional [Terminal command](../README.md#one-command-install) executes the repository’s [install.sh](../install.sh) from GitHub. It fetches the ZIP and checksum from GitHub Releases. The installer checks application metadata and signature locally. It does not read session logs or account credentials, install a background agent or change macOS security settings. By default it opens Usage after verification. Use `--no-launch` to install only. The app’s normal data-source settings take effect when it opens.

Starting with v0.3.3, the packaged Mac app checks the public GitHub Releases API for this repository. Automatic checks start enabled and can be disabled under **Settings → About**. Checks use an ephemeral connection without GitHub credentials, account details, usage metrics, cookies or a device ID. GitHub can see your IP and request times. Last check time, skipped version and public release metadata are stored locally. This is independent of speed sharing and price updates.

Only **Update and Restart** requests the ZIP and SHA-256 file. The updater accepts HTTPS on allowlisted GitHub hosts, verifies the archive, app identity, compatible OS and code signature, and uses a bundled helper for the handoff. The helper runs once and requests no administrator privileges. The checksum and ZIP are hosted by the same publisher. The ad-hoc signature checks integrity and does not establish an Apple-verified publisher identity.

## Control collection

| Goal | What to do |
| --- | --- |
| Pause the live log reader | Close the menu panel, turn off **Show live tok/s in the menu bar** under **Settings → Menu bar**, and disable the floating meter, neon cockpit, public reporting and local simulation. An automatically hidden meter still waits for activity. |
| Exclude a device from the meter | Switch it off under **Connections → Live token speed**. Dashboard history has a separate scope. |
| Limit dashboard queries | Disable individual providers under **Data sources**. Turning off **General → Refresh automatically** stops scheduled dashboard polls. Manual refresh, the live meter and Radar have separate triggers. |
| Stop process sampling | Turn off **Network traffic → Sample Codex and Claude processes**. This disables agent traffic wake-up. Meters set to Mac traffic can still wake on interface activity. Disable the main network switch to stop interface sampling too. |
| Hide project and thread names | Turn off **Menu bar → Project folders and SSH thread names**. This affects the menu and cockpit. SSH labels can still appear on screen. Review JSON exports separately. |
| Stop the app | Quit with `⌘Q`. Closing the window leaves Usage running. Independently installed Claude capture and refresh jobs have [separate removal commands](claude-setup.md#remove-capture-or-scheduling). |

## Local data and previews

- Automatic scaling stores each source mix’s current limit and next adjustment time, plus the time fixed mode paused the clock, in local preferences. Live readings include in-flight estimates. Reset a limit in **Settings → Floating windows**. Demo and settings examples do not train the scale. Limits and timing stay on this Mac.
- **SSH thread names** follow the existing project-name preference, on by default. For agent rows in the cockpit or open menu, the Mac requests names by opaque identifier over the existing SSH connection. Only explicit name metadata is used, including Codex thread names and Claude custom or automatic titles. Names can reveal what you are working on. They stay in memory, capped at 96 characters, and are excluded from public reports, history and exports. Turning off the preference hides them immediately and stops requests on the next poll.
- Neon cockpit is off by default. It reuses enabled live sources. SSH workers can include a hashed parent link for grouping while the board is on. This field never enters API reports. The settings illustration uses synthetic readings. The cockpit holds up to five minutes of speed samples in memory for range switching. It shows two minutes by default. The trace stays on this Mac and is discarded when the app quits. Turning on the cockpit does not enable public reporting.

- With costs enabled and this Mac selected, the open menu can read up to 14 days of local Codex and Claude usage metadata for subscription estimates. These estimates stay in memory. SSH spend is excluded. No extra sign-in or provider requests are needed.

- The helper reads usage metadata from Codex and Claude logs and the Codex thread database. It leaves transcripts unchanged. Conversation text is excluded from the UI and exports. Live counters and timing stay in memory. Meter preferences, including position, are saved locally.
- Agent performance uses token counts, timing and tool results. Claude results without an error flag count as successful. Codex outputs without a recognized status remain unknown. Up to 64 recent tool records per session stay in memory. Process-local hashes of tool names and inputs help distinguish retries. Tool arguments, results and hashes stay out of the UI payload. Performance scores stay local. Live speed sharing requires separate confirmation under API.
- Meter names, custom titles, appearance and display positions are preferences stored on this Mac. A meter’s source selection controls its local readouts. Overlapping meters share the same SSH streams and deduplicated responses. Meter names, titles, layouts and display filters stay out of public reports. Public sharing has a [separate device scope](#public-reporting-and-local-simulation).
- The open menu can sample CPU and memory. The menu, visible **Network traffic** page and meters set to Mac traffic can sample interface counters about once per second. The network page alone can run with live log reading paused. A meter set to Mac traffic can wake on activity from any application. Choose agent traffic to restrict wake-up to the selected local process families, or turn off the upper readout.
- With agent sampling enabled, the menu, network page and meters set to agent traffic request local `nettop` byte counters about every two seconds. Usage groups process names by prefix. Both Claude clients share a counter. Child tools may be missing and unrelated processes with the same prefix may be included. These samples contain no packet contents or destinations. Totals can reset after a gap or source change.
- `--demo` uses synthetic reports, skips the helper and leaves saved settings unchanged. **Preview effects** simulates only the two dials. It leaves ongoing collection and totals unchanged. Selecting a different intensity in normal mode saves that preference.

### SSH hardware on Overview

Hardware sampling is opt-in per configured SSH host. Usage keeps the platform, optional display name and card order in local settings. Dragging a row within Usage transfers only its position and a temporary list identifier. A separate SSH session runs a temporary read-only collector and returns hardware readings including CPU and GPU models, system-wide network rates, volume names and free space. The latest sample stays in memory. Hardware data is excluded from history, dashboard JSON exports and public speed reports. Closing or leaving Overview stops renewing the eight-second sampling lease. Removing a host clears its hardware selection and display name.

### Usage history cache

Overview requests 30 days of usage and the previous 30 days for comparison from this Mac and configured SSH hosts. The full history page defaults to the same devices. Its device filter applies only to that page. Temporary read-only tasks return hashed identities, timestamps, models, counts and service tiers. The history page keeps request fingerprints in memory for deduplication. A single-host CSV includes the selected SSH name. Review it before sharing. The cache directory contains scope-specific `usage-history-v3-*.json` files for daily source and model aggregates, timing, estimated costs and cache validation metadata. On first use of a scope, v0.3.17 reads existing `usage-history-v2-*.json` files without modifying them. The new cache can store a single checksum of a group of identities per day and client family. No per-request identifiers or lists are stored. When counts fall, missing logs, offline devices or uncertain matches cause the previous closed-day totals to be retained. The existing process sampler stores daily bytes by source in `daily-traffic-v1.json` for up to 740 sampled dates. Disable process sampling to stop accumulation. Neither file contains message bodies, tool arguments, project paths or session IDs.

## Connections and stored files

| Source | What crosses the boundary |
| --- | --- |
| Codex | Read-only queries reuse the signed-in account. Subscription endpoints are unofficial and may change. An optional Admin API key enables organization reports. Diagnostics and exports omit raw HTTP error bodies and invalid JSON excerpts while retaining status codes and parse errors. |
| Claude | The optional status line writes a filtered limits snapshot. Scheduled or configured manual refresh can launch the signed-in CLI and run `/usage`. No prompt is sent. Client startup can invoke configured hooks or network requests. |
| Isambard and Radar | Usage requests public pages without attaching account details or transcripts. HTTPS uses certificate and hostname verification. Setup checks inspect configuration without reading credentials. Optional HTTPS checks contact public endpoints. |
| Model prices | About one minute after launch, the app checks whether a daily price update is due. It fetches the public Agent Speed JSON from raw.githubusercontent.com with cdn.jsdelivr.net as a fallback. The request contains no account, model selection or usage data. Disable automatic checks under **Settings → Prices**. A manual check still works. |
| SSH | Existing OpenSSH settings provide authentication. A read-only Python worker returns usage metadata such as session IDs or hashed request identities, models, timestamps, counters and file signatures. Credentials, project paths and conversation text stay on the remote host. No remote installation is required. |
| Live SSH | Selected hosts use temporary Python workers while a meter needs data. Each worker sends hashed identifiers, request timing, token and cache counters, model, effort, tier, activity state, tool timing, outcomes and session-local repeat group numbers. Tool names, arguments and output, project names and raw request IDs stay remote. The Mac computes prices. Workers send separate yes/no flags for review pricing and known local runtimes. Account IDs and custom provider names stay remote. Live snapshots stay in memory. |

The default Mac cache is `~/Library/Caches/codex-usage`. Public service snapshots and the private `ssh-usage` and `claude-ssh-usage-v2` subdirectories share this root. Version 0.3.16 uses new Claude request fingerprints. Connect to each host once after upgrading to restore offline Claude details. Older snapshots remain on disk and are kept separate. The last successful host snapshot supports offline viewing. See [path overrides](development.md#configuration) and [Claude snapshot settings](claude-setup.md).

Saved days can outlive their source logs. Usage compares daily request counts within the same device selection, enabled providers and Mac time zone. It marks retained days even if a host is offline. Legacy v1 files lack time zone information and remain on disk, separate from current totals. A confirmed rebuild replaces saved totals for this scope with the loaded range. Removing the cache deletes saved aggregates. A rebuild never deletes logs.

SSH clock samples and missing-directory labels stay on the Mac. Hovering a scored cockpit row requests the selected performance details over the private pipe. The local quota reader compares process-local account markers to avoid combining identified Codex accounts. None of these fields enter public speed reports.

## Public reporting and local simulation

### Local preview fields

Local preview fields start off. They affect only sample tests and simulation. Copying the public selection to the preview is a one-way action. Stop simulation before changing them. Preview and public model fields use canonical catalogue IDs across all providers, including third-party models. Known local runtimes use `local` and unresolved names use `unknown`. Raw request IDs, aliases and custom route names stay private. The optional cost total includes priced third-party requests. Generating counts are instantaneous. Requests and costs cover a single reporting window. When more than 16 models are active, the top 15 by output are listed and the rest share one `other` row. A lower advertised cap reduces that list. Oversize reports omit optional fields with a notice. Each window produces at most one report.

Quota preview uses existing recent five-hour and seven-day snapshots and local logs, with a random tag per provider per simulation. It includes local window costs even when cost preview is off. It may include the top three models by cost when model preview is enabled. No vendor query, account ID, account email, credentials or window token breakdown is added.

### Public reporting

Both switches start off on every launch and are mutually exclusive. Demo mode cannot publish. Settings store the editable nickname and a random device ID. Public reporting uses a dedicated Mac Keychain signing key and a new run ID per start. The Mac remembers the registration state, device ID, service, public key fingerprint, last confirmed nickname and time of the last recovery attempt. This lets the uploader reuse the identity after a disconnect. The private key stays in Keychain. The connection counters cover only the current sharing session. Starting a new session resets the counters. Treat the device ID and signed headers as private.

Only a confirmed start checks discovery at `deng.codexradar.com` and authorizes registration, rename and reporting at `speed-api.codexradar.com`. Redirects and changed destinations are rejected. The v1 wire format requires the AgentSpeed client literal. The public User-Agent identifies Usage.

Required data covers all configured devices for enabled providers, including those hidden in the meter. This includes public identity, app and OS versions, times, activity, rates, peaks, estimate share, agent counts, request and token increments, measured duration and dial level. Registration includes a public key. Hostnames, SSH addresses, project names, conversations, network traffic, raw account IDs and credentials are excluded.

**Optional public fields** start off. Settings remember the selected groups independently of the local simulator. Only a confirmed run sends data. The uploader checks server support again on reconnect. It can share source counts and rates, canonical model IDs with client categories and generating counts, requests by model and client, speed modes, reasoning effort, performance scores and timing statistics, API-equivalent costs and subscription windows. The four per-model breakdowns require model IDs. Clearing models clears all four. The **Review requests** button shows the most recent accepted report.

**Subscription windows** include plan, percentages, reset countdown and local window costs and estimates even if the separate cost group is off. Model mix requires the models option. No per-window token breakdown is sent. Only when sharing this group, the helper can read the local Codex account ID and Claude CLI organization and account IDs to derive a 16-character service-specific tag. The same account can be linked across devices at this service. Missing IDs use a random per-install value stored in local settings. Raw IDs, that value and login credentials never enter the report. Stale or ambiguous windows are omitted.

Your nickname and speed can be public. The service can see your IP and activity times. During normal delivery, one unsent window may wait in memory for up to 15 seconds or the shorter service limit. Usage discards that window before reconnecting. A new run starts from a fresh baseline. Requests with uncertain outcomes are never replayed. Error text omits payloads and device identifiers. Turning off sharing or quitting cancels pending attempts. Neither consent nor retry state is persisted. Previously received data follows the [service policy](https://deng.codexradar.com/agent-speed/privacy/). Closing the window keeps the app running. The separate simulator uses an ephemeral identity. Local request views stay in memory except for explicit clipboard copies.

## Before sharing

The menu copy button writes the time and aggregate input, output and request counts to the clipboard. Dashboard JSON exports include reports, timestamps and errors, and can contain local paths, host names or account metadata. Private `mac-live` readings and the `mac-prices` table are excluded. Review exports and screenshots before sharing. Keep credentials, private caches and account screenshots out of Git.

The file `model-prices-v2.json` stores the validated price table and check times in the cache directory. Usage computes API equivalents locally. Check the provider's statement for actual charges.
