#!/bin/bash
# Prove Celestial Fast Startup end to end on an installed system, in QEMU.
#
# Hibernation needs an installed system with a disk swap, so it is not part of
# the live smoke run (scripts/smoke-harness.sh) and not part of `make check`.
# This harness is slow (a full unattended install plus one memory write) and
# opt-in:
#
#   scripts/smoke-fast-startup.sh iso/celestial-5.3.0-debian-trixie-amd64.iso
#   scripts/smoke-fast-startup.sh -m 2048 -s 16 -k path/to.iso
#   scripts/smoke-fast-startup.sh -d /var/tmp/cfs-disk.img path/to.iso  # reuse an install
#   scripts/smoke-fast-startup.sh --self-test      # fixtures only, no ISO or QEMU
#   scripts/smoke-fast-startup.sh --print-preseed  # show the d-i preseed
#   scripts/smoke-fast-startup.sh --dry-run path/to.iso   # print the QEMU commands
#   scripts/smoke-fast-startup.sh --stock-iso debian-netinst.iso  # no Celestial ISO
#   scripts/smoke-fast-startup.sh --celestial-iso celestial-5.3.0.iso  # released image
#   scripts/smoke-fast-startup.sh --cycles 3 path/to.iso          # repeat the cycle
#   scripts/smoke-fast-startup.sh --scenario all --live-iso live.iso netinst.iso
#                                  # every refusal/fallback path in real guests
#
# Phases:
#   1. unattended d-i install onto a virtual disk. The ISO is built with
#      --debian-installer live, so live-installer copies the live filesystem to
#      the target: the installed system carries /usr/local/bin/celestial-fast-startup.
#      Both recipes install without a swap partition, so the helper has to
#      provision its own swap file: that is the only path that produces a
#      resume_offset=, and d-i's own swap partition would otherwise leave a
#      resume configuration behind and hide whether setup did anything.
#      --celestial-iso drives the released Celestial image through its own
#      live-installer instead, and drops this tree's helper and its wiring into
#      the target: a hybrid of the 5.0.0 image and the code under test, not a
#      sealed Celestial build.
#   2. boot the installed disk, run `celestial-fast-startup setup` and print the
#      configuration it wrote, then run `fast-shutdown` (hibernation is forced to
#      power-off mode so the VM stops instead of trying ACPI S4).
#   3. boot the same disk again and assert dmesg shows the kernel resuming from
#      the image (`PM: ... Image signature found` / `Image loading done`), that
#      the boot loader's entry carries the resume= the helper wrote, and that the
#      login screen came back.
#
# The hibernation image is only valid if phases 2 and 3 use the same QEMU machine
# arguments (same RAM, devices and machine type), so both are built in one place.
#
# Exit 0 only when the resume is seen. -k keeps the work directory (preseed,
# serial logs, guest reports) and the disk image.
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MEM=${SMOKE_MEM:-2048}
DISK_GIB=${SMOKE_DISK_GIB:-16}
PORT=${SMOKE_PORT:-8098}
KEEP=${SMOKE_KEEP:-0}
INSTALL_TIMEOUT=${SMOKE_INSTALL_TIMEOUT:-3600}
BOOT_TIMEOUT=${SMOKE_BOOT_TIMEOUT:-1200}
HIBERNATE_TIMEOUT=${SMOKE_HIBERNATE_TIMEOUT:-900}
ISO=
DISK=
SELF_TEST=0
PRINT_PRESEED=0
DRY=0
STOCK=0
CELESTIAL=0
CYCLES=${SMOKE_CYCLES:-2}
SCENARIOS=()
LIVE_ISO=
EXTRA_DRIVES=()

# --scenario takes a name, a comma-separated list, or "all". Defined here so the
# option loop below can use it; the scenarios themselves are further down.
scen_select() { # scen_select LIST
	local s old_ifs=$IFS
	IFS=,
	for s in $1; do
		case $s in
		all) SCENARIOS=(greeter disabled inhibitor lowspace btrfs lockdown badoffset drift prepstale initrd live) ;;
		greeter | disabled | inhibitor | lowspace | btrfs | lockdown | badoffset | drift | prepstale | initrd | live)
			SCENARIOS+=("$s")
			;;
		'') ;;
		*)
			die "unknown scenario '$s' (greeter, disabled, inhibitor, lowspace, btrfs, lockdown, badoffset, drift, prepstale, initrd, live, all)"
			;;
		esac
	done
	IFS=$old_ifs
}

usage() {
	# The file's leading comment block, so --help cannot drift from it.
	awk 'NR == 1 { next } /^set -u$/ { exit } { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}" >&2
	exit 2
}

say() { printf 'fast-startup: %s\n' "$*"; }
die() {
	printf 'fast-startup: %s\n' "$*" >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case $1 in
	-m | --memory)
		[ $# -ge 2 ] || usage
		MEM=$2
		shift 2
		;;
	-s | --disk-gib)
		[ $# -ge 2 ] || usage
		DISK_GIB=$2
		shift 2
		;;
	-p | --port)
		[ $# -ge 2 ] || usage
		PORT=$2
		shift 2
		;;
	-t | --install-timeout)
		[ $# -ge 2 ] || usage
		INSTALL_TIMEOUT=$2
		shift 2
		;;
	-d | --disk)
		[ $# -ge 2 ] || usage
		DISK=$2
		shift 2
		;;
	-k | --keep) KEEP=1; shift ;;
	--self-test) SELF_TEST=1; shift ;;
	--print-preseed) PRINT_PRESEED=1; shift ;;
	--dry-run) DRY=1; shift ;;
	--stock-iso) STOCK=1; shift ;;
	--celestial-iso) CELESTIAL=1; shift ;;
	--cycles)
		[ $# -ge 2 ] || usage
		CYCLES=$2
		shift 2
		;;
	--scenario)
		[ $# -ge 2 ] || usage
		scen_select "$2"
		shift 2
		;;
	--live-iso)
		[ $# -ge 2 ] || usage
		LIVE_ISO=$2
		shift 2
		;;
	-h | --help) usage ;;
	-*) die "unknown option: $1 (see --help)" ;;
	*)
		[ -z "$ISO" ] || die "only one ISO can be given (got '$ISO' and '$1')"
		ISO=$1
		shift
		;;
	esac
done

case $MEM in '' | *[!0-9]*) die "--memory must be a number of MiB" ;; esac
case $DISK_GIB in '' | *[!0-9]*) die "--disk-gib must be a number" ;; esac
case $PORT in '' | *[!0-9]*) die "--port must be a number" ;; esac
case $CYCLES in '' | *[!0-9]*) die "--cycles must be a number" ;; esac
[ "$CYCLES" -ge 1 ] || die "--cycles must be at least 1"
[ "$STOCK" = 1 ] && [ "$CELESTIAL" = 1 ] &&
	die "--stock-iso and --celestial-iso are different installers; pick one"

# Guest network. A minimal d-i install does not always get its own IPv4 lease at
# boot, and every step below uploads a report, so each step takes care of it.
# A stock install brings the link up with dhcpcd; a Celestial image runs
# NetworkManager, so its own lease is usually there and dhclient is the fallback.
# A boot can reach its login prompt before the DHCP lease arrives, and `ip -4
# addr show` always lists loopback's 127.0.0.1 - so the wait has to look at a
# real interface, and ask ifup to bring one up when none has an address yet.
NETUP='ip -4 -brief addr show 2>/dev/null | grep -v "^lo " | grep -q "inet " || ifup -a >/dev/null 2>&1 || true; for _n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do ip -4 -brief addr show 2>/dev/null | grep -v "^lo " | grep -q "inet " && break; sleep 2; done; grep -q nameserver /etc/resolv.conf 2>/dev/null || printf "nameserver 10.0.2.3\n" >>/etc/resolv.conf;'

# The two steps a boot runs, as the commands typed into its console. Each ends by
# POSTing a report to scripts/smoke-serve.py; scripts/smoke-console.py waits for
# that file, so a hung guest fails the step instead of hanging the run. The
# argument is the report's name, which keeps one cycle's evidence from
# overwriting another's. The boot loader's resume= is reported as one tagged
# line, so an assertion cannot match a resume= printed for something else.
step_diag() { # step_diag REPORT_NAME
	cat <<EOF
$NETUP  { echo "== cmdline =="; cat /proc/cmdline; echo "== medium =="; grep -q boot=live /proc/cmdline && echo LIVE-MEDIUM || echo INSTALLED; echo "== net =="; ip -4 -brief addr 2>&1; echo "== swap =="; swapon --show; cat /proc/swaps; echo "== install log =="; cat /root/celestial-inject.log 2>&1; echo "== power =="; cat /sys/power/state 2>&1; cat /sys/power/disk 2>&1; grep -E '^(SwapTotal|SwapFree|MemTotal)' /proc/meminfo; swapon --show --bytes 2>&1; echo "== logind =="; echo "resume_sysfs=\$(cat /sys/power/resume 2>&1) offset=\$(cat /sys/power/resume_offset 2>&1)"; echo "call=\$(busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate 2>&1)"; echo "== grub =="; awk '/^menuentry /{n++} n==1 && /^[[:space:]]*linux /{print "entry0=" \$0; exit}' /boot/grub/grub.cfg; echo "entries=\$(grep -c '^menuentry ' /boot/grub/grub.cfg)"; grep -m1 '^set default' /boot/grub/grub.cfg; echo "env=\$(cat /boot/grub/grubenv 2>/dev/null | tr '\\n' ' ')"; grep -n 'grub.d' /etc/default/grub | head -3; echo "dropin=\$(tr '\\n' '|' < /etc/default/grub.d/99-celestial-fast-startup.cfg 2>&1)"; echo "== previous attempt =="; cat /root/fast-startup.log 2>&1; echo "pre_swap=\$(swapon --show --noheadings 2>/dev/null | wc -l)"; echo "pre_can=\$(busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate 2>&1)"; echo "pre_resume=\$(sed -n 's/^RESUME=//p' /etc/celestial/resume.conf 2>/dev/null | head -1)"; echo "== dry-run before setup =="; celestial-fast-startup fast-shutdown --dry-run; echo "dryrun_rc=\$?"; echo "== setup =="; celestial-fast-startup setup; echo "setup_rc=\$?"; echo "== status =="; celestial-fast-startup status; echo "status_rc=\$?"; echo "== resume conf =="; cat /etc/celestial/resume.conf 2>&1; echo "== fstab =="; cel_f=\$(grep -m1 '/var/lib/celestial/swap.img' /etc/fstab); echo "fstab_swap=\${cel_f:-MISSING}"; echo "== grub drop-in =="; cat /etc/default/grub.d/99-celestial-fast-startup.cfg 2>&1; echo "== grub cfg =="; cel_r=\$(grep -m1 -oE 'resume=[^ ]*' /boot/grub/grub.cfg); echo "grub_resume=\${cel_r#resume=}"; cel_o=\$(grep -m1 -oE 'resume_offset=[0-9]+' /boot/grub/grub.cfg); echo "grub_offset=\${cel_o#resume_offset=}"; echo "== dry-run after setup =="; celestial-fast-startup fast-shutdown --dry-run; echo "dryrun2_rc=\$?"; echo "== check =="; celestial-fast-startup check; echo "check_rc=\$?"; echo "== sessions =="; loginctl list-sessions --no-legend; echo "session_users=\$(loginctl list-sessions --no-legend | awk '{print \$3}' | tr '\\n' ' ')"; } >/tmp/fast-startup-step.txt 2>&1; curl -s -X POST --data-binary @/tmp/fast-startup-step.txt http://10.0.2.2:$PORT/up/$1
EOF
}

step_resume_report() { # step_resume_report REPORT_NAME
	cat <<EOF
sleep 10; $NETUP { echo "== cmdline =="; cat /proc/cmdline; echo "== grub cfg =="; cel_r=\$(grep -m1 -oE 'resume=[^ ]*' /boot/grub/grub.cfg); echo "grub_resume=\${cel_r#resume=}"; echo "== dmesg =="; dmesg | grep -iE "PM:|hibernat|resume" | head -30; echo "== uptime =="; uptime; echo "== attempt log =="; cat /root/fast-startup.log 2>&1; echo "== sddm =="; systemctl is-active sddm; systemctl is-enabled sddm 2>&1; echo "== sessions =="; loginctl list-sessions --no-legend; echo "session_users=\$(loginctl list-sessions --no-legend | awk '{print \$3}' | tr '\\n' ' ')"; } >/tmp/fast-startup-step.txt 2>&1; curl -s -X POST --data-binary @/tmp/fast-startup-step.txt http://10.0.2.2:$PORT/up/$1
EOF
}

# The helper's output has to reach the serial console (so the harness can see it
# and a failed attempt leaves a reason behind) and survive the power-off, so it
# is teed to /root instead of /tmp. It runs from a subshell after a delay, so
# the report below is posted while the shell is still able to run curl.
step_hibernate() { # step_hibernate REPORT_NAME
	cat <<EOF
mkdir -p /etc/systemd/sleep.conf.d; printf "[Sleep]\nHibernateMode=shutdown\n" > /etc/systemd/sleep.conf.d/90-hibernate-test.conf; echo shutdown > /sys/power/disk; (sleep 8; celestial-fast-startup fast-shutdown) 2>&1 | tee /root/fast-startup.log & sleep 1; curl -s -X POST --data ok http://10.0.2.2:$PORT/up/$1
EOF
}

# ---- the steps the scenarios type into a guest ------------------------------
# A long command typed into the serial console loses characters when the guest is
# busy: its UART has no flow control, and the login prompt appears before the
# boot's own output has drained. So the guest fetches each step from the server
# the harness already runs and executes it - one short console line, and the
# output still lands in the console transcript and in the guest's own log.

guest_script() { # guest_script NAME BODY  (the guest fetches NAME.sh)
	printf '%s\n' "$2" >"$WORK/http/root/$1.sh" ||
		die "cannot write the guest script $1.sh"
	printf 'ifup -a >/dev/null 2>&1; for _n in 1 2 3 4 5 6 7 8 9 10 11 12; do curl -fsS -o /tmp/%s.sh http://10.0.2.2:%s/%s.sh && break; sleep 2; done; sh /tmp/%s.sh\n' \
		"$1" "$PORT" "$1" "$1"
}

# Provision (idempotently) and report. check_before=0 means an earlier boot
# already provisioned the disk, so setup - which regenerates the initramfs - is
# not run again. The helper is refreshed from this tree, so a run that reuses an
# installed disk (-d) tests the code in the working tree, not the copy the
# installer left behind.
step_prep() { # step_prep REPORT
	local name body
	name=$(basename "$1" .txt)
	body=$(cat <<EOF
mkdir -p /var/log/journal
systemctl restart systemd-journald >/dev/null 2>&1 || true
curl -fsS -o /usr/local/bin/celestial-fast-startup http://10.0.2.2:$PORT/helper 2>/dev/null && chmod 0755 /usr/local/bin/celestial-fast-startup || true
{ echo "== cmdline =="; cat /proc/cmdline
if celestial-fast-startup check >/tmp/cfs-check.txt 2>&1; then
	echo check_before=0
else
	echo check_before=1
	celestial-fast-startup setup 2>&1
	echo setup_rc=\$?
fi
echo "== check =="; celestial-fast-startup check 2>&1; echo "check_rc=\$?"
echo "== fstab =="; grep -n swap /etc/fstab 2>&1
echo "== resume conf =="; cat /etc/celestial/resume.conf 2>&1
echo "== grub =="; grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg 2>&1
sync
} >/tmp/cfs-prep.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-prep.txt http://10.0.2.2:$PORT/up/$1
EOF
)
	guest_script "$name" "$body"
}

# Run a command for real: its output reaches the console and /root/scen-NAME.log.
# The console transcript survives a poweroff, and the log is read back on the next
# boot; the report upload is best-effort because the command may power the
# machine off before it can be sent.
scen_act_step() { # scen_act_step NAME COMMAND
	local body
	body=$(cat <<EOF
{ echo "== cmdline =="; cat /proc/cmdline; echo "== act $1 =="; $2 ; echo "scenario_rc=\$?"; } 2>&1 | tee /root/scen-$1.log
sync
curl -s -m 10 -X POST --data-binary @/root/scen-$1.log http://10.0.2.2:$PORT/up/scen-$1-act || true
EOF
)
	guest_script "act-$1" "$body"
}

# The boot after a scenario: did the kernel resume, is the login screen back, and
# what does the previous boot's journal say about how the machine went down? The
# cleanup runs first, and sync is what makes it survive: the harness stops QEMU
# once this report arrives, and an unsynced guest write would be lost.
step_scen_verify() { # step_scen_verify NAME REPORT [CLEANUP]
	local body
	body=$(cat <<EOF
sleep 8
${3:-}
{ echo "== cmdline =="; cat /proc/cmdline
echo "== dmesg =="; dmesg | grep -iE "PM:|hibernat" | head -30
echo "== check =="; celestial-fast-startup check 2>&1; echo "check_rc=\$?"
echo "== sddm =="; systemctl is-active sddm 2>&1
echo "== sessions =="; loginctl list-sessions --no-legend 2>&1
echo "== scenario log =="; cat /root/scen-$1.log 2>&1
echo "== previous boot =="; journalctl -b -1 --no-pager -o cat 2>&1 | grep -iE "shutting down|powering off|poweroff|hibernat|inhibit|lockdown" | tail -25
echo "== config =="; grep -E '^(ENABLED|SWAPFILE)=' /etc/celestial/fast-startup.conf 2>&1
sync
} >/tmp/cfs-verify.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-verify.txt http://10.0.2.2:$PORT/up/$2
EOF
)
	guest_script "verify-$1" "$body"
}

# What the live guest runs: fetch this tree's helper (the published image
# predates it), show that this really is a live medium, then shut down for real.
live_act_step() {
	local body
	body=$(cat <<EOF
PATH=\$PATH:/sbin:/usr/sbin; export PATH
curl -fsS -o /tmp/cfs http://10.0.2.2:$PORT/helper && chmod 0755 /tmp/cfs
echo "== live =="
grep -qw boot=live /proc/cmdline && echo LIVE-CMDLINE
ls -d /run/live 2>&1
swapon --show 2>&1
echo "== act live =="
{ sudo -n /tmp/cfs fast-shutdown; echo "scenario_rc=\$?"; } 2>&1 | tee /tmp/scen-live.log
EOF
)
	guest_script live "$body"
}

# ---------------------------------------------------------------- preseed (d-i)

print_preseed() {
	cat <<-EOF
		### Celestial Fast Startup test: unattended d-i preseed
		# Fetched by the installer from http://10.0.2.2:$PORT/preseed.cfg.

		d-i debian-installer/locale string en_US.UTF-8
		d-i debian-installer/framebuffer boolean false
		d-i keyboard-configuration/xkb-keymap select us
		d-i keyboard-configuration/layoutcode string us

		# Network is only used to fetch this preseed (and, for --stock-iso, the
		# packages and the helper).
		d-i netcfg/enable boolean true
		d-i netcfg/choose_interface select auto
		d-i netcfg/dhcp_timeout string 60
		d-i netcfg/get_hostname string celestial-fs
		d-i netcfg/get_domain string unassigned-domain

		d-i hw-detect/load_firmware boolean true
		# A serial getty on the installed system, so the console can be driven
		# after the install. The helper's GRUB drop-in only touches resume=.
		d-i debian-installer/add-kernel-opts string console=ttyS0,115200
		d-i clock-setup/utc boolean true
		d-i time/zone string UTC
		d-i clock-setup/ntp boolean false

		pkgsel pkgsel/upgrade select none
		popularity-contest popularity-contest/participate boolean false
	EOF
	if [ "$STOCK" = 1 ]; then
		# A stock Debian installer has no Celestial live rootfs to copy: the
		# base system comes from a mirror, and the helper and its config are
		# fetched from this harness and dropped into the target.
		cat <<-EOF
			d-i mirror/country string manual
			d-i mirror/http/hostname string deb.debian.org
			d-i mirror/http/directory string /debian
			d-i mirror/http/proxy string
			d-i apt-setup/use_mirror boolean true
			d-i pkgsel/include string curl
				# One line, no quoting: d-i passes the value to a shell of its own and
			# mangles nested quotes. The script it fetches does the rest.
			d-i preseed/late_command string wget -q -O /target/root/stock-setup.sh http://10.0.2.2:$PORT/stock-setup.sh && in-target sh /root/stock-setup.sh

		EOF
	elif [ "$CELESTIAL" = 1 ]; then
		# The released Celestial image is built with --debian-installer live, so
		# its own d-i copies the image's live filesystem onto the disk. The 5.0.0
		# image predates Fast Startup, so this tree's helper and its wiring are
		# fetched from this harness into the target afterwards: a hybrid of the
		# released image and the code under test.
		cat <<-EOF
			live-installer/enable boolean true
			d-i apt-setup/use_mirror boolean false
			d-i apt-setup/non-free boolean false
			d-i apt-setup/contrib boolean false

			# The copied rootfs already carries the live account; creating another
			# one here would collide with it.
			d-i passwd/make-user boolean false

			# One line, no quoting: d-i passes the value to a shell of its own and
			# mangles nested quotes. The script it fetches does the rest.
			d-i preseed/late_command string wget -q -O /target/root/celestial-inject.sh http://10.0.2.2:$PORT/celestial-inject.sh && in-target sh /root/celestial-inject.sh

		EOF
	else
		cat <<-EOF
			# The ISO is built with --debian-installer live, so live-installer copies
			# the live filesystem (including the fast-startup helper) to the target.
			live-installer/enable boolean true

			# The live filesystem is copied, not fetched, so no mirror is needed.
			d-i apt-setup/use_mirror boolean false
			d-i apt-setup/non-free boolean false
			d-i apt-setup/contrib boolean false
		EOF
	fi
	# Every mode installs without a swap partition, so the helper has to provision
	# its own swap file - the path an install on a swap-less disk takes, and the
	# only one that produces a resume_offset=. A swap partition would also make
	# d-i write the resume configuration itself (see the dry-run assertion).
	swap_stanza=
	cat <<-EOF

		d-i passwd/root-login boolean true
		d-i passwd/root-password password celestial
		d-i passwd/root-password-again password celestial
		d-i passwd/user-fullname string Celestial Test
		d-i passwd/username string user
		d-i passwd/user-password password live
		d-i passwd/user-password-again password live
		d-i passwd/user-default-groups string audio cdrom video plugdev netdev powerdev

		# A dedicated /boot, the rest as /, and a swap partition large enough to
		# hold a hibernation image (300% of RAM, at least 1 GiB). One line: d-i
		# joins backslash continuations, but the continuation's indentation stays
		# inside the value, so the recipe is written without any.
		d-i partman-auto/method string regular
		d-i partman-auto/disk string /dev/vda
		d-i partman-auto/choose_recipe select celestial
		d-i partman-auto/expert_recipe string celestial :: 512 512 1024 ext4 \$primary{ } \$bootable{ } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ /boot } . 4096 4096 -1 ext4 method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ / } .$swap_stanza
		d-i partman/confirm_write_new_label boolean true
		d-i partman/choose_partition select finish
		d-i partman/confirm boolean true
		d-i partman/confirm_nooverwrite boolean true
		# The recipe has no swap partition on purpose; partman asks about that and
		# would otherwise stop the unattended install on its dialog.
		d-i partman-basicfilesystems/no_swap boolean false

		d-i grub-installer/only_debian boolean true
		d-i grub-installer/with_other_os boolean false
		d-i grub-installer/bootdev string /dev/vda
		d-i finish-install/reboot_in_progress note
		d-i cdrom-detect/eject boolean false
	EOF
}

# ------------------------------------------------------------ resume evidence
# Read dmesg (or a guest report containing it) on stdin and say whether this
# boot resumed from a hibernation image.
resume_verdict() {
	text=$(cat)
	# The kernel prints "Image signature found" / "Loading image data pages"
	# before it restores the saved memory - and dmesg is part of that restored
	# memory, so those lines are gone once the resume has happened. What stays
	# in dmesg is the pre-hibernation "hibernation entry" together with the
	# "hibernation exit" printed after the restore: that pair is the evidence
	# (measured on Debian 13, kernel 6.12). A boot that found no image has
	# neither, or an "Image not found".
	case $text in
	*"hibernation entry"*"hibernation exit"* | *"Image signature found"* | *"Image loading done"* | *"Loading image data pages"*)
		printf 'RESUMED\n'
		;;
	*"Image mismatch"* | *"Image not found"*)
		printf 'MISMATCH\n'
		;;
	*) printf 'NO-IMAGE\n' ;;
	esac
}

self_test() {
	local fails=0 got
	expect() { # expect LABEL WANT TEXT
		got=$(printf '%s\n' "$3" | resume_verdict)
		if [ "$got" = "$2" ]; then
			printf 'PASS  %s\n' "$1"
		else
			printf 'FAIL  %s (wanted %s, got %s)\n' "$1" "$2" "$got"
			fails=$((fails + 1))
		fi
	}
	expect "dmesg pair from a resumed boot" RESUMED \
		"[   39.893169] PM: hibernation: hibernation entry
[   40.563985] PM: hibernation: Creating image:
[    4.032462] PM: hibernation: Basic memory bitmaps freed
[    4.033046] PM: hibernation: hibernation exit"
	expect "kernel 6.x resume message" RESUMED \
		"PM: hibernation: Image signature found, resuming"
	expect "older resume message" RESUMED \
		"PM: Image loading done"
	expect "loading pages" RESUMED \
		"PM: Loading image data pages (500000 pages)"
	expect "architecture mismatch" MISMATCH \
		"PM: hibernation: Image mismatch: architecture specific data"
	expect "no image" NO-IMAGE \
		"Linux version 6.12.0-amd64 (debian-kernel@lists.debian.org)"
	expect "image not found" MISMATCH \
		"PM: Image not found (code -22)"

	echo
	# Both preseeds: the mode decides where the installed system gets its
	# packages, so each variant is asserted on the lines that tell them apart.
	eq() { # eq LABEL NEEDLE TEXT
		if printf '%s\n' "$3" | grep -qF -- "$2"; then
			printf 'PASS  %s\n' "$1"
		else
			printf 'FAIL  %s (missing %s)\n' "$1" "$2"
			fails=$((fails + 1))
		fi
	}
	not_eq() { # not_eq LABEL NEEDLE TEXT
		if printf '%s\n' "$3" | grep -qF -- "$2"; then
			printf 'FAIL  %s (unexpected %s)\n' "$1" "$2"
			fails=$((fails + 1))
		else
			printf 'PASS  %s\n' "$1"
		fi
	}
	live=$(STOCK=0; print_preseed)
	stock=$(STOCK=1; print_preseed)
	eq "the Celestial image is installed with live-installer" "live-installer/enable boolean true" "$live"
	eq "the Celestial preseed needs no mirror" "apt-setup/use_mirror boolean false" "$live"
	eq "the stock preseed installs from a mirror" "apt-setup/use_mirror boolean true" "$stock"
	eq "the stock preseed installs curl for the helper" "pkgsel/include string curl" "$stock"
	eq "the stock preseed provisions the helper" "stock-setup.sh" "$stock"
	not_eq "the recipe leaves out the swap partition" "linux-swap" "$live"
	not_eq "the stock install leaves out the swap partition" "linux-swap" "$stock"
	eq "the boot partition is in the recipe" "mountpoint{ /boot }" "$live"
	eq "root user login is allowed" "passwd/root-login boolean true" "$live"
	eq "the preseed is fetched from the harness" "10.0.2.2:" "$live"
	eq "the test user exists" "passwd/username string user" "$live"
	eq "the installed system keeps a serial console" "console=ttyS0,115200" "$live"

	# The report name is a parameter, not a substitution in the step text, so
	# the guest's upload and the harness's wait always agree.
	eq "the diagnostics report is named per cycle" "/up/phase2-9.txt" "$(step_diag phase2-9.txt)"
		eq "the resume report is named per cycle" "/up/phase3-9.txt" "$(step_resume_report phase3-9.txt)"
	# Scenarios fetch their steps from the harness instead of having them typed:
	# the console line stays short, and the served script carries the report name.
	local work
	work=$(mktemp -d) || exit 1
	mkdir -p "$work/http/root"
	WORK=$work
	eq "the preparation step is fetched, not typed" "scen-prep-9.sh" "$(step_prep scen-prep-9.txt)"
	eq "the preparation script uploads the named report" "/up/scen-prep-9.txt" "$(cat "$work/http/root/scen-prep-9.sh")"
	eq "a scenario's action step is fetched, not typed" "act-9.sh" "$(scen_act_step 9 true)"
	eq "a scenario's action script uploads the named report" "/up/scen-9-act" "$(cat "$work/http/root/act-9.sh")"
	eq "the verify step is fetched, not typed" "verify-9.sh" "$(step_scen_verify 9 scen-verify-9.txt)"
	eq "the verify script uploads the named report" "/up/scen-verify-9.txt" "$(cat "$work/http/root/verify-9.sh")"
	rm -rf "$work"
	WORK=

	# The Celestial mode must drive the image's own live-installer, leave out the
	# swap partition (so setup provisions a swap file) and inject this tree.
	celestial=$(STOCK=0; CELESTIAL=1; print_preseed)
	eq "the Celestial image is installed by its live-installer" "live-installer/enable boolean true" "$celestial"
	eq "the Celestial preseed injects this tree's helper" "celestial-inject.sh" "$celestial"
	eq "the Celestial preseed leaves the image's account alone" "passwd/make-user boolean false" "$celestial"
	not_eq "the Celestial recipe has no swap partition" "linux-swap" "$celestial"
	not_eq "the stock recipe leaves out the swap partition too" "linux-swap" "$stock"

	echo
	if [ "$fails" -eq 0 ]; then
		echo "fast-startup self-test: OK"
		exit 0
	fi
	echo "fast-startup self-test: FAILED ($fails)"
	exit 1
}

if [ "$SELF_TEST" = 1 ]; then
	self_test
fi
if [ "$PRINT_PRESEED" = 1 ]; then
	print_preseed
	exit 0
fi

# --------------------------------------------------------------------- inputs

[ -n "$ISO" ] || usage

for tool in qemu-system-x86_64 bsdtar python3 curl; do
	command -v "$tool" >/dev/null || die "$tool is required"
done

QEMU=$(command -v qemu-system-x86_64)
ACCEL=(-enable-kvm -cpu host)
if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
	ACCEL=(-accel tcg)
	say "warning: no usable /dev/kvm; software emulation makes the install very slow"
fi
[ "$(uname -m)" = x86_64 ] || say "warning: the guest is amd64 and the host is $(uname -m)"

if [ "$DRY" = 0 ]; then
	[ -f "$ISO" ] || die "no such ISO: $ISO"
	case $ISO in /*) ;; *) ISO=$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO") ;; esac
	[ "$(dd if="$ISO" bs=1 skip=32769 count=5 2>/dev/null)" = "CD001" ] ||
		die "$ISO does not look like an ISO9660 image"
fi

# The disk image and the guest logs need real disk space: /tmp is a tmpfs on
# many systems, and an install would fill it.
if [ -n "${TMPDIR:-}" ]; then
	tmp_base=$TMPDIR
elif [ "$(df -Pm /tmp 2>/dev/null | awk 'NR==2 {print $4}')" -lt $((DISK_GIB * 1024 + 2048)) ]; then
	tmp_base=/var/tmp
else
	tmp_base=/tmp
fi
WORK=$(mktemp -d "$tmp_base/celestial-faststartup.XXXXXX") || die "cannot create a work directory"
mkdir -p "$WORK/boot" "$WORK/http/root" "$WORK/http/inbox"
INBOX=$WORK/http/inbox
QEMU_PID=
SERVER_PID=
fails=0

cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
	wait 2>/dev/null
	if [ "$KEEP" = 1 ]; then
		say "work directory kept: $WORK"
	else
		rm -rf "$WORK"
	fi
}
# Keep the evidence on interrupt; a failed run must not delete its own logs.
trap 'KEEP=1; exit 130' INT TERM
trap cleanup EXIT

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
	printf 'FAIL  %s\n' "$*"
	fails=$((fails + 1))
}

# Did the report's logind snapshot list a human login session? Fast startup logs
# out real accounts (uid 1000 and up) but must leave SDDM's greeter (user sddm,
# uid 107) alive so the login screen is back after the resume. The report block
# comes from "loginctl list-sessions --no-legend": first field session id,
# second UID, third user name.
has_nonroot_session() { # has_nonroot_session REPORT
	sed -n '/^== sessions ==$/,/^session_users=/p' "$1" 2>/dev/null |
		awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $2 >= 1000 {found = 1} END {exit !found}'
}

has_greeter_session() { # has_greeter_session REPORT
	sed -n '/^== sessions ==$/,/^session_users=/p' "$1" 2>/dev/null |
		awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 == "sddm" {found = 1} END {exit !found}'
}

wait_pid() { # wait_pid PID TIMEOUT LABEL
	local pid=$1 limit=$2 label=$3 waited=0
	while kill -0 "$pid" 2>/dev/null; do
		if [ "$waited" -ge "$limit" ]; then
			kill "$pid" 2>/dev/null
			say "$label did not finish within ${limit}s"
			return 1
		fi
		sleep 5
		waited=$((waited + 5))
	done
	return 0
}

# Drive one boot's serial console: wait for the root shell, then run each step
# and wait for the report it uploads. The remaining arguments are smoke-console
# --step triples.
console_step_as() { # console_step_as USER PASS PROMPT SOCKET TRANSCRIPT --step ...
	local user=$1 pass=$2 prompt=$3 sock=$4 log=$5 rc
	shift 5
	python3 "$HERE/smoke-console.py" --sock "$sock" --user "$user" --pass "$pass" \
		--prompt "$prompt" --boot-timeout "$BOOT_TIMEOUT" "$@" 2>&1 | tee "$log"
	# tee would hide smoke-console's status, so take python's from PIPESTATUS:
	# a step that never reached its marker has to fail the phase.
	rc=${PIPESTATUS[0]}
	return "$rc"
}

console_step() { # console_step SOCKET TRANSCRIPT --step CMD MARKER TIMEOUT ...
	local sock=$1 log=$2
	shift 2
	console_step_as root celestial '# ' "$sock" "$log" "$@"
}

# The QEMU commands are built in one place: phases 2 and 3 must use identical
# machine arguments, or the kernel rejects the hibernation image.
build_install_cmd() {
	INSTALL_CMD=("$QEMU" -name celestial-faststartup-install -m "$MEM" -smp 2 "${ACCEL[@]}"
		-display none -no-reboot
		-drive "file=$DISK,if=virtio,format=raw"
		-cdrom "$ISO"
		-nic user,model=e1000
		-kernel "$KERNEL" -initrd "$INITRD"
		-append "auto=true priority=critical console=ttyS0,115200 url=http://10.0.2.2:$PORT/preseed.cfg"
		-serial "file:$WORK/install.log")
}
build_boot_cmd() { # build_boot_cmd SOCKET
	BOOT_CMD=("$QEMU" -name celestial-faststartup -m "$MEM" -smp 2 "${ACCEL[@]}"
		-display none -boot c
		-drive "file=$DISK,if=virtio,format=raw"
		${EXTRA_DRIVES[@]+"${EXTRA_DRIVES[@]}"}
		-nic user,model=e1000
		-serial "unix:$1,server=on,wait=off")
}
print_cmd() {
	printf '  '
	printf '%q ' "$@"
	printf '\n'
}

if [ "$DRY" = 1 ]; then
	DISK=$WORK/disk.img
	KERNEL=$WORK/boot/install/vmlinuz
	INITRD=$WORK/boot/install/initrd.gz
	echo "dry run: nothing is run and the ISO is not opened"
	echo "install:"
	build_install_cmd
	print_cmd "${INSTALL_CMD[@]}"
	echo "hibernate:"
	build_boot_cmd "$WORK/serial2.sock"
	print_cmd "${BOOT_CMD[@]}"
	echo "verify (same machine arguments):"
	build_boot_cmd "$WORK/serial3.sock"
	print_cmd "${BOOT_CMD[@]}"
	echo "guest step (cycle 1: diagnostics):"
	printf '  %s\n' "$(step_diag phase2-1.txt)"
	echo "guest step (cycle 1: hibernate):"
	printf '  %s\n' "$(step_hibernate hibernate-1)"
	echo "guest step (cycle 1: resume evidence):"
	printf '  %s\n' "$(step_resume_report phase3-1.txt)"
	exit 0
fi

# The installer kernel lives in /install on a live-build ISO and in
# /install.amd on a stock Debian image; take whichever the ISO carries.
DI_DIR=
for d in install install.amd; do
	if bsdtar -xf "$ISO" -C "$WORK/boot" "$d/vmlinuz" "$d/initrd.gz" >/dev/null 2>&1; then
		DI_DIR=$d
		break
	fi
done
[ -n "$DI_DIR" ] ||
	die "cannot unpack an installer kernel (install/ or install.amd/) from $ISO"
KERNEL=$WORK/boot/$DI_DIR/vmlinuz
INITRD=$WORK/boot/$DI_DIR/initrd.gz

if [ -n "$DISK" ]; then
	[ -f "$DISK" ] || die "no installed disk image at $DISK (omit -d to create one)"
	case $DISK in /*) ;; *) DISK=$(cd "$(dirname "$DISK")" && pwd)/$(basename "$DISK") ;; esac
	INSTALL=0
	say "reusing the installed disk $DISK (phase 1 is skipped)"
else
	DISK=$WORK/disk.img
	truncate -s "${DISK_GIB}G" "$DISK" || die "cannot create $DISK"
	INSTALL=1
fi

# The helper and its config are always served, not only for an install: a
# scenario boot refreshes the installed copy from them (so a run that reuses a
# disk with -d tests this tree) and the live guest fetches the helper directly.
inc=$HERE/../config/includes.chroot
cp "$inc/usr/local/bin/celestial-fast-startup" "$WORK/http/root/helper" ||
	die "cannot read the helper from config/includes.chroot"
cp "$inc/etc/celestial/fast-startup.conf" "$WORK/http/root/fast-startup.conf" ||
	die "cannot read the fast-startup config from config/includes.chroot"
cp "$inc/etc/sddm.conf.d/10-celestial.conf" "$WORK/http/root/10-celestial.conf" ||
	die "cannot read the SDDM config from config/includes.chroot"

if [ "$STOCK" = 1 ]; then
	# A stock install gets the helper and its config from this server instead of
	# from a Celestial live rootfs.
	# Runs inside the installed system (in-target) at the end of the install: it
	# installs the helper, its config and SDDM, then reports what apt did.
	cat >"$WORK/http/root/stock-setup.sh" <<-EOF
		#!/bin/sh
		set -x
		curl -fsS -o /usr/local/bin/celestial-fast-startup http://10.0.2.2:$PORT/helper
		chmod 0755 /usr/local/bin/celestial-fast-startup
		ln -sf /usr/local/bin/celestial-fast-startup /usr/local/sbin/celestial-fast-startup
		mkdir -p /etc/celestial /etc/sddm.conf.d
		curl -fsS -o /etc/celestial/fast-startup.conf http://10.0.2.2:$PORT/fast-startup.conf
		curl -fsS -o /etc/sddm.conf.d/10-celestial.conf http://10.0.2.2:$PORT/10-celestial.conf
		{
			# d-i leaves the netinst CD-ROM as an apt source, and the medium is
			# gone after the reboot: apt refuses to update until it is dropped.
			sed -i '/^deb cdrom:/d' /etc/apt/sources.list
			# dhcpcd can leave resolv.conf without a nameserver, and apt needs DNS.
			grep -q nameserver /etc/resolv.conf 2>/dev/null ||
				printf 'nameserver 10.0.2.3\n' >>/etc/resolv.conf
			apt-get update
			DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends sddm xserver-xorg xinit
			systemctl enable sddm
		} >/root/sddm-install.log 2>&1
		curl -sS --data-binary @/root/sddm-install.log http://10.0.2.2:$PORT/up/sddm-install.log || true
		exit 0
	EOF
	say "stock Debian installer mode: the helper and its config come from this harness"
fi

if [ "$CELESTIAL" = 1 ]; then
	# The released Celestial ISO brings its own live rootfs; this tree's helper,
	# config, SDDM wiring, launcher entries and sleep hook are injected into the
	# target at the end of the install, the same way --stock-iso does it.
	inc=$HERE/../config/includes.chroot
	for f in \
		"usr/local/bin/celestial-fast-startup:helper" \
		"etc/celestial/fast-startup.conf:fast-startup.conf" \
		"etc/sddm.conf.d/10-celestial.conf:10-celestial.conf" \
		"usr/share/applications/celestial-fast-startup.desktop:celestial-fast-startup.desktop" \
		"usr/share/applications/celestial-full-shutdown.desktop:celestial-full-shutdown.desktop" \
		"usr/lib/systemd/system-sleep/50-celestial-fast-startup:sleep-hook"; do
		cp "$inc/${f%%:*}" "$WORK/http/root/${f##*:}" ||
			die "cannot read ${f%%:*} from config/includes.chroot"
	done
	# Runs inside the installed system (in-target): installs the files above with
	# their modes, makes the test account usable, and records what the copied
	# image is. Quoted heredoc, so every $ in it reaches the guest unchanged.
	cat >"$WORK/http/root/celestial-inject.sh" <<-'EOF'
		#!/bin/sh
		set -x
		base=http://10.0.2.2:@PORT@
		fetch() { curl -fsS -o "$2" "$base/$1" 2>/dev/null || wget -q -O "$2" "$base/$1"; }
		install -d /usr/local/bin /usr/local/sbin /etc/celestial /etc/sddm.conf.d \
			/usr/share/applications /usr/lib/systemd/system-sleep
		fetch helper /usr/local/bin/celestial-fast-startup
		fetch fast-startup.conf /etc/celestial/fast-startup.conf
		fetch 10-celestial.conf /etc/sddm.conf.d/10-celestial.conf
		fetch celestial-fast-startup.desktop /usr/share/applications/celestial-fast-startup.desktop
		fetch celestial-full-shutdown.desktop /usr/share/applications/celestial-full-shutdown.desktop
		fetch sleep-hook /usr/lib/systemd/system-sleep/50-celestial-fast-startup
		chmod 0755 /usr/local/bin/celestial-fast-startup \
			/usr/lib/systemd/system-sleep/50-celestial-fast-startup
		chmod 0644 /etc/celestial/fast-startup.conf /etc/sddm.conf.d/10-celestial.conf \
			/usr/share/applications/celestial-fast-startup.desktop \
			/usr/share/applications/celestial-full-shutdown.desktop
		ln -sf /usr/local/bin/celestial-fast-startup /usr/local/sbin/celestial-fast-startup
		# The account the session test logs in as; give it a known password
		# instead of relying on the image's live-session setup.
		id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo,video,audio,plugdev,netdev user
		printf 'user:live\n' | chpasswd
		systemctl enable sddm
		{
			. /etc/os-release
			echo "image=$PRETTY_NAME"
			dpkg-query -W -f='sddm=${Version}\n' sddm 2>/dev/null
			sh -n /usr/local/bin/celestial-fast-startup && echo helper_parses=yes
			ls -l /usr/local/bin/celestial-fast-startup \
				/usr/lib/systemd/system-sleep/50-celestial-fast-startup
		} >/root/celestial-inject.log 2>&1
	EOF
	sed -i "s/@PORT@/$PORT/" "$WORK/http/root/celestial-inject.sh"
	say "Celestial ISO mode: live-installer copies the 5.0.0 rootfs; this tree's helper and its wiring are injected into the target"
fi

print_preseed >"$WORK/http/root/preseed.cfg"
python3 "$HERE/smoke-serve.py" --root "$WORK/http/root" --inbox "$INBOX" --port "$PORT" \
	>"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 40); do
	curl -sf -o /dev/null "http://127.0.0.1:$PORT/preseed.cfg" && break
	sleep 0.25
done
curl -sf -o /dev/null "http://127.0.0.1:$PORT/preseed.cfg" ||
	die "the preseed server did not start on port $PORT"

# ---------------------------------------------------------------------- phases

phase_install() {
	say "phase 1: unattended install into $DISK (this takes many minutes)"
	build_install_cmd
	"${INSTALL_CMD[@]}" >"$WORK/qemu-install.log" 2>&1 &
	QEMU_PID=$!
	# d-i waits forever on a dialog nobody can answer, so watch for the two
	# signatures that mean it will never finish instead of sitting out the whole
	# timeout. A medium that carries no installer components - the published
	# 5.0.0 Celestial image does not - stops at exactly the first one.
	local waited=0 stop=
	while kill -0 "$QEMU_PID" 2>/dev/null; do
		if grep -aqE 'Failed to copy file from installation media|Installation step failed' "$WORK/install.log" 2>/dev/null; then
			stop=stopped
			break
		fi
		if [ "$waited" -ge "$INSTALL_TIMEOUT" ]; then
			stop=timeout
			break
		fi
		sleep 5
		waited=$((waited + 5))
	done
	if [ -n "$stop" ]; then
		kill "$QEMU_PID" 2>/dev/null
		wait "$QEMU_PID" 2>/dev/null
		QEMU_PID=
		if [ "$stop" = timeout ]; then
			say "the installer did not finish within ${INSTALL_TIMEOUT}s"
		else
			say "the installer stopped at a step it cannot complete (medium or preseed problem):"
			grep -aoE -m1 'Failed to copy file from installation media|Installation step failed' "$WORK/install.log" | sed 's/^/  /' >&2
			say "its serial log is $WORK/install.log"
		fi
		return 1
	fi
	QEMU_PID=
	if ! grep -qE 'Installation complete|Installation is complete|finish-install' "$WORK/install.log"; then
		say "the installer never reported completion; last serial lines:"
		tail -n 40 "$WORK/install.log" | sed 's/^/  /' >&2
		return 1
	fi
	say "installed"
	return 0
}

# Phases 2 and 3 must use identical machine arguments: the hibernation image
# records the memory map, and a different device set makes the kernel reject it.
boot_installed() { # boot_installed SOCKET QEMU_LOG
	build_boot_cmd "$1"
	"${BOOT_CMD[@]}" >"$2" 2>&1 &
	QEMU_PID=$!
}

phase_hibernate() { # phase_hibernate CYCLE
	local cyc=$1 report=$INBOX/phase2-$1.txt
	say "cycle $cyc: booting the installed system and hibernating"
	boot_installed "$WORK/serial${cyc}a.sock" "$WORK/qemu${cyc}a.log"
	# This boot is meant to end in a power-off, so the console driver's exit
	# status is not the verdict here: each step posts a file before the kernel
	# goes down, and a missing one is what fails the phase.
	console_step "$WORK/serial${cyc}a.sock" "$WORK/console${cyc}a.log" \
		--step "$(step_diag "phase2-$cyc.txt")" "@$report" 1800 || true
	if [ ! -s "$report" ]; then
		say "the diagnostics step never reported back (console transcript: $WORK/console${cyc}a.log)"
		return 1
	fi
	# setup writes resume=, resume_offset= and the swap entry, and none of that
	# can reach the command line of the boot that wrote it. A machine provisioned
	# in this boot therefore cannot hibernate yet - the helper says so in status -
	# and a real user's next boot hibernates. Reboot once and prove exactly that,
	# instead of accepting a cold boot as fast startup.
	case $(sed -n '/^== cmdline ==$/{n;p;}' "$report") in
	*resume=UUID=*) ;;
	*)
		# This boot ran setup and still cannot hibernate, so the plan the helper
		# prints here has to say that: provision, power off, and hibernate only on
		# the next boot - not "would hibernate now".
		pre1=$(sed -n '/== dry-run before setup ==/,/== setup ==/p' "$report")
		pre2=$(sed -n '/== dry-run after setup ==/,/^dryrun2_rc=/p' "$report")
		if ! grep -qF "would run 'celestial-fast-startup setup'" <<<"$pre1" ||
			! grep -qF 'would power off after setup' <<<"$pre1" ||
			! grep -q 'dryrun_rc=2' <<<"$pre1" ||
			! grep -qF 'would need one reboot first' <<<"$pre2" ||
			! grep -q 'dryrun2_rc=2' <<<"$pre2"; then
			say "the dry-run plan on the boot that cannot hibernate is not 'provision, power off, reboot'; its report:"
			sed 's/^/  /' "$report" >&2
			return 1
		fi
		pass "cycle $cyc: --dry-run planned provisioning and a poweroff on the boot that cannot hibernate yet"
		say "cycle $cyc: this boot predates the resume= setup just wrote, so it cannot hibernate; rebooting once"
		console_step "$WORK/serial${cyc}a.sock" "$WORK/console${cyc}reboot.log" \
			--step "systemctl reboot" "@$INBOX/reboot-$cyc" 45 || true
		sleep 45
		report=$INBOX/phase2-$cyc-b.txt
		console_step "$WORK/serial${cyc}a.sock" "$WORK/console${cyc}a2.log" \
			--step "$(step_diag "phase2-$cyc-b.txt")" "@$report" 1800 || true
		if [ ! -s "$report" ]; then
			say "the rebooted guest never reported back (console transcript: $WORK/console${cyc}a2.log)"
			return 1
		fi
		case $(sed -n '/^== cmdline ==$/{n;p;}' "$report") in
		*resume=UUID=*) ;;
		*) say "the rebooted guest still boots without resume= on its command line" ; return 1 ;;
		esac
		;;
	esac
	console_step "$WORK/serial${cyc}a.sock" "$WORK/console${cyc}hib.log" \
		--step "$(step_hibernate "hibernate-$cyc")" "@$INBOX/hibernate-$cyc" 300 || true
	if [ ! -s "$INBOX/hibernate-$cyc" ]; then
		say "the hibernation step never reported back (console transcript: $WORK/console${cyc}hib.log)"
		return 1
	fi
	if grep -qx 'LIVE-MEDIUM' "$report" 2>/dev/null; then
		say "the guest booted the live medium instead of an installed system"
		return 1
	fi
	if ! grep -q 'setup_rc=0' "$report" 2>/dev/null; then
		say "celestial-fast-startup setup failed in the guest; its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	if ! grep -q 'check_rc=0' "$report" 2>/dev/null; then
		say "the helper's own check says the machine is not ready; its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	if ! grep -q 'status_rc=0' "$report" 2>/dev/null; then
		say "celestial-fast-startup status failed in the guest; its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	pass "cycle $cyc: status, check and setup all succeeded in the guest"
	# The plan has to match the machine: with no resume configuration yet the helper
	# must provision first, and on a later cycle - setup already ran - it must go
	# straight to the hibernation. pre_resume= is read before setup runs.
	dry1=$(sed -n '/== dry-run before setup ==/,/== setup ==/p' "$report")
	dry2=$(sed -n '/== dry-run after setup ==/,/^dryrun2_rc=/p' "$report")
	# Before setup runs there is no Celestial dracut resume configuration yet:
	# nothing to resume from.
	case $(sed -n 's/^pre_resume=//p' "$report") in
	'') plan="would run 'celestial-fast-startup setup'" ;;
	*) plan='would hibernate now' ;;
	esac
	# How that plan ends depends on the boot, not on the disk: resume= and
	# resume_offset= reach the kernel on its command line, so a boot without them
	# cannot hibernate even after setup writes them. The helper's exit status says
	# the same thing - 0 when the plan is the hibernation, 2 when it is the
	# fallback poweroff - so assert the ending and the status together for the
	# cmdline this report was collected on.
	cmdline=$(sed -n '/^== cmdline ==$/{n;p;}' "$report")
	if grep -q 'resume_offset=' <<<"$cmdline"; then
		tail1='would hibernate now'
		tail2='would hibernate now'
		rc1=0
		rc2=0
	else
		tail1='would power off after setup'
		tail2='would need one reboot first'
		rc1=2
		rc2=2
	fi
	if ! grep -q "dryrun_rc=$rc1" <<<"$dry1" || ! grep -qF "$plan" <<<"$dry1"; then
		say "fast-shutdown --dry-run did not plan '$plan' (status $rc1); its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	if ! grep -qF "$tail1" <<<"$dry1"; then
		say "fast-shutdown --dry-run does not plan '$tail1' on this boot; its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	if ! grep -q "dryrun2_rc=$rc2" <<<"$dry2" || ! grep -qF "$tail2" <<<"$dry2"; then
		say "fast-shutdown --dry-run after setup does not plan '$tail2' on this boot; its report:"
		sed 's/^/  /' "$report" >&2
		return 1
	fi
	pass "cycle $cyc: --dry-run planned '$plan', then '$tail1', before setup"
	if has_nonroot_session "$report"; then
		pass "cycle $cyc: a non-root session is logged in before the fast shutdown"
	else
		fail "cycle $cyc: no non-root session is logged in, so the logout is untested"
	fi
	if grep -q '^fstab_swap=/var/lib/celestial/swap.img' "$report" 2>/dev/null; then
		pass "cycle $cyc: the helper's swap file is in /etc/fstab"
		if grep -qx 'grub_offset=[0-9][0-9]*' "$report" 2>/dev/null; then
			pass "cycle $cyc: the swap file's resume_offset= reached the boot loader's entry"
		else
			fail "cycle $cyc: the swap file has no resume_offset= in the boot loader's entry"
		fi
	else
		say "cycle $cyc: hibernating from a swap partition, so there is no resume_offset= to assert"
	fi
	# setup ran update-grub in this boot, so the entry the next boot uses must
	# already carry the resume=. /proc/cmdline cannot show it here - this boot
	# started before setup ran - so the check is on the boot loader's entry.
	if grep -qx 'grub_resume=UUID=.*' "$report" 2>/dev/null; then
		pass "cycle $cyc: setup wrote the resume= into the boot loader's entry"
	else
		fail "cycle $cyc: the helper's GRUB drop-in did not reach the boot loader's config"
	fi

	if ! wait_pid "$QEMU_PID" "$HIBERNATE_TIMEOUT" "hibernation"; then
		return 1
	fi
	QEMU_PID=
	# The console is suspended by the hibernation itself, so the helper's
	# "hibernating" line is not reliably flushed here; the image on the swap
	# area is what the verify phase checks. /root/fast-startup.log (uploaded
	# with the verify report) carries the helper's own account of the attempt.
	if grep -q 'hibernation failed' "$WORK/console${cyc}a.log"; then
		say "the helper reported a hibernation failure:"
		grep -A2 'hibernation failed' "$WORK/console${cyc}a.log" | sed 's/^/  /' >&2
		return 1
	fi
	say "cycle $cyc: it powered off"
	return 0
}

phase_verify() { # phase_verify CYCLE
	local cyc=$1 report=$INBOX/phase3-$1.txt rc verdict
	say "cycle $cyc: booting the same disk again to look for the resume"
	boot_installed "$WORK/serial${cyc}b.sock" "$WORK/qemu${cyc}b.log"
	console_step "$WORK/serial${cyc}b.sock" "$WORK/console${cyc}b.log" \
		--step "$(step_resume_report "phase3-$cyc.txt")" "@$report" 900
	rc=$?
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	QEMU_PID=
	if [ "$rc" != 0 ]; then
		say "the console driver exited $rc on the resumed boot (transcript: $WORK/console${cyc}b.log)"
	fi
	if [ ! -s "$report" ]; then
		fail "cycle $cyc: the resumed boot never reported back"
		return 1
	fi

	verdict=$(resume_verdict <"$report")
	case $verdict in
	RESUMED) pass "cycle $cyc: the kernel resumed from the hibernation image" ;;
	MISMATCH)
		fail "cycle $cyc: the kernel found the image but refused it (architecture or memory mismatch)"
		;;
	*)
		fail "cycle $cyc: no hibernation image was found on the second boot"
		;;
	esac

	if grep -A1 '== sddm ==' "$report" | grep -qx 'active'; then
		pass "cycle $cyc: the login screen is up after the resume"
	else
		fail "cycle $cyc: sddm is not active after the resume"
	fi

	if has_nonroot_session "$report"; then
		fail "cycle $cyc: a human session survived the fast shutdown"
	else
		pass "cycle $cyc: no human session is left after the resume"
	fi
	if has_greeter_session "$report"; then
		pass "cycle $cyc: the SDDM greeter session stays after the resume"
	else
		fail "cycle $cyc: the SDDM greeter session is gone after the resume"
	fi

	# The boot that hibernated in cycle 1 started before setup ran, so only a
	# later cycle's own cmdline can carry the resume target (see the resume
	# verdict: the kernel keeps the cmdline of the boot that hibernated).
	if [ "$cyc" -ge 2 ]; then
		cmd=$(sed -n '/^== cmdline ==$/{n;p;}' "$report")
		case $cmd in
		*resume=UUID=*) pass "cycle $cyc: the resumed kernel's own cmdline carries the resume target" ;;
		*) fail "cycle $cyc: the resumed kernel's cmdline has no resume=" ;;
		esac
		# Both recipes install without a swap partition, so the image lives in the
		# helper's swap file and the entry has to name its offset as well.
		case $cmd in
		*resume_offset=[0-9]*) pass "cycle $cyc: the resumed kernel's cmdline carries the swap file's resume_offset=" ;;
		*) fail "cycle $cyc: the resumed kernel's cmdline has no resume_offset=" ;;
		esac
	fi

	echo
	sed -n '/== cmdline ==/,/== sessions ==/p' "$report" | sed 's/^/  /'
	return 0
}

# ------------------------------------------------------------------- scenarios
# Every refusal and fallback path, run for real. The bubblewrap prover in
# scripts/prove-fast-startup.sh replaces systemd, logind, SDDM and the kernel
# with stubs; the scenarios below put the same helper into a real guest and
# assert what the machine did - it powered off, it stayed up, or it resumed.

scen_has() { # scen_has FILE LABEL ERE
	if grep -qE -- "$3" "$1" 2>/dev/null; then
		pass "$2"
	else
		fail "$2 (no /$3/ in $(basename "$1"))"
	fi
}

scen_lacks() { # scen_lacks FILE LABEL ERE
	if grep -qE -- "$3" "$1" 2>/dev/null; then
		fail "$2 (unexpected /$3/ in $(basename "$1"))"
	else
		pass "$2"
	fi
}

scen_count() { # scen_count FILE LABEL ERE WANT
	local n
	n=$(grep -cE -- "$3" "$1" 2>/dev/null || true)
	if [ "${n:-0}" = "$4" ]; then
		pass "$2"
	else
		fail "$2 (found $n, wanted $4)"
	fi
}

scen_wait_report() { # scen_wait_report FILE LABEL
	local i=0
	while [ ! -s "$1" ] && [ "$i" -lt 90 ]; do
		sleep 1
		i=$((i + 1))
	done
	[ -s "$1" ] || fail "$2: the guest never uploaded its report"
}

# The command's own log, read back by the verify boot. A step that ends in a real
# poweroff can lose its last lines on the serial console - systemd stops the
# session before the tty drains - but the guest's log is on disk by then, so the
# helper's own words are asserted from that copy.
scen_logfile() { # scen_logfile REPORT OUT
	sed -n '/^== scenario log ==$/,/^== previous boot ==$/p' "$1" >"$2" 2>/dev/null
}

# What the boot after a scenario says, judged only on the dmesg block of its
# report: RESUMED, MISMATCH or NO-IMAGE.
scen_verdict() { # scen_verdict REPORT
	sed -n '/^== dmesg ==$/,/^== check ==$/p' "$1" 2>/dev/null | resume_verdict
}

# A boot that refused instead of hibernating still has resume= on its cmdline, so
# the kernel prints "PM: Image not found (code -22)" - that is the normal absence
# of an image, not a rejected one. What must not appear is any sign of a resume.
scen_not_resumed() { # scen_not_resumed REPORT LABEL
	local dmesg
	dmesg=$(sed -n '/^== dmesg ==$/,/^== check ==$/p' "$1" 2>/dev/null)
	case $dmesg in
	*"hibernation exit"* | *"Image signature found"* | *"Image loading done"* | *"Loading image data pages"*)
		fail "$2 (the kernel resumed an image)"
		;;
	*)
		pass "$2"
		;;
	esac
}

scen_boot() { # scen_boot TAG
	[ -n "${QEMU_PID:-}" ] && kill "$QEMU_PID" 2>/dev/null
	build_boot_cmd "$WORK/serial-$1.sock"
	"${BOOT_CMD[@]}" >"$WORK/qemu-$1.log" 2>&1 &
	QEMU_PID=$!
}

scen_stop() {
	if [ -n "${QEMU_PID:-}" ]; then
		kill "$QEMU_PID" 2>/dev/null
		wait "$QEMU_PID" 2>/dev/null
		QEMU_PID=
	fi
}

scen_expect_exit() { # scen_expect_exit LABEL [TIMEOUT]
	local limit=${2:-240}
	if [ -z "${QEMU_PID:-}" ]; then
		fail "$1 (no VM was running)"
		return
	fi
	if wait_pid "$QEMU_PID" "$limit" "$1"; then
		pass "$1"
	else
		fail "$1 (the VM is still running)"
	fi
	QEMU_PID=
}

scen_reboot() { # scen_reboot TAG
	say "rebooting the guest"
	console_step "$WORK/serial-$1.sock" "$WORK/console-$1-reboot.log" \
		--step "systemctl reboot" "@$INBOX/never-$1" 12 || true
	sleep 45
}

# The machine a scenario needs: boot the installed disk, provision it if this
# boot can, and reboot once when the boot predates the resume= setup wrote.
scen_prep() { # scen_prep TAG
	local tag=$1 report=$INBOX/scen-prep-$1.txt
	say "$tag: preparing the installed disk"
	scen_boot "$tag-prep"
	console_step "$WORK/serial-$tag-prep.sock" "$WORK/console-$tag-prep.log" \
		--step "$(step_prep "$(basename "$report")")" "@$report" 1800 || true
	scen_wait_report "$report" "$tag preparation"
	# A boot can only hibernate when its kernel command line names the resume
	# target and offset the swap file needs now, so this boot is compared with the
	# pair setup recorded on the disk. One that predates setup, and one whose
	# recordings were changed after it booted (logind then answers CanHibernate=na),
	# both have to be replaced by one more boot.
	local rec cmd want_target want_off boot_target boot_off
	rec=$(tr -d '\r' <"$report")
	cmd=$(printf '%s\n' "$rec" | sed -n '/^== cmdline ==$/{n;p;}')
	want_target=$(printf '%s\n' "$rec" | sed -n 's/^RESUME=//p' | head -1)
	want_off=$(printf '%s\n' "$rec" | sed -n 's/^RESUME_OFFSET=//p' | head -1)
	boot_target=$(printf '%s\n' "$cmd" | sed -n 's/.* resume=\([^ ]*\).*/\1/p')
	boot_off=$(printf '%s\n' "$cmd" | sed -n 's/.* resume_offset=\([0-9]*\).*/\1/p')
	if [ -n "$want_target" ] &&
		{ [ "$boot_target" != "$want_target" ] || [ "$boot_off" != "$want_off" ]; }; then
		say "$tag: this boot's kernel does not carry the resume target setup wrote; rebooting once"
		scen_reboot "$tag-prep"
		report=$INBOX/scen-prep-$tag-b.txt
		console_step "$WORK/serial-$tag-prep.sock" "$WORK/console-$tag-prep2.log" \
			--step "$(step_prep "$(basename "$report")")" "@$report" 1800 || true
		scen_wait_report "$report" "$tag preparation after the reboot"
	fi
	if ! grep -q 'check_rc=0' "$report" 2>/dev/null; then
		say "$tag: the machine is not ready to hibernate; its report:"
		sed 's/^/  /' "$report" >&2 || true
		fail "$tag: preparation did not reach check_rc=0"
		return 1
	fi
	pass "$tag: the machine is provisioned and ready to hibernate"
	return 0
}

# ---- greeter: SDDM's HaltCommand target, run for real -----------------------
scen_greeter() {
	local act=$WORK/console-greeter-act.log report=$INBOX/scen-greeter-verify.txt cmdline
	say "scenario greeter: SDDM's HaltCommand runs celestial-fast-startup greeter-shutdown"
	# A freshly installed disk cannot hibernate on its first boot: setup writes
	# resume=, and only the next boot carries it. That is the state a user's first
	# click is in, so this runs on the boot the install left, and the dispatcher
	# has to refuse, provision, request one poweroff and not ask again.
	scen_boot greeter-a
	console_step "$WORK/serial-greeter-a.sock" "$act" \
		--step "$(scen_act_step greeter 'celestial-fast-startup greeter-shutdown')" \
		"@$INBOX/scen-greeter-act" 1800 || true
	cmdline=$(tr -d '\r' <"$act" | sed -n '/^== cmdline ==$/{n;p;}')
	case $cmdline in
	*resume_offset=*)
		say "this disk was already provisioned, so the dispatcher has to hibernate"
		scen_has "$act" "greeter: the dispatcher hibernates on a provisioned machine" \
			'hibernating; the next power-on resumes the kernel'
		scen_has "$act" "greeter: the dispatcher reports the hibernation" 'scenario_rc=0'
		scen_expect_exit "greeter: hibernating powered the VM off" 420
		scen_boot greeter-b
		console_step "$WORK/serial-greeter-b.sock" "$WORK/console-greeter-verify.log" \
			--step "$(step_scen_verify greeter scen-greeter-verify.txt)" "@$report" 900 || true
		scen_wait_report "$report" greeter
		if [ "$(scen_verdict "$report")" = RESUMED ]; then
			pass "greeter: the next boot resumed the kernel image"
		else
			fail "greeter: the next boot did not resume the kernel image"
		fi
		if has_greeter_session "$report"; then
			pass "greeter: the SDDM greeter session stays after the resume"
		else
			fail "greeter: the SDDM greeter session is gone after the resume"
		fi
		;;
	*)
		say "this boot predates the resume= setup writes, so the dispatcher has to refuse"
		scen_has "$act" "greeter: the dispatcher provisions and refuses on the first boot" \
			'the system is not ready to hibernate yet'
		scen_has "$act" "greeter: it requests a real poweroff, not a hibernation" \
			'hibernation is still not possible'
		scen_has "$act" "greeter: the dispatcher treats the refusal as handled" 'scenario_rc=0'
		scen_lacks "$act" "greeter: no hibernation was attempted" 'hibernating; the next power-on'
		scen_count "$act" "greeter: one click requested exactly one poweroff" \
			'hibernation is still not possible' 1
		scen_expect_exit "greeter: the refusal powered the VM off"
		scen_boot greeter-b
		console_step "$WORK/serial-greeter-b.sock" "$WORK/console-greeter-verify.log" \
			--step "$(step_scen_verify greeter scen-greeter-verify.txt)" "@$report" 900 || true
		scen_wait_report "$report" greeter
		scen_not_resumed "$report" "greeter: the next boot found no hibernation image (a real poweroff)"
		if grep -q 'check_rc=0' "$report" 2>/dev/null; then
			pass "greeter: the setup the dispatcher ran provisioned the machine"
		else
			fail "greeter: the machine is still not ready after the dispatcher's setup"
		fi
		;;
	esac
	scen_stop
}

# ---- disabled: ENABLED=no, then the greeter's Shut Down ---------------------
scen_disabled() {
	local act=$WORK/console-disabled-act.log report=$INBOX/scen-disabled-verify.txt
	local log=$WORK/act-disabled.log
	say "scenario disabled: ENABLED=no must do one real poweroff and write no image"
	scen_prep disabled || {
		scen_stop
		return
	}
	console_step "$WORK/serial-disabled-prep.sock" "$act" \
		--step "$(scen_act_step disabled 'celestial-fast-startup disable && celestial-fast-startup greeter-shutdown')" \
		"@$INBOX/scen-disabled-act" 1800 || true
	scen_expect_exit "disabled: the VM powered off"
	scen_boot disabled-b
	console_step "$WORK/serial-disabled-b.sock" "$WORK/console-disabled-verify.log" \
		--step "$(step_scen_verify disabled scen-disabled-verify.txt 'celestial-fast-startup enable;')" \
		"@$report" 900 || true
	scen_wait_report "$report" disabled
	scen_logfile "$report" "$log"
	scen_has "$log" "disabled: the helper says why it will not hibernate" 'fast startup is disabled in'
	scen_has "$log" "disabled: the dispatcher requests a real poweroff" 'doing a normal poweroff instead'
	scen_has "$log" "disabled: the dispatcher treats the fallback as handled" 'scenario_rc=0'
	scen_lacks "$log" "disabled: no hibernation was attempted" 'hibernating; the next power-on'
	scen_count "$log" "disabled: one click requested exactly one poweroff" 'doing a normal poweroff instead' 1
	scen_not_resumed "$report" "disabled: no hibernation image was written"
	scen_count "$report" "disabled: the previous boot shut down exactly once" 'Shutting down\.' 1
	scen_has "$report" "disabled: fast startup is enabled again afterwards" '^ENABLED=yes$'
	scen_stop
}

# ---- inhibitor: a real blocking shutdown holder ----------------------------
scen_inhibitor() {
	local act=$WORK/console-inhibitor-act.log report=$INBOX/scen-inhibitor-verify.txt
	local alive=1 i body
	say "scenario inhibitor: a real systemd-inhibit block holder"
	scen_prep inhibitor || {
		scen_stop
		return
	}
	body=$(cat <<EOF
( while :; do sleep 5; sync; done ) >/dev/null 2>&1 &
systemd-inhibit --what=shutdown --who=celestial-test --why=Backup_in_progress sleep 600 >/dev/null 2>&1 &
sleep 3
echo "== inhibitors =="; systemd-inhibit --list --no-legend
{ celestial-fast-startup fast-shutdown; echo "scenario_rc=\$?"; } 2>&1 | tee /root/scen-inhibitor.log &
sleep 5
curl -s -X POST --data started http://10.0.2.2:$PORT/up/scen-inhibitor-act
EOF
)
	console_step "$WORK/serial-inhibitor-prep.sock" "$act" \
		--step "$(guest_script act-inhibitor "$body")" "@$INBOX/scen-inhibitor-act" 600 || true
	scen_has "$act" "inhibitor: the real holder is listed in the guest" 'celestial-test'
	scen_has "$act" "inhibitor: the holder's reason is visible" 'Backup_in_progress'
	scen_has "$act" "inhibitor: the helper refuses and names the blocker" 'a program holds a blocking shutdown inhibitor'
	scen_has "$act" "inhibitor: it still asks for a normal poweroff" 'doing a normal poweroff instead'
	# A blocking shutdown inhibitor has to keep the machine up: systemd refuses the
	# poweroff, so nothing may go down for the next minute.
	for i in $(seq 1 12); do
		if ! kill -0 "$QEMU_PID" 2>/dev/null; then
			alive=0
			break
		fi
		sleep 5
	done
	if [ "$alive" = 1 ]; then
		pass "inhibitor: the VM is still up 60 s after the refused shutdown"
	else
		fail "inhibitor: the VM went down while a blocking inhibitor was held"
	fi
	# Release the holder: the helper's bounded retry has to ask again.
	console_step "$WORK/serial-inhibitor-prep.sock" "$WORK/console-inhibitor-release.log" \
		--step "curl -s -X POST --data releasing http://10.0.2.2:$PORT/up/scen-inhibitor-release; pkill -x systemd-inhibit; echo released" \
		"@$INBOX/scen-inhibitor-release" 120 || true
	if [ "$alive" = 1 ]; then
		scen_expect_exit "inhibitor: the shutdown went through once the holder let go"
	else
		scen_expect_exit "inhibitor: the refused shutdown powered the VM off"
	fi
	scen_boot inhibitor-b
	console_step "$WORK/serial-inhibitor-b.sock" "$WORK/console-inhibitor-verify.log" \
		--step "$(step_scen_verify inhibitor scen-inhibitor-verify.txt)" "@$report" 900 || true
	scen_wait_report "$report" inhibitor
	scen_not_resumed "$report" "inhibitor: no hibernation image was written"
	scen_has "$report" "inhibitor: the helper reported the refusal status" 'scenario_rc=2'
	scen_has "$report" "inhibitor: the helper named the holder in its own log" 'celestial-test'
	scen_count "$report" "inhibitor: the previous boot shut down exactly once" 'Shutting down\.' 1
	scen_stop
}

# ---- lowspace: a swap file that cannot fit ---------------------------------
scen_lowspace() {
	local act=$WORK/console-lowspace-act.log report=$INBOX/scen-lowspace-verify.txt body
	say "scenario lowspace: no room for the swap file"
	scen_prep lowspace || {
		scen_stop
		return
	}
	body=$(cat <<EOF
mkdir -p /mnt/small
mount -t tmpfs -o size=256M tmpfs /mnt/small
sed -i 's#^SWAPFILE=.*#SWAPFILE=/mnt/small/swap.img#' /etc/celestial/fast-startup.conf
df -h /mnt/small
echo "== act lowspace =="
{ celestial-fast-startup fast-shutdown; echo "scenario_rc=\$?"; } 2>&1 | tee /root/scen-lowspace.log
sync
curl -s -m 10 -X POST --data-binary @/root/scen-lowspace.log http://10.0.2.2:$PORT/up/scen-lowspace-act || true
EOF
)
	console_step "$WORK/serial-lowspace-prep.sock" "$act" \
		--step "$(guest_script act-lowspace "$body")" 		"@$INBOX/scen-lowspace-act" 1800 || true
	scen_expect_exit "lowspace: the VM powered off"
	scen_boot lowspace-b
	console_step "$WORK/serial-lowspace-b.sock" "$WORK/console-lowspace-verify.log" \
		--step "$(step_scen_verify lowspace scen-lowspace-verify.txt "sed -i 's#^SWAPFILE=.*#SWAPFILE=/var/lib/celestial/swap.img#' /etc/celestial/fast-startup.conf;")" \
		"@$report" 900 || true
	scen_wait_report "$report" lowspace
	scen_logfile "$report" "$WORK/act-lowspace.log"
	scen_has "$WORK/act-lowspace.log" "lowspace: setup refuses before writing a swap file" 'not enough space on /mnt/small'
	scen_has "$WORK/act-lowspace.log" "lowspace: the refusal ends in a real poweroff" 'could not provision hibernation'
	scen_has "$WORK/act-lowspace.log" "lowspace: the helper reports the refusal status" 'scenario_rc=2'
	scen_not_resumed "$report" "lowspace: no hibernation image was written"
	scen_has "$report" "lowspace: the machine is still provisioned afterwards" 'check_rc=0'
	scen_count "$report" "lowspace: the previous boot shut down exactly once" 'Shutting down\.' 1
	scen_stop
}

# ---- btrfs: a swap file on a second virtio disk ----------------------------
scen_btrfs() {
	local img=$WORK/btrfs.img act=$WORK/console-btrfs-setup.log report=$INBOX/scen-btrfs-verify.txt
	local setup_report=$INBOX/scen-btrfs-setup.txt post=$INBOX/scen-btrfs-post.txt
	local btrfs_uuid off rec cmd body
	say "scenario btrfs: swap file on a second virtio disk (mkswapfile, map-swapfile -r)"
	if [ ! -f "$img" ]; then
		truncate -s 4G "$img" || {
			fail "btrfs: cannot create $img"
			return
		}
	fi
	EXTRA_DRIVES=(-drive "file=$img,if=virtio,format=raw")
	scen_prep btrfs || {
		scen_stop
		return
	}
	body=$(cat <<EOF
command -v mkfs.btrfs >/dev/null || {
	apt-get update >/dev/null 2>&1
	DEBIAN_FRONTEND=noninteractive apt-get install -y btrfs-progs >/dev/null 2>&1
}
swapoff /var/lib/celestial/swap.img 2>/dev/null || true
sed -i '\#^/var/lib/celestial/swap.img#d' /etc/fstab
rm -f /var/lib/celestial/swap.img
mkfs.btrfs -f -L celestialbtrfs /dev/vdb
mount /dev/vdb /var/lib/celestial
printf 'UUID=%s /var/lib/celestial btrfs defaults 0 0\n' "\$(blkid -s UUID -o value /dev/vdb)" >>/etc/fstab
{ echo "== uuid =="; blkid -s UUID -o value /dev/vdb
echo "== setup =="; celestial-fast-startup setup; echo "setup_rc=\$?"
echo "== fstype =="; findmnt -no FSTYPE --target /var/lib/celestial/swap.img
echo "== map-swapfile =="; btrfs inspect-internal map-swapfile -r /var/lib/celestial/swap.img
echo "== resume conf =="; cat /etc/celestial/resume.conf
echo "== fstab =="; cat /etc/fstab
echo "== check =="; celestial-fast-startup check; echo "check_rc=\$?"
sync
} >/tmp/cfs-btrfs.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-btrfs.txt http://10.0.2.2:$PORT/up/scen-btrfs-setup.txt
EOF
)
	console_step "$WORK/serial-btrfs-prep.sock" "$act" \
		--step "$(guest_script setup-btrfs "$body")" "@$setup_report" 1800 || true
	scen_wait_report "$setup_report" btrfs
	if grep -q 'setup_rc=0' "$setup_report" 2>/dev/null; then
		pass "btrfs: setup provisioned a swap file on the btrfs disk"
	else
		fail "btrfs: setup failed on the btrfs disk"
		sed 's/^/  /' "$setup_report" >&2 2>/dev/null || true
	fi
	scen_has "$setup_report" "btrfs: the swap file is on a btrfs filesystem" '^btrfs$'
	btrfs_uuid=$(tr -d '\r' <"$setup_report" | sed -n '/^== uuid ==$/{n;p;}')
	if [ -n "$btrfs_uuid" ] && grep -qF "RESUME=UUID=$btrfs_uuid" "$setup_report" 2>/dev/null; then
		pass "btrfs: the resume target is the btrfs disk's UUID ($btrfs_uuid)"
	else
		fail "btrfs: the resume target is not the btrfs disk's UUID ('$btrfs_uuid')"
	fi
	off=$(tr -d '\r' <"$setup_report" | sed -n '/^== map-swapfile ==$/{n;p;}')
	rec=$(tr -d '\r' <"$setup_report" | sed -n 's/^RESUME_OFFSET=//p' | head -1)
	case $off in
	'' | *[!0-9]*)
		fail "btrfs: map-swapfile -r reported no offset ('$off')"
		off=
		;;
	esac
	if [ -n "$off" ] && [ "$off" = "$rec" ]; then
		pass "btrfs: the recorded resume_offset is map-swapfile -r's value ($off)"
	else
		fail "btrfs: resume_offset '$rec' is not map-swapfile -r's value '$off'"
	fi
	# The new resume target only reaches the kernel through the next boot.
	scen_reboot btrfs-prep
	console_step "$WORK/serial-btrfs-prep.sock" "$WORK/console-btrfs-post.log" \
		--step "$(step_prep scen-btrfs-post.txt)" "@$post" 1800 || true
	scen_wait_report "$post" btrfs-after-reboot
	cmd=$(tr -d '\r' <"$post" | sed -n '/^== cmdline ==$/{n;p;}')
	case $cmd in
	*"resume=UUID=$btrfs_uuid"*) pass "btrfs: the rebooted kernel boots with the btrfs resume target" ;;
	*) fail "btrfs: the rebooted kernel's cmdline has no resume=UUID=$btrfs_uuid" ;;
	esac
	if [ -n "$off" ]; then
		case $cmd in
		*"resume_offset=$off"*) pass "btrfs: the booted cmdline carries the btrfs resume_offset" ;;
		*) fail "btrfs: the booted cmdline has no resume_offset=$off" ;;
		esac
	fi
	if grep -q 'check_rc=0' "$post" 2>/dev/null; then
		pass "btrfs: the helper's check is READY on the btrfs swap file"
	else
		fail "btrfs: the helper's check is not READY on the btrfs swap file"
	fi
	console_step "$WORK/serial-btrfs-prep.sock" "$WORK/console-btrfs-act.log" \
		--step "$(scen_act_step btrfs 'celestial-fast-startup fast-shutdown')" \
		"@$INBOX/scen-btrfs-act" 1800 || true
	scen_has "$WORK/console-btrfs-act.log" "btrfs: the fast shutdown hibernates from the btrfs swap file" \
		'hibernating; the next power-on resumes the kernel'
	scen_expect_exit "btrfs: hibernating powered the VM off" 420
	scen_boot btrfs-verify
	console_step "$WORK/serial-btrfs-verify.sock" "$WORK/console-btrfs-verify.log" \
		--step "$(step_scen_verify btrfs scen-btrfs-verify.txt)" "@$report" 900 || true
	scen_wait_report "$report" btrfs
	if [ "$(scen_verdict "$report")" = RESUMED ]; then
		pass "btrfs: the kernel resumed the image written to the btrfs swap file"
	else
		fail "btrfs: the kernel did not resume from the btrfs swap file"
	fi
	# Put the installed disk back on its own swap file: its fstab entry for the
	# btrfs mount would drop the next boot without that disk into emergency mode.
	body=$(cat <<EOF
swapoff /var/lib/celestial/swap.img 2>/dev/null || true
sed -i '\#^UUID=.* /var/lib/celestial btrfs#d' /etc/fstab
sed -i '\#^/var/lib/celestial/swap.img#d' /etc/fstab
# setup re-adds one comment line for the swap entry, so collapse the rest.
awk '!(/^# Celestial Fast Startup: resume-capable swap file$/ && seen++)' /etc/fstab >/tmp/cfs-fstab; cat /tmp/cfs-fstab >/etc/fstab
umount /var/lib/celestial 2>/dev/null || true
mkdir -p /var/lib/celestial
celestial-fast-startup setup; echo setup_rc=\$?
{ echo "== check =="; celestial-fast-startup check; echo "check_rc=\$?"
echo "== fstab =="; grep -n 'swap\|celestial' /etc/fstab
sync
} >/tmp/cfs-btrfs-restore.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-btrfs-restore.txt http://10.0.2.2:$PORT/up/scen-btrfs-restore.txt
# The restored resume target only reaches the kernel on the next boot, so the
# disk is proven by booting it: a clean boot, no btrfs mount, READY.
sync
systemctl reboot
EOF
)
	console_step "$WORK/serial-btrfs-verify.sock" "$WORK/console-btrfs-restore.log" \
		--step "$(guest_script restore-btrfs "$body")" "@$INBOX/scen-btrfs-restore.txt" 900 || true
	scen_wait_report "$INBOX/scen-btrfs-restore.txt" btrfs-restore
	scen_has "$INBOX/scen-btrfs-restore.txt" "btrfs: the restore points the resume target back at the root filesystem" \
		'resume configuration is current \(UUID='
	sleep 60
	body=$(cat <<EOF
{ echo "== check =="; celestial-fast-startup check; echo "check_rc=\$?"
echo "== fstab =="; grep -n 'swap\\|celestial' /etc/fstab
echo "== mounts =="; findmnt -no TARGET /var/lib/celestial
echo "== cmdline =="; cat /proc/cmdline
sync
} >/tmp/cfs-btrfs-clean.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-btrfs-clean.txt http://10.0.2.2:$PORT/up/scen-btrfs-clean.txt
EOF
)
	console_step "$WORK/serial-btrfs-verify.sock" "$WORK/console-btrfs-clean.log" \
		--step "$(guest_script clean-btrfs "$body")" "@$INBOX/scen-btrfs-clean.txt" 900 || true
	scen_wait_report "$INBOX/scen-btrfs-clean.txt" btrfs-clean
	scen_has "$INBOX/scen-btrfs-clean.txt" "btrfs: the boot after the restore is READY on the root swap file" 'check_rc=0'
	scen_lacks "$INBOX/scen-btrfs-clean.txt" "btrfs: the installed disk no longer needs the btrfs mount" 'celestial btrfs'
	scen_stop
	# The extra disk belongs to this scenario only.
	EXTRA_DRIVES=()
}

# ---- lockdown: the kernel refuses an unverifiable image --------------------
scen_lockdown() {
	local act=$WORK/console-lockdown-act.log report=$INBOX/scen-lockdown-verify.txt
	local post=$INBOX/scen-lockdown-post.txt body
	say "scenario lockdown: kernel lockdown=integrity must refuse the hibernation"
	scen_prep lockdown || {
		scen_stop
		return
	}
	body=$(cat <<EOF
grep -q 'lockdown=integrity' /etc/default/grub ||
	sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"\$/GRUB_CMDLINE_LINUX_DEFAULT="\1 lockdown=integrity"/' /etc/default/grub
grep '^GRUB_CMDLINE_LINUX_DEFAULT' /etc/default/grub
update-grub >/dev/null 2>&1
echo grub_rc=\$?
sync
curl -s -X POST --data done http://10.0.2.2:$PORT/up/scen-lockdown-param
EOF
)
	console_step "$WORK/serial-lockdown-prep.sock" "$WORK/console-lockdown-param.log" \
		--step "$(guest_script param-lockdown "$body")" "@$INBOX/scen-lockdown-param" 900 || true
	scen_reboot lockdown-prep
	body=$(cat <<EOF
{ echo "== lockdown =="; cat /sys/kernel/security/lockdown 2>&1
echo "== cmdline =="; cat /proc/cmdline
echo "== act lockdown =="; celestial-fast-startup fast-shutdown; echo "scenario_rc=\$?"
} 2>&1 | tee /root/scen-lockdown.log
sync
curl -s -m 10 -X POST --data-binary @/root/scen-lockdown.log http://10.0.2.2:$PORT/up/scen-lockdown-act || true
EOF
)
	console_step "$WORK/serial-lockdown-prep.sock" "$act" \
		--step "$(guest_script act-lockdown "$body")" "@$INBOX/scen-lockdown-act" 1800 || true
	scen_expect_exit "lockdown: the VM powered off"
	scen_boot lockdown-b
	console_step "$WORK/serial-lockdown-b.sock" "$WORK/console-lockdown-verify.log" \
		--step "$(step_scen_verify lockdown scen-lockdown-verify.txt)" "@$report" 900 || true
	scen_wait_report "$report" lockdown
	scen_logfile "$report" "$WORK/act-lockdown.log"
	scen_has "$WORK/act-lockdown.log" "lockdown: the guest booted with integrity lockdown active" '\[integrity\]'
	scen_has "$WORK/act-lockdown.log" "lockdown: the helper refuses because the kernel cannot verify an image" 'kernel lockdown is active'
	scen_has "$WORK/act-lockdown.log" "lockdown: it does a real poweroff instead" 'doing a normal poweroff instead'
	scen_has "$WORK/act-lockdown.log" "lockdown: the helper reports the refusal status" 'scenario_rc=2'
	scen_not_resumed "$report" "lockdown: no hibernation image was written"
	scen_has "$report" "lockdown: the boot that refused still had the lockdown it booted with" '\[integrity\]'
	scen_count "$report" "lockdown: the previous boot shut down exactly once" 'Shutting down\.' 1
	# Lockdown is per boot: removing the parameter only takes effect on the next
	# one, so the cleanup is proven by booting again and looking.
	body=$(cat <<EOF
sed -i 's/ lockdown=integrity//' /etc/default/grub
update-grub >/dev/null 2>&1
echo grub_rc=\$?
grep '^GRUB_CMDLINE_LINUX_DEFAULT' /etc/default/grub
sync
systemctl reboot
EOF
)
	console_step "$WORK/serial-lockdown-b.sock" "$WORK/console-lockdown-unlock.log" \
		--step "$(guest_script unlock-lockdown "$body")" "@$INBOX/scen-lockdown-unlock" 30 || true
	sleep 60
	body=$(cat <<EOF
{ echo "== lockdown =="; cat /sys/kernel/security/lockdown 2>&1
echo "== cmdline =="; cat /proc/cmdline
echo "== check =="; celestial-fast-startup check 2>&1; echo "check_rc=\$?"
sync
} >/tmp/cfs-lockdown-post.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-lockdown-post.txt http://10.0.2.2:$PORT/up/scen-lockdown-post.txt
EOF
)
	console_step "$WORK/serial-lockdown-b.sock" "$WORK/console-lockdown-post.log" \
		--step "$(guest_script post-lockdown "$body")" "@$post" 900 || true
	scen_wait_report "$post" lockdown-after-reboot
	scen_has "$post" "lockdown: the next boot has no lockdown" '\[none\]'
	scen_has "$post" "lockdown: the machine is ready again once the parameter is gone" 'check_rc=0'
	scen_stop
}

# Both offset scenarios start from the same broken disk: the two recordings of
# the swap file's offset - the GRUB drop-in the kernel reads and the
# Celestial resume config the initrd generator uses - are moved 4096 pages
# (16 MiB) past the file's real first extent, so neither can find the swap
# header. The guest prints both values for the assertions below.
scen_offset_prologue() {
	cat <<'GUEST'
conf=/etc/celestial/resume.conf
drop=/etc/default/grub.d/99-celestial-fast-startup.cfg
true_off=$(sed -n 's/^RESUME_OFFSET=//p' "$conf" | head -1)
[ -n "$true_off" ] || { echo "no RESUME_OFFSET in $conf"; exit 1; }
bogus=$((true_off + 4096))
sed -i -E "s/^RESUME_OFFSET=.*/RESUME_OFFSET=$bogus/" "$conf"
sed -i -E "s/resume_offset=[0-9]+/resume_offset=$bogus/g" "$drop"
echo "true_offset=$true_off"
echo "bogus_offset=$bogus"
GUEST
}

# ---- badoffset: a deliberately wrong resume_offset= -------------------------
# The kernel learns where the image is from its command line, so a wrong offset
# means no image is found: it prints "PM: Image not found (code -22)" and boots
# cold. That is what a moved or re-created swap file looks like on the next
# boot, before anything repairs it, and the failure has to be a clean one - a
# login screen, not a hang or a half-restored kernel.
scen_badoffset() {
	local act=$WORK/console-badoffset-verify.log param=$INBOX/scen-badoffset-param.txt
	local restored=$INBOX/scen-badoffset-restored.txt
	local report=$INBOX/scen-badoffset-verify.txt body true_off bogus cmdline secs
	say "scenario badoffset: a wrong resume_offset= must boot cold, without hanging"
	scen_prep badoffset || {
		scen_stop
		return
	}
	body=$(cat <<EOF
{
$(scen_offset_prologue)
echo "== grub =="; update-grub >/dev/null 2>&1; echo grub_rc=\$?
echo "== initramfs =="; /usr/local/sbin/celestial-initramfs >/dev/null 2>&1; echo initramfs_rc=\$?
echo "== conf =="; cat "\$conf"
echo "== entry =="; grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg
sync
} >/tmp/cfs-badoffset-param.txt 2>&1
cat /tmp/cfs-badoffset-param.txt
curl -s -X POST --data-binary @/tmp/cfs-badoffset-param.txt http://10.0.2.2:$PORT/up/scen-badoffset-param.txt
EOF
)
	console_step "$WORK/serial-badoffset-prep.sock" "$WORK/console-badoffset-param.log" \
		--step "$(guest_script param-badoffset "$body")" "@$param" 1800 || true
	scen_wait_report "$param" badoffset-param
	true_off=$(sed -n 's/^true_offset=//p' "$param")
	bogus=$(sed -n 's/^bogus_offset=//p' "$param")
	scen_has "$param" "badoffset: the wrong offset reached the boot entry" 'grub_rc=0'
	scen_has "$param" "badoffset: the initramfs carries it too" 'initramfs_rc=0'
	scen_reboot badoffset-prep
	body=$(cat <<EOF
sleep 8
{ echo "== cmdline =="; cat /proc/cmdline
echo "== boot =="; cut -d. -f1 /proc/uptime
echo "== dmesg =="; dmesg | grep -iE "PM:|hibernat" | head -30
echo "== sddm =="; systemctl is-active sddm 2>&1
echo "== check (wrong offset) =="; celestial-fast-startup check 2>&1; echo check_rc=\$?
echo "== restore =="; celestial-fast-startup setup 2>&1; echo setup_rc=\$?
echo "== check (restored) =="; celestial-fast-startup check 2>&1; echo check_after_rc=\$?
echo "== resume conf =="; cat /etc/celestial/resume.conf
echo "== entry =="; grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg
sync
} >/tmp/cfs-badoffset-verify.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-badoffset-verify.txt http://10.0.2.2:$PORT/up/scen-badoffset-verify.txt
EOF
)
	console_step "$WORK/serial-badoffset-prep.sock" "$act" \
		--step "$(guest_script verify-badoffset "$body")" "@$report" 1200 || true
	scen_wait_report "$report" badoffset
	cmdline=$(sed -n '/^== cmdline ==$/{n;p;}' "$report")
	if [ -z "$bogus" ] || [ -z "$true_off" ]; then
		fail "badoffset: the parameter step did not report the offsets"
	elif [ "${cmdline#*resume_offset=$bogus}" != "$cmdline" ]; then
		pass "badoffset: the guest booted with the deliberately wrong offset ($bogus)"
	else
		fail "badoffset: the boot's command line does not carry resume_offset=$bogus ($cmdline)"
	fi
	scen_has "$report" "badoffset: the kernel found no image and booted cold" 'PM: Image not found \(code -22\)'
	scen_not_resumed "$report" "badoffset: nothing was resumed"
	scen_has "$report" "badoffset: SDDM reached a login screen anyway" '^active$'
	secs=$(sed -n '/^== boot ==$/{n;p;}' "$report" | tr -cd '0-9')
	if [ -n "$secs" ] && [ "$secs" -lt 300 ]; then
		pass "badoffset: the cold boot reached a login screen in ${secs}s (no hang)"
	else
		fail "badoffset: the cold boot took ${secs:-no} seconds, so it did not boot cleanly"
	fi
	scen_has "$report" "badoffset: the helper reports the offset as stale" 'resume configuration is missing or stale'
	scen_has "$report" "badoffset: the stale check exits 1" 'check_rc=1'
	scen_has "$report" "badoffset: setup restores the resume configuration" 'setup_rc=0'
	scen_has "$report" "badoffset: the restored configuration names the real offset" "resume_offset=$true_off"
	scen_has "$report" "badoffset: the restored boot entry names the real offset" "resume_offset=$true_off"
	# The running kernel keeps the command line it booted with, so this boot
	# cannot hibernate however correct the files now are - logind says so, and the
	# helper must not claim READY until the machine has booted again.
	scen_has "$report" "badoffset: the running kernel still has the wrong offset" 'logind reports CanHibernate=na'
	scen_has "$report" "badoffset: repaired files alone are not reported as READY" 'check_after_rc=1'
	scen_reboot badoffset-prep
	body=$(cat <<EOF
{ echo "== cmdline =="; cat /proc/cmdline
echo "== dmesg =="; dmesg | grep -iE "PM:|hibernat" | head -20
echo "== check =="; celestial-fast-startup check 2>&1; echo check_rc=\$?
echo "== sddm =="; systemctl is-active sddm 2>&1
sync
} >/tmp/cfs-badoffset-restored.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-badoffset-restored.txt http://10.0.2.2:$PORT/up/scen-badoffset-restored.txt
EOF
)
	console_step "$WORK/serial-badoffset-prep.sock" "$WORK/console-badoffset-restored.log" \
		--step "$(guest_script restored-badoffset "$body")" "@$restored" 1200 || true
	scen_wait_report "$restored" badoffset-restored
	cmdline=$(sed -n '/^== cmdline ==$/{n;p;}' "$restored")
	if [ "${cmdline#*resume_offset=$true_off}" != "$cmdline" ]; then
		pass "badoffset: the next boot's command line carries the real offset ($true_off)"
	else
		fail "badoffset: the next boot still carries a stale offset ($cmdline)"
	fi
	scen_has "$restored" "badoffset: the machine is READY on the boot after the repair" 'check_rc=0'
	scen_has "$restored" "badoffset: the repaired machine still boots cold (no image was written)" 'PM: Image not found \(code -22\)'
	scen_has "$restored" "badoffset: the login screen is back after the repaired boot" '^active$'
	scen_stop
}

# ---- drift: verify-resume repairs an offset that no longer matches ----------
# verify-resume is what the system-sleep hook runs after a hibernation: it
# compares the recorded (target, offset) with the one the swap file needs now
# and repairs the difference. The drift is simulated the way a moved or
# re-created swap file leaves one - both recordings point 4096 pages past the
# file's real first extent - and the repair is proven twice: the configuration
# and boot entry it writes, and the hibernation that resumes with them.
scen_drift() {
	local act=$WORK/console-drift-act.log param=$INBOX/scen-drift-act.txt
	local report=$INBOX/scen-drift-verify.txt boot=$INBOX/scen-drift-boot.txt
	local body true_off bogus cmdline
	say "scenario drift: verify-resume must repair a stale resume_offset"
	scen_prep drift || {
		scen_stop
		return
	}
	body=$(cat <<EOF
{
$(scen_offset_prologue)
echo "== grub =="; update-grub >/dev/null 2>&1; echo grub_rc=\$?
echo "== check (drifted) =="; celestial-fast-startup check 2>&1; echo before_rc=\$?
echo "== verify-resume =="; celestial-fast-startup verify-resume 2>&1; echo verify_rc=\$?
echo "== resume conf =="; cat "\$conf"
echo "== entry =="; grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg
echo "== check (repaired) =="; celestial-fast-startup check 2>&1; echo after_rc=\$?
sync
} >/root/scen-drift.log 2>&1
cat /root/scen-drift.log
curl -s -m 10 -X POST --data-binary @/root/scen-drift.log http://10.0.2.2:$PORT/up/scen-drift-act.txt || true
EOF
)
	console_step "$WORK/serial-drift-prep.sock" "$act" \
		--step "$(guest_script act-drift "$body")" "@$param" 1800 || true
	scen_wait_report "$param" drift-act
	true_off=$(sed -n 's/^true_offset=//p' "$param")
	bogus=$(sed -n 's/^bogus_offset=//p' "$param")
	scen_has "$param" "drift: the stale offset is caught before the repair" 'resume configuration is missing or stale'
	scen_has "$param" "drift: check exits 1 while the offset is stale" 'before_rc=1'
	scen_has "$param" "drift: verify-resume names the drift instead of only warning" \
		'resume configuration is stale \(recorded .*; now .*\); refreshing it'
	scen_has "$param" "drift: verify-resume exits 1 after repairing" 'verify_rc=1'
	scen_has "$param" "drift: the resume configuration names the real offset again" "resume_offset=$true_off"
	scen_has "$param" "drift: the boot entry names the real offset again" "resume_offset=$true_off"
	scen_has "$param" "drift: the machine is READY after the repair" 'after_rc=0'
	# The repaired entry is only proven by the boot that uses it: the kernel keeps
	# the command line of the boot it hibernated from, so a hibernation in the
	# repairing boot would still resume with the stale offset.
	scen_reboot drift-prep
	body=$(cat <<EOF
{ echo "== cmdline =="; cat /proc/cmdline
echo "== check =="; celestial-fast-startup check 2>&1; echo check_rc=\$?
sync
} >/tmp/cfs-drift-boot.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-drift-boot.txt http://10.0.2.2:$PORT/up/scen-drift-boot.txt
EOF
)
	console_step "$WORK/serial-drift-prep.sock" "$WORK/console-drift-boot.log" \
		--step "$(guest_script boot-drift "$body")" "@$boot" 1200 || true
	scen_wait_report "$boot" drift-boot
	cmdline=$(sed -n '/^== cmdline ==$/{n;p;}' "$boot")
	if [ -z "$true_off" ]; then
		fail "drift: the drift step did not report the real offset"
	elif [ "${cmdline#*resume_offset=$true_off}" != "$cmdline" ]; then
		pass "drift: the next boot's command line carries the repaired offset ($true_off)"
	else
		fail "drift: the next boot still does not carry resume_offset=$true_off ($cmdline)"
	fi
	scen_has "$boot" "drift: the repaired configuration is READY on that boot" 'check_rc=0'
	console_step "$WORK/serial-drift-prep.sock" "$WORK/console-drift-hib.log" \
		--step "$(step_hibernate scen-drift-hib)" "@$INBOX/scen-drift-hib" 1800 || true
	scen_expect_exit "drift: the hibernation powered the VM off" 420
	scen_boot drift-b
	console_step "$WORK/serial-drift-b.sock" "$WORK/console-drift-verify.log" \
		--step "$(step_scen_verify drift scen-drift-verify.txt)" "@$report" 900 || true
	scen_wait_report "$report" drift
	if [ "$(scen_verdict "$report")" = RESUMED ]; then
		pass "drift: the kernel resumed from the image after the repair"
	else
		fail "drift: the kernel did not resume after the repair"
	fi
	scen_has "$report" "drift: the resumed kernel's log shows the hibernation entry" 'hibernation entry'
	scen_has "$report" "drift: the machine is READY after the resume" 'check_rc=0'
	scen_stop
}

# ---- prepstale: the boot scen_prep has to replace --------------------------
# scen_prep compares the boot it just made with the pair setup recorded on the
# disk, and boots once more when they differ. A boot whose command line carries a
# stale pair - what a moved or re-created swap file leaves behind - is that case:
# setup repairs the files while that boot is already running, and the running
# kernel keeps the stale command line it started with, so the boot has to be
# replaced before the scenario can hibernate. This scenario leaves the disk in
# exactly that state, so the branch is proven instead of assumed. Three boots:
# the dirtying boot, the stale boot prep has to replace, and the boot after it.
scen_prepstale() {
	local act=$WORK/console-prepstale-act.log param=$INBOX/scen-prepstale-param.txt
	local stale=$INBOX/scen-prep-prepstale.txt fixed=$INBOX/scen-prep-prepstale-b.txt
	local body true_off bogus cmdline
	say "scenario prepstale: a boot with a stale resume pair must be replaced, not fail prep"
	scen_boot prepstale-a
	body=$(cat <<EOF
{
$(scen_offset_prologue)
echo "== grub =="; update-grub >/dev/null 2>&1; echo grub_rc=\$?
echo "== entry =="; grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg
sync
} >/tmp/cfs-prepstale-param.txt 2>&1
curl -s -m 10 -X POST --data-binary @/tmp/cfs-prepstale-param.txt http://10.0.2.2:$PORT/up/scen-prepstale-param.txt
EOF
)
	console_step "$WORK/serial-prepstale-a.sock" "$act" \
		--step "$(guest_script act-prepstale "$body")" "@$param" 1800 || true
	scen_wait_report "$param" prepstale-param
	true_off=$(sed -n 's/^true_offset=//p' "$param")
	bogus=$(sed -n 's/^bogus_offset=//p' "$param")
	scen_has "$param" "prepstale: the stale offset reached the boot loader's entry" 'grub_rc=0'
	scen_has "$param" "prepstale: the entry the next boot reads is the stale one" "resume_offset=$bogus"
	scen_stop
	# prep boots that stale disk: its boot carries the wrong pair, setup repairs the
	# files during it, and the check that follows still refuses - so prep has to
	# reboot once instead of failing the scenario.
	if scen_prep prepstale; then
		cmdline=$(tr -d '\r' <"$stale" | sed -n '/^== cmdline ==$/{n;p;}')
		if [ -n "$bogus" ] && [ "${cmdline#*resume_offset=$bogus}" != "$cmdline" ]; then
			pass "prepstale: the boot prep replaced carried the stale offset ($bogus)"
		else
			fail "prepstale: the boot prep replaced did not carry resume_offset=$bogus ($cmdline)"
		fi
		scen_has "$stale" "prepstale: that boot had to run setup itself" 'check_before=1'
		scen_has "$stale" "prepstale: setup repaired the recording during that boot" "resume_offset=$true_off"
		scen_has "$stale" "prepstale: the repaired boot entry names the real offset" "resume_offset=$true_off"
		scen_has "$stale" "prepstale: the repaired files alone were still not READY" 'logind reports CanHibernate=na'
		scen_has "$stale" "prepstale: that boot's check exits 1" 'check_rc=1'
		scen_has "$fixed" "prepstale: the boot prep made instead carries the real offset" "resume_offset=$true_off"
		scen_has "$fixed" "prepstale: it needed no second setup" 'check_before=0'
		scen_has "$fixed" "prepstale: the machine is READY on that boot" 'check_rc=0'
	fi
	scen_stop
}

# ---- initrd: resume from the initramfs alone, no resume= on the cmdline ----
# The helper records /etc/celestial/resume.conf and the Celestial dracut module
# installs it with a systemd generator in the initrd. Remove the GRUB resume
# arguments, reboot, and the initrd itself must point the kernel at the swap
# file: /proc/cmdline has no resume=, /sys/power/resume is set, logind can
# hibernate, and the next hibernation resumes.
scen_initrd() {
	local prep=$INBOX/scen-initrd-prep.txt boot=$INBOX/scen-initrd-boot.txt
	local report=$INBOX/scen-initrd-verify.txt act=$WORK/console-initrd-prep.log
	local body cmdline
	say "scenario initrd: resume from the initramfs alone, without resume= on the cmdline"
	scen_prep initrd || {
		scen_stop
		return
	}
	body=$(cat <<EOF
{
echo "== before =="
grep -m1 -oE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg || true
mv /etc/default/grub.d/99-celestial-fast-startup.cfg /root/99-celestial-fast-startup.cfg.scenario
update-grub >/dev/null 2>&1; echo grub_rc=\$?
echo "== entry =="
if grep -qE 'resume(_offset)?=[^ ]*' /boot/grub/grub.cfg; then echo resume-still-on-cmdline; else echo no-resume-on-cmdline; fi
sync
} >/tmp/cfs-initrd-prep.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-initrd-prep.txt http://10.0.2.2:$PORT/up/scen-initrd-prep.txt
EOF
)
	console_step "$WORK/serial-initrd-prep.sock" "$act" \
		--step "$(guest_script prep-initrd "$body")" "@$prep" 1200 || true
	scen_wait_report "$prep" initrd-prep
	scen_has "$prep" "initrd: the GRUB entry lost its resume arguments" 'no-resume-on-cmdline'
	scen_has "$prep" "initrd: update-grub succeeded" 'grub_rc=0'
	scen_reboot initrd-prep
	body=$(cat <<EOF
{ echo "== cmdline =="; cat /proc/cmdline
echo "== sysfs =="; echo "resume=\$(cat /sys/power/resume 2>&1) offset=\$(cat /sys/power/resume_offset 2>&1)"
echo "== resume conf =="; cat /etc/celestial/resume.conf 2>&1
echo "== initrd =="; lsinitrd /boot/initrd.img-\$(ls /lib/modules | head -1) 2>/dev/null | grep -E 'celestial-hibernate-resume-generator|etc/celestial/resume.conf' | head -5
echo "== logind =="; echo "call=\$(busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate 2>&1)"
echo "== check =="; celestial-fast-startup check 2>&1; echo check_rc=\$?
sync
} >/tmp/cfs-initrd-boot.txt 2>&1
curl -s -X POST --data-binary @/tmp/cfs-initrd-boot.txt http://10.0.2.2:$PORT/up/$boot
EOF
)
	console_step "$WORK/serial-initrd-prep.sock" "$WORK/console-initrd-boot.log" \
		--step "$(guest_script boot-initrd "$body")" "@$boot" 1200 || true
	scen_wait_report "$boot" initrd-boot
	cmdline=$(sed -n '/^== cmdline ==$/{n;p;}' "$boot" | tr -d '\r')
	case " $cmdline " in
	*" resume="*) fail "initrd: the boot still carries resume= on the command line ($cmdline)" ;;
	*) pass "initrd: the boot has no resume= on the kernel command line" ;;
	esac
	scen_has "$boot" "initrd: the initrd sets /sys/power/resume and the offset" 'resume=[0-9][0-9]*:[0-9][0-9]* offset=[0-9][0-9]*'
	scen_has "$boot" "initrd: the initrd carries the Celestial resume generator" 'celestial-hibernate-resume-generator'
	scen_has "$boot" "initrd: logind reports CanHibernate=yes" 'CanHibernate.*yes'
	scen_has "$boot" "initrd: the machine is READY" 'check_rc=0'
	console_step "$WORK/serial-initrd-prep.sock" "$WORK/console-initrd-hib.log" \
		--step "$(step_hibernate scen-initrd-hib)" "@$INBOX/scen-initrd-hib" 1800 || true
	scen_expect_exit "initrd: the hibernation powered the VM off" 420
	scen_boot initrd-b
	console_step "$WORK/serial-initrd-b.sock" "$WORK/console-initrd-verify.log" \
		--step "$(step_scen_verify initrd scen-initrd-verify.txt 'mv /root/99-celestial-fast-startup.cfg.scenario /etc/default/grub.d/99-celestial-fast-startup.cfg 2>/dev/null; update-grub >/dev/null 2>&1;')" \
		"@$report" 900 || true
	scen_wait_report "$report" initrd
	if [ "$(scen_verdict "$report")" = RESUMED ]; then
		pass "initrd: the kernel resumed from the initramfs-only setup"
	else
		fail "initrd: the kernel did not resume from the initramfs-only setup"
	fi
	if has_greeter_session "$report"; then
		pass "initrd: the SDDM greeter session stays after the resume"
	else
		fail "initrd: the SDDM greeter session is gone after the resume"
	fi
	scen_has "$report" "initrd: the resumed kernel's log shows the hibernation entry" 'hibernation entry'
	scen_has "$report" "initrd: the machine is READY after the resume" 'check_rc=0'
	scen_stop
}

# ---- live: the refusal on a genuinely live-booted guest --------------------
scen_live() {
	local iso=${LIVE_ISO:-$ISO} act=$WORK/console-live-act.log
	say "scenario live: a live medium must refuse and power off for real"
	rm -rf "$WORK/liveboot"
	mkdir -p "$WORK/liveboot"
	if ! bsdtar -xf "$iso" -C "$WORK/liveboot" live/vmlinuz live/initrd.img 2>/dev/null; then
		fail "live: $iso carries no live/vmlinuz (a netinst has none; pass --live-iso)"
		return
	fi
	scen_stop
	# Same kernel and initrd the live medium boots, with the live-boot argument
	# and a serial console. Multi-user, because the refusal does not need Plasma.
	"$QEMU" -name celestial-faststartup-live -m 1024 -smp 2 "${ACCEL[@]}" \
		-display none -boot d -cdrom "$iso" \
		-kernel "$WORK/liveboot/live/vmlinuz" -initrd "$WORK/liveboot/live/initrd.img" \
		-append "boot=live config console=ttyS0,115200 systemd.unit=multi-user.target" \
		-nic user,model=e1000 \
		-serial "unix:$WORK/serial-live.sock,server=on,wait=off" \
		>"$WORK/qemu-live.log" 2>&1 &
	QEMU_PID=$!
	console_step_as user live '$ ' "$WORK/serial-live.sock" "$act" \
		--step "$(live_act_step)" "@$INBOX/scen-live-act" 1200 || true
	scen_has "$act" "live: the guest booted the live medium" 'LIVE-CMDLINE'
	scen_has "$act" "live: the helper refuses on a live medium" 'fast startup needs an installed system'
	scen_has "$act" "live: it says why (RAM and zram)" 'runs from RAM'
	scen_has "$act" "live: a normal poweroff is requested" 'doing a normal poweroff instead'
	scen_has "$act" "live: the helper reports the refusal status" 'scenario_rc=2'
	scen_expect_exit "live: the refusal powered the VM off"
}

# ------------------------------------------------------------------------ main

say "ISO $ISO ($(du -h -- "$ISO" | cut -f1)), $MEM MiB RAM, $DISK_GIB GiB disk, $CYCLES cycle(s)"
if [ "$INSTALL" = 1 ]; then
	phase_install || {
		KEEP=1
		die "the install phase failed (see $WORK/install.log)"
	}
fi

if [ "${#SCENARIOS[@]}" -gt 0 ]; then
	say "scenarios: ${SCENARIOS[*]}"
	for s in "${SCENARIOS[@]}"; do
		echo
		say "=== scenario: $s ==="
		"scen_$s"
	done
	scen_stop
	echo
	if [ "$fails" -eq 0 ]; then
		echo "fast-startup: OK (${#SCENARIOS[@]} scenario(s) run in real guests)"
		exit 0
	fi
	echo "fast-startup: FAILED ($fails check(s)); work directory: $WORK"
	KEEP=1
	exit 1
fi

cycle=1
while [ "$cycle" -le "$CYCLES" ]; do
	phase_hibernate "$cycle" || {
		KEEP=1
		die "cycle $cycle: the hibernation phase failed (see $WORK)"
	}
	phase_verify "$cycle" || true
	cycle=$((cycle + 1))
done

echo
if [ "$fails" -eq 0 ]; then
	echo "fast-startup: OK ($CYCLES cycle(s) hibernated and resumed)"
	exit 0
fi
echo "fast-startup: FAILED ($fails check(s)); work directory: $WORK"
KEEP=1
exit 1
