//! Sicht auf 3x3 Chunks: lesen, setzen, Höhenkarten, Prüfungen
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const aq = @import("aquifer.zig");
const w = @import("world.zig");
const dt = @import("data.zig");
const sx = @import("simplex.zig");
const Rng = @import("rnd.zig").Rng;
const P = dt.P;
const Row = aq.Row;
pub const Chunk = struct {
    blk: aq.Blocks,
    h: [6][256]i16, // erste freie Höhe: Oberfläche, Grund, Bewegung, ohne Laub; dann die ersten beiden vor den Merkmalen
    most: i16, // höchster Grund vor den Merkmalen
    top: i16, // ab dieser Schicht ist alles Luft
    bio: struct { biome: [96][16]u8, lay: [96]u8 },
    mask: u128, // vorkommende Biome
    pass: [384][16]u16 align(32), // Licht kommt durch
    open: [384][16]u16 align(32), // Licht kommt ungedämpft durch
    glow: [384]u16, // Zeilen mit Lichtquellen
    pub fn biomes(c: *Chunk, b: *const w.Col) void {
        c.bio = .{ .biome = b.biome, .lay = b.lay };
        c.mask = 0;
        var last: @Vector(16, u8) = @splat(255);
        for (b.biome) |r| {
            const q: @Vector(16, u8) = r;
            if (@reduce(.And, q == last)) continue;
            last = q;
            for (r) |x| c.mask |= @as(u128, 1) << @intCast(x);
        }
    }
    /// Lichtdurchlass aller Zeilen, solange sie noch im Cache liegen
    pub fn light(c: *Chunk, cls: []const u8) void {
        const top: usize = @intCast(c.top);
        for (c.blk[0..top], c.pass[0..top], c.open[0..top], c.glow[0..top]) |*l, *p, *o, *g| {
            g.* = 0;
            for (l, p, o, 0..) |row, *pm, *om, z| {
                const q: [16]u16 = row;
                const k = cls[q[0]];
                if (k < 16 and @reduce(.And, row == @as(Row, @splat(q[0])))) {
                    pm.* = if (k == 2) 0 else 0xffff;
                    om.* = if (k != 0) 0 else 0xffff;
                    continue;
                }
                var ks: @Vector(16, u8) = undefined;
                inline for (0..16) |x| ks[x] = cls[q[x]];
                const low = ks & @as(@Vector(16, u8), @splat(15));
                pm.* = @bitCast(low != @as(@Vector(16, u8), @splat(2)));
                om.* = @bitCast(low == @as(@Vector(16, u8), @splat(0)));
                if (@reduce(.Max, ks) > 15) g.* |= @as(u16, 1) << @intCast(z);
            }
        }
        @memset(c.pass[top..], @splat(0xffff));
        @memset(c.open[top..], @splat(0xffff));
        @memset(c.glow[top..], 0);
    }
    pub inline fn lit(c: *Chunk, y: usize, z: usize, bits: u16, k: u8) void {
        if (k & 15 != 2) c.pass[y][z] |= bits else c.pass[y][z] &= ~bits;
        if (k & 15 == 0) c.open[y][z] |= bits else c.open[y][z] &= ~bits;
        if (k > 15) c.glow[y] |= @as(u16, 1) << @intCast(z);
    }
    /// Höhenkarten nach dem Gelände
    pub fn heights(c: *Chunk, d: *const dt.Data) void {
        const g = d.g;
        var left: [4][16]u16 = @splat(@splat(0xffff));
        for (&c.h) |*h| @memset(h, @intCast(g.minY));
        var y: usize = @intCast(c.top);
        var open: u32 = 64;
        while (y > 0 and open > 0) {
            y -= 1;
            for (0..16) |z| {
                const row = c.blk[y][z];
                if (left[0][z] | left[1][z] | left[2][z] | left[3][z] == 0) continue;
                if (@reduce(.Or, row) == 0) continue;
                const q: [16]u16 = row;
                // meist einheitlich
                var m: [4]u16 = undefined;
                if (@reduce(.And, row == @as(Row, @splat(q[0])))) {
                    const e = d.ex[q[0]].hm;
                    for (&m, 0..) |*o, k| o.* = if (e >> @intCast(k) & 1 != 0) 0xffff else 0;
                } else {
                    m = @splat(0);
                    for (q, 0..) |v, x| {
                        const e = d.ex[v].hm;
                        for (&m, 0..) |*o, k| o.* |= @as(u16, e >> @intCast(k) & 1) << @intCast(x);
                    }
                }
                for (&m, 0..) |*o, k| {
                    var b = o.* & left[k][z];
                    left[k][z] &= ~b;
                    if (left[k][z] == 0 and b != 0) open -= 1;
                    while (b != 0) : (b &= b - 1) c.h[k][z * 16 + @ctz(b)] = @intCast(@as(i32, @intCast(y)) + g.minY + 1);
                }
            }
        }
        c.h[4] = c.h[0];
        c.h[5] = c.h[1];
        c.most = @reduce(.Max, @as(@Vector(256, i16), c.h[1]));
    }
};
pub const View = struct {
    d: *const dt.Data,
    c: [9]*Chunk = undefined,
    x0: i32 = 0,
    z0: i32 = 0,
    minY: i32,
    r: Rng = .{},
    sea: i32,
    have: u128 = 0, // Biome der Umgebung
    high: i32, // Bauhöhe der Welt
    seed: i64 = 0,
    cls: []const u8 = &.{}, // Lichtklassen, leer ohne Licht
    fork: i64 = 0, // Startwert der ortsfesten Zufallsquellen
    pub fn init(d: *const dt.Data) View {
        return .{ .d = d, .minY = d.g.minY, .sea = d.g.sea, .high = if (d.g.height == 384) 384 else 256 };
    }
    pub fn world(v: *View, seed: i64) void {
        if (v.seed == seed and v.fork != 0) return;
        v.seed = seed;
        var r = sx.Legacy.init(seed);
        v.fork = r.long();
    }
    pub fn start(v: *View, cx: i32, cz: i32) void {
        v.x0 = (cx - 1) * 16;
        v.z0 = (cz - 1) * 16;
        v.r.have = false;
    }
    inline fn at(v: *const View, p: P) ?*u16 {
        const x: u32 = @bitCast(p.x - v.x0);
        const z: u32 = @bitCast(p.z - v.z0);
        const y: u32 = @bitCast(p.y - v.minY);
        if (x >= 48 or z >= 48 or y >= 384) return null;
        const c = v.c[(z >> 4) * 3 + (x >> 4)];
        return &@as(*[98304]u16, @ptrCast(&c.blk))[y << 8 | (z & 15) << 4 | (x & 15)];
    }
    pub inline fn get(v: *const View, p: P) u16 {
        return (v.at(p) orelse return 0).*;
    }
    pub inline fn ex(v: *const View, p: P) dt.Ext {
        return v.d.ex[v.get(p)];
    }
    pub inline fn has(v: *const View, p: P, s: *const dt.Set) bool {
        return s.has(v.get(p));
    }
    pub inline fn isAir(v: *const View, p: P) bool {
        return v.ex(p).air;
    }
    pub inline fn sturdy(v: *const View, p: P, k: u8) bool {
        return v.ex(p).sturdy >> @intCast(k) & 1 != 0;
    }
    pub fn put(v: *View, p: P, s: u16) void {
        const q = v.at(p) orelse return;
        const old = v.d.ex[q.*].hm;
        q.* = s;
        const new = v.d.ex[s].hm;
        const x: u32 = @bitCast(p.x - v.x0);
        const z: u32 = @bitCast(p.z - v.z0);
        const c = v.c[(z >> 4) * 3 + (x >> 4)];
        const i = (z & 15) << 4 | (x & 15);
        if (v.cls.len > 0) c.lit(@intCast(p.y - v.minY), z & 15, @as(u16, 1) << @intCast(x & 15), v.cls[s]);
        if (s != 0) c.top = @max(c.top, @as(i16, @intCast(p.y - v.minY + 1)));
        if (p.y >= c.h[0][i] or old != new) for (0..4) |k| {
            const h = &c.h[k][i];
            if (new >> @intCast(k) & 1 != 0) {
                if (p.y >= h.*) h.* = @intCast(p.y + 1);
            } else if (h.* == p.y + 1) {
                var y = p.y - 1;
                while (y >= v.minY and v.d.ex[v.get(.{ .x = p.x, .y = y, .z = p.z })].hm >> @intCast(k) & 1 == 0) y -= 1;
                h.* = @intCast(y + 1);
            }
        };
    }
    pub inline fn height(v: *const View, k: usize, x: i32, z: i32) i32 {
        const a: u32 = @bitCast(x - v.x0);
        const b: u32 = @bitCast(z - v.z0);
        if (a >= 48 or b >= 48) return v.minY;
        return v.c[(b >> 4) * 3 + (a >> 4)].h[k][(b & 15) << 4 | (a & 15)];
    }
    /// Biom am Block, mit der Verwirbelung von Minecraft
    pub fn biome(v: *const View, p: P) u8 {
        const ax = p.x - 2;
        const ay = p.y - 2;
        const az = p.z - 2;
        const qx = ax >> 2;
        const qy = ay >> 2;
        const qz = az >> 2;
        var b: [8]u8 = undefined;
        var same = true;
        const rx: u32 = @bitCast(qx - (v.x0 >> 2));
        const rz: u32 = @bitCast(qz - (v.z0 >> 2));
        const ry: u32 = @bitCast(qy - (v.minY >> 2));
        if (rx < 12 and rz < 12 and ry < 95 and rx & 3 != 3 and rz & 3 != 3) {
            // alle acht Nachbarn in einem Chunk
            const col = v.c[(rz >> 2) * 3 + (rx >> 2)].bio;
            if (col.lay[ry] != 255 and col.lay[ry] == col.lay[ry + 1]) return col.lay[ry];
            const l = &col.biome;
            const i = (rz & 3) << 2 | (rx & 3);
            const u: [16]u8 = l[ry];
            const w1: [16]u8 = l[ry + 1];
            b = .{ u[i], u[i + 4], w1[i], w1[i + 4], u[i + 1], u[i + 5], w1[i + 1], w1[i + 5] };
            same = std.mem.readInt(u64, &b, .little) == @as(u64, b[0]) *% 0x0101010101010101;
        } else
        for (&b, 0..) |*o, i| {
            const k: i32 = @intCast(i);
            o.* = v.quart(qx + (k >> 2), qy + (k >> 1 & 1), qz + (k & 1));
            same = same and o.* == b[0];
        }
        if (same) return b[0];
        const f = [3]f64{ @as(f64, @floatFromInt(ax & 3)) / 4.0, @as(f64, @floatFromInt(ay & 3)) / 4.0, @as(f64, @floatFromInt(az & 3)) / 4.0 };
        var best: usize = 0;
        var min = std.math.inf(f64);
        for (0..8) |i| {
            const k: i32 = @intCast(i);
            const q = @import("surface.zig").fidd(v.d.g.zoom, qx + (k >> 2), qy + (k >> 1 & 1), qz + (k & 1));
            const dx = f[0] - @as(f64, @floatFromInt(k >> 2)) + q[0];
            const dy = f[1] - @as(f64, @floatFromInt(k >> 1 & 1)) + q[1];
            const dz = f[2] - @as(f64, @floatFromInt(k & 1)) + q[2];
            const s = dz * dz + dy * dy + dx * dx;
            if (min > s) {
                min = s;
                best = i;
            }
        }
        return b[best];
    }
    /// Biom, wenn es im mittleren Chunk zwischen zwei Höhen überall dasselbe ist
    pub fn uniform(v: *const View, lo: i32, hi: i32) ?u8 {
        const a: usize = @intCast(std.math.clamp(((lo - 2) >> 2) - (v.minY >> 2), 0, 95));
        const b: usize = @intCast(std.math.clamp(((hi - 2) >> 2) + 1 - (v.minY >> 2), 0, 95));
        const f = v.c[4].bio.lay[a];
        if (f == 255) return null;
        for (v.c) |c| for (c.bio.lay[a .. b + 1]) |x| if (x != f) return null;
        return f;
    }
    fn quart(v: *const View, x: i32, y: i32, z: i32) u8 {
        const a: u32 = @intCast(@max(0, @min(11, x - (v.x0 >> 2))));
        const b: u32 = @intCast(@max(0, @min(11, z - (v.z0 >> 2))));
        const c: u32 = @intCast(@max(0, @min(95, y - (v.minY >> 2))));
        return @intCast(v.c[(b >> 2) * 3 + (a >> 2)].bio.biome[c][(b & 3) << 2 | (a & 3)]);
    }
    /// Wert eines einzelnen Punkts
    pub fn noise(u: *const gr.Use, x: f64, y: f64, z: f64) f32 {
        const s = struct {
            fn f(q: f64) @Vector(8, f64) {
                return @splat(q);
            }
        }.f;
        return ev.sumNoise(u, s(x), s(y), s(z))[0];
    }
    pub fn test_(v: *const View, q: *const dt.Pred, p: P) bool {
        switch (q.*) {
            .yes => return true,
            .no => return false,
            .set => |s| return s.s.has(v.get(p.add(s.o.x, s.o.y, s.o.z))),
            .all => |l| {
                for (l) |*e| if (!v.test_(e, p)) return false;
                return true;
            },
            .any => |l| {
                for (l) |*e| if (v.test_(e, p)) return true;
                return false;
            },
            .not => |e| return !v.test_(e, p),
            .inside => |o| return p.y + o.y >= v.minY and p.y + o.y < v.minY + v.high,
            .height => |h| return p.y >= h[0] and p.y <= h[1],
            .vol => |o| {
                var x = o.a.x;
                while (x <= o.b.x) : (x += 1) {
                    var z = o.a.z;
                    while (z <= o.b.z) : (z += 1) {
                        var y = o.a.y;
                        while (y <= o.b.y) : (y += 1) if (!v.test_(o.p, p.add(x, y, z))) return false;
                    }
                }
                return true;
            },
            .alive => |a| return v.alive(a.s, p.add(a.o.x, a.o.y, a.o.z)),
            .under => |k| return p.y < v.height(k, p.x, p.z),
            .bio => |m| return m >> @intCast(v.biome(p)) & 1 != 0,
        }
    }
    /// Kann der Block hier stehen?
    pub fn alive(v: *const View, s: u16, p: P) bool {
        const d = v.d;
        const e = d.ex[s];
        const k: dt.Sv = @enumFromInt(e.sv);
        const set = d.sv[e.sv];
        const u = p.add(0, -1, 0);
        const b = v.get(u);
        const be = d.ex[b];
        const o = p.add(0, 1, 0);
        switch (k) {
            .yes => return true,
            .no => return false,
            .below => return d.supS[d.sup[s]].has(b),
            .sturdy => return be.sturdy & 2 != 0,
            .sturdyNot => return be.sturdy & 2 != 0 and !set.has(b),
            .tallSea => return be.sturdy & 2 != 0 and !set.has(b) and v.ex(p).water and v.ex(p).src,
            .mushroom => return be.midU,
            .cactus => {
                for (dt.plane) |f| {
                    const q = v.ex(p.go(f, 1));
                    if (q.solid or q.lava) return false;
                }
                return (d.block[b] == d.block[s] or set.has(b)) and !v.ex(o).liquid;
            },
            .cane => {
                if (d.block[b] == d.block[s]) return true;
                if (!set.has(b)) return false;
                for (dt.plane) |f| {
                    const q = v.get(u.go(f, 1));
                    if (d.ex[q].water or std.mem.eql(u8, d.g.states[q], "minecraft:frosted_ice")) return true;
                }
                return false;
            },
            .lily => return (be.water and be.src or set.has(b)) and !v.ex(p).fluid,
            .drip => return d.block[b] == d.block[s] or set.has(b),
            .smallDrip => return set.has(b) or v.ex(p).water and v.ex(p).src and d.supS[0].has(b),
            .kelp => return !set.has(b) and (be.sturdy & 2 != 0 or d.ex[b].sv == e.sv and d.ex[b].water),
            .cave => {
                const a = v.get(o);
                return d.ex[a].sv == e.sv or d.ex[a].sturdy & 1 != 0;
            },
            .roots => return v.sturdy(o, 0),
            .snow => return set.has(b),
            .propagule => return d.supS[4].has(b),
            .spore => return v.ex(o).midD and !v.ex(p).water,
            .carpet => return !be.air,
            .cactusFlower => return set.has(b) or be.midU,
            .moss => return v.ex(o).sturdy & 1 != 0 or d.block[v.get(o)] == d.block[s],
            .cluster, .faces, .speleo => return true,
        }
    }
    pub fn state(v: *View, q: *const dt.Prov, p: P) ?u16 {
        switch (q.*) {
            .one => |s| return s,
            .weights => |l| {
                const k = v.r.int(l.w[l.w.len - 1]);
                for (l.w, l.s) |a, s| if (k < a) return s;
                unreachable;
            },
            .rules => |l| {
                for (l.p, l.s) |*a, *s| if (v.test_(a, p)) if (v.state(s, p)) |x| return x;
                return if (l.last) |s| v.state(s, p) else null;
            },
            .noise => |n| return pickNoise(n.s, at3(n.u, p, n.k)),
            .dual => |n| {
                const a = at3(n.slow, p, n.sk);
                const c = std.math.clamp((@as(f64, a) + 1.0) / 2.0, 0.0, 1.0);
                const many: i32 = @intFromFloat(@as(f64, @floatFromInt(n.lo)) + c * @as(f64, @floatFromInt(n.hi + 1 - n.lo)));
                var l: [16]u16 = undefined;
                for (0..@intCast(many)) |i| {
                    const j: i32 = @intCast(i);
                    l[i] = pickNoise(n.s, at3(n.slow, p.add(j * 54545, 0, j * 34234), n.sk));
                }
                return pickNoise(l[0..@intCast(many)], at3(n.u, p, n.k));
            },
            .thresh => |n| {
                if (at3(n.u, p, n.k) < n.t) return n.lows[@intCast(v.r.int(@intCast(n.lows.len)))];
                return if (v.r.float() < n.high) n.highs[@intCast(v.r.int(@intCast(n.highs.len)))] else n.def;
            },
            .int => |n| {
                const s = v.state(n.src, p) orelse return null;
                var b: [512]u8 = undefined;
                var t: [12]u8 = undefined;
                return v.d.with(s, n.name, std.fmt.bufPrint(&t, "{d}", .{n.v.get(&v.r)}) catch unreachable, &b) orelse s;
            },
            .rot => |n| {
                const k: u8 = n.d orelse @intCast(v.r.int(6));
                const s = v.state(n.src, p) orelse return null;
                return v.d.face[k][v.d.axis[dt.axis[k]][s]];
            },
            .copy => |n| {
                const s = v.state(n, p) orelse return null;
                return v.d.like(s, v.get(p));
            },
            .pick => |l| return l[@intCast(v.r.int(@intCast(l.len)))],
        }
    }
    pub fn sure(v: *View, q: *const dt.Prov, p: P) u16 {
        return v.state(q, p) orelse v.get(p);
    }
    fn at3(u: *const gr.Use, p: P, k: f64) f32 {
        return noise(u, @as(f64, @floatFromInt(p.x)) * k, @as(f64, @floatFromInt(p.y)) * k, @as(f64, @floatFromInt(p.z)) * k);
    }
    fn pickNoise(l: []const u16, n: f32) u16 {
        const a = std.math.clamp((1.0 + n) / 2.0, 0.0, 0.9999);
        return l[@intFromFloat(a * @as(f32, @floatFromInt(l.len)))];
    }
};
