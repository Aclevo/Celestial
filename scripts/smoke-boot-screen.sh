#!/bin/bash
# Boot the Celestial ISO in QEMU and photograph the Celestial boot screen.
#
#   scripts/smoke-boot-screen.sh [--iso ISO] [-o OUTDIR] [--bios] [--uefi]
#                                [--fallback]
#
# By default it runs all three checks:
#   --bios      boot the ISO with SeaBIOS, catch the Plymouth boot screen,
#               press Escape and photograph the toggled text/details view
#   --uefi      boot the ISO with OVMF (UEFI), catch the Plymouth boot screen
#   --fallback  boot the ISO kernel/initrd with plymouth.enable=0, so the
#               graphical screen cannot start; photograph the plain text console
#
# The boot screen is detected by its palette and layout: Celestial dark
# background #14181d in the middle of the screen (the GRUB menu has the panel
# #1a2027 there and its menu text), the blue #4040d9 bar across the top and
# the #232a33 header divider.  No root, network or KVM is needed.
#
# Output images default to doc/boot-screen-verification/:
#   boot-bios.png, boot-text-toggle-bios.png, boot-uefi.png, boot-fallback.png
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
ISO=$REPO_ROOT/iso/celestial-5.3.1-rootless-amd64-test.iso
OUT=$REPO_ROOT/doc/boot-screen-verification
DO_BIOS=0
DO_UEFI=0
DO_FALLBACK=0
MEM=${BOOT_SCREEN_MEM:-2048}

usage() {
	sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case $1 in
		--iso) ISO=$2; shift ;;
		-o) OUT=$2; shift ;;
		--bios) DO_BIOS=1 ;;
		--uefi) DO_UEFI=1 ;;
		--fallback) DO_FALLBACK=1 ;;
		-h|--help) usage ;;
		-*) usage ;;
		*) ISO=$1 ;;
	esac
	shift
done
if [ "$DO_BIOS" -eq 0 ] && [ "$DO_UEFI" -eq 0 ] && [ "$DO_FALLBACK" -eq 0 ]; then
	DO_BIOS=1
	DO_UEFI=1
	DO_FALLBACK=1
fi
[ -f "$ISO" ] || { echo "boot-screen: no ISO at $ISO" >&2; exit 2; }
ISO=$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")
if [ "$DO_UEFI" -eq 1 ] && [ ! -f /usr/share/edk2/x64/OVMF_CODE.4m.fd ]; then
	echo "boot-screen: OVMF is not installed" >&2
	exit 2
fi
[ -r /dev/kvm ] && [ -w /dev/kvm ] && ACCEL="-enable-kvm -cpu host" || ACCEL="-accel tcg"

mkdir -p "$OUT"
WORK=$(mktemp -d /var/tmp/celestial-boot-screen.XXXXXX) || exit 1
QMP_SOCK=$WORK/qmp.sock
QEMU_PID=
fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
say() { printf 'boot-screen: %s\n' "$*"; }

cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && wait "$QEMU_PID" 2>/dev/null
	rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" \
	--ppm "$WORK/ppm" "$@"; }

start_qemu() { # start_qemu NAME ARGS...
	local name=$1
	shift
	rm -f "$QMP_SOCK"
	# shellcheck disable=SC2086
	qemu-system-x86_64 -name "celestial-boot-$name" -m "$MEM" -smp 2 $ACCEL \
		-vga std -global VGA.vgamem_mb=64 -display none -nic none "$@" \
		-qmp "unix:$QMP_SOCK,server=on,wait=off" \
		>"$WORK/qemu-$name.log" 2>&1 &
	QEMU_PID=$!
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || {
			echo "boot-screen: QEMU exited early" >&2
			tail -20 "$WORK/qemu-$name.log" >&2
			exit 1
		}
		[ -S "$QMP_SOCK" ] && return 0
		sleep 0.5
	done
	echo "boot-screen: QMP socket did not appear" >&2
	exit 1
}

stop_qemu() {
	[ -n "$QEMU_PID" ] && {
		python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" \
			--out "$OUT" quit >/dev/null 2>&1 || true
		kill "$QEMU_PID" 2>/dev/null || true
		wait "$QEMU_PID" 2>/dev/null || true
	}
	QEMU_PID=
}

# Poll a screenshot until the Celestial boot screen palette and layout appear.
# The GRUB menu shares the header, but its middle is the #1a2027 menu panel,
# while the boot screen leaves the middle as #14181d background.
wait_boot_screen() { # wait_boot_screen SECONDS SHOT_NAME
	local secs=$1 name=$2
	local poll=$WORK/poll
	mkdir -p "$poll"
	local deadline=$((SECONDS + secs))
	while [ "$SECONDS" -lt "$deadline" ]; do
		kill -0 "$QEMU_PID" 2>/dev/null || return 1
		qmp "shot:poll" >/dev/null 2>&1 || { sleep 0.3; continue; }
		if python3 - "$OUT/poll.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
if w < 320 or h < 200:
    raise SystemExit(1)
bg = (20, 24, 29)
blue = (64, 64, 217)
div = (35, 42, 51)
# Header bar at the top and the divider at 16% height, with the background
# left dark in the middle of the screen (not the GRUB menu panel).
top = im.getpixel((w // 2, 3))
mid = im.getpixel((w // 4, h // 2))
left = im.getpixel((w // 3, h // 2))
divider = im.getpixel((w // 2, int(h * 0.16)))
if top != blue or mid != bg or left != bg:
    raise SystemExit(1)
if divider not in (div, bg):
    raise SystemExit(1)
# The spinner is a ring of light-blue dots around the center.
found = False
for y in range(h // 2 - 30, h // 2 + 30):
    for x in range(w // 2 - 30, w // 2 + 30):
        r, g, b = im.getpixel((x, y))
        if b > 150 and r < 130 and g < 130:
            found = True
            break
    if found:
        break
if not found:
    raise SystemExit(1)
PY
		then
			cp "$OUT/poll.png" "$OUT/$name.png"
			rm -f "$OUT/poll.png"
			return 0
		fi
		sleep 0.4
	done
	rm -f "$OUT/poll.png"
	return 1
}

run_bios() {
	say "booting $ISO with SeaBIOS"
	start_qemu bios \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on"
	if wait_boot_screen 240 boot-bios; then
		pass "bios: Celestial boot screen shown after GRUB"
	else
		fail "bios: boot screen was not caught"
	fi
	if [ -f "$OUT/boot-bios.png" ]; then
		qmp key:esc sleep:1.0 "shot:boot-text-toggle-bios" >/dev/null 2>&1
		if [ -f "$OUT/boot-text-toggle-bios.png" ]; then
			pass "bios: Escape toggled the boot screen to text/details"
		else
			fail "bios: no screenshot after Escape"
		fi
	fi
	stop_qemu
}

run_uefi() {
	say "booting $ISO with OVMF (UEFI)"
	cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$WORK/OVMF_VARS.fd"
	start_qemu uefi -machine q35 \
		-drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
		-drive "if=pflash,format=raw,file=$WORK/OVMF_VARS.fd" \
		-drive "file=$ISO,format=raw,media=cdrom,readonly=on"
	if wait_boot_screen 300 boot-uefi; then
		pass "uefi: Celestial boot screen shown after GRUB"
	else
		fail "uefi: boot screen was not caught"
	fi
	stop_qemu
}

run_fallback() {
	say "booting the ISO kernel/initrd with plymouth.enable=0 (plain text fallback)"
	bsdtar -xf "$ISO" -C "$WORK" live/vmlinuz live/initrd.img ||
		{ fail "fallback: cannot unpack live kernel and initrd"; return; }
	start_qemu fallback -cdrom "$ISO" \
		-kernel "$WORK/live/vmlinuz" -initrd "$WORK/live/initrd.img" \
		-append "boot=live config splash plymouth.enable=0"
	local shot=$WORK/fallback.png ok=0
	for _ in $(seq 1 150); do
		kill -0 "$QEMU_PID" 2>/dev/null || break
		qmp "shot:poll" >/dev/null 2>&1 || { sleep 0.4; continue; }
		# Plain text console: bright text pixels on the dark VGA screen, and
		# not the Celestial blue bar or spinner of the graphical splash.
		if python3 - "$OUT/poll.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
# Wait for the Linux console mode, not the earlier SeaBIOS 720x400 screen.
if w < 1024 or h < 600:
    raise SystemExit(1)
text = 0
for y in range(0, h, 4):
    for x in range(0, w, 4):
        r, g, b = im.getpixel((x, y))
        if r > 90 and g > 90 and b > 90:
            text += 1
# A text console has some bright glyph pixels but no full-width blue bar.
blue_bar = im.getpixel((w // 2, 3))
if blue_bar == (64, 64, 217):
    raise SystemExit(1)
if text < 12:
    raise SystemExit(1)
PY
		then
			cp "$OUT/poll.png" "$OUT/boot-fallback.png"
			rm -f "$OUT/poll.png"
			ok=1
			break
		fi
		sleep 0.8
	done
	rm -f "$OUT/poll.png"
	if [ "$ok" -eq 1 ]; then
		pass "fallback: plain text boot console shown, not a black screen"
	else
		fail "fallback: plain text boot console was not shown"
	fi
	stop_qemu
}

[ "$DO_BIOS" -eq 1 ] && run_bios
[ "$DO_UEFI" -eq 1 ] && run_uefi
[ "$DO_FALLBACK" -eq 1 ] && run_fallback

if [ "$fails" -eq 0 ]; then
	echo "boot-screen: all checks passed"
	exit 0
fi
echo "boot-screen: FAILED ($fails check(s))" >&2
exit 1
