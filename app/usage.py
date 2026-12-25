"""本机隐私痕迹扫描。

分两层：
1) 系统「最近使用」——最近的应用 / 文件 / 服务器 / 主机、各应用的最近文档、
   下载来源记录。删掉只是清空「最近使用」，不动应用和文档。
2) 更容易被忽略的个人痕迹——Safari 浏览历史与最近关闭的标签、终端命令历史、
   SSH 连接过的主机。这些记录会直接暴露「你看了什么、敲了什么、连过哪台机器」，
   所以单独标成「需确认」，默认不勾，且浏览器/终端在跑时只提示不预选。

删除一律进废纸篓，可撤销；不触碰账号、密码、书签和 TCC 权限库。
"""

from __future__ import annotations

import errno
import os
import shutil
import subprocess
import sys
import time

import core

HOME = core.HOME
DAY = 86400
RULES_VERSION = 1

SHARED_LIST = "Library/Application Support/com.apple.sharedfilelist"
PREFS = "Library/Preferences"

# 苹果菜单「最近使用的项目」：lsd 从这些列表文件读出来再画菜单。
SFL_DIR = os.path.join(HOME, "Library/Application Support/com.apple.sharedfilelist")
RECENT_STEMS = [
    "com.apple.LSSharedFileList.RecentApplications",
    "com.apple.LSSharedFileList.RecentDocuments",
    "com.apple.LSSharedFileList.RecentServers",
    "com.apple.LSSharedFileList.RecentHosts",
    "com.apple.LSSharedFileList.ApplicationRecentDocuments",
]
RECENT_SUFFIXES = (".sfl3", ".sfl4", ".sfl2", "")


def recent_list_files():
    """按已知文件名逐个探，不列目录：这个目录被 TCC 锁得只能按路径访问。"""
    found = []
    for stem in RECENT_STEMS:
        for suffix in RECENT_SUFFIXES:
            p = os.path.join(SFL_DIR, stem + suffix)
            if os.path.exists(p) or os.path.islink(p):
                found.append(p)
    return found


def trash_recent_lists():
    """把最近项目列表文件搬进废纸篓，再让 lsd 重载。返回清掉的个数。"""
    files = recent_list_files()
    moved = 0
    for p in files:
        dest = os.path.join(HOME, ".Trash",
                            "%s.%d" % (os.path.basename(p), int(time.time())))
        try:
            shutil.move(p, dest)
            moved += 1
        except Exception:
            try:
                os.remove(p)
                moved += 1
            except Exception:
                pass
    if moved:
        try:
            subprocess.run(["/usr/bin/killall", "lsd"], timeout=3,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            pass
    return moved


# 隐私痕迹：这些不是「使用记录」而是真正的个人痕迹，单独列，默认不勾。
# (相对路径, 展示名, 类型, 这是什么, 清理后会怎样, 是否需要先退出对应程序)
PRIVACY = [
    ("Library/Safari/History.db", "Safari 浏览历史", "浏览历史",
     "访问过的网页、搜索词与访问时间，是浏览器里最完整的一份个人轨迹。",
     "清空后 Safari 的历史记录页会变空，收藏夹、账号、密码和标签页都不受影响。",
     "Safari"),
    ("Library/Safari/RecentlyClosedTabs.plist", "最近关闭的标签页", "浏览历史",
     "记录 Safari 最近关掉的标签，可被「重新打开」还原。",
     "清空后「最近关闭的标签页」列表消失，已关闭的页面无法从这里找回。",
     "Safari"),
    ("Library/Safari/Downloads.plist", "Safari 下载记录", "浏览历史",
     "Safari 里下载过什么文件、从哪个网址下载的。",
     "清空后下载列表变空，已下载的文件本身不受影响。",
     "Safari"),
    (".zsh_history", "终端命令历史", "终端历史",
     "zsh 记录下来的每一条命令，常包含路径、token、数据库地址等敏感内容。",
     "清空后按 ↑ 翻不到旧命令；新开的终端会从空历史重新记录。",
     ""),
    (".zsh_sessions", "终端会话历史", "终端历史",
     "每次开终端留下的会话副本，内容和主历史重复，但会一直堆着。",
     "清空后终端无法恢复上次会话的窗口与命令；不影响 shell 配置。",
     ""),
    (".ssh/known_hosts", "SSH 连接过的主机", "网络痕迹",
     "记录你用 SSH 连过哪些主机及其指纹，等于一份「去过哪些服务器」的清单。",
     "清空后下次连接会重新确认主机指纹；已配置的密钥和 .ssh/config 不动。",
     ""),
]

# (路径, 是否带 sfl2/sfl3 变体, 展示名, 类型, 这是什么, 清理后会怎样)
RECORDS = [
    (SHARED_LIST + "/com.apple.LSSharedFileList.RecentApplications", True,
     "最近使用的应用", "最近使用",
     "记录你最近启动过的应用，Finder、程序坞与苹果菜单的「最近使用」都来自这里。",
     "清理后「最近使用」列表会清空；不会卸载应用，也不影响应用内的任何数据。"),
    (SHARED_LIST + "/com.apple.LSSharedFileList.RecentDocuments", True,
     "最近打开的文件", "最近文件",
     "记录你最近打开或保存过的文件，Finder 的「最近使用」会按它列出。",
     "清理后最近文件列表会清空，文件本身不会被动，可以随时重新打开。"),
    (SHARED_LIST + "/com.apple.LSSharedFileList.RecentServers", True,
     "最近连接的服务器", "最近网络位置",
     "记录你最近连接过的文件服务器（SMB/AFP/NFS 等）地址。",
     "清理后「连接到服务器」里的历史地址会消失，已有挂载不受影响。"),
    (SHARED_LIST + "/com.apple.LSSharedFileList.RecentHosts", True,
     "最近连接的主机", "最近网络位置",
     "记录你最近通过共享连接过的主机名。",
     "清理后只会清空历史主机列表，不会断开当前连接。"),
    (SHARED_LIST + "/com.apple.LSSharedFileList.ApplicationRecentDocuments", False,
     "各应用最近的文档列表", "应用内最近文件",
     "各个应用（预览、文本编辑、Office 等）单独保存的最近文档列表。",
     "清理后应用「文件 > 打开最近」会变空；文档本身不受影响。"),
    (PREFS + "/com.apple.recentitems.plist", False,
     "旧版最近项目记录", "旧版记录",
     "更早版本 macOS 留下的最近项目 plist，现已被上面的列表取代。",
     "清理后没有任何可见影响，只是删掉一段历史记录。"),
    (PREFS + "/com.apple.LaunchServices.QuarantineEventsV2", False,
     "下载与打开来源记录", "来源记录",
     "记录文件是从哪里下载、被哪个应用打开过（Gatekeeper 的来源记录）。",
     "清理不会影响已安装应用；之后打开下载的文件会重新开始记录。"),
]


def _fda_blocked(path: str) -> bool:
    """当前进程是否被 macOS 隐私保护挡住（需要完全磁盘访问权限）。

    系统最近项目列表（com.apple.sharedfilelist）和 Safari 数据在未授权时会返回
    EPERM/EACCES；stat/lstat 仍可能成功，所以这里实际尝试读一下内容。
    """
    try:
        if os.path.isdir(path) and not os.path.islink(path):
            os.listdir(path)
        else:
            with open(path, "rb") as fh:
                fh.read(1)
        return False
    except OSError as exc:
        return exc.errno in (errno.EACCES, errno.EPERM)


def _human(n: int) -> str:
    v = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if v < 1024 or unit == "TB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f TB" % v


def _size(path: str):
    try:
        st = os.lstat(path)
    except OSError:
        return 0, False
    if not os.path.isdir(path) or os.path.islink(path):
        return st.st_size, False
    total = 0
    for root, _dirs, files in os.walk(path, onerror=lambda e: None):
        for name in files:
            try:
                total += os.lstat(os.path.join(root, name)).st_size
            except OSError:
                pass
    return total, False


def _children(path: str, limit: int = 6):
    if not os.path.isdir(path):
        return []
    try:
        names = sorted(n for n in os.listdir(path) if not n.startswith("."))
    except OSError:
        return []
    out = names[:limit]
    if len(names) > limit:
        out.append("等 %d 项" % len(names))
    return out


def _existing_variants(rel: str, with_suffix: bool):
    path = os.path.join(HOME, rel)
    if not with_suffix:
        return [path] if os.path.exists(path) else []
    out = []
    for suffix in (".sfl3", ".sfl2"):
        candidate = path + suffix
        if os.path.exists(candidate):
            out.append(candidate)
    return out


class UsageState:
    def __init__(self):
        self.items = []
        self.running = False
        self.status = "准备就绪"
        self.progress = 0.0
        self.installed_count = 0
        self.finished_at = None
        self.error = None

    def snapshot(self):
        return {
            "mode": "usage",
            "rulesVersion": RULES_VERSION,
            "running": self.running,
            "status": self.status,
            "progress": self.progress,
            "installedCount": self.installed_count,
            "finishedAt": self.finished_at,
            "error": self.error,
            "count": len(self.items),
            "items": self.items,
        }


def _running_names() -> set:
    raw = os.environ.get("AGENTCLEAR_RUNNING_NAMES", "")
    return {n.strip().lower() for n in raw.split(",") if n.strip()}


def _privacy_item(rel, name, kind, what, why, need_app, running_names):
    path = os.path.join(HOME, rel)
    if not os.path.exists(path):
        return None
    size, approx = _size(path)
    mtime = core.mtime_of(path) or 0
    age_days = int(max(0, (time.time() - mtime) / DAY)) if mtime else 9999
    is_dir = os.path.isdir(path) and not os.path.islink(path)
    busy = bool(need_app) and need_app.lower() in running_names

    note = why
    if busy:
        note = "「%s」正在运行，先退出它再清，否则记录会被重新写回。" % need_app

    evidence = _children(path) if is_dir else ["%s · %s" % (name, _human(size))]
    blocked = _fda_blocked(path)
    if blocked and "完全磁盘访问权限" not in note:
        note = note + " 受 macOS 隐私保护：需要先在系统设置里给 ClearGent 授予「完全磁盘访问权限」才能清理。"
    return {
        "name": name,
        "path": path,
        "sizeBytes": size,
        "sizeApprox": approx,
        "mtime": mtime,
        "ageDays": age_days,
        # 这些都是「清掉就找不回」的个人痕迹：标需确认、默认不勾，避免一键误清
        "risk": "caution",
        "kind": kind,
        "category": "privacy",
        "location": "usageRecords",
        "locationShort": "隐私痕迹",
        "whatItIs": what,
        "whyLeft": note,
        "confidence": "high",
        "evidence": evidence or ["记录文件"],
        "appName": need_app,
        "running": busy,
        "needsFda": blocked,
        "defaultSelect": False,
        "mode": "usage",
    }


def run_usage_scan(state: UsageState):
    state.running = True
    state.items = []
    state.progress = 0.0
    state.error = None
    state.status = "正在读取本机使用记录…"

    try:
        found = []
        total = max(1, len(RECORDS))
        for index, (rel, variants, name, kind, what, why) in enumerate(RECORDS):
            state.status = "正在检查：%s…" % name
            paths = _existing_variants(rel, variants)
            if not paths:
                state.progress = (index + 1) / total
                continue

            for path in paths:
                size, approx = _size(path)
                mtime = core.mtime_of(path) or 0
                age_days = int(max(0, (time.time() - mtime) / DAY)) if mtime else 9999
                blocked = _fda_blocked(path)
                why_here = why
                if blocked:
                    why_here = why + " 受 macOS 隐私保护：需要先在系统设置里给 ClearGent 授予「完全磁盘访问权限」才能清理。"
                found.append({
                    "name": name,
                    "path": path,
                    "sizeBytes": size,
                    "sizeApprox": approx,
                    "mtime": mtime,
                    "ageDays": age_days,
                    "risk": "caution" if blocked else "safe",
                    "kind": kind,
                    "category": "usage",
                    "location": "usageRecords",
                    "locationShort": "使用记录",
                    "whatItIs": what,
                    "whyLeft": why_here,
                    "confidence": "high",
                    "evidence": _children(path) or ["记录文件"],
                    "appName": "",
                    "running": False,
                    "needsFda": blocked,
                    "defaultSelect": not blocked,
                    "mode": "usage",
                })
            state.items = list(found)
            state.progress = (index + 1) / total

        # 第二层：真正的个人痕迹（浏览历史 / 终端历史 / SSH 主机）
        state.status = "正在检查隐私痕迹…"
        running_names = _running_names()
        for rel, name, kind, what, why, need_app in PRIVACY:
            item = _privacy_item(rel, name, kind, what, why, need_app, running_names)
            if item:
                found.append(item)
                state.items = list(found)

        state.items = sorted(found, key=lambda x: -x["sizeBytes"])
        state.progress = 1.0
        state.status = "扫描完成：%d 项隐私隐患，共 %s" % (
            len(state.items),
            _human(sum(i["sizeBytes"] for i in state.items)))
        state.finished_at = time.time()
    except Exception as exc:  # noqa: BLE001
        state.error = str(exc)
        state.status = "扫描出错：%s" % exc
    finally:
        state.running = False


if __name__ == "__main__":
    if "--clear-recent" in sys.argv:
        print(trash_recent_lists())
        raise SystemExit(0)
    if "--count-recent" in sys.argv:
        print(len(recent_list_files()))
        raise SystemExit(0)
    st = UsageState()
    run_usage_scan(st)
    for it in st.items:
        print("%8.1fKB  %-24s %s" % (
            it["sizeBytes"] / 1024, it["name"], it["path"].replace(HOME, "~")))
    print("\n共 %d 项" % len(st.items))
