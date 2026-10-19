#!/usr/bin/env python3
"""Diff two ChunkCompare dumps (reference = Vanilla, test = GPU). Usage: cmp_chunks.py ref.bin test.bin [topN]"""
import sys, struct, numpy as np
from collections import Counter

def load(path):
    with open(path, 'rb') as f:
        magic, cx, cz, r, miny, h = struct.unpack('>6i', f.read(24))
        assert magic == 0x50434d50
        n = (2 * r + 1) ** 2
        a = np.frombuffer(f.read(), dtype='>u2').reshape(n, h, 16, 16)
    return (cx, cz, r, miny, h), a

def names(path):
    d = {}
    for line in open(path + '.names'):
        i, s = line.rstrip('\n').split(' ', 1)
        d[int(i)] = s
    return d

hr, ref = load(sys.argv[1]); ht, tst = load(sys.argv[2]); top = int(sys.argv[3]) if len(sys.argv) > 3 else 25
assert hr == ht, (hr, ht)
nm = names(sys.argv[1])
air = {i for i, s in nm.items() if s.split('[')[0] in ('Block{minecraft:air}', 'Block{minecraft:cave_air}', 'Block{minecraft:void_air}')}
isair = np.zeros(65536, bool); isair[list(air)] = True
total = ref.size
diff = ref != tst
nonair = ~(isair[ref] & isair[tst])           # union of non-air blocks
nd, nn = int(diff.sum()), int(nonair.sum())
print(f"chunks {ref.shape[0]}  blocks {total}  non-air(union) {nn}")
print(f"match (all blocks)          : {100*(1-nd/total):.4f} %   diff {nd}")
print(f"match (non-air union)       : {100*(1-nd/nn):.4f} %")
# only blocks at or below ref surface-ish: non-air in ref
nr = ~isair[ref]
print(f"mismatch/non-air in ref     : {100*diff[nr].sum()/nr.sum():.4f} %")
pc = diff.reshape(ref.shape[0], -1).sum(1)
print(f"chunks fully identical      : {(pc==0).sum()}/{ref.shape[0]}  worst chunk diff {pc.max()}")
c = Counter()
idx = np.nonzero(diff)
pairs = (ref[idx].astype(np.int64) << 16) | tst[idx]
u, cnt = np.unique(pairs, return_counts=True)
o = np.argsort(-cnt)[:top]
short = lambda i: nm.get(int(i), '?').replace('minecraft:', '')
print(f"top {top} (vanilla -> gpu):")
for k in o:
    print(f"  {cnt[k]:9d}  {short(u[k]>>16):40s} -> {short(u[k]&0xffff)}")
# by y band
miny = hr[3]
ys = idx[1]
hist = np.bincount((ys // 16), minlength=ref.shape[1] // 16)
print("diff per 16-block band (from minY):", ' '.join(f"{(miny+16*i)}:{v}" for i, v in enumerate(hist) if v))
