#!/bin/bash
# A successful rollback must not restore the snapshot's stale GRUB next_entry
# and must clear the boot guard's pending snapshot state so the restored
# snapshot is not marked bad on the next normal boot.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
ROLLBACK=$TREE/usr/local/sbin/celestial-snapshot-rollback
BOOTGUARD=$TREE/usr/local/sbin/celestial-bootguard
TARGET=$TREE/usr/local/sbin/celestial-recovery-target
T=$(mktemp -d /var/tmp/test-rollback-cleanup.XXXXXX)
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
cat >"$bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$bin/rm" <<'EOF'
#!/bin/sh
case " $* " in
*@.rollback-journal*)
	if [ "${RM_FAIL_JOURNAL:-0}" = 1 ]; then
		echo "rm: cannot remove '$*': Input/output error" >&2
		exit 1
	fi
	;;
esac
exec /bin/rm "$@"
EOF
cat >"$bin/grub-editenv" <<'EOF'
#!/bin/sh
file=$1
cmd=$2
shift 2
printf '%s %s\n' "$cmd" "$*" >>"${GRUBEDIT_LOG:?}"
case $cmd in
list) cat "$file" 2>/dev/null || true ;;
unset)
	# Rewrite the file without the requested key.
	key=$1
	grep -v "^$key=" "$file" >"$file.tmp" || true
	mv -f "$file.tmp" "$file"
	;;
*) exit 1 ;;
esac
exit 0
EOF
cat >"$bin/btrfs" <<'EOF'
#!/bin/sh
if [ "${1:-}" = property ] && [ "${2:-}" = get ]; then
	printf 'ro=true\n'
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
cat >"$bin/celestial-bootguard" <<EOF
#!/bin/sh
exec sh "$BOOTGUARD" "\$@"
EOF
chmod 0755 "$bin"/*
export PATH="$bin:$PATH"

top=$T/top
mkdir -p "$top/@/etc" "$top/@/boot/grub" "$top/@log/celestial-bootguard" \
	"$top/@snapshots/7/snapshot/etc" "$top/@snapshots/7/snapshot/boot/grub"
printf 'x\n' >"$top/@snapshots/7/snapshot/boot/vmlinuz-6.12.0"
printf 'x\n' >"$top/@snapshots/7/snapshot/boot/initrd.img-6.12.0"
cat >"$top/@snapshots/7/snapshot/boot/grub/grubenv" <<'EOF'
# GRUB Environment Block
next_entry=celestial-recovery
saved_entry=0
EOF
# A real GRUB environment block is 1024 bytes; pad the fake block to match.
_g=$(wc -c <"$top/@snapshots/7/snapshot/boot/grub/grubenv")
head -c $((1024 - _g)) /dev/zero | tr '\0' '\n' >>"$top/@snapshots/7/snapshot/boot/grub/grubenv"
cat >"$top/@log/celestial-bootguard/state" <<'EOF'
attempts=2
pending=1
pending_root=snapshot:7
last_good_snapshot=6
good_snapshots=6
bad_snapshots=7
armed_fallback=1
boot_id=old-boot
EOF

export GRUBEDIT_LOG=$T/grubedit.log
export BTRFS_LOG=$T/btrfs.log
if "$ROLLBACK" --top "$top" 7 >"$T/rb.out" 2>&1; then
	ok "rollback succeeds on a complete snapshot"
else
	bad "rollback failed: $(cat "$T/rb.out")"
fi
if grep -q '^next_entry=' "$top/@/boot/grub/grubenv"; then
	bad "rolled back @ still has next_entry: $(cat "$top/@/boot/grub/grubenv")"
else
	ok "rollback cleared next_entry from the restored GRUB environment"
fi
if grep -q '^saved_entry=0$' "$top/@/boot/grub/grubenv" &&
	grep -q '^unset next_entry$' "$GRUBEDIT_LOG"; then
	ok "rollback kept other GRUB variables and called grub-editenv unset"
else
	bad "other GRUB variables lost or grub-editenv not used: $(cat "$top/@/boot/grub/grubenv")"
fi
state=$top/@log/celestial-bootguard/state
for needle in '^pending=0$' '^pending_root=$' '^attempts=0$' '^armed_fallback=0$' \
	'^last_good_snapshot=7$'; do
	grep -q "$needle" "$state" || bad "boot guard state missing $needle: $(cat "$state")"
done
grep -q '^good_snapshots=.*7' "$state" && grep -q '^bad_snapshots=$' "$state" &&
	ok "rollback marked snapshot 7 good and removed it from the bad list" ||
	bad "rollback boot guard state wrong: $(cat "$state")"
grep -q 'subvolume snapshot -r' "$BTRFS_LOG" &&
	ok "rollback still keeps a safety copy" ||
	bad "rollback made no safety copy"

# The same boot guard command works directly and rejects a bad number.
state2=$T/state2
cat >"$state2" <<'EOF'
attempts=1
pending=1
pending_root=snapshot:3
last_good_snapshot=2
good_snapshots=2
bad_snapshots=3 4
armed_fallback=1
boot_id=x
EOF
if CELESTIAL_BOOTGUARD_STATE=$state2 sh "$BOOTGUARD" rollback-good 3 >/dev/null 2>&1 &&
	grep -q '^last_good_snapshot=3$' "$state2" &&
	grep -q '^good_snapshots=2 3$' "$state2" &&
	grep -q '^bad_snapshots=4$' "$state2" &&
	grep -q '^pending=0$' "$state2"; then
	ok "boot guard rollback-good updates state directly"
else
	bad "boot guard rollback-good failed: $(cat "$state2")"
fi
if CELESTIAL_BOOTGUARD_STATE=$state2 sh "$BOOTGUARD" rollback-good nope >/dev/null 2>&1; then
	bad "boot guard rollback-good accepted a non-number"
else
	ok "boot guard rollback-good rejects a non-number"
fi

# Recovering an interrupted rollback to the same snapshot must finish the swap
# once, not swap @ out and back in again.
top2=$T/top2
mkdir -p "$top2" "$top2/@snapshots/7/snapshot/etc" "$top2/@snapshots/7/snapshot/boot" \
	"$top2/@.rolledback-old/etc" "$top2/@.rollback-new-old/etc"
printf 'x\n' >"$top2/@snapshots/7/snapshot/boot/vmlinuz-6.12.0"
printf 'x\n' >"$top2/@snapshots/7/snapshot/boot/initrd.img-6.12.0"
echo OLD >"$top2/@.rolledback-old/etc/stress-marker"
echo TARGET >"$top2/@.rollback-new-old/etc/stress-marker"
printf 'snapshot=7\nnew=@.rollback-new-old\nold=@.rolledback-old\n' >"$top2/@.rollback-journal"
export BTRFS_LOG=$T/btrfs-journal.log
if "$ROLLBACK" --top "$top2" 7 >"$T/rb-journal.out" 2>&1; then
	ok "rollback completes an interrupted rollback for the requested snapshot"
else
	bad "rollback failed to complete an interrupted rollback: $(cat "$T/rb-journal.out")"
fi
grep -q 'completed interrupted rollback from @.rollback-new-old' "$T/rb-journal.out" &&
	ok "rollback reports the completed interrupted swap" ||
	bad "rollback did not report the interrupted swap: $(cat "$T/rb-journal.out")"
[ "$(cat "$top2/@/etc/stress-marker" 2>/dev/null)" = TARGET ] &&
	ok "interrupted rollback left the prepared target at @" ||
	bad "interrupted rollback did not leave the target at @"
[ "$(cat "$top2/@.rolledback-old/etc/stress-marker" 2>/dev/null)" = OLD ] &&
	ok "interrupted rollback kept the old root" ||
	bad "interrupted rollback lost the old root"
[ ! -e "$top2/@.rollback-journal" ] &&
	ok "interrupted rollback removed the journal" ||
	bad "interrupted rollback left the journal"
if ls -d "$top2"/@.before-rollback-* >/dev/null 2>&1 ||
	grep -q 'subvolume snapshot' "$BTRFS_LOG" 2>/dev/null; then
	bad "interrupted rollback redid the swap and made an extra copy"
else
	ok "interrupted rollback did not redo the swap for the same snapshot"
fi

# If removing the journal fails after the swap (an I/O error), the restored
# @ is already active: report a warning and success, not a failed rollback.
top3=$T/top3
mkdir -p "$top3/@/etc" "$top3/@/boot" "$top3/@snapshots/7/snapshot/etc" \
	"$top3/@snapshots/7/snapshot/boot"
printf 'x\n' >"$top3/@snapshots/7/snapshot/boot/vmlinuz-6.12.0"
printf 'x\n' >"$top3/@snapshots/7/snapshot/boot/initrd.img-6.12.0"
echo OLD >"$top3/@/etc/stress-marker"
echo TARGET >"$top3/@snapshots/7/snapshot/etc/stress-marker"
export BTRFS_LOG=$T/btrfs-rmfail.log
if RM_FAIL_JOURNAL=1 "$ROLLBACK" --top "$top3" 7 >"$T/rb-rmfail.out" 2>&1; then
	ok "rollback succeeds when the post-swap journal removal fails"
else
	bad "rollback failed when the post-swap journal removal failed: $(cat "$T/rb-rmfail.out")"
fi
[ "$(cat "$top3/@/etc/stress-marker" 2>/dev/null)" = TARGET ] &&
	ok "post-swap journal removal failure kept the restored @ active" ||
	bad "post-swap journal removal failure lost the restored @"
grep -q 'warning: cannot remove .*@.rollback-journal' "$T/rb-rmfail.out" &&
	ok "post-swap journal removal failure prints a warning" ||
	bad "post-swap journal removal failure did not warn: $(cat "$T/rb-rmfail.out")"

# Target discovery must still find a top level that crashed between the two
# rollback renames: @ is missing, the prepared target and journal remain.
eval "$(sed -n '/^is_celestial_root() {/,/^}/p;/^is_celestial_top() {/,/^}/p' "$TARGET")"
rtest=$T/rtest
mkdir -p "$rtest/@/etc/celestial"
: >"$rtest/@/etc/fstab"
echo 'ID=celestial' >"$rtest/@/etc/os-release"
is_celestial_top "$rtest" && ok "target finds a normal top level with @" ||
	bad "target rejected a normal top level"
mv "$rtest/@" "$rtest/@.rolledback-old"
mkdir -p "$rtest/@.rollback-new-test/etc/celestial"
: >"$rtest/@.rollback-new-test/etc/fstab"
echo 'ID=celestial' >"$rtest/@.rollback-new-test/etc/os-release"
printf 'snapshot=7\nnew=@.rollback-new-test\nold=@.rolledback-old\n' >"$rtest/@.rollback-journal"
is_celestial_top "$rtest" &&
	ok "target finds a top level whose rollback stopped between renames" ||
	bad "target lost a top level whose rollback stopped between renames"
printf 'snapshot=7\nnew=@.rollback-new-missing\nold=@.rolledback-old\n' >"$rtest/@.rollback-journal"
if is_celestial_top "$rtest"; then
	bad "target accepted a journal pointing at a missing prepared root"
else
	ok "target rejects a journal pointing at a missing prepared root"
fi
printf 'snapshot=7\nnew=../escape\nold=@.rolledback-old\n' >"$rtest/@.rollback-journal"
if is_celestial_top "$rtest"; then
	bad "target accepted an unsafe prepared root name"
else
	ok "target rejects an unsafe prepared root name"
fi

sh -n "$TARGET" && ok "recovery target parses" || bad "recovery target syntax error"
sh -n "$ROLLBACK" && ok "rollback parses" || bad "rollback syntax error"
sh -n "$BOOTGUARD" && ok "boot guard parses" || bad "boot guard syntax error"

if [ "$fails" -eq 0 ]; then
	echo "test-rollback-cleanup: all checks passed"
	exit 0
fi
echo "test-rollback-cleanup: FAILED ($fails check(s))" >&2
exit 1
