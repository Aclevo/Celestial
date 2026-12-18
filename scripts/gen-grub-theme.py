#!/usr/bin/env python3
"""Generate the raster assets and GRUB fonts for the Celestial GRUB theme.

The theme is shipped in two places so the live ISO and an installed system use
the same look:

  config/bootloaders/grub-pc/live-theme
  config/includes.chroot/usr/share/grub/themes/celestial

Both folders also hold the hand-written theme.txt.  This script writes the PNG
assets (background, logo, nine-slice selection/progress/scrollbar pixmaps) and,
when a grub-mkfont binary and the Noto Sans fonts are available, the PF2 fonts.

usage: scripts/gen-grub-theme.py [--out DIR]... [--grub-mkfont PATH]
                                 [--noto-dir DIR] [--rsvg-convert PATH]
                                 [--skip-fonts] [--skip-pngs]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_OUTS = [
    os.path.join(REPO, "config/bootloaders/grub-pc/live-theme"),
    os.path.join(REPO, "config/includes.chroot/usr/share/grub/themes/celestial"),
]

# Palette shared with the recover/crash screens and SDDM theme.
BG = "#14181d"
PANEL = "#1a2027"
TRACK = "#232a33"
BORDER = "#33404e"
WHITE = "#ffffff"
BODY = "#cfd8e3"
MUTED = "#93a0ae"
YELLOW = "#f2d44c"
BLUE = "#4040d9"
BLUE_LIGHT = "#5c5cee"
SELECTED = "#283082"

# Fonts: family name and size.  theme.txt refers to the exact pf2 names
# "Noto Sans Bold 32", "Noto Sans Bold 22" and "Noto Sans Regular 16".
FONTS = [
    ("NotoSans-Bold-32.pf2", "NotoSans-Bold.ttf", "Noto Sans", 32),
    ("NotoSans-Bold-22.pf2", "NotoSans-Bold.ttf", "Noto Sans", 22),
    ("NotoSans-Regular-16.pf2", "NotoSans-Regular.ttf", "Noto Sans", 16),
]
FONT_RANGE = "0x20-0x7e,0xa0-0xff,0x2013-0x2014,0x2018-0x201d,0x2022-0x2022,0x2026-0x2026"


def rgb(hex_color):
    h = hex_color.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def rounded(size, fill, outline=None, width=0, radius=0, scale=4):
    """Draw a rounded box at 4x and downsample for clean edges."""
    w, h = size
    big = Image.new("RGBA", (w * scale, h * scale), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    d.rounded_rectangle(
        (0, 0, w * scale - 1, h * scale - 1),
        radius=radius * scale,
        fill=rgb(fill) + (255,),
        outline=(rgb(outline) + (255,)) if outline else None,
        width=width * scale,
    )
    return big.resize((w, h), Image.LANCZOS)


def write_slices(outdir, prefix, fill, outline, border, radius, corner_w, corner_h=None, scale=4):
    """Write the nine pixmaps of a GRUB box style (prefix_c.png etc)."""
    if corner_h is None:
        corner_h = corner_w
    full_w = corner_w * 2 + 1
    full_h = corner_h * 2 + 1
    box = rounded((full_w, full_h), fill, outline, border, radius, scale=scale)
    pieces = {
        "nw": (0, 0, corner_w, corner_h),
        "n": (corner_w, 0, corner_w + 1, corner_h),
        "ne": (corner_w + 1, 0, full_w, corner_h),
        "w": (0, corner_h, corner_w, corner_h + 1),
        "c": (corner_w, corner_h, corner_w + 1, corner_h + 1),
        "e": (corner_w + 1, corner_h, full_w, corner_h + 1),
        "sw": (0, corner_h + 1, corner_w, full_h),
        "s": (corner_w, corner_h + 1, corner_w + 1, full_h),
        "se": (corner_w + 1, corner_h + 1, full_w, full_h),
    }
    for name, box_rect in pieces.items():
        img = box.crop(box_rect)
        img.save(os.path.join(outdir, f"{prefix}_{name}.png"), optimize=True)


def make_background():
    w, h = 1920, 1080
    img = Image.new("RGB", (w, h), rgb(BG))
    d = ImageDraw.Draw(img)
    # Celestial blue line across the top, like the recovery and crash screens.
    d.rectangle((0, 0, w, 8), fill=rgb(BLUE))
    # Header divider (5% from each side, at 170 px).
    d.line((96, 170, w - 96, 170), fill=rgb(TRACK), width=2)
    # Menu panel behind the boot_menu box: left 5%, width 90%, top 19%,
    # height 55% on a 1920x1080 screen.
    panel = rounded((1728, 594), PANEL, BORDER, 2, 18, scale=2).convert("RGB")
    img.paste(panel, (96, 205))
    return img


def make_logo(rsvg):
    tmp = tempfile.mkdtemp(prefix="celestial-grub-logo.")
    png = os.path.join(tmp, "logo.png")
    try:
        src = os.path.join(REPO, "assets/svg/Celestial.svg")
        if rsvg and shutil.which(rsvg):
            subprocess.run(
                [rsvg, "-w", "64", "-h", "64", "-o", png, src],
                check=True,
            )
            return Image.open(png).convert("RGBA")
        fallback = os.path.join(REPO, "assets/png/Celestial.png")
        return Image.open(fallback).convert("RGBA").resize((64, 64), Image.LANCZOS)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def write_pngs(outdir, rsvg):
    os.makedirs(outdir, exist_ok=True)
    make_background().save(os.path.join(outdir, "background.png"), optimize=True)
    make_logo(rsvg).save(os.path.join(outdir, "logo.png"), optimize=True)

    # Selected boot entry: dark blue box with the crash screen's yellow
    # outline (recovery Crash Restart options selection).
    # Horizontal slice is wider than the vertical one, so the text sits inset
    # in the highlight bar without making the bar taller than one menu row.
    write_slices(outdir, "select", SELECTED, YELLOW, 2, 5, 16, 5)
    # Timeout progress bar: dark track with a Celestial blue fill.
    write_slices(outdir, "progress_bar", TRACK, BORDER, 2, 6, 12)
    write_slices(outdir, "progress_highlight", BLUE_LIGHT, BLUE_LIGHT, 0, 6, 12)


def write_fonts(outdir, mkfont, noto_dir):
    if not mkfont or not os.path.exists(mkfont):
        sys.exit(f"gen-grub-theme: grub-mkfont not found: {mkfont}")
    for out_name, src_name, family, size in FONTS:
        src = os.path.join(noto_dir, src_name)
        if not os.path.isfile(src):
            sys.exit(f"gen-grub-theme: missing font source: {src}")
        dst = os.path.join(outdir, out_name)
        subprocess.run(
            [mkfont, "-s", str(size), "-r", FONT_RANGE,
             "-n", family, "-o", dst, src],
            check=True,
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", action="append", default=None,
                        help="output folder (repeatable; default: both theme folders)")
    parser.add_argument("--grub-mkfont", default="grub-mkfont")
    parser.add_argument(
        "--noto-dir",
        default="/usr/share/fonts/truetype/noto",
    )
    parser.add_argument("--rsvg-convert", default="rsvg-convert")
    parser.add_argument("--skip-fonts", action="store_true")
    parser.add_argument("--skip-pngs", action="store_true")
    args = parser.parse_args()
    outs = args.out or DEFAULT_OUTS

    for out in outs:
        os.makedirs(out, exist_ok=True)
        if not args.skip_pngs:
            write_pngs(out, args.rsvg_convert)
            print(f"gen-grub-theme: wrote PNG assets to {out}")
        if not args.skip_fonts:
            write_fonts(out, args.grub_mkfont, args.noto_dir)
            print(f"gen-grub-theme: wrote PF2 fonts to {out}")


if __name__ == "__main__":
    main()
