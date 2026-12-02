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

HOME = core.HOME

MIN_SIZE = 200 * 1024 * 1024        # 200MB 以下不进大文件列表
MAX_ITEMS = 200                      # 只留最大的 200 个，列表才有意义
MAX_SECONDS = 150                    # 到点就收工，宁可少列也不让界面一直转
RULES_VERSION = 1

# 碎文件堆：进了只会拖慢扫描，且它们该由「缓存」模式处理
PRUNE_NAMES = {
    "node_modules", "__pycache__", ".venv", "venv", "env",
    ".git", ".svn", ".hg", ".Trash", ".Trashes",
    ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100",
    "Photos Library.photoslibrary/incomplete",
}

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


def _walk(state, path: str, found, started: float, top: str):
    if time.time() - started > MAX_SECONDS:
        return
    try:
        entries = list(os.scandir(path))
    except OSError:
        return
    state.scanned_dirs += 1
    if state.scanned_dirs % 240 == 0:
        state.status = "正在统计：%s…" % (top or path)
        # 目录数没有可靠总量，用收敛曲线给一个「有在动」的进度
        state.progress = min(0.95, 1 - 1.0 / (1.0 + state.scanned_dirs / 1500.0))
    for entry in entries:
        name = entry.name
        if name.startswith("."):
            continue
        if name in PRUNE_NAMES:
            continue
        try:
            if entry.is_symlink():
                continue
            is_dir = entry.is_dir(follow_symlinks=False)
        except OSError:
            continue
        if is_dir:
            if name.endswith(ATOMIC_SUFFIXES):
                size, approx = _dir_size(entry.path)
                _add(state, found, entry.path, size, approx)
                continue
            _walk(state, entry.path, found, started, top)
        else:
            try:
                size = entry.stat(follow_symlinks=False).st_size
            except OSError:
                continue
            if size >= MIN_SIZE:
                _add(state, found, entry.path, size, False)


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
