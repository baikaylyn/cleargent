"""缓存清理扫描。

和 core.py 的「孤儿残留」扫描是两条独立的流水线：
- 这里只处理已安装应用的可再生成缓存、用户日志与崩溃报告；
- 不碰账号数据、文档、聊天记录；
- 仍然只读扫描，删除由原生外壳统一走废纸篓。

判定规则参考 Pearcleaner / Mole / 腾讯柠檬 / BleachBit 的实际做法：
1. `~/Library/Caches/<app>` 是应用自己的缓存根，整体可再生；
2. Application Support 里的浏览器/Electron profile 只清叶子目录
   （Cache、Code Cache、GPUCache、Dawn*、GrShaderCache、CachedData），
   绝不递归整个 profile —— 那里混着 IndexedDB、Cookies、聊天库；
3. 应用在运行、或目录里存在 SingletonLock/lock 文件时，跳过并降级为需确认；
4. 默认勾选：安全项 + 未运行 + 单项 >= 10MB。
"""

from __future__ import annotations

import json
import os
import time
from typing import Optional

import core

HOME = core.HOME
DAY = 86400
MIN_CACHE_BYTES = 10 * 1024 * 1024      # 默认勾选门槛
MIN_LIST_CACHE = 1024 * 1024           # 小于 1MB 的缓存不展示
MIN_LIST_LOG = 100 * 1024              # 小于 100KB 的日志不展示
SIZE_CAP = 120_000                     # 单个目录最多统计这么多文件，避免卡住

# 规则版本：改了扫描规则就 +1，原生侧发现缓存版本不一致会重扫，
# 避免用户升级后还在看旧规则的列表。
RULES_VERSION = 3

WHITELIST_PATH = os.path.join(
    HOME, "Library/Application Support/ClearGent/whitelist.json")

# 纯再生数据的叶子目录：删掉只会让应用下次重新生成
SAFE_LEAVES = {
    "Cache", "Cache_Data", "CacheStorage", "Code Cache", "CachedData",
    "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
    "DawnWebGPU", "GrShaderCache", "ShaderCache", "CachedExtensions",
    "component_crx_cache", "AutofillAiModelCache",
}

# 可清但可能含未发送附件/离线数据，需要用户确认
CONFIRM_LEAVES = {"blob_storage"}

# 一旦命中就不进入任何递归：登录态、离线数据库、聊天记录、配置
FORBIDDEN_NAMES = {
    "IndexedDB", "Local Storage", "Session Storage", "Cookies",
    "Cookies-journal", "databases", "Local State", "Preferences",
    "Secure Preferences", "Login Data", "Login Data For Account",
    "WebStorage", "ScriptCache", "User", "globalStorage", "Bookmarks",
    "Network", "History", "Top Sites", "Favicons", "Extensions",
    "Extension State", "Extension Rules", "Sync Data", "Sessions",
}

# 系统缓存前缀，一律不碰
CACHE_SKIP_NAMES = {"metadata", "cloudkit", "familycircled", "com.apple"}

# 厂商目录 → (展示名, 应用在跑的判定用 bundle id)。
# 这些目录名匹配不到 bundle id，需要显式映射，避免整块跳过。
VENDOR_CACHE_PATHS = [
    ("Google/Chrome", "Chrome", "com.google.Chrome"),
    ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
    ("Trae CN", "Trae", "cn.trae.app"),
    ("Visual Studio Code", "Visual Studio Code", "com.microsoft.VSCode"),
    ("Homebrew", "Homebrew", ""),
    ("pip", "pip", ""),
]
# 注：Microsoft Edge-headless 的目录实际在 Application Support 而不是 ~/Library/Caches，
# 写在这张表里永远不命中，已移除；它由下面的 Application Support 通用叶子扫描覆盖。

# Application Support 下的 profile：只清这些叶子目录
PROFILE_RULES = [
    # (相对路径, 展示名, bundle id, 是否按 profile 子目录展开)
    ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac", True),
    ("Google/Chrome", "Chrome", "com.google.Chrome", True),
    ("BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser", True),
    ("Trae CN", "Trae", "cn.trae.app", False),
    ("Code", "Visual Studio Code", "com.microsoft.VSCode", False),
    ("Slack", "Slack", "com.tinyspeck.slackmacgap", False),
    ("discord", "Discord", "com.hnc.Discord", False),
    ("Feishu", "飞书", "com.bytedance.feishu", False),
    ("Lark", "飞书", "com.bytedance.feishu", False),
]

# 开发工具缓存：安全但会触发重新下载/构建
DEV_CACHES = [
    ("Library/Developer/Xcode/DerivedData", "Xcode 构建缓存", "safe"),
    ("Library/Developer/Xcode/iOS DeviceSupport", "iOS 设备支持文件", "safe"),
    ("Library/Developer/Xcode/Archives", "Xcode 归档", "caution"),
]

# ---------------------------------------------------------------- 隐藏目录与临时目录白名单
#
# 主目录下以 . 开头的缓存、以及系统临时目录里的安装包，之前完全扫不到。
# 只列明确认识的位置（白名单），不递归整棵隐藏目录树；默认不勾选（caution），
# 让用户自己确认。新增已知位置就往这张表里加一行。
HOME_HIDDEN_CACHES = [
    # (相对 $HOME 路径, 展示名, 风险)
    (".unicom_monitor/trash", "旧版构建回收站（WebGent）", "safe"),
    (".npm/_cacache", "npm 下载缓存", "safe"),
    (".gradle/caches", "Gradle 依赖缓存", "caution"),
    (".cache/babeldoc", "babeldoc 缓存", "safe"),
    (".cache/huggingface", "HuggingFace 模型缓存", "caution"),
    ("Library/Arduino15/staging", "Arduino 下载暂存", "safe"),
    ("Library/Arduino15/tmp", "Arduino 临时文件", "safe"),
]

# 系统临时目录里按前缀认的安装包/解包残渣（只在超过 1 天没动时列出）
TMP_PREFIXES = ("pip-unpack-", "pip-build-", "pip-install-", "com.microsoft.")
TMP_MIN_AGE_DAYS = 1

# Application Support 下的有界自动发现：
# 对已安装应用的数据目录向下最多走 3 层，只认已知可清叶子名与超大日志目录。
APP_SUPPORT_MAX_DEPTH = 3
APP_LOG_DIR_NAMES = {"log", "logs"}
APP_LOG_MIN_BYTES = 100 * 1024 * 1024


def _human(n: int) -> str:
    v = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if v < 1024 or unit == "TB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f TB" % v


def _size_capped(path: str, cap: int = SIZE_CAP):
    """返回 (体积, 是否因上限而截断)。目录要逐层走，attributes 只给目录自身大小。"""
    if not os.path.isdir(path):
        try:
            return core._file_size(path), False
        except OSError:
            return 0, False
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


def load_whitelist():
    try:
        with open(WHITELIST_PATH, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception:
        return []
    if not isinstance(data, list):
        return []
    return [p for p in data if isinstance(p, str) and p.strip()]


def _whitelisted(path: str, entries) -> bool:
    for p in entries:
        base = p.rstrip("/")
        if path == base or path.startswith(base + "/"):
            return True
    return False


def _running_sets():
    raw_ids = os.environ.get("AGENTCLEAR_RUNNING_BUNDLE_IDS", "")
    raw_names = os.environ.get("AGENTCLEAR_RUNNING_NAMES", "")
    bids = {s.strip().lower() for s in raw_ids.split(",") if s.strip()}
    names = {s.strip().lower() for s in raw_names.split(",") if s.strip()}
    return bids, names


def _is_running(ident: str, app: Optional[str], installed: core.InstalledApps,
                bids, names) -> bool:
    low = (ident or "").lower()
    app_low = (app or "").lower()
    if low and (low in bids or app_low in names):
        return True
    for bid in bids:
        if low == bid or low.startswith(bid + ".") or bid.startswith(low + "."):
            return True
    mapped = installed.display_for(ident) if ident else None
    if mapped and mapped.lower() in names:
        return True
    return False


def _has_lock(path: str) -> bool:
    """Chromium/Electron 用 SingletonLock 标记实例，存在即说明可能仍在跑。"""
    try:
        names = os.listdir(path)
    except OSError:
        return False
    for n in names:
        if n in ("SingletonLock", "SingletonSocket", "lockfile", "LOCK"):
            return True
        if n.endswith(".lock") and not n.startswith("."):
            return True
    return False


def _children_preview(path: str, limit: int = 4):
    try:
        names = sorted(os.listdir(path))
    except OSError:
        return []
    names = [n for n in names if not n.startswith(".")]
    out = names[:limit]
    if len(names) > limit:
        out.append("等 %d 项" % len(names))
    return out


def _make_item(name, path, category, kind, location, location_short,
               app, ident, installed, bids, names, risk_hint="safe",
               what_hint=None, why_hint=None):
    size, approx = _size_capped(path)
    mtime = core.mtime_of(path) or 0
    age_days = int(max(0, (time.time() - mtime) / DAY)) if mtime else 9999
    running = _is_running(ident, app, installed, bids, names) or _has_lock(path)

    risk = "caution" if (running or risk_hint == "caution") else "safe"
    if category == "log":
        default = (risk == "safe" and not running and age_days >= 7
                   and size >= MIN_LIST_LOG)
    else:
        default = risk == "safe" and not running and size >= MIN_CACHE_BYTES

    shown_app = app or ident
    if what_hint:
        what = what_hint
    elif category == "cache":
        what = ("这是「%s」的可再生成缓存（%s），存放图片、网页资源、"
                "编译产物等临时数据。" % (shown_app, kind))
    else:
        what = ("这是「%s」写入的%s，用于排查问题或记录崩溃现场。"
                % (shown_app, kind))

    if why_hint:
        why = why_hint
    elif category == "cache":
        why = ("删除后应用会在下次使用时重新生成，不会删除账号、设置、"
               "聊天记录或文档；首次打开可能慢 1–3 秒。")
    else:
        why = "删除不影响应用功能；如果近期需要反馈问题，建议先保留。"

    if running:
        why += " 该应用当前可能仍在运行（或被后台进程占用），建议退出后再清理。"

    return {
        "name": name,
        "path": path,
        "sizeBytes": size,
        "sizeApprox": approx,
        "mtime": mtime,
        "risk": risk,
        "kind": kind,
        "category": category,
        "location": location,
        "locationShort": location_short,
        "whatItIs": what,
        "whyLeft": why,
        "confidence": "high",
        "evidence": _children_preview(path),
        "appName": app or "",
        "running": running,
        "ageDays": age_days,
        "defaultSelect": default,
        "mode": "junk",
    }


class JunkState:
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
            "mode": "junk",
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


def _add(state, item, found, min_size):
    if item["sizeBytes"] < min_size:
        return
    # 同一路径可能被多条规则命中（如 PROFILE_RULES 与通用叶子扫描），只保留先到的一条
    if any(f.get("path") == item.get("path") for f in found):
        return
    found.append(item)
    state.items = sorted(found, key=lambda x: -x["sizeBytes"])


def _scan_cache_roots(state, installed, bids, names, whitelist, found):
    """~/Library/Caches：应用自己的缓存根 + 厂商目录，整体可再生。"""
    base = os.path.join(HOME, "Library/Caches")

    # 先处理显式映射的厂商目录（Google/Chrome 这类嵌套路径）
    vendor_first = {rel.split("/")[0] for rel, _, _ in VENDOR_CACHE_PATHS}
    for rel, app, ident in VENDOR_CACHE_PATHS:
        path = os.path.join(base, rel)
        if not os.path.isdir(path) or os.path.islink(path):
            continue
        if _whitelisted(path, whitelist):
            continue
        state.status = "正在检查缓存：%s…" % rel
        _add(state, _make_item(rel, path, "cache", "应用缓存", "junkCaches",
                               "应用缓存", app, ident or rel, installed,
                               bids, names), found, MIN_LIST_CACHE)

    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return
    total = max(1, len(entries))
    for index, entry in enumerate(entries):
        path = os.path.join(base, entry)
        if entry.startswith(".") or os.path.islink(path) or not os.path.isdir(path):
            continue
        if entry.lower() in CACHE_SKIP_NAMES or core._is_system(entry):
            continue
        if _whitelisted(path, whitelist) or entry in vendor_first:
            continue

        state.status = "正在检查缓存：%s…" % entry
        if _known_bundle_dir(entry, installed):
            app = installed.display_for(entry) or entry
            _add(state, _make_item(entry, path, "cache", "应用缓存", "junkCaches",
                                   "应用缓存", app, entry, installed, bids, names),
                 found, MIN_LIST_CACHE)
        state.progress = 0.05 + 0.35 * (index + 1) / total


def _known_bundle_dir(entry: str, installed: core.InstalledApps) -> bool:
    low = entry.lower()
    if low in installed.bundle_ids:
        return True
    if any(low.startswith(bid + ".") for bid in installed.bundle_ids):
        return True
    # 目录名是产品名、bundle id 却是另一套的情况（如 DoubaoWork ↔ com.work.pc.doubao）
    if installed.display_for(entry):
        return True
    return False


def _scan_profiles(state, installed, bids, names, whitelist, found):
    """Application Support 里的浏览器/Electron profile：只清叶子目录。"""
    support = os.path.join(HOME, "Library/Application Support")
    total = len(PROFILE_RULES) or 1
    for index, (rel, app, ident, expand) in enumerate(PROFILE_RULES):
        root = os.path.join(support, rel)
        if not os.path.isdir(root) or _whitelisted(root, whitelist):
            continue
        state.status = "正在检查 %s 的缓存子目录…" % app

        roots = [root]
        if expand:
            try:
                subs = sorted(os.listdir(root))
            except OSError:
                subs = []
            roots = [os.path.join(root, s) for s in subs
                     if s == "Default" or s.startswith("Profile")]
            if not roots:
                roots = [root]

        for profile in roots:
            if not os.path.isdir(profile):
                continue
            for leaf in sorted(SAFE_LEAVES | CONFIRM_LEAVES):
                path = os.path.join(profile, leaf)
                if not os.path.isdir(path) or os.path.islink(path):
                    continue
                if _whitelisted(path, whitelist):
                    continue
                # Service Worker 只允许 CacheStorage 叶子，绝不整目录
                risk = "caution" if leaf in CONFIRM_LEAVES else "safe"
                kind = "网页缓存" if leaf in (
                    "Cache", "Cache_Data", "Code Cache", "GPUCache",
                    "CachedData") else "临时缓存"
                label = "%s · %s" % (os.path.basename(profile), leaf)
                item = _make_item(label, path, "cache", kind, "junkProfiles",
                                  "应用缓存", app, ident, installed, bids,
                                  names, risk_hint=risk)
                _add(state, item, found, MIN_LIST_CACHE)

            # Service Worker 整目录含 ScriptCache/Database，只清 CacheStorage 叶子
            sw = os.path.join(profile, "Service Worker", "CacheStorage")
            if os.path.isdir(sw) and not os.path.islink(sw) \
                    and not _whitelisted(sw, whitelist):
                item = _make_item("%s · CacheStorage" % os.path.basename(profile),
                                  sw, "cache", "网页离线缓存", "junkProfiles",
                                  "应用缓存", app, ident, installed, bids, names,
                                  risk_hint="caution")
                item["whyLeft"] = ("这里是 PWA/扩展的离线缓存，删除后需要联网重新下载；"
                                   "不会影响登录态。")
                _add(state, item, found, MIN_LIST_CACHE)
        state.progress = 0.40 + 0.30 * (index + 1) / total


def _scan_dev(state, installed, bids, names, whitelist, found):
    total = len(DEV_CACHES) or 1
    for index, (rel, kind, risk) in enumerate(DEV_CACHES):
        path = os.path.join(HOME, rel)
        if not os.path.isdir(path) or os.path.islink(path):
            continue
        if _whitelisted(path, whitelist):
            continue
        state.status = "正在检查 %s…" % kind
        item = _make_item(os.path.basename(path), path, "cache", kind,
                          "junkDev", "开发缓存", "Xcode", "com.apple.dt.Xcode",
                          installed, bids, names, risk_hint=risk)
        if risk == "caution":
            item["whyLeft"] = ("归档含调试符号（dSYM），删掉后历史版本的崩溃报告"
                               "无法还原符号；确认不再排查旧版本问题时再清理。")
        _add(state, item, found, MIN_LIST_CACHE)
        state.progress = 0.70 + 0.10 * (index + 1) / total


def _scan_logs(state, installed, bids, names, whitelist, found):
    base = os.path.join(HOME, "Library/Logs")
    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return
    total = max(1, len(entries))
    for index, entry in enumerate(entries):
        if entry.startswith(".") or entry == "DiagnosticReports":
            continue
        path = os.path.join(base, entry)
        if os.path.islink(path):
            continue
        if core._is_system(entry) or _whitelisted(path, whitelist):
            continue
        app = installed.display_for(entry) or os.path.splitext(entry)[0]
        item = _make_item(entry, path, "log", "应用日志", "junkLogs", "日志",
                          app, entry, installed, bids, names)
        _add(state, item, found, MIN_LIST_LOG)
        state.status = "正在检查日志：%s…" % entry
        state.progress = 0.80 + 0.10 * (index + 1) / total


def _scan_crashes(state, installed, bids, names, whitelist, found):
    base = os.path.join(HOME, "Library/Logs/DiagnosticReports")
    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return
    total = max(1, len(entries))
    for index, entry in enumerate(entries):
        if entry.startswith("."):
            continue
        path = os.path.join(base, entry)
        if os.path.islink(path) or _whitelisted(path, whitelist):
            continue
        app = installed.display_for(entry) or entry
        item = _make_item(entry, path, "crash", "崩溃报告", "junkCrashes",
                          "崩溃报告", app, entry, installed, bids, names)
        _add(state, item, found, MIN_LIST_LOG)
        state.status = "正在检查崩溃报告…"
        state.progress = 0.90 + 0.10 * (index + 1) / total


def _walk_app_leaves(state, path, label, depth, app, ident, installed, bids, names,
                     whitelist, found):
    """在某个应用的数据目录里有界递归，只收已知可清叶子与超大日志目录。"""
    try:
        children = sorted(os.listdir(path))
    except OSError:
        return
    for child in children:
        if child.startswith(".") or child in FORBIDDEN_NAMES:
            continue
        cpath = os.path.join(path, child)
        if os.path.islink(cpath) or not os.path.isdir(cpath):
            continue
        if _whitelisted(cpath, whitelist):
            continue
        low = child.lower()
        if child in SAFE_LEAVES or child in CONFIRM_LEAVES:
            risk = "caution" if child in CONFIRM_LEAVES else "safe"
            item = _make_item("%s · %s" % (label, child), cpath, "cache",
                              "应用缓存", "junkAppSupport", "应用数据",
                              app, ident, installed, bids, names, risk_hint=risk)
            _add(state, item, found, MIN_LIST_CACHE)
            continue
        if low in APP_LOG_DIR_NAMES and depth <= 2:
            size, _approx = _size_capped(cpath)
            if size >= APP_LOG_MIN_BYTES:
                item = _make_item("%s · %s" % (label, child), cpath, "log",
                                  "应用日志", "junkAppSupport", "应用数据",
                                  app, ident, installed, bids, names,
                                  risk_hint="caution")
                item["whyLeft"] = (
                    "这是「%s」写在支持数据目录里的运行日志（%s）。删掉不影响功能，"
                    "但排查问题时可能还要用；不默认勾选。" % (app, _human(size)))
                _add(state, item, found, MIN_LIST_CACHE)
            continue
        if depth < APP_SUPPORT_MAX_DEPTH:
            _walk_app_leaves(state, cpath, label, depth + 1, app, ident,
                             installed, bids, names, whitelist, found)


def _scan_app_support_leaves(state, installed, bids, names, whitelist, found):
    """Application Support：已安装应用的数据目录里，自动发现可清缓存叶子与超大日志目录。

    之前只硬编码了 9 条 PROFILE_RULES，豆包 / 微信开发者工具这类应用的内置缓存
    完全扫不到。这里改成按已安装应用自动发现：只认已知叶子名，深度 ≤ 3，
    不跟随软链，FORBIDDEN_NAMES 一律跳过（登录态、数据库、聊天记录不动）。
    """
    support = os.path.join(HOME, "Library/Application Support")
    try:
        entries = sorted(os.listdir(support))
    except OSError:
        return
    total = max(1, len(entries))
    for index, entry in enumerate(entries):
        if entry.startswith(".") or entry.lower() in CACHE_SKIP_NAMES \
                or core._is_system(entry):
            continue
        root = os.path.join(support, entry)
        if os.path.islink(root) or not os.path.isdir(root):
            continue
        if _whitelisted(root, whitelist):
            continue
        if not _known_bundle_dir(entry, installed):
            continue
        app = installed.display_for(entry) or entry
        state.status = "正在检查 %s 的应用数据…" % app
        _walk_app_leaves(state, root, entry, 1, app, entry, installed, bids,
                         names, whitelist, found)
        state.progress = 0.70 + 0.10 * (index + 1) / total


def _scan_home_hidden(state, installed, bids, names, whitelist, found):
    """主目录下已知的隐藏缓存/回收站位置（白名单，不递归整棵隐藏目录树）。"""
    for rel, label, risk in HOME_HIDDEN_CACHES:
        path = os.path.join(HOME, rel)
        if os.path.islink(path) or not os.path.isdir(path):
            continue
        if _whitelisted(path, whitelist):
            continue
        state.status = "正在检查 %s…" % label
        item = _make_item(label, path, "cache", "隐藏目录缓存", "junkHidden",
                          "隐藏目录", label, os.path.basename(path),
                          installed, bids, names, risk_hint=risk)
        item["whyLeft"] = (
            "这是位于隐藏目录的已知可清位置（~/%s）。删除后相关工具会在下次使用时"
            "重新生成或重新下载，不会动到项目源码与文档。" % rel)
        _add(state, item, found, MIN_LIST_CACHE)


def _scan_tmp(state, installed, bids, names, whitelist, found):
    """系统临时目录里的旧安装包/解包残渣（只认前缀，且超过 1 天未修改）。"""
    tmp = os.environ.get("TMPDIR") or "/tmp"
    try:
        entries = sorted(os.listdir(tmp))
    except OSError:
        return
    now = time.time()
    for entry in entries:
        if not entry.startswith(TMP_PREFIXES):
            continue
        path = os.path.join(tmp, entry)
        if os.path.islink(path) or not os.path.isdir(path):
            continue
        if _whitelisted(path, whitelist):
            continue
        try:
            mtime = os.stat(path).st_mtime
        except OSError:
            continue
        if now - mtime < TMP_MIN_AGE_DAYS * DAY:
            continue
        state.status = "正在检查临时目录：%s…" % entry
        item = _make_item(entry, path, "cache", "临时文件", "junkTmp",
                          "临时目录", entry, entry, installed, bids, names,
                          risk_hint="caution")
        item["whyLeft"] = (
            "系统临时目录里的旧安装包或解包残渣，已超过 1 天没有改动。"
            "删除后不会影响任何已安装应用；不默认勾选。")
        _add(state, item, found, MIN_LIST_CACHE)


def run_junk_scan(state: JunkState):
    state.running = True
    state.items = []
    state.progress = 0.0
    state.error = None
    state.status = "正在读取已安装应用…"

    try:
        installed = core.InstalledApps()
        state.installed_count = len(installed.bundle_ids)
        bids, names = _running_sets()
        whitelist = load_whitelist()
        found = []

        state.status = "已找到 %d 个应用，开始扫描缓存…" % state.installed_count
        _scan_cache_roots(state, installed, bids, names, whitelist, found)
        _scan_profiles(state, installed, bids, names, whitelist, found)
        _scan_dev(state, installed, bids, names, whitelist, found)
        _scan_logs(state, installed, bids, names, whitelist, found)
        _scan_crashes(state, installed, bids, names, whitelist, found)
        _scan_app_support_leaves(state, installed, bids, names, whitelist, found)
        _scan_home_hidden(state, installed, bids, names, whitelist, found)
        _scan_tmp(state, installed, bids, names, whitelist, found)

        state.items = sorted(found, key=lambda x: -x["sizeBytes"])
        state.progress = 1.0
        total_size = sum(i["sizeBytes"] for i in state.items)
        # 这里报「安全项」的总量，而不是只报保守默认勾选那部分：
        # 否则刚生成的日志一项都没预勾时，会显示「可一键清理 0 B」，
        # 但列表里明明有一堆可清的，看着像什么都没扫到。
        safe_size = sum(i["sizeBytes"] for i in state.items if i["risk"] == "safe")
        state.status = "扫描完成：%d 项，安全项 %s / 共 %s" % (
            len(state.items), _human(safe_size), _human(total_size))
        state.finished_at = time.time()
    except Exception as exc:  # noqa: BLE001
        state.error = str(exc)
        state.status = "扫描出错：%s" % exc
    finally:
        state.running = False


if __name__ == "__main__":
    st = JunkState()
    run_junk_scan(st)
    for it in st.items:
        print("%-8s %-8s %8.1fMB  %-38s %s" % (
            it["risk"], "✓" if it["defaultSelect"] else " ",
            it["sizeBytes"] / 1048576, it["name"], it["path"]))
    print("\n共 %d 项" % len(st.items))
