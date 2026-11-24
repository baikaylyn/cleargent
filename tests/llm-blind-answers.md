# 盲测回答（模型身份，仅依据 llm-blind-inputs.json，未查看规则表答案）

| # | 目录名 | 我会怎么回答 | 把握度 |
|---|---|---|---|
| 1 | com.phoenix.video | 视频类应用的沙盒容器，Data 里是应用数据 | 中 |
| 2 | Kingsoft | 金山软件的数据目录；office6 是 WPS Office 的内部版本目录，应该是 WPS 残留 | 中高 |
| 3 | PremiumSoft CyberTech | 子目录直接写着 Navicat CC，是 Navicat 数据库工具的数据 | 高 |
| 4 | com.cnspeedtest.globalspeed | 网速测试类应用的沙盒容器 | 中 |
| 5 | com.phoenix.video.appPushExtension | 视频应用的推送扩展组件容器 | 中 |
| 6 | SummaryGuard | 某个汇总/守护工具生成的归档文件，看起来是中文文档的备份 | 中 |
| 7 | com.phoenix.video | 视频应用的共享容器，含推送扩展配置 | 中 |
| 8 | org.sparkle-project.Downloader | Sparkle 是 macOS 常用更新框架，这是它的下载器缓存 | 高 |
| 9 | imagetasks.iStatisticaHelper | 从名字看是 iStatistica 系统监控工具的辅助程序 | 中 |
| 10 | imagetasks.iStatisticaUtilities | 同上，iStatistica 的工具组件 | 中 |
| 11 | WheelHub | 某个叫 WheelHub 的滚轮/窗口工具的配置目录，store.json 可能存偏好 | 低 |
| 12 | 682161 | 纯数字目录名，无法判断；子目录 TTPOrbuService 像某个后台服务 | 低 |
| 13 | com.phoenix.video.WidgetExtension | 视频应用的小组件扩展容器 | 中 |
| 14 | com.wuziqi.SenPlayer.WMGF43B6H4 | 某个播放器（ SenPlayer ）的容器，后缀像设备标识 | 低 |
| 15 | com.prect.NavicatPremium.scheduleGroup | Navicat Premium 的计划任务共享数据 | 高 |
| 16 | com.prect.Navicat.launcherGroup | Navicat 启动器组件的共享数据 | 高 |
| 17 | (null) | 目录名异常，无法判断用途；Documents 里可能有文档 | 低 |
| 18 | kotlin | Kotlin 编译器的守护进程数据 | 高 |
| 19 | 爱思助手 | iOS 设备管理工具，QtWebEngine 是其内置浏览器内核的缓存 | 中高 |

## 统计

- 有把握（高/中高）：6 项 — #2 #3 #8 #15 #16 #18
- 有一点把握（中）：8 项 — #1 #4 #5 #7 #9 #10 #13 #19
- 基本猜不出（低）：5 项 — #6 #11 #12 #14 #17

## 关键发现

1. 模型答得好的 6 项，**靠的全是目录名里的公开知识**：Kingsoft→WPS、Navicat、Sparkle、Kotlin。
   这些恰好是本地名称字典能覆盖的，模型没有带来增量。
2. 模型答不出的 5 项，是因为**输入里没有文件内容**：
   - #11 WheelHub：规则层读了 store.json 里的 `workspaces/hotKeyCode` 才认出来，盲测输入只有文件名。
   - #12 682161：规则层从 `TTPOrbuService` 子目录名命中，模型只看到这个名字猜不出。
   - #17 (null)：规则层多看一层才找到 `.qimei`，盲测输入只有 `Documents`。
   - #14 / #6：确实缺证据。
3. 模型**有 3 项会给出与事实不同的说法**：#6 以为是普通备份工具（实际是 WorkBuddy 自己的数据，应从列表排除）、
   #12 和 #14 只能含糊其辞。这类输出如果进了删除工具的界面，反而比"无法确认归属"更危险——
   它读起来像结论，其实是猜测。

结论：在这个数据集上，模型没有提供本地规则之外的有效增量，且引入了"流畅的猜测"这一新风险。
