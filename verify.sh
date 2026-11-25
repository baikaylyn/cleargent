#!/bin/bash
# ClearGent 回归验收：纯函数单测 + 包内副本一致 + 签名
#
#   ./verify.sh          全跑
#   ./verify.sh --build  先 ./build.sh 再验收（会把 app/ 重新拷进包内）
#
# 退出码：0 全绿；1 有失败。
set -uo pipefail
cd "$(dirname "$0")"

APP="ClearGent.app"
FAIL=0

if [ "${1:-}" = "--build" ]; then
    echo "== 先构建 =="
    ./build.sh || exit 2
fi

echo "① 纯函数单测"
if PYTHONPATH=app python3 -m unittest discover -s tests -p "test_*.py" -q 2>&1 | tail -3; then
    :
else
    echo "   ✗ 单测未通过"
    FAIL=1
fi

echo "② 包内 python 副本与源码一致"
if [ -d "$APP/Contents/Resources/app" ]; then
    drift=0
    for f in app/*.py; do
        b="$(basename "$f")"
        if ! cmp -s "$f" "$APP/Contents/Resources/app/$b"; then
            echo "   ✗ $b 与包内不一致"
            drift=1
        fi
    done
    if [ "$drift" -eq 0 ]; then
        echo "   一致"
    else
        echo "   先跑 ./build.sh 重新拷入"
        FAIL=1
    fi
else
    echo "   ✗ 缺少 $APP/Contents/Resources/app"
    FAIL=1
fi

echo "③ 签名"
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    echo "   PASS"
else
    echo "   ✗ codesign 校验失败"
    FAIL=1
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "== 全部通过 =="; else echo "== 存在失败项 =="; fi
exit "$FAIL"
