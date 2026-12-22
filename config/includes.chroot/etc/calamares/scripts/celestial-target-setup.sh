#!/bin/sh
# Celestial target setup, run by Calamares in the installed system's chroot
# after unpackfs and fstab, before the initramfs and bootloader jobs.
#
# It enforces the disk contract the installer advertises: every btrfs mount in
# fstab compresses with zstd level 3, mounts noatime, and names its subvolume.
# It then prepares snapper on /.snapshots, keeps a swap file safe on @swap,
# and makes GRUB boot the @ subvolume explicitly.
set -eu

say() { echo "celestial-target-setup: $*"; }
die() { echo "celestial-target-setup: $*" >&2; exit 1; }

# 1. Every btrfs line in fstab carries the three options, and every expected
#    mount point is there. This is the promise the installer makes; fail the
#    install rather than boot a system that silently lost compression.
awk '
	$1 !~ /^#/ && $3 == "btrfs" {
		if ($4 !~ /(^|,)compress=zstd:3(,|$)/ ||
		    $4 !~ /(^|,)noatime(,|$)/ ||
		    $4 !~ /(^|,)subvol=[^,]+(,|$)/) {
			print "fstab: " $2 " has bad options: " $4 > "/dev/stderr"
			bad = 1
		}
	}
	END { exit bad }
' /etc/fstab || die "fstab does not meet the btrfs contract"

for mp in / /home /.snapshots /var/log /var/cache /var/tmp /opt /srv /swap; do
	awk -v m="$mp" '$1 !~ /^#/ && $2 == m && $3 == "btrfs" { found = 1 }
		END { exit !found }' /etc/fstab ||
		die "fstab has no btrfs entry for $mp"
done
say "fstab: all btrfs mounts use compress=zstd:3,noatime and subvol="

# 2. @swap is never snapshotted, so a swap file there is safe. New files in the
#    directory inherit the no-copy-on-write flag.
if mountpoint -q /swap; then
	chattr +C /swap 2>/dev/null || true
	say "/swap: copy-on-write off for a future swap file"
fi

# 3. snapper. "snapper create-config" refuses a .snapshots that already exists,
#    and this layout creates it as its own subvolume before the install, so the
#    config is written from the package's template instead.
btrfs subvolume show /.snapshots >/dev/null 2>&1 ||
	die "/.snapshots is not a btrfs subvolume"
install -d -m 0755 /etc/snapper/configs
if [ -f /etc/snapper/config-templates/default ]; then
	sed -e 's|^SUBVOLUME=.*|SUBVOLUME="/"|' \
		-e 's|^FSTYPE=.*|FSTYPE="btrfs"|' \
		/etc/snapper/config-templates/default >/etc/snapper/configs/root
else
	cat >/etc/snapper/configs/root <<'EOF'
SUBVOLUME="/"
FSTYPE="btrfs"
QGROUP=""
SPACE_LIMIT="0.5"
FREE_LIMIT="0.2"
ALLOW_USERS=""
ALLOW_GROUPS=""
SYNC_ACL="no"
BACKGROUND_COMPARISON="yes"
COMPRESSION="gzip"
NUMBER_CLEANUP="yes"
NUMBER_MIN_AGE="1800"
NUMBER_LIMIT="50"
NUMBER_LIMIT_IMPORTANT="10"
TIMELINE_CREATE="yes"
TIMELINE_CLEANUP="yes"
TIMELINE_MIN_AGE="1800"
TIMELINE_LIMIT_HOURLY="10"
TIMELINE_LIMIT_DAILY="10"
TIMELINE_LIMIT_WEEKLY="0"
TIMELINE_LIMIT_MONTHLY="10"
TIMELINE_LIMIT_YEARLY="10"
EMPTY_PRE_POST_CLEANUP="yes"
EMPTY_PRE_POST_MIN_AGE="1800"
EOF
fi
chmod 0640 /etc/snapper/configs/root
chown root:root /etc/snapper/configs/root

if [ -f /etc/default/snapper ]; then
	sed -i -e 's|^SNAPPER_CONFIGS=.*|SNAPPER_CONFIGS="root"|' \
		-e 's|^DISABLE_APT_SNAPSHOT=.*|DISABLE_APT_SNAPSHOT="yes"|' /etc/default/snapper
else
	printf 'SNAPPER_CONFIGS="root"\nDISABLE_APT_SNAPSHOT="yes"\n' >/etc/default/snapper
fi
say "snapper: root config on / with snapshots in /.snapshots; Debian 80snapper apt hook disabled"

# The timers and the GRUB snapshot watcher start with the installed system.
systemctl enable snapper-timeline.timer snapper-cleanup.timer >/dev/null 2>&1 || true
systemctl enable celestial-snapshots.path celestial-snapshots.service >/dev/null 2>&1 || true

# 4. Boot the @ subvolume explicitly. fstab mounts / with subvol=@, and the
#    initramfs would otherwise mount the btrfs top level (id 5), which has no
#    init. The fs default subvolume stays 5 because GRUB needs top-level paths.
install -d -m 0755 /etc/default/grub.d
cat >/etc/default/grub.d/99-celestial-btrfs.cfg <<'EOF'
# Celestial: boot @ explicitly; fstab mounts / with subvol=@.
case " $GRUB_CMDLINE_LINUX_DEFAULT " in
*" rootflags="*) ;;
*) GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT rootflags=subvol=@" ;;
esac
EOF
say "GRUB: rootflags=subvol=@ will be in the kernel command line"

# 4b. Boot the same @ subvolume explicitly (above), and reserve the crash
#     kernel memory for the Celestial crash screen. The range syntax is the
#     kernel's own: 128 MB on machines with 512 MB to 3 GB of RAM (including
#     2 GB machines), 128 MB above 3 GB, none below 512 MB. oops=panic makes a
#     kernel oops take the crash screen; panic=30 reboots after 30 s when the
#     crash kernel is not loaded. See doc/crash-screen.md.
cat >/etc/default/grub.d/99-celestial-crash.cfg <<'EOF'
# Celestial crash screen: kexec crash kernel reservation (see doc/crash-screen.md).
case " $GRUB_CMDLINE_LINUX_DEFAULT " in
*" crashkernel="*) ;;
*) GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30" ;;
esac
EOF
say "GRUB: crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30 will be in the kernel command line"

# 4c. The Celestial graphical boot screen (Plymouth). Add splash to the normal
#     installed boot. Remove quiet so a machine where Plymouth cannot start
#     (no usable framebuffer/mode) shows plain text boot messages instead of a
#     black screen. The snapshot entries carry their own splash. Safe mode
#     strips splash and quiet and stays on the text console.
cat >/etc/default/grub.d/99-celestial-splash.cfg <<'EOF'
# Celestial graphical boot screen (Plymouth); see doc/boot-screen/README.md.
case " $GRUB_CMDLINE_LINUX_DEFAULT " in
*" splash "*) ;;
*) GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT splash" ;;
esac
case " $GRUB_CMDLINE_LINUX_DEFAULT " in
*" quiet "*)
	GRUB_CMDLINE_LINUX_DEFAULT=$(printf ' %s ' "$GRUB_CMDLINE_LINUX_DEFAULT" |
		sed 's/ quiet / /g; s/  */ /g; s/^ //; s/ $//')
	;;
esac
EOF
say "GRUB: splash (without quiet) will be in the kernel command line"

# 5. Test hook: celestial.console=ttyS0,115200 on the installer cmdline keeps a
#    serial console on the installed system, so the test harness can drive it.
CONSOLE=$(sed -n 's/.*[ ]celestial\.console=\([^ ]*\).*/\1/p' /proc/cmdline 2>/dev/null || true)
case "$CONSOLE" in
ttyS[0-9] | ttyS[0-9][0-9] | ttyS[0-9],* | ttyS[0-9][0-9],*) ;;
*) CONSOLE="" ;;
esac
if [ -n "$CONSOLE" ]; then
	cat >/etc/default/grub.d/99-celestial-console.cfg <<EOF
# Celestial test hook: serial console on the installed system.
case " \$GRUB_CMDLINE_LINUX_DEFAULT " in
*" console=$CONSOLE "*) ;;
*) GRUB_CMDLINE_LINUX_DEFAULT="\$GRUB_CMDLINE_LINUX_DEFAULT console=tty0 console=$CONSOLE plymouth.ignore-serial-consoles" ;;
esac
EOF
	say "console: console=$CONSOLE will be in the kernel command line"
fi

# 6. Fast Startup keeps a hibernation swap file. On btrfs it must live outside
#    the snapshotted @ subvolume, so point it at @swap in the installed system.
if [ -f /etc/celestial/fast-startup.conf ]; then
	sed -i 's|^SWAPFILE=.*|SWAPFILE=/swap/swap.img|' /etc/celestial/fast-startup.conf
	say "fast-startup: swap file moved to /swap/swap.img"
fi

# 7. The installed system keeps its journal across reboots, so the recovery
#    screen and an administrator can read what happened before a failure. The
#    live medium stays volatile: journald writes to RAM there. The drop-in is
#    written here, in the target, and not shipped in config/includes.chroot,
#    whose files the live session uses too. SystemMaxUse keeps the journal from
#    growing without a limit.
install -d -m 0755 /etc/systemd/journald.conf.d
cat >/etc/systemd/journald.conf.d/50-celestial-persistent.conf <<'EOF'
# Celestial: keep the journal across reboots, capped at 128 MB.
[Journal]
Storage=persistent
SystemMaxUse=128M
EOF
say "journald: persistent journal on /var/log/journal, capped at 128M"

# The live build writes /etc/debian_chroot=liveduring the image build; left in
# the installed root it makes every shell prompt say "(live)". Remove it.
rm -f /etc/debian_chroot

# The live build puts the same Debian repositories in /etc/apt/sources.list
# (with deb-src lines) and in sources.list.d/debian-updates-security-backports.list.
# apt then prints duplicate-target warnings on every update. The sources.list.d
# list is the Celestial archive configuration, so remove the generated file.
rm -f /etc/apt/sources.list

# 8. Dracut is the installed system's initramfs generator. The live image
#    keeps initramfs-tools for its live-boot initrd, and Debian's dracut
#    conflicts with initramfs-tools, so dracut ships as offline .deb files in
#    /usr/share/celestial/install-packages. Install them here; apt removes
#    initramfs-tools and cryptsetup-initramfs, and dracut provides
#    linux-initramfs-tool. zstd is already installed from the package list, so
#    dracut compresses the new initrd with zstd.
pkgdir=/usr/share/celestial/install-packages
if ! command -v dracut >/dev/null 2>&1; then
	ls "$pkgdir"/dracut_*.deb "$pkgdir"/dracut-core_*.deb >/dev/null 2>&1 ||
		die "no dracut packages in $pkgdir"
	say "installing dracut from the offline packages"
	printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
	chmod 0755 /usr/sbin/policy-rc.d
	if ! DEBIAN_FRONTEND=noninteractive apt-get -y \
		-o Dpkg::Options::=--force-confdef \
		-o Dpkg::Options::=--force-confold \
		--no-install-recommends install \
		"$pkgdir"/dracut_*.deb "$pkgdir"/dracut-core_*.deb; then
		rm -f /usr/sbin/policy-rc.d
		die "cannot install dracut from $pkgdir"
	fi
	rm -f /usr/sbin/policy-rc.d
	command -v dracut >/dev/null 2>&1 || die "dracut is still missing after install"
	[ -f /etc/dracut.conf.d/99-celestial.conf ] ||
		die "/etc/dracut.conf.d/99-celestial.conf is missing after the install"
	say "dracut installed; the installed system builds its initramfs with dracut and zstd"
fi
rm -rf "$pkgdir"

# 9. Celestial Recovery on the installed disk: the read-only @recovery
#    subvolume copied from the live medium, its /recovery mount and the GRUB
#    entry wiring. This runs before the bootloader job so update-grub sees it.
/bin/sh /etc/calamares/scripts/celestial-recovery-install.sh

# 10. Provision Fast Startup now, so the installed system can hibernate on its
#     first boot: create the @swap swap file sized for this machine's RAM,
#     write /etc/celestial/resume.conf, the GRUB resume drop-in, and the
#     dracut initramfs that carries the resume generator and configuration.
#     The bootloader job runs update-grub again afterwards.
if [ -x /usr/local/bin/celestial-fast-startup ]; then
	say "fast-startup: provisioning the hibernation swap file and resume configuration"
	CELESTIAL_FAST_STARTUP_TARGET=1 /usr/local/bin/celestial-fast-startup setup ||
		die "fast-startup: cannot provision the hibernation swap file"
fi
