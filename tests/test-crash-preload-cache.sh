#!/bin/bash
# Fast tests for the saved Celestial crash initrd cache. No root, no kexec and
# no ISO needed: the setup script builds a real initrd from fake inputs in a
# temporary directory.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC=$REPO/config/includes.chroot/usr/local/sbin/celestial-crash-setup
INITRAMFS=$REPO/config/includes.chroot/usr/local/sbin/celestial-initramfs
POSTINST=$REPO/config/includes.chroot/etc/kernel/postinst.d/zz-celestial-crash
POSTRM=$REPO/config/includes.chroot/etc/kernel/postrm.d/zz-celestial-crash
T=$(mktemp -d /var/tmp/test-crash-preload-cache.XXXXXX)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# ---- syntax and wiring -----------------------------------------------------
sh -n "$SRC" && ok "celestial-crash-setup parses" ||
	bad "celestial-crash-setup has a syntax error"
sh -n "$INITRAMFS" && ok "celestial-initramfs parses" ||
	bad "celestial-initramfs has a syntax error"
sh -n "$POSTINST" && ok "kernel postinst hook parses" ||
	bad "kernel postinst hook has a syntax error"
sh -n "$POSTRM" && ok "kernel postrm hook parses" ||
	bad "kernel postrm hook has a syntax error"
[ -x "$POSTINST" ] && ok "kernel postinst hook is executable" ||
	bad "kernel postinst hook is not executable"
[ -x "$POSTRM" ] && ok "kernel postrm hook is executable" ||
	bad "kernel postrm hook is not executable"
grep -q 'build-saved' "$INITRAMFS" && ok "celestial-initramfs refreshes the saved crash initrd" ||
	bad "celestial-initramfs does not refresh the saved crash initrd"
grep -q 'build-saved' "$POSTINST" && ok "kernel postinst hook refreshes the saved crash initrd" ||
	bad "kernel postinst hook does not refresh the saved crash initrd"

# ---- fake inputs -----------------------------------------------------------
KVER=6.12.99-test
MOD=$T/modules/$KVER
BOOT=$T/boot
RUN=$T/run
CACHE=$T/cache
mkdir -p "$MOD/kernel/fs" "$MOD/kernel/dep" "$BOOT" "$RUN" "$CACHE"
cp /bin/true "$T/crash-screen"
cp /bin/true "$T/makedumpfile"
printf 'P6\n1 1\n255\nabc' >"$T/logo.ppm"
printf 'kernel-fake\n' >"$BOOT/vmlinuz-$KVER"
printf 'kernel/fs/test.ko.xz: kernel/dep/dep.ko.xz\n' >"$MOD/modules.dep"
printf 'module-fake\n' >"$MOD/kernel/fs/test.ko.xz"
printf 'dep-fake\n' >"$MOD/kernel/dep/dep.ko.xz"
# A stable fake shared library and ldd so the test can change its timestamp.
printf 'fake-lib\n' >"$T/libfake.so.1"
mkdir -p "$T/bin"
cat >"$T/bin/ldd" <<EOF
#!/bin/sh
echo "\tlibfake.so.1 => $T/libfake.so.1 (0x00000000)"
EOF
chmod 755 "$T/bin/ldd"
export PATH="$T/bin:$PATH"

# Work on a copy of the script so editing it does not touch the repo.
SCRIPT=$T/sbin/celestial-crash-setup
mkdir -p "$(dirname "$SCRIPT")"
cp "$SRC" "$SCRIPT"
chmod 755 "$SCRIPT"

export CELESTIAL_CRASH_MODDIR=$MOD
export CELESTIAL_CRASH_BIN=$T/crash-screen
export CELESTIAL_CRASH_LOGO=$T/logo.ppm
export CELESTIAL_CRASH_MAKEDUMPFILE=$T/makedumpfile
export CELESTIAL_CRASH_RUNDIR=$RUN
export CELESTIAL_CRASH_CACHEDIR=$CACHE
export CELESTIAL_CRASH_KERNEL=$BOOT/vmlinuz-$KVER

# ---- build-saved creates the image and its key -----------------------------
"$SCRIPT" build-saved "$KVER" >"$T/out1" 2>"$T/err1" || {
	cat "$T/err1" >&2
	bad "build-saved failed"
}
IMG=$CACHE/initrd-$KVER.img
KEY=$CACHE/initrd-$KVER.key
[ -s "$IMG" ] && ok "build-saved writes the saved initrd" ||
	bad "build-saved did not write the saved initrd"
[ -s "$KEY" ] && ok "build-saved writes the cache key" ||
	bad "build-saved did not write the cache key"
# The image is a gzip-compressed newc cpio archive with /init.
if gzip -dc "$IMG" 2>/dev/null | cpio -t 2>/dev/null | grep -qx 'init' &&
	gzip -dc "$IMG" 2>/dev/null | cpio -t 2>/dev/null | grep -qx 'init' &&
	gzip -dc "$IMG" 2>/dev/null | cpio -t 2>/dev/null | grep -qx 'usr/bin/makedumpfile'; then
	ok "saved initrd is a newc archive with /init and makedumpfile"
else
	bad "saved initrd is not a valid crash initrd"
fi
if grep -q 'module not in modules.dep: #' "$T/err1"; then
	bad "build reports comment words as missing modules"
else
	ok "build does not treat modules.dep comments as module names"
fi

key1=$(sed -n 's/^key=//p' "$KEY")
[ -n "$key1" ] && ok "cache key is not empty" || bad "cache key is empty"
computed=$("$SCRIPT" cache-key "$KVER")
[ "$computed" = "$key1" ] && ok "cache-key matches the saved key" ||
	bad "cache-key '$computed' does not match saved key '$key1'"
grep -qx "kver=$KVER" "$KEY" && ok "cache key records the kernel version" ||
	bad "cache key does not record the kernel version"
img1=$(sed -n 's/^img=//p' "$KEY")
[ "$img1" = "$(sha256sum "$IMG" | cut -d' ' -f1)" ] &&
	ok "cache key records the image sha256" ||
	bad "cache key does not record the image sha256"
"$SCRIPT" check-saved "$KVER" >/dev/null 2>&1 &&
	ok "check-saved accepts a fresh saved image" ||
	bad "check-saved rejects a fresh saved image"

# ---- the key changes when an input changes ---------------------------------
check_key_changes() { # check_key_changes NAME CMD...
	local name=$1
	shift
	"$@" || true
	local new
	new=$("$SCRIPT" cache-key "$KVER")
	if [ "$new" != "$key1" ]; then
		ok "cache key changes for $name"
	else
		bad "cache key did not change for $name"
	fi
	# Restore the matched state by rebuilding the saved image and key.
	"$SCRIPT" build-saved "$KVER" >/dev/null 2>&1
	key1=$(sed -n 's/^key=//p' "$KEY")
}

check_key_changes "the kernel file changes" \
	touch -d '2020-01-01 00:00:00' "$BOOT/vmlinuz-$KVER"
check_key_changes "the logo changes" \
	sh -c "printf 'P6\n1 1\n255\nxyz' >'$T/logo.ppm'"
check_key_changes "the crash screen changes" \
	sh -c "cp /bin/false '$T/crash-screen'"
check_key_changes "makedumpfile changes" \
	sh -c "cp /bin/false '$T/makedumpfile'"
check_key_changes "the module list changes" \
	sh -c "printf 'kernel/fs/test.ko.xz:\n' >'$MOD/modules.dep'"
check_key_changes "the crash setup script changes" \
	sh -c "printf '\n# changed\n' >>'$SCRIPT'"
check_key_changes "a shared library changes" \
	touch -d '2020-01-01 00:00:00' "$T/libfake.so.1"

# ---- a damaged, stale or wrong-version cache is rejected -------------------
cp "$IMG" "$T/img.good"
cp "$KEY" "$T/key.good"
reject() { # reject NAME
	if "$SCRIPT" check-saved "$KVER" >/dev/null 2>&1; then
		bad "check-saved accepted $1"
	else
		ok "check-saved rejects $1"
	fi
}
truncate -s 200 "$IMG"
reject "a truncated saved initrd with a matching key"
cp "$T/img.good" "$IMG"
sed 's/^kver=.*/kver=6.12.1-wrong/' "$T/key.good" >"$KEY"
reject "a saved key for another kernel version"
cp "$T/key.good" "$KEY"
printf 'corrupt\n' >>"$IMG"
reject "a modified saved initrd with a matching key"
cp "$T/img.good" "$IMG"
printf '%s\n' "$key1" >"$KEY"
reject "the old one-line key format (no image hash)"
cp "$T/key.good" "$KEY"
printf 'other-kernel\n' >"$BOOT/vmlinuz-other"
cp "$T/img.good" "$CACHE/initrd-other.img"
cp "$T/key.good" "$CACHE/initrd-other.key"
if "$SCRIPT" check-saved other >/dev/null 2>&1; then
	bad "check-saved accepted a saved image copied to another kernel version"
else
	ok "check-saved rejects a saved image copied to another kernel version"
fi
rm -f "$CACHE/initrd-other.img" "$CACHE/initrd-other.key" "$BOOT/vmlinuz-other" "$T/img.good" "$T/key.good"
"$SCRIPT" check-saved "$KVER" >/dev/null 2>&1 &&
	ok "check-saved accepts the restored cache" ||
	bad "check-saved rejects the restored cache"

# ---- a symlinked cache directory is refused --------------------------------
mv "$CACHE" "$T/cache-real"
mkdir -p "$T/other"
printf 'keep\n' >"$T/other/sentinel"
ln -s "$T/other" "$CACHE"
if "$SCRIPT" build-saved "$KVER" >"$T/sym.out" 2>"$T/sym.err"; then
	bad "build-saved wrote through a symlinked cache directory"
else
	ok "build-saved refuses a symlinked cache directory"
fi
grep -q 'is a symlink' "$T/sym.err" &&
	ok "build-saved warns about a symlinked cache directory" ||
	bad "build-saved has no symlink warning"
[ "$(cat "$T/other/sentinel" 2>/dev/null)" = keep ] &&
	ok "symlink target sentinel file is unchanged" ||
	bad "symlinked cache target was changed"
[ -z "$(find "$T/other" -name 'initrd-*' -print -quit)" ] &&
	ok "no cache files were written into the symlink target" ||
	bad "cache files were written through the symlink"
if "$SCRIPT" check-saved "$KVER" >/dev/null 2>&1; then
	bad "check-saved accepted a symlinked cache directory"
else
	ok "check-saved rejects a symlinked cache directory"
fi
rm -f "$CACHE"
mv "$T/cache-real" "$CACHE"
"$SCRIPT" check-saved "$KVER" >/dev/null 2>&1 &&
	ok "check-saved works again after the symlink is removed" ||
	bad "check-saved broke after the symlink was removed"

# ---- the release does not depend on the test temp dir ----------------------
grep -q '/var/cache/celestial/crash' "$SRC" &&
	ok "default saved cache directory is /var/cache/celestial/crash" ||
	bad "default saved cache directory is wrong"
grep -q 'kexec -c -p' "$SRC" &&
	ok "preload still loads the crash kernel with kexec -p" ||
	bad "preload does not call kexec -p"
grep -q 'missing or stale; building at boot' "$SRC" &&
	ok "preload falls back to building a missing or stale image" ||
	bad "preload has no stale/missing fallback"
grep -q 'cache_valid "$key"' "$SRC" &&
	ok "preload verifies the saved image hash before using it" ||
	bad "preload does not verify the saved image hash"

echo
if [ "$fails" = 0 ]; then
	echo "test-crash-preload-cache: all checks passed"
	exit 0
fi
echo "test-crash-preload-cache: $fails failure(s)" >&2
exit 1
