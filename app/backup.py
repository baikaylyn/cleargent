"""备份证据核验（大文件模式）。

只做「读证据」：不删除、不改动候选文件以外的任何东西。
证据等级：
- GitHub Release：文件名、大小、SHA-256 与 Release 资产的 digest 完全一致才算已验证；
- 外置卷：已挂载的卷里，在归档/备份目录找到同名同大小文件，且 SHA-256 一致；
- 没有证据 / 网络不可用 / 盘未挂载：一律保持 unverified，绝不猜。

为了避免拖慢扫描：
- GitHub Release 列表缓存 12 小时，过期才联网刷新；
- GitHub 请求并发执行、单项 4 秒超时，失败只影响证据，不影响扫描；
- 只对候选安装包计算 SHA-256，并设置单轮哈希预算。
"""

from __future__ import annotations

import concurrent.futures
import hashlib
import json
import os
import re
import subprocess
import time
import urllib.request

HOME = os.path.expanduser("~")
CACHE_DIR = os.path.join(HOME, "Library", "Application Support", "Cleargent")
GITHUB_CACHE = os.path.join(CACHE_DIR, "github-release-cache.json")
BACKUP_ROOTS_CONFIG = os.path.join(CACHE_DIR, "backup-roots.json")

PACKAGE_EXTS = (".dmg", ".pkg", ".apk")
SNAPSHOT_RE = re.compile(r"^\d+\.(?:d|m)\.[0-9a-fA-F]+\.(.+)$")

GITHUB_TTL = 12 * 3600
GITHUB_STALE_MAX = 7 * 86400
GITHUB_TIMEOUT = 4
MAX_HASH_BYTES = 2 * 1024 ** 3          # 一轮扫描最多读取 2GB 做 SHA-256
MAX_VOLUME_FILES = 40000                # 单个外置备份根最多索引 4 万文件
MAX_VOLUME_SECONDS = 5.0                # 单个外置卷索引最多 5 秒

BACKUP_NAME_HINTS = ("归档", "备份", "backup", "archive")
SKIP_DIR_NAMES = {
    "Library", "Applications", "Movies", "Music", "Pictures", "Public",
    ".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems",
    "node_modules", "__pycache__", ".venv", "venv",
}


def snapshot_original_name(filename: str) -> str:
    """从 WorkBuddy 快照文件名还原原始文件名。"""
    m = SNAPSHOT_RE.match(filename)
    return m.group(1) if m else filename


def is_package_snapshot(filename: str) -> bool:
    return filename.lower().endswith(PACKAGE_EXTS)


def _human(n: int) -> str:
    v = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if v < 1024 or unit == "TB":
            return ("%d %s" % (v, unit)) if unit == "B" else ("%.1f %s" % (v, unit))
        v /= 1024.0
    return "%.1f TB" % v


def _read_json(path, fallback):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return fallback


def _write_json_atomic(path, data):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False)
        os.replace(tmp, path)
    except Exception:
        pass


def _github_repo_from_url(url: str):
    if not isinstance(url, str) or "github.com" not in url:
        return None
    m = re.search(r"github\.com[:/]([^/\s]+)/([^/\s]+?)(?:\.git)?/?$", url.strip())
    if not m:
        return None
    return "%s/%s" % (m.group(1), m.group(2))


def _git_origin_url(repo_dir: str):
    cfg = os.path.join(repo_dir, ".git", "config")
    try:
        text = open(cfg, "r", encoding="utf-8", errors="ignore").read()
    except OSError:
        return None
    m = re.search(r'\[remote "origin"\][^\[]*?url\s*=\s*([^\r\n]+)', text)
    return m.group(1).strip() if m else None


def discover_github_repos(max_depth: int = 3, max_repos: int = 40):
    """在主目录浅层找带 GitHub origin 的本地仓库，返回 ["owner/repo", ...]。"""
    found = []

    def walk(path, depth):
        if depth > max_depth or len(found) >= max_repos:
            return
        try:
            entries = list(os.scandir(path))
        except OSError:
            return
        names = {e.name for e in entries}
        if ".git" in names:
            full = _github_repo_from_url(_git_origin_url(path) or "")
            if full and full.lower() not in {x.lower() for x in found}:
                found.append(full)
            return
        for entry in entries:
            if entry.name.startswith(".") or entry.name in SKIP_DIR_NAMES:
                continue
            try:
                if not entry.is_dir(follow_symlinks=False):
                    continue
            except OSError:
                continue
            walk(entry.path, depth + 1)

    walk(HOME, 0)
    return found


def _github_token():
    """读取可用的 GitHub 令牌：环境变量优先，其次本机已登录的 gh CLI。

    私有仓库未认证时 API 会返回 404；这里只在本机读取已有登录态，不保存、不输出。
    """
    token = (os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or "").strip()
    if token:
        return token
    for gh in ("/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"):
        if not os.path.isfile(gh):
            continue
        try:
            out = subprocess.run([gh, "auth", "token"], capture_output=True, text=True,
                                 timeout=3, check=False)
        except Exception:  # noqa: BLE001
            continue
        val = (out.stdout or "").strip()
        if out.returncode == 0 and val:
            return val
    return ""


def _fetch_releases(repo: str, token: str = ""):
    """返回 (assets, error)。有令牌可读取私有仓库 Release。"""
    url = "https://api.github.com/repos/%s/releases?per_page=100" % repo
    headers = {
        "User-Agent": "ClearGent/1.7",
        "Accept": "application/vnd.github+json",
    }
    if token:
        headers["Authorization"] = "Bearer " + token
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=GITHUB_TIMEOUT) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
    except Exception as exc:  # noqa: BLE001
        return [], "%s: %s" % (type(exc).__name__, exc)
    assets = []
    if isinstance(data, list):
        for rel in data:
            if not isinstance(rel, dict):
                continue
            rel_tag = rel.get("tag_name") or ""
            rel_url = rel.get("html_url") or ""
            for asset in rel.get("assets") or []:
                if not isinstance(asset, dict):
                    continue
                digest = asset.get("digest") or ""
                if isinstance(digest, str) and digest.startswith("sha256:"):
                    digest = digest.split(":", 1)[1]
                assets.append({
                    "repo": repo,
                    "tag": rel_tag,
                    "name": asset.get("name") or "",
                    "size": int(asset.get("size") or 0),
                    "digest": str(digest or ""),
                    "url": asset.get("browser_download_url") or rel_url,
                    "releaseUrl": rel_url,
                })
    return assets, None


def load_github_assets(repos=None, cache_path=None, now=None, allow_network=True):
    """读取并按 TTL 刷新 GitHub Release 资产索引，返回 {asset_name: [asset, ...]}。"""
    repos = repos if repos is not None else discover_github_repos()
    cache_path = cache_path or GITHUB_CACHE
    now = time.time() if now is None else now
    cache = _read_json(cache_path, {})
    if not isinstance(cache, dict):
        cache = {}
    entries = cache.get("repos")
    if not isinstance(entries, dict):
        entries = {}
    stale = []
    for repo in repos:
        item = entries.get(repo) if isinstance(entries.get(repo), dict) else None
        fetched = float((item or {}).get("fetchedAt") or 0)
        too_old = now - fetched > GITHUB_STALE_MAX if fetched else True
        if allow_network and (not item or now - fetched > GITHUB_TTL):
            stale.append(repo)
        elif too_old and item:
            # 缓存过久且本轮不联网：不把旧记录当成当前证据
            item["ignored"] = True
    if allow_network and stale:
        results = {}
        token = _github_token()
        with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, len(stale))) as pool:
            futs = {pool.submit(_fetch_releases, r, token): r for r in stale}
            for fut in concurrent.futures.as_completed(futs):
                r = futs[fut]
                try:
                    results[r] = fut.result(timeout=GITHUB_TIMEOUT + 1)
                except Exception as exc:  # noqa: BLE001
                    results[r] = ([], str(exc))
        for repo, (assets, err) in results.items():
            old = entries.get(repo) if isinstance(entries.get(repo), dict) else {}
            if err:
                # 刷新失败保留旧缓存，但继续按旧时间戳判断是否过期
                old["lastError"] = err
                old["checkedAt"] = now
                entries[repo] = old
            else:
                entries[repo] = {
                    "fetchedAt": now,
                    "checkedAt": now,
                    "assets": assets,
                    "error": None,
                }
        _write_json_atomic(cache_path, {"version": 1, "repos": entries})
    by_name = {}
    for item in entries.values():
        if not isinstance(item, dict) or item.get("ignored"):
            continue
        fetched = float(item.get("fetchedAt") or 0)
        if not fetched or now - fetched > GITHUB_STALE_MAX:
            continue
        for asset in item.get("assets") or []:
            if isinstance(asset, dict) and asset.get("name"):
                by_name.setdefault(asset["name"], []).append(asset)
    return by_name


class _Hasher:
    def __init__(self, max_bytes=MAX_HASH_BYTES):
        self.max_bytes = max_bytes
        self.used = 0
        self.cache = {}

    def sha256(self, path):
        if path in self.cache:
            return self.cache[path]
        try:
            size = os.path.getsize(path)
        except OSError:
            return None
        if self.used + size > self.max_bytes:
            return None
        h = hashlib.sha256()
        try:
            with open(path, "rb") as fh:
                for chunk in iter(lambda: fh.read(4 * 1024 * 1024), b""):
                    h.update(chunk)
        except OSError:
            return None
        self.used += size
        digest = h.hexdigest()
        self.cache[path] = digest
        return digest


def _discover_backup_roots():
    """在外置卷和可选配置里找归档/备份目录。"""
    roots = []
    try:
        cfg = _read_json(BACKUP_ROOTS_CONFIG, [])
        if isinstance(cfg, list):
            for p in cfg:
                if isinstance(p, str) and os.path.isdir(p) and p not in roots:
                    roots.append(p)
    except Exception:
        pass
    volumes = "/Volumes"
    try:
        vols = list(os.scandir(volumes))
    except OSError:
        vols = []
    for vol in vols:
        try:
            if vol.is_symlink() or not vol.is_dir(follow_symlinks=False):
                continue
        except OSError:
            continue
        if vol.name.startswith("."):
            continue
        base_depth = vol.path.rstrip("/").count("/")
        for root, dirs, _files in os.walk(vol.path):
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in SKIP_DIR_NAMES]
            rel_depth = root.rstrip("/").count("/") - base_depth
            if rel_depth > 3:
                dirs[:] = []
                continue
            low = os.path.basename(root).lower()
            if any(h in low for h in BACKUP_NAME_HINTS) and root not in roots:
                roots.append(root)
                dirs[:] = []
    return roots


def _index_backup_root(root, wanted_names, wanted_sizes, deadline):
    """在单个备份根里按「原始文件名 + 大小」找候选副本。"""
    hits = []
    count = 0
    try:
        for dirpath, dirs, files in os.walk(root):
            if time.time() > deadline or count > MAX_VOLUME_FILES:
                break
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in SKIP_DIR_NAMES]
            for fn in files:
                count += 1
                if fn not in wanted_names:
                    continue
                p = os.path.join(dirpath, fn)
                try:
                    st = os.lstat(p)
                    if not os.path.isfile(p) or os.path.islink(p):
                        continue
                except OSError:
                    continue
                if st.st_size in wanted_sizes.get(fn, ()):
                    hits.append((fn, st.st_size, p, root))
    except OSError:
        pass
    return hits


def verify_snapshots(candidates, allow_network=True, repos=None,
                     cache_path=None, backup_roots=None, now=None):
    """核验快照安装包是否有备份证据。

    返回 {源文件路径: {"primary": "github"|"ssd", "evidence": [dict], "sha256": str}}，
    未验证的文件不返回（调用方按 unverified 处理）。
    """
    now = time.time() if now is None else now
    hasher = _Hasher()
    candidates = [c for c in (candidates or []) if isinstance(c, dict) and c.get("path")]
    if not candidates:
        return {}
    # 1) GitHub Release 资产：名称 + 大小 + 有 digest 才做 SHA-256
    assets_by_name = {}
    if allow_network:
        try:
            repos_found = repos if repos is not None else discover_github_repos()
            assets_by_name = load_github_assets(repos_found, cache_path=cache_path,
                                                now=now, allow_network=True)
        except Exception:  # noqa: BLE001
            assets_by_name = {}
    else:
        # 离线测试/离线模式仍可显式传入 repos 与缓存文件做本地缓存核验
        if repos is not None:
            try:
                assets_by_name = load_github_assets(repos, cache_path=cache_path,
                                                    now=now, allow_network=False)
            except Exception:  # noqa: BLE001
                assets_by_name = {}

    results = {}
    unmatched = []
    for c in candidates:
        path = c["path"]
        orig = c.get("originalName") or os.path.basename(path)
        size = int(c.get("size") or 0)
        evs = []
        for asset in assets_by_name.get(orig, []):
            if int(asset.get("size") or 0) != size:
                continue
            digest = asset.get("digest") or ""
            if not digest:
                continue
            src_hash = hasher.sha256(path)
            if not src_hash:
                continue
            if src_hash == digest:
                evs.append({
                    "kind": "github",
                    "verified": True,
                    "name": orig,
                    "detail": "GitHub Release · %s %s · SHA-256 一致" % (asset.get("repo"), asset.get("tag")),
                    "url": asset.get("url") or asset.get("releaseUrl") or "",
                    "checkedAt": now,
                })
        if evs:
            results[path] = {"primary": "github", "evidence": evs,
                             "sha256": hasher.cache.get(path, "")}
        else:
            unmatched.append(c)

    # 2) 外置卷备份：按文件名 + 大小初筛，再 SHA-256 确认
    if unmatched:
        roots = backup_roots if backup_roots is not None else _discover_backup_roots()
        wanted_names = set()
        wanted_sizes = {}
        for c in unmatched:
            orig = c.get("originalName") or os.path.basename(c["path"])
            wanted_names.add(orig)
            wanted_sizes.setdefault(orig, set()).add(int(c.get("size") or 0))
        hits_by_name = {}
        for root in roots:
            if not os.path.isdir(root):
                continue
            deadline = time.time() + MAX_VOLUME_SECONDS
            for fn, sz, p, rt in _index_backup_root(root, wanted_names, wanted_sizes, deadline):
                hits_by_name.setdefault(fn, []).append((sz, p, rt))
        for c in unmatched:
            path = c["path"]
            orig = c.get("originalName") or os.path.basename(path)
            src_hash = hasher.sha256(path)
            if not src_hash:
                continue
            evs = []
            for sz, bp, rt in hits_by_name.get(orig, []):
                if sz != int(c.get("size") or 0):
                    continue
                bh = hasher.sha256(bp)
                if bh and bh == src_hash:
                    try:
                        rel = os.path.relpath(bp, os.path.dirname(rt.rstrip("/")))
                    except Exception:
                        rel = bp
                    evs.append({
                        "kind": "external",
                        "verified": True,
                        "name": orig,
                        "detail": "外置卷 · %s · SHA-256 一致" % rel,
                        "backupPath": bp,
                        "root": rt,
                        "checkedAt": now,
                    })
                    break
            if evs:
                results[path] = {"primary": "ssd", "evidence": evs,
                                 "sha256": src_hash}
    return results


if __name__ == "__main__":
    print("github repos:", discover_github_repos())
    print("backup roots:", _discover_backup_roots())
