"""空间历史：每次完整扫描后记录总占用，并算出相对上一次扫描的变化。

数据结构（~/Library/Application Support/ClearGent/space-history.json）：
{
  "version": 1,
  "updatedAt": 1700000000,
  "entries": [            # 最新在前，最多保留 MAX_ENTRIES 条
    {
      "at": 1700000000, "mode": "large", "baseline": false,
      "totalBytes": 123, "count": 4, "prevAt": 1699990000,
      "deltaBytes": 100, "deltaCount": 1,
      "newCount": 1, "newBytes": 100, "grownCount": 0, "grownBytes": 0,
      "shrunkCount": 0, "shrunkBytes": 0, "removedCount": 0, "removedBytes": 0,
      "newItems": [...], "grownItems": [...], "shrunkItems": [...], "removedItems": [...]
    }
  ],
  "snapshots": { "large": { "<path>": {"name": "...", "sizeBytes": 123} }, ... },
  "latest": { "large": {"totalBytes": 123, "count": 4, "at": 1700000000} }
}

扫描结束后由 scan.py 调用 record_snapshot()：既写历史文件，也给本轮条目标上
isNew / sizeDelta / prevSizeBytes，前端据此渲染「本次新增」「较上次 +X」徽标。
"""

from __future__ import annotations

import json
import os
import time

HOME = os.path.expanduser("~")
HISTORY_PATH = os.path.join(
    HOME, "Library", "Application Support", "ClearGent", "space-history.json"
)

# usage 是浏览器使用记录，不代表磁盘空间占用，不纳入空间历史。
MODES = ("large", "junk", "orphan", "uninstall")
MAX_ENTRIES = 240
MAX_ITEMS_PER_KIND = 80


def _item_size(it, mode):
    """卸载页展示的是「应用 + 关联残留」的 totalBytes，历史也按同一口径算。"""
    if mode == "uninstall" and it.get("totalBytes") is not None:
        return int(it.get("totalBytes") or 0)
    return int(it.get("sizeBytes") or 0)


def _snapshot_items(items, mode):
    """把本轮条目压成 {path: {name, display, sizeBytes}}，只保留路径与体积。"""
    out = {}
    for it in items or []:
        if not isinstance(it, dict):
            continue
        path = it.get("path")
        if not isinstance(path, str) or not path:
            continue
        size = _item_size(it, mode)
        row = out.get(path)
        if row is None or size > row["sizeBytes"]:
            out[path] = {
                "name": it.get("name") or path,
                "display": it.get("displayPath") or path,
                "sizeBytes": size,
            }
    return out


def _load(path=None):
    path = path or HISTORY_PATH
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        data = {}
    if not isinstance(data, dict):
        data = {}
    if not isinstance(data.get("entries"), list):
        data["entries"] = []
    if not isinstance(data.get("snapshots"), dict):
        data["snapshots"] = {}
    if not isinstance(data.get("latest"), dict):
        data["latest"] = {}
    data["version"] = 1
    return data


def _save(data, path=None):
    path = path or HISTORY_PATH
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False)
    os.replace(tmp, path)


def _total(snapshot):
    return sum(int(row.get("sizeBytes") or 0) for row in snapshot.values())


def _brief(path, row):
    return {
        "path": path,
        "name": row.get("name") or path,
        "display": row.get("display") or path,
        "sizeBytes": int(row.get("sizeBytes") or 0),
    }


def _changed(path, cur, prev, delta):
    row = cur or prev
    return {
        "path": path,
        "name": row.get("name") or path,
        "display": row.get("display") or path,
        "sizeBytes": int(row.get("sizeBytes") or 0),
        "deltaBytes": int(delta),
        "prevSizeBytes": int(prev["sizeBytes"]) if prev else 0,
    }


def _trim(rows, key):
    rows.sort(key=key, reverse=True)
    return rows[:MAX_ITEMS_PER_KIND]


def _diff(prev, cur):
    new_rows, grown_rows, shrunk_rows, removed_rows = [], [], [], []
    for path, row in cur.items():
        old = prev.get(path)
        if old is None:
            new_rows.append(_brief(path, row))
            continue
        delta = row["sizeBytes"] - int(old.get("sizeBytes") or 0)
        if delta > 0:
            grown_rows.append(_changed(path, row, old, delta))
        elif delta < 0:
            shrunk_rows.append(_changed(path, row, old, delta))
    for path, old in prev.items():
        if path not in cur:
            removed_rows.append(_brief(path, old))

    new_rows = _trim(new_rows, lambda r: r["sizeBytes"])
    grown_rows = _trim(grown_rows, lambda r: r["deltaBytes"])
    shrunk_rows = _trim(shrunk_rows, lambda r: -r["deltaBytes"])
    removed_rows = _trim(removed_rows, lambda r: r["sizeBytes"])
    return new_rows, grown_rows, shrunk_rows, removed_rows


def record_snapshot(mode, snapshot, now=None, path=None):
    """记录一次完整扫描，给本轮条目打上对比标记，返回更新后的 snapshot。

    snapshot 是 scan.py 里 state.snapshot() 的结果；会原地修改 items，
    并写入 snapshot["spaceHistory"] 供前端读取“较上次”摘要。
    """
    now = int(now if now is not None else time.time())
    items = snapshot.get("items") if isinstance(snapshot, dict) else None
    if not isinstance(items, list):
        items = []
        snapshot["items"] = items

    data = _load(path)
    prev = data["snapshots"].get(mode)
    prev_at = None
    prev_total = None
    has_prev = isinstance(prev, dict)
    if has_prev:
        prev_at = data["latest"].get(mode, {}).get("at")
        prev_total = _total(prev)
    else:
        prev = None

    cur = _snapshot_items(items, mode)
    total = _total(cur)
    count = len(cur)

    entry = {
        "at": now,
        "mode": mode,
        "baseline": prev is None,
        "totalBytes": total,
        "count": count,
        "prevAt": prev_at,
        "deltaBytes": 0 if prev is None else total - prev_total,
        "deltaCount": 0 if prev is None else count - len(prev),
        "newCount": 0, "newBytes": 0,
        "grownCount": 0, "grownBytes": 0,
        "shrunkCount": 0, "shrunkBytes": 0,
        "removedCount": 0, "removedBytes": 0,
        "newItems": [], "grownItems": [], "shrunkItems": [], "removedItems": [],
    }

    if prev is not None:
        new_rows, grown_rows, shrunk_rows, removed_rows = _diff(prev, cur)
        # 统计基于完整差异（截断只影响展示的明细列表）
        all_new = [p for p in cur if p not in prev]
        all_grown = []
        all_shrunk = []
        for p, row in cur.items():
            old = prev.get(p)
            if old is None:
                continue
            delta = row["sizeBytes"] - int(old.get("sizeBytes") or 0)
            if delta > 0:
                all_grown.append((p, delta))
            elif delta < 0:
                all_shrunk.append((p, delta))
        all_removed = [p for p in prev if p not in cur]

        entry["newCount"] = len(all_new)
        entry["newBytes"] = sum(cur[p]["sizeBytes"] for p in all_new)
        entry["grownCount"] = len(all_grown)
        entry["grownBytes"] = sum(d for _, d in all_grown)
        entry["shrunkCount"] = len(all_shrunk)
        entry["shrunkBytes"] = sum(-d for _, d in all_shrunk)
        entry["removedCount"] = len(all_removed)
        entry["removedBytes"] = sum(int(prev[p].get("sizeBytes") or 0) for p in all_removed)
        entry["newItems"] = new_rows
        entry["grownItems"] = grown_rows
        entry["shrunkItems"] = shrunk_rows
        entry["removedItems"] = removed_rows

        # 标记本轮条目，前端据此显示「本次新增 / 较上次 +X」
        for it in items:
            if not isinstance(it, dict):
                continue
            p = it.get("path")
            if not isinstance(p, str) or not p:
                continue
            old = prev.get(p)
            size = _item_size(it, mode)
            if old is None:
                it["isNew"] = True
                it["sizeDelta"] = size
            else:
                old_size = int(old.get("sizeBytes") or 0)
                it["isNew"] = False
                it["prevSizeBytes"] = old_size
                it["sizeDelta"] = size - old_size

        snapshot["spaceHistory"] = {
            "mode": mode,
            "at": now,
            "prevAt": prev_at,
            "baseline": False,
            "totalBytes": total,
            "count": count,
            "deltaBytes": entry["deltaBytes"],
            "newCount": entry["newCount"],
            "newBytes": entry["newBytes"],
            "grownCount": entry["grownCount"],
            "grownBytes": entry["grownBytes"],
            "removedCount": entry["removedCount"],
            "removedBytes": entry["removedBytes"],
        }
    else:
        for it in items:
            if isinstance(it, dict):
                it.pop("isNew", None)
                it.pop("sizeDelta", None)
                it.pop("prevSizeBytes", None)
        snapshot["spaceHistory"] = {
            "mode": mode,
            "at": now,
            "prevAt": None,
            "baseline": True,
            "totalBytes": total,
            "count": count,
            "deltaBytes": 0,
            "newCount": 0,
            "newBytes": 0,
            "grownCount": 0,
            "grownBytes": 0,
            "removedCount": 0,
            "removedBytes": 0,
        }

    data["entries"].insert(0, entry)
    data["entries"] = data["entries"][:MAX_ENTRIES]
    data["snapshots"][mode] = cur
    data["latest"][mode] = {"totalBytes": total, "count": count, "at": now}
    data["updatedAt"] = now
    _save(data, path)
    return snapshot


def seed_baseline(mode, snapshot, at=None, path=None):
    """仅初始化快照/基线条目（不标记 items），用于升级时以现有缓存为基线。"""
    data = _load(path)
    if isinstance(data["snapshots"].get(mode), dict):
        return False
    cur = _snapshot_items(snapshot.get("items") if isinstance(snapshot, dict) else [], mode)
    now = int(at if at is not None else time.time())
    total = _total(cur)
    entry = {
        "at": now, "mode": mode, "baseline": True,
        "totalBytes": total, "count": len(cur), "prevAt": None,
        "deltaBytes": 0, "deltaCount": 0,
        "newCount": 0, "newBytes": 0,
        "grownCount": 0, "grownBytes": 0,
        "shrunkCount": 0, "shrunkBytes": 0,
        "removedCount": 0, "removedBytes": 0,
        "newItems": [], "grownItems": [], "shrunkItems": [], "removedItems": [],
    }
    data["entries"].append(entry)
    data["entries"].sort(key=lambda e: e.get("at") or 0, reverse=True)
    data["entries"] = data["entries"][:MAX_ENTRIES]
    data["snapshots"][mode] = cur
    data["latest"][mode] = {"totalBytes": total, "count": len(cur), "at": now}
    data["updatedAt"] = max(int(data.get("updatedAt") or 0), now)
    _save(data, path)
    return True