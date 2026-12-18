# Component squashfs updates

Celestial components are files that Celestial owns, not Debian packages. The
build side makes a small squashfs and manifest for a component. The installed
system applies it only to Celestial-owned paths.

## Build a component

Put the files in a directory laid out like the installed root, and make sure
the same files exist under `config/includes.chroot` (or pass `--owned-root`).

    scripts/build-component.sh NAME VERSION INPUT_DIR \
        --previous component-output/NAME-OLD.manifest.json \
        --min-base 5.2 --sign-key KEY_ID

Outputs go to `component-output/` by default:

- `NAME-VERSION.squashfs`: the files, zstd compressed.
- `NAME-VERSION.manifest.json`: format, name, version, base range, squashfs
  SHA-256, every file with type, mode, owner and SHA-256, and `deletes`.
- `NAME-VERSION.manifest.json.asc`: detached GPG signature.

`--unsigned` makes a manifest without a signature for local tests. A production
apply refuses an unsigned manifest unless `--allow-unsigned` is passed.

`deletes` is the set of paths in the previous manifest that are absent from the
new component. The installed tool deletes only paths that are both listed in
`deletes` and recorded in the previous installed manifest.

## Apply on an installed system

    celestial-component-apply NAME-VERSION.squashfs NAME-VERSION.manifest.json

The tool is at `/usr/local/sbin/celestial-component-apply`. It:

1. Refuses a live ISO session and a root filesystem that is not Btrfs.
2. Verifies the manifest signature with `/etc/celestial/component-signing-key.gpg`
   or `--keyring FILE`.
3. Checks the component squashfs SHA-256 and base-version range.
4. Refuses any path owned by a dpkg package. It also refuses boot, kernel,
   firmware, dpkg, apt, alternatives, and updater state paths.
5. Extracts to a staging directory and checks every file hash, mode, and path.
6. Takes a root snapshot with `snapper`.
7. Backs up changed paths, writes additions and replacements by rename, and
   removes only paths in the manifest delete list that were in the previous
   component manifest.
8. Reloads systemd and the desktop database when needed.
9. Records the installed version, files, and snapshot in
   `/var/lib/celestial/components/NAME.json`.

If a write fails, changed paths are restored from the backups. For a full
rollback, use the normal Celestial snapshot boot and
`celestial-snapshot-rollback SNAPSHOT_NUMBER` with the snapshot number shown by
the tool. Re-installing an older component uses its own signed manifest.

Do not apply a component to a running live ISO. Kernel, firmware, and
boot-critical changes wait for an offline or recovery-mode update.

For a whole-release update of Celestial-owned files from a newer ISO, with a
snapshot and rollback, see `doc/iso-update.md` and
`/usr/local/sbin/celestial-iso-update`.

## Limits

- A component cannot replace dpkg-owned files; later apt upgrades would undo
  the change and dpkg would report drift.
- Deletions remove regular files and symlinks only. Directories stay in place.
- Atomic replacement is per file. The snapshot, not a single rename, is the
  full-system rollback point.
