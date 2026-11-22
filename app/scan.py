#!/usr/bin/env python3
"""一次性扫描入口。

原生外壳启动本进程，把进度与结果持续写入状态文件（原子替换），
外壳轮询该文件刷新界面。进程结束即退出，不常驻、不监听端口。
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import core  # noqa: E402
import junk  # noqa: E402
import uninstall  # noqa: E402
import usage  # noqa: E402

INTERVAL = 0.3


def write_state(path, payload):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False)
    os.replace(tmp, path)


def main():
    if len(sys.argv) < 2:
        print("usage: scan.py <state-file> [--mode orphan|junk|uninstall|usage]",
              file=sys.stderr)
        return 2

    state_path = sys.argv[1]
    mode = "orphan"
    if "--mode" in sys.argv:
        idx = sys.argv.index("--mode")
        if idx + 1 < len(sys.argv):
            mode = sys.argv[idx + 1]

    if mode == "junk":
        state = junk.JunkState()
        target = junk.run_junk_scan
    elif mode == "uninstall":
        state = uninstall.UninstallState()
        target = uninstall.run_uninstall_scan
    elif mode == "usage":
        state = usage.UsageState()
        target = usage.run_usage_scan
    else:
        state = core.ScanState()
        target = core.run_scan

    worker = threading.Thread(target=target, args=(state,), daemon=True)
    worker.start()

    write_state(state_path, state.snapshot())
    while worker.is_alive():
        time.sleep(INTERVAL)
        try:
            write_state(state_path, state.snapshot())
        except OSError:
            break

    state.running = False
    write_state(state_path, state.snapshot())
    return 0


if __name__ == "__main__":
    sys.exit(main())
