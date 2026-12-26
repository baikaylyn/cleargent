"""大文件扫描。

定位不是「帮你决定删什么」，而是「先把占地方的东西找出来」：
按体积从大到小列出 $HOME 里 ≥ 200MB 的文件与资源包，标明位置、类型、
最后修改时间，再由用户逐个确认。

安全边界：
- 只读扫描，不做任何删除；
- 不进入隐藏目录（.ssh、.gnupg、.git 这类一律跳过，既不列表也不统计）；
- 不进入 node_modules / 虚拟环境这类碎文件堆，避免扫描被拖住；
- 删除仍由原生外壳执行，进废纸篓，可撤销。
"""

from __future__ import annotations

import concurrent.futures
import glob
import hashlib
import os
import plistlib
import re
import stat
import threading
import time

import core
import backup

HOME = core.HOME

# 顶层目录并发数（os.scandir 是 I/O 型，4 路足够；再高在 SSD 上收益有限）
WALK_WORKERS = 4
# 并行 walk 共同写入 found / state.items，统一加锁
_LOCK = threading.RLock()

MIN_SIZE = 200 * 1024 * 1024        # 200MB 以下不进大文件列表
MAX_ITEMS = 200                      # 只留最大的 200 个，列表才有意义
MAX_SECONDS = 150                    # 到点就收工，宁可少列也不让界面一直转
RULES_VERSION = 3

# 碎文件堆：进了只会拖慢扫描，且它们该由「缓存」模式处理
PRUNE_NAMES = {
    "node_modules", "__pycache__", ".venv", "venv", "env",
    ".git", ".svn", ".hg", ".Trash", ".Trashes",
    ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100",
    "Photos Library.photoslibrary/incomplete",
}

# 主目录顶层允许参与统计的隐藏目录里，这些一律跳过（系统/隐私/版本库）
HIDDEN_SKIP_TOP = {
    ".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd",
    ".DocumentRevisions-V100", ".TemporaryItems", ".ssh", ".gnupg", ".git",
}

# 目录汇总门槛：没有 ≥200MB 的单文件、但整个目录 ≥400MB 时，按目录汇总列出
DIR_MIN_SIZE = 400 * 1024 * 1024

# 已知复合应用数据目录：按子目录拆开，并且给每个子项标注备份/保留状态
COMPOSITE_HIDDEN = {
    ".workbuddy": {"appName": "WorkBuddy"},
    ".workbuddy-ai": {"appName": "WorkBuddy AI"},
}
COMPOSITE_CHILD_MIN = 10 * 1024 * 1024       # 可再生子项 10MB 以上就单独列
COMPOSITE_KEEP_MIN = 50 * 1024 * 1024        # 保留/数据类子项 50MB 以上才列，避免碎片刷屏

# 资源包：当成一个整体算体积，不列里面的散文件
ATOMIC_SUFFIXES = (
    ".photoslibrary", ".musiclibrary", ".tvlibrary", ".imovielibrary",
    ".app", ".framework", ".bundle", ".vmwarevm", ".sparsebundle",
    ".logicx", ".band", ".fcpbundle",
)

KIND_BY_EXT = {
    "video": ("mp4 mov mkv avi m4v wmv flv webm ts m2ts", "视频"),
    "image": ("dmg iso img toast sparseimage", "磁盘映像 / 安装包"),
    "archive": ("zip rar 7z tar gz bz2 xz tgz", "压缩包"),
    "vm": ("qcow2 vmdk vdi raw ova", "虚拟机磁盘"),
    "db": ("sqlite sqlite3 db realm", "数据库"),
    "audio": ("wav aiff flac mp3 m4a", "音频"),
    "doc": ("pdf pptx key pages", "文档"),
}

# 常用目录：只扫用户真正会放东西的几处，速度大约是全盘的 1/6
QUICK_ROOTS = ("Downloads", "Movies", "Documents", "Desktop", "Pictures")

TOP_LABELS = {
    "Desktop": "桌面", "Documents": "文稿", "Downloads": "下载",
    "Movies": "影片", "Music": "音乐", "Pictures": "图片",
    "Public": "公共", "Library": "资源库", "Applications": "应用程序",
}


def _human(n: int) -> str:
    v = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if v < 1024 or unit == "TB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f TB" % v


def _kind_of(path: str) -> str:
    ext = os.path.splitext(path)[1].lower().lstrip(".")
    for _key, (exts, label) in KIND_BY_EXT.items():
        if ext in exts.split():
            return label
    if os.path.isdir(path):
        return "应用 / 资源包"
    if ext in ("", "bin", "dat", "pak", "cache"):
        return "数据文件"
    return "其他文件"


def _dir_size(path: str, cap: int = 200000):
    """目录体积；超过 cap 个文件就截断，返回 (体积, 是否截断)。"""
    total = 0
    count = 0
    for root, dirs, files in os.walk(path, onerror=lambda e: None):
        if count > cap:
            return total, True
        for name in files:
            count += 1
            try:
                total += os.lstat(os.path.join(root, name)).st_size
            except OSError:
                pass
    return total, False


class LargeState:
    def __init__(self):
        self.items = []
        self.running = False
        self.status = "准备就绪"
        self.progress = 0.0
        self.installed_count = 0
        self.finished_at = None
        self.error = None
        self.scanned_dirs = 0
        self._pending_sessions = []

    def snapshot(self):
        return {
            "mode": "large",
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


def _make_item(path: str, size: int, approx: bool, scanned_dirs: int):
    rel = os.path.relpath(path, HOME)
    top = rel.split(os.sep)[0]
    loc_short = TOP_LABELS.get(top, top)
    try:
        st = os.lstat(path)
        mtime = st.st_mtime
    except OSError:
        mtime = time.time()
    age_days = int(max(0, (time.time() - mtime) // 86400))
    kind = _kind_of(path)
    when = time.strftime("%Y-%m-%d", time.localtime(mtime))
    what = ("这是 %s 的%s，位于「%s」，最后修改于 %s。"
            % (_human(size), kind, loc_short, when))
    why = ("大文件不会自动判断用途：可能是要留着的素材，也可能是忘了删的安装包或录像。"
           "勾选后删除会进废纸篓，随时可以恢复；确认不再需要再动手。")
    return {
        "name": rel,
        "path": path,
        "sizeBytes": size,
        "sizeApprox": approx,
        "category": "large",
        "mode": "large",
        "kind": kind,
        "risk": "caution",
        "defaultSelect": False,
        "mtime": mtime,
        "ageDays": age_days,
        "location": top,
        "locationShort": loc_short,
        "appName": "",
        "running": False,
        "confidence": "high",
        "backupState": "unverified",
        "evidence": ["%s · %s" % (_human(size), kind), rel],
        "whatItIs": what,
        "whyLeft": why,
    }


def _add(state, found, path, size, approx):
    if size < MIN_SIZE:
        return
    item = _make_item(path, size, approx, state.scanned_dirs)
    with _LOCK:
        found.append(item)
        if len(found) > MAX_ITEMS * 2:
            found.sort(key=lambda x: -x["sizeBytes"])
            del found[MAX_ITEMS:]
        state.items = sorted(found, key=lambda x: -x["sizeBytes"])[:MAX_ITEMS]


def _add_dir(state, found, path, size, approx, kind="目录（多小文件）"):
    """把一整个目录当一条列出（里面没有 ≥200MB 的单文件，但小文件加起来很大）。"""
    if size < DIR_MIN_SIZE:
        return
    item = _make_item(path, size, approx, state.scanned_dirs)
    item["kind"] = kind
    if kind == "隐藏目录（占用）":
        item["whatItIs"] = ("这是主目录下的隐藏目录，整体占用 %s，位于「%s」。"
                            "隐藏目录不在常规清理范围里，这里只把它的大小摆出来。"
                            % (_human(size), item["locationShort"]))
        item["whyLeft"] = ("可能是开发工具、运行时或应用的数据目录。删除会整个目录进废纸篓、"
                           "可恢复，但可能影响依赖它的工具或丢失数据；确认不是自己在用的目录再动手。")
    else:
        item["whatItIs"] = ("这是一个目录的汇总体积：里面没有 ≥%s 的单个文件，但小文件加起来 %s，"
                            "位于「%s」。" % (_human(MIN_SIZE), _human(size), item["locationShort"]))
        item["whyLeft"] = ("大文件模式按体积找占地方的东西：这种目录通常是一堆小文件堆出来的。"
                           "删除会整个目录进废纸篓、可恢复；确认不是应用数据或项目源码再动手。")
    item["evidence"] = ["%s · 目录汇总" % _human(size), item["name"]]
    with _LOCK:
        found.append(item)
        if len(found) > MAX_ITEMS * 2:
            found.sort(key=lambda x: -x["sizeBytes"])
            del found[MAX_ITEMS:]
        state.items = sorted(found, key=lambda x: -x["sizeBytes"])[:MAX_ITEMS]



WORKBUDDY_REGENERABLE = {
    "logs": "日志",
    "cache": "缓存",
    "clipboard-images": "剪贴板图片",
    "connectors-marketplace-sources": "连接器源码缓存（可重新下载）",
}
WORKBUDDY_REQUIRED = {
    "binaries": "运行时环境",
    "app": "应用运行数据",
    "remote": "远程运行组件",
    "remote-package": "远程组件包",
}
WORKBUDDY_APPDATA = {
    "projects": "会话与项目记录",
    "blobs": "文件内容库",
    "file-history": "文件修改历史",
    "plugins": "插件与缓存",
    "storage": "本地存储",
    "audit-log": "审计日志",
    "editor-sdk-backup": "编辑器 SDK 备份",
    "changes-detail": "修改详情缓存",
    "file-tree-manifests": "文件树索引",
    "ima-file-viewer": "文件查看器数据",
    "tencent-docx": "文档组件数据",
    "external-packages": "外部包",
    "extensions": "扩展",
}


def _custom_item(path, display_name, size, mtime, kind, risk, backup_state,
                 app_name, loc_short, what, why, evidence=None, extra=None):
    try:
        age_days = int(max(0, (time.time() - mtime) // 86400))
    except Exception:
        age_days = 0
    item = {
        "name": display_name,
        "path": path,
        "sizeBytes": int(size),
        "sizeApprox": False,
        "category": "large",
        "mode": "large",
        "kind": kind,
        "risk": risk,
        "defaultSelect": False,
        "mtime": mtime,
        "ageDays": age_days,
        "location": loc_short,
        "locationShort": loc_short,
        "appName": app_name,
        "running": False,
        "confidence": "high",
        "backupState": backup_state,
        "evidence": evidence or ["%s · %s" % (_human(size), kind), display_name],
        "whatItIs": what,
        "whyLeft": why,
    }
    if extra:
        item.update(extra)
    return item


def _workbuddy_child_item(root_rel, child_path, child_name, size, mtime, app_name):
    rel_display = "%s/%s" % (root_rel, child_name)
    if child_name in WORKBUDDY_REGENERABLE:
        kind = WORKBUDDY_REGENERABLE[child_name]
        what = ("这是 %s 的%s，位于 %s，占用 %s。属于可再生数据，不需要额外备份。"
                % (app_name, kind, rel_display, _human(size)))
        why = ("删掉后 %s 会重新生成或重新下载，不影响项目文件；删除会进废纸篓，"
               "随时可以恢复。" % app_name)
        return _custom_item(child_path, rel_display, size, mtime, kind, "safe",
                            "regenerable", app_name, root_rel, what, why,
                            ["%s · 可再生" % _human(size), rel_display],
                            {"backupSummary": "可再生数据：无需备份，删掉后会重新生成或重新下载"})
    if child_name in WORKBUDDY_REQUIRED:
        kind = WORKBUDDY_REQUIRED[child_name]
        what = ("这是 %s 的%s，位于 %s，占用 %s。属于应用运行必需的数据。"
                % (app_name, kind, rel_display, _human(size)))
        why = ("删掉后 %s 可能需要重新安装或重新登录，默认锁定保留；"
               "解锁后删除仍会进废纸篓，可恢复。" % app_name)
        return _custom_item(child_path, rel_display, size, mtime, kind, "protected",
                            "required", app_name, root_rel, what, why,
                            ["%s · 运行必需" % _human(size), rel_display],
                            {"backupSummary": "运行必需：不建议清理，默认锁定"})
    kind = WORKBUDDY_APPDATA.get(child_name, "应用数据")
    what = ("这是 %s 的%s，位于 %s，占用 %s。属于应用数据或回退历史。"
            % (app_name, kind, rel_display, _human(size)))
    why = ("删掉可能丢失会话记录、文件历史或插件配置，默认锁定保留；"
           "确认不再需要时可解锁，删除会进废纸篓，可恢复。")
    return _custom_item(child_path, rel_display, size, mtime, kind, "protected",
                        "appdata", app_name, root_rel, what, why,
                        ["%s · 应用数据" % _human(size), rel_display],
                        {"backupSummary": "应用数据：保留才能继续查看历史/回退，默认锁定"})


def _collect_package_candidates(sessions_path):
    """收集 sessions 下所有安装包快照。

    兼容两种布局：
    - 现行：sessions/<id>/modify_backup_v2/commits/<n>/snapshots/<n>.<d|m>.<hash>.<原名>
    - 旧版：sessions/<id>/modify_backup/<n>.<d|m>.<hash>.<原名>
    只认快照命名（正则）且 skips 隐藏目录（如 .modify_backup_meta 元数据），
    不会把当前目录里的普通安装包误当快照。
    """
    out = []
    for dirpath, dirnames, filenames in os.walk(sessions_path):
        dirnames[:] = [d for d in dirnames if not d.startswith(".")]
        for name in filenames:
            if not backup.is_package_snapshot(name):
                continue
            if not backup.SNAPSHOT_RE.match(name):
                continue
            path = os.path.join(dirpath, name)
            try:
                st = os.lstat(path)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode):
                continue
            out.append({
                "path": path,
                "originalName": backup.snapshot_original_name(name),
                "size": int(st.st_size),
                "mtime": float(st.st_mtime),
            })
    out.sort(key=lambda x: x["path"])
    return out


def _add_composite_hidden(state, found, path, app_name):
    """把已知应用数据目录拆成子项；返回该目录总体积。"""
    root_rel = os.path.relpath(path, HOME)
    local = []
    pending = []
    total = 0
    try:
        entries = list(os.scandir(path))
    except OSError:
        return 0

    def add_child(child_path, child_name, size, mtime, parent_rel):
        if size >= COMPOSITE_CHILD_MIN and child_name in WORKBUDDY_REGENERABLE:
            local.append(_workbuddy_child_item(parent_rel, child_path, child_name,
                                               size, mtime, app_name))
        elif size >= COMPOSITE_KEEP_MIN:
            local.append(_workbuddy_child_item(parent_rel, child_path, child_name,
                                               size, mtime, app_name))

    for entry in entries:
        if entry.name.startswith("."):
            try:
                if entry.is_file(follow_symlinks=False):
                    total += entry.stat(follow_symlinks=False).st_size
            except OSError:
                pass
            continue
        try:
            if entry.is_symlink():
                continue
            is_dir = entry.is_dir(follow_symlinks=False)
        except OSError:
            continue
        if not is_dir:
            try:
                st = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            total += int(st.st_size)
            if st.st_size >= MIN_SIZE:
                local.append(_make_item(entry.path, int(st.st_size), False,
                                        state.scanned_dirs))
            continue

        if entry.name == "workspace":
            # workspace 下唯一的大头是 sessions（修改前快照）；其他子项按应用数据保留
            try:
                ws_entries = list(os.scandir(entry.path))
            except OSError:
                ws_entries = []
            for sub in ws_entries:
                if sub.name.startswith(".") or sub.is_symlink():
                    continue
                try:
                    sub_is_dir = sub.is_dir(follow_symlinks=False)
                except OSError:
                    continue
                if not sub_is_dir:
                    try:
                        st = sub.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    total += int(st.st_size)
                    continue
                if sub.name == "sessions":
                    size, approx = _dir_size(sub.path)
                    total += size
                    if size > 0:
                        pending.append({
                            "sessionsPath": sub.path,
                            "appDir": path,
                            "appName": app_name,
                            "rootRel": root_rel,
                            "total": size,
                            "candidates": _collect_package_candidates(sub.path),
                            "mtime": os.stat(sub.path).st_mtime if os.path.exists(sub.path) else time.time(),
                        })
                    continue
                size, approx = _dir_size(sub.path)
                total += size
                add_child(sub.path, sub.name, size,
                          os.stat(sub.path).st_mtime if os.path.exists(sub.path) else time.time(),
                          root_rel + "/workspace")
            continue

        try:
            size, _approx = _dir_size(entry.path)
            st = entry.stat(follow_symlinks=False)
        except OSError:
            continue
        total += size
        add_child(entry.path, entry.name, size, st.st_mtime, root_rel)

    if total < DIR_MIN_SIZE:
        # 不够大就按普通隐藏目录汇总，不拆
        return total
    # 如果确实没拆出任何子项（例如目录结构异常），退回整目录汇总
    if not local and not pending:
        return total
    with _LOCK:
        found.extend(local)
        if len(found) > MAX_ITEMS * 2:
            found.sort(key=lambda x: -x["sizeBytes"])
            del found[MAX_ITEMS:]
        state.items = sorted(found, key=lambda x: -x["sizeBytes"])[:MAX_ITEMS]
        state._pending_sessions.extend(pending)
    return total


def _emit_sessions_items(state, found, pending, verified):
    app_name = pending.get("appName") or "应用"
    sessions_path = pending["sessionsPath"]
    root_rel = pending.get("rootRel") or os.path.relpath(pending.get("appDir", sessions_path), HOME)
    total = int(pending.get("total") or 0)
    candidates = pending.get("candidates") or []
    by_source = {}
    verified_bytes = 0
    verified_count = 0
    for c in candidates:
        info = verified.get(c["path"]) if isinstance(verified, dict) else None
        if not info:
            continue
        primary = info.get("primary") or "github"
        evs = info.get("evidence") or []
        if not evs:
            continue
        by_source.setdefault(primary, []).append((c, evs))
        verified_count += 1
        verified_bytes += int(c.get("size") or 0)
        try:
            pending["_latest"] = max(pending.get("_latest", 0), float(c.get("mtime") or 0))
        except Exception:
            pass

    source_meta = {
        "github": ("GitHub Release", "GitHub Release"),
        "ssd": ("外置卷", "外置卷"),
    }
    for source in ("github", "ssd"):
        group = by_source.get(source) or []
        if not group:
            continue
        size = sum(int(c.get("size") or 0) for c, _ in group)
        mtime = max(float(c.get("mtime") or 0) for c, _ in group)
        details = []
        seen_detail = set()
        for _c, evs in group:
            for ev in evs:
                d = ev.get("detail") or ""
                if d and d not in seen_detail:
                    seen_detail.add(d)
                    details.append(d)
        shown = details[:6]
        if len(details) > 6:
            shown.append("等共 %d 条备份证据" % len(details))
        label, phrase = source_meta[source]
        backup_summary = ("已验证备份：%s 上存在 SHA-256 完全一致的副本（%d 个安装包，共 %s）"
                          % (label, len(group), _human(size)))
        what = ("这是 %s 在修改文件前留下的旧版本快照，位于 %s 的 workspace/sessions 里。"
                "这里汇总了 %d 个安装包快照（%s），逐个核对后，每个文件都与 %s 上的副本 "
                "SHA-256 完全一致。"
                % (app_name, root_rel, len(group), _human(size), phrase))
        why = ("删除会把这些旧安装包快照移入废纸篓，%s 无法再回退到这些旧版本；"
               "当前项目文件、源码和远端备份都不受影响。确认不再需要这些旧版本回退再清理。"
               % app_name)
        vid = "virtual://large/%s/sessions/%s" % (
            app_name.lower().replace(" ", "-"), source)
        item = _custom_item(
            vid,
            "%s/workspace/sessions · 已备份安装包（%s，%d 个）" % (root_rel, label, len(group)),
            size, mtime, "旧版本安装包快照", "safe", "verified", app_name,
            root_rel, what, why,
            ["%s · %d 个 · %s · SHA-256 一致" % (_human(size), len(group), label)]
            + shown[:3],
            {
                "backupSummary": backup_summary,
                "backupEvidence": shown,
                "memberPaths": [c["path"] for c, _ in group],
                "revealPath": sessions_path,
                "defaultSelect": False,
            },
        )
        found.append(item)

    remaining = max(0, total - verified_bytes)
    if remaining > 0:
        root_display = "%s/workspace/sessions" % root_rel
        if verified_count:
            summary = ("总占用 %s；其中 %d 个安装包快照（%s）已核对有备份并单独列出，"
                       "剩余 %s 未确认有备份。"
                       % (_human(total), verified_count, _human(verified_bytes), _human(remaining)))
            what = ("这是 %s 的修改前快照目录（workspace/sessions），整体约 %s。"
                    "里面是旧版本安装包、截图、视频和文档副本；其中 %d 个安装包已核对有备份并单独列为可清理项，"
                    "剩余 %s 没有找到已验证的备份。"
                    % (app_name, _human(total), verified_count, _human(remaining)))
        else:
            summary = "总占用 %s；没有找到已验证的备份，只作汇总，不直接删除。" % _human(total)
            what = ("这是 %s 的修改前快照目录（workspace/sessions），整体约 %s，"
                    "是修改文件前留下的旧版本副本（安装包、截图、视频、文档等）。"
                    "目前没有找到已验证的备份，只作汇总。"
                    % (app_name, _human(total)))
        why = ("这是汇总说明项，不能直接删除；确认不需要某个已核对备份的子项时，"
               "请勾选对应的可清理项，删除会进废纸篓、可恢复。")
        found.append(_custom_item(
            sessions_path, root_display + " · 其余回退快照", remaining,
            float(pending.get("_latest") or pending.get("mtime") or time.time()),
            "回退快照（未确认备份）", "caution", "unverified", app_name,
            root_rel, what, why,
            ["%s · 快照总占用" % _human(total),
             "已核对备份 %d 个 · %s" % (verified_count, _human(verified_bytes))],
            {"summaryOnly": True, "backupSummary": summary,
             "backupEvidence": ["总占用 %s" % _human(total),
                                "已核对备份：%d 个 · %s" % (verified_count, _human(verified_bytes))],
             "revealPath": sessions_path, "defaultSelect": False},
        ))


# ---------------------------------------------------------------------------
# 放心清理规则：只给「有明确依据、删了不影响使用」的大文件加绿色徽章。
# 依据必须写进 backupSummary / backupEvidence，详情页会直接展示给用户。
# ---------------------------------------------------------------------------

APPLICATIONS_DIR = "/Applications"


def _bundle_version(app_path: str) -> str:
    try:
        with open(os.path.join(app_path, "Contents", "Info.plist"), "rb") as fh:
            info = plistlib.load(fh)
        return str(info.get("CFBundleShortVersionString") or "")
    except Exception:
        return ""


def _mark_trusted(item, *, what, why, summary, evidence, kind=None):
    if kind:
        item["kind"] = kind
    item["risk"] = "safe"
    item["backupState"] = "trusted"
    item["confidence"] = "high"
    item["whatItIs"] = what
    item["whyLeft"] = why
    item["backupSummary"] = summary
    item["backupEvidence"] = list(evidence)
    return item


def _is_under(path: str, root: str) -> bool:
    try:
        p = os.path.realpath(path)
        r = os.path.realpath(root)
        return p == r or os.path.commonpath([p, r]) == r
    except Exception:
        return False


def _display_join(root: str, leaf: str) -> str:
    return os.path.join(root, leaf)


def _dir_leaf_item(path: str, kind: str, what: str, why: str, min_bytes: int = MIN_SIZE):
    size, approx = _dir_size(path)
    if size < min_bytes:
        return None
    item = _make_item(path, size, approx, 0)
    item["kind"] = kind
    item["whatItIs"] = what
    item["whyLeft"] = why
    item["evidence"] = ["%s · 目录汇总" % _human(size), item["name"]]
    return item


def _expand_agenttake_local(items):
    """把 ~/.local 汇总拆开，只为了露出 agenttake-toolchain 里 3 个已解压的压缩包。

    不直接改 ~/.local 的说明，是因为它里面还有 eden 存档、lib 等其他目录，
    不能整体标成放心清理；拆成叶子项后，压缩包单独标绿，解压目录和其余数据继续保留。
    """
    local_root = os.path.join(HOME, ".local")
    share = os.path.join(local_root, "share")
    toolchain = os.path.join(share, "agenttake-toolchain")
    target = None
    for it in items:
        if os.path.realpath(it.get("path") or "") == os.path.realpath(local_root):
            target = it
            break
    if target is None or not os.path.isdir(toolchain):
        return

    emitted = []

    # .local 下除 share 外的顶层目录
    try:
        local_entries = list(os.scandir(local_root))
    except OSError:
        local_entries = []
    for e in local_entries:
        if e.name.startswith(".") or e.name == "share":
            continue
        try:
            if not e.is_dir(follow_symlinks=False):
                continue
        except OSError:
            continue
        item = _dir_leaf_item(
            e.path, "目录（多小文件）",
            "这是 %s 目录的汇总体积；它不在常见清理范围里，这里只把占用摆出来。" % os.path.relpath(e.path, HOME),
            "删除会整个目录进废纸篓、可恢复；确认不是项目依赖、游戏存档或应用数据再动手。")
        if item:
            emitted.append(item)

    # ~/.local/share 下除 agenttake-toolchain 外的目录
    try:
        share_entries = list(os.scandir(share))
    except OSError:
        share_entries = []
    for e in share_entries:
        if e.name.startswith(".") or e.name == "agenttake-toolchain":
            continue
        try:
            if not e.is_dir(follow_symlinks=False):
                continue
        except OSError:
            continue
        item = _dir_leaf_item(
            e.path, "目录（多小文件）",
            "这是 %s 的汇总占用，位于 ~/.local/share。" % os.path.relpath(e.path, HOME),
            "可能是应用数据或存档；确认不再需要再清理，删除进废纸篓可恢复。")
        if item:
            emitted.append(item)

    # 工具链目录：拆成单个压缩包与解压目录，方便把「压缩包」单独标成放心清理
    try:
        tc_entries = list(os.scandir(toolchain))
    except OSError:
        tc_entries = []
    toolchain_markers = {
        "cmdline-tools.zip": lambda: os.path.exists(
            os.path.join(toolchain, "sdk", "cmdline-tools", "latest", "bin", "sdkmanager")),
        "gradle.zip": lambda: bool(glob.glob(os.path.join(toolchain, "gradle-*", "bin", "gradle"))),
        "jdk17.tar.gz": lambda: bool(glob.glob(os.path.join(toolchain, "jdk-*", "Contents", "Home", "bin", "java"))),
    }
    for e in tc_entries:
        if e.name.startswith("."):
            continue
        try:
            is_dir = e.is_dir(follow_symlinks=False)
            size = _dir_size(e.path)[0] if is_dir else e.stat(follow_symlinks=False).st_size
        except OSError:
            continue
        if size < 100 * 1024 * 1024:
            continue
        item = _make_item(e.path, size, False, 0)
        if is_dir:
            item["kind"] = "已解压工具链目录"
            item["whatItIs"] = ("这是 AgentTake 专用工具链的解压目录 %s，占 %s。"
                                % (os.path.relpath(e.path, HOME), _human(size)))
            item["whyLeft"] = ("如果还在用 AgentTake 或这套 JDK/Gradle/Android SDK 构建项目，"
                               "保留即可；确认不再使用时可解锁/清理，删除进废纸篓可恢复。")
        else:
            item["kind"] = "工具链压缩包"
        marker = toolchain_markers.get(e.name)
        if (not is_dir) and marker is not None and marker():
            ext_dir = {
                "cmdline-tools.zip": "sdk/cmdline-tools/latest",
                "gradle.zip": "gradle-*/",
                "jdk17.tar.gz": "jdk-*/",
            }.get(e.name, "同目录")
            _mark_trusted(
                item, kind="已解压工具链压缩包",
                what=("这是 AgentTake 工具链的原始压缩包 %s，占 %s；"
                      "对应内容已经解压到 %s。" % (os.path.relpath(e.path, HOME), _human(size), ext_dir)),
                why=("工具链实际使用的是解压后的 JDK / Gradle / Android SDK 目录，压缩包只是下载留存；"
                     "删除不影响已解压目录，需要时也可重新下载。"),
                summary="放心清理：压缩包内容已解压到工具链目录，删除不影响已安装的 JDK / Gradle / Android SDK",
                evidence=[
                    "已核对解压目录存在：" + ext_dir,
                    "压缩包：%s · %s" % (os.path.relpath(e.path, HOME), _human(size)),
                    "删除后仅移除压缩包，解压目录保持可用",
                ],
            )
        emitted.append(item)

    if emitted:
        items.remove(target)
        items.extend(emitted)


_BUILD_DMG_RE = re.compile(r"^(?P<base>.+?)-(?P<ver>\d+(?:\.\d+){1,2})\.dmg$", re.IGNORECASE)


def _ver_tuple(v: str):
    return tuple(int(x) for x in v.split("."))


def _repo_origin_for(path: str):
    cur = os.path.dirname(os.path.abspath(path))
    for _ in range(4):
        origin = backup._git_origin_url(cur)
        if origin:
            return origin
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return ""


def _expand_build_dmg_dir(items):
    """build 目录里只剩一串旧版本 DMG 时，拆成一个「旧版本构建包」虚拟项。

    删除虚拟项只移除旧版本，同目录最新版本保留；详情页说明为什么可以放心清理。
    """
    keep = []
    for it in items:
        path = it.get("path") or ""
        if (path.startswith("virtual:") or not os.path.isdir(path)
                or os.path.basename(path.rstrip("/")) != "build"):
            keep.append(it)
            continue
        try:
            entries = [e for e in os.scandir(path)
                       if e.is_file(follow_symlinks=False) and e.name.lower().endswith(".dmg")]
        except OSError:
            keep.append(it)
            continue
        groups = {}
        for e in entries:
            m = _BUILD_DMG_RE.match(e.name)
            if not m:
                continue
            try:
                size = e.stat(follow_symlinks=False).st_size
                mtime = e.stat(follow_symlinks=False).st_mtime
            except OSError:
                continue
            groups.setdefault(m.group("base"), []).append({
                "ver": m.group("ver"), "path": e.path, "name": e.name,
                "size": size, "mtime": mtime,
            })
        expanded = []
        for base, files in groups.items():
            if len(files) < 2:
                continue
            files.sort(key=lambda x: _ver_tuple(x["ver"]))
            latest = files[-1]
            old = files[:-1]
            old_size = sum(x["size"] for x in old)
            if old_size <= 0:
                continue
            vmin, vmax = old[0]["ver"], old[-1]["ver"]
            rel_build = os.path.relpath(path, HOME)
            display = _display_join(path, "%s-%s…%s（旧版本 %d 个）.dmg" % (base, vmin, vmax, len(old)))
            origin = _repo_origin_for(path)
            what = ("这是 %s 的 build 目录里 %d 个旧版本 DMG 安装包（%s 至 %s），共 %s；"
                    "同目录最新版本 %s 会保留，不在删除列表里。"
                    % (base, len(old), vmin, vmax, _human(old_size), latest["name"]))
            why = ("build/ 是构建产物目录，源码仓库和最新版本都在；旧版本安装包删掉不影响当前应用、"
                   "源码或最新构建，需要时可以从源码重新打包或重新下载。")
            summary = ("放心清理：build 目录中的旧版本构建产物，同目录已有更新版本 %s；"
                       "仅删除 %d 个旧包，最新包保留" % (latest["ver"], len(old)))
            evidence = [
                "旧版本：%s 至 %s · %d 个 · %s" % (vmin, vmax, len(old), _human(old_size)),
                "保留最新：%s" % latest["name"],
                "完整目录：%s" % path,
            ]
            if origin:
                evidence.append("源码仓库：%s" % origin)
            item = _custom_item(
                "virtual://large/build-old/%s" % hashlib.sha1(path.encode("utf-8")).hexdigest()[:12],
                display, old_size, max(x["mtime"] for x in old),
                "旧版本构建安装包", "safe", "trusted", "", rel_build.split(os.sep)[0],
                what, why, [("%s · 旧版本构建产物" % _human(old_size)), "%s：%s 至 %s" % (base, vmin, vmax)],
                {
                    "backupSummary": summary,
                    "backupEvidence": evidence,
                    "memberPaths": [x["path"] for x in old],
                    "revealPath": path,
                    "displayPath": display,
                },
            )
            expanded.append(item)
        if expanded:
            keep.extend(expanded)
        else:
            keep.append(it)
    items[:] = keep


def _apply_sandbox_trash_rule(items):
    root = os.path.join(HOME, ".doubaowork")
    trash = os.path.join(root, "sandbox_trash")
    if not os.path.isdir(trash):
        return
    for it in list(items):
        path = it.get("path") or ""
        if os.path.realpath(path) not in (os.path.realpath(root), os.path.realpath(trash)):
            continue
        try:
            names = [e.name for e in os.scandir(root)]
        except OSError:
            names = []
        if os.path.realpath(path) == os.path.realpath(root) and any(n != "sandbox_trash" for n in names):
            continue
        size, approx = _dir_size(trash)
        try:
            st = os.stat(trash)
            it["mtime"] = st.st_mtime
            it["ageDays"] = int(max(0, (time.time() - st.st_mtime) // 86400))
        except OSError:
            pass
        it["path"] = trash
        it["name"] = os.path.relpath(trash, HOME)
        it["sizeBytes"] = size
        it["sizeApprox"] = approx
        it["location"] = ".doubaowork"
        it["locationShort"] = ".doubaowork"
        _mark_trusted(
            it, kind="沙盒回收站",
            what=("这是豆包工作台的沙盒回收站（~/.doubaowork/sandbox_trash），占 %s；"
                  "里面是沙盒里删除/替换后的旧文件，例如旧 SDK、临时构建文件。" % _human(size)),
            why=("这些文件已经从工作区移除，只是留在沙盒回收站里，不属于项目源码或应用配置；"
                 "清掉不影响豆包工作台和正在使用的文件，删除仍进系统废纸篓可恢复。"),
            summary="放心清理：豆包工作台沙盒回收站残留，不影响应用与项目文件",
            evidence=[
                "~/.doubaowork 下只有 sandbox_trash，不包含配置或项目数据",
                "沙盒回收站：%s" % _human(size),
                "删除后仅释放空间，不影响豆包工作台运行",
            ],
        )


def _apply_doubao_update_rule(items):
    update_root = os.path.join(HOME, "Library", "Application Support", "DoubaoWork", "update")
    installed = os.path.join(APPLICATIONS_DIR, "DoubaoWork.app")
    if not os.path.isdir(update_root) or not os.path.isdir(installed):
        return
    installed_ver = _bundle_version(installed)
    for it in items:
        path = it.get("path") or ""
        if path.startswith("virtual:") or not _is_under(path, update_root):
            continue
        cached_ver = _bundle_version(path) if path.endswith(".app") else ""
        size = it.get("sizeBytes") or 0
        stage = "缓存中的更新包版本：%s；" % cached_ver if cached_ver else ""
        _mark_trusted(
            it, kind="豆包更新缓存",
            what=("这是豆包桌面端更新过程留下的缓存副本，位于 %s，占 %s。"
                  % (os.path.relpath(path, HOME), _human(size))),
            why=("当前正在使用的豆包已安装在 /Applications/DoubaoWork.app%s；"
                 "更新缓存只是下载/解包残留，删除不会破坏现有版本，需要时客户端会重新下载。"
                 % (("（版本 %s）" % installed_ver) if installed_ver else "")),
            summary=("放心清理：豆包更新缓存，删除后下次更新重新下载，不影响当前已安装版本%s"
                     % ((" " + installed_ver) if installed_ver else "")),
            evidence=[
                "位置：%s" % os.path.relpath(path, HOME),
                "当前已安装：/Applications/DoubaoWork.app%s" % (("（%s）" % installed_ver) if installed_ver else ""),
                stage + "删除后仅影响下次更新下载，不影响当前运行",
            ],
        )


def _apply_installed_dmg_rule(items):
    downloads = os.path.join(HOME, "Downloads")
    for it in items:
        path = it.get("path") or ""
        if (path.startswith("virtual:") or os.path.dirname(path) != downloads
                or not path.lower().endswith(".dmg")):
            continue
        base = os.path.splitext(os.path.basename(path))[0]
        candidates = [os.path.join(APPLICATIONS_DIR, base + ".app")]
        m = re.match(r"^(.+?)[ _-]v?\d+(?:\.\d+)+$", base)
        if m:
            candidates.append(os.path.join(APPLICATIONS_DIR, m.group(1) + ".app"))
        app = next((c for c in candidates if os.path.isdir(c)), None)
        if not app:
            continue
        ver = _bundle_version(app)
        size = it.get("sizeBytes") or 0
        _mark_trusted(
            it, kind="已安装应用的安装包",
            what=("这是 %s 的 DMG 安装包，位于下载目录，占 %s；对应的应用已经安装在 %s%s。"
                  % (base, _human(size), app, ("（版本 %s）" % ver) if ver else "")),
            why=("安装包只用于首次安装；应用本体已经安装，删除安装包不影响继续使用，需要时可以重新下载。"),
            summary="放心清理：对应应用已安装（%s），这个安装包不再需要" % app,
            evidence=[
                "已安装：%s%s" % (app, (" · 版本 %s" % ver) if ver else ""),
                "安装包：%s · %s" % (os.path.relpath(path, HOME), _human(size)),
                "删除安装包不影响已安装应用与数据",
            ],
        )


def _sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _looks_like_backup_copy(path: str) -> bool:
    low = path.lower()
    return any(tok in low for tok in ("_backup", "backup", "备份", "归档", "archive", "副本"))


def _apply_duplicate_file_rule(items):
    buckets = {}
    for it in items:
        path = it.get("path") or ""
        if path.startswith("virtual:") or not os.path.isfile(path):
            continue
        size = int(it.get("sizeBytes") or 0)
        if size < MIN_SIZE:
            continue
        buckets.setdefault((os.path.basename(path).lower(), size), []).append(it)
    for group in buckets.values():
        if len(group) < 2:
            continue
        by_hash = {}
        for it in group:
            try:
                digest = _sha256_file(it["path"])
            except OSError:
                continue
            by_hash.setdefault(digest, []).append(it)
        for digest, same in by_hash.items():
            if len(same) < 2:
                continue
            same.sort(key=lambda x: (_looks_like_backup_copy(x["path"]), len(x["path"]), x["path"]))
            keep = same[0]
            for dup in same[1:]:
                size = dup.get("sizeBytes") or 0
                _mark_trusted(
                    dup, kind="重复文件副本",
                    what=("这是 %s 的完整重复副本：与 %s 同名同大小，SHA-256 完全一致。"
                          % (dup["path"], keep["path"])),
                    why=("同一份文件存在两份，保留 %s 即可；删除这一份不会丢数据，另一份仍完整存在。"
                         % keep["path"]),
                    summary="放心清理：与另一份文件 SHA-256 完全一致，属于重复副本",
                    evidence=[
                        "SHA-256 一致：%s" % digest,
                        "保留副本：%s" % keep["path"],
                        "待删副本：%s · %s" % (dup["path"], _human(size)),
                    ],
                )


def _apply_safe_clean_rules(state, items):
    for fn in (
        _expand_agenttake_local,
        _expand_build_dmg_dir,
        _apply_sandbox_trash_rule,
        _apply_doubao_update_rule,
        _apply_installed_dmg_rule,
        _apply_duplicate_file_rule,
    ):
        try:
            fn(items)
        except Exception:  # noqa: BLE001 —— 规则失败不能拖垮整轮扫描，退回普通需确认
            pass


def _apply_backup_verification(state, found):
    pending = getattr(state, "_pending_sessions", None) or []
    if not pending:
        return
    all_candidates = [c for p in pending for c in (p.get("candidates") or [])]
    verified = {}
    if all_candidates and os.environ.get("CLEARGENT_BACKUP_OFFLINE") != "1":
        state.status = "正在核对备份证据（GitHub / 外置卷）…"
        try:
            verified = backup.verify_snapshots(all_candidates)
        except Exception:  # noqa: BLE001
            verified = {}
    for p in pending:
        _emit_sessions_items(state, found, p, verified)
    state._pending_sessions = []


def _walk_special_dir(state, found, path, name):
    """主目录顶层的隐藏目录 / 原子包目录：只统计体积（或拆分复合目录），不递归 walk。

    返回 (体积, 是否已产出条目)。可并行调用（内部 _add/_add_dir 有锁）。
    """
    if name.startswith("."):
        if name in COMPOSITE_HIDDEN:
            size = _add_composite_hidden(state, found, path,
                                          COMPOSITE_HIDDEN[name]["appName"])
            return size, size >= DIR_MIN_SIZE
        size, approx = _dir_size(path)
        if size >= MIN_SIZE:
            _add_dir(state, found, path, size, approx, "隐藏目录（占用）")
            return size, True
        return size, False
    size, approx = _dir_size(path)
    if size >= MIN_SIZE:
        _add(state, found, path, size, approx)
        return size, True
    return size, False


def _walk(state, path: str, found, started: float, top: str,
          depth: int = 0, allow_aggregate: bool = True, pool=None):
    """统计目录体积。返回 (目录总体积, 是否已产出 ≥200MB 的条目)。

    pool：仅在主目录那一层（depth 0）把普通子目录提交到线程池并行 walk，
    其余层级单线程递归 —— 避免线程池里的任务互相等、把 worker 占满。
    """
    if time.time() - started > MAX_SECONDS:
        return 0, False
    try:
        entries = list(os.scandir(path))
    except OSError:
        return 0, False
    with _LOCK:
        state.scanned_dirs += 1
        n_dirs = state.scanned_dirs
    if n_dirs % 240 == 0:
        state.status = "正在统计：%s…" % (top or path)
        # 目录数没有可靠总量，用收敛曲线给一个「有在动」的进度
        state.progress = min(0.95, 1 - 1.0 / (1.0 + n_dirs / 1500.0))
    total = 0
    has_big = False
    futures = []
    for entry in entries:
        name = entry.name
        if name in PRUNE_NAMES:
            continue
        hidden = name.startswith(".")
        if hidden:
            # 只允许主目录顶层的隐藏目录（如 ~/.workbuddy / ~/.gradle）整体参与统计
            if depth != 0 or top or name in HIDDEN_SKIP_TOP:
                continue
        try:
            if entry.is_symlink():
                continue
            is_dir = entry.is_dir(follow_symlinks=False)
        except OSError:
            continue
        if is_dir:
            if hidden or name.endswith(ATOMIC_SUFFIXES):
                # 隐藏目录（只可能是主目录顶层，深层已在上面筛掉）与原子包目录：
                # 不递归 walk，只做体积统计；主目录这一层可以并行
                if pool is not None and depth == 0:
                    futures.append(pool.submit(_walk_special_dir, state, found,
                                               entry.path, name))
                    continue
                sub_total, sub_big = _walk_special_dir(state, found, entry.path, name)
                total += sub_total
                has_big = has_big or sub_big
                continue
            if pool is not None and depth == 0:
                futures.append(pool.submit(_walk, state, entry.path, found,
                                           started, top, depth + 1))
                continue
            sub_total, sub_big = _walk(state, entry.path, found, started, top,
                                       depth + 1)
            total += sub_total
            has_big = has_big or sub_big
        else:
            try:
                size = entry.stat(follow_symlinks=False).st_size
            except OSError:
                continue
            total += size
            if size >= MIN_SIZE:
                _add(state, found, entry.path, size, False)
                has_big = True
    for fut in futures:
        try:
            sub_total, sub_big = fut.result()
        except Exception:      # noqa: BLE001 子任务异常不拖垮整轮扫描
            continue
        total += sub_total
        has_big = has_big or sub_big
    if (not has_big and allow_aggregate and depth >= 2 and total >= DIR_MIN_SIZE):
        _add_dir(state, found, path, total, False)
        has_big = True
    return total, has_big


def run_large_scan(state: LargeState, quick: bool = False):
    state.running = True
    state.items = []
    state.progress = 0.0
    state.error = None
    state.status = ("正在统计常用目录体积…" if quick else "正在统计主目录体积…")
    started = time.time()

    try:
        found = []
        if quick:
            for name in QUICK_ROOTS:
                root = os.path.join(HOME, name)
                if os.path.isdir(root):
                    _walk(state, root, found, started, name)
        else:
            # 主目录顶层子目录并行 walk（os.scandir 是 I/O 型，4 路线程池）
            with concurrent.futures.ThreadPoolExecutor(
                    max_workers=WALK_WORKERS, thread_name_prefix="large-walk") as pool:
                _walk(state, HOME, found, started, "", pool=pool)
        _apply_backup_verification(state, found)
        _apply_safe_clean_rules(state, found)
        found.sort(key=lambda x: -x["sizeBytes"])
        state.items = found[:MAX_ITEMS]
        state.progress = 1.0
        total = sum(i["sizeBytes"] for i in state.items)
        trusted_count = sum(1 for i in state.items if i.get("backupState") == "trusted")
        state.status = "%s：%d 个 ≥ %s 的文件，合计 %s%s" % (
            "常用目录扫描完成" if quick else "扫描完成",
            len(state.items), _human(MIN_SIZE), _human(total),
            ("，其中 %d 项可放心清理" % trusted_count) if trusted_count else "")
        if time.time() - started > MAX_SECONDS:
            state.status += "（到 %d 秒就先收了，可能没列全）" % MAX_SECONDS
        state.finished_at = time.time()
    except Exception as exc:  # noqa: BLE001
        state.error = str(exc)
        state.status = "扫描出错：%s" % exc
    finally:
        state.running = False


if __name__ == "__main__":
    st = LargeState()
    run_large_scan(st)
    for it in st.items:
        print("%8.1fMB  %-58s %s" % (
            it["sizeBytes"] / 1048576, it["name"], it["kind"]))
    print("\n共 %d 个" % len(st.items))
