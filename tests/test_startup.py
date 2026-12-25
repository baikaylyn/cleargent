"""ClearGent 启动项与登录项模块：plist 分类、只读边界、状态标注的纯函数测试。"""

import os
import plistlib
import tempfile
import unittest

import startup


def _write_plist(path, label, program, **extra):
    data = {"Label": label, "Program": program}
    data.update(extra)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as fh:
        plistlib.dump(data, fh)


class TestStartup(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.user_agents = os.path.join(self.root, "user-agents")
        self.user_daemons = os.path.join(self.root, "user-daemons")
        self.global_agents = os.path.join(self.root, "global-agents")
        self.global_daemons = os.path.join(self.root, "global-daemons")
        self.legacy = os.path.join(self.root, "com.apple.loginitems.plist")
        for d in (self.user_agents, self.user_daemons, self.global_agents,
                  self.global_daemons):
            os.makedirs(d, exist_ok=True)
        self.program = os.path.join(self.root, "Existing.app", "Contents", "MacOS", "Existing")
        os.makedirs(os.path.dirname(self.program), exist_ok=True)
        with open(self.program, "w") as fh:
            fh.write("#!/bin/sh\n")

    def tearDown(self):
        self.tmp.cleanup()

    def _scan(self, disabled=None, running=None):
        return startup.scan_startup_items(
            user_agents=self.user_agents,
            user_daemons=self.user_daemons,
            global_agents=self.global_agents,
            global_daemons=self.global_daemons,
            legacy=self.legacy,
            disabled_map=disabled or {},
            running_labels=running or set(),
            login_items=[],
        )

    def test_missing_program_is_safe_and_selected(self):
        p = os.path.join(self.user_agents, "com.example.gone.plist")
        _write_plist(p, "com.example.gone", "/nonexistent/AppGone.app/Contents/MacOS/AppGone")
        items = self._scan()
        self.assertEqual(len(items), 1)
        it = items[0]
        self.assertEqual(it["risk"], "safe")
        self.assertTrue(it["defaultSelect"])
        self.assertEqual(it["mode"], "startup")
        self.assertEqual(it["location"], "userAgents")
        self.assertEqual(it["kind"], "失效启动项")
        self.assertFalse(it["readOnly"])

    def test_existing_user_agent_is_caution_not_default(self):
        p = os.path.join(self.user_agents, "com.example.live.plist")
        _write_plist(p, "com.example.live", self.program)
        items = self._scan()
        it = items[0]
        self.assertEqual(it["risk"], "caution")
        self.assertFalse(it["defaultSelect"])
        self.assertEqual(it["kind"], "用户启动项")
        self.assertEqual(it["location"], "userAgents")

    def test_disabled_and_backup_files_are_classified(self):
        _write_plist(os.path.join(self.user_agents, "com.example.off.plist.disabled-20261201"),
                     "com.example.off", self.program)
        _write_plist(os.path.join(self.user_agents, "com.example.bak.plist.bak-20261201"),
                     "com.example.bak", "/nonexistent/Old.app/Contents/MacOS/Old")
        items = {i["name"]: i for i in self._scan()}
        off = items["com.example.off"]
        self.assertEqual(off["risk"], "safe")
        self.assertTrue(off["defaultSelect"])
        self.assertEqual(off["kind"], "已停用的启动项")
        self.assertFalse(off["running"])
        self.assertIn("未加载", off["evidence"][-1])
        bak = items["com.example.bak"]
        self.assertEqual(bak["risk"], "safe")
        self.assertEqual(bak["kind"], "启动项备份")

    def test_global_entries_are_protected_and_read_only(self):
        _write_plist(os.path.join(self.global_agents, "com.example.global.plist"),
                     "com.example.global", self.program)
        _write_plist(os.path.join(self.global_daemons, "com.example.daemon.plist"),
                     "com.example.daemon", self.program)
        items = {i["name"]: i for i in self._scan()}
        ga = items["com.example.global"]
        gd = items["com.example.daemon"]
        self.assertEqual(ga["risk"], "protected")
        self.assertTrue(ga["readOnly"])
        self.assertFalse(ga["defaultSelect"])
        self.assertEqual(ga["location"], "globalAgents")
        self.assertEqual(gd["risk"], "protected")
        self.assertTrue(gd["readOnly"])
        self.assertEqual(gd["location"], "launchDaemons")
        self.assertEqual(gd["kind"], "全局守护进程")

    def test_apple_entries_are_skipped(self):
        _write_plist(os.path.join(self.user_agents, "com.apple.thing.plist"),
                     "com.apple.thing", "/nonexistent/thing")
        _write_plist(os.path.join(self.global_agents, "com.apple.other.plist"),
                     "com.apple.other", "/nonexistent/other")
        self.assertEqual(self._scan(), [])

    def test_launchctl_state_annotates_user_items(self):
        p = os.path.join(self.user_agents, "com.example.live.plist")
        _write_plist(p, "com.example.live", self.program)
        items = self._scan(disabled={"com.example.live": "disabled"},
                           running={"com.example.live"})
        it = items[0]
        self.assertTrue(it["running"])
        self.assertIn("launchctl 已停用", " ".join(it["evidence"]))

    def test_legacy_login_items_are_one_read_only_summary(self):
        with open(self.legacy, "wb") as fh:
            plistlib.dump({"SessionItems": {"GuiLogin": {
                "Old": "/nonexistent/Old.app",
                "Live": self.program,
            }}}, fh)
        items = self._scan()
        self.assertEqual(len(items), 1)
        it = items[0]
        self.assertEqual(it["location"], "loginItems")
        self.assertTrue(it["readOnly"])
        self.assertEqual(it["risk"], "caution")
        self.assertIn("旧式登录项", it["name"])
        self.assertEqual(len(it["evidence"]), 2)

    def test_sorted_safe_then_caution_then_protected(self):
        _write_plist(os.path.join(self.user_agents, "z.gone.plist"), "z.gone",
                     "/nonexistent/gone")
        _write_plist(os.path.join(self.user_agents, "a.live.plist"), "a.live",
                     self.program)
        _write_plist(os.path.join(self.global_agents, "m.global.plist"), "m.global",
                     self.program)
        self.assertEqual([i["risk"] for i in self._scan()],
                         ["safe", "caution", "protected"])


    def test_login_items_stale_and_live(self):
        items = startup.scan_startup_items(
            user_agents=self.user_agents,
            user_daemons=self.user_daemons,
            global_agents=self.global_agents,
            global_daemons=self.global_daemons,
            legacy=self.legacy,
            disabled_map={},
            running_labels=set(),
            login_items=[
                {"name": "GoneApp", "path": "", "status": -43},
                {"name": "LiveApp", "path": self.program, "status": 0},
            ],
        )
        by_name = {i["name"]: i for i in items}
        gone = by_name["GoneApp"]
        self.assertEqual(gone["risk"], "safe")
        self.assertTrue(gone["defaultSelect"])
        self.assertEqual(gone["kind"], "失效登录项")
        self.assertEqual(gone["itemType"], "loginItem")
        self.assertEqual(gone["location"], "loginItems")
        self.assertEqual(gone["path"], "loginitem:GoneApp")
        self.assertFalse(gone["readOnly"])
        live = by_name["LiveApp"]
        self.assertEqual(live["risk"], "caution")
        self.assertFalse(live["defaultSelect"])
        self.assertEqual(live["kind"], "登录时打开")
        self.assertEqual(live["revealPath"], self.program)


if __name__ == "__main__":
    unittest.main()
