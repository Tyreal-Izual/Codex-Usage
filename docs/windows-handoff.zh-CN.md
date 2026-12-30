# MultiAgent-Usage Windows 开发交接

## 把这段话发给 Windows 上的 Codex

> 请先读完 `docs/windows-handoff.zh-CN.md`，检查当前工作区和工具链，按下文在 Windows 上验证共享后端和打包的 helper。然后在 `windows/` 实现首个 C# / WPF 桌面版本。先跑通本地 Codex、Claude 用量、实时速度和托盘，再做悬浮球。复用 Python 统计与现有 JSON Lines v1，保持 macOS 兼容。用模拟数据做自动化测试，记录实机验证结果和仍有的限制。不要发布版本、上传本地会话、修改真实 Claude 设置或自动连接 SSH 主机。

第一阶段基于 `1e71f46`。这份工作区已经包含共享后端改动和测试。若使用交接 ZIP，解压后打开含有 `backend/`、`macOS/`、`scripts/` 的目录。ZIP 只含源码和文档，不含 Git 历史。若使用 Git，请确认当前检出中有 `backend/desktop_platform.py` 和 `scripts/check_desktop_bridge.py`。

**进度**　Mac 端已验证源码和自包含采集器。Windows 桌面项目尚未创建。Windows 原生运行、真实 OpenSSH 连接和打包结果均待验证。建议先以 Windows x64 为目标。WPF 是建议的独立客户端方案，仓库尚未锁定 .NET 版本。

## 1. 在 Windows 上复现基线

在仓库根目录打开 PowerShell。使用 Windows 原生 Python，避免误测 WSL 的路径和管道。推荐 Python 3.14 x64 和 Node.js 22，后者用于 JavaScript 回归测试。Python 3.10 也在源码测试矩阵中。先检查 `py`、`node`、`dotnet --list-sdks`，开发 WPF 需要具备 Windows 桌面开发组件的 .NET SDK。若系统只有 `python`，确认解释器版本后替换 `py -3.14`。

```powershell
$env:PYTHONUTF8 = '1'
py -3.14 -m venv .build\win-venv
$python = '.\.build\win-venv\Scripts\python.exe'
& $python -B scripts\check_desktop_bridge.py
& $python -B -m unittest tests.test_desktop_platform tests.test_native_backend tests.test_ssh_hardware
& $python -B -m unittest discover
```

第一条检查应输出 `Desktop bridge v1 OK (13 requests, synthetic Codex 42 + Claude 21)`。它用带中文和空格的临时目录、合成日志、CRLF 输入和受限默认编码运行，不需要账号。测试使用本地回环端口，部分用例需要启动子进程。保留失败信息，先修复再继续。不要通过跳过 Windows 测试解决问题。

### 构建 Windows 采集器

```powershell
& $python -m pip install -r scripts\requirements-build.txt
& $python -B scripts\build_windows_helper.py
$helper = '.\.build\windows\usage-helper\usage-helper.exe'
& $python -B scripts\check_desktop_bridge.py --helper $helper
& $helper --check-tls
```

[构建脚本](../scripts/build_windows_helper.py) 会刷新专用的 `.build/windows/usage-helper/`，并自动运行一次离线检查。保留整个目录及其 `_internal`，其中有模型价格表、运行库和 SSH worker 源码。此产物仅用于开发。不要用 PyInstaller 的 `--windowed`，采集器需要标准流。WPF 启动它时设置 `UseShellExecute=false`、`CreateNoWindow=true`，重定向三个标准流，按参数列表传参。发布前另做许可证、签名、安装及更新验证。

[CI](../.github/workflows/tests.yml) 在 Windows、macOS、Ubuntu 上运行源码回归，并在 Windows Python 3.14 任务中构建和检查 helper。CI 配置本身不能证明 Windows 已通过。

## 2. 桌面桥接协议 v1

参考 [Python 入口](../backend/native_backend.py)、[离线示例](../scripts/check_desktop_bridge.py)、[Swift 客户端](../macOS/Sources/UsageMac/CollectorClient.swift) 和 [请求组装](../macOS/Sources/UsageMac/DashboardModel.swift)。每个应用实例保持一个共享子进程，多个窗口复用它。无需启动 Web 服务。

- 开发时运行 `python -B backend/native_backend.py --sources codex,claude`，打包后运行 `usage-helper.exe --sources codex,claude`。显式指定来源可避免 `auto` 启用 Radar。先发送 `hello` 并读取回复，发送 `configure`，收到成功回复后再轮询。
- 每行一个 UTF-8 JSON 对象，无 BOM，写完换行立即 flush。stdout 只读协议，持续异步排空 stderr。请求含非负整数 `id` 和字符串 `action`。序号按连接递增，回复可能乱序，按连接及 `id` 匹配。建议每条请求含换行控制在 64 KiB 内，Mac 客户端的回复上限为 32 MiB。
- `hello.result.protocol` 应为 1。`detected_sources` 是自动探测结果，可能含公共来源。`sources` 才是当前启用项。每次 `configure` 都完整替换来源与主机，省略 `ssh_hosts` 会清空列表。切换配置时丢弃旧配置的迟到结果。
- 同一报表只允许一个在途请求。保留最新一次等待刷新即可。Mac 参考超时为控制请求 15 秒、报表和强制 Radar 120 秒。报表超时先发一次 `hello`，探测失败、协议损坏或管道断开时重启并重新配置。退出时先停轮询、关闭 stdin，再等进程退出，超时清理本实例的进程树。
- 请求成功为 `{"id":1,"ok":true,"result":{}}`，失败为 `{"id":1,"ok":false,"error":"..."}`。常规报表再检查 `result.ok`、`result.data`、`result.errors`，部分数据可用时保留它们。`data.disabled` 表示来源被禁用。四个 `mac-*` 报表直接返回业务字段，名称是现有跨端协议的一部分。

以下请求按顺序逐条发送，等前一条返回再发下一条。历史起始日按需换成本地日期。

```jsonl
{"id":1,"action":"hello"}
{"id":2,"action":"configure","sources":["codex","claude"],"ssh_hosts":[]}
{"id":3,"action":"report","report":"local-usage","days":30,"top":10}
{"id":4,"action":"report","report":"claude-usage","days":30}
{"id":5,"action":"report","report":"mac-live","codex":true,"claude":true,"live_local":true,"live_hosts":[],"compact":true,"includeModels":false}
{"id":6,"action":"report","report":"mac-prices"}
{"id":7,"action":"report","report":"mac-history","first":"2025-01-01","scope":"local"}
{"id":8,"action":"report","report":"mac-quota","windows":[]}
{"id":9,"action":"hardware","targets":{}}
```

| 用途 | 接入注意点 |
| --- | --- |
| 本机统计 | 先用 `local-usage` 和 `claude-usage`。常规报表清单见 [usage_reports.py](../backend/usage_reports.py)。`all`、`codex-usage` 可能触发在线请求。 |
| 速度与价格 | `mac-live` 要显式传来源布尔值，读 `speed`、`sources`、`generating` 和 `priceVersion`。保持同一个进程以维护增量状态。不要每秒强制刷新价格。 |
| 历史 | `first` 必填。先省略 `timeZone` 使用本地日历。命名时区需要 IANA 数据，Windows 时区显示名不能直接传入。若要支持命名时区，验证打包的 tzdata 和夏令时。 |
| 额度 | 空 `windows` 只验证调用。真实窗口需要 `source`、`seconds`、`reset`、`at`、`used` 等字段，时间为 Unix 秒，见 [quota_usage.py](../backend/quota_usage.py) 和 [打包测试](../scripts/check_bundle.py)。 |
| SSH | 先配置 `ssh_hosts`，再请求 `host-usage`、`claude-host-usage`、`mac-live.live_hosts` 或 `hardware.targets`。硬件目标是主机到 `linux` 或 `windows` 的映射。清空目标可停止采样。 |
| 其他控制 | `check` 会返回本机路径，仅在诊断时使用。`radar` 读取快照，`force:true` 会请求刷新。`stop-preview` 用于结束指定 `mock_run`。首版可暂缓预览与上报。 |

## 3. 系统差异与边界

- [desktop_platform.py](../backend/desktop_platform.py) 管理本机缓存、价格表、Claude 定位、系统证书、进程流量和手动刷新。Windows 缓存默认在 `%LOCALAPPDATA%\codex-usage`。保留 `CODEX_HOME`、`CLAUDE_CONFIG_DIR`、`CLAUDE_USAGE_SNAPSHOT`、`CLAUDE_BIN`、`CODEX_USAGE_CACHE_DIR`、`SSL_CERT_FILE` 的显式覆盖。默认数据目录为 `%USERPROFILE%\.codex` 和 `%USERPROFILE%\.claude`。单独验证 WSL 里的数据来源。
- Windows 上请求进程流量会得到 `traffic:null`，界面应显示不可用。不要把它画成 0，也不要影响 Token 速度。Windows 本机 CPU、内存、总网速和分进程流量仍待实现。Mac 的 Mach 采样在 [LocalMonitor.swift](../macOS/Sources/UsageMac/LocalMonitor.swift)。
- Windows 强制刷新 Claude 仍读取已有快照，`rate_limits.manual_refresh_error` 为 `unsupported`。定时捕获、`expect`、`launchctl` 保留给原平台。Windows 的 statusLine 命令引用及配置安装需先在临时配置下验证，尤其是带空格路径。
- [hardware_pipes.py](../backend/hardware_pipes.py) 根据**本机**系统选择管道。POSIX 使用 select，Windows 使用有界队列和读写线程。[ssh_hardware.py](../backend/ssh_hardware.py) 根据**远端**系统选择 Linux Python 或 Windows PowerShell 脚本。Windows 本机直接管理 SSH 子进程。实测需覆盖远端断网、静默、超时、手动退出、应用崩溃后无残留进程，必要时用 Windows Job Object 约束进程树。
- [数据边界](privacy.zh-CN.md) 保持不变。日志、截图和测试夹具不要包含真实令牌、会话、路径或账号信息。共享统计口径、去重、缓存和计价留在 Python 中。不要改写 Mac 登录项、签名、安装器或更新渠道。

## 4. 建议的首版交付顺序

1. 在 `windows/` 新建 WPF 应用和测试项目。先实现独立的异步 CollectorClient，覆盖乱序回复、配置切换、重复刷新、超时、EOF 和断线重连。用 [桌面平台测试](../tests/test_desktop_platform.py) 和 [协议测试](../tests/test_native_backend.py) 对照。
2. 实现本地 Dashboard 和托盘，展示用量、费用、实时速度和来源开关。关闭面板后继续托盘采样，退出才关闭采集器。验证缺少客户端、无日志、中文路径、睡眠恢复、单实例及托盘重建。
3. 加入一个可拖动的置顶悬浮球，复用实时采样结果。验证多显示器、混合 DPI、全屏、透明区域点击和空闲资源占用。视觉与行为参考 [Mac 界面截图](screenshots.md)、[OrbWindow.swift](../macOS/Sources/UsageMac/OrbWindow.swift) 和 [StatusMenuController.swift](../macOS/Sources/UsageMac/StatusMenuController.swift)。
4. 再做多设备、历史、额度、Neon、系统监控和安装更新。把 Windows 专属构建与测试放在独立步骤。修改共享后端时复跑全平台回归和 Mac 打包检查，参见 [开发文档](development.md)。

第一阶段在 Apple 芯片 Mac 上通过了 397 项 Python / JavaScript 测试、302 项 Swift 测试、发布包检查、离线安装器测试，以及源码和冻结 helper 的 13 请求检查。Windows 分支的模拟测试覆盖了管道分帧、阻塞写入超时、EOF 和超长帧。请把 Windows 实测环境、命令、失败复现及通过结果补充到这里。
