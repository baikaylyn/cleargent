"""失效开机项检查。

开机项（LaunchAgent / LaunchDaemon / 旧式登录项）平时看不见，但它会一直在
后台尝试拉起一个已经不存在的程序。应用卸载时几乎不会顺手删掉自己注册的
开机项，于是这些条目就留在系统里，每次登录都白跑一趟。

这里只找「指向的程序已经不存在」的条目 —— 这是唯一可以百分百确定的下结论，
其余情况（程序还在、只是不想让它开机跑）不归这个模块判断。

安全边界：
- 只读：只解析 plist，不加载、不卸载、不 launchctl 操作；
- 只扫当前用户有权限删的目录（~/Library/LaunchAgents、~/Library/LaunchDaemons），
  /Library 下的同名单需要管理员权限，应用删不掉，列出来只会误导；
- com.apple.* 的条目一律跳过 —— 系统自己会管，误判代价太高。
"""

from __future__ import annotations

import os
import plistlib
import time

import core

HOME = core.HOME

# 用户级开机项目录：都在 $HOME 下，应用有权限删除
SCAN_DIRS = (
    (os.path.join(HOME, "Library", "LaunchAgents"), "LaunchAgent"),
    (os.path.join(HOME, "Library", "LaunchDaemons"), "LaunchDaemon"),
)

# 旧式登录项（macOS 13 之前的 com.apple.loginitems），新版系统已改用 btm 数据库
LEGACY_LOGIN_ITEMS = os.path.join(HOME, "Library", "Preferences", "com.apple.loginitems.plist")

RULES_VERSION = 1
MAX_ITEMS = 60


def _human(n: int) -> str:
    v = float(n)
    for unit in ("B", "KB", "MB", "GB"):
        if v < 1024 or unit == "GB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f GB" % v


def _expand(p: str) -> str:
    if not p:
        return ""
    return os.path.expanduser(os.path.expandvars(p))


def _program_path(info: dict) -> str:
    """从 plist 里取可执行文件路径；取不到就返回空。"""
    prog = _expand(info.get("Program") or "")
    if prog:
        return prog
    args = info.get("ProgramArguments") or []
    if isinstance(args, list) and args:
        first = _expand(str(args[0]))
        if first:
            return first
    bundle_prog = info.get("BundleProgram")
    if bundle_prog:
        # BundleProgram 是相对 bundle 的路径，没有 bundle 上下文就无从判断
        return _expand(str(bundle_prog))
    return ""


def _exists_program(path: str) -> bool:
    if not path:
        return True          # 判断不了就当它没问题，不硬下结论
    if not path.startswith("/"):
        return True
    return os.path.exists(path)


def _make_item(plist_path: str, label: str, program: str, kind_word: str) -> dict:
    try:
        st = os.lstat(plist_path)
        size = st.st_size
        mtime = st.st_mtime
    except OSError:
        size, mtime = 0, time.time()
    age_days = int(max(0, (time.time() - mtime) // 86400))
    when = time.strftime("%Y-%m-%d", time.localtime(mtime))
    shown = os.path.basename(program) if program else "（未写程序路径）"

    what = ("这是一个%s，注册的名字是「%s」，但它要启动的程序「%s」已经不存在了。"
            % (kind_word, label, shown or program))
    why = ("应用卸载时通常不会移除自己注册的开机项，于是每次登录系统仍会尝试加载"
           "一个已经不存在的程序。删掉这个配置文件不会影响任何还在用的应用 —— "
           "程序本身都没了，这条开机项已经没有任何作用。")

    return {
        "id": plist_path,
        "name": label or os.path.basename(plist_path),
        "path": plist_path,
        "location": "launchAgents",
        "locationTitle": "开机项",
        "locationShort": "开机项",
        "category": "orphan",
        "mode": "orphan",
        "sizeBytes": size,
        "mtime": mtime,
        "ageDays": age_days,
        "risk": "safe",
        "defaultSelect": True,
        "kind": "失效开机项",
        "whatItIs": what,
        "whyLeft": why,
        "confidence": "high",
        "relatedApp": "",
        "running": False,
        "evidence": [
            "指向的程序不存在：%s" % (program or "（空）"),
            "%s · %s" % (when, kind_word),
        ],
    }


def _scan_plist_dir(directory: str, kind_word: str, found: list):
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return
    for name in names:
        if name.startswith("."):
            continue
        full = os.path.join(directory, name)
        if not os.path.isfile(full):
            continue
        try:
            with open(full, "rb") as fh:
                info = plistlib.load(fh)
        except Exception:  # noqa: BLE001  读不懂的 plist 无法判断，跳过
            continue
        if not isinstance(info, dict):
            continue
        label = str(info.get("Label") or os.path.splitext(name)[0])
        if label.startswith("com.apple.") or label.startswith("com.apple"):
            continue
        program = _program_path(info)
        if _exists_program(program):
            continue
        found.append(_make_item(full, label, program, kind_word))
        if len(found) >= MAX_ITEMS:
            return


def _scan_legacy_login_items(found: list):
    """旧式登录项：plist 里存的是别名字典，值为绝对路径。"""
    if not os.path.isfile(LEGACY_LOGIN_ITEMS):
        return
    try:
        with open(LEGACY_LOGIN_ITEMS, "rb") as fh:
            info = plistlib.load(fh)
    except Exception:  # noqa: BLE001
        return
    if not isinstance(info, dict):
        return
    sessions = info.get("SessionItems") or {}
    if not isinstance(sessions, dict):
        return
    for _session, mapping in sessions.items():
        if not isinstance(mapping, dict):
            continue
        for name, target in mapping.items():
            if not isinstance(target, str):
                continue
            prog = _expand(target)
            if _exists_program(prog):
                continue
            found.append(_make_item(LEGACY_LOGIN_ITEMS, str(name), prog, "登录项"))
            if len(found) >= MAX_ITEMS:
                return


def scan_launch_items() -> list:
    found = []
    for directory, kind_word in SCAN_DIRS:
        _scan_plist_dir(directory, kind_word, found)
        if len(found) >= MAX_ITEMS:
            break
    _scan_legacy_login_items(found)
    found.sort(key=lambda x: x["name"].lower())
    return found


if __name__ == "__main__":
    items = scan_launch_items()
    for it in items:
        print("%-40s %s" % (it["name"], it["evidence"][0]))
    print("\n共 %d 项失效开机项" % len(items))
