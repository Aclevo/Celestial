#!/bin/bash
# Build Celestial ISOs from cached, stacked squashfs layers.
#
# usage: scripts/build-iso-layers.sh --make-base [--reference ISO]
#        scripts/build-iso-layers.sh --test [--change PATH]...
#        scripts/build-iso-layers.sh --release [--change PATH]...
#        scripts/build-iso-layers.sh --status
#        scripts/build-iso-layers.sh --clean
#
# Layers, in boot and install order:
#   00-base 10-kernel 20-firmware 30-desktop 40-apps 50-celestial 60-state
#
# --make-base runs the rootless build up to the tree, partitions it by package
# ownership, and packs each layer once into .fast-build/layers. --test and
# --release rebuild 50-celestial from config/includes.chroot and each --change
# path. Other layers are reused when their content manifest, pack settings, and
# tool image digest match. Every ISO ships all seven layers, a patched initrd,
# and an unpackfs.conf that lists the layers in order.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"
. "$REPO_ROOT/scripts/lib/tool.sh"

WORK=${CELESTIAL_FAST_WORK:-$REPO_ROOT/.fast-build}
REFERENCE=${CELESTIAL_REFERENCE_ISO:-$REPO_ROOT/iso/celestial-5.3.1-rootless-amd64.iso}
MODE=
CHANGES=()
LAYER_NAMES=(00-base 10-kernel 20-firmware 30-desktop 40-apps 50-celestial 60-state)

VERSION=$(grep -oP '(?<=^CELESTIAL_VERSION \?= ).*' Makefile 2>/dev/null || echo 5.3.1)
VERSION=${VERSION:-5.3.1}
TEST_ISO=$REPO_ROOT/iso/celestial-${VERSION}-rootless-amd64-test.iso
RELEASE_ISO=$REPO_ROOT/iso/celestial-${VERSION}-rootless-amd64.iso
PROCESSORS=${CELESTIAL_PROCESSORS:-$(nproc 2>/dev/null || echo 2)}

die() { echo "build-iso-layers: $*" >&2; exit 1; }
STEP() { echo "I: $*"; }
now() { date +%s; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }

while [ $# -gt 0 ]; do
	case $1 in
	--make-base) MODE=base ;;
	--test) MODE=test ;;
	--release) MODE=release ;;
	--status) MODE=status ;;
	--clean) MODE=clean ;;
	--reference)
		REFERENCE=${2:?--reference needs a value}
		shift
		;;
	--change)
		CHANGES+=("${2:?--change needs a value}")
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*) die "unknown argument: $1" ;;
	esac
	shift
done
[ -n "$MODE" ] || { usage; die "choose --make-base, --test, --release, --status or --clean"; }

for cmd in podman rsync python3 unsquashfs sha256sum; do
	command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required"
done
podman info >/dev/null 2>&1 || die "podman is not usable as this user"

mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
BASE=$WORK/base
BASEBIN=$WORK/base.binary
BASEINITRD=$WORK/base.initrd.img
LAYERS=$WORK/layers
STAGING=$WORK/staging
MARKER=$WORK/layers-v1
SPLASH_STAMP=$WORK/base.initrd.splash

compression() {
	COMPRESSION_TYPE=$(sed -n 's/.*--chroot-squashfs-compression-type "\(.*\)" .*/\1/p' auto/config)
	COMPRESSION_LEVEL=$(sed -n 's/.*--chroot-squashfs-compression-level \([0-9]*\) .*/\1/p' auto/config)
	[ -n "$COMPRESSION_TYPE" ] || die "no --chroot-squashfs-compression-type in auto/config"
}
compression
TOOL_IMAGE=$(celestial_tool_image)
TOOL_ID=$(podman image inspect --format '{{.Id}}' "$TOOL_IMAGE")
PACK_SIG=$(printf '%s\n%s\n%s\n%s\n%s\n' "$COMPRESSION_TYPE" "$COMPRESSION_LEVEL" \
	"$PROCESSORS" "$TOOL_ID" "$(sha256sum config/rootfs/excludes config/special-modes.list | sha256sum | cut -d' ' -f1)" |
	sha256sum | cut -d' ' -f1)

layer_path() { printf '%s/%s.squashfs\n' "$LAYERS" "$1"; }
layer_keyfile() { printf '%s/%s.key\n' "$LAYERS" "$1"; }
layer_manifest() { printf '%s/%s.manifest.json\n' "$LAYERS" "$1"; }
layer_sha() { printf '%s/%s.sha256\n' "$LAYERS" "$1"; }

need_base() {
	[ -f "$MARKER" ] || die "no layered base at $WORK: run --make-base first"
	[ -d "$BASE" ] || die "no base tree at $BASE: run --make-base first"
	[ -d "$BASEBIN" ] || die "no base binary tree at $BASEBIN: run --make-base first"
	[ -f "$BASEINITRD" ] || die "no test initrd at $BASEINITRD: run --make-base first"
	local name
	for name in "${LAYER_NAMES[@]}"; do
		[ "$name" = 50-celestial ] && continue
		[ -f "$(layer_path "$name")" ] || die "no cached layer $(basename "$(layer_path "$name")"): run --make-base first"
	done
}

pack_layer_from_stage() {
	local name=$1 stage=$2
	local out pseudo key content recorded
	out=$(layer_path "$name")
	pseudo=$WORK/pseudo.$name.list
	content=$(python3 scripts/layer-tools.py hash-dir "$stage")
	key=$(printf '%s\n%s\n' "$PACK_SIG" "$content" | sha256sum | cut -d' ' -f1)
	recorded=$(cat "$(layer_keyfile "$name")" 2>/dev/null || true)
	if [ "$recorded" = "$key" ] && [ -f "$out" ] && [ -f "$(layer_sha "$name")" ] &&
		(cd "$LAYERS" && sha256sum -c "$(basename "$(layer_sha "$name")")" >/dev/null 2>&1); then
		STEP "reuse $name.squashfs (content and pack key match)"
		return 0
	fi
	mkdir -p "$LAYERS"
	python3 scripts/layer-tools.py manifest "$stage" "$(layer_manifest "$name")"
	python3 scripts/layer-tools.py pseudo "$stage" "$pseudo" \
		--modes config/special-modes.list --idroot "$BASE"
	STEP "packing $name.squashfs with $COMPRESSION_TYPE -Xcompression-level $COMPRESSION_LEVEL"
	local start
	start=$(now)
	podman run --rm \
		-v "$stage":/src:ro -v "$LAYERS":/out \
		-v "$REPO_ROOT/config/rootfs/excludes":/excludes:ro \
		-v "$pseudo":/pseudo:ro \
		"$TOOL_IMAGE" bash -c "
			set -eu
			nice -n 17 mksquashfs /src /out/.pack-$name \
				-comp $COMPRESSION_TYPE -Xcompression-level $COMPRESSION_LEVEL \
				-processors $PROCESSORS -no-duplicates \
				-wildcards -ef /excludes \
				-pf /pseudo -noappend -no-progress" >/dev/null
	mv -f "$LAYERS/.pack-$name" "$out"
	(cd "$LAYERS" && sha256sum "$(basename "$out")" >"$(basename "$(layer_sha "$name")")")
	printf '%s\n' "$key" >"$(layer_keyfile "$name")"
	STEP "packed $name.squashfs in $(($(now) - start))s: $(stat -c %s "$out") bytes"
}

splash_key() {
	(cd "$REPO_ROOT" &&
		find config/includes.chroot/etc/plymouth/plymouthd.conf \
			config/includes.chroot/usr/share/plymouth/plymouthd.defaults \
			config/includes.chroot/usr/share/plymouth/themes/celestial \
			config/includes.chroot/usr/local/sbin/celestial-plymouth-log \
			config/includes.chroot/etc/initramfs-tools/hooks/celestial-plymouth-log \
			config/includes.chroot/etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log \
			config/includes.chroot/etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf \
			-type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) |
		sha256sum | cut -d' ' -f1
}

refresh_initrd_splash() {
	local key tree=$WORK/initrd-tree
	key=$(splash_key)
	if [ -f "$SPLASH_STAMP" ] &&
		[ "$(cat "$SPLASH_STAMP" 2>/dev/null || true)" = "$key" ]; then
		return 0
	fi
	STEP "refreshing the initrd with the Celestial Plymouth theme"
	rm -rf "$tree"
	mkdir -p "$tree"
	cp -a --reflink=auto "$BASE/." "$tree"/ 2>/dev/null ||
		cp -a "$BASE/." "$tree"/
	chmod -R u+w "$tree"
	install -d -m 0755 "$tree/usr/share/plymouth/themes/celestial"
	cp -f config/includes.chroot/usr/share/plymouth/themes/celestial/* \
		"$tree/usr/share/plymouth/themes/celestial/"
	install -D -m 0644 config/includes.chroot/etc/plymouth/plymouthd.conf \
		"$tree/etc/plymouth/plymouthd.conf"
	install -D -m 0644 config/includes.chroot/usr/share/plymouth/plymouthd.defaults \
		"$tree/usr/share/plymouth/plymouthd.defaults"
	install -D -m 0755 config/includes.chroot/usr/local/sbin/celestial-plymouth-log \
		"$tree/usr/local/sbin/celestial-plymouth-log"
	install -D -m 0755 config/includes.chroot/etc/initramfs-tools/hooks/celestial-plymouth-log \
		"$tree/etc/initramfs-tools/hooks/celestial-plymouth-log"
	install -D -m 0755 config/includes.chroot/etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log \
		"$tree/etc/initramfs-tools/scripts/init-premount/celestial-plymouth-log"
	install -D -m 0644 config/includes.chroot/etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf \
		"$tree/etc/systemd/system/plymouth-start.service.d/20-celestial-plymouth-log.conf"
	prepare_initrd "$tree" "$BASEINITRD.new"
	mv -f "$BASEINITRD.new" "$BASEINITRD"
	rm -rf "$tree"
	printf '%s\n' "$key" >"$SPLASH_STAMP"
}

prepare_initrd() {
	local tree=$1 out=$2 overlay=$1/usr/lib/live/boot/9990-overlay.sh stock
	stock=$(mktemp)
	cp -f "$overlay" "$stock"
	local before after
	before=$(cd "$tree" && find boot -maxdepth 1 -type f 2>/dev/null | sort || true)
	./scripts/patch-live-multi-image.sh "$tree" "$out"
	cp -f "$stock" "$overlay"
	rm -f "$stock"
	! grep -q 'celestial: stack every read-only image' "$overlay" ||
		die "the stock live-boot script did not come back"
	after=$(cd "$tree" && find boot -maxdepth 1 -type f 2>/dev/null | sort || true)
	# The initrd is shipped from the ISO root, not from a layer. Remove any
	# initrd file that update-initramfs created in the tree.
	local f
	for f in $after; do
		if ! printf '%s\n' "$before" | grep -Fxq -- "$f"; then
			rm -f "$tree/$f"
		fi
	done
}

ensure_boot_kernel() {
	local kver kernel initrd stage name=10-kernel src_kernel src_initrd
	kver=$(cd "$BASE/lib/modules" && ls -1d */ | head -n1 | sed 's|/$||')
	[ -n "$kver" ] || die "no kernel in $BASE/lib/modules"
	kernel=$BASE/boot/vmlinuz-$kver
	initrd=$BASE/boot/initrd.img-$kver
	if [ -f "$kernel" ] && [ -f "$initrd" ]; then
		return 0
	fi
	src_kernel=$BASEBIN/live/vmlinuz-$kver
	[ -f "$src_kernel" ] || src_kernel=$BASEBIN/live/vmlinuz
	[ -f "$src_kernel" ] || die "no live kernel in $BASEBIN/live"
	src_initrd=$BASEINITRD
	[ -f "$src_initrd" ] || die "no initrd at $BASEINITRD"
	STEP "adding the kernel and initrd to $name (base /boot lacked them)"
	stage=$STAGING/$name
	rm -rf "$stage"
	mkdir -p "$STAGING"
	unsquashfs -no-progress -d "$stage" "$(layer_path "$name")" >/dev/null
	install -D -m 0644 "$src_kernel" "$stage/boot/vmlinuz-$kver"
	install -D -m 0644 "$src_initrd" "$stage/boot/initrd.img-$kver"
	install -D -m 0644 "$src_kernel" "$kernel"
	install -D -m 0644 "$src_initrd" "$initrd"
	pack_layer_from_stage "$name" "$stage"
	rm -rf "$stage"
}

link_layers_into_binary() {
	local bin=$1 name
	chmod -R u+w "$bin/live"
	rm -f "$bin/live/filesystem.squashfs" "$bin"/live/[0-9][0-9]-*.squashfs
	for name in "${LAYER_NAMES[@]}"; do
		ln -f "$(layer_path "$name")" "$bin/live/$name.squashfs" 2>/dev/null ||
			cp -f "$(layer_path "$name")" "$bin/live/$name.squashfs"
	done
	local kver
	kver=$(cd "$BASE/lib/modules" && ls -1d */ | head -n1 | sed 's|/$||')
	[ -n "$kver" ] || die "no kernel in $BASE/lib/modules"
	cp -f "$BASEINITRD" "$bin/live/initrd.img"
	cp -f "$BASEINITRD" "$bin/live/initrd.img-$kver"
}

brand_binary() {
	local bin=$1 f
	# The base binary tree comes from the reference ISO, so its .disk/info,
	# boot menus and theme still carry the reference version.  Brand them with
	# $VERSION before prepare-calamares copies the theme and syncs its title.
	chmod -R u+w "$bin/isolinux" "$bin/boot/grub/live-theme" \
		"$bin/dists/trixie" "$bin/.disk" 2>/dev/null || true
	for f in "$bin/isolinux/menu.cfg" "$bin/isolinux/live.cfg" \
		"$bin/boot/grub/live-theme/theme.txt"; do
		[ -f "$f" ] || continue
		sed -i -E "s/Celestial Linux [0-9]+\.[0-9]+(\.[0-9]+)?/Celestial Linux $VERSION/g" "$f"
	done
	printf 'Celestial Linux %s (Debian 13.8) - Live amd64 Binary\n' "$VERSION" >"$bin/.disk/info"
	if [ -f "$bin/dists/trixie/Release" ]; then
		sed -i -E "s/^(Description: Celestial Linux) [0-9]+\.[0-9]+(\.[0-9]+)?/\1 $VERSION/" \
			"$bin/dists/trixie/Release"
	fi
	if [ -f "$bin/.disk/mkisofs" ]; then
		sed -i -E "s/Celestial Linux [0-9]+\.[0-9]+(\.[0-9]+)?/Celestial Linux $VERSION/g; s/Celestial-[0-9]+\.[0-9]+(\.[0-9]+)?/Celestial-$VERSION/g" \
			"$bin/.disk/mkisofs"
	fi
}

prepare_binary() {
	local dest=$1
	if [ -e "$dest" ]; then
		chmod -R u+w "$dest" 2>/dev/null || true
		rm -rf "$dest"
	fi
	mkdir -p "$dest"
	cp -a --reflink=auto "$BASEBIN/." "$dest"/ 2>/dev/null ||
		cp -a "$BASEBIN/." "$dest"/
	link_layers_into_binary "$dest"
	brand_binary "$dest"
	./scripts/prepare-calamares.sh binary "$dest"
}

pack_iso() {
	local bin=$1 out=$2 start
	mkdir -p "$(dirname "$out")"
	STEP "packing $(basename "$out")"
	start=$(now)
	podman run --rm -v "$bin":/binary:ro -v "$(dirname "$out")":/iso \
		"$TOOL_IMAGE" bash -c "
			set -eu
			xorriso -as mkisofs -R -r -J -joliet-long -l -cache-inodes -iso-level 3 \
				-isohybrid-mbr /usr/lib/ISOLINUX/isohdpfx.bin -partition_offset 16 \
				-A 'Celestial Linux $VERSION (Debian 13.8)' \
				-p 'Celestial Linux $VERSION (Debian 13.8)' \
				-publisher 'Celestial Linux $VERSION (Debian 13.8)' \
				-V 'Celestial-$VERSION' \
				-b isolinux/isolinux.bin -c isolinux/boot.cat -no-emul-boot \
				-boot-load-size 4 -boot-info-table -eltorito-alt-boot \
				-e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat \
				-isohybrid-apm-hfsplus -o /iso/$(basename "$out") /binary"
	chmod a+r "$out"
	STEP "ISO $(basename "$out") in $(($(now) - start))s: $(stat -c %s "$out") bytes"
}

cmd_make_base() {
	local total start name
	total=$(now)
	[ -f "$REFERENCE" ] || die "no reference ISO at $REFERENCE"
	STEP "removing old layered base"
	chmod -R u+w "$WORK" 2>/dev/null || true
	rm -rf "$BASE" "$BASEBIN" "$BASEINITRD" "$LAYERS" "$STAGING" "$WORK/layerdata" "$WORK/work" "$MARKER"

	STEP "building the base tree with build-iso-rootless.sh --tree-only"
	start=$(now)
	./scripts/build-iso-rootless.sh --reference "$REFERENCE" \
		--work "$WORK/work" --tree-only
	STEP "base tree built in $(($(now) - start))s"

	STEP "building the stacked initrd"
	start=$(now)
	prepare_initrd "$WORK/work/rootfs" "$BASEINITRD"
	splash_key >"$SPLASH_STAMP"
	STEP "stacked initrd built in $(($(now) - start))s"

	mkdir -p "$BASE"
	cp -a --reflink=auto "$WORK/work/rootfs/." "$BASE"/ 2>/dev/null ||
		cp -a "$WORK/work/rootfs/." "$BASE"/
	local kver
	kver=$(cd "$BASE/lib/modules" && ls -1d */ | head -n1 | sed 's|/$||')
	[ -f "$BASE/boot/vmlinuz-$kver" ] ||
		die "base tree has no /boot/vmlinuz-$kver"
	[ -f "$BASE/boot/initrd.img-$kver" ] ||
		die "base tree has no /boot/initrd.img-$kver"
	chmod -R u+w "$WORK/work/rootfs" 2>/dev/null || true
	rm -rf "$WORK/work/rootfs"
	mv "$WORK/work/binary" "$BASEBIN"
	rm -rf "$WORK/work"

	STEP "partitioning the tree into ${#LAYER_NAMES[@]} layers"
	python3 scripts/layer-tools.py partition "$BASE" "$WORK/layerdata" "$REPO_ROOT"
	# Replace the single-entry installer config with the ordered stack list,
	# using the same Celestial staging step that --test and --release use.
	python3 scripts/layer-tools.py celestial "$WORK/layerdata/layers/50-celestial" \
		"$REPO_ROOT" "$VERSION" "$BASE" \
		"$(IFS=,; echo "${LAYER_NAMES[*]}")"
	START=$(now)
	for name in "${LAYER_NAMES[@]}"; do
		pack_layer_from_stage "$name" "$WORK/layerdata/layers/$name"
	done
	STEP "layer set packed in $(($(now) - START))s"

	# Freeze the base tree, as the old fast path did.
	find "$BASE" -type f -exec chmod a-w {} +

	STEP "preparing the base binary tree"
	start=$(now)
	chmod -R u+w "$BASEBIN" 2>/dev/null || true
	./scripts/prepare-calamares.sh manifest "$BASE" "$BASEBIN/live/filesystem.packages"
	rm -f "$BASEBIN/live/filesystem.squashfs"
	(cd "$BASEBIN" && sh "$REPO_ROOT/config/hooks/normal/0900-remove-large-firmware.hook.binary")
	for name in "${LAYER_NAMES[@]}"; do
		ln -f "$(layer_path "$name")" "$BASEBIN/live/$name.squashfs" 2>/dev/null ||
			cp -f "$(layer_path "$name")" "$BASEBIN/live/$name.squashfs"
	done
	local kver
	kver=$(cd "$BASE/lib/modules" && ls -1d */ | head -n1 | sed 's|/$||')
	cp -f "$BASEINITRD" "$BASEBIN/live/initrd.img"
	cp -f "$BASEINITRD" "$BASEBIN/live/initrd.img-$kver"
	rm -f "$BASEBIN/live/filesystem.squashfs"
	./scripts/prepare-calamares.sh binary "$BASEBIN"
	STEP "binary tree ready in $(($(now) - start))s"

	rm -rf "$WORK/layerdata/layers"
	: >"$MARKER"
	STEP "layered base ready in $(($(now) - total))s: $LAYERS"
}

build_celestial_layer() {
	mkdir -p "$STAGING"
	python3 scripts/layer-tools.py celestial "$STAGING/50-celestial" \
		"$REPO_ROOT" "$VERSION" "$BASE" \
		"$(IFS=,; echo "${LAYER_NAMES[*]}")" "${CHANGES[@]+"${CHANGES[@]}"}"
	pack_layer_from_stage 50-celestial "$STAGING/50-celestial"
}

cmd_build_iso() {
	local mode=$1 out total start
	need_base
	total=$(now)
	start=$(now)
	ensure_boot_kernel
	refresh_initrd_splash
	STEP "building 50-celestial from config/includes.chroot"
	build_celestial_layer
	STEP "50-celestial ready in $(($(now) - start))s"

	STEP "preparing the stacked ISO tree"
	local bin=$WORK/$mode.binary
	prepare_binary "$bin"

	if [ "$mode" = release ]; then
		out=$RELEASE_ISO
	else
		out=$TEST_ISO
	fi
	pack_iso "$bin" "$out"

	if [ "$mode" = release ]; then
		STEP "checking the stacked layer set"
		./scripts/check-stacked-set.sh "$bin"
	fi
	STEP "$mode build ready in $(($(now) - total))s: $out"
}

cmd_status() {
	local f name
	for f in "$BASE" "$BASEBIN" "$BASEINITRD" "$MARKER"; do
		if [ -e "$f" ]; then
			printf 'present  %-42s\n' "${f#"$REPO_ROOT"/}"
		else
			printf 'missing  %s\n' "${f#"$REPO_ROOT"/}"
		fi
	done
	for name in "${LAYER_NAMES[@]}"; do
		f=$(layer_path "$name")
		if [ -f "$f" ]; then
			printf 'present  %-42s %s bytes  key %s\n' "${f#"$REPO_ROOT"/}" \
				"$(stat -c %s "$f")" "$(cut -c1-12 "$(layer_keyfile "$name")" 2>/dev/null || echo none)"
		else
			printf 'missing  %s\n' "${f#"$REPO_ROOT"/}"
		fi
	done
}

case $MODE in
base) cmd_make_base ;;
test) cmd_build_iso test ;;
release) cmd_build_iso release ;;
status) cmd_status ;;
clean)
	chmod -R u+w "$WORK" 2>/dev/null || true
	rm -rf "$WORK"
	STEP "removed $WORK"
	;;
esac
