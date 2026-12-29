# Legacy Codex CLI reference

[Mac app](../README.md) · [中文指南](../README.zh-CN.md) · [Legacy web interface](web-dashboard.md)

Run these commands at the checkout root with Python 3.10 or later. The CLI produces snapshots. Use the [Mac app](../README.md#live-activity-and-floating-meter) for live speed, independent meters and performance cards. Splitting a meter leaves CLI totals, SSH targets and export settings unchanged.

## Reports

| Command | Report |
| --- | --- |
| `python3 backend/codex_usage.py menu` | Interactive terminal menu |
| `python3 backend/codex_usage.py all` | Reset credits, local history and online usage/profile |
| `python3 backend/codex_usage.py local-usage --days 60 --top 20` | Local metadata without network requests |
| `python3 backend/codex_usage.py host-usage --host devbox` | Local and SSH session usage as deduplicated JSON |
| `python3 backend/codex_usage.py online-usage` | Signed-in account limits and profile |
| `python3 backend/codex_usage.py resets --warn-days 14` | Reset credits and expiry warnings |
| `python3 backend/codex_usage.py api-usage --group-by model` | Organization API usage with `OPENAI_ADMIN_KEY` |
| `python3 backend/claude_usage.py --json --days 30` | Claude history and available local [limit snapshot](claude-setup.md) |

With no command, `backend/codex_usage.py` opens the menu if both input and output are terminals. Redirecting either selects `all`, which includes online queries. Choose `local-usage` explicitly for an offline Codex check.

- Run `python3 backend/codex_usage.py <command> --help` for command-specific flags. Standard reports accept `--json` or `--no-colour`. The dedicated `host-usage` command always prints JSON.
- `--days` limits local daily rows. For the Admin API it selects a lookback period. Admin cost data requires daily buckets. Use `--no-costs` for usage only.
- For SSH, first verify the host key and configure noninteractive authentication. Repeat `--host` for multiple machines. The CLI reads the aliases you pass on this invocation independently of the Mac app's saved list.

The CLI export command uses dashboard reports. For live agent scores, speed samples and tier estimates, open the Mac menu bar panel.

## Export

```sh
python3 backend/codex_usage.py export --report local-usage --format json --output-dir ./exports
```

The supported formats are `txt` (default), `json` and `csv`. Choose `all` (default), `resets`, `local-usage`, `online-usage` or `api-usage`. Without `--output-dir`, exports go to `CODEX_USAGE_EXPORT_DIR` or `~/Downloads/codex-usage`. To save SSH output, redirect the JSON from `host-usage` to a private file.

## Bundled CLI on macOS

The release includes Python. For a source build, replace `/Applications/Usage.app` below with the actual app path.

```sh
APP="/Applications/Usage.app"
if [ ! -d "$APP" ]; then APP="$HOME/Applications/Usage.app"; fi
HELPER="$APP/Contents/Resources/helper/usage-helper"
"$HELPER" --codex local-usage --no-colour
"$HELPER" --codex export --report local-usage --format json --output-dir ./exports
```

[Configuration](development.md#configuration) · [Data scope](development.md#data-boundaries) · [Privacy](privacy.md) · [Historical screenshots](screenshots.md#historical-screenshots) · [License](../LICENCE)
