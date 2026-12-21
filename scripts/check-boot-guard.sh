#!/bin/bash
# Assert that Celestial self-healing boot (boot guard, safe mode, watchdog) is
# wired correctly.
#
# usage: scripts/check-boot-guard.sh                          # source tree
#        scripts/check-boot-guard.sh path/filesystem.squashfs  # sealed rootfs
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
TREE=$REPO_ROOT/config/includes.chroot
SQUASHFS=${1:-}
FAILS=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
	printf 'FAIL  %s\n' "$*"
	FAILS=$((FAILS + 1))
}

mode_of() {
	if [ -n "$SQUASHFS" ]; then
		unsquashfs -ll "$SQUASHFS" "${1#/}" 2>/dev/null |
			awk -v p="squashfs-root/${1#/}" '{
				for (i = 1; i <= NF; i++)
					if ($i == p) { print $1; exit }
			}'
	else
		stat -c '%A' "$TREE$1" 2>/dev/null
	fi
}
exists() { [ -n "$(mode_of "$1")" ]; }
cat_of() {
	if [ -n "$SQUASHFS" ]; then
		unsquashfs -cat "$SQUASHFS" "${1#/}" 2>/dev/null
	else
		cat "$TREE$1" 2>/dev/null
	fi
}
is_exec() {
	local m
	m=$(mode_of "$1")
	[ -n "$m" ] || return 1
	[ "$(printf '%s' "$m" | cut -c4)" = x ]
}
check_exec() {
	if ! exists "$1"; then
		fail "$1 is missing"
	elif ! is_exec "$1"; then
		fail "$1 is not executable"
	else
		pass "$1 is executable"
	fi
}
check_link() { # check_link PATH TARGET
	if [ -n "$SQUASHFS" ]; then
		# The squashfs listing shows a symlink as "path -> target".
		local line
		line=$(unsquashfs -ll "$SQUASHFS" "${1#/}" 2>/dev/null |
			awk -v p="squashfs-root/${1#/}" '{
				for (i = 1; i <= NF; i++)
					if ($i == p) { print $0; exit }
			}')
		if printf '%s' "$line" | grep -Fq -- "-> $2"; then
			pass "$1 -> $2"
		else
			fail "$1 does not point to $2"
		fi
	elif [ "$(readlink "$TREE$1" 2>/dev/null)" = "$2" ]; then
		pass "$1 -> $2"
	else
		fail "$1 does not point to $2"
	fi
}

echo "check-boot-guard: ${SQUASHFS:-the source tree}"

# ---- files ----------------------------------------------------------------
check_exec /usr/local/sbin/celestial-bootguard
check_exec /usr/local/bin/celestial-safe-mode
check_exec /etc/grub.d/42_celestial_safe_mode
check_exec /usr/local/sbin/celestial-last-good-snapshot
check_exec /etc/grub.d/43_celestial_last_good_snapshot
for f in /etc/systemd/system/celestial-boot-record.service \
	/etc/systemd/system/celestial-boot-success.service \
	/etc/systemd/system.conf.d/50-celestial-watchdog.conf; do
	exists "$f" && ! is_exec "$f" &&
		pass "$f is installed and not executable" ||
		fail "$f is missing or executable"
done
check_link /etc/systemd/system/multi-user.target.wants/celestial-boot-record.service \
	/etc/systemd/system/celestial-boot-record.service
check_link /etc/systemd/system/graphical.target.wants/celestial-boot-success.service \
	/etc/systemd/system/celestial-boot-success.service

# ---- scripts parse --------------------------------------------------------
tmp=$(mktemp -d)
for f in /usr/local/sbin/celestial-bootguard \
	/usr/local/bin/celestial-safe-mode \
	/usr/local/sbin/celestial-last-good-snapshot \
	/etc/grub.d/42_celestial_safe_mode \
	/etc/grub.d/43_celestial_last_good_snapshot \
	/etc/grub.d/41_celestial_snapshots; do
	cat_of "$f" >"$tmp/$(basename "$f")"
	if sh -n "$tmp/$(basename "$f")" 2>/dev/null; then
		pass "$(basename "$f") parses"
	else
		fail "$(basename "$f") has a syntax error"
	fi
done
rm -rf "$tmp"

# ---- boot guard -----------------------------------------------------------
guard=$(cat_of /usr/local/sbin/celestial-bootguard)
for needle in '/var/log/celestial-bootguard' 'celestial-recovery' \
	'celestial-snapshot-' 'next_entry' 'last_good_snapshot' 'bad_snapshots' \
	'celestial.safe=1' 'celestial-snapshot-rollback' 'armed_fallback' \
	'has_login_screen' 'Class' 'greeter'; do
	printf '%s' "$guard" | grep -Fq -- "$needle" &&
		pass "bootguard handles '$needle'" ||
		fail "bootguard does not handle '$needle'"
done
# The guard must never rewrite @: no rollback or btrfs subvolume rename.
if printf '%s' "$guard" | grep -Eq '^[[:space:]]*(sudo[[:space:]]+)?(/usr/local/sbin/)?celestial-snapshot-rollback([[:space:]]|$)'; then
	fail "bootguard runs the rollback script instead of only telling the user"
else
	pass "bootguard never rewrites @ automatically"
fi
if printf '%s' "$guard" | grep -Eq '^[^#]*(btrfs subvolume (delete|snapshot)|mv .*@)'; then
	fail "bootguard changes btrfs subvolumes"
else
	pass "bootguard leaves btrfs subvolumes untouched"
fi
if printf '%s' "$guard" | grep -Fq 'softdog'; then
	fail "bootguard references softdog"
else
	pass "bootguard does not force a software watchdog"
fi

# ---- units ----------------------------------------------------------------
rec=$(cat_of /etc/systemd/system/celestial-boot-record.service)
printf '%s' "$rec" | grep -qx 'ConditionKernelCommandLine=!boot=live' &&
	pass "boot record skips the live medium" ||
	fail "boot record has no live-medium condition"
printf '%s' "$rec" | grep -q 'ExecStart=/usr/local/sbin/celestial-bootguard record' &&
	pass "boot record calls the guard" ||
	fail "boot record does not call the guard"
printf '%s' "$rec" | grep -q 'Before=.*display-manager.service' &&
	pass "boot record runs before the display manager" ||
	fail "boot record does not run before the display manager"
success=$(cat_of /etc/systemd/system/celestial-boot-success.service)
printf '%s' "$success" | grep -q 'ExecStart=/usr/local/sbin/celestial-bootguard wait-good' &&
	pass "boot success waits for the desktop" ||
	fail "boot success does not call wait-good"
printf '%s' "$success" | grep -qx 'ConditionKernelCommandLine=!celestial.safe=1' &&
	pass "boot success is off in safe mode" ||
	fail "boot success is not off in safe mode"
printf '%s' "$success" | grep -qx 'WantedBy=graphical.target' &&
	pass "boot success starts with graphical.target" ||
	fail "boot success is not wanted by graphical.target"

# ---- safe mode ------------------------------------------------------------
safe=$(cat_of /etc/grub.d/42_celestial_safe_mode)
for needle in "Celestial (safe mode)" '--id celestial-safe-mode' \
	'systemd.unit=multi-user.target' 'systemd.mask=sddm.service' \
	'systemd.mask=celestial-recovery.service' 'nomodeset' 'celestial.safe=1' \
	'rootflags=subvol=@' '/@/boot/vmlinuz-'; do
	printf '%s' "$safe" | grep -Fq -- "$needle" &&
		pass "safe-mode entry has '$needle'" ||
		fail "safe-mode entry is missing '$needle'"
done
# systemd resolves Conflicts= before checking ConditionKernelCommandLine, so
# the recovery unit's Conflicts=getty@tty1 drops the tty1 login whenever the
# unit is wanted, even on safe-mode boots where its condition is false. Safe
# mode must mask it so getty@tty1 starts on machines with no serial console.
recunit=$(cat_of /etc/systemd/system/celestial-recovery.service)
if printf '%s' "$recunit" | grep -Eq '^Conflicts=.*getty@tty1\.service' &&
	printf '%s' "$recunit" | grep -qx 'WantedBy=multi-user.target'; then
	printf '%s' "$safe" | grep -Fq 'systemd.mask=celestial-recovery.service' &&
		pass "safe mode masks the recovery unit that conflicts with getty@tty1" ||
		fail "safe mode does not mask celestial-recovery.service; getty@tty1 will not start"
else
	pass "recovery unit does not conflict with getty@tty1"
fi
cmd=$(cat_of /usr/local/bin/celestial-safe-mode)
printf '%s' "$cmd" | grep -Fq 'next_entry=celestial-safe-mode' &&
	pass "celestial-safe-mode sets next_entry" ||
	fail "celestial-safe-mode does not set next_entry"
printf '%s' "$cmd" | grep -Fq -- '--id' &&
	pass "celestial-safe-mode checks the entry id" ||
	fail "celestial-safe-mode does not check the entry id"

# Snapshot entries carry stable ids for next_entry. They are in a submenu,
# so the value has the form submenu-id>entry-id.
snap=$(cat_of /etc/grub.d/41_celestial_snapshots)
printf '%s' "$snap" | grep -Fq -- '--id celestial-snapshot-$n' &&
	pass "snapshot entries have stable ids" ||
	fail "snapshot entries have no id"
printf '%s' "$snap" | grep -Fq -- '--id celestial-snapshots' &&
	pass "snapshot submenu has a stable id" ||
	fail "snapshot submenu has no id"
printf '%s' "$guard" | grep -Fq -- '${prefix:+$prefix>}' &&
	pass "bootguard builds the submenu>entry path" ||
	fail "bootguard does not build a submenu path"

# ---- last good snapshot GRUB entry ----------------------------------------
lastgen=$(cat_of /etc/grub.d/43_celestial_last_good_snapshot)
for needle in "Celestial (last good snapshot)" \
	'--id celestial-last-good-snapshot' \
	'/usr/local/sbin/celestial-last-good-snapshot' \
	'rootflags=subvol=@snapshots/$n/snapshot' \
	'/@snapshots/$n/snapshot/boot/vmlinuz-$ver' \
	'/@snapshots/$n/snapshot/boot/initrd.img-$ver' \
	'ro splash' 'exit 0'; do
	printf '%s' "$lastgen" | grep -Fq -- "$needle" &&
		pass "last-good-snapshot entry has '$needle'" ||
		fail "last-good-snapshot entry is missing '$needle'"
done
# The snapshot entry must never write @ or change the root subvolume.
if printf '%s' "$lastgen" | grep -Ev '^[[:space:]]*#' |
	grep -Eq 'subvol=@([[:space:]]|$)|celestial-snapshot-rollback[[:space:]]'; then
	fail "last-good-snapshot entry boots @ or rolls back automatically"
else
	pass "last-good-snapshot entry leaves @ unchanged"
fi
pick=$(cat_of /usr/local/sbin/celestial-last-good-snapshot)
for needle in 'bad_snapshots' 'ro=true' '"$snap/etc"' \
	'boot/vmlinuz-$_k' 'boot/initrd.img-$_k' 'sort -V -r' \
	'DESCRIPTION=' 'exit 1'; do
	printf '%s' "$pick" | grep -Fq -- "$needle" &&
		pass "snapshot picker handles '$needle'" ||
		fail "snapshot picker does not handle '$needle'"
done
# The boot guard must also require a matching initrd for a bootable snapshot.
printf '%s' "$guard" | grep -Fq -- 'initrd.img-$kver' &&
	pass "boot guard requires a matching kernel and initrd" ||
	fail "boot guard does not require a matching initrd"

# ---- watchdog -------------------------------------------------------------
wd=$(cat_of /etc/systemd/system.conf.d/50-celestial-watchdog.conf)
printf '%s' "$wd" | grep -qx 'RuntimeWatchdogSec=30s' &&
	pass "runtime watchdog is 30s" ||
	fail "runtime watchdog is not set to 30s"
printf '%s' "$wd" | grep -qx 'WatchdogDevice=/dev/watchdog' &&
	pass "watchdog device is /dev/watchdog" ||
	fail "watchdog device is not /dev/watchdog"
if printf '%s' "$wd" | grep -v '^[[:space:]]*#' | grep -qi 'softdog'; then
	fail "watchdog config loads softdog"
else
	pass "watchdog config loads no software watchdog"
fi

echo
if [ "$FAILS" -eq 0 ]; then
	echo "check-boot-guard: OK"
	exit 0
fi
echo "check-boot-guard: FAILED ($FAILS check(s))"
exit 1
