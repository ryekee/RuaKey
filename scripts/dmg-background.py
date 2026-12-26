#!/usr/bin/env python3
"""Draw the installer at 1x and 2x. Finder supplies the installer icon and filename."""
from pathlib import Path
import sys

from PIL import Image, ImageColor, ImageDraw, ImageFilter, ImageFont

W, H = 600, 380  # Include bleed for differences in Finder title bar height.
S = 4

PEACH = (250, 179, 135)
ICON = Path(__file__).resolve().parents[1] / "RuaKey/Assets.xcassets/AppIcon.appiconset/icon_256x256.png"


def box(x, y, w, h):
    return (x*S, y*S, (x+w)*S-1, (y+h)*S-1)


def gradient(height, start, end):
    start, end = ImageColor.getrgb(start), ImageColor.getrgb(end)
    strip = Image.new("RGB", (1, height*S))
    strip.putdata([tuple(round(a+(b-a)*i/(height*S-1)) for a,b in zip(start, end))
                   for i in range(height*S)])
    return strip.resize((W*S, height*S))


def key(canvas, cx, cy, legend):
    # Match the raised top and deep front skirt of the RuaKey keycap.
    d = ImageDraw.Draw(canvas)
    for width, height, offset, radius, color in [
        (94, 94, 1, 20, "#07070b"), (90, 90, 0, 18, "#393946"),
        (88, 88, 0, 17, "#12121c"), (74, 71, -8, 13, "#252533"),
        (70, 69, -9, 12, "#626274"), (68, 67, -9, 11, "#313141"),
        (64, 63, -9, 10, "#242432"),
    ]:
        rect = box(cx-width//2, cy-height//2+offset, width, height)
        d.rounded_rectangle(rect, radius*S, color)
    font = ImageFont.truetype("RuaKey/Resources/Fonts/DepartureMono-Regular.otf", 33*S)
    d.text((cx*S, (cy-9)*S), legend, "#bdbbc8", font, anchor="mm")


def render(update=False):
    canvas = gradient(H, "#090910", "#15151d")
    # ANSI stagger, relative to the installer at (300, 145).
    rows = [(50, 45, "234567"), (0, 145, "QWERTYU"), (25, 245, "ASDFGH"), (-25, 345, "ZXCVBNM")]
    for x, y, legends in rows:
        for i, legend in enumerate(legends):
            if legend != "R":
                key(canvas, x + i*100, y, legend)
    # Backlight follows the real keycap silhouette. Leave the switch empty
    # so dragging the app never reveals a second copy of its icon.
    mask = Image.new("L", canvas.size)
    # The source icon is opaque RGB with black corners.
    silhouette = Image.open(ICON).convert("L").point(lambda p: 255 if p else 0)
    mask.paste(silhouette.resize((92*S, 92*S)), (254*S, 99*S))
    for radius, strength in [(38, .46), (7, .85)]:
        glow = mask.filter(ImageFilter.GaussianBlur(radius*S))
        canvas.paste(PEACH, mask=glow.point(lambda p: p*strength))
    ImageDraw.Draw(canvas).rounded_rectangle(box(253, 98, 94, 94), 21*S, "#12121b")

    # Fade the keyboard into shadow towards the top and sides.
    shade = Image.new("L", (W, H))
    shade.putdata([round(min(225, 110*((y-145)/160)**2 + 145*((x-300)/300)**2))
                   for y in range(H) for x in range(W)])
    canvas.paste("#06060b", mask=shade.resize(canvas.size))

    if update:
        # The installer leaves the switch empty for Finder. The update panel
        # renders the same keycap here, with no installation instruction.
        cap = Image.open(ICON).convert("RGB").resize((84*S, 84*S))
        canvas.paste(cap, (258*S, 103*S), silhouette.resize(cap.size))
        return canvas.crop((0, 44*S, W*S, 246*S))

    fade = Image.new("L", (1, H))
    fade.putdata([round(235*min(1, max(0, (y-208)/75))**1.5) for y in range(H)])
    canvas.paste("#090910", mask=fade.resize(canvas.size))
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle(box(235, 202, 130, 24), 8*S, "#d8d7dc")
    font = ImageFont.truetype("RuaKey/Resources/Fonts/DepartureMono-Regular.otf", 16*S)
    draw.text((300*S, 285*S), "Double-click to install", PEACH, font, anchor="mm")
    return canvas


if __name__ == "__main__":
    out = Path(sys.argv[1])
    if "--update" in sys.argv:
        render(update=True).resize((1200, 404), Image.Resampling.LANCZOS).save(out)
        sys.exit(0)
    artwork = render()
    for scale, suffix in [(1, ""), (2, "@2x")]:
        artwork.resize((W*scale, H*scale), Image.Resampling.LANCZOS).save(
            out.with_stem(out.stem+suffix), dpi=(72*scale, 72*scale))
