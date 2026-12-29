# Collectors and command-line tools

[Mac app](../README.md) · [CLI guide](../docs/cli.md) · [Development](../docs/development.md)

Run these commands from the checkout root with Python 3.10 or later. The installed Mac app already includes its own helper.

```sh
python3 backend/codex_usage.py local-usage --days 30
python3 backend/claude_usage.py --json --days 30
python3 backend/codex_claude_usage_web.py --check
```

## Source map

| Area | Start here |
| --- | --- |
| Native app | [JSON-lines bridge](native_backend.py), [report dispatcher](usage_reports.py), [source configuration](usage_sources.py), [shared helpers](usage_common.py) |
| Usage accounting | [Log reader](activity_reader.py), [live meter](local_activity.py), [history](usage_history.py), [performance](local_performance.py), [quota estimates](quota_usage.py) |
| Pricing and reports | [Model catalogue](model-prices.json), [pricing](local_prices.py), [windows](report_preview.py), [breakdowns](report_details.py) |
| Codex | [CLI](codex_usage.py), [terminal UI](codex_terminal.py), [session parser](codex_session_usage.py), [host reports](codex_host_usage.py) |
| Claude | [CLI](claude_usage.py), [session parser](claude_session_usage.py), [host reports](claude_host_usage.py), [status line](claude_usage_statusline.py), [refresh job](claude_usage_refresher.py) |
| SSH | [Transport](ssh_usage.py), [live sampling](ssh_live.py), [live worker](live_worker.py), [history sampling](ssh_history.py), [history worker](history_worker.py) |
| Hardware | [Supervisor](ssh_hardware.py), [Linux worker](hardware_linux.py), [Windows worker](hardware_windows.ps1) |
| Public services | [Codex Radar](codex_radar.py), [Isambard](isambard_status.py) |
| Legacy web dashboard | [Server](codex_claude_usage_web.py), [asset loader](dashboard_assets.py), [templates](web/templates/), [CSS and JavaScript](web/static/) |

## Existing checkouts

Add `backend/` to scripts you invoke directly. The two root Claude launchers remain available for previously saved status-line commands and macOS LaunchAgents. [Claude setup](../docs/claude-setup.md) covers new installations.
