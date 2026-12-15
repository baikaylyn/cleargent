<p align="center">
  <img src="assets/icon.png" width="120" alt="ClearGent 图标">
</p>

<h1 align="center">ClearGent</h1>

<p align="center">macOS 卸载残留扫描：先把“这是什么、为什么留下”讲清楚，再让你决定删不删。</p>

<p align="center">
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%2011%2B-lightgrey">
  <img alt="version" src="https://img.shields.io/badge/version-1.6.1-blue">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-brightgreen">
</p>

---

## 它解决什么问题

macOS 上把 App 拖进废纸篓，只删掉了 `.app` 外壳。真正的数据还留在 `~/Library`：

- `Application Support` / `Caches` / `Preferences` / `Logs`
- `Containers` / `Group Containers`（沙盒数据）
- `LaunchAgents`（开机启动项）

ClearGent 扫描这些位置，和当前已安装的应用做交叉比对，把“找不到主人的数据”列出来，并解释每一份是什么、当初为什么没被清掉。

## 功能

- **扫描与归因**：按目录内容判断真实用途（Electron 结构、游戏存档布局、SDK 标识、plist 等），不只看文件夹名字。
- **逐项解释**：每一项都给出「这是什么 / 为什么留在这里 / 目录内容 / 风险等级 / 归属置信度」。
- **本地证据层**：只读目录里现成的元数据（Electron 结构、存档布局、SDK 标识等），把「无法确认」变成有依据的说明；证据不足时退回保守结论，不猜用途。
- **占用分布树图**：顶栏可切换「列表 / 分布」，方块面积正比体积，支持按位置 / 风险分组，单击展开、⌘ 点击勾选。
- **扫描过程可视化**：实时显示当前动作、已发现项数与体积、耗时，以及最近流入的条目。
- **安全删除**：只允许操作 `~/Library` 下的路径，越界直接拒绝；删除走 `NSFileManager` 移入废纸篓，不调用 `rm`，随时可恢复。
- **应用卸载**：切到「卸载」即可列出 `/Applications` 下的应用及其残留（应用支持、容器、共享容器、启动项），确认后一次性移入废纸篓；Mac App Store 装的 iPhone / iPad 应用也能识别并卸载。
- **系统与已装应用排除**：`com.apple.*`、守护进程、仍在使用中的应用一律不列出。
- **存档保护**：识别到 `save` / `profile` / `game-slot` / `shader-cache` 等结构即锁定，不可勾选。
- **菜单栏常驻**：不占 Dock，菜单栏用自绘「桶 + 液位」图标显示废纸篓体积与项数（液位三档配色），菜单为自绘不透明面板，可一键清理安全缓存、重新扫描、打开主界面。
- **结果缓存**：扫描结果落盘，再次打开先显示上次结果，避免每次都触发系统授权弹窗。
- **无本地服务**：界面通过自定义 `cleargent://` 协议从 App 包内读取，不启动 HTTP 服务、不占端口。

## 界面

主界面为原生外壳 + 包内 HTML/CSS/JS，深色列表按大小排序，右侧标注风险等级（可清理 / 运行中 / 谨慎）。

![ClearGent 主界面](screenshots/cleargent-main.png)

> 上图为实机窗口截图（只截取应用窗口，不含桌面；路径中的用户名已隐去）。当前版本 1.6.2（build 16）。

## 下载

到 [Releases](https://github.com/baikaylyn/cleargent/releases/latest) 下 `ClearGent-1.6.2.dmg`，打开后把 App 拖进「应用程序」。首次打开会被 Gatekeeper 拦一下：右键点 App →「打开」，或到「系统设置 → 隐私与安全性」里点「仍要打开」。

## 系统要求

- macOS 11.0 或更高版本
- 构建需要 Xcode Command Line Tools 与 Python 3

## 从源码构建

```bash
git clone git@github.com:baikaylyn/cleargent.git
cd cleargent
./build.sh
```

`build.sh` 会编译 Objective-C 外壳、组装 `.app`，并安装到 `/Applications`、注册后台常驻服务。图标优先使用仓库内的定稿 `assets/AppIcon.icns`——该文件与 `/Applications/ClearGent.app` 里的真机图标逐字节一致（2026-12-14 校准，白底青色垃圾桶），缺失时才用 `tools/make_icon.py` 现场生成 16–1024 全尺寸。

打包 DMG 用 `./make-dmg.sh`，产物落在 `build/`。

## 安全与隐私

- 扫描阶段**只读**，不修改任何文件。
- 删除必须经过用户勾选/确认；原生路径护栏只放行缓存、残留、临时安装包残渣与 `/Applications` 中的应用包，`.ssh`、钥匙串、下载目录等敏感位置不在删除范围内。
- 扫描结果只保存在本机，不上传。网络仅用于检查和下载新版本：默认每天最多静默请求一次 Release 信息，也可从菜单栏手动检查；更新安装包下载后会校验版本与签名。
- 首次扫描受 TCC 保护的目录时，系统可能要求「完全磁盘访问权限」；不授权也能用，但废纸篓统计会显示为“约 N 项”。

## 已知限制

- 未做代码签名公证，首次打开可能被 Gatekeeper 拦截（右键打开即可）。
- 「完全磁盘访问权限」在 App 重新启动后才生效，弹窗里的「重启并重试」会自动重启后接着清空。
- 受系统「应用管理」保护的应用（多数从 App Store 装的）直删会被拒绝，ClearGent 会自动改由 Finder 删除，首次需要允许一次自动化授权。

## 目录结构

```
.
├── src/              Objective-C 外壳
├── app/              扫描引擎（Python）与界面（HTML/CSS/JS）
├── tools/            图标生成
└── build.sh / make-dmg.sh
```

## 许可

[MIT](LICENSE)。可以自由使用、修改、分发，包括商用；保留版权声明即可。

## 反馈

- Bug / 建议：GitHub Issues
- 作者：[@baikaylyn](https://github.com/baikaylyn)
