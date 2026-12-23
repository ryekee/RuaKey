#!/usr/bin/env python3
"""Generate the RuaKey DMG background — on-brand dark canvas (design v3.1) with a
"drag the app into Applications" arrow. Output is window-sized (640x400 points);
we render at 2x and the caller hands both reps to create-dmg for retina crispness.

Design language (artwork/DESIGN.md v3.1): Catppuccin Mocha base, Departure Mono
display wordmark, peach `domKeys` accent, subtle terminal corner brackets. The
brand mark is the pixel R keycap from the app icon set.

Usage:  dmg-background.py <out.png> <version> [brand_icon.png]
Writes <out.png> (640x400) and <out>@2x.png (1280x800).
"""
import sys
from PIL import Image, ImageDraw, ImageFont

OUT = sys.argv[1]
VERSION = sys.argv[2] if len(sys.argv) > 2 else ""
# 3rd arg = brand icon (the app icon). Default to the appiconset 256px rep so the
# DMG header shows the SAME icon the user drags. Use LANCZOS for rendered keycap art.
ICON = sys.argv[3] if len(sys.argv) > 3 else "RuaKey/Assets.xcassets/AppIcon.appiconset/icon_256x256.png"

# Catppuccin Mocha (matches RKColor). Double-track: peach = keys/brand accent.
BASE = (0x18, 0x18, 0x25)
DOMKEYS = (0xFA, 0xB3, 0x87)   # peach — brand accent
TEXT2 = (0xA6, 0xAD, 0xC8)     # textSecondary
TEXT3 = (0x7F, 0x84, 0x9C)     # textTertiary
FRAME = (0x31, 0x32, 0x44)     # separator / overlay

W, H = 640, 400
SCALE = 2  # render at 2x, caller uses the @2x file for retina

DEPARTURE = "RuaKey/Resources/Fonts/DepartureMono-Regular.otf"


def font(size, mono=True, display=False):
    if display:
        try:
            return ImageFont.truetype(DEPARTURE, size)
        except OSError:
            pass  # fall through to system mono
    candidates = (
        ["/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/Monaco.ttf"]
        if mono else
        ["/System/Library/Fonts/SFNS.ttf", "/Library/Fonts/Arial.ttf"]
    )
    for path in candidates:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            continue
    return ImageFont.load_default()


def centered(draw, cx, y, text, fnt, fill):
    l, t, r, b = draw.textbbox((0, 0), text, font=fnt)
    draw.text((cx - (r - l) / 2, y), text, font=fnt, fill=fill)


def render(scale):
    w, h = W * scale, H * scale
    img = Image.new("RGB", (w, h), BASE)
    d = ImageDraw.Draw(img)

    def s(v):  # scale a point-space value
        return int(round(v * scale))

    # terminal corner brackets — subtle framing, evokes the dashboard aesthetic
    m, ln, lw = s(16), s(14), max(1, scale)
    for cx, cy, dx, dy in [(m, m, 1, 1), (w - m, m, -1, 1),
                           (m, h - m, 1, -1), (w - m, h - m, -1, -1)]:
        d.line([(cx, cy), (cx + dx * ln, cy)], fill=FRAME, width=lw)
        d.line([(cx, cy), (cx, cy + dy * ln)], fill=FRAME, width=lw)

    # brand mark = the real v3 app icon (LANCZOS; rounded to soften opaque corners)
    top = s(30)
    try:
        side = s(50)
        icon = Image.open(ICON).convert("RGBA").resize((side, side), Image.LANCZOS)
        mask = Image.new("L", (side, side), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, side - 1, side - 1],
                                               radius=s(11), fill=255)
        img.paste(icon, (w // 2 - side // 2, top), mask)
        top += side + s(14)
    except OSError:
        pass

    # wordmark in Departure Mono (display font), peach
    centered(d, w / 2, top, "RUAKEY", font(s(26), display=True), DOMKEYS)
    centered(d, w / 2, top + s(34), "Knows how you type, never what you type.",
             font(s(12), mono=False), TEXT2)

    # pixel arrow between the app icon (~x150) and Applications (~x490), aligned
    # with the icon glyph centers (~y202). Chunky staircase sprite — hard-edged
    # cells (no AA) to match the Departure/pixel-paw vibe. cell is even @2x so the
    # LANCZOS 1x downscale halves cleanly.
    cell = s(6)          # pixel size
    shaft = 20           # shaft length (cells)
    tip = 5              # arrowhead depth (cells)
    half = 3             # arrowhead half-height (cells) → head = 2*half+1 tall
    ax0 = (w - (shaft + tip) * cell) // 2   # centered horizontally
    ay = s(202)
    for off in range(-half, half + 1):
        span = tip - abs(off)               # head cells beyond the shaft, this row
        if abs(off) <= 1:                   # shaft rows: full shaft + head
            left, right = 0, shaft + max(span, 0)
        elif span > 0:                      # flared head-base rows
            left, right = shaft, shaft + span
        else:
            continue
        x_l, x_r = ax0 + left * cell, ax0 + right * cell
        y_t = ay + off * cell - cell // 2
        d.rectangle([x_l, y_t, x_r - 1, y_t + cell - 1], fill=DOMKEYS)

    foot = "// v" + VERSION + " · " if VERSION else "// "
    centered(d, w / 2, s(336),
             foot + "Developer ID signed · Apple notarized",
             font(s(11)), TEXT3)
    return img


hi = render(SCALE)
lo = hi.resize((W, H), Image.LANCZOS)
lo.save(OUT)
at2x = OUT.rsplit(".", 1)[0] + "@2x.png"
hi.save(at2x)
print(f"wrote {OUT} ({W}x{H}) + {at2x} ({W*SCALE}x{H*SCALE})")
