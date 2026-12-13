# Fast Startup: end-to-end verification run

Evidence from `scripts/smoke-fast-startup.sh` (opt-in; not part of `make check`
or `scripts/smoke-harness.sh`). Everything below comes from the files in this
directory.

## What was run

Four invocations: three of the hibernate-and-resume mode - two on one disk
lineage, then a fresh install after the helper split "hibernated" from "refused
and powered off" - and one `--scenario all` suite that puts the same helper into
real guests and asserts every refusal and fallback path (see "Refusal and
fallback runs (real guests)" and `scenario-runs/`). The suite was run again on
2026-12-08, after the `badoffset`, `drift` and `prepstale` scenarios were added;
that run is the one archived in `scenario-runs/`.

```
# 1. install the guest and provision fast startup in it
./scripts/smoke-fast-startup.sh --stock-iso -m 1024 -s 32 --cycles 2 \
    -k /var/tmp/cfs-iso/debian-13.8.0-netinst.iso

# 2. the archived transcript: the same mode, two hibernate/resume cycles on the
#    disk invocation 1 installed (-d reuses it and skips phase 1)
./scripts/smoke-fast-startup.sh --stock-iso -d /var/tmp/celestial-faststartup.9nmVW9/disk.img \
    -m 1024 --cycles 2 -k /var/tmp/cfs-iso/debian-13.8.0-netinst.iso

# 3. a fresh install, one cycle, to assert the --dry-run exit status in the
#    guest: 2 on the provisioning boot, 0 after its reboot (see
#    "The --dry-run exit status, in the guest" and netinst-dryrun-status/)
./scripts/smoke-fast-startup.sh --stock-iso -m 1024 -s 32 --cycles 1 \
    -k /var/tmp/cfs-iso/debian-13.8.0-netinst.iso

# 4. every refusal and fallback path, in real guests: greeter, disabled,
#    inhibitor, lowspace, btrfs, lockdown, badoffset, drift, prepstale and the
#    live medium (scenario-runs/)
./scripts/smoke-fast-startup.sh --stock-iso -k -m 1024 -s 32 --scenario all \
    --live-iso /var/tmp/cfs-iso/celestial-5.0.0-debian-trixie-amd64.iso \
    /var/tmp/cfs-iso/debian-13.8.0-netinst.iso
```

* Date: 2026-12-07 (UTC) for invocations 1-3, 2026-12-08 for the archived suite;
  host: CachyOS with working KVM (`-enable-kvm`).
* ISO: `debian-13.8.0-amd64-netinst.iso` (758 MiB). No Celestial ISO can
  *install* on this host - see "The published 5.0.0 image cannot install" below;
  its live medium is booted as-is by the `live` scenario.
* Guest: 1024 MiB RAM (`MemTotal` 968 MiB), 32 GiB virtio disk, kernel
  `6.12.117+deb13-amd64`, root filesystem ext4 `UUID=60adef9d-0ecd-41f5-a881-76447d0c3398`.
* The helper and its config are this working tree's, served to the target by the
  harness; the preseed in `preseed.cfg` is the one that ran.

### The provisioning boot (`provisioning-report.txt`)

The recipe deliberately installs **without a swap partition**, so `setup` has to
provision one. On the first boot of the installed system:

```
pre_swap=0
pre_resume=none
== dry-run before setup ==
celestial-fast-startup: would run 'celestial-fast-startup setup' (CanHibernate=na, resume configuration missing)
== dry-run before setup ==
celestial-fast-startup: would run 'celestial-fast-startup setup' (CanHibernate=na, resume configuration missing)
celestial-fast-startup: would power off after setup: this boot predates the resume= it writes, and only the next boot can hibernate
dryrun_rc=0
== setup ==
celestial-fast-startup: creating a 1224 MiB swap file at /var/lib/celestial/swap.img
celestial-fast-startup: regenerating the initramfs (it carries the resume hook)
fstab_swap=/var/lib/celestial/swap.img none swap sw,pri=-2 0 0
grub_resume=UUID=60adef9d-0ecd-41f5-a881-76447d0c3398
grub_offset=165888
== dry-run after setup ==
celestial-fast-startup: would need one reboot first: this boot predates the configured resume=, and only the next boot can hibernate
dryrun2_rc=0
check_rc=1
```

`check_rc=1` there is correct, not a defect: `resume=`/`resume_offset=` reach the
kernel on its command line, and a running kernel cannot change that, so the boot
that provisions cannot itself hibernate - which is also what `--dry-run` says
there, "would power off after setup", rather than promising a hibernation it
cannot deliver. (`dryrun_rc=0` in this transcript predates the helper's split of
"hibernated" from "refused and powered off": the same plan now reports 2 -
observed in the guest, `dryrun_rc=2` in
`netinst-dryrun-status/provisioning-report.txt`, and as case `a1` in
`refusal-runs.log`.) The harness reboots once - exactly what a user's next power-on
does after a first `setup` - and the new boot reports
(`provisioning-report-after-reboot.txt`):

```
pre_can=s "yes"
OK: swap file /var/lib/celestial/swap.img can hold a 1224 MiB image
OK: resume configuration is current (UUID=60adef9d-0ecd-41f5-a881-76447d0c3398, offset 165888)
OK: logind reports CanHibernate=yes
READY
check_rc=0
```

## The `--dry-run` exit status, in the guest (`netinst-dryrun-status/`)

The status is part of the helper's interface (0 when the kernel hibernated or,
with `--dry-run`, when it would; 2 when fast startup refused and requested a real
poweroff; 1 when nothing was done), and the harness asserts it as a status, not
as a string. The third invocation above - a fresh install, one cycle, made after
the split - is the guest observation of both halves.

The provisioning boot, whose `/proc/cmdline` has no `resume=` yet
(`netinst-dryrun-status/provisioning-report.txt`):

```
pre_swap=0
pre_resume=none
== dry-run before setup ==
celestial-fast-startup: would run 'celestial-fast-startup setup' (CanHibernate=na, resume configuration missing)
celestial-fast-startup: would power off after setup: this boot predates the resume= it writes, and only the next boot can hibernate
dryrun_rc=2
== dry-run after setup ==
celestial-fast-startup: would need one reboot first: this boot predates the configured resume=, and only the next boot can hibernate
dryrun2_rc=2
check_rc=1
```

The same disk after its one reboot, now booting with
`resume=UUID=fff3fd02-4956-4b3d-80d7-b1568b370814 resume_offset=178176`
(`netinst-dryrun-status/provisioning-report-after-reboot.txt`):

```
pre_swap=1
pre_can=s "yes"
pre_resume=UUID=fff3fd02-4956-4b3d-80d7-b1568b370814
== dry-run before setup ==
celestial-fast-startup: would log out sddm
celestial-fast-startup: would hibernate now (resume target UUID=fff3fd02-4956-4b3d-80d7-b1568b370814, resume_offset=178176)
dryrun_rc=0
== dry-run after setup ==
celestial-fast-startup: would log out sddm
celestial-fast-startup: would hibernate now (resume target UUID=fff3fd02-4956-4b3d-80d7-b1568b370814, resume_offset=178176)
dryrun2_rc=0
check_rc=0
```

So the plan and the status agree on both boots, and the 2s come from the helper's
own `exit` in a real guest, not from the bubblewrap sandbox: the same plan printed
on the provisioning boot is 2 there and the hibernation plan on the rebooted boot
is 0. The run then hibernated and resumed the same disk
(`netinst-dryrun-status/verify-report.txt`: `hibernation entry` in the attempt's
dmesg, `hibernation exit` in the restored one, SDDM `active`, only root sessions),
and its log (`netinst-dryrun-status/run.log`) ends with ten `PASS` lines and
`fast-startup: OK (1 cycle(s) hibernated and resumed)`, exit 0.

## Result

`run.log` ends with these 22 lines (21 `PASS`, then the verdict) and the harness exited 0 (`harness_rc=0`):

```
PASS  cycle 1: --dry-run planned provisioning and a poweroff on the boot that cannot hibernate yet
PASS  cycle 1: status, check and setup all succeeded in the guest
PASS  cycle 1: --dry-run planned 'would hibernate now', then 'would hibernate now', before setup
PASS  cycle 1: a non-root session is logged in before the fast shutdown
PASS  cycle 1: the helper's swap file is in /etc/fstab
PASS  cycle 1: the swap file's resume_offset= reached the boot loader's entry
PASS  cycle 1: setup wrote the resume= into the boot loader's entry
PASS  cycle 1: the kernel resumed from the hibernation image
PASS  cycle 1: the login screen is up after the resume
PASS  cycle 1: no non-root session is left after the resume
PASS  cycle 2: status, check and setup all succeeded in the guest
PASS  cycle 2: --dry-run planned 'would hibernate now', then 'would hibernate now', before setup
PASS  cycle 2: a non-root session is logged in before the fast shutdown
PASS  cycle 2: the helper's swap file is in /etc/fstab
PASS  cycle 2: the swap file's resume_offset= reached the boot loader's entry
PASS  cycle 2: setup wrote the resume= into the boot loader's entry
PASS  cycle 2: the kernel resumed from the hibernation image
PASS  cycle 2: the login screen is up after the resume
PASS  cycle 2: no non-root session is left after the resume
PASS  cycle 2: the resumed kernel's own cmdline carries the resume target
PASS  cycle 2: the resumed kernel's cmdline carries the swap file's resume_offset=
fast-startup: OK (2 cycle(s) hibernated and resumed)
```

No `FAIL`, and the harness has no skipped-check path. Both cycles hibernated from
the installed system and the next power-on resumed the saved image. The verdict
is the strict pair the kernel prints itself - `PM: hibernation: hibernation entry`
from the attempt, then `hibernation exit` after the restore:

| cycle | hibernation entry (attempt) | hibernation exit (restored) | SDDM after resume   |
|-------|-----------------------------|-----------------------------|---------------------|
| 1     | `[  127.451683]`            | `[18446744018.100322]`      | `active`, `enabled` |
| 2     | `[   47.499830]`            | `[    4.090129]`            | `active`, `enabled` |

(`phase3-1.txt` and `phase3-2.txt`, line 2 of each; the two lines are identical.)
Cycle 1's exit timestamp is the resumed
kernel's clock wrapping around (the image restores it after the counter has
already advanced), which is why the harness asserts the line itself and not the
number. Both resume boots report the swap file's location on their own command
line:

```
BOOT_IMAGE=/vmlinuz-6.12.117+deb13-amd64 root=UUID=60adef9d-0ecd-41f5-a881-76447d0c3398 ro console=ttyS0,115200 quiet resume=UUID=60adef9d-0ecd-41f5-a881-76447d0c3398 resume_offset=165888
```

The logout is visible in the session dumps. Before the fast shutdown the guest
had a non-root session (SDDM's greeter, uid 101) plus root's console sessions
(`phase2-1.txt`):

```
1 101 sddm seat0 692 greeter       tty2  no -
2   0 root -     656 user-early    ttyS0 no -
3 101 sddm -     706 manager-early -     no -
4   0 root -     705 manager-early -     no -
```

and after the resume only the root sessions are left (`phase3-1.txt`):

```
3 0 root - 660 user-early    ttyS0 no -
4 0 root - 752 manager-early -     no -
```

The helper's own account of the attempt is in the same report's
`== attempt log ==`:

```
celestial-fast-startup: logging out: sddm
celestial-fast-startup: hibernating; the next power-on resumes the kernel and shows the login screen
```


## Refusal and fallback runs (stubbed systemd)

The hibernation above ran in a real guest. The refusal and fallback paths - the
live medium, `ENABLED=no`, a held inhibitor, no disk space - are the ones a guest
cannot easily be put into, so they are exercised as shipped by
`scripts/prove-fast-startup.sh`: the helper from this tree, running in a
bubblewrap user namespace, with systemctl, loginctl, systemd-inhibit, swapon,
blkid, findmnt, update-grub and update-initramfs replaced by stubs. Real in those
runs: the helper itself, its configuration parsing, `/proc/meminfo`,
`/proc/swaps` (an empty table), the filesystem holding the test swap file,
`fallocate`, `mkswap`, `swaplabel`, `filefrag`, `stat` and `df`. Nothing on the
testing machine was powered off, logged out or reconfigured. The full transcript
with every command, message, stubbed call and exit status is `refusal-runs.log`
(15 cases, 0 failed assertions).

| requirement | case | what the transcript shows | status |
|---|---|---|---|
| live medium, `--dry-run` | `a1` | "fast startup needs an installed system: this session runs from RAM and its swap is zram, which cannot hold a hibernation image", then "would do a normal poweroff"; no `systemctl` call | 2 |
| live medium, real run | `a2` | the same refusal, then "doing a normal poweroff instead" and one `systemctl poweroff`; no `hibernate` | 2 |
| `ENABLED=no`, greeter | `b1` | "fast startup is disabled in /etc/celestial/fast-startup.conf...", one `systemctl poweroff`, no `hibernate` | 0 |
| `ENABLED=no`, `fast-shutdown` | `b2` | the same refusal and one `systemctl poweroff`, no `hibernate` | 2 |
| a held inhibitor | `c1` | "fast startup refused: a program holds a blocking shutdown inhibitor:" and the holder line (`user 1000 user 1234 backup shutdown:sleep Backup_in_progress block`), then "doing a normal poweroff instead (systemd enforces the inhibitor on it)" and one `systemctl poweroff` | 2 |
| low disk space | `d1` | "not enough space on /tmp/celestial-fast-startup-small for a 4041 MiB swap file (plus 5% headroom); 1077 MiB free" - refused before writing; no swap file left behind | 1 |
| second `setup` | `d2` | "reusing the existing swap file /var/lib/celestial/swap.img"; the file's sha256 is identical before and after | 0 |
| enable / disable | `e1`, `e3` | the conf diff is exactly the `ENABLED=` line; `e2` (enabled) hibernates, `b1` (disabled) powers off | 0 |
| `--dry-run` plan | `f1` | "would log out user", then "would hibernate now (resume target UUID=11111111-2222-3333-4444-555555555555, resume_offset=153885952)"; `loginctl list-sessions` only, no `terminate-user` | 0 |
| drifted resume offset | `g1`-`g3` | `check` says "resume configuration is missing or stale"; `verify-resume` says "resume configuration is stale (recorded ... offset ...; now ... offset ...); refreshing it" and rewrites the conf and the boot entry to the file's real offset; `check` is "resume configuration is current" again | 1, 1, 0 |

Quoted values are the ones this transcript records (the resume offset is the
swap file's first extent, so it changes with the file's allocation).

The proof was also mutation-tested: with the helper changed to return 0 from the
refusal paths, the run reports `FAILED a1`, `FAILED a2`, `FAILED c1` and
`FAILED b2` (`exit 0, expected 2`: 4 failed assertions, exit 1); with the dry-run
plan words changed it reports `FAILED f1: the plan does not name the resume target
and offset` (1 failed assertion, exit 1). Both are in
`refusal-runs-mutations.log`, followed by the restored helper's sha256 (identical
before and after) and the green `refusal-runs.log`.

The status column is the helper's own contract: 0 = the kernel hibernated (or,
with `--dry-run`, would have), 2 = fast startup refused and a real poweroff was
requested instead, 1 = nothing was done. `greeter-shutdown` treats 2 as handled,
so the greeter's one click never asks for a shutdown twice. What these runs do
**not** prove is the guest side of those paths: logind, systemd, SDDM and the
kernel are stubs here, and the exact wording of systemd's reaction to an
inhibitor is not exercised - the helper's request for a poweroff is. The guest
side of all seven paths is proven in the next section.

## Refusal and fallback runs (real guests)

The sandbox above proves the helper's control flow. The paths it only simulates
are proven for real by `--scenario all`, one invocation against QEMU guests: a
freshly installed stock Debian 13.8 for the installed-system cases and the
Celestial 5.0.0 live medium for the live one.

```bash
./scripts/smoke-fast-startup.sh --stock-iso -k -m 1024 -s 32 --scenario all \
    --live-iso /var/tmp/cfs-iso/celestial-5.0.0-debian-trixie-amd64.iso \
    /var/tmp/cfs-iso/debian-13.8.0-netinst.iso
```

Result: `fast-startup: OK (10 scenario(s) run in real guests)`, 113 `PASS`, 0
`FAIL`, exit 0 (`scenario-runs/run.log`; the 2026-12-08 run, a fresh install,
root ext4 `UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37`, swap file
`resume_offset=106496`). `--scenario NAME` (repeatable, comma-separated, or
`all`) prepares the installed disk - provisioning it, and rebooting once when the
boot does not carry the `resume=`/`resume_offset=` that `setup` wrote, or carries
a stale pair - runs the entry point the way its caller does, and boots again to
read back what the machine did. Each step is fetched from the
harness's HTTP server and run from `/tmp` instead of being typed into the
console: the guest's UART has no flow control and drops characters when the box
is busy. Each step also tees its output to `/root/scen-*.log`, which the next
boot reads back, because a step that powers the machine off can lose its last
lines on the serial console.

| scenario | assertions | what the guest showed |
|---|---|---|
| `greeter` | 8 | first boot after the install: SDDM's `HaltCommand` provisions, refuses, asks for one poweroff, the VM powers off, and the next boot has no image and is READY |
| `disabled` | 10 | `ENABLED=no`: one real poweroff, no image, one `Shutting down.` in the previous boot's journal, enabled again afterwards |
| `inhibitor` | 11 | a real `systemd-inhibit` block holder is named, logind denies the poweroff, the VM is still up 60 s later, then the shutdown lands once the holder exits |
| `lowspace` | 8 | `SWAPFILE` on a 256 MiB tmpfs: refused before writing, exit 2, real poweroff |
| `btrfs` | 14 | swap file on a second virtio btrfs disk via `btrfs filesystem mkswapfile` + `btrfs inspect-internal map-swapfile -r`, hibernated and resumed from it, then the disk restored and rebooted clean |
| `lockdown` | 11 | `lockdown=integrity`: refusal, exit 2, real poweroff; after the cleanup `[none]` and `check_rc=0` |
| `badoffset` | 19 | both recordings of `resume_offset=` 4096 pages too high: `PM: Image not found (code -22)`, a cold boot to a login screen in 69 s (no hang), `check` NOT READY, `setup` repairs the files, and the boot after the repair is READY |
| `drift` | 14 | both recordings drifted: `check` NOT READY, `verify-resume` names the drift (`recorded ... offset 110592; now ... offset 106496; refreshing it`), rewrites the configuration and boot entry, and the next boot hibernates and resumes with the repaired offset |
| `prepstale` | 12 | the disk left with a stale pair in its boot entry: prep's own boot carries the stale offset and `setup` repairs the files during it, that boot's `check` is still NOT READY, and prep boots once more instead of failing - the new boot carries the real offset and is READY |
| `live` | 6 | Celestial 5.0.0 booted live: RAM/zram refusal, exit 2, real ACPI poweroff |

The decisive lines per scenario, with the file each one comes from, are in
`scenario-runs/VERDICT.md`. Two findings came out of the guest runs and changed
the helper: logind *denies* a poweroff under a blocking shutdown inhibitor
(`Call to PowerOff failed: Access denied`) instead of queueing it, so
`fast-shutdown` now re-asks every 15 s for up to `INHIBIT_WAIT_S` (120 s); and
`setup` chose the swap file's layout from the root filesystem's type, so a swap
file on a separate btrfs mount was created with `fallocate` and `swapon` failed
with `Invalid argument` - it now asks the filesystem that holds the file and uses
`mkswapfile` for btrfs. The two offset scenarios added later produced a third
finding, and no helper change: a boot whose `resume_offset=` is wrong is a clean
cold boot (the kernel prints `PM: Image not found (code -22)` and carries on to
the login screen), and repairing the files does not make that boot able to
hibernate - the running kernel keeps the command line it booted with, so `check`
stays NOT READY until the next boot, which is what the scenario asserts and
proves by rebooting. `prepstale` proves the harness's side of the same fact: when
`scen_prep` finds the boot it made on a stale pair, it boots once more instead of
failing, so that branch is exercised and not assumed.

## Why `resume=` is on the booted command line

`setup` writes `resume=` and `resume_offset=` as a drop-in
(`/etc/default/grub.d/99-celestial-fast-startup.cfg`) and runs `update-grub`. That
alone proved unreliable: on this guest a regenerated entry kept the stock command
line and the kernel booted without `resume=`, so the image would never be found
and logind answered `CanHibernate=na`. `setup` therefore no longer trusts the
drop-in: after `update-grub` it checks the generated entry for the exact pair and,
if it is missing, appends the parameters to `/etc/default/grub` (the file
`update-grub` provably reads) and regenerates again, failing loudly if the entry
still lacks them. The two `PASS ... reached the boot loader's entry` lines above
assert the result, and the resume boots show the parameters on `/proc/cmdline`.

The plan printed by `--dry-run` is asserted against the machine's actual state,
down to how it ends, because the ending depends on the boot and not on the disk:
`resume=`/`resume_offset=` reach the kernel on its command line, and a running
kernel cannot change that. So on a bare machine the plan is "run setup, then
power off" (that boot cannot hibernate), on a boot that is provisioned but
predates the parameters it is "one reboot first", and on a boot that carries
them it is the hibernation itself. Each of those endings is a separate assert,
together with the helper's status for it (0 for the hibernation, 2 for a
fallback): "run setup, then power off" and "one reboot first" on the provisioning
boot, the hibernation on the boots that can hibernate.

## SDDM

An earlier run failed here: inside the installed target `apt-get update` returned
100 because d-i leaves the netinst medium as an apt source (`deb cdrom:[Debian
GNU/Linux 13.8.0 ...]/ trixie ...`) and the CD is gone after the reboot, and
dhcpcd can leave `/etc/resolv.conf` without a nameserver. The harness drops that
source and ensures a nameserver before updating (the `stock-setup.sh` heredoc in
`scripts/smoke-fast-startup.sh`). `sddm-install.log` shows the result: `Setting up
sddm (0.21.0+git20250502.4fe234b-2) ...` and `systemd-sysv-install enable sddm`.
Both resume reports show the service `active` and `enabled` after the resume, so
the assertion passes on its own merits, with no "not applicable" branch.

## The published 5.0.0 image cannot install

`--celestial-iso` exists for exactly this run, but the released image stops inside
**its own** installer:

```
./scripts/smoke-fast-startup.sh --celestial-iso -m 2048 -s 32 --cycles 1 \
    -k /var/tmp/cfs-iso/celestial-5.0.0-debian-trixie-amd64.iso
fast-startup: ISO /var/tmp/cfs-iso/celestial-5.0.0-debian-trixie-amd64.iso (4.5G), 2048 MiB RAM, 32 GiB disk, 1 cycle(s)
fast-startup: phase 1: unattended install into /var/tmp/celestial-faststartup.wI0VrH/disk.img (this takes many minutes)
fast-startup: the installer stopped at a step it cannot complete (medium or preseed problem):
  Failed to copy file from installation media
fast-startup: its serial log is /var/tmp/celestial-faststartup.wI0VrH/install.log
fast-startup: the install phase failed (see /var/tmp/celestial-faststartup.wI0VrH/install.log)
fast-startup: work directory kept: /var/tmp/celestial-faststartup.wI0VrH
harness_rc=1
```

d-i stops on the dialog `[!!] Load installer components from installation media`
("There was a problem reading data. Please make sure you have inserted the right
medium..."), and the helper's own message `Failed to copy file from installation
media` is what the harness detects. Both are in the transcript archived here:
`celestial-iso-attempt.log` (the harness output, exit 1 as soon as the installer
stopped) and `celestial-install.log` (the guest's serial console). The medium,
not the harness, is at fault:

| what was checked | result |
|---|---|
| ISO identity | 4,742,406,144 bytes, md5 `b032c49497c76047c72e841794e853d6`, matches the archive.org metadata |
| `.udeb` files on the ISO | **0** |
| `dists/trixie/main/` on the ISO | `binary-amd64/Packages(.gz)` and `Release` only - no `debian-installer/` index and no installer packages |
| `install/initrd.gz` (text installer) | unpacks to a 50 MiB d-i tree whose components are only alsa, brltty, console-setup, debconf, localechooser, misc, readline, rootskel, save-logs, screen, terminfo - **no `partman`, no `grub-installer`, no `live-installer`** |
| `install/gtk/initrd.gz` | same picture: 135 MiB unpacked, 0 udebs, no such components |
| control: the image's own text-installer entry booted with **no preseed at all** (`auto=true priority=critical console=ttyS0,115200`) | the **same** dialog |

So d-i has nothing to partition with, nothing to install GRUB with and no
`live-installer` to copy the Celestial filesystem: the image cannot install
itself, by any route this harness could drive. Repairing it means putting the
installer components back into the medium (`dists/trixie/main/debian-installer/`
plus the udebs under `pool/`), i.e. a rebuilt ISO - and this host has no
`xorriso`, `genisoimage` or `mkisofs` and no root, so it cannot re-emit the image.

The harness now recognises that dialog and fails in about two minutes with the
step named, instead of waiting out the one-hour install timeout (the install
phase watches the serial log for `Failed to copy file from installation media`
and `Installation step failed`).

**Hybrid-image caveat.** The Celestial mode was built to install the published
5.0.0 image with its own `live-installer` and then drop *this working tree's*
helper, config, SDDM wiring, launcher entries and sleep hook into the target. A
run of that mode would therefore be a hybrid - the published image plus the code
under test - and never a sealed Celestial build. Because the image's installer is
broken (above), that hybrid never ran here: **the green run recorded in this
directory is the stock-netinst mode, which exercises the same helper, preseed
injection and every assertion, but on Debian's live-installer rather than
Celestial's.** `--celestial-iso` stays in the harness for the next correctly
built image.

## Not proven

* **The Celestial image's own installer, and therefore any Celestial-guest run.**
  Blocked by the medium itself, with the evidence above; no substitute claim is
  made.
* **Nothing on the refusal and fallback paths.** They ran in real guests
  (`scenario-runs/`); what stays unproven there is what the guests could not
  provide: no EFI/secure boot (lockdown was forced with `lockdown=integrity`, not
  by a signed-boot chain), no encrypted root, and no logged-in desktop user.
* **A human desktop session.** The non-root session the fast shutdown ended here
  is SDDM's greeter (uid 101). In this guest `su`, `login -f` and an autologin
  `agetty` on a second serial all ran without registering a logind session for
  the test user, so a logged-in Plasma user was not available; the helper's
  `loginctl terminate-user` call is the same for any user, but that specific case
  is untested.
* **A physically moved swap file.** `drift` simulates the drift a moved or
  re-created swap file leaves by rewriting both recorded offsets, not by moving
  the file on disk; `badoffset` drives a genuinely wrong offset through the boot
  loader, but on this legacy-BIOS guest only (no EFI/secure boot).
* **One host, one platform.** x86_64 KVM guest, virtio disks, swap files on ext4
  and (in `btrfs`) on btrfs, no real hardware, no suspend-to-RAM. Timings are
  QEMU numbers and say nothing about a physical machine's boot time.
* **Not committed.** The working tree is left uncommitted, as asked.

## Files

| file | what it is |
|------|------------|
| `run.log` | full harness output of the archived run: every `say`, `PASS`/`FAIL`, and the exit status |
| `provisioning-report.txt` | first boot of the installed system: the dry-run plan, `setup` creating the swap file, `/etc/fstab`, GRUB entry, `check` |
| `provisioning-report-after-reboot.txt` | the same machine after the one reboot: `CanHibernate=yes`, `READY`, `check_rc=0` |
| `phase2-1.txt`, `phase2-2.txt` | hibernate-boot reports: `setup`, resume config, GRUB entry, `grub_resume=`, `grub_offset=`, `check`, sessions |
| `phase3-1.txt`, `phase3-2.txt` | resume-boot reports: `/proc/cmdline`, dmesg resume lines, SDDM, sessions |
| `console1a.log`, `console1a2.log`, `console1hib.log`, `console1b.log`, `console2a.log`, `console2hib.log`, `console2b.log` | serial transcripts: diagnostics, the fast shutdown, and the resume boot of each cycle |
| `sddm-install.log` | guest-side `apt-get update`/`install sddm xserver-xorg xinit` + `systemctl enable sddm` |
| `install.log` | d-i install transcript (preseeded, no swap partition) |
| `celestial-iso-attempt.log` | the `--celestial-iso` run: harness output, including the install step it stops at (exit 1) |
| `celestial-install.log` | that run's guest serial console: the `[!!] Load installer components from installation media` dialog |
| `preseed.cfg` | the preseed this mode generates (`--print-preseed --stock-iso`) |
| `refusal-runs.log` | `scripts/prove-fast-startup.sh` output: the live, disabled, inhibitor, low-space, idempotency, enable/disable, dry-run and drifted-offset (`verify-resume` repair) cases, each with its exit status and stubbed calls |
| `refusal-runs-mutations.log` | the same proof against two deliberately broken copies of the helper (wrong refusal status, wrong plan wording): both runs go red with the failed assertions recorded |
| `netinst-dryrun-status/run.log` | harness output of the fresh one-cycle run that asserts the `--dry-run` exit status: ten `PASS` lines and `fast-startup: OK (1 cycle(s) hibernated and resumed)`, exit 0 |
| `netinst-dryrun-status/provisioning-report.txt` | that run's provisioning boot: `dryrun_rc=2`, `dryrun2_rc=2`, `check_rc=1`, and the swap file `setup` created |
| `netinst-dryrun-status/provisioning-report-after-reboot.txt` | the same machine after the reboot: `resume=`/`resume_offset=178176` on `/proc/cmdline`, `dryrun_rc=0`, `dryrun2_rc=0`, `check_rc=0` |
| `netinst-dryrun-status/verify-report.txt` | its resume boot: the resume pair on the cmdline, `hibernation entry`/`hibernation exit`, SDDM `active`, only root sessions left |
| `netinst-dryrun-status/hibernate-report.txt`, `netinst-dryrun-status/console1hib.log` | the fast shutdown step's own acknowledgement (`ok`) and its serial transcript |
| `scenario-runs/run.log` | the `--scenario all` suite: every scenario's `say`, `PASS`/`FAIL`, `fast-startup: OK (10 scenario(s) run in real guests)` and the exit status |
| `scenario-runs/VERDICT.md` | per scenario: the assertions, the decisive guest lines and the file each one comes from |
| `scenario-runs/scen-*.txt` | per-boot guest reports: preparation, btrfs setup/post/restore/clean, lockdown parameter and post boots, the `badoffset` parameter/wrong-offset/restored boots, the `drift` drift/repair, post-repair and resume boots, the `prepstale` dirtying boot and the two boots prep made (`scen-prep-prepstale.txt` with the stale pair, `scen-prep-prepstale-b.txt` after its reboot), and the verify boot of each scenario (which carries the previous boot's `scen-*.log` and journal) |
| `scenario-runs/scen-drift-hib` | the marker the hibernating boot in `drift` uploads; its output (`/root/fast-startup.log`, `console-drift-hib.log`) is on the guest and in the transcript |
| `scenario-runs/console-greeter-act.log`, `console-inhibitor-act.log`, `console-lockdown-act.log`, `console-live-act.log`, `console-btrfs-setup.log`, `console-btrfs-act.log` | the serial transcripts of the decisive steps: the greeter's first click, the held inhibitor, the lockdown refusal, the live-medium refusal, and the btrfs setup and fast shutdown |
| `netinst-dryrun-status/install.log` | that run's d-i transcript: a fresh preseeded install with no swap partition, so the provisioning boot starts at `pre_swap=0` |

To reproduce on a host with KVM:

```
./scripts/smoke-fast-startup.sh --stock-iso -m 1024 -s 32 --cycles 2 \
    -k /var/tmp/cfs-iso/debian-13.8.0-netinst.iso
```

Add `--self-test` for the preseed/step fixtures only, no ISO or QEMU. Keep the
work directory (`-k`) to inspect the disk image, and give the harness a filesystem
with room for it: it needs ~3 GiB per run, and a full `/tmp` makes the harness's
own log come out empty.
