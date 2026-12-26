#!/bin/bash
# ClearGent 回归验收：python 单测 + ObjC 离屏自检 + 金标画板 + 副本一致 + 签名
#
#   ./verify.sh          只跑验收（缺测试二进制时才编译）
#   ./verify.sh --build  强制用 build_test.sh 重编测试二进制
#
# 注意：绝不调用 ./build.sh —— 那个脚本会杀掉现役实例并安装到 /Applications。
# 退出码：0 全绿；1 有失败；2 编译失败。
set -uo pipefail
cd "$(dirname "$0")"

APP="ClearGent.app"
BIN="build/ClearGent-test"
GOLDEN="tests/golden/menu-sheet.png"
OUT="tests/out"
FAIL=0
mkdir -p "$OUT"
# 上一轮留下的画板带扩展属性时，writeToFile:atomically: 覆盖会失败，
# 表现为「✗ 金标画板写盘成功」的假红。每轮先清掉，保证可重复跑。
rm -f "$OUT/menu-sheet.png"

if [ "${1:-}" = "--build" ]; then
    ./build_test.sh || exit 2
elif [ ! -x "$BIN" ] || [ src/main.m -nt "$BIN" ]; then
    echo "== 测试二进制缺失或过期，先编译 =="
    ./build_test.sh || exit 2
fi

echo "① python 纯函数单测"
if PYTHONPATH=app python3 -m unittest discover -s tests -p "test_*.py" -q 2>&1 | tail -2; then
    :
else
    echo "   ✗ 单测未通过"
    FAIL=1
fi

echo "② ObjC 离屏自检（--selftest）"
SELF="$("$BIN" --selftest "$OUT/menu-sheet.png" 2>&1)"
RC=$?
echo "$SELF" | grep -c "✓" | sed 's/^/   通过项：/'
if [ "$RC" -ne 0 ] || echo "$SELF" | grep -q "✗"; then
    echo "$SELF" | grep "✗" | sed 's/^/   /'
    echo "   ✗ 自检存在失败项（exit=${RC}）"
    FAIL=1
else
    echo "   PASS"
fi

echo "③ 金标画板比对"
if cmp -s "$GOLDEN" "$OUT/menu-sheet.png"; then
    echo "   一致"
else
    echo "   ✗ 画板与金标不一致（新图: $OUT/menu-sheet.png，金标: $GOLDEN）"
    FAIL=1
fi

echo "④ 包内 python 副本一致"
if [ -d "$APP/Contents/Resources/app" ]; then
    drift=0
    for f in app/*.py; do
        b="$(basename "$f")"
        cmp -s "$f" "$APP/Contents/Resources/app/$b" || { echo "   ✗ $b 与包内不一致"; drift=1; }
    done
    [ "$drift" -eq 0 ] && echo "   一致" || { echo "   先跑 ./build.sh 重新拷入"; FAIL=1; }
else
    echo "   ✗ 缺少 $APP/Contents/Resources/app"
    FAIL=1
fi

echo "⑤ 签名"
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    echo "   PASS"
else
    echo "   ✗ codesign 校验失败"
    FAIL=1
fi

echo "⑥ 版本号与规则版本一致"
VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist 2>/dev/null)"
BLD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist 2>/dev/null)"
RULES_PY="$(sed -n 's/^RULES_VERSION = \([0-9][0-9]*\).*/\1/p' app/junk.py | head -1)"
RULES_PLIST="$(/usr/libexec/PlistBuddy -c 'Print :ACJunkRulesVersion' Info.plist 2>/dev/null)"
META_OK=1
if [ -z "$VER" ] || [ -z "$BLD" ]; then
    echo "   ✗ Info.plist 版本读取失败"; META_OK=0
fi
if [ -n "$VER" ]; then
    [ "$RULES_PY" = "$RULES_PLIST" ] || {
        echo "   ✗ 规则版本不一致：junk.py=$RULES_PY Info.plist ACJunkRulesVersion=$RULES_PLIST"; META_OK=0; }
    grep -q "version-${VER}-blue" README.md || { echo "   ✗ README 版本徽章不是 $VER"; META_OK=0; }
    grep -q "当前版本 ${VER}（build ${BLD}）" README.md || {
        echo "   ✗ README「当前版本」与 Info.plist（$VER / $BLD）不一致"; META_OK=0; }
    grep -q "^## ${VER} " CHANGELOG.md || { echo "   ✗ CHANGELOG 顶部不是 $VER"; META_OK=0; }
    if [ -f "$APP/Contents/Info.plist" ]; then
        BVER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null)"
        BRULES="$(/usr/libexec/PlistBuddy -c 'Print :ACJunkRulesVersion' "$APP/Contents/Info.plist" 2>/dev/null)"
        [ "$BVER" = "$VER" ] || { echo "   ✗ 包内版本 $BVER 与源码 $VER 不一致"; META_OK=0; }
        [ "$BRULES" = "$RULES_PY" ] || {
            echo "   ✗ 包内 ACJunkRulesVersion=$BRULES 与 junk.py=$RULES_PY 不一致"; META_OK=0; }
    fi
fi
[ "$META_OK" -eq 1 ] && echo "   一致" || FAIL=1

echo "⑦ 内嵌 Python 运行时"
for pyarch in arm64 x64; do
    RT="$APP/Contents/Resources/python-$pyarch/bin/python3.11"
    if [ -x "$RT" ]; then
        echo "   python-$pyarch: 就位"
    else
        echo "   ✗ 缺少 python-$pyarch 运行时（$RT）"
        FAIL=1
    fi
done
HOST_ARCH="$(uname -m)"
if [ "$HOST_ARCH" = "arm64" ]; then
    RT_USE="$APP/Contents/Resources/python-arm64/bin/python3.11"
else
    RT_USE="$APP/Contents/Resources/python-x64/bin/python3.11"
fi
if [ -x "$RT_USE" ]; then
    if "$RT_USE" -c 'import sys, json, plistlib, hashlib, ssl, ctypes, concurrent.futures; assert sys.version_info[:2] == (3, 11)' >/dev/null 2>&1 \
       && "$RT_USE" -c "import sys; sys.path.insert(0, '$APP/Contents/Resources/app'); import core, junk, large, uninstall, usage, startup, backup, spacehistory" >/dev/null 2>&1; then
        echo "   可用（$HOST_ARCH · $("$RT_USE" -c 'import sys; print(sys.version.split()[0])' 2>/dev/null)）"
    else
        echo "   ✗ $HOST_ARCH 运行时无法启动、缺少标准库或导入扫描模块失败"
        FAIL=1
    fi
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "== 全部通过 =="; else echo "== 存在失败项 =="; fi
exit "$FAIL"
