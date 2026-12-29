# Codex 降智雷达

[快速开始](../README.zh-CN.md) · [English](radar.md) · [隐私说明](privacy.zh-CN.md)

主窗口读取 [Codex Radar 首页](https://codexradar.com/#stationmaster-round)公布的总分面板。该来源默认开启，可在「设置 → 数据来源 → Codex Radar」暂停。

| 读数位置 | 含义 |
| --- | --- |
| 主窗口中的 Codex Radar | 社区对模型配置的评测，按 150 分量程展示 |
| 菜单面板 Agent 行的性能分数 | 根据[本机响应及工具数据](development.md#performance-card)计算，以 1,000 为参考水平 |
| 菜单栏和霓虹坐舱 | 所选实时设备与来源的合计输出速度，单位为 tok/s |
| [悬浮球](../README.zh-CN.md#悬浮球与特效) | 该球所选来源的输出速度或每秒 API 等值费用。上方可选的性能读数取适用任务中最高的本地性能分。 |

「模型价格」有独立的每日更新开关，暂停 Radar 不影响该开关。Radar 查询不会上传本机会话、实时速度或 Agent 分数。公开测速由独立的 [API 设置](../README.zh-CN.md#api-上报与预览)控制，每次启动都关闭。读取雷达榜单不会启用上报。

## 数据与展示

- 五题正式榜新增「奶龙」。采集器读取公布的总分，核对档数和已判题数，跳过折叠的历史四题榜。两种榜单使用不同的缓存标识。
- 卡片显示两位小数，进度条固定为**分数 ÷ 150**，在 50 和 100 处分隔。鼠标悬停时，彩色顶边扩展为完整边框。`0.00` 代表真实零分，`—` 表示未评分。
- 仅在旧版独立四题榜尚未收录 GPT-6.3 Astra 时，采集器才会从[当轮成绩](https://codexradar.com/api/iq-progress/results)读取更新的批次，标注「预评」及采样时间。四项齐全后按[站点计分规则](https://codexradar.com/assets/iq-live-results-contract.mjs)计算总分，缺项显示 `—`。正式成绩公布后取代预评。
- 有 `persistent` 时按 `persistent → ultra → max → xhigh → high → medium → low` 排列。旧榜仍为六列，各模型缺少的档位留空。窄窗口可横向滚动。
- 本地同步时间与来源测试时段分别显示。测试时段由北京时间转换为 Mac 时区，同步后可能仍是同一轮成绩。

## 刷新与缓存

应用运行且来源开启时，独立任务每 4 小时同步一次。常规轮询只读快照。按 `⌘R` 会立即抓取或等待正在进行的抓取，不推迟下次自动检查。

单次请求的套接字超时为 20 秒。首页响应上限为 4 MiB，预评接口为 16 KiB。超时、连接错误及 HTTP 502、503、504 最多额外重试两次，间隔 1 秒和 3 秒。证书或解析错误不立即重试。

同一轮正式榜下，预评接口异常时保留已有预评和原始时间。首页同步失败后保留上次有效快照，按 15、30、60、120、最多 240 分钟退避重试。暂停或退出可中断等待，休眠或离线可能延迟同步。不完整、格式错误、更旧的面板及已停用的 IQ/RadarBench 数据均不会覆盖有效缓存。站点结构变化可能需要更新采集器。

快照保存在[缓存目录](development.md#configuration)下的 `codex_radar_snapshot.json`。从源码手动更新前请完全退出 Usage，按需选用一条命令，结束后重新打开应用。

```sh
python3 backend/codex_radar.py --force
# 或指定独立的缓存文件
python3 backend/codex_radar.py --cache /tmp/radar.json --force
```
