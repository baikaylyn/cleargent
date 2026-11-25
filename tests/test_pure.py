"""
ClearGent 纯函数回归测试（期 0 安全网）。

只测不读磁盘、不删文件、不启 App 的函数，目的是在拆 src/main.m 之前
把「词元拆分 / 容器前缀 / 系统组件判定 / 体积格式 / 白名单匹配」钉死。

运行：./verify.sh   （或 PYTHONPATH=app python3 -m unittest discover -s tests）
"""

import unittest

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


if __name__ == "__main__":
    unittest.main(verbosity=2)
