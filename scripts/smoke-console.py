#!/usr/bin/env python3
"""Log in on a QEMU serial console and run the smoke-test steps.

Called by scripts/smoke-harness.sh. Each step types one shell command into the
logged-in session and then waits for a marker file that the guest creates by
POSTing its report to the harness server - so the wait proves the upload path
works, and a session that hangs fails the step instead of blocking forever.

usage: smoke-console.py --sock S [--user U --pass P]
                        --step "cmd" @MARKER_FILE TIMEOUT [--step ...]

Exit status 0 when every step reached its marker, 1 otherwise.
"""
import argparse
import os
import socket
import sys
import time

CHUNK = 8           # bytes typed at a time, so the guest UART never drops input
CHUNK_PAUSE = 0.04  # seconds between chunks (a busy guest drops faster input)
LINE_PAUSE = 0.4    # seconds after a newline, so the prompt is back before the
                    # next line is typed
SETTLE = 3.0        # seconds after login before the first step, while the last
                    # of the boot's own output drains
GUARD = " "         # typed before each line of a multi-line command: the guest
                    # UART can drop the first byte typed while it is still
                    # printing, and a leading space costs the shell nothing


class Console:
    def __init__(self, path, boot_timeout):
        deadline = time.time() + boot_timeout
        while True:
            try:
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.settimeout(5)
                self.sock.connect(path)
                break
            except OSError:
                if time.time() > deadline:
                    sys.exit("smoke-console: %s never appeared" % path)
                time.sleep(0.5)
        self.buf = ""

    def fill(self):
        try:
            chunk = self.sock.recv(4096)
        except socket.timeout:
            return False
        if not chunk:
            sys.exit("smoke-console: serial connection closed")
        data = chunk.decode("utf-8", "replace")
        sys.stdout.write(data)
        sys.stdout.flush()
        self.buf += data
        return True

    def expect(self, marker, timeout, what):
        return self.expect_either((marker,), timeout, what)

    def expect_either(self, markers, timeout, what, nudge=False):
        """Wait for any of markers; optionally poke the console with CR so a
        session that was restored from a hibernation image redraws its prompt.
        Returns the marker that matched."""
        deadline = time.time() + timeout
        last_nudge = time.time()
        while True:
            for marker in markers:
                if marker in self.buf:
                    idx = self.buf.index(marker) + len(marker)
                    self.buf = self.buf[idx:]
                    return marker
            if time.time() > deadline:
                sys.exit("smoke-console: timed out after %ss waiting for %r (%s)"
                         % (timeout, list(markers), what))
            if nudge and time.time() - last_nudge > 3:
                self.send("\r")
                last_nudge = time.time()
            self.fill()

    def wait_file(self, path, timeout, what):
        deadline = time.time() + timeout
        while True:
            if os.path.exists(path) and os.path.getsize(path) > 0:
                return True
            if time.time() > deadline:
                sys.exit("smoke-console: timed out after %ss waiting for %s (%s)"
                         % (timeout, path, what))
            self.fill()

    def send(self, text):
        self.sock.sendall(text.encode())


def type_line(con, line, guard=False):
    """Type one line (which may itself contain newlines: the shell runs each
    one). With guard, every line starts with a space, so a byte the guest's UART
    drops while it is still printing output costs a space instead of a `{`."""
    parts = line.split("\n")
    for part in parts:
        if guard:
            con.send(GUARD)
            time.sleep(0.05)
        data = part.encode()
        for i in range(0, len(data), CHUNK):
            con.send(data[i:i + CHUNK].decode())
            time.sleep(CHUNK_PAUSE)
        con.send("\n")
        time.sleep(LINE_PAUSE)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--sock", required=True, help="QEMU serial unix socket")
    ap.add_argument("--user", default="user")
    ap.add_argument("--pass", dest="password", default="live")
    ap.add_argument("--boot-timeout", type=int, default=900)
    ap.add_argument("--prompt", default="$ ",
                    help="shell prompt to wait for after login (root shells use '# ')")
    ap.add_argument("--step", nargs=3, action="append", default=[],
                    metavar=("CMD", "MARKER", "TIMEOUT"),
                    help="shell command, @file the guest uploads when done, timeout in seconds")
    a = ap.parse_args()

    con = Console(a.sock, a.boot_timeout)
    # A resumed kernel restores the session that hibernated, so the console can
    # come back with the shell that was left behind instead of a login prompt.
    # Nudge it with CR and accept either.
    got = con.expect_either(("login: ", a.prompt), a.boot_timeout,
                            "a login prompt or a resumed session", nudge=True)
    if got == "login: ":
        type_line(con, a.user)
        con.expect("assword: ", 120, "login password prompt")
        type_line(con, a.password)
        con.expect(a.prompt, 120, "shell prompt")
        print("\nsmoke-console: logged in as %s\n" % a.user, flush=True)
    else:
        print("\nsmoke-console: the hibernation image resumed this session\n", flush=True)

    if a.step:
        time.sleep(SETTLE)

    failed = 0
    for cmd, marker, timeout in a.step:
        if not marker.startswith("@"):
            sys.exit("smoke-console: marker must be @FILE, got %r" % marker)
        print("smoke-console: run %r (waiting for %s, max %ss)"
              % (cmd, marker[1:], timeout), flush=True)
        type_line(con, cmd, guard=True)
        try:
            con.wait_file(marker[1:], int(timeout), cmd)
        except SystemExit as exc:
            print(str(exc), file=sys.stderr)
            failed += 1
        else:
            print("\nsmoke-console: step done\n", flush=True)
    sys.exit(1 if failed else 0)


main()
