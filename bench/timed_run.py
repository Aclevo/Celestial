#!/usr/bin/env python3
"""Run one command, log its wall time and CPU use, append to timings.jsonl."""
import argparse
import datetime
import json
import os
import resource
import subprocess
import sys
import time


def cpu_totals():
    with open('/proc/stat') as f:
        parts = f.readline().split()
    vals = [int(x) for x in parts[1:]]
    idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
    return sum(vals), idle


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--name', required=True)
    ap.add_argument('--log', required=True)
    ap.add_argument('--timings', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'logs', 'timings.jsonl'))
    ap.add_argument('cmd', nargs=argparse.REMAINDER)
    args = ap.parse_args()
    cmd = args.cmd
    if cmd and cmd[0] == '--':
        cmd = cmd[1:]
    if not cmd:
        sys.exit(2)
    os.makedirs(os.path.dirname(args.log), exist_ok=True)
    clk = os.sysconf('SC_CLK_TCK')
    t_all0, i_all0 = cpu_totals()
    ru0 = resource.getrusage(resource.RUSAGE_CHILDREN)
    start_wall = time.time()
    t0 = time.perf_counter()
    with open(args.log, 'a') as logf:
        logf.write('COMMAND: %r\n' % (cmd,))
        logf.write('START: %s\n' % datetime.datetime.now().isoformat())
        logf.flush()
        p = subprocess.Popen(cmd, stdout=logf, stderr=subprocess.STDOUT)
        rc = p.wait()
        logf.write('EXIT: %d\nEND: %s\n' % (rc, datetime.datetime.now().isoformat()))
        logf.flush()
    end_wall = time.time()
    dur = time.perf_counter() - t0
    t_all1, i_all1 = cpu_totals()
    ru1 = resource.getrusage(resource.RUSAGE_CHILDREN)
    busy = ((t_all1 - t_all0) - (i_all1 - i_all0)) / clk
    cu = ru1.ru_utime - ru0.ru_utime
    cs = ru1.ru_stime - ru0.ru_stime
    rec = {
        'name': args.name,
        'command': cmd,
        'exit': rc,
        'wall_seconds': round(dur, 3),
        'cpu_busy_all_seconds': round(busy, 3),
        'avg_cores_busy_all': round(busy / dur, 3) if dur else 0,
        'child_user_seconds': round(cu, 3),
        'child_sys_seconds': round(cs, 3),
        'child_cpu_seconds': round(cu + cs, 3),
        'start_epoch': start_wall,
        'end_epoch': end_wall,
    }
    with open(args.timings, 'a') as f:
        f.write(json.dumps(rec) + '\n')
    print(json.dumps(rec, indent=2))
    sys.exit(rc)


if __name__ == '__main__':
    main()
