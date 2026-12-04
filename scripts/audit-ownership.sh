#!/bin/bash
# Audit the ownership of a sealed rootfs against the metadata its packages ship.
#
# The build chroot is sometimes seeded from an unprivileged unsquashfs, which
# rewrites every uid/gid to the unpacking user; inside the build namespace that
# is indistinguishable from the root:root most files should have. dpkg restores
# whatever it re-unpacks, but it does not rewrite files it believes are already
# installed - conffiles and directories - so those keep the flattened ownership
# and break the services that need their group. A mode-only check cannot see it.
#
# Expected ownership comes from, in order of precedence:
#   1. the data.tar member of each package's .deb (what dpkg unpacks),
#   2. /var/lib/dpkg/statoverride from the image (what dpkg applies on top:
#      the setgid crontab, the dbus launch helper, the chrony spool, ...),
#   3. the expectations list (paths no package ships, such as /etc/shadow,
#      which Debian creates from a postinst).
# Only paths expected to be owned by a non-root user or group are compared: a
# flattened file looks exactly like a correct root:root one, so everything else
# is undecidable from metadata.
#
# usage: scripts/audit-ownership.sh <filesystem.squashfs> <deb-cache-dir> [expectations.list]
#
# The cache must hold the archives of the image's packages, because the installed
# dpkg database does not record ownership. To populate it, inside the image (or
# a chroot of it):
#   cd /var/cache/apt/archives
#   apt-get download $(dpkg-query -W -f='${Package}=${Version}\n')
set -eu

die() {
	echo "audit-ownership: $*" >&2
	exit 1
}

[ "$#" -ge 2 ] && [ "$#" -le 3 ] ||
	die "usage: $0 <filesystem.squashfs> <deb-cache-dir> [expectations.list]"

IMAGE=$1
DEBS=$2
EXPECT=${3:-$(dirname -- "$0")/../config/special-modes.list}

[ -f "$IMAGE" ] || die "no squashfs at '$IMAGE'"
[ -d "$DEBS" ] || die "no deb cache at '$DEBS'"
[ -r "$EXPECT" ] || die "no expectations list at '$EXPECT'"
command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"
command -v python3 >/dev/null 2>&1 || die "'python3' is required"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Actual ownership: "path<TAB>uid:gid", normalized to the archive form (no
# leading slash, colon separator) so the three sources join directly.
unsquashfs -lln "$IMAGE" 2>/dev/null | awk '
	{
		path = $6
		sub(/^squashfs-root/, "", path)
		sub(/^\//, "", path)
		ids = $2
		sub(/\//, ":", ids)
		if (path != "") printf "%s\t%s\n", path, ids
	}' >"$work/actual" || die "cannot list $IMAGE"
[ -s "$work/actual" ] || die "cannot list $IMAGE"

passwd_db=$(unsquashfs -cat "$IMAGE" etc/passwd 2>/dev/null) ||
	die "cannot read /etc/passwd from $IMAGE"
group_db=$(unsquashfs -cat "$IMAGE" etc/group 2>/dev/null) ||
	die "cannot read /etc/group from $IMAGE"

declare -A uid_of gid_of
while IFS=: read -r name _ id _; do uid_of[$name]=$id; done <<<"$passwd_db"
while IFS=: read -r name _ id _; do gid_of[$name]=$id; done <<<"$group_db"

# Expected ownership: the data.tar member of every archive records the uid/gid
# dpkg would install. Paths shipped by several packages keep the last value.
cat >"$work/deb-owners.py" <<'PY'
import bz2, gzip, io, lzma, subprocess, sys, tarfile


def data_members(path):
	"""Yield the data.tar member(s) of a .deb (an ar archive)."""
	with open(path, "rb") as f:
		if f.read(8) != b"!<arch>\n":
			return
		while True:
			header = f.read(60)
			if len(header) < 60:
				return
			name = header[:16].decode("ascii", "replace").strip().rstrip("/")
			size = int(header[48:58].decode("ascii").strip())
			payload = f.read(size)
			if size % 2:
				f.read(1)
			if name.startswith("data.tar"):
				yield name, payload


def decompress(name, payload):
	for suffix, fn in ((".xz", lzma.decompress), (".gz", gzip.decompress), (".bz2", bz2.decompress)):
		if name.endswith(suffix):
			return fn(payload)
	if name.endswith((".zst", ".zstd")):
		try:
			import zstandard
		except ImportError:
			return subprocess.run(
				["zstd", "-dc"], input=payload, stdout=subprocess.PIPE, check=True
			).stdout
		return zstandard.ZstdDecompressor().decompress(payload)
	return payload


for deb in sys.argv[1:]:
	try:
		for name, payload in data_members(deb):
			with tarfile.open(fileobj=io.BytesIO(decompress(name, payload)), mode="r:") as tar:
				for member in tar:
					path = member.name
					if path.startswith("./"):
						path = path[2:]
					elif path.startswith("/"):
						path = path[1:]
					if path and path != ".":
						sys.stdout.write(f"{path}\t{member.uid}:{member.gid}\n")
	except Exception as exc:  # a truncated download must not pass silently
		sys.stderr.write(f"audit-ownership: cannot read {deb}: {exc}\n")
		sys.exit(1)
PY
find "$DEBS" -maxdepth 2 -name '*.deb' -print0 | sort -z |
	xargs -0 -r python3 "$work/deb-owners.py" >"$work/expected"
[ -s "$work/expected" ] || die "no archives readable in '$DEBS'"

# Overrides win over the archive: statoverride first, the reviewed list last.
: >"$work/override"
unsquashfs -cat "$IMAGE" var/lib/dpkg/statoverride 2>/dev/null |
while read -r owner group _mode path; do
	[ -n "${path:-}" ] || continue
	printf '%s\t%s:%s\n' "${path#/}" "${uid_of[$owner]-}" "${gid_of[$group]-}"
done >>"$work/override" || true
while read -r path _mode owner group; do
	[ -n "${path:-}" ] || continue
	printf '%s\t%s:%s\n' "${path#/}" "${uid_of[$owner]-}" "${gid_of[$group]-}"
done < <(grep -v '^[[:space:]]*$' "$EXPECT") >>"$work/override"

awk -F'\t' '
	FILENAME == ARGV[1] { actual[$1] = $2; next }
	FILENAME == ARGV[2] { expected[$1] = $2; next }
	FILENAME == ARGV[3] { override[$1] = $2; next }
	END {
		for (path in override) expected[path] = override[path]
		for (path in expected) {
			if (expected[path] == "0:0") continue   # flattened == correct: undecidable
			if (!(path in actual)) continue          # pruned or never installed here
			compared++
			if (actual[path] != expected[path]) {
				printf "  WRONG     %s: %s (expected %s)\n", path, actual[path], expected[path] > "/dev/stderr"
				bad++
			}
		}
		if (compared == 0) {
			print "audit-ownership: no non-root expectation matched the image (path format changed?)" > "/dev/stderr"
			exit 2
		}
		printf "audit-ownership: %d non-root path(s) compared, %d deviation(s)\n", compared, bad + 0
		exit (bad + 0) > 0 ? 1 : 0
	}' "$work/actual" "$work/expected" "$work/override" ||
	die "ownership deviations found in $IMAGE"

echo "audit-ownership: OK (no ownership deviation in $IMAGE)"
