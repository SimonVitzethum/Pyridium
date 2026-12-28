//! Fernsicht: je Viertelsäule Höhe, Wasser, Biom und oberster Block, ohne Höhlen und Kleinteile
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
const bio = @import("biome.zig");
const sf = @import("surface.zig");
const sx = @import("simplex.zig");
const Coarse = @import("ende.zig").Coarse;
const Crown = @import("krone.zig").Crown;
const V = gr.V;
const s = gr.s;
/// 16x16 Spalten im Abstand `Far.step`
pub const Tile = struct {
    h: [16][16]i16, // höchster fester Block + 1
    biome: [16][16]u8,
    block: [16][16]u16, // oberster fester Block
    ice: [16]u16, // Bits je Spalte: zugefrorenes Wasser oder Schnee darauf
    high: [16][16]u8, // Bewuchs über dem Boden, 0 ohne
    leaf: [16][16]u16, // sein oberster Block
};
/// Knoten der reinen Landform: billiger Verlauf aus flachen Werten plus räumliches Rauschen
pub fn land(g: *const gr.Graph) ?u16 {
    const S = struct {
        fn flats(q: *const gr.Graph, n: u16) bool {
            const e = &q.nodes.items[n];
            if (e.flat) return e.op != .konst;
            return switch (e.op) {
                .konst, .grad, .noise, .noise_xz, .shift_b, .spline, .find => false,
                .add, .sub, .mul, .div, .min, .max => flats(q, e.a) or flats(q, e.b),
                .lerp, .range => flats(q, e.a) or flats(q, e.b) or flats(q, e.c),
                .lerp_cf => flats(q, e.a) or flats(q, e.c),
                .select => flats(q, e.a),
                else => flats(q, e.a),
            };
        }
        fn go(q: *const gr.Graph, n: u16) ?u16 {
            const e = &q.nodes.items[n];
            if (!flats(q, n)) return null;
            if (e.cheap) return n;
            switch (e.op) {
                .add, .sub => {
                    const a = &q.nodes.items[e.a];
                    const b = &q.nodes.items[e.b];
                    if ((a.cheap and flats(q, e.a)) or (b.cheap and flats(q, e.b))) return n;
                    return go(q, e.a) orelse go(q, e.b);
                },
                .mul, .div, .min, .max => return go(q, e.a) orelse go(q, e.b),
                // die Bedingung einer Fallunterscheidung ist die Landform selbst
                .range => return go(q, e.a) orelse go(q, e.b) orelse go(q, e.c),
                .lerp => return go(q, e.b) orelse go(q, e.c),
                .lerp_cf => return go(q, e.c),
                .konst, .grad, .noise, .noise_xz, .shift_b, .spline, .find => return null,
                else => return go(q, e.a),
            }
        }
    };
    return S.go(g, g.root("final"));
}
pub const Far = struct {
    g: *const gr.Graph,
    bt: *const bio.Table,
    st: ev.State,
    su: *sf.Surf,
    root: u16,
    trend: u16, // billiger Teil
    rest: [2]V, // Schranken des Rauschens
    rough: ?*Coarse = null, // Inseln statt Landschaft
    crown: ?*const Crown = null,
    step: i32 = 4, // Blöcke von Spalte zu Spalte
    /// Abstand der Spalten: 4 mal eine Zweierpotenz
    pub fn pace(f: *Far, step: i32) void {
        f.step = step;
        f.st.step = step;
        if (f.rough == null) f.su.far = step;
    }
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph, bt: *const bio.Table, sys: *const sf.Sys) !Far {
        if (try Coarse.init(al, g)) |c| return .{ .g = g, .bt = bt, .st = try .init(al, g), .su = undefined, .root = 0, .trend = 0, .rest = undefined, .rough = c };
        const root = land(g) orelse return error.KeineLandform;
        const n = &g.nodes.items[root];
        const N = g.nodes.items;
        const first = if (n.cheap) root else if (N[n.a].cheap) n.a else n.b;
        const o = if (first == n.a) n.b else n.a;
        var f = Far{ .g = g, .bt = bt, .st = try .init(al, g), .su = try sf.Surf.init(al, sys), .root = root, .trend = first, .rest = if (n.cheap) .{ s(0), s(0) } else .{ s(N[o].lo), s(N[o].hi) } };
        if (!n.cheap and n.op == .sub) f.rest = if (first == n.a) .{ -f.rest[1], -f.rest[0] } else return error.KeineLandform;
        f.st.coarse = 0.012;
        f.su.far = 4;
        return f;
    }
    /// Kachel Nummer kx, kz: beginnt bei Block 16 * step * kx
    pub fn tile(f: *Far, kx: i32, kz: i32, o: *Tile) void {
        const cx = kx * f.step; // in Chunks
        const cz = kz * f.step;
        if (f.rough) |c| f.islands(c, cx, cz, o) else f.country(cx, cz, o);
        const c = f.crown orelse {
            @memset(std.mem.asBytes(&o.high), 0);
            return;
        };
        for (0..16) |z| for (0..16) |x| {
            const b = o.biome[z][x];
            const h: i32 = o.h[z][x];
            o.high[z][x] = 0;
            // kleine Gruppen: halb gemeinsamer, halb eigener Zufall
            const px: u32 = @bitCast(kx * 16 + @as(i32, @intCast(x)));
            const pz: u32 = @bitCast(kz * 16 + @as(i32, @intCast(z)));
            const e = mix(px, pz);
            if (e >= c.part[b] or h < f.g.sea or h <= f.g.minY) continue;
            const k = mix(px >> 1, pz >> 1) >> 27;
            o.high[z][x] = c.high[b][k];
            o.leaf[z][x] = c.leaf[b][k];
        };
    }
    inline fn mix(x: u32, z: u32) u32 {
        var h = x *% 0x9e3779b1 +% z *% 0x85ebca6b;
        h ^= h >> 15;
        h *%= 0x2c1b3c6d;
        h ^= h >> 13;
        return h *% 0x297a2d39;
    }
    /// Inseln: Ecken an jeder vierten Spalte, dazwischen glatt
    fn islands(f: *Far, c: *const Coarse, cx: i32, cz: i32, o: *Tile) void {
        const D = @Vector(8, f64);
        const g = f.g;
        const st = &f.st;
        const ny: usize = @intCast(@divTrunc(g.height, 4) + 1);
        var v: [5][5][72]f32 = undefined;
        st.start(cx * 16, cz * 16);
        for (&v, 0..) |*r, z| for (r, 0..) |*q, x| {
            var y = (ny + 7) & ~@as(usize, 7);
            while (y > 0) {
                y -= 8;
                const e = st.point(c.node, .{ .x = @splat(@floatFromInt(cx * 16 + @as(i32, @intCast(x)) * 4 * f.step)), .y = (std.simd.iota(f64, 8) + @as(D, @splat(@floatFromInt(y)))) * @as(D, @splat(4)) + @as(D, @splat(@floatFromInt(g.minY))), .z = @splat(@floatFromInt(cz * 16 + @as(i32, @intCast(z)) * 4 * f.step)) }, false);
                q[y..][0..8].* = e;
                // tief im Fels: darunter zählt nichts mehr
                if (@reduce(.Min, @as(V, e)) > 0.02) {
                    @memset(q[0..y], e[0]);
                    break;
                }
            }
        };
        o.ice = @splat(0);
        for (0..4) |tz| for (0..4) |tx| {
            st.start(cx * 16 + @as(i32, @intCast(tx)) * 4 * f.step, cz * 16 + @as(i32, @intCast(tz)) * 4 * f.step);
            const b = f.bt.ends(st);
            for (0..4) |z| for (0..4) |x| {
                const ax = tx * 4 + x;
                const az = tz * 4 + z;
                const fx = @as(f32, @floatFromInt(x)) * 0.25;
                const fz = @as(f32, @floatFromInt(z)) * 0.25;
                const p = [4]*const [72]f32{ &v[tz][tx], &v[tz][tx + 1], &v[tz + 1][tx], &v[tz + 1][tx + 1] };
                var hi: i32 = g.minY;
                var above: f32 = -1;
                var y = ny;
                while (y > 0) {
                    y -= 1;
                    const l = p[0][y] + fz * (p[2][y] - p[0][y]);
                    const r = p[1][y] + fz * (p[3][y] - p[1][y]);
                    const e = l + fx * (r - l);
                    if (e > 0) {
                        hi = g.minY + @as(i32, @intCast(y * 4)) + if (y + 1 == ny) 0 else @as(i32, @intFromFloat(@min(4, @max(1, @ceil(4 * e / (e - above))))));
                        break;
                    }
                    above = e;
                }
                o.h[az][ax] = @intCast(hi);
                o.block[az][ax] = if (hi > g.minY) g.stone else 0;
                o.biome[az][ax] = b;
            };
        };
    }
    fn country(f: *Far, cx: i32, cz: i32, o: *Tile) void {
        for (0..4) |tz| for (0..4) |tx| f.chunk(cx * 16 + @as(i32, @intCast(tx)) * 4 * f.step, cz * 16 + @as(i32, @intCast(tz)) * 4 * f.step, tx, tz, o);
        f.su.distant(cx, cz, &o.h, &o.biome, &o.block);
        const g = f.g;
        for (0..16) |z| {
            var m: u16 = 0;
            for (0..16) |x| {
                const b = o.biome[z][x];
                const e = &g.biomes.items[b];
                const h: i32 = o.h[z][x];
                const wet = h < g.sea;
                if (e.temp >= 0.15 and !e.frozen and e.temp - @as(f32, @floatFromInt(@max(0, h - g.sea - 17))) * 0.00125 > 0.17) continue;
                const px = cx * 16 + @as(i32, @intCast(x)) * f.step;
                const pz = cz * 16 + @as(i32, @intCast(z)) * f.step;
                if (f.su.sys.frozen >> @intCast(b) & 1 != 0 and wet) {
                    const t = f.su.distantBerg(b, x, z);
                    if (t > 0) {
                        o.h[z][x] = @intCast(g.sea + t);
                        o.block[z][x] = if (t > 22) f.su.sys.snow else f.su.sys.ice;
                        continue;
                    }
                }
                if ((wet or e.rain) and sx.freezing(e, px, @max(h, g.sea - 1), pz, g.sea)) m |= @as(u16, 1) << @intCast(x);
            }
            o.ice[z] = m;
        }
    }
    fn chunk(f: *Far, bx: i32, bz: i32, tx: usize, tz: usize, o: *Tile) void {
        const st = &f.st;
        st.start(bx, bz);
        st.eval(f.trend, ev.all);
        // Bereich, in dem das Rauschen etwas ändern kann
        var want: ev.M = 0;
        var sure: [16]i32 = undefined; // unterste Stufe, die man ansehen muss
        for (0..16) |c| {
            var maybe: u64 = 0;
            var hard: u64 = 0;
            for (0..gr.YB) |b| {
                const v = st.get(f.trend, c * gr.YB + b);
                maybe |= @as(u64, @as(u8, @bitCast(v + f.rest[1] > s(0)))) << @intCast(b * 8);
                hard |= @as(u64, @as(u8, @bitCast(v + f.rest[0] > s(0)))) << @intCast(b * 8);
            }
            const hi = 63 - @as(i32, @clz(maybe | 1));
            const lo = 63 - @as(i32, @clz(hard | 1));
            sure[c] = hi;
            const a: usize = @intCast(@divFloor(lo, 8));
            const e: usize = @intCast(@min(gr.YB - 1, @divFloor(hi + 1, 8)));
            want |= (((@as(ev.M, 2) << @intCast(e)) - 1) & ~((@as(ev.M, 1) << @intCast(a)) - 1)) << @intCast(c * gr.YB);
        }
        st.eval(f.root, want);
        var hs: [16]i16 = undefined;
        for (0..16) |c| {
            const v: *const [gr.YB * 8]f32 = @ptrCast(&st.buf[f.root][c * gr.YB]);
            var l = @min(sure[c], gr.YB * 8 - 2);
            while (l > 0 and !(v[@intCast(l)] > 0)) l -= 1;
            const a = v[@intCast(l)];
            const b = v[@intCast(l + 1)];
            const t: i32 = if (!(a > 0)) 0 else if (b > 0) 8 else @intFromFloat(@min(8, @max(1, @ceil(8 * a / (a - b)))));
            hs[c] = @intCast(f.g.minY + l * 8 + t);
        }
        var bs: [16]u8 = undefined;
        f.bt.surface(st, &hs, &bs);
        for (0..4) |z| {
            o.h[tz * 4 + z][tx * 4 ..][0..4].* = hs[z * 4 ..][0..4].*;
            o.biome[tz * 4 + z][tx * 4 ..][0..4].* = bs[z * 4 ..][0..4].*;
        }
    }
};
