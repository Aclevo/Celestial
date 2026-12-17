#!/bin/bash
# Test Celestial automatic pre-update snapshots on a Celestial install in QEMU.
#
# usage: scripts/smoke-pre-update-snapshot.sh [-o OUTDIR] [-m MEM] [--disk FILE] ISO
#
# The installed disk is OUTDIR/work/installed.qcow2, the same path
# scripts/smoke-calamares-btrfs.sh uses. If it does not exist, this script runs
# the install stage first (about 10-15 minutes, no network).
#
# It then proves:
#   - an offline apt operation takes a named pre-update-* snapshot before dpkg
#     changes packages, and the snapshot is restorable (has @ /etc and a
#     kernel, read-only) and appears in snapper and in the recovery snapshot
#     list;
#   - a second apt operation inside MIN_INTERVAL does not add another
#     pre-update snapshot and logs the skip;
#   - a simulated snapshot failure logs a warning and apt still succeeds;
#   - restoring the pre-update snapshot through the existing Celestial Recovery
#     target/rollback path puts the old root back.
#
# Logs go to OUTDIR (default doc/pre-update-snapshot). Use a real filesystem
# such as /var/tmp for OUTDIR, not /tmp.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
ISO=
OUT=$REPO_ROOT/doc/pre-update-snapshot
MEM=1536
DISK=

usage() {
	sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case $1 in
		-m) MEM=$2; shift ;;
		-o) OUT=$2; shift ;;
		--disk) DISK=$2; shift ;;
		-h | --help) usage ;;
		-*) usage ;;
		*) ISO=$1 ;;
	esac
	shift
done
[ -n "$ISO" ] && [ -f "$ISO" ] || usage
mkdir -p "$OUT"
WORK=$OUT/work
mkdir -p "$WORK"
DISK=${DISK:-$WORK/installed.qcow2}
ISO=$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")

QEMU=${QEMU:-qemu-system-x86_64}
command -v "$QEMU" >/dev/null || { echo "smoke: no qemu-system-x86_64" >&2; exit 1; }
command -v mkfs.ext4 >/dev/null || { echo "smoke: mkfs.ext4 is required" >&2; exit 1; }

say() { printf 'pre-update-smoke: %s\n' "$*"; }
fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
check() { # check LABEL FILE ERE
	if [ -f "$2" ] && grep -Eq -- "$3" "$2"; then
		pass "$1"
	else
		fail "$1 ($(basename "$2"): no /$3/)"
	fi
}

ACCEL="-enable-kvm -cpu host"
[ -r /dev/kvm ] && [ -w /dev/kvm ] || ACCEL="-accel tcg"

QMP_SOCK=$WORK/pre-update-qmp.sock
SERIAL_SOCK=$WORK/pre-update-serial.sock
QEMU_PID=
cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && wait "$QEMU_PID" 2>/dev/null
}
trap cleanup EXIT INT TERM

qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" \
	--ppm "$WORK/ppm" "$@"; }
serial_run() { # serial_run LOGFILE [serial-run args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user celestial \
		--boot-timeout 2400 --pass celestial --log "$log" "$@"
}
serial_run_live() { # serial_run_live LOGFILE [serial-run args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user user \
		--boot-timeout 2400 --pass live --log "$log" "$@"
}

start_qemu() {
	local name=$1
	shift
	rm -f "$QMP_SOCK" "$SERIAL_SOCK"
	# shellcheck disable=SC2086
	"$QEMU" -name celestial-pre-update -m "$MEM" -smp 2 $ACCEL \
		-vga std -global VGA.vgamem_mb=64 -display none -no-reboot \
		"$@" \
		-qmp "unix:$QMP_SOCK,server=on,wait=off" \
		-serial "unix:$SERIAL_SOCK,server=on,wait=off" \
		>"$WORK/qemu-$name.log" 2>&1 &
	QEMU_PID=$!
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || {
			echo "smoke: QEMU exited" >&2
			tail -20 "$WORK/qemu-$name.log" >&2
			exit 1
		}
		[ -S "$QMP_SOCK" ] && [ -S "$SERIAL_SOCK" ] && return 0
		sleep 0.5
	done
	echo "smoke: QEMU sockets did not appear" >&2
	exit 1
}

boot_installed() {
	start_qemu "$1" \
		-drive "file=$DISK,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on"
}

payload_image() {
	mkdir -p "$WORK/payload"
	cat >"$WORK/payload/guest.sh" <<'GUEST'
#!/bin/sh
# Guest-side checks for scripts/smoke-pre-update-snapshot.sh. Run as root.
set -u

desc_of() { sed -n 's:.*<description>\(.*\)</description>.*:\1:p' "$1" 2>/dev/null | head -1; }
pre_list() {
	for d in /.snapshots/[0-9]*; do
		[ -f "$d/info.xml" ] || continue
		desc=$(desc_of "$d/info.xml")
		case $desc in pre-update-*) printf '%s %s\n' "${d##*/}" "$desc" ;; esac
	done | sort -n
}
count_type() {
	snapper -c root list 2>/dev/null |
		awk -F'|' -v t="$1" '{gsub(/ /, "", $2); if ($2 == t) n++} END {print n+0}'
}
count_total() {
	for d in /.snapshots/[0-9]*; do
		[ -f "$d/info.xml" ] && echo x
	done | wc -l
}
apt_reinstall() { # apt_reinstall LOGFILE
	_pool=/media/celestial/pool/main/b/bzip2
	mkdir -p /media/celestial
	mountpoint -q /media/celestial || mount -o ro /dev/sr0 /media/celestial || return 90
	_deb=$(ls "$_pool"/bzip2_*_amd64.deb 2>/dev/null | head -1)
	[ -n "$_deb" ] || { umount /media/celestial; return 91; }
	(cd "$_pool" && apt-get install --reinstall -y "./${_deb##*/}") >"$1" 2>&1
	_rc=$?
	umount /media/celestial
	return $_rc
}

case ${1:-} in
prepare)
	# Make reruns on the same installed disk start from a clean state.
	for n in $(pre_list | awk '{print $1}'); do
		snapper -c root delete "$n" >/dev/null 2>&1 || true
	done
	rm -f /etc/celestial-pre-update-marker /etc/celestial-post-update-marker
	echo "PRE_CLEANED=$(pre_list | wc -l)"
	;;
first-apt)
	rm -f /etc/celestial-pre-update-marker /etc/celestial-post-update-marker
	printf 'before\n' >/etc/celestial-pre-update-marker
	echo "TOTAL_BEFORE=$(count_total)"
	echo "OLD_PAIR_BEFORE=$(count_type pre):$(count_type post)"
	echo "PRE_BEFORE=$(pre_list | wc -l)"
	apt_reinstall /var/tmp/apt-first.log
	echo "APT1_RC=$?"
	printf 'after\n' >/etc/celestial-post-update-marker
	echo "OLD_PAIR_AFTER=$(count_type pre):$(count_type post)"
	echo "TOTAL_AFTER=$(count_total)"
	echo "PRE_AFTER=$(pre_list | wc -l)"
	pre_list
	n=$(pre_list | tail -1 | awk '{print $1}')
	echo "PRE_SNAPSHOT_NUM=$n"
	desc=$(desc_of "/.snapshots/$n/info.xml")
	echo "PRE_SNAPSHOT_DESC=$desc"
	[ -d "/.snapshots/$n/snapshot/etc" ] && echo SNAP_HAS_ETC=yes || echo SNAP_HAS_ETC=no
	ls "/.snapshots/$n/snapshot"/boot/vmlinuz-* >/dev/null 2>&1 &&
		echo SNAP_HAS_KERNEL=yes || echo SNAP_HAS_KERNEL=no
	[ "$(btrfs property get -t s "/.snapshots/$n/snapshot" ro 2>/dev/null)" = "ro=true" ] &&
		echo SNAP_RO=yes || echo SNAP_RO=no
	[ -e "/.snapshots/$n/snapshot/etc/celestial-pre-update-marker" ] &&
		echo SNAP_HAS_PRE_MARKER=yes || echo SNAP_HAS_PRE_MARKER=no
	[ -e "/.snapshots/$n/snapshot/etc/celestial-post-update-marker" ] &&
		echo SNAP_HAS_POST_MARKER=yes || echo SNAP_HAS_POST_MARKER=no
	snapper -c root list >/var/tmp/snapper-list.txt 2>&1
	grep -Fq -- "$desc" /var/tmp/snapper-list.txt &&
		echo SNAPPER_LIST_HAS_NAME=yes || echo SNAPPER_LIST_HAS_NAME=no
	echo SNAPPER_LIST_BEGIN
	cat /var/tmp/snapper-list.txt
	echo SNAPPER_LIST_END
	echo LOG_BEGIN
	cat /var/log/celestial/pre-update-snapshot.log 2>/dev/null
	echo LOG_END
	;;
second-apt)
	echo "PRE_BEFORE=$(pre_list | wc -l)"
	apt_reinstall /var/tmp/apt-second.log
	echo "APT2_RC=$?"
	echo "PRE_AFTER=$(pre_list | wc -l)"
	pre_list
	echo LOG_TAIL_BEGIN
	tail -5 /var/log/celestial/pre-update-snapshot.log 2>/dev/null
	echo LOG_TAIL_END
	;;
fail-apt)
	# Force a real snapshot failure: skip the recent-snapshot window and
	# replace snapper with a failing stub for this apt run. The old Debian
	# 80snapper hook is disabled, so only the Celestial helper runs.
	cp /etc/celestial/pre-update-snapshot.conf /var/tmp/pre-update-snapshot.conf.save
	sed -i 's/^MIN_INTERVAL=.*/MIN_INTERVAL=0/' /etc/celestial/pre-update-snapshot.conf
	mv /usr/bin/snapper /usr/bin/snapper.celestial-test
	cat >/usr/bin/snapper <<'EOF'
#!/bin/sh
echo "simulated snapper failure" >&2
exit 1
EOF
	chmod 0755 /usr/bin/snapper
	echo "PRE_BEFORE=$(pre_list | wc -l)"
	apt_reinstall /var/tmp/apt-fail.log
	echo "APT3_RC=$?"
	echo "PRE_AFTER=$(pre_list | wc -l)"
	mv -f /usr/bin/snapper.celestial-test /usr/bin/snapper
	cat /var/tmp/pre-update-snapshot.conf.save >/etc/celestial/pre-update-snapshot.conf
	echo "CONF_AFTER=$(grep '^MIN_INTERVAL=' /etc/celestial/pre-update-snapshot.conf)"
	echo LOG_FAIL_BEGIN
	grep -E 'WARNING|snapshot failed' /var/log/celestial/pre-update-snapshot.log | tail -5
	echo LOG_FAIL_END
	;;
verify-rollback)
	echo "ROOT_OPTS=$(findmnt -no OPTIONS /)"
	[ -e /etc/celestial-post-update-marker ] &&
		echo POST_MARKER=present || echo POST_MARKER=gone
	[ -e /etc/celestial-pre-update-marker ] &&
		echo PRE_MARKER=present || echo PRE_MARKER=gone
	btrfs subvolume list / | grep -q '@\.rolledback-' &&
		echo OLD_ROOT=present || echo OLD_ROOT=missing
	btrfs subvolume list / | grep -q '@\.before-rollback-' &&
		echo SAFETY_COPY=present || echo SAFETY_COPY=missing
	snapper -c root list >/dev/null 2>&1 && echo SNAPPER=ok || echo SNAPPER=failed
	;;
*) echo "guest: unknown command ${1:-}" >&2; exit 2 ;;
esac
exit 0
GUEST
	cat >"$WORK/payload/guest-live.sh" <<'GUESTL'
#!/bin/sh
# Live-medium checks for scripts/smoke-pre-update-snapshot.sh. Run as root.
set -u
dev=$(blkid -t TYPE=btrfs -o device 2>/dev/null | head -1)
[ -n "$dev" ] || { echo NO_BTRFS_DEVICE; exit 1; }
case ${1:-} in
list)
	echo "DEVICE=$dev"
	out=$(/usr/local/sbin/celestial-recovery-target snapshots "$dev")
	printf '%s\n' "$out"
	printf '%s\n' "$out" | awk '
		/^NUM=/ { num = substr($0, 5) }
		/^DESC=/ { desc = substr($0, 6) }
		/^RESTORABLE=/ { rest = substr($0, 12) }
		/^END$/ {
			if (desc ~ /^pre-update-/) {
				printf "RECOVERY_PRE_UPDATE num=%s restorable=%s desc=%s\n", num, rest, desc
				found = 1
			}
		}
		END { if (!found) print "RECOVERY_PRE_UPDATE none" }'
	;;
rollback)
	n=${2:?snapshot number required}
	echo "ROLLBACK_TARGET=$dev NUM=$n"
	/usr/local/sbin/celestial-recovery-target rollback "$dev" "$n"
	rc=$?
	echo "ROLLBACK_RC=$rc"
	exit $rc
	;;
*) echo "guest-live: unknown command ${1:-}" >&2; exit 2 ;;
esac
GUESTL
	rm -f "$WORK/payload.img"
	mkfs.ext4 -q -F -L celestial-pay -d "$WORK/payload" "$WORK/payload.img" 16M ||
		{ echo "smoke: cannot build the payload image" >&2; exit 1; }
}

login_setup() {
	serial_run "$WORK/login.log" \
		--cmd "echo celestial | sudo -S sh -c 'echo \"celestial ALL=(ALL) NOPASSWD:ALL\" > /etc/sudoers.d/90-celestial-test; chmod 440 /etc/sudoers.d/90-celestial-test'" \
		--cmd "sudo mkdir -p /mnt; for i in \$(seq 1 20); do [ -e /dev/disk/by-label/celestial-pay ] && break; sleep 3; done; sudo mount -o ro LABEL=celestial-pay /mnt && ls /mnt"
}

live_mount_payload() {
	serial_run_live "$WORK/live-mount.log" \
		--cmd "sudo -n mkdir -p /mnt; for i in \$(seq 1 20); do [ -e /dev/disk/by-label/celestial-pay ] && break; sleep 2; done; sudo -n mount -o ro LABEL=celestial-pay /mnt && ls /mnt"
}

if [ ! -f "$DISK" ]; then
	say "no installed disk at $DISK; running the Calamares install stage first"
	"$HERE/smoke-calamares-btrfs.sh" -m "$MEM" -o "$OUT" --stage install "$ISO" ||
		{ echo "smoke: install stage failed" >&2; exit 1; }
fi
if [ ! -f "$WORK/boot/live/vmlinuz" ]; then
	mkdir -p "$WORK/boot"
	bsdtar -xf "$ISO" -C "$WORK/boot" live/vmlinuz live/initrd.img ||
		{ echo "smoke: cannot unpack the live kernel" >&2; exit 1; }
fi
payload_image

say "booting the installed system"
boot_installed installed
login_setup

say "preparing a clean snapshot state"
serial_run "$OUT/prepare.log" --cmd "sudo sh /mnt/guest.sh prepare" || true

say "first apt operation"
serial_run "$OUT/first-apt.log" --cmd "sudo sh /mnt/guest.sh first-apt" || true
check "first apt install succeeds" "$OUT/first-apt.log" '^APT1_RC=0$'
check "first apt creates a pre-update snapshot" "$OUT/first-apt.log" \
	'^PRE_SNAPSHOT_DESC=pre-update-[0-9]{8}-[0-9]{6}$'
check "snapshot has /etc" "$OUT/first-apt.log" '^SNAP_HAS_ETC=yes$'
check "snapshot has a kernel" "$OUT/first-apt.log" '^SNAP_HAS_KERNEL=yes$'
check "snapshot is read-only" "$OUT/first-apt.log" '^SNAP_RO=yes$'
check "snapshot was taken before the apt run (pre marker present)" \
	"$OUT/first-apt.log" '^SNAP_HAS_PRE_MARKER=yes$'
check "snapshot was taken before the apt run (post marker absent)" \
	"$OUT/first-apt.log" '^SNAP_HAS_POST_MARKER=no$'
check "snapshot name appears in snapper list" "$OUT/first-apt.log" \
	'^SNAPPER_LIST_HAS_NAME=yes$'
check "helper logs the snapshot" "$OUT/first-apt.log" \
	'snapshot [0-9]+ taken: pre-update-[0-9]{8}-[0-9]{6}'
pre_count_before=$(sed -n 's/^PRE_BEFORE=//p' "$OUT/first-apt.log" | tail -1)
pre_count_after=$(sed -n 's/^PRE_AFTER=//p' "$OUT/first-apt.log" | tail -1)
if [ -n "$pre_count_before" ] && [ -n "$pre_count_after" ] &&
	[ "$pre_count_after" -gt "$pre_count_before" ]; then
	pass "pre-update snapshot count went from $pre_count_before to $pre_count_after"
else
	fail "pre-update snapshot count did not grow ($pre_count_before -> $pre_count_after)"
fi
old_before=$(sed -n 's/^OLD_PAIR_BEFORE=//p' "$OUT/first-apt.log" | tail -1)
old_after=$(sed -n 's/^OLD_PAIR_AFTER=//p' "$OUT/first-apt.log" | tail -1)
if [ -n "$old_before" ] && [ "$old_before" = "$old_after" ]; then
	pass "first apt made no old snapper pre/post pair ($old_before)"
else
	fail "first apt made an old snapper pre/post pair ($old_before -> $old_after)"
fi
total_before=$(sed -n 's/^TOTAL_BEFORE=//p' "$OUT/first-apt.log" | tail -1)
total_after=$(sed -n 's/^TOTAL_AFTER=//p' "$OUT/first-apt.log" | tail -1)
if [ -n "$total_before" ] && [ -n "$total_after" ] &&
	[ "$total_after" -eq $((total_before + 1)) ]; then
	pass "first apt added exactly one snapshot ($total_before -> $total_after)"
else
	fail "first apt added more than one snapshot ($total_before -> $total_after)"
fi
n=$(sed -n 's/^PRE_SNAPSHOT_NUM=//p' "$OUT/first-apt.log" | tail -1)
[ -n "$n" ] && pass "pre-update snapshot number: $n" || fail "no pre-update snapshot number"

say "second apt operation inside the skip window"
serial_run "$OUT/second-apt.log" --cmd "sudo sh /mnt/guest.sh second-apt" || true
check "second apt install succeeds" "$OUT/second-apt.log" '^APT2_RC=0$'
check "second apt logs the skip" "$OUT/second-apt.log" \
	'skip: snapshot [0-9]+ .* is newer than [0-9]+s'
b2=$(sed -n 's/^PRE_BEFORE=//p' "$OUT/second-apt.log" | tail -1)
a2=$(sed -n 's/^PRE_AFTER=//p' "$OUT/second-apt.log" | tail -1)
if [ -n "$b2" ] && [ "$b2" = "$a2" ]; then
	pass "second apt inside the skip window adds no pre-update snapshot ($b2)"
else
	fail "second apt added a pre-update snapshot ($b2 -> $a2)"
fi

say "simulated snapshot failure"
serial_run "$OUT/fail-apt.log" --cmd "sudo sh /mnt/guest.sh fail-apt" || true
check "apt still succeeds when the snapshot fails" "$OUT/fail-apt.log" '^APT3_RC=0$'
check "snapshot failure logs a warning" "$OUT/fail-apt.log" \
	'WARNING: snapshot failed'
b3=$(sed -n 's/^PRE_BEFORE=//p' "$OUT/fail-apt.log" | tail -1)
a3=$(sed -n 's/^PRE_AFTER=//p' "$OUT/fail-apt.log" | tail -1)
if [ -n "$b3" ] && [ "$b3" = "$a3" ]; then
	pass "failed snapshot adds no pre-update snapshot ($b3)"
else
	fail "failed snapshot changed the pre-update count ($b3 -> $a3)"
fi
qmp quit || true
QEMU_PID=
sleep 2

say "booting the live ISO to check the recovery list and roll back"
start_qemu live \
	-drive "file=$DISK,format=qcow2,if=ide,index=0" \
	-drive "file=$WORK/payload.img,format=raw,if=ide,index=1" \
	-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
	-kernel "$WORK/boot/live/vmlinuz" \
	-initrd "$WORK/boot/live/initrd.img" \
	-append "boot=live config console=ttyS0,115200 quiet"
live_mount_payload
serial_run_live "$OUT/live-snapshots.log" \
	--cmd "sudo -n sh /mnt/guest-live.sh list" || true
check "recovery snapshot list shows the pre-update snapshot" \
	"$OUT/live-snapshots.log" \
	"RECOVERY_PRE_UPDATE num=$n restorable=yes desc=pre-update-"
if [ -n "$n" ]; then
	serial_run_live "$OUT/live-rollback.log" \
		--cmd "sudo -n sh /mnt/guest-live.sh rollback $n" || true
	check "recovery rollback helper restored snapshot $n" \
		"$OUT/live-rollback.log" "Rolled back to snapshot $n\."
	check "recovery rollback helper reports success" \
		"$OUT/live-rollback.log" '^ROLLBACK_RC=0$'
else
	fail "no pre-update snapshot number to roll back to"
fi
qmp quit || true
QEMU_PID=
sleep 2

say "booting the installed disk after the rollback"
boot_installed verify
login_setup
serial_run "$OUT/verify-rollback.log" \
	--cmd "sudo sh /mnt/guest.sh verify-rollback" || true
check "root is @ again after the rollback" "$OUT/verify-rollback.log" \
	'subvol=/@(,|$)'
check "rollback removed the file written after the apt run" \
	"$OUT/verify-rollback.log" '^POST_MARKER=gone$'
check "rollback restored the pre-update file" \
	"$OUT/verify-rollback.log" '^PRE_MARKER=present$'
check "the old root is kept" "$OUT/verify-rollback.log" '^OLD_ROOT=present$'
check "the safety copy is kept" "$OUT/verify-rollback.log" '^SAFETY_COPY=present$'
check "snapper still works after the rollback" \
	"$OUT/verify-rollback.log" '^SNAPPER=ok$'
qmp quit || true
QEMU_PID=

echo
if [ "$fails" = 0 ]; then
	say "OK (all checks passed)"
	exit 0
fi
say "FAILED ($fails check(s))"
exit 1
