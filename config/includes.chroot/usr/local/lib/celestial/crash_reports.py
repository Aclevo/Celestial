"""Shared crash-report storage for Celestial.

The crash screen writes reports here and the post-login report window reads
them.  A report is a log file plus a small key=value meta file next to it.

Primary format, in /var/log/celestial-crash/:

    <name>.log      the full crash log (text)
    <name>.meta     timestamp=..., stop_code=..., kernel=..., reason=...

The reader is deliberately tolerant: it accepts <name>.log.meta or
<name>.json for the meta file, accepts "key: value" lines and simple JSON, and
also lists any other file that has one of those meta files next to it.  A
*.log file without meta is listed too, with the file's mtime and UNKNOWN.
"""
import datetime
import json
import os
import re
import shlex
import tempfile

REPORT_DIR = "/var/log/celestial-crash"
CONFIG = "/etc/celestial/crash-screen.conf"
DEFAULT_HELP_URL = "https://github.com/Aclevo/Celestial/issues"

TIMESTAMP_KEYS = {
    "timestamp", "time", "date", "datetime", "created", "created_at",
    "crash_time", "when",
}
STOP_KEYS = {
    "stop_code", "stopcode", "stop", "code", "error_code", "panic_type",
    "error",
}
KERNEL_KEYS = {
    "kernel", "kernel_version", "kernelversion", "uname", "kernel_release",
}
REASON_KEYS = {"reason", "panic_reason", "message", "summary", "details",
               "cause"}
UNIT_KEYS = {"unit", "failed_unit", "service"}


def load_config(path=CONFIG):
    """Read KEY=VALUE lines from the crash screen config. Data, not shell."""
    values = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                key = key.strip()
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                    value = value[1:-1]
                values[key] = value
    except OSError:
        pass
    return values


def config_list(key, default=""):
    value = load_config().get(key, default)
    try:
        return shlex.split(value)
    except ValueError:
        return value.split()


def help_url(stop_code="", forced=None):
    base = forced or load_config().get("HELP_URL") or DEFAULT_HELP_URL
    if not stop_code:
        return base
    sep = "&" if "?" in base else "?"
    return "%s%sstop=%s" % (base, sep, stop_code)


def is_live():
    if os.path.isdir("/run/live"):
        return True
    try:
        with open("/proc/cmdline", encoding="utf-8", errors="replace") as fh:
            return "boot=live" in fh.read().split()
    except OSError:
        return False


def _norm_key(key):
    key = re.sub(r"[^a-z0-9]+", "_", key.strip().lower())
    return key.strip("_")


def _map_meta(result, key, value):
    key = _norm_key(key)
    if not key:
        return
    if isinstance(value, (dict, list)):
        return
    value = str(value).strip().strip("\"'")
    if not value:
        return
    if key in TIMESTAMP_KEYS:
        result.setdefault("timestamp", value)
    elif key in STOP_KEYS:
        result.setdefault("stop_code", value)
    elif key in KERNEL_KEYS:
        result.setdefault("kernel", value)
    elif key in REASON_KEYS:
        result.setdefault("reason", value)
    elif key in UNIT_KEYS:
        result.setdefault("unit", value)


def parse_meta_text(text):
    result = {}
    stripped = text.lstrip()
    if stripped.startswith("{"):
        try:
            data = json.loads(text)
        except (ValueError, TypeError):
            data = None
        if isinstance(data, dict):
            for key, value in data.items():
                _map_meta(result, key, value)
            if result:
                return result
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if "=" in line:
            key, value = line.split("=", 1)
        elif ":" in line:
            key, value = line.split(":", 1)
        else:
            continue
        _map_meta(result, key, value)
    return result


def read_meta(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return parse_meta_text(handle.read(65536))
    except OSError:
        return {}


def meta_candidates(log_path):
    base = os.path.basename(log_path)
    directory = os.path.dirname(log_path)
    if base.endswith(".log"):
        stem = base[:-4]
    else:
        stem = os.path.splitext(base)[0]
    names = []
    for name in (base + ".meta", stem + ".meta", base + ".json",
                 stem + ".json"):
        if name not in names:
            names.append(name)
    return [os.path.join(directory, name) for name in names]


def _looks_like_meta(name):
    low = name.lower()
    return low.endswith((".meta", ".json", ".md", ".swp", ".tmp"))


def _header_meta(path):
    """A fallback for a log whose first lines carry the meta as key: value."""
    lines = []
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for _ in range(20):
                line = handle.readline()
                if not line:
                    break
                lines.append(line.rstrip("\n"))
    except OSError:
        return {}
    text = "\n".join(lines)
    return parse_meta_text(text)


def normalize_timestamp(raw):
    if not raw:
        return None
    value = str(raw).strip().strip("\"'")
    iso = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        dt = datetime.datetime.fromisoformat(iso)
        if dt.tzinfo is not None:
            dt = dt.astimezone()
        return dt.strftime("%Y-%m-%d %H:%M")
    except ValueError:
        pass
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M",
                "%Y/%m/%d %H:%M:%S", "%Y/%m/%d %H:%M",
                "%d %b %Y %H:%M:%S", "%Y%m%d-%H%M%S"):
        try:
            return datetime.datetime.strptime(value, fmt).strftime(
                "%Y-%m-%d %H:%M")
        except ValueError:
            continue
    return value[:40]


def _timestamp_epoch(raw, fallback):
    if not raw:
        return fallback
    value = str(raw).strip().strip("\"'")
    iso = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        dt = datetime.datetime.fromisoformat(iso)
        if dt.tzinfo is None:
            dt = dt.astimezone()
        return dt.timestamp()
    except ValueError:
        pass
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M",
                "%Y/%m/%d %H:%M:%S", "%Y/%m/%d %H:%M",
                "%Y%m%d-%H%M%S"):
        try:
            return datetime.datetime.strptime(value, fmt).timestamp()
        except ValueError:
            continue
    return fallback


def _stop_from_name(name):
    low = name.lower()
    for needle, code in (("panic", "KERNEL_PANIC"), ("oops", "KERNEL_OOPS"),
                         ("emerg", "EMERGENCY"), ("sddm", "SDDM_FAILED"),
                         ("display", "DISPLAY_MANAGER_FAILED")):
        if needle in low:
            return code
    return "UNKNOWN"


def discover_reports(report_dir=REPORT_DIR):
    """Return all crash reports in report_dir, newest first."""
    reports = []
    try:
        names = sorted(os.listdir(report_dir))
    except OSError:
        return reports
    for name in names:
        if name.startswith("."):
            continue
        path = os.path.join(report_dir, name)
        try:
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            st = os.stat(path)
        except OSError:
            continue
        if _looks_like_meta(name):
            continue
        meta = {}
        meta_path = None
        for candidate in meta_candidates(path):
            if os.path.isfile(candidate):
                found = read_meta(candidate)
                if found:
                    meta = found
                    meta_path = candidate
                    break
        is_log = name.lower().endswith(".log")
        if not is_log and meta_path is None:
            # A non-log file is only a report when it has meta next to it.
            continue
        header = {}
        if not meta and is_log:
            header = _header_meta(path)
            meta = header
        raw_ts = meta.get("timestamp")
        if not raw_ts:
            raw_ts = datetime.datetime.fromtimestamp(st.st_mtime).strftime(
                "%Y-%m-%d %H:%M:%S")
        timestamp = normalize_timestamp(raw_ts)
        stop_code = meta.get("stop_code") or _stop_from_name(name)
        reports.append({
            "name": name,
            "path": path,
            "meta_path": meta_path,
            "timestamp_raw": raw_ts,
            "timestamp": timestamp,
            "stop_code": stop_code,
            "kernel": meta.get("kernel", "unknown"),
            "reason": meta.get("reason", ""),
            "unit": meta.get("unit", ""),
            "size": st.st_size,
            "mtime": st.st_mtime,
            "mtime_ns": getattr(st, "st_mtime_ns", int(st.st_mtime * 1e9)),
            "sort": _timestamp_epoch(raw_ts, st.st_mtime),
        })
    reports.sort(key=lambda r: (r["sort"], r["mtime"]), reverse=True)
    return reports


def state_file():
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(
        os.path.expanduser("~"), ".local", "state")
    return os.path.join(base, "celestial-crash-reports.json")


def load_seen():
    try:
        with open(state_file(), encoding="utf-8") as handle:
            data = json.load(handle)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def report_signature(report):
    return [int(report.get("mtime_ns", 0)), int(report.get("size", 0))]


def is_seen(report, seen=None):
    if seen is None:
        seen = load_seen()
    return seen.get(report["name"]) == report_signature(report)


def mark_seen(report):
    seen = load_seen()
    seen[report["name"]] = report_signature(report)
    path = state_file()
    directory = os.path.dirname(path)
    os.makedirs(directory, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".celestial-crash-", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(seen, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return path


def _safe_code(stop_code):
    code = re.sub(r"[^A-Za-z0-9_.-]+", "_", stop_code or "CRASH")
    return code.strip("_")[:48] or "CRASH"


def _write_file(path, text):
    directory = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".celestial-crash-", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def save_report(stop_code, reason="", log_text="", kernel="unknown",
                unit="", report_dir=REPORT_DIR):
    """Write one crash report. No-op on the live medium."""
    if is_live():
        return None
    try:
        os.makedirs(report_dir, mode=0o755, exist_ok=True)
    except OSError:
        return None
    now = datetime.datetime.now().astimezone()
    stamp = now.isoformat(timespec="seconds")
    stem = "%s-%s" % (now.strftime("%Y%m%d-%H%M%S"),
                      _safe_code(stop_code))
    log_path = os.path.join(report_dir, stem + ".log")
    counter = 1
    while os.path.exists(log_path):
        counter += 1
        log_path = os.path.join(report_dir, "%s-%d.log" % (stem, counter))
    stem = log_path[:-4]
    meta_path = stem + ".meta"
    header = [
        "Celestial Linux crash report",
        "timestamp: %s" % stamp,
        "stop_code: %s" % (stop_code or "UNKNOWN"),
        "kernel: %s" % (kernel or "unknown"),
    ]
    if unit:
        header.append("unit: %s" % unit)
    if reason:
        header.append("reason: %s" % reason)
    header.append("")
    try:
        _write_file(log_path, "\n".join(header) + (log_text or "") + "\n")
    except OSError:
        return None
    meta = [
        "timestamp=%s" % stamp,
        "stop_code=%s" % (stop_code or "UNKNOWN"),
        "kernel=%s" % (kernel or "unknown"),
    ]
    if reason:
        meta.append("reason=%s" % reason.replace("\n", " "))
    if unit:
        meta.append("unit=%s" % unit)
    try:
        _write_file(meta_path, "\n".join(meta) + "\n")
    except OSError:
        try:
            os.unlink(log_path)
        except OSError:
            pass
        return None
    return log_path
