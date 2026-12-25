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


class TestSafeCleanRules(unittest.TestCase):
    """放心清理规则：只在有明确依据时标绿，并给出可读说明。"""

    def setUp(self):
        self._home = large.HOME
        self._apps = large.APPLICATIONS_DIR
        self._tmp = tempfile.TemporaryDirectory()
        large.HOME = self._tmp.name
        large.APPLICATIONS_DIR = os.path.join(self._tmp.name, "Applications")

    def tearDown(self):
        large.HOME = self._home
        large.APPLICATIONS_DIR = self._apps
        self._tmp.cleanup()

    def _mkdir(self, *parts):
        p = os.path.join(self._tmp.name, *parts)
        os.makedirs(p, exist_ok=True)
        return p

    def _sparse(self, path, size):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as fh:
            fh.truncate(size)

    def _app(self, name, version):
        app = self._mkdir("Applications", name + ".app", "Contents")
        with open(os.path.join(app, "Info.plist"), "wb") as fh:
            import plistlib
            plistlib.dump({"CFBundleShortVersionString": version}, fh)
        return os.path.dirname(app)

    def _item(self, path, size, risk="caution", state="unverified"):
        return large._custom_item(path, path, size, time.time(), "测试", risk, state,
                                  "", "Downloads", "说明", "原因")

    def test_installed_dmg_marks_trusted(self):
        self._app("Claude", "19.5")
        dmg = os.path.join(self._mkdir("Downloads"), "Claude.dmg")
        self._sparse(dmg, 300 * 1024 * 1024)
        items = [self._item(dmg, 300 * 1024 * 1024)]
        large._apply_installed_dmg_rule(items)
        it = items[0]
        self.assertEqual(it["risk"], "safe")
        self.assertEqual(it["backupState"], "trusted")
        self.assertIn("19.5", it["whatItIs"])
        self.assertIn("已安装", it["backupSummary"])
        self.assertTrue(it["backupEvidence"])

    def test_doubao_update_cache_marks_trusted(self):
        self._app("DoubaoWork", "2.42.9")
        upd = self._mkdir("Library", "Application Support", "DoubaoWork", "update")
        staged = os.path.join(upd, "DoubaoWork.app")
        self._sparse(staged, 10)
        items = [self._item(staged, 10)]
        large._apply_doubao_update_rule(items)
        self.assertEqual(items[0]["backupState"], "trusted")
        self.assertIn("2.42.9", items[0]["backupSummary"])
        self.assertEqual(items[0]["kind"], "豆包更新缓存")

    def test_sandbox_trash_rewrites_root_to_trash(self):
        root = self._mkdir(".doubaowork")
        trash = self._mkdir(".doubaowork", "sandbox_trash")
        with open(os.path.join(trash, "old.bin"), "wb") as fh:
            fh.write(b"x" * 100)
        item = self._item(root, 100)
        items = [item]
        large._apply_sandbox_trash_rule(items)
        self.assertEqual(item["path"], trash)
        self.assertEqual(item["name"], os.path.join(".doubaowork", "sandbox_trash"))
        self.assertEqual(item["risk"], "safe")
        self.assertEqual(item["backupState"], "trusted")
        self.assertIn("沙盒", item["backupSummary"])

    def test_build_dir_splits_old_dmgs_and_keeps_latest(self):
        build = self._mkdir("开发台", "DeepCleanGent", "build")
        names = ["DeepCleanGent-0.9.0.dmg", "DeepCleanGent-0.10.0.dmg", "DeepCleanGent-0.11.0.dmg"]
        for n in names:
            with open(os.path.join(build, n), "wb") as fh:
                fh.write(b"d" * 10)
        items = [self._item(build, 30)]
        large._expand_build_dmg_dir(items)
        self.assertEqual(len(items), 1)
        v = items[0]
        self.assertTrue(v["path"].startswith("virtual://large/build-old/"))
        self.assertEqual(v["risk"], "safe")
        self.assertEqual(v["backupState"], "trusted")
        self.assertEqual(v["revealPath"], build)
        self.assertTrue(v["displayPath"].startswith(build))
        self.assertEqual(sorted(os.path.basename(p) for p in v["memberPaths"]),
                         ["DeepCleanGent-0.10.0.dmg", "DeepCleanGent-0.9.0.dmg"])
        # 最新版本 0.11.0 不在删除成员里
        self.assertNotIn(os.path.join(build, "DeepCleanGent-0.11.0.dmg"), v["memberPaths"])
        self.assertIn("0.11.0", v["backupSummary"])

    def test_duplicate_zip_marks_backup_copy_only(self):
        orig = os.path.join(self._mkdir("data"), "my_dataset.zip")
        bak = os.path.join(self._mkdir("data", "_backup_reorg"), "my_dataset.zip")
        for p in (orig, bak):
            with open(p, "wb") as fh:
                fh.write(b"same-zip-content")
        size = large.MIN_SIZE
        a = self._item(orig, size)
        b = self._item(bak, size)
        items = [a, b]
        large._apply_duplicate_file_rule(items)
        self.assertEqual(a["backupState"], "unverified")
        self.assertEqual(b["backupState"], "trusted")
        self.assertIn("SHA-256", b["backupSummary"])
        self.assertIn(orig, b["whatItIs"])

    def test_agenttake_archives_trusted_extracted_dirs_not(self):
        tc = self._mkdir(".local", "share", "agenttake-toolchain")
        for name in ("cmdline-tools.zip", "gradle.zip", "jdk17.tar.gz"):
            self._sparse(os.path.join(tc, name), 110 * 1024 * 1024)
        self._mkdir(".local", "share", "agenttake-toolchain", "sdk", "cmdline-tools", "latest", "bin")
        open(os.path.join(tc, "sdk", "cmdline-tools", "latest", "bin", "sdkmanager"), "w").close()
        os.makedirs(os.path.join(tc, "gradle-8.7", "bin"))
        open(os.path.join(tc, "gradle-8.7", "bin", "gradle"), "w").close()
        os.makedirs(os.path.join(tc, "jdk-17.0.21+9", "Contents", "Home", "bin"))
        open(os.path.join(tc, "jdk-17.0.21+9", "Contents", "Home", "bin", "java"), "w").close()
        self._sparse(os.path.join(tc, "sdk", "android.jar"), 110 * 1024 * 1024)
        self._sparse(os.path.join(self._mkdir(".local", "lib"), "lib.bin"), 210 * 1024 * 1024)
        local = os.path.join(self._tmp.name, ".local")
        items = [self._item(local, 600 * 1024 * 1024)]
        large._expand_agenttake_local(items)
        self.assertFalse(any(i["path"] == local for i in items))
        by_name = {os.path.basename(i["path"]): i for i in items}
        for z in ("cmdline-tools.zip", "gradle.zip", "jdk17.tar.gz"):
            self.assertEqual(by_name[z]["backupState"], "trusted")
            self.assertEqual(by_name[z]["risk"], "safe")
        self.assertEqual(by_name["sdk"]["risk"], "caution")
        self.assertEqual(by_name["sdk"]["backupState"], "unverified")
        self.assertIn("lib", by_name)


if __name__ == "__main__":
    unittest.main()
