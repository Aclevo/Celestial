#!/bin/bash
# Assert that Celestial Recovery is wired correctly.
#
# Two modes:
#
#   scripts/check-recovery-mode.sh                          # the source tree
#   scripts/check-recovery-mode.sh path/filesystem.squashfs  # the sealed rootfs
#
# Source mode needs no build, so the screen, its helpers, its units and the
# boot entries can be checked on every edit. The squashfs mode is a build gate:
# it runs the same assertions against what the ISO actually carries.
#
# usage: scripts/check-recovery-mode.sh [path/to/filesystem.squashfs]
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

mode_of() { # mode_of /usr/local/bin/celestial-recovery -> symbolic mode
	if [ -n "$SQUASHFS" ]; then
		# A symlink's listing ends in "path -> target", so the path is not
		# the last field. Match every field.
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

echo "check-recovery-mode: ${SQUASHFS:-the source tree}"

# ---- the files ------------------------------------------------------------
for f in /usr/local/bin/celestial-recovery \
	/usr/local/bin/celestial-health-report \
	/usr/local/sbin/celestial-initramfs \
	/usr/local/sbin/celestial-recovery-target \
	/usr/local/sbin/celestial-recovery-repair \
	/usr/local/sbin/celestial-recovery-hardware \
	/usr/local/sbin/celestial-snapshot-rollback \
	/usr/local/sbin/celestial-iso-update \
	/usr/local/sbin/celestial-refresh \
	/etc/calamares/scripts/celestial-recovery-install.sh \
	/etc/calamares/scripts/celestial-install-complete.sh \
	/etc/grub.d/42_celestial_recovery; do
	check_exec "$f"
done
# A unit file is data, not a program: it must be there, and not executable.
exists /etc/systemd/system/celestial-recovery.service &&
	! is_exec /etc/systemd/system/celestial-recovery.service &&
	pass "the recovery unit is installed and not executable" ||
	fail "the recovery unit is missing or executable"
exists /etc/systemd/system/sddm.service.d/50-celestial-recovery.conf &&
	pass "the sddm drop-in is installed" ||
	fail "etc/systemd/system/sddm.service.d/50-celestial-recovery.conf is missing"
exists /etc/systemd/system/multi-user.target.wants/celestial-recovery.service &&
	pass "celestial-recovery.service is enabled" ||
	fail "celestial-recovery.service is not in multi-user.target.wants"

# ---- the screen -----------------------------------------------------------
ui=$(cat_of /usr/local/bin/celestial-recovery)
if printf '%s' "$ui" | grep -q "gi.require_version('Vte', '2.91')"; then
	if printf '%s' "$ui" | grep -q 'pkg_is_installed\|Vte is not installed'; then
		pass "the screen uses Vte and says so when it is missing"
	else
		pass "the screen uses Vte"
	fi
else
	fail "the screen does not use Vte"
fi
printf '%s' "$ui" | grep -Fq 'Vte.PtyFlags.DEFAULT' &&
	pass "the terminal spawn asks VTE for a pty" ||
	fail "the terminal spawn does not use Vte.PtyFlags.DEFAULT"
printf '%s' "$ui" | grep -Fq 'Gio.Cancellable()' &&
	pass "the terminal spawn passes a cancellable" ||
	fail "the terminal spawn has no Gio.Cancellable"
if printf '%s' "$ui" | grep -Fq 'spawn_async(None'; then
	fail "the terminal uses the old spawn_async signature"
else
	pass "the terminal uses the VTE 0.80 spawn_async signature"
fi
printf '%s' "$ui" | grep -Fq 'set_mouse_autohide(False)' &&
	pass "the terminal keeps the pointer visible" ||
	fail "the terminal can hide the pointer"
for needle in \
	'gtk-cursor-theme-name' 'left_ptr' 'xset' 'noblank' "'-dpms'"; do
	printf '%s' "$ui" | grep -Fq -- "$needle" &&
		pass "the screen keeps the cursor visible ($needle)" ||
		fail "the screen does not handle '$needle'"
done
tmp=$(mktemp -d /var/tmp/check-recovery-mode.XXXXXX)
printf '%s' "$ui" >"$tmp/celestial-recovery"
if python3 -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$tmp/celestial-recovery" "$tmp/ui.pyc" 2>/dev/null; then
	pass "the screen compiles"
else
	fail "the screen does not compile"
fi
# Drive installer_done without a display: stub gi so the screen module loads,
# then check the cancelled path (Calamares exits 0 without the marker), the
# finished path (exit 0 with the marker) and the failed path.
if python3 - "$tmp/celestial-recovery" "$tmp/install-complete" \
	<<'PY' 2>"$tmp/installer-test.err"
import importlib.machinery
import importlib.util
import os
import sys
import types

gi = types.ModuleType('gi')
gi.require_version = lambda *a, **k: None
repo = types.ModuleType('gi.repository')

class Stub:
    def __getattr__(self, name):
        return Stub()
    def __call__(self, *a, **k):
        return Stub()

for name in ('Gtk', 'Gdk', 'Gio', 'GLib', 'Pango', 'Vte'):
    setattr(repo, name, Stub())
gi.repository = repo
sys.modules['gi'] = gi
sys.modules['gi.repository'] = repo

screen_path, marker = sys.argv[1], sys.argv[2]
loader = importlib.machinery.SourceFileLoader('celestial_recovery', screen_path)
spec = importlib.util.spec_from_loader('celestial_recovery', loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
mod.INSTALL_COMPLETE = marker

class Widget:
    def __init__(self):
        self.text = ''
        self.label = ''
        self.visible = True
    def set_text(self, text):
        self.text = text
    def set_label(self, label):
        self.label = label
    def set_visible(self, visible):
        self.visible = visible

class Buffer:
    def set_text(self, text):
        self.text = text

class View:
    def get_buffer(self):
        return Buffer()

class Fake:
    def __init__(self):
        self.lines = []
        self.prog_title = Widget()
        self.prog_status = Widget()
        self.prog_btn = Widget()
        self.prog_view = View()
        self.page = None
        self.reboot_after = False
        self.prog_back_page = 'trouble'
    def append(self, line):
        self.lines.append(line)
        return False
    def show(self, name):
        self.page = name
    def installer_worker(self):
        pass

# Cancelled: Calamares exits 0 with no install-complete marker.
if os.path.exists(marker):
    os.unlink(marker)
f = Fake()
mod.Recovery.installer_done(f, 0)
assert f.reboot_after is False, f.reboot_after
assert f.prog_btn.label == 'Back to Recovery Options', f.prog_btn.label
assert f.prog_back_page == 'home', f.prog_back_page
assert 'cancel' in f.prog_status.text.lower(), f.prog_status.text
assert 'reboot' not in f.prog_status.text.lower(), f.prog_status.text
assert f.prog_btn.visible is True
mod.Recovery.progress_clicked(f)
assert f.page == 'home', f.page

# Finished: exit 0 plus the marker shows success and offers a reboot.
with open(marker, 'w') as handle:
    handle.write('test\n')
f = Fake()
mod.Recovery.installer_done(f, 0)
assert f.reboot_after is True, f.reboot_after
assert f.prog_btn.label == 'Reboot now', f.prog_btn.label
assert 'cancel' not in f.prog_status.text.lower(), f.prog_status.text

# Non-zero status is a failure, even with a stale marker.
f = Fake()
mod.Recovery.installer_done(f, 1)
assert f.reboot_after is False, f.reboot_after
assert f.prog_btn.label == 'Back to Recovery Options', f.prog_btn.label
assert f.prog_back_page == 'home', f.prog_back_page
assert 'fail' in f.prog_status.text.lower(), f.prog_status.text
mod.Recovery.progress_clicked(f)
assert f.page == 'home', f.page

# Starting the installer clears a stale marker before Calamares runs.
class NoThread:
    def __init__(self, *a, **k):
        pass
    def start(self):
        pass
mod.threading.Thread = NoThread
with open(marker, 'w') as handle:
    handle.write('stale\n')
f = Fake()
mod.Recovery.start_installer(f)
assert not os.path.exists(marker)
assert f.page == 'progress'
assert f.busy is True
mod.Recovery.installer_done(f, 1)
assert f.busy is False
PY
then
	pass "the reinstall cancelled path returns to Recovery Options without a reboot"
else
	fail "the reinstall cancelled path is not handled"
	cat "$tmp/installer-test.err" 2>/dev/null
fi
# Drive Refresh Celestial without a display: the plan parser, the refusal on a
# bad layout, the confirmation text, and the cancelled/failed return path.
if python3 - "$tmp/celestial-recovery" <<'PY' 2>"$tmp/refresh-test.err"
import importlib.machinery
import importlib.util
import sys
import types

gi = types.ModuleType('gi')
gi.require_version = lambda *a, **k: None
repo = types.ModuleType('gi.repository')

class Stub:
    def __getattr__(self, name):
        return Stub()
    def __call__(self, *a, **k):
        return Stub()

for name in ('Gtk', 'Gdk', 'Gio', 'GLib', 'Pango', 'Vte'):
    setattr(repo, name, Stub())
gi.repository = repo
sys.modules['gi'] = gi
sys.modules['gi.repository'] = repo

loader = importlib.machinery.SourceFileLoader('rec', sys.argv[1])
spec = importlib.util.spec_from_loader('rec', loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

class Widget:
    def __init__(self):
        self.text = ''
        self.label = ''
        self.visible = True
    def set_text(self, text):
        self.text = text
    def set_label(self, label):
        self.label = label
    def set_visible(self, visible):
        self.visible = visible

class Buffer:
    def set_text(self, text):
        self.text = text

class View:
    def get_buffer(self):
        return Buffer()

class Fake:
    def __init__(self):
        self.busy = False
        self.target = {'TARGET': '/dev/sda1', 'DISK': '/dev/sda'}
        self.dlg = None
        self.lines = []
        self.prog_title = Widget()
        self.prog_status = Widget()
        self.prog_btn = Widget()
        self.prog_view = View()
        self.page = None
        self.reboot_after = False
        self.prog_back_page = 'trouble'
        self.task_title = ''
        self._task_cancelled = False
    def need_one_target(self):
        return True
    def append(self, line):
        self.lines.append(line)
        return False
    def show(self, name):
        self.page = name
    def discover_worker(self):
        pass
    def run_worker(self, argv, success, reboot):
        pass
    def show_dialog(self, title, body, yes, cb, back='Cancel'):
        self.dlg = (title, body, yes, cb, back)
    def do_refresh(self):
        self.page = 'refresh-start'

# Refusal on a missing or different layout: no yes button, nothing changed.
f = Fake()
mod.child_proc = lambda argv, timeout=0: 'STATUS=error\nMESSAGE=there is no separate @home subvolume\n'
mod.Recovery.confirm_refresh(f)
assert f.dlg[0] == 'Refresh Celestial cannot run', f.dlg[0]
assert 'no separate @home' in f.dlg[1] and 'Nothing was changed' in f.dlg[1], f.dlg[1]
assert f.dlg[2] is None, f.dlg[2]

# A valid plan shows what stays and what is replaced, then asks one yes.
plan = ('STATUS=ok\nTARGET=/dev/sda1\nDISK=/dev/sda\nOLD_VERSION=5.2.1\n'
        'NEW_VERSION=5.2.2\nUSERS=celestial,other\nHOMES=celestial,other,orphan\n'
        'ORPHANS=orphan\nMISSING_HOMES=\nSNAPSHOTS=3\nSNAPSHOT_NEXT=4\n'
        'MISSING_SUBVOLUMES=\nEND\n')
f = Fake()
mod.child_proc = lambda argv, timeout=0: plan
mod.Recovery.confirm_refresh(f)
title, body, yes, cb, back = f.dlg
assert title == 'Refresh Celestial 5.2.2?', title
assert 'Kept:' in body and 'Replaced:' in body, body
assert '@home' in body and 'celestial, other' in body, body
assert 'orphan' in body and '#4' in body, body
assert 'not changed' in body, body
assert yes == 'Yes, refresh Celestial', yes
assert cb == f.do_refresh, cb

# Cancelled refresh returns to Recovery Options without a reboot.
class NoThread:
    def __init__(self, *a, **k):
        pass
    def start(self):
        pass
mod.threading.Thread = NoThread
f = Fake()
f.task_title = 'Refreshing Celestial'
mod.Recovery.task_done(f, 130, 'done', True)
assert f.prog_title.text == 'Refresh cancelled', f.prog_title.text
assert f.prog_back_page == 'home', f.prog_back_page
assert f.prog_btn.label == 'Back to Recovery Options', f.prog_btn.label
assert f.reboot_after is False, f.reboot_after
assert 'Nothing was changed' in f.prog_status.text, f.prog_status.text
mod.Recovery.progress_clicked(f)
assert f.page == 'home', f.page

# A failed refresh also offers Back to Recovery Options, not a reboot.
f = Fake()
f.task_title = 'Refreshing Celestial'
mod.Recovery.task_done(f, 1, 'done', True)
assert f.prog_title.text == 'Refresh failed', f.prog_title.text
assert f.prog_btn.label == 'Back to Recovery Options', f.prog_btn.label
assert f.prog_back_page == 'home', f.prog_back_page
assert f.reboot_after is False, f.reboot_after

# run_task starts on the progress page and remembers the home back page.
f = Fake()
mod.Recovery.run_task(f, 'Refreshing Celestial', ['/bin/true'], 'ok',
                      reboot=True, back_page='home')
assert f.page == 'progress', f.page
assert f.prog_back_page == 'home', f.prog_back_page
assert f._task_cancelled is False, f._task_cancelled
PY
then
	pass "Refresh Celestial plan, refusal and cancel paths are handled"
else
	fail "Refresh Celestial screen flow is not handled"
	cat "$tmp/refresh-test.err" 2>/dev/null
fi
# Drive key handling and the busy guards without a display: an empty key
# name used to crash on the numeric shortcut test, and Escape could hide a
# running task while its helper kept writing to the disk.
if python3 - "$tmp/celestial-recovery" <<'PY' 2>"$tmp/keys-test.err"
import importlib.machinery
import importlib.util
import sys
import types

gi = types.ModuleType('gi')
gi.require_version = lambda *a, **k: None
repo = types.ModuleType('gi.repository')

class Stub:
    def __getattr__(self, name):
        return Stub()
    def __call__(self, *a, **k):
        return Stub()

for name in ('Gtk', 'Gdk', 'Gio', 'GLib', 'Pango', 'Vte'):
    setattr(repo, name, Stub())
gi.repository = repo
sys.modules['gi'] = gi
sys.modules['gi.repository'] = repo

loader = importlib.machinery.SourceFileLoader('rec', sys.argv[1])
spec = importlib.util.spec_from_loader('rec', loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
mod.Gdk.keyval_name = lambda v: v or ''

class Event:
    def __init__(self, keyval):
        self.keyval = keyval

class Stack:
    def __init__(self, page):
        self.page = page
    def get_visible_child_name(self):
        return self.page

class Fake:
    def __init__(self, page='home'):
        self.page = page
        self.stack = Stack(page)
        self.busy = False
        self.tiles = []
        self.powered = []
        self.progs = []
        self.reboot_after = False
        self.prog_back_page = 'trouble'
    def show(self, name):
        self.page = name
        self.stack.page = name
    def on_tile(self, btn, key):
        self.tiles.append(key)
    def power(self, what):
        self.powered.append(what)

# Empty key names are not numeric shortcuts and must not raise.
f = Fake('home')
assert mod.Recovery.on_key(f, None, Event('')) is False
assert f.tiles == [], f.tiles
f = Fake('trouble')
assert mod.Recovery.on_key(f, None, Event('')) is False
assert f.tiles == [], f.tiles
# Valid number keys still choose the tile.
f = Fake('home')
assert mod.Recovery.on_key(f, None, Event('2')) is True
assert f.tiles == ['device'], f.tiles
f = Fake('trouble')
assert mod.Recovery.on_key(f, None, Event('9')) is True
assert f.tiles == ['health'], f.tiles

# Escape and all other keys are ignored while a task runs.
f = Fake('progress')
f.busy = True
for key in ('Escape', '1', 'r', ''):
    assert mod.Recovery.on_key(f, None, Event(key)) is True
    assert f.page == 'progress', (key, f.page)
assert f.tiles == []

# Restart and close are refused while a task runs.
calls = []
mod.child_proc = lambda argv, timeout=0: calls.append(argv) or ''
mod.Recovery.on_tile(f, None, 'restart')
assert f.powered == [], f.powered
f.powered = []
f.busy = False
mod.Recovery.on_tile(f, None, 'restart')
assert f.powered == ['reboot'], f.powered
f.busy = True
mod.Recovery.power(f, 'reboot')
assert calls == [], calls
assert mod.Recovery.on_close(f) is True
assert calls == [], calls
f.busy = False
assert mod.Recovery.on_close(f) is False
assert len(calls) == 1, calls

# The progress button does nothing while a task is still running.
f = Fake('progress')
f.busy = True
f.reboot_after = True
f.powered = []
mod.Recovery.progress_clicked(f)
assert f.powered == [], f.powered
assert f.page == 'progress', f.page
f.busy = False
mod.Recovery.progress_clicked(f)
assert f.powered == ['reboot'], f.powered
PY
then
	pass "keys, Escape and the buttons are blocked while a task runs"
else
	fail "keys or buttons while a task runs are not handled"
	cat "$tmp/keys-test.err" 2>/dev/null
fi
for helper in /usr/local/bin/celestial-health-report \
	/usr/local/sbin/celestial-recovery-target \
	/usr/local/sbin/celestial-recovery-repair \
	/usr/local/sbin/celestial-recovery-hardware \
	/usr/local/sbin/celestial-snapshot-rollback \
	/etc/calamares/scripts/celestial-recovery-install.sh \
	/etc/calamares/scripts/celestial-install-complete.sh \
	/etc/grub.d/42_celestial_recovery; do
	cat_of "$helper" >"$tmp/$(basename "$helper")"
	if sh -n "$tmp/$(basename "$helper")" 2>/dev/null; then
		pass "$(basename "$helper") parses"
	else
		fail "$(basename "$helper") has a syntax error"
	fi
done
cat_of /usr/local/sbin/celestial-iso-update >"$tmp/celestial-iso-update"
if python3 -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$tmp/celestial-iso-update" "$tmp/iso-update.pyc" 2>/dev/null; then
	pass "celestial-iso-update compiles"
else
	fail "celestial-iso-update does not compile"
fi
cat_of /usr/local/sbin/celestial-refresh >"$tmp/celestial-refresh"
if python3 -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$tmp/celestial-refresh" "$tmp/refresh.pyc" 2>/dev/null; then
	pass "celestial-refresh compiles"
else
	fail "celestial-refresh does not compile"
fi
repair=$(cat_of /usr/local/sbin/celestial-recovery-repair)
for needle in 'TMPDIR=/tmp' 'no kernel image under /boot' \
	'has no Linux kernel boot entry' 'no installed kernel matches /lib/modules'; do
	printf '%s' "$repair" | grep -Fq -- "$needle" &&
		pass "the repair helper handles '$needle'" ||
		fail "the repair helper does not handle '$needle'"
done
initramfs=$(cat_of /usr/local/sbin/celestial-initramfs)
printf '%s' "$initramfs" | grep -Fq 'export TMPDIR=/tmp' &&
	pass "the initramfs helper falls back from a missing TMPDIR" ||
	fail "the initramfs helper does not guard TMPDIR"
refresh=$(cat_of /usr/local/sbin/celestial-refresh)
for needle in \
	'@.refresh-new-' "'btrfs', 'subvolume', 'snapshot'" 'before refresh' \
	'SNAPSHOT_TAKEN=' 'REFRESH=cancelled' 'celestial-snapshot-rollback' \
	'CELESTIAL_BTRFS_DEV' 'build_fstab' 'merge_accounts' 'never mounted'; do
	printf '%s' "$refresh" | grep -Fq -- "$needle" &&
		pass "the refresh helper handles '$needle'" ||
		fail "the refresh helper does not handle '$needle'"
done
iso_update=$(cat_of /usr/local/sbin/celestial-iso-update)
for needle in 'live/50-celestial.squashfs' 'SNAPSHOT_TAKEN=' \
	'celestial-snapshot-rollback' 'DENY_PREFIXES' 'not applied'; do
	printf '%s' "$iso_update" | grep -Fq -- "$needle" &&
		pass "the ISO update helper handles '$needle'" ||
		fail "the ISO update helper does not handle '$needle'"
done
for needle in 'Continue' 'Use a device' 'Troubleshoot' 'Turn off' \
	'Memory test' 'Disk health (SMART)' 'System health' 'Crash reports' \
	'Update from ISO' 'Refresh Celestial' 'REFRESH_HELPER' \
	'confirm_refresh' 'do_refresh' 'HEALTH_HELPER' 'health_summary' \
	'health_loaded' '/var/log/celestial-crash/'; do
	if printf '%s' "$ui" | grep -Fq -- "$needle"; then
		pass "the screen has '$needle'"
	else
		fail "the screen has no '$needle'"
	fi
done
rm -rf "$tmp"

# ---- the units ------------------------------------------------------------
unit=$(cat_of /etc/systemd/system/celestial-recovery.service)
printf '%s' "$unit" | grep -qx 'ConditionKernelCommandLine=celestial.recovery=1' &&
	pass "the recovery unit starts only with celestial.recovery=1" ||
	fail "the recovery unit has no ConditionKernelCommandLine"
printf '%s' "$unit" | grep -q 'xinit /usr/local/bin/celestial-recovery' &&
	pass "the recovery unit starts the screen under xinit" ||
	fail "the recovery unit does not start the screen"
printf '%s' "$unit" | grep -q 'vt1 -nolisten tcp -s 0 -dpms' &&
	pass "the recovery unit disables X blanking and DPMS" ||
	fail "the recovery unit leaves X blanking or DPMS on"
printf '%s' "$unit" | grep -qx 'Environment=XCURSOR_THEME=Adwaita' &&
	pass "the recovery unit sets the cursor theme" ||
	fail "the recovery unit does not set XCURSOR_THEME"
printf '%s' "$unit" | grep -qx 'Environment=XCURSOR_SIZE=24' &&
	pass "the recovery unit sets the cursor size" ||
	fail "the recovery unit does not set XCURSOR_SIZE"
printf '%s' "$unit" | grep -q 'Conflicts=getty@tty1.service' &&
	pass "the recovery unit takes tty1 from the getty" ||
	fail "the recovery unit does not conflict with getty@tty1"
dropin=$(cat_of /etc/systemd/system/sddm.service.d/50-celestial-recovery.conf)
printf '%s' "$dropin" | grep -qx 'ConditionKernelCommandLine=!celestial.recovery=1' &&
	pass "the display manager is off in recovery mode" ||
	fail "the sddm drop-in does not skip the display manager"

# ---- the packages ---------------------------------------------------------
if [ -n "$SQUASHFS" ]; then
	cat_of /var/lib/dpkg/status | grep -qx 'Package: gir1.2-vte-2.91' &&
		pass "gir1.2-vte-2.91 is installed" ||
		fail "gir1.2-vte-2.91 is not installed in the image"
else
	grep -qx 'gir1.2-vte-2.91' \
		"$REPO_ROOT/config/package-lists/calamares.list.chroot" &&
		pass "the Calamares package list names gir1.2-vte-2.91" ||
		fail "the Calamares package list does not name gir1.2-vte-2.91"
fi

# ---- the disk safety rules ------------------------------------------------
target=$(cat_of /usr/local/sbin/celestial-recovery-target)
for needle in /run/live/medium '^ID=celestial' 'on_live_disk' \
	'subvolid=5'; do
	printf '%s' "$target" | grep -Fq -- "$needle" &&
		pass "the target helper handles '$needle'" ||
		fail "the target helper does not handle '$needle'"
done
repair=$(cat_of /usr/local/sbin/celestial-recovery-repair)
for needle in 'grub-install' 'update-grub' 'dracut' 'celestial-initramfs' \
	'btrfs check --readonly' 'ensure_target'; do
	printf '%s' "$repair" | grep -Fq -- "$needle" &&
		pass "the repair helper handles '$needle'" ||
		fail "the repair helper does not handle '$needle'"
done
# btrfs check --repair is only in the explicit repair-filesystem command, has
# a strong lost+found warning, and must confirm that the kernel can read @.
printf '%s' "$repair" | grep -Fq -- 'repair-filesystem)' &&
	pass "the repair helper has an explicit repair-filesystem command" ||
	fail "the repair helper has no explicit repair-filesystem command"
printf '%s' "$repair" | grep -Fq -- 'can move files into lost+found' &&
	pass "the repair helper warns that files can move to lost+found" ||
	fail "the repair helper has no lost+found warning"
printf '%s' "$repair" | grep -Fq -- 'kernel still cannot read @' &&
	pass "the repair helper refuses to claim success on kernel EIO" ||
	fail "the repair helper can claim success when the kernel still returns EIO"
printf '%s' "$ui" | grep -Fq -- "== 'REPAIR'" &&
	pass "the recovery screen requires the typed word REPAIR" ||
	fail "the recovery screen does not require a typed confirmation word"

rollback=$(cat_of /usr/local/sbin/celestial-snapshot-rollback)
printf '%s' "$rollback" | grep -q -- '--top' &&
	pass "the rollback script has the --top mode the screen calls" ||
	fail "the rollback script has no --top mode"

setup=$(cat_of /etc/calamares/scripts/celestial-target-setup.sh)
printf '%s' "$setup" | grep -q 'Storage=persistent' &&
	pass "the installed system keeps a persistent journal" ||
	fail "the target setup does not make the journal persistent"
printf '%s' "$setup" | grep -q 'SystemMaxUse=128M' &&
	pass "the journal is capped at 128M" ||
	fail "the journal has no 128M cap"
printf '%s' "$setup" | grep -q 'celestial-recovery-install.sh' &&
	pass "the target setup installs @recovery" ||
	fail "the target setup does not install @recovery"

# ---- installed recovery ---------------------------------------------------
installer=$(cat_of /etc/calamares/scripts/celestial-recovery-install.sh)
for needle in 'btrfs subvolume create' '@recovery' 'ro true' \
	'live-media-path' 'live/*.squashfs'; do
	printf '%s' "$installer" | grep -Fq -- "$needle" &&
		pass "the @recovery installer handles '$needle'" ||
		fail "the @recovery installer does not handle '$needle'"
done
grubgen=$(cat_of /etc/grub.d/42_celestial_recovery)
printf '%s' "$grubgen" | grep -Fq -- '--id celestial-recovery' &&
	pass "the installed GRUB entry id is celestial-recovery" ||
	fail "the installed GRUB entry id is missing"
printf '%s' "$grubgen" | grep -Fq -- 'live-media-path=@recovery/live' &&
	pass "the installed GRUB entry boots @recovery" ||
	fail "the installed GRUB entry does not boot @recovery"
printf '%s' "$grubgen" | grep -Fq -- '--id celestial-memtest' &&
	pass "the memory test GRUB entry has its stable id" ||
	fail "the memory test GRUB entry is missing"
mountconf=$(cat_of /etc/calamares/modules/mount.conf)
printf '%s' "$mountconf" | grep -Fq -- '/run/live/medium' &&
	pass "the installer bind-mounts the live medium for @recovery" ||
	fail "the installer does not bind-mount the live medium"
settings=$(cat_of /etc/calamares/settings.conf)
printf '%s' "$settings" | grep -q 'shellprocess@install-complete' &&
	pass "the installer sequence runs the install-complete job" ||
	fail "the installer sequence has no install-complete job"
if printf '%s' "$settings" | awk '
	/^[[:space:]]*- umount[[:space:]]*$/ { u = NR }
	/shellprocess@install-complete/ { c = NR }
	END { exit !(u && c && c > u) }'; then
	pass "the install-complete job runs after umount"
else
	fail "the install-complete job does not run after umount"
fi
complete_cfg=$(cat_of /etc/calamares/modules/shellprocess-install-complete.conf)
printf '%s' "$complete_cfg" | grep -q 'dontChroot: true' &&
	pass "the install-complete job runs on the live system" ||
	fail "the install-complete job does not set dontChroot: true"
complete_sh=$(cat_of /etc/calamares/scripts/celestial-install-complete.sh)
printf '%s' "$complete_sh" | grep -Fq -- '/run/celestial-recovery/install-complete' &&
	pass "the install-complete job writes the marker" ||
	fail "the install-complete job does not write the marker"
health=$(cat_of /usr/local/bin/celestial-health-report)
for needle in 'smartctl -H' 'systemctl --failed' 'dmesg' \
	'btrfs device stats' 'df -Pl' 'NOT AVAILABLE' 'No problems found'; do
	printf '%s' "$health" | grep -Fq -- "$needle" &&
		pass "the health report handles '$needle'" ||
		fail "the health report does not handle '$needle'"
done
hardware=$(cat_of /usr/local/sbin/celestial-recovery-hardware)
printf '%s' "$hardware" | grep -Fq -- 'smartctl -H -A' &&
	pass "the hardware helper runs smartctl read-only" ||
	fail "the hardware helper does not run smartctl -H -A"
printf '%s' "$hardware" | grep -Fq -- 'celestial-memtest' &&
	pass "the hardware helper arms the memory test entry" ||
	fail "the hardware helper does not arm the memory test"
printf '%s' "$target" | grep -Fq -- '@recovery' &&
	pass "the target helper allows recovery on the installed disk" ||
	fail "the target helper does not handle @recovery boot"
printf '%s' "$target" | grep -Fq -- 'usr/local/sbin/celestial-recovery-target' &&
	pass "the target helper finds a Celestial root without /etc" ||
	fail "the target helper requires /etc to find a Celestial root"
printf '%s' "$target" | grep -Fq -- 'has_celestial_snapshot' &&
	pass "the target helper accepts a top level with @ missing and a snapshot present" ||
	fail "the target helper cannot accept a top level with @ missing"
rollback=$(cat_of /usr/local/sbin/celestial-snapshot-rollback)
printf '%s' "$rollback" | grep -Fq -- 'HAD_OLD=0' &&
	pass "rollback can create a missing @ from a snapshot" ||
	fail "rollback refuses when @ is missing"

# ---- the boot entries -----------------------------------------------------
entries=$(grep -cE '^[[:space:]]*append[[:space:]].*celestial\.recovery=1' \
	"$REPO_ROOT/config/bootloaders/isolinux/live.cfg.in" 2>/dev/null || true)
[ "$entries" = 1 ] &&
	pass "the isolinux template has one recovery entry" ||
	fail "the isolinux template has $entries recovery entries (want 1)"
grep -q 'menuentry "Celestial Recovery" --hotkey=r' \
	"$REPO_ROOT/config/bootloaders/grub-pc/grub.cfg" &&
	pass "the GRUB template has the recovery entry" ||
	fail "the GRUB template has no recovery entry"
grep -q 'celestial.recovery=1' "$REPO_ROOT/scripts/prepare-calamares.sh" &&
	pass "prepare-calamares adds the entry to the built medium" ||
	fail "prepare-calamares does not add the entry"

echo
if [ "$FAILS" = 0 ]; then
	echo "check-recovery-mode: OK"
	exit 0
fi
echo "check-recovery-mode: FAILED ($FAILS check(s))"
exit 1
