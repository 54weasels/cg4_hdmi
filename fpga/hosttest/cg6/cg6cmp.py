#!/usr/bin/env python3
"""cg6cmp.py - checksums and comparisons for cg6vec results.

  cg6cmp.py digest RAW...          raw output (cg6vec raw, or tb_cg6vec.v) -> checksum lines,
                                   the same as `cg6vec run` prints on the Sun
  cg6cmp.py cmp REF OTHER          compare two checksum files; REF is the real GX
  cg6cmp.py show RAW_A RAW_B [IDX...]
                                   two raw outputs side by side: the values that differ, and a
                                   map of the pixels that differ in each dump

A test's checksum is a CRC-32 (zlib's) over its records in order:
  V off value   b'V' + the value, 4 bytes big-endian
  Q off         b'Q'                                  (a timeout)
  D x y w h     b'D' + the pixels of the h rows that follow, as bytes
Raw files from `cg6vec -s raw` give a dump as "D x y w h s", then "P x y value" for each pixel
unlike the box's last fill (the "C"/"F" line before it), then ".".
"""
import sys
import zlib

M32 = 0xFFFFFFFF


def hpix(x, y, seed):
    """A background pixel: cg6vec.c hpix()"""
    h = (x * 0x9E3779B1) & M32
    h ^= (y * 0x85EBCA77) & M32
    h ^= (seed * 0xC2B2AE3D) & M32
    h ^= h >> 15
    h = (h * 0x2C1B3C6D) & M32
    h ^= h >> 13
    return (h >> 24) & 0xFF


def fill_rows(bg, x, y, w, h):
    """The box as the last fill (C or F) left it: h rows of w bytes."""
    op, val = bg
    if op == 'C':
        return [bytearray([val & 0xFF] * w) for _ in range(h)]
    return [bytearray(hpix(x + i, y + j, val) for i in range(w)) for j in range(h)]


def parse_raw(path):
    """-> list of (header, {idx: [records]}, {idx: crc printed by the Sun or None})"""
    suites = []
    cur = None
    test = None
    rows_left = 0
    dump = None
    sparse = None                      # a sparse dump being read: (rows, x, y)
    bg = None                          # the last fill, for sparse dumps
    with open(path) as f:
        for line in f:
            line = line.rstrip('\n')
            if rows_left:
                dump[1].append(bytes.fromhex(line.strip()))
                rows_left -= 1
                continue
            if sparse is not None:
                tok = line.split()
                if tok and tok[0] == 'P':
                    rows, x0, y0 = sparse
                    rows[int(tok[2]) - y0][int(tok[1]) - x0] = int(tok[3], 16)
                    continue
                if tok == ['.']:
                    dump[1].extend(bytes(r) for r in sparse[0])
                    sparse = None
                    continue
                raise SystemExit(f'{path}: sparse dump not ended: {line}')
            if not line.strip():
                continue
            if line.startswith('# cg6vec'):
                cur = (line, {}, {})
                suites.append(cur)
                continue
            if line.startswith('#'):
                continue
            tok = line.split()
            op = tok[0]
            if op == 'T':
                test = int(tok[1])
                cur[1][test] = []
                cur[2][test] = None
            elif op == 'V':
                cur[1][test].append(('V', int(tok[1], 16), int(tok[2], 16)))
            elif op == 'Q':
                cur[1][test].append(('Q', int(tok[1], 16)))
            elif op in ('C', 'F'):
                bg = (op, int(tok[5], 16))
            elif op == 'D':
                x, y, w, h = (int(t) for t in tok[1:5])
                dump = ('D', [], (x, y, w, h))
                cur[1][test].append(dump)
                if len(tok) > 5 and tok[5] == 's':
                    sparse = (fill_rows(bg, x, y, w, h), x, y)
                else:
                    rows_left = h
            elif op == 'E':
                cur[2][test] = int(tok[1], 16) if len(tok) > 1 else None
            else:
                raise SystemExit(f'{path}: cannot read: {line}')
    return suites


def checksum(records):
    c = 0
    for r in records:
        if r[0] == 'V':
            c = zlib.crc32(b'V' + r[2].to_bytes(4, 'big'), c)
        elif r[0] == 'Q':
            c = zlib.crc32(b'Q', c)
        else:
            c = zlib.crc32(b'D' + b''.join(r[1]), c)
    return c


def digest(paths):
    bad = 0
    for p in paths:
        for head, tests, sun in parse_raw(p):
            print(head.replace(' raw', ''))
            for idx in sorted(tests):
                c = checksum(tests[idx])
                if sun[idx] is not None and sun[idx] != c:
                    print(f'# {p}: test {idx}: the Sun printed {sun[idx]:08x}', file=sys.stderr)
                    bad += 1
                print(f'{idx} {c:08x}')
            print('# end ' + head.split()[3])
    if bad:
        raise SystemExit(f'{bad} checksums disagree with the ones the Sun printed')


def parse_sums(path):
    """-> {(suite, seed): {idx: crc}}, version. A line '# stale SUITE SEED IDX...' drops those
    tests: their checksums came from a generator bug and no longer match what cg6vec makes"""
    out, key, version, stale = {}, None, None, []
    with open(path) as f:
        for line in f:
            tok = line.split()
            if not tok:
                continue
            if tok[0] == '#':
                if len(tok) > 4 and tok[1] == 'cg6vec':
                    version = tok[2]
                    key = (tok[3], tok[4])
                    out.setdefault(key, {})
                elif len(tok) > 4 and tok[1] == 'stale':
                    stale += [((tok[2], tok[3]), int(i)) for i in tok[4:]]
                continue
            if key is not None and len(tok) == 2:
                out[key][int(tok[0])] = tok[1]
    for k, i in stale:
        out.get(k, {}).pop(i, None)
    return out, version


def cmp(ref_path, other_path):
    ref, rv = parse_sums(ref_path)
    oth, ov = parse_sums(other_path)
    if rv != ov:
        print(f'cg6vec versions differ: {ref_path} {rv}, {other_path} {ov}')
    total_bad = 0
    for key in sorted(set(ref) & set(oth)):
        r, o = ref[key], oth[key]
        common = sorted(set(r) & set(o))
        bad = [i for i in common if r[i] != o[i]]
        total_bad += len(bad)
        print(f'{key[0]:6s} seed {key[1]}: {len(common)} compared, {len(bad)} differ'
              + (f' ({100.0 * len(bad) / len(common):.1f}%)' if common else ''))
        if bad:
            print('    ' + ' '.join(str(i) for i in bad[:30]) + (' ...' if len(bad) > 30 else ''))
            print(f'    rerun: cg6vec raw {key[0]} {key[1]} ' + ' '.join(str(i) for i in bad[:8]))
    for path, keys in ((ref_path, set(ref) - set(oth)), (other_path, set(oth) - set(ref))):
        if keys:
            print(f'only in {path}: ' + ', '.join(f'{k[0]} seed {k[1]}' for k in sorted(keys)))
    return total_bad


def show(path_a, path_b, idxs):
    a = {h.split()[3]: t for h, t, _ in parse_raw(path_a)}
    b = {h.split()[3]: t for h, t, _ in parse_raw(path_b)}
    for suite in sorted(set(a) & set(b)):
        ta, tb = a[suite], b[suite]
        for idx in (idxs or sorted(set(ta) & set(tb))):
            if idx not in ta or idx not in tb:
                continue
            ra, rb = ta[idx], tb[idx]
            if checksum(ra) == checksum(rb):
                continue
            print(f'=== {suite} {idx}')
            for n in range(max(len(ra), len(rb))):
                x = ra[n] if n < len(ra) else None
                y = rb[n] if n < len(rb) else None
                if x and y and x[0] == 'D' and y[0] == 'D':
                    diff = 0
                    lines = []
                    for row_a, row_b in zip(x[1], y[1]):
                        lines.append(''.join('.' if p == q else 'X' for p, q in zip(row_a, row_b)))
                        diff += sum(p != q for p, q in zip(row_a, row_b))
                    print(f'  dump {x[2]}: {diff} pixels differ' + (':' if diff else ''))
                    if diff:
                        first = next(i for i, l in enumerate(lines) if 'X' in l)
                        last = max(i for i, l in enumerate(lines) if 'X' in l)
                        for i in range(first, last + 1):
                            print(f'  {x[2][1] + i:4d} {lines[i]}')
                elif x != y:
                    fa = f'{x[0]} {x[1]:04x} {x[2]:08x}' if x and x[0] == 'V' else str(x and x[:2])
                    fb = f'{y[0]} {y[1]:04x} {y[2]:08x}' if y and y[0] == 'V' else str(y and y[:2])
                    print(f'  record {n}: {fa}   vs   {fb}')


def main(argv):
    if len(argv) >= 2 and argv[0] == 'digest':
        digest(argv[1:])
    elif len(argv) == 3 and argv[0] == 'cmp':
        sys.exit(1 if cmp(argv[1], argv[2]) else 0)
    elif len(argv) >= 3 and argv[0] == 'show':
        show(argv[1], argv[2], [int(i) for i in argv[3:]])
    else:
        print(__doc__)
        sys.exit(2)


if __name__ == '__main__':
    main(sys.argv[1:])
