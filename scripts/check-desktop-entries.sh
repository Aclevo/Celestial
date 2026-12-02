#!/bin/bash
# Fail the build when a desktop entry advertises an executable the image does
# not have.
#
# 5.0.0 shipped 11 dead launchers: eight KCM aliases calling kcmshell6 (it lives
# in libkf6kcmutils-bin, only a Recommends that the build disabled), KIO's
# org.kde.kiod6.desktop calling kiod6 although Debian installs that daemon under
# /usr/lib/<triplet>/libexec/kf6, vim.desktop whose TryExec/Exec expect /usr/bin/vim
# (only vim-tiny was installed) and drkonqi's crashed-process viewer needing
# coredumpctl (systemd-coredump, also only a Recommends). A menu entry that can
# only fail is a packaging bug, so it is asserted at build time instead of being
# found on the desktop.
#
# usage: scripts/check-desktop-entries.sh [path/to/filesystem.squashfs]
set -eu

die() {
	echo "check-desktop-entries: $*" >&2
	exit 1
}

SQUASHFS=${1:-binary/live/filesystem.squashfs}

[ -f "$SQUASHFS" ] || die "no squashfs at '$SQUASHFS' (did the binary stage run?)"
command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

unsquashfs -d "$TMP/root" "$SQUASHFS" usr/share/applications etc/xdg/autostart >/dev/null 2>&1 ||
	die "cannot extract the desktop entries from $SQUASHFS"
[ -d "$TMP/root/usr/share/applications" ] || die "no usr/share/applications in $SQUASHFS"

unsquashfs -l "$SQUASHFS" 2>/dev/null | sed 's|^squashfs-root||' >"$TMP/paths"
[ -s "$TMP/paths" ] || die "cannot list $SQUASHFS"

# A bare command name is resolved the way a session starts it: the standard
# binary directories only. Anything outside them (the kf6 libexec) has to be
# spelled out in the entry, which is what the kiod6 fix does.
in_image() {
	case $1 in
	/*) grep -Fxq -- "$1" "$TMP/paths" ;;
	*)
		for dir in /usr/bin /usr/sbin /bin /sbin /usr/local/bin /usr/local/sbin /usr/games; do
			grep -Fxq -- "$dir/$1" "$TMP/paths" && return 0
		done
		return 1
		;;
	esac
}

# First word of an Exec/TryExec value, skipping the wrappers an entry may use
# (`env VAR=... cmd`, `sh -c cmd`) and the quotes around the program.
first_word() {
	# shellcheck disable=SC2086
	set -- $1
	while [ $# -gt 0 ]; do
		word=${1#\"}
		word=${word%\"}
		case $word in
		env | /usr/bin/env | sh | /bin/sh | bash | /bin/bash | -c)
			shift
			continue
			;;
		*=*)
			shift
			continue
			;;
		esac
		printf '%s\n' "$word"
		return 0
	done
	return 1
}

bad=''
checked=0
while IFS= read -r file; do
	# Only the [Desktop Entry] group decides which binary a launcher runs.
	meta=$(awk '
		/^\[/ { group = substr($0, 2, length($0) - 2); next }
		group != "Desktop Entry" { next }
		/^[[:space:]]*#/ { next }
		{
			i = index($0, "=")
			if (!i) next
			key = substr($0, 1, i - 1)
			if (key == "Type" || key == "Exec" || key == "TryExec")
				print key "\t" substr($0, i + 1)
		}' "$file")

	type=$(printf '%s\n' "$meta" | awk -F'\t' '$1 == "Type" { print $2; exit }')
	[ -n "$type" ] || type=Application
	[ "$type" = "Application" ] || continue

	checked=$((checked + 1))
	for key in TryExec Exec; do
		value=$(printf '%s\n' "$meta" | awk -F'\t' -v k="$key" '$1 == k { print $2; exit }')
		[ -n "$value" ] || continue
		token=$(first_word "$value") || continue
		case $token in \%*) continue ;; esac
		in_image "$token" || bad="${bad}${key}=${token} ${file#"$TMP/root"}"$'\n'
	done
done < <(find "$TMP/root" -name '*.desktop' | sort)

if [ -n "$bad" ]; then
	printf 'check-desktop-entries: launchers whose executable is not in the image:\n' >&2
	printf '%s' "$bad" | sed 's/^/  /' | head -30 >&2
	missing=$(printf '%s' "$bad" | awk '{ print $2 }' | sort -u | wc -l)
	die "$missing dead desktop entries (see above)"
fi

echo "check-desktop-entries: OK ($checked application entries, every Exec and TryExec resolves)"
