#!/usr/bin/env python3
"""Enable a datapack in a save: nbt_enable_pack.py <save dir> <pack file name in <save>/datapacks>
Adds "file/<name>" to level.dat Data.DataPacks.Enabled (minimal NBT reader/writer, standard library only)."""
import gzip, struct, sys, os

def rd(f, t):
    if t == 1: return struct.unpack('>b', f.read(1))[0]
    if t == 2: return struct.unpack('>h', f.read(2))[0]
    if t == 3: return struct.unpack('>i', f.read(4))[0]
    if t == 4: return struct.unpack('>q', f.read(8))[0]
    if t == 5: return struct.unpack('>f', f.read(4))[0]
    if t == 6: return struct.unpack('>d', f.read(8))[0]
    if t == 7: n = struct.unpack('>i', f.read(4))[0]; return ('bytes', f.read(n))
    if t == 8: n = struct.unpack('>H', f.read(2))[0]; return f.read(n).decode('utf8')
    if t == 9:
        et = f.read(1)[0]; n = struct.unpack('>i', f.read(4))[0]
        return ('list', et, [rd(f, et) for _ in range(n)])
    if t == 10:
        d = {}
        while True:
            tt = f.read(1)[0]
            if tt == 0: return ('compound', d)
            n = struct.unpack('>H', f.read(2))[0]; name = f.read(n).decode('utf8')
            d[name] = (tt, rd(f, tt))
    if t == 11: n = struct.unpack('>i', f.read(4))[0]; return ('ints', struct.unpack('>%di' % n, f.read(4 * n)))
    if t == 12: n = struct.unpack('>i', f.read(4))[0]; return ('longs', struct.unpack('>%dq' % n, f.read(8 * n)))
    raise ValueError(t)

def wr(o, t, v):
    if t == 1: o.write(struct.pack('>b', v))
    elif t == 2: o.write(struct.pack('>h', v))
    elif t == 3: o.write(struct.pack('>i', v))
    elif t == 4: o.write(struct.pack('>q', v))
    elif t == 5: o.write(struct.pack('>f', v))
    elif t == 6: o.write(struct.pack('>d', v))
    elif t == 7: o.write(struct.pack('>i', len(v[1]))); o.write(v[1])
    elif t == 8: b = v.encode('utf8'); o.write(struct.pack('>H', len(b))); o.write(b)
    elif t == 9:
        o.write(bytes([v[1]])); o.write(struct.pack('>i', len(v[2])))
        for x in v[2]: wr(o, v[1], x)
    elif t == 10:
        for k, (tt, vv) in v[1].items():
            o.write(bytes([tt])); b = k.encode('utf8'); o.write(struct.pack('>H', len(b))); o.write(b); wr(o, tt, vv)
        o.write(b'\0')
    elif t == 11: o.write(struct.pack('>i', len(v[1]))); o.write(struct.pack('>%di' % len(v[1]), *v[1]))
    elif t == 12: o.write(struct.pack('>i', len(v[1]))); o.write(struct.pack('>%dq' % len(v[1]), *v[1]))

save, pack = sys.argv[1], sys.argv[2]
path = os.path.join(save, 'level.dat')
import io
f = io.BytesIO(gzip.open(path).read())
assert f.read(1)[0] == 10
n = struct.unpack('>H', f.read(2))[0]; rootname = f.read(n).decode()
root = rd(f, 10)
data = root[1]['Data'][1][1]
dp = data['DataPacks'][1][1]
en = dp['Enabled'][1]
entry = 'file/' + pack
if entry not in en[2]: en[2].append(entry)
o = io.BytesIO(); o.write(bytes([10])); o.write(struct.pack('>H', len(rootname.encode()))); o.write(rootname.encode()); wr(o, 10, root)
gzip.open(path, 'wb').write(o.getvalue())
print('enabled', entry)
