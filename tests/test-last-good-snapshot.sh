#!/bin/bash
# Unit test for the GRUB "Celestial (last good snapshot)" entry and its
# snapshot picker. No root, Btrfs or QEMU needed: snapshots are fake
# directories and btrfs/findmnt/grub-probe are stubs in PATH.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
HELPER=$TREE/usr/local/sbin/celestial-last-good-snapshot
GENERATOR=$TREE/etc/grub.d/43_celestial_last_good_snapshot
T=$(mktemp -d /var/tmp/test-last-good-snapshot.XXXXXX)
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

bin=$T/bin
mkdir -p "$bin"
cat >"$bin/btrfs" <<'EOF'
#!/bin/sh
# Fake btrfs: "property get -t s SNAP ro" is ro=true unless SNAP/.rw exists.
if [ "${1:-}" = property ] && [ "${2:-}" = get ]; then
	snap=$5
	[ -f "$snap/.rw" ] && echo ro=false || echo ro=true
	exit 0
fi
exit 1
EOF
cat >"$bin/findmnt" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_FSTYPE:-btrfs}"
EOF
cat >"$bin/grub-probe" <<'EOF'
#!/bin/sh
printf '1111-2222\n'
EOF
chmod 0755 "$bin/btrfs" "$bin/findmnt" "$bin/grub-probe"
export PATH="$bin:$PATH"

info() { # info DIR DESC
	mkdir -p "$1"
	cat >"$1/info.xml" <<EOF
<?xml version="1.0"?>
<snapshot>
  <type>single</type>
  <num>${1##*/}</num>
  <date>2026-12-18 10:00:00</date>
  <description>$2</description>
</snapshot>
EOF
}
snap() { # snap DIR VERSION [--no-initrd] [--rw]
	local dir=$1 ver=$2
	shift 2
	mkdir -p "$dir/snapshot/etc" "$dir/snapshot/boot"
	: >"$dir/snapshot/boot/vmlinuz-$ver"
	for arg in "$@"; do
		case $arg in
		--no-initrd) ;;
		--rw) : >"$dir/snapshot/.rw" ;;
		esac
	done
	case " $* " in
	*" --no-initrd "*) ;;
	*) : >"$dir/snapshot/boot/initrd.img-$ver" ;;
	esac
}

snaps=$T/snapshots
state=$T/state
mkdir -p "$snaps"

# 1: valid after-install snapshot with one kernel.
info "$snaps/1" "after install"
snap "$snaps/1" 6.12.1

# 2: newest usable: pre-update snapshot with an old and a new kernel pair.
info "$snaps/2" "pre-update-20261218-100000"
snap "$snaps/2" 6.12.1
snap "$snaps/2" 6.12.2

# 3: incomplete: kernel has no matching initrd.
info "$snaps/3" "pre-update-20261218-110000"
mkdir -p "$snaps/3/snapshot/etc" "$snaps/3/snapshot/boot"
: >"$snaps/3/snapshot/boot/vmlinuz-6.13.0"
: >"$snaps/3/snapshot/boot/initrd.img-6.12.2"

# 5: valid but marked bad by the boot guard.
info "$snaps/5" "pre-update-20261218-120000"
snap "$snaps/5" 6.13.0
cat >"$state" <<'EOF'
attempts=0
bad_snapshots=5
last_good_snapshot=2
EOF

out=$(CELESTIAL_SNAPSHOTS_DIR=$snaps CELESTIAL_BOOTGUARD_STATE=$state "$HELPER")
printf '%s\n' "$out" | grep -qx 'SNAPSHOT=2' &&
	grep -qx 'VERSION=6.12.2' <<<"$out" &&
	grep -qx 'DESCRIPTION=pre-update-20261218-100000' <<<"$out" &&
	ok "picks newest complete snapshot, skips incomplete and bad ones" ||
	bad "wrong snapshot picked: $out"

# Read-only check: a newer complete snapshot that is writable is skipped.
info "$snaps/6" "manual writable"
snap "$snaps/6" 6.13.1 --rw
out=$(CELESTIAL_SNAPSHOTS_DIR=$snaps CELESTIAL_BOOTGUARD_STATE=$state "$HELPER")
grep -qx 'SNAPSHOT=2' <<<"$out" && ok "skips a writable snapshot" ||
	bad "picked a writable snapshot: $out"

# Without a bad list the newest complete snapshot wins.
: >"$state"
out=$(CELESTIAL_SNAPSHOTS_DIR=$snaps CELESTIAL_BOOTGUARD_STATE=$state "$HELPER")
grep -qx 'SNAPSHOT=5' <<<"$out" && grep -qx 'VERSION=6.13.0' <<<"$out" &&
	ok "without bad list picks the newest complete snapshot" ||
	bad "did not pick newest complete snapshot: $out"

# Writable snapshot 6 is skipped; then 5 wins.
out=$(CELESTIAL_SNAPSHOTS_DIR=$snaps CELESTIAL_BOOTGUARD_STATE=$state "$HELPER")
grep -qx 'SNAPSHOT=5' <<<"$out" ||
	bad "writable snapshot 6 beat snapshot 5: $out"

# Matching initrd on the newest kernel wins; an older pair still works.
info "$snaps/7" "pre-update-20261218-130000"
snap "$snaps/7" 6.12.2
: >"$snaps/7/snapshot/boot/vmlinuz-6.14.0"
# no initrd.img-6.14.0: the picker must use the 6.12.2 pair.
out=$(CELESTIAL_SNAPSHOTS_DIR=$snaps CELESTIAL_BOOTGUARD_STATE=$state "$HELPER")
grep -qx 'SNAPSHOT=7' <<<"$out" && grep -qx 'VERSION=6.12.2' <<<"$out" &&
	ok "uses the newest kernel that has a matching initrd" ||
	bad "kernel/initrd pairing failed: $out"

# No snapshots at all: fails quietly with no output.
empty=$T/empty
mkdir -p "$empty"
set +e
out=$(CELESTIAL_SNAPSHOTS_DIR=$empty CELESTIAL_BOOTGUARD_STATE=$T/no-state "$HELPER" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] && [ -z "$out" ] && ok "no snapshots: exits non-zero with no output" ||
	bad "no snapshots: rc=$rc output=$out"

# No snapshot directory at all.
set +e
out=$(CELESTIAL_SNAPSHOTS_DIR=$T/missing CELESTIAL_BOOTGUARD_STATE=$T/no-state "$HELPER" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] && [ -z "$out" ] && ok "missing snapshot directory: fails quietly" ||
	bad "missing snapshot directory: rc=$rc output=$out"

# ---- GRUB generator --------------------------------------------------------
run_gen() { # run_gen SNAPSHOTS_DIR [FSTYPE]
	FAKE_FSTYPE=${2:-btrfs} CELESTIAL_SNAPSHOTS_DIR=$1 \
		CELESTIAL_BOOTGUARD_STATE=$T/no-state \
		CELESTIAL_LAST_GOOD_SNAPSHOT_HELPER=$HELPER \
		sh "$GENERATOR"
}

out=$(run_gen "$snaps")
printf '%s\n' "$out" | grep -Fq "menuentry 'Celestial (last good snapshot)' --id celestial-last-good-snapshot" &&
	ok "generator emits the named top-level entry with a stable id" ||
	bad "missing menuentry: $out"
for needle in \
	'search --no-floppy --fs-uuid --set=root 1111-2222' \
	'linux /@snapshots/7/snapshot/boot/vmlinuz-6.12.2 root=UUID=1111-2222 ro ' \
	'rootflags=subvol=@snapshots/7/snapshot' \
	'initrd /@snapshots/7/snapshot/boot/initrd.img-6.12.2'; do
	grep -Fq -- "$needle" <<<"$out" && ok "entry has: $needle" ||
		bad "entry missing: $needle"
done
# The entry must not boot @ or another snapshot's kernel/initrd.
if grep -Eq 'rootflags=subvol=@([[:space:]]|$)' <<<"$out"; then
	bad "entry boots @ instead of the snapshot"
else
	ok "entry does not boot @"
fi
if grep -Eq 'subvol=@snapshots/7/snapshot' <<<"$out" &&
	! grep -Eq 'vmlinuz-6\.(12\.2) .*subvol=@snapshots/(1|2|5|6)/' <<<"$out"; then
	ok "entry uses one snapshot for root, kernel and initrd"
else
	bad "entry mixes snapshot paths"
fi

out=$(run_gen "$empty")
[ -z "$out" ] && ok "no snapshots: generator emits nothing and exits 0" ||
	bad "no snapshots: generator emitted: $out"

out=$(run_gen "$snaps" ext4)
[ -z "$out" ] && ok "non-btrfs root: generator emits nothing" ||
	bad "non-btrfs root: generator emitted: $out"

# A 5.2.2 install gets these files through the ISO update allow list and the
# component update allow list. Neither may deny the new paths.
python3 - "$REPO" <<'PY'
import importlib.machinery, importlib.util, sys
repo = sys.argv[1]
def load(name, rel):
    loader = importlib.machinery.SourceFileLoader(
        name, repo + "/config/includes.chroot/" + rel)
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod
iso = load("iso_update", "usr/local/sbin/celestial-iso-update")
for rel in ("etc/grub.d/43_celestial_last_good_snapshot",
            "usr/local/sbin/celestial-last-good-snapshot"):
    assert not iso.denied(rel), f"ISO update denies {rel}"
print("ok: ISO update delivers the new GRUB helper and generator")
PY

# Syntax checks for both shell files.
sh -n "$HELPER" && ok "helper parses" || bad "helper has a syntax error"
sh -n "$GENERATOR" && ok "generator parses" || bad "generator has a syntax error"

# ---- snapshot GRUB generator: matching kernel and initrd ---------------
# 41_celestial_snapshots hardcodes /.snapshots; point a copy at the fake tree.
GEN41=$T/41_celestial_snapshots
sed "s|/\\.snapshots|$snaps|g" \
	"$TREE/etc/grub.d/41_celestial_snapshots" >"$GEN41"
chmod +x "$GEN41"
out=$(sh "$GEN41")
printf '%s\n' "$out" | grep -Fq 'menuentry' &&
	ok "41 generator emits snapshot entries" || bad "41 generator emitted nothing: $out"
if printf '%s\n' "$out" | grep -Fq '/@snapshots/3/'; then
	bad "41 generator emitted a snapshot whose kernel has no matching initrd"
else
	ok "41 generator skips a kernel without a matching initrd"
fi
printf '%s\n' "$out" | grep -Fq 'linux /@snapshots/2/snapshot/boot/vmlinuz-6.12.2 ' &&
	printf '%s\n' "$out" | grep -Fq 'initrd /@snapshots/2/snapshot/boot/initrd.img-6.12.2' &&
	ok "41 generator pairs the newest kernel with its own initrd" ||
	bad "41 generator did not pair kernel and initrd: $out"

if [ "$fails" -eq 0 ]; then
	echo "test-last-good-snapshot: all checks passed"
	exit 0
fi
echo "test-last-good-snapshot: FAILED ($fails check(s))" >&2
exit 1
