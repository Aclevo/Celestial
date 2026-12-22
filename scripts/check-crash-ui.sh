#!/bin/bash
# Assert that the Celestial crash screen and crash report window are wired.
#
# Two modes:
#
#   scripts/check-crash-ui.sh                          # the source tree
#   scripts/check-crash-ui.sh path/filesystem.squashfs  # the sealed rootfs
#
# Source mode needs no build, so the screen, units, reader and desktop entries
# can be checked on every edit. The squashfs mode is a build gate: it runs the
# same assertions against what the ISO actually carries.
#
# usage: scripts/check-crash-ui.sh [path/to/filesystem.squashfs]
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

check_data() {
	if ! exists "$1"; then
		fail "$1 is missing"
	elif is_exec "$1"; then
		fail "$1 is executable"
	else
		pass "$1 is installed"
	fi
}

link_target() {
	if [ -n "$SQUASHFS" ]; then
		unsquashfs -ll "$SQUASHFS" "${1#/}" 2>/dev/null |
			sed -n 's/.* -> //p' | head -1
	else
		readlink "$TREE$1" 2>/dev/null
	fi
}

echo "check-crash-ui: ${SQUASHFS:-the source tree}"

# ---- the files ------------------------------------------------------------
for f in /usr/local/bin/celestial-crash-screen \
	/usr/local/bin/celestial-crash-monitor \
	/usr/local/bin/celestial-crash-report \
	/usr/local/libexec/celestial-crash-screen-start \
	/usr/local/sbin/celestial-crash-setup \
	/etc/kernel/postinst.d/zz-celestial-crash \
	/etc/kernel/postrm.d/zz-celestial-crash \
	/usr/lib/celestial/crash/crash-screen; do
	check_exec "$f"
done
for f in /usr/local/lib/celestial/crash_reports.py \
	/etc/celestial/crash-screen.conf \
	/etc/systemd/system/celestial-crash-screen@.service \
	/etc/systemd/system/celestial-crash-monitor.service \
	/etc/systemd/system/sddm.service.d/60-celestial-crash.conf \
	/etc/xdg/autostart/celestial-crash-report.desktop \
	/usr/share/applications/celestial-crash-report.desktop \
	/usr/share/celestial/crash/Celestial.png; do
	check_data "$f"
done

for link in \
	/etc/systemd/system/emergency.target.wants/celestial-crash-screen@emergency.service \
	/etc/systemd/system/rescue.target.wants/celestial-crash-screen@rescue.service; do
	target=$(link_target "$link")
	[ "$target" = "/etc/systemd/system/celestial-crash-screen@.service" ] &&
		pass "$(basename "$link") is enabled" ||
		fail "$link is missing or has target '$target'"
done
link=/etc/systemd/system/multi-user.target.wants/celestial-crash-monitor.service
target=$(link_target "$link")
[ "$target" = "/etc/systemd/system/celestial-crash-monitor.service" ] &&
	pass "the critical-unit monitor is enabled" ||
	fail "$link is missing or has target '$target'"

# ---- the scripts compile --------------------------------------------------
tmp=$(mktemp -d)
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

for f in /usr/local/bin/celestial-crash-screen \
	/usr/local/bin/celestial-crash-monitor \
	/usr/local/bin/celestial-crash-report; do
	cat_of "$f" >"$tmp/$(basename "$f")"
	if python3 -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
		"$tmp/$(basename "$f")" "$tmp/out.pyc" 2>/dev/null; then
		pass "$(basename "$f") compiles"
	else
		fail "$(basename "$f") does not compile"
	fi
done
cat_of /usr/local/lib/celestial/crash_reports.py >"$tmp/crash_reports.py"
if python3 -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$tmp/crash_reports.py" "$tmp/mod.pyc" 2>/dev/null; then
	pass "crash_reports.py compiles"
else
	fail "crash_reports.py does not compile"
fi
cat_of /usr/local/libexec/celestial-crash-screen-start >"$tmp/start"
if sh -n "$tmp/start" 2>/dev/null; then
	pass "celestial-crash-screen-start parses"
else
	fail "celestial-crash-screen-start has a syntax error"
fi

# ---- the crash screen -----------------------------------------------------
ui=$(cat_of /usr/local/bin/celestial-crash-screen)
for needle in 'Celestial ran into a problem' '/dev/fb0' 'libqrencode' \
	'Show details' 'Restart now' 'Close screen' 'KDSETMODE' \
	'/var/log/celestial-crash' '--render-to' 'STOP CODE' 'Scan for help' \
	'Restart options' 'Restart userspace' 'Restart kernel' 'Full restart' \
	'/usr/libexec/celestial-restart-helper' '--options-view' \
	'render_options' 'run_restart_option'; do
	if printf '%s' "$ui" | grep -Fq -- "$needle"; then
		pass "the screen handles '$needle'"
	else
		fail "the screen does not handle '$needle'"
	fi
done
if printf '%s' "$ui" | grep -q 'save_report'; then
	pass "the screen saves crash reports"
else
	fail "the screen does not save crash reports"
fi

# ---- the kernel panic crash screen ----------------------------------------
# The SysRq kernel crash screen must show the same screen as the userspace
# Crash Screen Command (celestial-crash-screen): same palette, wording, stop
# code, keys, details page and options page.
ksrc=$REPO_ROOT/config/crash-screen/crash-screen.c
for needle in 'Celestial ran into a problem' 'The kernel stopped with a panic.' \
	'STOP CODE' 'Show details' 'Restart options' 'Restart now' \
	'Esc", "Restart now' 'Scan for help' 'Saved locally.' 'Nothing is uploaded.' \
	'Crash details' 'Restart userspace (Soft Reboot Low)' \
	'Restart kernel (Soft Reboot High)' 'Full restart' 'Power off' \
	'KERNEL_PANIC' 'VIEW_OPTIONS' 'handle_key' 'restart_option_title' \
	'is not available from the kernel crash screen' 'help_url_stop' \
	'COL_BG = {20, 24, 29}' 'COL_BLUE = {64, 64, 217}' \
	'COL_YELLOW = {242, 212, 76}'; do
	if grep -Fq -- "$needle" "$ksrc" 2>/dev/null; then
		pass "the kernel crash screen source handles '$needle'"
	else
		fail "the kernel crash screen source does not handle '$needle'"
	fi
done
if [ -n "$SQUASHFS" ]; then
	kstrings=$(unsquashfs -cat "$SQUASHFS" usr/lib/celestial/crash/crash-screen 2>/dev/null | strings)
else
	kstrings=$(strings "$TREE/usr/lib/celestial/crash/crash-screen" 2>/dev/null)
fi
for needle in 'Celestial ran into a problem' 'The kernel stopped with a panic.' \
	'STOP CODE' 'Show details' 'Restart options' 'Restart now' \
	'Scan for help' 'Saved locally.' 'Nothing is uploaded.' \
	'Crash details' 'Restart userspace (Soft Reboot Low)' \
	'Restart kernel (Soft Reboot High)' 'Full restart' 'Power off' \
	'KERNEL_PANIC' 'is not available from the kernel crash screen'; do
	if printf '%s' "$kstrings" | grep -Fq -- "$needle"; then
		pass "the kernel crash screen binary carries '$needle'"
	else
		fail "the kernel crash screen binary does not carry '$needle'"
	fi
done
# Both crash screens share the same wording and palette.
for needle in 'Celestial ran into a problem' 'STOP CODE' 'Show details' \
	'Restart options' 'Restart now' 'Scan for help' \
	'Saved locally.' 'Nothing is uploaded.' 'Crash details' \
	'Restart userspace (Soft Reboot Low)' \
	'Restart kernel (Soft Reboot High)' 'Full restart'; do
	if printf '%s' "$ui" | grep -Fq -- "$needle" &&
	   printf '%s' "$kstrings" | grep -Fq -- "$needle"; then
		pass "both crash screens show '$needle'"
	else
		fail "the userspace and kernel crash screens differ on '$needle'"
	fi
done
if printf '%s' "$ui" | grep -Fq 'BG = (20, 24, 29)' &&
   grep -Fq 'COL_BG = {20, 24, 29}' "$ksrc" 2>/dev/null &&
   printf '%s' "$ui" | grep -Fq 'BLUE = (64, 64, 217)' &&
   grep -Fq 'COL_BLUE = {64, 64, 217}' "$ksrc" 2>/dev/null; then
	pass "both crash screens use the same dark palette"
else
	fail "the userspace and kernel crash screens use different palettes"
fi
if printf '%s' "$kstrings" | grep -Fq 'KERNEL_PANIC' &&
   printf '%s' "$ui" | grep -Fq 'KERNEL_PANIC'; then
	pass "both crash screens use the KERNEL_PANIC stop code"
else
	fail "the crash screens do not share the KERNEL_PANIC stop code"
fi
if printf '%s' "$kstrings" | grep -Fq 'O: restart options'; then
	fail "the kernel crash screen still uses the old blue-screen hint"
else
	pass "the kernel crash screen no longer uses the old blue-screen hint"
fi

# ---- the report reader and window ----------------------------------------
report=$(cat_of /usr/local/bin/celestial-crash-report)
for needle in 'Celestial crashed at' 'View details' 'Dismiss' \
	'/var/log/celestial-crash' 'celestial-crash-reports.json'; do
	if printf '%s' "$report" | grep -Fq -- "$needle"; then
		pass "the report window handles '$needle'"
	else
		fail "the report window does not handle '$needle'"
	fi
done

# Reader self-test: meta beside a .log, .log.meta, missing meta, JSON meta,
# and a non-log file with meta. Seen state stays inside a temporary directory.
if PYTHONPATH="$tmp" XDG_STATE_HOME="$tmp/state" python3 - "$tmp/reports" <<'PY'
import os
import sys

import crash_reports as cr

root = sys.argv[1]
os.makedirs(root)
with open(os.path.join(root, "alpha.log"), "w") as f:
    f.write("panic details\n")
with open(os.path.join(root, "alpha.meta"), "w") as f:
    f.write("timestamp=2026-12-16T10:00:00Z\nstop_code=KERNEL_PANIC\nkernel=6.12.0\n")
with open(os.path.join(root, "beta.log"), "w") as f:
    f.write("second crash\n")
with open(os.path.join(root, "beta.log.meta"), "w") as f:
    f.write("time: 2026-12-15 09:00:00\nstop code: DISPLAY_MANAGER_FAILED\nkernel version: 6.12.0\n")
with open(os.path.join(root, "gamma.log"), "w") as f:
    f.write("no meta here\n")
with open(os.path.join(root, "delta.bin"), "w") as f:
    f.write("binary-ish\n")
with open(os.path.join(root, "delta.meta"), "w") as f:
    f.write('{"timestamp": "2026-12-14T08:00:00Z", "stop_code": "UNIT_FAILED", "kernel": "6.12.0"}\n')
with open(os.path.join(root, "epsilon.log"), "w") as f:
    f.write("json meta\n")
with open(os.path.join(root, "epsilon.json"), "w") as f:
    f.write('{"timestamp": "2026-12-13T07:00:00Z", "stop_code": "BOOT_FAILURE", "kernel": "6.12.0"}\n')
with open(os.path.join(root, "zeta.log"), "w") as f:
    f.write("Format: 1\nTimestamp: 2026-12-12T06:00:00Z\n"
            "Stop-Code: KERNEL_PANIC\nKernel: 6.12.118+deb13-amd64\n"
            "Task: tee\nPanic-Reason: sysrq triggered crash\n"
            "Hostname: celestial\n--- dmesg ---\n")

reports = cr.discover_reports(root)
codes = {r["name"]: r["stop_code"] for r in reports}
assert codes.get("alpha.log") == "KERNEL_PANIC", codes
assert codes.get("beta.log") == "DISPLAY_MANAGER_FAILED", codes
assert codes.get("gamma.log") == "UNKNOWN", codes
assert codes.get("delta.bin") == "UNIT_FAILED", codes
assert codes.get("epsilon.log") == "BOOT_FAILURE", codes
assert codes.get("zeta.log") == "KERNEL_PANIC", codes
zeta = [r for r in reports if r["name"] == "zeta.log"][0]
assert zeta["reason"] == "sysrq triggered crash", zeta
assert len(reports) == 6, [r["name"] for r in reports]
first = reports[0]
assert not cr.is_seen(first)
cr.mark_seen(first)
assert cr.is_seen(first)
assert not cr.is_seen([r for r in cr.discover_reports(root)
                       if r["name"] != first["name"]][0])
print("reader self-test ok")
PY
then
	pass "the report reader handles meta, .log.meta, JSON, missing meta and seen state"
else
	fail "the report reader self-test failed"
fi

# ---- the units and config -------------------------------------------------
unit=$(cat_of /etc/systemd/system/celestial-crash-screen@.service)
printf '%s' "$unit" | grep -q 'Type=simple' &&
	pass "the crash screen unit is a simple service" ||
	fail "the crash screen unit is not Type=simple"
printf '%s' "$unit" | grep -qx 'DefaultDependencies=no' &&
	pass "the crash screen unit survives the emergency.target isolate" ||
	fail "the crash screen unit needs DefaultDependencies=no"
printf '%s' "$unit" | grep -q 'ExecStart=/usr/local/libexec/celestial-crash-screen-start --save-report --vt 2 --unit %i' &&
	pass "the crash screen unit runs the wrapper on VT 2" ||
	fail "the crash screen unit has no expected ExecStart"
printf '%s' "$unit" | grep -q 'Conflicts=getty@tty2.service' &&
	pass "the crash screen unit takes VT 2 from getty" ||
	fail "the crash screen unit does not conflict with getty@tty2"
printf '%s' "$unit" | grep -q 'Conflicts=sddm.service' &&
	pass "the crash screen unit stops sddm before taking the framebuffer" ||
	fail "the crash screen unit does not conflict with sddm"
printf '%s' "$unit" | grep -Eq '^After=.*sddm\.service' &&
	pass "the crash screen unit waits for sddm to stop" ||
	fail "the crash screen unit does not order after sddm"
monitor=$(cat_of /etc/systemd/system/celestial-crash-monitor.service)
printf '%s' "$monitor" | grep -q 'ExecStart=/usr/local/bin/celestial-crash-monitor' &&
	pass "the monitor unit runs celestial-crash-monitor" ||
	fail "the monitor unit has no expected ExecStart"
dropin=$(cat_of /etc/systemd/system/sddm.service.d/60-celestial-crash.conf)
printf '%s' "$dropin" | grep -qx 'OnFailure=celestial-crash-screen@sddm.service' &&
	pass "a failed sddm starts the crash screen" ||
	fail "the sddm drop-in has no crash OnFailure"
# The crash preload keeps a saved initrd in /var/cache/celestial/crash and
# checks its key at boot; install, initramfs rebuild and kernel postinst hooks
# refresh it. A missing or stale image is rebuilt at boot.
setup=$(cat_of /usr/local/sbin/celestial-crash-setup)
for needle in 'build-saved' '/var/cache/celestial/crash' 'cache_key' \
	'missing or stale; building at boot' 'kexec -c -p' 'sha256sum'; do
	printf '%s' "$setup" | grep -Fq -- "$needle" &&
		pass "celestial-crash-setup handles '$needle'" ||
		fail "celestial-crash-setup does not handle '$needle'"
done
initramfs=$(cat_of /usr/local/sbin/celestial-initramfs)
printf '%s' "$initramfs" | grep -Fq 'build-saved' &&
	pass "celestial-initramfs refreshes the saved crash initrd" ||
	fail "celestial-initramfs does not refresh the saved crash initrd"
conf=$(cat_of /etc/celestial/crash-screen.conf)
printf '%s' "$conf" | grep -q '^HELP_URL=' &&
	pass "the crash screen config has HELP_URL" ||
	fail "the crash screen config has no HELP_URL"
printf '%s' "$conf" | grep -q '^CRITICAL_UNITS=' &&
	pass "the crash screen config has CRITICAL_UNITS" ||
	fail "the crash screen config has no CRITICAL_UNITS"
start=$(cat_of /usr/local/libexec/celestial-crash-screen-start)
for needle in '/dev/fb0' 'xinit' 'celestial-crash-screen' 'evdev'; do
	printf '%s' "$start" | grep -Fq -- "$needle" &&
		pass "the screen wrapper handles '$needle'" ||
		fail "the screen wrapper does not handle '$needle'"
done
autostart=$(cat_of /etc/xdg/autostart/celestial-crash-report.desktop)
printf '%s' "$autostart" | grep -q 'Exec=/usr/local/bin/celestial-crash-report --check' &&
	pass "the report window runs from Plasma autostart" ||
	fail "the crash report autostart entry is wrong"
printf '%s' "$autostart" | grep -q 'OnlyShowIn=KDE;' &&
	pass "the report autostart runs in Plasma" ||
	fail "the report autostart is not limited to KDE"
launcher=$(cat_of /usr/share/applications/celestial-crash-report.desktop)
printf '%s' "$launcher" | grep -q 'Exec=/usr/local/bin/celestial-crash-report --viewer' &&
	pass "the Crash Reports launcher opens the viewer" ||
	fail "the Crash Reports launcher is wrong"

# ---- the package ----------------------------------------------------------
if [ -n "$SQUASHFS" ]; then
	cat_of /var/lib/dpkg/status | grep -qx 'Package: python3-pil' &&
		pass "python3-pil is installed in the image" ||
		fail "python3-pil is not installed in the image"
else
	grep -qx 'python3-pil' "$REPO_ROOT/config/package-lists/calamares.list.chroot" &&
		pass "the package list names python3-pil" ||
		fail "the package list does not name python3-pil"
fi

echo
if [ "$FAILS" = 0 ]; then
	echo "check-crash-ui: OK"
	exit 0
fi
echo "check-crash-ui: FAILED ($FAILS check(s))"
exit 1
