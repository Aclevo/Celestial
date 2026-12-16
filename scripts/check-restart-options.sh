#!/bin/bash
# Assert that Celestial Restart options is wired correctly.
#
# Two modes:
#
#   scripts/check-restart-options.sh                          # the source tree
#   scripts/check-restart-options.sh path/filesystem.squashfs  # the sealed rootfs
#
# Source mode needs no build, so the menu, the helper, the launcher entry, the
# polkit policy and the package list can be checked on every edit. The squashfs
# mode is a build gate: it runs the same assertions against what the ISO
# carries, plus the installed package check.
#
# usage: scripts/check-restart-options.sh [path/to/filesystem.squashfs]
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

echo "check-restart-options: ${SQUASHFS:-the source tree}"

# ---- files and modes -------------------------------------------------------
for f in /usr/bin/celestial-restart-options \
	/usr/libexec/celestial-restart-helper \
	/usr/share/applications/celestial-restart-options.desktop \
	/usr/share/polkit-1/actions/org.celestial.restart-options.policy \
	/etc/polkit-1/rules.d/50-celestial-restart-options.rules; do
	if ! exists "$f"; then
		fail "$f is missing"
	elif [ "$f" = /usr/bin/celestial-restart-options ] ||
		[ "$f" = /usr/libexec/celestial-restart-helper ]; then
		if is_exec "$f"; then pass "$f is executable"; else fail "$f is not executable"; fi
	else
		pass "$f is installed"
	fi
done

# ---- scripts parse and carry the required actions --------------------------
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat_of /usr/bin/celestial-restart-options >"$tmp/celestial-restart-options"
cat_of /usr/libexec/celestial-restart-helper >"$tmp/celestial-restart-helper"
if sh -n "$tmp/celestial-restart-options" 2>/dev/null; then
	pass "celestial-restart-options parses"
else
	fail "celestial-restart-options has a syntax error"
fi
if sh -n "$tmp/celestial-restart-helper" 2>/dev/null; then
	pass "celestial-restart-helper parses"
else
	fail "celestial-restart-helper has a syntax error"
fi

ui=$(cat_of /usr/bin/celestial-restart-options)
helper=$(cat_of /usr/libexec/celestial-restart-helper)

for needle in 'plasma-plasmashell.service' 'kquitapp6 plasmashell' 'kstart plasmashell' \
	'pkexec' '/usr/libexec/celestial-restart-helper' 'kdialog'; do
	if printf '%s' "$ui" | grep -Fq -- "$needle"; then
		pass "the menu handles '$needle'"
	else
		fail "the menu does not handle '$needle'"
	fi
done

# Every menu description must say what stays or restarts.
for needle in 'apps stay open' 'services stay' 'kernel stays' 'firmware stays' \
	'everything restarts'; do
	if printf '%s' "$ui" | grep -Fq -- "$needle"; then
		pass "a menu entry says '$needle'"
	else
		fail "no menu entry says '$needle'"
	fi
done
if printf '%s' "$ui" | grep -q 'recovery	disabled'; then
	pass "Celestial Recovery is a disabled hook entry"
else
	fail "Celestial Recovery is not a disabled hook entry"
fi
if printf '%s' "$ui" | grep -q 'HOOK: Celestial Recovery'; then
	pass "the recovery hook is clearly marked"
else
	fail "the recovery hook is not marked"
fi

for needle in 'systemctl restart sddm' 'systemctl soft-reboot' \
	'systemctl reboot' 'kexec_bin' ' -l "$kimage"' ' -e' 'BOOT_IMAGE=' \
	'kexec could not load the kernel' 'nothing was restarted' 'load_only' \
	'/usr/sbin/kexec' 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'; do
	if printf '%s' "$helper" | grep -Fq -- "$needle"; then
		pass "the helper handles '$needle'"
	else
		fail "the helper does not handle '$needle'"
	fi
done
# The load must be guarded: -e may only be reached after -l succeeds.
load_line=$(printf '%s\n' "$helper" | grep -n 'kexec_bin" -l "\$kimage"' | head -1 | cut -d: -f1)
exec_line=$(printf '%s\n' "$helper" | grep -n 'kexec_bin" -e' | tail -1 | cut -d: -f1)
if [ -n "$load_line" ] && [ -n "$exec_line" ] && [ "$load_line" -lt "$exec_line" ]; then
	pass "the helper verifies kexec -l before kexec -e"
else
	fail "the helper does not order kexec -l before kexec -e"
fi

# ---- launcher entry --------------------------------------------------------
entry=$(cat_of /usr/share/applications/celestial-restart-options.desktop)
printf '%s\n' "$entry" >"$tmp/entry.desktop"
if command -v desktop-file-validate >/dev/null 2>&1; then
	if desktop-file-validate "$tmp/entry.desktop" 2>/dev/null; then
		pass "the launcher entry validates"
	else
		fail "the launcher entry does not validate"
	fi
fi
printf '%s\n' "$entry" | grep -qx 'Name=Restart options' &&
	pass "the launcher entry is named Restart options" ||
	fail "the launcher entry is not named Restart options"
printf '%s\n' "$entry" | grep -qx 'Exec=/usr/bin/celestial-restart-options' &&
	pass "the launcher entry runs the menu" ||
	fail "the launcher entry does not run the menu"
printf '%s\n' "$entry" | grep -qx 'Terminal=false' &&
	pass "the launcher opens a desktop dialog" ||
	fail "the launcher needs Terminal=false"
printf '%s\n' "$entry" | grep -q '^Categories=.*System;' &&
	printf '%s\n' "$entry" | grep -q 'Settings;' &&
	pass "the launcher entry is in System and Settings" ||
	fail "the launcher entry categories are missing"

# ---- polkit policy, rules and packages -------------------------------------
policy=$(cat_of /usr/share/polkit-1/actions/org.celestial.restart-options.policy)
printf '%s' "$policy" >"$tmp/policy.xml"
if python3 - "$tmp/policy.xml" <<'PY'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
actions = {a.get('id'): a for a in root.findall('action')}
for name in ('sddm', 'soft-reboot', 'kexec', 'reboot'):
    a = actions.get('org.celestial.restart-options.' + name)
    if a is None:
        sys.exit('missing action %s' % name)
    if a.findtext('defaults/allow_active') != 'auth_admin_keep':
        sys.exit('%s is not auth_admin_keep for an active session' % name)
    if not a.findtext('message'):
        sys.exit('%s has no message' % name)
PY
then
	pass "the polkit policy defines the four actions as auth_admin_keep"
else
	fail "the polkit policy is missing an action or its auth_admin_keep default"
fi
rules=$(cat_of /etc/polkit-1/rules.d/50-celestial-restart-options.rules)
if printf '%s' "$rules" | grep -q '/usr/libexec/celestial-restart-helper' &&
	printf '%s' "$rules" | grep -q 'AUTH_ADMIN_KEEP' &&
	printf '%s' "$rules" | grep -q 'subject.user == "root"'; then
	pass "the polkit rule asks for admin authentication for the helper"
else
	fail "the polkit rule does not require AUTH_ADMIN_KEEP for the helper"
fi

list=$REPO_ROOT/config/package-lists/restart-options.list.chroot
for pkg in kexec-tools kdialog libkf6dbusaddons-bin; do
	if grep -qx "$pkg" "$list" 2>/dev/null; then
		pass "the restart-options package list names $pkg"
	else
		fail "the restart-options package list does not name $pkg"
	fi
done
if [ -n "$SQUASHFS" ]; then
	status=$(cat_of /var/lib/dpkg/status)
	for pkg in kexec-tools kdialog libkf6dbusaddons-bin; do
		if printf '%s\n' "$status" | grep -qx "Package: $pkg"; then
			pass "$pkg is installed in the image"
		else
			fail "$pkg is not installed in the image"
		fi
	done
fi

# ---- build wiring ----------------------------------------------------------
if [ -x "$REPO_ROOT/config/hooks/normal/0940-celestial-restart-options.hook.chroot" ]; then
	pass "build hook installed and executable"
else
	fail "config/hooks/normal/0940-celestial-restart-options.hook.chroot is missing or not executable"
fi
for f in auto/build Makefile scripts/build-iso-rootless.sh scripts/build-iso-fast.sh; do
	if grep -q 'check-restart-options.sh' "$REPO_ROOT/$f" 2>/dev/null; then
		pass "$f runs this gate"
	else
		fail "$f does not reference scripts/check-restart-options.sh"
	fi
done
if grep -q 'restart-options.list.chroot' "$REPO_ROOT/scripts/prepare-calamares.sh" 2>/dev/null; then
	pass "prepare-calamares installs the restart-options package list"
else
	fail "prepare-calamares does not install restart-options.list.chroot"
fi
harness=$REPO_ROOT/scripts/smoke-restart-options.sh
if [ -f "$harness" ] && [ -x "$harness" ] && bash -n "$harness" 2>/dev/null; then
	pass "the QEMU smoke harness is present and parses"
else
	fail "scripts/smoke-restart-options.sh is missing, not executable or has a syntax error"
fi

echo
if [ "$FAILS" -eq 0 ]; then
	echo "check-restart-options: OK"
	exit 0
fi
echo "check-restart-options: FAILED ($FAILS check(s))"
exit 1
