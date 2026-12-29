# macOS 上的 Claude 用量与订阅额度

[快速开始](../README.zh-CN.md) · [English](claude-setup.md) · [隐私说明](privacy.zh-CN.md)

先在「设置 → 数据来源」开启 **Claude Code + Desktop**。根据需要查看的数据选择采集方式。

| 要查看的数据 | 读取方式 |
| --- | --- |
| token 历史与实时速度 | 读取 `~/.claude/projects` 下的本机日志。实时面板单列可识别的 Desktop 活动。无需安装额度采集。 |
| 5 小时和 7 天订阅额度 | 读取 `~/.claude/usage-dashboard.json` 快照。每周额度取全部模型的总额度，缺失时不会用 Fable 等单个模型的额度替代。 |
| 进程流量 | 读取本机 `nettop` 计数。「网络流量」页将 Code 与 Desktop 合并为一行。 |

没有最终停止原因的回复会标记为未结束。菜单、每日历史、周期估算和公开上报只计入已结束的消息，同一条消息只计一次。被中断的回复可能一直保持未结束状态，生成中的速度仍可估算。

## 如何分开显示两个 Claude 客户端

在[悬浮球设置](../README.zh-CN.md#悬浮球与特效)中选择 **Claude** 会合计 Code 与 Desktop。选择 **Claude Code** 或 **Claude Desktop** 可单独跟踪一个客户端。如果首次拆分时 Desktop 尚无活动，Claude 球仍会覆盖两个客户端。检测到 Desktop 后可再次拆分，分别显示速度。两者仍共用进程流量计数和订阅额度，两球显示的 Claude 网速不能相加。

## 本地命令与工具结果

`/model` 等本地命令会写入用户行。Usage 识别命令包装记录，不会据此显示「生成中」。自定义命令展开后真正发送的正文仍可启动测速。Claude 工具返回结果且未标记错误时计为成功，尚未返回的调用不参与成功率统计。

## 状态栏采集

请先安装 Usage。以下命令会检查[一键安装脚本](../README.zh-CN.md#一条命令安装)使用的两个「应用程序」目录。如果安装时自定义了目录，请将 `APP` 设置为实际的应用路径。

```sh
APP="/Applications/Usage.app"
if [ ! -d "$APP" ]; then APP="$HOME/Applications/Usage.app"; fi
HELPER="$APP/Contents/Resources/helper/usage-helper"
"$HELPER" --statusline --status
"$HELPER" --statusline --install
"$HELPER" --statusline --status
```

在兼容的 Claude Code 客户端中完成一次回复，再刷新 Usage。收到有效额度字段后才会更新快照。默认保留已有自定义状态栏。只有明确要替换时才在安装命令中加 `--force`。移动应用后需重新安装采集。

本地构建时，将 `/Applications/Usage.app` 换成实际的应用路径。直接使用源码时，将 `"$HELPER" --statusline` 换成 `python3 backend/claude_usage_statusline.py`。缺少快照时，应用也会显示安装命令。

## 可选后台刷新

刷新器会保留跨年重置日期中的年份，例如 `Jan 1, 2027 at 4pm`。菜单额度条只显示星期，悬停可查看完整重置时间。

此方式启动已登录的 Claude CLI，读取 `/usage` 画面，不发送提示词或恢复会话。需要 `expect` 和一个已在 Claude 中信任的项目。启动时可能运行客户端钩子。采集器不会自动确认信任提示。

在同一终端先切换到可信项目的目录。第一条命令测试单次采集，需要定时检查时再执行安装和状态查询。

```sh
"$HELPER" --refresh-claude --once --force --project-dir "$PWD"
"$HELPER" --refresh-claude --install --project-dir "$PWD"
"$HELPER" --refresh-claude --status
```

使用源码时，将 `"$HELPER" --refresh-claude` 换成 `python3 backend/claude_usage_refresher.py`。用户已登录且 Mac 唤醒时，定时任务每分钟检查一次，通常约 10 分钟刷新一次。已记录的重置时间过后会优先检查，失败后退避 5–40 分钟。移动应用、项目或 CLI 后需重新安装任务。

## 额度缺失或过期

- 在「设置 → 连接 → 检查配置」核对路径并确认快照文件是否存在。采集工具与应用应使用一致的[环境变量](development.md#configuration)。快照保存额度百分比、重置时间和可用的模型、套餐等元数据。
- 主窗口自动轮询读取快照。按 `⌘R` 时，如果指定了 `CLAUDE_USAGE_PROJECT_DIR`，或为同一快照安装了带可信项目的定时任务，Usage 还可运行一次 `/usage`。两种配置都没有时，只重读本机历史和快照。
- 采集失败时保留上次可用额度和原始时间。默认超过 15 分钟标为过期。若快照过期或缺失，且 CLI 确认已退出登录，请运行 `claude auth login`。CLI 缺失或超时时无法据此判断登录状态。

## 移除采集或定时任务

两项可分别卸载。先按上文定义 `HELPER`，再执行对应的命令。

```sh
"$HELPER" --refresh-claude --uninstall
"$HELPER" --statusline --uninstall
```

在 Usage 关闭 Claude 来源后，已经安装的状态栏和定时任务仍会保留。另见[本机与 SSH 统计口径](development.md#data-boundaries)。
