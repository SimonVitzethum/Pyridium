#!/usr/bin/env python3
"""Per block-state-name agreement of two ChunkCompare dumps: counts in vanilla / gpu / both (same position). Dev aid.
Usage: cmp_types.py ref.bin test.bin [regex-of-block-names] [--props]"""
import sys, re, struct, numpy as np

def load(path):
    with open(path, 'rb') as f:
        magic, cx, cz, r, miny, h = struct.unpack('>6i', f.read(24))
        n = (2 * r + 1) ** 2
        a = np.frombuffer(f.read(), dtype='>u2').reshape(n, h, 16, 16)
    return a

def names(path):
    d = {}
    for line in open(path + '.names'):
        i, s = line.rstrip('\n').split(' ', 1)
        d[int(i)] = s
    return d

ref = load(sys.argv[1]); tst = load(sys.argv[2]); nm = names(sys.argv[1])
pat = re.compile(sys.argv[3]) if len(sys.argv) > 3 and not sys.argv[3].startswith('--') else None
props = '--props' in sys.argv
key = (lambda s: s.replace('Block{minecraft:', '').replace('}', '')) if props else (lambda s: s.split('[')[0].replace('Block{minecraft:', '').replace('}', ''))
groups = {}
for i, s in nm.items():
    groups.setdefault(key(s), []).append(i)
rows = []
for k, ids in groups.items():
    if pat and not pat.search(k):
        continue
    m = np.zeros(65536, bool); m[ids] = True
    a = m[ref]; b = m[tst]
    nv, ng, nb = int(a.sum()), int(b.sum()), int((a & b).sum())
    if nv + ng == 0 or nv + ng > 5_000_000:
        continue
    rows.append((k, nv, ng, nb, 100.0 * nb / max(1, max(nv, ng))))
rows.sort(key=lambda r: -(r[1] + r[2]))
print(f"{'block':44s} {'vanilla':>9s} {'gpu':>9s} {'both':>9s} {'both/max%':>9s}")
for r in rows[:80]:
    print(f"{r[0]:44s} {r[1]:9d} {r[2]:9d} {r[3]:9d} {r[4]:9.2f}")
