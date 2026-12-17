#!/usr/bin/env bash
# Build a Celestial ISO without root.
#
# live-build needs root: debootstrap calls mknod and mounts /proc inside the new
# chroot, and a machine without root cannot do that. This script rebuilds the
# image without root, and without live-build, in these steps:
#
#   1. take the root filesystem, bootloaders and package pool from a reference
#      Celestial ISO (unsquashfs instead of debootstrap),
#   2. install the Calamares installer and its Btrfs tools into that tree, copy
#      config/includes.chroot over it, as live-build does, then apply the size
#      hooks to it (config/hooks/normal/0800*.hook.chroot file-by-file,
#      config/hooks/normal/0900*.hook.binary as it is written),
#   3. drop the apps the image holds back, hardlink the duplicate files, drop
#      the build leftovers and the modules whose firmware is gone, then pack
#      live/filesystem.squashfs with the
#      excludes and the compression from auto/config, giving every path 0:0 and
#      the modes of config/special-modes.list through a pseudo-file list,
#   4. pack the ISO with the xorriso arguments live-build recorded in the
#      reference image's .disk/mkisofs.
#
# Differences from `sudo ./scripts/build-iso.sh --no-container`, which stays the
# release path on Debian 13:
#   - no debootstrap and no apt install: the package set, the bootloaders, the
#     installer and the pool come from the reference ISO;
#   - the hooks are not re-run as scripts (an apt purge would desync
#     live/filesystem.packages from var/lib/dpkg/status); the firmware files and
#     the held-back packages are removed file by file instead, and the pool debs
#     are dropped as usual;
#   - dists/*/Packages in the ISO is not regenerated, as with the root build.
#
# Which compressor a build uses:
#   (default, same as --release)  zstd level 15 at a 1 MiB block, the settings
#                                 in auto/config. The benchmark in doc/zstd-levels.md
#                                 measured 1,661,779,968 bytes and 234.5 s to pack
#                                 on 4 cores, against 1,440,452,608 bytes and
#                                 1,199.5 s with xz -b 1M -Xbcj x86.
#   --test                        zstd level 15 at the same 1 MiB block, the same
#                                 compressor as the release ISO.
# The test mode writes celestial-<version>-rootless-amd64-test.iso, so a test
# build can never replace the release image.
#
# The installer this build writes onto the medium:
#   Calamares, installed into the live root filesystem. It unpacks
#   /run/live/medium/live/filesystem.squashfs, so the install needs no network
#   and no package pool. scripts/prepare-calamares.sh installs the package set
#   into the tree and removes the old Debian installer payload (install/, the
#   .udeb files and the d-i index); the Calamares boot entry is added to
#   isolinux and GRUB. The installed layout is Btrfs with zstd:3 and snapshots.
#
# usage: scripts/build-iso-rootless.sh [--reference ISO] [--squashfs FILE]
#                                     [--work DIR] [--no-run] [--tree-only]
#                                     [--release | --test]
#   --reference ISO   image to take the tree, boot files and pool from
#   --squashfs FILE   reuse an already packed live/filesystem.squashfs
#   --work DIR        scratch directory (default: ./.rootless-build)
#   --no-run          do not run the gates at the end
#   --tree-only       stop when the tree and the binary tree are ready, before
#                     the pack: scripts/build-iso-fast.sh keeps that tree as its
#                     base and packs it only once
#   --release         zstd level 15 from auto/config, the ISO that ships (default)
#   --test            zstd level 15 test ISO, the same compressor as the release
#
# Traps this script has already hit. Both cost a whole build before they were
# found, so read them before changing the package or manifest steps:
#
#   1. dpkg names the record files of a Multi-Arch: same package "name:arch".
#      Looking for var/lib/dpkg/info/NAME.list alone finds nothing for
#      openjdk-21-jre-headless:amd64, so the package looks absent, the drop is
#      skipped without a word and its 200 MB stay in the tree. dpkg_list() below
#      accepts both forms, and the build now stops when a dropped name is still
#      in the status file.
#   2. The reference image's manifest (live/filesystem.packages) still lists
#      every dropped package. Trimming it from the names the *tree* holds misses
#      all of them once the tree is already trimmed, so a rebuild with
#      --squashfs failed gate 2 with 26 entries. The manifest lines are trimmed
#      from the drop lists now, never from the tree.
#
# Needs, without root: podman (for mksquashfs 4.6.1, xorriso and the chroot
# helper), bsdtar, unsquashfs, docker or podman already working as your user.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

REFERENCE=${CELESTIAL_REFERENCE_ISO:-}
SQUASHFS=${CELESTIAL_SQUASHFS:-}
WORK=${CELESTIAL_ROOTLESS_WORK:-$REPO_ROOT/.rootless-build}
RUN_GATES=1
TREE_ONLY=0
CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}
# release: zstd level 15 from auto/config, the image that ships. test: the same
# zstd level 15. See the usage text at the top of this file.
MODE=${CELESTIAL_BUILD_MODE:-release}
PROCESSORS=$(nproc 2>/dev/null || echo 2)

die() {
	echo "build-iso-rootless: $*" >&2
	exit 1
}

usage() {
	# The whole comment block at the top of this file, traps included.
	awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
	case $1 in
	--reference)
		REFERENCE=${2:?--reference needs a value}
		shift
		;;
	--squashfs)
		SQUASHFS=${2:?--squashfs needs a value}
		shift
		;;
	--work)
		WORK=${2:?--work needs a value}
		shift
		;;
	--no-run) RUN_GATES=0 ;;
	--tree-only) TREE_ONLY=1 ;;
	--release) MODE=release ;;
	--test) MODE=test ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "unknown argument: $1"
		;;
	esac
	shift
done

STEP() { echo "I: $*"; }

for cmd in podman bsdtar unsquashfs; do
	command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required"
done
podman info >/dev/null 2>&1 || die "podman is not usable as this user"
[ -n "$REFERENCE" ] || die "no reference ISO: pass --reference ISO or set CELESTIAL_REFERENCE_ISO"
[ -f "$REFERENCE" ] || die "no ISO at '$REFERENCE'"

VERSION=$(grep -oP '(?<=^CELESTIAL_VERSION \?= ).*' Makefile 2>/dev/null || echo 5.2)
VERSION=${VERSION:-5.2}
case $MODE in
release) ISO_NAME="celestial-${VERSION}-rootless-amd64.iso" ;;
test) ISO_NAME="celestial-${VERSION}-rootless-amd64-test.iso" ;;
*) die "unknown build mode: $MODE (release or test)" ;;
esac

mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
BINARY=$WORK/binary
ROOTFS=$WORK/rootfs
mkdir -p "$BINARY" "$ROOTFS"
# Resolve both to real paths: find and du do not follow a symlink start.
ROOTFS=$(cd "$ROOTFS" && pwd -P)
BINARY=$(cd "$BINARY" && pwd -P)

# 1. The binary tree of the reference image (boot files, installer, pool).
if [ ! -e "$BINARY/live/filesystem.packages" ]; then
	STEP "unpacking the reference ISO into $BINARY"
	bsdtar -xf "$REFERENCE" -C "$BINARY"
	# The ISO keeps its files read-only; give the ones this script rewrites back
	# to its user (mode bits only, the work tree is a scratch copy).
	chmod -R u+w "$BINARY/live" "$BINARY/pool"
fi

# 2. The root filesystem of the reference image.
if [ -z "$(ls -A "$ROOTFS" 2>/dev/null)" ]; then
	STEP "unpacking live/filesystem.squashfs into $ROOTFS"
	unsquashfs -no-progress -d "$ROOTFS" "$BINARY/live/filesystem.squashfs" >/dev/null
fi

# 2a. The installer. Calamares and its Btrfs tools go into the tree before
#     config/includes.chroot, so the project's /etc/calamares config wins over
#     anything a package ships. One package list drives both builds.
STEP "installing the Calamares package set into the tree"
"$REPO_ROOT/scripts/prepare-calamares.sh" tree "$ROOTFS"

# 2a2. Lock every update-grub caller, Debian's postinst included. The package
#      file /usr/sbin/update-grub moves to update-grub.distrib and the wrapper
#      of config/includes.chroot (2b) takes its place. The diversion record
#      makes that survive an upgrade of grub2-common: dpkg then writes the
#      package file to update-grub.distrib and leaves the wrapper alone.
#      dpkg-divert needs a chroot, so this runs in the container like 2a; the
#      host stays rootless.
STEP "diverting /usr/sbin/update-grub to update-grub.distrib"
podman run --rm --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
	-v "$ROOTFS":/tree "$CONTAINER_IMAGE" bash -c '
	set -eu
	if chroot /tree dpkg-divert --list |
		grep -qx "local diversion of /usr/sbin/update-grub to /usr/sbin/update-grub.distrib"; then
		echo "I: update-grub is already diverted"
		exit 0
	fi
	chroot /tree dpkg-divert --add --rename --divert /usr/sbin/update-grub.distrib /usr/sbin/update-grub
	test -x /tree/usr/sbin/update-grub.distrib
	# The rename must leave dpkg able to read its own database.
	chroot /tree dpkg -s grub2-common >/dev/null
'

# 2b. The files of config/includes.chroot. live-build copies them into the chroot
#     at the end of its chroot stage, so the root build always ships the current
#     tree; this build takes its root filesystem from the reference ISO instead
#     and would otherwise keep the copy the reference was built with. The live
#     user component, /usr/local/bin/celestial-fast-startup, the system-sleep
#     hook, the two .desktop entries and /etc/sddm.conf.d/10-celestial.conf all
#     come in here, with their modes: the pack step reads them from the tree.
STEP "copying config/includes.chroot"
[ -d config/includes.chroot ] || die "no config/includes.chroot"
cp -a config/includes.chroot/. "$ROOTFS"/
[ -x "$ROOTFS/usr/lib/live/config/0035-celestial-live-user" ] ||
	die "usr/lib/live/config/0035-celestial-live-user is not executable in the tree"
STEP "includes.chroot copied: live user component $(stat -c %a "$ROOTFS/usr/lib/live/config/0035-celestial-live-user"), fast-startup $(stat -c %a "$ROOTFS/usr/local/bin/celestial-fast-startup")"

# 2c. The root build runs config/hooks/normal/0920-brand-os-identity.hook.chroot,
#     which writes /usr/lib/os-release, /etc/issue and /etc/issue.net. This build
#     never runs chroot hooks, so write the same identity files here from the
#     version in the Makefile. Without this the image keeps the reference ISO's
#     version in os-release, /etc/issue and the boot menus.
STEP "branding the OS identity with version $VERSION"
cat >"$ROOTFS/usr/lib/os-release" <<EOF
PRETTY_NAME="Celestial Linux $VERSION (Debian 13.8)"
NAME="Celestial Linux"
VERSION="$VERSION (Debian 13.8 trixie)"
VERSION_ID="13"
VERSION_CODENAME=trixie
ID=celestial
ID_LIKE=debian
EOF
ln -sf ../usr/lib/os-release "$ROOTFS/etc/os-release"
printf 'Celestial Linux %s (Debian 13.8) \n \\l\n\n' "$VERSION" >"$ROOTFS/etc/issue"
printf 'Celestial Linux %s (Debian 13.8)\n' "$VERSION" >"$ROOTFS/etc/issue.net"
# Drop wallpapers from an earlier version copied over with the reference tree.
for old in "$ROOTFS"/usr/share/wallpapers/Celestial-*; do
	[ -d "$old" ] || continue
	[ "$(basename "$old")" = "Celestial-$VERSION" ] || rm -rf "$old"
done

# 3. The firmware policy of this turn. Two hooks decide it:
#    config/hooks/normal/0800-remove-large-firmware.hook.chroot purges firmware
#    packages and deletes the server NIC folders; its package list is read here
#    so the two stay in step. The files are removed one by one instead of by
#    apt, because the reference manifest would no longer match dpkg status.
STEP "applying the firmware policy"
PURGE=$(awk '/^apt-get -y purge/ { for (i = 4; i <= NF; i++) print $i }' \
	config/hooks/normal/0800-remove-large-firmware.hook.chroot | tr '\n' ' ')
FW_DIRS=$(awk '/^rm -rf \/usr\/lib\/firmware\// { for (i = 3; i <= NF; i++) { sub("^/usr/lib/firmware/", "", $i); print $i } }' \
	config/hooks/normal/0800-remove-large-firmware.hook.chroot | tr '\n' ' ')
for pkg in $PURGE; do
	list="$ROOTFS/var/lib/dpkg/info/$pkg.list"
	[ -f "$list" ] || continue
	while read -r path; do
		[ -d "$ROOTFS$path" ] || rm -f "$ROOTFS$path"
	done <"$list"
done
for dir in $FW_DIRS; do
	rm -rf "${ROOTFS:?}/usr/lib/firmware/$dir"
done
# firmware-amd-graphics and firmware-atheros are no longer purged: put their
# files back from the pool debs when the reference image lacks them.
for pkg in firmware-amd-graphics firmware-atheros; do
	[ -d "$ROOTFS/usr/lib/firmware" ] || continue
	deb=$(find "$BINARY/pool" -name "${pkg}_*.deb" | head -n1)
	[ -n "$deb" ] || continue
	case $pkg in
	firmware-amd-graphics) [ -e "$ROOTFS/usr/lib/firmware/amdgpu" ] && continue ;;
	firmware-atheros) [ -e "$ROOTFS/usr/lib/firmware/ath10k" ] && continue ;;
	esac
	STEP "restoring $pkg from $(basename "$deb")"
	tmp=$(mktemp -d)
	bsdtar -xf "$deb" -C "$tmp"
	data=$(ls "$tmp"/data.tar.* | head -n1)
	bsdtar -xf "$data" -C "$ROOTFS"
	rm -rf "$tmp"
done
# The firmware trees this step exists for must be there when the pack runs. A
# build whose pool was empty skipped the restore in silence and shipped an image
# without AMD or Atheros firmware: 87 MB of amdgpu and about 150 MB of
# ath10k/ath11k, and no gate would have caught it.
for dir in amdgpu ath10k ath11k; do
	[ -e "$ROOTFS/usr/lib/firmware/$dir" ] ||
		die "usr/lib/firmware/$dir is missing: the reference image and the pool both lack it"
done
# The two firmware trees this step exists for must be there when the pack runs.
# A build whose pool was empty (see the note above about the extraction) skipped
# the restore in silence and shipped an AMD and Atheros machine without firmware:
# 87 MB of amdgpu and 150 MB of ath10k/ath11k, which no gate would have caught.
for dir in amdgpu ath10k ath11k; do
	[ -e "$ROOTFS/usr/lib/firmware/$dir" ] ||
		die "usr/lib/firmware/$dir is missing: the reference image and the pool both lack it"
done

# 3b. Drop the packages the image does not ship. Two lists drive this, and the
#     root build reads the same names:
#       - config/rootfs/held-back-packages.list: the Craft apps the launcher
#         installs on first use (config/package-lists/artcraft.list.chroot keeps
#         them commented out),
#       - config/rootfs/dropped-packages.list: packages the image leaves out
#         altogether (the Java runtime, Thunderbird, Firefox's French pack).
#     The root build never installs either set; this build copies the whole tree
#     from the reference ISO and never reads the package lists, so the files are
#     deleted here. The variable below is the union of both lists.
#     As with the firmware above, the files are deleted one by one: an apt purge
#     would desync live/filesystem.packages from var/lib/dpkg/status, and this
#     runs before the hardlink pass so the bytes really leave the tree.
STEP "dropping the packages the image does not ship"
DROP_LISTS="config/rootfs/held-back-packages.list config/rootfs/dropped-packages.list"
# The two builds must agree: a name that is still an active line of a package
# list would ship in the root build, and only there.
for list in $DROP_LISTS; do
	[ -f "$list" ] || die "no $list"
	while read -r pkg; do
		case $pkg in '' | '#'*) continue ;; esac
		if grep -h -v '^[[:space:]]*#' config/package-lists/*.list.chroot |
			awk -v p="$pkg" '$1 == p { found = 1 } END { exit !found }'; then
			die "$pkg is listed in $list but still active in config/package-lists"
		fi
	done <"$list"
done
# dpkg names the record files of a Multi-Arch: same package "name:arch", so a
# plain name lookup misses openjdk-21-jre-headless:amd64 and the package would
# stay in the tree with its files on disk and no record of the drop.
dpkg_list() {
	ls "$ROOTFS/var/lib/dpkg/info/$1.list" "$ROOTFS/var/lib/dpkg/info/$1:"*.list 2>/dev/null |
		grep -v '\.md5sums$' | head -n1 || true
}
# The packages the reference tree actually has, so a rebuild from an image that
# already dropped them is not an error.
HELD_BACK=''
for list in $DROP_LISTS; do
	while read -r pkg; do
		case $pkg in '' | '#'*) continue ;; esac
		if [ -n "$(dpkg_list "$pkg")" ]; then
			HELD_BACK="$HELD_BACK $pkg"
		else
			echo "I: $pkg is not in the reference tree, skipped"
		fi
	done <"$list"
done
# Every path they own, then every path another installed package also owns:
# those stay, because deleting them would break that package.
: >"$WORK/held-back-files"
: >"$WORK/held-back-dirs"
: >"$WORK/drop-desktops"
for pkg in $HELD_BACK; do
	pkg_list=$(dpkg_list "$pkg")
	cat "$pkg_list" >>"$WORK/held-back-files"
	# The launchers they own: the generated MIME index below still names them.
	grep -E '^/usr/share/applications/[^/]*\.desktop$' "$pkg_list" \
		>>"$WORK/drop-desktops" || true
done
sort -u -o "$WORK/drop-desktops" "$WORK/drop-desktops"
sort -u -o "$WORK/held-back-files" "$WORK/held-back-files"
if [ -s "$WORK/held-back-files" ]; then
	grep -h -v -x -F -f "$WORK/held-back-files" "$ROOTFS"/var/lib/dpkg/info/*.list \
		>"$WORK/kept-files" || true
else
	: >"$WORK/kept-files"
fi
# dpkg's own records go with the loops below, not here.
HELD_BYTES=0
while IFS= read -r path; do
	[ -n "$path" ] || continue
	case $path in /var/lib/dpkg/info/*) continue ;; esac
	full=$ROOTFS$path
	if [ -d "$full" ] && [ ! -L "$full" ]; then
		printf '%s\n' "$path" >>"$WORK/held-back-dirs"
		continue
	fi
	grep -Fxq -- "$path" "$WORK/kept-files" && continue
	[ -L "$full" ] || [ -e "$full" ] || continue
	if [ -f "$full" ] && [ ! -L "$full" ]; then
		HELD_BYTES=$((HELD_BYTES + $(stat -c %s "$full")))
	fi
	rm -f "$full"
done <"$WORK/held-back-files"
# A directory that only these packages used: remove it when it is empty, twice,
# so a nested one goes before its parent.
for _ in 1 2; do
	while IFS= read -r path; do
		[ -n "$path" ] || continue
		rmdir "$ROOTFS$path" 2>/dev/null || true
	done < <(sort -r "$WORK/held-back-dirs")
done
# The manifest of the reference image still lists every dropped package, so its
# lines go by the lists and not by what the tree happened to hold: a rebuild from
# a tree that is already trimmed must still publish a matching manifest.
DROP_NAMES=''
for list in $DROP_LISTS; do
	while read -r pkg; do
		case $pkg in '' | '#'*) continue ;; esac
		DROP_NAMES="$DROP_NAMES $pkg"
	done <"$list"
done
for pkg in $DROP_NAMES; do
	rm -f "$ROOTFS/var/lib/dpkg/info/$pkg".* "$ROOTFS/var/lib/dpkg/info/$pkg":*.*
	# The manifest spells a Multi-Arch: same package "name:arch", which is how
	# check-package-manifest.sh renders dpkg status too (openjdk-21-jre-headless
	# is one), so both forms have to go.
	sed -i -e "/^$pkg\t/d" -e "/^$pkg:[^[:space:]]*\t/d" "$BINARY/live/filesystem.packages"
done
# The dpkg status, one pass for all of them.
awk -v pkgs="$HELD_BACK" '
	BEGIN {
		RS = ""
		ORS = "\n\n"
		n = split(pkgs, name, " ")
		for (i = 1; i <= n; i++) held[name[i]] = 1
	}
	{
		package = ""
		m = split($0, line, "\n")
		for (i = 1; i <= m; i++)
			if (line[i] ~ /^Package: /) { package = substr(line[i], 10); break }
		if (package != "" && (package in held)) next
		print
	}' "$ROOTFS/var/lib/dpkg/status" >"$WORK/status"
cat "$WORK/status" >"$ROOTFS/var/lib/dpkg/status"
rm -f "$WORK/status" "$WORK/kept-files"
# Nothing on the lists may survive the pass, or the image would keep a package
# it is meant to drop and no gate would notice.
for pkg in $DROP_NAMES; do
	grep -q "^Package: $pkg\$" "$ROOTFS/var/lib/dpkg/status" &&
		die "$pkg is still installed in $ROOTFS/var/lib/dpkg/status"
done
# /usr/share/applications/mimeinfo.cache is generated by update-desktop-database
# and is owned by no package, so it keeps the handlers of the launchers that just
# left (thunderbird was the mailto: handler). Drop those names, and the line when
# nothing is left in it.
if [ -s "$WORK/drop-desktops" ] && [ -f "$ROOTFS/usr/share/applications/mimeinfo.cache" ]; then
	awk -v names="$(basename -a $(cat "$WORK/drop-desktops") | tr '\n' ' ')" '
		BEGIN { n = split(names, a, " "); for (i = 1; i <= n; i++) gone[a[i]] = 1 }
		{
			i = index($0, "=")
			if (!i) { print; next }
			key = substr($0, 1, i - 1); rest = substr($0, i + 1)
			c = split(rest, h, ";"); out = ""
			for (j = 1; j <= c; j++)
				if (h[j] != "" && !(h[j] in gone)) out = out h[j] ";"
			if (out != "") print key "=" out
		}' "$ROOTFS/usr/share/applications/mimeinfo.cache" >"$WORK/mimeinfo.cache"
	cat "$WORK/mimeinfo.cache" >"$ROOTFS/usr/share/applications/mimeinfo.cache"
	rm -f "$WORK/mimeinfo.cache"
fi
# update-alternatives makes /etc/alternatives/java from a postinst, so no package
# owns it: drop it when the runtime it points at is gone.
if [ -L "$ROOTFS/etc/alternatives/java" ]; then
	java_target=$(readlink "$ROOTFS/etc/alternatives/java")
	[ -e "${ROOTFS:?}$java_target" ] || rm -f "$ROOTFS/etc/alternatives/java"
fi
rm -f "$WORK/drop-desktops"
STEP "dropped:$HELD_BACK ($HELD_BYTES bytes, $(wc -l <"$WORK/held-back-files") paths listed)"

# 3c. English only, measured at 126,926,848 bytes of the packed squashfs. The
#     keep list is read from the tree's own /etc/locale.gen, the same rule as
#     config/hooks/normal/0810-celestial-english-only.hook.chroot, which the root
#     build runs and this one does not. A language directory stays when the image
#     generates that language; the English ones (en, en_US, en_GB, en@*) stay.
STEP "dropping the non-English translations"
KEEP_LANGS=$(awk '!/^[[:space:]]*#/ && NF > 1 { name = $1; sub(/[._@].*$/, "", name); print name }' \
	"$ROOTFS/etc/locale.gen" | sort -u | tr '\n' ' ')
[ -n "$KEEP_LANGS" ] || die "$ROOTFS/etc/locale.gen names no language"
LANG_DIRS=0
LANG_BYTES=0
for dir in "$ROOTFS"/usr/share/locale/*; do
	[ -d "$dir" ] || continue
	lang=$(basename "$dir")
	lang=${lang%%[._@]*}
	case " $KEEP_LANGS " in *" $lang "*) continue ;; esac
	LANG_BYTES=$((LANG_BYTES + $(du -sb "$dir" | cut -f1)))
	rm -rf "$dir"
	LANG_DIRS=$((LANG_DIRS + 1))
done
for pak in "$ROOTFS"/usr/share/qt6/translations/qtwebengine_locales/*.pak; do
	[ -e "$pak" ] || continue
	case $(basename "$pak") in en-*) continue ;; esac
	LANG_BYTES=$((LANG_BYTES + $(stat -c %s "$pak")))
	rm -f "$pak"
done
STEP "english only: $LANG_DIRS language directories and the non-English QtWebEngine packs removed ($LANG_BYTES bytes)"

# 3d. Documentation: the man pages and the licence files stay, the rest of the
#     documentation goes (/usr/share/doc text, its HTML, /usr/share/help and
#     /usr/share/info). Measured on the 12 December tree: 116,654,080 bytes of
#     the packed squashfs and 45 s of pack time. The copyright files stay
#     because every package ships its licence there.
STEP "trimming the documentation"
DOC_SUM() {
	local s=0 d v
	for d in "$@"; do
		v=$(du -sb "$d" 2>/dev/null | cut -f1)
		s=$((s + ${v:-0}))
	done
	echo "$s"
}
DOC_BEFORE=$(DOC_SUM "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/help" "$ROOTFS/usr/share/info")
find "$ROOTFS/usr/share/doc" -mindepth 2 \( -type f -o -type l \) ! -name 'copyright*' -delete
# A directory that only held those files: remove it while it is empty.
for _ in 1 2; do
	find "$ROOTFS/usr/share/doc" -mindepth 2 -type d -empty -delete 2>/dev/null || true
done
rm -rf "$ROOTFS/usr/share/doc/HTML" "$ROOTFS/usr/share/help" "$ROOTFS/usr/share/info"
DOC_AFTER=$(DOC_SUM "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/help" "$ROOTFS/usr/share/info")
STEP "docs: $((DOC_BEFORE - DOC_AFTER)) bytes removed; man pages and copyright files stay"

# 4. Hardlink the duplicate files, so they share inodes.
STEP "hardlinking duplicate files"
LINKS_BEFORE=$(find "$ROOTFS" -type f -links +1 | wc -l)
BEFORE_BYTES=$(du -sb "$ROOTFS" | cut -f1)
# jdupes -L replaces each duplicate group with hardlinks to one inode. du counts
# an inode once, so the drop in du is the space the links free in the tree.
podman run --rm -v "$ROOTFS":/src "$CONTAINER_IMAGE" bash -c '
	DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
	DEBIAN_FRONTEND=noninteractive apt-get install -y -qq jdupes >/dev/null 2>&1
	jdupes -r -L -q /src 2>&1' >"$WORK/jdupes-link.log" 2>&1 || true
LINKS_AFTER=$(find "$ROOTFS" -type f -links +1 | wc -l)
AFTER_BYTES=$(du -sb "$ROOTFS" | cut -f1)
STEP "hardlinks: $LINKS_BEFORE files with more than one link before, $LINKS_AFTER after; tree $BEFORE_BYTES -> $AFTER_BYTES bytes ($((BEFORE_BYTES - AFTER_BYTES)) freed)"

# 5. Drop the build leftovers measured on the 5.0.0 tree. Nothing the image
#    needs at run time lives in these paths: they are Python byte code, C
#    headers, static libraries, debug symbols, log and cache contents.
STEP "dropping build leftovers"
find "$ROOTFS" -type d -name __pycache__ -prune -exec rm -rf {} +
find "$ROOTFS" -type f \( -name '*.pyc' -o -name '*.a' -o -name '*.dbg' -o -name '*.debug' \) -delete
rm -rf "$ROOTFS/usr/include"
find "$ROOTFS/var/log" -mindepth 1 -delete 2>/dev/null || true
# /var/cache/debconf is the debconf template database. Keep it when the tree has
# it: live-config's 0030-user-setup presets seven passwd/* answers and leaves
# user-setup-apply to read the rest, and a question whose template is gone
# answers "10 ... doesn't exist", which ends that script before it calls adduser.
# 0035-celestial-live-user makes the account when this database is missing, so a
# tree without it still boots to the desktop.
find "$ROOTFS/var/cache" -mindepth 1 -maxdepth 1 ! -name debconf -exec rm -rf {} +
# /var/cache/man is in config/special-modes.list (755 man man): keep it, empty.
mkdir -p "$ROOTFS/var/cache/man"
STEP "leftovers gone: $(du -sb "$ROOTFS" | cut -f1) bytes left in the tree"

# 6a. The package manifest. Record every package the tree now holds, including
#     the Calamares set, in the two columns check-package-manifest.sh renders.
STEP "recording the package manifest"
"$REPO_ROOT/scripts/prepare-calamares.sh" manifest "$ROOTFS" "$BINARY/live/filesystem.packages"

# 6. Drop the kernel modules of the drivers whose firmware this image no longer
#    ships (see config/hooks/normal/0800-remove-large-firmware.hook.chroot).
#    Delete this block to keep them. The 29 module files are:
#      bnx2 bnx2x bnx2fc bnx2i cxgb3 cxgb4 cxgb4vf cxgb3i cxgb4i myri10ge
#      netxen_nic qlcnic qla2xxx mt7601u mt76 mt76-connac-lib mt76-usb
#      mt76x0-common mt76x0e mt76x0u mt76x02-lib mt76x02-usb mt76x2-common
#      mt76x2e mt76x2u mt7615-common mt7615e mt7663-usb-sdio-common mt7663u
STEP "dropping the modules of the drivers without firmware"
MODROOT="$ROOTFS/usr/lib/modules"
MODCOUNT=$(find "$MODROOT" -type f \( \
	-name 'cxgb3.ko*' -o -name 'cxgb4.ko*' -o -name 'cxgb4vf.ko*' \
	-or -name 'cxgb3i.ko*' -o -name 'cxgb4i.ko*' \
	-or -name 'bnx2.ko*' -o -name 'bnx2x.ko*' -o -name 'bnx2fc.ko*' -o -name 'bnx2i.ko*' \
	-or -name 'myri10ge.ko*' -o -name 'netxen_nic.ko*' -o -name 'qlcnic.ko*' \
	-or -name 'qla2xxx.ko*' -o -name 'prestera*.ko*' \
	-or -name 'mt7601u.ko*' -o -name 'mt76*.ko*' \
	\) -print -delete | wc -l)
STEP "modules removed: $MODCOUNT files"
# Rebuild the module dependency files, so nothing points at the modules above.
KVER=$(basename "$(ls -d "$MODROOT"/*/ | head -n1)")
if command -v depmod >/dev/null 2>&1; then
	depmod -b "$ROOTFS" "$KVER" 2>/dev/null || true
fi

# 6b. --tree-only stops here: the tree and the binary tree are ready and the
#     pack is skipped. scripts/build-iso-fast.sh keeps the tree as its base and
#     packs it once, so a change after that does not pay for a repack.
if [ "$TREE_ONLY" -eq 1 ]; then
	STEP "tree only: $ROOTFS and $BINARY are ready, the pack is skipped"
	exit 0
fi

# 7. The image. Owned by root, modes from config/special-modes.list.
if [ -n "$SQUASHFS" ]; then
	STEP "reusing the packed image at $SQUASHFS"
	cp -f "$SQUASHFS" "$BINARY/live/filesystem.squashfs"
else
	STEP "packing live/filesystem.squashfs (this takes the longest)"
	# The owners come from the tree's own /etc/passwd and /etc/group, so the
	# list is the same whatever the last image held.

	# Ownership without root. -all-root is not used: it also overrides the
	# pseudo entries, so /usr/bin/at, /etc/shadow, /var/spool/cron and the other
	# 14 paths that need root:shadow, root:crontab, daemon or man would ship as
	# root:root. Instead every path of the tree gets uid 0 gid 0, and the paths
	# of config/special-modes.list get their real owner and mode.
	: >"$WORK/pseudo-special.list"
	while read -r path mode owner group; do
		[ -e "$ROOTFS$path" ] || continue
		uid=$(awk -F: -v n="$owner" '$1 == n { print $3; exit }' "$ROOTFS/etc/passwd")
		gid=$(awk -F: -v n="$group" '$1 == n { print $3; exit }' "$ROOTFS/etc/group")
		[ -n "$uid" ] && [ -n "$gid" ] || die "no id for $owner:$group of $path"
		printf '%s m %s %s %s\n' "$path" "$mode" "$uid" "$gid" >>"$WORK/pseudo-special.list"
	done <config/special-modes.list
	find "$ROOTFS" -mindepth 1 -printf '%m %P\n' >"$WORK/modes.txt"
	awk -v OFS=' ' '
		FNR == NR { seen[$1] = 1; next }
		{
			path = $0
			sub(/^[0-9]+ /, "", path)
			if ("/" path in seen) next
			# mksquashfs cannot read a path with a space in a pseudo list, so
			# the 31 such files keep the owner of the tree (see the report).
			if (path ~ / /) next
			print "/" path, "m", substr($0, 1, index($0, " ") - 1), 0, 0
		}' <(cut -d' ' -f1 "$WORK/pseudo-special.list") "$WORK/modes.txt" >"$WORK/pseudo-all.list"
	# Keep the lines that end in "m mode uid gid", whatever the path holds.
	cat "$WORK/pseudo-special.list" "$WORK/pseudo-all.list" |
		awk '$(NF - 3) == "m"' >"$WORK/pseudo.list"
	# Which compressor this build uses. The release ISO takes the type and level
	# from auto/config, the same values live-build pastes into its own mksquashfs
	# command line, so the two builds keep the same image. The test mode is for
	# a quick look at the tree and never ships.
	case $MODE in
	release)
		COMPRESSION_TYPE=$(sed -n 's/.*--chroot-squashfs-compression-type "\(.*\)" .*/\1/p' auto/config)
		COMPRESSION_LEVEL=$(sed -n 's/.*--chroot-squashfs-compression-level \([0-9]*\) .*/\1/p' auto/config)
		[ -n "$COMPRESSION_TYPE" ] || die "no --chroot-squashfs-compression-type in auto/config"
		;;
	test)
		# The same compressor as the release ISO: zstd level 15 at a 1 MiB block.
		COMPRESSION_TYPE="zstd -b 1M"
		COMPRESSION_LEVEL=15
		;;
	esac
	# live-build leaves -Xcompression-level out when the level is empty, so pass
	# it only when a mode sets one.
	LEVEL_OPTION=""
	[ -z "$COMPRESSION_LEVEL" ] || LEVEL_OPTION="-Xcompression-level $COMPRESSION_LEVEL"
	# -processors: mksquashfs would use every core anyway (its own default), and
	# the 1,478 s pack did use all 4 of this machine; the flag makes the number
	# visible in the log and pendable to a build host with more cores.
	# -no-duplicates: jdupes has already hardlinked every duplicate in step 4, so
	# duplicate detection finds nothing and only costs the scan. The pack with it
	# took 1,232 s on a 4.97 GB tree against 1,478 s with detection on a 4.78 GB
	# one; that pair also differs in page cache state, so read it as "about 15 %",
	# not as an exact figure. On a 362 MB slice the flag changed nothing at all.
	STEP "packing with $COMPRESSION_TYPE${LEVEL_OPTION:+ $LEVEL_OPTION} on $PROCESSORS processors"
	PACK_START=$(date +%s)
	podman run --rm \
		-v "$ROOTFS":/src:ro -v "$WORK":/out \
		-v "$REPO_ROOT/config/rootfs/excludes":/excludes:ro \
		-v "$WORK/pseudo.list":/pseudo:ro \
		"$CONTAINER_IMAGE" bash -c "
			DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
			DEBIAN_FRONTEND=noninteractive apt-get install -y -qq squashfs-tools >/dev/null 2>&1
			nice -n 17 mksquashfs /src /out/filesystem.squashfs \
				-comp $COMPRESSION_TYPE $LEVEL_OPTION \
				-processors $PROCESSORS -no-duplicates \
				-wildcards -ef /excludes \
				-pf /pseudo -noappend -no-progress"
	PACK_SECONDS=$(($(date +%s) - PACK_START))
	mv -f "$WORK/filesystem.squashfs" "$BINARY/live/filesystem.squashfs"
	STEP "packed in ${PACK_SECONDS}s: $(stat -c %s "$BINARY/live/filesystem.squashfs") bytes, mode $MODE"
fi

# 5. The pool: the binary hook of the project, run with binary/ as its cwd, the
#    same way live-build runs it.
STEP "trimming the installer pool"
(cd "$BINARY" && sh "$REPO_ROOT/config/hooks/normal/0900-remove-large-firmware.hook.binary")

# 5b. Brand the boot menus and the binary metadata with $VERSION. The root build
#     gets these from config/bootloaders and the 0905 binary hook; this build
#     copies the binary tree from the reference ISO, so the menu titles,
#     .disk/info, the Release description and .disk/mkisofs would otherwise keep
#     the reference version.
STEP "branding the boot menus and Release metadata with version $VERSION"
# The files unpacked from the ISO are read-only; sed -i needs write access to
# both the files and their directories.
chmod -R u+w "$BINARY/isolinux" "$BINARY/boot/grub/live-theme" \
	"$BINARY/dists/trixie" "$BINARY/.disk" 2>/dev/null || true
for f in "$BINARY/isolinux/menu.cfg" "$BINARY/isolinux/live.cfg" \
	"$BINARY/boot/grub/live-theme/theme.txt"; do
	[ -f "$f" ] || continue
	sed -i -E "s/Celestial Linux [0-9]+\.[0-9]+(\.[0-9]+)?/Celestial Linux $VERSION/g" "$f"
done
printf 'Celestial Linux %s (Debian 13.8) - Live amd64 Binary\n' "$VERSION" >"$BINARY/.disk/info"
if [ -f "$BINARY/dists/trixie/Release" ]; then
	sed -i -E "s/^(Description: Celestial Linux) [0-9]+\.[0-9]+(\.[0-9]+)?/\1 $VERSION/" \
		"$BINARY/dists/trixie/Release"
fi
if [ -f "$BINARY/.disk/mkisofs" ]; then
	sed -i -E "s/Celestial Linux [0-9]+\.[0-9]+(\.[0-9]+)?/Celestial Linux $VERSION/g; s/Celestial-[0-9]+\.[0-9]+(\.[0-9]+)?/Celestial-$VERSION/g" \
		"$BINARY/.disk/mkisofs"
fi

# 5a. The Calamares installer medium. Remove the Debian installer payload and
#     its menu entries, add the Calamares boot entry to isolinux and GRUB, and
#     rebuild Release and the checksum files.
STEP "preparing the Calamares installer medium"
"$REPO_ROOT/scripts/prepare-calamares.sh" binary "$BINARY"

# 6. The ISO. The arguments are the ones live-build recorded in .disk/mkisofs
#    of the reference image, with the volume label and output changed.
STEP "packing the ISO"
mkdir -p "$REPO_ROOT/iso"
podman run --rm -v "$BINARY":/binary:ro -v "$REPO_ROOT/iso":/iso \
	"$CONTAINER_IMAGE" bash -c "
		DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
		DEBIAN_FRONTEND=noninteractive apt-get install -y -qq xorriso isolinux >/dev/null 2>&1
		xorriso -as mkisofs -R -r -J -joliet-long -l -cache-inodes -iso-level 3 \
			-isohybrid-mbr /usr/lib/ISOLINUX/isohdpfx.bin -partition_offset 16 \
			-A 'Celestial Linux $VERSION (Debian 13.8)' \
			-p 'Celestial Linux $VERSION (Debian 13.8)' \
			-publisher 'Celestial Linux $VERSION (Debian 13.8)' \
			-V 'Celestial-$VERSION' \
			-b isolinux/isolinux.bin -c isolinux/boot.cat -no-emul-boot \
			-boot-load-size 4 -boot-info-table -eltorito-alt-boot \
			-e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat \
			-isohybrid-apm-hfsplus -o /iso/$ISO_NAME /binary"
chmod a+r "$REPO_ROOT/iso/$ISO_NAME"

STEP "ISO: $REPO_ROOT/iso/$ISO_NAME ($(stat -c %s "$REPO_ROOT/iso/$ISO_NAME") bytes)"

# 7. The ten gates, against the packed image.
if [ "$RUN_GATES" -eq 1 ]; then
	STEP "running the ten gates"
	./scripts/check-special-modes.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-package-manifest.sh "$BINARY/live/filesystem.squashfs" "$BINARY/live/filesystem.packages"
	./scripts/check-image-hygiene.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-desktop-entries.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-fast-startup.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-recovery-mode.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-crash-ui.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-restart-options.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-boot-guard.sh "$BINARY/live/filesystem.squashfs"
	./scripts/check-pre-update-snapshot.sh "$BINARY/live/filesystem.squashfs"
fi
