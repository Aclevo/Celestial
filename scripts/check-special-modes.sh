#!/bin/bash
# Fail the build when the sealed rootfs has lost the setuid/setgid modes that
# administrative tools depend on.
#
# The 5.0.0 image was sealed with no setuid/setgid files at all, which broke
# sudo, pkexec, fusermount3 and the Flatpak document portal. The build succeeded
# and the defect only showed up at runtime, so the inventory is asserted against
# the squashfs before the ISO is published.
#
# config/special-modes.list is plain data, "path mode owner group" per line, and
# is shared with the build hook that restores them in the chroot. It also pins
# paths no archive ships - /etc/shadow, the cron spools - which Debian creates
# from a postinst: a chroot seeded from an unpacked rootfs keeps those
# flattened, and only a non-root owner makes the loss visible. Modes and owners
# are read from the squashfs metadata, not from extracted files, so the check is
# meaningful when run as a normal user too.
#
# The file-capability inventory and ping(8)'s unprivileged-ICMP setup are
# asserted here as well: both answer "which files may gain privilege they were
# not started with". The expected answer is none, and the two sections below say
# how each is established.
#
# usage: scripts/check-special-modes.sh [path/to/filesystem.squashfs]
set -eu

die() {
	echo "check-special-modes: $*" >&2
	exit 1
}

SQUASHFS=${1:-binary/live/filesystem.squashfs}
MANIFEST=$(dirname -- "$0")/../config/special-modes.list

[ -f "$SQUASHFS" ] || die "no squashfs at '$SQUASHFS' (did the binary stage run?)"
[ -r "$MANIFEST" ] || die "no mode manifest at '$MANIFEST'"
command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"

# Normalize the image listing to "path<TAB>mode<TAB>uid:gid", mode as four octal
# digits, so the comparison below is a plain string match. unsquashfs prints
# symbolic modes; the permission bits are the low three digits, then setuid,
# setgid and sticky. A capital S/T means the same bit without the execute bit.
modes=$(unsquashfs -lln "$SQUASHFS" 2>/dev/null | awk '
	{
		mode = 0
		for (i = 2; i <= 10; i++) {
			c = substr($1, i, 1)
			if (c != "-" && c != "S" && c != "T") mode += 2 ^ (10 - i)
		}
		if (substr($1, 4, 1) ~ /[sS]/) mode += 2048
		if (substr($1, 7, 1) ~ /[sS]/) mode += 1024
		if (substr($1, 10, 1) ~ /[tT]/) mode += 512
		path = $6
		sub(/^squashfs-root/, "", path)
		printf "%s\t%04o\t%s\n", path, mode, $2
	}')
[ -n "$modes" ] || die "cannot list $SQUASHFS"

passwd_db=$(unsquashfs -cat "$SQUASHFS" etc/passwd 2>/dev/null) ||
	die "cannot read /etc/passwd from $SQUASHFS"
group_db=$(unsquashfs -cat "$SQUASHFS" etc/group 2>/dev/null) ||
	die "cannot read /etc/group from $SQUASHFS"

declare -A image_mode image_ids owner_id group_id
while IFS=$'\t' read -r path mode ids; do
	image_mode[$path]=$mode
	image_ids[$path]=$ids
done <<<"$modes"
while IFS=: read -r name _ id _; do owner_id[$name]=$id; done <<<"$passwd_db"
while IFS=: read -r name _ id _; do group_id[$name]=$id; done <<<"$group_db"

mapfile -t expected < <(grep -v '^[[:space:]]*$' "$MANIFEST")
[ "${#expected[@]}" -gt 0 ] || die "mode manifest '$MANIFEST' is empty"

failures=0
special=0
for line in "${expected[@]}"; do
	read -r path mode owner group <<<"$line"
	# unsquashfs reports four octal digits; accept "640" for "0640" in the list.
	[ "${#mode}" -eq 3 ] && mode=0$mode
	case ${mode:0:1} in
	2 | 3 | 4 | 5 | 6 | 7) special=$((special + 1)) ;;
	esac
	got_mode=${image_mode[$path]-}
	if [ -z "$got_mode" ]; then
		printf '  MISSING   %s\n' "$path" >&2
		failures=$((failures + 1))
		continue
	fi
	got_uid=${image_ids[$path]%%/*}
	got_gid=${image_ids[$path]##*/}
	want_uid=${owner_id[$owner]-}
	want_gid=${group_id[$group]-}
	if [ -z "$want_uid" ] || [ -z "$want_gid" ]; then
		printf '  UNDEFINED %s (user %s / group %s not in the image)\n' \
			"$path" "$owner" "$group" >&2
		failures=$((failures + 1))
		continue
	fi
	if [ "$got_mode" != "$mode" ] || [ "$got_uid" != "$want_uid" ] || [ "$got_gid" != "$want_gid" ]; then
		printf '  WRONG     %s: %s %s:%s (expected %s %s:%s)\n' \
			"$path" "$got_mode" "$got_uid" "$got_gid" "$mode" "$want_uid" "$want_gid" >&2
		failures=$((failures + 1))
	fi
done

# Any *extra* setuid/setgid file is a potential privilege-escalation surface.
# The leading octal digit carries those bits (1 is sticky only, e.g. /tmp).
actual_count=$(awk -F'\t' 'substr($2, 1, 1) !~ /^[01]$/' <<<"$modes" | wc -l)
if [ "$actual_count" != "$special" ]; then
	echo "  COUNT     image has $actual_count setuid/setgid files, expected $special:" >&2
	awk -F'\t' 'substr($2, 1, 1) !~ /^[01]$/ { print "            " $1 }' <<<"$modes" >&2
	failures=$((failures + 1))
fi

# ---- file capabilities -----------------------------------------------------
# The expected inventory is empty: no shipped file carries a capability.
# Capabilities live in the security.capability extended attribute, so an image
# with no extended attributes at all carries none; live-build passes no
# -no-xattrs to mksquashfs, which makes the xattr id count a complete inventory.
# unsquashfs -stat reads that count from the superblock, so it needs no
# privileges here. Extracting the image and running getcap would not work:
# restoring security.capability needs CAP_SETFCAP, and an unprivileged
# extraction silently drops exactly what is being checked. An xattr that is not
# a capability fails this check too, deliberately: it is worth a look before it
# is allowed into the image.
xattr_ids=$(unsquashfs -stat "$SQUASHFS" 2>/dev/null | sed -n 's/^Number of xattr ids //p')
[ -n "$xattr_ids" ] || die "unsquashfs -stat printed no xattr id count for $SQUASHFS"
if [ "$xattr_ids" != 0 ]; then
	printf '  CAPABILITY %s xattr id(s), expected none, so a file capability may have been added\n' \
		"$xattr_ids" >&2
	printf '             list them in the booted image with getcap -r /, then extend this check if wanted\n' >&2
	failures=$((failures + 1))
fi

# ---- ping: unprivileged ICMP, not a privileged helper ----------------------
# iputils-ping opens its ICMP sockets as the live user (SOCK_DGRAM) and needs
# neither a setuid bit nor a file capability, provided the user's gid is inside
# net.ipv4.ping_group_range. Assert the binary is an ordinary root-owned file and
# that the effective sysctl still covers gid 1000, which live-config assigns to
# the live user. systemd-sysctl applies /usr/lib, then /run, then /etc, so the
# last assignment in that order is the one in force; /etc/sysctl.conf does not
# exist in this image.
ping_mode=${image_mode[/usr/bin/ping]-}
ping_ids=${image_ids[/usr/bin/ping]-}
if [ -z "$ping_mode" ]; then
	echo "  MISSING   /usr/bin/ping (iputils-ping is not installed)" >&2
	failures=$((failures + 1))
elif [ "$ping_mode" != "0755" ] || [ "$ping_ids" != "0/0" ]; then
	printf '  PING      /usr/bin/ping is %s %s, expected 0755 0:0: unprivileged ICMP needs no privileged bits\n' \
		"$ping_mode" "$ping_ids" >&2
	failures=$((failures + 1))
fi

# Every .conf file in the three sysctl.d directories, in the order systemd
# applies them, so the last assignment in the stream is the effective one.
ping_range=$(
	for dir in usr/lib/sysctl.d run/sysctl.d etc/sysctl.d; do
		for file in $(unsquashfs -lln "$SQUASHFS" "$dir" 2>/dev/null |
			awk '$6 ~ /\.conf$/ { print $6 }' | sort); do
			unsquashfs -cat "$SQUASHFS" "${file#squashfs-root/}"
		done
	done 2>/dev/null |
		sed -n 's/^[[:space:]]*-\{0,1\}[[:space:]]*net\.ipv4\.ping_group_range[[:space:]]*=[[:space:]]*//p' |
		tail -n 1
)
read -r ping_low ping_high <<<"$ping_range"
if [ -z "$ping_range" ]; then
	echo "  MISSING   no net.ipv4.ping_group_range in the image's sysctl.d; ping would need a file capability" >&2
	failures=$((failures + 1))
elif ! [[ $ping_low =~ ^[0-9]+$ && $ping_high =~ ^[0-9]+$ ]]; then
	printf '  PING      net.ipv4.ping_group_range is "%s", not two non-negative integers\n' "$ping_range" >&2
	failures=$((failures + 1))
elif ((10#$ping_low > 1000 || 10#$ping_high < 1000)); then
	printf '  PING      net.ipv4.ping_group_range is %s %s, does not cover the live user gid 1000\n' \
		"$ping_low" "$ping_high" >&2
	failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
die "$failures problem(s) in $SQUASHFS"
fi

echo "check-special-modes: OK (${#expected[@]} paths, $actual_count setuid/setgid, no file capabilities, ping unprivileged in $SQUASHFS)"
