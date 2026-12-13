#!/bin/bash
# Put a working graphical Debian installer payload on a Celestial binary tree.
#
# The 5.0.0 images carry install/gtk from Debian, but their pool holds no .udeb
# files and dists/ has no debian-installer index, so d-i stops at "Load
# installer components from installation media". This script copies the udebs
# and the gtk initrd of a Debian installer image (a netinst ISO of the same
# release) into the tree, adds the udebs the live installer needs, makes the
# menu graphical only, and rewrites every pool index and checksum file.
#
# usage: prepare-installer.sh BINARY_DIR INSTALLER_ISO [EXTRA_UDEB...]
#
#   BINARY_DIR     unpacked ISO tree to change, in place
#   INSTALLER_ISO  Debian installer image to take the udebs and gtk initrd from
#   EXTRA_UDEB     udeb files the installer image does not carry (live-installer)
#
# Needs bsdtar, python3 and podman (apt-ftparchive).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
FIELD() { python3 "$HERE/deb-field.py" "$1" "$2"; }

die() {
	echo "prepare-installer: $*" >&2
	exit 1
}

[ $# -ge 2 ] || die "usage: prepare-installer.sh BINARY_DIR INSTALLER_ISO [EXTRA_UDEB...]"
BIN=$(cd "$1" && pwd)
ISO=$2
shift 2

[ -d "$BIN/pool" ] || die "no pool in $BIN"
[ -f "$ISO" ] || die "no ISO at $ISO"
for cmd in bsdtar python3 podman gzip; do
	command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required"
done

TMP=$(mktemp -d)
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

echo "I: installer payload from $(basename "$ISO") ($(stat -c %s "$ISO") bytes)"
bsdtar -tf "$ISO" | sed -n '/\.udeb$/p' >"$TMP/udebs.list"
[ -s "$TMP/udebs.list" ] || die "$ISO carries no .udeb files"
bsdtar -xf "$ISO" -C "$TMP" -T "$TMP/udebs.list"
# The gtk kernel is a hardlink to install.amd/vmlinuz on a Debian image, so the
# target has to come out of the ISO as well.
bsdtar -xf "$ISO" -C "$TMP" install.amd/vmlinuz install.amd/gtk/initrd.gz ||
	die "$ISO carries no install.amd/gtk"

chmod -R u+w "$BIN/pool" "$BIN/install"
chmod u+w "$BIN/isolinux" "$BIN/boot/grub" 2>/dev/null || true
chmod -R u+w "$BIN/dists"
(
	cd "$TMP"
	find pool -name '*.udeb' -print0 | while IFS= read -r -d '' udeb; do
		mkdir -p "$BIN/${udeb%/*}"
		cp -a "$udeb" "$BIN/$udeb"
	done
)

# Debian's pool layout is pool/main/<letter>/<source>/file.udeb, with the first
# four letters for lib* sources.
pool_dir() { # pool_dir UDEB_FILE
	local name src prefix
	name=$(FIELD "$1" Package)
	src=$(FIELD "$1" Source)
	src=${src:-$name}
	src=${src%% (*}
	case $src in
	lib*) prefix=${src:0:4} ;;
	*) prefix=${src:0:1} ;;
	esac
	echo "$BIN/pool/main/$prefix/$src"
}

for udeb in "$@"; do
	[ -f "$udeb" ] || die "no such udeb: $udeb"
	dir=$(pool_dir "$udeb")
	mkdir -p "$dir"
	cp -a "$udeb" "$dir/"
	echo "I: added $(basename "$udeb") to ${dir#"$BIN"/}"
done

echo "I: udebs in the pool: $(find "$BIN/pool" -name '*.udeb' | wc -l), $(du -cb $(find "$BIN/pool" -name '*.udeb') | tail -1 | cut -f1) bytes"

# The graphical initrd and kernel come from the same release as the udebs, so
# d-i and its modules agree.
mkdir -p "$BIN/install/gtk"
cp -f "$TMP/install.amd/gtk/initrd.gz" "$BIN/install/gtk/initrd.gz"
cp -f "$TMP/install.amd/vmlinuz" "$BIN/install/gtk/vmlinuz"
chmod 644 "$BIN/install/gtk/initrd.gz" "$BIN/install/gtk/vmlinuz"

# Graphical only: the text installer's kernel and initrd have no menu entry any
# more, so they leave the medium. install/gtk/vmlinuz is its own copy now.
rm -f "$BIN/install/initrd.gz" "$BIN/install/vmlinuz" "$BIN/install/install.bat"
rm -f "$BIN/install/gtk/install.bat"

# Menus. isolinux/live.cfg holds the one isolinux installer entry; the
# text-mode entry under "Advanced options" goes. isolinux/install.cfg is not
# included by any menu, and it is the file that carries the text submenus, so
# it leaves too. GRUB's install.cfg keeps the graphical submenus only.
python3 - "$BIN" <<'PY'
import os, re, sys
b = sys.argv[1]

def read(p):
    with open(p, encoding='utf-8') as f:
        return f.read()

# Write through a new file, never in place: a hardlinked tree (the test copies)
# would otherwise change the other link as well.
def write(p, s):
    tmp = p + '.new'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(s)
    os.replace(tmp, p)

live = os.path.join(b, 'isolinux/live.cfg')
s = read(live)
s2 = re.sub(
    r'\n[ \t]*label install\n[ \t]*menu label \^Install \(text mode\).*?\n[ \t]*append [^\n]*\n',
    '\n', s, flags=re.S)
if s2 == s:
    sys.exit('live.cfg: text installer entry not found')
write(live, s2)

grub = os.path.join(b, 'boot/grub/install.cfg')
s = read(grub)
# Drop the two text-installer submenus, brace-balanced.
out, i, removed = [], 0, 0
lines = s.split('\n')
while i < len(lines):
    line = lines[i]
    if line.strip().startswith("submenu 'Text installer"):
        depth = 0
        while i < len(lines):
            depth += lines[i].count('{') - lines[i].count('}')
            i += 1
            if depth == 0:
                break
        removed += 1
        continue
    out.append(line)
    i += 1
if removed != 2:
    sys.exit('install.cfg: expected two text submenus, removed %d' % removed)
write(grub, '\n'.join(out))

dead = os.path.join(b, 'isolinux/install.cfg')
if os.path.exists(dead):
    os.unlink(dead)
print('I: menus: text-installer entries removed from isolinux and GRUB')
PY

# Indexes. The deb Packages index comes from apt-ftparchive, the udeb index is
# written from the udeb control files, and every checksum file is rebuilt.
DISTS=$BIN/dists/trixie
DI=$DISTS/main/debian-installer/binary-amd64
mkdir -p "$DISTS/main/binary-amd64" "$DI"

# apt-ftparchive also reads the .udeb files; they belong to the debian-installer
# index only, so their stanzas are dropped here (Debian's main Packages lists
# no udeb either).
podman run --rm -v "$BIN":/b debian:13.8 bash -c '
	DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
	DEBIAN_FRONTEND=noninteractive apt-get install -y -qq apt-utils >/dev/null 2>&1
	cd /b && apt-ftparchive packages pool |
		awk -v RS= -v ORS="\n\n" "!/Filename: [^\n]*\.udeb/ {print}" \
		>dists/trixie/main/binary-amd64/Packages' ||
	die "apt-ftparchive failed"

python3 - "$BIN" "$HERE/deb-field.py" <<'PY'
import gzip, hashlib, os, subprocess, sys

b, helper = sys.argv[1], sys.argv[2]
dists = os.path.join(b, 'dists/trixie')
main = os.path.join(dists, 'main/binary-amd64')
di = os.path.join(dists, 'main/debian-installer/binary-amd64')

def sha(path, algo):
    h = hashlib.new(algo)
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()

# --- udeb index -------------------------------------------------------------
stanzas = []
for root, _, files in os.walk(os.path.join(b, 'pool')):
    for name in files:
        if not name.endswith('.udeb'):
            continue
        path = os.path.join(root, name)
        fields = subprocess.check_output(
            ['python3', helper, path, '-'], text=True).rstrip('\n')
        fields += '\nFilename: %s\nSize: %d\nMD5sum: %s\nSHA256: %s\n' % (
            os.path.relpath(path, b), os.path.getsize(path),
            sha(path, 'md5'), sha(path, 'sha256'))
        stanzas.append(fields)
stanzas.sort(key=lambda s: s.split('Package: ', 1)[1].split('\n', 1)[0])
text = '\n'.join(stanzas) + '\n'
for path in (os.path.join(di, 'Packages'),):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
for path in (os.path.join(main, 'Packages'), os.path.join(di, 'Packages')):
    with open(path + '.gz', 'wb') as f:
        with open(path, 'rb') as src:
            data = src.read()
        f.write(gzip.compress(data, 9, mtime=0))

# --- per-component Release files -------------------------------------------
for path in (os.path.join(main, 'Release'), os.path.join(di, 'Release')):
    with open(path, 'w', encoding='utf-8') as f:
        f.write('Archive: stable\nOrigin: Debian\nLabel: Debian\n'
                'Version: 13.8\nAcquire-By-Hash: yes\nComponent: main\n'
                'Architecture: amd64\n')

# --- suite Release ----------------------------------------------------------
entries = []
for comp in ('main/binary-amd64', 'main/debian-installer/binary-amd64'):
    for f in ('Release', 'Packages', 'Packages.gz'):
        rel = '%s/%s' % (comp, f)
        entries.append((rel, os.path.join(dists, rel)))
lines = ['Architectures: amd64', 'Codename: trixie',
         'Components: main contrib non-free non-free-firmware',
         'Date: %s' % subprocess.check_output(
             ['date', '-u', '-R'], text=True).strip(),
         'Description: Celestial Linux 5.0.0 (Debian 13.8)',
         'Label: Debian', 'Origin: Debian', 'Suite: trixie', 'Version: "13"']
for algo, field in (('md5', 'MD5Sum'), ('sha1', 'SHA1'),
                    ('sha256', 'SHA256'), ('sha512', 'SHA512')):
    lines.append(field + ':')
    for rel, path in entries:
        lines.append(' %s %16d %s' % (sha(path, algo), os.path.getsize(path), rel))
with open(os.path.join(dists, 'Release'), 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines) + '\n')
print('I: indexes: %d udeb stanzas, %d deb stanzas' % (
    len(stanzas),
    open(os.path.join(main, 'Packages'), encoding='utf-8').read().count('\nPackage: ') + 1))
PY

# --- checksum files ---------------------------------------------------------
for algo in md5 sha256; do
	(
		cd "$BIN" &&
			find . -type f ! -name "md5sum.txt" ! -name "sha256sum.txt" -print0 |
			sort -z | xargs -0 "${algo}sum" >"/tmp/${algo}sum.$$"
	)
	mv "/tmp/${algo}sum.$$" "$BIN/${algo}sum.txt"
done

echo "I: installer ready: gtk initrd $(stat -c %s "$BIN/install/gtk/initrd.gz") bytes,"
echo "I: d-i index $(stat -c %s "$DI/Packages") bytes, Packages $(stat -c %s "$DISTS/main/binary-amd64/Packages") bytes"
