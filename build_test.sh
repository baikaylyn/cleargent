#!/bin/bash
# 只编译测试二进制，绝不安装、不杀现役进程。
# 产物：build/ClearGent-test
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
clang -fobjc-arc -O2 -mmacosx-version-min=11.0 \
      -framework Cocoa -framework WebKit -framework CoreServices -framework QuartzCore \
      src/main.m -o build/ClearGent-test
echo "built: build/ClearGent-test"
