#!/usr/bin/env python3
"""Generate the PNG assets for the Celestial Plymouth boot screen.

The theme lives in config/includes.chroot/usr/share/plymouth/themes/celestial
and uses Plymouth's "script" plugin, so the assets are tiny:

  logo.png      64x64 Celestial moon-and-star logo (same source as GRUB)
  title.png     "Celestial Linux" in Noto Sans Bold 32, white
  subtitle.png           "Starting up  .  Esc: boot messages" in Noto Sans Regular 16
  subtitle-shutdown.png  "Shutting down  .  Esc: boot messages" (poweroff/halt)
  subtitle-reboot.png    "Restarting  .  Esc: boot messages" (reboot)
  dot.png       8x8 Celestial blue spinner dot
  bar.png       1x8 Celestial blue top bar, scaled in celestial.script
  divider.png   1x2 header divider, scaled in celestial.script

The palette and Noto Sans sizes match the Celestial GRUB theme and crash
screen: #14181d background, #4040d9 blue bar, #5c5cee spinner, #232a33 divider,
#ffffff title and #93a0ae muted text.

usage: scripts/gen-plymouth-theme.py [--out DIR] [--rsvg-convert PATH]
                                     [--noto-dir DIR] [--skip-pngs]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw, ImageFont

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_OUT = os.path.join(
    REPO, "config/includes.chroot/usr/share/plymouth/themes/celestial"
)

BG = "#14181d"
BLUE = "#4040d9"
BLUE_LIGHT = "#5c5cee"
TRACK = "#232a33"
WHITE = "#ffffff"
MUTED = "#93a0ae"

TITLE = "Celestial Linux"
SUBTITLE_BOOT = "Starting up  \u00b7  Esc: boot messages"
SUBTITLE_SHUTDOWN = "Shutting down  \u00b7  Esc: boot messages"
SUBTITLE_REBOOT = "Restarting  \u00b7  Esc: boot messages"
FONT_DIRS = [
    "/usr/share/fonts/truetype/noto",
    "/usr/share/fonts/noto",
]


def rgb(hex_color):
    h = hex_color.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def find_font(noto_dir, name):
    candidates = []
    if noto_dir:
        candidates.append(noto_dir)
    candidates.extend(FONT_DIRS)
    for directory in candidates:
        path = os.path.join(directory, name)
        if os.path.isfile(path):
            return path
    sys.exit(f"gen-plymouth-theme: cannot find {name} (use --noto-dir)")


def text_png(text, font_path, size, color):
    font = ImageFont.truetype(font_path, size)
    probe = Image.new("RGBA", (1, 1), (0, 0, 0, 0))
    box = ImageDraw.Draw(probe).textbbox((0, 0), text, font=font)
    width = max(1, box[2] - box[0] + 2)
    height = max(1, box[3] - box[1] + 2)
    img = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    draw.text((1 - box[0], 1 - box[1]), text, font=font,
              fill=rgb(color) + (255,))
    return img


def make_logo(rsvg):
    tmp = tempfile.mkdtemp(prefix="celestial-plymouth-logo.")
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
        return Image.open(fallback).convert("RGBA").resize((64, 64),
                                                           Image.LANCZOS)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def make_dot(size=8, scale=4):
    big = Image.new("RGBA", (size * scale, size * scale), (0, 0, 0, 0))
    draw = ImageDraw.Draw(big)
    pad = scale
    draw.ellipse((pad, pad, size * scale - pad - 1,
                  size * scale - pad - 1),
                 fill=rgb(BLUE_LIGHT) + (255,))
    return big.resize((size, size), Image.LANCZOS)


def make_solid(width, height, color):
    return Image.new("RGBA", (width, height), rgb(color) + (255,))


def write_pngs(outdir, rsvg, noto_dir):
    os.makedirs(outdir, exist_ok=True)
    make_logo(rsvg).save(os.path.join(outdir, "logo.png"), optimize=True)
    text_png(TITLE, find_font(noto_dir, "NotoSans-Bold.ttf"), 32, WHITE).save(
        os.path.join(outdir, "title.png"), optimize=True)
    subtitle_font = find_font(noto_dir, "NotoSans-Regular.ttf")
    for name, text in (
        ("subtitle.png", SUBTITLE_BOOT),
        ("subtitle-shutdown.png", SUBTITLE_SHUTDOWN),
        ("subtitle-reboot.png", SUBTITLE_REBOOT),
    ):
        text_png(text, subtitle_font, 16, MUTED).save(
            os.path.join(outdir, name), optimize=True)
    make_dot().save(os.path.join(outdir, "dot.png"), optimize=True)
    make_solid(1, 8, BLUE).save(os.path.join(outdir, "bar.png"),
                                optimize=True)
    make_solid(1, 2, TRACK).save(os.path.join(outdir, "divider.png"),
                                 optimize=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default=DEFAULT_OUT,
                        help="output theme folder")
    parser.add_argument("--rsvg-convert", default="rsvg-convert")
    parser.add_argument("--noto-dir", default=None)
    parser.add_argument("--skip-pngs", action="store_true")
    args = parser.parse_args()
    if not args.skip_pngs:
        write_pngs(args.out, args.rsvg_convert, args.noto_dir)
        print(f"gen-plymouth-theme: wrote PNG assets to {args.out}")


if __name__ == "__main__":
    main()
