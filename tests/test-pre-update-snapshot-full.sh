#!/bin/bash
# A full disk must not leave an apt update without a pre-update snapshot.
# Run the real helper against fake findmnt/btrfs/snapper tools.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER=$REPO/config/includes.chroot/usr/local/sbin/celestial-pre-update-snapshot
T=$(mktemp -d /var/tmp/test-pre-update-full.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
check() { # check LABEL CMD...
	local label=$1
	shift
	if "$@"; then pass "$label"; else fail "$label"; fi
}

mkdir -p "$T/bin" "$T/.snapshots" "$T/run"
: >"$T/snapper-root"
cat >"$T/conf" <<EOF
MIN_INTERVAL=0
KEEP_SNAPSHOTS=2
SNAPSHOT_PREFIX="pre-update"
SNAPSHOT_DIR="$T/.snapshots"
LOG_FILE="$T/pre-update.log"
EOF

cat >"$T/bin/findmnt" <<EOF
#!/bin/sh
case "\$*" in
*OPTIONS*) if [ -f "$T/root-options" ]; then cat "$T/root-options"; else echo btrfs; fi ;;
*) echo btrfs ;;
esac
EOF
cat >"$T/bin/btrfs" <<'EOF'
#!/bin/sh
if [ "$1" = property ]; then echo "ro=true"; fi
exit 0
EOF
cat >"$T/bin/snapper" <<EOF
#!/bin/sh
echo "\$*" >>"$T/calls"
act=\$3
desc=
if [ "\$act" = create ]; then
	shift 3
	while [ \$# -gt 0 ]; do
		if [ "\$1" = -d ]; then desc=\$2; shift 2; else shift; fi
	done
	if [ -f "$T/mode-space" ]; then
		left=\$(cat "$T/space-deletes")
		if [ "\$left" -gt 0 ]; then
			echo \$((left - 1)) >"$T/space-deletes"
			echo "snapper: creating snapshot failed: No space left on device" >&2
			exit 1
		fi
	fi
	if [ -f "$T/mode-broken" ]; then
		echo "simulated snapper failure" >&2
		exit 1
	fi
	num=\$(cat "$T/next")
	echo \$((num + 1)) >"$T/next"
	mkdir -p "$T/.snapshots/\$num/snapshot/etc" "$T/.snapshots/\$num/snapshot/boot"
	: >"$T/.snapshots/\$num/snapshot/boot/vmlinuz-6.1"
	: >"$T/.snapshots/\$num/snapshot/boot/initrd.img-6.1"
			printf '<snapshot>\n  <date>%s</date>\n  <description>%s</description>\n</snapshot>\n' "\$(date -u '+%Y-%m-%d %H:%M:%S')" "\$desc" >"$T/.snapshots/\$num/info.xml"
	echo "\$num"
	exit 0
fi
if [ "\$act" = delete ]; then
	if [ -f "$T/mode-delfail" ]; then
		echo "simulated delete failure" >&2
		exit 1
	fi
	last=
	for a in "\$@"; do last=\$a; done
	rm -rf "$T/.snapshots/\$last"
	exit 0
fi
exit 2
EOF
chmod +x "$T/bin/findmnt" "$T/bin/btrfs" "$T/bin/snapper"

sed -e "s|^CONF=.*|CONF=$T/conf|" \
	-e "s|^PATH=.*|PATH=$T/bin:/usr/bin:/bin|" \
	-e "s|/etc/snapper/configs/root|$T/snapper-root|g" \
	-e "s|/run/live|$T/run/live|g" \
	-e "s|^BOOTGUARD_STATE=.*|BOOTGUARD_STATE=$T/bgstate|" \
	"$HELPER" >"$T/helper"

mk_snap_at() { # mk_snap_at NUM DESC DATE
	mkdir -p "$T/.snapshots/$1/snapshot/etc" "$T/.snapshots/$1/snapshot/boot"
	: >"$T/.snapshots/$1/snapshot/boot/vmlinuz-6.1"
	: >"$T/.snapshots/$1/snapshot/boot/initrd.img-6.1"
	printf '<snapshot>\n  <date>%s</date>\n  <description>%s</description>\n</snapshot>\n' "$3" "$2" >"$T/.snapshots/$1/info.xml"
}
mk_snap() { # mk_snap NUM DESC
	mk_snap_at "$1" "$2" '2026-01-01 00:00:00'
}
export CELESTIAL_UPDATE_LOCK="$T/update.lock"
reset_state() {
	rm -rf "$T/.snapshots" "$T/calls" "$T/mode-space" "$T/mode-broken" "$T/mode-delfail" "$T/pre-update.log" "$T/bgstate" "$T/root-options"
	mkdir -p "$T/.snapshots"
	: >"$T/snapper-root"
}
run_helper() { sh "$T/helper" >"$T/out" 2>"$T/err"; echo $?; }

# 1. Full disk: create fails twice; helper prunes the two oldest automatic
#    snapshots and retries, then retention keeps the newest two.
reset_state
mk_snap 1 pre-update-old1
mk_snap 2 pre-update-old2
mk_snap 3 pre-update-old3
mk_snap 4 pre-update-old4
mk_snap 5 manual-keep
mk_snap 6 last_good-keep
mk_snap 7 fill-1
echo 8 >"$T/next"
echo 2 >"$T/space-deletes"
touch "$T/mode-space"
rc=$(run_helper)
check "full-disk run exits 0" test "$rc" = 0
check "pruned oldest snapshot 1" grep -Fq "disk full: deleted old snapshot 1 (pre-update-old1)" "$T/pre-update.log"
check "pruned oldest snapshot 2 after retry failed" grep -Fq "disk full: deleted old snapshot 2 (pre-update-old2)" "$T/pre-update.log"
check "new snapshot 8 taken on retry" grep -Fq "snapshot 8 taken:" "$T/pre-update.log"
check "retention deleted old snapshot 3" grep -Fq "retention: deleted old snapshot 3 (pre-update-old3)" "$T/pre-update.log"
check "snapshot 8 exists" test -d "$T/.snapshots/8/snapshot/etc"
check "snapshot 4 kept by retention" test -f "$T/.snapshots/4/info.xml"
check "manual snapshot 5 untouched" test -f "$T/.snapshots/5/info.xml"
check "last_good snapshot 6 untouched" test -f "$T/.snapshots/6/info.xml"
check "fill snapshot 7 untouched" test -f "$T/.snapshots/7/info.xml"
check "pruned snapshots 1 and 2 are gone" test ! -e "$T/.snapshots/1" -a ! -e "$T/.snapshots/2"
check "fake snapper saw 3 create attempts" test "$(grep -c ' create ' "$T/calls")" = 3
check "full-disk warning not logged on success" bash -c "! grep -q 'WARNING' '$T/pre-update.log'"

# 2. A non-space snapper failure must not prune anything.
reset_state
mk_snap 1 pre-update-old1
mk_snap 2 manual-keep
echo 8 >"$T/next"
touch "$T/mode-broken"
rc=$(run_helper)
check "broken snapper run exits 0" test "$rc" = 0
check "broken snapper logs a warning" grep -Fq "WARNING: snapshot failed" "$T/pre-update.log"
check "broken snapper deletes nothing" test ! -s <(grep ' delete ' "$T/calls" || true)
check "broken snapper keeps snapshot 1" test -f "$T/.snapshots/1/info.xml"
check "broken snapper makes one create attempt" test "$(grep -c ' create ' "$T/calls")" = 1

# 3. Full disk with no automatic snapshots left: warn once, exit 0, no loop.
reset_state
mk_snap 2 manual-keep
echo 8 >"$T/next"
echo 99 >"$T/space-deletes"
touch "$T/mode-space"
rc=$(run_helper)
check "full disk without automatic snapshots exits 0" test "$rc" = 0
check "full disk without automatic snapshots logs a warning" grep -Fq "WARNING: snapshot failed" "$T/pre-update.log"
check "no snapshot was created" test ! -e "$T/.snapshots/8"
check "manual snapshot untouched" test -f "$T/.snapshots/2/info.xml"
check "one create attempt only" test "$(grep -c ' create ' "$T/calls")" = 1
check "no delete attempted" test "$(grep -c ' delete ' "$T/calls" || true)" = 0

# 4. Delete itself fails while full: warn and stop, do not loop.
reset_state
mk_snap 1 pre-update-old1
echo 8 >"$T/next"
echo 99 >"$T/space-deletes"
touch "$T/mode-space" "$T/mode-delfail"
rc=$(run_helper)
check "failed prune exits 0" test "$rc" = 0
check "failed prune logs a warning" grep -Fq "WARNING: disk full: cannot delete old snapshot 1" "$T/pre-update.log"
check "failed prune leaves snapshot 1" test -f "$T/.snapshots/1/info.xml"
check "failed prune stops after one delete attempt" test "$(grep -c ' delete ' "$T/calls")" = 1

# 5. All automatic snapshots pruned but disk still full: stop, keep manual,
#    log the final failure.
reset_state
mk_snap 1 pre-update-old1
mk_snap 2 pre-update-old2
mk_snap 3 manual-keep
echo 8 >"$T/next"
echo 99 >"$T/space-deletes"
touch "$T/mode-space"
rc=$(run_helper)
check "still-full run exits 0" test "$rc" = 0
check "still-full logs final warning" grep -Fq "WARNING: snapshot failed (snapper rc=1)" "$T/pre-update.log"
check "still-full deletes both automatic snapshots" test ! -e "$T/.snapshots/1" -a ! -e "$T/.snapshots/2"
check "still-full keeps manual snapshot 3" test -f "$T/.snapshots/3/info.xml"
check "still-full makes 3 create attempts and 2 deletes" test "$(grep -c ' create ' "$T/calls"):$(grep -c ' delete ' "$T/calls")" = 3:2

# 6. Retention must not spend keep slots on bad snapshots: keep the new
#    rollback point and the newest usable snapshots, delete the bad one.
reset_state
mk_snap 1 pre-update-good1
mk_snap 2 pre-update-good2
mk_snap 3 pre-update-bad3
echo "bad_snapshots=3" >"$T/bgstate"
echo 4 >"$T/next"
rc=$(run_helper)
check "bad-newest run exits 0" test "$rc" = 0
check "new rollback point 4 kept" test -d "$T/.snapshots/4/snapshot/etc"
check "newest usable snapshot 2 kept" test -f "$T/.snapshots/2/info.xml"
check "bad snapshot 3 deleted" test ! -e "$T/.snapshots/3"
check "older good snapshot 1 deleted for keep budget" test ! -e "$T/.snapshots/1"

# 7. Missing snapper config warns clearly and leaves apt without a snapshot.
reset_state
rm -f "$T/snapper-root"
rc=$(run_helper)
check "missing snapper config exits 0" test "$rc" = 0
check "missing snapper config logs warning" grep -Fq "is missing; no pre-update snapshot was taken" "$T/pre-update.log"
check "missing snapper config makes no snapper call" test ! -e "$T/calls"

# 8. Retention after snapshot numbers wrap: the highest number is not newest.
reset_state
mk_snap_at 9998 pre-update-packed9998 '2026-12-19 00:00:00'
mk_snap_at 9999 pre-update-packed9999 '2026-12-20 00:00:00'
mk_snap_at 1 pre-update-wrapped1 '2026-12-21 01:00:00'
mk_snap_at 2 pre-update-wrapped2 '2026-12-21 02:00:00'
echo 3 >"$T/next"
rc=$(run_helper)
check "wrap retention exits 0" test "$rc" = 0
check "wrap new snapshot 3 kept" test -d "$T/.snapshots/3/snapshot/etc"
check "wrap newest previous snapshot 2 kept" test -f "$T/.snapshots/2/info.xml"
check "wrap older snapshot 1 deleted for budget" test ! -e "$T/.snapshots/1"
check "wrap pre-wrap 9999 deleted by date" test ! -e "$T/.snapshots/9999"
check "wrap pre-wrap 9998 deleted by date" test ! -e "$T/.snapshots/9998"

# 9. Full-disk prune after wrap must delete the oldest by date, not number 1.
reset_state
mk_snap_at 9999 pre-update-packed9999 '2026-12-20 00:00:00'
mk_snap_at 1 pre-update-wrapped1 '2026-12-21 01:00:00'
echo 2 >"$T/next"
echo 1 >"$T/space-deletes"
touch "$T/mode-space"
rc=$(run_helper)
check "wrap prune exits 0" test "$rc" = 0
check "wrap prune deleted oldest by date 9999" grep -Fq "disk full: deleted old snapshot 9999 (pre-update-packed9999)" "$T/pre-update.log"
check "wrap prune kept newer snapshot 1" test -f "$T/.snapshots/1/info.xml"
check "wrap prune created snapshot 2" test -d "$T/.snapshots/2/snapshot/etc"

if [ "$fails" -ne 0 ]; then
echo "test-pre-update-snapshot-full: $fails check(s) failed"
	exit 1
fi
echo "test-pre-update-snapshot-full: all checks passed"

# 10. Retention must keep the boot guard's last-good snapshot even when it is
#     an automatic snapshot older than the keep budget.
reset_state
mk_snap_at 1 pre-update-lg1 '2026-12-21 01:00:00'
mk_snap_at 2 pre-update-lg2 '2026-12-21 02:00:00'
mk_snap_at 3 pre-update-lg3 '2026-12-21 03:00:00'
printf 'attempts=0\nlast_good_snapshot=1\nbad_snapshots=\n' >"$T/bgstate"
echo 4 >"$T/next"
rc=$(run_helper)
check "last-good retention exits 0" test "$rc" = 0
check "last-good snapshot 1 kept" test -f "$T/.snapshots/1/info.xml"
check "new snapshot 4 kept" test -d "$T/.snapshots/4/snapshot/etc"
check "newest previous snapshot 3 kept" test -f "$T/.snapshots/3/info.xml"
check "older snapshot 2 deleted for budget" test ! -e "$T/.snapshots/2"

# 11. Full-disk prune must skip the last-good snapshot and delete the next
#     oldest automatic snapshot instead.
reset_state
mk_snap_at 1 pre-update-lg1 '2026-12-21 01:00:00'
mk_snap_at 2 pre-update-old2 '2026-12-21 02:00:00'
printf 'attempts=0\nlast_good_snapshot=1\nbad_snapshots=\n' >"$T/bgstate"
echo 3 >"$T/next"
echo 1 >"$T/space-deletes"
touch "$T/mode-space"
rc=$(run_helper)
check "last-good prune exits 0" test "$rc" = 0
check "last-good prune kept protected snapshot 1" test -f "$T/.snapshots/1/info.xml"
check "last-good prune deleted snapshot 2" grep -Fq "disk full: deleted old snapshot 2 (pre-update-old2)" "$T/pre-update.log"
check "last-good prune created snapshot 3" test -d "$T/.snapshots/3/snapshot/etc"

# 12. Retention on a snapshot boot must not delete the snapshot being booted.
reset_state
mk_snap_at 1 pre-update-booted '2026-12-21 01:00:00'
mk_snap_at 2 pre-update-newer '2026-12-21 02:00:00'
mk_snap_at 3 pre-update-newest '2026-12-21 03:00:00'
printf 'rw,subvol=/@snapshots/1/snapshot\n' >"$T/root-options"
echo 4 >"$T/next"
rc=$(run_helper)
check "booted-snapshot retention exits 0" test "$rc" = 0
check "booted snapshot 1 kept" test -f "$T/.snapshots/1/info.xml"
check "new snapshot 4 kept" test -d "$T/.snapshots/4/snapshot/etc"
check "newest previous snapshot 3 kept" test -f "$T/.snapshots/3/info.xml"
check "older snapshot 2 deleted for budget" test ! -e "$T/.snapshots/2"

# 13. A busy update/snapshot lock must make the pre-update helper wait for it
#     before taking its snapshot, instead of snapshotting mid-update.
reset_state
mk_snap 1 pre-update-old1
echo 2 >"$T/next"
python3 - "$T/update.lock" >"$T/lockready" <<'PY' &
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o644)
fcntl.lockf(fd, fcntl.LOCK_EX)
print("locked", flush=True)
time.sleep(1.2)
PY
lp=$!
for _ in $(seq 1 100); do grep -q locked "$T/lockready" 2>/dev/null && break; sleep 0.05; done
start=$(date +%s)
rc=$(run_helper)
elapsed=$(( $(date +%s) - start ))
wait "$lp"
check "busy-lock helper exits 0" test "$rc" = 0
check "busy-lock helper waited for the lock" test "$elapsed" -ge 1
check "busy-lock helper then created snapshot 2" test -d "$T/.snapshots/2/snapshot/etc"
