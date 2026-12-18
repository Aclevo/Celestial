#!/bin/bash
# Build a Celestial component squashfs and signed manifest.
#
# usage: scripts/build-component.sh NAME VERSION INPUT_DIR [options]
#   --previous MANIFEST   previous manifest; files missing now become deletes
#   --owned-root DIR      Celestial source root (default config/includes.chroot)
#   --output DIR          output directory (default ./component-output)
#   --base-version VER    base version this component targets (default Makefile)
#   --min-base VER        minimum compatible Celestial base
#   --max-base VER        maximum compatible Celestial base
#   --sign-key KEY        GPG key for the detached manifest signature
#   --unsigned            allow an unsigned manifest for local tests
#
# Every input path must exist in --owned-root, so component updates can only
# carry Celestial source files. The installed-system tool also refuses paths
# that dpkg owns.
set -euo pipefail
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"
. "$REPO_ROOT/scripts/lib/tool.sh"

[ $# -ge 3 ] || { sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
NAME=$1
VERSION=$2
INPUT=$3
shift 3
PREVIOUS=
OWNED_ROOT=$REPO_ROOT/config/includes.chroot
OUTDIR=$REPO_ROOT/component-output
BASE_VERSION=$(grep -oP '(?<=^CELESTIAL_VERSION \?= ).*' Makefile 2>/dev/null || echo 5.2.1)
MIN_BASE=
MAX_BASE=
SIGN_KEY=
UNSIGNED=0
while [ $# -gt 0 ]; do
	case $1 in
	--previous) PREVIOUS=${2:?}; shift ;;
	--owned-root) OWNED_ROOT=${2:?}; shift ;;
	--output) OUTDIR=${2:?}; shift ;;
	--base-version) BASE_VERSION=${2:?}; shift ;;
	--min-base) MIN_BASE=${2:?}; shift ;;
	--max-base) MAX_BASE=${2:?}; shift ;;
	--sign-key) SIGN_KEY=${2:?}; shift ;;
	--unsigned) UNSIGNED=1 ;;
	*) echo "build-component: unknown argument: $1" >&2; exit 1 ;;
	esac
	shift
done
[ -d "$INPUT" ] || { echo "build-component: no input directory $INPUT" >&2; exit 1; }
[ -d "$OWNED_ROOT" ] || { echo "build-component: no owned root $OWNED_ROOT" >&2; exit 1; }
if [ "$UNSIGNED" -eq 0 ] && [ -z "$SIGN_KEY" ]; then
	echo "build-component: pass --sign-key KEY, or --unsigned for a local test" >&2
	exit 1
fi
command -v python3 >/dev/null 2>&1 || { echo "build-component: python3 is required" >&2; exit 1; }
TOOL_IMAGE=$(celestial_tool_image)
mkdir -p "$OUTDIR"
OUTDIR=$(cd "$OUTDIR" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

python3 - "$INPUT" "$OWNED_ROOT" "$WORK/files.json" <<'PY'
import hashlib, json, os, stat, sys
src, owned, out = sys.argv[1], sys.argv[2], sys.argv[3]
files = []
for current, dirs, names in os.walk(src):
    dirs.sort(); names.sort()
    for name in names:
        full = os.path.join(current, name)
        rel = os.path.relpath(full, src).replace(os.sep, "/")
        if not os.path.lexists(os.path.join(owned, rel)):
            raise SystemExit(f"build-component: /{rel} is not a Celestial source file in {owned}")
        st = os.lstat(full)
        path = "/" + rel
        if stat.S_ISLNK(st.st_mode):
            target = os.readlink(full)
            files.append({"path": path, "type": "l", "mode": "777",
                          "uid": 0, "gid": 0,
                          "sha256": hashlib.sha256(target.encode("utf-8", "surrogateescape")).hexdigest(),
                          "link": target})
        elif stat.S_ISREG(st.st_mode):
            h = hashlib.sha256()
            with open(full, "rb") as fh:
                for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                    h.update(chunk)
            files.append({"path": path, "type": "f",
                          "mode": format(stat.S_IMODE(st.st_mode), "o"),
                          "uid": 0, "gid": 0, "sha256": h.hexdigest()})
        else:
            raise SystemExit(f"build-component: /{rel} is not a file or symlink")
files.sort(key=lambda e: e["path"])
with open(out, "w", encoding="utf-8") as fh:
    json.dump(files, fh, indent=1, sort_keys=True)
    fh.write("\n")
PY

SQ_NAME="${NAME}-${VERSION}.squashfs"
MAN_NAME="${NAME}-${VERSION}.manifest.json"
SQ=$OUTDIR/$SQ_NAME
MAN=$OUTDIR/$MAN_NAME
podman run --rm -v "$INPUT":/src:ro -v "$OUTDIR":/out "$TOOL_IMAGE" bash -c "
	set -eu
	mksquashfs /src /out/.$SQ_NAME -comp zstd -Xcompression-level 15 \
		-processors \"\$(nproc)\" -noappend -no-progress -all-root" >/dev/null
mv -f "$OUTDIR/.$SQ_NAME" "$SQ"

python3 - "$NAME" "$VERSION" "$MIN_BASE" "$MAX_BASE" "$BASE_VERSION" \
	"$WORK/files.json" "$SQ" "$MAN" "${PREVIOUS:-}" <<'PY'
import hashlib, json, os, sys
name, version, min_base, max_base, base_version, files_json, sq, man_path, previous = sys.argv[1:10]
with open(files_json, encoding="utf-8") as fh:
    files = json.load(fh)
h = hashlib.sha256()
with open(sq, "rb") as fh:
    for chunk in iter(lambda: fh.read(1024 * 1024), b""):
        h.update(chunk)
deletes = []
if previous:
    with open(previous, encoding="utf-8") as fh:
        prev = json.load(fh)
    now = {e["path"] for e in files}
    deletes = sorted(e["path"] for e in prev.get("files", []) if e["path"] not in now)
manifest = {
    "format": 1,
    "name": name,
    "version": version,
    "base_version": base_version,
    "min_base": min_base,
    "max_base": max_base,
    "squashfs_sha256": h.hexdigest(),
    "files": files,
    "deletes": deletes,
}
with open(man_path, "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, indent=1, sort_keys=True)
    fh.write("\n")
print(f"build-component: {len(files)} files, {len(deletes)} deletes")
PY

if [ "$UNSIGNED" -eq 0 ]; then
	[ -n "$SIGN_KEY" ] || { echo "build-component: no signing key" >&2; exit 1; }
	gpg --batch --yes --local-user "$SIGN_KEY" --detach-sign --armor \
		-o "$MAN.asc" "$MAN"
else
	rm -f "$MAN.asc"
fi
echo "$SQ"
echo "$MAN"
