#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ClearGent 应用图标渲染器（深色玻璃家族版）。

设计语言与 HolderGent / UcGent / MonitorGent / WorkGent / TockGent 一致：
深色 squircle 底板 + 内嵌玻璃面板 + 细边反光 + 青色主强调 + 少量橙色状态色。

主体保留旧图标「垃圾桶」的语义，但改成暗色玻璃里的青色渐变桶身：
竖槽直接镂空露出后面的暗色面板（真玻璃的镂空感，不是画上去的白色槽），
桶身左侧一片竖向柔光模拟玻璃反光。
面板左上三枚小点代表四类扫描模式，右上橙色灯代表「待处理项」，
桶下方一条发光进度槽代表「正在扫描」。

全部几何绘制，1024 画布按 4 倍超采样再降采样。
PIL 的 RGBA 填充是覆盖而非混合，所有半透明形状必须先画独立图层再合成。

用法：python3 tools/make_icon.py
产物：assets/icon.png、build/AppIcon.icns、build/AppIcon.iconset、build/icon/ 预览
"""

import os
import subprocess

from PIL import Image, ImageDraw, ImageFilter

SS = 4
SIZE = 1024
C = SIZE * SS

# ---- 与 HolderGent / UcGent / WorkGent / TockGent 同一套底色 ----
BODY_TOP = (44, 50, 58)
BODY_BOTTOM = (12, 14, 18)
CARD_TOP = (38, 44, 52)
CARD_BOTTOM = (19, 23, 28)
TEAL = (56, 205, 191)
TEAL_DEEP = (22, 140, 131)
BLUE = (88, 154, 238)
ORANGE = (242, 100, 62)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_ICNS = os.path.join(ROOT, "build", "AppIcon.icns")
ICONSET = os.path.join(ROOT, "build", "AppIcon.iconset")
WORK = os.path.join(ROOT, "build", "icon")
OUT_PNG = os.path.join(ROOT, "assets", "icon.png")

# ---- 垃圾桶几何（1024 设计坐标）----
CAN_BODY = (374, 358, 722, 706)
CAN_LID = (346, 302, 750, 346)
CAN_HANDLE = (492, 268, 604, 302)
CAN_SLOTS = ((458, 410, 500, 640), (596, 410, 638, 640))


def s(v):
    return int(round(v * SS))


def gradient_strip(top, bottom, height, gamma=0.85):
    strip = Image.new("RGB", (1, max(1, height)))
    px = strip.load()
    for y in range(strip.height):
        t = (y / max(1, strip.height - 1)) ** gamma
        px[0, y] = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
    return strip


def vgradient(box, top, bottom, radius, gamma=0.85, shape="rect"):
    x0, y0, x1, y1 = [s(v) for v in box]
    w, h = x1 - x0, y1 - y0
    grad = gradient_strip(top, bottom, h, gamma).resize((w, h), Image.BILINEAR).convert("RGBA")
    mask = Image.new("L", (w, h), 0)
    d = ImageDraw.Draw(mask)
    if shape == "ellipse":
        d.ellipse([0, 0, w - 1, h - 1], fill=255)
    else:
        d.rounded_rectangle([0, 0, w - 1, h - 1], radius=s(radius), fill=255)
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    layer.paste(grad, (0, 0), mask)
    return layer, (x0, y0)


def overlay(canvas, painter):
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    painter(ImageDraw.Draw(layer))
    canvas.alpha_composite(layer)


def rim(canvas, box, radius, alpha=30, width=1.6, shape="rect"):
    x0, y0, x1, y1 = [s(v) for v in box]

    def paint(d):
        kw = dict(outline=(255, 255, 255, alpha), width=max(1, s(width)))
        if shape == "ellipse":
            d.ellipse([x0, y0, x1, y1], **kw)
        else:
            d.rounded_rectangle([x0, y0, x1, y1], radius=s(radius), **kw)

    overlay(canvas, paint)


def squircle_mask(size, inset, radius):
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [s(inset), s(inset), size - s(inset) - 1, size - s(inset) - 1],
        radius=s(radius), fill=255)
    return mask


def blur_layer(canvas, painter, radius):
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    painter(ImageDraw.Draw(layer))
    canvas.alpha_composite(layer.filter(ImageFilter.GaussianBlur(s(radius))))


def top_edge(canvas, box, radius, alpha=34, thickness=2.2):
    """块体顶缘渐隐高光：这套深色图标的厚度感来源。"""
    x0, y0, x1, y1 = [s(v) for v in box]
    h = s(26)
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.rounded_rectangle([x0, y0, x1, y0 + h], radius=s(radius), fill=(255, 255, 255, alpha))
    fade = Image.new("L", (1, h))
    fp = fade.load()
    for y in range(h):
        fp[0, y] = int(255 * (1 - y / max(1, h - 1)) ** 1.6)
    fade = fade.resize((x1 - x0, h), Image.BILINEAR)
    crop = layer.crop((x0, y0, x1, y0 + h))
    crop.putalpha(Image.composite(crop.getchannel("A"), Image.new("L", crop.size, 0), fade))
    canvas.alpha_composite(crop, (x0, y0))


def can_body_mask():
    """桶身遮罩：圆角矩形减去两条竖槽，槽是镂空不是涂白。"""
    m = Image.new("L", (C, C), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle([s(CAN_BODY[0]), s(CAN_BODY[1]), s(CAN_BODY[2]), s(CAN_BODY[3])],
                        radius=s(46), fill=255)
    for x0, y0, x1, y1 in CAN_SLOTS:
        d.rounded_rectangle([s(x0), s(y0), s(x1), s(y1)], radius=s(21), fill=0)
    return m


def build_icon():
    canvas = Image.new("RGBA", (C, C), (0, 0, 0, 0))

    # 底板投影
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(104), s(122), C - s(104), C - s(100)], radius=s(184), fill=(0, 0, 0, 118)), 28)

    # 深色玻璃底板
    body = Image.new("RGBA", (C, C), (0, 0, 0, 0))
    layer, pos = vgradient((100, 100, 924, 924), BODY_TOP, BODY_BOTTOM, 184)
    body.alpha_composite(layer, pos)
    blur_layer(body, lambda d: d.ellipse([s(70), s(10), s(620), s(540)], fill=(*TEAL, 26)), 90)
    body.putalpha(Image.composite(body.getchannel("A"), Image.new("L", (C, C), 0),
                                  squircle_mask(C, 100, 184)))
    rim(body, (100, 100, 924, 924), 184, alpha=36, width=1.8)
    canvas.alpha_composite(body)

    # 内嵌玻璃面板
    card = (196, 178, 900, 846)
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(196), s(192), s(900), s(860)], radius=s(72), fill=(0, 0, 0, 125)), 16)
    layer, pos = vgradient(card, CARD_TOP, CARD_BOTTOM, 72)
    canvas.alpha_composite(layer, pos)
    top_edge(canvas, card, 72, alpha=22, thickness=2.0)
    rim(canvas, card, 72, alpha=24, width=1.4)

    # 面板左上三枚小状态点：残留 / 缓存 / 卸载 三类扫描模式
    for i, color in enumerate((TEAL, BLUE, ORANGE)):
        x = 258 + i * 34
        glow = Image.new("RGBA", (C, C), (0, 0, 0, 0))
        ImageDraw.Draw(glow).ellipse([s(x - 11), s(214), s(x + 11), s(236)], fill=(*color, 90))
        canvas.alpha_composite(glow.filter(ImageFilter.GaussianBlur(s(8))))
        overlay(canvas, lambda d, x=x, color=color: d.ellipse(
            [s(x - 7), s(218), s(x + 7), s(232)], fill=color + (255,)))

    # 右上角一枚橙色「待处理」灯
    blur_layer(canvas, lambda d: d.ellipse(
        [s(770), s(214), s(812), s(256)], fill=(*ORANGE, 80)), 12)
    overlay(canvas, lambda d: d.ellipse(
        [s(780), s(224), s(802), s(246)], fill=ORANGE + (255,)))

    # 桶身后的青色辉光，把主体从暗面板上托起来
    blur_layer(canvas, lambda d: d.ellipse(
        [s(340), s(292), s(756), s(728)], fill=(*TEAL, 72)), 30)

    # 提手
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(CAN_HANDLE[0]), s(CAN_HANDLE[1] + 10), s(CAN_HANDLE[2]), s(CAN_HANDLE[3] + 10)],
        radius=s(17), fill=(0, 0, 0, 105)), 12)
    layer, pos = vgradient(CAN_HANDLE, (86, 216, 204), (26, 138, 130), 17)
    canvas.alpha_composite(layer, pos)
    rim(canvas, CAN_HANDLE, 17, alpha=64, width=1.4)
    top_edge(canvas, CAN_HANDLE, 17, alpha=46)

    # 桶盖
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(CAN_LID[0]), s(CAN_LID[1] + 12), s(CAN_LID[2]), s(CAN_LID[3] + 12)],
        radius=s(22), fill=(0, 0, 0, 115)), 14)
    layer, pos = vgradient(CAN_LID, (110, 238, 224), (30, 152, 142), 22)
    canvas.alpha_composite(layer, pos)
    rim(canvas, CAN_LID, 22, alpha=70, width=1.6)
    top_edge(canvas, CAN_LID, 22, alpha=56)

    # 桶身：竖槽镂空，露出后面的暗色面板
    body_mask = can_body_mask()
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(CAN_BODY[0]), s(CAN_BODY[1] + 16), s(CAN_BODY[2]), s(CAN_BODY[3] + 16)],
        radius=s(46), fill=(0, 0, 0, 130)), 18)
    layer, pos = vgradient(CAN_BODY, (96, 234, 220), (22, 140, 131), 46)
    body_mask_crop = body_mask.crop((s(CAN_BODY[0]), s(CAN_BODY[1]),
                                     s(CAN_BODY[2]), s(CAN_BODY[3])))
    layer.putalpha(Image.composite(layer.getchannel("A"), Image.new("L", layer.size, 0),
                                   body_mask_crop))
    canvas.alpha_composite(layer, pos)

    # 桶身边缘：只描在桶身外沿（含竖槽内壁），槽口因此有厚度
    outline = Image.new("L", (C, C), 0)
    od = ImageDraw.Draw(outline)
    od.rounded_rectangle([s(CAN_BODY[0]), s(CAN_BODY[1]), s(CAN_BODY[2]), s(CAN_BODY[3])],
                         radius=s(46), outline=255, width=s(2))
    for x0, y0, x1, y1 in CAN_SLOTS:
        od.rounded_rectangle([s(x0), s(y0), s(x1), s(y1)], radius=s(21), outline=255, width=s(2))
    outline = Image.composite(outline, Image.new("L", (C, C), 0), body_mask)
    edge = Image.new("RGBA", (C, C), (255, 255, 255, 0))
    edge.putalpha(outline.point(lambda v: int(v * 0.30)))
    canvas.alpha_composite(edge)

    # 桶身左侧竖向柔光：玻璃圆柱的反光。窄而亮的高光芯 + 一圈更宽更淡的散射，
    # 只用一层的话会糊成一团污渍而不是反光。
    for box, alpha, blur in (((414, 392, 452, 672), 78, 7),
                              ((396, 378, 476, 686), 26, 22)):
        sheen = Image.new("RGBA", (C, C), (0, 0, 0, 0))
        ImageDraw.Draw(sheen).rounded_rectangle(
            [s(box[0]), s(box[1]), s(box[2]), s(box[3])], radius=s(19), fill=(255, 255, 255, alpha))
        sheen = sheen.filter(ImageFilter.GaussianBlur(s(blur)))
        sheen.putalpha(Image.composite(sheen.getchannel("A"), Image.new("L", (C, C), 0), body_mask))
        canvas.alpha_composite(sheen)

    # 桶下方进度槽：代表「正在扫描」
    groove = (386, 754, 710, 778)
    overlay(canvas, lambda d: d.rounded_rectangle(
        [s(groove[0]), s(groove[1]), s(groove[2]), s(groove[3])], radius=s(12),
        fill=(255, 255, 255, 26)))
    blur_layer(canvas, lambda d: d.rounded_rectangle(
        [s(groove[0]), s(groove[1]), s(groove[0] + 164), s(groove[3])],
        radius=s(12), fill=(*TEAL, 120)), 12)
    overlay(canvas, lambda d: d.rounded_rectangle(
        [s(groove[0]), s(groove[1]), s(groove[0] + 156), s(groove[3])],
        radius=s(12), fill=TEAL + (235,)))
    # 扫描头：进度末端的一点高光
    blur_layer(canvas, lambda d: d.ellipse(
        [s(groove[0] + 140), s(groove[1] - 5), s(groove[0] + 172), s(groove[3] + 5)],
        fill=(150, 255, 244, 150)), 9)
    overlay(canvas, lambda d: d.ellipse(
        [s(groove[0] + 148), s(groove[1] + 3), s(groove[0] + 164), s(groove[3] - 3)],
        fill=(226, 255, 250, 255)))

    return canvas.resize((SIZE, SIZE), Image.LANCZOS)


def export(icon):
    os.makedirs(WORK, exist_ok=True)
    os.makedirs(ICONSET, exist_ok=True)
    os.makedirs(os.path.dirname(OUT_ICNS), exist_ok=True)
    os.makedirs(os.path.dirname(OUT_PNG), exist_ok=True)

    icon.save(OUT_PNG)
    icon.save(os.path.join(WORK, "icon_1024.png"))
    for base in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = base * scale
            name = f"icon_{base}x{base}{'@2x' if scale == 2 else ''}.png"
            icon.resize((px, px), Image.LANCZOS).save(os.path.join(ICONSET, name))

    subprocess.run(["iconutil", "-c", "icns", ICONSET, "-o", OUT_ICNS], check=True)

    tiles = (256, 128, 64, 32, 16)
    pad = 28
    sheet = Image.new("RGBA", (sum(tiles) + pad * (len(tiles) + 1), max(tiles) + pad * 2),
                      (32, 34, 38, 255))
    x = pad
    for px in tiles:
        sheet.alpha_composite(icon.resize((px, px), Image.LANCZOS),
                              (x, (sheet.height - px) // 2))
        x += px + pad
    sheet.save(os.path.join(WORK, "preview_sizes.png"))
    icon.resize((512, 512), Image.LANCZOS).save(os.path.join(WORK, "preview_512.png"))

    print("png :", OUT_PNG)
    print("icns:", OUT_ICNS, os.path.getsize(OUT_ICNS), "bytes")
    print("prev:", os.path.join(WORK, "preview_sizes.png"))


if __name__ == "__main__":
    export(build_icon())
