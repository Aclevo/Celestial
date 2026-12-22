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
#   recovery  boot the ISO in recovery mode, restore a snapshot from the
#             screen, repair the installed disk, and check the screen
#   recovery-installed
#             boot the installed GRUB entry celestial-recovery and drive the
#             new top menu, Troubleshoot tiles, SMART, crash reports, memory
#             test, Continue, Use a device and Turn off
#   refresh   on a copy of the installed disk, boot the ISO in recovery mode,
#             run Troubleshoot > Refresh Celestial, then boot the disk and
#             check that /home and the account stay and @ is fresh
#   all       the four install stages and the recovery stage (default)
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

# The raw PPM of every screenshot goes to the work directory, not to /tmp:
# /tmp here is a 1.9 GB tmpfs, and an OCR run that is killed leaves its frame
# behind until the tmpfs is full and every later screendump fails.
qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" \
	--ppm "$WORK/ppm" "$@"; }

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
		--boot-timeout 2400 --pass celestial --log "$log" "$@"
}

serial_run_live() { # serial_run_live LOGFILE [args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user \
		--boot-timeout 2400 --pass live --log "$log" "$@"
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
		# Keep the failure reason from Calamares' own log, not just the dialog.
		serial_run_live "$OUT/install-failed-session.log" \
			--cmd "sudo -n tail -120 /root/.cache/calamares/session.log" || true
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

live_prep() { # live_prep NAME LOG [--cmd ...]
	# Boot the live ISO with the installed disk attached. This prepares a
	# file on the installed disk (a crash fixture or a next_entry value)
	# without waiting for the large installed initrd to load. The live user
	# has passwordless sudo; the disk is unmounted before the helper exits.
	local name=$1 log=$2
	shift 2
	start_qemu "$name" \
		-drive "file=$DISK,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 quiet"
	serial_run_live "$log" "$@" || true
	qmp quit || true
	QEMU_PID=
	sleep 2
}

wait_qemu_exit() {
	local pid=$QEMU_PID i state
	[ -n "$pid" ] || return 0
	for i in $(seq 1 120); do
		kill -0 "$pid" 2>/dev/null || break
		state=$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)
		[ "$state" = Z ] && break
		sleep 1
	done
	if kill -0 "$pid" 2>/dev/null; then
		kill "$pid" 2>/dev/null
		wait "$pid" 2>/dev/null || true
		QEMU_PID=
		return 1
	fi
	wait "$pid" 2>/dev/null || true
	QEMU_PID=
	return 0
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
	# The serial console can glue a terminal escape sequence to the start of
	# this line, so the marker is matched anywhere in it.
	check "installed: the desktop is running" "$OUT/gui-login.log" 'PLASMASHELL=running'
	qmp quit || true
	QEMU_PID=

	check "installed: root has zstd:3, noatime, subvol=@" "$OUT/check-console.log" 'OK   root (compresses|mounts|is)'
	check "installed: all nine subvolumes" "$OUT/check-console.log" 'OK   subvolume @swap$'
	check "installed: every btrfs mount has the options" "$OUT/check-console.log" 'OK   every btrfs mount'
	check "installed: fstab lines have the options" "$OUT/check-console.log" 'OK   every fstab btrfs line'
	check "installed: install snapshot listed" "$OUT/check-console.log" 'OK   the install-end snapshot is listed'
	check "installed: snapper lists the install snapshot" "$OUT/check-console.log" 'OK   snapper lists the install-end snapshot'
	check "installed: snapshot submenu in GRUB" "$OUT/check-console.log" 'OK   GRUB has the Celestial snapshots submenu'
	check "installed: old 80snapper hook is disabled" "$OUT/check-console.log" 'OK   DISABLE_APT_SNAPSHOT disables the old 80snapper hook'
	check "installed: old 80snapper hook has no pre/post invoke" "$OUT/check-console.log" 'OK   the old 80snapper apt hook has no pre/post invoke'
	check "installed: offline apt made one pre-update snapshot" "$OUT/check-console.log" 'OK   apt made one pre-update snapshot'
	check "installed: offline apt made no old snapper pre/post pair" "$OUT/check-console.log" 'OK   apt made no old snapper pre/post pair'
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

# ---- recovery stage ---------------------------------------------------------
# Drives the graphical recovery screen with clicks at fixed positions on the
# 1280x800 screen the harness gives the VM, and checks what the screen did to
# the disk with the same verifier the other stages use. Stage "recovery" needs
# the installed disk that stage "check" leaves behind.
recovery_stage() {
	payload_image

	# The boot menu as a person sees it. The ISO boots its default entry after
	# five seconds, so this shot is taken inside the menu.
	say "recovery: photographing the boot menu"
	start_qemu menu \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on"
	qmp sleep:2 shot:20-boot-menu
	qmp quit || true
	QEMU_PID=

	# The check stage made its test snapshot 5 and then wrote
	# /etc/celestial-test-marker and /home/celestial/celestial-test-marker into
	# @. The snapshot has no such file and @ does, which is exactly what the
	# restore has to act on. The screen selects the newest snapshot, and every
	# snapshot on this disk was made before the marker was written.
	# @ needs a file that the snapshots do not have. The check stage wrote one,
	# and an earlier run of this stage may have restored it away, so it is
	# written again from the installed system itself. Every snapshot on the disk
	# was made before this file, so a restore has to remove it.
	say "recovery: writing the test marker on the installed system"
	boot_installed recovery-prep
	login_setup
	serial_run "$OUT/recovery-prep.log" \
		--cmd "findmnt -no OPTIONS / | sed -n 's/.*subvol=\([^,]*\).*/ROOTSUBVOL=\1/p'" \
		--cmd "sudo -n touch /etc/celestial-test-marker" \
		--cmd "sudo -n sh -c 'printf home > /home/celestial/celestial-test-marker; chown celestial:celestial /home/celestial/celestial-test-marker'" \
		--cmd "sudo -n systemctl poweroff" || true
	qmp quit || true
	QEMU_PID=
	check "recovery: the test runs on @, not on a snapshot" \
		"$OUT/recovery-prep.log" '^ROOTSUBVOL=/@$'

	say "recovery: booting the ISO in recovery mode"
	start_qemu recovery-iso \
		-drive "file=$DISK,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 celestial.recovery=1 quiet"
	if ! qmp wait:'Celestial Recovery':300 shot:22-recovery-home; then
		fail "the recovery screen did not start"
		qmp shot:22-recovery-noscreen || true
		qmp quit || true
		QEMU_PID=
		return
	fi
	pass "the recovery screen started"
	# The status line is 12 px and OCR misses it, so the screen gets a moment to
	# look at the disk before the tiles are used. The restore that follows is
	# the proof that it found the system.
	sleep 30
	qmp wait:'Troubleshoot':60 shot:22-recovery-home
	qmp ocr >"$OUT/recovery-home-ocr.txt" 2>&1 || true
	check "recovery: the top menu has Continue" "$OUT/recovery-home-ocr.txt" 'Continue'
	check "recovery: the top menu has Use a device" "$OUT/recovery-home-ocr.txt" 'Use a device'
	check "recovery: the top menu has Turn off" "$OUT/recovery-home-ocr.txt" 'Turn off'
	# Troubleshoot opens the page with the six existing tasks and two hardware
	# checks. Restore is tile 1, top left.
	qmp click:640,460 sleep:3
	qmp wait:'Restore to a snapshot':60 shot:22b-recovery-troubleshoot
	qmp click:360,216 sleep:3
	# The row text is too small for OCR, and only eight rows fit on the page, so
	# the line above the list is the signal that the list was read and the
	# newest snapshot is selected.
	if ! qmp wait:'snapshots. The newest is.*selected':180 shot:23-recovery-snapshots; then
		fail "the snapshot page did not list the snapshots"
	fi
	qmp ocr >"$OUT/recovery-snapshots-ocr.txt" 2>&1 || true
	check "recovery: the list shows the snapshots and selects one" \
		"$OUT/recovery-snapshots-ocr.txt" 'newest is.*selected'

	# Restore this snapshot, then the yes on the confirm page. Both buttons sit
	# at the bottom right; the page under the pointer is what a click hits.
	qmp click:1040,716 sleep:3
	# The yes button text is small; the page heading above it is not.
	if ! qmp wait:'Restore snapshot [0-9]+':180 shot:24-recovery-confirm; then
		fail "the confirm page did not appear"
	fi
	qmp ocr >"$OUT/recovery-confirm-ocr.txt" 2>&1 || true
	# The page must show the target device and the snapshot it will restore.
	check "recovery: the confirm page names the snapshot" \
		"$OUT/recovery-confirm-ocr.txt" 'Restore snapshot [0-9]+'
	check "recovery: the confirm page names the target" \
		"$OUT/recovery-confirm-ocr.txt" 'on /dev/sda'
	check "recovery: the confirm page says home files stay" \
		"$OUT/recovery-confirm-ocr.txt" '@home'
	qmp click:1030,716
	if ! qmp wait:'Restoring snapshot.*done':900 shot:25-recovery-restored; then
		fail "the restore did not finish"
		qmp shot:25-recovery-restore-failed || true
	fi
	qmp quit || true
	QEMU_PID=

	say "recovery: booting the installed disk after the restore"
	boot_installed recovery-rollback
	login_setup
	serial_run "$OUT/recovery-rollback.log" \
		--cmd "sudo sh /mnt/verify-installed-btrfs.sh rollback" \
		--cmd "sudo -n sh -c 'test -e /etc/celestial-test-marker && echo MARKER=present || echo MARKER=gone'" \
		--cmd "sudo -n sh -c 'test -e /home/celestial/celestial-test-marker && echo HOMEMARKER=present || echo HOMEMARKER=gone'" \
		--cmd "sudo -n cat /etc/systemd/journald.conf.d/50-celestial-persistent.conf" \
		--cmd "sudo -n journalctl --disk-usage" || true
	qmp shot:26-after-recovery-rollback quit || true
	QEMU_PID=
	check "recovery: the restore put the old tree back" \
		"$OUT/recovery-rollback.log" '^MARKER=gone$'
	check "recovery: home files stay after the restore" \
		"$OUT/recovery-rollback.log" '^HOMEMARKER=present$'
	check "recovery: the old root is kept" \
		"$OUT/recovery-rollback.log" 'OK   the old root is kept as @\.rolledback-'
	check "recovery: the verifier found no fault" \
		"$OUT/recovery-rollback.log" '^FAILURES=0$'
	check "recovery: the installed journal is capped at 128M" \
		"$OUT/recovery-rollback.log" 'SystemMaxUse=128M'

	# The repair tasks write to the disk, so they run on a qcow2 whose backing
	# file is the installed disk: the small copy keeps the install for the
	# other stages intact and costs almost no disk space.
	say "recovery: repair stage on a copy of the installed disk"
	rm -f "$WORK/repair.qcow2"
	# The backing file must be absolute, or qemu-img looks for it next to the
	# new image and doubles the path.
	qemu-img create -q -f qcow2 -b "$(realpath "$DISK")" -F qcow2 \
		"$WORK/repair.qcow2" || {
		echo "smoke: cannot make the repair copy" >&2
		return
	}
	start_qemu recovery-repair \
		-drive "file=$WORK/repair.qcow2,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 celestial.recovery=1 quiet"
	if ! qmp wait:'Troubleshoot':300 shot:27-recovery-repair-home; then
		fail "the recovery screen did not start for the repair"
		qmp quit || true
		QEMU_PID=
		return
	fi
	qmp click:640,460 sleep:3
	if ! qmp wait:'Restore to a snapshot':60 shot:27-recovery-repair-troubleshoot; then
		fail "the Troubleshoot page did not appear for the repair"
	fi
	qmp click:940,216 sleep:3
	qmp wait:'Repair the boot loader':60 shot:27-recovery-repair
	qmp click:640,236 sleep:2
	if ! qmp wait:'runs grub-install':120 shot:28-recovery-repair-confirm; then
		fail "the boot loader confirm page did not appear"
	fi
	qmp click:1030,716
	if ! qmp wait:'Repairing the boot loader.*done':900 shot:29-recovery-repair-done; then
		fail "the boot loader repair did not finish"
	fi
	qmp ocr >"$OUT/recovery-repair-ocr.txt" 2>&1 || true
	check "recovery: the boot loader repair ran grub-install" \
		"$OUT/recovery-repair-ocr.txt" 'grub.install'
	check "recovery: the boot loader repair ran update-grub" \
		"$OUT/recovery-repair-ocr.txt" 'update.grub'

	# Back to the Troubleshoot menu, then the initramfs, then the file system check.
	qmp click:1080,716 sleep:3
	qmp click:940,216 sleep:3
	qmp click:640,536 sleep:2
	if ! qmp wait:'rebuilds the initramfs':120 shot:30-recovery-initramfs-confirm; then
		fail "the initramfs confirm page did not appear"
	fi
	qmp click:1030,716
	if ! qmp wait:'Rebuilding the initramfs.*done':900 shot:31-recovery-initramfs-done; then
		fail "the initramfs rebuild did not finish"
	fi
	qmp click:1080,716 sleep:3
	qmp click:940,216 sleep:3
	qmp click:640,386 sleep:2
	if ! qmp wait:'only when a second copy':120 shot:32-recovery-fs-confirm; then
		fail "the file system confirm page did not appear"
	fi
	qmp click:1030,716
	if ! qmp wait:'Checking the file system.*done':1800 shot:33-recovery-fs-done; then
		fail "the file system check did not finish"
	fi
	qmp quit || true
	QEMU_PID=

	# The repaired copy must still boot.
	say "recovery: booting the repaired copy"
	start_qemu repaired \
		-drive "file=$WORK/repair.qcow2,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1"
	serial_run "$OUT/recovery-boot-after-repair.log" --cmd "echo BOOT=ok"
	qmp shot:34-repaired-boot quit || true
	QEMU_PID=
	check "recovery: the repaired disk boots" \
		"$OUT/recovery-boot-after-repair.log" '^BOOT=ok$'

	# A blank disk must not be mistaken for an installed system.
	say "recovery: negative test, no installed Celestial system"
	rm -f "$WORK/blank.qcow2"
	qemu-img create -q -f qcow2 "$WORK/blank.qcow2" 2G
	start_qemu recovery-blank \
		-drive "file=$WORK/blank.qcow2,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 celestial.recovery=1 quiet"
	if qmp wait:'Celestial Recovery':300 shot:35-recovery-no-target; then
		# The status line is too small for OCR, so the Restore tile is used:
		# with no system found it must open the page that says so in its title.
		qmp sleep:15 click:640,460 sleep:3 click:360,216 sleep:3
		if qmp wait:'No installed Celestial system found':60 shot:35-recovery-no-target; then
			qmp ocr >"$OUT/recovery-no-target-ocr.txt" 2>&1 || true
			check "recovery: a blank disk is not taken for a system" \
				"$OUT/recovery-no-target-ocr.txt" 'No installed Celestial system'
		else
			fail "the blank disk page did not say no system was found"
		fi
	else
		fail "the recovery screen did not start with a blank disk"
	fi
	qmp quit || true
	QEMU_PID=

	say "recovery: shots in $OUT ($(ls "$OUT"/*.png 2>/dev/null | wc -l) files)"
}

# ---- installed recovery stage ----------------------------------------------
# Boots the installed GRUB entry celestial-recovery (id celestial-recovery) via
# the one-time next_entry mechanism, drives the Windows-style top menu and the
# Troubleshoot page, and checks SMART, crash reports, memtest, Continue, Use a
# device and Turn off. Needs the installed disk that the earlier stages leave.
recovery_installed_stage() {
	payload_image

	say "installed-recovery: saving crash fixtures and arming celestial-recovery"
	# /var/log is the @log subvolume on an installed Celestial system, so
	# /var/log/celestial-crash is @log/celestial-crash at the top level.
	live_prep ri-prep "$OUT/recovery-installed-prep.log" \
		--cmd "sudo -n sh -c 'dev=\$(blkid -t TYPE=btrfs -o device | head -1); mkdir -p /mnt/top; mount -o rw,subvolid=5 \$dev /mnt/top; mkdir -p /mnt/top/@log/celestial-crash; printf \"time=2026-12-16T06:00:00+00:00\\nreason=kernel panic\\nversion=6.12.118+deb13-amd64\\n\" > /mnt/top/@log/celestial-crash/meta; printf \"BUG: kernel panic test report\\nCall Trace:\\n  test-frame\\n\" > /mnt/top/@log/celestial-crash/crash-20261216-060000.log; printf \"BUG: second test report\\n\" > /mnt/top/@log/celestial-crash/crash-20261216-070000.log; ls -1 /mnt/top/@log/celestial-crash; rm -f /mnt/top/@/boot/grub/grubenv; grub-editenv /mnt/top/@/boot/grub/grubenv create; grub-editenv /mnt/top/@/boot/grub/grubenv set next_entry=celestial-recovery; grub-editenv /mnt/top/@/boot/grub/grubenv list; sync; umount /mnt/top'"
	check "installed-recovery: crash fixtures saved" \
		"$OUT/recovery-installed-prep.log" 'crash-20261216-060000.log'
	check "installed-recovery: next_entry is celestial-recovery" \
		"$OUT/recovery-installed-prep.log" '^next_entry=celestial-recovery$'

	say "installed-recovery: booting the installed GRUB entry celestial-recovery"
	boot_installed ri-home
	if ! qmp wait:'Celestial Recovery':600 shot:40-installed-recovery-home; then
		fail "installed-recovery: the recovery screen did not start from @recovery"
		qmp quit || true
		QEMU_PID=
		return
	fi
	sleep 25
	qmp shot:40-installed-recovery-home
	qmp ocr >"$OUT/recovery-installed-home-ocr.txt" 2>&1 || true
	check "installed-recovery: top menu has Continue" \
		"$OUT/recovery-installed-home-ocr.txt" 'Continue'
	check "installed-recovery: top menu has Use a device" \
		"$OUT/recovery-installed-home-ocr.txt" 'Use a device'
	check "installed-recovery: top menu has Troubleshoot" \
		"$OUT/recovery-installed-home-ocr.txt" 'Troubleshoot'
	check "installed-recovery: top menu has Turn off" \
		"$OUT/recovery-installed-home-ocr.txt" 'Turn off'

	# Use a device page: the firmware option and the USB list are shown.
	qmp click:640,340 sleep:3
	if ! qmp wait:'Firmware boot menu':60 shot:41-use-device; then
		fail "installed-recovery: Use a device did not open"
	fi
	qmp ocr >"$OUT/recovery-installed-device-ocr.txt" 2>&1 || true
	check "installed-recovery: Use a device names the firmware menu" \
		"$OUT/recovery-installed-device-ocr.txt" 'Firmware boot menu'
	qmp click:160,716 sleep:3
	qmp wait:'Troubleshoot':60

	# Troubleshoot: all eight tiles are on the page.
	qmp click:640,460 sleep:3
	if ! qmp wait:'Restore to a snapshot':60 shot:42-troubleshoot; then
		fail "installed-recovery: Troubleshoot did not open"
	fi
	qmp ocr >"$OUT/recovery-installed-troubleshoot-ocr.txt" 2>&1 || true
	for label in 'Restore to a snapshot' 'Repair the system' 'Terminal' \
		'Root shell' 'System logs' 'Reinstall Celestial' 'Memory test' \
		'Disk health'; do
		check "installed-recovery: Troubleshoot has $label" \
			"$OUT/recovery-installed-troubleshoot-ocr.txt" "$label"
	done

	# Existing tiles still open. Terminal, Root shell and Repair open pages;
	# the snapshot list and the reinstall confirmation are checked too.
	qmp click:360,338 sleep:3
	qmp 'type:echo abc' key:ret sleep:2 shot:43-terminal
	qmp ocr >"$OUT/recovery-installed-terminal-ocr.txt" 2>&1 || true
	check "installed-recovery: Terminal runs commands as the live user" \
		"$OUT/recovery-installed-terminal-ocr.txt" 'abc'
	# OCR often misreads the host name or the "(live)" prefix, but the
	# account part of the prompt stays readable. Check that part.
	check "installed-recovery: Terminal prompt is the live user" \
		"$OUT/recovery-installed-terminal-ocr.txt" 'user@'
	qmp click:160,716 sleep:2
	qmp click:940,338 sleep:3
	qmp 'type:echo xyz' key:ret sleep:2 shot:43-rootshell
	qmp ocr >"$OUT/recovery-installed-rootshell-ocr.txt" 2>&1 || true
	check "installed-recovery: Root shell runs commands as root" \
		"$OUT/recovery-installed-rootshell-ocr.txt" 'xyz'
	check "installed-recovery: Root shell prompt is root" \
		"$OUT/recovery-installed-rootshell-ocr.txt" 'root@'
	qmp click:160,716 sleep:2
	qmp click:360,216 sleep:3
	qmp wait:'snapshots. The newest is.*selected':120 shot:43-snapshots ||
		fail "installed-recovery: the snapshot list did not load"
	qmp click:160,716 sleep:2
	qmp click:940,216 sleep:3
	qmp wait:'Repair the boot loader':60 shot:43-repair ||
		fail "installed-recovery: the Repair page did not open"
	qmp click:160,716 sleep:2
	qmp click:940,460 sleep:3
	qmp wait:'Start the installer':60 shot:43-reinstall-confirm ||
		fail "installed-recovery: the Reinstall confirmation did not open"
	qmp click:200,716 sleep:2

	# System logs -> Crash reports lists the meta file and the saved logs.
	qmp click:360,460 sleep:3
	qmp wait:'Crash reports':60 shot:43-logs ||
		fail "installed-recovery: System logs did not open"
	sleep 5
	qmp click:1030,716 sleep:8 shot:43-crash-reports
	qmp ocr >"$OUT/recovery-installed-crash-ocr.txt" 2>&1 || true
	check "installed-recovery: Crash reports shows the meta file" \
		"$OUT/recovery-installed-crash-ocr.txt" 'Meta file|kernel panic'
	check "installed-recovery: Crash reports lists a saved report" \
		"$OUT/recovery-installed-crash-ocr.txt" 'crash-20261216|second test report'
	qmp click:160,716 sleep:2
	qmp click:160,716 sleep:2

	# Disk health (SMART): read-only smartctl on the target disk.
	qmp click:940,582 sleep:3
	if ! qmp wait:'Run the disk health check':60 shot:44-smart-confirm; then
		fail "installed-recovery: the SMART confirm page did not appear"
	fi
	qmp ocr >"$OUT/recovery-installed-smart-confirm-ocr.txt" 2>&1 || true
	check "installed-recovery: SMART confirm shows the target" \
		"$OUT/recovery-installed-smart-confirm-ocr.txt" 'Target: /dev/sda1'
	check "installed-recovery: SMART confirm says read-only" \
		"$OUT/recovery-installed-smart-confirm-ocr.txt" 'read-only'
	qmp click:1030,716
	if ! qmp wait:'disk health.*done':300 shot:44-smart-done; then
		fail "installed-recovery: the SMART check did not finish"
	fi
	qmp ocr >"$OUT/recovery-installed-smart-ocr.txt" 2>&1 || true
	check "installed-recovery: SMART ran smartctl" \
		"$OUT/recovery-installed-smart-ocr.txt" 'smartctl'
	qmp click:1080,716 sleep:3

	# Memory test: confirm, arm celestial-memtest, reboot into memtest86+.
	qmp click:360,582 sleep:3
	if ! qmp wait:'Run the memory test':60 shot:45-memtest-confirm; then
		fail "installed-recovery: the memory test confirm page did not appear"
	fi
	qmp ocr >"$OUT/recovery-installed-memtest-confirm-ocr.txt" 2>&1 || true
	check "installed-recovery: memory test confirm shows the target" \
		"$OUT/recovery-installed-memtest-confirm-ocr.txt" 'Target: /dev/sda1'
	qmp click:1030,716
	if ! qmp wait:'Starting the memory test.*done':120 shot:45-memtest-armed; then
		fail "installed-recovery: the memory test entry was not armed"
	fi
	qmp ocr >"$OUT/recovery-installed-memtest-armed-ocr.txt" 2>&1 || true
	check "installed-recovery: the next boot is celestial-memtest" \
		"$OUT/recovery-installed-memtest-armed-ocr.txt" 'celestial-memtest'
	qmp click:1080,716
	if ! wait_qemu_exit; then
		fail "installed-recovery: the memory test reboot did not restart the VM"
	fi
	say "installed-recovery: booting the one-time memtest entry"
	boot_installed ri-memtest
	if qmp wait:'[Mm]emtest|[Pp]ass|[Mm]emory test':120 shot:46-memtest; then
		pass "installed-recovery: memtest86+ started from celestial-memtest"
	else
		fail "installed-recovery: memtest86+ did not start from celestial-memtest"
		qmp shot:46-memtest-failed || true
	fi
	qmp quit || true
	QEMU_PID=
	sleep 2

	# next_entry was consumed by GRUB when memtest started. Arm it again from
	# the live ISO for the Use a device test.
	say "installed-recovery: arming recovery for Use a device"
	live_prep ri-device-pre "$OUT/recovery-installed-device-pre.log" \
		--cmd "sudo -n sh -c 'dev=\$(blkid -t TYPE=btrfs -o device | head -1); mkdir -p /mnt/top; mount -o rw,subvolid=5 \$dev /mnt/top; rm -f /mnt/top/@/boot/grub/grubenv; grub-editenv /mnt/top/@/boot/grub/grubenv create; grub-editenv /mnt/top/@/boot/grub/grubenv set next_entry=celestial-recovery; grub-editenv /mnt/top/@/boot/grub/grubenv list; sync; umount /mnt/top'"
	check "installed-recovery: recovery armed for Use a device" \
		"$OUT/recovery-installed-device-pre.log" '^next_entry=celestial-recovery$'

	boot_installed ri-device
	if ! qmp wait:'Celestial Recovery':600 shot:47-use-device-boot; then
		fail "installed-recovery: the recovery screen did not start for Use a device"
		qmp quit || true
		QEMU_PID=
		return
	fi
	sleep 20
	qmp click:640,340 sleep:3
	qmp wait:'Firmware boot menu':60 sleep:2
	qmp click:640,198 sleep:3
	if ! qmp wait:'Restart to the firmware boot menu':60 shot:47-use-device-confirm; then
		fail "installed-recovery: the firmware confirmation did not appear"
	fi
	qmp click:1030,716
	if wait_qemu_exit; then
		pass "installed-recovery: Use a device restarted the VM"
	else
		fail "installed-recovery: Use a device did not restart the VM"
	fi
	sleep 2

	# The VM reset. Arm recovery again from the live ISO for Continue.
	say "installed-recovery: arming recovery for Continue"
	live_prep ri-continue-pre "$OUT/recovery-installed-device-after.log" \
		--cmd "sudo -n sh -c 'dev=\$(blkid -t TYPE=btrfs -o device | head -1); mkdir -p /mnt/top; mount -o rw,subvolid=5 \$dev /mnt/top; rm -f /mnt/top/@/boot/grub/grubenv; grub-editenv /mnt/top/@/boot/grub/grubenv create; grub-editenv /mnt/top/@/boot/grub/grubenv set next_entry=celestial-recovery; grub-editenv /mnt/top/@/boot/grub/grubenv list; sync; umount /mnt/top'"
	check "installed-recovery: recovery armed for Continue" \
		"$OUT/recovery-installed-device-after.log" '^next_entry=celestial-recovery$'

	say "installed-recovery: booting recovery for Continue"
	boot_installed ri-continue
	if ! qmp wait:'Celestial Recovery':600 shot:48-continue-boot; then
		fail "installed-recovery: the recovery screen did not start for Continue"
		qmp quit || true
		QEMU_PID=
		return
	fi
	sleep 20
	qmp click:640,220 sleep:3
	if ! qmp wait:'Continue to Celestial':60 shot:48-continue-confirm; then
		fail "installed-recovery: the Continue confirmation did not appear"
	fi
	qmp click:1030,716
	if wait_qemu_exit; then
		pass "installed-recovery: Continue restarted the VM"
	else
		fail "installed-recovery: Continue did not restart the VM"
	fi
	sleep 2
	# Arm recovery again from the live ISO for the Turn off test.
	live_prep ri-off-pre "$OUT/recovery-installed-continue-after.log" \
		--cmd "sudo -n sh -c 'dev=\$(blkid -t TYPE=btrfs -o device | head -1); mkdir -p /mnt/top; mount -o rw,subvolid=5 \$dev /mnt/top; rm -f /mnt/top/@/boot/grub/grubenv; grub-editenv /mnt/top/@/boot/grub/grubenv create; grub-editenv /mnt/top/@/boot/grub/grubenv set next_entry=celestial-recovery; grub-editenv /mnt/top/@/boot/grub/grubenv list; sync; umount /mnt/top'"
	check "installed-recovery: recovery armed for Turn off" \
		"$OUT/recovery-installed-continue-after.log" '^next_entry=celestial-recovery$'

	# Turn off: the screen powers the VM off.
	say "installed-recovery: booting recovery for Turn off"
	boot_installed ri-off
	if ! qmp wait:'Celestial Recovery':600 shot:49-off-boot; then
		fail "installed-recovery: the recovery screen did not start for Turn off"
		qmp quit || true
		QEMU_PID=
		return
	fi
	sleep 20
	qmp click:640,580
	if wait_qemu_exit; then
		pass "installed-recovery: Turn off powered the VM off"
	else
		fail "installed-recovery: Turn off did not power the VM off"
	fi

	say "installed-recovery: shots in $OUT ($(ls "$OUT"/*.png 2>/dev/null | wc -l) files)"
}

refresh_stage() {
	payload_image
	local disk=$WORK/refresh.qcow2
	rm -f "$disk"
	qemu-img create -q -f qcow2 -b "$(realpath "$DISK")" -F qcow2 \
		"$disk" || { fail "refresh: cannot make the disk copy"; return; }

	# Write markers into the installed copy: a home file that must stay, an
	# old root file that must go, and a second account and home.
	say "refresh: preparing markers on the copy of the installed disk"
	start_qemu refresh-prep \
		-drive "file=$disk,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1"
	login_setup
	serial_run "$OUT/refresh-prep.log" \
		--cmd "sudo -n sh -c 'printf home > /home/celestial/refresh-home-marker; chown celestial:celestial /home/celestial/refresh-home-marker'" \
		--cmd "sudo -n touch /etc/celestial-old-marker" \
		--cmd "sudo -n useradd -m -s /bin/bash other && echo 'other:otherpass' | sudo -n chpasswd" \
		--cmd "sudo -n sh -c 'printf other > /home/other/refresh-other-marker; chown other:other /home/other/refresh-other-marker'" \
		--cmd "sudo -n systemctl poweroff" || true
	qmp quit || true
	QEMU_PID=
	check "refresh: the prep wrote the home marker" \
		"$OUT/refresh-prep.log" 'refresh-home-marker' || true

	say "refresh: booting the ISO in recovery mode on the copy"
	start_qemu refresh-iso \
		-drive "file=$disk,format=qcow2,if=ide,index=0" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		-kernel "$WORK/boot/live/vmlinuz" \
		-initrd "$WORK/boot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 celestial.recovery=1 celestial.console=ttyS0,115200 quiet"
	if ! qmp wait:'Celestial Recovery':300 shot:50-refresh-home; then
		fail "refresh: the recovery screen did not start"
		qmp quit || true
		QEMU_PID=
		return
	fi
	sleep 30
	qmp click:640,460 sleep:3
	if ! qmp wait:'Restore to a snapshot':60 shot:50-refresh-troubleshoot; then
		fail "refresh: Troubleshoot did not open"
		qmp quit || true
		QEMU_PID=
		return
	fi
	# Refresh Celestial is tile 10, bottom right (660,564, 560x96).
	qmp click:940,612 sleep:3
	if ! qmp wait:'Refresh Celestial [0-9]':240 shot:51-refresh-confirm; then
		fail "refresh: the Refresh Celestial confirmation did not open"
		qmp ocr >"$OUT/refresh-confirm-ocr.txt" 2>&1 || true
		qmp shot:51-refresh-noconfirm || true
		qmp quit || true
		QEMU_PID=
		return
	fi
	qmp ocr >"$OUT/refresh-confirm-ocr.txt" 2>&1 || true
	check "refresh: the confirm page shows kept items" \
		"$OUT/refresh-confirm-ocr.txt" 'Kept'
	check "refresh: the confirm page shows replaced items" \
		"$OUT/refresh-confirm-ocr.txt" 'Replaced'
	check "refresh: the confirm page names @home" \
		"$OUT/refresh-confirm-ocr.txt" '@home'
	check "refresh: the confirm page lists both accounts" \
		"$OUT/refresh-confirm-ocr.txt" 'celestial, other'
	check "refresh: the confirm page shows the pre-refresh snapshot" \
		"$OUT/refresh-confirm-ocr.txt" 'taken first as #[0-9]+'
	qmp click:1030,716
	if ! qmp wait:'Refreshing Celestial.*done':2400 shot:52-refresh-done; then
		fail "refresh: the refresh did not finish"
		qmp shot:52-refresh-failed || true
		qmp quit || true
		QEMU_PID=
		return
	fi
	qmp ocr >"$OUT/refresh-done-ocr.txt" 2>&1 || true
	qmp quit || true
	QEMU_PID=
	pass "refresh: the refresh finished"

	say "refresh: booting the refreshed disk"
	start_qemu refresh-check \
		-drive "file=$disk,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on"
	# login_setup uses the old password: it proves the account and its shadow
	# entry survived and still have sudo.
	login_setup
	serial_run "$OUT/refresh-check.log" \
		--cmd "test -e /home/celestial/refresh-home-marker && echo HOMEMARKER=present || echo HOMEMARKER=gone" \
		--cmd "sudo -n test -e /home/other/refresh-other-marker && echo OTHERMARKER=present || echo OTHERMARKER=gone" \
		--cmd "test -e /etc/celestial-old-marker && echo OLDMARKER=present || echo OLDMARKER=gone" \
		--cmd "id other && grep -c '^celestial:' /etc/passwd && grep -c '^other:' /etc/passwd" \
		--cmd "sudo -n btrfs subvolume list / | grep -E 'before-refresh|refresh-new' || true" \
		--cmd "printf 'STAGING=%s\\n' \"\$(sudo -n btrfs subvolume list / | grep -c 'path @.refresh-new' || true)\"" \
		--cmd "sudo -n snapper -c root list | grep -E 'before refresh|after install' || true" \
		--cmd "sudo sh /mnt/verify-installed-btrfs.sh installed" || true
	qmp shot:53-refresh-boot quit || true
	QEMU_PID=
	check "refresh: the home file stays" "$OUT/refresh-check.log" '^HOMEMARKER=present$'
	check "refresh: the second user's home file stays" \
		"$OUT/refresh-check.log" '^OTHERMARKER=present$'
	check "refresh: the old root file is gone" \
		"$OUT/refresh-check.log" '^OLDMARKER=gone$'
	check "refresh: the second account still exists" \
		"$OUT/refresh-check.log" 'uid=[0-9]+\(other\)'
	check "refresh: the old root is kept as @.before-refresh" \
		"$OUT/refresh-check.log" 'path @\.before-refresh-'
	check "refresh: no staging subvolume is left" \
		"$OUT/refresh-check.log" '^STAGING=0$'
	check "refresh: a before-refresh snapshot is listed" \
		"$OUT/refresh-check.log" 'before refresh 5\.2\.[0-9]+ to 5\.2\.[0-9]+'
	check "refresh: the verifier found no fault" \
		"$OUT/refresh-check.log" '^FAILURES=0$'
}

case $STAGE in
	refresh) refresh_stage ;;
	install) install_stage ;;
	check) check_stage ;;
	snapshot) snapshot_stage ;;
	rollback) rollback_stage ;;
	recovery) recovery_stage ;;
	recovery-installed) recovery_installed_stage ;;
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
