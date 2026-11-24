"""本地证据层：在归因兜底之前，从目录里现成的元数据读出身份线索。

设计约束（跟 core.py 保持一致）：
1. 只读，不联网、不猜用途、不碰 risk —— 只把「无法确认归属」变成有依据的说明。
2. 证据优先级：包内 Info.plist > 目录内 package.json > 子目录特征 > 名称字典。
3. 任何一条都写入 evidence，让界面能展示"凭什么这么说"，而不是只给结论。
4. 证据不足就返回 None，交给原来的兜底分支，绝不硬猜。
"""

from __future__ import annotations

import json
import os
import plistlib
import re

HOME = os.path.expanduser("~")

# 名称字典：目录名 / bundle id 片段 → (展示名, 说明)
# 只收录能靠名字本身确定身份的，不确定的交给文件证据。
NAME_HINTS = [
    (("sparkle-project", "sparkle"), "Sparkle 更新框架",
     "macOS 应用最常用的第三方自动更新框架。它的下载器以独立 bundle ID 存放安装包缓存，"
     "宿主应用卸载时不会带走这些文件。"),
    (("istatistica", "imagetasks"), "iStatistica 系统监控",
     "系统信息监控工具的辅助程序与数据目录，以独立标识落盘，卸载后不会被回收。"),
    (("navicat", "premiumsoft", "cybertech", "prect"), "Navicat 数据库工具",
     "数据库管理工具及其计划任务 / 启动器组件，组件以独立标识存放，主程序卸载后残留。"),
    (("kingsoft", "office6", "wps"), "WPS Office",
     "WPS 的格式转换与日志组件。目录名用厂商名或内部代号 office6，不带 wps 字样。"),
    (("phoenix.video",), "视频应用数据",
     "视频类应用的沙盒数据目录，含独立容器与共享容器，应用卸载后可能残留。"),
    (("qtwebengine", "aisi", "爱思助手"), "Qt 桌面应用数据",
     "基于 QtWebEngine 的桌面应用留下的离线数据与浏览器缓存。"),
    (("qimei",), "设备标识 SDK 数据",
     "腾讯 QIMEI 设备标识组件写入的目录。目录名为 (null) 是写入方没有指定应用名的结果，不是有效的应用身份。"),
    (("ttporbuservice",), "后台服务状态缓存",
     "一个常驻后台服务的本地状态目录，含心跳记录、签名注册与网络缓存。"
     "这类服务通常随某个桌面工具一起安装，主程序卸载后状态文件会留下。"),
    (("kotlin",), "Kotlin 编译守护进程",
     "Kotlin 编译器的守护进程日志与临时标记文件。每次编译可能生成一份，开发机上是常见的体积来源。"),
    (("sparkle", "downloader"), "应用更新下载缓存",
     "应用更新框架下载的安装包缓存，通常在更新完成后不再使用。"),
    (("telegram", "whatsapp", "wechat", "discord"), "通讯应用数据",
     "通讯应用的本地缓存或辅助数据，以独立标识存放。"),
]

# 目录里出现这些文件/子目录，就能确定身份（不依赖名称）
CONTENT_HINTS = [
    (("heartbeat-checkpoint.json", "signing-key-registry.json"), "后台服务状态缓存",
     "某个常驻后台服务的心跳记录与签名缓存。这类服务常随工具一起安装，卸载主程序后仍会留下状态文件。"),
]

# JSON 文件里的键名特征。只读一层，避免深度遍历拖慢扫描。
JSON_KEY_HINTS = [
    ("store.json", {"workspaces", "hotkeycode"}, "窗口管理工具数据",
     "窗口 / 工作区管理工具保存的布局与快捷键配置，store.json 里记录 workspaces 与 hotKey 设置。"),
]


def _read_plist(path):
    try:
        with open(path, "rb") as f:
            return plistlib.load(f)
    except Exception:
        return None


def _read_json(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def package_identity(path, children):
    """读 package.json / Info.plist，拿到应用自己声明的名字。"""
    if "package.json" in children:
        data = _read_json(os.path.join(path, "package.json"))
        if isinstance(data, dict):
            name = data.get("productName") or data.get("name")
            if isinstance(name, str) and 2 <= len(name) <= 80:
                return ("package.json", name.strip())
    if "Info.plist" in children:
        data = _read_plist(os.path.join(path, "Info.plist"))
        if isinstance(data, dict):
            name = (data.get("CFBundleDisplayName") or data.get("CFBundleName")
                    or data.get("CFBundleIdentifier"))
            if isinstance(name, str) and name.strip():
                return ("Info.plist", name.strip())
    return None


def name_hint(name):
    """按名称字典找身份。用归一化后的串做子串匹配，兼容 com.prect.xxx 这类后缀。"""
    norm = re.sub(r"[\s._\-]+", "", name).lower()
    # 只有 (null) 这种坏名字才降级走内容探测；普通名字仍按字典匹配
    if not norm or norm.strip("()") in ("null", "unknown"):
        return None
    for keys, display, what in NAME_HINTS:
        for k in keys:
            if re.sub(r"[\s._\-]+", "", k).lower() in norm:
                return (display, what)
    return None


def content_hint(path, children, name=""):
    """按目录里的特征文件找身份，比名称更可靠。"""
    lowered = {c.lower() for c in children}
    for files, display, what in CONTENT_HINTS:
        if all(f in lowered for f in files) or (len(files) == 1 and files[0] in lowered):
            return (display, what)

    for filename, keys, display, what in JSON_KEY_HINTS:
        if filename in lowered:
            data = _read_json(os.path.join(path, filename))
            if isinstance(data, dict) and keys <= {str(k).lower() for k in data}:
                return (display, what)

    # 只看一层子目录名，避免深度遍历拖慢扫描。
    # 名字是 (null) 这类坏值时多看一层——写入方没给应用名，只能从内容找身份。
    try:
        subdirs = {e.lower() for e in os.listdir(path)
                   if os.path.isdir(os.path.join(path, e))}
        if re.sub(r"[\s._\-]+", "", name).lower().strip("()") in ("null", "unknown"):
            for sub in list(subdirs)[:8]:
                try:
                    subdirs |= {e.lower() for e in os.listdir(os.path.join(path, sub))
                                if os.path.isdir(os.path.join(path, sub, e))}
                except OSError:
                    pass
    except OSError:
        subdirs = set()
    for keys, display, what in NAME_HINTS:
        for k in keys:
            if any(re.sub(r"[\s._\-]+", "", k).lower() in
                   re.sub(r"[\s._\-]+", "", s) for s in subdirs):
                return (display, what)
    return None


def explain(name, path, children):
    """返回 (kind, what, why, evidence) 或 None。

    why 统一写「为什么卸载后还在 + 删除的影响」，不给出"可以删"的承诺。
    risk 由调用方保持不变。
    """
    package = package_identity(path, children)
    hint = name_hint(name) or content_hint(path, children, name)

    if package and hint:
        display, what = hint
        source, declared = package
        return (
            display,
            what + "目录内的 %s 自述为「%s」。" % (source, declared),
            "这类组件以独立标识落盘，宿主应用卸载时不会一并清理。"
            "删除不影响系统运行，但下次使用该工具时可能重新生成。",
            [source + "：" + declared] + children[:6],
        )

    if package:
        source, declared = package
        return (
            "应用数据目录",
            "目录内的 %s 自述为「%s」。系统中找不到对应的已安装应用。" % (source, declared),
            "应用卸载后，写在用户目录里的数据不会被系统回收。"
            "建议在 Finder 里确认内容后再决定是否删除。",
            [source + "：" + declared] + children[:6],
        )

    if hint:
        display, what = hint
        return (
            display,
            what,
            "这类数据以独立标识存放在用户目录，卸载宿主应用时不会被系统回收。"
            "删除不影响系统运行，下次使用该工具时可能重新生成。",
            children[:8],
        )

    return None
