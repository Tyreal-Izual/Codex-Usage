# Usage for Mac · Changelog / 更新记录

[English guide](README.md) · [中文指南](README.zh-CN.md) · [Screenshots / 界面截图](docs/screenshots.md) · [Releases](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases)

## v0.3.20

**Apple silicon · macOS 14.4+ · Build 66**

### English

- Claude now keeps timing a reply when an early tool result arrives before another tool call in the same message. A later call switches the meter back to tool activity and stops the generation estimate.
- Live readings, SSH and optional reports wait for more timing evidence when the first tool call in an older log may be incomplete. Recent speed and performance scores can change as more blocks arrive.
- Each reply still counts once. The original accounting date and price timestamp stay fixed. No history rebuild is required.

### 简体中文

- 修复 Claude 同一回复中工具调用与结果交错时的计时偏短问题。后续工具调用出现时，仪表恢复为工具运行状态并停止生成估速。
- 旧格式日志中首个工具调用的耗时尚未确定时，实时测速、SSH 和可选上报会暂缓采用该样本。后续内容到齐后，速度和性能评分随之更新。
- 同一回复仍只计一次，保留原记账日期和计价时间，升级无需重建历史。

## v0.3.19

**Apple silicon · macOS 14.4+ · Build 65**

### English

- The menu bar, floating meters, cockpit, agent rows and SSH hardware cards now show tok/s without the `≈` prefix. Hover over the cockpit speed or a task row to see whether it includes an estimate.
- This display update keeps the Claude timing fixes from v0.3.18. Token counting, deduplication and saved history are unchanged.

### 简体中文

- 菜单栏、悬浮球、霓虹坐舱、任务列表和 SSH 硬件卡片的 tok/s 读数去掉了 `≈` 前缀。悬停坐舱主读数或任务行，仍可查看是否含估速。
- 保留 v0.3.18 的 Claude 测速修复。Token 计数、去重逻辑和已有历史记录保持不变。

## v0.3.18

**Apple silicon · macOS 14.4+ · Build 64**

### English

- Claude speed now uses the last distinct output block of a reply. Repeated token totals on thinking, text and tool blocks count once. The original accounting day and pricing timestamp stay fixed.
- A parent waiting for delegated work no longer adds a speculative speed when tools return. A new API request can still run alongside a child.
- The menu bar, floating meters and cockpit mark readings that include an estimate with `≈`. A cockpit group includes its child speeds.
- Live SSH, history, performance, local simulation and optional reporting share the corrected timing. No history rebuild is required.

### 简体中文

- Claude 测速采用同一回复最后一个有效输出块的时间。思考、正文和工具块携带的重复用量只计一次，原记账日期和计价时间保持不变。
- 父任务等待子任务时停止叠加估速。父任务发起新的 API 请求后，仍可与子任务并行计速。
- 菜单栏、悬浮球和坐舱用 `≈` 标记包含估算的速度。坐舱任务组显示父子任务合计。
- SSH、历史速度、性能评分、本机模拟和可选上报使用相同计时规则，升级无需重建历史。

## v0.3.17

**Apple silicon · macOS 14.4+ · Build 63**

### English

- Codex corrections update the original completion day. A late event ordinal links ID-less archive copies without combining distinct response IDs.
- Claude details keep omitted input counts on the final streaming update and exclude error and synthetic messages. SSH identity changes now transfer only the affected records.
- Public reports and simulation reconcile pending requests before calculating totals, model usage, costs and performance. Corrections to previously counted responses add only positive differences, with zero new requests.
- Daily history reads v2 summaries and writes to a separate v3 cache. If a closed day's request count falls, the saved total is retained unless a complete scan confirms the same identities have merged. No automatic rebuild is needed.
- Source commands now live under `backend/`. The installer URL and existing Claude automation paths stay the same. See the [CLI guide](docs/cli.md).

### 简体中文

- Codex 修正用量时保留首次完成日期。后补的事件序号可以关联缺少 ID 的归档副本，不同正式响应 ID 仍分别计数。
- Claude 详情保留流式终态省略的输入计数，过滤错误及模拟消息。SSH 补全 ID 时只传输发生变化的记录。
- 公开上报和本机模拟在窗口结算前合并已确认的重复请求，再统一计算总量、模型明细、费用和性能。已计入的响应只补记正向差额，不增加请求次数。
- 每日历史可读取旧版 v2 汇总，新数据另存到 v3 缓存。已结束日期的请求数减少时，只有完整扫描能确认同一批记录发生合并，才会调低原汇总。升级无需重建历史。
- 源码命令移入 `backend/`，详见[命令行指南](docs/cli.md)。一键安装地址和已有的 Claude 自动任务路径保持不变。

## v0.3.16

**Apple silicon · macOS 14.4+ · Build 62**

### English

- Claude replays keep the first completion day. Late request and message IDs reconcile across local and SSH logs. Codex matches an ID-less archive copy by thread and event ordinal while keeping separate responses at the same timestamp.
- Public reports and local simulations add only positive corrections to recently reported usage. A correction adds no request. Overlapping tool and response times count once.
- The menu skips unused daily model details. A malformed price cache falls back to bundled rates, and report IDs follow the loaded catalogue.
- After upgrading, reconnect each SSH host once to refresh offline Claude details. Existing daily history and preferences stay in place.

### 简体中文

- Claude 完成记录重放时保留首次完成日期。补全请求或消息 ID 后，本机和 SSH 镜像合并计数。Codex 按会话和事件序号识别缺少响应 ID 的归档副本，同一时刻的独立请求分别计数。
- 公开上报和本机模拟只补记近期已上报用量的正向差额，不新增请求。工具和响应重叠的时间只计一次。
- 菜单跳过未使用的每日模型明细。异常价格缓存会回退到内置价格，上报可用的模型 ID 随价格表同步。
- 升级后，各 SSH 主机需成功连接一次才能刷新 Claude 离线详情。原有每日用量历史和个人设置会保留。

## v0.3.15

**Apple silicon · macOS 14.4+ · Build 61** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.15)

### English

- **Update before the repository moves.** The GitHub repository will change from Codex-Usage to MultiAgent-Usage. This release recognizes both names. Usage.app keeps its name, settings, history and device identity.
- **Upgrade path.** On v0.3.3–v0.3.14, choose Settings → About → Software update → Update and Restart before the rename. After the move, older versions can upgrade using the installer or ZIP.
- **Launch at login.** Enable it in Settings → General to start in the menu bar without opening the dashboard or floating windows. Manual launches keep their own preferences.
- **Model accounting.** The catalogue now covers 214 models from 13 providers in Codex and Claude logs. Mirrored requests count once. Pricing includes free models and DeepSeek off-peak periods.
- **API reports and simulation.** Selecting models now includes recognized third-party IDs. Models beyond the reporting limit share one `other` row. Public sharing still requires confirmation each launch.

### 简体中文

- **请在仓库更名前更新。** GitHub 仓库将从 Codex-Usage 更名为 MultiAgent-Usage。此版本兼容两个仓库名。Usage.app 名称、设置、历史记录和设备身份保持不变。
- **升级方式。** v0.3.3 至 v0.3.14 可在更名前通过「设置 → 关于 → 软件更新」点击「更新并重启」。更名后，旧版用户可使用安装命令或 ZIP 更新。
- **登录时自动启动。** 在「设置 → 通用」开启后，登录 Mac 时仅在菜单栏运行，不弹出主窗口或悬浮窗。手动启动仍沿用原来的设置。
- **模型统计。** 识别 Codex 和 Claude 日志中 13 家厂商的 214 个模型。同一请求的镜像只统计一次。支持免费模型和 DeepSeek 分时计价。
- **API 上报和本机模拟。** 勾选模型后会包含已识别的第三方模型 ID。超出上限的型号合并为 `other`。公开上报仍需每次启动后手动确认。

## v0.3.14

**Apple silicon · macOS 14.4+ · Build 60** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.14)

### English

- **Start in the menu bar.** The first launch after this update leaves the dashboard closed. Click the menu bar icon and choose **Open Usage** at the top left. The gear opens Settings directly.
- **Remember your last session.** Leave the dashboard open when quitting to bring it back next time. Close it before quitting to start in the menu bar. You can also choose a fixed behavior in Settings → General → On launch.
- **Dock icon.** Opening the main window or Settings shows Usage in the Dock. Closing both hides the Dock icon and keeps monitoring active. Floating meters and the cockpit retain their own settings.
- **Upgrade** from v0.3.3 through v0.3.13 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **从菜单栏启动。** 本次更新后首次启动时不弹出主窗口。点击菜单栏图标，再点面板左上角的「打开 Usage」即可查看主窗口。底部齿轮可以直接打开设置。
- **记住上次状态。** 主窗口开着时退出，下次启动会重新打开。先关掉主窗口再退出，下次只显示菜单栏。也可在「设置 → 通用 → 启动时」固定选择「仅菜单栏」或「打开主窗口」。
- **Dock 图标。** 打开主窗口或设置时显示，两者都关闭后隐藏。菜单栏继续监测，悬浮球和霓虹坐舱沿用各自的设置。
- **升级方式。** v0.3.3 至 v0.3.13 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.13

**Apple silicon · macOS 14.4+ · Build 59** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.13)

### English

- **Settings survive updates.** Usage saves initial preferences on this Mac, including settings you leave untouched. Changes save automatically.
- **Isambard starts off** if there is no saved source list. Usage detects local Codex and Claude installations and enables Codex Radar. Your saved selection takes priority, even if you turned off every source.
- **Floating windows.** Older meter and cockpit settings pick up missing options. An invalid setting such as a chart range no longer resets the rest of the layout.
- **Privacy.** Public sharing, local simulation and local preview fields stay off at launch. Demo mode leaves saved preferences untouched.
- **Upgrade** from v0.3.3 through v0.3.12 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **更新后保留设置。** Usage 首次正常启动时会在本机保存初始设置，包括从未手动调整的选项。之后的修改也会自动保存。
- **Isambard 默认关闭。** 没有已保存的来源列表时，Usage 会检测本机 Codex 和 Claude，并开启 Codex Radar。已有选择会保留，包括手动开启 Isambard 或关闭全部来源。
- **悬浮窗。** 升级时自动补齐悬浮球和霓虹坐舱的缺失选项。曲线范围等单项设置无效时，其余布局仍会保留。
- **隐私。** 公开上报、本机模拟和本地预览字段仍在每次启动时关闭。演示模式不修改本机偏好。
- **升级方式。** v0.3.3 至 v0.3.12 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.12

**Apple silicon · macOS 14.4+ · Build 58** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.12) · [Screenshots / 界面](docs/screenshots.md#v0312)

### English

- **SSH thread names** appear in the cockpit, menu and performance card when available. The device label uses SSH hardware → Display name. A short tag distinguishes unnamed threads and threads with the same name on one host.
- **Compact ranking.** Effort levels such as persistent and xhigh stay visible. PERF and tok/s show four digits without commas before switching to suffixes such as 12k. Hover over a row to inspect its model and full rate.
- **Name privacy.** The existing project-name preference also controls SSH thread names and defaults to on. Turn it off under Settings → Menu bar → Project folders and SSH thread names. Names travel over the existing SSH connection for display only. They stay out of public reports, history and exports.
- **Reconnections.** The menu and cockpit share one name request per agent. Late responses cannot restore a previous selection after you hide the names or switch devices.
- **Upgrade** from v0.3.3 through v0.3.11 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **SSH 线程名** 坐舱、菜单栏和性能卡优先显示远端线程名，设备名沿用「SSH 硬件监控 → 显示名称」。未命名或同一台设备上重名的线程会带有简短标记。
- **紧凑排行** 保留 persistent、xhigh 等模式等级。PERF 和 tok/s 最多直接显示四位数字，不加千位逗号。更大的数值缩写为 12k 等形式，悬停可查看模型和完整速度。
- **名称隐私** 沿用原有的项目名显示偏好，默认开启。可在「设置 → 菜单栏」关闭「显示项目文件夹名和 SSH 线程名」。名称仅通过现有 SSH 连接传回本机显示，不进入公开上报、用量历史或导出。
- **断线重连** 菜单和坐舱共用同一任务的名称请求。隐藏名称或切换设备后，晚到的旧响应不会恢复之前的名称。
- **升级方式** v0.3.3 至 v0.3.11 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.11

**Apple silicon · macOS 14.4+ · Build 57** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.11) · [Screenshots / 界面](docs/screenshots.md#v0311)

### English

- **Menu bar shortcuts.** Click the menu bar rate and use Meter or Cockpit to show or hide each display independently. Your cockpit keeps its saved size, chart range and docking preference.
- **Compact controls.** A circle identifies the meter and a square identifies the cockpit. An active control turns mint and its icon fills in. Both controls switch to icons with tooltips when space is tight.
- **API status** stays visible in the menu. Orange means connected. Gray means sharing is off, connecting or waiting to reconnect. The adjacent count tracks devices separately.
- **Stop or cancel a retry.** While sharing is enabled, click anywhere on the API control to stop, including the gap between the icon and text. Starting a new session still requires confirmation in Settings → API.
- **Upgrade** from v0.3.3 through v0.3.10 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **菜单栏快捷开关** 点击菜单栏的速度读数，使用底部的「悬浮球」和「霓虹坐舱」分别显示或隐藏两种仪表。坐舱会保留已选尺寸、实时曲线范围和全屏嵌入偏好。
- **紧凑布局** 圆形代表悬浮球，方形代表坐舱。开启后按钮变为薄荷绿，图标中心填实。空间不足时仅显示图标，悬停可查看名称。
- **API 连接状态** 菜单面板始终显示 API。已连接时为橙色，关闭、连接中或等待重连时为灰色。旁边的设备在线数量单独统计。
- **停止上报和重连** 上报开启时，点击 API 图标、文字或两者之间的空隙均可停止上报并取消重试。重新开启仍需在「设置 → API」确认。
- **升级方式** v0.3.3 至 v0.3.10 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.10

**Apple silicon · macOS 14.4+ · Build 56** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.10) · [Screenshots / 界面](docs/screenshots.md#v0310)

### English

- **Live** now shows two minutes by default in both floating and docked cockpits. Right-click the cockpit or open Settings → Floating windows → Neon cockpit to choose 30 seconds, 1 minute, 2 minutes or 5 minutes. Usage remembers your choice.
- **Speed at a glance.** The dashed line marks the time-weighted average. Max covers the visible trace and Peak tracks today's measured high. Hover over the line to see an earlier rate. The trace stays in memory.
- **Daily history** on Codex and Claude Code now pairs a bar chart with the total, daily average and busiest day. Switch between total tokens, input, output and either Codex sessions or Claude requests. The chart uses the selected local, SSH or combined report.
- **Find a day.** Hover over a bar for the exact count or click it to jump to the corresponding row. The table shows seven rows per page and adds cache and reasoning details when available and space permits.
- **Upgrade** from v0.3.3 through v0.3.9 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **实时曲线** 默认展示近 2 分钟，悬浮和嵌入总览时共用设置。右键点击坐舱，或打开「设置 → 悬浮窗 → 霓虹坐舱」，可选 30 秒、1 分钟、2 分钟或 5 分钟。应用会记住选择。
- **速度读数** 虚线表示按时间加权的平均速度。「最高」对应当前曲线，「峰值」保留今日实测最高速度。指针悬停可查看此前的速度。曲线仅保存在内存中。
- **每日记录** Codex 和 Claude Code 各自的页面新增柱状图、合计、日均和最高用量日期。可切换总 token、输入、输出，以及 Codex 会话数或 Claude 请求数。图表跟随本机、单台 SSH 或全部主机的选择。
- **按日查看** 悬停柱子可看精确数值，点击即可跳到对应记录。明细每页显示 7 条，宽度和数据允许时还会显示缓存和推理用量。
- **升级方式** v0.3.3 至 v0.3.9 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.9

**Apple silicon · macOS 14.4+ · Build 55** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.9) · [Screenshots / 界面](docs/screenshots.md#v039)

### English

- **Smoother Overview scrolling.** The docked cockpit pauses decorative motion while you scroll or when it is out of view. Live speed, agent rankings and the 30-second trace keep updating.
- **Automatic scale** drops by 5 tok/s after one hour below full scale, then by another 5 every 30 minutes. Reaching the limit restarts the timer. Upgrading keeps existing limits and starts a new one-hour timer. Fixed scales and daily measured peaks stay unchanged.
- **SSH hardware** shows four or more enabled machines in a single row. Scroll horizontally or use the arrows to move one card at a time. Offline devices keep their place.
- **No enabled machines?** Overview hides the entire hardware panel. Enable the first device in Settings → Connections → SSH hardware.
- **Upgrade** from v0.3.3 through v0.3.8 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **总览滚动** 嵌入式坐舱在滚动期间及移出可视区域后暂停装饰动画，实时速度、任务排行和 30 秒曲线继续更新。停止滚动且坐舱可见时恢复动画。
- **自动量程** 连续 1 小时未触顶时下调 5 tok/s，此后每 30 分钟再降 5 tok/s。再次触顶会重新计时。升级时保留已有量程，并从首次启动新版起重新计时。固定量程和今日实测峰值不受影响。
- **SSH 硬件监控** 启用 4 台及以上设备时，卡片保持在一行。横向滑动或点击左右箭头即可逐台浏览，离线设备保留原有位置。
- **自动隐藏** 没有启用设备时，总览隐藏整个硬件监控栏。可从「设置 → 连接 → SSH 硬件监控」启用第一台设备。
- **升级方式** v0.3.3 至 v0.3.8 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.8

**Apple silicon · macOS 14.4+ · Build 53** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.8) · [Screenshots / 界面](docs/screenshots.md#v038)

### English

- **Reporting reconnects** reuse the device ID and Keychain signing key. This reduces unnecessary registration requests after timeouts, network interruptions and local collector restarts.
- **Device recovery** registers an existing device again only when the service explicitly returns `unknown_device`, at most once per hour. Nickname changes use a separate signed update.
- **Settings → API** shows reconnects, identity reuse attempts, registration requests and rate limits for the current sharing session. Review requests shows the latest accepted report even when no registration was needed.
- **Sharing stays off at launch.** Your selected fields are saved locally. After a reconnect, Usage checks server support again and starts a fresh reporting window without replaying earlier requests.
- **Upgrade** from v0.3.3 through v0.3.7 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **上报重连** 沿用原设备 ID 和钥匙串中的签名密钥，减少请求超时、网络中断或本机采集器重启后产生的重复注册请求。
- **设备恢复** 只有服务端明确返回 `unknown_device` 时，已有设备才会补注册，每小时最多一次。修改昵称会单独发送签名请求。
- **连接计数** 在「设置 → API」查看本次上报的重连、身份复用、注册请求和限流次数。复用身份后也可点击「查看请求」核对最近一份已接收的报文。
- **启动时默认关闭上报** 已勾选的字段保存在本机。重连时会重新检查服务端支持的字段，并从新的统计窗口开始上报，不重发旧请求。
- **升级方式** v0.3.3 至 v0.3.7 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.7

**Apple silicon · macOS 14.4+ · Build 51** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.7) · [Screenshots / 界面](docs/screenshots.md#v037)

### English

- **Settings → API → Public report fields** lets you choose sources, models, requests by client, speed modes, reasoning effort, performance, API-equivalent costs and subscription windows. All eight start off. Your choices are saved on this Mac. Sharing still requires confirmation on each launch.
- **Check before sharing.** Use Copy public selection under Local preview fields to test the same choices with sample data. Changing the preview leaves your public settings untouched. Review requests shows the latest accepted report.
- **Model and quota details.** The four model breakdowns also enable model IDs and client categories. Quotas include a service-specific account tag, plan, reset countdown and window costs even if cost sharing is off. The tag can link the same account across devices.
- **Compatibility.** Usage checks the server’s capabilities whenever it connects. It omits unsupported fields and trims optional groups when a report would exceed the size limit.
- **Upgrade** from v0.3.3 through v0.3.6 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **公开上报字段** 可在「设置 → API」勾选来源、模型、客户端请求数、加速模式、推理强度、性能、API 等值费用和订阅额度。八组默认全关，勾选项保存在本机。每次启动仍需手动确认才会上报。
- **发送前预览** 在「本地预览字段」点击「复制公开选项」，即可用样例自测。修改预览不会改变公开选择。开启上报后，点击「查看请求」可核对最近一份已接收的报文。
- **模型和额度明细** 客户端请求数、加速模式、推理强度和性能统计会同时启用模型名及客户端类别。订阅额度包含套餐、重置倒计时、窗口费用及服务专用账号代号，即使未勾选费用也会发送。该代号可关联同一账号的多台设备。
- **服务兼容性** 每次连接时重新检查服务端支持的字段。服务端未支持的字段会自动排除，报文超出大小限制时会按组省略可选信息。
- **升级方式** v0.3.3 至 v0.3.6 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.6

**Apple silicon · macOS 14.4+ · Build 49** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.6)

### English

- **SSH speed** keeps the last reading and agent ranking for a delayed device from three to six seconds after its last sample. The cockpit shows **Sync delayed** while other devices keep updating. A confirmed disconnect immediately removes that device’s speed. Held readings never add to usage totals or public reports.
- **Automatic scale** follows a new peak and gives each source combination two hours before the scale starts easing down by 5 tok/s per full hour. The first drop occurs after three hours. Fixed scales and measured daily peaks stay unchanged.
- **Local report previews** let you inspect eight optional sections in Settings → API, including models, request counts, performance, cost and quotas. All eight start off and stay local. Public sharing still requires confirmation each time you launch Usage.
- **Reporting** now shows the cause of a temporary interruption and the time until the next retry. Reconnection starts a fresh reporting window without resending previous requests. Turning sharing off cancels retries.
- **Upgrade** from v0.3.3 through v0.3.5 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **SSH 实时速度** 在设备样本满 3 秒未更新时显示「同步延迟」，保留该设备的上次读数和任务排行，其他设备继续刷新。原样本满 6 秒或确认断线后停止计入该设备的速度。暂存读数不增加累计用量，也不用于公开上报。
- **自动量程** 按来源组合独立计时。达到满格后先保留 2 小时，此后每满 1 小时下调 5 tok/s，首次下调在第 3 小时。固定量程和实测日峰值不受影响。
- **本地上报预览** 可在「设置 → API」查看型号、请求数、性能、费用和额度等八组可选字段。所有选项默认关闭，仅用于本机预览。每次启动后仍需确认才能开启公开分享。
- **上报重连** 在临时中断时显示原因和重试倒计时。重连成功后从新窗口开始统计，不重发旧请求。关闭分享即取消重试。
- **升级方式** v0.3.3 至 v0.3.5 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.5

**Apple silicon · macOS 14.4+ · Build 43** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.5) · [Screenshots / 界面](docs/screenshots.md#v035)

### English

- **Overview** pairs compact Codex and Claude limits with five 30-day metrics. Switch the chart between daily output, cost and local network traffic. Open a limit card and return with **Back to Overview** or `⌘[`.
- **Neon cockpit** fits between limits and history in full screen. It stays there when you work on another display while Overview remains visible. Choose **Float cockpit** to keep it separate or **Dock cockpit** to restore automatic placement. Usage remembers the choice.
- **SSH hardware** lets you monitor individual Linux and Windows hosts from Overview. Check GPU, CPU, memory and network activity, open a card for sensors and storage, or collapse the panel to pause hardware sampling. Drag handles or use the arrows to reorder cards without changing SSH connections.
- **Dashboard headers** show stale Claude snapshots and offline device counts beside the titles. Click the offline count for details. Overview includes all enabled sources and configured hosts while the history page keeps its own filters.
- **Upgrade** from v0.3.3 or v0.3.4 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **总览** 将 Codex 和 Claude 额度与近 30 天的五项指标并排显示。趋势图可切换每日输出、费用和本机网络流量。点击额度卡片查看详情，再用「返回总览」或 `⌘[` 返回。
- **霓虹坐舱** 在全屏时嵌入额度和历史图之间。多屏操作时，只要总览仍可见，坐舱就留在原处。点击「悬浮坐舱」可保持独立悬浮，点击「嵌回总览」恢复自动嵌入。应用会记住选择。
- **SSH 硬件监控** 支持逐台启用 Linux 和 Windows 主机。在总览查看显卡、处理器、内存及网络活动，点击卡片查看传感器和存储详情，收起面板即可暂停硬件采样。拖动手柄或点击箭头可调整卡片顺序，不影响 SSH 连接。
- **看板标题栏** 集中显示 Claude 快照过期提示和离线设备数量，点击离线数量可查看详情。总览汇总已启用的来源和已配置的主机，用量历史页保留独立筛选条件。
- **升级方式** v0.3.3 和 v0.3.4 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.4

**Apple silicon · macOS 14.4+ · Build 36** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.4) · [Screenshots / 界面](docs/screenshots.md#v034)

### English

- **Prices** now scrolls through the full model list in Standard, Fast and Ultrafast. Switch tiers or search for a model without losing access to the remaining rows.
- **Smaller windows** keep the price table and settings page independently scrollable. Pricing, history and data collection are unchanged.
- **Regression checks** now exercise wheel input in Prices, wide dashboard tables and the API request preview.
- **Upgrade** from v0.3.3 in Settings → About → Software update. For public v0.3.2 and earlier, use the installer or ZIP.

### 简体中文

- **模型价格** 修复标准、Fast 和 Ultrafast 价格表无法滚动的问题。切换档位或搜索模型后，仍可滚动查看完整结果。
- **小窗口** 支持分别滚动价格表和外层设置页。计价、用量历史和数据采集逻辑保持不变。
- **回归测试** 新增模型价格表、主窗口宽表格和 API 报文预览的滚轮事件检查。
- **升级方式** v0.3.3 可在「设置 → 关于 → 软件更新」点击「更新并重启」。公开的 v0.3.2 及更早版本请使用安装命令或 ZIP。

## v0.3.3

**Apple silicon · macOS 14.4+ · Build 34** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.3) · [Screenshots / 界面](docs/screenshots.md#v033)

### English

- **Update from About.** Usage checks GitHub for stable releases every six hours by default. Downloads start only when you choose **Update and Restart**. You can disable checks, skip a release or check manually.
- **Automatic scale.** The menu, floating meters and cockpit use the highest live rate for each source mix. Records include estimates and stay on this Mac. Reset a peak or switch back to a fixed scale in Floating windows.
- **Neon cockpit.** An animated vehicle moves into the background when the digits need room. Scroll the ranking without hiding the 30-second chart. Choose the visible row count and return delay. Defaults are three rows and five seconds.
- **Usage history.** Changing time zones regroups requests without counting them twice. A host that has never connected no longer prevents the app from retaining closed days from other devices.
- **Before upgrading.** The new history cache is rebuilt from available logs. Older files without a time zone remain on disk and are excluded from totals. Export any history that exists only in an old cache before upgrading.
- **Installation.** Public v0.3.2 and earlier need a one-time upgrade using the installer or ZIP. Public speed sharing stays off at launch.

### 简体中文

- **应用内更新。** 可在「设置 → 关于」检查更新。默认每 6 小时检查一次正式版，点击「更新并重启」后才开始下载。可关闭自动检查、跳过版本或手动检查。
- **自动量程。** 菜单栏、悬浮球和坐舱按来源组合记录最高实时速度，包含估算值。峰值只保存在本机，可在「悬浮窗」重置或切回固定量程。
- **霓虹坐舱。** 动态载具在空间不足时淡入背景。排行可滚动，始终为 30 秒曲线留出空间。默认显示 3 行，停止操作 5 秒后回到榜首，两项均可调整。
- **用量历史。** 切换时区后按当地日期重新分组，避免重复计数。即使有主机从未连上，也能保留其他设备已结束日期的汇总。
- **升级前请注意。** 新缓存按可读日志重新建立。旧版没有时区标记的文件仍保留在磁盘上，相关汇总不计入新统计。如果部分记录只存在于旧缓存，建议升级前先导出 CSV。
- **安装。** 公开的 v0.3.2 及更早版本需先用安装命令或 ZIP 升级一次。公开速度上报每次启动仍默认关闭。

## v0.3.2

**Apple silicon · macOS 14.4+ · Build 27** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.2) · [Dials / 表盘](docs/screenshots.md#v032)

### English

- Create up to eight independent meters. Start with **Settings → Floating windows → Floating meter**. Right-click to duplicate, split by source or merge. A new meter opens near its original on the same display.
- Pick from eight dials and nine speed-title themes, or write your own titles. Each meter remembers its size, position, appearance, source selection, idle behavior and click-through setting.
- Click the unit to switch between tok/s and estimated API-equivalent $/s. Double-click the dial to open Usage. The upper readout can show agent traffic, Mac traffic or performance and thinking speed.
- Multiple meters share the existing collector. Splitting before Claude Desktop appears keeps it covered by the Claude meter. Partially priced intervals retain a lower bound. Fading traffic no longer restarts the idle timer.
- Existing meter preferences migrate on upgrade. Public reporting remains off at launch. Meter names, positions and custom titles stay on the Mac.

### 简体中文

- 在「设置 → 悬浮窗 → 悬浮球」中添加最多 8 个独立悬浮球。右键可复制、按来源拆分或全部合并。新球优先放在原球所在屏幕的附近。
- 提供 8 种表盘、9 套称号和自定义称号。每个球分别记住尺寸、位置、外观、来源、空闲行为和鼠标穿透设置。
- 单击单位切换 tok/s 与每秒 API 等值费用，双击圆盘打开 Usage。上方两行可显示 Agent 流量、Mac 整机流量，或性能与思考速度。
- 多个球复用同一套采集结果。若拆分时 Claude Desktop 尚无数据，后续用量仍计入 Claude 球。部分计价时保留已知金额下限，淡出中的网速读数不再延长唤醒时间。
- 升级时迁移已有设置。公开上报每次启动仍默认关闭，悬浮球名称、位置和自定义称号仅保存在本机。

## v0.3.1

**Apple silicon · macOS 14.4+ · Build 24** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.1)

### English

- **History and pricing.** A closed day with fewer surviving requests can use the saved daily totals. A notice identifies those days. Rebuild from logs after confirmation. Unfinished Claude replies are counted separately until finalized. More model names resolve to the correct price, including context and routing suffixes.
- **SSH.** Connections shows round-trip time. Hover for the clock offset, last sync and missing log directories. Live measurements compensate for remote clock drift.
- **[Neon cockpit](docs/images/macos/neon-overtake.jpg).** Sustained passes can gain multiple places at once. A short badge shows the gain, and gold lights accelerate on a lead change. Large groups open a scrollable list. Hover over a scored row to see the contributor. Estimated output without a measured cost shows a dash.
- **Efficiency.** Append-only updates reuse the daily totals and touched chart buckets. When device scopes match, the meter and reporting share a deduplicated index. Small amounts use consistent currency markers.
- **API.** Public sharing remains off on launch. One unsent window can wait in memory for confirmation of the previous one. Expired or replaced windows are counted in Settings. Stopping clears the pending window.

### 简体中文

- **历史与定价**　已结束的日期若可见请求变少，可沿用已保存的每日汇总，并标出日期。确认后可从现存日志重建。Claude 未结束回复单独计数，收到完整记录后再计入。补齐带上下文和路由后缀的模型名识别。
- **SSH**　「连接」显示往返时间，悬停可看时钟偏差、最近同步时间和缺失的日志目录。实时读数自动校准远端时差。
- **[霓虹坐舱](docs/images/macos/neon-overtake.jpg)**　支持连续超越多组，短暂显示上升名次。领跑变化时金色流光加速。子任务过多时在独立列表中滚动，保留主组排名。悬停有分数的行可查看贡献该分数的任务。仅有估算速度时每秒费用显示「—」。
- **计算与显示**　追加记录时增量更新每日统计和受影响的曲线区间。设备范围一致时，仪表与上报复用去重结果。统一小额费用的符号和精度。
- **API**　公开上报仍在每次启动时关闭。上一批等待确认时，内存中最多保留一批待发数据。设置页显示超时或被替换的批次数，停止上报立即清空。

## v0.3.0

**Apple silicon · macOS 14.4+ · Build 23** · [Download and SHA-256](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.3.0)

### English

- **[Neon cockpit](README.md#neon-cockpit)** is a separate, optional floating panel. Preview three sizes under **Settings → Floating windows**. Smooth cornering lights, a 24-segment strip and a gold peak marker track speed. The ranking highlights overtakes and groups subagents. Spare space shows up to 30 seconds of activity.
- **Live devices.** Select this Mac and SSH hosts in **Connections**. Temporary workers stream incremental changes over persistent SSH sessions. Duplicate responses count once. Offline devices drop out of the live rate without interrupting other hosts. System and traffic monitoring remain local.
- **[Usage history](README.md#usage-history)** opens on all devices. Filter by host, provider and date, inspect daily output and costs, or export the current scope to CSV. Offline indicators distinguish cached and missing results. The overview remains the startup page.
- **Limits and costs.** Hover over a 5h or 7d bar to inspect local spend and estimated capacity. Click to pin. Claude reset dates retain explicit years. Identified ChatGPT guardian reviews follow a separate [pricing rule](README.md#costs-and-network-traffic).
- **[Settings → API](README.md#api-reporting-and-previews)** separates local simulation from public sharing. Both start off every launch. Edit the public name, copy the device ID and inspect the required fields. Confirmed public reports use all configured devices regardless of the live meter filter.

### 简体中文

- **[霓虹坐舱](README.zh-CN.md#霓虹坐舱)** 是默认关闭的独立悬浮窗。在「设置 → 悬浮窗」预览三种尺寸。边框流光沿圆角平滑变速，24 段灯条显示速度，金色标记指示实测峰值。排行支持超车高亮和展开子任务，空间充足时显示近 30 秒曲线。
- **实时汇总**　在「连接」选择本机和 SSH 主机。临时采集器通过长连接增量传输，重复请求只计一次。掉线设备退出实时速度合计，其他主机继续工作。系统和流量监控仍限本机。
- **[用量历史](README.zh-CN.md#用量历史副页)** 默认汇总全部设备，可按主机、来源和日期筛选，查看每日输出和费用，按当前范围导出 CSV。离线时区分缓存数据和缺失数据。启动仍进入总览。
- **额度与估价**　悬停 5h 或 7d 额度条查看本机已用金额和预计额度，单击可固定详情。Claude 跨年重置时间保留年份。可识别的 ChatGPT 安全审核请求采用单独的[估价规则](README.zh-CN.md#费用与网络流量)。
- **[设置 → API](README.zh-CN.md#api-上报与预览)** 分开提供本机模拟和公开上报，两者每次启动都关闭。可编辑昵称、复制设备 ID、查看必填字段。确认启用公开上报后，范围覆盖全部配置设备，独立于实时仪表筛选。

## v0.2.1

**Apple silicon · macOS 14.4+ · Build 13**

### English

- The car and sports car now face right with trails behind them. The sedan, low sports coupe and open-wheel race car have distinct silhouettes.
- The menu dial uses [13 vector models](docs/images/macos/vehicles.png) from [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) under MIT. Walking, pedaling, wheels, rails and exhaust animate with speed. Off and Reduce Motion retain the illustrations without movement.
- In **Settings → Effects**, pick a vehicle and press **Preview effects** to isolate a tier. **Automatic** still cycles through sample speeds. The floating meter keeps its numeric readout and existing speed thresholds.

### 简体中文

- 汽车和跑车都改为车头向右、尾迹向左。轿车、带尾翼的低趴跑车和开轮赛车各有独立轮廓。
- 菜单栏仪表采用 [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) 按 MIT 许可发布的 [13 套矢量造型](docs/images/macos/vehicles.png)。步行、脚踏、车轮、轨道和尾焰随速度变化。关闭特效或开启系统「减弱动态效果」时保留静态造型。
- 在 **设置 → 特效 → 预览载具** 中选定一个档位，再点 **预览特效** 即可单独观看。选择「自动切换」可恢复变速演示。悬浮球仍显示数字，速度分档保持不变。

## v0.2.0

**Apple silicon · macOS 14.4+ · Build 12**

### English

- **Live activity.** The menu bar shows combined local Codex and Claude throughput. Click for a 1, 2 or 5 minute chart, reset weekdays, source totals and agent performance. SSH history stays in the dashboard.
- **Floating meter.** Choose one source or both, day or night, and an LED or ring dial. Set independent fade and hide timers, preview effects and save a position for each display.
- **Prices and traffic.** See per-tier API estimates for Standard, Fast and Ultrafast. The app checks a public price table daily by default and keeps a local fallback. Network settings show sampled Mac and agent traffic, with independent process monitoring.
- **Native settings.** Nine toolbar panes fit their contents and retain scroll positions. Switching away or closing the window stops previews and releases sampling work that no other view needs.
- **Reliability.** Copied sessions and paired Codex usage records count once. The chart continues across midnight. Claude local commands no longer start an estimate. Unflagged Claude tool results count as successful, while ambiguous Codex results remain unknown. Moving keyboard focus leaves the meter on its current display.

**Upgrading from v0.1.8.** Quit Usage before replacing the app. Open **Settings → Connections** for existing SSH hosts. The floating meter starts off on a fresh installation. Review **Data sources** and **Prices** to control online checks. See the [privacy guide](docs/privacy.md) and [Claude capture instructions](docs/claude-setup.md).

### 简体中文

- **实时面板**　菜单栏显示本机 Codex 与 Claude 的合计输出速度。点击查看最近 1、2 或 5 分钟的曲线、额度重置星期、来源用量和 Agent 性能。SSH 历史继续在主窗口查看。
- **悬浮球**　支持单独或合并显示来源、日夜外观、LED 与圆环表盘。淡出和隐藏可独立设置，可以预览特效并按显示器记住位置。
- **价格与流量**　按标准、Fast 和 Ultrafast 档位估算 API 等值费用。默认每天检查一次公开价目表，离线时保留本地价格。网络页分开展示整机与 Agent 采样，可单独关闭进程采样。
- **原生设置**　九个工具栏标签页会按内容调整窗口高度，切换时保留滚动位置。离开页面或关闭窗口后，预览和无其他界面使用的采样任务会停止。
- **可靠性**　修复会话副本和成对用量记录重复计数、跨午夜曲线中断、Claude 本地命令误报生成、工具成功率偏低及悬浮球随键盘焦点换屏的问题。

**从 v0.1.8 升级**　替换应用前请完全退出 Usage。原有 SSH 主机可在「设置 → 连接」查看。首次安装默认关闭悬浮球。可在「数据来源」和「模型价格」管理联网检查。另见[隐私说明](docs/privacy.zh-CN.md)和 [Claude 额度采集](docs/claude-setup.zh-CN.md)。

### Download verification / 下载校验

Download both assets from the same release and run the following in their directory. The app is ad-hoc signed and has not been notarized by Apple.

从同一版本下载 ZIP 和校验文件，在两者所在目录运行以下命令。应用使用临时签名，未经 Apple 公证。

```sh
shasum -a 256 -c Usage-macOS-arm64.zip.sha256
```

## Earlier releases / 历史版本

[v0.1.8](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.1.8) · [v0.1.7](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.1.7) · [v0.1.6](https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/tag/v0.1.6)
