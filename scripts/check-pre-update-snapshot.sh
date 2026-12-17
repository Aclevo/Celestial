#!/bin/bash
# Assert that Celestial automatic pre-update snapshots are wired correctly.
#
# usage: scripts/check-pre-update-snapshot.sh                          # source tree
#        scripts/check-pre-update-snapshot.sh path/filesystem.squashfs  # sealed rootfs
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
TREE=$REPO_ROOT/config/includes.chroot
SQUASHFS=${1:-}
FAILS=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
	printf 'FAIL  %s\n' "$*"
	FAILS=$((FAILS + 1))
}

mode_of() {
	if [ -n "$SQUASHFS" ]; then
		unsquashfs -ll "$SQUASHFS" "${1#/}" 2>/dev/null |
			awk -v p="squashfs-root/${1#/}" '{
				for (i = 1; i <= NF; i++)
					if ($i == p) { print $1; exit }
			}'
	else
		stat -c '%A' "$TREE$1" 2>/dev/null
	fi
}
exists() { [ -n "$(mode_of "$1")" ]; }
cat_of() {
	if [ -n "$SQUASHFS" ]; then
		unsquashfs -cat "$SQUASHFS" "${1#/}" 2>/dev/null
	else
		cat "$TREE$1" 2>/dev/null
	fi
}
is_exec() {
	local m
	m=$(mode_of "$1")
	[ -n "$m" ] || return 1
	[ "$(printf '%s' "$m" | cut -c4)" = x ]
}
check_exec() {
	if ! exists "$1"; then
		fail "$1 is missing"
	elif ! is_exec "$1"; then
		fail "$1 is not executable"
	else
		pass "$1 is executable"
	fi
}

echo "check-pre-update-snapshot: ${SQUASHFS:-the source tree}"

# ---- files ----------------------------------------------------------------
check_exec /usr/local/sbin/celestial-pre-update-snapshot
for f in /etc/celestial/pre-update-snapshot.conf \
	/etc/apt/apt.conf.d/80celestial-pre-update-snapshot \
	"$REPO_ROOT/doc/pre-update-snapshot/README.md"; do
	if [ "$f" = "$REPO_ROOT/doc/pre-update-snapshot/README.md" ]; then
		[ -s "$f" ] && pass "doc/pre-update-snapshot/README.md is present" ||
			fail "doc/pre-update-snapshot/README.md is missing"
	elif exists "$f" && ! is_exec "$f"; then
		pass "$f is installed and not executable"
	else
		fail "$f is missing or executable"
	fi
done

# ---- helper parses and is fail-safe ----------------------------------------
tmp=$(mktemp -d /var/tmp/check-pre-update.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
cat_of /usr/local/sbin/celestial-pre-update-snapshot >"$tmp/helper"
if sh -n "$tmp/helper" 2>/dev/null; then
	pass "celestial-pre-update-snapshot parses"
else
	fail "celestial-pre-update-snapshot has a syntax error"
fi

helper=$(cat_of /usr/local/sbin/celestial-pre-update-snapshot)
for needle in '/etc/celestial/pre-update-snapshot.conf' \
	'/var/log/celestial/pre-update-snapshot.log' 'SNAPSHOT_PREFIX' \
	'MIN_INTERVAL' 'KEEP_SNAPSHOTS' 'SNAPSHOT_DIR' 'last_good' \
	'after install' 'snapper -c root create' 'snapper -c root delete' \
	'findmnt -no FSTYPE /' 'btrfs subvolume show' 'WARNING:' \
	'/run/live' 'exit 0'; do
	printf '%s' "$helper" | grep -Fq -- "$needle" &&
		pass "helper handles '$needle'" ||
		fail "helper does not handle '$needle'"
done
if printf '%s' "$helper" | grep -Eq '^[[:space:]]*set -e'; then
	fail "helper uses set -e and could abort apt"
else
	pass "helper has no set -e"
fi
if printf '%s' "$helper" | grep -Eq '^[[:space:]]*exit 1([[:space:]]|$)'; then
	fail "helper exits 1 on an error"
else
	pass "helper never exits 1"
fi
# Reuse the snapper layout; do not invent a second snapshot area.
if printf '%s' "$helper" | grep -Eq 'btrfs subvolume snapshot'; then
	fail "helper creates a second snapshot layout directly"
else
	pass "helper reuses the snapper snapshot layout"
fi
if printf '%s' "$helper" | grep -Fq 'mv '; then
	fail "helper renames subvolumes"
else
	pass "helper does not rename subvolumes"
fi

# ---- hook ------------------------------------------------------------------
hook=$(cat_of /etc/apt/apt.conf.d/80celestial-pre-update-snapshot)
if printf '%s' "$hook" | grep -Fq 'DPkg::Pre-Invoke'; then
	pass "apt hook uses DPkg::Pre-Invoke"
else
	fail "apt hook does not use DPkg::Pre-Invoke"
fi
if printf '%s' "$hook" | grep -Fq '/usr/local/sbin/celestial-pre-update-snapshot'; then
	pass "apt hook calls the Celestial helper"
else
	fail "apt hook does not call the Celestial helper"
fi
if printf '%s' "$hook" | grep -Fq '|| true'; then
	pass "apt hook cannot fail an update"
else
	fail "apt hook has no failure guard"
fi

# The Debian snapper package's own 80snapper pre/post pair stays off, so one
# apt run makes only the named Celestial pre-update snapshot.
oldhook=$(cat_of /etc/apt/apt.conf.d/80snapper)
if printf '%s' "$oldhook" | grep -Eq 'DPkg::(Pre|Post)-Invoke'; then
	fail "the Debian 80snapper hook still defines a DPkg pre/post invoke"
else
	pass "the Debian 80snapper pre/post hook is disabled"
fi
snapdefault=$(cat_of /etc/default/snapper)
if printf '%s\n' "$snapdefault" | grep -Fqx 'DISABLE_APT_SNAPSHOT="yes"'; then
	pass "/etc/default/snapper sets DISABLE_APT_SNAPSHOT=\"yes\""
else
	fail "/etc/default/snapper does not set DISABLE_APT_SNAPSHOT=\"yes\""
fi

# ---- config ----------------------------------------------------------------
conf=$(cat_of /etc/celestial/pre-update-snapshot.conf)
for needle in 'SNAPSHOT_PREFIX="pre-update"' 'MIN_INTERVAL=3600' \
	'KEEP_SNAPSHOTS=5' 'SNAPSHOT_DIR="/.snapshots"' \
	'LOG_FILE="/var/log/celestial/pre-update-snapshot.log"'; do
	printf '%s' "$conf" | grep -Fqx -- "$needle" &&
		pass "config has $needle" ||
		fail "config is missing $needle"
done

# ---- documentation ---------------------------------------------------------
doc=$REPO_ROOT/doc/pre-update-snapshot/README.md
for needle in 'DPkg::Pre-Invoke' 'pre-update-' 'MIN_INTERVAL' \
	'KEEP_SNAPSHOTS' 'Celestial Recovery' 'Restore to a snapshot' \
	'/var/log/celestial/pre-update-snapshot.log' 'Limits' '80snapper'; do
	grep -Fq -- "$needle" "$doc" 2>/dev/null &&
		pass "doc covers '$needle'" ||
		fail "doc does not cover '$needle'"
done

# The snapshot must stay restorable with the existing rollback helper.
rollback=$(cat_of /usr/local/sbin/celestial-snapshot-rollback)
printf '%s' "$rollback" | grep -Fq '@snapshots/$N/snapshot' &&
	pass "rollback helper reads the same @snapshots/N/snapshot layout" ||
	fail "rollback helper layout differs"
target=$(cat_of /usr/local/sbin/celestial-recovery-target)
printf '%s' "$target" | grep -Fq '<description>' &&
	pass "recovery target lists snapshot descriptions" ||
	fail "recovery target does not read snapshot descriptions"

# ---- build wiring ----------------------------------------------------------
for f in auto/build Makefile scripts/build-iso-rootless.sh scripts/build-iso-fast.sh; do
	if grep -q 'check-pre-update-snapshot.sh' "$REPO_ROOT/$f" 2>/dev/null; then
		pass "$f runs this gate"
	else
		fail "$f does not reference scripts/check-pre-update-snapshot.sh"
	fi
done
harness=$REPO_ROOT/scripts/smoke-pre-update-snapshot.sh
if [ -f "$harness" ] && [ -x "$harness" ] && bash -n "$harness" 2>/dev/null; then
	pass "the QEMU smoke harness is present and parses"
else
	fail "scripts/smoke-pre-update-snapshot.sh is missing, not executable or has a syntax error"
fi

if [ -n "$SQUASHFS" ]; then
	status=$(cat_of /var/lib/dpkg/status)
	for pkg in snapper btrfs-progs; do
		if printf '%s\n' "$status" | grep -qx "Package: $pkg"; then
			pass "$pkg is installed in the image"
		else
			fail "$pkg is not installed in the image"
		fi
	done
fi

echo
if [ "$FAILS" -eq 0 ]; then
	echo "check-pre-update-snapshot: OK"
	exit 0
fi
echo "check-pre-update-snapshot: FAILED ($FAILS check(s))"
exit 1
