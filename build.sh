#!/bin/bash
# 编译并组装 ClearGent.app，安装到 /Applications，并注册「废纸篓监控」登录项
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/ClearGent.app"          # 构建产物（项目内）
DEST="/Applications/ClearGent.app" # 实际使用位置（路径稳定，无空格）
BIN="$DEST/Contents/MacOS/ClearGent"
AGENT="$HOME/Library/LaunchAgents/com.wilkins.cleargent.trash.plist"
OLD_AGENT="$HOME/Library/LaunchAgents/com.wilkins.agentclear.trash.plist"

echo "==> 停止正在运行的主程序实例"
MAIN="/Applications/ClearGent.app/Contents/MacOS/ClearGent"
LEGACY_MAIN="/Applications/ClearGent.app/Contents/MacOS/AgentClear"
pkill -f "^$MAIN" 2>/dev/null || true
pkill -f "^$LEGACY_MAIN" 2>/dev/null || true
# 等进程真正退出，避免运行中的包被系统挪进废纸篓；只精确匹配主程序，
# 不会误杀工作区里那个同名的菜单栏常驻进程
for _ in $(seq 1 40); do
    pgrep -f "^$MAIN" >/dev/null 2>&1 || pgrep -f "^$LEGACY_MAIN" >/dev/null 2>&1 || break
    sleep 0.2
done
pkill -9 -f "^$MAIN" 2>/dev/null || true
pkill -9 -f "^$LEGACY_MAIN" 2>/dev/null || true
sleep 0.3

echo "==> 编译原生外壳"
mkdir -p "$DIR/build"
# 通用二进制：arm64（Apple Silicon）+ x86_64（Intel），避免 Intel Mac 上打不开
clang -fobjc-arc -O2 -mmacosx-version-min=11.0 -arch arm64 -arch x86_64 \
      -framework Cocoa -framework WebKit -framework CoreServices -framework QuartzCore \
      $DIR/src/*.m -o "$DIR/build/ClearGent"

echo "==> 生成图标"
mkdir -p "$DIR/build"
# 首选深色玻璃家族版图标（与 HolderGent / UcGent / MonitorGent / WorkGent / TockGent 同风格）。
# 需要 python3 + Pillow；环境不满足时回退到旧的 ObjC 生成器，保证构建不中断。
ICON_OK=0
# 已定稿的图标（assets/AppIcon.icns，白底版）优先；没有才现场生成，
# 免得每次构建都被生成器覆盖回旧版深色玻璃图标。
if [ -f "$DIR/assets/AppIcon.icns" ]; then
    cp "$DIR/assets/AppIcon.icns" "$DIR/build/AppIcon.icns"
    echo "==> 使用已定稿图标 assets/AppIcon.icns"
    ICON_OK=1
fi
if [ "$ICON_OK" -ne 1 ] && command -v python3 >/dev/null 2>&1 && python3 -c "import PIL" >/dev/null 2>&1; then
    if python3 "$DIR/tools/make_icon.py"; then
        ICON_OK=1
    else
        echo "   (深色玻璃图标生成失败，回退旧版生成器)"
    fi
else
    echo "   (缺少 python3/Pillow，回退旧版生成器)"
fi
if [ "$ICON_OK" -ne 1 ]; then
    clang -fobjc-arc -O2 -mmacosx-version-min=11.0 -framework Cocoa \
          "$DIR/tools/makeicon.m" -o "$DIR/build/makeicon"
    rm -rf "$DIR/build/AppIcon.iconset"
    mkdir -p "$DIR/build/AppIcon.iconset"
    for s in 16 32 64 128 256 512 1024; do
        "$DIR/build/makeicon" "$DIR/build/AppIcon.iconset/tmp-$s.png" "$s" >/dev/null
    done
    cd "$DIR/build/AppIcon.iconset"
    cp tmp-16.png   icon_16x16.png;      cp tmp-32.png  icon_16x16@2x.png
    cp tmp-32.png   icon_32x32.png;      cp tmp-64.png  icon_32x32@2x.png
    cp tmp-128.png  icon_128x128.png;    cp tmp-256.png icon_128x128@2x.png
    cp tmp-256.png  icon_256x256.png;    cp tmp-512.png icon_256x256@2x.png
    cp tmp-512.png  icon_512x512.png;    cp tmp-1024.png icon_512x512@2x.png
    rm -f tmp-*.png
    cd "$DIR"
    iconutil -c icns "$DIR/build/AppIcon.iconset" -o "$DIR/build/AppIcon.icns"
fi

echo "==> 组装应用包"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$DIR/build/ClearGent" "$APP/Contents/MacOS/ClearGent"
cp "$DIR/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp -R "$DIR/app" "$APP/Contents/Resources/app"
# 内嵌 Python 运行时：扫描引擎不再依赖系统 /usr/bin/python3（未装 Xcode 命令行
# 工具的 Mac 上它只是个会弹安装框的 xcrun 壳）。vendor/ 没有时从同机的
# DeepCleanGent 内嵌运行时复制（只留解释器 + 标准库；头文件、libpython、测试不带）。
PY_RUNTIME_SRC="/Applications/DeepCleanGent.app/Contents/Resources"
for pyarch in arm64 x64; do
    VENDOR="$DIR/vendor/python-$pyarch"
    if [ ! -x "$VENDOR/bin/python3.11" ] && [ -x "$PY_RUNTIME_SRC/python-$pyarch/bin/python3.11" ]; then
        echo "==> 复制内嵌 Python 运行时 python-$pyarch（来源 DeepCleanGent）"
        rm -rf "$VENDOR"
        mkdir -p "$VENDOR/bin" "$VENDOR/lib"
        cp "$PY_RUNTIME_SRC/python-$pyarch/bin/python3.11" "$VENDOR/bin/"
        cp -R "$PY_RUNTIME_SRC/python-$pyarch/lib/python3.11" "$VENDOR/lib/"
    fi
done
for pyarch in arm64 x64; do
    VENDOR="$DIR/vendor/python-$pyarch"
    if [ -x "$VENDOR/bin/python3.11" ]; then
        mkdir -p "$APP/Contents/Resources/python-$pyarch/bin" "$APP/Contents/Resources/python-$pyarch/lib"
        cp "$VENDOR/bin/python3.11" "$APP/Contents/Resources/python-$pyarch/bin/"
        cp -R "$VENDOR/lib/python3.11" "$APP/Contents/Resources/python-$pyarch/lib/"
    else
        echo "   ⚠️ 缺少 python-$pyarch 运行时：对应架构上扫描会回退系统 python3"
    fi
done
cp "$DIR/src/update-install.sh" "$APP/Contents/Resources/update-install.sh"
chmod 755 "$APP/Contents/Resources/update-install.sh"
cp "$DIR/Info.plist" "$APP/Contents/Info.plist"
# 期望的缓存规则版本以 app/junk.py 的 RULES_VERSION 为准，盖进包内 Info.plist
# 的 ACJunkRulesVersion（原生侧读这个键判断要不要自动重扫，代码里不再写死数字）。
# verify.sh 会校验源 Info.plist 与 junk.py 两处一致。
JUNK_RULES="$(sed -n 's/^RULES_VERSION = \([0-9][0-9]*\).*/\1/p' "$DIR/app/junk.py" | head -1)"
if [ -n "$JUNK_RULES" ]; then
    /usr/bin/plutil -replace ACJunkRulesVersion -integer "$JUNK_RULES" "$APP/Contents/Info.plist" 2>/dev/null || true
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 清理缓存文件"
find "$APP" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true
find "$APP" -name "*.pyc" -delete 2>/dev/null || true

# 固定身份签名：ad-hoc 签名每次构建 cdhash 都会变，会让 TCC（完全磁盘访问等）
# 已授权项失效。用本地证书签名后，指定要求只依赖 bundle id + 证书，重建不再掉权限。
# 下面这个证书名是作者本机的自签证书；你的机器上没有它时会自动回退 ad-hoc。
# 想用固定身份：export CLEARSIGN_ID="你自己的证书名"
SIGN_ID="${CLEARSIGN_ID:-AgentClear Local Signing}"
echo "==> 签名"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
    codesign --force --sign "$SIGN_ID" --identifier com.wilkins.agentclear "$APP" \
        || { echo "   固定签名失败，回退 ad-hoc"; codesign --force --sign - "$APP"; }
    echo "   已用 $SIGN_ID 签名"
else
    codesign --force --sign - "$APP" 2>/dev/null || echo "   (签名跳过)"
    echo "   未找到「$SIGN_ID」，使用 ad-hoc（每次重建后 TCC 授权需重新授予）"
fi

echo "==> 安装到 /Applications"
# 先把旧包 mv 走再拷新的：直接 rm -rf 会被安全机制拦成废纸篓残影
OLD_DEST="$(mktemp -d "${TMPDIR:-/tmp}/cleargent-old.XXXXXX")"
if [ -d "$DEST" ]; then
    mv "$DEST" "$OLD_DEST/old.app" 2>/dev/null || true
fi
cp -R "$APP" "$DEST"
rm -rf "$OLD_DEST" 2>/dev/null || true

echo "==> 安装后台常驻服务（登录自启 + 进程保活）"
# 旧名服务先彻底卸载，避免两份实例同时常驻
launchctl bootout "gui/$(id -u)/com.wilkins.agentclear.trash" 2>/dev/null || true
launchctl bootout "gui/$(id -u)/com.wilkins.cleargent.trash" 2>/dev/null || true
rm -f "$OLD_AGENT"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.wilkins.cleargent.trash</string>
	<key>ProgramArguments</key>
	<array>
		<string>$BIN</string>
		<string>--background</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>StandardOutPath</key>
	<string>$HOME/Library/Logs/ClearGent.log</string>
	<key>StandardErrorPath</key>
	<string>$HOME/Library/Logs/ClearGent.log</string>
</dict>
</plist>
PLIST
LABEL="com.wilkins.cleargent.trash"
if launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null \
   || launchctl load "$AGENT" 2>/dev/null; then
    # 让 launchd 独占实例。不要再用 open 启动第二份，
    # 否则单实例检测会让服务以 code 0 反复退出、KeepAlive 一直重调度。
    launchctl kickstart -k "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
else
    echo "   (当前会话无法注册；配置已就位，下次登录自动生效)"
    echo "==> 当前会话直接拉起后台实例"
    if ! pgrep -f "^$MAIN" >/dev/null 2>&1; then
        open -a "$DEST" --args --background >/dev/null 2>&1 || true
    fi
fi

echo "==> 完成: $DEST"
