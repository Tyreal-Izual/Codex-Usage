# Claude usage and subscription limits on macOS

[Quick start](../README.md) · [中文](claude-setup.zh-CN.md) · [Privacy](privacy.md)

Enable **Claude Code + Desktop** in **Settings → Data sources**. Check which number you need before installing anything.

| What you want | Where Usage reads it |
| --- | --- |
| Token history and live output | Local records in `~/.claude/projects`. The meter separates identifiable Desktop activity from Code. No capture installation is needed. |
| Five-hour and seven-day subscription limits | A filtered snapshot at `~/.claude/usage-dashboard.json`. The weekly total covers all models. A model-specific allowance such as Fable never replaces a missing total. |
| Process traffic | Local `nettop` counters. Code and Desktop share one Claude row in **Network traffic**. |

A reply without a final stop reason appears as unfinished. Menu, daily history, quota estimates and public reporting count the completed message only once. Interrupted messages can remain unfinished. In-flight speed can still be estimated.

## One Claude meter or two

In [Floating windows](../README.md#live-activity-and-floating-meter), **Claude** combines Code and Desktop. Choose **Claude Code** or **Claude Desktop** for just one client. If you split an all-source meter before Desktop activity appears, the Claude meter still covers both. Split that meter once Desktop is detected to see two rates. The clients continue to share one process-traffic counter and one subscription window. Adding their displayed traffic would double count it.

## Local commands and tool results

Local commands such as `/model` can write user-shaped lines without sending a request. Usage ignores their command wrappers when detecting generation. A custom command that expands to a real prompt can still start a request. A completed Claude tool result without an error flag counts as successful. An unfinished tool call stays outside the success rate.

## Status line capture

Install Usage first. The commands below check both Applications folders used by the [one-command installer](../README.md#one-command-install). For a custom destination, set `APP` to the installed app path.

```sh
APP="/Applications/Usage.app"
if [ ! -d "$APP" ]; then APP="$HOME/Applications/Usage.app"; fi
HELPER="$APP/Contents/Resources/helper/usage-helper"
"$HELPER" --statusline --status
"$HELPER" --statusline --install
"$HELPER" --statusline --status
```

Complete a response in a compatible Claude Code client, then refresh Usage. The hook waits for a payload with usable limits. An existing custom status line is preserved unless you explicitly add `--force` to the install command. Reinstall if you move Usage.

For a local build, replace `/Applications/Usage.app` with the actual bundle path. From a checkout, use `python3 backend/claude_usage_statusline.py` in place of `"$HELPER" --statusline`. The app shows the appropriate install command when a snapshot is missing.

## Optional scheduled refresh

The refresher respects an explicit year in a reset date such as `Jan 1, 2027 at 4pm`. The compact menu row shows the weekday. Hover over the bar to inspect the full reset time.

This method runs the signed-in Claude CLI's `/usage` screen without sending a prompt or resuming a conversation. It requires `expect` and a project you already trust in Claude. Startup hooks may run. The helper never accepts trust prompts automatically.

In the same terminal, change into that trusted project before running these commands. The first checks a single capture. Install the schedule only if you want recurring checks.

```sh
"$HELPER" --refresh-claude --once --force --project-dir "$PWD"
"$HELPER" --refresh-claude --install --project-dir "$PWD"
"$HELPER" --refresh-claude --status
```

From a checkout, substitute `python3 backend/claude_usage_refresher.py` for `"$HELPER" --refresh-claude`. The per-user job checks every minute while logged in and awake. It usually refreshes at ten minutes, checks shortly after a recorded reset and backs off for 5–40 minutes after failures. Reinstall after moving the app, trusted project or CLI.

## If limits are missing or stale

- **Settings → Connections → Check setup** shows the configured paths and whether a snapshot exists. Keep [environment overrides](development.md#configuration) consistent between capture and Usage. The snapshot includes limit percentages, reset times and metadata such as model or plan when available.
- Automatic dashboard polling reads the snapshot. `⌘R` can also run `/usage` with `CLAUDE_USAGE_PROJECT_DIR` or a scheduled job’s trusted project for the same snapshot. With neither configured, it rereads local history and the saved snapshot.
- A failed capture retains the last available limits and timestamp. The default stale threshold is 15 minutes. If the snapshot is stale or missing and the CLI confirms logout, sign in with `claude auth login`. Missing executables and timeouts leave login state uncertain.

## Remove capture or scheduling

The two registrations are independent. Run the line for the feature you want to remove with `HELPER` defined as above.

```sh
"$HELPER" --refresh-claude --uninstall
"$HELPER" --statusline --uninstall
```

Disabling the Claude source in Usage leaves these registrations in place. See [aggregation rules](development.md#data-boundaries) for local and SSH history.
