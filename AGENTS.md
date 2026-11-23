# AGENTS.md · ClearGent

> 给所有 AI 编程工具的交接说明。**开工前先读本文件并 `git pull`，收工前更新「最近变更」再提交。**
> 更新时间：2026-11-22

## 定位

macOS 卸载残留扫描工具。核心不是「删得快」，而是先解释清楚每个残留是什么、来自哪里，再由用户决定是否清理；附带废纸篓监控与菜单栏常驻。

## 技术栈

- Objective-C（`src/main.m`）
- `./build.sh` 完成编译 → 图标 → 组装 → 安装到 `/Applications` → 注册后台服务

## 目录

| 路径 | 内容 |
|---|---|
| `src/` | 主程序源码 |
| `app/` | 应用组装产物 |
| `build.sh` / `make-dmg.sh` | 构建与打包 |
| `tools/` | 辅助脚本 |
| `Info.plist` | 应用配置 |
| `README.md`、`项目进度.md`、`构建与打包.md` | 交接与构建文档 |

## 常用命令

```bash
./build.sh                    # 构建并安装到 /Applications
./make-dmg.sh                 # 打包 DMG（产物 build/ClearGent-1.1.dmg）
```

## 当前状态（2026-11-23）

- 版本 1.1，已安装并后台运行（2026-11-15 构建），DMG 201 KB
- 主界面、原生外壳、菜单栏常驻、后台服务均已完成
- 未完成：**未公证**；无完全磁盘访问权限时 `~/.Trash` 只能按事件流估算
- 本机 CommandLineTools 残留导致 `swiftc` 编译失败，外壳已改用 clang 编 Objective-C 绕过

## 注意事项

- 清理判定必须参考 Pearcleaner / 腾讯柠檬 的成熟标准，只清理安全可再生的缓存
- 删除前必须展示来源与解释，不做静默清理
- 构建会直接覆盖 `/Applications/ClearGent.app`
- 签名与权限说明见 `构建与打包.md`

## 最近变更

- 2026-11-23 回写总账：补未公证、权限限制与 swiftc 问题
- 2026-11-22 建立本文件

## GitHub 同步

- 远程：`git@github.com:baikaylyn/cleargent.git`（**公开**）
- 最近同步：2026-11-23 首次推送 AGENTS.md；最新提交以 `git log -1` 为准
