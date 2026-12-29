# Legacy web interface

[Native Mac app](../README.md) · [中文指南](../README.zh-CN.md) · [CLI](cli.md) · [Historical screenshots](screenshots.md#historical-screenshots)

The browser dashboard runs as a separate Python process. Its settings apply to its own tabs. The Mac app shares a private collector across its [floating meters](../README.md#live-activity-and-floating-meter). Adding or splitting a meter leaves the browser dashboard’s filters and refresh interval unchanged. Live multi-device sampling, subscription estimates, [usage history](../README.md#usage-history), [Neon cockpit](../README.md#neon-cockpit) and optional API reporting belong to the native app. The web interface does not expose the private Mac reports.

## Start

From the checkout root with Python 3.10 or later, inspect the options and run the read-only setup check.

```sh
python3 backend/codex_claude_usage_web.py --help
python3 backend/codex_claude_usage_web.py --check
```

Start the server in a terminal and leave it running while using the dashboard.

```sh
python3 backend/codex_claude_usage_web.py --sources auto
```

Open the private access URL printed by the server. Use `Ctrl-C` to stop it. The default bind address is `127.0.0.1:8765`. The startup token sets a browser cookie and is removed from the URL. An API client can use `Authorization: Bearer <token>`. Tokens change on restart. Keep the startup URL private.

All routes check the Host header. A wildcard bind requires an explicit `--allowed-host` and exposes the listener beyond the local machine. The native Mac app requires no web server.

## Startup options

| Option | Default and behavior |
| --- | --- |
| `--sources` | `auto` detects local clients and enables Isambard and Radar. Also accepts `all` or a comma-separated subset of `codex,claude,isambard,radar`. |
| `--default-report` | `all`, `codex-usage`, `claude-usage` or `isambard-status` |
| `--days`, `--refresh` | 30 daily rows (1–365) and 15 seconds between browser polls |
| `--host`, `--port`, `--allowed-host` | Bind address, port and repeatable accepted host name |
| `--cache-dir`, `--quiet` | Override the public cache directory and suppress per-request logging, respectively |
| `--max-workers`, `--max-collectors` | 4 concurrent HTTP workers and 2 distinct collections |
| `--cache-seconds`, `--check` | 5 seconds of whole-report reuse. The check exits after printing setup diagnostics. |

Browser requests load progressively with at most two sections in flight. Tabs share public-source switches until the server restarts. A running fetch can finish after its source is switched off. Use `?report=claude-usage` to select a view. The [shared configuration](development.md#configuration) and [Radar cache rules](radar.md) also apply.

## HTTP API

| Route | Result |
| --- | --- |
| `GET /` or `GET /index.html` | Authenticated dashboard |
| `GET /isambard-maintenance` | Authenticated maintenance page |
| `GET /healthz` | Health and time only, without authentication or account data |
| `GET /api/usage` | Report JSON |
| `GET /api/codex-radar` | Current memory snapshot without an upstream request |
| `GET /api/sources` | Enabled sources |
| `POST /api/sources?isambard=false&radar=true` | Update public sources with `X-Codex-Usage-Action: set-sources` |
| `POST /api/usage?report=isambard-status&isambard_force_refresh=true` | Request a fresh status check with `X-Codex-Usage-Action: force-refresh` |

Pages and data APIs require authentication. The following parameters apply to `/api/usage`.

| Parameter | Values and defaults |
| --- | --- |
| `report` | `all`, `codex-usage`, `claude-usage`, `isambard-status`, `resets`, `local-usage`, `online-usage` or `api-usage` |
| `top`, `days`, `warn_days` | 10 (1–100), configured days (1–365), 7 (0–365) |
| `bucket_width`, `limit` | `1d`, `1h` or `1m` and optional Admin bucket count up to 1,440 |
| `group_by`, `no_costs` | Repeated or comma-separated Admin fields. `true`, `1` or `yes` skips costs. |
| `isambard_force_refresh` | Requires authenticated POST with the action header above |

Forced Isambard fetches are limited to one start per 30 seconds. Admin reports require `OPENAI_ADMIN_KEY`. Disabled sources return `disabled: true`. Combined reports retain complete snapshots. Browser polling reads Claude’s saved limits. Only configured native manual refresh can initiate a new `/usage` capture through the report collector.

See [privacy and limitations](privacy.md) before sharing reports or screenshots.
