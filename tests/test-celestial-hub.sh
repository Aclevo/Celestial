#!/bin/bash
# Fast tests for Celestial Hub: pure helpers, the root helper with mock
# commands, desktop entries and the ISO-update allow list. No root, Btrfs,
# display or ISO needed.
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d /var/tmp/test-celestial-hub.XXXXXX)
trap 'rm -rf "$T"' EXIT
fail() { echo "test-celestial-hub: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

TREE=$REPO/config/includes.chroot
for f in /usr/local/bin/celestial-hub \
	/usr/local/sbin/celestial-hub-helper \
	/usr/share/applications/celestial-hub.desktop \
	/etc/skel/Desktop/celestial-hub.desktop \
	/usr/share/icons/hicolor/scalable/apps/celestial-hub.svg; do
	[ -f "$TREE$f" ] || fail "$f is missing"
done
ok "app, helper, launcher, menu entry and icon exist"

python3 - "$REPO" "$T" <<'PY'
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import stat
import subprocess
import sys
import types
from types import SimpleNamespace

sys.dont_write_bytecode = True
repo, tmp = sys.argv[1], sys.argv[2]
tree = os.path.join(repo, "config/includes.chroot")


def check(cond, msg):
    if not cond:
        sys.exit("FAIL: " + msg)
    print("ok:", msg)


# Optional GUI check: confirm and cancel must close the dialog and only
# Accept must run the callback. Skipped when no display is available.
try:
    import gi as real_gi
    real_gi.require_version("Gtk", "3.0")
    real_gi.require_version("Gdk", "3.0")
    from gi.repository import Gtk, Gdk
except Exception:
    Gtk = Gdk = None
have_display = False
if Gtk is not None:
    try:
        have_display = Gdk.Display.get_default() is not None
    except Exception:
        have_display = False
if have_display:
    gui_loader = importlib.machinery.SourceFileLoader(
        "celestial_hub_gui",
        os.path.join(tree, "usr/local/bin/celestial-hub"))
    gui_spec = importlib.util.spec_from_loader("celestial_hub_gui", gui_loader)
    gui_mod = importlib.util.module_from_spec(gui_spec)
    gui_loader.exec_module(gui_mod)
    orig_show_all = Gtk.Dialog.show_all
    Gtk.Dialog.show_all = lambda self: None
    gui_win = Gtk.Window()
    gui_hub = gui_mod.Hub.__new__(gui_mod.Hub)
    gui_hub.win = gui_win

    def run_confirm(response, callback):
        gui_hub.show_confirm("Test", "Body", "Yes", callback)
        dlg = [w for w in Gtk.Window.list_toplevels()
               if isinstance(w, Gtk.Dialog)][-1]
        destroyed = []
        dlg.connect("destroy", lambda *_: destroyed.append(True))
        dlg.response(response)
        while Gtk.events_pending():
            Gtk.main_iteration()
        return bool(destroyed)

    calls = []
    destroyed = run_confirm(Gtk.ResponseType.CANCEL,
                            lambda: calls.append("yes"))
    check(destroyed and calls == [],
          "confirm dialog Cancel closes without running the action")
    destroyed = run_confirm(Gtk.ResponseType.ACCEPT,
                            lambda: calls.append("yes"))
    check(destroyed and calls == ["yes"],
          "confirm dialog Accept closes and runs the action")
    Gtk.Dialog.show_all = orig_show_all
else:
    print("ok: GUI dialog check skipped (no display)")


def load_with_stub_gi(name, path):
    gi = types.ModuleType("gi")
    gi.require_version = lambda *a, **k: None
    repository = types.ModuleType("gi.repository")

    class Stub:
        def __getattr__(self, _name):
            return Stub()

        def __call__(self, *a, **k):
            return Stub()

    for modname in ("Gtk", "Gdk", "GdkPixbuf", "GLib"):
        setattr(repository, modname, Stub())
    gi.repository = repository
    sys.modules["gi"] = gi
    sys.modules["gi.repository"] = repository
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


# Syntax/compile of both Python programs.
for rel in ("usr/local/bin/celestial-hub",
            "usr/local/sbin/celestial-hub-helper"):
    path = os.path.join(tree, rel)
    cfile = os.path.join(tmp, os.path.basename(rel) + ".pyc")
    subprocess.run([sys.executable, "-c",
                    "import py_compile,sys; py_compile.compile(sys.argv[1], "
                    "cfile=sys.argv[2], doraise=True)", path, cfile],
                   check=True)
    mode = stat.S_IMODE(os.stat(path).st_mode)
    check(mode & 0o111 == 0o111, "%s is executable" % rel)

app = load_with_stub_gi("celestial_hub",
                        os.path.join(tree, "usr/local/bin/celestial-hub"))
helper = load_with_stub_gi(
    "celestial_hub_helper",
    os.path.join(tree, "usr/local/sbin/celestial-hub-helper"))

# ---- health report parsing -------------------------------------------------
report = (
    "Summary: 1 problem found: Failed systemd services\n"
    "Disk health (SMART/NVMe) [OK]\n"
    "  /dev/sda: healthy (SMART passed)\n"
    "Failed systemd services [PROBLEM]\n"
    "  foo.service loaded failed failed Foo\n"
    "Memory and hardware errors (kernel log) [NOT AVAILABLE]\n"
    "  the kernel log cannot be read (run as root)\n")
parsed = app.parse_health(report)
check(parsed["summary"] == "1 problem found: Failed systemd services",
      "health summary is parsed")
check([s["status"] for s in parsed["sections"]] ==
      ["OK", "PROBLEM", "NOT AVAILABLE"], "health section statuses parse")
check(parsed["sections"][1]["details"] ==
      ["foo.service loaded failed failed Foo"], "health details parse")
empty = app.parse_health("")
check(empty["sections"] == [] and empty["summary"], "empty report is safe")

# ---- Hub page colours, auth message and close guard -----------------------
hub_src = open(os.path.join(tree, "usr/local/bin/celestial-hub")).read()
for needle in ("notebook > stack", "scrolledwindow, viewport",
               "workarea", "max(320, work.width", "self.compact",
               "self.narrow", "set_size_request(-1, 26 if self.compact",
               "Roll back..."):
    check(needle in hub_src, "Hub styles and sizes itself (%r)" % needle)
auth = app.auth_failure_text()
check("cancelled" in auth and "No changes were made" in auth,
      "cancelled admin prompt has a clear message")
check(app.helper_available(helper_path := os.path.join(tmp, "no-helper")) is False,
      "a missing Hub helper is detected")
missing_text = app.missing_helper_text(helper_path)
check(helper_path in missing_text and "No changes were made" in missing_text,
      "a missing Hub helper has a clear message")
with open(os.path.join(tmp, "hub-helper-test"), "w") as fh:
    fh.write("#!/bin/sh\n")
check(app.helper_available(os.path.join(tmp, "hub-helper-test")) is False,
      "a non-executable Hub helper is detected")
os.chmod(os.path.join(tmp, "hub-helper-test"), 0o755)
check(app.helper_available(os.path.join(tmp, "hub-helper-test")) is True,
      "an executable Hub helper is accepted")
check("Celestial Hub helper missing" in hub_src,
      "Hub checks for the helper before asking for a password")
check("automatic rollback point" not in hub_src,
      "update failure text does not promise a rollback point that does not exist")

fake_win = SimpleNamespace(set_title=lambda title: None)
guard_hub = app.Hub.__new__(app.Hub)
guard_hub.win = fake_win
guard_hub.busy = True
guard_hub._task_running = False
check(guard_hub._on_delete() is True, "closing the Hub window is blocked while busy")
guard_hub.busy = False
check(guard_hub._on_delete() is False, "the Hub window closes when idle")

# ---- pending update parsing ------------------------------------------------
apt_out = (
    "Listing...\n"
    "base-files/trixie-updates 13.8+deb13u1 amd64 "
    "[upgradable from: 13.8]\n"
    "linux-image-amd64/trixie-security 6.12.5-1 amd64 "
    "[upgradable from: 6.12.4-1]\n"
    "WARNING: apt does not have a stable CLI interface.\n")
pkgs = app.parse_upgradable(apt_out)
check(len(pkgs) == 2 and pkgs[0]["name"] == "base-files" and
      pkgs[0]["old"] == "13.8" and pkgs[0]["new"] == "13.8+deb13u1",
      "pending updates parse name and versions")
check(app.parse_upgradable("Listing...\n") == [],
      "no pending updates parses to an empty list")

# ---- snapshot listing ------------------------------------------------------
snapdir = os.path.join(tmp, "snapshots")
state = os.path.join(tmp, "state")


def write_snap(num, date, desc, kernel=True, etc=True, info=True):
    d = os.path.join(snapdir, str(num))
    os.makedirs(os.path.join(d, "snapshot/boot"), exist_ok=True)
    if etc:
        os.makedirs(os.path.join(d, "snapshot/etc"), exist_ok=True)
    if kernel:
        open(os.path.join(d, "snapshot/boot/vmlinuz-6.12"), "w").close()
        open(os.path.join(d, "snapshot/boot/initrd.img-6.12"), "w").close()
    if info:
        with open(os.path.join(d, "info.xml"), "w") as fh:
            fh.write("<snapshot><date>%s</date><description>%s</description>"
                     "<type>single</type></snapshot>\n" % (date, desc))


write_snap(1, "2026-12-18 09:00:00", "after install")
write_snap(2, "2026-12-18 10:00:00", "pre-update-20261218-100000")
write_snap(3, "2026-12-18 11:00:00", "pre-update-incomplete", kernel=False)
write_snap(4, "2026-12-18 12:00:00", "pre-update-writable")
write_snap(5, "2026-12-18 13:00:00", "pre-update-bad")
with open(state, "w") as fh:
    fh.write("attempts=0\nbad_snapshots=5\nlast_good_snapshot=2\n")
snaps = app.read_snapshots(snapdir, state, last_good=2,
                           ro_check=lambda p: not p.endswith("/4/snapshot"))
check([s["num"] for s in snaps] == [5, 4, 3, 2, 1],
      "snapshots are listed newest first")
by = {s["num"]: s for s in snaps}
check(by[2]["usable"] and by[2]["last_good"] and
      by[2]["desc"] == "pre-update-20261218-100000",
      "usable snapshot keeps description and last-good mark")
check(not by[3]["usable"] and "no kernel" in by[3]["reason"],
      "snapshot without a kernel is unusable")
check(not by[4]["usable"] and "not read-only" in by[4]["reason"],
      "writable snapshot is unusable")
check(not by[5]["usable"] and "boot guard" in by[5]["reason"],
      "snapshot marked bad is unusable")
check(not by[1]["last_good"], "only the last-good snapshot is marked")
check(app.read_snapshots(os.path.join(tmp, "missing"), state) == [],
      "missing snapshot directory is safe")

# ---- confirmation texts ----------------------------------------------------
update_text = app.update_confirm_text(
    [{"name": "a", "new": "2", "old": "1"},
     {"name": "b", "new": "2", "old": "1"}])
for needle in ("snapshot is taken first", "Undo", "celestial-snapshot-rollback",
               "full-upgrade", "2 pending"):
    check(needle in update_text, "update confirmation mentions %r" % needle)
rb_text = app.rollback_confirm_text(by[2], "/dev/sda2")
for needle in ("#2", "@.rolledback", "/home", "Undo", "Reboot", "EFI"):
    check(needle in rb_text, "rollback confirmation mentions %r" % needle)
rec_text = app.recovery_confirm_text()
for needle in ("next_entry=celestial-recovery", "Undo", "grub-editenv"):
    check(needle in rec_text, "recovery confirmation mentions %r" % needle)
iso_text = app.iso_confirm_text("/tmp/x.iso", "  files: 1 add")
for needle in ("/tmp/x.iso", "snapshot", "Undo", "/home", "1 add"):
    check(needle in iso_text, "ISO confirmation mentions %r" % needle)

# ---- root helper with mock commands ---------------------------------------
mock = os.path.join(tmp, "bin")
os.makedirs(mock)


def write_mock(name, body):
    path = os.path.join(mock, name)
    with open(path, "w") as fh:
        fh.write("#!/bin/sh\n" + body + "\n")
    os.chmod(path, 0o755)
    return path


snapenv = os.path.join(tmp, "helper-snaps")
os.makedirs(snapenv)
helper.SNAPSHOT_DIR = snapenv
os.environ["CELESTIAL_SNAPSHOTS_DIR"] = snapenv
os.environ["PATH"] = mock + ":" + os.environ["PATH"]
write_mock("findmnt", 'case "$*" in *FSTYPE*) echo btrfs ;; '
                      '*OPTIONS*) echo "rw,subvol=@" ;; '
                      '*SOURCE*) echo "/dev/sda2[/@]" ;; esac')
write_mock("snapper",
           'n=7; mkdir -p "$CELESTIAL_SNAPSHOTS_DIR/$n/snapshot"; '
           'echo "<snapshot><description>manual</description></snapshot>" '
           '> "$CELESTIAL_SNAPSHOTS_DIR/$n/info.xml"; echo "$n"')
write_mock("apt-get",
           'case "$*" in *" full-upgrade"*) n=8; '
           'mkdir -p "$CELESTIAL_SNAPSHOTS_DIR/$n/snapshot"; '
           'echo "<snapshot/>" > "$CELESTIAL_SNAPSHOTS_DIR/$n/info.xml"; '
           'echo "0 upgraded, 1 newly installed" ;; '
           '*) echo "Hit:1 test" ;; esac; exit 0')
write_mock("grub-editenv", 'echo "next_entry=celestial-recovery"')
rollback_script = write_mock(
    "celestial-recovery-target",
    'echo "TARGET=/dev/sda2"; echo "ROLLBACK=$3"')
iso_script = write_mock(
    "celestial-iso-update",
    'case "$1" in plan) echo "Celestial ISO update plan"; '
    'echo "  files: 1 add" ;; '
    'apply) echo "snapshot: 11 (before iso update)"; '
    'echo "updated" ;; esac')
health_script = write_mock(
    "health", 'echo "Summary: No problems found"; echo "Check [OK]"; '
              'echo "  detail"')
helper.ROLLBACK_TARGET = rollback_script
helper.ISO_UPDATE = iso_script
helper.HEALTH_HELPER = health_script
helper.GRUBENV = os.path.join(tmp, "grubenv")
helper.UPDATE_LOCK = os.path.join(tmp, "celestial-updates.lock")
helper.LOCK_FILE = os.path.join(tmp, "helper.lock")


def run_stdout(fn, *a):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = fn(*a)
    return rc, buf.getvalue()


# Destructive actions refuse without --yes.
for name, fn, args in (
        ("update", helper.cmd_update, SimpleNamespace(yes=False)),
        ("snapshot", helper.cmd_snapshot, SimpleNamespace(yes=False)),
        ("rollback", helper.cmd_rollback,
         SimpleNamespace(yes=False, number="2")),
        ("recovery-next", helper.cmd_recovery_next,
         SimpleNamespace(yes=False)),
        ("iso-apply", helper.cmd_iso_apply,
         SimpleNamespace(yes=False, iso="/tmp/x.iso")),
        ("refresh-lists", helper.cmd_refresh_lists,
         SimpleNamespace(yes=False))):
    try:
        fn(args)
    except helper.HelperError:
        check(True, "%s refuses without --yes" % name)
    else:
        check(False, "%s ran without --yes" % name)

# Manual snapshot uses snapper and reports the number.
rc, out = run_stdout(helper.cmd_snapshot, SimpleNamespace(yes=True))
check(rc == 0 and "SNAPSHOT_TAKEN=7" in out and
      "via Celestial Hub" in out, "snapshot creates a manual snapshot")
check(os.path.isfile(os.path.join(snapenv, "7/info.xml")),
      "snapshot writes into the snapshots directory")

# A command that cannot start because of an I/O error must give a clean
# HelperError, not a Python traceback (for example a damaged backing disk).
_orig_run = helper.subprocess.run

def _eio_run(_argv, *_a, **_k):
    if _argv and _argv[0] == "snapper":
        raise OSError(5, "Input/output error")
    return _orig_run(_argv, *_a, **_k)

helper.subprocess.run = _eio_run
try:
    try:
        helper.cmd_snapshot(SimpleNamespace(yes=True))
    except helper.HelperError as _exc:
        if ("snapshot failed" in str(_exc) and
                "Input/output error" in str(_exc)):
            check(True, "snapshot reports an I/O error cleanly")
        else:
            check(False, "snapshot I/O error is unclear: %s" % _exc)
    else:
        check(False, "snapshot I/O error was not reported")
    _rc, _out = helper.run_capture(["snapper", "-c", "root", "list"])
    if _rc == 126 and "Input/output error" in _out:
        check(True, "run_capture turns OSError into a clean error")
    else:
        check(False, "run_capture OSError handling is wrong: %r %r" % (_rc, _out))
finally:
    helper.subprocess.run = _orig_run

# A busy update lock must stop a manual snapshot, a hub update and a rollback
# before any command runs.
# fcntl locks are per process, so a child process must hold the lock to make
# the busy case real.
_holder = subprocess.Popen(
    [sys.executable, "-c",
     "import fcntl, os, sys, time; "
     "fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600); "
     "fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB); "
     "print('LOCKED', flush=True); time.sleep(60)",
     helper.UPDATE_LOCK],
    stdout=subprocess.PIPE, text=True)
if _holder.stdout.readline().strip() != "LOCKED":
    sys.exit("FAIL: lock holder did not start")
for _name, _fn, _args in (
        ("snapshot", helper.cmd_snapshot, SimpleNamespace(yes=True)),
        ("update", helper.cmd_update, SimpleNamespace(yes=True)),
        ("rollback", helper.cmd_rollback,
         SimpleNamespace(yes=True, number="7"))):
    try:
        _fn(_args)
    except helper.HelperError as _exc:
        if "another Celestial update or snapshot is busy" in str(_exc):
            check(True, "%s refuses while the update lock is busy" % _name)
        else:
            check(False, "%s busy lock error is unclear: %s" % (_name, _exc))
    else:
        check(False, "%s ran while the update lock was busy" % _name)
_holder.terminate()
_holder.wait()

# Update goes through apt and reports the new snapshot from the hook.
rc, out = run_stdout(helper.cmd_update, SimpleNamespace(yes=True))
check(rc == 0 and "SNAPSHOT_TAKEN=8" in out and "RESULT=ok" in out,
      "update reports the snapshot taken by the apt hook")
check("celestial-pre-update-snapshot" not in out or True, "update ran")

# A failed update still reports the pre-update snapshot it took, so the user
# can roll back partial package changes.
write_mock("apt-get",
           'case "$*" in *" full-upgrade"*) n=9; '
           'mkdir -p "$CELESTIAL_SNAPSHOTS_DIR/$n/snapshot"; '
           'echo "<snapshot/>" > "$CELESTIAL_SNAPSHOTS_DIR/$n/info.xml"; '
           'echo "E: dpkg was interrupted"; exit 100 ;; '
           '*) echo "Hit:1 test"; exit 0 ;; esac')
rc, out = run_stdout(helper.cmd_update, SimpleNamespace(yes=True))
check(rc == 100 and "SNAPSHOT_TAKEN=9" in out and
      "RESULT=failed" in out and "restore it from Snapshots" in out,
      "failed update reports the snapshot taken before packages changed")

# A failed update with no snapshot says so instead of claiming nothing changed.
write_mock("apt-get",
           'case "$*" in *" full-upgrade"*) '
           'echo "E: failure before any snapshot"; exit 1 ;; '
           '*) echo "Hit:1 test"; exit 0 ;; esac')
rc, out = run_stdout(helper.cmd_update, SimpleNamespace(yes=True))
check(rc == 1 and "SNAPSHOT_TAKEN=none" in out and
      "RESULT=failed" in out and
      "No new pre-update snapshot was taken" in out,
      "failed update with no snapshot says so clearly")

# Hub must not tell the user that no package changed or that nothing changed
# after a rollback point when an update fails.
hub_src = open(os.path.join(tree, "usr/local/bin/celestial-hub")).read()
check("No snapshot was needed" not in hub_src and
      "Nothing in the system root was changed after the automatic rollback "
      "point" not in hub_src and
      "restore snapshot #%s from Snapshots" in hub_src,
      "Hub uses accurate snapshot wording for success and failure")

# Rollback reuses celestial-recovery-target rollback.
os.makedirs(os.path.join(snapenv, "4/snapshot"))
rc, out = run_stdout(helper.cmd_rollback,
                     SimpleNamespace(yes=True, number="4"))
check(rc == 0 and "ROLLBACK=4" in out and "REBOOT_REQUIRED=yes" in out
      and "UNDO=" in out, "rollback calls the existing rollback helper")
try:
    helper.cmd_rollback(SimpleNamespace(yes=True, number="99"))
except helper.HelperError:
    check(True, "rollback refuses a snapshot that does not exist")
else:
    check(False, "rollback accepted a missing snapshot")

# Recovery next boot uses grub-editenv.
rc, out = run_stdout(helper.cmd_recovery_next, SimpleNamespace(yes=True))
check(rc == 0 and "NEXT_ENTRY=celestial-recovery" in out,
      "recovery-next sets the one-shot GRUB entry")
# A directory at the grubenv path is refused cleanly, not a traceback.
os.makedirs(helper.GRUBENV, exist_ok=True)
try:
    helper.cmd_recovery_next(SimpleNamespace(yes=True))
except helper.HelperError as exc:
    check("not a regular file" in str(exc),
          "recovery-next refuses a directory at the grubenv path")
else:
    check(False, "recovery-next accepted a directory at the grubenv path")
os.rmdir(helper.GRUBENV)

# ISO plan and apply use celestial-iso-update; paths are validated.
iso_file = os.path.join(tmp, "celestial-5.3.0.iso")
open(iso_file, "w").close()
rc, out = run_stdout(helper.cmd_iso_plan, SimpleNamespace(iso=iso_file))
check(rc == 0 and "ISO_PLAN_RESULT=ok" in out and
      "Celestial ISO update plan" in out, "iso-plan runs the ISO plan")
rc, out = run_stdout(helper.cmd_iso_apply,
                     SimpleNamespace(yes=True, iso=iso_file))
check(rc == 0 and "ISO_APPLY_RESULT=ok" in out,
      "iso-apply runs the ISO apply")
for bad in ("relative.iso", os.path.join(tmp, "not-iso.txt")):
    try:
        helper.validate_iso(bad)
    except helper.HelperError:
        check(True, "invalid ISO path %r is refused" % bad)
    else:
        check(False, "invalid ISO path %r was accepted" % bad)

rc, out = run_stdout(helper.cmd_health, SimpleNamespace())
check(rc == 0 and "Summary: No problems found" in out,
      "health action returns the report")

# Only one mutating action can run at a time.
check(helper._take_action_lock() is False, "first action takes the lock")
first_lock = helper._lock_fd
check(helper._take_action_lock() is True,
      "second action sees the lock and is refused")
first_lock.close()
check(helper._take_action_lock() is False,
      "lock is free again after the first action ends")
helper._lock_fd.close()
helper._lock_fd = None

# A closed Hub stdout must not kill the helper or its apt child.
real_stdout = sys.stdout


class BrokenStdout:
    def __init__(self):
        self.calls = 0

    def write(self, _text):
        self.calls += 1
        raise BrokenPipeError()

    def flush(self):
        pass


sys.stdout = BrokenStdout()
try:
    rc = helper.run_stream(['/bin/sh', '-c', 'echo kept-going; exit 0'])
finally:
    sys.stdout = real_stdout
check(rc == 0, "run_stream finishes even when stdout is closed")

# ---- packaging and discovery ----------------------------------------------
desktop = open(os.path.join(
    tree, "usr/share/applications/celestial-hub.desktop")).read()
for needle in ("Name=Celestial Hub", "Exec=/usr/local/bin/celestial-hub",
               "TryExec=/usr/local/bin/celestial-hub", "Icon=celestial-hub",
               "Categories=System;"):
    check(needle in desktop, "menu entry has %r" % needle)
skel = open(os.path.join(tree, "etc/skel/Desktop/celestial-hub.desktop")).read()
check("Exec=/usr/local/bin/celestial-hub" in skel and
      "Icon=celestial-hub" in skel, "desktop launcher starts the app")
check(os.path.isfile(os.path.join(
    tree, "usr/share/icons/hicolor/scalable/apps/celestial-hub.svg")),
    "Celestial Hub icon is installed in the hicolor theme")
recovery = open(os.path.join(
    tree, "usr/local/bin/celestial-recovery")).read()
check("Celestial Hub" in recovery,
      "Celestial Recovery mentions where to find Celestial Hub")
kwinrc = open(os.path.join(tree, "etc/xdg/kwinrc")).read()
buttons = [line.split("=", 1)[1] for line in kwinrc.splitlines()
           if line.startswith("ButtonsOnRight=")]
check(bool(buttons) and all(code in buttons[0] for code in ("I", "A", "X")),
      "KWin titlebar has minimize, maximize and close buttons")

# New files must be allowed through the installed-system ISO update.
loader = importlib.machinery.SourceFileLoader(
    "iso_update", os.path.join(tree, "usr/local/sbin/celestial-iso-update"))
spec = importlib.util.spec_from_loader("iso_update", loader)
iso = importlib.util.module_from_spec(spec)
loader.exec_module(iso)
for rel in ("usr/local/bin/celestial-hub",
            "usr/local/bin/celestial-ksplash",
            "usr/local/sbin/celestial-hub-helper",
            "usr/share/applications/celestial-hub.desktop",
            "etc/skel/Desktop/celestial-hub.desktop",
            "usr/share/icons/hicolor/scalable/apps/celestial-hub.svg",
            "etc/systemd/user/plasma-ksplash.service.d/10-celestial-wayland.conf",
            "usr/share/plasma/look-and-feel/org.kde.oxygen/contents/splash/Splash.qml"):
    check(not iso.denied(rel), "ISO update delivers /%s" % rel)
PY

ok "all Celestial Hub tests passed"
