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

import os
import time

import core
import backup

HOME = core.HOME

MIN_SIZE = 200 * 1024 * 1024        # 200MB 以下不进大文件列表
MAX_ITEMS = 200                      # 只留最大的 200 个，列表才有意义
MAX_SECONDS = 150                    # 到点就收工，宁可少列也不让界面一直转
RULES_VERSION = 2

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
    found.append(_make_item(path, size, approx, state.scanned_dirs))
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
    out = []
    try:
        sessions = list(os.scandir(sessions_path))
    except OSError:
        return out
    for sess in sessions:
        if sess.name.startswith(".") or not sess.is_dir(follow_symlinks=False):
            continue
        commits_dir = os.path.join(sess.path, "modify_backup_v2", "commits")
        try:
            commits = list(os.scandir(commits_dir))
        except OSError:
            continue
        for commit in commits:
            snaps = os.path.join(commit.path, "snapshots")
            try:
                files = list(os.scandir(snaps))
            except OSError:
                continue
            for f in files:
                if f.is_symlink() or not f.is_file(follow_symlinks=False):
                    continue
                if not backup.is_package_snapshot(f.name):
                    continue
                try:
                    st = f.stat(follow_symlinks=False)
                except OSError:
                    continue
                out.append({
                    "path": f.path,
                    "originalName": backup.snapshot_original_name(f.name),
                    "size": int(st.st_size),
                    "mtime": float(st.st_mtime),
                })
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


def _walk(state, path: str, found, started: float, top: str,
          depth: int = 0, allow_aggregate: bool = True):
    """统计目录体积。返回 (目录总体积, 是否已产出 ≥200MB 的条目)。"""
    if time.time() - started > MAX_SECONDS:
        return 0, False
    try:
        entries = list(os.scandir(path))
    except OSError:
        return 0, False
    state.scanned_dirs += 1
    if state.scanned_dirs % 240 == 0:
        state.status = "正在统计：%s…" % (top or path)
        # 目录数没有可靠总量，用收敛曲线给一个「有在动」的进度
        state.progress = min(0.95, 1 - 1.0 / (1.0 + state.scanned_dirs / 1500.0))
    total = 0
    has_big = False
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
            if hidden:
                if name in COMPOSITE_HIDDEN:
                    size = _add_composite_hidden(state, found, entry.path,
                                                  COMPOSITE_HIDDEN[name]["appName"])
                    total += size
                    if size >= DIR_MIN_SIZE:
                        has_big = True
                    continue
                size, approx = _dir_size(entry.path)
                total += size
                if size >= MIN_SIZE:
                    _add_dir(state, found, entry.path, size, approx, "隐藏目录（占用）")
                    has_big = True
                continue
            if name.endswith(ATOMIC_SUFFIXES):
                size, approx = _dir_size(entry.path)
                total += size
                if size >= MIN_SIZE:
                    _add(state, found, entry.path, size, approx)
                    has_big = True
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
            _walk(state, HOME, found, started, "")
        _apply_backup_verification(state, found)
        found.sort(key=lambda x: -x["sizeBytes"])
        state.items = found[:MAX_ITEMS]
        state.progress = 1.0
        total = sum(i["sizeBytes"] for i in state.items)
        state.status = "%s：%d 个 ≥ %s 的文件，合计 %s" % (
            "常用目录扫描完成" if quick else "扫描完成",
            len(state.items), _human(MIN_SIZE), _human(total))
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
