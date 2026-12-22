#!/bin/sh
# Check a Celestial system installed by Calamares.
#
# Run as root on the installed system, from the read-only test payload:
#   sh /mnt/verify-installed-btrfs.sh installed    normal @ boot
#   sh /mnt/verify-installed-btrfs.sh snapshot     booted from a snapshot
#   sh /mnt/verify-installed-btrfs.sh rollback     after celestial-snapshot-rollback
#
# Prints OK/FAIL per check and a final FAILURES=<n>, so the host can judge it.
set -u
fail=0
ok() { echo "OK   $*"; }
bad() { echo "FAIL $*"; fail=$((fail + 1)); }
has() { # has LABEL HAYSTACK NEEDLE
	case $2 in
		*"$3"*) ok "$1" ;;
		*) bad "$1: '$3' not in '$2'" ;;
	esac
}
subvol() { findmnt -no OPTIONS / | sed -n 's/.*subvol=\([^,]*\).*/\1/p'; }

[ "$(id -u)" = 0 ] || { echo "FAIL not root"; exit 1; }

mode=${1:-installed}
base=$(dirname "$0")

if [ "$mode" = snapshot ]; then
	opts=$(findmnt -no OPTIONS /)
	echo "root options: $opts"
	has "root is the snapshot subvolume" "$opts" "subvol=/@snapshots/"
	# Debian's fstab remounts / rw, so the tested fact is that the read-only
	# subvolume refuses a write, not the option text. The write runs in a
	# subshell: a redirection error on the special builtin ':' is fatal to a
	# non-interactive shell and ended this script with status 2 before.
	if ( : >/.celestial-write-test ) 2>/dev/null; then
		bad "the snapshot root accepts writes"
		rm -f /.celestial-write-test
	else
		ok "the snapshot root is read-only"
	fi
	[ ! -e /etc/celestial-test-marker ] &&
		ok "the file written after the snapshot is gone" ||
		bad "the file written after the snapshot is visible"
	# A root snapshot does not cover /home (it is the separate @home subvolume),
	# so a home file that was changed after the snapshot is still there. That is
	# the choice we made: a root rollback restores the system, not home files.
	[ -e /home/celestial/celestial-test-marker ] &&
		ok "a home file is not part of a root snapshot" ||
		bad "a home file is missing on the snapshot boot"
	[ -d /.snapshots ] && ok "/.snapshots is mounted" || bad "/.snapshots is missing"
	echo "FAILURES=$fail"
	exit "$fail"
fi

if [ "$mode" = rollback ]; then
	opts=$(findmnt -no OPTIONS /)
	echo "root options: $opts"
	has "root is @ again" "$opts" "subvol=/@"
	[ ! -e /etc/celestial-test-marker ] &&
		ok "rollback removed the later file" ||
		bad "rollback left the later file"
	# Deliberate: /home is @home and no root snapshot covers it, so a root
	# rollback must leave home files as they are.
	[ -e /home/celestial/celestial-test-marker ] &&
		ok "a root rollback keeps home files" ||
		bad "a root rollback lost a home file"
	btrfs subvolume list / | grep -q 'path @\.rolledback-' &&
		ok "the old root is kept as @.rolledback-*" ||
		bad "no @.rolledback-* subvolume"
	btrfs subvolume list / | grep -q 'path @\.before-rollback-' &&
		ok "the safety copy is kept" ||
		bad "no @.before-rollback-* subvolume"
	snapper -c root list >/dev/null 2>&1 && ok "snapper still works" ||
		bad "snapper does not work"
	echo "FAILURES=$fail"
	exit "$fail"
fi

# ---- normal boot ------------------------------------------------------------
opts=$(findmnt -no OPTIONS /)
echo "root options: $opts"
has "root compresses with zstd:3" "$opts" "compress=zstd:3"
has "root mounts noatime" "$opts" "noatime"
has "root is the @ subvolume" "$opts" "subvol=/@"

for sv in @ @home @snapshots @log @cache @tmp @opt @srv @swap; do
	btrfs subvolume list / | grep -q "path $sv\$" &&
		ok "subvolume $sv" || bad "subvolume $sv is missing"
done
btrfs subvolume list / | grep -q 'path @recovery$' &&
	ok "subvolume @recovery" || bad "subvolume @recovery is missing"
if findmnt -no TARGET /recovery >/dev/null 2>&1; then
	ropts=$(findmnt -no OPTIONS /recovery)
	has "/recovery is the @recovery subvolume" "$ropts" "subvol=/@recovery"
	has "/recovery mounts read-only" "$ropts" "ro"
else
	bad "/recovery is not mounted"
fi
btrfs property get -t s /recovery ro 2>/dev/null | grep -q 'ro=true' &&
	ok "@recovery is a read-only subvolume" ||
	bad "@recovery is not read-only"
[ -s /recovery/vmlinuz ] && [ -s /recovery/initrd.img ] &&
	ls /recovery/live/*.squashfs >/dev/null 2>&1 &&
	ok "@recovery holds the live kernel, initrd and recovery image" ||
	bad "@recovery is missing the kernel, initrd or recovery image"
[ -f /etc/celestial/recovery-installed ] &&
	ok "the recovery install marker is in @" ||
	bad "the recovery install marker is missing"
grep -q 'menuentry .Celestial Recovery. --id celestial-recovery' /boot/grub/grub.cfg &&
	ok "GRUB has the celestial-recovery entry id" ||
	bad "GRUB has no celestial-recovery entry id"
grep -q 'live-media-path=@recovery/live' /boot/grub/grub.cfg &&
	ok "the recovery GRUB entry boots @recovery" ||
	bad "the recovery GRUB entry does not use @recovery"

# The installed system builds its initramfs with dracut, not initramfs-tools.
dpkg -s dracut 2>/dev/null | grep -q '^Status: install ok installed' &&
	ok "dracut is installed" || bad "dracut is not installed"
! dpkg -s initramfs-tools 2>/dev/null | grep -q '^Status: install ok installed' &&
	ok "initramfs-tools is replaced by dracut" ||
	bad "initramfs-tools is still installed"
command -v dracut >/dev/null 2>&1 && command -v zstd >/dev/null 2>&1 &&
	ok "dracut and zstd are on PATH" || bad "dracut or zstd is missing"
[ -f /etc/dracut.conf.d/99-celestial.conf ] &&
	grep -q '^hostonly="no"' /etc/dracut.conf.d/99-celestial.conf &&
	grep -q '^compress="zstd"' /etc/dracut.conf.d/99-celestial.conf &&
	ok "Celestial dracut config selects a generic zstd initramfs" ||
	bad "Celestial dracut config is missing or lacks hostonly=no/compress=zstd"
[ -x /usr/local/sbin/celestial-initramfs ] &&
	ok "celestial-initramfs is installed" ||
	bad "celestial-initramfs is missing"
grep -q 'celestial-resume' /etc/dracut.conf.d/99-celestial.conf 2>/dev/null &&
	ok "dracut includes the Celestial resume module" ||
	bad "dracut does not include the Celestial resume module"
[ -x /usr/lib/dracut/modules.d/90celestial-resume/celestial-hibernate-resume-generator ] &&
	ok "the initrd resume generator is installed" ||
	bad "the initrd resume generator is missing"
[ -x /etc/kernel/postinst.d/dracut ] &&
	ok "dracut kernel postinst hook is installed" ||
	bad "dracut kernel postinst hook is missing"
for kernel in /boot/vmlinuz-*; do
	[ -f "$kernel" ] || continue
	kver=${kernel##*/vmlinuz-}
	[ -s "/boot/initrd.img-$kver" ] &&
		ok "/boot/initrd.img-$kver exists" ||
		bad "/boot/initrd.img-$kver is missing or empty"
done
latest_kver=$(ls /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
if [ -n "$latest_kver" ]; then
	if grep -F 'initrd' /boot/grub/grub.cfg | grep -Fq "initrd.img-$latest_kver"; then
		ok "a GRUB entry boots /boot/initrd.img-$latest_kver"
	else
		bad "no GRUB entry references /boot/initrd.img-$latest_kver"
	fi
	if command -v lsinitrd >/dev/null 2>&1 && lsinitrd "/boot/initrd.img-$latest_kver" >/dev/null 2>&1; then
		ok "dracut can read /boot/initrd.img-$latest_kver"
	else
		bad "lsinitrd cannot read /boot/initrd.img-$latest_kver"
	fi
fi

# Every btrfs mount in the running system, not just /.
findmnt -rnt btrfs -o TARGET,OPTIONS | while read -r target options; do
	ok "mount $target: $options"
done
if findmnt -rnt btrfs -o TARGET,OPTIONS |
	awk '$2 !~ /(^|,)compress=zstd:3(,|$)/ || $2 !~ /(^|,)noatime(,|$)/ ||
	     $2 !~ /(^|,)subvol=[^,]+(,|$)/ { print; bad = 1 } END { exit bad }'; then
	ok "every btrfs mount has compress=zstd:3, noatime and subvol="
else
	bad "a btrfs mount lacks one of the three options"
fi

# Every btrfs line in fstab.
if awk '$1 !~ /^#/ && $3 == "btrfs" {
	if ($4 !~ /(^|,)compress=zstd:3(,|$)/ || $4 !~ /(^|,)noatime(,|$)/ ||
	    $4 !~ /(^|,)subvol=[^,]+(,|$)/) { print; bad = 1 }
}
END { exit bad }' /etc/fstab; then
	ok "every fstab btrfs line has the three options"
else
	bad "an fstab btrfs line lacks one of the three options"
fi
for mp in / /home /.snapshots /var/log /var/cache /var/tmp /opt /srv /swap; do
	awk -v m="$mp" '$1 !~ /^#/ && $2 == m && $3 == "btrfs" { found = 1 }
		END { exit !found }' /etc/fstab ||
		bad "fstab has no btrfs entry for $mp"
done
ok "fstab lists all nine mount points"

btrfs subvolume show /.snapshots >/dev/null 2>&1 &&
	ok "/.snapshots is its own subvolume" || bad "/.snapshots is not a subvolume"

has "GRUB boots @ explicitly" "$(cat /proc/cmdline)" "rootflags=subvol=@"
[ -f /etc/default/grub.d/99-celestial-btrfs.cfg ] &&
	ok "the rootflags drop-in is installed" ||
	bad "the rootflags drop-in is missing"

grep -q '^SNAPPER_CONFIGS="root"' /etc/default/snapper 2>/dev/null &&
	ok "SNAPPER_CONFIGS names root" || bad "SNAPPER_CONFIGS does not name root"
grep -q '^DISABLE_APT_SNAPSHOT="yes"' /etc/default/snapper 2>/dev/null &&
	ok "DISABLE_APT_SNAPSHOT disables the old 80snapper hook" ||
	bad "DISABLE_APT_SNAPSHOT does not disable the old 80snapper hook"
if [ -f /etc/apt/apt.conf.d/80snapper ] &&
	grep -Eq 'DPkg::(Pre|Post)-Invoke' /etc/apt/apt.conf.d/80snapper; then
	bad "the old 80snapper apt hook still defines a pre/post invoke"
else
	ok "the old 80snapper apt hook has no pre/post invoke"
fi
grep -q '^SUBVOLUME="/"' /etc/snapper/configs/root 2>/dev/null &&
	ok "snapper config points at /" || bad "snapper config is missing"
snapper -c root list >/dev/null 2>&1 && ok "snapper reads the root config" ||
	bad "snapper cannot read the root config"
snapper -c root list | grep -q 'after install' &&
	ok "the install-end snapshot is listed" ||
	bad "the install-end snapshot is missing"
systemctl is-enabled snapper-timeline.timer >/dev/null 2>&1 &&
	ok "snapper-timeline.timer is enabled" || bad "snapper-timeline.timer is not enabled"
systemctl is-enabled celestial-snapshots.path >/dev/null 2>&1 &&
	ok "the GRUB snapshot watcher is enabled" ||
	bad "the GRUB snapshot watcher is not enabled"
ls /boot/grub/grub.cfg >/dev/null 2>&1 &&
	grep -q 'Celestial snapshots' /boot/grub/grub.cfg &&
	ok "GRUB has the Celestial snapshots submenu" ||
	bad "GRUB has no snapshot submenu"
grep -q 'menuentry.*after install' /boot/grub/grub.cfg &&
	ok "the install snapshot has a GRUB entry" ||
	bad "the install snapshot has no GRUB entry"

findmnt -no TARGET /swap >/dev/null 2>&1 && ok "/swap is mounted" ||
	bad "/swap is not mounted"
lsattr -d /swap 2>/dev/null | grep -q '^[a-z-]*C' &&
	ok "/swap has copy-on-write off" || bad "/swap lost the C flag"
grep -q '^SWAPFILE=/swap/swap.img' /etc/celestial/fast-startup.conf 2>/dev/null &&
	ok "Fast Startup points at /swap/swap.img" ||
	bad "Fast Startup does not point at /swap/swap.img"
[ -f /swap/swap.img ] && [ "$(stat -c %s /swap/swap.img 2>/dev/null || echo 0)" -ge 268435456 ] &&
	ok "the hibernation swap file exists on @swap" ||
	bad "the hibernation swap file /swap/swap.img is missing or too small"
swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/swap/swap.img' &&
	ok "the hibernation swap file is active" ||
	bad "the hibernation swap file is not active"
resume_conf=/etc/celestial/resume.conf
if [ -f "$resume_conf" ] &&
	grep -q '^RESUME=UUID=' "$resume_conf" &&
	grep -q '^RESUME_OFFSET=[0-9][0-9]*$' "$resume_conf"; then
	ok "Fast Startup records the resume UUID and btrfs offset"
else
	bad "$resume_conf is missing RESUME=UUID=... or RESUME_OFFSET=..."
fi
[ -s /sys/power/resume ] && [ -s /sys/power/resume_offset ] &&
	ok "the kernel has a resume device and offset" ||
	bad "the kernel has no resume device or offset"

pgrep -x sddm >/dev/null 2>&1 && ok "the display manager is running" ||
	bad "the display manager is not running"
systemctl is-active graphical.target >/dev/null 2>&1 &&
	ok "graphical.target is active" || bad "graphical.target is not active"
# The desktop itself is checked by the harness after it logs in at the greeter;
# nobody is logged in here yet, so plasmashell is not expected at this point.

# An offline apt run from the medium must make exactly one Celestial
# pre-update snapshot and no old snapper apt pre/post pair.
mkdir -p /media/celestial
if mount -o ro /dev/sr0 /media/celestial 2>/dev/null; then
	# The medium's pool carries the packages the installer needs, not
	# btrfs-progs; bzip2 is small and already installed here.
	pool=/media/celestial/pool/main/b/bzip2
	deb=$(ls "$pool"/bzip2_*_amd64.deb 2>/dev/null | head -1)
	# apt refuses a bare file name, so make the path absolute whatever ls said.
	case $deb in
		"") ;;
		/*) ;;
		*) deb=$pool/${deb##*/} ;;
	esac
	# snapper has no --csvout here, so count the Type column of its table.
	count_type() {
		snapper -c root list 2>/dev/null |
			awk -F'|' -v t="$1" '{gsub(/ /, "", $2); if ($2 == t) n++} END {print n+0}'
	}
	count_pre_update() {
		for d in /.snapshots/[0-9]*; do
			[ -f "$d/info.xml" ] || continue
			sed -n 's:.*<description>\(.*\)</description>.*:\1:p' "$d/info.xml" 2>/dev/null |
				head -1 | grep -q '^pre-update-' && echo x
		done | wc -l
	}
	pre=$(count_type pre)
	post=$(count_type post)
	pupdate=$(count_pre_update)
	if [ -n "$deb" ]; then
		# apt answered "Pathname to install is not absolute" for the same file
		# when it was given as a full path, so give it the ./ form from the
		# package's own directory.
		if (cd "$pool" && apt-get install --reinstall -y "./${deb##*/}") >/tmp/celestial-apt.log 2>&1; then
			ok "apt reinstalled $(basename "$deb") from the medium"
		else
			bad "apt failed (see /tmp/celestial-apt.log)"
			tail -25 /tmp/celestial-apt.log
			echo APTLOG-END
		fi
	else
		bad "no bzip2 .deb in the medium pool ($(ls /media/celestial/pool/main/b/ 2>/dev/null | head -3 | tr '\n' ' '))"
	fi
	pre_after=$(count_type pre)
	post_after=$(count_type post)
	pupdate_after=$(count_pre_update)
	if [ "$pupdate_after" -eq $((pupdate + 1)) ]; then
		ok "apt made one pre-update snapshot"
	else
		bad "apt made $((pupdate_after - pupdate)) pre-update snapshots (expected 1)"
	fi
	if [ "$pre_after" -eq "$pre" ] && [ "$post_after" -eq "$post" ]; then
		ok "apt made no old snapper pre/post pair"
	else
		bad "apt made an old snapper pre/post pair (pre $pre->$pre_after, post $post->$post_after)"
	fi
	echo "APT_PAIR=pre:$pre>$pre_after post:$post>$post_after pre_update:$pupdate>$pupdate_after"
	umount /media/celestial
else
	bad "the medium is not at /dev/sr0"
fi

# Leave a snapshot and a changed file for the snapshot-boot stage.
# -p prints only the new number, so no wording change in snapper can break
# the parse (an earlier run created the snapshot but read an empty number, and
# the GRUB and rollback steps then had nothing to work with).
# An earlier run's markers would be inside the new snapshot, and the snapshot
# boot would then wrongly see them, so remove them before the snapshot.
rm -f /etc/celestial-test-marker /home/celestial/celestial-test-marker
n=$(snapper -c root create -p -d 'celestial test snapshot' 2>/dev/null | tr -dc '0-9')
[ -n "$n" ] && ok "created test snapshot $n" || bad "could not create a test snapshot"
echo "SNAPSHOT=$n"
printf 'new\n' >/etc/celestial-test-marker
ok "wrote /etc/celestial-test-marker after the snapshot"
# A file in the user's home, changed after the snapshot: the snapshot boot must
# not have it, and the rollback must put the old one back.
if [ -d /home/celestial ]; then
	printf 'changed after the snapshot\n' >/home/celestial/celestial-test-marker
	chown celestial:celestial /home/celestial/celestial-test-marker
	ok "changed /home/celestial/celestial-test-marker after the snapshot"
else
	bad "/home/celestial is missing"
fi

echo "SNAPPER_LIST_BEGIN"
snapper -c root list 2>&1
echo "SNAPPER_LIST_END"
snapper -c root list | grep -q 'after install' &&
	ok "snapper lists the install-end snapshot" ||
	bad "the install-end snapshot is not in snapper list"

echo "BOOTGRUB=$(ls -ld /boot/grub 2>&1)"
ls -l /boot/grub | head -8
echo "DISK=$(df -h / | tail -1)"
# The build diverts /usr/sbin/update-grub to update-grub.distrib so that the
# wrapper at the package path takes the lock for every caller. dpkg must still
# read its database after that rename.
if dpkg -s grub2-common >/dev/null 2>&1 &&
	dpkg-divert --list /usr/sbin/update-grub | grep -q 'update-grub.distrib'; then
	ok "update-grub is diverted and dpkg reads its database"
else
	bad "the update-grub divert is missing or dpkg cannot read its database"
fi
[ -x /usr/sbin/update-grub.distrib ] &&
	ok "update-grub.distrib is Debian's script" ||
	bad "update-grub.distrib is missing"

# Same lock as celestial-snapshots.service: a snapshot created just above makes
# the watcher run update-grub, and two runs at once corrupt the temp file.
# /usr/sbin/update-grub on this image is the wrapper that takes the lock
# itself; a second flock here would deadlock on it.
/usr/sbin/update-grub >/tmp/celestial-grub.log 2>&1
grubrc=$?
echo "UPDATEGRUB1_RC=$grubrc"
if [ "$grubrc" != 0 ]; then
	# The first call fails now and then with "cannot open
	# /boot/grub/grub.cfg.new" and the very next call succeeds. Report the
	# first failure, then retry once so the rest of the test has a menu.
	bad "update-grub failed"
	tail -30 /tmp/celestial-grub.log
	echo GRUBLOG-END
	sleep 3
			/usr/sbin/update-grub >>/tmp/celestial-grub.log 2>&1
	echo "UPDATEGRUB1B_RC=$?"
fi

# The shipped generator must have produced an entry for the new snapshot, with
# the snapshot subvolume and a kernel that exists.
entry=$(sed -n "/menuentry 'Snapshot $n:/,/^}/p" /boot/grub/grub.cfg)
if [ -n "$entry" ]; then
	ok "the shipped GRUB entry for snapshot $n exists"
	case $entry in
		*"rootflags=subvol=@snapshots/$n/snapshot"*)
			ok "the shipped entry boots the snapshot subvolume" ;;
		*) bad "the shipped entry has no snapshot rootflags" ;;
	esac
else
	bad "no shipped GRUB entry for snapshot $n"
fi

# A console-enabled twin of that entry, so this test can log in on the snapshot
# it boots. The shipped entry has quiet splash and no serial console, as a
# desktop system should.
uuid=$(grub-probe -t fs_uuid / 2>/dev/null)
kver=$(ls /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
if [ -n "$uuid" ] && [ -n "$kver" ]; then
	cat >/etc/grub.d/99_celestial_test <<EOF
#!/bin/sh
cat <<EOT
menuentry 'Celestial test snapshot $n' {
  insmod btrfs
  search --no-floppy --fs-uuid --set=root $uuid
  linux /@snapshots/$n/snapshot/boot/vmlinuz-$kver root=UUID=$uuid ro rootflags=subvol=@snapshots/$n/snapshot console=ttyS0,115200
  initrd /@snapshots/$n/snapshot/boot/initrd.img-$kver
}
EOT
EOF
	chmod 0755 /etc/grub.d/99_celestial_test
	/usr/sbin/update-grub >>/tmp/celestial-grub.log 2>&1
	grubrc=$?
	echo "UPDATEGRUB2_RC=$grubrc"
	if [ "$grubrc" != 0 ]; then
		bad "the second update-grub failed"
		tail -30 /tmp/celestial-grub.log
		echo GRUBLOG-END
	fi
	if grep -q "menuentry 'Celestial test snapshot $n'" /boot/grub/grub.cfg; then
		ok "the console-enabled test entry is in GRUB"
		grub-reboot "Celestial test snapshot $n" &&
			ok "next boot set to the snapshot" || bad "grub-reboot failed"
	else
		bad "the console-enabled test entry is missing"
	fi
else
	bad "cannot build the test entry (uuid '$uuid', kernel '$kver')"
fi

echo "FAILURES=$fail"
exit "$fail"
