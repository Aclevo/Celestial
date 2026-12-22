#!/bin/bash
# Prove that the 5.0.0 size cuts really left the live image.
#
# Run inside the live session by scripts/smoke-harness.sh, which fetches this
# script over HTTP and watches for the report it posts back:
#
#   Java         the runtime and its metapackages are gone from PATH, the files
#                and dpkg's own records,
#   Thunderbird  the mail client, its launcher and its MIME handlers are gone,
#   locales      French and every other ungenerated language is gone from
#                /usr/share/locale, English is still there,
#   apt          a live session can still fetch indexes and see packages.
#
# Every check prints one line starting with OK or FAIL, so the harness can judge
# the report without parsing prose.
PATH=/usr/sbin:/sbin:$PATH
export PATH
HOST=${SMOKE_HOST:-http://10.0.2.2:8099}
R=/tmp/verify-removals.txt
[ -n "${WAYLAND_DISPLAY:-}" ] || export DISPLAY=${DISPLAY:-:0}
: >"$R"
exec >>"$R" 2>&1
post() { curl -s --max-time 20 -X POST --data-binary @"$1" "$HOST/up/$2" >/dev/null 2>&1; }
trap 'post "$R" verify-removals.txt' EXIT

fail=0
ok() { echo "OK   $*"; }
bad() {
	echo "FAIL $*"
	fail=$((fail + 1))
}

echo "===== IDENTITY ====="
id
echo "session: ${XDG_SESSION_TYPE:-?} ${XDG_CURRENT_DESKTOP:-?}"
echo "plasmashell: $(pgrep -c -x plasmashell 2>/dev/null || echo 0) process"

echo
echo "===== JAVA ====="
if command -v java >/dev/null 2>&1; then
	bad "java is still on PATH: $(command -v java)"
else
	ok "no java on PATH"
fi
if [ -e /usr/lib/jvm ]; then
	bad "/usr/lib/jvm still exists ($(du -sh /usr/lib/jvm 2>/dev/null | cut -f1))"
else
	ok "no /usr/lib/jvm"
fi
if dpkg -l 2>/dev/null | awk '$1 == "ii" && $2 ~ /^(default-jre|openjdk-.*|java-common|ca-certificates-java)$/' | grep -q .; then
	bad "a Java package is still installed: $(dpkg -l 2>/dev/null | awk '$1 == "ii" && $2 ~ /java/ { print $2 }' | tr '\n' ' ')"
else
	ok "no Java package in dpkg"
fi
echo "residue: $(find /usr/lib/jvm /usr/share/java /etc/java* -maxdepth 1 2>/dev/null | wc -l) path(s) under the java directories"

echo
echo "===== THUNDERBIRD ====="
if command -v thunderbird >/dev/null 2>&1; then
	bad "thunderbird is still on PATH"
else
	ok "no thunderbird on PATH"
fi
if [ -e /usr/share/applications/thunderbird.desktop ]; then
	bad "thunderbird.desktop is still installed"
else
	ok "no Thunderbird launcher"
fi
if grep -q 'thunderbird.desktop' /usr/share/applications/mimeinfo.cache 2>/dev/null; then
	bad "mimeinfo.cache still names thunderbird.desktop"
else
	ok "no Thunderbird MIME handler"
fi

echo
echo "===== FIRMWARE ====="
# AMD graphics and Atheros wifi firmware must be here: a build whose pool was
# empty skipped the restore and shipped without them.
for dir in amdgpu ath10k ath11k; do
	if [ -d "/usr/lib/firmware/$dir" ]; then
		count=$(find "/usr/lib/firmware/$dir" -type f 2>/dev/null | wc -l)
		if [ "$count" -gt 0 ]; then
			ok "$dir firmware: $count files, $(du -sh "/usr/lib/firmware/$dir" 2>/dev/null | cut -f1)"
		else
			bad "/usr/lib/firmware/$dir is empty"
		fi
	else
		bad "/usr/lib/firmware/$dir is missing"
	fi
done
echo "total firmware: $(du -sh /usr/lib/firmware 2>/dev/null | cut -f1)"

echo
echo "===== LOCALES ====="
if [ -d /usr/share/locale/fr ]; then
	bad "/usr/share/locale/fr still exists"
else
	ok "no /usr/share/locale/fr"
fi
others=$(ls /usr/share/locale 2>/dev/null | grep -v '^en' | grep -v '^locale\.alias$' | tr '\n' ' ')
if [ -n "$others" ]; then
	bad "unexpected language directories: $others"
else
	ok "no /usr/share/locale directory outside English"
fi
echo "kept: $(ls /usr/share/locale 2>/dev/null | tr '\n' ' ')"
echo "locale -a: $(locale -a 2>/dev/null | tr '\n' ' ')"
if locale -a 2>/dev/null | grep -qx 'en_US.utf8'; then
	ok "en_US.UTF-8 is still generated"
else
	bad "en_US.UTF-8 is missing from locale -a"
fi
paks=$(ls /usr/share/qt6/translations/qtwebengine_locales 2>/dev/null | tr '\n' ' ')
echo "QtWebEngine locales: $paks"
if [ -n "$paks" ] && ! printf '%s\n' $paks | grep -qv '^en-'; then
	ok "QtWebEngine keeps only its English locales"
else
	bad "QtWebEngine still has non-English locales"
fi

echo
echo "===== APT ====="
if timeout 240 sudo -n apt-get update >/tmp/apt-update.log 2>&1; then
	ok "apt-get update finished: $(wc -l </tmp/apt-update.log) line(s)"
else
	bad "apt-get update failed: $(tail -3 /tmp/apt-update.log | tr '\n' ' ')"
fi
if apt-cache policy java-common 2>/dev/null | grep -q 'Candidate:'; then
	ok "apt can still see packages (java-common has a candidate)"
else
	bad "apt-cache cannot see java-common"
fi
if sudo -n apt-get install -s --no-install-recommends java-common >/tmp/apt-install.log 2>&1; then
	ok "apt can still plan an install: $(grep -c '^Inst' /tmp/apt-install.log) package(s)"
else
	bad "apt-get install -s failed: $(tail -3 /tmp/apt-install.log | tr '\n' ' ')"
fi

echo
echo "===== IMAGE ====="
ls -l /run/live/medium/live/filesystem.squashfs 2>/dev/null
df -h / 2>/dev/null | tail -1

echo
echo "failures=$fail"
