//! Geländehöhe und Biom an einzelnen Stellen, ohne eine Region zu rechnen
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
const bio = @import("biome.zig");
const Coarse = @import("ende.zig").Coarse;
const V = gr.V;
const s = gr.s;
const NF = 6; // Felder der Dichte
const NS = 512;
const Slot = struct { x: i32 = std.math.minInt(i32), z: i32 = 0, have: [NF]u8 = @splat(0), neg: u64 = 0, v: [NF][56]f32 = undefined };
pub const Ground = struct {
    g: *const gr.Graph,
    bt: *const bio.Table,
    st: ev.State,
    fields: []const u16, // Knoten der Felder in der Dichte
    first: u16, // Eingang des Feldes, dessen Vorzeichen den leeren Himmel zeigt
    root: u16,
    slots: []Slot,
    cx: i32 = std.math.minInt(i32),
    cz: i32 = 0,
    rough: ?*Coarse,
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph, bt: *const bio.Table, p: *const w.Plan) !*Ground {
        const q = try al.create(Ground);
        q.* = .{ .g = g, .bt = bt, .st = try .init(al, g), .fields = p.ex[0].fields, .first = g.nodes.items[p.fields[0]].a, .root = p.ex[0].root, .slots = try al.alloc(Slot, NS), .rough = try Coarse.init(al, g) };
        if (q.rough == null and q.fields.len > NF) return error.ZuVieleFelder;
        @memset(q.slots, .{});
        return q;
    }
    fn chunk(q: *Ground, cx: i32, cz: i32) void {
        if (q.cx == cx and q.cz == cz) return;
        q.cx = cx;
        q.cz = cz;
        q.st.start(cx * 16, cz * 16);
    }
    /// Biom einer Viertelzelle
    pub fn biome(q: *Ground, x: i32, y: i32, z: i32) u8 {
        return q.biomes(x >> 2, y, z >> 2)[@intCast((z & 3) * 4 + (x & 3))];
    }
    pub fn biomes(q: *Ground, cx: i32, y: i32, cz: i32) [16]u8 {
        q.chunk(cx, cz);
        if (q.g.clim.items.len == 0) return @splat(q.bt.ends(&q.st));
        var o: [16]u8 = undefined;
        q.bt.surface(&q.st, &@as([16]i16, @splat(@intCast(y * 4))), &o);
        return o;
    }
    fn column(q: *Ground, x: i32, z: i32) *Slot {
        const e = &q.slots[(@as(u32, @bitCast(x)) *% 0x9e3779b1 +% @as(u32, @bitCast(z)) *% 0x85ebca6b) >> 23];
        if (e.x == x and e.z == z) return e;
        q.chunk(x >> 2, z >> 2);
        const c: u4 = @intCast((z & 3) * 4 + (x & 3));
        var neg: [16]u64 = @splat(0);
        q.st.heaven(q.first, @as(u16, 1) << c, &neg);
        e.x = x;
        e.z = z;
        e.neg = neg[c];
        e.have = @splat(0);
        return e;
    }
    fn at(q: *Ground, c: *Slot, k: usize, i: usize) f32 {
        if (c.have[k] >> @intCast(i >> 3) & 1 == 0) {
            q.chunk(c.x >> 2, c.z >> 2);
            const n = q.g.nodes.items[q.fields[k]].a;
            const j: usize = @intCast(((c.z & 3) * 4 + (c.x & 3)) * 7 + @as(i32, @intCast(i >> 3)));
            q.st.eval(n, @as(ev.M, 1) << @intCast(j));
            c.v[k][i & ~@as(usize, 7) ..][0..8].* = q.st.get(n, j);
            c.have[k] |= @as(u8, 1) << @intCast(i >> 3);
        }
        return c.v[k][i];
    }
    const Cell = struct { c: [4]*Slot, i: usize, x: f32, z: f32 };
    /// Dichte der acht Blöcke einer Zelle übereinander
    fn value(q: *Ground, n: u16, e: *const Cell) V {
        const nd = &q.g.nodes.items[n];
        switch (nd.op) {
            .konst => return s(nd.f[0]),
            .grad => {
                var v: [8]f32 = undefined;
                for (&v, 0..) |*o, y| o.* = nd.gradAt(q.g.minY + @as(i32, @intCast(e.i * 8 + y)));
                return v;
            },
            .interp => {
                const k = std.mem.indexOfScalar(u16, q.fields, n).?;
                var a: [2]f32 = undefined;
                for (&a, 0..) |*o, t| {
                    var p: [4]f32 = undefined;
                    for (&p, e.c) |*r, c| r.* = q.at(c, k, e.i + t);
                    const u = p[0] + e.z * (p[2] - p[0]);
                    const v = p[1] + e.z * (p[3] - p[1]);
                    o.* = u + e.x * (v - u);
                }
                const d = (a[1] - a[0]) * 0.125;
                var v: [8]f32 = undefined;
                var f = a[0];
                for (&v) |*o| {
                    o.* = f;
                    f += d;
                }
                return v;
            },
            .range => {
                const m = ev.inRange(q.value(nd.a, e), nd);
                if (@reduce(.And, m)) return q.value(nd.b, e);
                if (!@reduce(.Or, m)) return q.value(nd.c, e);
                return @select(f32, m, q.value(nd.b, e), q.value(nd.c, e));
            },
            .add, .sub, .mul, .div, .min, .max => return ev.two(nd.op, q.value(nd.a, e), q.value(nd.b, e)),
            else => return ev.un(nd, q.value(nd.a, e)),
        }
    }
    /// Bits der Säule: fest oder nicht, von unten; `top` hört beim obersten festen Block auf
    fn scan(q: *Ground, x: i32, z: i32, top: bool, out: ?*[384]bool) i32 {
        if (q.rough) |c| return q.island(c, x, z, out);
        const e0 = q.column(x >> 2, z >> 2);
        const c = [4]*Slot{ e0, q.column((x >> 2) + 1, z >> 2), q.column(x >> 2, (z >> 2) + 1), q.column((x >> 2) + 1, (z >> 2) + 1) };
        var a = c[0].neg & c[1].neg & c[2].neg & c[3].neg;
        a &= a >> 1;
        var m = q.g.cells() & ~a;
        var hi = q.g.minY;
        while (m != 0) {
            const i = 63 - @clz(m);
            m &= ~(@as(u64, 1) << @intCast(i));
            const v = q.value(q.root, &.{ .c = c, .i = i, .x = @as(f32, @floatFromInt(x & 3)) * 0.25, .z = @as(f32, @floatFromInt(z & 3)) * 0.25 });
            const b: u8 = @bitCast(v > s(0));
            if (out) |o| for (o[@as(usize, i) * 8 ..][0..8], 0..) |*r, y| {
                r.* = b >> @intCast(y) & 1 != 0;
            };
            if (b != 0 and hi == q.g.minY) {
                hi = q.g.minY + @as(i32, i) * 8 + 8 - @clz(b);
                if (top) return hi;
            }
        }
        return hi;
    }
    /// Welten mit groben Zellen: Ecken alle 8 Blöcke, 4 hoch
    fn island(q: *Ground, c: *const Coarse, x: i32, z: i32, out: ?*[384]bool) i32 {
        q.chunk(x >> 4, z >> 4);
        const D = @Vector(8, f64);
        var hi = q.g.minY;
        const ax = @as(f32, @floatFromInt(x & 7)) * 0.125;
        const az = @as(f32, @floatFromInt(z & 7)) * 0.125;
        const ny: usize = @intCast(@divTrunc(q.g.height, 4) + 1);
        var v: [65]f32 = undefined;
        var y: usize = 0;
        while (y < ny) : (y += 8) {
            var p: [4]V = undefined;
            for (&p, 0..) |*o, k| o.* = q.st.point(c.node, .{ .x = @splat(@floatFromInt((x & ~@as(i32, 7)) + @as(i32, @intCast(k & 1)) * 8)), .y = (std.simd.iota(f64, 8) + @as(D, @splat(@floatFromInt(y)))) * @as(D, @splat(4)) + @as(D, @splat(@floatFromInt(q.g.minY))), .z = @splat(@floatFromInt((z & ~@as(i32, 7)) + @as(i32, @intCast(k >> 1)) * 8)) }, false);
            const a = p[0] + s(az) * (p[2] - p[0]);
            const b = p[1] + s(az) * (p[3] - p[1]);
            const r: [8]f32 = a + s(ax) * (b - a);
            for (r, 0..) |e, k| if (y + k < ny) {
                v[y + k] = e;
            };
        }
        for (0..ny - 1) |l| {
            const st = (v[l + 1] - v[l]) * 0.25;
            var f = v[l];
            for (0..4) |k| {
                if (f > 0) hi = q.g.minY + @as(i32, @intCast(l * 4 + k + 1));
                if (out) |o| o[l * 4 + k] = f > 0;
                f += st;
            }
        }
        return hi;
    }
    /// Erste freie Höhe über festem Boden
    pub fn floor(q: *Ground, x: i32, z: i32) i32 {
        return q.scan(x, z, true, null);
    }
    /// Erste freie Höhe über Boden oder Wasser
    pub fn tall(q: *Ground, x: i32, z: i32) i32 {
        return @max(q.floor(x, z), q.g.sea);
    }
    pub fn solid(q: *Ground, x: i32, z: i32, o: *[384]bool) i32 {
        @memset(o, false);
        return q.scan(x, z, false, o);
    }
};
