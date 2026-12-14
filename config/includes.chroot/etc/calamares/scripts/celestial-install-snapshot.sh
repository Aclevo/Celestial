#!/bin/sh
# Run by Calamares in the target after the bootloader: take the install-end
# snapshot, put it in the GRUB menu, and remove the installer from the target.
#
# The snapshot is made with btrfs and an info.xml, not with "snapper create":
# the Calamares job runs in a chroot, where snapper has no system D-Bus and no
# snapperd. The metadata is the format snapper itself writes, so "snapper list"
# and the GRUB generator read it as a normal single snapshot.
set -eu

say() { echo "celestial-install-snapshot: $*"; }
die() { echo "celestial-install-snapshot: $*" >&2; exit 1; }

[ -d /.snapshots ] || die "/.snapshots is missing"
btrfs subvolume show /.snapshots >/dev/null 2>&1 ||
	die "/.snapshots is not a btrfs subvolume"

N=$(ls -1d /.snapshots/[0-9]* 2>/dev/null | sed 's|.*/||' | sort -n | tail -1)
N=$(( ${N:-0} + 1 ))
DIR=/.snapshots/$N
[ -e "$DIR" ] && die "$DIR already exists"

mkdir -p "$DIR"
btrfs subvolume snapshot -r / "$DIR/snapshot" || die "cannot snapshot /"
cat >"$DIR/info.xml" <<EOF
<?xml version="1.0"?>
<snapshot>
  <type>single</type>
  <num>$N</num>
  <date>$(date '+%Y-%m-%d %H:%M:%S')</date>
  <description>after install</description>
  <cleanup>number</cleanup>
  <userdata>
    <important>yes</important>
  </userdata>
</snapshot>
EOF
chmod 0755 "$DIR"
say "snapshot $N taken: after install"

# The bootloader module already ran; run it again so the snapshot is in the
# menu from the first boot.
update-grub || die "update-grub failed"

# The installed system is not a live medium. Remove the installer itself and
# the live-only launchers; the Calamares job and this script are done with
# /etc/calamares by now.
rm -rf /etc/calamares \
	/usr/local/bin/celestial-install \
	/etc/xdg/autostart/celestial-install.desktop \
	/usr/share/applications/celestial-install.desktop \
	/etc/skel/Desktop/celestial-install.desktop \
	/etc/polkit-1/rules.d/49-celestial-calamares.rules
say "installer files removed from the target"
