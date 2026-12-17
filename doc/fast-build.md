# Fast layered builds

`scripts/build-iso-fast.sh` keeps its old command line and now calls
`scripts/build-iso-layers.sh`. Builds use a cached tool image and content-addressed
squashfs layers. Test and release ISOs both ship the seven layers.

## Layers

Layers boot and install in this order; later layers win:

1. `00-base`: core Debian system, systemd, live-boot, users, boot userspace.
2. `10-kernel`: kernel and module packages, `/usr/lib/modules`, `depmod` output.
3. `20-firmware`: remaining firmware packages and `/usr/lib/firmware`.
4. `30-desktop`: KDE, Plasma, SDDM, Qt, fonts, themes.
5. `40-apps`: games, office, graphics, audio/video, network, development, utilities.
6. `50-celestial`: `config/includes.chroot`, Celestial files, branding, overrides.
7. `60-state`: dpkg database, package manifest, alternatives, generated caches.

Files are assigned by package ownership from the finalized tree's dpkg file
lists. A package belongs to one layer as a whole. If a rule moves a package,
the whole layer set is rebuilt and the old layer is replaced. `50-celestial`
may override a package-owned path; the ownership ledger records it as
`override:PACKAGE`. The ledger is `.fast-build/ledger.tsv`.

See `scripts/layer-tools.py` for the rules and `tests/test-layer-engine.sh` for
the checked cases.

## Commands

    scripts/build-iso-fast.sh --make-base [--reference ISO]
    scripts/build-iso-fast.sh --test [--change PATH]...
    scripts/build-iso-fast.sh --release [--change PATH]...
    scripts/build-iso-fast.sh --status
    scripts/build-iso-fast.sh --clean

`--make-base` runs `build-iso-rootless.sh --tree-only`, builds one patched
initrd that stacks all images, partitions the tree, and packs each layer once.
`--test` and `--release` rebuild `50-celestial` from `config/includes.chroot`
and each `--change` path. The other layers are reused when their content
manifest, pack settings, and tool image digest match. A changed package, hook,
or layer rule needs `--make-base` again.

A layer cache entry is used only when its key matches and its recorded SHA-256
still verifies. The key covers the layer content manifest (path, type, mode,
size and hash), compression settings, excludes, special modes, processor count,
and tool image ID. Timestamps are not part of the key.

## Stacked boot and install

Every ISO carries `live/00-base.squashfs` through `live/60-state.squashfs`.
There is no `live/filesystem.squashfs`. `live/initrd.img` contains the patch
from `scripts/patch-live-multi-image.sh`, so live-boot passes every image to
`do_union` in name order. `etc/calamares/modules/unpackfs.conf` in
`50-celestial` lists the same images in the same order.

A kernel layer change also changes the initrd and ISO, because the kernel and
initrd live at the ISO root, outside the layers. Run `--make-base` after a
kernel package change.

The ISO is larger than one merged image because compression and deduplication
no longer cross layer boundaries. Calamares unpacks several images in order;
the final Btrfs tree has the same files, and the pre-update snapshot remains the
rollback point.

## Checks

`--release` runs `scripts/check-stacked-set.sh`. It checks all seven images,
the patched initrd, the unpackfs order, extracts the stacked view in order, and
runs the ten existing gates against a temporary squashfs made from that view.
The full clean rebuild in `build-iso-rootless.sh` remains the reference path.

## Tools and cache

`scripts/lib/tool.sh` builds `scripts/build-tool.Containerfile` once, tagged by
the file hash. Build steps run one-shot `--rm` containers from that image with
squashfs-tools, xorriso, isolinux, and jdupes already installed. The apt
download cache is `.build-cache/apt-archives`; `prepare-calamares.sh` copies
downloaded `.deb` files in and out and records the selected index hashes in
`sources.sha256`.

Run the focused tests with:

    bash tests/test-layer-engine.sh
    bash tests/test-component-update.sh
