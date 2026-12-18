[English](README.md) | **简体中文**

# Usage for Mac

原生 SwiftUI 仪表盘，集中查看 Codex 和 Claude Code 额度、token、模型与会话，
并集成 Isambard 状态和 Codex Radar。**仅支持 macOS 14.4+。**

## 下载

[下载 Apple 芯片版 Usage](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest/download/Usage-macOS-arm64.zip) · [版本说明与 SHA-256 校验值](https://github.com/Tyreal-Izual/Codex-Usage/releases/latest)

适用于 macOS 14.4 或更高版本的 Apple 芯片 Mac。解压后，将 **Usage.app** 拖入「应用程序」并打开。同一个应用即可查看本机、SSH 主机、Codex 和 Claude Code 的用量，内置 Python。macOS 26 及以上版本的窗口工具栏使用系统液态玻璃外观。

下载包采用临时签名，未经 Apple 公证。首次打开时，macOS 可能会提示确认。[Apple 关于打开下载应用的说明](https://support.apple.com/zh-cn/102445)

如需从源码构建，请参阅[开发文档](docs/development.md#build-and-checks)。

## 使用

总览顺序：**额度 → Isambard → 模型统计 → Codex Reset Credits → Radar**。
Codex 与 Claude 额度上下各占一整行，模型卡片在空间足够时并排展示。
紧凑卡片保留重置倒计时、可展开的服务详情和重置额度到期提示；标题按需换行，数值变化时短暂高亮。
点击 Isambard 面板的**计划维护**即可在应用内查看完整安排。

**怎么看额度条？** 彩条表示剩余额度，白线表示当前窗口的剩余时间占比。彩条超过白线，说明用得比均匀进度慢。彩条没到白线，说明用得偏快。白线每 30 秒根据本机时间更新，无需额外联网。

- **设置（`⌘,`）**：来源、中英文、刷新间隔和每日历史行数。
- **回到额度**：将 Codex 额度对齐到顶部；启动加载后自动定位一次，后续刷新保持滚动位置。
- **刷新（`⌘R`）**：立即刷新所有已启用的来源，包括 Radar 和已配置的 Claude Code `/usage`。自动刷新仍按原有间隔和缓存策略运行。
  请求累计等待超过 12 秒（不含系统休眠）时显示**重新连接**；断连后立即显示。
- **导出**：将当前报表、更新时间和错误信息保存为 JSON。
- **菜单栏**：显示剩余额度及对应窗口；短期窗口不可用时显示周额度。关窗后继续运行，`⌘Q` 完全退出。

Codex 与 Claude 可独立使用。本地历史无需安装采集插件；Codex 在线额度需要已登录，Claude 订阅额度需按
[采集说明](docs/claude-setup.zh-CN.md)配置。遇到问题可在设置中检查配置或重新连接采集器。

## 统计 SSH 主机的 Codex 和 Claude Code 用量

在**设置 → SSH 主机**中添加 SSH 别名（如 `devbox`）或 `user@host`。请先确认主机密钥，并配置密钥或 SSH agent 免交互登录。远端需要 Python 3.7 或更新版本。

- Windows 主机使用 PowerShell 时，如果 `python3` 指向 Microsoft Store，Usage 会在 PATH 和用户目录下的 `anaconda3`、`miniconda3` 中查找 Python。
- 连接局域网内的 PC 时，请在 Mac 的**系统设置 → 隐私与安全性 → 本地网络**中允许 **Usage**。

在**设置 → SSH 主机 → 显示用量范围**中可选「全部主机」（默认）、「本机」或单台 SSH 主机。Codex 和 Claude Code 的总览卡片与详情页共用这个选择，重启后会记住。「全部主机」卡片右上角显示本机用量加 SSH 去重后新增的用量，下方显示完整 token 总数。Codex 按会话 ID 合并；Claude 按请求合并，再汇总输入、输出、缓存写入和缓存读取。Claude 额度窗口继续显示本机账号快照。
首次连接扫描日志，后续同步只解析有变化的文件。离线时保留上次成功采集的数据和时间。按 `⌘R` 可立即重试。

也可以运行 `python3 codex_usage.py host-usage --host devbox` 查看 JSON，重复 `--host` 可添加多台机器。

## 参考

- [开发、配置与检查](docs/development.md) · [统计口径](docs/development.md#data-boundaries)
- [Radar 规则](docs/radar.zh-CN.md) · [隐私](docs/privacy.md)
- [旧 CLI](README_OLD.md) · [旧网页 API](WEB_DASHBOARD.md)

Codex 采集核心源自 [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage)，
原生应用与新增集成由 Frederick Zou 独立维护。[MIT 许可](LICENCE)保留双方版权声明。
本项目非 OpenAI 或 Anthropic 官方应用。
