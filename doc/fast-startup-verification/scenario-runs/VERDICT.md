# Fast Startup: refusal and fallback scenarios in real guests

One invocation runs every refusal and fallback path of Celestial Fast Startup in
QEMU guests:

```bash
./scripts/smoke-fast-startup.sh --stock-iso -k -m 1024 -s 32 --scenario all \
  --live-iso iso/celestial-5.0.0-debian-trixie-amd64.iso debian-13.8.0-netinst.iso
```

Result: `fast-startup: OK (10 scenario(s) run in real guests)`, 113 `PASS`, 0
`FAIL`, exit 0 (`run.log`). Guest: a stock Debian 13.8 install (kernel
6.12.117+deb13-amd64, root ext4 `UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37`,
helper swap file `resume_offset=106496`), 1024 MiB RAM, 32 GiB virtio disk, KVM;
the live case boots the Celestial 5.0.0 medium with the same kernel and initrd
the medium's own boot entry uses.

Each scenario prepares the installed disk (provisioning it, and rebooting once
when the boot does not carry the `resume=`/`resume_offset=` that `setup` wrote,
or carries a stale pair), runs the real entry point the way its caller does, and
boots again to read back what the machine did. The steps are fetched from the
harness's HTTP server and executed from `/tmp` rather than typed into the
console - the guest's UART has no flow control and drops characters while the
box is still busy - and each step tees its output to `/root/scen-*.log`, which
the next boot reads back, because a step that powers the machine off can lose
its last lines on the serial console.

| scenario | assertions | what the guest showed |
|---|---|---|
| `greeter` | 8 | first boot after the install: SDDM's `HaltCommand` provisions, refuses, asks for one poweroff, VM powers off, next boot has no image and is READY |
| `disabled` | 10 | `ENABLED=no`: one real poweroff, no image, one shutdown in the journal, enabled again afterwards |
| `inhibitor` | 11 | a real `systemd-inhibit` block holder is named, logind denies the poweroff, the VM stays up 60 s, then the shutdown lands |
| `lowspace` | 8 | `SWAPFILE` on a 256 MiB tmpfs: refused before writing, exit 2, real poweroff |
| `btrfs` | 14 | swap file on a second virtio btrfs disk via `mkswapfile` + `map-swapfile -r`, hibernated and resumed from it, then the disk restored |
| `lockdown` | 11 | `lockdown=integrity`: refusal, exit 2, real poweroff; after cleanup `[none]` and READY |
| `badoffset` | 19 | both recordings of `resume_offset=` made 4096 pages too high: the kernel finds no image, boots cold in 69 s to a login screen, `check` calls the offset stale, `setup` repairs the files, and the boot after it is READY again |
| `drift` | 14 | both recordings drifted: `check` is NOT READY, `verify-resume` names the drift and rewrites the configuration and boot entry, and the next boot hibernates and resumes with the repaired offset |
| `prepstale` | 12 | the disk left with a stale pair in its boot entry: prep's own boot carries the stale offset and `setup` repairs the files during it, that boot's `check` is still NOT READY, and prep reboots once into a boot that carries the real offset and is READY |
| `live` | 6 | Celestial 5.0.0 booted live: RAM/zram refusal, exit 2, real ACPI poweroff |

## greeter

`scen-greeter-verify.txt`, `console-greeter-act.log`. This is the state a user's
first click is in: the install left no `resume=` on the boot it is running, so the
dispatcher provisions and then has to power off.

```
celestial-fast-startup: the system is not ready to hibernate yet; provisioning a resume-capable swap area
celestial-fast-startup: hibernation is still not possible (CanHibernate=na); powering off
scenario_rc=0
...
[    2.030374] PM: Image not found (code -22)   # the next boot: no image was written
READY
check_rc=0                                      # and the machine is provisioned now
```

No `hibernating; the next power-on` line, and `hibernation is still not possible`
appears exactly once: one click, one poweroff.

## disabled

`act-disabled.log`, `scen-disabled-verify.txt`. `disable`, then the greeter's
Shut Down, on a machine that could hibernate:

```
celestial-fast-startup: fast startup is disabled in /etc/celestial/fast-startup.conf; 'celestial-fast-startup enable' turns it back on
celestial-fast-startup: doing a normal poweroff instead
scenario_rc=0
...
Shutting down.                      # exactly one, from journalctl -b -1
[    2.092160] PM: Image not found (code -22)      # no hibernation image
ENABLED=yes                         # cleaned up for the next scenario
```

## inhibitor

`scen-inhibitor-verify.txt`, `console-inhibitor-act.log`. A real
`systemd-inhibit --what=shutdown --who=celestial-test --why=Backup_in_progress`
holder, started in the guest:

```
  celestial-test 0 root 980 systemd-inhibit shutdown Backup_in_progress block
celestial-fast-startup: fast startup refused: a program holds a blocking shutdown inhibitor:
celestial-fast-startup: doing a normal poweroff instead (systemd enforces the inhibitor on it)
Call to PowerOff failed: Access denied
celestial-fast-startup: waiting for the blocking shutdown inhibitor to clear (0s of 120s)
... (15s, 30s, 45s, 60s)
scenario_rc=2
```

The VM was still up after 60 s with the holder alive, and the shutdown went
through once it was released. Logind *denies* a poweroff under a blocking
inhibitor instead of queueing it; that is why `fast-shutdown` re-asks.

## lowspace

`act-lowspace.log`. `SWAPFILE` on a 256 MiB tmpfs:

```
celestial-fast-startup: not enough space on /mnt/small for a 1224 MiB swap file (plus 5% headroom); 256 MiB free
celestial-fast-startup: could not provision hibernation; powering off
scenario_rc=2
```

No swap file was written, and the VM powered off.

## btrfs

`scen-btrfs-setup.txt`, `scen-btrfs-verify.txt`, `scen-btrfs-clean.txt`. A second
virtio disk formatted btrfs, mounted at `/var/lib/celestial`:

```
== uuid ==
8272b82d-9537-4a0b-a287-cb634c7c15ba
create swapfile /var/lib/celestial/swap.img size 1.20GiB (1283457024)
== fstype ==
btrfs
== map-swapfile ==
140544
RESUME=UUID=8272b82d-9537-4a0b-a287-cb634c7c15ba
RESUME_OFFSET=140544
```

The next boot hibernated from it and resumed:

```
[   70.922705] PM: hibernation: hibernation entry
[18446743989.126079] PM: hibernation: hibernation exit
READY
check_rc=0
```

After the restore the installed disk is back on its root swap file
(`resume_offset=106496`) and the boot after it is `READY`.

## lockdown

`act-lockdown.log`, `scen-lockdown-verify.txt`, `scen-lockdown-post.txt`.
`lockdown=integrity` on the guest command line:

```
none [integrity] confidentiality
celestial-fast-startup: kernel lockdown is active (none [integrity] confidentiality); the kernel refuses to resume an unsigned image
celestial-fast-startup: doing a normal poweroff instead
scenario_rc=2
```

The parameter was removed afterwards and the boot after it is clean:

```
== lockdown ==
[none] integrity confidentiality
READY
```

## badoffset

`scen-badoffset-param.txt`, `scen-badoffset-verify.txt`,
`scen-badoffset-restored.txt`, `console-badoffset-*.log`. Both recordings of the
offset - the boot entry and the initramfs' own copy - were made 4096 pages too
high (`106496` -> `110592`), `update-grub` and `update-initramfs` were rerun, and
the guest booted with the wrong value:

```
resume=UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37 resume_offset=110592
[    2.732297] PM: Image not found (code -22)
== sddm ==
active
== check (wrong offset) ==
FAIL: resume configuration is missing or stale; run 'celestial-fast-startup setup'
FAIL: logind reports CanHibernate=na
check_rc=1
```

The boot was a clean cold one: 69 s from power-on to the report, a login screen,
no resume, no hang. `setup` then repaired the files in that boot:

```
celestial-fast-startup: reusing the existing swap file /var/lib/celestial/swap.img
celestial-fast-startup: regenerating the initramfs (it carries the resume hook)
setup_rc=0
OK: resume configuration is current (UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37, offset 106496)
FAIL: logind reports CanHibernate=na
check_after_rc=1
```

`check_after_rc=1` is the honest answer, not a defect: the running kernel keeps
the command line it booted with, so this boot cannot hibernate however correct
the files now are. The scenario asserts exactly that, then reboots:

```
== cmdline ==
... resume=UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37 resume_offset=106496
[    2.879439] PM: Image not found (code -22)
check_rc=0
active
```

So a wrong offset means a cold boot, and repairing it takes one reboot.

## drift

`scen-drift-act.txt`, `scen-drift-boot.txt`, `scen-drift-verify.txt`. Both
recordings were drifted the way a moved or re-created swap file leaves them, then
`verify-resume` - the command the system-sleep hook runs after a hibernation -
was invoked directly:

```
true_offset=106496
bogus_offset=110592
== check (drifted) ==
FAIL: resume configuration is missing or stale; run 'celestial-fast-startup setup'
before_rc=1
== verify-resume ==
celestial-fast-startup: resume configuration is stale (recorded UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37, offset 110592; now UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37, offset 106496); refreshing it
celestial-fast-startup: reusing the existing swap file /var/lib/celestial/swap.img
verify_rc=1
RESUME_OFFSET=106496
resume_offset=106496        # the boot entry, after the repair
after_rc=0
```

`verify-resume` repairs and returns 1 (it repaired something), so the hook's
caller can log it. The repair is then proven by the boot that uses it and by a
real hibernation from it:

```
== cmdline ==
... resume_offset=106496
check_rc=0
...
[   81.408403] PM: hibernation: hibernation entry
[18446744015.394970] PM: hibernation: hibernation exit
check_rc=0
```

## prepstale

`scen-prepstale-param.txt`, `scen-prep-prepstale.txt`,
`scen-prep-prepstale-b.txt`, `console-prepstale-*.log`. `scen_prep` compares the
boot it just made with the pair `setup` recorded and boots once more when they
differ. This scenario puts a disk in the state that branch exists for - both
recordings 4096 pages past the swap file's first extent, and `update-grub`
baking the wrong offset into the boot entry - and then lets prep do its job:

```
true_offset=106496
bogus_offset=110592
== grub ==
grub_rc=0
== entry ==
resume=UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37
resume_offset=110592
```

The boot prep made carried that stale pair, and `setup` repaired the files while
it was already running:

```
BOOT_IMAGE=/vmlinuz-6.12.117+deb13-amd64 ... resume_offset=110592
check_before=1
celestial-fast-startup: reusing the existing swap file /var/lib/celestial/swap.img
celestial-fast-startup: regenerating the initramfs (it carries the resume hook)
celestial-fast-startup: logind still reports CanHibernate=na; fast startup will fall back to a real poweroff
setup_rc=0
FAIL: logind reports CanHibernate=na
NOT READY
check_rc=1
```

So the files are right and the boot still cannot hibernate. Prep said so and
rebooted once (`prepstale: this boot's kernel does not carry the resume target
setup wrote; rebooting once`) instead of failing the scenario, and the boot it
made instead is the one the scenario runs on:

```
BOOT_IMAGE=/vmlinuz-6.12.117+deb13-amd64 ... resume_offset=106496
check_before=0
OK: resume configuration is current (UUID=840cc665-a90e-4a10-9ccb-a6b040e7ba37, offset 106496)
OK: logind reports CanHibernate=yes
READY
check_rc=0
```

Three boots: the dirtying boot, the stale boot prep had to replace, and the boot
after it.

## live

`console-live-act.log`. The Celestial 5.0.0 medium, booted live:

```
LIVE-CMDLINE
cfs: fast startup needs an installed system: this session runs from RAM and its swap is zram, which cannot hold a hibernation image
cfs: doing a normal poweroff instead
scenario_rc=2
[   31.440089] reboot: Power down
```
