#!/usr/bin/env python3
"""
把「可切换 app 图标」的原始满幅方图处理成 macOS 图标网格规格,供运行时 NSApp.applicationIconImage 用。

为什么需要:macOS 对 applicationIconImage(运行时图标)**不自动套圆角/缩放**(不像 bundle AppIcon 会被系统 mask)。
所以原始满幅方图在 Dock 里会又大、角又硬。本脚本把每张图缩进 macOS「图标网格」(1024 画布、824 内容、
四周 100 透明留白)并套 squircle(超椭圆 n=5)圆角 mask、角透明 —— 渲染出来就和默认图标 / 邻居 app 一致。

源真 = artwork/icon/(保持原始满幅,可重跑);输出 = RuaKey/Resources/Brand/(进 bundle)。
3D 源真 = artwork/icon/*-3d.origin.png。
3D 图保留完整透明物件轮廓，只适配同一 824 内容区域，不再叠加近似 squircle 裁切。
像素 R 由 render-brand.mjs 生成。typeR 和 3D 依赖 Pillow。

用法:  python3 scripts/process-app-icon-alternates.py
"""
import os, subprocess, argparse
from PIL import Image, ImageChops

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "artwork/icon")
DST = os.path.join(ROOT, "RuaKey/Resources/Brand")

CANVAS = 1024          # 输出画布
CONTENT = 824          # 内容(squircle)边长 → 四周各 100 透明留白(macOS 网格)
N = 5.0                # 超椭圆指数(≈Apple squircle 的连续曲率手感)
SS = 2                 # mask 超采样倍数,边缘抗锯齿

def squircle_mask(size, n, ss):
    """超椭圆 |x|^n + |y|^n <= 1 的 L mask,超采样后缩回求抗锯齿。"""
    big = size * ss
    m = Image.new("L", (big, big), 0)
    px = m.load()
    c = (big - 1) / 2.0
    r = big / 2.0
    for y in range(big):
        dy = abs((y - c) / r) ** n
        for x in range(big):
            if abs((x - c) / r) ** n + dy <= 1.0:
                px[x, y] = 255
    return m.resize((size, size), Image.LANCZOS)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only-3d", action="store_true", help="Only generate the two 3D additions")
    args = parser.parse_args()
    mask = None if args.only_3d else squircle_mask(CONTENT, N, SS)
    if not args.only_3d:
        subprocess.run(["node", os.path.join(ROOT, "scripts/render-brand.mjs")], check=True)
    srcs = [] if args.only_3d else [os.path.join(SRC, "ruakey-appicon-typeR.png")]
    off = (CANVAS - CONTENT) // 2
    for s in srcs:
        art = Image.open(s).convert("RGBA").resize((CONTENT, CONTENT), Image.LANCZOS)
        # 原有 alpha × squircle mask → 角透明、保留原图自身透明
        art.putalpha(ImageChops.multiply(art.split()[3], mask))
        canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
        canvas.paste(art, (off, off), art)
        out = os.path.join(DST, os.path.basename(s))
        canvas.save(out)
        print(f"✓ {os.path.basename(s)} → Brand/ (1024, 824 content, squircle)")

    for name in ("counter-3d", "typewriter-3d"):
        source = os.path.join(SRC, f"{name}.origin.png")
        art = Image.open(source).convert("RGBA")
        art.thumbnail((CONTENT, CONTENT), Image.LANCZOS)
        canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
        # Paste without an alpha mask: the source already carries alpha; applying it twice darkens edges.
        canvas.paste(art, ((CANVAS - art.width) // 2, (CANVAS - art.height) // 2))
        out = os.path.join(DST, f"ruakey-appicon-{name}.png")
        canvas.save(out)
        print(f"✓ ruakey-appicon-{name}.png → Brand/ (1024, 824 content, original silhouette)")

if __name__ == "__main__":
    main()
