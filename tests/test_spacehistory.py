"""ClearGent 空间历史：扫描快照记录、与上一次扫描对比、条目新增标记的纯函数测试。"""

import json
import os
import tempfile
import unittest

import spacehistory


def _item(path, size, name=None, **extra):
    row = {"path": path, "name": name or os.path.basename(path), "sizeBytes": size}
    row.update(extra)
    return row


def _snap(items):
    return {"mode": "large", "items": items, "count": len(items)}


class TestSpaceHistory(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.tmp.name, "space-history.json")

    def tearDown(self):
        self.tmp.cleanup()

    def test_first_scan_is_baseline_without_new_flags(self):
        items = [_item("/a", 100), _item("/b", 200)]
        snap = spacehistory.record_snapshot("large", _snap(items), now=1000, path=self.path)
        self.assertTrue(snap["spaceHistory"]["baseline"])
        self.assertEqual(snap["spaceHistory"]["totalBytes"], 300)
        self.assertNotIn("isNew", items[0])
        data = spacehistory._load(self.path)
        self.assertEqual(len(data["entries"]), 1)
        e = data["entries"][0]
        self.assertTrue(e["baseline"])
        self.assertEqual(e["newCount"], 0)
        self.assertEqual(e["deltaBytes"], 0)

    def test_second_scan_marks_new_grown_shrunk_and_removed(self):
        spacehistory.record_snapshot(
            "large", _snap([_item("/gone", 50), _item("/same", 100),
                            _item("/grow", 200), _item("/shrink", 300)]),
            now=1000, path=self.path)

        items = [
            _item("/same", 100),
            _item("/grow", 260),          # +60
            _item("/shrink", 240),        # -60
            _item("/fresh", 400),         # 新增
        ]
        snap = spacehistory.record_snapshot("large", _snap(items), now=2000, path=self.path)
        by_path = {it["path"]: it for it in items}
        self.assertTrue(by_path["/fresh"]["isNew"])
        self.assertEqual(by_path["/fresh"]["sizeDelta"], 400)
        self.assertFalse(by_path["/grow"]["isNew"])
        self.assertEqual(by_path["/grow"]["sizeDelta"], 60)
        self.assertEqual(by_path["/grow"]["prevSizeBytes"], 200)
        self.assertEqual(by_path["/shrink"]["sizeDelta"], -60)
        self.assertEqual(by_path["/same"]["sizeDelta"], 0)

        h = snap["spaceHistory"]
        self.assertFalse(h["baseline"])
        self.assertEqual(h["totalBytes"], 1000)
        self.assertEqual(h["deltaBytes"], 1000 - 650)
        self.assertEqual(h["newCount"], 1)
        self.assertEqual(h["newBytes"], 400)
        self.assertEqual(h["grownCount"], 1)
        self.assertEqual(h["grownBytes"], 60)
        self.assertEqual(h["removedCount"], 1)
        self.assertEqual(h["removedBytes"], 50)
        e = spacehistory._load(self.path)["entries"][0]
        self.assertEqual(e["mode"], "large")
        self.assertEqual(e["prevAt"], 1000)
        self.assertEqual(e["newItems"][0]["path"], "/fresh")
        self.assertEqual(e["grownItems"][0]["deltaBytes"], 60)
        self.assertEqual(e["shrunkItems"][0]["deltaBytes"], -60)
        self.assertEqual(e["removedItems"][0]["path"], "/gone")

    def test_third_scan_no_change(self):
        spacehistory.record_snapshot("junk", _snap([_item("/c", 10)]), now=1000, path=self.path)
        spacehistory.record_snapshot("junk", _snap([_item("/c", 10)]), now=2000, path=self.path)
        snap = spacehistory.record_snapshot("junk", _snap([_item("/c", 10)]), now=3000, path=self.path)
        self.assertEqual(snap["spaceHistory"]["deltaBytes"], 0)
        self.assertEqual(snap["items"][0]["sizeDelta"], 0)
        self.assertFalse(snap["items"][0]["isNew"])
        e = spacehistory._load(self.path)["entries"][0]
        self.assertEqual(e["newCount"], 0)
        self.assertEqual(e["grownCount"], 0)
        self.assertEqual(e["shrunkCount"], 0)
        self.assertEqual(e["removedCount"], 0)

    def test_empty_previous_scan_is_not_treated_as_baseline(self):
        spacehistory.record_snapshot("large", _snap([]), now=1000, path=self.path)
        items = [_item("/new", 88)]
        snap = spacehistory.record_snapshot("large", _snap(items), now=2000, path=self.path)
        self.assertFalse(snap["spaceHistory"]["baseline"])
        self.assertTrue(items[0]["isNew"])
        self.assertEqual(snap["spaceHistory"]["newCount"], 1)

    def test_display_path_is_preserved_in_history_items(self):
        spacehistory.record_snapshot("large", _snap([_item("/old", 10)]), now=1000, path=self.path)
        snap = _snap([_item("virtual://build-old/x", 50, name="旧构建包",
                            displayPath="/repo/build/old.dmg")])
        spacehistory.record_snapshot("large", snap, now=2000, path=self.path)
        row = spacehistory._load(self.path)["entries"][0]["newItems"][0]
        self.assertEqual(row["display"], "/repo/build/old.dmg")
        self.assertEqual(row["path"], "virtual://build-old/x")

    def test_many_new_items_are_truncated_but_counted(self):
        spacehistory.record_snapshot("large", _snap([]), now=1000, path=self.path)
        items = [_item("/f%03d" % i, i + 1) for i in range(90)]
        spacehistory.record_snapshot("large", _snap(items), now=2000, path=self.path)
        e = spacehistory._load(self.path)["entries"][0]
        self.assertEqual(e["newCount"], 90)
        self.assertEqual(len(e["newItems"]), spacehistory.MAX_ITEMS_PER_KIND)
        self.assertEqual(e["newItems"][0]["path"], "/f089")

    def test_modes_are_tracked_independently(self):
        spacehistory.record_snapshot("large", _snap([_item("/a", 100)]), now=1000, path=self.path)
        spacehistory.record_snapshot("junk", _snap([_item("/a", 100)]), now=1001, path=self.path)
        snap_junk = spacehistory.record_snapshot("junk", _snap([_item("/a", 100)]), now=1002, path=self.path)
        snap_large = spacehistory.record_snapshot(
            "large", _snap([_item("/a", 100), _item("/b", 5)]), now=1003, path=self.path)
        self.assertEqual(snap_junk["spaceHistory"]["baseline"], False)
        self.assertEqual(snap_junk["spaceHistory"]["newCount"], 0)
        self.assertEqual(snap_large["spaceHistory"]["newCount"], 1)
        entries = spacehistory._load(self.path)["entries"]
        self.assertEqual([e["mode"] for e in entries[:2]], ["large", "junk"])

    def test_seed_baseline_is_idempotent(self):
        self.assertTrue(spacehistory.seed_baseline("large", _snap([_item("/a", 10)]), at=10, path=self.path))
        self.assertFalse(spacehistory.seed_baseline("large", _snap([_item("/a", 99)]), at=20, path=self.path))
        data = spacehistory._load(self.path)
        self.assertEqual(len(data["entries"]), 1)
        self.assertEqual(data["snapshots"]["large"]["/a"]["sizeBytes"], 10)
        snap = spacehistory.record_snapshot("large", _snap([_item("/a", 20)]), now=30, path=self.path)
        self.assertEqual(snap["items"][0]["sizeDelta"], 10)

    def test_corrupt_history_recovers(self):
        with open(self.path, "w", encoding="utf-8") as fh:
            fh.write("{not json")
        snap = spacehistory.record_snapshot("large", _snap([_item("/a", 1)]), now=50, path=self.path)
        self.assertTrue(snap["spaceHistory"]["baseline"])
        data = spacehistory._load(self.path)
        self.assertEqual(len(data["entries"]), 1)

    def test_uninstall_uses_total_bytes_including_residuals(self):
        first = {"mode": "uninstall", "items": [
            {"path": "/Applications/A.app", "name": "A", "sizeBytes": 100, "totalBytes": 400},
        ]}
        spacehistory.record_snapshot("uninstall", first, now=1000, path=self.path)
        self.assertEqual(spacehistory._load(self.path)["entries"][0]["totalBytes"], 400)
        second = {"mode": "uninstall", "items": [
            {"path": "/Applications/A.app", "name": "A", "sizeBytes": 100, "totalBytes": 550},
        ]}
        snap = spacehistory.record_snapshot("uninstall", second, now=2000, path=self.path)
        self.assertEqual(snap["spaceHistory"]["deltaBytes"], 150)
        self.assertEqual(second["items"][0]["sizeDelta"], 150)

    def test_entries_are_capped(self):
        old_limit = spacehistory.MAX_ENTRIES
        spacehistory.MAX_ENTRIES = 3
        try:
            for i in range(5):
                spacehistory.record_snapshot("large", _snap([_item("/a", i)]), now=100 + i, path=self.path)
            data = spacehistory._load(self.path)
            self.assertEqual(len(data["entries"]), 3)
            self.assertEqual(data["entries"][0]["at"], 104)
        finally:
            spacehistory.MAX_ENTRIES = old_limit


if __name__ == "__main__":
    unittest.main()
