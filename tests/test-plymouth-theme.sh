#!/bin/bash
# Unit test for the Celestial Plymouth boot screen: theme assets, script,
# palette, plymouthd.conf, live/installed boot wiring, update allow lists and
# the initrd refresh in the layered build.  No root, Btrfs or QEMU needed.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
THEME=$REPO/config/includes.chroot/usr/share/plymouth/themes/celestial
CONF=$REPO/config/includes.chroot/etc/plymouth/plymouthd.conf
TARGET_SETUP=$REPO/config/includes.chroot/etc/calamares/scripts/celestial-target-setup.sh
LAYERS=$REPO/scripts/build-iso-layers.sh
T=$(mktemp -d /var/tmp/test-plymouth-theme.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# ---- theme files ----------------------------------------------------------
for f in celestial.plymouth celestial.script logo.png title.png subtitle.png \
	subtitle-shutdown.png subtitle-reboot.png dot.png bar.png divider.png; do
	[ -f "$THEME/$f" ] && ok "theme has $f" || bad "theme has no $f"
done
# Keep the ISO tiny: the whole theme is about 11 KiB.
bytes=$(du -sb "$THEME" | cut -f1)
[ "$bytes" -lt 40000 ] && ok "theme is small ($bytes bytes)" ||
	bad "theme is too large ($bytes bytes)"

# ---- PNG dimensions and palette -------------------------------------------
python3 - "$THEME" <<'PY'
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

def colors(name):
    im = Image.open(os.path.join(d, name)).convert("RGBA")
    return im, {c for _, c in im.getcolors(maxcolors=1000000)}

logo, _ = colors("logo.png")
check(logo.size == (64, 64), "logo.png is 64x64")
bar, cs = colors("bar.png")
check((64, 64, 217, 255) in cs, "bar.png uses Celestial blue #4040d9")
divider, cs = colors("divider.png")
check((35, 42, 51, 255) in cs, "divider.png uses #232a33")
dot, cs = colors("dot.png")
check(any(r > 80 and b > 200 and r < 120 for r, g, b, a in cs if a > 128),
      "dot.png uses light Celestial blue")
for name in ("title.png", "subtitle.png", "subtitle-shutdown.png",
             "subtitle-reboot.png"):
    im, cs = colors(name)
    check(im.size[0] > 40 and im.size[1] > 8, f"{name} has rendered text")
title, cs = colors("title.png")
check((255, 255, 255, 255) in cs, "title.png is white")
for name in ("subtitle.png", "subtitle-shutdown.png", "subtitle-reboot.png"):
    subtitle, cs = colors(name)
    check(any(r > 120 and r < 170 and g > 140 and b > 150
              for r, g, b, a in cs if a > 128),
          f"{name} uses muted #93a0ae")
boot = Image.open(os.path.join(d, "subtitle.png")).convert("RGBA").tobytes()
shutdown = Image.open(os.path.join(d, "subtitle-shutdown.png")).convert("RGBA").tobytes()
reboot = Image.open(os.path.join(d, "subtitle-reboot.png")).convert("RGBA").tobytes()
check(boot != shutdown and boot != reboot and shutdown != reboot,
      "boot, shutdown and reboot subtitles show different text")
sys.exit(1 if fails else 0)
PY

# ---- Plymouth theme config and script -------------------------------------
for needle in \
	'Name=Celestial' 'ModuleName=script' \
	'ImageDir=/usr/share/plymouth/themes/celestial' \
	'ScriptFile=/usr/share/plymouth/themes/celestial/celestial.script'; do
	grep -Fq -- "$needle" "$THEME/celestial.plymouth" &&
		ok "celestial.plymouth has: $needle" ||
		bad "celestial.plymouth missing: $needle"
done
script=$(cat "$THEME/celestial.script")
for needle in \
	'Window.SetBackgroundTopColor(BG_R, BG_G, BG_B)' \
	'BG_R = 20 / 255;' 'BG_G = 24 / 255;' 'BG_B = 29 / 255;' \
	'Image("logo.png")' 'Image("title.png")' \
	'Image("subtitle.png")' 'Image("subtitle-shutdown.png")' \
	'Image("subtitle-reboot.png")' \
	'mode = Plymouth.GetMode();' 'if (mode == "shutdown")' \
	'if (mode == "reboot")' \
	'Image("dot.png")' 'Image("bar.png")' 'Image("divider.png")' \
	'Plymouth.SetRefreshFunction(refresh_callback)' \
	'Plymouth.SetRefreshRate(20)'; do
	printf '%s' "$script" | grep -Fq -- "$needle" &&
		ok "celestial.script has: $needle" ||
		bad "celestial.script missing: $needle"
done
# The script must not print boot logs or draw Image.Text by default.
if printf '%s' "$script" | grep -Eq 'Image\.Text|update_status|Debug\('; then
	bad "celestial.script draws log or debug text"
else
	ok "celestial.script keeps boot text quiet by default"
fi
# Escape is Plymouth's own details key; the theme must not take it over
# so the real boot log stays in Plymouth instead of a plain text TTY.
for forbidden in 'SetKeyboardInputFunction' 'SetQuitFunction' 'hide_splash'; do
	if printf '%s' "$script" | grep -Fq -- "$forbidden"; then
		bad "celestial.script overrides Plymouth's Escape handling ($forbidden)"
	else
		ok "celestial.script leaves Escape and splash control to Plymouth"
	fi
done
for f in "$CONF" "$REPO/config/includes.chroot/usr/share/plymouth/plymouthd.defaults"; do
	name=${f##*/}
	for needle in 'Theme=celestial' '\[Daemon\]'; do
		grep -Eq -- "$needle" "$f" &&
			ok "$name has: $needle" ||
			bad "$name missing: $needle"
	done
done

# ---- live boot command line ------------------------------------------------
grep -Fq 'splash' "$REPO/auto/config" && ok "live append has splash" ||
	bad "live append has no splash"
if grep -Eq -- '--bootappend-live "[^"]*quiet' "$REPO/auto/config"; then
	bad "live append has quiet (plain text fallback would be hidden)"
else
	ok "live append has no quiet (plain text fallback stays visible)"
fi

# ---- installed system: GRUB drop-in and entries ---------------------------
for needle in '99-celestial-splash.cfg' \
	'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT splash"' \
	"s/ quiet / /g" 'splash (without quiet)'; do
	grep -Fq -- "$needle" "$TARGET_SETUP" &&
		ok "target setup has: $needle" ||
		bad "target setup missing: $needle"
done
sh -n "$TARGET_SETUP" && ok "target setup parses" ||
	bad "target setup has a syntax error"

for f in 41_celestial_snapshots 42_celestial_recovery \
	43_celestial_last_good_snapshot; do
	body=$(cat "$REPO/config/includes.chroot/etc/grub.d/$f")
	printf '%s' "$body" | grep -Fq 'splash' &&
		ok "$f entry has splash" || bad "$f entry has no splash"
	if printf '%s' "$body" | grep -Ev '^[[:space:]]*#' |
		grep -Eq '(^|[[:space:]])quiet([[:space:]"]|$)'; then
		bad "$f entry still passes quiet"
	else
		ok "$f entry passes no quiet"
	fi
done
grep -Fq 'celestial.recovery=1 splash' \
	"$REPO/config/includes.chroot/etc/grub.d/42_celestial_recovery" &&
	ok "recovery entry shows the Celestial boot screen" ||
	bad "recovery entry has no splash"

# Safe mode stays on the text console on purpose.
safe=$(cat "$REPO/config/includes.chroot/etc/grub.d/42_celestial_safe_mode")
printf '%s' "$safe" | grep -Fq 'nomodeset celestial.safe=1' &&
	ok "safe mode stays a text troubleshooting boot" ||
	bad "safe mode entry changed unexpectedly"

# ---- layered build refreshes the live initrd with the theme ---------------
for needle in 'refresh_initrd_splash' 'SPLASH_STAMP' 'splash_key' \
	'usr/share/plymouth/themes/celestial' \
	'etc/plymouth/plymouthd.conf' \
	'usr/share/plymouth/plymouthd.defaults' \
	'prepare_initrd "$tree" "$BASEINITRD.new"'; do
	grep -Fq -- "$needle" "$LAYERS" &&
		ok "build-iso-layers has: $needle" ||
		bad "build-iso-layers missing: $needle"
done
bash -n "$LAYERS" && ok "build-iso-layers parses" ||
	bad "build-iso-layers has a syntax error"

# ---- update allow lists ----------------------------------------------------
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
theme = os.path.join(repo, "config/includes.chroot/usr/share/plymouth/themes/celestial")
paths = ["etc/plymouth/plymouthd.conf",
         "usr/share/plymouth/plymouthd.defaults",
         "etc/default/grub.d/99-celestial-splash.cfg"]
for name in sorted(os.listdir(theme)):
    paths.append("usr/share/plymouth/themes/celestial/" + name)
for rel in paths:
    assert not iso.denied(rel), f"ISO update denies {rel}"
    assert not comp.denied(rel), f"component apply denies {rel}"
print(f"ok: ISO and component updates allow {len(paths)} boot screen paths")
PY

if [ "$fails" -eq 0 ]; then
	echo "test-plymouth-theme: all checks passed"
	exit 0
fi
echo "test-plymouth-theme: FAILED ($fails check(s))" >&2
exit 1
