#!/bin/bash
# Unit check: a failed crash report write prints a warning, but the live
# medium stays quiet because it writes no report by design.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
C=$TREE/usr/local/bin/celestial-crash-screen
T=$(mktemp -d /var/tmp/test-crash-report.XXXXXX)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2])' \
	"$C" "$T/crash.pyc" 2>/dev/null &&
	ok "crash screen compiles" || bad "crash screen does not compile"
grep -Fq 'cannot write the crash' "$C" &&
	ok "crash screen has a report-write warning" ||
	bad "crash screen has no report-write warning"

mkdir -p "$T/lib"
cp "$TREE/usr/local/lib/celestial/crash_reports.py" "$T/lib/"
cp "$C" "$T/crash-screen.py"
sed -i "s|sys.path.insert(0, \"/usr/local/lib/celestial\")|sys.path.insert(0, '$T/lib')|" \
	"$T/crash-screen.py"
python3 - "$T/crash-screen.py" <<'PY'
import contextlib, importlib.util, io, sys
screen_path = sys.argv[1]
spec = importlib.util.spec_from_file_location('crash_screen', screen_path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
m.cr.save_report = lambda *a, **k: None
class A:
    stop_code = 'TEST'; reason = 'test'; unit = ''; message = ''
    help_url = ''; details = ''; no_journal = True; save_report = True
m.run_cmd = lambda *a, **k: (1, '')
m.failed_units = lambda: []
m.make_qr = lambda *_a, **_k: None
for live, want_warn in ((False, True), (True, False)):
    m.cr.is_live = lambda live=live: live
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        try:
            m.build_state(A())
        except Exception as exc:
            print('build_state failed: %r' % exc, file=sys.stderr)
            raise SystemExit(1)
    got = 'cannot write the crash report' in err.getvalue()
    if got != want_warn:
        print('FAIL: live=%s warning=%s' % (live, got))
        raise SystemExit(1)
print('ok: warning prints off the live medium and not on it')
PY
[ $? -eq 0 ] && ok "crash report write failure warns correctly" ||
	bad "crash report write warning is wrong"

echo
if [ "$fails" = 0 ]; then
	echo "test-crash-report-warning: all checks passed"
	exit 0
fi
echo "test-crash-report-warning: $fails check(s) failed" >&2
exit 1
