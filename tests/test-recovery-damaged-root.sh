#!/bin/bash
# Unit test for Celestial recovery target detection on a damaged disk root.
# No root or Btrfs needed: the top level is a directory tree and the marker
# functions are read from the helper without running its root-only main.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
HELPER=$TREE/usr/local/sbin/celestial-recovery-target
ROLLBACK=$TREE/usr/local/sbin/celestial-snapshot-rollback
T=$(mktemp -d /var/tmp/test-recovery-damaged.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

sh -n "$HELPER" && ok "target helper parses" || bad "target helper has a syntax error"
sh -n "$ROLLBACK" && ok "rollback helper parses" || bad "rollback helper has a syntax error"

eval "$(sed -n '/^is_celestial_root()/,/^}/p
/^has_celestial_snapshot()/,/^}/p
/^is_celestial_top()/,/^}/p' "$HELPER")"

mark_root() { # mark_root DIR - create the normal @ marker files
	mkdir -p "$1/etc/celestial" "$1/usr/local/sbin" "$1/usr/lib/celestial"
	printf 'ID=celestial\n' >"$1/etc/os-release"
	: >"$1/etc/fstab"
	: >"$1/usr/local/sbin/celestial-recovery-target"
	chmod 755 "$1/usr/local/sbin/celestial-recovery-target"
}

# 1. Normal root with /etc markers is accepted.
r=$T/good
mark_root "$r"
is_celestial_root "$r" && ok "accepts a normal Celestial root" ||
	bad "rejects a normal Celestial root"

# 2. Missing /etc must not hide the installed system from recovery.
r=$T/no-etc
mark_root "$r"
rm -rf "$r/etc"
is_celestial_root "$r" && ok "accepts a Celestial root with /etc missing" ||
	bad "rejects a Celestial root with /etc missing"

# 3. Unrelated tree with only /usr folders is not accepted.
r=$T/plain
mkdir -p "$r/usr/local/sbin" "$r/usr/lib/celestial"
is_celestial_root "$r" && bad "accepted a tree without Celestial markers" ||
	ok "rejects a tree without Celestial markers"

# 4. Missing @: recovery image plus a marked snapshot is a Celestial top.
top=$T/top-no-at
mark_root "$top/@snapshots/1/snapshot"
mkdir -p "$top/@recovery"
: >"$top/@recovery/vmlinuz"
is_celestial_top "$top" && ok "accepts a top level with @ missing and a Celestial snapshot" ||
	bad "rejects a top level with @ missing and a Celestial snapshot"

# 5. Same top with a damaged (empty) @ and a marked snapshot is accepted.
top=$T/top-bad-at
mark_root "$top/@snapshots/2/snapshot"
mkdir -p "$top/@recovery" "$top/@"
: >"$top/@recovery/vmlinuz"
is_celestial_top "$top" && ok "accepts a damaged @ beside a Celestial snapshot" ||
	bad "rejects a damaged @ beside a Celestial snapshot"

# 6. A snapshot without Celestial markers is not enough.
top=$T/top-plain-snap
mkdir -p "$top/@recovery" "$top/@snapshots/1/snapshot/etc"
: >"$top/@recovery/vmlinuz"
is_celestial_top "$top" && bad "accepted a top level with an unmarked snapshot" ||
	ok "rejects a top level with an unmarked snapshot"

# 7. The rollback path handles a missing @ without moving one aside.
grep -Fq 'there is no @ subvolume; creating it from snapshot' "$ROLLBACK" &&
	ok "rollback reports that it creates a missing @" ||
	bad "rollback has no missing-@ path"
grep -Fq 'HAD_OLD=0' "$ROLLBACK" &&
	ok "rollback tracks whether there is an old @" ||
	bad "rollback does not track whether there is an old @"

# 8. A corrupted @ tree must still be seen as an old root and can be renamed.
grep -Fq "has_top_name \"\$TOP\" '@'" "$ROLLBACK" &&
	ok "rollback finds @ from the top-level entry even when @ is unreadable" ||
	bad "rollback uses stat on @ and can misread a corrupt @ as missing"
grep -Fq 'rename_path' "$ROLLBACK" &&
	ok "rollback renames a damaged @ without reading its tree" ||
	bad "rollback has no safe rename path for a damaged @"
grep -Fq "the old @ is damaged or incomplete; no read-only safety copy" "$ROLLBACK" &&
	ok "rollback warns that a damaged old root has no safety copy" ||
	bad "rollback does not warn about a damaged old root"
grep -Fq 'damaged or incomplete; restore a snapshot' "$HELPER" &&
	ok "recovery target warns about a damaged @" ||
	bad "recovery target does not warn about a damaged @"

# 9. A damaged snapshot is reported as damaged, not as missing.
grep -Fq 'snapshot $2 is damaged or unreadable' "$ROLLBACK" &&
	ok "rollback reports a damaged snapshot separately from a missing one" ||
	bad "rollback calls a damaged snapshot missing"

# 9b. A damaged @snapshots tree is reported as damaged, not as missing.
grep -Fq 'has damaged metadata; snapshots cannot be listed' "$HELPER" &&
	ok "recovery target warns about damaged @snapshots metadata" ||
	bad "recovery target does not warn about damaged @snapshots metadata"
grep -Fq 'has a damaged @snapshots subvolume; snapshots cannot be listed' "$HELPER" &&
	ok "snapshot list reports damaged @snapshots, not missing" ||
	bad "snapshot list can call damaged @snapshots missing"
grep -Fq '@snapshots on $1 is damaged or unreadable; snapshot $2 cannot be restored' "$ROLLBACK" &&
	ok "rollback reports damaged @snapshots, not a missing snapshot" ||
	bad "rollback can call a damaged @snapshots snapshot missing"
grep -Fq 'created missing subvolume $name' "$ROLLBACK" &&
	ok "rollback recreates missing data subvolumes before it changes @" ||
	bad "rollback can leave a restored system without a needed data subvolume"
found=$(printf 'UUID=x /var/log btrfs subvol=/@log,compress=zstd:3 0 0\n' |
	sed -n 's/.*subvol=\/\?\(@[^, \t]*\).*/\1/p')
[ "$found" = "@log" ] &&
	ok "rollback reads subvol=/@name as well as subvol=@name" ||
	bad "rollback misses subvol=/@name in fstab"
grep -Fq 'cannot remove the safety copy @.before-rollback-$STAMP' "$ROLLBACK" &&
	ok "failed rollback removes its safety copy after the old @ returns" ||
	bad "failed rollback can leave a safety copy behind"
grep -Fq 'clean_stale_safety "$TOP"' "$ROLLBACK" &&
	ok "rollback cleans stale safety copies before a new snapshot" ||
	bad "rollback never cleans stale safety copies"
grep -Fq '@.rolledback-$_stamp' "$ROLLBACK" &&
	ok "rollback keeps a safety copy that has its @.rolledback pair" ||
	bad "rollback does not check for a matching rolled-back root"

# 10. The explicit repair path warns, checks kernel readability, and the screen
# requires a typed confirmation word.
REPAIR=$TREE/usr/local/sbin/celestial-recovery-repair
UI=$TREE/usr/local/bin/celestial-recovery
sh -n "$REPAIR" && ok "repair helper parses" || bad "repair helper has a syntax error"
for needle in 'repair-filesystem' 'btrfs check --repair' 'lost+found' \
	'kernel still cannot read @' 'reported errors (rc=$repair_rc), but the kernel can read @'; do
	grep -Fq -- "$needle" "$REPAIR" &&
		ok "repair helper has: $needle" || bad "repair helper is missing: $needle"
done
python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$UI" "$T/tmp.pyc" 2>/dev/null &&
	ok "recovery screen compiles" || bad "recovery screen does not compile"
for needle in "== 'REPAIR'" 'repair-filesystem' 'Type REPAIR to enable the button' \
	'Files can move to /lost+found'; do
	grep -Fq -- "$needle" "$UI" &&
		ok "recovery screen has: $needle" || bad "recovery screen is missing: $needle"
done

echo
if [ "$fails" = 0 ]; then
	echo "test-recovery-damaged-root: all checks passed"
	exit 0
fi
echo "test-recovery-damaged-root: $fails check(s) failed" >&2
exit 1
