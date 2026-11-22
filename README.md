# ClearGent

macOS 卸载残留扫描工具。核心不是「删得快」，而是**先解释清楚，再让你决定**。

## 运行

应用安装在 `/Applications/ClearGent.app`，从启动台或应用程序文件夹双击即可。

源码在 `~/开发台/ClearGent`。重新构建（编译 → 生成图标 → 组装 → 安装到 `/Applications` → 注册后台常驻服务）：

```bash
./build.sh
```

构建、签名、权限与 DMG 打包的完整说明见 [`构建与打包.md`](构建与打包.md)；DMG 产物为 `build/ClearGent-1.1.dmg`。

## 它解决什么问题

macOS 上把应用拖进废纸篓，只删掉了 `.app` 外壳。数据留在 `~/Library` 下：

- 应用支持数据（`Application Support`）
- 缓存（`Caches`）
- 偏好设置（`Preferences`）
- 日志（`Logs`）
- 沙盒容器（`Containers` / `Group Containers`）
- 开机启动项（`LaunchAgents`）

本工具扫描这些位置，交叉比对已安装应用，把「找不到主人的数据」列出来，并解释它是什么、为什么留下。

## 架构（单进程）

```
ClearGent.app
├── Contents/MacOS/ClearGent    原生外壳（Objective-C，约 192 KB）
├── Contents/Resources/AppIcon.icns
└── Contents/Resources/app
    ├── scan.py                 一次性扫描入口
    ├── core.py                 扫描与归因引擎
    └── web/                    界面（HTML/CSS/JS）
```

- 界面通过自定义 `cleargent://` 协议从包内读取，**不启动 HTTP 服务、不占端口**
- JS 与原生通过 `WKScriptMessageHandler` 通信，`bridge.js` 把 `/api/*` 请求转成原生消息
- 扫描时启动一次性 python 子进程，进度写入临时状态文件，外壳轮询刷新；扫描结束进程即退出
- 删除走 `NSFileManager trashItemAtURL:`，原生调用，不启动外部命令、不触发授权弹窗

## 图标

`tools/makeicon.m` 用 CoreGraphics 直接绘制，不依赖任何位图素材：

```bash
./build/makeicon build/icon-1024.png 1024
```

构成：白色超椭圆（squircle）底板 + 一圈极淡浅灰描边 + 品牌蓝 `#0A84FF` 的实心垃圾桶
（桶盖、提手、桶身下缘圆角、两道透明竖槽）。四角透明，浅色 / 深色背景都清楚。

`build.sh` 会按 16/32/64/128/256/512/1024 分别渲染（不是缩放，小尺寸也锐利），
再交给 `iconutil` 打包成 `AppIcon.icns`。

## 废纸篓监控 · 菜单栏常驻

**不需要打开主界面，也不会在 Dock 里占位置。** `com.wilkins.cleargent.trash`
以 `--background` 模式把主程序常驻在后台（登录自启 + KeepAlive 保活），
在菜单栏放一个废纸篓图标：

```
[废纸篓图标] 5.3 MB
```

点菜单栏图标可以：

- 查看「可清理多少 · 多少项」；
- **一键清理安全缓存**；
- 重新扫描缓存；
- 打开主界面（主窗口只在需要时出现，关掉后回到菜单栏）；
- 清空废纸篓。

`Info.plist` 设置了 `LSUIElement=true`，无论从启动台还是菜单栏打开，都不占 Dock。
后台常驻同样负责 FSEvents 监听和废纸篓统计；清空或新增都会立刻反映到菜单栏菜单里。

### 触发链路

1. **常驻进程的实时监听（主力）**——后台实例开一条 FSEvents 流盯着 `~/.Trash`，
   事件到达后去抖 0.35 秒，每 20 秒再对一次账。启动时把事件 ID 往回退 5000 回放一段，
   让已经在废纸篓里的东西也进统计；头 6 秒内的事件算「回放」，只补数字不弹提示条。
2. **`pear://` 协议接管**——`Info.plist` 注册了 `pear` scheme，系统里任何组件用
   `pear://openApp?path=...` 发起「深度卸载」请求都由 ClearGent 接住。
3. **单实例交接**——正常方式启动时会向后台实例发
   `com.wilkins.cleargent.showWindow` 分布式通知并自行退出，由后台实例把主窗口叫出来。

### 关于数字准确性和清空

`~/.Trash` 受 TCC 保护，**默认不允许枚举**：

- 有「完全磁盘访问权限」→ 项数与体积**精确**，清空直接生效
- 没有 → 只能统计到事件流里见过的项目，显示为「约 N 项」；
  点清空会弹窗引导去授权

> **不要用 AppleScript 问 Finder。** 那会触发「想访问其他 App 的数据」授权弹窗，
> 而 ad-hoc 签名每次重建 cdhash 都变，系统记不住授权 —— 等于每次启动都弹一次。
> 现在整条 AppleScript 路径已经移除。

### 为什么不再每次打开都弹授权

扫描 `~/Library/Group Containers` 等受 TCC 保护的目录会触发
「想访问其他 App 的数据」。过去前端一打开就无条件重新扫描，
于是每开一次窗口都问一遍。

现在扫描结果落盘到 `~/Library/Application Support/ClearGent/last-scan.json`，
启动时先读缓存，界面显示「显示上次扫描结果 · 点「重新扫描」更新」。
页面加载不再自动扫描；只有「首次真正打开主界面且无缓存」或用户主动点
「重新扫描」才启动 python 子进程，后台常驻启动本身不扫描。
叠加常驻后进程不再反复重启，首次允许一次授权即可。

## 安全设计

- **只读扫描**，扫描阶段不写任何文件
- **系统组件不列出**：`com.apple.*`、守护进程名一律排除
- **已装应用不列出**：交叉比对 bundle id、名称词元、厂商别名
- **存档保护**：检测到 `save` / `profile` / `game-slot` / `shader-cache` 等结构即锁定，无法勾选
- **路径护栏**：只允许操作 `~/Library` 下的路径，越界直接拒绝
- **删除进废纸篓**，不调用 `rm`，随时可恢复
- 扫描排除本应用自身的数据（bundle id `com.wilkins.agentclear`，同时排除 `cleargent` / `agentclear` / `orphansweep` 三套前缀）

## 每条残留会告诉你

| 面板 | 内容 |
|---|---|
| 这是什么 | 基于目录内容判断真实用途——Electron 结构、游戏存档布局、SDK 标识、plist 等 |
| 为什么留在这里 | 卸载机制为什么没清理它 |
| 目录内容 | 特征文件列表，供你自己核对 |
| 风险 / 置信度 | 三档风险 + 归属可信度，低置信度标「归属不确定」 |

## 已知环境问题

本机 CommandLineTools 存在升级残留：`module.modulemap`(2023) 与 `bridging.modulemap`(2025) 重复定义 `SwiftBridging` 模块，导致 `swiftc` 编译失败（修复需 sudo）。因此外壳用 `clang` 编译 Objective-C，而非 Swift/SwiftUI。

## 关于 pear:// 弹框（已解决）

曾长期出现「未设定用来打开URL `pear://openApp?path=...`」的系统弹框，**每次有 `.app` 进入废纸篓就触发**。

定位过程与结论：

- 触发条件：任意 `.app` 落入 `~/.Trash`
- 腾讯柠檬主程序里有唯一对得上的实现：`-[LemonDNCServier __openAppWithAppPath:]`
- 但把柠檬**完整移除**（主程序、`/Library` 下的 daemon 与 plist 全部消失）后，请求仍在发出
- 说明系统里还有别的组件沿用同一套 `pear://openApp` 约定（Pearcleaner 当年公开的集成接口）

最终解决方式不是在调用方做手术，而是**在协议层接管**：ClearGent 注册 `pear` scheme，
请求一律被静默接住并转成有用的提示条，系统不再弹「未设定用来打开URL」。

清理记录：

- 腾讯柠檬：主程序移到 `/tmp/removed-apps/TencentLemon.disabled`；用户级缓存与偏好已清空；
  `/Library` 下的 LaunchDaemon、`/Library/Application Support/Lemon` 在移除时已由柠檬自身清除
- Pearcleaner 残留全清：Application Scripts ×3、HTTPStorages ×3、Group Containers ×1
- `com.tencent.Lemon.trash.plist` 与 `com.tencent.LemonMonitor` 已停用并移出

想恢复腾讯柠檬：把 `/tmp/removed-apps/TencentLemon.disabled` 改回 `.app` 放回 `/Applications` 即可。
