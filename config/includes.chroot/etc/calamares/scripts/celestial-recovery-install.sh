#!/bin/sh
# Build the installed recovery subvolume @recovery and its mount wiring.
#
# Run by celestial-target-setup.sh inside the target chroot, after fstab and
# before the bootloader job. The live medium is bind-mounted at /run/live/medium
# by the Calamares mount module. Everything copied comes from files already on
# the live image, so the ISO does not grow.
#
# @recovery holds the live kernel, initrd, the live SquashFS images (the
# recovery screen and every tool it needs), and the memtest86+ boot images.
# It is made read-only and mounted at /recovery by fstab. GRUB entry
# celestial-recovery boots it with live-media-path=@recovery/live.
set -eu

say() { echo "celestial-recovery-install: $*"; }
die() { echo "celestial-recovery-install: $*" >&2; exit 1; }

MEDIA=/run/live/medium
[ -d "$MEDIA/live" ] || die "the live medium is not mounted at $MEDIA"

# Find the btrfs device that holds the target root @. Inside the Calamares
# chroot /proc/self/mountinfo shows the target mount with root /@ and source
# /dev/...; findmnt is tried first because it reads the same table.
# Refresh Celestial mounts the new root from a staging subvolume, so the
# caller can name the target device. Without it, detect it from mountinfo.
dev=${CELESTIAL_BTRFS_DEV:-}
if [ -n "$dev" ] && [ ! -b "$dev" ]; then
	die "CELESTIAL_BTRFS_DEV=$dev is not a block device"
fi
if [ -z "$dev" ] && command -v findmnt >/dev/null 2>&1; then
	cand=$(findmnt -no SOURCE / 2>/dev/null || true)
	case $cand in
	/dev/*) [ -b "$cand" ] && dev=$cand ;;
	esac
fi
if [ -z "$dev" ] && [ -r /proc/self/mountinfo ]; then
	dev=$(awk '
		$0 ~ / - btrfs / && $4 == "/@" {
			for (i = 1; i <= NF; i++)
				if ($i == "btrfs") { print $(i + 1); exit }
		}' /proc/self/mountinfo)
fi
if [ -z "$dev" ] && [ -r /proc/self/mountinfo ]; then
	# A root mounted from the top-level path of a subvolume can show the
	# source after the btrfs marker with options subvol=/@.
	dev=$(awk '
		$0 ~ / - btrfs / && $0 ~ /subvol=\/@(,| )/ {
			for (i = 1; i <= NF; i++)
				if ($i == "btrfs") { print $(i + 1); exit }
		}' /proc/self/mountinfo)
fi
[ -n "$dev" ] && [ -b "$dev" ] || die "cannot find the target btrfs device"
say "target btrfs device: $dev"

TMP=$(mktemp -d /run/celestial-recovery-top.XXXXXX)
cleanup() {
	umount "$TMP" 2>/dev/null || umount -l "$TMP" 2>/dev/null || true
	rmdir "$TMP" 2>/dev/null || true
}
trap cleanup EXIT
mount -t btrfs -o subvolid=5,compress=zstd:3,noatime "$dev" "$TMP" ||
	die "cannot mount the btrfs top level of $dev"

# Build the new @recovery beside the old one and replace it only when the copy
# is complete. Refresh can run from the installed disk's own @recovery, so the
# source layers may live inside the old subvolume while they are copied.
NEW_RECOVERY="$TMP/@recovery.new-$$"
OLD_RECOVERY=
cleanup_new_recovery() {
	if [ -n "${NEW_RECOVERY:-}" ] &&
		btrfs subvolume show "$NEW_RECOVERY" >/dev/null 2>&1; then
		btrfs property set -t s "$NEW_RECOVERY" ro false >/dev/null 2>&1 || true
		btrfs subvolume delete "$NEW_RECOVERY" >/dev/null 2>&1 || true
	fi
}
n=0
while btrfs subvolume show "$NEW_RECOVERY" >/dev/null 2>&1; do
	n=$((n + 1))
	NEW_RECOVERY="$TMP/@recovery.new-$$-$n"
done
btrfs subvolume create "$NEW_RECOVERY" || die "cannot create @recovery"
mkdir -p "$NEW_RECOVERY/live"

[ -f "$MEDIA/live/vmlinuz" ] || {
	cleanup_new_recovery
	die "no live/vmlinuz on the medium"
}
[ -f "$MEDIA/live/initrd.img" ] || {
	cleanup_new_recovery
	die "no live/initrd.img on the medium"
}
cp -f "$MEDIA/live/vmlinuz" "$NEW_RECOVERY/vmlinuz" || {
	cleanup_new_recovery
	die "cannot copy live/vmlinuz into @recovery"
}
cp -f "$MEDIA/live/initrd.img" "$NEW_RECOVERY/initrd.img" || {
	cleanup_new_recovery
	die "cannot copy live/initrd.img into @recovery"
}

found=0
for sq in "$MEDIA"/live/*.squashfs; do
	[ -f "$sq" ] || continue
	cp -f "$sq" "$NEW_RECOVERY/live/${sq##*/}" || {
		cleanup_new_recovery
		die "cannot copy ${sq##*/} into @recovery"
	}
	found=1
done
if [ "$found" != 1 ]; then
	cleanup_new_recovery
	die "no live/*.squashfs on the medium"
fi

memtest=no
for m in memtest.bin memtest.efi; do
	if [ -f "$MEDIA/live/$m" ]; then
		cp -f "$MEDIA/live/$m" "$NEW_RECOVERY/$m" || {
			cleanup_new_recovery
			die "cannot copy live/$m into @recovery"
		}
		[ "$m" = memtest.bin ] && memtest=yes
	fi
done
sync
btrfs property set -t s "$NEW_RECOVERY" ro true || {
	cleanup_new_recovery
	die "cannot make @recovery read-only"
}
if btrfs subvolume show "$TMP/@recovery" >/dev/null 2>&1; then
	btrfs property set -t s "$TMP/@recovery" ro false || true
	OLD_RECOVERY="$TMP/@recovery.old-$$"
	mv "$TMP/@recovery" "$OLD_RECOVERY" || {
		cleanup_new_recovery
		die "cannot move the old @recovery"
	}
fi
if ! mv "$NEW_RECOVERY" "$TMP/@recovery"; then
	[ -n "$OLD_RECOVERY" ] && mv "$OLD_RECOVERY" "$TMP/@recovery"
	cleanup_new_recovery
	die "cannot install the new @recovery"
fi
NEW_RECOVERY=
if [ -n "$OLD_RECOVERY" ]; then
	btrfs subvolume delete "$OLD_RECOVERY" ||
		say "warning: cannot remove the old @recovery ($OLD_RECOVERY)"
fi
size=$(du -sb "$TMP/@recovery" | cut -f1)
say "@recovery ready and read-only: $size bytes ($(du -sh "$TMP/@recovery" | cut -f1) on disk)"

umount "$TMP" || die "cannot unmount the btrfs top level"
rmdir "$TMP" 2>/dev/null || true
trap - EXIT

# The mount wiring: an empty /recovery in @ and an fstab line that mounts the
# read-only subvolume there. The ro option matches the subvolume property.
mkdir -p /recovery
uuid=$(blkid -s UUID -o value "$dev" 2>/dev/null || true)
[ -n "$uuid" ] || die "cannot read the UUID of $dev"
if ! awk '$1 !~ /^#/ && $2 == "/recovery" { found = 1 } END { exit !found }' \
	/etc/fstab; then
	printf 'UUID=%s /recovery btrfs ro,noatime,compress=zstd:3,subvol=@recovery 0 0\n' \
		"$uuid" >>/etc/fstab
	say "fstab: /recovery mounts @recovery read-only"
fi
# A marker in @ for the GRUB generator, which runs in this chroot and cannot
# see inside the unmounted @recovery subvolume.
mkdir -p /etc/celestial
if [ "$memtest" = yes ]; then
	: >/etc/celestial/recovery-memtest
fi
: >/etc/celestial/recovery-installed
say "installed Celestial Recovery: subvolume @recovery on $dev"
