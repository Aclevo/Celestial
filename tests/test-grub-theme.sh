#!/bin/bash
# Unit test for the Celestial GRUB theme: assets, theme.txt, live ISO menu
# setup, installed-system drop-in, update allow lists and the prepare-calamares
# binary pass.  No root, Btrfs or QEMU needed.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LIVE=$REPO/config/bootloaders/grub-pc/live-theme
INSTALLED=$REPO/config/includes.chroot/usr/share/grub/themes/celestial
DROPIN=$REPO/config/includes.chroot/etc/default/grub.d/99-celestial-theme.cfg
LIVE_CFG=$REPO/config/bootloaders/grub-pc/grub.cfg
T=$(mktemp -d /var/tmp/test-grub-theme.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# ---- assets in both theme folders -----------------------------------------
for dir in "$LIVE" "$INSTALLED"; do
	name=${dir##*/}
	[ -f "$dir/theme.txt" ] && ok "$name has theme.txt" || bad "$name has no theme.txt"
	for f in background.png logo.png \
		NotoSans-Bold-32.pf2 NotoSans-Bold-22.pf2 NotoSans-Regular-16.pf2; do
		[ -f "$dir/$f" ] && ok "$name has $f" || bad "$name has no $f"
	done
	for prefix in select progress_bar progress_highlight; do
		for piece in c n s e w nw ne sw se; do
			[ -f "$dir/${prefix}_${piece}.png" ] ||
				bad "$name has no ${prefix}_${piece}.png"
		done
	done
	ok "$name has all nine-slice pixmaps"
	# Keep the ISO small: the whole theme folder is about 50 KiB.
	bytes=$(du -sb "$dir" | cut -f1)
	[ "$bytes" -lt 120000 ] && ok "$name is small ($bytes bytes)" ||
		bad "$name is too large ($bytes bytes)"
done

# The two copies must stay identical so the live and installed menus match.
if diff -rq "$LIVE" "$INSTALLED" >/dev/null; then
	ok "live and installed theme folders are identical"
else
	bad "live and installed theme folders differ"
fi

# ---- PNG dimensions and palette -------------------------------------------
python3 - "$LIVE" <<'PY'
import os
import sys
from PIL import Image

d = sys.argv[1]
fails = 0

def check(cond, msg):
    global fails
    if cond:
        print("ok:", msg)
    else:
        print("FAIL:", msg, file=sys.stderr)
        fails += 1

def colors(path, mode="RGBA"):
    im = Image.open(os.path.join(d, path)).convert(mode)
    return im, {c for _, c in im.getcolors(maxcolors=1000000)}

bg, cs = colors("background.png", "RGB")
check(bg.size == (1920, 1080), "background.png is 1920x1080")
check((20, 24, 29) in cs, "background uses Celestial dark #14181d")
check((64, 64, 217) in cs, "background uses Celestial blue #4040d9")
logo = Image.open(os.path.join(d, "logo.png"))
check(logo.size == (64, 64), "logo.png is 64x64")
_, sc = colors("select_c.png")
check((40, 48, 130, 255) in sc, "selection box fill uses #283082")
_, sn = colors("select_n.png")
check(any(r > 200 and g > 180 and b < 130 for r, g, b, a in sn),
      "selection box border uses yellow")
_, hc = colors("progress_highlight_c.png")
check((92, 92, 238, 255) in hc, "progress fill uses #5c5cee")
_, bc = colors("progress_bar_c.png")
check((35, 42, 51, 255) in bc, "progress track uses #232a33")
sys.exit(1 if fails else 0)
PY

# ---- theme.txt ------------------------------------------------------------
theme=$(cat "$LIVE/theme.txt")
for needle in \
	'desktop-color: "#14181d"' 'desktop-image: "background.png"' \
	'title-text: ""' 'item_color = "#cfd8e3"' \
	'selected_item_color = "#ffffff"' \
	'selected_item_pixmap_style = "select_*.png"' \
	'bar_style = "progress_bar_*.png"' \
	'highlight_style = "progress_highlight_*.png"' \
	'id = "__timeout__"' '@TIMEOUT_NOTIFICATION_LONG@' \
	'font = "Noto Sans Bold 32"' 'item_font = "Noto Sans Bold 22"' \
	'font = "Noto Sans Regular 16"' 'Celestial Linux 5.2.2 (Debian 13.8)'; do
	printf '%s' "$theme" | grep -Fq -- "$needle" &&
		ok "theme.txt has: $needle" || bad "theme.txt missing: $needle"
done
# GRUB rejects decimal percentages with "unrecognized number".
if printf '%s' "$theme" | grep -Eq '[0-9]+\.[0-9]+%'; then
	bad "theme.txt has a decimal percentage"
else
	ok "theme.txt uses integer percentages only"
fi
# Every image pattern and file named in theme.txt must exist.
python3 - "$LIVE" <<'PY'
import glob
import os
import re
import sys

d = sys.argv[1]
text = open(os.path.join(d, "theme.txt"), encoding="utf-8").read()
fails = 0
for name in re.findall(r'"([^"]+\.png)"', text):
    pattern = os.path.join(d, name)
    if "*" in name:
        if not glob.glob(pattern):
            print("FAIL: theme.txt pattern has no files:", name, file=sys.stderr)
            fails += 1
    elif not os.path.isfile(pattern):
        print("FAIL: theme.txt image is missing:", name, file=sys.stderr)
        fails += 1
# Every font name used in theme.txt must be the internal name of a pf2 file.
pf2_names = set()
for path in glob.glob(os.path.join(d, "*.pf2")):
    data = open(path, "rb").read()
    m = re.search(rb"PFF2NAME....([^\x00]+)", data, re.S)
    if m:
        pf2_names.add(m.group(1).decode("utf-8", "replace"))
for font in re.findall(r'font\s*=\s*"([^"]+)"', text):
    if font not in pf2_names:
        print("FAIL: theme font not in pf2 files:", font, pf2_names, file=sys.stderr)
        fails += 1
if fails == 0:
    print("ok: theme.txt images and fonts all resolve")
sys.exit(1 if fails else 0)
PY

# ---- live ISO grub.cfg ----------------------------------------------------
for needle in \
	'if [ -f $prefix/unicode.pf2 ]' \
	'if loadfont $celestial_theme/NotoSans-Bold-22.pf2' \
	'if insmod png' 'if insmod gfxterm' 'if terminal_output gfxterm' \
	'if insmod gfxmenu' 'set theme=$celestial_theme/theme.txt' \
	'set menu_color_normal=light-gray/black' \
	'menuentry "Celestial Recovery" --hotkey=r' \
	'menuentry "Install Celestial (Calamares)" --hotkey=i'; do
	grep -Fq -- "$needle" "$LIVE_CFG" &&
		ok "live grub.cfg has: $needle" || bad "live grub.cfg missing: $needle"
done
# The theme must never be set outside the guarded block.
if grep -Eq '^set theme=' "$LIVE_CFG"; then
	bad "live grub.cfg sets the theme unconditionally"
else
	ok "live grub.cfg sets the theme only inside the guarded block"
fi

# ---- installed-system drop-in ---------------------------------------------
sh -n "$DROPIN" && ok "installed theme drop-in parses" ||
	bad "installed theme drop-in has a syntax error"
for needle in \
	'/usr/share/grub/themes/celestial/theme.txt' \
	'/usr/share/grub/themes/celestial/background.png' \
	'GRUB_THEME="/usr/share/grub/themes/celestial/theme.txt"'; do
	grep -Fq -- "$needle" "$DROPIN" &&
		ok "theme drop-in has: $needle" || bad "theme drop-in missing: $needle"
done
if grep -Eq '^[[:space:]]*GRUB_TERMINAL' "$DROPIN"; then
	bad "theme drop-in overrides GRUB_TERMINAL"
else
	ok "theme drop-in leaves GRUB_TERMINAL alone"
fi

# ---- update allow lists ---------------------------------------------------
python3 - "$REPO" <<'PY'
import importlib.machinery
import importlib.util
import os
import sys

repo = sys.argv[1]

def load(name, rel):
    loader = importlib.machinery.SourceFileLoader(
        name, os.path.join(repo, "config/includes.chroot", rel))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod

iso = load("iso_update", "usr/local/sbin/celestial-iso-update")
comp = load("component_apply", "usr/local/sbin/celestial-component-apply")
paths = ["etc/default/grub.d/99-celestial-theme.cfg"]
theme_dir = os.path.join(repo, "config/includes.chroot/usr/share/grub/themes/celestial")
for name in sorted(os.listdir(theme_dir)):
    paths.append("usr/share/grub/themes/celestial/" + name)
for rel in paths:
    assert not iso.denied(rel), f"ISO update denies {rel}"
    assert not comp.denied(rel), f"component apply denies {rel}"
print(f"ok: ISO and component updates allow {len(paths)} theme paths")
PY

# ---- prepare-calamares binary pass on a fake binary tree ------------------
bin=$T/binary
mkdir -p "$bin/isolinux" "$bin/boot/grub/live-theme" "$bin/live" "$bin/pool" "$bin/.disk"
printf 'Celestial Linux 5.2.2 (Debian 13.8) - Live amd64 Binary\n' >"$bin/.disk/info"
: >"$bin/live/vmlinuz-6.12.1"
: >"$bin/live/initrd.img-6.12.1"
: >"$bin/live/dummy.squashfs"
cat >"$bin/isolinux/live.cfg" <<'EOF'
label live-amd64-english
	menu label ^Live (amd64) (English)
	linux /live/vmlinuz-6.12.1
	initrd /live/initrd.img-6.12.1
	append boot=live config

menu begin advanced
	label memtest
		menu label ^Memory test
		linux /live/memtest
menu end
EOF
cat >"$bin/boot/grub/grub.cfg" <<'EOF'
set default=0
set timeout=5
set timeout_style=menu
loadfont $prefix/dejavu-bold-16.pf2
insmod gfxterm
set theme=/boot/grub/live-theme/theme.txt
terminal_output gfxterm

# Live boot
menuentry "Live system (amd64)" --hotkey=l {
	linux	/live/vmlinuz-6.12.1 boot=live config
	initrd	/live/initrd.img-6.12.1
}

# You can add more entries like this
submenu 'Advanced options...' {
}
EOF
echo "old theme" >"$bin/boot/grub/live-theme/theme.txt"
"$REPO/scripts/prepare-calamares.sh" binary "$bin" >"$T/prepare.log" 2>&1 ||
	{ bad "prepare-calamares binary failed"; cat "$T/prepare.log" >&2; }
grep -Fq 'set theme=$celestial_theme/theme.txt' "$bin/boot/grub/grub.cfg" &&
	ok "prepare-calamares installs the guarded theme preamble" ||
	bad "prepare-calamares did not install the theme preamble"
grep -Fq 'if loadfont $celestial_theme/NotoSans-Bold-22.pf2' "$bin/boot/grub/grub.cfg" &&
	ok "prepare-calamares keeps the font fallback guard" ||
	bad "prepare-calamares lost the font fallback guard"
[ -f "$bin/boot/grub/live-theme/background.png" ] &&
	[ -f "$bin/boot/grub/live-theme/NotoSans-Bold-22.pf2" ] &&
	[ -f "$bin/boot/grub/live-theme/select_nw.png" ] &&
	ok "prepare-calamares copies the live theme assets" ||
	bad "prepare-calamares did not copy the live theme assets"
grep -Fq 'Celestial Linux 5.2.2 (Debian 13.8)' "$bin/boot/grub/live-theme/theme.txt" &&
	ok "prepare-calamares keeps the theme version" ||
	bad "prepare-calamares lost the theme version"
grep -Fq 'menuentry "Celestial Recovery"' "$bin/boot/grub/grub.cfg" &&
	ok "prepare-calamares still adds the recovery entry" ||
	bad "prepare-calamares lost the recovery entry"

# ---- layered build brands the reference binary before the theme copy ------
layers=$REPO/scripts/build-iso-layers.sh
brand_line=$(grep -n 'brand_binary "\$dest"' "$layers" | cut -d: -f1 | head -1)
prep_line=$(grep -n 'prepare-calamares.sh binary "\$dest"' "$layers" | cut -d: -f1 | head -1)
if [ -n "$brand_line" ] && [ -n "$prep_line" ] && [ "$brand_line" -lt "$prep_line" ] &&
	grep -Fq '>"$bin/.disk/info"' "$layers"; then
	ok "layered build brands .disk/info before prepare-calamares copies the theme"
else
	bad "layered build does not brand the binary tree before the theme copy"
fi

if [ "$fails" -eq 0 ]; then
	echo "test-grub-theme: all checks passed"
	exit 0
fi
echo "test-grub-theme: FAILED ($fails check(s))" >&2
exit 1
