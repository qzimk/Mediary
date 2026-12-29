#!/usr/bin/env python3
"""生成 NSIS 安装窗口品牌图（MUI2 尺寸，24-bit BMP）。

颜色取 app neutral-dark token（palette.dart）：canvas 090909 /
surface2 181818 / surface3 212121 / text1 F4F4F4 / text3 A8A8A8。
改 token 后重跑本脚本再打包。需要 Pillow 与仓库自带 NotoSansSC。
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).parent / "assets"
FONT = ROOT / "app/assets/fonts/NotoSansSC-Regular.otf"
FONT_B = ROOT / "app/assets/fonts/NotoSansSC-Bold.otf"
CANVAS, SURF2, SURF3 = (9, 9, 9), (24, 24, 24), (33, 33, 33)
TEXT1, TEXT3, LINE = (244, 244, 244), (168, 168, 168), (58, 58, 58)


def gradient(w, h, top, bottom):
    img = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        d.line([(0, y), (w, y)], fill=tuple(
            round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return img


def draw_m(d, cx, cy, s, width, color=TEXT1):
    """应用图标的 M 折线：两竖 + 中间 V，圆头。"""
    x0, x1, y0, y1 = cx - s / 2, cx + s / 2, cy - s / 2, cy + s / 2
    pts = [(x0, y1), (x0, y0), (cx, cy + s * 0.08), (x1, y0), (x1, y1)]
    d.line(pts, fill=color, width=width, joint="curve")
    r = width / 2
    for x, y in (pts[0], pts[-1]):
        d.ellipse([x - r, y - r, x + r, y + r], fill=color)


def center_text(d, cx, y, text, font, color):
    box = d.textbbox((0, 0), text, font=font)
    d.text((cx - (box[2] - box[0]) / 2, y), text, font=font, fill=color)


def wizard():
    # MUI 欢迎/完成页左图 164x314
    img = gradient(164, 314, SURF2, CANVAS)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([32, 52, 132, 152], radius=22, fill=SURF3,
                        outline=LINE, width=1)
    draw_m(d, 82, 102, 62, 9)
    center_text(d, 82, 172, "Mediary", ImageFont.truetype(str(FONT_B), 24), TEXT1)
    center_text(d, 82, 206, "One Library.", ImageFont.truetype(str(FONT), 11), TEXT3)
    center_text(d, 82, 222, "Every Format.", ImageFont.truetype(str(FONT), 11), TEXT3)
    d.line([(52, 262), (112, 262)], fill=LINE, width=1)
    center_text(d, 82, 272, "本地优先智能媒体库", ImageFont.truetype(str(FONT), 10), TEXT3)
    img.save(OUT / "wizard.bmp")


def header():
    # MUI 内页页眉图 150x57（右置）
    img = gradient(150, 57, SURF2, SURF2)
    d = ImageDraw.Draw(img)
    draw_m(d, 132, 28, 26, 4)
    img.save(OUT / "header.bmp")


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    wizard()
    header()
    print("wrote", OUT / "wizard.bmp", OUT / "header.bmp")
