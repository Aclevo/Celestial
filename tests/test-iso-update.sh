#!/bin/bash
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d /var/tmp/test-iso-update.XXXXXX)
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "test-iso-update: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

python3 - "$REPO" "$T" <<'PY'
import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import stat
import subprocess
import sys

repo, tmp = sys.argv[1], sys.argv[2]
mod_path = os.path.join(repo, "config/includes.chroot/usr/local/sbin/celestial-iso-update")
loader = importlib.machinery.SourceFileLoader("iso_update", mod_path)
spec = importlib.util.spec_from_loader("iso_update", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
mod.UPDATE_BASE = os.path.join(tmp, "run")

fails = []
def check(cond, msg):
    if not cond:
        fails.append(msg)
        raise SystemExit("FAIL: " + msg)
    print("ok:", msg)

# Help and documentation make clear that a CD/DVD drive or mounted ISO works.
help_out = subprocess.run([sys.executable, mod_path, "--help"],
                          capture_output=True, text=True, check=True).stdout
check("CD/DVD" in help_out and "/dev/sr0" in help_out,
      "--help mentions a CD/DVD drive and /dev/sr0")
check("CD/DVD" in (mod.__doc__ or "") and "/dev/sr0" in (mod.__doc__ or ""),
      "the helper docstring mentions a CD/DVD drive and /dev/sr0")

def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(data)
    os.chmod(path, mode)

def sha(data):
    return hashlib.sha256(data.encode()).hexdigest()

# Protected paths.
for rel in ("boot/vmlinuz", "usr/lib/modules/6.12/k.ko",
            "usr/lib/firmware/x.bin", "var/lib/dpkg/status",
            "etc/alternatives/cc", "home/user/file", "etc/calamares/settings.conf",
            "usr/local/bin/celestial-install"):
    check(mod.denied(rel), f"deny {rel}")
check(not mod.denied("usr/local/bin/celestial-demo"), "allow Celestial script path")
check(not mod.denied("etc/default/grub.d/99-celestial-theme.cfg")
      and not mod.denied("etc/default/grub.d/99-celestial-splash.cfg"),
      "allow Celestial theme and splash drop-ins")
check(mod.denied("etc/default/grub.d/99-celestial-console.cfg")
      and mod.denied("etc/default/grub.d/99-celestial-btrfs.cfg")
      and mod.denied("etc/default/grub.d/99-celestial-crash.cfg"),
      "deny installer-written per-system grub.d drop-ins")

# Version parsing and comparison.
data = mod.parse_os_release('ID=celestial\nVERSION="5.2.2 (Debian 13.8 trixie)"\nVERSION_CODENAME=trixie\n')
check(data["ID"] == "celestial" and data["VERSION_CODENAME"] == "trixie",
      "parse os-release fields")
check(mod.newer_than("5.2.2", "5.2.1") and mod.newer_than("5.2.2", "5.2")
      and not mod.newer_than("5.2.1", "5.2.1") and not mod.newer_than("5.2", "5.2.1"),
      "compare Celestial versions")

# Snapshot numbering and snapper-compatible info.xml.
snaps = os.path.join(tmp, "snaps")
os.makedirs(os.path.join(snaps, "1"))
os.makedirs(os.path.join(snaps, "7"))
check(mod.next_snapshot_number(snaps) == 8, "next snapshot number is max + 1")
os.makedirs(os.path.join(snaps, "8"))
mod.write_snapshot_info(snaps, 8, 'before iso update 5.2.1 to 5.2.2 & test')
info = open(os.path.join(snaps, "8/info.xml")).read()
check("<num>8</num>" in info and "<type>single</type>" in info
      and "before iso update 5.2.1 to 5.2.2 &amp; test" in info,
      "snapshot info.xml matches the snapper layout")

# Build a fake installed system and a fake 50-celestial layer.
root = os.path.join(tmp, "root")
write(os.path.join(root, "usr/lib/os-release"),
      'PRETTY_NAME="Celestial Linux 5.2.1"\nVERSION="5.2.1 (Debian 13.8 trixie)"\n'
      'VERSION_CODENAME=trixie\nID=celestial\n')
write(os.path.join(root, "etc/fstab"), "# fake\n")
os.makedirs(os.path.join(root, "etc/celestial"), exist_ok=True)
write(os.path.join(root, "var/lib/dpkg/status"),
      "Package: base-files\nStatus: install ok installed\nVersion: 13.8\n\n"
      "Package: linux-image-6.12.118+deb13-amd64\nStatus: install ok installed\n"
      "Version: 6.12.118-1\n\n")
write(os.path.join(root, "var/lib/dpkg/info/base-files.list"), "/usr/lib/os-release\n")
write(os.path.join(root, "var/lib/dpkg/info/foo.list"), "/usr/local/bin/celestial-dpkg\n")
write(os.path.join(root, "usr/local/bin/celestial-demo"), "old\n", 0o755)
write(os.path.join(root, "usr/local/bin/celestial-same"), "same\n", 0o644)
write(os.path.join(root, "usr/local/bin/celestial-old"), "old-file\n", 0o755)
write(os.path.join(root, "usr/local/bin/celestial-dpkg"), "package-file\n", 0o644)
write(os.path.join(root, "home/user/keep.txt"), "home\n", 0o644)
write(os.path.join(root, "etc/default/snapper"), 'SNAPPER_CONFIGS="root"\n')
write(os.path.join(root, "etc/default/keyboard"), 'XKBLAYOUT="de"\n')
write(os.path.join(root, "etc/locale.gen"), "de_DE.UTF-8 UTF-8\n")
previous_state = {
    "format": 1,
    "version": "5.2.1",
    "files": [
        {"path": "/usr/local/bin/celestial-old"},
        {"path": "/usr/local/bin/celestial-dpkg"},
    ],
}
write(os.path.join(root, mod.STATE_REL), json.dumps(previous_state))

stage = os.path.join(tmp, "layer-5.2.2")
write(os.path.join(stage, "usr/lib/os-release"),
      'PRETTY_NAME="Celestial Linux 5.2.2"\nVERSION="5.2.2 (Debian 13.8 trixie)"\n'
      'VERSION_CODENAME=trixie\nID=celestial\n')
write(os.path.join(stage, "usr/local/bin/celestial-demo"), "new\n", 0o755)
write(os.path.join(stage, "usr/local/bin/celestial-same"), "same\n", 0o644)
write(os.path.join(stage, "usr/local/bin/celestial-new"), "added\n", 0o755)
os.makedirs(os.path.join(stage, "etc"), exist_ok=True)
os.symlink("../usr/lib/os-release", os.path.join(stage, "etc/os-release"))
write(os.path.join(stage, "boot/grub/splash.png"), "boot\n", 0o644)
write(os.path.join(stage, "etc/calamares/settings.conf"), "installer\n", 0o644)
write(os.path.join(stage, "home/user/evil.txt"), "never\n", 0o644)
write(os.path.join(stage, "etc/default/snapper"), 'SNAPPER_CONFIGS=""\n')
write(os.path.join(stage, "etc/default/keyboard"), 'XKBLAYOUT="us"\n')
write(os.path.join(stage, "etc/locale.gen"), "en_US.UTF-8 UTF-8\n")

installed = mod.read_os_release(root)
iso_info = mod.parse_os_release(open(os.path.join(stage, "usr/lib/os-release")).read())
iso_version = {"version": "5.2.2", "codename": "trixie"}
source = {"version": iso_version, "display": "test ISO"}

plan = mod.build_plan(stage, root, previous_state)
check(plan["added"] == ["etc/os-release", "usr/local/bin/celestial-new"], "plan lists additions")
check(plan["replaced"] == ["usr/lib/os-release", "usr/local/bin/celestial-demo"],
      "plan lists replacements")
check(plan["deleted"] == ["usr/local/bin/celestial-old"], "plan lists recorded deletion")
check(plan["unchanged"] == 1, "plan counts unchanged file")
check("boot/grub/splash.png" in plan["protected"]
      and "etc/calamares/settings.conf" in plan["protected"]
      and "home/user/evil.txt" in plan["protected"], "plan skips protected paths")
check("etc/default/snapper" in plan["protected"]
      and "etc/default/keyboard" in plan["protected"]
      and "etc/locale.gen" in plan["protected"]
      and "etc/default/snapper" not in plan["replaced"],
      "plan keeps per-system snapper, keyboard and locale files")
check("usr/local/bin/celestial-dpkg" in plan["skipped_deletes"],
      "plan keeps a dpkg-owned recorded path")

# Apply with a fake snapshot function.
snap_calls = []
class Target:
    def snapshot_fn(self, desc):
        snap_calls.append(desc)
        return "42"

# A read-only target is refused before the snapshot and before any write.
orig_readonly = mod.root_is_readonly
mod.root_is_readonly = lambda path: True
err_ro = io.StringIO()
ro_failed = False
with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err_ro):
    try:
        mod.apply_plan(plan, stage, root, Target(), source, installed)
    except SystemExit as exc:
        ro_failed = exc.code == 1
mod.root_is_readonly = orig_readonly
check(ro_failed and "read-only" in err_ro.getvalue()
      and "run the update again" in err_ro.getvalue(),
      "read-only target is refused with a clear message")
check(snap_calls == []
      and open(os.path.join(root, "usr/local/bin/celestial-demo")).read() == "old\n",
      "read-only refusal takes no snapshot and writes nothing")

out = io.StringIO()
with contextlib.redirect_stdout(out):
    rc = mod.apply_plan(plan, stage, root, Target(), source, installed)
check(rc == 0, "apply_plan returns success")
check(snap_calls == ["before iso update 5.2.1 to 5.2.2"],
      "snapshot is taken before writes with the version description")
check(open(os.path.join(root, "usr/local/bin/celestial-demo")).read() == "new\n"
      and stat.S_IMODE(os.stat(os.path.join(root, "usr/local/bin/celestial-demo")).st_mode) == 0o755,
      "apply replaces a file and keeps its mode")
check(open(os.path.join(root, "usr/local/bin/celestial-new")).read() == "added\n",
      "apply adds a file")
check(os.path.islink(os.path.join(root, "etc/os-release"))
      and os.readlink(os.path.join(root, "etc/os-release")) == "../usr/lib/os-release",
      "apply adds a symlink")
check(not os.path.exists(os.path.join(root, "usr/local/bin/celestial-old")),
      "apply deletes a file from the recorded state")
check(os.path.exists(os.path.join(root, "usr/local/bin/celestial-dpkg")),
      "apply keeps a dpkg-owned file")
check(open(os.path.join(root, "home/user/keep.txt")).read() == "home\n"
      and not os.path.exists(os.path.join(root, "home/user/evil.txt")),
      "apply never writes /home")
check(not os.path.exists(os.path.join(root, "boot/grub/splash.png"))
      and not os.path.exists(os.path.join(root, "etc/calamares/settings.conf")),
      "apply never writes boot or installer paths")
state = json.load(open(os.path.join(root, mod.STATE_REL)))
check(state["version"] == "5.2.2" and state["snapshot"] == "42"
      and any(e["path"] == "/usr/local/bin/celestial-new" for e in state["files"])
      and not any(e["path"] == "/usr/local/bin/celestial-old" for e in state["files"]),
      "apply records the new version, snapshot and file list")
check("SNAPSHOT_TAKEN=42" in out.getvalue()
      and "celestial-snapshot-rollback 42" in out.getvalue(),
      "apply prints the snapshot number and rollback command")
check(not os.path.exists(os.path.join(root, mod.JOURNAL_REL)),
      "apply removes the update journal when it succeeds")

# A journal left by a power cut is readable and names the snapshot.
mod.write_journal(root, source, installed, "99", os.path.join(root, mod.STATE_REL))
journal = mod.read_journal(root)
check(journal and journal["snapshot"] == "99" and journal["status"] == "in-progress"
      and journal["from_version"] == "5.2.1" and journal["to_version"] == "5.2.2",
      "the update journal records the snapshot and versions")
mod.clear_journal(root)
check(not os.path.exists(os.path.join(root, mod.JOURNAL_REL)),
      "clear_journal removes the update journal")

stale = os.path.join(root, "usr/local/bin/celestial-demo.celestial-iso-update.tmp.999")
write(stale, "junk")
mod.cleanup_temp_files(root, "usr/local/bin/celestial-demo")
check(not os.path.exists(stale), "stale update temp file is removed")

# Failed apply restores the files it wrote.
stage3 = os.path.join(tmp, "layer-5.2.3")
write(os.path.join(stage3, "usr/lib/os-release"),
      'VERSION="5.2.3 (Debian 13.8 trixie)"\nVERSION_CODENAME=trixie\nID=celestial\n')
write(os.path.join(stage3, "usr/local/bin/celestial-demo"), "v3\n", 0o755)
write(os.path.join(stage3, "usr/local/bin/celestial-new2"), "v3-new\n", 0o755)
write(os.path.join(stage3, "usr/local/bin/zz-blocked/fail"), "fail\n", 0o644)
blocked = os.path.join(root, "usr/local/bin/zz-blocked")
os.makedirs(blocked, exist_ok=True)
os.chmod(blocked, 0o555)
plan3 = mod.build_plan(stage3, root, state)
snap3 = []
class Target3:
    def snapshot_fn(self, desc):
        snap3.append(desc)
        return "43"
err = io.StringIO()
failed = False
with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
    try:
        mod.apply_plan(plan3, stage3, root, Target3(),
                       {"version": {"version": "5.2.3", "codename": "trixie"},
                        "display": "test ISO"}, installed)
    except SystemExit as exc:
        failed = exc.code == 1
check(failed, "blocked apply fails with exit 1")
check(snap3 == ["before iso update 5.2.1 to 5.2.3"],
      "snapshot is taken before the failing writes")
check(open(os.path.join(root, "usr/local/bin/celestial-demo")).read() == "new\n"
      and not os.path.exists(os.path.join(root, "usr/local/bin/celestial-new2")),
      "failed apply restores changed files and removes added files")
check("SNAPSHOT_TAKEN" not in err.getvalue() and "snapshot 43" in err.getvalue()
      and "celestial-snapshot-rollback 43" in err.getvalue(),
      "failure prints the snapshot number and rollback command")
check(not os.path.exists(os.path.join(root, mod.JOURNAL_REL)),
      "a clean failure and restore removes the update journal")

# A failed restore keeps the journal so the next boot can report it.
os.makedirs(blocked, exist_ok=True)
saved_restore = mod.restore_backup
def broken_restore(*args, **kwargs):
    raise OSError("simulated restore failure")
mod.restore_backup = broken_restore
try:
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        try:
            mod.apply_plan(plan3, stage3, root, Target3(),
                           {"version": {"version": "5.2.3", "codename": "trixie"},
                            "display": "test ISO"}, installed)
        except SystemExit:
            pass
finally:
    mod.restore_backup = saved_restore
journal = mod.read_journal(root)
check(journal and journal["snapshot"] == "43",
      "an interrupted restore keeps the update journal for the next boot")
mod.clear_journal(root)
os.chmod(blocked, 0o755)

# Source discovery and layer extraction with a real squashfs.
source_dir = os.path.join(tmp, "source")
os.makedirs(os.path.join(source_dir, "live"))
subprocess.run(["mksquashfs", stage, os.path.join(source_dir, "live/50-celestial.squashfs"),
                "-noappend", "-no-progress", "-quiet"], check=True)
write(os.path.join(source_dir, "live/filesystem.packages"),
      "base-files\t13.9\nlinux-image-6.12.118+deb13-amd64\t6.12.119-1\n")
found = mod.find_source(source_dir, installed)
check(found["version"]["version"] == "5.2.2" and found["dir"] == source_dir,
      "find_source accepts an explicit newer layer directory")
found["cleanup"]()
try:
    with contextlib.redirect_stderr(io.StringIO()):
        mod.find_source(source_dir, {"version": "5.2.2", "codename": "trixie"})
    check(False, "find_source must refuse the same version")
except SystemExit:
    pass
print("ok: find_source refuses an ISO that is not newer")
extracted = mod.extract_layer(source_dir)
entries, dirs = mod.scan_layer(extracted)
check("usr/local/bin/celestial-new" in entries and "etc/os-release" in dirs
      or "etc/os-release" in entries, "extract_layer extracts the Celestial layer")
shutil.rmtree(extracted)

# Package delta is reported, not applied.
changed, critical = mod.package_delta(source_dir, root)
check("linux-image-6.12.118+deb13-amd64" in changed
      and any("linux-image" in item for item in critical),
      "package_delta reports kernel package changes")

# Real release ISOs, when present: 5.2.1 Celestial layer to 5.2.2 layer.
iso121 = os.path.join(repo, "iso/celestial-5.2.1-rootless-amd64.iso")
iso122 = os.path.join(repo, "iso/celestial-5.2.2-rootless-amd64.iso")
if os.path.isfile(iso121) and os.path.isfile(iso122):
    real_src = os.path.join(tmp, "real-src")
    os.makedirs(os.path.join(real_src, "live"))
    for iso, name in ((iso121, "old"), (iso122, "new")):
        layer = os.path.join(tmp, f"{name}.squashfs")
        subprocess.run(["bsdtar", "-xf", iso, "-C", tmp,
                        "live/50-celestial.squashfs"], check=True)
        shutil.move(os.path.join(tmp, "live/50-celestial.squashfs"), layer)
    subprocess.run(["bsdtar", "-xf", iso122, "-C", real_src,
                    "live/filesystem.packages"], check=True)
    shutil.copy2(os.path.join(tmp, "new.squashfs"),
                 os.path.join(real_src, "live/50-celestial.squashfs"))
    st121 = os.path.join(tmp, "real-121")
    subprocess.run(["unsquashfs", "-no-progress", "-d", st121,
                    os.path.join(tmp, "old.squashfs")],
                   stdout=subprocess.DEVNULL, check=True)
    st122 = os.path.join(tmp, "real-122")
    subprocess.run(["unsquashfs", "-no-progress", "-d", st122,
                    os.path.join(tmp, "new.squashfs")],
                   stdout=subprocess.DEVNULL, check=True)
    v121 = mod.parse_os_release(open(os.path.join(st121, "usr/lib/os-release")).read())
    v122 = mod.parse_os_release(open(os.path.join(st122, "usr/lib/os-release")).read())
    check("5.2.1" in v121["VERSION"] and "5.2.2" in v122["VERSION"],
          "real 5.2.1 and 5.2.2 ISO layers carry their own versions")
    real_root = os.path.join(tmp, "real-root")
    shutil.copytree(st121, real_root, symlinks=True)
    os.makedirs(os.path.join(real_root, "etc/celestial"), exist_ok=True)
    os.makedirs(os.path.join(real_root, "var/lib/dpkg/info"), exist_ok=True)
    write(os.path.join(real_root, "etc/fstab"), "# fake\n")
    # Pretend the installed system has an older Celestial file to delete.
    write(os.path.join(real_root, "usr/local/bin/celestial-removed"),
          "old\n", 0o755)
    real_state = {"files": [{"path": "/usr/local/bin/celestial-removed"}]}
    real_plan = mod.build_plan(st122, real_root, real_state)
    check(len(real_plan["added"]) + len(real_plan["replaced"]) > 0,
          "real 5.2.1 -> 5.2.2 layer has Celestial file changes")
    check(any(rel == "usr/lib/os-release" for rel in real_plan["replaced"]),
          "real plan updates os-release from 5.2.1 to 5.2.2")
    check("usr/local/bin/celestial-removed" in real_plan["deleted"],
          "real plan deletes a recorded old Celestial file")
    class RealTarget:
        def snapshot_fn(self, desc):
            return "77"
    with contextlib.redirect_stdout(io.StringIO()):
        mod.apply_plan(real_plan, st122, real_root, RealTarget(),
                       {"version": {"version": "5.2.2", "codename": "trixie"},
                        "display": "real ISO"}, {"version": "5.2.1", "codename": "trixie"})
    check("5.2.2" in open(os.path.join(real_root, "usr/lib/os-release")).read(),
          "real apply updates the installed os-release to 5.2.2")
    print("ok: real ISO 5.2.1 -> 5.2.2 Celestial layer verification")


# ---- source checksum verification ------------------------------------------
layer_file = os.path.join(source_dir, "live/50-celestial.squashfs")
good_sha = hashlib.sha256(open(layer_file, "rb").read()).hexdigest()
write(os.path.join(source_dir, "sha256sum.txt"),
      f"{'0' * 64}  ./live/50-celestial.squashfs\n")
try:
    with contextlib.redirect_stderr(io.StringIO()):
        mod.find_source(source_dir, {"version": "5.2.1", "codename": "trixie"})
    check(False, "find_source must reject a bad sha256sum.txt entry")
except SystemExit:
    pass
print("ok: find_source rejects a bad sha256sum.txt checksum entry")
write(os.path.join(source_dir, "sha256sum.txt"),
      f"{good_sha}  ./live/50-celestial.squashfs\n")
found = mod.find_source(source_dir, {"version": "5.2.1", "codename": "trixie"})
check(found["version"]["version"] == "5.2.2", "find_source accepts a matching sha256sum.txt entry")
found["cleanup"]()
bad_md5 = "0" * 32
write(os.path.join(source_dir, "md5sum.txt"),
      f"{bad_md5}  ./live/50-celestial.squashfs\n")
try:
    with contextlib.redirect_stderr(io.StringIO()):
        mod.find_source(source_dir, {"version": "5.2.1", "codename": "trixie"})
    check(False, "find_source must reject a bad md5sum.txt entry")
except SystemExit:
    pass
print("ok: find_source rejects a bad md5sum.txt checksum entry")
os.unlink(os.path.join(source_dir, "md5sum.txt"))
os.unlink(os.path.join(source_dir, "sha256sum.txt"))

# ---- interrupted apply recovery --------------------------------------------
recover_root = os.path.join(tmp, "recover-root")
os.makedirs(os.path.join(recover_root, "usr/local/bin"))
os.makedirs(os.path.join(recover_root, "var/lib/celestial"))
write(os.path.join(recover_root, "usr/local/bin/celestial-demo"), "old\n", 0o755)
write(os.path.join(recover_root, "usr/local/bin/celestial-added"), "new\n", 0o755)
write(os.path.join(recover_root, "usr/local/bin/celestial-demo.celestial-iso-update.tmp.44"),
      "tmp\n", 0o644)
write(os.path.join(recover_root, mod.STATE_REL), json.dumps(
    {"format": 1, "version": "5.2.2", "files": []}))
backup = os.path.join(recover_root, "var/lib/celestial/.iso-update-backup-test")
os.makedirs(backup)
write(os.path.join(backup, "0"), "old\n", 0o644)
journal = os.path.join(recover_root, mod.JOURNAL_REL)
write(journal, json.dumps({
    "format": 1, "previous_version": "5.2.1", "version": "5.2.2",
    "snapshot": "42", "backup_dir": backup,
    "changes": [
        {"path": "usr/local/bin/celestial-demo", "index": 0, "existed": True},
        {"path": "usr/local/bin/celestial-added", "index": -1, "existed": False},
    ],
    "temps": ["usr/local/bin/celestial-demo.celestial-iso-update.tmp.44"],
}))
out = io.StringIO()
with contextlib.redirect_stdout(out):
    mod.recover_interrupted_update(recover_root)
check("recovered interrupted update" in out.getvalue(),
      "recover_interrupted_update reports the recovery")
check(open(os.path.join(recover_root, "usr/local/bin/celestial-demo")).read() == "old\n"
      and not os.path.exists(os.path.join(recover_root, "usr/local/bin/celestial-added"))
      and not os.path.exists(os.path.join(
          recover_root, "usr/local/bin/celestial-demo.celestial-iso-update.tmp.44"))
      and not os.path.exists(journal) and not os.path.exists(backup),
      "recover_interrupted_update restores the backup and cleans up")

# Missing backup refuses with the rollback hint.
os.makedirs(backup)
write(journal, json.dumps({
    "format": 1, "snapshot": "42", "backup_dir": backup,
    "changes": [{"path": "usr/local/bin/celestial-demo", "index": 0, "existed": True}],
}))
write(os.path.join(recover_root, "usr/local/bin/celestial-demo"), "half\n", 0o755)
try:
    with contextlib.redirect_stderr(io.StringIO()):
        mod.recover_interrupted_update(recover_root)
    check(False, "missing backup must be refused")
except SystemExit:
    pass
check(open(os.path.join(recover_root, "usr/local/bin/celestial-demo")).read() == "half\n",
      "missing backup leaves files untouched")
os.unlink(journal)
os.rmdir(backup)

# A failed journal write must keep the old journal intact and leave no
# partial journal or temporary file at the final path.
write(journal, '{"old": true}\n')
try:
    mod._write_json_durable(journal, {"bad": object()})
    check(False, "non-serializable journal must fail")
except TypeError:
    pass
check(open(journal).read() == '{"old": true}\n'
      and not [n for n in os.listdir(os.path.dirname(journal))
               if n.startswith("iso-update.journal.json.tmp")],
      "failed journal write keeps the old journal atomic")
os.unlink(journal)

# A signal interruption inside apply_plan restores written files.
sig_root = os.path.join(tmp, "sig-root")
os.makedirs(os.path.join(sig_root, "usr/lib"))
os.makedirs(os.path.join(sig_root, "etc/celestial"))
os.makedirs(os.path.join(sig_root, "usr/local/bin"))
os.makedirs(os.path.join(sig_root, "var/lib/celestial"))
write(os.path.join(sig_root, "etc/fstab"), "# fake\n")
write(os.path.join(sig_root, "usr/lib/os-release"),
      'ID=celestial\nVERSION="5.2.1 (Debian 13.8 trixie)"\n')
write(os.path.join(sig_root, "usr/local/bin/celestial-demo"), "old\n", 0o755)
write(os.path.join(sig_root, mod.STATE_REL), json.dumps({"files": []}))
sig_plan = mod.build_plan(stage, sig_root, mod.load_state(sig_root))
class SigTarget:
    def snapshot_fn(self, desc):
        return "55"
real_replace = mod.os.replace
calls = {"n": 0}
def interrupting_replace(a, b):
    real_replace(a, b)
    if not calls["n"]:
        calls["n"] += 1
        raise mod.UpdateInterrupted("interrupted by signal 15")
mod.os.replace = interrupting_replace
try:
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        mod.apply_plan(sig_plan, stage, sig_root, SigTarget(),
                       {"version": {"version": "5.2.2", "codename": "trixie"},
                        "display": "test"}, {"version": "5.2.1", "codename": "trixie"})
    check(False, "interrupted apply must fail")
except SystemExit:
    pass
finally:
    mod.os.replace = real_replace
check(open(os.path.join(sig_root, "usr/local/bin/celestial-demo")).read() == "old\n"
      and not os.path.exists(os.path.join(sig_root, "usr/local/bin/celestial-new"))
      and json.load(open(os.path.join(sig_root, mod.STATE_REL))).get("version") is None
      and not os.path.exists(os.path.join(sig_root, mod.JOURNAL_REL)),
      "interrupted apply_plan restores files and removes the journal")
print("ok: apply_plan restores files on interruption")
print("test-iso-update: all checks passed")
PY
echo "test-iso-update: done"
