[English](README.md) | **简体中文**

# Usage for Mac

原生 SwiftUI 仪表盘，集中查看 Codex 和 Claude Code 额度、token、模型与会话，
并集成 Isambard 状态和 Codex Radar。**仅支持 macOS 14.4+。**

## 构建与启动

构建需要完整 Xcode 15.3+ 和 Python 3.10+；单独安装 Command Line Tools 不足以构建。
先用 `⌘Q` 完全退出 Usage，再在仓库目录运行：

```sh
./scripts/build_macos.sh
open dist/Usage.app
```

首次构建在 `.build/python` 中安装 PyInstaller。生成的 App 自带 Python，运行时
无需终端、浏览器或另装 Python/Node。按构建机器的 CPU 架构生成；本地使用临时签名，
公开分发前仍需 Developer ID 签名与公证。

## 使用

总览顺序：**额度 → Isambard → 模型统计 → Codex Reset Credits → Radar**。
Codex 与 Claude 额度上下各占一整行，模型卡片在空间足够时并排展示。
紧凑卡片保留重置倒计时、可展开的服务详情和重置额度到期提示；标题按需换行，数值变化时短暂高亮。
点击 Isambard 面板的**计划维护**即可在应用内查看完整安排。

- **设置（`⌘,`）**：来源、中英文、刷新间隔和每日历史行数。
- **回到额度**：将 Codex 额度对齐到顶部；启动加载后自动定位一次，后续刷新保持滚动位置。
- **刷新（`⌘R`）**：按来源缓存策略更新；Radar 每四小时同步。
  请求累计等待超过 12 秒（不含系统休眠）时显示**重新连接**；断连后立即显示。
- **导出**：将当前报表、更新时间和错误信息保存为 JSON。
- **菜单栏**：显示剩余额度及对应窗口；短期窗口不可用时显示周额度。关窗后继续运行，`⌘Q` 完全退出。

Codex 与 Claude 可独立使用。本地历史无需安装采集插件；Codex 在线额度需要已登录，Claude 订阅额度需按
[采集说明](docs/claude-setup.zh-CN.md)配置。遇到问题可在设置中检查配置或重新连接采集器。

## 统计 SSH 主机的 Codex 用量

打开**设置 → Codex SSH 主机**，添加一个 SSH 配置别名或 `user@host`。主机需要可通过现有密钥或 SSH agent 免交互登录，已在本机确认过主机密钥，并且远端环境能运行 Python 3.7 或更新版本的 `python3`。
在**设置 → Codex SSH 主机 → 显示用量范围**中可选「全部主机」（默认）、「本机」或单台 SSH 主机。总览和 Codex 详情共用这个选择，重启后会记住。「全部主机」的 Codex 模型标题栏右侧用 M/B 显示本机用量加 SSH 新增用量，下方用完整数字显示所选范围的 token 总数。合并模型统计保留本机线程数据库中的历史，并按会话 ID 加入远端用量。Token 历史和每日记录来自可读取的会话日志。全部主机按会话 ID 合并，按会话开始日期展示每日记录。离线时显示上次成功同步的数值和时间。首次连接扫描会话日志，后续同步只解析有变化的文件。按 `⌘R` 可立即重试。

也可以运行 `python3 codex_usage.py host-usage --host devbox` 查看 JSON，重复 `--host` 可添加多台机器。

## 参考

- [开发、配置与检查](docs/development.md) · [统计口径](docs/development.md#data-boundaries)
- [Radar 规则](docs/radar.zh-CN.md) · [隐私](docs/privacy.md)
- [旧 CLI](README_OLD.md) · [旧网页 API](WEB_DASHBOARD.md)

Codex 采集核心源自 [MacSteini/Codex-Usage](https://github.com/MacSteini/Codex-Usage)，
原生应用与新增集成由 Frederick Zou 独立维护。[MIT 许可](LICENCE)保留双方版权声明。
本项目非 OpenAI 或 Anthropic 官方应用。
