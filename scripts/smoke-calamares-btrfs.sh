#!/bin/bash
# Install Celestial with Calamares, offline, and check the result.
#
#   scripts/smoke-calamares-btrfs.sh [-m RAM_MB] [-o OUTDIR] [--stage NAME] ISO
#
# Stages, in order; each one is resumable and leaves its disk and logs:
#   install   boot the ISO, walk Calamares over QMP, erase the disk, install
#   check     boot the installed disk, run verify-installed-btrfs.sh installed,
#             make a test snapshot and set GRUB to boot it next
#   snapshot  boot the snapshot read-only, verify it, run the rollback
#   rollback  boot @ again and verify the rollback
#   all       the four above (default)
#
# No network: -nic none on every boot, and the install reads only the medium.
# Screenshots and logs go to OUTDIR (default doc/calamares-verification).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
ISO=
OUT=$REPO_ROOT/doc/calamares-verification
MEM=2048
STAGE=all
DISK_NAME=installed.qcow2

usage() {
	sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case $1 in
		-m) MEM=$2; shift ;;
		-o) OUT=$2; shift ;;
		--stage) STAGE=$2; shift ;;
		-h|--help) usage ;;
		-*) usage ;;
		*) ISO=$1 ;;
	esac
	shift
done
[ -n "$ISO" ] && [ -f "$ISO" ] || usage
mkdir -p "$OUT"
WORK=$OUT/work
mkdir -p "$WORK"
DISK=$WORK/$DISK_NAME
ISO=$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")

QEMU=${QEMU:-qemu-system-x86_64}
command -v "$QEMU" >/dev/null || { echo "smoke: no qemu-system-x86_64" >&2; exit 1; }
command -v tesseract >/dev/null || { echo "smoke: tesseract is required" >&2; exit 1; }
command -v mkfs.ext4 >/dev/null || { echo "smoke: mkfs.ext4 is required" >&2; exit 1; }

say() { printf 'calamares-smoke: %s\n' "$*"; }
fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
check() { # check LABEL FILE ERE
	if [ -f "$2" ] && grep -Eq "$3" "$2"; then
		pass "$1"
	else
		fail "$1 ($(basename "$2"): no /$3/)"
	fi
}

ACCEL="-enable-kvm -cpu host"
[ -r /dev/kvm ] && [ -w /dev/kvm ] || ACCEL="-accel tcg"

QMP_SOCK=$WORK/qmp.sock
SERIAL_SOCK=$WORK/serial.sock
QEMU_PID=
cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && wait "$QEMU_PID" 2>/dev/null
}
trap cleanup EXIT INT TERM

qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" "$@"; }

# start_qemu DISK [extra qemu args...]
start_qemu() {
	local disk=$1
	shift
	rm -f "$QMP_SOCK" "$SERIAL_SOCK"
	# $ACCEL splits into two words on purpose.
	# shellcheck disable=SC2086
	"$QEMU" -name celestial-calamares -m "$MEM" -smp 2 $ACCEL \
		-vga std -global VGA.vgamem_mb=64 -display none -no-reboot \
		"$@" \
		-qmp "unix:$QMP_SOCK,server=on,wait=off" \
		-serial "unix:$SERIAL_SOCK,server=on,wait=off" \
		>"$WORK/qemu-$disk.log" 2>&1 &
	QEMU_PID=$!
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || {
			echo "smoke: QEMU exited" >&2
			tail -20 "$WORK/qemu-$disk.log" >&2
			exit 1
		}
		[ -S "$QMP_SOCK" ] && [ -S "$SERIAL_SOCK" ] && return 0
		sleep 0.5
	done
	echo "smoke: QEMU sockets did not appear" >&2
	exit 1
}

serial_run() { # serial_run LOGFILE [args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user celestial \
		--pass celestial --log "$log" "$@"
}

serial_run_live() { # serial_run_live LOGFILE [args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user \
		--pass live --log "$log" "$@"
}

install_stage() {
	say "install: unpacking the live kernel and initrd"
	mkdir -p "$WORK/boot"
	bsdtar -xf "$ISO" -C "$WORK/boot" live/vmlinuz live/initrd.img ||
		{ echo "smoke: cannot unpack the live kernel" >&2; exit 1; }

	rm -f "$DISK"
	qemu-img create -q -f qcow2 "$DISK" 24G

	say "install: booting the ISO with no network"
	start_qemu install \
		-drive "file=$DISK,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 celestial.installer=1 celestial.console=ttyS0,115200 quiet"

	# Page coordinates are for the 1280x800 screen the harness gives the VM.
	# Calamares reacts to clicks only here: key presses go to whatever widget
	# holds the focus, which is not the field the test wants.
	NEXT='1009,632'
	INSTALL='1009,730'
	CONFIRM='741,440'

	# next_page SHOT PATTERN - click Next, then wait for the next page. The
	# welcome page shows "Waiting for N modules" with Next greyed out, and a
	# click that lands in that window is lost, so a page that does not appear
	# is clicked at again before the test gives up on it.
	next_page() {
		qmp click:"$NEXT" sleep:2
		qmp wait:"$2":90 shot:"$1" && return 0
		qmp shot:"$1-retry" sleep:8 click:"$NEXT"
		qmp wait:"$2":120 shot:"$1"
	}

	if ! qmp wait:'Welcome|Set up Celestial':300 shot:01-welcome; then
		# A locked live session hides the installer behind the greeter.
		serial_run_live "$WORK/pre-install-console.log" \
			--cmd 'sudo -n loginctl unlock-sessions' \
			>>"$OUT/install-notes.log" 2>&1 || true
		qmp shot:00-noscreen wait:'Welcome|Set up Celestial':120 shot:01-welcome ||
			{ fail "Calamares never showed its welcome page"; return; }
	fi
	pass "Calamares started"

	# Let the modules finish loading before the first click.
	qmp sleep:15
	next_page 02-locale 'Region|Zone|Locale' ||
		{ fail "the locale page did not appear"; return; }
	next_page 03-keyboard 'Keyboard model|Keyboard layout' ||
		{ fail "the keyboard page did not appear"; return; }
	next_page 04-partition 'Erase disk|Partitions' ||
		{ fail "the partition page did not appear"; return; }
	next_page 05-users 'Users|Your Full Name|name do you want' ||
		{ fail "the users page did not appear"; return; }
	# Field positions on the users page at 1280x800: full name y=183, login
	# name y=249, computer name y=319, and both password boxes on the row at
	# y=386 (x 324..520 and 528..727). A click at y=361 misses the password
	# boxes, leaves the focus in the login name field, and writes the password
	# there: that installed a user called celestialcelestialcelestial. The
	# strength requirement is switched off first, so the test password is
	# accepted without a red warning.
	qmp click:428,183 type:Celestial \
		click:428,249 keys:ctrl+a,bs type:celestial \
		click:336,426 \
		click:421,386 type:celestial click:627,386 type:celestial \
		sleep:2 shot:05-users-filled

	next_page 06-summary 'Summary|Install' ||
		{ fail "the summary page did not appear"; return; }

	# Install opens a confirmation dialog; its buttons sit mid-screen.
	qmp click:$INSTALL sleep:3 shot:06-confirm
	qmp wait:'Install Now|Go Back':120 shot:06-confirm
	qmp click:$CONFIRM sleep:5
	say "install: installing (this takes several minutes)"
	# The finished page draws "All done." too large for the OCR model on this
	# host, so the wait is on Calamares' own log, read over the serial console:
	# it writes "completion: succeeded" when every job ran and
	# "completion: failed" when one did not. A full install takes about 15
	# minutes on a quiet machine; 1200 polls of 3 s cover 60 minutes, for a
	# machine that other work is loading. The step timeout has to cover the
	# same hour, or the wait is cut short before the last poll.
	: >"$OUT/install-notes.log"
	if ! serial_run_live "$WORK/install-wait.log" \
		--step-timeout 4000 \
		--cmd "for i in \$(seq 1 1200); do sudo -n grep -q 'completion: ' /root/.cache/calamares/session.log && break; sleep 3; done; sudo -n grep -oE 'completion: (succeeded|failed)' /root/.cache/calamares/session.log | tail -1" \
		>>"$OUT/install-notes.log" 2>&1; then
		qmp shot:07-install-progress || true
		fail "the install did not finish"
		return
	fi
	if grep -q 'completion: failed' "$OUT/install-notes.log"; then
		qmp shot:07-install-failed || true
		fail "a Calamares job failed"
		return
	fi
	pass "the install finished"
	qmp sleep:3 shot:08-finished
	qmp click:$INSTALL sleep:5 shot:09-finished
	qmp quit || true
	QEMU_PID=
}

payload_image() {
	mkdir -p "$WORK/payload"
	cp "$HERE/verify-installed-btrfs.sh" "$WORK/payload/"
	rm -f "$WORK/payload.img"
	# A label, so the guest can mount the payload whatever device name the two
	# IDE drives get: with no CD-ROM attached the payload probe lands on /dev/sda
	# and the installed disk on /dev/sdb, the opposite of a boot with the ISO.
	mkfs.ext4 -q -F -L celestial-pay -d "$WORK/payload" "$WORK/payload.img" 16M ||
		{ echo "smoke: cannot build the payload image" >&2; exit 1; }
}

boot_installed() { # boot_installed NAME [extra args...]
	local name=$1
	shift
	# QEMU 11 refuses a read-only raw image on a plain IDE disk: it starts and
	# exits with "Block node is read-only". A CD-ROM drive is not an option
	# either, because it would take /dev/sr0, which the checks need for the
	# medium, and would move the payload off /dev/sdb. So the image is writable
	# at the QEMU level; the guest mounts it with -o ro in every check.
	start_qemu "$name" \
		-drive "file=$DISK,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1" \
		"$@"
}

login_setup() {
	# A passwordless sudo rule for the checks, then the payload.
	serial_run "$WORK/login.log" \
		--cmd "echo celestial | sudo -S sh -c 'echo \"celestial ALL=(ALL) NOPASSWD:ALL\" > /etc/sudoers.d/90-celestial-test; chmod 440 /etc/sudoers.d/90-celestial-test'" \
		--cmd "sudo mkdir -p /mnt; for i in \$(seq 1 20); do [ -e /dev/disk/by-label/celestial-pay ] && break; sleep 3; done; sudo mount -o ro LABEL=celestial-pay /mnt && ls /mnt"
}

check_stage() {
	payload_image
	say "check: booting the installed disk with no network"
	# The ISO is the offline package source for the apt check, so it must be
	# here as /dev/sr0; the payload image stays /dev/sdb.
	boot_installed check \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on"
	login_setup
	serial_run "$OUT/check-console.log" \
		--cmd "sudo sh /mnt/verify-installed-btrfs.sh installed" || true

	# The greeter is up but nobody is logged in, so this shot is the greeter.
	qmp shot:10-installed-greeter || true
	qmp click:640,430 sleep:3 shot:10-greeter-click || true

	# A test-only autologin drop-in, then a fresh greeter, so the desktop can be
	# photographed and plasmashell checked. The installed system keeps its own
	# settings: this file is written by the test into the guest, not shipped.
	serial_run "$OUT/gui-login.log" \
		--cmd "printf '[Autologin]\nUser=celestial\nSession=plasmax11\n' | sudo -n tee /etc/sddm.conf.d/99-celestial-test-autologin.conf" \
		--cmd "sudo -n systemctl restart sddm" \
		--cmd "for i in \$(seq 1 16); do sleep 15; pgrep -x plasmashell >/dev/null && break; done; pgrep -x plasmashell >/dev/null && echo PLASMASHELL=running || echo PLASMASHELL=stopped" || true
	qmp sleep:5 shot:10-installed-desktop || true
	check "installed: the desktop is running" "$OUT/gui-login.log" '^PLASMASHELL=running$'
	qmp quit || true
	QEMU_PID=

	check "installed: root has zstd:3, noatime, subvol=@" "$OUT/check-console.log" 'OK   root (compresses|mounts|is)'
	check "installed: all nine subvolumes" "$OUT/check-console.log" 'OK   subvolume @swap$'
	check "installed: every btrfs mount has the options" "$OUT/check-console.log" 'OK   every btrfs mount'
	check "installed: fstab lines have the options" "$OUT/check-console.log" 'OK   every fstab btrfs line'
	check "installed: install snapshot listed" "$OUT/check-console.log" 'OK   the install-end snapshot is listed'
	check "installed: snapper lists the install snapshot" "$OUT/check-console.log" 'OK   snapper lists the install-end snapshot'
	check "installed: snapshot submenu in GRUB" "$OUT/check-console.log" 'OK   GRUB has the Celestial snapshots submenu'
	check "installed: offline apt made a pre/post pair" "$OUT/check-console.log" 'OK   apt made a snapper pre/post pair'
	check "installed: test snapshot created" "$OUT/check-console.log" 'OK   created test snapshot'
	check "installed: verifier found no fault" "$OUT/check-console.log" '^FAILURES=0$'
	n=$(sed -n 's/^SNAPSHOT=\([0-9][0-9]*\)$/\1/p' "$OUT/check-console.log" | tail -1)
	[ -n "$n" ] && pass "snapshot number: $n" || fail "no snapshot number"
	echo "$n" >"$WORK/snapshot-number"
}

snapshot_stage() {
	local n
	n=$(cat "$WORK/snapshot-number" 2>/dev/null || true)
	[ -n "$n" ] || { fail "no snapshot number: run the check stage first"; return; }
	say "snapshot: booting snapshot $n read-only"
	boot_installed snapshot
	login_setup
	serial_run "$OUT/snapshot-console.log" \
		--cmd "sudo sh /mnt/verify-installed-btrfs.sh snapshot" || true
	qmp shot:11-snapshot-boot || true
	serial_run "$OUT/rollback-console.log" \
		--cmd "sudo /usr/local/sbin/celestial-snapshot-rollback $n" \
		--cmd "sudo grub-editenv /boot/grub/grubenv unset next_entry" \
		--cmd "sudo nohup sh -c 'sleep 3; systemctl reboot' >/dev/null 2>&1 & true" || true
	qmp quit || true
	QEMU_PID=

	check "snapshot: root is the snapshot subvolume" "$OUT/snapshot-console.log" 'OK   root is the snapshot subvolume'
	check "snapshot: root is read-only" "$OUT/snapshot-console.log" 'OK   the snapshot root is read-only'
	check "snapshot: later file is gone" "$OUT/snapshot-console.log" 'OK   the file written after the snapshot is gone'
	check "snapshot: home files stay out of the root snapshot" "$OUT/snapshot-console.log" 'OK   a home file is not part of a root snapshot'
	check "snapshot: verifier found no fault" "$OUT/snapshot-console.log" '^FAILURES=0$'
	check "rollback: new @ created" "$OUT/rollback-console.log" 'new root: *@$'
}

rollback_stage() {
	say "rollback: booting @ again"
	boot_installed rollback
	login_setup
	serial_run "$OUT/rollback-boot-console.log" \
		--cmd "sudo sh /mnt/verify-installed-btrfs.sh rollback" || true
	qmp shot:12-after-rollback quit || true
	QEMU_PID=

	check "rollback: root is @ again" "$OUT/rollback-boot-console.log" 'OK   root is @ again'
	check "rollback: later file is gone" "$OUT/rollback-boot-console.log" 'OK   rollback removed the later file'
	check "rollback: a root rollback keeps home files" "$OUT/rollback-boot-console.log" 'OK   a root rollback keeps home files'
	check "rollback: old root kept" "$OUT/rollback-boot-console.log" 'OK   the old root is kept'
	check "rollback: snapper still works" "$OUT/rollback-boot-console.log" 'OK   snapper still works'
	check "rollback: verifier found no fault" "$OUT/rollback-boot-console.log" '^FAILURES=0$'
}

case $STAGE in
	install) install_stage ;;
	check) check_stage ;;
	snapshot) snapshot_stage ;;
	rollback) rollback_stage ;;
	all)
		install_stage; check_stage; snapshot_stage; rollback_stage
		;;
	*) usage ;;
esac

echo
if [ "$fails" = 0 ]; then
	say "OK (all checks passed)"
	exit 0
fi
say "FAILED ($fails check(s))"
exit 1
