# 金标画板说明（ClearGent 重构安全网）

`menu-sheet.png` 是**重构前的正确绘制结果**，由测试二进制离屏渲染生成：

```
./build_test.sh
./build/ClearGent-test --selftest tests/golden/menu-sheet.png
```

## 画板里是什么

同一块深色画布上，固定内容的五种菜单行状态 + 一条分隔线：

1. 普通行「清理 12.3 MB」+ 右侧体积
2. 悬停态（左侧蓝色强调条 + 圆角高亮底）
3. 危险行「退出 ClearGent」（`destructive`）
4. 一条 1px 分隔线（14pt 内缩）
5. 禁用行「正在扫描…」

同时 `--selftest` 还会断言 18pt 状态图标：渲染尺寸 18×18、墨量在 2%–80%、
液位 0.18 与 0.62 画面不同、菜单展开态与清洁态不同。

## 为什么不用 build.sh

`build.sh` 会 **pkill 现役实例并安装到 /Applications**，不适合做测试构建。
`build_test.sh` 只编 `build/ClearGent-test`，不安装、不杀进程、不碰登录项。

## 什么时候可以更新金标

只有**这次改动本来就要改外观**时才更新，并单独一个 commit 说明。
纯重构（拆类、提函数、改导入）绝不允许更新——不一致就是搬错了。

## 覆盖与不覆盖

覆盖：行底/悬停/强调条/图标与文字配色、字号、行高 32、右对齐体积、
禁用与危险配色、分隔线位置与透明度、图标液位与展开态差异。

不覆盖：菜单头部（`ACMenuHeaderView`）、迷你波形（`ACSparklineView`）、
真实菜单的整体排版与弹出位置——这些在拆 `src/main.m` 的对应类之前再补。
