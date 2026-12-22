#!/bin/bash
# Assert that Celestial Fast Startup is wired correctly.
#
# Two modes:
#
#   scripts/check-fast-startup.sh                      # the source tree
#   scripts/check-fast-startup.sh path/filesystem.squashfs   # the sealed rootfs
#
# Source mode needs no build, so the helper, the launcher entries, the SDDM
# HaltCommand and the "nothing per-machine is baked in" rule can be checked on
# every edit. The squashfs mode is the fifth build gate (see auto/build): it
# runs the same assertions against what the ISO actually carries.
#
# The live session cannot hibernate (its swap is zram), so the helper must
# refuse there and the image must not claim a resume target it does not have.
#
# usage: scripts/check-fast-startup.sh [path/to/filesystem.squashfs]
set -u

die() {
	echo "check-fast-startup: $*" >&2
	exit 1
}

FAILS=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() {
	printf 'FAIL  %s\n' "$*"
	FAILS=$((FAILS + 1))
}

check_tree() {
	base=$1
	helper=$base/usr/local/bin/celestial-fast-startup

	# ---- the helper ---------------------------------------------------------
	if [ -f "$helper" ]; then
		pass "helper installed"
		if [ -x "$helper" ]; then
			pass "helper is executable"
		else
			fail "helper is not executable"
		fi
		if sh -n "$helper" 2>/dev/null; then
			pass "helper parses"
		else
			fail "helper has a syntax error"
		fi
		if grep -q 'boot=live' "$helper" && grep -q '/run/live' "$helper"; then
			pass "live systems are detected"
		else
			fail "no live-medium detection in the helper"
		fi
		if grep -q 'zram' "$helper"; then
			pass "zram swap is excluded from the resume area"
		else
			fail "the helper does not exclude zram swap"
		fi
		if grep -q 'systemctl poweroff' "$helper"; then
			pass "the helper can fall back to a real poweroff"
		else
			fail "the helper has no real-poweroff fallback"
		fi
		if grep -q 'resume_offset' "$helper"; then
			pass "swap-file resume offset is configured"
		else
			fail "the helper never writes resume_offset= for a swap file"
		fi
	else
		fail "usr/local/bin/celestial-fast-startup is missing"
	fi

	# ---- the toggle ---------------------------------------------------------
	conf=$base/etc/celestial/fast-startup.conf
	if [ -f "$conf" ]; then
		pass "configuration installed"
		if grep -qx 'ENABLED=yes' "$conf"; then
			pass "fast startup is on by default"
		else
			fail "$conf does not default to ENABLED=yes"
		fi
		if grep -q '^SWAPFILE=/var/lib/' "$conf"; then
			pass "swap file lives outside /home, /root and /run/user"
		else
			fail "SWAPFILE must be outside /home, /root and /run/user (logind cannot see it there)"
		fi
	else
		fail "etc/celestial/fast-startup.conf is missing"
	fi

	# ---- launcher entries ---------------------------------------------------
	if command -v desktop-file-validate >/dev/null 2>&1; then
		for name in celestial-fast-startup celestial-full-shutdown; do
			entry=$base/usr/share/applications/$name.desktop
			if [ ! -f "$entry" ]; then
				fail "$name.desktop is missing"
				continue
			fi
			if desktop-file-validate "$entry" 2>/dev/null; then
				pass "$name.desktop is a valid desktop entry"
			else
				fail "$name.desktop does not validate"
			fi
		done
	else
		echo "note: desktop-file-validate not installed; entry syntax not checked"
	fi

	entry=$base/usr/share/applications/celestial-fast-startup.desktop
	if [ -f "$entry" ]; then
		if grep -qx 'Exec=/usr/local/bin/celestial-fast-startup fast-shutdown' "$entry"; then
			pass "fast startup entry runs the helper"
		else
			fail "fast startup entry does not run 'celestial-fast-startup fast-shutdown'"
		fi
		if grep -qx 'Terminal=true' "$entry"; then
			pass "fast startup entry keeps a terminal for its messages"
		else
			fail "fast startup entry needs Terminal=true, or the user never sees a refusal"
		fi
		if grep -qx 'Categories=System;' "$entry" && grep -q '^Name=' "$entry"; then
			pass "fast startup entry is named and categorised"
		else
			fail "fast startup entry needs Name= and Categories=System;"
		fi
	fi

	entry=$base/usr/share/applications/celestial-full-shutdown.desktop
	if [ -f "$entry" ]; then
		if grep -qx 'Exec=systemctl poweroff' "$entry"; then
			pass "full-shutdown entry powers off for real"
		else
			fail "full-shutdown entry does not run 'systemctl poweroff'"
		fi
	fi

	# ---- SDDM ---------------------------------------------------------------
	sddm=$base/etc/sddm.conf.d/10-celestial.conf
	if [ -f "$sddm" ]; then
		if grep -qx 'HaltCommand=/usr/local/bin/celestial-fast-startup greeter-shutdown' "$sddm"; then
			pass "the greeter's Shut Down goes through fast startup"
		else
			fail "HaltCommand does not call the fast-startup helper"
		fi
		if grep -qx 'RebootCommand=/usr/bin/systemctl reboot' "$sddm"; then
			pass "the greeter's Reboot stays a real reboot"
		else
			fail "RebootCommand must stay a real reboot"
		fi
	else
		fail "etc/sddm.conf.d/10-celestial.conf is missing"
	fi

	# ---- the sleep hook -----------------------------------------------------
	sleep_hook=$base/usr/lib/systemd/system-sleep/50-celestial-fast-startup
	if [ -f "$sleep_hook" ]; then
		pass "system-sleep hook installed"
		if [ -x "$sleep_hook" ]; then
			pass "system-sleep hook is executable"
		else
			fail "system-sleep hook is not executable"
		fi
		if sh -n "$sleep_hook" 2>/dev/null; then
			pass "system-sleep hook parses"
		else
			fail "system-sleep hook has a syntax error"
		fi
		if grep -q 'verify-resume' "$sleep_hook"; then
			pass "system-sleep hook re-validates the resume configuration"
		else
			fail "system-sleep hook never re-validates the resume configuration"
		fi
	else
		fail "usr/lib/systemd/system-sleep/50-celestial-fast-startup is missing"
	fi

	# ---- nothing per-machine is baked into the image ------------------------
	if grep -rqsE '^[[:space:]]*HandlePowerKey=hibernate' "$base/etc"; then
		fail "a logind drop-in hibernates on the power key; only the greeter and the launcher do"
	else
		pass "the power key is left alone"
	fi

	if grep -rqsE '(RESUME|resume)(_OFFSET|_offset)?=(UUID=|/dev/)' "$base/etc" 2>/dev/null; then
		fail "the image carries a resume target; it belongs to the installed machine"
	else
		pass "no resume target is baked into the image"
	fi

	if [ -e "$base/etc/initramfs-tools/conf.d/resume" ]; then
		fail "etc/initramfs-tools/conf.d/resume must be absent from the image"
	fi
	if [ -e "$base/etc/dracut.conf.d/99-celestial-fast-startup.conf" ]; then
		fail "etc/dracut.conf.d/99-celestial-fast-startup.conf must be absent from the image"
	fi
	if [ -e "$base/etc/celestial/resume.conf" ]; then
		fail "etc/celestial/resume.conf must be absent from the image (it belongs to the installed machine)"
	fi
	if [ -f "$base/etc/dracut.conf.d/99-celestial.conf" ]; then
		pass "dracut configuration installed"
		if grep -q 'celestial-resume' "$base/etc/dracut.conf.d/99-celestial.conf"; then
			pass "dracut configuration includes the Celestial resume module"
		else
			fail "etc/dracut.conf.d/99-celestial.conf does not include celestial-resume"
		fi
	else
		fail "etc/dracut.conf.d/99-celestial.conf is missing"
	fi
	# The initrd must be able to find the resume target on its own: the module
	# carries /etc/celestial/resume.conf and installs a systemd generator that
	# points systemd-hibernate-resume at the device and offset.
	gen=$base/usr/lib/dracut/modules.d/90celestial-resume/celestial-hibernate-resume-generator
	mod=$base/usr/lib/dracut/modules.d/90celestial-resume/module-setup.sh
	if [ -f "$mod" ] && grep -q 'inst_simple' "$mod" &&
		grep -q '/etc/celestial/resume.conf' "$mod"; then
		pass "dracut resume module installs the generator and resume.conf"
	else
		fail "the dracut resume module is missing or does not carry resume.conf"
	fi
	if [ -f "$gen" ] && [ -x "$gen" ]; then
		pass "initrd resume generator installed and executable"
	else
		fail "usr/lib/dracut/modules.d/90celestial-resume/celestial-hibernate-resume-generator is missing or not executable"
	fi
	if [ -f "$gen" ] && sh -n "$gen" 2>/dev/null; then
		pass "initrd resume generator parses"
	else
		fail "the initrd resume generator has a syntax error"
	fi
	if [ -f "$gen" ] && grep -q 'systemd-hibernate-resume' "$gen" &&
		grep -q 'RESUME_OFFSET' "$gen" &&
		grep -q 'resume=' "$gen"; then
		pass "the initrd resume generator handles UUID, offset and the cmdline fallback"
	else
		fail "the initrd resume generator does not handle the resume target"
	fi
	if [ -x "$base/usr/local/sbin/celestial-initramfs" ]; then
		pass "dracut initramfs helper installed"
	else
		fail "usr/local/sbin/celestial-initramfs is missing or not executable"
	fi
	if [ -e "$base/etc/default/grub.d/99-celestial-fast-startup.cfg" ]; then
		fail "the GRUB resume drop-in must be absent from the image"
	fi
	if [ -e "$base/var/lib/celestial/swap.img" ]; then
		fail "a swap file was baked into the image"
	fi
	# A fresh install must already have enough swap for hibernation, so the
	# Calamares target setup provisions Fast Startup before the disk boots.
	target_setup=$base/etc/calamares/scripts/celestial-target-setup.sh
	if [ -f "$target_setup" ] &&
		grep -q 'CELESTIAL_FAST_STARTUP_TARGET=1 /usr/local/bin/celestial-fast-startup setup' "$target_setup" &&
		grep -q 'CELESTIAL_FAST_STARTUP_TARGET' "$helper"; then
		pass "the installer provisions the Fast Startup swap file and resume target"
	else
		fail "the installer does not provision the Fast Startup swap file and resume target"
	fi
}

check_repo() {
	repo=$(cd "$(dirname "$0")/.." && pwd)

	hook=$repo/config/hooks/normal/0930-celestial-fast-startup.hook.chroot
	if [ -f "$hook" ] && [ -x "$hook" ]; then
		pass "build hook installed and executable"
	else
		fail "config/hooks/normal/0930-celestial-fast-startup.hook.chroot is missing or not executable"
	fi

	if [ -f "$repo/auto/build" ] && grep -q 'check-fast-startup.sh' "$repo/auto/build"; then
		pass "auto/build runs this gate"
	else
		fail "auto/build does not run scripts/check-fast-startup.sh"
	fi

	# The hibernate/resume check needs an installed system, so it is a separate
	# opt-in harness; only its fixture self-test belongs in a build gate.
	harness=$repo/scripts/smoke-fast-startup.sh
	if [ -f "$harness" ] && [ -x "$harness" ]; then
		pass "installed-system resume harness present"
	else
		fail "scripts/smoke-fast-startup.sh is missing or not executable"
	fi
	if [ -f "$harness" ] && bash -n "$harness" 2>/dev/null; then
		pass "resume harness parses"
	else
		fail "scripts/smoke-fast-startup.sh has a syntax error"
	fi
	if [ -f "$harness" ] && "$harness" --self-test >/dev/null 2>&1; then
		pass "resume harness self-test passes"
	else
		fail "scripts/smoke-fast-startup.sh --self-test failed"
	fi
	if grep -q 'smoke-fast-startup' "$repo/scripts/smoke-harness.sh" 2>/dev/null; then
		fail "the live smoke run must not pull in the fast-startup resume test"
	else
		pass "the resume test stays separate from the live smoke run"
	fi
	if grep -q '^test_fast_startup:' "$repo/Makefile"; then
		pass "make test_fast_startup exists"
	else
		fail "the Makefile has no test_fast_startup target"
	fi

	help=$repo/config/includes.chroot/usr/local/bin/celestial-fast-startup
	if grep -q 'systemd-run --scope' "$help" &&
		grep -q 'setsid -w' "$help" &&
		grep -q 'CELESTIAL_FAST_STARTUP_SCOPED' "$help"; then
		pass "fast shutdown leaves the user slice before logging out"
	else
		fail "fast shutdown is still in the user slice when it logs the user out"
	fi
	if grep -q 'challenge' "$help"; then
		pass "logind's challenge answer is accepted"
	else
		fail "the helper rejects logind's challenge answer"
	fi
	if grep -Fq "awk '\$2 >= 1000" "$help" &&
		grep -q 'plasma_logout' "$help" &&
		grep -q 'org.kde.Shutdown.logout' "$help" &&
		grep -q 'ensure_greeter' "$help"; then
		pass "fast shutdown logs out human sessions and keeps the SDDM greeter"
	else
		fail "fast shutdown does not separate human sessions from the SDDM greeter"
	fi

	fast_build=$repo/scripts/build-iso-fast.sh
	if [ -f "$fast_build" ] && bash -n "$fast_build" 2>/dev/null &&
		grep -q 'remove_tree "\$BASEBIN"' "$fast_build" &&
		grep -q 'remove_tree "\$WORK/work"' "$fast_build"; then
		pass "fast build --make-base clears base.binary and the work tree on a rebuild"
	else
		fail "fast build --make-base leaves base.binary or its work tree behind on a rebuild"
	fi
	if grep -q -- '--prompt' "$repo/scripts/smoke-console.py"; then
		pass "smoke-console can wait for a root prompt"
	else
		fail "scripts/smoke-console.py cannot drive a root console"
	fi

	if grep -q 'check-fast-startup.sh' "$repo/Makefile"; then
		pass "make check runs this gate"
	else
		fail "the Makefile does not reference scripts/check-fast-startup.sh"
	fi

	# Exercise the initrd generator on fixtures: it must generate the resume
	# service drop-ins from resume.conf when the kernel command line has no
	# resume=, and stay out of the way when it does or when nothing is set.
	gen=$repo/config/includes.chroot/usr/lib/dracut/modules.d/90celestial-resume/celestial-hibernate-resume-generator
	if [ -f "$gen" ]; then
		gtmp=$(mktemp -d)
		printf 'x\n' >"$gtmp/initrd-release"
		printf 'RESUME=UUID=11111111-2222-3333-4444-555555555555\nRESUME_OFFSET=4242\n' >"$gtmp/resume.conf"
		printf 'root=UUID=root ro quiet\n' >"$gtmp/cmdline"
		if CELESTIAL_RESUME_INITRD_RELEASE="$gtmp/initrd-release" \
			CELESTIAL_RESUME_CMDLINE="$gtmp/cmdline" \
			CELESTIAL_RESUME_CONF="$gtmp/resume.conf" \
			sh "$gen" "$gtmp/out" &&
			grep -q 'resume /dev/disk/by-uuid/11111111-2222-3333-4444-555555555555 4242' \
				"$gtmp/out/systemd-hibernate-resume.service.d/90-celestial-resume.conf" &&
			grep -qx 'Before=plymouth-start.service' \
				"$gtmp/out/systemd-hibernate-resume.service.d/90-celestial-resume.conf" &&
			[ -L "$gtmp/out/sysinit.target.wants/systemd-hibernate-resume.service" ]; then
			pass "the initrd resume generator writes the explicit resume device and offset before Plymouth"
		else
			fail "the initrd resume generator did not write the resume service drop-in from resume.conf"
		fi
		printf 'root=UUID=root ro resume=UUID=other resume_offset=1\n' >"$gtmp/cmdline"
		if CELESTIAL_RESUME_INITRD_RELEASE="$gtmp/initrd-release" \
			CELESTIAL_RESUME_CMDLINE="$gtmp/cmdline" \
			CELESTIAL_RESUME_CONF="$gtmp/resume.conf" \
			sh "$gen" "$gtmp/out2" && [ ! -e "$gtmp/out2/systemd-hibernate-resume.service.d/90-celestial-resume.conf" ]; then
			pass "the initrd resume generator leaves a kernel cmdline resume= to systemd"
		else
			fail "the initrd resume generator conflicts with a resume= on the kernel command line"
		fi
		rm -rf "$gtmp"
	else
		fail "the initrd resume generator is missing"
	fi
}

case ${1:-} in
'')
	BASE=$(cd "$(dirname "$0")/.." && pwd)/config/includes.chroot
	[ -d "$BASE" ] || die "no config/includes.chroot in $(cd "$(dirname "$0")/.." && pwd)"
	check_repo
	check_tree "$BASE"
	;;
*)
	SQUASHFS=$1
	[ -f "$SQUASHFS" ] || die "no squashfs at '$SQUASHFS' (did the binary stage run?)"
	command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"
	TMP=$(mktemp -d)
	trap 'rm -rf "$TMP"' EXIT
	unsquashfs -d "$TMP/root" "$SQUASHFS" \
		usr/local/bin/celestial-fast-startup \
		usr/local/sbin/celestial-initramfs etc \
		usr/share/applications usr/lib/systemd/system-sleep \
		usr/lib/dracut/modules.d/90celestial-resume \
		var/lib/celestial >/dev/null 2>&1 ||
		die "cannot extract the fast-startup files from $SQUASHFS"
	check_tree "$TMP/root"
	;;
esac

echo
if [ "$FAILS" -eq 0 ]; then
	echo "check-fast-startup: OK"
	exit 0
fi
echo "check-fast-startup: FAILED ($FAILS check(s))"
exit 1
