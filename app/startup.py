"""启动项与登录项总览。

和 `launchd.py` 只报「失效开机项」不同，这里把启动项当成一个独立模块：
把用户级 / 全局的 LaunchAgents、LaunchDaemons，以及已停用或备份的 plist、
旧式登录项都列出来，并明确区分三种状态：

- safe：指向的程序已经不存在（失效，可清理，默认勾选）；
- caution：程序仍在的用户级启动项（使用中，默认不勾，用户确认后可移除）；
- protected：/Library 下的全局项（管理员拥有，只读展示，ClearGent 不删）。

安全边界：
- 只读系统目录；删除仍由原生侧走废纸篓，且只允许移用户目录下的 plist；
- 「登录时打开」通过 LSSharedFileList 读取/移除登记项（不删除应用本身）；
- com.apple.* 的系统项跳过，避免把系统组件列成可清理项；
- 新版 macOS 的「允许在后台」BTM 数据库与 TCC 权限库受系统保护，这里不直接读取，
  只展示能从 LaunchAgents / LaunchDaemons / LSSharedFileList 读到的项。
"""

from __future__ import annotations

import os
import plistlib
import re
import subprocess
import time
import ctypes
from ctypes import POINTER, byref, c_bool, c_long, c_uint32, c_void_p

import core

HOME = core.HOME

USER_AGENTS = os.path.join(HOME, "Library", "LaunchAgents")
USER_DAEMONS = os.path.join(HOME, "Library", "LaunchDaemons")
GLOBAL_AGENTS = "/Library/LaunchAgents"
GLOBAL_DAEMONS = "/Library/LaunchDaemons"
# macOS 13 之前的旧式登录项；新版系统改用受保护的 btm 数据库
LEGACY_LOGIN_ITEMS = os.path.join(HOME, "Library", "Preferences", "com.apple.loginitems.plist")

RULES_VERSION = 2
MAX_ITEMS = 200

_DISABLED_RE = re.compile(r'^\s*"?([^"=]+?)"?\s*=>\s*(enabled|disabled)\s*$')


def _expand(p: str) -> str:
    if not p:
        return ""
    return os.path.expanduser(os.path.expandvars(p))


def _program_path(info: dict) -> str:
    """从 plist 里取可执行文件路径；取不到返回空串。"""
    if not isinstance(info, dict):
        return ""
    prog = _expand(str(info.get("Program") or ""))
    if prog:
        return prog
    args = info.get("ProgramArguments") or []
    if isinstance(args, list) and args:
        first = _expand(str(args[0]))
        if first:
            return first
    bundle_prog = info.get("BundleProgram")
    if bundle_prog:
        return _expand(str(bundle_prog))
    return ""


def _label_from_name(name: str) -> str:
    base = name
    for marker in (".plist.disabled", ".plist.bak", ".plist.backup", ".disabled", ".bak"):
        idx = base.find(marker)
        if idx > 0:
            base = base[:idx]
            break
    if base.endswith(".plist"):
        base = base[:-6]
    return base


def _read_plist(path: str) -> dict:
    try:
        with open(path, "rb") as fh:
            info = plistlib.load(fh)
    except Exception:  # noqa: BLE001  读不懂的 plist 不硬下结论
        return {}
    return info if isinstance(info, dict) else {}


def _launchctl_state() -> tuple:
    """读取 launchctl 的启用/停用与运行中状态，失败时返回空表。"""
    disabled = {}
    running = set()
    env = dict(os.environ)
    env["PATH"] = "/bin:/usr/bin:/usr/sbin:/sbin"
    try:
        out = subprocess.run(
            ["/bin/launchctl", "print-disabled", "user/%d" % os.getuid()],
            capture_output=True, text=True, timeout=3, env=env,
        ).stdout
        for line in out.splitlines():
            m = _DISABLED_RE.match(line)
            if m:
                disabled[m.group(1).strip()] = m.group(2)
    except Exception:  # noqa: BLE001
        pass
    try:
        out = subprocess.run(
            ["/bin/launchctl", "list"],
            capture_output=True, text=True, timeout=3, env=env,
        ).stdout
        for line in out.splitlines():
            parts = line.split("\t")
            if len(parts) >= 3 and parts[0].strip().isdigit():
                running.add(parts[2].strip())
    except Exception:  # noqa: BLE001
        pass
    return disabled, running


def _make_item(path: str, label: str, program: str, scope: str, kind_word: str,
              active_file: bool, disabled_map: dict, running_labels: set) -> dict:
    try:
        st = os.lstat(path)
        size = st.st_size
        mtime = st.st_mtime
    except OSError:
        size, mtime = 0, time.time()
    age_days = int(max(0, (time.time() - mtime) // 86400))

    label = label or os.path.basename(path)
    missing = bool(program) and program.startswith("/") and not os.path.exists(program)
    is_global = scope == "global"
    lower = os.path.basename(path).lower()
    suffix = lower.split(".plist", 1)[1] if ".plist" in lower else lower
    disabled_suffix = "disabled" in suffix

    if not active_file:
        # 后缀不是 .plist 的文件不会被 launchd 加载：用户级直接标可清理，全局级仍归只读。
        risk = "protected" if is_global else "safe"
        kind = "已停用的启动项" if disabled_suffix else "启动项备份"
    elif missing:
        risk = "safe"
        kind = "失效%s" % ("登录项" if kind_word == "登录项" else "启动项")
    elif is_global:
        risk = "protected"
        kind = "全局启动项" if kind_word == "LaunchAgent" else "全局守护进程"
    else:
        risk = "caution"
        kind = "用户启动项" if kind_word == "LaunchAgent" else "用户守护进程"

    if is_global and kind_word == "LaunchAgent":
        location, short = "globalAgents", "全局启动项"
    elif is_global and kind_word == "LaunchDaemon":
        location, short = "launchDaemons", "全局守护进程"
    elif kind_word == "LaunchDaemon":
        location, short = "launchDaemons", "用户守护进程"
    elif kind_word == "登录项":
        location, short = "loginItems", "旧式登录项"
    else:
        location, short = "userAgents", "用户启动项"

    shown = os.path.basename(program) if program else "（未写程序路径）"
    if not active_file:
        what = ("这是「%s」的%s文件（文件名后缀不是 .plist），当前不会被 launchd 加载。"
                % (label, "已停用启动项" if disabled_suffix else "启动项备份"))
    elif missing:
        what = ("这是一个%s，注册的名字是「%s」，但它要启动的程序「%s」已经不存在了。"
                % ("登录项" if kind_word == "登录项" else kind_word, label, shown))
    elif is_global:
        what = ("这是 /Library 下的%s「%s」，由管理员拥有，对所有用户生效；它指向程序「%s」。"
                % ("全局启动项" if kind_word == "LaunchAgent" else "全局守护进程", label, shown))
    else:
        what = ("这是当前用户的%s「%s」，指向程序「%s」；登录时会按 plist 的配置加载。"
                % ("启动项" if kind_word == "LaunchAgent" else "守护进程", label, shown))

    if is_global:
        why = ("位于 /Library 下、归 root 所有，ClearGent 只读展示、不直接删除；"
               "如需停用，请在系统设置或由管理员处理。")
    elif not active_file:
        why = ("这个文件已经处于停用 / 备份状态，不会随登录加载；确认不再需要后可以清理，"
               "移动进废纸篓后仍可恢复。")
    elif missing:
        why = ("应用卸载时通常不会移除自己注册的启动项，于是每次登录系统仍会尝试加载"
               "一个已经不存在的程序。删掉这个配置文件不会影响任何还在用的应用。")
    else:
        why = ("指向的程序仍然存在，可能是正在使用的应用自启动项。确认不需要开机启动后再移除；"
               "ClearGent 只把 plist 移到废纸篓，已加载的服务会在注销或重启后停止。")

    if not active_file:
        state_text = "未加载（文件名后缀不是 .plist）"
    elif is_global:
        state_text = "全局项 · 只读"
    else:
        flag = disabled_map.get(label)
        if flag == "disabled":
            state_text = "launchctl 已停用"
        elif label in running_labels:
            state_text = "运行中"
        elif flag == "enabled":
            state_text = "已启用，当前未运行"
        else:
            state_text = "未在 launchctl 禁用名单中"

    running = (not is_global) and active_file and (label in running_labels)
    read_only = is_global

    evidence = []
    if program:
        evidence.append("程序：%s（%s）" % (program, "不存在" if missing else "存在"))
    else:
        evidence.append("未声明可执行路径")
    evidence.append("类型：%s · 范围：%s" % (kind_word, "全局" if is_global else "当前用户"))
    if active_file:
        evidence.append("launchctl：%s" % state_text)
    else:
        evidence.append("文件名：%s · %s" % (os.path.basename(path), state_text))

    return {
        "id": path,
        "name": label,
        "path": path,
        "location": location,
        "locationTitle": short,
        "locationShort": short,
        "category": "startup",
        "mode": "startup",
        "sizeBytes": size,
        "mtime": mtime,
        "ageDays": age_days,
        "risk": risk,
        "defaultSelect": risk == "safe",
        "readOnly": read_only,
        "kind": kind,
        "whatItIs": what,
        "whyLeft": why,
        "confidence": "high",
        "relatedApp": "",
        "running": running,
        "evidence": evidence,
    }


LOGIN_ITEM_PREFIX = "loginitem:"


def _session_login_items() -> list:
    """读取「系统设置 → 通用 → 登录项与扩展 → 登录时打开」的登记项。

    通过 CoreServices 的 LSSharedFileList（只读）拿到显示名与解析结果；
    解析失败（状态非 0 或路径不存在）说明应用可能已卸载、只剩失效登记。
    """
    out = []
    try:
        lib = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")
        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        lib.LSSharedFileListCreate.restype = c_void_p
        lib.LSSharedFileListCreate.argtypes = [c_void_p, c_void_p, c_void_p]
        lib.LSSharedFileListCopySnapshot.restype = c_void_p
        lib.LSSharedFileListCopySnapshot.argtypes = [c_void_p, POINTER(c_uint32)]
        lib.LSSharedFileListItemResolve.restype = c_uint32
        lib.LSSharedFileListItemResolve.argtypes = [c_void_p, c_uint32, POINTER(c_void_p), c_void_p]
        lib.LSSharedFileListItemCopyDisplayName.restype = c_void_p
        lib.LSSharedFileListItemCopyDisplayName.argtypes = [c_void_p]
        cf.CFArrayGetCount.restype = c_long
        cf.CFArrayGetCount.argtypes = [c_void_p]
        cf.CFArrayGetValueAtIndex.restype = c_void_p
        cf.CFArrayGetValueAtIndex.argtypes = [c_void_p, c_long]
        cf.CFStringGetCString.restype = c_bool
        cf.CFStringGetCString.argtypes = [c_void_p, ctypes.c_char_p, c_long, c_uint32]
        cf.CFURLCopyFileSystemPath.restype = c_void_p
        cf.CFURLCopyFileSystemPath.argtypes = [c_void_p, c_long]
        cf.CFRelease.argtypes = [c_void_p]

        def cfstr(ref):
            if not ref:
                return ""
            buf = ctypes.create_string_buffer(4096)
            cf.CFStringGetCString(ref, buf, 4096, 0x08000100)
            return buf.value.decode("utf-8", "replace")

        session_id = c_void_p.in_dll(lib, "kLSSharedFileListSessionLoginItems").value
        lst = lib.LSSharedFileListCreate(None, session_id, None)
        if not lst:
            return out
        seed = c_uint32(0)
        arr = lib.LSSharedFileListCopySnapshot(lst, byref(seed))
        if not arr:
            return out
        try:
            for idx in range(cf.CFArrayGetCount(arr)):
                item = cf.CFArrayGetValueAtIndex(arr, idx)
                name_ref = lib.LSSharedFileListItemCopyDisplayName(item)
                name = cfstr(name_ref)
                if name_ref:
                    cf.CFRelease(name_ref)
                if not name:
                    continue
                url = c_void_p()
                status = lib.LSSharedFileListItemResolve(item, 0, byref(url), None)
                app_path = ""
                if url.value:
                    path_ref = cf.CFURLCopyFileSystemPath(url.value, 0)
                    app_path = cfstr(path_ref)
                    if path_ref:
                        cf.CFRelease(path_ref)
                    cf.CFRelease(url.value)
                out.append({"name": name, "path": app_path, "status": int(status)})
        finally:
            cf.CFRelease(arr)
            cf.CFRelease(lst)
    except Exception:  # noqa: BLE001  读取失败不影响其它启动项
        return out
    return out


def _make_login_item(entry: dict) -> dict:
    name = str(entry.get("name") or "").strip()
    app_path = str(entry.get("path") or "").strip()
    status = int(entry.get("status") or 0)
    exists = bool(app_path) and os.path.exists(app_path)
    missing = (status != 0) or (not app_path) or (not exists)
    pseudo = LOGIN_ITEM_PREFIX + name
    if missing:
        risk, kind = "safe", "失效登录项"
        what = ("这是「系统设置 → 通用 → 登录项与扩展 → 登录时打开」里的登录项「%s」，"
                "它指向的应用已经不存在了（应用卸载后登记没有一起清掉）。" % name)
        why = ("应用卸载后登录项登记仍然残留，每次登录系统仍会尝试打开它。"
               "移出登录项不会删除任何文件，也不会影响其它应用；需要时可在系统设置里重新添加。")
        state_text = "目标不存在（解析状态 %d）" % status if status else "目标路径不存在"
    else:
        risk, kind = "caution", "登录时打开"
        what = ("这是「系统设置 → 通用 → 登录项与扩展 → 登录时打开」里的登录项「%s」，"
                "指向仍然存在的应用「%s」。" % (name, app_path))
        why = ("应用仍然存在，当前设置为登录时自动打开。移出后下次登录不再自动打开，"
               "但不会删除应用本身；需要时可在系统设置里重新添加。")
        state_text = "应用存在"
    evidence = []
    if app_path:
        evidence.append("应用路径：%s（%s）" % (app_path, "存在" if exists else "不存在"))
    else:
        evidence.append("应用路径：无法解析（应用可能已卸载）")
    evidence.append("类型：登录时打开 · 来源：系统登录项（LSSharedFileList）")
    evidence.append("状态：%s" % state_text)
    return {
        "id": pseudo,
        "name": name,
        "path": pseudo,
        "revealPath": app_path if exists else "",
        "location": "loginItems",
        "locationTitle": "登录时打开",
        "locationShort": "登录时打开",
        "category": "startup",
        "mode": "startup",
        "itemType": "loginItem",
        "sizeBytes": 0,
        "mtime": 0,
        "risk": risk,
        "defaultSelect": risk == "safe",
        "readOnly": False,
        "kind": kind,
        "whatItIs": what,
        "whyLeft": why,
        "confidence": "high",
        "relatedApp": app_path,
        "running": False,
        "evidence": evidence,
    }


def _scan_session_login_items(found: list, entries: list, limit: int = MAX_ITEMS):
    seen = set()
    for entry in entries or []:
        if len(found) >= limit:
            return
        name = str(entry.get("name") or "").strip()
        if not name or name.lower().startswith("com.apple.") or name in seen:
            continue
        seen.add(name)
        found.append(_make_login_item(entry))


def _scan_plist_dir(directory: str, scope: str, kind_word: str, found: list,
                    disabled_map: dict, running_labels: set, limit: int = MAX_ITEMS):
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return
    for name in names:
        if name.startswith(".") or ".plist" not in name:
            continue
        full = os.path.join(directory, name)
        if not os.path.isfile(full):
            continue
        info = _read_plist(full)
        label = str(info.get("Label") or _label_from_name(name))
        if label.startswith("com.apple.") or label == "com.apple":
            continue
        program = _program_path(info)
        active_file = name.endswith(".plist")
        found.append(_make_item(full, label, program, scope, kind_word, active_file,
                                disabled_map, running_labels))
        if len(found) >= limit:
            return


def _scan_legacy_login_items(found: list, limit: int = MAX_ITEMS, legacy_path: str = LEGACY_LOGIN_ITEMS):
    """旧式登录项：plist 里存的是别名字典，值为绝对路径。"""
    if len(found) >= limit or not os.path.isfile(legacy_path):
        return
    info = _read_plist(legacy_path)
    sessions = info.get("SessionItems") or {}
    if not isinstance(sessions, dict):
        return
    targets = []
    for _session, mapping in sessions.items():
        if not isinstance(mapping, dict):
            continue
        for name, target in mapping.items():
            if isinstance(target, str):
                prog = _expand(target)
                targets.append((str(name), prog, bool(prog.startswith("/") and not os.path.exists(prog))))
    if not targets:
        return
    try:
        st = os.lstat(legacy_path)
        size, mtime = st.st_size, st.st_mtime
    except OSError:
        size, mtime = 0, time.time()
    missing = any(t[2] for t in targets)
    evidence = ["%s → %s（%s）" % (name, prog or "（空）", "不存在" if bad else "存在")
                for name, prog, bad in targets]
    found.append({
        "id": legacy_path,
        "name": "旧式登录项（%d 项）" % len(targets),
        "path": legacy_path,
        "location": "loginItems",
        "locationTitle": "旧式登录项",
        "locationShort": "旧式登录项",
        "category": "startup",
        "mode": "startup",
        "sizeBytes": size,
        "mtime": mtime,
        "ageDays": int(max(0, (time.time() - mtime) // 86400)),
        "risk": "caution",
        "defaultSelect": False,
        "readOnly": True,
        "kind": "旧式登录项",
        "whatItIs": "这是旧式登录项列表 com.apple.loginitems.plist，共 %d 条记录。" % len(targets),
        "whyLeft": ("旧式登录项由 macOS 统一保存在偏好 plist 中，ClearGent 只读展示、不会直接改写；"
                   + ("其中部分目标程序已经不存在。" if missing else "所有目标程序仍然存在。")),
        "confidence": "high",
        "relatedApp": "",
        "running": False,
        "evidence": evidence,
    })


def scan_startup_items(user_agents: str = USER_AGENTS,
                       user_daemons: str = USER_DAEMONS,
                       global_agents: str = GLOBAL_AGENTS,
                       global_daemons: str = GLOBAL_DAEMONS,
                       legacy: str = LEGACY_LOGIN_ITEMS,
                       disabled_map: dict | None = None,
                       running_labels: set | None = None,
                       login_items: list | None = None,
                       include_login_items: bool = True) -> list:
    if disabled_map is None or running_labels is None:
        live_disabled, live_running = _launchctl_state()
        if disabled_map is None:
            disabled_map = live_disabled
        if running_labels is None:
            running_labels = live_running

    found = []
    _scan_plist_dir(user_agents, "user", "LaunchAgent", found, disabled_map, running_labels)
    _scan_plist_dir(user_daemons, "user", "LaunchDaemon", found, disabled_map, running_labels)
    _scan_plist_dir(global_agents, "global", "LaunchAgent", found, disabled_map, running_labels)
    _scan_plist_dir(global_daemons, "global", "LaunchDaemon", found, disabled_map, running_labels)
    if include_login_items:
        live_login = login_items if login_items is not None else _session_login_items()
        _scan_session_login_items(found, live_login)
    _scan_legacy_login_items(found, legacy_path=legacy)

    rank = {"safe": 0, "caution": 1, "protected": 2}
    found.sort(key=lambda x: (rank.get(x.get("risk"), 9), x.get("name", "").lower()))
    return found[:MAX_ITEMS]


class StartupState:
    def __init__(self):
        self.items = []
        self.running = False
        self.status = "准备就绪"
        self.progress = 0.0
        self.finished_at = None
        self.error = None

    def snapshot(self):
        return {
            "mode": "startup",
            "rulesVersion": RULES_VERSION,
            "running": self.running,
            "status": self.status,
            "progress": self.progress,
            "finishedAt": self.finished_at,
            "error": self.error,
            "count": len(self.items),
            "items": self.items,
        }


def run_startup_scan(state: StartupState):
    state.running = True
    state.items = []
    state.progress = 0.0
    state.error = None
    state.status = "正在读取启动项与登录项…"
    try:
        state.status = "正在检查用户与全局 LaunchAgents / LaunchDaemons…"
        state.progress = 0.35
        items = scan_startup_items()
        state.items = list(items)
        state.progress = 1.0
        safe = sum(1 for it in state.items if it.get("risk") == "safe")
        state.status = "扫描完成：%d 项启动项与登录项，%d 项可清理" % (len(state.items), safe)
        state.finished_at = time.time()
    except Exception as exc:  # noqa: BLE001
        state.error = str(exc)
        state.status = "扫描出错：%s" % exc
    finally:
        state.running = False


if __name__ == "__main__":
    items = scan_startup_items()
    for it in items:
        print("%-8s %-32s %s" % (it["risk"], it["name"], it["path"]))
    print("\n共 %d 项启动项与登录项" % len(items))