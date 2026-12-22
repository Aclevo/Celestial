#!/bin/bash
# Unit checks for the initramfs early-crash counter (bug 20).
# The live power-cut behavior is covered by the stress harness; this checks
# wiring, paths and the read/clear logic in userspace tools.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
MOD=$TREE/usr/lib/dracut/modules.d/95celestial-early-crash
HELPER=$MOD/celestial-early-crash
UNIT=$MOD/celestial-early-crash.service
SETUP=$MOD/module-setup.sh
CONF=$TREE/etc/dracut.conf.d/99-celestial.conf
BOOTGUARD=$TREE/usr/local/sbin/celestial-bootguard
CRASH=$TREE/usr/local/bin/celestial-crash-screen
TARGET=$TREE/usr/local/sbin/celestial-recovery-target
UI=$TREE/usr/local/bin/celestial-recovery
T=$(mktemp -d /var/tmp/test-early-crash.XXXXXX)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

sh -n "$HELPER" && ok "early-crash helper parses" || bad "helper has a syntax error"
bash -n "$SETUP" && ok "dracut module-setup parses" || bad "module-setup has a syntax error"
sh -n "$BOOTGUARD" && ok "bootguard parses" || bad "bootguard has a syntax error"
sh -n "$TARGET" && ok "recovery target parses" || bad "recovery target has a syntax error"
python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$CRASH" "$T/crash.pyc" 2>/dev/null && ok "crash screen compiles" || bad "crash screen does not compile"
python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$UI" "$T/ui.pyc" 2>/dev/null && ok "recovery screen compiles" || bad "recovery screen does not compile"

[ -x "$HELPER" ] && ok "helper is executable" || bad "helper is not executable"
[ -x "$SETUP" ] && ok "module-setup is executable" || bad "module-setup is not executable"
grep -q 'celestial-early-crash' "$CONF" && ok "dracut config includes the module" ||
	bad "dracut config does not include the module"
grep -q 'celestial-early-crash' "$SETUP" && ok "module installs the helper" ||
	bad "module does not install the helper"
grep -q 'initrd-switch-root.target' "$UNIT" && ok "unit runs in the switch-root target" ||
	bad "unit is not part of switch-root"
grep -q 'Before=dracut-pre-pivot.service initrd-switch-root.service' "$UNIT" &&
	ok "unit runs before pre-pivot and switch-root" ||
	bad "unit ordering is not before switch-root"
grep -q 'After=sysroot.mount' "$UNIT" && ok "unit waits for sysroot.mount" ||
	bad "unit can run before sysroot is mounted"

# @log is mounted at /var/log, so its subvolume root has celestial-bootguard.
grep -Fq 'count_file=$mnt/celestial-bootguard/early-crash-count' "$HELPER" &&
	ok "helper writes below @log root at celestial-bootguard/" ||
	bad "helper uses the wrong @log path"
grep -Fq '/dev/disk/by-uuid' "$HELPER" && ok "helper has a root= fallback" ||
	bad "helper has no root= fallback"
grep -Fq '/proc/self/mountinfo' "$HELPER" && ok "helper reads the sysroot device" ||
	bad "helper does not read mountinfo"
grep -Fq 'subvol=@log,rw' "$HELPER" && ok "helper mounts @log read-write" ||
	bad "helper does not mount @log"
if grep -Eq '(^|[^a-z])awk([^a-z]|$)' "$HELPER"; then
	bad "helper depends on awk, which may be absent in the initrd"
else
	ok "helper does not depend on awk"
fi

grep -Fq 'clear_early_count' "$BOOTGUARD" && ok "bootguard clears the early counter" ||
	bad "bootguard never clears the early counter"
grep -Fq 'early_crash_count=' "$BOOTGUARD" && ok "bootguard status shows the counter" ||
	bad "bootguard status hides the counter"
grep -Fq "EARLY_COUNT = \"/var/log/celestial-bootguard/early-crash-count\"" "$CRASH" &&
	ok "crash screen reads the counter at /var/log" ||
	bad "crash screen has the wrong counter path"
grep -Fq 'Early crashes before userspace' "$CRASH" &&
	ok "crash details include the early crash count" ||
	bad "crash details do not include the early crash count"
grep -Fq '_early_file=$tmp/@log/celestial-bootguard/early-crash-count' "$TARGET" &&
	ok "recovery target reads @log at its top-level path" ||
	bad "recovery target uses the wrong @log path"
grep -Fq "printf 'EARLY_CRASHES=%s" "$TARGET" && ok "recovery target reports the counter" ||
	bad "recovery target does not report the counter"
grep -Fq "'EARLY_CRASHES'" "$UI" && ok "recovery screen parses the counter" ||
	bad "recovery screen ignores the counter"

# State transitions on a fake state directory: mark-good removes the file.
state=$T/test-early
mkdir -p "$T/var/log/celestial-bootguard" "$T/etc/systemd/system"
cp "$BOOTGUARD" "$T/bootguard"
sed -i "s|^STATE_DIR=.*|STATE_DIR=$T/var/log/celestial-bootguard|; \
	s|^EARLY_COUNT=.*|EARLY_COUNT=$T/var/log/celestial-bootguard/early-crash-count|; \
	s|^GRUBENV=.*|GRUBENV=$T/grubenv|; \
	s|^SNAPSHOTS=.*|SNAPSHOTS=$T/snapshots|" "$T/bootguard"
chmod 755 "$T/bootguard"
mkdir -p "$T/snapshots" "$T/boot"
rm -f "$T/var/log/celestial-bootguard/state" "$T/var/log/celestial-bootguard/early-crash-count"
printf '3\n' >"$T/var/log/celestial-bootguard/early-crash-count"
out=$("$T/bootguard" status 2>&1 || true)
printf '%s\n' "$out" | grep -q '^early_crash_count=3$' &&
	ok "status reads an existing counter" || bad "status misreads the counter"
# mark-good in a mocked root: point root_subvol at @ and snapshot lists empty.
sed -i "s|^root_subvol() {|root_subvol() { echo '@'; return 0; }\n_unused_root_subvol() {|; \
	s|^root_source() {|root_source() { echo /dev/fake; return 0; }\n_unused_root_source() {|" "$T/bootguard"
"$T/bootguard" mark-good >/dev/null 2>&1 || true
[ ! -e "$T/var/log/celestial-bootguard/early-crash-count" ] &&
	ok "mark-good clears the early counter" || bad "mark-good leaves the early counter"
printf '3\n' >"$T/var/log/celestial-bootguard/early-crash-count"
"$T/bootguard" mark-bad 4 >/dev/null 2>&1 || true
[ -e "$T/var/log/celestial-bootguard/early-crash-count" ] &&
	ok "mark-bad does not clear the early counter" || bad "mark-bad clears the early counter"

echo
if [ "$fails" = 0 ]; then
	echo "test-early-crash-counter: all checks passed"
	exit 0
fi
echo "test-early-crash-counter: $fails check(s) failed" >&2
exit 1
