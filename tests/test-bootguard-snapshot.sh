#!/bin/bash
# A read-only snapshot boot must be marked good as soon as the boot guard
# service runs (the snapshot entries mask SDDM, so no graphical login is
# possible), and wait-good must not hang forever waiting for Plasma.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BOOTGUARD=$REPO/config/includes.chroot/usr/local/sbin/celestial-bootguard
T=$(mktemp -d /var/tmp/test-bootguard-snapshot.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

bin=$T/bin
mkdir -p "$bin"
cat >"$bin/findmnt" <<'EOF'
#!/bin/sh
case "$*" in
*OPTIONS*) printf 'ro,noatime,subvol=@snapshots/7/snapshot\n' ;;
*SOURCE*) printf '/dev/fake\n' ;;
*) exit 1 ;;
esac
EOF
cat >"$bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/mount" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$bin/umount" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/grub-editenv" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/btrfs" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/pgrep" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$bin/loginctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$bin"/*
export PATH="$bin:$PATH"

state=$T/state
cat >"$state" <<'EOF'
attempts=1
pending=0
pending_root=
last_good_snapshot=5
good_snapshots=5
bad_snapshots=
armed_fallback=1
boot_id=old
EOF
env CELESTIAL_BOOTGUARD_STATE="$state" CELESTIAL_GRUBENV="$T/no-grubenv" \
	CELESTIAL_GRUBCFG="$T/no-grub.cfg" CELESTIAL_SNAPSHOTS_DIR="$T/snaps" \
	sh "$BOOTGUARD" record >/dev/null 2>&1 || true
for needle in '^pending=0$' '^pending_root=$' '^attempts=0$' '^armed_fallback=0$' \
	'^last_good_snapshot=7$'; do
	grep -q "$needle" "$state" || bad "snapshot record state missing $needle: $(cat "$state")"
done
grep -q '^good_snapshots=.*7' "$state" && grep -q '^bad_snapshots=$' "$state" &&
	ok "snapshot boot is marked good immediately, with no pending or bad snapshot" ||
	bad "snapshot boot state wrong: $(cat "$state")"

# wait-good must return at once on a snapshot boot, not wait for a session.
set +e
timeout 3 env CELESTIAL_BOOTGUARD_STATE="$state" \
	CELESTIAL_GRUBENV="$T/no-grubenv" CELESTIAL_GRUBCFG="$T/no-grub.cfg" \
	CELESTIAL_SNAPSHOTS_DIR="$T/snaps" sh "$BOOTGUARD" wait-good \
	>/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 0 ] && ok "wait-good returns immediately on a snapshot boot" ||
	bad "wait-good on a snapshot boot returned $rc (124 means it hung)"

# A normal @ boot must still wait: use timeout as a probe and expect 124.
cat >"$bin/findmnt" <<'EOF'
#!/bin/sh
case "$*" in
*OPTIONS*) printf 'rw,noatime,subvol=@\n' ;;
*SOURCE*) printf '/dev/fake\n' ;;
*) exit 1 ;;
esac
EOF
set +e
timeout 2 env CELESTIAL_BOOTGUARD_STATE="$state" \
	CELESTIAL_GRUBENV="$T/no-grubenv" CELESTIAL_GRUBCFG="$T/no-grub.cfg" \
	CELESTIAL_SNAPSHOTS_DIR="$T/snaps" sh "$BOOTGUARD" wait-good \
	>/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 124 ] && ok "wait-good still waits on a normal @ boot" ||
	bad "wait-good on a normal @ boot returned $rc (expected timeout 124)"

# A directory at the grubenv path must fail cleanly, with no shell error.
rm -rf "$T/grubenv-dir"
mkdir "$T/grubenv-dir"
printf 'attempts=1\npending=0\npending_root=\nlast_good_snapshot=\ngood_snapshots=\nbad_snapshots=\narmed_fallback=0\nboot_id=old\n' >"$state"
out=$(env CELESTIAL_BOOTGUARD_STATE="$state" CELESTIAL_GRUBENV="$T/grubenv-dir" \
	CELESTIAL_GRUBCFG="$T/no-grub.cfg" CELESTIAL_SNAPSHOTS_DIR="$T/snaps" \
	sh "$BOOTGUARD" record 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "directory grubenv record exits 0" || bad "directory grubenv record returned $rc"
printf '%s\n' "$out" | grep -q 'Illegal number' && bad "directory grubenv emitted a shell error: $out" ||
	ok "directory grubenv emits no shell error"
[ -d "$T/grubenv-dir" ] && ok "directory grubenv is left in place" || bad "directory grubenv was removed"

sh -n "$BOOTGUARD" && ok "boot guard parses" || bad "boot guard syntax error"

if [ "$fails" -eq 0 ]; then
	echo "test-bootguard-snapshot: all checks passed"
	exit 0
fi
echo "test-bootguard-snapshot: FAILED ($fails check(s))" >&2
exit 1
