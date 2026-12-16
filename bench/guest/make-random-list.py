#!/usr/bin/env python3
"""Pick 1000 small regular files from the source tree (deterministic seed)."""
import json
import os
import random
import stat
import sys


def main():
    root, out_list, out_meta = sys.argv[1:4]
    candidates = []
    for dirpath, dirnames, filenames in os.walk(root):
        for fn in filenames:
            p = os.path.join(dirpath, fn)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode):
                continue
            if not (0 < st.st_size <= 65536):
                continue
            rel = os.path.relpath(p, root)
            if '\n' in rel or '\r' in rel:
                continue
            candidates.append((rel, st.st_size))
    candidates.sort()
    rng = random.Random(20261215)
    sample = rng.sample(candidates, 1000)
    with open(out_list, 'w') as f:
        for rel, _ in sample:
            f.write(rel + '\n')
    meta = {
        'seed': 20261215,
        'count': len(sample),
        'total_bytes': sum(s for _, s in sample),
        'min_size': min(s for _, s in sample),
        'max_size': max(s for _, s in sample),
        'candidate_count': len(candidates),
    }
    with open(out_meta, 'w') as f:
        json.dump(meta, f, indent=2)
    print(json.dumps(meta))


if __name__ == '__main__':
    main()
