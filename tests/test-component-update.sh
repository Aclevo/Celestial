#!/bin/bash
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d)
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "test-component-update: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

python3 - "$REPO" "$T" <<'PY'
import hashlib, importlib.machinery, importlib.util, json, os, shutil, stat, sys
repo, tmp = sys.argv[1], sys.argv[2]
mod_path = os.path.join(repo, "config/includes.chroot/usr/local/sbin/celestial-component-apply")
loader = importlib.machinery.SourceFileLoader("apply", mod_path)
spec = importlib.util.spec_from_loader("apply", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

fails = []
def check(cond, msg):
    if not cond:
        fails.append(msg)
        raise SystemExit("FAIL: " + msg)
    print("ok:", msg)

# Unsafe paths and deny list.
for bad in ("relative", "/", "/a/../b", "/a//b", "/a\n"):
    try:
        mod.rel_no_slash(bad)
        check(False, f"reject unsafe path {bad!r}")
    except SystemExit:
        pass
check(mod.denied("usr/lib/modules/6.1/k.ko"), "deny kernel layer path")
check(mod.denied("boot/vmlinuz"), "deny boot path")
check(not mod.denied("usr/local/bin/celestial"), "allow Celestial script path")

def sha(data):
    return hashlib.sha256(data).hexdigest()

# Hash and extracted-file verification.
stage = os.path.join(tmp, "stage")
os.makedirs(os.path.join(stage, "usr/local/bin"), exist_ok=True)
with open(os.path.join(stage, "usr/local/bin/celestial"), "wb") as fh:
    fh.write(b"new\n")
os.chmod(os.path.join(stage, "usr/local/bin/celestial"), 0o755)
entry = {"path": "/usr/local/bin/celestial", "type": "f", "mode": "755",
         "uid": 0, "gid": 0, "sha256": sha(b"new\n")}
manifest = {"format": 1, "name": "celestial-test", "version": "2",
            "min_base": "5.0", "max_base": "5.9", "files": [entry],
            "deletes": [], "squashfs_sha256": "x" * 64}
mod.verify_extracted(stage, manifest)
check(True, "verify extracted file hashes and modes")
with open(os.path.join(stage, "usr/local/bin/extra"), "wb") as fh:
    fh.write(b"extra")
try:
    mod.verify_extracted(stage, manifest)
    check(False, "reject extra component file")
except SystemExit:
    pass
os.unlink(os.path.join(stage, "usr/local/bin/extra"))
manifest_bad = json.loads(json.dumps(manifest))
manifest_bad["files"][0]["sha256"] = "0" * 64
try:
    mod.verify_extracted(stage, manifest_bad)
    check(False, "reject wrong hash")
except SystemExit:
    pass
print("ok: reject extra file and wrong hash")

# Build a real component squashfs + unsigned manifest with the build command.
owned = os.path.join(tmp, "owned")
inp = os.path.join(tmp, "component")
os.makedirs(os.path.join(owned, "usr/local/bin"))
os.makedirs(os.path.join(inp, "usr/local/bin"))
with open(os.path.join(owned, "usr/local/bin/celestial-demo"), "w") as fh:
    fh.write("v2\n")
with open(os.path.join(inp, "usr/local/bin/celestial-demo"), "w") as fh:
    fh.write("v2\n")
os.chmod(os.path.join(inp, "usr/local/bin/celestial-demo"), 0o755)
outdir = os.path.join(tmp, "out")
res = os.system(
    f"{repo}/scripts/build-component.sh demo 2 {inp} --owned-root {owned} "
    f"--output {outdir} --unsigned >/dev/null"
)
check(res == 0, "build-component creates a component squashfs and manifest")
manifest_path = os.path.join(outdir, "demo-2.manifest.json")
sq = os.path.join(outdir, "demo-2.squashfs")
with open(manifest_path) as fh:
    built = json.load(fh)
check(built["files"][0]["path"] == "/usr/local/bin/celestial-demo", "manifest has component file")
check(built["squashfs_sha256"] == sha(open(sq, "rb").read()), "manifest has squashfs hash")

# Previous manifest drives deletions.
previous = os.path.join(outdir, "demo-1.manifest.json")
with open(previous, "w") as fh:
    json.dump({"files": [
        {"path": "/usr/local/bin/celestial-demo"},
        {"path": "/usr/local/bin/celestial-old"},
    ]}, fh)
res = os.system(
    f"{repo}/scripts/build-component.sh demo 2 {inp} --owned-root {owned} "
    f"--output {outdir} --previous {previous} --unsigned >/dev/null"
)
check(res == 0, "build-component with previous manifest")
with open(manifest_path) as fh:
    built = json.load(fh)
check(built["deletes"] == ["/usr/local/bin/celestial-old"],
      "missing previous file becomes a delete")

# Apply to a fake root, including deletion and state recording.
root = os.path.join(tmp, "root")
bin_dir = os.path.join(root, "usr/local/bin")
os.makedirs(bin_dir)
os.makedirs(os.path.join(root, "usr/lib"))
os.makedirs(os.path.join(root, "var/lib/celestial/components"))
with open(os.path.join(root, "usr/lib/os-release"), "w") as fh:
    fh.write('VERSION="5.2 (Debian 13.8 trixie)"\n')
with open(os.path.join(bin_dir, "celestial-demo"), "w") as fh:
    fh.write("old\n")
with open(os.path.join(bin_dir, "celestial-old"), "w") as fh:
    fh.write("old-old\n")
with open(os.path.join(root, "var/lib/celestial/components/demo.json"), "w") as fh:
    json.dump({"name": "demo", "version": "1", "files": [
        {"path": "/usr/local/bin/celestial-demo"},
        {"path": "/usr/local/bin/celestial-old"},
    ]}, fh)

# Monkeypatch system checks for the unit test only.
mod.dpkg_owned = lambda p: False
mod.current_fs_type = lambda root: "btrfs"
mod.is_live_environment = lambda root: False
mod.snapshot_root = lambda name, version: "42"
mod.reload_services = lambda manifest: None
built["deletes"] = ["/usr/local/bin/celestial-old"]
with open(manifest_path, "w") as fh:
    json.dump(built, fh)
stage_root = os.path.join(tmp, "applystage")
os.makedirs(os.path.join(stage_root, "usr/local/bin"))
shutil.copy2(os.path.join(inp, "usr/local/bin/celestial-demo"),
             os.path.join(stage_root, "usr/local/bin/celestial-demo"))
# Verify then apply with the extracted stage.
mod.verify_extracted(stage_root, built)
mod.apply_component(built, manifest_path, stage_root, sq, root, True)
check(open(os.path.join(bin_dir, "celestial-demo")).read() == "v2\n",
      "apply replaces a Celestial file")
check(not os.path.exists(os.path.join(bin_dir, "celestial-old")),
      "apply deletes a file from the previous manifest")
state = json.load(open(os.path.join(root, "var/lib/celestial/components/demo.json")))
check(state["version"] == "2" and state["snapshot"] == "42",
      "apply records version and snapshot")

# Failed apply restores the file it changed.
with open(os.path.join(bin_dir, "celestial-demo"), "w") as fh:
    fh.write("old2\n")
blocked = os.path.join(bin_dir, "blocked")
os.makedirs(blocked)
os.chmod(blocked, 0o555)
fail_entry = {"path": "/usr/local/bin/blocked/fail", "type": "f", "mode": "644",
              "uid": 0, "gid": 0, "sha256": sha(b"fail\n")}
stage2 = os.path.join(tmp, "stage2")
os.makedirs(os.path.join(stage2, "usr/local/bin/blocked"), exist_ok=True)
with open(os.path.join(stage2, "usr/local/bin/blocked/fail"), "wb") as fh:
    fh.write(b"fail\n")
# Ensure demo is written before the blocked path.
good_entry = {"path": "/usr/local/bin/celestial-demo", "type": "f", "mode": "644",
              "uid": 0, "gid": 0, "sha256": sha(b"v3\n")}
stage2 = os.path.join(tmp, "stage2")
os.makedirs(os.path.join(stage2, "usr/local/bin/blocked"), exist_ok=True)
with open(os.path.join(stage2, "usr/local/bin/celestial-demo"), "wb") as fh:
    fh.write(b"v3\n")
# Restore state so deletes list is valid and no deletions occur.
built2 = json.loads(json.dumps(built))
built2["version"] = "3"
built2["files"] = [good_entry, fail_entry]
built2["deletes"] = []
mod.verify_extracted(stage2, built2)
try:
    mod.apply_component(built2, manifest_path, stage2, sq, root, True)
    check(False, "blocked apply must fail")
except PermissionError:
    pass
check(open(os.path.join(bin_dir, "celestial-demo")).read() == "old2\n",
      "failed apply restores the previous file content")
os.chmod(blocked, 0o755)
print("ok: apply rollback restores changed paths")

# A damaged state file gives a clear error, not a traceback.
state_path = os.path.join(root, "var/lib/celestial/components/demo.json")
good_state = open(state_path).read()
with open(state_path, "w") as fh:
    fh.write("{not json")
try:
    mod.load_state(root, "demo")
    check(False, "damaged state must be refused")
except SystemExit as exc:
    check(exc.code == 1, "damaged state exits 1")
with open(state_path, "w") as fh:
    fh.write(good_state)
print("ok: damaged component state is refused cleanly")

# An interrupted apply journal restores old files, old state, and removes
# stale temp files and the backup staging directory.
mod.STAGE_PARENT = tmp
stage_dir = mod.tempfile.mkdtemp(prefix="celestial-component-", dir=tmp)
backup_dir = os.path.join(stage_dir, "root", ".backup")
os.makedirs(backup_dir)
target_rel = "usr/local/bin/celestial-demo"
target = os.path.join(root, target_rel)
with open(target, "w") as fh:
    fh.write("partial-new\n")
stale = target + ".celestial-component.tmp.99999"
with open(stale, "w") as fh:
    fh.write("junk")
state_rel = "var/lib/celestial/components/demo.json"
with open(os.path.join(backup_dir, "0"), "w") as fh:
    fh.write("old3\n")
with open(os.path.join(backup_dir, "1"), "w") as fh:
    fh.write(good_state)
with open(state_path, "w") as fh:
    fh.write('{"name": "demo", "version": "99", "files": []}')
journal_path = os.path.join(root, "var/lib/celestial/components/demo.journal.json")
journal = {"name": "demo", "version": "4", "snapshot": "43",
           "backup_dir": backup_dir,
           "changes": [
               {"path": "/" + target_rel, "action": "write", "index": 0, "existed": True},
               {"path": "/" + state_rel, "action": "write", "index": 1, "existed": True},
           ]}
with open(journal_path, "w") as fh:
    json.dump(journal, fh)
mod.recover_stale_journals(root)
check(open(target).read() == "old3\n", "interrupted apply restores old file")
check(open(state_path).read() == good_state, "interrupted apply restores old state")
check(not os.path.exists(stale), "interrupted apply removes stale temp file")
check(not os.path.exists(journal_path), "interrupted apply removes its journal")
check(not os.path.exists(stage_dir), "interrupted apply removes backup stage")
print("ok: interrupted apply journal is recovered")

# A kill during journal writing leaves only a temp file; a later apply cleans it.
orphan_j = os.path.join(root, "var/lib/celestial/components/.demo.journal.tmp.12345")
orphan_s = os.path.join(root, "var/lib/celestial/components/.demo.json.tmp.12345")
for p in (orphan_j, orphan_s):
    with open(p, "w") as fh:
        fh.write("partial")
mod.recover_stale_journals(root)
check(not os.path.exists(orphan_j), "orphan temp journal removed")
check(not os.path.exists(orphan_s), "orphan temp state removed")
print("ok: orphan journal temp files are cleaned")

# A damaged journal and a journal with a missing backup are refused cleanly.
with open(journal_path, "w") as fh:
    fh.write("{bad")
try:
    mod.recover_stale_journals(root)
    check(False, "damaged journal must be refused")
except SystemExit as exc:
    check(exc.code == 1, "damaged journal exits 1")
with open(journal_path, "w") as fh:
    json.dump({"name": "demo", "snapshot": "44", "changes": [],
               "backup_dir": os.path.join(tmp, "gone", ".backup")}, fh)
try:
    mod.recover_stale_journals(root)
    check(False, "missing backup must be refused")
except SystemExit as exc:
    check(exc.code == 1, "missing backup exits 1")
os.unlink(journal_path)
print("ok: damaged journal and missing backup are refused cleanly")
PY
echo "test-component-update: all checks passed"
