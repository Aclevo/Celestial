#!/bin/bash
# Put the Calamares installer, its Btrfs layout and its snapshot tools on a
# Celestial image, and keep the Debian installer off the medium.
#
# usage: prepare-calamares.sh tree ROOTFS
#        prepare-calamares.sh manifest ROOTFS MANIFEST
#        prepare-calamares.sh binary BINARY_DIR
#
#   tree      install config/package-lists/calamares.list.chroot into ROOTFS
#             with a rootless podman chroot apt run (--no-install-recommends,
#             offline install, build-time network only)
#   manifest  write live/filesystem.packages from the tree's dpkg status, the
#             same two columns check-package-manifest.sh renders
#   binary    remove install/, the .udeb pool and the d-i index, add the
#             Calamares boot entry, rebuild Release and the checksum files
#
# Needs podman (tree), python3 and coreutils.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
LIST=$REPO_ROOT/config/package-lists/calamares.list.chroot
# Lists the rootless tree must install on top of the reference ISO. The root
# build reads every config/package-lists/*.list.chroot itself; this script is
# what puts the non-Calamares lists into the rootless tree.
EXTRA_LISTS="$REPO_ROOT/config/package-lists/restart-options.list.chroot"
# Packages the current image needs that the reference ISO tree does not carry
# and no package above pulls in. gpgv verifies signed component manifests
# (celestial-component-apply); apt in trixie uses sqv instead.
EXTRA_PACKAGES="gpgv"
CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}
. "$HERE/lib/tool.sh"

die() {
	echo "prepare-calamares: $*" >&2
	exit 1
}

list_packages() {
	awk '!/^[[:space:]]*#/ && NF { print $1 }' "$LIST"
	local extra
	for extra in $EXTRA_LISTS; do
		[ -f "$extra" ] || continue
		awk '!/^[[:space:]]*#/ && NF { print $1 }' "$extra"
	done
	for pkg in $EXTRA_PACKAGES; do
		printf '%s\n' "$pkg"
	done
}

# The gate renders dpkg-query -W from var/lib/dpkg/status; write the same list.
write_manifest() {
	local rootfs=$1 manifest=$2
	[ -f "$rootfs/var/lib/dpkg/status" ] || die "no dpkg status in $rootfs"
	awk '
	BEGIN { RS = ""; ORS = "\n" }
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
			print package "\t" version
		}
	}' "$rootfs/var/lib/dpkg/status" | sort >"$manifest"
	echo "I: manifest: $(wc -l <"$manifest") packages in $manifest"
}

install_tree() {
	local rootfs=$1
	[ -d "$rootfs/etc" ] || die "no root filesystem at $rootfs"
	[ -f "$LIST" ] || die "no $LIST"
	local pkgs
	pkgs=$(list_packages | tr '\n' ' ')
	[ -n "${pkgs// /}" ] || die "$LIST names no package"
	command -v podman >/dev/null 2>&1 || die "podman is required"
	podman info >/dev/null 2>&1 || die "podman is not usable as this user"

	echo "I: installing into the tree: $pkgs"
	local tool_image apt_cache
	tool_image=$(celestial_tool_image)
	apt_cache=$(celestial_apt_cache_dir)
	# The tree is a full Debian filesystem. Run a real apt inside it, as root
	# in a rootless container, so dpkg registers the packages and their
	# maintainer scripts run; unpacking .deb files by hand would leave a tree
	# the package-manifest gate cannot describe.
	podman run --rm --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
		-e PKGS="$pkgs" -v "$rootfs":/tree -v "$apt_cache":/apt-cache \
		"$tool_image" bash -c '
		set -eu
		export DEBIAN_FRONTEND=noninteractive
		mount -t proc proc /tree/proc
		mount --bind /dev /tree/dev
		mount -t sysfs sys /tree/sys
		# Build-time DNS and source list, removed again below.
		if [ -f /tree/etc/resolv.conf ] || [ -L /tree/etc/resolv.conf ]; then
			cp -a /tree/etc/resolv.conf /tmp/resolv.conf.tree
		fi
		rm -f /tree/etc/resolv.conf
		cp /etc/resolv.conf /tree/etc/resolv.conf
		printf "deb http://deb.debian.org/debian trixie main\n" \
			> /tree/etc/apt/sources.list.celestial-build
		printf "#!/bin/sh\nexit 101\n" > /tree/usr/sbin/policy-rc.d
		chmod 0755 /tree/usr/sbin/policy-rc.d
		mkdir -p /tmp/apt-empty
		APT_OPTS="-o Dir::Etc::sourcelist=/etc/apt/sources.list.celestial-build -o Dir::Etc::sourceparts=/tmp/apt-empty -o APT::Get::List-Cleanup=0 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
		mkdir -p /tree/var/cache/apt/archives
		cp /apt-cache/*.deb /tree/var/cache/apt/archives/ 2>/dev/null || true
		chroot /tree apt-get $APT_OPTS update
		# Record which package index this build selected packages from.
		sha256sum /tree/var/lib/apt/lists/*_Packages* 2>/dev/null |
			sort -k2 > /apt-cache/sources.sha256 || true
		# shellcheck disable=SC2086
		chroot /tree apt-get $APT_OPTS install -y --no-upgrade --no-install-recommends $PKGS
		# dracut cannot be installed into the live tree: the Debian dracut
		# package conflicts with initramfs-tools, and the live ISO needs
		# initramfs-tools (and live-boot) for its live initrd. Download the
		# packages instead and ship them for the Calamares target setup to
		# install into the installed system, where dracut replaces
		# initramfs-tools. That setup also removes them after installing.
		mkdir -p /tree/usr/share/celestial/install-packages
		chroot /tree sh -c "cd /usr/share/celestial/install-packages && apt-get $APT_OPTS download dracut dracut-core"
		chmod 0644 /tree/usr/share/celestial/install-packages/*.deb
		cp /tree/var/cache/apt/archives/*.deb /apt-cache/ 2>/dev/null || true
		chroot /tree apt-get clean
		rm -rf /tree/var/lib/apt/lists/* /tree/var/cache/apt/archives/*.deb
		# apt creates this as _apt (a subuid here); the host build must read it.
		rm -rf /tree/var/cache/apt/archives/partial /tree/var/lib/apt/lists/partial
		chmod 0755 /tree/var/cache/apt/archives
		rm -f /tree/etc/apt/sources.list.celestial-build /tree/usr/sbin/policy-rc.d
		rm -f /tree/etc/resolv.conf
		if [ -f /tmp/resolv.conf.tree ] || [ -L /tmp/resolv.conf.tree ]; then
			cp -a /tmp/resolv.conf.tree /tree/etc/resolv.conf
		fi
		umount /tree/proc
		umount /tree/sys
		umount /tree/dev
	'
	local pkg
	for pkg in $(list_packages); do
		grep -q "^Package: $pkg\$" "$rootfs/var/lib/dpkg/status" ||
			die "$pkg is not installed in the tree"
	done
	compgen -G "$rootfs/usr/share/celestial/install-packages/dracut_*.deb" >/dev/null ||
		die "no dracut package in the offline target package set"
	compgen -G "$rootfs/usr/share/celestial/install-packages/dracut-core_*.deb" >/dev/null ||
		die "no dracut-core package in the offline target package set"
	echo "I: installed: calamares $(awk '/^Package: calamares$/{f=1} f&&/^Version: /{print $2; exit}' "$rootfs/var/lib/dpkg/status"), btrfs-progs, snapper, squashfs-tools, zstd, grub-pc-bin, grub-efi-amd64-bin, efibootmgr, and the restart-options packages; shipped $(basename "$rootfs"/usr/share/celestial/install-packages/*.deb | tr '\n' ' ')for the installed system's dracut initramfs"
}

prepare_binary() {
	local bin=$1
	[ -d "$bin/isolinux" ] || die "no isolinux in $bin"
	compgen -G "$bin/live/*.squashfs" >/dev/null ||
		die "no live/*.squashfs in $bin"
	command -v python3 >/dev/null 2>&1 || die "python3 is required"
	# The ISO's own modes are read-only; the entries this step rewrites live in
	# these three trees.
	chmod u+w "$bin"
	chmod -R u+w "$bin/isolinux" "$bin/boot/grub" "$bin/dists" "$bin/install" 2>/dev/null || true

	local removed=0
	[ -e "$bin/install" ] && removed=$(du -sb "$bin/install" | cut -f1)
	removed=$((removed + $(find "$bin/pool" -type f -name '*.udeb' -printf '%s\n' 2>/dev/null | awk '{s += $1} END {print s + 0}')))
	echo "I: removing the Debian installer payload ($removed bytes before deletion)"
	rm -rf "$bin/install"
	rm -f "$bin/isolinux/install.cfg" "$bin/install_start.cfg" \
		"$bin/boot/grub/install.cfg" "$bin/boot/grub/install_start.cfg"
	find "$bin/pool" -type f -name '*.udeb' -delete
	rm -rf "$bin/dists/trixie/main/debian-installer"
	# Directories that only held udebs.
	find "$bin/pool" -depth -type d -empty -delete 2>/dev/null || true

	# The one boot entry that replaces the Debian installer. Its kernel line is
	# the live one, byte for byte, plus the flag the launcher looks for, so the
	# installer and the live session cannot drift apart.
	python3 - "$bin" <<'PY'
import glob
import os
import re
import sys

b = sys.argv[1]


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    tmp = path + '.new'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


kernels = sorted(glob.glob(os.path.join(b, 'live', 'vmlinuz-*')))
if not kernels:
    sys.exit('prepare-calamares: no live/vmlinuz-* in the tree')
kver = os.path.basename(kernels[-1])[len('vmlinuz-'):]

# isolinux: drop the d-i entry, add the Calamares one before Advanced options.
live = os.path.join(b, 'isolinux/live.cfg')
s = read(live)
s = re.sub(r'\nlabel installgui\n(?:[ \t]+[^\n]*\n)+', '\n', s, count=1)
if 'label installcalamares' not in s:
    m = re.search(r'^label live[^\n]*\n(?:[ \t]+[^\n]*\n)+', s, flags=re.M)
    if not m:
        sys.exit('isolinux/live.cfg: no live entry to copy the append line from')
    app = re.search(r'^[ \t]*append[ \t]+(.*)$', m.group(0), flags=re.M)
    if not app:
        sys.exit('isolinux/live.cfg: the live entry has no append line')
    entry = (
        '\nlabel installcalamares\n'
        '\tmenu label ^Install Celestial (Calamares)\n'
        '\tlinux /live/vmlinuz\n'
        '\tinitrd /live/initrd.img\n'
        '\tappend %s celestial.installer=1\n' % app.group(1)
    )
    marker = '\nmenu begin advanced\n'
    if marker not in s:
        sys.exit('isolinux/live.cfg: no Advanced menu to insert before')
    s = s.replace(marker, entry + marker, 1)
write(live, s)

# GRUB: remove the d-i sources and add the Calamares entry, again a copy of the
# live entry with the flag added to its kernel line.
grub = os.path.join(b, 'boot/grub/grub.cfg')
s = read(grub)
s = re.sub(r'^[ \t]*source /boot/grub/install_start\.cfg[ \t]*\n', '', s, flags=re.M)
s = re.sub(r'^[ \t]*source /boot/grub/install\.cfg[ \t]*\n', '', s, flags=re.M)
s = re.sub(r'^# Installer \(if any\)[ \t]*\n', '', s, flags=re.M)
if 'Install Celestial (Calamares)' not in s:
    m = re.search(r'^menuentry "Live system[^\n]*\n(?:[ \t]+[^\n]*\n)+\}\n', s, flags=re.M)
    if not m:
        sys.exit('boot/grub/grub.cfg: no live menuentry to copy')
    entry = re.sub(
        r'^menuentry "[^\n]*',
        'menuentry "Install Celestial (Calamares)" --hotkey=i {',
        m.group(0), count=1, flags=re.M)
    entry, n = re.subn(r'^(?P<line>\tlinux[^\n]*)', r'\g<line> celestial.installer=1',
                       entry, count=1, flags=re.M)
    if n != 1:
        sys.exit('boot/grub/grub.cfg: the live menuentry has no linux line')
    marker = '# You can add more entries like this\n'
    if marker not in s:
        sys.exit('boot/grub/grub.cfg: no insertion point for the Calamares entry')
    s = s.replace(marker, entry + '\n' + marker, 1)
write(grub, s)
print('I: boot entries: Calamares added to isolinux and GRUB for kernel %s' % kver)
PY

	# The recovery entry. It boots the same image with celestial.recovery=1 on
	# the kernel line: that flag starts celestial-recovery.service and switches
	# the display manager off, so the ISO needs no second image and no second
	# build path. It is added in a pass of its own, so an image built before
	# this change still gains it on the next build.
	python3 - "$bin" <<'PY'
import os
import re
import sys

b = sys.argv[1]


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    tmp = path + '.new'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


live = os.path.join(b, 'isolinux/live.cfg')
s = read(live)
if 'label recovery' not in s:
    m = re.search(r'^label live[^\n]*\n(?:[ \t]+[^\n]*\n)+', s, flags=re.M)
    if not m:
        sys.exit('isolinux/live.cfg: no live entry to copy the append line from')
    app = re.search(r'^[ \t]*append[ \t]+(.*)$', m.group(0), flags=re.M)
    if not app:
        sys.exit('isolinux/live.cfg: the live entry has no append line')
    entry = (
        '\nlabel recovery\n'
        '\tmenu label ^Celestial Recovery\n'
        '\tlinux /live/vmlinuz\n'
        '\tinitrd /live/initrd.img\n'
        '\tappend %s celestial.recovery=1\n' % app.group(1)
    )
    marker = '\nmenu begin advanced\n'
    if marker not in s:
        sys.exit('isolinux/live.cfg: no Advanced menu to insert before')
    s = s.replace(marker, entry + marker, 1)
    write(live, s)

grub = os.path.join(b, 'boot/grub/grub.cfg')
s = read(grub)
if 'Celestial Recovery' not in s:
    m = re.search(r'^menuentry "Live system[^\n]*\n(?:[ \t]+[^\n]*\n)+\}\n', s, flags=re.M)
    if not m:
        sys.exit('boot/grub/grub.cfg: no live menuentry to copy')
    entry = re.sub(
        r'^menuentry "[^\n]*',
        'menuentry "Celestial Recovery" --hotkey=r {',
        m.group(0), count=1, flags=re.M)
    entry, n = re.subn(r'^(?P<line>\tlinux[^\n]*)',
                       r'\g<line> celestial.recovery=1',
                       entry, count=1, flags=re.M)
    if n != 1:
        sys.exit('boot/grub/grub.cfg: the live menuentry has no linux line')
    marker = '# You can add more entries like this\n'
    if marker not in s:
        sys.exit('boot/grub/grub.cfg: no insertion point for the recovery entry')
    s = s.replace(marker, entry + '\n' + marker, 1)
    write(grub, s)
print('I: boot entry: Celestial Recovery added to isolinux and GRUB')
PY
	# A medium whose menu lost the entry must not ship.
	grep -q 'celestial.recovery=1' "$bin/isolinux/live.cfg" ||
		die "isolinux/live.cfg has no Celestial Recovery entry"
	grep -q 'menuentry "Celestial Recovery"' "$bin/boot/grub/grub.cfg" ||
		die "boot/grub/grub.cfg has no Celestial Recovery entry"

	# The ISO update entry. It uses the same live image with celestial.update=1
	# on the kernel line: that flag starts celestial-update.service, which runs
	# the recovery screen directly on the Update from ISO step. It is added in a
	# pass of its own, so an image built before this change still gains it.
	python3 - "$bin" <<'PY'
import os
import re
import sys

b = sys.argv[1]


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    tmp = path + '.new'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


live = os.path.join(b, 'isolinux/live.cfg')
s = read(live)
if 'label update' not in s:
    m = re.search(r'^label live[^\n]*\n(?:[ \t]+[^\n]*\n)+', s, flags=re.M)
    if not m:
        sys.exit('isolinux/live.cfg: no live entry to copy the append line from')
    app = re.search(r'^[ \t]*append[ \t]+(.*)$', m.group(0), flags=re.M)
    if not app:
        sys.exit('isolinux/live.cfg: the live entry has no append line')
    entry = (
        '\nlabel update\n'
        '\tmenu label ^Update Celestial from this ISO\n'
        '\tlinux /live/vmlinuz\n'
        '\tinitrd /live/initrd.img\n'
        '\tappend %s celestial.update=1\n' % app.group(1)
    )
    marker = '\nmenu begin advanced\n'
    if marker not in s:
        sys.exit('isolinux/live.cfg: no Advanced menu to insert before')
    s = s.replace(marker, entry + marker, 1)
    write(live, s)

grub = os.path.join(b, 'boot/grub/grub.cfg')
s = read(grub)
if 'Update Celestial from this ISO' not in s:
    m = re.search(r'^menuentry "Live system[^\n]*\n(?:[ \t]+[^\n]*\n)+\}\n', s, flags=re.M)
    if not m:
        sys.exit('boot/grub/grub.cfg: no live menuentry to copy')
    entry = re.sub(
        r'^menuentry "[^\n]*',
        'menuentry "Update Celestial from this ISO" --hotkey=u {',
        m.group(0), count=1, flags=re.M)
    entry, n = re.subn(r'^(?P<line>\tlinux[^\n]*)',
                       r'\g<line> celestial.update=1',
                       entry, count=1, flags=re.M)
    if n != 1:
        sys.exit('boot/grub/grub.cfg: the live menuentry has no linux line')
    marker = '# You can add more entries like this\n'
    if marker not in s:
        sys.exit('boot/grub/grub.cfg: no insertion point for the update entry')
    s = s.replace(marker, entry + '\n' + marker, 1)
    write(grub, s)
print('I: boot entry: Update Celestial from this ISO added to isolinux and GRUB')
PY
	grep -q 'celestial.update=1' "$bin/isolinux/live.cfg" ||
		die "isolinux/live.cfg has no Update Celestial entry"
	grep -q 'menuentry "Update Celestial from this ISO"' "$bin/boot/grub/grub.cfg" ||
		die "boot/grub/grub.cfg has no Update Celestial entry"

	# The crash screen. Every normal live entry gets the crashkernel= memory
	# reservation and the panic settings on its kernel line: the kexec crash
	# kernel is only loaded when the running kernel reserved that memory at
	# boot, and an oops must become a panic. The installed system gets the same
	# flags from 99-celestial-crash.cfg (celestial-target-setup.sh). The
	# failsafe entry is left alone. This is one pass of its own, so an image
	# built before this change gains the flags on the next build.
	python3 - "$bin" <<'PY'
import os
import re
import sys

b = sys.argv[1]
FLAGS = 'crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30'


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    tmp = path + '.new'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


live = os.path.join(b, 'isolinux/live.cfg')
lines = read(live).splitlines(True)
out = []
label = ''
is_live = False
for line in lines:
    m = re.match(r'\s*label\s+(\S+)', line)
    if m:
        label = m.group(1)
        is_live = False
    if re.match(r'\s*linux\s+/live/vmlinuz', line):
        is_live = True
    if (
        is_live
        and 'failsafe' not in label
        and re.match(r'\s*append\s+', line)
        and 'crashkernel=' not in line
    ):
        line = line.rstrip('\n') + ' ' + FLAGS + '\n'
    out.append(line)
write(live, ''.join(out))

grub = os.path.join(b, 'boot/grub/grub.cfg')
grub_lines = read(grub).splitlines(True)
out = []
entry = ''
for line in grub_lines:
    m = re.search(r'menuentry\s+"([^"]*)"', line)
    if m:
        entry = m.group(1)
    if (
        re.match(r'\s*linux\s+', line)
        and '/live/vmlinuz' in line
        and 'fail' not in entry.lower()
        and 'crashkernel=' not in line
    ):
        line = line.rstrip('\n') + ' ' + FLAGS + '\n'
    out.append(line)
write(grub, ''.join(out))
print('I: boot entries: crashkernel flags added to the live isolinux and GRUB entries')
PY
	grep -q 'crashkernel=' "$bin/isolinux/live.cfg" ||
		die "isolinux/live.cfg has no crashkernel= flag"
	grep -q 'crashkernel=' "$bin/boot/grub/grub.cfg" ||
		die "boot/grub/grub.cfg has no crashkernel= flag"

	# The Celestial GRUB theme for the live boot menu. The full live-build
	# path gets config/bootloaders/grub-pc/live-theme from config/bootloaders;
	# this build copies the binary tree from a reference ISO, so copy the
	# theme files and install the guarded theme preamble from the template.
	python3 - "$REPO_ROOT" "$bin" <<'PY'
import os
import re
import shutil
import sys

repo, b = sys.argv[1], sys.argv[2]
theme_src = os.path.join(repo, 'config/bootloaders/grub-pc/live-theme')
theme_dst = os.path.join(b, 'boot/grub/live-theme')
if not os.path.isfile(os.path.join(theme_src, 'theme.txt')):
    sys.exit('prepare-calamares: no live GRUB theme at %s' % theme_src)
if os.path.isdir(theme_dst):
    for name in os.listdir(theme_dst):
        full = os.path.join(theme_dst, name)
        if os.path.isfile(full) or os.path.islink(full):
            os.unlink(full)
else:
    os.makedirs(theme_dst)
for name in sorted(os.listdir(theme_src)):
    src = os.path.join(theme_src, name)
    if os.path.isfile(src):
        shutil.copyfile(src, os.path.join(theme_dst, name))
        os.chmod(os.path.join(theme_dst, name), 0o644)

# The rootless build copies the binary tree from a reference ISO; keep the
# version in the theme title in sync with the branded .disk/info.
info = os.path.join(b, '.disk/info')
if os.path.isfile(info):
    with open(info, encoding='utf-8', errors='replace') as fh:
        m = re.search(r'Celestial Linux (\d+(?:\.\d+)+)', fh.read())
    if m:
        tp = os.path.join(theme_dst, 'theme.txt')
        with open(tp, encoding='utf-8') as fh:
            text = fh.read()
        text = re.sub(r'Celestial Linux \d+\.\d+(?:\.\d+)?',
                      'Celestial Linux ' + m.group(1), text)
        with open(tp, 'w', encoding='utf-8') as fh:
            fh.write(text)

# Replace the preamble of boot/grub/grub.cfg with the source template's
# preamble (up to the "# Live boot" marker), keeping the ISO's own entries.
marker = '# Live boot\n'
with open(os.path.join(repo, 'config/bootloaders/grub-pc/grub.cfg'),
          encoding='utf-8') as fh:
    tpl = fh.read()
if marker not in tpl:
    sys.exit('prepare-calamares: no # Live boot marker in bootloaders grub.cfg')
prelude = tpl.split(marker, 1)[0]
grub = os.path.join(b, 'boot/grub/grub.cfg')
with open(grub, encoding='utf-8') as fh:
    text = fh.read()
if marker not in text:
    sys.exit('prepare-calamares: no # Live boot marker in boot/grub/grub.cfg')
text = prelude + marker + text.split(marker, 1)[1]
with open(grub, 'w', encoding='utf-8') as fh:
    fh.write(text)
print('I: boot theme: Celestial GRUB theme installed in boot/grub/live-theme')
PY
	grep -Fq 'set theme=$celestial_theme/theme.txt' "$bin/boot/grub/grub.cfg" ||
		die "boot/grub/grub.cfg has no guarded Celestial theme setup"
	test -f "$bin/boot/grub/live-theme/theme.txt" ||
		die "boot/grub/live-theme/theme.txt is missing"
	test -f "$bin/boot/grub/live-theme/NotoSans-Bold-22.pf2" ||
		die "boot/grub/live-theme has no theme font"

	# Release: the d-i component is gone, so its checksum lines go with it. The
	# .deb index did not change, so its hashes stay valid.
	if [ -f "$bin/dists/trixie/Release" ]; then
		awk '!/main\/debian-installer\//' "$bin/dists/trixie/Release" >"$bin/dists/trixie/Release.new"
		mv -f "$bin/dists/trixie/Release.new" "$bin/dists/trixie/Release"
	fi
	rmdir "$bin/dists/trixie/main/debian-installer/binary-amd64" \
		"$bin/dists/trixie/main/debian-installer" 2>/dev/null || true

	# Both checksum files cover the same files: everything but themselves. One
	# list, so neither file records a stale hash of the other.
	local list
	list=$(mktemp)
	(
		cd "$bin"
		find . -type f ! -name md5sum.txt ! -name sha256sum.txt -print0 |
			LC_ALL=C sort -z >"$list"
		rm -f md5sum.txt sha256sum.txt
		xargs -0 md5sum <"$list" >md5sum.txt
		xargs -0 sha256sum <"$list" >sha256sum.txt
	)
	rm -f "$list"
	echo "I: installer payload gone, indexes and checksums rebuilt"
}

case ${1:-} in
tree)
	[ $# -ge 2 ] || die "usage: prepare-calamares.sh tree ROOTFS"
	install_tree "$2"
	;;
manifest)
	[ $# -eq 3 ] || die "usage: prepare-calamares.sh manifest ROOTFS MANIFEST"
	write_manifest "$2" "$3"
	;;
binary)
	[ $# -eq 2 ] || die "usage: prepare-calamares.sh binary BINARY_DIR"
	prepare_binary "$2"
	;;
*)
	die "usage: prepare-calamares.sh tree|manifest|binary ..."
	;;
esac
