#!/bin/bash
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d)
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "test-layer-engine: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

tree=$T/tree
cfg=$T
mkdir -p "$tree"/{etc,usr/bin,usr/games,usr/lib/modules/6.1,usr/lib/firmware,usr/lib/dpkg,var/lib/dpkg/info,var/lib/alternatives,etc/alternatives}
mkdir -p "$tree/etc/alternatives" "$tree/usr/local/bin" "$tree/var/lib/dpkg/info"
cat >"$tree/var/lib/dpkg/status" <<'EOF'
Package: basepkg
Status: install ok installed
Version: 1
EOF
printf '/etc/base.conf\n/usr/bin/base\n' >"$tree/var/lib/dpkg/info/basepkg.list"
printf '/usr/lib/modules/6.1/k.ko\n' >"$tree/var/lib/dpkg/info/linux-image-6.1.list"
printf '/usr/lib/firmware/iwl.bin\n' >"$tree/var/lib/dpkg/info/firmware-iwlwifi.list"
printf '/usr/bin/plasmashell\n' >"$tree/var/lib/dpkg/info/plasma-desktop.list"
printf '/usr/games/game\n' >"$tree/var/lib/dpkg/info/gamepkg.list"
echo base >"$tree/etc/base.conf"
echo base >"$tree/usr/bin/base"
echo kernel >"$tree/usr/lib/modules/6.1/k.ko"
echo fw >"$tree/usr/lib/firmware/iwl.bin"
echo plasma >"$tree/usr/bin/plasmashell"
echo game >"$tree/usr/games/game"
ln -s /usr/bin/base "$tree/etc/alternatives/base"
echo local >"$tree/usr/local/bin/celestial"

mkdir -p "$cfg/config/package-lists" "$cfg/config/includes.chroot/usr/local/bin" "$cfg/config/includes.chroot/usr/bin"
cp -a "$tree/usr/local/bin/celestial" "$cfg/config/includes.chroot/usr/local/bin/celestial"
# Celestial override of a package-owned path
echo override >"$cfg/config/includes.chroot/usr/bin/base"
printf 'plasma-desktop\n' >"$cfg/config/package-lists/desktop-kde.list.chroot"
printf 'gamepkg\n' >"$cfg/config/package-lists/games.list.chroot"
mkdir -p "$cfg/config/includes.chroot/etc/calamares/modules"
printf 'stock-single-entry\n' >"$cfg/config/includes.chroot/etc/calamares/modules/unpackfs.conf"

python3 "$REPO/scripts/layer-tools.py" partition "$tree" "$T/out" "$cfg" >/dev/null
for spec in \
	"00-base:etc/base.conf" \
	"10-kernel:usr/lib/modules/6.1/k.ko" \
	"20-firmware:usr/lib/firmware/iwl.bin" \
	"30-desktop:usr/bin/plasmashell" \
	"40-apps:usr/games/game" \
	"50-celestial:usr/local/bin/celestial" \
	"50-celestial:usr/bin/base" \
	"60-state:var/lib/dpkg/status" \
	"60-state:etc/alternatives/base"; do
	layer=${spec%%:*}; path=${spec#*:}
	{ [ -e "$T/out/layers/$layer/$path" ] || [ -L "$T/out/layers/$layer/$path" ]; } ||
		fail "$path not in $layer"
done
grep -q $'50-celestial\t/usr/bin/base\tf\toverride:basepkg' "$T/out/ledger.tsv" ||
	fail "override ownership missing from ledger"
ok "package and path ownership assigned to seven layers"

# A package move removes it from the old layer on the next partition.
printf 'gamepkg\n' >>"$cfg/config/package-lists/desktop-kde.list.chroot"
printf '' >"$cfg/config/package-lists/games.list.chroot"
python3 "$REPO/scripts/layer-tools.py" partition "$tree" "$T/out2" "$cfg" >/dev/null
[ ! -e "$T/out2/layers/40-apps/usr/games/game" ] || fail "moved package stayed in apps"
[ -e "$T/out2/layers/30-desktop/usr/games/game" ] || fail "moved package missing from desktop"
ok "package move cleans the old layer"

# Manifest hash ignores mtime and changes with content.
h1=$(python3 "$REPO/scripts/layer-tools.py" hash-dir "$T/out/layers/00-base")
touch -d '2001-01-01' "$T/out/layers/00-base/etc/base.conf"
h2=$(python3 "$REPO/scripts/layer-tools.py" hash-dir "$T/out/layers/00-base")
[ "$h1" = "$h2" ] || fail "mtime changed content hash"
echo changed >"$T/out/layers/00-base/etc/base.conf"
h3=$(python3 "$REPO/scripts/layer-tools.py" hash-dir "$T/out/layers/00-base")
[ "$h1" != "$h3" ] || fail "content change did not change hash"
ok "content hash ignores timestamps and detects edits"

# Celestial staging creates branding and ordered unpackfs.
python3 "$REPO/scripts/layer-tools.py" celestial "$T/cel" "$cfg" 9.9 "$tree" \
	00-base,50-celestial,60-state >/dev/null
grep -q 'Celestial Linux 9.9' "$T/cel/usr/lib/os-release" || fail "branding missing"
[ "$(grep -c 'source: "/run/live/medium/live/' "$T/cel/etc/calamares/modules/unpackfs.conf")" -eq 3 ] ||
	fail "unpackfs list wrong"
[ -e "$T/cel/usr/local/bin/celestial" ] || fail "includes.chroot not copied"
grep -qx 'stock-single-entry' \
	"$cfg/config/includes.chroot/etc/calamares/modules/unpackfs.conf" ||
	fail "staging changed the source unpackfs.conf"
ok "Celestial layer branding, unpackfs list, and source left unchanged"

# Stacked extraction applies upper layers over lower ones.
mkdir -p "$T/l1" "$T/l2"
echo one >"$T/l1/a"; echo lower >"$T/l1/over"; echo keep >"$T/l1/b"
echo two >"$T/l2/b"; echo upper >"$T/l2/over"
mksquashfs "$T/l1" "$T/one.sq" -noappend -no-progress >/dev/null
mksquashfs "$T/l2" "$T/two.sq" -noappend -no-progress >/dev/null
python3 "$REPO/scripts/layer-tools.py" extract-stacked "$T/view" "$T/one.sq" "$T/two.sq" >/dev/null
[ "$(cat "$T/view/a")" = one ] && [ "$(cat "$T/view/over")" = upper ] &&
	[ "$(cat "$T/view/b")" = two ] || fail "stacked extraction order wrong"
ok "stacked extraction order"

# verify-initrd reads a zstd-compressed cpio initrd, as the installed system
# initrd is compressed with zstd.
mkdir -p "$T/ird/usr/lib/live/boot"
echo '# celestial: stack every read-only image' \
	>"$T/ird/usr/lib/live/boot/9990-overlay.sh"
(cd "$T/ird" && find . | cpio -o -H newc 2>/dev/null | zstd -q -c) >"$T/initrd.zst"
python3 "$REPO/scripts/layer-tools.py" verify-initrd "$T/initrd.zst" \
	'celestial: stack every read-only image' >/dev/null ||
	fail "verify-initrd did not find the marker in a zstd initrd"
ok "verify-initrd reads a zstd-compressed cpio initrd"

echo "test-layer-engine: all checks passed"
