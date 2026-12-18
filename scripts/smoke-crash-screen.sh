#!/bin/bash
# Test the Celestial crash screen (kexec crash kernel) in QEMU.
#
#   scripts/smoke-crash-screen.sh [options] [ISO]
#
#   --live              boot the ISO live (default; BIOS direct kernel boot)
#   --uefi              boot the live ISO with OVMF (UEFI stub, efifb path)
#   --disk DISK         attach an installed disk to the live VM (for the log)
#   --installed DISK    boot an installed Celestial disk (BIOS, default GRUB)
#   -m RAM_MB           guest RAM (default 2048; 128 MB reservation tier)
#   -o OUTDIR           screenshots and logs (default doc/crash-screen-verification)
#
# --live and --uefi log in on the serial console and check both crash screen
# paths: first the documented Crash Screen Command (celestial-crash-screen
# --fb --vt 2), then `echo c > /proc/sysrq-trigger`. Both must show the same
# dark Celestial screen (same palette, wording, stop code KERNEL_PANIC, keys
# and QR help link). The script photographs the main, details and options
# views and checks that the machine reboots by itself (QEMU runs with
# -no-reboot, so an exit is the reboot).
#
# --installed boots the disk, triggers the panic, checks the crash screen and
# the automatic reboot, then logs in again and checks the log file under
# /var/log/celestial-crash/ (the @log subvolume).
#
# The QEMU serial console is a unix socket; scripts/serial-run.py logs in and
# runs commands, scripts/calamares-qmp.py takes screenshots and sends keys.
# No root and no network are needed. Scratch stays in /var/tmp.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
DEFAULT_ISO=$REPO_ROOT/iso/celestial-5.2.1-rootless-amd64.iso

MODE=live
UEFI=0
EXTRA_DISK=
DISK=
ISO=
MEM=2048
OUT=$REPO_ROOT/doc/crash-screen-verification

usage() {
	sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case $1 in
		--live) MODE=live ;;
		--uefi) UEFI=1 ;;
		--disk) EXTRA_DISK=$2; shift ;;
		--installed) MODE=installed; DISK=$2; shift ;;
		-m) MEM=$2; shift ;;
		-o) OUT=$2; shift ;;
		-h|--help) usage ;;
		-*) usage ;;
		*) ISO=$1 ;;
	esac
	shift
done

if [ "$MODE" = live ]; then
	[ -n "$ISO" ] || ISO=$DEFAULT_ISO
	[ -f "$ISO" ] || { echo "smoke: no ISO at $ISO" >&2; exit 2; }
	[ "$UEFI" -eq 1 ] && [ ! -f /usr/share/edk2/x64/OVMF_CODE.4m.fd ] && {
		echo "smoke: OVMF is not installed" >&2; exit 2; }
fi
if [ "$MODE" = installed ]; then
	[ -n "$DISK" ] && [ -f "$DISK" ] || { echo "smoke: no installed disk" >&2; exit 2; }
fi
[ -r /dev/kvm ] && [ -w /dev/kvm ] && ACCEL="-enable-kvm -cpu host" || ACCEL="-accel tcg"

mkdir -p "$OUT"
WORK=$(mktemp -d /var/tmp/celestial-crash-smoke.XXXXXX) || exit 1
DISK=${DISK:+$(cd "$(dirname "$DISK")" && pwd)/$(basename "$DISK")}
EXTRA_DISK=${EXTRA_DISK:+$(cd "$(dirname "$EXTRA_DISK")" && pwd)/$(basename "$EXTRA_DISK")}
ISO=${ISO:+$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")}

QMP_SOCK=$WORK/qmp.sock
SERIAL_SOCK=$WORK/serial.sock
QEMU_PID=
READER_PID=
fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
say() { printf 'crash-smoke: %s\n' "$*"; }

cleanup() {
	[ -n "$READER_PID" ] && kill "$READER_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && wait "$QEMU_PID" 2>/dev/null
	rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

cat >"$WORK/read-serial.py" <<'PY'
import socket, sys, time
sock, out, secs = sys.argv[1], sys.argv[2], float(sys.argv[3])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(1.0)
end = time.time() + 10
while True:
    try:
        s.connect(sock)
        break
    except OSError:
        if time.time() > end:
            sys.exit(1)
        time.sleep(0.1)
with open(out, 'wb') as f:
    deadline = time.time() + secs
    while time.time() < deadline:
        try:
            data = s.recv(4096)
        except socket.timeout:
            continue
        except OSError:
            break
        if not data:
            break
        f.write(data)
        f.flush()
PY

qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" \
	--ppm "$WORK/ppm" "$@"; }

start_qemu() { # start_qemu NAME ARGS...
	local name=$1
	shift
	rm -f "$QMP_SOCK" "$SERIAL_SOCK"
	# shellcheck disable=SC2086
	qemu-system-x86_64 -name "celestial-crash-$name" -m "$MEM" -smp 2 $ACCEL \
		-vga std -global VGA.vgamem_mb=64 -display none -nic none "$@" \
		-qmp "unix:$QMP_SOCK,server=on,wait=off" \
		-serial "unix:$SERIAL_SOCK,server=on,wait=off" \
		>"$WORK/qemu-$name.log" 2>&1 &
	QEMU_PID=$!
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || {
			echo "smoke: QEMU exited early" >&2
			tail -20 "$WORK/qemu-$name.log" >&2
			exit 1
		}
		[ -S "$QMP_SOCK" ] && [ -S "$SERIAL_SOCK" ] && return 0
		sleep 0.5
	done
	echo "smoke: QEMU sockets did not appear" >&2
	exit 1
}

wait_serial() { # wait_serial FILE REGEX SECONDS
	local file=$1 regex=$2 secs=$3
	for _ in $(seq 1 "$((secs * 2))"); do
		grep -qE "$regex" "$file" 2>/dev/null && return 0
		sleep 0.5
	done
	return 1
}

start_reader() { # start_reader SECONDS
	python3 "$WORK/read-serial.py" "$SERIAL_SOCK" "$WORK/crash-serial.log" "$1" &
	READER_PID=$!
}

stop_reader() {
	[ -n "$READER_PID" ] && kill "$READER_PID" 2>/dev/null
	[ -n "$READER_PID" ] && wait "$READER_PID" 2>/dev/null
	READER_PID=
}

ocr_png() { # ocr_png PNG OUT
	local png=$1 out=$2 lang
	lang=$(tesseract --list-langs 2>/dev/null | awk 'NR>1{print $1}' |
		grep -x eng || tesseract --list-langs 2>/dev/null |
		awk 'NR>1{print $1}' | head -1)
	[ -n "$lang" ] || lang=eng
	convert "$png" -negate -resize 200% "$WORK/ocr-neg.png" \
		2>/dev/null || cp "$png" "$WORK/ocr-neg.png"
	OMP_THREAD_LIMIT=1 tesseract "$WORK/ocr-neg.png" - --psm 3 -l "$lang" \
		>"$out" 2>/dev/null || true
}

ocr_has() { # ocr_has FILE TEXT
	local norm needle
	norm=$(tr -cd '[:alnum:]' < "$1" | tr '[:upper:]' '[:lower:]')
	needle=$(printf '%s' "$2" | tr -cd '[:alnum:]' |
		tr '[:upper:]' '[:lower:]')
	printf '%s' "$norm" | grep -Fq -- "$needle"
}

check_dark_palette() { # check_dark_palette PREFIX PNG
	local prefix=$1 png=$2
	if python3 - "$png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
assert im.size == (1280, 800), im.size
assert im.getpixel((10, 10)) == (20, 24, 29), im.getpixel((10, 10))
assert im.getpixel((640, 2)) == (64, 64, 217), im.getpixel((640, 2))
assert im.getpixel((400, 400)) == (35, 42, 51), im.getpixel((400, 400))
PY
	then
		pass "$prefix: dark Celestial palette"
	else
		fail "$prefix: wrong screen palette"
	fi
}

check_crash_ui_ocr() { # check_crash_ui_ocr PREFIX PNG [EXPECTED_BUTTON]
	local prefix=$1 png=$2 expected=${3:-} ocr="$WORK/ocr-$1.txt" needle
	ocr_png "$png" "$ocr"
	for needle in 'Celestial ran into a problem' \
		'The kernel stopped with a panic' 'STOP CODE' 'KERNEL PANIC' \
		'Scan for help' 'Show details' 'Restart options'; do
		if ocr_has "$ocr" "$needle"; then
			pass "$prefix: OCR sees '$needle'"
		else
			fail "$prefix: OCR does not see '$needle'"
		fi
	done
	if [ -n "$expected" ]; then
		if ocr_has "$ocr" "$expected"; then
			pass "$prefix: OCR sees '$expected'"
		else
			fail "$prefix: OCR does not see '$expected'"
		fi
	fi
}

check_same_screen() { # check_same_screen USER_PNG KERNEL_PNG
	if python3 - "$1" "$2" <<'PY'
import sys
from PIL import Image, ImageChops
a = Image.open(sys.argv[1]).convert('RGB')
b = Image.open(sys.argv[2]).convert('RGB')
assert a.size == b.size == (1280, 800), (a.size, b.size)
# Header, face, title, stop-code card, QR card and key buttons must match.
box = (0, 0, 1280, 550)
d = ImageChops.difference(a.crop(box), b.crop(box))
px = list(d.getdata())
changed = sum(1 for p in px if max(p) > 16)
ratio = changed / len(px)
assert ratio < 0.10, 'screens differ: %.1f%% of pixels' % (ratio * 100)
PY
	then
		pass "live: Crash Screen Command and SysRq screens match"
	else
		fail "live: Crash Screen Command and SysRq screens differ"
	fi
}

live_run() { # live_run NAME ISO_OR_EMPTY
	local name=$1
	local kernel="$WORK/boot/live/vmlinuz" initrd="$WORK/boot/live/initrd.img"
	local append="boot=live config console=ttyS0,115200 crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30 quiet systemd.unit=multi-user.target"

	say "live: unpacking the kernel and initrd"
	mkdir -p "$WORK/boot"
	bsdtar -xf "$ISO" -C "$WORK/boot" live/vmlinuz live/initrd.img || {
		fail "cannot unpack the live kernel"; return; }
	local args=(-no-reboot -kernel "$kernel" -initrd "$initrd" -append "$append")
	if [ "$UEFI" -eq 1 ]; then
		cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$WORK/OVMF_VARS.fd"
		args+=(-machine q35
			-drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd
			-drive "if=pflash,format=raw,file=$WORK/OVMF_VARS.fd"
			-drive "file=$ISO,format=raw,media=cdrom,readonly=on")
		if [ -n "$EXTRA_DISK" ]; then
			args+=(-drive "file=$EXTRA_DISK,format=qcow2,if=virtio")
		fi
	else
		if [ -n "$EXTRA_DISK" ]; then
			args+=(-drive "file=$EXTRA_DISK,format=qcow2,if=ide,index=0")
		fi
		args+=(-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on")
	fi
	say "live: booting ($([ "$UEFI" -eq 1 ] && echo UEFI || echo BIOS), ${MEM} MB)"
	start_qemu "$name" "${args[@]}"

	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user --pass live \
		--boot-timeout 300 --log "$WORK/pre-$name.log" \
		--cmd "grep -o 'crashkernel=[^ ]*' /proc/cmdline" \
		--cmd "cat /sys/kernel/kexec_crash_size; cat /sys/kernel/kexec_crash_loaded; systemctl is-active celestial-crash-preload.service" \
		--cmd "ls /sys/firmware/efi >/dev/null 2>&1 && echo FIRMWARE=UEFI || echo FIRMWARE=BIOS" ||
		fail "serial login failed"
	cp "$WORK/pre-$name.log" "$OUT/live-pre-$name.log" 2>/dev/null
	if grep -q 'crashkernel=512M-3G:128M,3G-:128M' "$WORK/pre-$name.log" &&
	   grep -q '134217728' "$WORK/pre-$name.log" &&
	   grep -q 'active' "$WORK/pre-$name.log"; then
		pass "live: crashkernel reserved 128 MB and crash kernel preloaded"
	else
		fail "live: crashkernel reservation or preload missing"
	fi
	if [ "$UEFI" -eq 1 ]; then
		grep -q 'FIRMWARE=UEFI' "$WORK/pre-$name.log" &&
			pass "live: booted under UEFI" || fail "live: UEFI firmware not seen"
	fi

	# Path 1: the documented Crash Screen Command (userspace screen).
	say "live: showing the Crash Screen Command (userspace screen)"
	printf '%s\n' "(sleep 2; /usr/bin/sudo -n /usr/local/bin/celestial-crash-screen --fb --vt 2 --stop-code KERNEL_PANIC --reason 'sysrq triggered crash' --no-journal >/var/tmp/user-crash-screen.log 2>&1) & echo STARTED" \
		>"$WORK/user-screen.cmd"
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user --pass live \
		--boot-timeout 300 --log "$WORK/user-screen-start.log" \
		--cmd-file "$WORK/user-screen.cmd" ||
		fail "live: Crash Screen Command failed to start"
	sleep 4
	qmp shot:crash-user-main-$name || fail "live: userspace main screenshot failed"
	check_dark_palette "live userspace" "$OUT/crash-user-main-$name.png"
	check_crash_ui_ocr "live userspace" "$OUT/crash-user-main-$name.png" 'Close screen'
	qmp key:esc sleep:1 || true
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user --pass live \
		--boot-timeout 300 --log "$WORK/user-screen-stop.log" \
		--cmd "pkill -f 'celestial-crash-screen --fb' || true; sleep 1" || true

	# Path 2: the real kernel panic through SysRq.
	printf '%s\n' '(sleep 3; echo c | /usr/bin/sudo -n tee /proc/sysrq-trigger >/dev/null) & echo TRIGGERED' \
		>"$WORK/trigger.cmd"
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user --pass live \
		--boot-timeout 300 --log "$WORK/trigger-$name.log" \
		--cmd-file "$WORK/trigger.cmd" || fail "live: sysrq trigger failed"

	start_reader 45
	wait_serial "$WORK/crash-serial.log" 'crash screen up' 120 ||
		fail "live: crash screen did not come up"
	sleep 1
	qmp shot:crash-main-$name || fail "live: main screenshot failed"
	check_dark_palette "live sysrq" "$OUT/crash-main-$name.png"
	check_crash_ui_ocr "live sysrq" "$OUT/crash-main-$name.png"
	check_same_screen "$OUT/crash-user-main-$name.png" "$OUT/crash-main-$name.png"
	qmp key:spc sleep:1 shot:crash-details-$name || fail "live: details screenshot failed"
	ocr_png "$OUT/crash-details-$name.png" "$WORK/ocr-details-$name.txt"
	if ocr_has "$WORK/ocr-details-$name.txt" 'Crash details' &&
	   ocr_has "$WORK/ocr-details-$name.txt" 'KERNEL PANIC'; then
		pass "live: details view matches the dark crash screen"
	else
		fail "live: details view is wrong"
	fi
	qmp key:spc sleep:1 || true
	qmp key:o sleep:1 shot:crash-options-$name || fail "live: options screenshot failed"
	ocr_png "$OUT/crash-options-$name.png" "$WORK/ocr-options-$name.txt"
	if ocr_has "$WORK/ocr-options-$name.txt" 'Restart options' &&
	   ocr_has "$WORK/ocr-options-$name.txt" 'Full restart'; then
		pass "live: options view matches the dark crash screen"
	else
		fail "live: options view is wrong"
	fi
	qmp key:esc sleep:1 || true
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || break
		sleep 1
	done
	if ! kill -0 "$QEMU_PID" 2>/dev/null; then
		pass "live: machine rebooted by itself"
	else
		fail "live: QEMU still running after the countdown"
		kill "$QEMU_PID" 2>/dev/null
	fi
	wait "$QEMU_PID" 2>/dev/null
	QEMU_PID=
	stop_reader
	cp "$WORK/crash-serial.log" "$OUT/crash-serial-$name.log" 2>/dev/null
	grep -q 'stop code: KERNEL_PANIC' "$WORK/crash-serial.log" &&
		pass "live: stop code matches the Crash Screen Command" ||
		fail "live: wrong or missing stop code"
	grep -q 'celestial-crash: rebooting now' "$WORK/crash-serial.log" &&
		pass "live: crash kernel called reboot" ||
		fail "live: no reboot line on the serial console"
	if [ -n "$EXTRA_DISK" ]; then
		grep -qE 'log saved to /var/log/celestial-crash/crash-[0-9]{8}-[0-9]{6}\.log' "$WORK/crash-serial.log" &&
			pass "live: log saved to the Celestial @log" ||
			fail "live: log was not saved"
	else
		grep -q 'log not saved (no writable Celestial filesystem)' "$WORK/crash-serial.log" &&
			pass "live: no Celestial disk, log reported not saved" ||
			fail "live: unexpected log status"
	fi
}

installed_run() {
	say "installed: booting $DISK"
	start_qemu installed -drive "file=$DISK,format=qcow2,if=ide,index=0"
	printf '%s\n' "(sleep 3; echo celestial | /usr/bin/sudo -S sh -c 'echo c > /proc/sysrq-trigger') & echo TRIGGERED" \
		>"$WORK/trigger.cmd"
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user celestial --pass celestial \
		--boot-timeout 300 --log "$WORK/pre-installed.log" \
		--cmd "grep -o 'crashkernel=[^ ]*' /proc/cmdline" \
		--cmd "cat /sys/kernel/kexec_crash_size; cat /sys/kernel/kexec_crash_loaded; systemctl is-active celestial-crash-preload.service" \
		--cmd "findmnt -no SOURCE,FSTYPE,OPTIONS /var/log || true" \
		--cmd-file "$WORK/trigger.cmd" || fail "installed: serial login or trigger failed"
	cp "$WORK/pre-installed.log" "$OUT/installed-pre.log" 2>/dev/null
	if grep -q 'crashkernel=512M-3G:128M,3G-:128M' "$WORK/pre-installed.log" &&
	   grep -q '134217728' "$WORK/pre-installed.log" &&
	   grep -q 'active' "$WORK/pre-installed.log"; then
		pass "installed: crashkernel reserved 128 MB and crash kernel preloaded"
	else
		fail "installed: crashkernel reservation or preload missing"
	fi

	start_reader 42
	wait_serial "$WORK/crash-serial.log" 'crash screen up' 120 ||
		fail "installed: crash screen did not come up"
	sleep 1
	qmp shot:crash-main-installed || fail "installed: main screenshot failed"
	check_dark_palette "installed sysrq" "$OUT/crash-main-installed.png"
	check_crash_ui_ocr "installed sysrq" "$OUT/crash-main-installed.png"
	qmp key:spc sleep:1 shot:crash-details-installed || fail "installed: details screenshot failed"
	qmp key:spc sleep:1 || true
	wait_serial "$WORK/crash-serial.log" 'celestial-crash: rebooting now' 60 ||
		fail "installed: crash kernel did not reboot"
	stop_reader
	cp "$WORK/crash-serial.log" "$OUT/crash-serial-installed.log" 2>/dev/null
	grep -q 'stop code: KERNEL_PANIC' "$WORK/crash-serial.log" &&
		pass "installed: stop code matches the Crash Screen Command" ||
		fail "installed: wrong or missing stop code"
	grep -qE 'log saved to /var/log/celestial-crash/crash-[0-9]{8}-[0-9]{6}\.log' "$WORK/crash-serial.log" &&
		pass "installed: log saved to /var/log/celestial-crash/" ||
		fail "installed: log was not saved"

	say "installed: waiting for the automatic reboot and logging in again"
	sleep 15
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user celestial --pass celestial \
		--boot-timeout 240 --log "$OUT/installed-post-reboot.log" \
		--cmd "ls -la /var/log/celestial-crash/" \
		--cmd "findmnt -no SOURCE,FSTYPE,OPTIONS /var/log || true" \
		--cmd 'f=$(ls /var/log/celestial-crash/crash-*.log | tail -1); echo FILE=$f; sed -n "1,12p" "$f"' \
		--cmd "grep -m1 'sysrq: Trigger a crash' /var/log/celestial-crash/crash-*.log" \
		--cmd "cat /proc/uptime" ||
		fail "installed: login after the reboot failed"
	local log=$OUT/installed-post-reboot.log
	grep -q '^Format: 1' "$log" &&
		pass "installed: log has Format: 1" || fail "installed: log has no Format header"
	grep -q '^Stop-Code: KERNEL_PANIC' "$log" &&
		pass "installed: log stop code matches" || fail "installed: log stop code wrong"
	grep -q '^Panic-Reason: sysrq triggered crash' "$log" &&
		pass "installed: log panic reason matches" || fail "installed: log panic reason wrong"
	grep -qE '^Kernel: 6\.12\.' "$log" &&
		pass "installed: log has the kernel version" || fail "installed: log kernel missing"
	grep -q '^--- dmesg ---' "$log" &&
		pass "installed: log has the dmesg section" || fail "installed: dmesg marker missing"
	grep -q 'sysrq: Trigger a crash' "$log" &&
		pass "installed: log contains the crashed kernel dmesg" ||
		fail "installed: crashed kernel dmesg missing"
	grep -qE '/var/log/celestial-crash/crash-[0-9]{8}-[0-9]{6}\.log' "$log" &&
		pass "installed: one crash log file written" || fail "installed: no crash log file"
	qmp quit || true
	QEMU_PID=
}

if [ "$MODE" = installed ]; then
	installed_run
else
	live_run "$([ "$UEFI" -eq 1 ] && echo uefi || echo bios)"
fi

if [ "$fails" -eq 0 ]; then
	echo "crash-screen smoke: OK"
	exit 0
fi
echo "crash-screen smoke: $fails failure(s)"
exit 1
