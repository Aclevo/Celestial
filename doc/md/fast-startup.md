# Fast Startup

Celestial Fast Startup logs every user out and then hibernates the kernel
instead of powering it off. The next power-on restores the saved kernel image,
so drivers, firmware and memory are already in place, and the desktop appears at
the login screen. It is the Linux equivalent of Windows Fast Startup: you get
the login screen, not the applications that were open before.

It is on by default on installed systems and needs no configuration: the first
fast shutdown provisions what hibernation needs.

## Using it

- **Applications menu → System → Shut Down (Fast Startup)** — logs out and
  hibernates. **Shut Down (Full)** next to it powers the machine off for real.
- **The greeter's Shut Down button** hibernates the same way (SDDM's
  `HaltCommand` runs the helper), so shutting down from the login screen is a
  fast shutdown too.
- **From a terminal**, as root (or through the launcher, which asks for the
  administrator password):

  ```bash
  sudo celestial-fast-startup fast-shutdown            # log out and hibernate
  sudo celestial-fast-startup fast-shutdown --dry-run   # show every step, change nothing
  celestial-fast-startup status                         # is the machine ready?
  celestial-fast-startup check                         # self-test, exit 0 when ready
  sudo celestial-fast-startup enable                    # or: disable
  ```

`status` reports the parts that decide whether hibernation can work: the memory
size, the swap areas (zram is listed and marked unusable), the resume target that
was written, the kernel command line, and logind's own `CanHibernate` answer.

## The limit: the Plasma application-menu Shut Down

Plasma's own *Shut Down* entry calls `org.freedesktop.login1.PowerOff()`, and
systemd has no supported setting that turns that into hibernation: the
action-to-target mapping is compiled into logind, and units pulled in by
`poweroff.target` run only after the swap area has been deactivated, which is too
late to write an image. The only supported way is to change the caller.

So Celestial redirects every caller it owns — SDDM's greeter, the two launcher
entries and the command line — and leaves Plasma's built-in entry as a real
poweroff. Use **Shut Down (Fast Startup)** or the greeter when you want the fast
path.

## What `setup` changes

Fast Startup needs a swap area on disk that is at least as large as the memory
in use, and the kernel has to find it again before any filesystem is mounted.
The helper's `setup` step (run automatically the first time it is needed) writes:

- `/var/lib/celestial/swap.img` — a preallocated swap file of `MemTotal` plus
  256 MiB, unless an existing disk swap area is already large enough. zram is
  never used: it lives in RAM, so the image would disappear at power-off.
- `/etc/fstab` — the swap file, with `pri=-2`, so normal swapping still prefers
  the compressed zram device.
- `/etc/celestial/resume.conf` — `RESUME=UUID=...` (and `RESUME_OFFSET=...`
  for a swap file). The Celestial dracut module `90celestial-resume` copies it
  into the initramfs and installs a systemd generator
  (`celestial-hibernate-resume-generator`) that points
  `systemd-hibernate-resume.service` at that device and offset. The initrd can
  therefore find the hibernation image on its own; systemd's own hibernate-resume
  generator only reads `resume=` from `/proc/cmdline`, not dracut's embedded
  configuration.
- `/etc/default/grub.d/99-celestial-fast-startup.cfg` — `resume=` and
  `resume_offset=` on the kernel command line as well, then `update-grub` and
  `celestial-initramfs` (which rebuilds the initramfs with dracut for every
  installed kernel). The command line is automatic, not a manual edit; the
  initramfs configuration also covers boots without it.

The image itself is written by the kernel at shutdown, so a machine that
hibernates needs one RAM-size of free space on the root filesystem. Below that,
Fast Startup refuses with a message and does a normal poweroff.

## When it refuses

Fast Startup always ends in a real poweroff rather than a half-written image:

- **The live medium.** The live session runs from RAM and swaps to zram, which
  cannot hold a hibernation image. Use the installed system.
- **Kernel lockdown.** With Secure Boot and kernel lockdown active, the kernel
  refuses to resume an image it cannot verify. `status` reports the lockdown
  state.
- **A blocking inhibitor.** While a program holds a `shutdown` inhibitor (a
  package upgrade, a video player), fast startup refuses, names the holder, and
  asks for a normal poweroff instead. logind does not queue that poweroff: the
  same inhibitor denies it (`Call to PowerOff failed: Access denied`), so the
  machine stays up. `fast-shutdown` therefore keeps asking again, every 15 s for
  up to `INHIBIT_WAIT_S` (120 by default), and the shutdown goes through as soon
  as the program lets go. `INHIBIT_WAIT_S=0` gives up after the first refusal.
- **No room for the swap file**, or no swap area large enough to hold the image.

Both `fast-shutdown` and the greeter's Shut Down report what happened, and the
status is part of the interface: 0 when the kernel hibernated (or, with
`--dry-run`, when it would have), 2 when fast startup refused and a real
poweroff was requested instead, 1 when nothing was done. `greeter-shutdown`
treats 2 as handled, so one click never asks for a shutdown twice.

Encrypted installations are not supported yet: resuming would need the
passphrase in the initramfs. Celestial's installer does not encrypt by default.

## Turning it off

```bash
sudo celestial-fast-startup disable   # every caller does a real poweroff again
sudo celestial-fast-startup enable
```

`disable` leaves the swap file and the resume configuration in place, so it can
be turned back on without provisioning again. To undo the setup completely,
delete `/var/lib/celestial/swap.img`, its `/etc/fstab` line,
`/etc/celestial/resume.conf` and
`/etc/default/grub.d/99-celestial-fast-startup.cfg`, then run
`sudo celestial-initramfs && sudo update-grub`.

## A note on speed

Hibernation writes one RAM-size of memory to disk and reads it back later. On a
fast NVMe machine a cold boot can already be quicker than that round trip, so
treat Fast Startup as a convenience for machines whose boot is dominated by
firmware and driver initialisation, not as a guaranteed speedup.

## For maintainers

The helper is `config/includes.chroot/usr/local/bin/celestial-fast-startup`; its
defaults are in `config/includes.chroot/etc/celestial/fast-startup.conf`. The
build hook `config/hooks/normal/0930-celestial-fast-startup.hook.chroot` asserts
the tools it needs and removes any per-machine resume state from the image, and
`scripts/check-fast-startup.sh` is the gate (source mode without a build,
squashfs mode as the fifth gate in `auto/build`).

A real hibernate/resume cycle needs an installed system, so it is a separate,
slow, opt-in check: `scripts/smoke-fast-startup.sh` installs the ISO into a
virtual disk with an unattended preseed that deliberately leaves out a swap
partition, so `setup` has to create its swap file and the run proves
`resume_offset=` as well as `resume=`. It boots the disk, runs
`celestial-fast-startup status`, `check`, `setup` and `fast-shutdown --dry-run`,
reboots once when the boot that ran `setup` predates the parameters it wrote
(see below), then runs the real `fast-shutdown`, and finally boots the same disk
again. Each cycle asserts that `setup`'s `resume=` and the swap
file's `resume_offset=` reached the boot loader's entry, that `dmesg` shows the
kernel resuming from the image, that SDDM is back, that a non-root session was
logged in before the fast shutdown and none is left after it, and that the
helper's own `check` is READY. The plan printed by `--dry-run` is asserted too,
against the state the guest was in when it ran, down to how it ends: on a bare
machine it plans the provisioning and then a poweroff (that boot cannot
hibernate), on the boot that merely predates the parameters it plans one more
reboot, and on a boot that carries them it plans the hibernation. Its exit status is asserted the same way: 0 when the plan
is the hibernation, 2 when it is the fallback poweroff. A fresh-install run observed both in the guest: 2 on the boot
that ran `setup`, 0 on the boot after its reboot
(`doc/fast-startup-verification/netinst-dryrun-status/`). `--cycles N`
(default 2) repeats the hibernate-and-resume pair on the same disk, each cycle
with its own reports, so a single run proves the cycle is repeatable and not a
one-off. The resume evidence is the `PM: hibernation: hibernation
entry` line from the attempt followed by `hibernation exit` after the restore:
the earlier `Image signature found` lines are printed before the saved memory is
restored, and dmesg is part of that memory, so they do not survive into the
resumed system. The resumed console also comes back with the session that
hibernated instead of a login prompt, and the harness handles both.

On a machine that has never been provisioned, the boot that runs `setup` cannot
itself hibernate: `resume=` and `resume_offset=` reach the kernel through its
command line, and a running kernel cannot change that. `status` says so, and the
harness does what the next power-on does after a user's first `setup` - it
reboots once, confirms `check` is READY on the new boot, and hibernates there.

```bash
make test_fast_startup ISO=iso/celestial-5.3.0-debian-trixie-amd64.iso
./scripts/smoke-fast-startup.sh --stock-iso debian-13-netinst.iso  # plain Debian
./scripts/smoke-fast-startup.sh --celestial-iso celestial-5.3.0.iso  # released image
./scripts/smoke-fast-startup.sh --self-test   # fixtures only, no ISO or QEMU

# every refusal and fallback path, in real guests
./scripts/smoke-fast-startup.sh --stock-iso -k -m 1024 -s 32 --scenario all \
  --live-iso iso/celestial-5.3.0-debian-trixie-amd64.iso debian-13-netinst.iso

# one path at a time, on a disk an earlier run installed (-d skips the install)
./scripts/smoke-fast-startup.sh --stock-iso -d /var/tmp/run/disk.img \
  --scenario inhibitor debian-13-netinst.iso
```

`--scenario NAME` runs one refusal or fallback path in a real guest instead of
the hibernate-and-resume cycle; it can be repeated, comma-separated, or `all`.
Each scenario prepares the installed disk (provisioning it, and rebooting once if
the boot does not carry the `resume=`/`resume_offset=` pair setup recorded - the
`prepstale` scenario leaves a disk with a stale pair so that reboot is proven
rather than assumed), runs the entry point the way its caller does, and boots
again to read back what the machine did:

| scenario | what the guest has to show |
| --- | --- |
| `greeter` | SDDM's `HaltCommand` on a boot that cannot hibernate yet: it refuses, provisions, asks for exactly one poweroff and never for a hibernation; the next boot has no image and `check` is READY |
| `disabled` | `ENABLED=no`: one real poweroff from the greeter's Shut Down, no image, and the next boot's journal shows exactly one shutdown |
| `inhibitor` | a real `systemd-inhibit` holder is named, the helper exits 2, the VM is still up a minute later, and the shutdown goes through once the holder is released |
| `lowspace` | a 256 MiB tmpfs as `SWAPFILE` makes `setup` refuse before it writes; the helper powers off with status 2 |
| `btrfs` | a second virtio disk is formatted btrfs, `setup` creates the swap file on it with `mkswapfile`, records `map-swapfile -r`'s offset and the btrfs UUID, and the next boot resumes from that file |
| `lockdown` | `lockdown=integrity` on the guest command line makes the helper refuse with status 2 and power off; the parameter is removed afterwards and the boot after it is READY again |
| `badoffset` | both recordings of `resume_offset=` are made 4096 pages too high: the kernel finds no image, boots cold to the login screen without hanging, `check` calls the offset stale, `setup` rewrites the right one, and the boot after it is READY |
| `drift` | both recordings are drifted the way a moved swap file leaves them: `check` is NOT READY, `verify-resume` names the drift and rewrites the resume configuration and boot entry, and the next boot hibernates and resumes with the repaired offset |
| `prepstale` | the disk is left with a stale pair in its boot entry: the boot the harness prepares on carries that offset and `setup` repairs the files during it, that boot's `check` is still NOT READY, and the harness boots once more - the new boot carries the real offset and is READY |
| `live` | a guest booted from the live medium refuses with the RAM/zram message, exits 2 and powers off for real |

The scenarios fetch their steps from the harness's own HTTP server instead of
having long commands typed into the serial console: a busy guest's UART has no
flow control and drops characters mid-line, which made the earlier runs flaky.
The console transcript still shows each step's output, and the guest's own
`/root/scen-*.log` is read back on the next boot.

It is not part of `make check` or the live smoke run, prints PASS/FAIL per
expectation, and keeps its preseed, serial logs and disk image with `-k` when
something needs a closer look.

`--stock-iso` runs the same harness against a plain Debian netinst: the helper
and its config come from `config/includes.chroot`, and SDDM is installed from the
mirror inside the target, so both modes make the same login-screen assertion.

`--celestial-iso` runs it against the released Celestial image instead. That
image's own `live-installer` copies the Celestial live filesystem onto the disk,
and the harness then drops this tree's helper, config, SDDM wiring, launcher
entries and sleep hook into the target, because the released image predates the
feature. The result is a hybrid - the 5.0.0 image plus the code under test, not a
sealed Celestial build - so it proves the installer path and the helper against
the image's real kernel and package set, and says nothing about the next image's
own build. It installs without a swap partition on purpose, so `setup` has to
create its swap file and the run proves `resume_offset=` as well as `resume=`.

As of this writing that mode cannot get past phase 1, and the reason is in the
image, not the harness: the published 5.0.0 ISO carries no `.udeb` files and no
`dists/trixie/main/debian-installer/` index, and both of its installer initrds
hold only the core components (no `partman`, no `grub-installer`, no
`live-installer`). Its own text installer, booted with no preseed at all, stops
at the same `[!!] Load installer components from installation media - Failed to
copy file from installation media` dialog. The harness now recognises that
dialog and fails in about two minutes with the step named, instead of waiting
out the install timeout. The evidence is in `doc/fast-startup-verification/`.

## Verified so far

On 2026-12-07 the check was run end to end against a freshly installed stock
Debian 13.8 in QEMU/KVM (1 GiB RAM, 32 GiB disk, kernel 6.12.117) with
`--cycles 2`, installing without a swap partition so `setup` had to create the
swap file. Both cycles hibernated and resumed -- `PM: hibernation: hibernation
entry` in the dmesg of the attempt, `hibernation exit` in the dmesg of the
restored system -- `setup`'s `resume=` and the swap file's `resume_offset=`
reached the boot loader entry and the booted command line, SDDM was `active`
again, a non-root session was logged in before the fast shutdown and none was
left after the resume, and the helper's own `check` was READY. Twenty-one assertions,
no failures and no skipped check. The hardware requirements for a real test are
just KVM; the full transcripts and a verdict summary are in
`doc/fast-startup-verification/`.

The refusal and fallback paths are proven twice. `scripts/prove-fast-startup.sh`
exercises them as shipped in a bubblewrap sandbox where systemctl, loginctl,
systemd-inhibit and the boot-configuration tools are stubs - live refusal, the
`ENABLED=no` fallback for both entry points, a held inhibitor, the low-space
refusal and the idempotent second `setup`, the enable/disable round-trip, and the
`--dry-run` plan in each of those states - which is a fast check of the control
flow. `./scripts/smoke-fast-startup.sh --scenario all` then runs the same paths in
real QEMU guests, a freshly installed Debian 13.8 for the installed-system cases
and the Celestial 5.0.0 live medium for the live one, and asserts what the
machine did: the greeter's first click provisions and powers off with no image,
one `ENABLED=no` click is one real poweroff, a real `systemd-inhibit` holder is
named with the VM still up a minute later and the shutdown landing once it lets
go, a tmpfs-backed `SWAPFILE` is refused before it is written, a swap file on a
second btrfs disk is created with `mkswapfile`, recorded with `map-swapfile -r`
and resumes the kernel, `lockdown=integrity` makes the helper refuse and the boot
after the cleanup is clean, a deliberately wrong `resume_offset=` is a clean cold
boot (`PM: Image not found (code -22)`, a login screen, no hang) that `check`
calls stale, a drifted offset is repaired by `verify-resume` and the next boot
resumes from it, a boot that carries a stale pair is replaced by one more boot
that is READY, and the live medium refuses and powers off for real. That is ten
scenarios and 113 assertions, all green in one run.

The wrong-offset run also pins down the one thing a repair cannot do: the running
kernel keeps the command line it booted with. With a bad offset the boot is cold
whatever the files say; after `setup` (or `verify-resume`) rewrites them, logind
still answers `CanHibernate=na` until the machine has booted again. `check`
reports that honestly as NOT READY, and the harness proves the next boot is
READY and that it resumes.
Logind's reaction is the finding there: while a blocking shutdown inhibitor is
held it *denies* a poweroff (`Call to PowerOff failed: Access denied`) instead of
queueing it, so `fast-shutdown` keeps asking for up to `INHIBIT_WAIT_S` (120 s).
The evidence is in `doc/fast-startup-verification/scenario-runs/`.

What that run does **not** prove:

- the Celestial ISO's own phase 1. The published 5.0.0 image cannot install
  itself: its medium carries no `.udeb` files and both of its installer initrds
  hold only the core components, so d-i stops at `Load installer components from
  installation media` (its own text installer, with no preseed, stops there too).
  The stock netinst went through the same harness, preseed and helper instead;
  the evidence is in `doc/fast-startup-verification/`;
- anything outside an x86_64 KVM guest: no EFI/secure boot, no encrypted root
  (the initramfs carries no passphrase hook), no real hardware, and no claim
  about boot time on a physical disk. The swap file was proven on ext4 and on
  btrfs, and the live refusal on the live medium. The non-root session the fast
  shutdown ended in the run was SDDM's greeter; a logged-in desktop user is
  handled by the same `loginctl terminate-user` call but was not available in
  that guest.
