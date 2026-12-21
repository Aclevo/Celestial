#!/bin/sh
# Check that recovery serializes helpers that use shared mounts and disk scans.
set -eu
cd "$(dirname "$0")/.."
UI=config/includes.chroot/usr/local/bin/celestial-recovery
TARGET=config/includes.chroot/usr/local/sbin/celestial-recovery-target

grep -q '^def locked_child' "$UI"
grep -q "flock', '-w', '300', LOCK" "$UI"
grep -q "locked_child(\[TARGET_HELPER, 'top'" "$UI"
grep -q "locked_child(\[TARGET_HELPER, 'snapshots'" "$UI"
grep -q "locked_child(\[TARGET_HELPER, 'umount'" "$UI"
# Shared-mount helpers must not be called unlocked.
if grep -n "child_proc(\[TARGET_HELPER, 'top'\|child_proc(\[TARGET_HELPER, 'snapshots'\|child_proc(\[TARGET_HELPER, 'umount'" "$UI"; then
	echo "FAIL: unlocked shared-mount helper call" >&2
	exit 1
fi
# Discovery uses its own lock so two scans do not delete each other's probes.
grep -q 'celestial-recovery-find.lock' "$TARGET"
grep -q 'flock -w 300 9' "$TARGET"

python3 -m py_compile "$UI"
sh -n "$TARGET"
echo "test-recovery-concurrency: OK"
