#!/usr/bin/env python3
"""FileGent 图标：深色玻璃圆角底、青蓝立体文件夹。播放键已移除，保持文件管理定位。"""
import os
import subprocess
import math
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "assets")
ICONSET = os.path.join(ASSETS, "AppIcon.iconset")
S = 3
BASE = 1024
W = BASE * S


def rgba(hex_value, alpha=255):
    value = hex_value.lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), alpha)


def vertical_gradient(size, top, bottom):
    grad = Image.new("RGBA", (1, size))
    for y in range(size):
        t = y / max(1, size - 1)
        grad.putpixel((0, y), tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)) + (255,))
    return grad.resize((size, size))


def squircle_mask(size, radius, box=None):
    """Apple 标准网格：1024 画布、824 板面（左右各留 100）、圆角约为板面的 22.5%。"""
    mask = Image.new("L", (size * 2, size * 2), 0)
    b = [0, 0, size * 2 - 1, size * 2 - 1] if box is None else [box[0] * 2, box[1] * 2, box[2] * 2, box[3] * 2]
    ImageDraw.Draw(mask).rounded_rectangle(b, radius=radius * 2, fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def radial_glow(size, center, radius, color):
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(glow)
    for i in range(12):
        t = i / 11
        r = radius * (1 - t * 0.9)
        alpha = int(color[3] * (1 - t) ** 2)
        draw.ellipse([center[0] - r, center[1] - r, center[0] + r, center[1] + r],
                     fill=color[:3] + (alpha,))
    return glow.filter(ImageFilter.GaussianBlur(size // 24))


def main():
    canvas = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    box = [100 * S, 100 * S, 924 * S, 924 * S]
    radius = 185 * S

    # 底部投影
    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.rounded_rectangle([box[0] + 6 * S, box[1] + 16 * S, box[2] + 6 * S, box[3] + 18 * S],
                         radius=radius, fill=(0, 0, 0, 150))
    # 投影只留在板面内：Apple 网格里 824 之外应保持透明，否则启动台里会显得比别的图标大
    shadow = shadow.filter(ImageFilter.GaussianBlur(26 * S))
    smask = squircle_mask(W, radius, box)
    shadow.putalpha(Image.composite(shadow.split()[-1], Image.new("L", (W, W), 0), smask))
    canvas = Image.alpha_composite(canvas, shadow)

    # 玻璃底
    glass = vertical_gradient(W, rgba("#202838")[:3], rgba("#07090F")[:3])
    glass = Image.alpha_composite(glass, radial_glow(W, (430 * S, 330 * S), 520 * S, rgba("#2E8CFF", 90)))
    mask = squircle_mask(W, radius, box)
    canvas = Image.alpha_composite(canvas, Image.composite(glass, Image.new("RGBA", (W, W), (0, 0, 0, 0)), mask))

    # 外圈亮边与顶部柔光
    rim = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    rd = ImageDraw.Draw(rim)
    rd.rounded_rectangle(box, radius=radius, outline=(255, 255, 255, 34), width=max(2, int(2.2 * S)))
    canvas = Image.alpha_composite(canvas, rim)

    top_glow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    tg = ImageDraw.Draw(top_glow)
    tg.rounded_rectangle([box[0] + 18 * S, box[1] + 14 * S, box[2] - 18 * S, box[1] + 250 * S],
                         radius=160 * S, fill=(255, 255, 255, 20))
    canvas = Image.alpha_composite(canvas, top_glow.filter(ImageFilter.GaussianBlur(30 * S)))

    # 文件夹后片
    tab_box = [286 * S, 322 * S, 700 * S, 486 * S]
    tab_grad = vertical_gradient(W, rgba("#2E7BE8")[:3], rgba("#16479C")[:3])
    tab_mask = Image.new("L", (W, W), 0)
    ImageDraw.Draw(tab_mask).rounded_rectangle(tab_box, radius=36 * S, fill=255)
    canvas = Image.alpha_composite(canvas, Image.composite(tab_grad, Image.new("RGBA", (W, W), (0, 0, 0, 0)), tab_mask))

    # 文件夹主体
    body_box = [246 * S, 402 * S, 778 * S, 736 * S]
    body_grad = vertical_gradient(W, rgba("#67C8FF")[:3], rgba("#1670F2")[:3])
    body_mask = Image.new("L", (W, W), 0)
    ImageDraw.Draw(body_mask).rounded_rectangle(body_box, radius=46 * S, fill=255)
    canvas = Image.alpha_composite(canvas, Image.composite(body_grad, Image.new("RGBA", (W, W), (0, 0, 0, 0)), body_mask))

    # 顶部翻盖唇线
    lip = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ld = ImageDraw.Draw(lip)
    ld.rounded_rectangle([258 * S, 412 * S, 766 * S, 456 * S], radius=22 * S, fill=(255, 255, 255, 66))
    ld.rounded_rectangle([258 * S, 456 * S, 766 * S, 472 * S], radius=8 * S, fill=(10, 32, 70, 40))
    canvas = Image.alpha_composite(canvas, lip)

    # 底部内阴影，增加厚度
    depth = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    dd = ImageDraw.Draw(depth)
    dd.rounded_rectangle([246 * S, 650 * S, 778 * S, 736 * S], radius=46 * S, fill=(6, 26, 68, 70))
    canvas = Image.alpha_composite(canvas, depth.filter(ImageFilter.GaussianBlur(12 * S)))

    # 文件夹描边
    edge = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ed = ImageDraw.Draw(edge)
    ed.rounded_rectangle(body_box, radius=46 * S, outline=(210, 240, 255, 70), width=max(2, int(1.8 * S)))
    canvas = Image.alpha_composite(canvas, edge)

    # 细碎星点
    dots = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    nd = ImageDraw.Draw(dots)
    for x, y, rr, a in [(330, 236, 4, 50), (352, 262, 2, 35), (724, 200, 3, 45), (262, 700, 2, 30)]:
        nd.ellipse([(x - rr) * S, (y - rr) * S, (x + rr) * S, (y + rr) * S], fill=(190, 230, 255, a))
    canvas = Image.alpha_composite(canvas, dots)

    icon = canvas.resize((BASE, BASE), Image.LANCZOS)
    os.makedirs(ASSETS, exist_ok=True)
    icon.save(os.path.join(ASSETS, "icon-1024.png"))

    if os.path.isdir(ICONSET):
        for name in os.listdir(ICONSET):
            os.remove(os.path.join(ICONSET, name))
    os.makedirs(ICONSET, exist_ok=True)
    names = {
        16: ["icon_16x16.png"], 32: ["icon_16x16@2x.png", "icon_32x32.png"],
        64: ["icon_32x32@2x.png"], 128: ["icon_128x128.png"],
        256: ["icon_128x128@2x.png", "icon_256x256.png"],
        512: ["icon_256x256@2x.png", "icon_512x512.png"],
        1024: ["icon_512x512@2x.png"],
    }
    for size, files in names.items():
        resized = icon.resize((size, size), Image.LANCZOS)
        for name in files:
            resized.save(os.path.join(ICONSET, name))
    subprocess.run(["iconutil", "-c", "icns", ICONSET, "-o", os.path.join(ASSETS, "AppIcon.icns")], check=True)
    print("icon ->", os.path.join(ASSETS, "AppIcon.icns"))


if __name__ == "__main__":
    main()
