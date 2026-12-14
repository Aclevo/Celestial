# Calamares Btrfs verification - progress

Last update: 2026-12-13 21:47 (local).

## Fixes after the stage 3-5 report

1. The verifier's read-only write test no longer aborts the script. `:` is a
   POSIX special builtin, so a redirection error ended the non-interactive
   shell with status 2; the write now runs in a subshell, the failure is the
   expected PASS, and the marker checks run after it.
2. First `update-grub` failure: cause found and fixed in our tree.
   `celestial-snapshots.path` watches `/.snapshots` and starts
   `celestial-snapshots.service`, which ran `/usr/sbin/update-grub` with no
   lock. A snapshot created just before any other `update-grub` (the verifier's,
   apt's, an administrator's) made two grub-mkconfig runs share
   `/boot/grub/grub.cfg.new`: the first moved it to grub.cfg, the second's
   `grub-script-check` then failed with
   `cannot open `/boot/grub/grub.cfg.new': No such file or directory` and
   `Syntax errors are detected in generated GRUB config file`.
   Reproduced on the installed system: snapshot, then update-grub, three
   times -- RC=1, RC=1, RC=0. `celestial-snapshots.service` now waits 5 s and
   runs `flock -w 300 /run/lock/celestial-grub.lock /usr/sbin/update-grub`, and
   the verifier takes the same lock. This fix is in the tree, NOT in the ISO
   that was built before it.
3. `@home` stays out of the root snapshots. No snapper config for it. The
   verifier now asserts the chosen behaviour: on a snapshot boot the home file
   is still there ("a home file is not part of a root snapshot"), and after a
   root rollback the home file is still there ("a root rollback keeps home
   files").

## Stages 1-2 (earlier turn)

See the build log and install log: ISO 1,890,271,232 bytes, pack 1244 s,
five gates OK, install OK on the new ISO.

## Stage 3 - check (`doc/calamares-verification/check.log`)

Boot: installed disk `work/installed.qcow2`, no network, ISO at /dev/sr0 as the
offline medium, payload at /dev/sdb.

    PASS  installed: the desktop is running
    PASS  installed: root has zstd:3, noatime, subvol=@
    PASS  installed: all nine subvolumes
    PASS  installed: every btrfs mount has the options
    PASS  installed: fstab lines have the options
    PASS  installed: install snapshot listed
    PASS  installed: snapper lists the install snapshot
    PASS  installed: snapshot submenu in GRUB
    PASS  installed: offline apt made a pre/post pair
    PASS  installed: test snapshot created
    PASS  snapshot number: 24
    FAIL  installed: verifier found no fault   (FAILURES=1)

Root options on the installed system:

    rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=256,subvol=/@

Every one of the nine mounts has the same options with its own subvol:

    /            subvol=/@            /var/log    subvol=/@log
    /home        subvol=/@home        /var/cache  subvol=/@cache
    /.snapshots  subvol=/@snapshots   /var/tmp    subvol=/@tmp
    /opt         subvol=/@opt         /srv        subvol=/@srv
    /swap        subvol=/@swap

The single fault is the first `update-grub` call of the run:

    UPDATEGRUB1_RC=1
    cannot open `/boot/grub/grub.cfg.new': No such file or directory
    ... grub-script-check: Syntax errors are detected in generated GRUB config file.
    UPDATEGRUB1B_RC=0        (the retry, 3 s later, succeeds)
    UPDATEGRUB2_RC=0

`/boot/grub` exists and is writable (`drwxr-xr-x root root`), and the next call
always succeeds. Open item: find why the first call loses its temp file.

Desktop: `10-installed-greeter.png` shows the greeter with the Celestial
wallpaper and clock but no login box; `10-greeter-click.png` is the same screen
after a click. I did not confirm whether a key or click brings the login box
up. To photograph the desktop the test writes a temporary
`/etc/sddm.conf.d/99-celestial-test-autologin.conf` and restarts sddm;
`10-installed-desktop.png` then shows the Plasma panel and icons. One earlier
run photographed the plasmashell crash handler instead, so plasma start is not
steady in this VM.

## Stage 4 - snapshot (`check-console.log`, SNAPPER_LIST)

- Install-end snapshot: `1 | single | ... | after install`.
- Local package from the medium: `apt-get install --reinstall ./bzip2_1.0.8-6_amd64.deb`
  in the package's own directory (a full path made apt answer "Pathname to
  install is not absolute"). It reinstalled from the ISO pool.
- The apt snap-in hook made the pair: `22 | pre | ... | apt` and
  `23 | post | Pre # 22 | ... | apt` (21:31:13 and 21:31:18).
- Files changed after the snapshot: `/etc/celestial-test-marker` and
  `/home/celestial/celestial-test-marker`.
- Snapshot taken for stage 5: **24** (`celestial test snapshot`, 21:31:18).
- The verifier removes both markers before it takes the snapshot, because an
  earlier run's markers sat inside the snapshot and the snapshot boot then
  "saw" them.

## Stage 5 - rollback (`snapshot.log`, `rollback.log`)

Snapshot boot (screenshot `11-snapshot-boot.png`):

    root options: ... subvolid=290,subvol=/@snapshots/24/snapshot
    PASS  snapshot: root is the snapshot subvolume

The verifier stopped right after that line with `__RC=2`: the write test I
added (`: >/.celestial-write-test`) aborts the script. So "root is read-only",
"later file is gone" and "no fault" did not run in this stage. Open item.

Rollback from that boot:

    Rolled back to snapshot 24.
      new root:               @
      old root kept as:       @.rolledback-20261213-212343
      safety copy:            @.before-rollback-20261213-212343
    PASS  rollback: new @ created

Next boot (the rollback stage):

    root options: rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=293,subvol=/@
    PASS  rollback: root is @ again
    PASS  rollback: later file is gone          (/etc/celestial-test-marker)
    PASS  rollback: old root kept
    PASS  rollback: snapper still works
    FAIL  rollback: later home file is gone     (/home/celestial/celestial-test-marker)

That last one is a real result, not a test bug: the rollback swaps `@` only, and
`/home` is its own subvolume (`@home`), which snapper does not snapshot. A file
changed in `$HOME` after the snapshot is still there after the rollback. The
snapper config, or the rollback helper, has to cover `@home` for the promise
"your file comes back" to hold.

## Test fixes made in this turn

1. Payload image: QEMU 11 refuses `readonly=on` on a plain IDE disk ("Block node
   is read-only"); the image is now writable at QEMU level and mounted `-o ro`
   in the guest. A CD-ROM drive was not usable because it takes /dev/sr0.
2. Users page clicks: the name field is y=183, the login name y=249, both
   password boxes y=386. The old y=361 missed the boxes and installed a user
   called `celestialcelestialcelestial`.
3. `snapper create -p` for the snapshot number, `subvol=/@` in the two option
   checks, bzip2 instead of btrfs-progs from the medium, the `./name.deb` apt
   argument, pre/post counted from the table (there is no `--csvout`).
4. Finish detection reads Calamares' own log over serial ("completion:
   succeeded"), because the OCR model cannot read the big "All done." page.
5. The check stage attaches the ISO as /dev/sr0 and logs in at the greeter for
   the desktop shot.

## Clean end-to-end run (23:29-23:38)

Fresh installed disk (old one deleted), same ISO (1,890,271,232 bytes), no
rebuild.

    install   PASS Calamares started / PASS the install finished / completion: succeeded
    check     12 PASS, 0 FAIL, FAILURES=0, snapshot number 24
    snapshot  6 PASS, 0 FAIL, FAILURES=0
    rollback  6 PASS, 0 FAIL, FAILURES=0

The snapshot boot ran the marker checks:

    root options: rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=292,subvol=/@snapshots/24/snapshot
    OK   root is the snapshot subvolume
    OK   the snapshot root is read-only
    OK   the file written after the snapshot is gone
    OK   a home file is not part of a root snapshot
    OK   /.snapshots is mounted
    FAILURES=0

After the rollback:

    root options: rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=295,subvol=/@
    OK   root is @ again
    OK   rollback removed the later file
    OK   a root rollback keeps home files
    OK   the old root is kept as @.rolledback-*
    OK   the safety copy is kept
    OK   snapper still works
    FAILURES=0

Both `update-grub` calls returned 0 in the check run, because the check stage
installed the tree's locked watcher unit first (the ISO predates it).

## Greeter answer

`10-installed-greeter.png` (no input yet) shows only the wallpaper and the
clock. `10-greeter-click.png`, taken after one click at 640,430, shows the login
box: the user avatar "Celestial", a password field with an arrow button, and
Sleep, Restart, Shut Down and Other. So the greeter is fine; the box appears on
the first input event. The greeter footer reads `Desktop Session: Plasma
(Wayland)`, which is the session a person gets by logging in there; our X11
default is only in `[Autologin] Session=`.

The plasmashell crash handler did not appear in this run; the desktop screenshot
shows the normal panel.

## Bug found and fixed in the harness this turn

The snapshot stage booted without the ISO, and then the two IDE drives came up
in the other order: the payload on /dev/sda and the installed disk on /dev/sdb.
`login_setup` mounted /dev/sdb, which is the busy root disk:
`mount: /mnt: fsconfig() failed: /dev/sdb: Can't open blockdev.` The payload now
carries the label `celestial-pay` and is mounted as
`LABEL=celestial-pay`, so the device name no longer matters.

## Still open

1. The `update-grub` lock fix is in the tree only; this ISO keeps the racy unit.
   Rebuild to ship it. Debian's own postinst still calls update-grub without the
   lock; a dpkg-divert wrapper would close that too.
2. The greeter defaults to Plasma (Wayland) for a hand login while the tree
   documents X11 as the safe default. Worth one decision: ship
   `/var/lib/sddm/state.conf` with `Session=plasmax11`.
3. The plasmashell crash handler appeared once (21:09) and not again.

Scratch files are under `/var/tmp/caldbg` (`/tmp/caldbg` is a symlink).

Scratch files are under `/var/tmp/caldbg` (`/tmp/caldbg` is a symlink).

## Shipped build (14 Dec 2026, 00:05)

Built once from `iso/celestial-5.0.0-rootless-amd64.iso` (its own output name)
with `scripts/build-iso-rootless.sh --reference ...`:

    squashfs  1,474,166,784 bytes, xz -b 1M -Xbcj x86, packed in 1221 s
    ISO       1,890,271,232 bytes (baseline 2,011,299,840: -121,028,608, -6.0 %)
    pack      1221 s against the 1207 s baseline (+14 s)

Five gates in the build log, all OK: special modes (26 required paths, 19
setuid/setgid), package manifest (2015 packages), image hygiene, desktop
entries (168), fast startup.

Install smoke on the new ISO: `PASS Calamares started`, `PASS the install
finished`, `calamares-smoke: OK`. Check stage on that install: 12 PASS,
`UPDATEGRUB1_RC=0`, `UPDATEGRUB2_RC=0`, `FAILURES=0`, install snapshot 5.

Packed image (unsquashfs on live/filesystem.squashfs taken out of the ISO):

    usr/sbin/update-grub          905 bytes 0755 root/root   (locked wrapper)
    usr/sbin/update-grub.distrib   64 bytes 0755 root/root   (Debian's script)
    usr/lib/systemd/system/celestial-snapshots.service  ExecStart=/usr/sbin/update-grub
    var/lib/sddm/state.conf       400 bytes 0644 root/root   Session=/usr/share/xsessions/plasmax11.desktop
    usr/share/xsessions/plasmax11.desktop                    present

Greeter after the rebuild (`10-greeter-click.png`): footer reads
`Desktop Session: Plasma (X11)`. Autologin still reaches the desktop
(`10-installed-desktop.png`); the state file only sets the greeter's
preselection.

### Why the dpkg-divert is not shipped

The rootless builder runs no chroot hooks (it copies config/includes.chroot and
applies the size hooks only), so a `.hook.chroot` cannot run `dpkg-divert`.
`dpkg-divert --root` needs root. A hand-written `/var/lib/dpkg/diversions`
record risks a corrupt dpkg database on the target, so it was dropped instead.
Effect: every caller that goes through `/usr/sbin/update-grub` takes the lock
today, including Debian's postinst, but a grub2-common upgrade puts the plain
script back. Fix later, in a build that may run as root: a hook with
`dpkg-divert --add --rename --divert /usr/sbin/update-grub.distrib /usr/sbin/update-grub`,
then rebuild once.

Also open: `--stage check` still installs the tree's watcher unit; with the
wrapper in the image that step is redundant now.

## The divert, shipped (14 Dec 2026, 00:50)

`scripts/build-iso-rootless.sh` has a new step 2a2, "diverting
/usr/sbin/update-grub to update-grub.distrib". It runs in the same podman
container as the Calamares step, so the host stays rootless:

    chroot /tree dpkg-divert --add --rename \
        --divert /usr/sbin/update-grub.distrib /usr/sbin/update-grub

It skips when the diversion is already listed, checks that
update-grub.distrib is there and that `dpkg -s grub2-common` still reads the
database. `config/includes.chroot/usr/sbin/update-grub.distrib` is gone: the
divert supplies that file from the package, so it can no longer go stale.

The rehearsal before the build, on the build tree:

    local diversion of /usr/sbin/update-grub to /usr/sbin/update-grub.distrib
    dpkg --verify grub2-common   -> nothing but the /usr/share/info files that
                                    the docs gate trimmed; rc 0
    dpkg -s grub2-common         -> install ok installed

Packed image (unsquashfs on live/filesystem.squashfs from the ISO):

    usr/sbin/update-grub                   914 bytes 0755   wrapper
    usr/sbin/update-grub.distrib            64 bytes 0755   Debian's script
    var/lib/dpkg/diversions                 /usr/sbin/update-grub
                                            /usr/sbin/update-grub.distrib
                                            :
    var/lib/sddm/state.conf                400 bytes 0644
    celestial-snapshots.service            ExecStart=/usr/sbin/update-grub

`--stage check` no longer installs the tree's watcher unit; the wrapper in the
image holds the lock. The verifier gained two lines that read the divert and
dpkg in the installed system.

Build and test of this ISO:

    squashfs  1,474,179,072 bytes, packed in 1226 s
    ISO       1,890,271,232 bytes (baseline 2,011,299,840: -121,028,608, -6.0 %)
    gates     special modes, package manifest (2015), image hygiene,
              desktop entries (168), fast startup: all OK
    install   PASS Calamares started, PASS the install finished, smoke OK
    check     12 PASS, 0 FAIL, UPDATEGRUB1_RC=0, UPDATEGRUB2_RC=0, FAILURES=0,
              snapshot 5
    verifier  OK update-grub is diverted and dpkg reads its database
              OK update-grub.distrib is Debian's script
