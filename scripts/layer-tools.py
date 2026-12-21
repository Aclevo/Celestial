#!/usr/bin/env python3
"""Helpers for the Celestial layer engine.

Subcommands:
  partition TREE DEST CONFIG_ROOT
  celestial STAGING CONFIG_ROOT VERSION BASE_TREE LAYER_LIST CHANGES...
  manifest DIR OUT.json
  hash-dir DIR
  pseudo ROOT OUT
  extract-stacked DEST LAYER...
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zlib

LAYERS = [
    "00-base",
    "10-kernel",
    "20-firmware",
    "30-desktop",
    "40-apps",
    "50-celestial",
    "60-state",
]
STATE_PREFIXES = (
    "var/lib/dpkg",
    "var/lib/apt",
    "var/lib/alternatives",
    "etc/alternatives",
    "var/cache/ldconfig",
    "var/cache/fontconfig",
    "var/cache/debconf",
    "var/cache/man",
    "var/lib/celestial/components",
    "var/lib/celestial/snapshots",
)
STATE_FILES = {
    "etc/ld.so.cache",
    "usr/share/applications/mimeinfo.cache",
}
STATE_BASENAMES = {
    "icon-theme.cache",
    "mimeinfo.cache",
    "gschemas.compiled",
}
GENERATED_CELESTIAL = {
    "usr/lib/os-release",
    "etc/os-release",
    "etc/issue",
    "etc/issue.net",
}
KERNEL_RE = re.compile(r"^linux-(image|modules|headers|kbuild|perf|tools)")
FIRMWARE_RE = re.compile(r"^(firmware-|.*-firmware$|.*-microcode$|^bluez-firmware$)")
DESKTOP_RE = re.compile(
    r"^(plasma-|kwin-|kde-|kf6-|libkf6|kio|libkio|sddm|qt6-|libqt6|breeze|oxygen|"
    r"dolphin$|konsole$|kate$|ark$|gwenview$|kate$|polkit-kde|xdg-desktop-portal-kde|"
    r"fonts-|libx11|libxcb|libegl|libgl|libwayland|libxkbcommon)"
)


def die(msg):
    print(f"layer-tools: {msg}", file=sys.stderr)
    raise SystemExit(1)


def rel_path(path, root):
    return os.path.relpath(path, root).replace(os.sep, "/")


def list_packages(path):
    if not os.path.exists(path):
        return set()
    out = set()
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or line.startswith("!"):
                continue
            out.add(line.split()[0])
    return out


def is_state(rel):
    if any(rel == p or rel.startswith(p + "/") for p in STATE_PREFIXES):
        return True
    if rel in STATE_FILES or os.path.basename(rel) in STATE_BASENAMES:
        return True
    if re.match(r"^usr/lib/[^/]+/gconv/gconv-modules\.cache$", rel):
        return True
    return False


def package_layer(pkg, desktop, apps):
    base = pkg.split(":")[0]
    if KERNEL_RE.match(base):
        return "10-kernel"
    if FIRMWARE_RE.match(base):
        return "20-firmware"
    if base in desktop or DESKTOP_RE.match(base):
        return "30-desktop"
    if base in apps:
        return "40-apps"
    return "00-base"


def walk_entries(root):
    """Yield (relative path, lstat) for every entry below root, sorted."""
    for current, dirs, files in os.walk(root):
        dirs.sort()
        files.sort()
        rel_dir = rel_path(current, root)
        if rel_dir == ".":
            rel_dir = ""
        for name in dirs + files:
            full = os.path.join(current, name)
            rel = f"{rel_dir}/{name}" if rel_dir else name
            yield rel, os.lstat(full)


def ensure_dir(tree, rel):
    """Create a directory path in tree with the modes from the source tree."""
    if not rel or rel == ".":
        return
    src = os.path.join(tree, rel)
    # This helper only makes parent dirs in a layer staging tree.
    raise AssertionError("ensure_dir_base is used instead")


def ensure_base_dir(staging, src_root, rel):
    if not rel:
        return
    parts = rel.split("/")
    cur = ""
    for part in parts:
        cur = f"{cur}/{part}" if cur else part
        dst = os.path.join(staging, cur)
        src = os.path.join(src_root, cur)
        if os.path.isdir(dst) and not os.path.islink(dst):
            continue
        if os.path.lexists(dst):
            os.unlink(dst)
        os.makedirs(dst, exist_ok=True)
        if os.path.isdir(src):
            os.chmod(dst, stat.S_IMODE(os.lstat(src).st_mode))


def copy_entry(src_root, staging, rel, hardlink=True):
    src = os.path.join(src_root, rel)
    dst = os.path.join(staging, rel)
    parent = os.path.dirname(rel)
    ensure_base_dir(staging, src_root, parent)
    st = os.lstat(src)
    if stat.S_ISLNK(st.st_mode):
        if os.path.lexists(dst):
            os.unlink(dst)
        os.symlink(os.readlink(src), dst)
        return
    if stat.S_ISREG(st.st_mode):
        if os.path.lexists(dst):
            os.unlink(dst)
        if hardlink:
            try:
                os.link(src, dst)
            except OSError:
                shutil.copy2(src, dst)
        else:
            shutil.copy2(src, dst)
        os.chmod(dst, stat.S_IMODE(st.st_mode))
        return
    if stat.S_ISDIR(st.st_mode):
        os.makedirs(dst, exist_ok=True)
        os.chmod(dst, stat.S_IMODE(st.st_mode))
        return
    # FIFO, device or socket: leave out of the rootless image, as before.
    print(f"layer-tools: skip special file {rel}", file=sys.stderr)


def content_manifest(root):
    entries = []
    for rel, st in walk_entries(root):
        if stat.S_ISDIR(st.st_mode):
            typ = "d"
            digest = ""
            size = 0
        elif stat.S_ISLNK(st.st_mode):
            typ = "l"
            target = os.readlink(os.path.join(root, rel))
            digest = hashlib.sha256(target.encode("utf-8", "surrogateescape")).hexdigest()
            size = len(target)
        elif stat.S_ISREG(st.st_mode):
            typ = "f"
            h = hashlib.sha256()
            with open(os.path.join(root, rel), "rb") as fh:
                for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                    h.update(chunk)
            digest = h.hexdigest()
            size = st.st_size
        else:
            typ = "o"
            digest = ""
            size = 0
        entries.append(
            {
                "path": rel,
                "type": typ,
                "mode": format(stat.S_IMODE(st.st_mode), "o"),
                "size": size,
                "sha256": digest,
            }
        )
    entries.sort(key=lambda item: item["path"])
    return entries


def manifest_bytes(entries):
    return json.dumps(entries, sort_keys=True, separators=(",", ":")).encode("utf-8")


def cmd_manifest(args):
    entries = content_manifest(args.dir)
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(entries, fh, indent=1, sort_keys=True)
        fh.write("\n")


def cmd_hash_dir(args):
    print(hashlib.sha256(manifest_bytes(content_manifest(args.dir))).hexdigest())


def read_owner_map(tree):
    info = os.path.join(tree, "var/lib/dpkg/info")
    owners = {}
    if not os.path.isdir(info):
        return owners
    for name in sorted(os.listdir(info)):
        if not name.endswith(".list"):
            continue
        pkg = name[:-5]
        with open(os.path.join(info, name), encoding="utf-8", errors="replace") as fh:
            for line in fh:
                path = line.rstrip("\n").lstrip("/")
                if not path:
                    continue
                if path in owners and pkg not in owners[path].split("|"):
                    # Shared directories are handled separately. A dpkg record
                    # can also list a path the trimming hooks removed.
                    full = os.path.join(tree, path)
                    if not os.path.lexists(full):
                        continue
                    if stat.S_ISDIR(os.lstat(full).st_mode):
                        continue
                    owners[path] = owners[path] + "|" + pkg
                elif path not in owners:
                    owners[path] = pkg
    return owners


def cmd_partition(args):
    tree = os.path.abspath(args.tree)
    dest = os.path.abspath(args.dest)
    config = os.path.abspath(args.config)
    layers_root = os.path.join(dest, "layers")
    if os.path.isdir(layers_root):
        shutil.rmtree(layers_root)
    os.makedirs(layers_root)

    desktop = list_packages(
        os.path.join(config, "config/package-lists/desktop-kde.list.chroot")
    )
    apps = set()
    for name in (
        "artcraft",
        "audio-video",
        "development",
        "games",
        "graphics",
        "network",
        "office",
        "utility",
    ):
        apps |= list_packages(
            os.path.join(config, f"config/package-lists/{name}.list.chroot")
        )

    includes = os.path.join(config, "config/includes.chroot")
    celestial_sources = set()
    if os.path.isdir(includes):
        for current, dirs, files in os.walk(includes):
            for name in files:
                celestial_sources.add(rel_path(os.path.join(current, name), includes))
        # Symlinks to directories are reported in dirs by os.walk; include them too.
        for current, dirs, files in os.walk(includes):
            for name in dirs:
                full = os.path.join(current, name)
                if os.path.islink(full):
                    celestial_sources.add(rel_path(full, includes))

    owners = read_owner_map(tree)
    assigned = {}
    ledger = []
    for rel, st in walk_entries(tree):
        if stat.S_ISDIR(st.st_mode):
            continue
        owner = owners.get(rel, "")
        ledger_owner = owner
        if is_state(rel):
            layer = "60-state"
        elif rel in celestial_sources or rel in GENERATED_CELESTIAL or rel.startswith(
            "usr/share/wallpapers/Celestial-"
        ):
            layer = "50-celestial"
        elif rel.startswith("usr/lib/modules/") or rel.startswith("lib/modules/"):
            layer = "10-kernel"
        elif rel.startswith("usr/lib/firmware/") or rel.startswith("lib/firmware/"):
            layer = "20-firmware"
        elif owner:
            if "|" in owner:
                pkgs = sorted(owner.split("|"))
                layer = min(
                    (package_layer(pkg, desktop, apps) for pkg in pkgs),
                    key=LAYERS.index,
                )
                ledger_owner = "shared:" + "+".join(pkgs)
            else:
                layer = package_layer(owner, desktop, apps)
        elif rel.startswith("usr/local/"):
            layer = "50-celestial"
        else:
            layer = "00-base"
        prev = assigned.get(rel)
        if prev and prev != layer:
            die(f"path assigned to two layers: /{rel} ({prev}, {layer})")
        assigned[rel] = layer
        if layer == "50-celestial" and ledger_owner:
            ledger_owner = f"override:{ledger_owner}"
        elif not ledger_owner:
            ledger_owner = "generated"
        ledger.append((layer, "/" + rel, "l" if stat.S_ISLNK(st.st_mode) else "f", ledger_owner))

    for layer in LAYERS:
        stage = os.path.join(layers_root, layer)
        os.makedirs(stage)
        os.chmod(stage, 0o755)

    # Every directory that has a child in a layer is made in that layer with the
    # real tree mode. Empty directories stay in 00-base.
    for rel, st in walk_entries(tree):
        if not stat.S_ISDIR(st.st_mode):
            continue
        stage = os.path.join(layers_root, "00-base")
        dst = os.path.join(stage, rel)
        os.makedirs(dst, exist_ok=True)
        os.chmod(dst, stat.S_IMODE(st.st_mode))

    for rel, layer in sorted(assigned.items()):
        copy_entry(tree, os.path.join(layers_root, layer), rel)

    with open(os.path.join(dest, "ledger.tsv"), "w", encoding="utf-8") as fh:
        fh.write("layer\tpath\ttype\towner\n")
        for row in sorted(ledger, key=lambda item: (item[1], item[0])):
            fh.write("\t".join(row) + "\n")

    counts = {layer: 0 for layer in LAYERS}
    for _, layer in assigned.items():
        counts[layer] += 1
    for layer in LAYERS:
        out = os.path.join(dest, f"{layer}.manifest.json")
        cmd_manifest(argparse.Namespace(dir=os.path.join(layers_root, layer), out=out))
        print(f"layer-tools: {layer}: {counts[layer]} files", file=sys.stderr)


def read_pkg_list(path):
    result = []
    if not os.path.exists(path):
        return result
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or line.startswith("!"):
                continue
            result.append(line.split()[0])
    return result


def cmd_celestial(args):
    staging = os.path.abspath(args.staging)
    config = os.path.abspath(args.config_root)
    includes = os.path.join(config, "config/includes.chroot")
    base_tree = os.path.abspath(args.base_tree) if args.base_tree else ""
    changes = args.changes or []
    if os.path.isdir(staging):
        shutil.rmtree(staging)
    os.makedirs(staging)
    os.chmod(staging, 0o755)

    # copy config/includes.chroot, preserving modes and symlinks
    if os.path.isdir(includes):
        for rel, st in walk_entries(includes):
            if stat.S_ISDIR(st.st_mode):
                dst = os.path.join(staging, rel)
                os.makedirs(dst, exist_ok=True)
                os.chmod(dst, stat.S_IMODE(st.st_mode))
            else:
                # Never hardlink source files: generated files such as
                # unpackfs.conf overwrite their staged copy.
                copy_entry(includes, staging, rel, hardlink=False)

    # --change: includes paths already came in; other paths are image paths,
    # or paths relative to the base tree.
    for change in changes:
        src = change
        if not os.path.isabs(src):
            if not os.path.exists(src) and base_tree:
                candidate = os.path.join(base_tree, src.lstrip("/"))
                if os.path.exists(candidate):
                    src = candidate
        if not os.path.exists(src) and not os.path.islink(src):
            die(f"no such change path: {change}")
        if src.startswith(includes + os.sep) or src == includes:
            continue
        if os.path.isdir(src) and not os.path.islink(src):
            for current, dirs, files in os.walk(src):
                rel_dir = rel_path(current, src)
                if rel_dir == ".":
                    rel_dir = ""
                for name in dirs + files:
                    full = os.path.join(current, name)
                    rel = f"{rel_dir}/{name}" if rel_dir else name
                    st = os.lstat(full)
                    if stat.S_ISDIR(st.st_mode):
                        dst = os.path.join(staging, rel)
                        os.makedirs(dst, exist_ok=True)
                        os.chmod(dst, stat.S_IMODE(st.st_mode))
                    else:
                        copy_entry(src, staging, rel)
        else:
            if os.path.isabs(change):
                rel = change.lstrip("/")
            elif base_tree and os.path.exists(os.path.join(base_tree, change.lstrip("/"))):
                rel = change.lstrip("/")
            else:
                rel = change.lstrip("/")
            if os.path.islink(src):
                dst = os.path.join(staging, rel)
                os.makedirs(os.path.dirname(dst) or staging, exist_ok=True)
                if os.path.lexists(dst):
                    os.unlink(dst)
                os.symlink(os.readlink(src), dst)
            elif os.path.isfile(src):
                dst = os.path.join(staging, rel)
                os.makedirs(os.path.dirname(dst) or staging, exist_ok=True)
                if os.path.lexists(dst):
                    os.unlink(dst)
                shutil.copy2(src, dst)

    version = args.version
    os.makedirs(os.path.join(staging, "usr/lib"), exist_ok=True)
    os.makedirs(os.path.join(staging, "etc"), exist_ok=True)
    with open(os.path.join(staging, "usr/lib/os-release"), "w", encoding="utf-8") as fh:
        fh.write(
            f'PRETTY_NAME="Celestial Linux {version} (Debian 13.8)"\n'
            'NAME="Celestial Linux"\n'
            f'VERSION="{version} (Debian 13.8 trixie)"\n'
            'VERSION_ID="13"\n'
            "VERSION_CODENAME=trixie\n"
            "ID=celestial\n"
            "ID_LIKE=debian\n"
        )
    for link in ("etc/os-release",):
        dst = os.path.join(staging, link)
        if os.path.lexists(dst):
            os.unlink(dst)
        os.symlink("../usr/lib/os-release", dst)
    with open(os.path.join(staging, "etc/issue"), "w", encoding="utf-8") as fh:
        fh.write(f"Celestial Linux {version} (Debian 13.8) \\n \\l\n\n")
    with open(os.path.join(staging, "etc/issue.net"), "w", encoding="utf-8") as fh:
        fh.write(f"Celestial Linux {version} (Debian 13.8)\n")

    layer_names = [name for name in args.layer_list.split(",") if name]
    os.makedirs(os.path.join(staging, "etc/calamares/modules"), exist_ok=True)
    with open(
        os.path.join(staging, "etc/calamares/modules/unpackfs.conf"), "w", encoding="utf-8"
    ) as fh:
        fh.write("---\n")
        fh.write("# Stacked images on the live medium, read in this order.\n")
        fh.write("unpack:\n")
        for name in layer_names:
            fh.write('    - source: "/run/live/medium/live/%s.squashfs"\n' % name)
            fh.write('      sourcefs: "squashfs"\n')
            fh.write('      destination: ""\n')


def cmd_pseudo(args):
    root = os.path.abspath(args.root)
    idroot = os.path.abspath(args.idroot) if args.idroot else root
    special = {}
    path = os.path.abspath(args.modes)
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#"):
                    continue
                parts = line.split()
                if len(parts) != 4:
                    continue
                p, mode, owner, group = parts
                special[p] = (mode, owner, group)
    passwd = {}
    group = {}
    for name, table in (("etc/passwd", passwd), ("etc/group", group)):
        full = os.path.join(idroot, name)
        if os.path.exists(full):
            with open(full, encoding="utf-8") as fh:
                for line in fh:
                    cols = line.rstrip("\n").split(":")
                    if len(cols) >= 3:
                        table[cols[0]] = cols[2]
    with open(args.out, "w", encoding="utf-8") as fh:
        for rel, st in walk_entries(root):
            if " " in rel:
                continue
            p = "/" + rel
            mode = format(stat.S_IMODE(st.st_mode), "o")
            uid = "0"
            gid = "0"
            if p in special:
                mode, owner, grp = special[p]
                if owner not in passwd or grp not in group:
                    die(f"no id for {owner}:{grp} of {p}")
                uid, gid = passwd[owner], group[grp]
            fh.write(f"{p} m {mode} {uid} {gid}\n")


def merge_tree(src, dest):
    for name in sorted(os.listdir(src)):
        s = os.path.join(src, name)
        d = os.path.join(dest, name)
        st = os.lstat(s)
        if stat.S_ISDIR(st.st_mode):
            if os.path.lexists(d) and (os.path.islink(d) or not os.path.isdir(d)):
                os.unlink(d)
            os.makedirs(d, exist_ok=True)
            merge_tree(s, d)
            os.chmod(d, stat.S_IMODE(st.st_mode))
            continue
        if os.path.lexists(d):
            if os.path.isdir(d) and not os.path.islink(d):
                shutil.rmtree(d)
            else:
                os.unlink(d)
        if stat.S_ISLNK(st.st_mode):
            os.symlink(os.readlink(s), d)
        elif stat.S_ISREG(st.st_mode):
            try:
                os.link(s, d)
            except OSError:
                shutil.copy2(s, d)
            os.chmod(d, stat.S_IMODE(st.st_mode))
        else:
            continue


def cmd_extract(args):
    dest = os.path.abspath(args.dest)
    if os.path.isdir(dest):
        shutil.rmtree(dest)
    os.makedirs(dest)
    parent = os.path.dirname(dest) or "."
    for layer in args.layers:
        if not os.path.isfile(layer):
            die(f"no layer squashfs at {layer}")
        tmp = tempfile.mkdtemp(prefix=".celestial-extract-", dir=parent)
        try:
            subprocess.run(
                ["unsquashfs", "-no-progress", "-d", tmp, layer],
                stdout=subprocess.DEVNULL,
                check=True,
            )
            merge_tree(tmp, dest)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    print(f"extracted {len(args.layers)} layers into {dest}", file=sys.stderr)


def cpio_find(buf, suffix, marker):
    """Return True when a newc cpio buffer holds suffix containing marker."""
    offset = 0
    found = False
    while offset + 110 <= len(buf):
        magic = buf[offset : offset + 6]
        if magic not in (b"070701", b"070702"):
            break
        try:
            namesize = int(buf[offset + 94 : offset + 102], 16)
            filesize = int(buf[offset + 54 : offset + 62], 16)
        except ValueError:
            break
        name_start = offset + 110
        name_end = name_start + namesize
        name = buf[name_start:name_end].split(b"\x00", 1)[0].decode("utf-8", "replace")
        data_start = (name_end + 3) & ~3
        data_end = data_start + filesize
        if data_end > len(buf):
            break
        if name.endswith(suffix):
            found = True
            if marker.encode("utf-8") in buf[data_start:data_end]:
                return True
        offset = (data_end + 3) & ~3
        if name == "TRAILER!!!":
            break
    return False


def cpio_extract(buf, suffix, marker):
    """Return the content of the first matching cpio entry, or None."""
    offset = 0
    while offset + 110 <= len(buf):
        if buf[offset : offset + 6] not in (b"070701", b"070702"):
            break
        try:
            namesize = int(buf[offset + 94 : offset + 102], 16)
            filesize = int(buf[offset + 54 : offset + 62], 16)
        except ValueError:
            break
        name_start = offset + 110
        name_end = name_start + namesize
        name = buf[name_start:name_end].split(b"\x00", 1)[0].decode("utf-8", "replace")
        data_start = (name_end + 3) & ~3
        data_end = data_start + filesize
        if data_end > len(buf):
            break
        if name.endswith(suffix):
            body = buf[data_start:data_end]
            if marker.encode("utf-8") in body:
                return body
        offset = (data_end + 3) & ~3
        if name == "TRAILER!!!":
            break
    return None


def zstd_decompress(data, index):
    """Decompress a zstd no-argument stream starting at index, or return b""."""
    res = subprocess.run(["unzstd", "-c"], input=data[index:], capture_output=True)
    if res.returncode != 0:
        return b""
    return res.stdout


def cmd_verify_overlay_stack(args):
    marker = "celestial: stack every read-only image"
    with open(args.initrd, "rb") as fh:
        data = fh.read()
    body = cpio_extract(data, "9990-overlay.sh", marker)
    if body is None:
        start = 0
        while body is None:
            index = data.find(b"\x1f\x8b\x08", start)
            if index < 0:
                break
            start = index + 1
            try:
                dec = zlib.decompressobj(16 + zlib.MAX_WBITS)
                out = dec.decompress(data[index:]) + dec.flush()
            except zlib.error:
                continue
            body = cpio_extract(out, "9990-overlay.sh", marker)
    if body is None:
        start = 0
        while body is None:
            index = data.find(b"\x28\xb5\x2f\xfd", start)
            if index < 0:
                break
            start = index + 1
            out = zstd_decompress(data, index)
            body = cpio_extract(out, "9990-overlay.sh", marker)
    if body is None:
        die(f"initrd {args.initrd} has no patched 9990-overlay.sh")
    text = body.decode("utf-8")
    index = text.find('rootfs_dir=""')
    if index < 0:
        die("the stacked-overlay loop is missing from 9990-overlay.sh")
    match = re.search(
        r'rootfs_dir=""\n\t\tfor _celestial_root in \$\{rootfslist\}; do\n'
        r'(.*?)\t\tdone\n',
        text[index:],
        re.S,
    )
    if not match:
        die("the stacked-overlay loop in 9990-overlay.sh cannot be parsed")
    loop = 'rootfs_dir=""\nfor _celestial_root in ${rootfslist}; do\n' + match.group(1) + "done\n"
    rootfslist = (
        "/run/live/rootfs/60-state.squashfs "
        "/run/live/rootfs/50-celestial.squashfs "
        "/run/live/rootfs/00-base.squashfs"
    )
    for dirname in ("/", "/var/tmp"):
        script = (
            f'rootfslist="{rootfslist}"\n'
            f"dir={dirname}\n"
            + loop
            + 'printf "%s\\n" "$rootfs_dir"\n'
        )
        res = subprocess.run(["sh", "-c", script], capture_output=True, text=True)
        if res.returncode != 0:
            die(f"the stacked-overlay loop does not run: {res.stderr.strip()}")
        got = res.stdout.split()
        suffix = "" if dirname == "/" else dirname
        want = [
            "/run/live/rootfs/60-state.squashfs" + suffix,
            "/run/live/rootfs/50-celestial.squashfs" + suffix,
            "/run/live/rootfs/00-base.squashfs" + suffix,
        ]
        if got != want:
            die(
                "stacked lowerdir list is wrong for dir="
                + dirname
                + ": "
                + " ".join(got)
            )
    print(f"verify-overlay-stack: OK in {args.initrd}")


def cmd_verify_initrd(args):
    with open(args.initrd, "rb") as fh:
        data = fh.read()
    if cpio_find(data, args.suffix, args.marker):
        print(f"verify-initrd: marker found in {args.initrd}")
        return
    # Scan for gzip and zstd members. An initrd can hold an uncompressed
    # microcode cpio followed by one or more compressed cpio archives.
    start = 0
    while True:
        index = data.find(b"\x1f\x8b\x08", start)
        if index < 0:
            break
        start = index + 1
        try:
            dec = zlib.decompressobj(16 + zlib.MAX_WBITS)
            out = dec.decompress(data[index:]) + dec.flush()
        except zlib.error:
            continue
        if cpio_find(out, args.suffix, args.marker):
            print(f"verify-initrd: marker found in {args.initrd}")
            return
    start = 0
    while True:
        index = data.find(b"\x28\xb5\x2f\xfd", start)
        if index < 0:
            break
        start = index + 1
        out = zstd_decompress(data, index)
        if cpio_find(out, args.suffix, args.marker):
            print(f"verify-initrd: marker found in {args.initrd}")
            return
    die(f"initrd {args.initrd} has no {args.suffix} with marker")


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("partition")
    p.add_argument("tree")
    p.add_argument("dest")
    p.add_argument("config")
    p.set_defaults(func=cmd_partition)

    p = sub.add_parser("celestial")
    p.add_argument("staging")
    p.add_argument("config_root")
    p.add_argument("version")
    p.add_argument("base_tree")
    p.add_argument("layer_list")
    p.add_argument("changes", nargs="*")
    p.set_defaults(func=cmd_celestial)

    p = sub.add_parser("manifest")
    p.add_argument("dir")
    p.add_argument("out")
    p.set_defaults(func=cmd_manifest)

    p = sub.add_parser("hash-dir")
    p.add_argument("dir")
    p.set_defaults(func=cmd_hash_dir)

    p = sub.add_parser("pseudo")
    p.add_argument("root")
    p.add_argument("out")
    p.add_argument("--modes", default="config/special-modes.list")
    p.add_argument("--idroot")
    p.set_defaults(func=cmd_pseudo)

    p = sub.add_parser("extract-stacked")
    p.add_argument("dest")
    p.add_argument("layers", nargs="+")
    p.set_defaults(func=cmd_extract)

    p = sub.add_parser("verify-initrd")
    p.add_argument("initrd")
    p.add_argument("marker")
    p.add_argument("--suffix", default="9990-overlay.sh")
    p.set_defaults(func=cmd_verify_initrd)

    p = sub.add_parser("verify-overlay-stack")
    p.add_argument("initrd")
    p.set_defaults(func=cmd_verify_overlay_stack)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
