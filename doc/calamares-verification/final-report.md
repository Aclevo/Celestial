# Celestial 5.0.0 rootless ISO: Calamares, Btrfs snapshots, rollback

Date: 14 December 2026.
Image under test: `iso/celestial-5.0.0-rootless-amd64.iso`, 1,890,271,232 bytes.
The code and this report are committed on branch `calamares-btrfs`. Nothing
is pushed.

## 1. The image

| | Value | Baseline | Difference |
|---|---|---|---|
| ISO size | 1,890,271,232 bytes | 2,011,299,840 bytes | -121,028,608 (-6.0 %) |
| Pack time | 1,226 s | 1,207 s | +19 s |
| Squashfs | 1,474,179,072 bytes, xz 1 MiB blocks, x86 filter | | |

Build: `scripts/build-iso-rootless.sh --reference iso/celestial-5.0.0-rootless-amd64.iso`,
one build, no rebuild after it. Log: `doc/calamares-verification/build-divert.log`.

## 2. Five gates (inside the build, on the packed squashfs)

    check-special-modes     OK   26 required paths, 19 setuid/setgid, no capability xattrs
    check-package-manifest  OK   2015 packages
    check-image-hygiene     OK   2015 packages, no build tooling, /tmp empty, no APT indexes or caches
    check-desktop-entries   OK   168 entries, every Exec and TryExec resolves
    check-fast-startup      OK   every check passed

## 3. Install (Calamares on the live image)

    PASS  Calamares started
    PASS  the install finished
    calamares-smoke: OK (all checks passed)

Layout: one Btrfs filesystem, `compress=zstd:3`, `noatime`, separate subvolumes
`@` /, `@home` /home, `@snapshots` /.snapshots, `@log`, `@cache`, `@tmp`, `@opt`,
`@srv`, `@swap`. Every btrfs mount and every fstab line carries those options.

## 4. Installed system (check stage)

    12 PASS, 0 FAIL, FAILURES=0, install snapshot 5
    UPDATEGRUB1_RC=0
    UPDATEGRUB2_RC=0
    offline apt made a pre/post snapshot pair (pre 0, post 1)
    snapshot submenu in GRUB

Installed system checks from the verifier: zstd:3 and noatime on every mount,
all nine subvolumes, fstab lines, snapper lists the install snapshot, GRUB has
the snapshot submenu, apt makes a pair, a test snapshot is created.

## 5. Snapshot (boot of `@snapshots/5/snapshot`)

    root options: rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=269,subvol=/@snapshots/5/snapshot
    PASS  snapshot: root is the snapshot subvolume
    PASS  snapshot: root is read-only
    PASS  snapshot: later file is gone
    PASS  snapshot: home files stay out of the root snapshot
    PASS  snapshot: verifier found no fault
    PASS  rollback: new @ created
    FAILURES=0

Verifier lines: `OK root is the snapshot subvolume`, `OK the snapshot root is
read-only`, `OK the file written after the snapshot is gone`, `OK a home file is
not part of a root snapshot`, `OK /.snapshots is mounted`.

`@home` is deliberately outside the root snapshots and has no snapper config. A
root rollback does not bring back a file written under /home.

## 6. Rollback (boot of `@` after the rollback)

    root options: rw,noatime,compress=zstd:3,discard=async,space_cache=v2,subvolid=272,subvol=/@
    PASS  rollback: root is @ again
    PASS  rollback: later file is gone
    PASS  rollback: a root rollback keeps home files
    PASS  rollback: old root kept
    PASS  rollback: snapper still works
    PASS  rollback: verifier found no fault
    FAILURES=0

Verifier lines: `OK root is @ again`, `OK rollback removed the later file`,
`OK a root rollback keeps home files`, `OK the old root is kept as
@.rolledback-*`, `OK the safety copy is kept`, `OK snapper still works`.

Rollback swaps subvolumes (`@` with the snapshot copy); it does not call
`snapper rollback`, and the default subvolume stays 5.

## 7. Greeter

`10-installed-greeter.png` shows the wallpaper and clock only. After one click
(`10-greeter-click.png`) the login box appears: avatar "Celestial", password
field, Sleep / Restart / Shut Down / Other, and the footer reads
`Desktop Session: Plasma (X11)`.

## 8. What changed in this job

1. The Debian installer is replaced by Calamares; the image installs to Btrfs
   with eight subvolumes and working snapper.
2. `update-grub` runs under one lock. `/usr/sbin/update-grub` is our wrapper
   (takes `/run/lock/celestial-grub.lock`, then runs `update-grub.distrib`).
   The package file is diverted, so an upgrade of grub2-common writes its
   script to `update-grub.distrib` and leaves the wrapper. Debian's postinst
   calls go through the wrapper and are serialised too.
3. The divert is made by build step 2a2 in `scripts/build-iso-rootless.sh`,
   inside the podman container, so the host build stays rootless.
4. `/var/lib/sddm/state.conf` ships `Session=/usr/share/xsessions/plasmax11.desktop`,
   so a person who logs in by hand gets Plasma X11. Autologin keeps its own
   `[Autologin] Session=plasmax11` and still reaches the desktop.
5. The snapshot watcher unit runs `/usr/sbin/update-grub` (no second flock; a
   second flock would wait on the wrapper's own lock), after a 5 s settle.

Cause of the original `update-grub` failure: `celestial-snapshots.path` fires the
service when a snapshot appears, and the service ran `update-grub` unlocked at
the same time as the install end or apt. Two runs shared
`/boot/grub/grub.cfg.new`; the second failed with `cannot open
'/boot/grub/grub.cfg.new': No such file or directory` and `Syntax errors are
detected in generated GRUB config file`. Reproduced, then fixed with the lock.

## 9. What still does not work, or needs a decision

1. The diversion is a `local diversion`. That is normal for a wrapper a project
   ships, and `dpkg -s` / `dpkg --verify grub2-common` read fine afterwards, but
   it is not a package-owned record.
2. The wrapper falls back to running Debian's script without the lock when
   `/run/lock` does not exist, as in a very early chroot. That path is not
   tested by a real install.
3. `dpkg --verify grub2-common` still lists the `/usr/share/info` files that the
   docs gate removes. That is older than this job and unrelated to the divert.
4. `--stage check` needs `next_entry` unset and `--stage snapshot` needs it set
   to the snapshot number; the harness does not do that by itself. Use
   `/var/tmp/caldbg/rescue2.sh` and `/var/tmp/caldbg/rescue3.sh N`.
5. The plasmashell crash handler appeared once (21:09 on 13 Dec) and never
   again. Not reproduced, cause unknown.
6. `sddm` 10-celestial.conf sets `Session=plasmax11` only under `[Autologin]`.
   The greeter now gets X11 from `state.conf`; the two files must stay in step.

## 10. Files that hold the evidence

The logs and the VM work directory stay on the build machine. Git ignores them;
the tree keeps the report and the screenshots.

    doc/calamares-verification/build-divert.log    build, gates, pack time
    doc/calamares-verification/install.log         Calamares install
    doc/calamares-verification/check.log           check stage
    doc/calamares-verification/check-console.log   verifier inside the guest
    doc/calamares-verification/snapshot.log        snapshot stage
    doc/calamares-verification/snapshot-console.log
    doc/calamares-verification/rollback.log        rollback stage
    doc/calamares-verification/rollback-boot-console.log
    doc/calamares-verification/10-*.png            install and greeter shots
    doc/calamares-verification/progress.md         running notes
