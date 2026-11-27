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

echo
if [ "$FAIL" -eq 0 ]; then echo "== 全部通过 =="; else echo "== 存在失败项 =="; fi
exit "$FAIL"
