"""应用卸载扫描。

只读：列出 /Applications 与 ~/Applications 里的应用，并为每个应用找到它在
~/Library 下的关联文件（缓存、日志、窗口状态、偏好设置、容器等）。

删除仍由原生外壳统一走废纸篓：一次卸载 = 应用本体 + 用户勾选的关联文件，
进入同一个 batch，可整体撤销。
"""

from __future__ import annotations

import concurrent.futures
import os
import plistlib
import time

import core

HOME = core.HOME
DAY = 86400
SIZE_CAP = 200_000
UNINSTALL_WORKERS = 4
RULES_VERSION = 1

APP_ROOTS = ["/Applications", os.path.join(HOME, "Applications")]
SELF_BID = "com.wilkins.agentclear"

# (相对路径, location key, 组名, 风险, 默认勾选, 是否去掉扩展名)
RESIDUAL_ROOTS = [
    ("Library/Caches", "uninstallCaches", "缓存", "safe", True, False),
    ("Library/Logs", "uninstallLogs", "日志", "safe", True, False),
    ("Library/Saved Application State", "uninstallState", "窗口状态", "safe", True, True),
    ("Library/HTTPStorages", "uninstallHttp", "网络存储", "safe", True, False),
    ("Library/WebKit", "uninstallWebkit", "网页数据", "safe", True, False),
    ("Library/Cookies", "uninstallCookies", "Cookie", "safe", True, True),
    ("Library/Preferences", "uninstallPrefs", "偏好设置", "safe", True, True),
    ("Library/LaunchAgents", "uninstallAgents", "开机启动项", "safe", True, True),
    ("Library/Application Scripts", "uninstallScripts", "应用脚本", "caution", False, False),
    ("Library/Application Support", "uninstallSupport", "支持数据", "caution", False, False),
    ("Library/Containers", "uninstallContainers", "沙盒容器", "caution", False, False),
    ("Library/Group Containers", "uninstallGroupContainers", "共享容器", "caution", False, False),
]

# 支持向下展开一层再匹配的根（厂商目录：Google/Chrome 这类）
NESTED_ROOTS = {"Library/Caches", "Library/Application Support", "Library/Group Containers"}

GROUP_INFO = {
    "uninstallCaches": (
        "缓存", "应用运行时生成的可再生成缓存文件。",
        "应用卸载后缓存不会再被使用，可以直接清理。"),
    "uninstallLogs": (
        "日志", "应用写下的运行日志与崩溃记录。",
        "卸载后不再需要，可以直接清理。"),
    "uninstallState": (
        "窗口状态", "记录窗口位置与会话，用于下次启动时还原。",
        "应用卸载后无用。"),
    "uninstallHttp": (
        "网络存储", "HTTP 缓存与 Cookie 数据库。",
        "属于网络临时数据，卸载后无用。"),
    "uninstallWebkit": (
        "网页数据", "应用内嵌网页的缓存与本地存储，可能包含网页登录态。",
        "应用卸载后这些登录态不再有用。"),
    "uninstallCookies": (
        "Cookie", "应用保存的 Cookie 文件。",
        "卸载后无用。"),
    "uninstallPrefs": (
        "偏好设置", "应用配置 plist（窗口位置、开关状态等），不含文档。",
        "卸载后无用；重新安装会回到默认设置。"),
    "uninstallAgents": (
        "开机启动项", "登录时自动运行该应用的配置文件。",
        "不删除的话，系统每次登录都会尝试加载一个已不存在的程序。"),
    "uninstallScripts": (
        "应用脚本", "应用注册的自动化脚本目录。",
        "可能仍被其他脚本引用，确认后再删。"),
    "uninstallSupport": (
        "支持数据", "应用的数据目录，可能包含离线数据库、聊天记录、插件或文档。",
        "不属于缓存：删掉后重新安装也无法恢复这些数据。"),
    "uninstallContainers": (
        "沙盒容器", "沙盒应用的容器，可能包含账号、文档与设置。",
        "删掉即永久失去容器内的数据。"),
    "uninstallGroupContainers": (
        "共享容器", "与其他应用共享数据的容器目录。",
        "可能仍被同厂商的其他应用使用，确认后再删。"),
}


def _human(n: int) -> str:
    v = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if v < 1024 or unit == "TB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f TB" % v


def _size_capped(path: str, cap: int = SIZE_CAP):
    """返回 (体积, 是否因文件数上限而截断)。"""
    try:
        st = os.lstat(path)
    except OSError:
        return 0, False
    if not os.path.isdir(path) or os.path.islink(path):
        return st.st_size, False
    total = 0
    count = 0
    for root, _dirs, files in os.walk(path, onerror=lambda e: None):
        for name in files:
            count += 1
            if count > cap:
                return total, True
            try:
                total += os.lstat(os.path.join(root, name)).st_size
            except OSError:
                pass
    return total, False


def _read_plist(path: str):
    try:
        with open(path, "rb") as fh:
            return plistlib.load(fh)
    except Exception:
        return {}


def _running_sets():
    raw_ids = os.environ.get("AGENTCLEAR_RUNNING_BUNDLE_IDS", "")
    raw_names = os.environ.get("AGENTCLEAR_RUNNING_NAMES", "")
    bids = {s.strip().lower() for s in raw_ids.split(",") if s.strip()}
    names = {s.strip().lower() for s in raw_names.split(",") if s.strip()}
    return bids, names


def _name_key(name: str) -> str:
    return " ".join(name.lower().split())


def _iter_app_paths(root: str, depth: int = 2):
    """在 root 下最多向下两层找 .app（/Applications 里常有厂商子目录）。"""
    if not os.path.isdir(root):
        return
    stack = [(root, 0)]
    while stack:
        cur, level = stack.pop()
        try:
            entries = sorted(os.listdir(cur))
        except OSError:
            continue
        for entry in entries:
            if entry.startswith("."):
                continue
            path = os.path.join(cur, entry)
            if entry.lower().endswith(".app"):
                yield path
                continue
            if level + 1 < depth and os.path.isdir(path) and not os.path.islink(path):
                stack.append((path, level + 1))


def _collect_apps(state):
    apps = []
    seen_paths = set()
    seen_bids = set()
    for root in APP_ROOTS:
        for path in _iter_app_paths(root):
            real = os.path.realpath(path)
            if real in seen_paths:
                continue
            info = _read_plist(os.path.join(path, "Contents", "Info.plist"))
            if not info:
                # Mac App Store 装的 iPhone / iPad 应用是「扁平包」：没有 Contents，
                # Info.plist 在包根；外层还套一层 Wrapper（包根只有 WrappedBundle 软链）。
                # 两条都试一遍，否则这类应用会被当成「读不出元信息」直接跳过。
                for cand in (os.path.join(path, "Info.plist"),
                             os.path.join(path, "WrappedBundle", "Info.plist")):
                    info = _read_plist(cand)
                    if info:
                        break
            if not info:
                continue
            bid = info.get("CFBundleIdentifier")
            bid = bid if isinstance(bid, str) else ""
            if bid and bid.lower() == SELF_BID:
                continue
            if bid and bid.lower() in seen_bids:
                continue
            display = (info.get("CFBundleDisplayName") or info.get("CFBundleName")
                       or os.path.splitext(os.path.basename(path))[0])
            if not isinstance(display, str) or not display:
                display = os.path.splitext(os.path.basename(path))[0]
            version = (info.get("CFBundleShortVersionString")
                       or info.get("CFBundleVersion") or "")
            if not isinstance(version, str):
                version = str(version)
            seen_paths.add(real)
            if bid:
                seen_bids.add(bid.lower())
            platforms = info.get("CFBundleSupportedPlatforms")
            ios = bool(isinstance(platforms, list) and platforms and
                       isinstance(platforms[0], str) and
                       platforms[0].lower() in ("iphoneos", "iphonesimulator"))
            apps.append({
                "path": path,
                "bid": bid,
                "ios": ios,
                # 部分应用把 Team ID 写进了 bundle id（5ZSL2CJU2T.com.dingtalk.mac），
                # 关联目录里通常不带前缀，匹配时用去掉 Team ID 的版本
                "matchBid": core._strip_container_prefix(bid).lower() if bid else "",
                "name": display.strip(),
                "nameKey": _name_key(display),
                "version": version,
                "system": bid.lower().startswith("com.apple."),
            })
    apps.sort(key=lambda a: a["name"].lower())
    return apps


def _entries_for_root(rel: str, strip_ext: bool):
    """列出一层（必要时两层）条目，返回 [(path, key, is_dir, nested)]。"""
    base = os.path.join(HOME, rel)
    try:
        names = sorted(os.listdir(base))
    except OSError:
        return []

    out = []
    for entry in names:
        if entry.startswith("."):
            continue
        path = os.path.join(base, entry)
        if os.path.islink(path):
            continue
        key = entry
        if strip_ext:
            for suffix in (".plist", ".savedState", ".binarycookies"):
                if key.endswith(suffix):
                    key = key[: -len(suffix)]
                    break
        key = core._strip_container_prefix(key)
        out.append((path, key.lower(), os.path.isdir(path), False))

        # 厂商目录向下展开一层：Application Support/Google/Chrome
        if rel in NESTED_ROOTS and os.path.isdir(path):
            try:
                children = sorted(os.listdir(path))
            except OSError:
                children = []
            for child in children:
                if child.startswith("."):
                    continue
                cpath = os.path.join(path, child)
                if os.path.islink(cpath):
                    continue
                ckey = core._strip_container_prefix(child)
                out.append((cpath, ckey.lower(), os.path.isdir(cpath), True))
    return out


def _match(key: str, app, nested: bool) -> int:
    """给 (目录名, 应用) 打分；0 表示不匹配。"""
    if not key:
        return 0
    bid = app["matchBid"]
    name_key = app["nameKey"]
    if bid:
        if key == bid:
            return 100
        if key.startswith(bid + "."):
            return 90
    if len(name_key) >= 3:
        if key == name_key:
            return 80
        if key.startswith(name_key + "."):
            return 70
    # 只对厂商嵌套目录放宽：Chrome 在 Application Support/Google/Chrome
    if nested and bid and len(key) >= 3 and bid.endswith("." + key):
        return 50
    return 0


def _claim_entries(apps):
    """把每个关联目录唯一归属到得分最高的应用，避免两个应用抢同一份数据。"""
    owner = {}
    for rel, _loc, _label, _risk, _default, strip_ext in RESIDUAL_ROOTS:
        for path, key, is_dir, nested in _entries_for_root(rel, strip_ext):
            if core._is_system(key) or core._is_system(os.path.basename(path)):
                continue
            best_score = 0
            best_index = -1
            for index, app in enumerate(apps):
                score = _match(key, app, nested)
                if score > best_score:
                    best_score = score
                    best_index = index
                elif score and score == best_score and best_index >= 0:
                    # 同分时优先更长的 bundle id（更具体）
                    if len(app["bid"]) > len(apps[best_index]["bid"]):
                        best_index = index
            if best_index >= 0:
                owner[path] = (best_index, rel)
    return owner


def _residual_item(path: str, rel: str):
    _rel, loc, label, risk, default, _strip = next(
        r for r in RESIDUAL_ROOTS if r[0] == rel)
    size, approx = _size_capped(path)
    mtime = core.mtime_of(path) or 0
    what, why = GROUP_INFO[loc][1], GROUP_INFO[loc][2]
    return {
        "name": os.path.basename(path),
        "path": path,
        "sizeBytes": size,
        "sizeApprox": approx,
        "mtime": mtime,
        "risk": risk,
        "category": "residual",
        "location": loc,
        "locationShort": label,
        "groupLabel": label,
        "whatItIs": what,
        "whyLeft": why,
        "defaultSelect": default,
        "mode": "uninstall",
    }


_RESIDUAL_ORDER = {r[1]: i for i, r in enumerate(RESIDUAL_ROOTS)}


def _app_item(app, residuals_source, bids, names):
    """统计单个应用的体积与关联文件，返回待排序的结果条目（线程安全：只读入参）。"""
    app_size, app_approx = _size_capped(app["path"])
    mtime = core.mtime_of(app["path"]) or 0
    age_days = int(max(0, (time.time() - mtime) / DAY)) if mtime else 9999

    residuals = []
    seen = set()
    for path, rel in residuals_source:
        if path in seen:
            continue
        seen.add(path)
        item = _residual_item(path, rel)
        residuals.append(item)

    residuals.sort(key=lambda r: (_RESIDUAL_ORDER.get(r["location"], 99),
                                  -r["sizeBytes"]))
    residual_bytes = sum(r["sizeBytes"] for r in residuals)
    default_bytes = sum(r["sizeBytes"] for r in residuals
                       if r["defaultSelect"])

    running = (app["bid"].lower() in bids) or (app["nameKey"] in names)
    system = app["system"]
    risk = "protected" if system else ("caution" if running else "safe")

    if system:
        what = "「%s」是 Apple 系统自带应用，ClearGent 不会卸载它。" % app["name"]
        why = "系统应用与 macOS 深度集成，删除会破坏系统功能。"
    else:
        what = "「%s」的应用包，版本 %s。" % (
            app["name"], app["version"] or "未知")
        if app["ios"]:
            what = ("「%s」是 Mac 上从 App Store 安装的 iPhone / iPad 应用，"
                    "版本 %s。它是扁平结构的「包裹式」应用包，"
                    "数据放在沙盒与共享容器里。" % (
                        app["name"], app["version"] or "未知"))
        why = ("卸载会把应用本体和下面勾选的关联文件一起移入废纸篓，"
               "可随时撤销。未勾选的数据（如支持数据、容器）会保留。")
        if running:
            why += " 该应用正在运行，卸载前 ClearGent 会先尝试正常退出它。"

    return {
        "id": app["path"],
        "name": app["name"],
        "path": app["path"],
        "bundleId": app["bid"],
        "version": app["version"],
        "sizeBytes": app_size,
        "sizeApprox": app_approx,
        "totalBytes": app_size + residual_bytes,
        "residualBytes": residual_bytes,
        "residualCount": len(residuals),
        "defaultResidualBytes": default_bytes,
        "residuals": residuals,
        "mtime": mtime,
        "ageDays": age_days,
        "risk": risk,
        "kind": "应用程序",
        "category": "app",
        "location": "applications",
        "locationShort": "应用程序",
        "whatItIs": what,
        "whyLeft": why,
        "confidence": "high",
        "evidence": [r["name"] for r in residuals[:8]] or ["没有找到关联文件"],
        "running": running,
        "defaultSelect": risk == "safe",
        "mode": "uninstall",
    }


class UninstallState:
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
            "mode": "uninstall",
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


def run_uninstall_scan(state: UninstallState):
    state.running = True
    state.items = []
    state.progress = 0.0
    state.error = None
    state.status = "正在读取已安装应用…"

    try:
        apps = _collect_apps(state)
        state.installed_count = len(apps)
        state.status = "已找到 %d 个应用，正在匹配关联文件…" % len(apps)

        owner = _claim_entries(apps)
        residual_by_app = {}
        for path, (index, rel) in owner.items():
            residual_by_app.setdefault(index, []).append((path, rel))

        bids, names = _running_sets()
        found = []
        total = max(1, len(apps))

        with concurrent.futures.ThreadPoolExecutor(
                max_workers=UNINSTALL_WORKERS,
                thread_name_prefix="uninstall") as pool:
            futures = {
                pool.submit(_app_item, app,
                            residual_by_app.get(index, []),
                            bids, names): (index, app)
                for index, app in enumerate(apps)
            }
            done = 0
            indexed = []
            for fut in concurrent.futures.as_completed(futures):
                index, app = futures[fut]
                done += 1
                try:
                    item = fut.result()
                except Exception:  # 单个应用统计失败不拖垮整轮
                    continue
                indexed.append((index, item))
                indexed.sort(key=lambda pair: (-pair[1]["totalBytes"], pair[0]))
                state.items = [it for _, it in indexed]
                state.progress = 0.05 + 0.9 * done / total
                state.status = "正在统计 %d/%d 个应用…" % (done, total)

        indexed.sort(key=lambda pair: (-pair[1]["totalBytes"], pair[0]))
        found = [it for _, it in indexed]
        state.items = found
        state.progress = 1.0
        total_size = sum(i["totalBytes"] for i in state.items)
        state.status = "扫描完成：%d 个应用，共占用 %s（含关联文件）" % (
            len(found), _human(total_size))
        state.finished_at = time.time()
    except Exception as exc:  # noqa: BLE001
        state.error = str(exc)
        state.status = "扫描出错：%s" % exc
    finally:
        state.running = False


if __name__ == "__main__":
    st = UninstallState()
    run_uninstall_scan(st)
    for it in st.items:
        print("%-6s %8.1fMB  %-30s %-34s %d 项关联" % (
            "系统" if it["risk"] == "protected" else (
                "运行" if it["running"] else "可卸"),
            it["totalBytes"] / 1048576, it["name"][:30], it["bundleId"][:34],
            it["residualCount"]))
    print("\n共 %d 项" % len(st.items))
