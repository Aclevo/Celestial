#!/usr/bin/env bash
# Split a built ISO into release assets GitHub will accept.
#
# GitHub rejects a release asset of 2 GiB or more, and the 5.0.0 image is about
# 4.7 GB, so the ISO is published as 1900 MiB parts plus a checksum file and a
# reassembly note. The whole image is still checksummed: download the parts,
# `cat celestial-*.iso.part-* > celestial-*.iso` and `sha512sum -c SHA512SUMS`
# proves both the split transport and the reassembled image.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

# 1900 MiB leaves headroom below GitHub's 2 GiB (2147483648 byte) asset limit.
PART_BYTES=$((1900 * 1024 * 1024))
VERIFY=1
ISO=""

usage() {
	cat <<'EOF'
Usage: scripts/release-assets.sh [ISO] [--part-size MIB] [--no-verify] [--help]

Split a built ISO into GitHub-safe release assets.

Options:
  ISO               image to split (default: the newest iso/*.iso)
  --part-size MIB   part size in MiB (default: 1900, below GitHub's 2 GiB limit)
  --no-verify       skip reassembling the parts to compare against the checksum
  --help            show this help

Output, next to the ISO:
  <name>.part-aa, <name>.part-ab, ...   the split image
  SHA512SUMS                            the whole image and every part
  REASSEMBLE.txt                        the two commands a user runs

Exit status is non-zero when the parts do not reassemble to the original image.
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--part-size)
		PART_BYTES=$((${2:?--part-size needs a value} * 1024 * 1024))
		shift
		;;
	--no-verify) VERIFY=0 ;;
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

[ "$PART_BYTES" -lt 2147483648 ] ||
	die "part size must stay below GitHub's 2 GiB asset limit"

if [ -z "$ISO" ]; then
	ISO=$(ls -t iso/*.iso 2>/dev/null | head -n1 || true)
fi
[ -n "$ISO" ] && [ -f "$ISO" ] || die "no ISO given and none found under iso/"

dir=$(dirname "$ISO")
name=$(basename "$ISO")
size=$(stat -c %s "$ISO")
[ "$size" -gt 0 ] || die "$ISO is empty"

rm -f "$dir/$name".part-*
cd "$dir"

if [ "$size" -le "$PART_BYTES" ]; then
	echo "release-assets: $name is $size bytes and fits the 2 GiB limit; not splitting"
	sha512sum "$name" >SHA512SUMS
	cat >REASSEMBLE.txt <<EOF
$name is published as a single file.
Verify it with:

    sha512sum -c SHA512SUMS
EOF
else
	split -b "$PART_BYTES" -a 2 "$ISO" "$dir/$name.part-"
	parts=$(ls "$name".part-* | sort)
	echo "release-assets: split $name ($size bytes) into $(echo "$parts" | wc -l) parts of at most $PART_BYTES bytes"
	# shellcheck disable=SC2086 # word splitting is the point: one line per part
	sha512sum "$name" $parts >SHA512SUMS
	{
		echo "$name is published in parts because GitHub rejects release assets of 2 GiB or more."
		echo
		echo "Reassemble and verify it with:"
		echo
		echo "    cat $name.part-* > $name"
		echo "    sha512sum -c SHA512SUMS"
		echo
		echo "SHA512SUMS lists the reassembled image and every part, so both the transport"
		echo "and the result are checked. The parts are $PART_BYTES bytes each except the last."
	} >REASSEMBLE.txt

	if [ "$VERIFY" -eq 1 ]; then
		expected=$(awk -v f="$name" '$2 == f { print $1 }' SHA512SUMS)
		actual=$(cat "$name".part-* | sha512sum | cut -d' ' -f1)
		[ -n "$expected" ] || die "SHA512SUMS has no line for $name"
		[ "$expected" = "$actual" ] ||
			die "the parts reassemble to $actual, but $name is $expected"
		echo "release-assets: verified $name reassembles to sha512 $actual"
	fi
fi

echo
cat REASSEMBLE.txt
