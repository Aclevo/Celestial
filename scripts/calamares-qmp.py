#!/usr/bin/env python3
"""Drive a QEMU guest over QMP: screenshots, OCR waits, keys and typing.

Used by scripts/smoke-calamares-btrfs.sh to walk the Calamares pages and to
watch GRUB. The screen is read with tesseract, so a wait is on visible text,
not on a fixed sleep.

usage: calamares-qmp.py --sock QMP.sock --out DIR [--ppm DIR] ACTION...

actions, run in order:
  shot:NAME           save DIR/NAME.png (and the raw PPM in --ppm)
  ocr                 print the screen text
  wait:TEXT:SECONDS   wait until TEXT (regex, case-insensitive) is on screen
  key:NAME            one key: ret tab spc esc up down left right bs
  keys:a,ret,tab      a sequence of keys
  type:TEXT           type lowercase text ([a-z0-9 ._-])
  click:X,Y           left click at screen pixel X,Y (1280x800)
  sleep:SECONDS
  quit                QEMU quit
"""
import argparse
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time

KEY_ALIASES = {
    'ret': 'ret', 'enter': 'ret', 'tab': 'tab', 'spc': 'spc', 'space': 'spc',
    'esc': 'esc', 'escape': 'esc', 'up': 'up', 'down': 'down',
    'left': 'left', 'right': 'right', 'bs': 'backspace',
    'backspace': 'backspace', 'del': 'delete', 'home': 'home', 'end': 'end',
    'pgup': 'pgup', 'pgdn': 'pgdn',
}


class QMP:
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(30)
        try:
            self.sock.connect(path)
        except OSError as exc:
            raise SystemExit(f'qmp: cannot connect to {path}: {exc}')
        self.f = self.sock.makefile('rwb')
        self._line()  # greeting
        self.cmd('qmp_capabilities')

    def _line(self):
        line = self.f.readline()
        if not line:
            raise EOFError('QMP connection closed')
        return json.loads(line)

    def cmd(self, name, **args):
        self.f.write((json.dumps({'execute': name, 'arguments': args}) + '\n').encode())
        self.f.flush()
        while True:
            msg = self._line()
            if 'return' in msg:
                return msg['return']
            if 'error' in msg:
                raise RuntimeError('%s: %s' % (name, msg['error']))


def _key(name, down):
    return {'type': 'key',
            'data': {'down': down,
                     'key': {'type': 'qcode', 'data': KEY_ALIASES.get(name, name)}}}


def sendkey(qmp, name, hold_ms=60):
    # QEMU 11 dropped the sendkey QMP command; input-send-event works on 7+.
    name = KEY_ALIASES.get(name, name)
    keys = [k for k in name.split('+')]
    events = [_key(k, True) for k in keys]
    qmp.cmd('input-send-event', events=events)
    time.sleep(hold_ms / 1000.0)
    qmp.cmd('input-send-event', events=[_key(k, False) for k in reversed(keys)])


def type_text(qmp, text):
    shift = {' ': 'spc', '.': 'dot', '-': 'minus', '_': 'shift+minus',
             '/': 'slash', '=': 'equal', ',': 'comma', '(': 'shift+9',
             ')': 'shift+0', '+': 'shift+equal', ':': 'shift+semicolon'}
    for ch in text:
        if ch in shift:
            keys = shift[ch].split('+')
        elif ch.isdigit() or 'a' <= ch <= 'z':
            keys = [ch]
        elif 'A' <= ch <= 'Z':
            keys = ['shift', ch.lower()]
        else:
            raise SystemExit('cannot type character %r' % ch)
        qmp.cmd('input-send-event', events=[_key(k, True) for k in keys])
        time.sleep(0.03)
        qmp.cmd('input-send-event',
                events=[_key(k, False) for k in reversed(keys)])
        time.sleep(0.03)


def click(qmp, x, y, width=1280, height=800):
    """Click with the absolute pointer; the guest has no tablet device."""
    def event(kind, **data):
        return {'type': kind, 'data': data}
    scale = 0x7FFF
    qmp.cmd('input-send-event', events=[
        event('abs', axis='x', value=x * scale // width),
        event('abs', axis='y', value=y * scale // height),
        event('btn', button='left', down=True)])
    time.sleep(0.1)
    qmp.cmd('input-send-event', events=[
        event('btn', button='left', down=False)])


def screendump(qmp, path):
    qmp.cmd('screendump', filename=path)
    for _ in range(50):
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return
        time.sleep(0.1)
    raise SystemExit('no screendump at %s' % path)


def ocr_language():
    """Pick a Latin-script model: eng if installed, else the first usable one."""
    if hasattr(ocr_language, 'cache'):
        return ocr_language.cache
    try:
        out = subprocess.run(['tesseract', '--list-langs'],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=30, check=False)
    except FileNotFoundError:
        raise SystemExit('tesseract is required to read the screen')
    langs = [line.strip() for line in out.stdout.decode().splitlines()[1:]]
    for wanted in ('eng', 'afr', 'deu', 'spa', 'ita', 'nld'):
        if wanted in langs:
            ocr_language.cache = wanted
            return wanted
    ocr_language.cache = langs[0] if langs else 'eng'
    return ocr_language.cache


def ocr(path):
    # A slow host can make one tesseract run take longer than a minute; a
    # timeout is a missed read, not the end of the wait loop.
    try:
        out = subprocess.run(['tesseract', path, '-', '--psm', '3',
                              '-l', ocr_language()],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=90, check=False)
    except subprocess.TimeoutExpired:
        return ''
    return out.stdout.decode('utf-8', 'replace')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--sock', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--ppm', default=None)
    ap.add_argument('actions', nargs='+')
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    ppm_dir = a.ppm or tempfile.mkdtemp(prefix='celestial-ppm-')
    os.makedirs(ppm_dir, exist_ok=True)
    qmp = QMP(a.sock)
    shot_no = 0

    for action in a.actions:
        kind, _, rest = action.partition(':')
        if kind == 'shot':
            shot_no += 1
            ppm = os.path.join(ppm_dir, '%02d-%s.ppm' % (shot_no, rest))
            screendump(qmp, ppm)
            png = os.path.join(a.out, rest + '.png')
            subprocess.run(['convert', ppm, png], check=True)
            print('shot: %s' % png, flush=True)
        elif kind == 'ocr':
            ppm = os.path.join(ppm_dir, 'ocr.ppm')
            screendump(qmp, ppm)
            print(ocr(ppm), flush=True)
        elif kind == 'wait':
            text, _, secs = rest.rpartition(':')
            deadline = time.time() + float(secs)
            ppm = os.path.join(ppm_dir, 'wait.ppm')
            last = ''
            while time.time() < deadline:
                screendump(qmp, ppm)
                last = ocr(ppm)
                if re.search(text, last, re.I | re.M):
                    print('wait: %r seen' % text, flush=True)
                    break
                time.sleep(2)
            else:
                print('wait: %r NOT seen; screen was:\n%s' % (text, last),
                      file=sys.stderr, flush=True)
                return 1
        elif kind == 'key':
            sendkey(qmp, rest)
        elif kind == 'keys':
            for key in rest.split(','):
                sendkey(qmp, key)
                time.sleep(0.15)
        elif kind == 'type':
            type_text(qmp, rest)
        elif kind == 'click':
            x, _, y = rest.partition(',')
            click(qmp, int(x), int(y))
        elif kind == 'sleep':
            time.sleep(float(rest))
        elif kind == 'quit':
            qmp.cmd('quit')
            return 0
        else:
            raise SystemExit('unknown action %r' % action)
    return 0


if __name__ == '__main__':
    sys.exit(main())
