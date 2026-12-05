#!/usr/bin/env bash
# Write the release asset for a built ISO.
#
# GitHub rejects a release asset of 2 GiB or more, so the 4.7 GB image is not
# stored on the code host: it is published as a single file from the Internet
# Archive, and the release carries only SHA512SUMS, whose one line names that
# file and its sha512. This writes the checksum next to the ISO and deletes the
# parts and REASSEMBLE.txt that releases before 5.0.0 shipped.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

ISO=""

usage() {
	cat <<'EOF'
Usage: scripts/release-assets.sh [ISO] [--help]

Prepare the release asset for a built ISO.

The image is published as one file from the Internet Archive, so nothing is
split; the GitHub release carries only the checksum that names it.

Options:
  ISO               image to checksum (default: the newest iso/*.iso)
  --help            show this help

Output, next to the ISO:
  SHA512SUMS        one line: the sha512 of the whole image

Stale <name>.part-aa, .part-ab, ... and REASSEMBLE.txt from an older split
run are deleted.
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	-*)
		echo "release-assets: unknown option: $1" >&2
		usage >&2
		exit 2
		;;
	*)
		[ -z "$ISO" ] || {
			echo "release-assets: only one ISO at a time" >&2
			exit 2
		}
		ISO=$1
		;;
	esac
	shift
done

die() {
	echo "release-assets: $*" >&2
	exit 1
}

if [ -z "$ISO" ]; then
	ISO=$(ls -t iso/*.iso 2>/dev/null | head -n1 || true)
fi
[ -n "$ISO" ] && [ -f "$ISO" ] || die "no ISO given and none found under iso/"

dir=$(dirname "$ISO")
name=$(basename "$ISO")
size=$(stat -c %s "$ISO")
[ "$size" -gt 0 ] || die "$ISO is empty"

cd "$dir"
rm -f "$name".part-* REASSEMBLE.txt

sha512sum "$name" >SHA512SUMS
sum=$(cut -d' ' -f1 SHA512SUMS)
echo "release-assets: $name ($size bytes)"
echo "release-assets: wrote SHA512SUMS with sha512 $sum"

cat <<EOF

Upload the image to the Internet Archive item that serves it, then attach the
checksum to the release:

    gh release upload v<version> $dir/SHA512SUMS --clobber

The release notes link to the item's file directly:

    https://archive.org/download/<identifier>/$name
EOF
