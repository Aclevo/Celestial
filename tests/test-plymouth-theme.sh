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
# The log view is hidden at first and toggles on L (Esc belongs to plymouthd's
# built-in details view).  Log rows arrive from the helper through update
# status messages with the @clog| prefix.
for needle in \
	'LOG_ROWS = 24;' 'log_visible = 0;' \
	'Plymouth.SetKeyboardInputFunction(keyboard_input_callback)' \
	'Plymouth.SetUpdateStatusFunction(update_status_callback)' \
	'String(status).SubString(0, 6) != "@clog|"' \
	'String(status).SubString(9, StringLength(status))' \
	'log_warmup_image = Image.Text(' \
	'input == "l"' 'input == "L"' \
	'Image.Text(line, 0.82, 0.86, 0.90, 1.0' \
	'global.dots[i].SetOpacity(0)' \
	'global.log_sprites[i].SetOpacity(0)' \
	'global.log_drawn[i] = "";' \
	'if (global.log_visible && global.log_dirty)' \
	'fun toggle_log ()'; do
	printf '%s' "$script" | grep -Fq -- "$needle" &&
		ok "celestial.script has log view: $needle" ||
		bad "celestial.script missing log view: $needle"
done
# Image.Text must be called from the refresh callback, not from the keyboard
# callback (plymouthd stalls if a key callback creates text images).
toggle_body=$(printf '%s\n' "$script" | sed -n '/^fun toggle_log ()/,/^}/p')
if printf '%s' "$toggle_body" | grep -Fq 'Image.Text'; then
	bad "toggle_log calls Image.Text from the keyboard callback"
else
	ok "toggle_log does not call Image.Text from the keyboard callback"
fi
# The halt screen is a plain centred Windows 9x style message in Celestial
# amber with a smaller NT style Ctrl+Alt+Delete hint below it, switched by the
# @chalt status message and drawn from the refresh callback.  The log toggle
# still works on top of both lines.
for needle in \
	'HALT_TEXT = "It is now safe to turn off your computer.";' \
	'HALT_HINT_TEXT = "Press Ctrl+Alt+Delete to restart.";' \
	'HALT_FONT = "Noto Sans 30";' \
	'HALT_HINT_FONT = "Noto Sans 16";' \
	'HALT_R = 242 / 255;' 'HALT_G = 212 / 255;' 'HALT_B = 76 / 255;' \
	'HALT_HINT_R = 147 / 255;' 'HALT_HINT_G = 160 / 255;' \
	'HALT_HINT_B = 174 / 255;' 'HALT_HINT_GAP = 14;' \
	'halt_screen = 0;' \
	'halt_hint_sprite = Sprite();' \
	'fun draw_halt ()' \
	'String(status).SubString(0, 6) == "@chalt"' \
	'if (global.halt_screen)' \
	'global.halt_screen = 1;' \
	'global.subtitle_sprite.SetOpacity(0);' \
	'if (global.halt_screen && global.halt_dirty)' \
	'if (global.halt_screen)' \
	'Image.Text(HALT_TEXT, HALT_R, HALT_G, HALT_B, 1.0,' \
	'Image.Text(HALT_HINT_TEXT, HALT_HINT_R, HALT_HINT_G, HALT_HINT_B,' \
	'global.halt_sprite.SetPosition(global.center_x - image.GetWidth() / 2,' \
	'global.halt_hint_sprite.SetPosition(' \
	'global.halt_hint_sprite.SetOpacity(0);' \
	'global.halt_hint_sprite.SetOpacity(1);'; do
	printf '%s' "$script" | grep -Fq -- "$needle" &&
		ok "celestial.script has halt screen: $needle" ||
		bad "celestial.script missing halt screen: $needle"
done
halt_body=$(printf '%s\n' "$script" | sed -n '/^fun draw_halt ()/,/^}/p')
for needle in 'Image.Text(HALT_TEXT' 'Image.Text(HALT_HINT_TEXT'; do
	if printf '%s' "$halt_body" | grep -Fq -- "$needle"; then
		ok "draw_halt draws: $needle"
	else
		bad "draw_halt does not draw: $needle"
	fi
done
# The hint is smaller than the main message (NT style).
halt_font=$(printf '%s\n' "$script" | sed -n 's/^HALT_FONT = "Noto Sans \([0-9]*\)";$/\1/p')
hint_font=$(printf '%s\n' "$script" | sed -n 's/^HALT_HINT_FONT = "Noto Sans \([0-9]*\)";$/\1/p')
if [ -n "$halt_font" ] && [ -n "$hint_font" ] && [ "$hint_font" -lt "$halt_font" ]; then
	ok "halt hint font ($hint_font) is smaller than the message font ($halt_font)"
else
	bad "halt hint font is not smaller than the message font"
fi
# Ctrl+Alt+Delete is handled by systemd's default ctrl-alt-del.target; the repo
# must not mask it or disable the burst action.
if find "$REPO/config" -name 'ctrl-alt-del.target*' -print -quit | grep -q .; then
	bad "the repo overrides ctrl-alt-del.target"
else
	ok "the repo leaves ctrl-alt-del.target to systemd"
fi
if grep -Rqs -- 'CtrlAltDelBurstAction=none' "$REPO/config"; then
	bad "the repo disables the Ctrl+Alt+Delete burst action"
else
	ok "the repo does not disable Ctrl+Alt+Delete handling"
fi
if printf '%s' "$script" | grep -Fq 'Debug('; then
	bad "celestial.script has Debug output"
else
	ok "celestial.script has no Debug output"
fi
for forbidden in 'SetQuitFunction' 'hide_splash'; do
	if printf '%s' "$script" | grep -Fq -- "$forbidden"; then
		bad "celestial.script overrides Plymouth splash control ($forbidden)"
	else
		ok "celestial.script leaves splash control to Plymouth"
	fi
done
# The subtitle advertises the theme key, not Plymouth's built-in details key.
for font in Plymouth.ttf Plymouth-monospace.ttf; do
	[ -L "$REPO/config/includes.chroot/usr/share/fonts/$font" ] &&
		ok "root filesystem has the Plymouth $font font link" ||
		bad "root filesystem is missing the Plymouth $font font link"
done
for needle in 'L: boot messages' 'SUBTITLE_BOOT' 'SUBTITLE_SHUTDOWN' \
	'SUBTITLE_REBOOT'; do
	grep -Fq -- "$needle" "$REPO/scripts/gen-plymouth-theme.py" &&
		ok "gen-plymouth-theme.py has: $needle" ||
		bad "gen-plymouth-theme.py missing: $needle"
done

# ---- boot/shutdown log helper and units -----------------------------------
HELPER=$REPO/config/includes.chroot/usr/local/sbin/celestial-plymouth-log
UNIT=$REPO/config/includes.chroot/etc/systemd/system/celestial-plymouth-log.service
[ -x "$HELPER" ] && ok "celestial-plymouth-log is executable" ||
	bad "celestial-plymouth-log is missing or not executable"
sh -n "$HELPER" && ok "celestial-plymouth-log parses" ||
	bad "celestial-plymouth-log has a syntax error"
for needle in 'journalctl -b -o cat' 'dmesg' \
	'plymouth update --status=' '@clog|%02d|%s' \
	'fold -s -w' 'plymouth --ping' '--detach' \
	'@clog|%02d|%s' '--halt-screen' \
	'/run/celestial/plymouth-halt' \
	'Ctrl+Alt+Delete' 'ctrl-alt-del.target' \
	'--initrd' 'INITRD=1' '/etc/initrd-release' '! -e /init' \
	'plymouth update --status="@chalt"'; do
	grep -Fq -- "$needle" "$HELPER" &&
		ok "celestial-plymouth-log has: $needle" ||
		bad "celestial-plymouth-log missing: $needle"
done
# The halt screen loop resends @chalt every second so the theme shows the
# halt screen again after Plymouth's details view (Esc, Esc).
halt_loop=$(sed -n '/--halt-screen/,/^fi$/p' "$HELPER")
if printf '%s' "$halt_loop" | grep -Fq 'plymouth update --status="@chalt"' &&
	printf '%s' "$halt_loop" | grep -Fq 'sleep 1'; then
	ok "halt screen helper resends @chalt"
else
	bad "halt screen helper does not resend @chalt"
fi
# Leaving Plymouth's details view can put the VT back in K_OFF. The loop must
# restore the keyboard mode again so Ctrl+Alt+Delete still works after Esc.
loop_body=$(printf '%s\n' "$halt_loop" | sed -n '/while :; do/,/done/p')
if printf '%s' "$loop_body" | grep -Fq 'kbd_mode -f -u -C "/dev/$tty"'; then
	ok "halt screen loop restores the keyboard mode after the details view"
else
	bad "halt screen loop does not restore the keyboard mode after the details view"
fi
# Plymouth leaves the active VT in K_OFF, where the kernel suppresses
# Ctrl+Alt+Delete.  The halt helper must restore a normal keyboard mode on
# the active console (-f is required to leave K_OFF).
for needle in '/sys/class/tty/tty0/active' 'kbd_mode -f -u -C'; do
	printf '%s' "$halt_loop" | grep -Fq -- "$needle" &&
		ok "halt screen helper restores keyboard mode: $needle" ||
		bad "halt screen helper missing keyboard mode restore: $needle"
done
for needle in 'ExecStart=/usr/local/sbin/celestial-plymouth-log' \
	'ConditionPathExists=/run/plymouth/pid' 'Before=sysinit.target'; do
	grep -Fq -- "$needle" "$UNIT" &&
		ok "celestial-plymouth-log.service has: $needle" ||
		bad "celestial-plymouth-log.service missing: $needle"
done
[ -L "$REPO/config/includes.chroot/etc/systemd/system/sysinit.target.wants/celestial-plymouth-log.service" ] &&
	ok "celestial-plymouth-log.service is enabled for sysinit.target" ||
	bad "celestial-plymouth-log.service is not enabled for sysinit.target"
for svc in plymouth-halt plymouth-reboot plymouth-poweroff; do
	dropin=$REPO/config/includes.chroot/etc/systemd/system/$svc.service.d/10-celestial-plymouth-log.conf
	grep -Fq 'ExecStartPost=/usr/local/sbin/celestial-plymouth-log --detach' "$dropin" &&
		ok "$svc has the Celestial log drop-in" ||
		bad "$svc has no Celestial log drop-in"
done
# The initramfs feed starts with plymouth-start so L shows rows before the
# root filesystem and local-fs.target are ready.
START_DROPIN=$REPO/config/includes.chroot/etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf
if grep -Fq 'ExecStartPost=/usr/local/sbin/celestial-plymouth-log --initrd --detach' "$START_DROPIN" 2>/dev/null; then
	ok "plymouth-start has the initramfs log drop-in"
else
	bad "plymouth-start has no initramfs log drop-in"
fi
HOOK=$REPO/config/includes.chroot/etc/initramfs-tools/hooks/celestial-plymouth-log
[ -x "$HOOK" ] && ok "initramfs-tools log hook is executable" ||
	bad "initramfs-tools log hook is missing or not executable"
sh -n "$HOOK" && ok "initramfs-tools log hook parses" ||
	bad "initramfs-tools log hook has a syntax error"
for needle in '/usr/local/sbin/celestial-plymouth-log' 'copy_exec'; do
	grep -Fq -- "$needle" "$HOOK" &&
		ok "initramfs-tools log hook has: $needle" ||
		bad "initramfs-tools log hook missing: $needle"
done
BOOT_SCRIPT=$REPO/config/includes.chroot/etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log
[ -x "$BOOT_SCRIPT" ] && ok "initramfs-tools log boot script is executable" ||
	bad "initramfs-tools log boot script is missing or not executable"
sh -n "$BOOT_SCRIPT" && ok "initramfs-tools log boot script parses" ||
	bad "initramfs-tools log boot script has a syntax error"
for needle in 'PREREQ="plymouth"' '/usr/local/sbin/celestial-plymouth-log --initrd --detach'; do
	grep -Fq -- "$needle" "$BOOT_SCRIPT" &&
		ok "initramfs-tools log boot script has: $needle" ||
		bad "initramfs-tools log boot script missing: $needle"
done
halt_dropin=$REPO/config/includes.chroot/etc/systemd/system/plymouth-halt.service.d/10-celestial-plymouth-log.conf
for needle in 'ExecStartPre=/bin/mkdir -p /run/celestial' \
	'ExecStartPre=/usr/bin/touch /run/celestial/plymouth-halt'; do
	grep -Fq -- "$needle" "$halt_dropin" &&
		ok "plymouth-halt drop-in has: $needle" ||
		bad "plymouth-halt drop-in missing: $needle"
done
for svc in plymouth-poweroff plymouth-reboot; do
	dropin=$REPO/config/includes.chroot/etc/systemd/system/$svc.service.d/10-celestial-plymouth-log.conf
	if grep -Fq 'plymouth-halt' "$dropin"; then
		bad "$svc drop-in sets the halt flag"
	else
		ok "$svc drop-in does not set the halt flag"
	fi
done
halt_unit=$REPO/config/includes.chroot/etc/systemd/system/celestial-halt-screen.service
[ -f "$halt_unit" ] && ok "celestial-halt-screen.service exists" ||
	bad "celestial-halt-screen.service is missing"
for needle in 'DefaultDependencies=no' \
	'Before=systemd-halt.service' \
	'ConditionPathExists=/run/celestial/plymouth-halt' \
	'Type=oneshot' 'TimeoutStartSec=infinity' \
	'ExecStart=/usr/local/sbin/celestial-plymouth-log --halt-screen'; do
	grep -Fq -- "$needle" "$halt_unit" &&
		ok "celestial-halt-screen.service has: $needle" ||
		bad "celestial-halt-screen.service missing: $needle"
done
[ -L "$REPO/config/includes.chroot/etc/systemd/system/halt.target.wants/celestial-halt-screen.service" ] &&
	ok "celestial-halt-screen.service is enabled for halt.target" ||
	bad "celestial-halt-screen.service is not enabled for halt.target"
if grep -Fq 'reboot(' "$HELPER"; then
	bad "halt screen helper calls reboot (a kernel halt clears the display)"
else
	ok "halt screen helper does not call kernel reboot"
fi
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

# ---- installed system: dracut initrd carries Pango and fontconfig ---------
DRACUT_CONF=$REPO/config/includes.chroot/etc/dracut.conf.d/99-celestial.conf
for needle in \
	'/usr/lib/x86_64-linux-gnu/plymouth/label-pango.so' \
	'libpango-1.0.so.0' 'libpangocairo-1.0.so.0' 'libpangoft2-1.0.so.0' \
	'libcairo.so.2' 'libglib-2.0.so.0' 'libgobject-2.0.so.0' \
	'libharfbuzz.so.0' 'libfontconfig.so.1' 'libffi.so.8' 'libexpat.so.1' \
	'libX11.so.6' 'libxcb.so.1' 'libXrender.so.1' 'libthai.so.0' \
	'libdatrie.so.1' 'libpixman-1.so.0' 'libfribidi.so.0' \
	'libgraphite2.so.3' 'libatomic.so.1' 'libgio-2.0.so.0' \
	'libgmodule-2.0.so.0' 'libXau.so.6' 'libXdmcp.so.6' 'libXext.so.6' \
	'/etc/fonts/fonts.conf' '/etc/fonts/conf.d/60-latin.conf' \
	'/etc/systemd/system/plymouth-start.service.d/10-celestial-wait-drm.conf' \
	'/usr/local/sbin/celestial-plymouth-log' \
	'/etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf' \
	'/usr/bin/fold' '/usr/bin/tail' '/usr/bin/wc' '/usr/bin/cat'; do
	grep -Fq -- "$needle" "$DRACUT_CONF" &&
		ok "dracut config installs $needle" ||
		bad "dracut config misses $needle"
done

# ---- installed system: wait for DRM before plymouth-start --------------
WAIT_DRM=$REPO/config/includes.chroot/etc/systemd/system/plymouth-start.service.d/10-celestial-wait-drm.conf
if [ -f "$WAIT_DRM" ]; then
	ok "plymouth-start waits for DRM via a drop-in"
else
	bad "plymouth-start DRM wait drop-in is missing"
fi
for needle in '[Service]' 'ExecStartPre=' '/dev/dri/card0' 'sleep 0.25'; do
	grep -Fq -- "$needle" "$WAIT_DRM" &&
		ok "DRM wait drop-in has: $needle" ||
		bad "DRM wait drop-in missing: $needle"
done
if grep -Eq '^ExecStartPre=.*/dev/dri/card0' "$WAIT_DRM" &&
	! grep -Eq '^ExecStartPre=.*(kill|reboot|poweroff)' "$WAIT_DRM"; then
	ok "DRM wait drop-in only waits and does not stop boot"
else
	bad "DRM wait drop-in stops boot or has no wait"
fi

# ---- installed system: GRUB drop-in and entries ---------------------------
for needle in '99-celestial-splash.cfg' \
	'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT splash"' \
	"s/ quiet / /g" 'splash (without quiet)'; do
	grep -Fq -- "$needle" "$TARGET_SETUP" &&
		ok "target setup has: $needle" ||
		bad "target setup missing: $needle"
done
# Serial test hook must keep tty0 and tell Plymouth to ignore the serial
# console, or Plymouth forces its text details view and hides the theme.
for needle in \
	'console=tty0 console=$CONSOLE plymouth.ignore-serial-consoles'; do
	grep -Fq -- "$needle" "$TARGET_SETUP" &&
		ok "target setup serial hook has: $needle" ||
		bad "target setup serial hook missing: $needle"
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
	'usr/local/sbin/celestial-plymouth-log' \
	'etc/initramfs-tools/hooks/celestial-plymouth-log' \
	'etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log' \
	'etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf' \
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
         "etc/default/grub.d/99-celestial-splash.cfg",
         "etc/systemd/system/celestial-plymouth-log.service",
         "etc/systemd/system/sysinit.target.wants/celestial-plymouth-log.service",
         "etc/systemd/system/plymouth-halt.service.d/10-celestial-plymouth-log.conf",
         "etc/systemd/system/plymouth-reboot.service.d/10-celestial-plymouth-log.conf",
         "etc/systemd/system/plymouth-poweroff.service.d/10-celestial-plymouth-log.conf",
         "etc/systemd/system/celestial-halt-screen.service",
         "etc/systemd/system/halt.target.wants/celestial-halt-screen.service",
         "etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf",
         "etc/initramfs-tools/hooks/celestial-plymouth-log",
         "etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log",
         "usr/local/sbin/celestial-plymouth-log"]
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
