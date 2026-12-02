#!/bin/bash
# Fail the build when the shipped package manifest does not describe the sealed
# rootfs.
#
# binary_manifest copies chroot.packages.live into binary/live/filesystem.packages,
# and only the chroot stage writes that file. Re-sealing a chroot that was
# repaired or changed since the last chroot stage with `lb binary` therefore
# publishes the package list of an older rootfs: the 5.0.0 ISO listed 112
# packages that were not installed and omitted 41 that were. auto/build records
# the list from the chroot that is about to be sealed, and this check proves the
# record that ships.
#
# usage: scripts/check-package-manifest.sh [filesystem.squashfs] [manifest]
set -eu

die() {
	echo "check-package-manifest: $*" >&2
	exit 1
}

SQUASHFS=${1:-binary/live/filesystem.squashfs}
MANIFEST=${2:-$(dirname -- "$0")/../binary/live/filesystem.packages}

[ -f "$SQUASHFS" ] || die "no squashfs at '$SQUASHFS' (did the binary stage run?)"
[ -r "$MANIFEST" ] || die "no manifest at '$MANIFEST'"
command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"

# dpkg-query -W prints "package<TAB>version" for every installed package, which
# is what the chroot stage records; render the same list from the image. It also
# qualifies the name with the architecture for Multi-Arch: same packages, so the
# rendering has to do the same to match.
installed=$(unsquashfs -cat "$SQUASHFS" var/lib/dpkg/status 2>/dev/null | awk '
	BEGIN { RS = "" }
	{
		package = ""; version = ""; status = ""; multi = ""; arch = ""
		n = split($0, line, "\n")
		for (i = 1; i <= n; i++) {
			if (line[i] ~ /^Package: /) package = substr(line[i], 10)
			else if (line[i] ~ /^Version: /) version = substr(line[i], 10)
			else if (line[i] ~ /^Status: /) status = substr(line[i], 9)
			else if (line[i] ~ /^Multi-Arch: /) multi = substr(line[i], 13)
			else if (line[i] ~ /^Architecture: /) arch = substr(line[i], 15)
		}
		if (status == "install ok installed" && package != "") {
			if (multi == "same") package = package ":" arch
			printf "%s\t%s\n", package, version
		}
	}') || die "cannot read /var/lib/dpkg/status from $SQUASHFS"
[ -n "$installed" ] || die "no installed package found in $SQUASHFS"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '%s\n' "$installed" | sort >"$work/image"
sort "$MANIFEST" >"$work/manifest"

# A package whose version changed appears in both lists, which is the point:
# the manifest is meant to be an exact record of what the image contains.
not_listed=$(comm -13 "$work/manifest" "$work/image")
not_installed=$(comm -23 "$work/manifest" "$work/image")

if [ -n "$not_listed" ] || [ -n "$not_installed" ]; then
	total=$(printf '%s\n%s\n' "$not_listed" "$not_installed" | grep -c .)
	if [ -n "$not_listed" ]; then
		echo "  INSTALLED, NOT IN MANIFEST:" >&2
		sed 's/^/            /' <<<"$not_listed" | head -8 >&2
	fi
	if [ -n "$not_installed" ]; then
		echo "  IN MANIFEST, NOT INSTALLED:" >&2
		sed 's/^/            /' <<<"$not_installed" | head -8 >&2
	fi
	die "$total entr(ies) differ between $MANIFEST and $SQUASHFS"
fi

echo "check-package-manifest: OK ($(grep -c . "$work/image") packages in $SQUASHFS)"
