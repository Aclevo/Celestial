#!/bin/bash
# Tests for /usr/local/bin/celestial-health-report with mocked command output.
#
# usage: tests/test-health-report.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
SCRIPT=$REPO_ROOT/config/includes.chroot/usr/local/bin/celestial-health-report
PASS=0
FAIL=0

pass() { printf 'PASS  %s\n' "$*"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n' "$*"; FAIL=$((FAIL + 1)); }

# run_report MOCKDIR -> report output (exit status checked separately)
run_report() {
	CELESTIAL_HEALTH_PATH=$1:/usr/bin:/bin "$SCRIPT" 2>&1
}

# Build one mock command directory per scenario.
new_mock() {
	local dir
	dir=$(mktemp -d /tmp/health-test.XXXXXX)
	echo "$dir"
}

write_mock() { # write_mock DIR NAME BODY
	printf '#!/bin/sh\n%s\n' "$3" >"$1/$2"
	chmod +x "$1/$2"
}

check_contains() { # check_contains TEXT NEEDLE NAME
	if printf '%s\n' "$1" | grep -Fq -- "$2"; then
		pass "$3"
	else
		fail "$3 (missing: $2)"
		printf '%s\n' "$1" | sed 's/^/    /'
	fi
}

check_not_contains() {
	if printf '%s\n' "$1" | grep -Fq -- "$2"; then
		fail "$3 (unexpected: $2)"
	else
		pass "$3"
	fi
}

# A directory with every command present and healthy. Individual scenarios
# override single commands.
healthy_mock() {
	local dir
	dir=$(new_mock)
	write_mock "$dir" lsblk 'echo "/dev/sda disk"'
	write_mock "$dir" smartctl \
		'echo "SMART overall-health self-assessment test result: PASSED"'
	write_mock "$dir" systemctl 'exit 0'
	write_mock "$dir" dmesg 'echo "Linux version test"; echo "ACPI: boot ok"'
	write_mock "$dir" findmnt 'echo "/"'
	write_mock "$dir" btrfs \
		'echo "[/dev/sda].write_io_errs    0"
echo "[/dev/sda].read_io_errs     0"
echo "[/dev/sda].corruption_errs  0"'
	write_mock "$dir" df 'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda2 1000000 400000 600000 40% /"'
	echo "$dir"
}

echo "test-health-report"

# 1. Healthy system: summary says no problems and every check is OK.
m=$(healthy_mock)
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
rc=$?
[ "$rc" = 0 ] && pass "healthy report exits 0" || fail "healthy report exit $rc"
check_contains "$out" "Summary: No problems found" "healthy summary"
for sec in "Disk health (SMART/NVMe) [OK]" \
	"Failed systemd services [OK]" \
	"Memory and hardware errors (kernel log) [OK]" \
	"File system and disk errors (Btrfs/kernel) [OK]" \
	"Low disk space [OK]"; do
	check_contains "$out" "$sec" "healthy has '$sec'"
done
check_contains "$out" "/dev/sda: healthy (SMART passed)" "healthy disk detail"
rm -rf "$m"

# 2. Failed services, failed SMART, kernel hardware error, Btrfs errors and
#    low space: every check reports PROBLEM and the summary names them all.
m=$(healthy_mock)
write_mock "$m" smartctl \
	'echo "SMART overall-health self-assessment test result: FAILED!"; exit 8'
write_mock "$m" systemctl \
	'echo "celestial-test.service loaded failed failed Test unit"'
write_mock "$m" dmesg \
	'echo "Linux version test"
echo "mce: [Hardware Error]: Machine check events logged"'
write_mock "$m" btrfs \
	'echo "[/dev/sda].write_io_errs    3"
echo "[/dev/sda].read_io_errs     0"'
write_mock "$m" df 'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda2 1000000 950000 50000 95% /"'
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
rc=$?
[ "$rc" = 0 ] && pass "problem report still exits 0" || fail "problem report exit $rc"
check_contains "$out" "5 problems found: Disk health (SMART/NVMe), Failed systemd services, Memory and hardware errors (kernel log), File system and disk errors (Btrfs/kernel), Low disk space" "problem summary lists all checks"
check_contains "$out" "Disk health (SMART/NVMe) [PROBLEM]" "SMART FAILED is a problem"
check_contains "$out" "Failed systemd services [PROBLEM]" "failed unit is a problem"
check_contains "$out" "celestial-test.service" "failed unit name is shown"
check_contains "$out" "Memory and hardware errors (kernel log) [PROBLEM]" "kernel error is a problem"
check_contains "$out" "File system and disk errors (Btrfs/kernel) [PROBLEM]" "btrfs error is a problem"
check_contains "$out" "write_io_errs    3" "btrfs counter is shown"
check_contains "$out" "Low disk space [PROBLEM]" "95% full is a problem"
check_contains "$out" "/ is 95% full" "full mount is shown"
rm -rf "$m"

# 3. Missing tools and unsupported hardware: "not available", no problems.
m=$(new_mock)
write_mock "$m" lsblk 'echo "/dev/sda disk"'
write_mock "$m" smartctl 'echo "Device does not support SMART"; exit 4'
write_mock "$m" systemctl 'echo "System has not been booted with systemd"; exit 1'
write_mock "$m" dmesg 'echo "operation not permitted"; exit 1'
write_mock "$m" journalctl 'echo "No journal files"; exit 1'
write_mock "$m" findmnt 'exit 1'
write_mock "$m" df 'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda2 1000000 100000 900000 10% /"'
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
rc=$?
[ "$rc" = 0 ] && pass "unsupported report exits 0" || fail "unsupported report exit $rc"
check_contains "$out" "Summary: No problems found" "not available is not a problem"
check_contains "$out" "Disk health (SMART/NVMe) [NOT AVAILABLE]" "unsupported SMART is not available"
check_contains "$out" "/dev/sda: not available" "unsupported disk is named not available"
check_contains "$out" "Failed systemd services [NOT AVAILABLE]" "no systemd bus is not available"
check_contains "$out" "Memory and hardware errors (kernel log) [NOT AVAILABLE]" "no kernel log is not available"
check_contains "$out" "File system and disk errors (Btrfs/kernel) [NOT AVAILABLE]" "no btrfs and no kernel log is not available"
check_contains "$out" "Low disk space [OK]" "low space still checks without the other tools"
rm -rf "$m"

# 4. Missing smartctl and nvme: disk health is not available and the rest runs.
m=$(healthy_mock)
rm -f "$m/smartctl"
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
check_contains "$out" "Disk health (SMART/NVMe) [NOT AVAILABLE]" "missing smartctl is not available"
check_contains "$out" "Failed systemd services [OK]" "other checks still run"
rm -rf "$m"

# 5. NVMe fallback with nvme-cli when smartctl cannot read the disk.
m=$(new_mock)
write_mock "$m" lsblk 'echo "/dev/nvme0 disk"'
write_mock "$m" smartctl 'echo "Unable to detect device type"; exit 1'
write_mock "$m" nvme 'echo "critical_warning : 0"'
write_mock "$m" systemctl 'exit 0'
write_mock "$m" dmesg 'echo "clean kernel log"'
write_mock "$m" findmnt 'exit 1'
write_mock "$m" df 'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/nvme0n1p2 1000000 100000 900000 10% /"'
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
check_contains "$out" "/dev/nvme0: healthy (NVMe)" "nvme fallback reports healthy"
check_contains "$out" "Disk health (SMART/NVMe) [OK]" "nvme disk check is OK"
rm -rf "$m"

# 6. Kernel log disk/Btrfs error alone is reported.
m=$(healthy_mock)
write_mock "$m" dmesg \
	'echo "BTRFS error (device sda2): csum failed root 5 ino 8"'
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
check_contains "$out" "File system and disk errors (Btrfs/kernel) [PROBLEM]" "kernel btrfs error is a problem"
check_contains "$out" "BTRFS error (device sda2)" "btrfs kernel line is shown"
check_not_contains "$out" "Memory and hardware errors (kernel log) [PROBLEM]" "btrfs line is not a memory error"
rm -rf "$m"

# 7. A full-looking read-only live ISO mount is not low disk space.
m=$(healthy_mock)
write_mock "$m" df 'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sr0 2000000 320000 6 16% /run/live/medium"
echo "/dev/sda2 1000000 400000 600000 40% /"'
out=$(CELESTIAL_HEALTH_PATH=$m:/usr/bin:/bin "$SCRIPT")
check_contains "$out" "Summary: No problems found" "live ISO mount is not a disk problem"
check_contains "$out" "Low disk space [OK]" "live ISO mount keeps low space OK"
check_not_contains "$out" "/run/live/medium" "live ISO mount is not listed"
rm -rf "$m"

echo
if [ "$FAIL" = 0 ]; then
	echo "test-health-report: OK ($PASS PASS)"
	exit 0
fi
echo "test-health-report: FAILED ($FAIL FAIL, $PASS PASS)"
exit 1
