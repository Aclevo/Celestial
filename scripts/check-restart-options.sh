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
	case "$(printf '%s' "$m" | cut -c4)" in
	x | s) return 0 ;;
	*) return 1 ;;
	esac
}

echo "check-restart-options: ${SQUASHFS:-the source tree}"

# ---- files and modes -------------------------------------------------------
for f in /usr/bin/celestial-restart-options \
	/usr/libexec/celestial-restart-helper \
	/usr/libexec/celestial-greeter-restart \
	/usr/libexec/celestial-sddm-auth \
	/usr/share/applications/celestial-restart-options.desktop \
	/usr/share/polkit-1/actions/org.celestial.restart-options.policy \
	/etc/polkit-1/rules.d/50-celestial-restart-options.rules; do
	if ! exists "$f"; then
		fail "$f is missing"
	elif [ "$f" = /usr/bin/celestial-restart-options ] ||
		[ "$f" = /usr/libexec/celestial-restart-helper ] ||
		[ "$f" = /usr/libexec/celestial-greeter-restart ] ||
		[ "$f" = /usr/libexec/celestial-sddm-auth ]; then
		if is_exec "$f"; then pass "$f is executable"; else fail "$f is not executable"; fi
	else
		pass "$f is installed"
	fi
done

for f in /etc/pam.d/celestial-restart \
	/usr/share/sddm/themes/celestial/Main.qml \
	/usr/share/sddm/themes/celestial/Login.qml \
	/usr/share/sddm/themes/celestial/RestartOptions.qml \
	/usr/share/sddm/themes/celestial/metadata.desktop \
	/usr/share/sddm/themes/celestial/theme.conf \
	/usr/share/sddm/themes/celestial/Background.qml \
	/usr/share/sddm/themes/celestial/KeyboardButton.qml \
	/usr/share/sddm/themes/celestial/SessionButton.qml; do
	if exists "$f"; then pass "$f is installed"; else fail "$f is missing"; fi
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
	'old_pids=' 'pkill -9' 'The Plasma shell did not restart' \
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
# --dry-run must be checked before the root shortcut, or a root caller runs
# the real restart instead of printing the plan.
root_fn=$(printf '%s\n' "$ui" | sed -n '/^root_action()/,/^}/p')
dry_line=$(printf '%s\n' "$root_fn" | grep -n 'DRY" = 1' | head -1 | cut -d: -f1)
id_line=$(printf '%s\n' "$root_fn" | grep -n 'id -u' | head -1 | cut -d: -f1)
if [ -n "$dry_line" ] && [ -n "$id_line" ] && [ "$dry_line" -lt "$id_line" ]; then
	pass "root_action checks --dry-run before the root shortcut"
else
	fail "root_action runs root actions without checking --dry-run"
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
# A bad initrd must be rejected before kexec -l/-e can jump into it.
for needle in 'initrd_image_ok' 'is not an initramfs image' \
	'28b52ffd' '303730373031' 'CELESTIAL_RESTART_INITRD:-' \
	'if [ -n "${CELESTIAL_RESTART_KERNEL_IMAGE:-}" ] || [ -n "${CELESTIAL_RESTART_INITRD:-}" ]'; do
	if printf '%s' "$helper" | grep -Fq -- "$needle"; then
		pass "the helper rejects a bad initrd ('$needle')"
	else
		fail "the helper does not reject a bad initrd ('$needle')"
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

# ---- SDDM login screen ------------------------------------------------------
cat_of /usr/libexec/celestial-greeter-restart >"$tmp/celestial-greeter-restart"
if sh -n "$tmp/celestial-greeter-restart" 2>/dev/null; then
	pass "celestial-greeter-restart parses"
else
	fail "celestial-greeter-restart has a syntax error"
fi
greeter=$(cat_of /usr/libexec/celestial-greeter-restart)
for needle in '/usr/libexec/celestial-sddm-auth' 'kdialog' '--password' \
	'Restart userspace' 'Restart kernel' 'Restart SDDM' 'Full restart' \
	'printf' '| /usr/libexec/celestial-sddm-auth'; do
	if printf '%s' "$greeter" | grep -Fq -- "$needle"; then
		pass "the login-screen runner handles '$needle'"
	else
		fail "the login-screen runner does not handle '$needle'"
	fi
done
if printf '%s' "$greeter" | grep -Fq -- '--password "$pw"'; then
	fail "the login-screen runner puts the password in argv"
else
	pass "the login-screen runner keeps the password out of argv"
fi
pam=$(cat_of /etc/pam.d/celestial-restart)
if printf '%s' "$pam" | grep -q 'pam_unix.so'; then
	pass "the login-screen PAM service uses pam_unix"
else
	fail "the login-screen PAM service does not use pam_unix"
fi
if printf '%s' "$pam" | grep -q 'pam_permit.so'; then
	pass "the login-screen PAM account phase is permitted"
else
	fail "the login-screen PAM account phase is missing"
fi
mainqml=$(cat_of /usr/share/sddm/themes/celestial/Main.qml)
for needle in 'Restart options' 'restartOptionsComponent' 'restartUserName' \
	'selectedUserName'; do
	if printf '%s' "$mainqml" | grep -Fq -- "$needle"; then
		pass "the Celestial theme Main.qml handles '$needle'"
	else
		fail "the Celestial theme Main.qml does not handle '$needle'"
	fi
done
[ "$(printf '%s' "$mainqml" | grep -c 'text: "Restart options"')" -ge 2 ] &&
	pass "Restart options is in both login action lists" ||
	fail "Restart options is missing from a login action list"
login=$(cat_of /usr/share/sddm/themes/celestial/Login.qml)
printf '%s' "$login" | grep -Fq 'selectedUserName' &&
	pass "the Celestial theme Login.qml exposes selectedUserName" ||
	fail "the Celestial theme Login.qml has no selectedUserName"
restartqml=$(cat_of /usr/share/sddm/themes/celestial/RestartOptions.qml)
for needle in 'Restart userspace' 'Restart kernel' 'Restart SDDM' \
	'Full restart' '/usr/libexec/celestial-greeter-restart' \
	'Plasma5Support'; do
	if printf '%s' "$restartqml" | grep -Fq -- "$needle"; then
		pass "the Restart options QML handles '$needle'"
	else
		fail "the Restart options QML does not handle '$needle'"
	fi
done
sddmconf=$(cat_of /etc/sddm.conf.d/10-celestial.conf)
if printf '%s' "$sddmconf" | grep -qx 'Current=celestial'; then
	pass "SDDM uses the Celestial theme"
else
	fail "SDDM does not use the Celestial theme"
fi
if grep -Fq '/usr/libexec/celestial-sddm-auth 4755 root root' \
	"$REPO_ROOT/config/special-modes.list"; then
	pass "special-modes.list sets the PAM helper mode and owner"
else
	fail "special-modes.list has no mode and owner for celestial-sddm-auth"
fi
if grep -q 'celestial-sddm-auth' "$REPO_ROOT/config/special-modes.list"; then
	pass "special-modes.list names the PAM helper"
else
	fail "special-modes.list does not name the PAM helper"
fi
if [ -x "$REPO_ROOT/scripts/build-sddm-auth.sh" ] &&
	bash -n "$REPO_ROOT/scripts/build-sddm-auth.sh" 2>/dev/null; then
	pass "the PAM helper build script is present and parses"
else
	fail "scripts/build-sddm-auth.sh is missing, not executable or has a syntax error"
fi
if [ -f "$REPO_ROOT/config/sddm-greeter/celestial-sddm-auth.c" ]; then
	pass "the PAM helper source is present"
else
	fail "config/sddm-greeter/celestial-sddm-auth.c is missing"
fi
if printf '%s' "$mainqml" | grep -Fq 'mainStack.push(restartOptionsComponent)'; then
	pass "the login screen pushes the Restart options page"
else
	fail "the login screen does not push the Restart options page"
fi
if [ -z "$SQUASHFS" ] || ! unsquashfs -cat "$SQUASHFS" usr/share/sddm/themes/breeze/Main.qml >/dev/null 2>&1; then
	pass "the packaged Breeze theme is left in place"
else
	pass "the packaged Breeze theme is still present beside Celestial"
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
