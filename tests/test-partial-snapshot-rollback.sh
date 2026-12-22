#!/bin/bash
# A partial snapshot (no /etc, no initrd, or a kernel whose matching initrd is
# missing) must not be offered as restorable by the recovery target and must
# not be accepted by the rollback script. No root or Btrfs needed: mount,
# btrfs and id are stubs in PATH and the target uses a temporary base dir.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
TARGET=$TREE/usr/local/sbin/celestial-recovery-target
ROLLBACK=$TREE/usr/local/sbin/celestial-snapshot-rollback
T=$(mktemp -d /var/tmp/test-partial-snapshot.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

bin=$T/bin
mkdir -p "$bin"
cat >"$bin/id" <<'EOF'
#!/bin/sh
if [ "${1:-}" = -u ]; then echo 0; exit 0; fi
exec /usr/bin/id "$@"
EOF
cat >"$bin/sync" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/findmnt" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$bin/mountpoint" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$bin/lsblk" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/umount" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/btrfs" <<'EOF'
#!/bin/sh
if [ "${1:-}" = property ] && [ "${2:-}" = get ]; then
	snap=$5
	[ -f "$snap/.rw" ] && echo ro=false || echo ro=true
	exit 0
fi
echo "btrfs $*" >>"${BTRFS_LOG:?}"
if [ "${1:-}" = subvolume ] && [ "${2:-}" = snapshot ]; then
	if [ "${3:-}" = -r ]; then src=$4; dst=$5; else src=$3; dst=$4; fi
	mkdir -p "$dst"
	cp -a "$src/." "$dst/" 2>/dev/null || true
	exit 0
fi
exit 0
EOF
cat >"$bin/mount" <<'EOF'
#!/bin/sh
# Fake read-only mount of the fake top level: last argument is the target.
for last; do :; done
cp -a "${FAKE_TOP:?}/." "$last/" || exit 1
exit 0
EOF
chmod 0755 "$bin"/*
export PATH="$bin:$PATH"

info() { # info DIR DESC
	mkdir -p "$1"
	cat >"$1/info.xml" <<EOF
<?xml version="1.0"?>
<snapshot>
  <type>single</type>
  <num>${1##*/}</num>
  <date>2026-12-18 10:00:00</date>
  <description>$2</description>
</snapshot>
EOF
}

# Test the target's boot-pair check directly (the helper is a pure shell
# function) and assert that the target requires it for restorable=yes.
eval "$(sed -n '/^has_boot_pair() {/,/^}/p' "$TARGET")"
pairs=$T/pairs
mkdir -p "$pairs/valid/etc" "$pairs/valid/boot"
printf 'x\n' >"$pairs/valid/boot/vmlinuz-6.1"
printf 'x\n' >"$pairs/valid/boot/initrd.img-6.1"
mkdir -p "$pairs/no-initrd/etc" "$pairs/no-initrd/boot"
printf 'x\n' >"$pairs/no-initrd/boot/vmlinuz-6.1"
mkdir -p "$pairs/mismatch/etc" "$pairs/mismatch/boot"
printf 'x\n' >"$pairs/mismatch/boot/vmlinuz-6.1"
printf 'x\n' >"$pairs/mismatch/boot/initrd.img-5.9"
mkdir -p "$pairs/no-etc/boot"
printf 'x\n' >"$pairs/no-etc/boot/vmlinuz-6.1"
printf 'x\n' >"$pairs/no-etc/boot/initrd.img-6.1"
has_boot_pair "$pairs/valid" && ok "target accepts a kernel with its own initrd" ||
	bad "target rejects a complete boot pair"
for d in no-initrd mismatch; do
	if has_boot_pair "$pairs/$d"; then
		bad "target boot-pair check accepted $d"
	else
		ok "target boot-pair check rejects $d"
	fi
done
grep -Fq 'has_boot_pair "$snap"' "$TARGET" &&
	ok "target's restorable check uses the boot-pair check" ||
	bad "target's restorable check does not require a boot pair"
grep -Fq 'has_boot_pair "$TOP/@snapshots/$N/snapshot"' "$ROLLBACK" &&
	ok "rollback requires the boot-pair check" ||
	bad "rollback does not require a matching initrd pair"

# Rollback script validation with --top.
rtop=$T/rtop
mkdir -p "$rtop/@/etc" "$rtop/@snapshots"
for n in 1 2 3; do
	mkdir -p "$rtop/@snapshots/$n/snapshot/etc" "$rtop/@snapshots/$n/snapshot/boot"
done
printf 'x\n' >"$rtop/@snapshots/1/snapshot/boot/vmlinuz-6.1"
printf 'x\n' >"$rtop/@snapshots/1/snapshot/boot/initrd.img-6.1"
printf 'x\n' >"$rtop/@snapshots/2/snapshot/boot/vmlinuz-6.1"
printf 'x\n' >"$rtop/@snapshots/3/snapshot/boot/vmlinuz-6.1"
printf 'x\n' >"$rtop/@snapshots/3/snapshot/boot/initrd.img-5.9"
for n in 2 3; do
	if BTRFS_LOG=$T/btrfs.log "$ROLLBACK" --top "$rtop" "$n" >"$T/rb.$n.out" 2>&1; then
		bad "rollback accepted partial snapshot $n"
	elif grep -qi 'matching initrd' "$T/rb.$n.out"; then
		ok "rollback refuses partial snapshot $n before renaming"
	else
		bad "rollback refusal for $n has no clear reason: $(cat "$T/rb.$n.out")"
	fi
	if ls -d "$rtop"/@.before-rollback-* "$rtop"/@.rolledback-* >/dev/null 2>&1; then
		bad "rollback changed @ for partial snapshot $n"
	else
		ok "rollback left @ untouched for partial snapshot $n"
	fi
done
BTRFS_LOG=$T/btrfs.log "$ROLLBACK" --top "$rtop" 1 >"$T/rb.1.out" 2>&1 &&
	ok "rollback accepts a complete snapshot" ||
	bad "rollback refused a complete snapshot: $(cat "$T/rb.1.out")"
grep -q 'Rolled back to snapshot 1' "$T/rb.1.out" &&
	ok "rollback reports the new root" || bad "rollback did not report success"
grep -q -- 'subvolume snapshot -r' "$T/btrfs.log" &&
	ok "rollback kept a safety copy" || bad "rollback made no safety copy"

sh -n "$TARGET" && ok "recovery target parses" || bad "recovery target has a syntax error"
sh -n "$ROLLBACK" && ok "rollback parses" || bad "rollback has a syntax error"

if [ "$fails" -eq 0 ]; then
	echo "test-partial-snapshot-rollback: all checks passed"
	exit 0
fi
echo "test-partial-snapshot-rollback: FAILED ($fails check(s))" >&2
exit 1
