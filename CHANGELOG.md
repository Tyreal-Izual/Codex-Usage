# Usage for Mac · Changelog / 更新记录

[English guide](README.md) · [中文指南](README.zh-CN.md) · [Screenshots / 界面截图](docs/screenshots.md) · [Releases](https://github.com/Tyreal-Izual/Codex-Usage/releases)

## v0.2.1

**Apple silicon · macOS 14.4+ · Build 13**

### English

- The car and sports car now face right with trails behind them. The sedan, low sports coupe and open-wheel race car have distinct silhouettes.
- The menu dial uses [13 vector models](img/macos/vehicles.png) from [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) under MIT. Walking, pedaling, wheels, rails and exhaust animate with speed. Off and Reduce Motion retain the illustrations without movement.
- In **Settings → Effects**, pick a vehicle and press **Preview effects** to isolate a tier. **Automatic** still cycles through sample speeds. The floating meter keeps its numeric readout and existing speed thresholds.

### 简体中文

- 汽车和跑车都改为车头向右、尾迹向左。轿车、带尾翼的低趴跑车和开轮赛车各有独立轮廓。
- 菜单栏仪表采用 [Agent Speed](macOS/ThirdParty/AgentSpeed.txt) 按 MIT 许可发布的 [13 套矢量造型](img/macos/vehicles.png)。步行、脚踏、车轮、轨道和尾焰随速度变化。关闭特效或开启系统「减弱动态效果」时保留静态造型。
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

[v0.1.8](https://github.com/Tyreal-Izual/Codex-Usage/releases/tag/v0.1.8) · [v0.1.7](https://github.com/Tyreal-Izual/Codex-Usage/releases/tag/v0.1.7) · [v0.1.6](https://github.com/Tyreal-Izual/Codex-Usage/releases/tag/v0.1.6)
