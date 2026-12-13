#!/usr/bin/env python3
"""Print the control fields of a .deb or .udeb without dpkg.

usage: deb-field.py FILE FIELD
       deb-field.py FILE -        all fields, in file order
"""
import io
import sys
import tarfile


def control_bytes(path):
    with open(path, 'rb') as f:
        if f.read(8) != b'!<arch>\n':
            raise SystemExit('%s is not a deb or udeb (no ar header)' % path)
        while True:
            header = f.read(60)
            if len(header) < 60:
                break
            name = header[:16].decode('utf-8', 'replace').strip().rstrip('/')
            size = int(header[48:58].decode('ascii').strip())
            data = f.read(size)
            if size % 2:
                f.read(1)
            if name.startswith('control.tar'):
                return data
    raise SystemExit('%s has no control.tar member' % path)


def fields(path):
    data = control_bytes(path)
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:*') as tar:
        for member in tar.getmembers():
            if member.name.lstrip('./') == 'control':
                text = tar.extractfile(member).read().decode('utf-8', 'replace')
                break
        else:
            raise SystemExit('%s: no control file' % path)
    out, last = [], None
    for line in text.splitlines():
        if line[:1] in (' ', '\t') and last is not None:
            out[last] += '\n' + line
        elif ':' in line:
            out.append(line)
            last = len(out) - 1
    return out


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__.strip())
    path, want = sys.argv[1], sys.argv[2]
    lines = fields(path)
    if want == '-':
        print('\n'.join(lines))
        return
    for line in lines:
        key, _, value = line.partition(':')
        if key == want:
            print(value.strip())
            return
    return 0


if __name__ == '__main__':
    main()
