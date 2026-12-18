"""ClearGent 1.7：大文件模式复合目录拆分与备份证据核验的纯函数测试。"""

import hashlib
import json
import os
import tempfile
import time
import unittest

import backup
import large


def _sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


class TestSnapshotNames(unittest.TestCase):
    def test_restore_original_name(self):
        self.assertEqual(backup.snapshot_original_name("1720000000.d.abcdef.ClearGent-1.6.8.dmg"),
                         "ClearGent-1.6.8.dmg")
        self.assertEqual(backup.snapshot_original_name("1720000000.m.ABCDEF.UcGent_1.6.0.pkg"),
                         "UcGent_1.6.0.pkg")
        self.assertEqual(backup.snapshot_original_name("plain.apk"), "plain.apk")

    def test_package_snapshot_ext(self):
        self.assertTrue(backup.is_package_snapshot("a.dmg"))
        self.assertTrue(backup.is_package_snapshot("A.PKG"))
        self.assertTrue(backup.is_package_snapshot("x.apk"))
        self.assertFalse(backup.is_package_snapshot("x.zip"))

    def test_repo_from_url(self):
        self.assertEqual(backup._github_repo_from_url("git@github.com:baikaylyn/cleargent.git"),
                         "baikaylyn/cleargent")
        self.assertEqual(backup._github_repo_from_url("https://github.com/baikaylyn/NewGent.git"),
                         "baikaylyn/NewGent")
        self.assertIsNone(backup._github_repo_from_url("https://example.com/a/b"))


class TestVerifySnapshots(unittest.TestCase):
    def _cache(self, tmp, assets):
        now = time.time()
        path = os.path.join(tmp, "cache.json")
        with open(path, "w", encoding="utf-8") as fh:
            json.dump({"version": 1, "repos": {
                "baikaylyn/cleargent": {"fetchedAt": now, "assets": assets}
            }}, fh)
        return path, now

    def test_github_digest_match_and_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = os.path.join(tmp, "1720000000.d.abc.ClearGent-1.6.8.dmg")
            with open(pkg, "wb") as fh:
                fh.write(b"clear-gent-payload")
            digest = _sha(pkg)
            cache, now = self._cache(tmp, [
                {"repo": "baikaylyn/cleargent", "tag": "v1.6.8",
                 "name": "ClearGent-1.6.8.dmg", "size": os.path.getsize(pkg),
                 "digest": digest, "url": "https://github.com/example/releases/1"},
            ])
            cands = [{"path": pkg, "originalName": "ClearGent-1.6.8.dmg",
                      "size": os.path.getsize(pkg)}]
            res = backup.verify_snapshots(cands, allow_network=False,
                                          repos=["baikaylyn/cleargent"],
                                          cache_path=cache, now=now)
            self.assertIn(pkg, res)
            self.assertEqual(res[pkg]["primary"], "github")
            self.assertEqual(res[pkg]["sha256"], digest)

            # 同样的文件名/大小，但内容不同：不能算已验证
            with open(pkg, "wb") as fh:
                fh.write(b"tampered-payload-x")
            # 文件大小可能改变，先固定回原大小但内容不同
            with open(pkg, "wb") as fh:
                fh.write(b"clear-gent-payloaX")
            self.assertEqual(os.path.getsize(pkg), len(b"clear-gent-payload"))
            res2 = backup.verify_snapshots(cands, allow_network=False,
                                           repos=["baikaylyn/cleargent"],
                                           cache_path=cache, now=now,
                                           backup_roots=[])
            self.assertEqual(res2, {})

    def test_external_volume_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = os.path.join(tmp, "snap.dmg")
            with open(src, "wb") as fh:
                fh.write(b"external-backup-bytes")
            broot = os.path.join(tmp, "已发布归档")
            os.makedirs(broot)
            dst = os.path.join(broot, "ClearGent-1.6.8.dmg")
            with open(dst, "wb") as fh:
                fh.write(b"external-backup-bytes")
            cands = [{"path": src, "originalName": "ClearGent-1.6.8.dmg",
                      "size": os.path.getsize(src)}]
            res = backup.verify_snapshots(cands, allow_network=False,
                                          backup_roots=[broot], now=time.time())
            self.assertIn(src, res)
            self.assertEqual(res[src]["primary"], "ssd")
            self.assertEqual(res[src]["evidence"][0]["backupPath"], dst)

            # 外置卷同名同大小但内容不同：拒绝
            with open(dst, "wb") as fh:
                fh.write(b"external-backup-byteX")
            res2 = backup.verify_snapshots(cands, allow_network=False,
                                           backup_roots=[broot], now=time.time())
            self.assertEqual(res2, {})


class TestCompositeSplit(unittest.TestCase):
    def _make_workbuddy(self, tmp):
        root = os.path.join(tmp, ".workbuddy")
        sessions = os.path.join(root, "workspace", "sessions", "s1",
                                "modify_backup_v2", "commits", "c1", "snapshots")
        os.makedirs(sessions)
        pkg = os.path.join(sessions, "1720000000.d.abc.ClearGent-1.6.8.dmg")
        with open(pkg, "wb") as fh:
            fh.write(b"x" * 2048)
        other = os.path.join(sessions, "1720000001.d.def.Old-App-1.0.dmg")
        with open(other, "wb") as fh:
            fh.write(b"y" * 1024)
        # 旧版 modify_backup 布局的 Snapshot 也应收集
        legacy_dir = os.path.join(root, "workspace", "sessions", "s2", "modify_backup")
        os.makedirs(legacy_dir)
        legacy = os.path.join(legacy_dir, "8.m.46c995a7.NewGent-0.3.0.apk")
        with open(legacy, "wb") as fh:
            fh.write(b"z" * 512)
        # .modify_backup_meta 是元数据目录（即使名字像安装包也不应收集）
        meta_dir = os.path.join(root, "workspace", "sessions", "s1", ".modify_backup_meta")
        os.makedirs(meta_dir)
        with open(os.path.join(meta_dir, "371fddac.ClearGent-1.5.0.dmg"), "wb") as fh:
            fh.write(b"m")
        for d, size in (("logs", 90 * 1024 * 1024), ("binaries", 150 * 1024 * 1024),
                        ("projects", 180 * 1024 * 1024)):
            os.makedirs(os.path.join(root, d))
            with open(os.path.join(root, d, "blob.bin"), "wb") as fh:
                fh.truncate(size)
        return root, pkg, sessions

    def test_split_and_summary_when_unverified(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, pkg, sessions = self._make_workbuddy(tmp)
            st = large.LargeState()
            found = []
            large._add_composite_hidden(st, found, root, "WorkBuddy")
            old = os.environ.get("CLEARGENT_BACKUP_OFFLINE")
            os.environ["CLEARGENT_BACKUP_OFFLINE"] = "1"
            try:
                large._apply_backup_verification(st, found)   # 离线核验，保持未确认
            finally:
                if old is None: os.environ.pop("CLEARGENT_BACKUP_OFFLINE", None)
                else: os.environ["CLEARGENT_BACKUP_OFFLINE"] = old
            summary = [i for i in found if i.get("summaryOnly")]
            self.assertEqual(len(summary), 1)
            self.assertTrue(summary[0]["summaryOnly"])
            self.assertEqual(summary[0]["backupState"], "unverified")
            self.assertEqual(summary[0]["risk"], "caution")
            self.assertNotIn("memberPaths", summary[0])
            # 分类：logs 可再生（safe），binaries 运行必需（protected），projects 应用数据（protected）
            by_name = {os.path.basename(i["path"]): i for i in found if not i.get("summaryOnly")}
            self.assertEqual(by_name["logs"]["backupState"], "regenerable")
            self.assertEqual(by_name["logs"]["risk"], "safe")
            self.assertEqual(by_name["binaries"]["backupState"], "required")
            self.assertEqual(by_name["binaries"]["risk"], "protected")
            self.assertEqual(by_name["projects"]["backupState"], "appdata")
            self.assertEqual(by_name["projects"]["risk"], "protected")

    def test_collector_supports_legacy_layout_and_skips_meta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, pkg, sessions = self._make_workbuddy(tmp)
            sessions_root = os.path.join(root, "workspace", "sessions")
            got = large._collect_package_candidates(sessions_root)
            names = sorted(x["originalName"] for x in got)
            self.assertEqual(names, ["ClearGent-1.6.8.dmg", "NewGent-0.3.0.apk", "Old-App-1.0.dmg"])
            self.assertFalse(any(".modify_backup_meta" in x["path"] for x in got))

    def test_verified_virtual_item_has_member_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, pkg, sessions = self._make_workbuddy(tmp)
            st = large.LargeState()
            found = []
            large._add_composite_hidden(st, found, root, "WorkBuddy")
            pending = st._pending_sessions[0]
            verified = {pkg: {"primary": "github", "sha256": _sha(pkg),
                              "evidence": [{"kind": "github", "verified": True,
                                            "name": "ClearGent-1.6.8.dmg",
                                            "detail": "GitHub Release · baikaylyn/cleargent v1.6.8 · SHA-256 一致",
                                            "url": "https://example.com/rel"}]}}
            large._emit_sessions_items(st, found, pending, verified)
            virt = [i for i in found if i["path"].startswith("virtual://")]
            self.assertEqual(len(virt), 1)
            v = virt[0]
            self.assertEqual(v["backupState"], "verified")
            self.assertEqual(v["risk"], "safe")
            self.assertEqual(v["memberPaths"], [pkg])
            self.assertEqual(v["revealPath"], os.path.join(root, "workspace", "sessions"))
            self.assertTrue(v["backupSummary"])
            self.assertTrue(v["backupEvidence"])
            # 剩余回退快照是 summaryOnly，且大小扣掉了已验证部分
            summ = [i for i in found if i.get("summaryOnly")][0]
            self.assertEqual(summ["sizeBytes"], pending["total"] - os.path.getsize(pkg))


if __name__ == "__main__":
    unittest.main()
