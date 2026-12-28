//! Grundwasser: Stoff aller nicht festen Blöcke
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
pub const Row = @Vector(16, u16);
pub const Blocks = [384][16]Row;
const D = @Vector(8, f64);
/// Pegel*2 + (1 = Lava); trocken ist ein einziger Wert
pub const DRY: i32 = -40000;
pub const GY = 36;
const around = [13][2]i32{ .{ 0, 0 }, .{ -2, -1 }, .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 }, .{ -3, 0 }, .{ -2, 0 }, .{ -1, 0 }, .{ 1, 0 }, .{ -2, 1 }, .{ -1, 1 }, .{ 0, 1 }, .{ 1, 1 } };

pub fn lavaLevel(g: *const gr.Graph) i32 {
    return @min(-54, g.sea);
}
fn global(g: *const gr.Graph, y: i32) i32 {
    const l = lavaLevel(g);
    return if (y < l) l * 2 + 1 else g.sea * 2;
}
fn wetAt(v: i32, y: i32) bool {
    return y < v >> 1;
}
/// Pegel aller Mittelpunkte einer Chunksäule
pub fn levels(a: *w.Area, st: *ev.State, c: *w.Col, cx: i32, cz: i32) void {
    const g = a.g;
    var near: [5][3]*w.Col = undefined;
    for (0..5) |i| for (0..3) |j| {
        const x = @as(i32, @intCast(i)) - 3;
        const z = @as(i32, @intCast(j)) - 1;
        if (x == -3 and z != 0) continue;
        near[i][j] = a.col(st, cx + x, cz + z);
    };
    var list: [GY]u8 = undefined;
    var low: [GY]i32 = undefined;
    var under: [GY]bool = undefined;
    var n: usize = 0;
    centre: for (&c.status, c.centers, 0..) |*o, m, i| {
        const gl = global(g, m[1]);
        var lowest: i32 = std.math.maxInt(i32);
        under[i] = false;
        const q: usize = @intCast((m[2] & 15) >> 2 << 2 | (m[0] & 15) >> 2);
        for (around, 0..) |d, k| {
            const sl = near[@intCast(d[0] + 3)][@intCast(d[1] + 1)].prelim[q];
            const adj = sl + 8;
            if (k == 0 and m[1] - 12 > adj) {
                o.* = gl;
                continue :centre;
            }
            const poke = m[1] + 12 > adj;
            if (poke or k == 0) {
                const f = global(g, adj);
                if (wetAt(f, adj)) {
                    if (k == 0) under[i] = true;
                    if (poke) {
                        o.* = f;
                        continue :centre;
                    }
                }
            }
            lowest = @min(lowest, sl);
        }
        low[i] = lowest;
        list[n] = @intCast(i);
        n += 1;
    }
    const ne = g.root("exclusion");
    const nf = g.root("floodedness");
    const ns = g.root("spread");
    const nl = g.root("lava");
    var at: usize = 0;
    while (at < n) : (at += 8) {
        var p: [3][8]f64 = undefined;
        var cell: [3][8]f64 = undefined;
        var big: [3][8]f64 = undefined;
        for (0..8) |k| {
            const m = c.centers[list[@min(at + k, n - 1)]];
            for (0..3) |d| {
                p[d][k] = @floatFromInt(m[d]);
                cell[d][k] = @floatFromInt(@divFloor(m[d], @as(i32, if (d == 1) 40 else 16)));
                big[d][k] = @floatFromInt(@divFloor(m[d], @as(i32, if (d == 1) 40 else 64)));
            }
        }
        var ex: ?[8]f32 = null; // teuer, meist unnötig
        const fl: [8]f32 = st.point(nf, .{ .x = p[0], .y = p[1], .z = p[2] }, false);
        var sp: ?[8]f32 = null;
        var lv: ?[8]f32 = null;
        for (0..@min(8, n - at)) |k| {
            const i = list[at + k];
            const m = c.centers[i];
            const gl = global(g, m[1]);
            var part: f64 = -1;
            var full: f64 = -1;
            {
                const below: f64 = @floatFromInt(low[i] + 8 - m[1]);
                var f: f64 = 0;
                if (under[i]) {
                    const t = below / 64.0;
                    f = if (t < 0) 1 else if (t > 1) 0 else 1.0 + t * (0.0 - 1.0);
                }
                const v = std.math.clamp(@as(f64, fl[k]), -1.0, 1.0);
                const t = (f - 1.0) / (0.0 - 1.0);
                part = v - (-0.8 + t * (0.4 - -0.8));
                full = v - (-0.3 + t * (0.8 - -0.3));
            }
            var lev: i32 = undefined;
            if (part > 0 or full > 0) {
                if (ex == null) ex = st.point(ne, .{ .x = p[0], .y = p[1], .z = p[2] }, false);
                if (ex.?[k] > 0) {
                    c.status[i] = DRY;
                    continue;
                }
            }
            if (full > 0) {
                lev = gl >> 1;
            } else if (part > 0) {
                if (sp == null) sp = st.point(ns, .{ .x = cell[0], .y = cell[1], .z = cell[2] }, false);
                const q: i32 = @intFromFloat(@floor(@as(f64, sp.?[k] * 10.0) / 3.0) * 3.0);
                lev = @min(low[i], @divFloor(m[1], 40) * 40 + 20 + q);
            } else {
                c.status[i] = DRY;
                continue;
            }
            var t = gl & 1;
            if (lev <= -10 and t == 0) {
                if (lv == null) lv = st.point(nl, .{ .x = big[0], .y = big[1], .z = big[2] }, false);
                if (@abs(@as(f64, lv.?[k])) > 0.3) t = 1;
            }
            c.status[i] = lev * 2 + t;
        }
    }
}
fn gradient(l1: i32, l2: i32, y: i32) f64 {
    const diff: f64 = @floatFromInt(@abs(l1 - l2));
    const avg = 0.5 * @as(f64, @floatFromInt(l1 + l2));
    const above = @as(f64, @floatFromInt(y)) + 0.5 - avg;
    const e = diff / 2.0 - @abs(above);
    if (above > 0) return if (e > 0) e / 1.5 else e / 2.5;
    const q = 3.0 + e;
    return if (q > 0) q / 3.0 else q / 10.0;
}
/// Alles, was ein Chunk vom Grundwasser braucht
pub const Local = struct {
    on: bool = false,
    skip: i32 = 0, // darüber gilt nur der Meeresspiegel
    c: [3][3]*w.Col = undefined, // z, x
    base: i32 = 0, // Gitterhöhe des Eintrags 0
    pub fn init(a: *w.Area, st: *ev.State, cx: i32, cz: i32) Local {
        var l = Local{ .base = @divFloor(a.g.minY + 1, 12) - 1 };
        if (a.g.root("surface_level") == 0xffff) return l;
        l.on = true;
        var top: i32 = std.math.minInt(i32);
        for (0..3) |z| for (0..3) |x| {
            const c = a.levels(st, cx + @as(i32, @intCast(x)) - 1, cz + @as(i32, @intCast(z)) - 1);
            l.c[z][x] = c;
            for (0..if (z == 2) 3 else 4) |qz| for (0..if (x == 2) 3 else 4) |qx| {
                top = @max(top, c.prelim[qz * 4 + qx]);
            };
        };
        l.skip = (@divFloor(top + 20, 12) + 1) * 12 + 10;
        return l;
    }
    inline fn idx(l: *const Local, gy: i32) usize {
        return @intCast(std.math.clamp(gy - l.base, 0, GY - 1));
    }
    /// Zellen (Stufen als Bits) je Viertelsäule, in denen Trennwände möglich sind und die Dichte genau sein muss
    pub fn exact(l: *const Local, g: *const gr.Graph, nb: f64) [4][4]u64 {
        var o: [4][4]u64 = @splat(@splat(0));
        if (!l.on) return o;
        // je Gitterstufe: überall derselbe Pegel?
        var one: [GY]?i32 = undefined;
        for (&one, 0..) |*e, i| {
            const v = l.c[0][0].status[i];
            var same = true;
            for (l.c) |r| for (r) |c| {
                same = same and c.status[i] == v;
            };
            e.* = if (same) v else null;
        }
        const r = [3][2]usize{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } };
        var memo: [16]struct { u: i32, v: i32, i: usize, hit: bool } = undefined;
        var nm: usize = 0;
        for (0..48) |i| {
            const y = g.minY + @as(i32, @intCast(i)) * 8;
            if (y > l.skip) break;
            if (y + 7 <= lavaLevel(g)) continue;
            const g0 = @divFloor(y + 1, 12) - 1;
            const g1 = @divFloor(y + 8, 12) + 1;
            const first = one[l.idx(g0)];
            if (first != null) {
                var gy = g0 + 1;
                while (gy <= g1 and one[l.idx(gy)] == first) gy += 1;
                if (gy > g1) continue;
            }
            for (0..3) |zr| for (0..3) |xr| {
                var set: [36]i32 = undefined;
                var n: usize = 0;
                var gy = g0;
                while (gy <= g1) : (gy += 1) for (l.c[r[zr][0] .. r[zr][1] + 1]) |row| for (row[r[xr][0] .. r[xr][1] + 1]) |c| {
                    const v = c.status[l.idx(gy)];
                    for (set[0..n]) |x| {
                        if (x == v) break;
                    } else {
                        set[n] = v;
                        n += 1;
                    }
                };
                const hit = check: {
                    for (0..n) |p| for (set[0..p]) |v| {
                        const u = set[p];
                        for (memo[0..@min(nm, 16)]) |m| {
                            if (m.i == i and m.u == u and m.v == v) {
                                if (m.hit) break :check true;
                                break;
                            }
                        } else {
                            var h = false;
                            for (0..8) |k| {
                                const yy = y + @as(i32, @intCast(k));
                                if (u & 1 != v & 1 and wetAt(u, yy) and wetAt(v, yy)) h = true;
                                if (u >> 1 != v >> 1 and gradient(u >> 1, v >> 1, yy) > -nb) h = true;
                                if (h) break;
                            }
                            memo[nm & 15] = .{ .u = u, .v = v, .i = i, .hit = h };
                            nm += 1;
                            if (h) break :check true;
                        }
                    };
                    break :check false;
                };
                if (hit) {
                    const bitv = @as(u64, 1) << @intCast(i);
                    const zs: []const usize = if (zr == 2) &.{ 2, 3 } else if (zr == 0) &.{0} else &.{1};
                    const xs: []const usize = if (xr == 2) &.{ 2, 3 } else if (xr == 0) &.{0} else &.{1};
                    for (zs) |z| for (xs) |x| {
                        o[z][x] |= bitv;
                    };
                }
            };
        }
        return o;
    }
    fn pressure(l: *const Local, a: *const w.Area, u: i32, v: i32, x: i32, y: i32, z: i32, bn: *f64) f64 {
        _ = l;
        if (u & 1 != v & 1 and wetAt(u, y) and wetAt(v, y)) return 2.0;
        if (u >> 1 == v >> 1) return 0;
        const e = gradient(u >> 1, v >> 1, y);
        var q: f64 = 0;
        if (!(e < -2.0) and !(e > 2.0)) {
            if (std.math.isNan(bn.*)) bn.* = a.barrier(x, y, z);
            q = bn.*;
        }
        return 2.0 * (q + e);
    }
    /// Setzt alle Blöcke; `bits` ist fest, `vals` die Dichte offener Zellen
    pub fn fill(l: *const Local, a: *const w.Area, cx: i32, cz: i32, bits: *w.Region.Bits, vals: *const w.Region.Vals, o: *Blocks, n: usize) void {
        l.layers(false, a, cx, cz, bits, vals, o, 0, n);
    }
    /// Höhlen öffnen: `bits` sind die Blöcke, die bleiben; danach auch die, die eine Trennwand hält
    pub fn open(l: *const Local, a: *const w.Area, cx: i32, cz: i32, bits: *w.Region.Bits, o: *Blocks, ya: usize, yb: usize) void {
        l.layers(true, a, cx, cz, bits, undefined, o, ya, yb);
    }
    fn layers(l: *const Local, comptime cut: bool, a: *const w.Area, cx: i32, cz: i32, bits: *w.Region.Bits, vals: *const w.Region.Vals, o: *Blocks, ya: usize, yb: usize) void {
        const g = a.g;
        const rock: Row = @splat(g.stone);
        const air: Row = @splat(0);
        const lava: Row = @splat(g.lava);
        const water: Row = @splat(g.water);
        const lv = lavaLevel(g);
        var tab: [2][3][3]Row = undefined; // x-Abstand² * 32 + Rang: x1, y1, z des Gitters
        var stat: [2][32]i32 = undefined; // linke und rechte Hälfte für z1 = 0/1
        var last: i32 = std.math.minInt(i32);
        for (ya..yb) |i| {
            const y = g.minY + @as(i32, @intCast(i));
            if (y > l.skip or y < lv or !l.on) {
                const f = if (y < lv) lava else if (y < g.sea) water else air;
                for (0..16) |z| o[i][z] = pick(bits[i][z], if (cut) o[i][z] else rock, f);
                continue;
            }
            const any = @reduce(.And, @as(@Vector(16, u16), bits[i])) != 0xffff;
            if (!any) {
                if (!cut) for (0..16) |z| {
                    o[i][z] = rock;
                };
                continue;
            }
            const gy = @divFloor(y + 1, 12);
            const b = l.idx(gy - 1);
            if (gy != last) {
                last = gy;
                for (0..2) |x1| for (0..3) |y1| for (0..3) |z1| {
                    const p = l.c[z1][x1].centers[b + y1][0] - (cx << 4);
                    const q = l.c[z1][x1 + 1].centers[b + y1][0] - (cx << 4);
                    var e: [16]u16 = undefined;
                    for (&e, 0..) |*v, x| {
                        const d = (if (x < 5) p else q) - @as(i32, @intCast(x));
                        v.* = @intCast(d * d * 32);
                    }
                    tab[x1][y1][z1] = e;
                };
            }
            for (0..2) |zh| {
                const z0: usize = if (zh == 0) 0 else 5;
                const z9: usize = if (zh == 0) 5 else 16;
                // Rang: später gefundene Mittelpunkte gewinnen bei Gleichstand
                var same = true;
                for (0..2) |x1| for (0..3) |y1| for (0..2) |z1| {
                    const rk = 11 - (x1 * 6 + y1 * 2 + z1);
                    stat[0][rk] = l.c[zh + z1][x1].status[b + y1];
                    stat[1][rk] = l.c[zh + z1][x1 + 1].status[b + y1];
                    same = same and stat[0][rk] == stat[0][11] and stat[1][rk] == stat[0][11];
                };
                if (same) {
                    const v = stat[0][0];
                    const f = if (!wetAt(v, y)) air else if (v & 1 != 0) lava else water;
                    for (z0..z9) |z| o[i][z] = pick(bits[i][z], if (cut) o[i][z] else rock, f);
                    continue;
                }
                var wm: [2]u32 = .{ 0, 0 };
                var lm: [2]u32 = .{ 0, 0 };
                for (0..2) |h| for (0..12) |r| if (wetAt(stat[h][r], y)) {
                    wm[h] |= @as(u32, 1) << @intCast(r);
                    if (stat[h][r] & 1 != 0) lm[h] |= @as(u32, 1) << @intCast(r);
                };
                for (z0..z9) |z| {
                    const free = ~bits[i][z];
                    if (free == 0) {
                        if (!cut) o[i][z] = rock;
                        continue;
                    }
                    var k1: Row = @splat(0xffff);
                    var k2 = k1;
                    var k3 = k1;
                    inline for (0..2) |x1| inline for (0..3) |y1| inline for (0..2) |z1| {
                        // Mittelpunkte haben je Spalte eigene y- und z-Lage
                        const p = &l.c[zh + z1][x1].centers[b + y1];
                        const q = &l.c[zh + z1][x1 + 1].centers[b + y1];
                        const zz = (cz << 4) + @as(i32, @intCast(z));
                        const dp = (p[1] - y) * (p[1] - y) + (p[2] - zz) * (p[2] - zz);
                        const dq = (q[1] - y) * (q[1] - y) + (q[2] - zz) * (q[2] - zz);
                        const rk: i32 = 11 - (x1 * 6 + y1 * 2 + z1);
                        const u: Row = @splat(@intCast(dp * 32 + rk));
                        const v: Row = @splat(@intCast(dq * 32 + rk));
                        var k = tab[x1][y1][zh + z1] + @select(u16, half, u, v);
                        const m1 = @min(k1, k);
                        k = @max(k1, k);
                        k1 = m1;
                        const m2 = @min(k2, k);
                        k = @max(k2, k);
                        k2 = m2;
                        k3 = @min(k3, k);
                    };
                    const five: Row = @splat(5);
                    const near: u16 = @bitCast((k2 >> five) - (k1 >> five) < @as(Row, @splat(25)));
                    const a1: [16]u16 = k1;
                    var row: [16]u16 = undefined;
                    const r5: Row = k1 & @as(Row, @splat(31));
                    const rr: @Vector(16, u32) = r5;
                    const wv = @select(u32, half, @as(@Vector(16, u32), @splat(wm[0])), @as(@Vector(16, u32), @splat(wm[1])));
                    const sh: @Vector(16, u5) = @intCast(rr);
                    const one: @Vector(16, u32) = @splat(1);
                    const isw = (wv >> sh) & one != @as(@Vector(16, u32), @splat(0));
                    var res = @select(u16, isw, water, air);
                    if (lm[0] | lm[1] != 0) {
                        const lvv = @select(u32, half, @as(@Vector(16, u32), @splat(lm[0])), @as(@Vector(16, u32), @splat(lm[1])));
                        res = @select(u16, (lvv >> sh) & one != @as(@Vector(16, u32), @splat(0)), lava, res);
                    }
                    var solid = bits[i][z];
                    var m = near & free;
                    if (m != 0) {
                        const a2: [16]u16 = k2;
                        const a3: [16]u16 = k3;
                        row = res;
                        while (m != 0) : (m &= m - 1) {
                            const x: usize = @ctz(m);
                            const t = &stat[@intFromBool(x >= 5)];
                            const s1 = t[a1[x] & 31];
                            const s2 = t[a2[x] & 31];
                            const s3 = t[a3[x] & 31];
                            if (s1 == s2 and s1 == s3) continue;
                            if (y == lv and row[x] == g.water) continue;
                            const d1: i32 = a1[x] >> 5;
                            const d2: i32 = a2[x] >> 5;
                            const d3: i32 = a3[x] >> 5;
                            const m13 = d3 - d1 < 25;
                            if (s1 == s2 and d3 - d2 >= 25) continue;
                            const dens: f64 = if (cut) 0 else vals.get(x, i, z);
                            const bx = (cx << 4) + @as(i32, @intCast(x));
                            const bz = (cz << 4) + @as(i32, @intCast(z));
                            var bn = std.math.nan(f64);
                            const s12 = sim(d1, d2);
                            // ohne Druck ist die Dichte evtl. nicht gerechnet, aber sicher nicht positiv
                            const p12 = l.pressure(a, s1, s2, bx, y, bz, &bn);
                            const hit = (p12 > 0 and dens + s12 * p12 > 0) or p13: {
                                if (!m13) break :p13 false;
                                const p = l.pressure(a, s1, s3, bx, y, bz, &bn);
                                break :p13 p > 0 and dens + s12 * sim(d1, d3) * p > 0;
                            } or p23: {
                                if (d3 - d2 >= 25) break :p23 false;
                                const p = l.pressure(a, s2, s3, bx, y, bz, &bn);
                                break :p23 p > 0 and dens + s12 * sim(d2, d3) * p > 0;
                            };
                            if (hit)
                                solid |= @as(u16, 1) << @intCast(x);
                        }
                    }
                    o[i][z] = pick(solid, if (cut) o[i][z] else rock, res);
                    if (cut) bits[i][z] = solid;
                }
            }
        }
    }
};
const half: @Vector(16, bool) = @bitCast(@as(u16, 31));
inline fn sim(a: i32, b: i32) f64 {
    return 1.0 - @as(f64, @floatFromInt(b - a)) / 25.0;
}
pub inline fn pick(m: u16, a: Row, b: Row) Row {
    return @select(u16, @as(@Vector(16, bool), @bitCast(m)), a, b);
}
