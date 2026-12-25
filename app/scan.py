#!/usr/bin/env python3
"""一次性扫描入口。

原生外壳启动本进程，把进度与结果持续写入状态文件（原子替换），
外壳轮询该文件刷新界面。进程结束即退出，不常驻、不监听端口。
"""

from __future__ import annotations

import json
import functools
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import core  # noqa: E402
import junk
import launchd  # noqa: E402
import large  # noqa: E402
import spacehistory  # noqa: E402
import uninstall  # noqa: E402
import usage  # noqa: E402

INTERVAL = 0.3

# 界面要看的「流动感」：最近发现的条目、已发现数量、累计体积。
# 这些都由本进程在写状态时算出来，四个引擎（残留/缓存/卸载/记录）都不用改。
RECENT_LIMIT = 8


class Flow:
    """把引擎的增量结果压成界面能直接画的一小段状态。"""

    def __init__(self):
        self.seen = set()
        self.recent = []
        self.started_at = time.time()
        self.peak = 0

    def absorb(self, items):
        fresh = []
        for it in items or []:
            if not isinstance(it, dict):
                continue
            path = it.get("path")
            if not path or path in self.seen:
                continue
            self.seen.add(path)
            fresh.append({
                "name": it.get("name") or "",
                "path": path,
                "sizeBytes": it.get("sizeBytes") or 0,
                "risk": it.get("risk") or "safe",
                "kind": it.get("kind") or "",
            })
        if fresh:
            # 引擎每次都会重排 items，这里按体积把新到的排前面，界面读起来更像"流进来"
            fresh.sort(key=lambda x: -x["sizeBytes"])
            self.recent = (fresh + self.recent)[:RECENT_LIMIT]
        return fresh

    def decorate(self, snapshot, items):
        count = len(items or [])
        if count > self.peak:
            self.peak = count
        snapshot["found"] = count
        snapshot["foundBytes"] = sum((i.get("sizeBytes") or 0) for i in (items or [])
                                     if isinstance(i, dict))
        snapshot["recent"] = self.recent
        snapshot["elapsed"] = round(time.time() - self.started_at, 1)
        return snapshot


def write_state(path, payload):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False)
    os.replace(tmp, path)


def _run_orphan_full(state):
    """残留扫描 + 失效开机项。

    开机项放在最后追加：它只读 plist，秒级完成，不会拖慢原来的扫描；
    同一路径若已出现在残留结果里，就用这条更精确的替换掉（核心扫描只会
    给出「残留开机启动项」，而这里能说出到底指向哪个已消失的程序）。
    """
    core.run_scan(state)
    try:
        extra = launchd.scan_launch_items()
    except Exception:  # noqa: BLE001  开机项检查失败绝不能拖垮残留扫描
        return
    if not extra:
        return
    paths = {it["path"] for it in extra}
    state.items = [it for it in state.items if it["path"] not in paths] + extra
    state.items.sort(key=lambda x: -x["sizeBytes"])
    state.status = "扫描完成：发现 %d 项残留" % len(state.items)


def main():
    if len(sys.argv) < 2:
        print("usage: scan.py <state-file> [--mode orphan|junk|uninstall|usage|large]",
              file=sys.stderr)
        return 2

    state_path = sys.argv[1]
    mode = "orphan"
    quick = False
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
    elif mode == "large":
        state = large.LargeState()
        quick = ("--quick" in sys.argv) or os.environ.get("AGENTCLEAR_LARGE_QUICK") == "1"
        target = functools.partial(large.run_large_scan, quick=quick)
    else:
        state = core.ScanState()
        target = _run_orphan_full

    worker = threading.Thread(target=target, args=(state,), daemon=True)
    worker.start()

    flow = Flow()
    write_state(state_path, flow.decorate(state.snapshot(), state.items))
    while worker.is_alive():
        time.sleep(INTERVAL)
        try:
            flow.absorb(state.items)
            write_state(state_path, flow.decorate(state.snapshot(), state.items))
        except OSError:
            break

    state.running = False
    flow.absorb(state.items)
    snapshot = state.snapshot()
    # 完整扫描结束后写入空间历史，并给本轮条目打上「新增 / 较上次」标记。
    # 快速大文件扫描只覆盖常用目录，不参与历史对比，避免把范围差异误报成新增。
    if mode in spacehistory.MODES and not quick and not snapshot.get("error"):
        try:
            snapshot = spacehistory.record_snapshot(mode, snapshot)
        except Exception:  # noqa: BLE001  历史写入失败绝不能拖垮扫描结果
            pass
    write_state(state_path, flow.decorate(snapshot, state.items))
    return 0


if __name__ == "__main__":
    sys.exit(main())
