#!/bin/bash
# Fast tests for Refresh Celestial. No root, no Btrfs, no ISO needed.
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d /var/tmp/test-refresh.XXXXXX)
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "test-refresh: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

python3 - "$REPO" "$T" <<'PY'
import importlib.machinery
import importlib.util
import os
import stat
import subprocess
import sys

repo, tmp = sys.argv[1], sys.argv[2]
mod_path = os.path.join(
    repo, "config/includes.chroot/usr/local/sbin/celestial-refresh")
loader = importlib.machinery.SourceFileLoader("refresh", mod_path)
spec = importlib.util.spec_from_loader("refresh", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

def check(cond, msg):
    if not cond:
        sys.exit("FAIL: " + msg)
    print("ok:", msg)

def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(data)
    os.chmod(path, mode)

# ---- pure helpers -----------------------------------------------------------
info = mod.parse_os_release(
    'PRETTY_NAME="Celestial Linux 5.2.2 (Debian 13.8)"\n'
    'VERSION="5.2.2 (Debian 13.8 trixie)"\nID=celestial\n')
check(info["ID"] == "celestial" and mod.version_of(info) == "5.2.2",
      "parse os-release and version")

fstab = mod.build_fstab("1111-2222",
                        "UUID=ABCD-EF01 /boot/efi vfat defaults,umask=0077 0 1")
for sv, mp in (("@", "/"), ("@home", "/home"), ("@snapshots", "/.snapshots"),
               ("@log", "/var/log"), ("@cache", "/var/cache"),
               ("@tmp", "/var/tmp"), ("@opt", "/opt"), ("@srv", "/srv"),
               ("@swap", "/swap")):
    line = [l for l in fstab.splitlines() if l.split()[1:2] == [mp]]
    check(bool(line) and "UUID=1111-2222" in line[0]
          and "noatime,compress=zstd:3,subvol=%s" % sv in line[0],
          "fstab has %s on %s with the Celestial options" % (sv, mp))
check("/boot/efi vfat defaults,umask=0077 0 1" in fstab,
      "fstab keeps the existing EFI partition line")
entries, _ = mod.parse_fstab(fstab)
check(mod.inspect_fstab_layout(entries) == "", "standard fstab passes layout check")
slash_fstab = fstab.replace("subvol=@", "subvol=/@")
entries_slash, _ = mod.parse_fstab(slash_fstab)
check(mod.inspect_fstab_layout(entries_slash) == "",
      "fstab with subvol=/@ (Calamares style) passes layout check")
swap_line = "/var/lib/celestial/swap.img none swap sw,pri=-2 0 0"
swap_fstab = fstab + swap_line + "\n"
entries_swap, _ = mod.parse_fstab(swap_fstab)
check(mod.inspect_fstab_layout(entries_swap) == "",
      "fstab with the Fast Startup swap line passes layout check")
check(swap_line in mod.build_fstab("1111-2222", None, swap_line),
      "fstab keeps the Fast Startup swap line")

# ---- fake installed Celestial disk -----------------------------------------
top = os.path.join(tmp, "top")
old = os.path.join(top, "@")
write(os.path.join(old, "etc/fstab"), fstab)
os.makedirs(os.path.join(old, "etc/celestial"))
write(os.path.join(old, "etc/os-release"),
      'ID=celestial\nVERSION="5.2.1 (Debian 13.8 trixie)"\n')
write(os.path.join(old, "etc/passwd"),
      "root:x:0:0:root:/root:/bin/bash\n"
      "celestial:x:1000:1000:Celestial:/home/celestial:/bin/bash\n"
      "extra:x:1001:1001:Extra User:/home/extra:/bin/bash\n"
      "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n")
write(os.path.join(old, "etc/shadow"),
      "root:*:19000:0:99999:7:::\n"
      "celestial:$6$oldhash:19000:0:99999:7:::\n"
      "extra:$6$extra:19000:0:99999:7:::\n"
      "nobody:*:19000:0:99999:7:::\n")
write(os.path.join(old, "etc/group"),
      "root:x:0:\ncelestial:x:1000:\nextra:x:1001:\ndocker:x:999:\n")
write(os.path.join(old, "etc/gshadow"),
      "root:*::\ncelestial:!: :\nextra:!::\n")
write(os.path.join(old, "etc/hostname"), "sean-pc\n")
write(os.path.join(old, "etc/hosts"), "127.0.0.1 localhost sean-pc\n")
write(os.path.join(old, "etc/sudoers.d/90-user"), "celestial ALL=(ALL) ALL\n",
      0o440)
write(os.path.join(old, "root/notes.txt"), "root file\n", 0o600)
os.makedirs(os.path.join(old, "etc/default"))
write(os.path.join(old, "etc/default/keyboard"), 'XKBLAYOUT="us"\n')
os.makedirs(os.path.join(top, "@home/celestial"))
os.makedirs(os.path.join(top, "@home/extra"))
os.makedirs(os.path.join(top, "@home/orphan"))
os.makedirs(os.path.join(top, "@home/lost+found"))
for sv in ("@snapshots", "@log", "@cache", "@tmp", "@opt", "@srv", "@swap"):
    os.makedirs(os.path.join(top, sv))
os.makedirs(os.path.join(top, "@snapshots/1"))
write(os.path.join(top, "@snapshots/1/info.xml"), "<snapshot/>\n")
os.makedirs(os.path.join(top, "@snapshots/4"))
write(os.path.join(top, "@snapshots/4/info.xml"), "<snapshot/>\n")

info = mod.inspect_top(top, is_subvol=lambda p: True)
check(info["ok"], "standard Celestial disk has a valid layout")
check(info["version"] == "5.2.1", "layout reads the installed version")
check(info["users"] == ["celestial", "extra"],
      "layout lists UID >= 1000 accounts only")
check(info["homes"] == ["celestial", "extra", "orphan"],
      "layout lists home folders and ignores lost+found")
check(info["orphans"] == ["orphan"],
      "layout reports a home folder with no account")
check(info["next_snapshot"] == 5 and info["snapshots"] == 2,
      "layout finds the next snapshot number")
check(info["esp_line"] is not None, "layout finds the EFI partition line")

# Missing or different layouts are refused with a clear reason.
def layout_error(path, is_subvol=lambda p: True):
    r = mod.inspect_top(path, is_subvol=is_subvol)
    return None if r["ok"] else r["error"]

empty = os.path.join(tmp, "empty")
os.makedirs(empty)
err = layout_error(empty)
check(err and "@ root" in err, "missing @ is refused")

copy = os.path.join(tmp, "no-home")
subprocess.run(["cp", "-a", top, copy], check=True)
subprocess.run(["rm", "-rf", os.path.join(copy, "@home")], check=True)
err = layout_error(copy)
check(err and "@home" in err, "missing @home subvolume is refused")

copy2 = os.path.join(tmp, "not-celestial")
subprocess.run(["cp", "-a", top, copy2], check=True)
write(os.path.join(copy2, "@", "etc/os-release"), 'ID=debian\n')
err = layout_error(copy2)
check(err and "Celestial" in err, "a non-Celestial @ is refused")

err = layout_error(top, is_subvol=lambda p: not p.endswith("@home"))
check(err and "@home" in err, "an @home that is not a subvolume is refused")

copy3 = os.path.join(tmp, "extra-mount")
subprocess.run(["cp", "-a", top, copy3], check=True)
write(os.path.join(copy3, "@", "etc/fstab"),
      fstab + "UUID=1111-2222 /boot btrfs noatime,compress=zstd:3,subvol=@boot 0 0\n")
err = layout_error(copy3)
check(err and "/boot" in err, "an extra /boot mount is refused")

copy4 = os.path.join(tmp, "home-in-root")
subprocess.run(["cp", "-a", top, copy4], check=True)
bad_fstab = "\n".join(
    ("UUID=1111-2222 /home btrfs noatime,compress=zstd:3 0 0"
     if l.split()[1:2] == ["/home"] else l)
    for l in fstab.splitlines()) + "\n"
write(os.path.join(copy4, "@", "etc/fstab"), bad_fstab)
err = layout_error(copy4)
check(err and "/home" in err, "an fstab without @home on /home is refused")

# ---- account merge and preserved settings ----------------------------------
new = os.path.join(tmp, "new-root")
write(os.path.join(new, "etc/passwd"),
      "root:x:0:0:root:/root:/bin/bash\n"
      "systemd-network:x:101:102::/run/systemd:/usr/sbin/nologin\n")
write(os.path.join(new, "etc/shadow"),
      "root:!*:19000:0:99999:7:::\n"
      "systemd-network:!*:19000:0:99999:7:::\n")
write(os.path.join(new, "etc/group"), "root:x:0:\nsystemd-network:x:102:\n")
write(os.path.join(new, "etc/gshadow"), "root:*::\nsystemd-network:!*::\n")
os.makedirs(os.path.join(new, "root"))
write(os.path.join(new, "root/.bashrc"), "# fresh\n")
os.makedirs(os.path.join(new, "etc/sudoers.d"))
users = mod.merge_accounts(old, new)
check(users == ["celestial", "extra"], "merge returns the kept login names")
passwd = open(os.path.join(new, "etc/passwd")).read()
check("celestial:x:1000:1000:Celestial:/home/celestial:/bin/bash" in passwd
      and "extra:x:1001:1001:Extra User:/home/extra:/bin/bash" in passwd,
      "merge keeps each user line and its UID")
check("systemd-network:x:101:102:" in passwd and "nobody:" not in passwd,
      "merge keeps new system users and does not add the old nobody")
shadow = open(os.path.join(new, "etc/shadow")).read()
check("celestial:$6$oldhash:" in shadow and "extra:$6$extra:" in shadow
      and "root:*:19000" in shadow and "nobody:" not in shadow,
      "merge keeps password hashes for real users and root")
group = open(os.path.join(new, "etc/group")).read()
check("celestial:x:1000:" in group and "extra:x:1001:" in group
      and "docker:x:999:" not in group and "systemd-network:x:102:" in group,
      "merge keeps user groups and new system groups")
gshadow = open(os.path.join(new, "etc/gshadow")).read()
check("celestial:!:" in gshadow and "systemd-network:!*::" in gshadow,
      "merge keeps gshadow entries for kept groups")

write(os.path.join(old, "etc/default/grub.d/99-celestial-console.cfg"),
      'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT console=tty0 console=ttyS0,115200"\n')
kept = mod.preserve_system_files(old, new)
check(open(os.path.join(new, "etc/hostname")).read() == "sean-pc\n"
      and open(os.path.join(new, "etc/hosts")).read().endswith("sean-pc\n")
      and 'XKBLAYOUT="us"' in open(os.path.join(new, "etc/default/keyboard")).read(),
      "preserve keeps hostname, hosts and keyboard settings")
check(open(os.path.join(new, "etc/sudoers.d/90-user")).read().startswith("celestial")
      and stat.S_IMODE(os.stat(os.path.join(new, "etc/sudoers.d/90-user")).st_mode) == 0o440,
      "preserve keeps sudoers drop-ins with their mode")
check(open(os.path.join(new, "root/notes.txt")).read() == "root file\n"
      and os.path.exists(os.path.join(new, "root/.bashrc")),
      "preserve keeps /root files and fresh defaults")
check(open(os.path.join(new, "etc/default/grub.d/99-celestial-console.cfg")).read()
      .find("console=ttyS0,115200") >= 0,
      "preserve keeps custom grub.d kernel command line options")
check(any("/etc/hostname" in k for k in kept) and any("/root" in k for k in kept),
      "preserve reports what it kept")

# ---- chroot environment ----------------------------------------------------
session = mod.RefreshSession.__new__(mod.RefreshSession)
session.root = "/nonexistent"
calls = []
orig_run = mod.subprocess.run


def fake_run(argv, **kwargs):
    calls.append(argv)
    return type("Proc", (), {"returncode": 0})()


mod.subprocess.run = fake_run
os.environ["TMPDIR"] = "/tmp/user/0"
try:
    session.chroot(["/bin/true"])
finally:
    mod.subprocess.run = orig_run
argv = calls[-1]
check("TMPDIR=/tmp" in argv and argv[-1] == "/bin/true",
      "chroot sets TMPDIR=/tmp instead of inheriting the caller's TMPDIR")

# ---- bootability guard -----------------------------------------------------
newboot = os.path.join(tmp, "new-root")
livebin = os.path.join(tmp, "livebin")
os.makedirs(os.path.join(newboot, "boot"))
os.makedirs(os.path.join(newboot, "usr/lib/modules/6.12.9"), exist_ok=True)
os.makedirs(livebin)
write(os.path.join(livebin, "vmlinuz"), "kernel")
write(os.path.join(livebin, "vmlinuz-6.12.9"), "kernel")
path = mod.ensure_kernel(livebin, newboot)
check(os.path.basename(path) == "vmlinuz-6.12.9"
      and open(path).read() == "kernel",
      "ensure_kernel copies the medium kernel when a layer set lacks it")
write(os.path.join(newboot, "boot/vmlinuz-6.13.0"), "already")
check(os.path.basename(mod.ensure_kernel(livebin, newboot)) == "vmlinuz-6.13.0",
      "ensure_kernel leaves an existing kernel alone")

# ---- snapshot helpers ------------------------------------------------------
snaps = os.path.join(tmp, "snaps")
os.makedirs(os.path.join(snaps, "2"))
os.makedirs(os.path.join(snaps, "9"))
check(mod.next_snapshot_number(snaps) == 10, "next snapshot number is max + 1")
xml = mod.snapshot_info_xml(10, "before refresh 5.2.1 to 5.2.2 & test")
check("<num>10</num>" in xml and "<type>single</type>" in xml
      and "before refresh 5.2.1 to 5.2.2 &amp; test" in xml,
      "snapshot info.xml matches the snapper layout and escapes XML")

# ---- live layer discovery --------------------------------------------------
live = os.path.join(tmp, "live")
os.makedirs(live)
for name in ("00-base.squashfs", "10-kernel.squashfs", "50-celestial.squashfs",
             "60-state.squashfs", "filesystem.packages"):
    write(os.path.join(live, name), "x")
layers = mod.list_layers(live)
check([os.path.basename(p) for p in layers] ==
      ["00-base.squashfs", "10-kernel.squashfs", "50-celestial.squashfs",
       "60-state.squashfs"],
      "layers are unpacked in stacked order")
single = os.path.join(tmp, "single")
os.makedirs(single)
write(os.path.join(single, "filesystem.squashfs"), "x")
check([os.path.basename(p) for p in mod.list_layers(single)] ==
      ["filesystem.squashfs"], "a single filesystem.squashfs also works")

# ---- preflight check: tools, layers and medium files -----------------------
pflive = os.path.join(tmp, "pf-live")
os.makedirs(pflive)
pflayer = os.path.join(pflive, "50-celestial.squashfs")
write(pflayer, "x")
orig_which = mod.shutil.which
mod.shutil.which = lambda name: None
err = mod.preflight_layers(pflive, [pflayer])
mod.shutil.which = orig_which
check(err and "unsquashfs" in err and "squashfs-tools" in err,
      "preflight refuses a missing unsquashfs with a clear message")
mod.shutil.which = lambda name: "/usr/bin/unsquashfs"
err = mod.preflight_layers(pflive, [pflayer])
check(err and "vmlinuz" in err,
      "preflight reports a medium with no kernel before apply")
write(os.path.join(pflive, "vmlinuz"), "kernel")
write(os.path.join(pflive, "initrd.img"), "initrd")
check(mod.preflight_layers(pflive, [pflayer]) == "",
      "preflight accepts a complete live medium")
missing_layer = os.path.join(pflive, "10-missing.squashfs")
err = mod.preflight_layers(pflive, [pflayer, missing_layer])
check(err and "missing" in err.lower() and "squashfs" in err,
      "preflight reports a missing squashfs layer")
unreadable = os.path.join(pflive, "20-unreadable.squashfs")
write(unreadable, "x", 0o000)
err = mod.preflight_layers(pflive, [pflayer, unreadable])
os.chmod(unreadable, 0o644)
check(err and "not readable" in err,
      "preflight reports an unreadable squashfs layer")
# Installed recovery layout: layers in @recovery/live, kernel and initrd in
# @recovery beside it.
rec = os.path.join(tmp, "rec", "@recovery")
reclive = os.path.join(rec, "live")
write(os.path.join(reclive, "50-celestial.squashfs"), "x")
write(os.path.join(rec, "vmlinuz"), "kernel")
write(os.path.join(rec, "initrd.img"), "initrd")
write(os.path.join(rec, "memtest.bin"), "memtest")
reclayer = os.path.join(reclive, "50-celestial.squashfs")
check(mod.preflight_layers(reclive, [reclayer]) == "",
      "preflight accepts the installed recovery layout")
extra = mod.live_extra_files(reclive)
check(sorted(name for _, name in extra) ==
      ["initrd.img", "memtest.bin", "vmlinuz"],
      "the medium view adds kernel, initrd and memtest from @recovery")
check(mod.live_extra_files(pflive) == [],
      "a normal ISO live dir needs no extra medium files")
os.unlink(os.path.join(rec, "vmlinuz"))
err = mod.preflight_layers(reclive, [reclayer])
check(err and "vmlinuz" in err,
      "preflight reports a recovery layout with no kernel")
mod.shutil.which = orig_which

installer_path = os.path.join(
    repo, "config/includes.chroot/etc/calamares/scripts/"
    "celestial-recovery-install.sh")
installer = open(installer_path).read()
check("@recovery.new-" in installer and
      installer.index("btrfs subvolume create \"$NEW_RECOVERY\"") <
      installer.index("mv \"$NEW_RECOVERY\" \"$TMP/@recovery\""),
      "@recovery is built beside the old one before it is replaced")

if subprocess.run(["sh", "-c", "command -v mksquashfs >/dev/null"]).returncode == 0:
    stage = os.path.join(tmp, "layer50")
    write(os.path.join(stage, "usr/lib/os-release"),
          'ID=celestial\nVERSION="5.2.2 (Debian 13.8 trixie)"\n')
    subprocess.run(["mksquashfs", stage, os.path.join(live, "50-celestial.squashfs"),
                    "-noappend", "-quiet"], check=True)
    mod.LIVE_MEDIUM = os.path.join(tmp, "medium")
    os.makedirs(os.path.join(mod.LIVE_MEDIUM), exist_ok=True)
    os.rename(live, os.path.join(mod.LIVE_MEDIUM, "live"))
    check(mod.find_live_dir() == os.path.join(mod.LIVE_MEDIUM, "live"),
          "find_live_dir finds live/ on the medium")
    check(mod.source_version(mod.find_live_dir()) == "5.2.2",
          "source_version reads the Celestial layer os-release")

# ---- CLI: missing device/layout fails cleanly, apply needs --yes ------------
missing = os.path.join(tmp, "no-such-device")
p = subprocess.run([sys.executable, mod_path, "plan", missing],
                   capture_output=True, text=True)
check(p.returncode == 1 and "STATUS=error" in p.stdout
      and "MESSAGE=" in p.stdout,
      "plan reports a missing target cleanly")
p = subprocess.run([sys.executable, mod_path, "apply", missing],
                   capture_output=True, text=True)
check(p.returncode == 2 and "--yes" in (p.stderr + p.stdout),
      "apply refuses to write without --yes")

print("test-refresh: all checks passed")
PY
echo "test-refresh: done"
