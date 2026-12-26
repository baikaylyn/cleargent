"""
ClearGent 纯函数回归测试（期 0 安全网）。

只测不读磁盘、不删文件、不启 App 的函数，目的是在拆 src/main.m 之前
把「词元拆分 / 容器前缀 / 系统组件判定 / 体积格式 / 白名单匹配」钉死。

运行：./verify.sh   （或 PYTHONPATH=app python3 -m unittest discover -s tests）
"""

import errno
import os
import tempfile
import time
import unittest
from unittest import mock

import core
import junk
import usage


class TestSplitTokens(unittest.TestCase):
    def test_tokens_are_lowercase_and_shorter_filtered(self):
        tokens = core._split_tokens("com.example.NoteApp")
        self.assertIsInstance(tokens, set)
        for t in tokens:
            self.assertEqual(t, t.lower())
            self.assertGreaterEqual(len(t), 4)

    def test_keeps_meaningful_parts(self):
        tokens = core._split_tokens("com.example.NoteApp")
        self.assertIn("example", tokens)
        self.assertNotIn("com", tokens)

    def test_camel_case_is_split(self):
        tokens = core._split_tokens("NoteApp")
        self.assertIn("note", tokens)
        self.assertNotIn("app", tokens)  # 3 字母被过滤

    def test_separators(self):
        self.assertEqual(core._split_tokens(""), set())
        tokens = core._split_tokens("alpha_beta-gamma.delta")
        self.assertTrue({"alpha", "beta", "gamma", "delta"} <= tokens)


class TestContainerPrefix(unittest.TestCase):
    def test_group_prefix_stripped(self):
        self.assertEqual(core._strip_container_prefix("group.com.example.app"),
                         "com.example.app")

    def test_team_id_prefix_stripped(self):
        self.assertEqual(core._strip_container_prefix("ABCDEF1234.com.example.app"),
                         "com.example.app")

    def test_plain_identifier_untouched(self):
        self.assertEqual(core._strip_container_prefix("com.example.app"),
                         "com.example.app")

    def test_short_team_prefix_kept(self):
        # 前缀不是 10 位大写字母数字，就不该被剥掉
        self.assertEqual(core._strip_container_prefix("ABC.com.example"),
                         "ABC.com.example")


class TestIsSystem(unittest.TestCase):
    def test_apple_prefixed_is_system(self):
        self.assertTrue(core._is_system("com.apple.Safari"))
        self.assertTrue(core._is_system("group.com.apple.something"))

    def test_own_app_data_is_system(self):
        self.assertTrue(core._is_system("cleargent.cache"))
        self.assertTrue(core._is_system("summaryguard"))

    def test_third_party_is_not_system(self):
        self.assertFalse(core._is_system("com.tencent.xinWeChat"))
        self.assertFalse(core._is_system("com.example.NoteApp"))


class TestHumanSize(unittest.TestCase):
    def test_units(self):
        for mod in (junk, usage):
            self.assertEqual(mod._human(0), "0 B")
            self.assertEqual(mod._human(1023), "1023 B")
            self.assertEqual(mod._human(1024), "1.0 KB")
            self.assertEqual(mod._human(1536), "1.5 KB")
            self.assertEqual(mod._human(1048576), "1.0 MB")
            self.assertEqual(mod._human(1099511627776), "1.0 TB")


class TestWhitelist(unittest.TestCase):
    entries = ["/Users/x/Library/Caches/foo", "/Users/x/Library/Caches/bar/"]

    def test_exact_match(self):
        self.assertTrue(junk._whitelisted("/Users/x/Library/Caches/foo", self.entries))

    def test_trailing_slash_entry_normalised(self):
        self.assertTrue(junk._whitelisted("/Users/x/Library/Caches/bar", self.entries))

    def test_child_path_matches(self):
        self.assertTrue(junk._whitelisted("/Users/x/Library/Caches/foo/sub/dir", self.entries))

    def test_sibling_with_common_prefix_not_matched(self):
        self.assertFalse(junk._whitelisted("/Users/x/Library/Caches/foobar", self.entries))

    def test_parent_not_matched(self):
        self.assertFalse(junk._whitelisted("/Users/x/Library/Caches", self.entries))

    def test_empty_whitelist(self):
        self.assertFalse(junk._whitelisted("/Users/x/Library/Caches/foo", []))


class _StubInstalled:
    """_known_bundle_dir 只用到 bundle_ids 与 display_for。"""

    def __init__(self, bundle_ids, names=None):
        self.bundle_ids = set(b.lower() for b in bundle_ids)
        self._names = names or {}

    def display_for(self, candidate):
        return self._names.get(candidate.lower())

    def is_installed(self, candidate):
        return False


class TestKnownBundleDir(unittest.TestCase):
    def test_bundle_id_exact(self):
        inst = _StubInstalled(["com.work.pc.doubao"])
        self.assertTrue(junk._known_bundle_dir("com.work.pc.doubao", inst))

    def test_bundle_id_prefix(self):
        inst = _StubInstalled(["com.work.pc.doubao"])
        self.assertTrue(junk._known_bundle_dir("com.work.pc.doubao.helper", inst))

    def test_product_dir_name_matches_display_name(self):
        # 目录名是产品名 DoubaoWork，bundle id 是 com.work.pc.doubao —— 之前会漏
        inst = _StubInstalled(["com.work.pc.doubao"], {"doubaowork": "DoubaoWork"})
        self.assertTrue(junk._known_bundle_dir("DoubaoWork", inst))

    def test_unknown_dir_still_rejected(self):
        inst = _StubInstalled(["com.work.pc.doubao"], {"doubaowork": "DoubaoWork"})
        self.assertFalse(junk._known_bundle_dir("SomeOtherThing", inst))


class TestShaderCacheSplit(unittest.TestCase):
    def test_splits_real_shader_cache_from_save_dir(self):
        import tempfile, os
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "GAME")
            os.makedirs(os.path.join(root, "profile", "save"))
            cache = os.path.join(root, "ShaderCache")
            os.makedirs(cache)
            with open(os.path.join(cache, "blob.bin"), "wb") as fh:
                fh.write(b"x" * 1024)
            parent = {"path": root, "relatedApp": None}
            loc = core.LOCATION_MAP["appSupport"]
            items = core.shader_cache_items(parent, root, loc)
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["kind"], "游戏着色器缓存")
            self.assertEqual(items[0]["risk"], "caution")
            self.assertEqual(items[0]["sizeBytes"], 1024)
            self.assertEqual(items[0]["parent"], root)

    def test_symlinked_cache_is_reported_as_link_not_followed_delete(self):
        import tempfile, os
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "GAME")
            target = os.path.join(tmp, "external_cache")
            os.makedirs(root)
            os.makedirs(target)
            with open(os.path.join(target, "shader.bin"), "wb") as fh:
                fh.write(b"y" * 2048)
            os.symlink(target, os.path.join(root, "ShaderCache"))
            parent = {"path": root, "relatedApp": None}
            loc = core.LOCATION_MAP["appSupport"]
            items = core.shader_cache_items(parent, root, loc)
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["kind"], "游戏着色器缓存（外链）")
            self.assertEqual(items[0]["sizeBytes"], 2048)
            self.assertIn(target, items[0]["whatItIs"])

    def test_dangling_symlink_is_flagged(self):
        import tempfile, os
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "GAME")
            os.makedirs(root)
            os.symlink(os.path.join(tmp, "not_mounted"), os.path.join(root, "ShaderCache"))
            parent = {"path": root, "relatedApp": None}
            loc = core.LOCATION_MAP["appSupport"]
            items = core.shader_cache_items(parent, root, loc)
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["kind"], "着色器缓存链接（已断开）")
            self.assertEqual(items[0]["sizeBytes"], 0)


class TestCookiesLocation(unittest.TestCase):
    def test_binarycookies_file_is_accepted(self):
        import tempfile, os
        from unittest import mock
        with tempfile.TemporaryDirectory() as tmp:
            cdir = os.path.join(tmp, "Library", "Cookies")
            os.makedirs(cdir)
            open(os.path.join(cdir, "com.example.app.binarycookies"), "w").close()
            open(os.path.join(cdir, "notes.txt"), "w").close()
            loc = core.LOCATION_MAP["cookies"]
            with mock.patch.object(core, "HOME", tmp):
                got = core.candidates(loc, _StubInstalled([]))
            idents = [g[0] for g in got]
            self.assertEqual(idents, ["com.example.app"])


class TestTmpIntermediateRules(unittest.TestCase):
    """临时目录视频/图片生成中间产物识别规则（app/junk.py）。"""

    def test_project_attribution(self):
        self.assertEqual(junk._tmp_project("mg-tour-frames"), "MonitorGent")
        self.assertEqual(junk._tmp_project("mgd-frames"), "MonitorGent")
        self.assertEqual(junk._tmp_project("cg-update-v2-build"), "ClearGent")
        self.assertEqual(junk._tmp_project("exg-promo-frames"), "ExamGent")
        self.assertEqual(junk._tmp_project("fg-frames"), "FileGent")
        self.assertEqual(junk._tmp_project("hg-promo-frames"), "HolderGent")
        self.assertEqual(junk._tmp_project("ucg-promo-frames"), "UcGent")
        self.assertEqual(junk._tmp_project("probe2-profile-9421"), "")

    def test_skip_names(self):
        for bad in (".wine-501", "aha_sbox_ipc_160a6_x", "workbuddy-sandbox-x.lock",
                    "WorkBuddy_abc.sock", "com.apple.launchd.abc", "tmp-mount-x",
                    ".sboxlib_deadbeef", "EditorSdk_abc.sock"):
            self.assertTrue(junk._tmp_skip(bad), bad)
        for ok in ("mg-tour-frames", "mg-promo-profile-9333",
                   "mg-light-720-silent.mp4", "mg-update-build"):
            self.assertFalse(junk._tmp_skip(ok), ok)

    def test_name_hints(self):
        self.assertEqual(junk._tmp_name_hint("cg-frames"), "frames")
        self.assertEqual(junk._tmp_name_hint("mg-frames720"), "frames")
        self.assertEqual(junk._tmp_name_hint("cg-720"), "frames")
        self.assertEqual(junk._tmp_name_hint("mg-promo-profile-9333"), "profile")
        self.assertEqual(junk._tmp_name_hint("mg-promo-profile"), "profile")
        self.assertEqual(junk._tmp_name_hint("mg-light-720-silent.mp4"), "silent")
        self.assertEqual(junk._tmp_name_hint("mg-update-build"), "build")
        self.assertEqual(junk._tmp_name_hint("mg-regression-test2"), "build")
        self.assertIsNone(junk._tmp_name_hint("random-other.txt"))

    def test_looks_like_frames(self):
        names = ["f%05d.jpg" % i for i in range(30)]
        self.assertEqual(junk._looks_like_frames(names), 30)
        mixed = names + ["notes.txt"] * 5 + ["config.json"] * 5
        self.assertEqual(junk._looks_like_frames(mixed), 30)  # 30/40 = 75% 图片
        self.assertEqual(junk._looks_like_frames(["a.jpg", "b.txt"]), 0)

    def test_strict_frames(self):
        names = ["s%05d.jpg" % i for i in range(300)]
        self.assertEqual(junk._looks_like_strict_frames(names), 300)
        self.assertEqual(junk._looks_like_strict_frames(names[:299]), 0)
        self.assertEqual(junk._looks_like_strict_frames(
            ["s%05d.jpg" % i for i in range(280)] + ["x.txt"] * 40), 0)

    def test_chromium_profile_markers(self):
        self.assertTrue(junk._looks_like_chromium_profile(
            ["Default", "component_crx_cache", "ChromeFeatureState"]))
        self.assertTrue(junk._looks_like_chromium_profile(["Default", "Local State"]))
        self.assertFalse(junk._looks_like_chromium_profile(["Default", "notes.txt"]))
        self.assertFalse(junk._looks_like_chromium_profile([]))

    def test_path_in_use(self):
        self.assertTrue(junk._path_in_use("/private/tmp/a", None))
        self.assertTrue(junk._path_in_use(
            "/private/tmp/a", ["/private/tmp/a/Default/Cookies"]))
        self.assertTrue(junk._path_in_use("/private/tmp/a", ["/private/tmp/a"]))
        self.assertFalse(junk._path_in_use(
            "/private/tmp/a", ["/private/tmp/ab/Default/Cookies"]))

    def test_whitelist_accepts_tmp_alias(self):
        self.assertTrue(junk._whitelisted(
            "/private/tmp/cleargent-qa-profile-1",
            ["/tmp/cleargent-qa-profile-1"]))
        self.assertTrue(junk._whitelisted(
            "/tmp/cleargent-qa-profile-1/Default",
            ["/private/tmp/cleargent-qa-profile-1"]))
        self.assertFalse(junk._whitelisted(
            "/private/tmp/cleargent-qa-profile-2",
            ["/tmp/cleargent-qa-profile-1"]))


class TestContainerCacheScan(unittest.TestCase):
    """~/Library/Containers 沙盒容器缓存扫描（app/junk.py _scan_containers）。"""

    def _make_cache(self, home, bid, size=4096, leaf="profiles/multitab_abc/data.bin"):
        path = os.path.join(home, "Library", "Containers", bid,
                            "Data", "Library", "Caches", leaf)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as fh:
            fh.write(b"x" * size)
        return os.path.join(home, "Library", "Containers", bid,
                            "Data", "Library", "Caches")

    def _scan(self, home, installed, bids=(), names=()):
        state = junk.JunkState()
        found = []
        with mock.patch.object(junk, "HOME", home), \
             mock.patch.object(junk, "MIN_LIST_CACHE", 1), \
             mock.patch.object(junk, "MIN_CACHE_BYTES", 1):
            junk._scan_containers(state, installed, set(bids), set(names),
                                  [], found)
        return found

    def test_wechat_container_cache_found(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = self._make_cache(tmp, "com.tencent.xinWeChat")
            inst = _StubInstalled(["com.tencent.xinWeChat"],
                                  {"com.tencent.xinwechat": "微信"})
            found = self._scan(tmp, inst)
            self.assertEqual(len(found), 1)
            it = found[0]
            self.assertEqual(it["path"], cache)
            self.assertEqual(it["name"], "微信 · 容器缓存")
            self.assertEqual(it["appName"], "微信")
            self.assertEqual(it["location"], "junkContainers")
            self.assertEqual(it["locationShort"], "容器缓存")
            self.assertEqual(it["sizeBytes"], 4096)
            self.assertEqual(it["risk"], "safe")
            self.assertTrue(it["defaultSelect"])
            # 一眼看懂「是什么、从哪来」：说明里要带来源路径和聊天记录不进清理范围的提示
            self.assertIn("沙盒容器缓存", it["whatItIs"])
            self.assertIn("~/Library/Containers/com.tencent.xinWeChat/Data/Library/Caches",
                          it["whatItIs"])
            self.assertIn("xwechat_files", it["whatItIs"])
            self.assertIn("聊天记录", it["whyLeft"])

    def test_known_app_notes_dingtalk_and_qq(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "5ZSL2CJU2T.com.dingtalk.mac")
            self._make_cache(tmp, "com.tencent.qq")
            inst = _StubInstalled(["5ZSL2CJU2T.com.dingtalk.mac", "com.tencent.qq"])
            found = self._scan(tmp, inst)
            names = sorted(it["name"] for it in found)
            self.assertEqual(names, ["QQ · 容器缓存", "钉钉 · 容器缓存"])
            by_path = {it["path"].split("/Containers/")[1].split("/")[0]: it for it in found}
            ding = by_path["5ZSL2CJU2T.com.dingtalk.mac"]
            self.assertIn("钉钉", ding["whatItIs"])
            self.assertIn("WebKit", ding["whatItIs"])
            self.assertIn("Application Support", ding["whatItIs"])
            qq = by_path["com.tencent.qq"]
            self.assertIn("QQ", qq["whatItIs"])

    def test_generic_container_annotation(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "com.example.chat")
            inst = _StubInstalled(["com.example.chat"],
                                  {"com.example.chat": "示例聊天"})
            found = self._scan(tmp, inst)
            self.assertEqual(len(found), 1)
            it = found[0]
            self.assertEqual(it["name"], "示例聊天 · 容器缓存")
            self.assertIn("沙盒容器缓存", it["whatItIs"])
            self.assertIn("~/Library/Containers/com.example.chat/Data/Library/Caches",
                          it["whatItIs"])
            self.assertNotIn("xwechat_files", it["whatItIs"])

    def test_slow_container_skipped_instead_of_hanging(self):
        # 个别容器目录会卡在 open() 上：超时要跳过这一项，而不是让整轮扫描挂死
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "com.tencent.xinWeChat")
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            with mock.patch.object(junk, "_fda_blocked",
                                   side_effect=lambda p: time.sleep(1) or False), \
                 mock.patch.object(junk, "CONTAINER_READ_TIMEOUT", 0.05):
                t0 = time.time()
                found = self._scan(tmp, inst)
                elapsed = time.time() - t0
            self.assertEqual(found, [])
            self.assertLess(elapsed, 0.6)

    def test_run_with_timeout_returns_value_and_error(self):
        ok, value = junk._run_with_timeout(lambda: 41 + 1, 1.0)
        self.assertTrue(ok)
        self.assertEqual(value, 42)
        with self.assertRaises(ValueError):
            junk._run_with_timeout(lambda: (_ for _ in ()).throw(ValueError("boom")), 1.0)

    def test_documents_and_app_support_never_scanned(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "com.tencent.xinWeChat", size=100)
            base = os.path.join(tmp, "Library", "Containers",
                                "com.tencent.xinWeChat", "Data")
            for rel in (("Documents", "xwechat_files", "msg.db"),
                        ("Library", "Application Support", "acc", "db.bin")):
                p = os.path.join(base, *rel)
                os.makedirs(os.path.dirname(p), exist_ok=True)
                with open(p, "wb") as fh:
                    fh.write(b"y" * 50000)
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            found = self._scan(tmp, inst)
            self.assertEqual(len(found), 1)
            self.assertEqual(found[0]["sizeBytes"], 100)
            self.assertTrue(found[0]["path"].endswith("/Data/Library/Caches"))

    def test_unknown_and_uuid_containers_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "62925B93-D4C8-4E97-9294-37F873FE3BF8")
            self._make_cache(tmp, "com.example.notinstalled")
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            self.assertEqual(self._scan(tmp, inst), [])

    def test_running_app_is_caution_and_not_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "com.tencent.xinWeChat")
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            found = self._scan(tmp, inst, bids={"com.tencent.xinwechat"})
            self.assertEqual(len(found), 1)
            self.assertTrue(found[0]["running"])
            self.assertEqual(found[0]["risk"], "caution")
            self.assertFalse(found[0]["defaultSelect"])

    def test_symlinked_cache_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            outside = os.path.join(tmp, "outside")
            os.makedirs(outside)
            caches = os.path.join(tmp, "Library", "Containers",
                                  "com.tencent.xinWeChat", "Data", "Library")
            os.makedirs(caches)
            os.symlink(outside, os.path.join(caches, "Caches"))
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            self.assertEqual(self._scan(tmp, inst), [])

    def test_blocked_marks_needs_fda_even_without_size(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_cache(tmp, "com.tencent.xinWeChat")
            inst = _StubInstalled(["com.tencent.xinWeChat"])
            with mock.patch.object(junk, "_fda_blocked", return_value=True), \
                 mock.patch.object(junk, "_size_capped", return_value=(0, False)):
                found = self._scan(tmp, inst)
            self.assertEqual(len(found), 1)
            it = found[0]
            self.assertTrue(it["needsFda"])
            self.assertEqual(it["risk"], "caution")
            self.assertFalse(it["defaultSelect"])
            self.assertIn("完全磁盘访问权限", it["whyLeft"])

    def test_fda_blocked_detects_eperm(self):
        self.assertFalse(junk._fda_blocked(tempfile.gettempdir()))
        with mock.patch("junk.os.listdir",
                        side_effect=PermissionError(errno.EPERM, "denied")):
            self.assertTrue(junk._fda_blocked("/tmp/protected-container-caches"))


if __name__ == "__main__":
    unittest.main(verbosity=2)

class TestFdaBlocked(unittest.TestCase):
    def test_readable_file_not_blocked(self):
        with tempfile.NamedTemporaryFile() as fh:
            self.assertFalse(usage._fda_blocked(fh.name))

    def test_missing_path_not_blocked(self):
        self.assertFalse(usage._fda_blocked("/tmp/cleargent-no-such-file-xyz"))

    def test_tcc_denied_file_blocked(self):
        with mock.patch("builtins.open", side_effect=PermissionError(errno.EPERM, "denied")):
            self.assertTrue(usage._fda_blocked("/tmp/protected.sfl3"))

    def test_tcc_denied_directory_blocked(self):
        with mock.patch("usage.os.path.isdir", return_value=True), \
             mock.patch("usage.os.path.islink", return_value=False), \
             mock.patch("usage.os.listdir", side_effect=PermissionError(errno.EPERM, "denied")):
            self.assertTrue(usage._fda_blocked("/tmp/protected-dir"))

