#!/bin/bash
# Tests for celestial-snapshot-rollback with a mocked btrfs command.
# usage: tests/test-recovery-tools.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
ROLLBACK=$REPO_ROOT/config/includes.chroot/usr/local/sbin/celestial-snapshot-rollback
PASS=0
FAIL=0
pass() { printf 'PASS  %s\n' "$*"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n' "$*"; FAIL=$((FAIL + 1)); }
check() { # check TEXT NEEDLE NAME
	if printf '%s\n' "$1" | grep -Fq -- "$2"; then pass "$3"; else
		fail "$3 (missing: $2)"
		printf '%s\n' "$1" | sed 's/^/    /'
	fi
}

T=$(mktemp -d "${TMPDIR:-/var/tmp}/recovery-tools.XXXXXX")
trap 'rm -rf "$T"' EXIT
MOCK=$T/bin
mkdir -p "$MOCK"
cat >"$MOCK/id" <<'EOF'
#!/bin/sh
echo 0
EOF
cat >"$MOCK/btrfs" <<'EOF'
#!/bin/sh
case "$1" in
property)
	echo "ro=true"
	;;
subvolume)
	shift
	case "$1" in
	show)
		if [ -f "$2/.fake-subvol" ]; then exit 0; else exit 1; fi
		;;
	snapshot)
		shift
		ro=
		if [ "$1" = "-r" ]; then ro=1; shift; fi
		src=$1 dst=$2
		if [ -n "${FAIL_SNAPSHOT_WRITABLE:-}" ] && [ -z "$ro" ]; then exit 1; fi
		if [ -n "${FAIL_SNAPSHOT_READONLY:-}" ] && [ -n "$ro" ]; then exit 1; fi
		mkdir -p "$dst"
		cp -a "$src/." "$dst/"
		touch "$dst/.fake-subvol"
		[ -n "$ro" ] && touch "$dst/.fake-ro"
		;;
	create)
		mkdir -p "$2" || exit 1
		touch "$2/.fake-subvol"
		;;
	delete)
		rm -rf "$2"
		;;
	esac
	;;
esac
exit 0
EOF
chmod +x "$MOCK/id" "$MOCK/btrfs"

setup() {
	TOP=$T/$1
	mkdir -p "$TOP/@snapshots/1/snapshot/etc" "$TOP/@snapshots/1/snapshot/boot" "$TOP/@/etc" \
		"$TOP/@/boot" "$TOP/@home" "$TOP/@log" "$TOP/@cache" "$TOP/@tmp" "$TOP/@opt" "$TOP/@srv" "$TOP/@swap"
	touch "$TOP/@/.fake-subvol" "$TOP/@home/.fake-subvol" "$TOP/@log/.fake-subvol" \
		"$TOP/@cache/.fake-subvol" "$TOP/@tmp/.fake-subvol" "$TOP/@opt/.fake-subvol" \
		"$TOP/@srv/.fake-subvol" "$TOP/@swap/.fake-subvol"
	echo new >"$TOP/@snapshots/1/snapshot/marker"
	echo snap >"$TOP/@snapshots/1/snapshot/etc/os-release"
	echo snap >"$TOP/@snapshots/1/snapshot/boot/vmlinuz-6.1"
	echo snap >"$TOP/@snapshots/1/snapshot/boot/initrd.img-6.1"
	echo old >"$TOP/@/marker"
	echo old >"$TOP/@/etc/fstab"
	echo old >"$TOP/@/boot/vmlinuz-6.1"
	echo old >"$TOP/@/boot/initrd.img-6.1"
}

run_rollback() {
	PATH="$MOCK:/usr/bin:/bin" "$ROLLBACK" --top "$TOP" 1 2>&1
}

echo "test-recovery-tools"

# 1. Normal rollback keeps the old @ and the safety copy, and recreates a
#    missing data subvolume.
setup normal
rm -rf "$TOP/@log" "$TOP/@tmp"
out=$(run_rollback); rc=$?
[ "$rc" = 0 ] && pass "normal rollback exits 0" || fail "normal rollback exit $rc: $out"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = new ] && pass "normal rollback puts snapshot at @" || fail "new root missing"
ls -d "$TOP"/@.rolledback-* >/dev/null 2>&1 && pass "normal rollback keeps old root" || fail "old root not kept"
ls -d "$TOP"/@.before-rollback-* >/dev/null 2>&1 && pass "normal rollback makes safety copy" || fail "safety copy missing"
[ -d "$TOP/@log" ] && pass "missing @log is recreated" || fail "missing @log not recreated"
[ -d "$TOP/@tmp" ] && [ "$(stat -c %a "$TOP/@tmp")" = 1777 ] && pass "missing @tmp is recreated 1777" || fail "missing @tmp not recreated with mode 1777"
check "$out" "Rolled back to snapshot 1" "normal rollback message"

# 2. Missing @: restore creates a new @ and reports no old root.
setup noat
rm -rf "$TOP/@"
out=$(run_rollback); rc=$?
[ "$rc" = 0 ] && pass "rollback with missing @ exits 0" || fail "rollback with missing @ exit $rc: $out"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = new ] && pass "missing @ is restored from snapshot" || fail "missing @ not restored"
ls -d "$TOP"/@.rolledback-* >/dev/null 2>&1 && fail "missing @ left a rolledback dir" || pass "missing @ leaves no rolledback dir"
check "$out" "there was no @ subvolume" "missing @ reported in message"

# 3. New root snapshot fails (full disk): old @ must stay in place.
setup failnew
out=$(FAIL_SNAPSHOT_WRITABLE=1 run_rollback); rc=$?
[ "$rc" != 0 ] && pass "failed new-root snapshot exits non-zero" || fail "failed new-root snapshot exited 0"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "failed new-root snapshot leaves old @ intact" || fail "failed new-root snapshot damaged @"
ls -d "$TOP"/@.rolledback-* >/dev/null 2>&1 && fail "failed new-root snapshot renamed old @" || pass "old @ was never renamed"
check "$out" "@ was not changed" "failed new-root snapshot explains @ is unchanged"

# 4. Safety copy fails after the new root exists: old @ stays in place.
setup failsafety
out=$(FAIL_SNAPSHOT_READONLY=1 run_rollback); rc=$?
[ "$rc" != 0 ] && pass "failed safety copy exits non-zero" || fail "failed safety copy exited 0"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "failed safety copy leaves old @ intact" || fail "failed safety copy damaged @"
ls -d "$TOP"/@.new-rollback-* >/dev/null 2>&1 && fail "failed safety copy left temp root" || pass "failed safety copy cleans temp root"

# 5. A snapshot with a kernel but no matching initramfs is refused.
setup noinitrd
rm -f "$TOP/@snapshots/1/snapshot/boot/initrd.img-6.1"
out=$(run_rollback); rc=$?
[ "$rc" != 0 ] && pass "snapshot without initramfs is refused" || fail "snapshot without initramfs was accepted"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "refused snapshot leaves @ intact" || fail "refused snapshot changed @"
check "$out" "no initramfs" "missing initramfs message"

# 6. A snapshot with no kernel is refused.
setup nokernel
rm -f "$TOP/@snapshots/1/snapshot/boot/vmlinuz-6.1"
out=$(run_rollback); rc=$?
[ "$rc" != 0 ] && pass "snapshot without kernel is refused" || fail "snapshot without kernel was accepted"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "no-kernel snapshot leaves @ intact" || fail "no-kernel snapshot changed @"

# 7. @ that exists but is not a subvolume is not touched.
setup notsubvol
rm -f "$TOP/@/.fake-subvol"
out=$(run_rollback); rc=$?
[ "$rc" != 0 ] && pass "plain directory @ is refused" || fail "plain directory @ was accepted"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "plain directory @ is untouched" || fail "plain directory @ was changed"
check "$out" "not a btrfs subvolume" "non-subvolume message"

# 8. A zero-byte initramfs is refused like a missing one.
setup emptyinitrd
truncate -s 0 "$TOP/@snapshots/1/snapshot/boot/initrd.img-6.1"
out=$(run_rollback); rc=$?
[ "$rc" != 0 ] && pass "empty initramfs snapshot is refused" || fail "empty initramfs snapshot was accepted"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = old ] && pass "empty initramfs leaves @ intact" || fail "empty initramfs changed @"
check "$out" "no initramfs" "empty initramfs message"

# 9. A zero-byte kernel is refused.
setup emptykernel
truncate -s 0 "$TOP/@snapshots/1/snapshot/boot/vmlinuz-6.1"
out=$(run_rollback); rc=$?
[ "$rc" != 0 ] && pass "empty kernel snapshot is refused" || fail "empty kernel snapshot was accepted"
check "$out" "no kernel" "empty kernel message"

# 10. Stale @.new-rollback-* from an interrupted rollback is removed.
setup stale
mkdir -p "$TOP/@.new-rollback-20260101-000000"
touch "$TOP/@.new-rollback-20260101-000000/.fake-subvol"
echo junk >"$TOP/@.new-rollback-20260101-000000/junk"
out=$(run_rollback); rc=$?
[ "$rc" = 0 ] && pass "rollback with stale new root exits 0" || fail "rollback with stale new root exit $rc: $out"
[ ! -e "$TOP/@.new-rollback-20260101-000000" ] && pass "stale new root is removed" || fail "stale new root was kept"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = new ] && pass "stale new root does not block rollback" || fail "rollback with stale new root failed"

# 11. Interrupted swap: no @, stale new root present; rollback recovers and
#     removes the stale copy.
setup interrupted
rm -rf "$TOP/@"
mkdir -p "$TOP/@.new-rollback-20260101-010000" "$TOP/@.rolledback-20260101-010000"
touch "$TOP/@.new-rollback-20260101-010000/.fake-subvol" "$TOP/@.rolledback-20260101-010000/.fake-subvol"
out=$(run_rollback); rc=$?
[ "$rc" = 0 ] && pass "interrupted rollback is recoverable" || fail "interrupted rollback recovery exit $rc: $out"
[ ! -e "$TOP/@.new-rollback-20260101-010000" ] && pass "interrupted stale new root is cleaned" || fail "interrupted stale new root was kept"
[ "$(cat "$TOP/@/marker" 2>/dev/null)" = new ] && pass "interrupted rollback restores @" || fail "interrupted rollback did not restore @"

echo
if [ "$FAIL" -eq 0 ]; then
	echo "test-recovery-tools: OK ($PASS checks)"
	exit 0
fi
echo "test-recovery-tools: FAILED ($FAIL checks failed)"
exit 1
