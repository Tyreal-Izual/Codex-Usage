# Codex 降智雷达

[快速开始](../README.zh-CN.md) · [English](radar.md)

Radar 读取[官网首页](https://codexradar.com/#stationmaster-round)的降智雷达总分面板，
默认启用，可在设置中暂停。

## 数据与展示

- 五题正式榜新增「奶龙」。采集器直接读取官网总分，核对档数和已判题数，跳过折叠的历史四题榜。旧版独立四题榜和新版五题榜使用不同的缓存标识。
- 分数保留两位小数，进度条固定为**分数 ÷ 150**，在 50、100 处分隔；默认彩色顶边，悬停时整圈高亮。真实零分显示 `0.00`，未测显示 `—`；旧 IQ/RadarBench 缓存不能回退使用。
- 仅在旧版四题榜尚未收录 GPT-6.3 Astra 时，应用才会从官网的[当轮成绩](https://codexradar.com/api/iq-progress/results)读取较新批次的分项，标注「预评」和采样时间。四项齐全后按[站点计分规则](https://codexradar.com/assets/iq-live-results-contract.mjs)换算总分，缺项显示 `—`。五题正式榜只展示官网公布的总分。
- 有 `persistent` 时显示七列，按 persistent → ultra → max → xhigh → high → medium → low 排列。旧榜仍显示六列。各模型共用列位置，缺少的档位留空。窄窗口可横向滚动。
- 本地同步时间与官网测试时段分别显示，测试时段转换为 Mac 时区；同步成功不代表产生了新一轮评测。

## 刷新与缓存

应用运行且来源启用时每四小时自动抓取一次，常规轮询只读快照。手动刷新会立即抓取官网，若已有抓取任务则等待同一份结果，不推迟原定的自动检查。每次请求 socket 超时
20 秒，首页响应上限 4 MiB，预评接口上限 16 KiB。超时、连接错误及 HTTP 502/503/504 最多额外重试两次，
间隔 1 秒、3 秒；证书或解析错误不立即重试。

同一轮正式榜下，预评接口异常时保留已有预评和原始采样时间。
首页同步失败后保留最后有效快照，按 15、30、60、120、最多 240 分钟退避重试。
不完整、格式错误或更旧的面板不会覆盖缓存。暂停/退出可中断重试等待，休眠或离线会延迟工作。
官网 HTML 变化可能需要更新适配器。

缓存为[公共缓存目录](development.md#configuration)下的 `codex_radar_snapshot.json`。
源码环境手动更新前先完全退出 Usage，结束后再打开：

```sh
python3 codex_radar.py --force
# 可指定其他缓存文件：
python3 codex_radar.py --cache /tmp/radar.json --force
```

分数来自社区评测，不代表账户用量或官方模型评分。
