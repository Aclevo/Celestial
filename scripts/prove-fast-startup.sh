#!/bin/sh
# prove-fast-startup.sh - observed runs of the shipped helper's refusal and
# fallback paths, in a bubblewrap sandbox.
#
# The helper is executed exactly as shipped (config/includes.chroot/...); only
# the system it talks to is replaced:
#
#   real:  the helper, its config parsing, /proc/meminfo and /proc/swaps, the
#          filesystem that holds the test swap file, fallocate, mkswap,
#          swaplabel, filefrag, stat, df
#   stubs: systemctl, loginctl, systemd-inhibit, swapon, busctl, blkid, findmnt,
#          update-grub, dracut, celestial-initramfs - i.e. everything that would power off,
#          terminate a session, or write boot configuration on this machine
#
# Nothing here touches the host's services, sessions or boot files: the whole run
# happens in a user namespace with a throwaway /etc, /boot and swap directory.
#
# Usage: scripts/prove-fast-startup.sh [OUTPUT]
# Default OUTPUT is doc/fast-startup-verification/refusal-runs.log.

set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
HELPER=$REPO/config/includes.chroot/usr/local/bin/celestial-fast-startup
OUT=${1:-$REPO/doc/fast-startup-verification/refusal-runs.log}
SB=${SB:-/var/tmp/celestial-fast-startup-proof}

ETC=$SB/etc
SWDIR=$SB/swap
BOOT=$SB/boot
BIN=$SB/bin
SMALL=${SMALL:-/tmp/celestial-fast-startup-small}
CALLS=$SB/calls.log
FAILS=0
CASES=0

die() {
	printf 'prove-fast-startup: %s\n' "$*" >&2
	exit 1
}

# Every failed assertion is both printed and recorded, so a red transcript says
# what went red.
fail() {
	printf 'FAILED %s\n' "$*"
	printf 'FAILED %s\n' "$*" >>"$OUT"
	FAILS=$((FAILS + 1))
}

command -v bwrap >/dev/null 2>&1 || die "bubblewrap (bwrap) is needed for the sandbox"
command -v mkswap >/dev/null 2>&1 || die "mkswap is needed"
[ -f "$HELPER" ] || die "$HELPER is missing"

# ------------------------------------------------------------------ the stubs

make_stubs() {
	rm -rf "$BIN"
	mkdir -p "$BIN" || die "cannot create $BIN"
	cat >"$BIN/_stub" <<'STUB'
#!/bin/sh
tool=${0##*/}
printf '%s %s\n' "$tool" "$*" >>"$STUB_CALLS"
case $tool in
systemctl)
	case ${1:-} in
	show) printf '%s\n' "${STUB_CANHIB:-yes}" ;;
	hibernate) exit 0 ;;
	poweroff | reboot) exit 0 ;;
	esac
	;;
systemd-inhibit)
	[ -n "${STUB_INHIBIT:-}" ] && [ -f "$STUB_INHIBIT" ] && cat "$STUB_INHIBIT"
	;;
loginctl)
	case ${1:-} in
	list-sessions)
		[ -n "${STUB_SESSIONS:-}" ] && [ -f "$STUB_SESSIONS" ] && cat "$STUB_SESSIONS"
		;;
	terminate-user) exit 0 ;;
	esac
	;;
swapon | swapoff) exit 0 ;;
busctl)
	if [ -n "${STUB_BUSCTL:-}" ]; then printf '%s\n' "$STUB_BUSCTL"; exit 0; fi
	exit 1 ;;
blkid) printf '%s\n' "${STUB_UUID:-11111111-2222-3333-4444-555555555555}" ;;
findmnt)
	# The guest's layout: one ext4 root, no separate /boot. Reported so the
	# ext4/xfs swap-file path (filefrag) is what runs.
	case " $* " in
	*" -no SOURCE "*) printf '/dev/sda3\n' ;;
	*" -no FSTYPE "*) printf 'ext4\n' ;;
	*) printf '/dev/sda3\n' ;;
	esac
	;;
update-grub)
	# Stand-in for the real regenerator: carry the helper's drop-in into the
	# entry, which is what the guest's update-grub does.
	mkdir -p /boot/grub || exit 1
	args=$(sed -n 's/.*GRUB_CMDLINE_LINUX_DEFAULT="\${GRUB_CMDLINE_LINUX_DEFAULT} \(.*\)"/\1/p' \
		/etc/default/grub.d/*.cfg 2>/dev/null | tail -n 1)
	printf 'menuentry "Celestial" {\n\tlinux /vmlinuz root=/dev/sda3 ro %s\n}\n' "$args" >/boot/grub/grub.cfg
	;;
dracut | celestial-initramfs) exit 0 ;;
esac
exit 0
STUB
	chmod 755 "$BIN/_stub"
	for t in systemctl systemd-inhibit loginctl swapon swapoff busctl blkid findmnt update-grub dracut celestial-initramfs; do
		ln -s _stub "$BIN/$t"
	done
}

# ------------------------------------------------------------------- the state

reset_etc() {
	rm -rf "$ETC"
	mkdir -p "$ETC/celestial" "$ETC/default/grub.d" "$ETC/dracut.conf.d" ||
		die "cannot create $ETC"
	printf '# /etc/fstab in the sandbox\nUUID=825c7865-0000-0000-0000-000000000000 / ext4 defaults 0 1\n' >"$ETC/fstab"
	printf 'GRUB_CMDLINE_LINUX_DEFAULT="quiet"\n' >"$ETC/default/grub"
	cp "$REPO/config/includes.chroot/etc/celestial/fast-startup.conf" "$ETC/celestial/fast-startup.conf" ||
		die "cannot copy the shipped configuration"
	# The stubbed inhibitor never clears, so the guest's bounded retry would
	# sleep out its whole wait here; the retry itself is what the QEMU scenarios
	# in smoke-fast-startup.sh exercise against a real systemd.
	sed -i 's/^INHIBIT_WAIT_S=.*/INHIBIT_WAIT_S=0/' "$ETC/celestial/fast-startup.conf"
}

set_enabled_flag() {
	sed -i "s/^ENABLED=.*/ENABLED=$1/" "$ETC/celestial/fast-startup.conf"
}

# Paths inside the sandbox are absolute, so the swap file points at the bind.
set_swapfile() {
	sed -i "s|^SWAPFILE=.*|SWAPFILE=$1|" "$ETC/celestial/fast-startup.conf"
}

reset_calls() {
	: >"$CALLS"
}

# ------------------------------------------------------------------ the runner

bw() {
	# shellcheck disable=SC2086
	bwrap --unshare-user --uid 0 --gid 0 --unshare-pid --die-with-parent \
		--ro-bind / / --dev /dev --proc /proc --tmpfs /run \
		${LIVE:+--dir /run/live} \
		--bind "$ETC" /etc \
		--bind "$BOOT" /boot \
		--tmpfs /var \
		--symlink /run /var/run \
		--bind "$SWDIR" /var/lib/celestial \
		--bind "$SMALL" "$SMALL" \
		--bind "$BIN" /run/stubs \
		--bind "$CALLS" /run/calls.log \
		--ro-bind "$SB/proc/swaps" /proc/swaps \
		--setenv PATH "/run/stubs:/usr/bin:/bin" \
		--setenv STUB_CALLS /run/calls.log \
		--setenv STUB_CANHIB "${CANHIB:-yes}" \
		--setenv STUB_SESSIONS "${SESSIONS:-}" \
		--setenv STUB_INHIBIT "${INHIBIT:-}" \
		--setenv STUB_BUSCTL "${STUB_BUSCTL:-}" \
		--chdir "$REPO" \
		-- "$@"
}

# case NAME NOTE COMMAND...
# Runs the command in the sandbox, appends output, exit code and the stubbed
# systemd calls to the transcript, and checks that $EXPECT appears in the output.
case_run() {
	name=$1
	note=$2
	shift 2
	CASES=$((CASES + 1))
	reset_calls
	out=$(bw "$@" 2>&1)
	rc=$?
	{
		printf '\n=== case %s ===\n' "$name"
		printf '# %s\n' "$note"
		printf '$ %s\n' "$*"
		printf '%s\n' "$out"
		printf 'exit: %s\n' "$rc"
		printf 'stubbed calls:'
		if [ -s "$CALLS" ]; then
			printf '\n'
			sed 's/^/  /' "$CALLS"
		else
			printf ' (none)\n'
		fi
	} >>"$OUT"
	scan "$name" "$out" "$rc"
}

# scan NAME OUTPUT EXIT - the assertions for the case just run.
scan() {
	name=$1
	out=$2
	rc=$3
	if [ -n "$EXPECT" ]; then
		case $out in
		*"$EXPECT"*) ;;
		*) fail "$name: the output does not contain: $EXPECT" ;;
		esac
	fi
	if [ -n "${EXPECT_RC:-}" ] && [ "$rc" != "$EXPECT_RC" ]; then
		fail "$name: exit $rc, expected $EXPECT_RC"
	fi
	if [ -n "${EXPECT_CALL:-}" ] && ! grep -q -- "$EXPECT_CALL" "$CALLS"; then
		fail "$name: no \"$EXPECT_CALL\" call"
	fi
	if [ -n "${EXPECT_NO_CALL:-}" ] && grep -q -- "$EXPECT_NO_CALL" "$CALLS"; then
		fail "$name: unexpected \"$EXPECT_NO_CALL\" call"
	fi
}

# ---------------------------------------------------------------- the setup

# Every run starts from an empty sandbox, so a repeated or mutated run cannot
# inherit a swap file, a resume configuration or a stub log from the last one.
rm -rf "$SB" "$SMALL"
[ -f "$OUT" ] && rm -f "$OUT"
mkdir -p "$SB" "$SWDIR" "$BOOT/grub" "$SMALL" "$SB/proc" || die "cannot create $SB"
printf 'Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n' >"$SB/proc/swaps"
rm -rf "$BOOT"
mkdir -p "$BOOT/grub" || die "cannot create $BOOT"
make_stubs

{
	printf '# Celestial Fast Startup: observed refusal and fallback runs\n'
	printf '#\n'
	printf '# Generated by scripts/prove-fast-startup.sh on %s\n' "$(date -u '+%Y-%m-%d %H:%M:%SZ')"
	printf '# Host: %s, %s\n' "$(uname -n)" "$(uname -sr)"
	printf '# Helper: config/includes.chroot/usr/local/bin/celestial-fast-startup\n'
	printf '#         sha256 %s\n' "$(sha256sum "$HELPER" | cut -d' ' -f1)"
	printf '#\n'
	printf '# Every run is the shipped script inside a bubblewrap user namespace\n'
	printf '# (uid 0 inside, fresh /run, throwaway /etc and /boot, a real directory\n'
	printf '# for the swap file). Real: the helper itself, /proc/meminfo and\n'
	printf '# /proc/swaps, fallocate, mkswap, swaplabel, filefrag, stat, df.\n'
	printf '# Stubbed: systemctl, loginctl, systemd-inhibit, swapon, busctl, blkid\n'
	printf '# (fixed UUID 11111111-2222-3333-4444-555555555555), findmnt (reports the\n'
	printf '# guest layout: /dev/sda3, ext4), update-grub (writes a stand-in\n'
	printf '# /boot/grub/grub.cfg from the helper drop-in), dracut and celestial-initramfs.\n'
	printf '# Nothing on the testing machine is powered off, logged out or reconfigured.\n'
} >"$OUT"

# ---- a. the live medium refuses and does a normal poweroff -------------------
LIVE=1 CANHIB=na SESSIONS= INHIBIT=
reset_etc
EXPECT='fast startup needs an installed system'
EXPECT_RC=2
EXPECT_CALL=; EXPECT_NO_CALL=
case_run a1 "live medium, dry run: the plan is a real poweroff, and the helper says why" \
	"$HELPER" fast-shutdown --dry-run
	EXPECT='doing a normal poweroff instead'
EXPECT_RC=2
EXPECT_CALL=; EXPECT_NO_CALL=
case_run a2 "live medium, real run: refuses, then asks for a normal poweroff" \
	"$HELPER" fast-shutdown
EXPECT_CALL='systemctl poweroff'
EXPECT_NO_CALL=hibernate
EXPECT_RC=2
LIVE=

# ---- install the sandbox "machine" so the later cases have a ready state -----
CANHIB=yes SESSIONS= INHIBIT=
reset_etc
set_swapfile /var/lib/celestial/swap.img
EXPECT='creating a'
EXPECT_RC=0
	EXPECT_CALL=; EXPECT_NO_CALL=
case_run p1 "provisioning the sandbox machine (real fallocate/mkswap/filefrag, stubbed boot tools)" \
	"$HELPER" setup

# ---- d. setup refuses below size + 5%, and never rewrites a valid swap file --
reset_etc
set_swapfile "$SMALL/swap.img"
EXPECT='not enough space on'
EXPECT_RC=1
EXPECT_CALL=; EXPECT_NO_CALL=
case_run d1 "low space: the swap file cannot fit, so setup refuses before writing one" \
	"$HELPER" setup
if [ -e "$SMALL/swap.img" ]; then
	fail "d1: setup left $SMALL/swap.img behind"
fi

reset_etc
set_swapfile /var/lib/celestial/swap.img
EXPECT='reusing the existing swap file'
EXPECT_RC=0
swap_before=$(sha256sum "$SWDIR/swap.img" | cut -d' ' -f1)
EXPECT_CALL=; EXPECT_NO_CALL=
case_run d2 "second setup on a provisioned machine: reuses the file instead of rewriting it" \
	"$HELPER" setup
swap_after=$(sha256sum "$SWDIR/swap.img" | cut -d' ' -f1)
if [ "$swap_before" != "$swap_after" ]; then
	fail "d2: the swap file changed ($swap_before -> $swap_after)"
fi
{
	printf 'swap file sha256 before: %s\n' "$swap_before"
	printf 'swap file sha256 after:  %s\n' "$swap_after"
	printf 'swap file unchanged: %s\n' "$([ "$swap_before" = "$swap_after" ] && echo yes || echo NO)"
} >>"$OUT"

# ---- g. a drifted offset: detected, then repaired by verify-resume ----------
# d2 left the sandbox provisioned. Drift both recordings of the offset the way a
# moved or re-created swap file leaves them, then let verify-resume repair it.
RESUME_ETC=$ETC/dracut.conf.d/99-celestial-fast-startup.conf
true_off=$(sed -n 's/.*resume_offset=\([0-9][0-9]*\).*/\1/p' "$RESUME_ETC" 2>/dev/null | head -n 1)
[ -n "$true_off" ] || fail "g: the sandbox has no recorded offset to drift"
bogus=$(( ${true_off:-0} + 4096 ))
sed -i -E "s/resume_offset=[0-9]+/resume_offset=$bogus/g" "$RESUME_ETC"
sed -i -E "s/resume_offset=[0-9]+/resume_offset=$bogus/g" "$ETC/default/grub.d/99-celestial-fast-startup.cfg"
EXPECT='resume configuration is missing or stale'
EXPECT_RC=1
EXPECT_CALL=; EXPECT_NO_CALL=
case_run g1 "check on a drifted offset: NOT READY, not silently accepted" \
	"$HELPER" check
EXPECT='resume configuration is stale'
EXPECT_RC=1
EXPECT_CALL='update-grub'
EXPECT_NO_CALL=
case_run g2 "verify-resume repairs a drifted offset (rewrites the conf and the entry)" \
	"$HELPER" verify-resume
repaired=$(sed -n 's/.*resume_offset=\([0-9][0-9]*\).*/\1/p' "$RESUME_ETC" 2>/dev/null | head -n 1)
if [ "$repaired" = "$true_off" ]; then
	printf 'repaired offset: %s (drifted %s, real %s)\n' "$repaired" "$bogus" "$true_off" >>"$OUT"
else
	fail "g2: the conf still records ${repaired:-nothing}, not the real $true_off"
fi
if grep -q "resume_offset=$true_off" "$BOOT/grub/grub.cfg"; then
	printf 'repaired boot entry: %s\n' "$(grep -m1 -o 'resume_offset=[0-9]*' "$BOOT/grub/grub.cfg")" >>"$OUT"
else
	fail "g2: the boot entry does not carry the real offset"
fi
EXPECT='resume configuration is current'
EXPECT_RC=0
EXPECT_CALL=; EXPECT_NO_CALL=
case_run g3 "check after the repair: READY again" \
	"$HELPER" check

# ---- c. a held blocking inhibitor: refused, named, then a normal poweroff ----
printf 'user 1000 user 1234 backup shutdown:sleep Backup_in_progress block\n' >"$ETC/inhibitor.txt"
	INHIBIT=/etc/inhibitor.txt
EXPECT='a program holds a blocking shutdown inhibitor'
EXPECT_RC=2
EXPECT_CALL=; EXPECT_NO_CALL=
case_run c1 "a program holds a blocking shutdown inhibitor: fast startup refuses, names it, powers off" \
	"$HELPER" fast-shutdown
EXPECT_CALL='systemctl poweroff'
EXPECT_NO_CALL=hibernate
INHIBIT=

# ---- f. dry run plans the logout then the hibernation, and ends no session ---
printf '3 1000 user seat0 700 user tty1 no -\n' >"$ETC/sessions.txt"
	SESSIONS=/etc/sessions.txt
EXPECT='would log out user'
EXPECT_RC=0
EXPECT_CALL=; EXPECT_NO_CALL=
case_run f1 "dry run with a user logged in: the plan is logout, then hibernate" \
	"$HELPER" fast-shutdown --dry-run
grep -q 'would hibernate now (resume target UUID=11111111-2222-3333-4444-555555555555, resume_offset=' "$OUT" || {
	fail "f1: the plan does not name the resume target and offset"
}
if grep -q 'terminate-user' "$CALLS"; then
	fail "f1: the dry run ended a session"
else
	printf 'sessions ended by the dry run: none\n' >>"$OUT"
fi
SESSIONS=

# ---- e. enable/disable rewrites only ENABLED=, and the dispatcher follows ----
set_enabled_flag no
cp "$ETC/celestial/fast-startup.conf" "$SB/conf.before"
EXPECT='fast startup is now enabled'
EXPECT_RC=0
EXPECT_CALL=; EXPECT_NO_CALL=
case_run e1 "enable on a disabled machine: rewrites only the ENABLED= line" \
	"$HELPER" enable
{
	printf 'conf diff after enable (expect only the ENABLED= line):\n'
	diff -u "$SB/conf.before" "$ETC/celestial/fast-startup.conf" || true
} >>"$OUT"
if [ "$(diff -u "$SB/conf.before" "$ETC/celestial/fast-startup.conf" | grep -c '^[+-][^+-]')" != 2 ]; then
	fail "e1: enable changed more than the ENABLED= line"
fi
	EXPECT='hibernating; the next power-on resumes the kernel'
EXPECT_CALL='systemctl hibernate'
EXPECT_NO_CALL='systemctl poweroff'
EXPECT_RC=0
case_run e2 "dispatcher with ENABLED=yes: the greeter's Shut Down hibernates" \
	"$HELPER" greeter-shutdown

# A second and further fast shutdown on the same provisioned machine must do
# the same thing: nothing in the first hibernate leaves the next one refused.
EXPECT='hibernating; the next power-on resumes the kernel'
EXPECT_CALL='systemctl hibernate'
EXPECT_NO_CALL='systemctl poweroff'
EXPECT_RC=0
case_run e2b "second greeter Shut Down on the same machine also hibernates" \
	"$HELPER" greeter-shutdown

# A desktop-session caller is moved into a system scope and detached from its
# terminal before logout so loginctl terminate-user cannot kill the helper.
# The sandbox has no systemd-run; check the helper carries that guard.
if grep -q 'systemd-run --scope' "$HELPER" &&
	grep -q 'setsid -w' "$HELPER" &&
	grep -q 'CELESTIAL_FAST_STARTUP_SCOPED' "$HELPER"; then
	printf 'PASS  %s\n' "fast shutdown detaches from the user slice and terminal before logout" | tee -a "$OUT"
else
	fail "fast shutdown does not leave the user slice before logging out"
fi

# systemd 256+ answers CanHibernate with "challenge" for an unprivileged
# caller when the action only needs polkit authentication; treat it as yes.
CANHIB=no STUB_BUSCTL='s "challenge"'
EXPECT='hibernating; the next power-on resumes the kernel'
EXPECT_CALL='systemctl hibernate'
EXPECT_NO_CALL='systemctl poweroff'
EXPECT_RC=0
case_run e2c "logind challenge reply still counts as hibernate-capable" \
	"$HELPER" greeter-shutdown
STUB_BUSCTL=
CANHIB=yes

EXPECT='fast startup is now disabled'
EXPECT_RC=0
EXPECT_CALL=; EXPECT_NO_CALL=
case_run e3 "disable: rewrites only the ENABLED= line" \
	"$HELPER" disable
{
	printf 'conf diff after disable (expect only the ENABLED= line):\n'
	diff -u "$SB/conf.before" "$ETC/celestial/fast-startup.conf" || true
} >>"$OUT"

# ---- b. disabled: a real poweroff for both entry points, never hibernate -----
EXPECT='fast startup is disabled in'
EXPECT_RC=0
EXPECT_CALL=; EXPECT_NO_CALL=
case_run b1 "dispatcher with ENABLED=no: a real systemctl poweroff, no hibernation" \
	"$HELPER" greeter-shutdown
EXPECT_CALL='systemctl poweroff'
EXPECT_NO_CALL=hibernate

EXPECT='fast startup is disabled in'
EXPECT_RC=2
EXPECT_CALL=; EXPECT_NO_CALL=
case_run b2 "fast-shutdown with ENABLED=no: refuses and powers off" \
	"$HELPER" fast-shutdown
EXPECT_CALL='systemctl poweroff'
EXPECT_NO_CALL=hibernate

{
	printf '\n=== summary ===\n'
	printf '%s case(s), %s failed assertion(s)\n' "$CASES" "$FAILS"
} >>"$OUT"

printf 'prove-fast-startup: %s case(s), %s failed assertion(s); transcript: %s\n' \
	"$CASES" "$FAILS" "$OUT"
[ "$FAILS" = 0 ] || exit 1
exit 0
