//! Gelände an Bauwerke anpassen: Zuschlag zur Dichte um Teile und Anschlüsse
const std = @import("std");
const w = @import("world.zig");
const ort = @import("ort.zig");
const Box = @import("bau.zig").Box;
const P = @import("data.zig").P;
const F = @Vector(16, f32);
const I = @Vector(16, i32);
const Rigid = struct { b: Box, how: ort.Adapt, ground: i32, near: Box };
const Junc = struct { p: P, near: Box };
/// Beitrag je Abstand: Höhe, dann z und x
const kern: *const [24][24][24]f32 = &table;
var table: [24][24][24]f32 = undefined;
/// Zuschlag eines Anschlusses, mit Nullen zu beiden Seiten
var joint: [24][24][56]f32 = @splat(@splat(@splat(0)));
/// Zuschlag eines Teils mit angepasstem Boden, nach waagerechtem Abstand
var thin: [24][12][12]f32 = undefined;
pub fn setup() void {
    for (0..24) |y| for (0..24) |z| for (0..24) |x| {
        const d = [3]f64{ @as(f64, @floatFromInt(x)) - 12, @as(f64, @floatFromInt(y)) - 11.5, @as(f64, @floatFromInt(z)) - 12 };
        table[y][z][x] = @floatCast(@exp(-(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]) / 16.0));
    };
    for (0..24) |y| for (0..24) |z| for (0..24) |x| {
        const v = slope(@as(i32, @intCast(x)) - 12, @as(i32, @intCast(y)) - 12, @as(i32, @intCast(z)) - 12) * table[y][z][x];
        joint[y][z][x + 16] = v * 0.4;
        if (z >= 12 and x >= 12) thin[y][z - 12][x - 12] = v;
    };
}
fn inv(x: f64) f64 {
    const i = 0x5fe6eb50c7b537aa - (@as(i64, @bitCast(x)) >> 1);
    const y: f64 = @bitCast(i);
    return y * (1.5 - 0.5 * x * y * y);
}
fn slope(dx: i32, dy: i32, dz: i32) f32 {
    const f = @as(f32, @floatFromInt(dy)) + 0.5;
    const q = @as(f32, @floatFromInt(dx * dx + dz * dz)) + f * f;
    return -f * @as(f32, @floatCast(inv(@as(f64, q / 2.0)))) / 2.0;
}
pub const Beard = struct {
    r: std.ArrayList(Rigid) = .empty,
    j: std.ArrayList(Junc) = .empty,
    al: std.mem.Allocator,
    sum: [384][16]F = undefined,
    /// Teile, die einen Bereich von Chunks berühren
    pub fn gather(q: *Beard, l: []const *const ort.Start, cx: i32, cz: i32, n: i32) void {
        q.r.clearRetainingCapacity();
        q.j.clearRetainingCapacity();
        const all = Box{ .a = .{ .x = cx * 16, .y = -9999, .z = cz * 16 }, .b = .{ .x = (cx + n) * 16, .y = 9999, .z = (cz + n) * 16 } };
        for (l) |s| {
            const how = s.s.adapt;
            if (how == .none) continue;
            for (s.pieces) |*p| if (p.e.rigid) q.add(p.box, how, p.ground, all);
            for (s.junc) |e| {
                const b = Box{ .a = .{ .x = e.x - 12, .y = e.y - 12, .z = e.z - 12 }, .b = .{ .x = e.x + 11, .y = e.y + 11, .z = e.z + 11 } };
                if (b.hits(all)) q.j.append(q.al, .{ .p = .{ .x = e.x, .y = e.y, .z = e.z }, .near = b }) catch @panic("Speicher");
            }
            if (s.rec) |*r| for (r.boxes()) |b| q.add(b.move(r.at.x, r.at.y, r.at.z), how, 0, all);
        }
    }
    fn add(q: *Beard, b: Box, how: ort.Adapt, ground: i32, all: Box) void {
        const y = b.a.y + ground;
        var o = b.grow(11);
        switch (how) {
            .bury => {
                o = b.grow(5);
                o.a.y = y - 11;
                o.b.y = y + 11;
            },
            .beard_thin => {
                o.a.y = y - 12;
                o.b.y = y + 11;
            },
            .beard_box => o.a.y = y - 11,
            .encapsulate => {},
            .none => unreachable,
        }
        if (o.hits(all)) q.r.append(q.al, .{ .b = b, .how = how, .ground = ground, .near = o }) catch @panic("Speicher");
    }
    pub fn any(q: *const Beard) bool {
        return q.r.items.len + q.j.items.len > 0;
    }
    /// Zellen, in denen die Dichte genau sein muss
    pub fn cells(q: *const Beard, minY: i32, cx: i32, cz: i32, o: *[w.G][w.G]u64) void {
        for (o) |*r| @memset(r, 0);
        for (q.r.items) |*e| mark(e.near, minY, cx, cz, o);
        for (q.j.items) |*e| mark(e.near, minY, cx, cz, o);
    }
    fn mark(b: Box, minY: i32, cx: i32, cz: i32, o: *[w.G][w.G]u64) void {
        const n: i32 = w.G - 1;
        const x0 = @max(0, (b.a.x - cx * 16) >> 2);
        const x1 = @min(n - 1, (b.b.x - cx * 16) >> 2);
        const z0 = @max(0, (b.a.z - cz * 16) >> 2);
        const z1 = @min(n - 1, (b.b.z - cz * 16) >> 2);
        const y0 = @max(0, (b.a.y - minY) >> 3);
        const y1 = @min(47, (b.b.y - minY) >> 3);
        if (x0 > x1 or z0 > z1 or y0 > y1) return;
        const m = ((@as(u64, 2) << @intCast(y1)) - 1) & ~((@as(u64, 1) << @intCast(y0)) - 1);
        for (@intCast(z0)..@intCast(z1 + 1)) |z| for (@intCast(x0)..@intCast(x1 + 1)) |x| {
            o[z][x] |= m;
        };
    }
    /// Zuschläge eines Chunks; gibt die betroffenen Schichten zurück
    pub fn chunk(q: *Beard, minY: i32, high: i32, cx: i32, cz: i32) ?[2]usize {
        const all = Box{ .a = .{ .x = cx * 16, .y = minY, .z = cz * 16 }, .b = .{ .x = cx * 16 + 15, .y = minY + high - 1, .z = cz * 16 + 15 } };
        var lo: i32 = 9999;
        var hi: i32 = -9999;
        for (q.r.items) |*e| if (e.near.hits(all)) {
            lo = @min(lo, e.near.a.y);
            hi = @max(hi, e.near.b.y);
        };
        for (q.j.items) |*e| if (e.near.hits(all)) {
            lo = @min(lo, e.near.a.y);
            hi = @max(hi, e.near.b.y);
        };
        if (lo > hi) return null;
        lo = @max(lo, minY);
        hi = @min(hi, minY + high - 1);
        if (lo > hi) return null;
        const a: usize = @intCast(lo - minY);
        const b: usize = @intCast(hi - minY + 1);
        for (q.sum[a..b]) |*r| r.* = @splat(@splat(0));
        const xs = std.simd.iota(i32, 16) + @as(I, @splat(cx * 16));
        const zero: I = @splat(0);
        for (q.r.items) |*e| {
            if (!e.near.hits(all)) continue;
            const dx = @max(zero, @max(@as(I, @splat(e.b.a.x)) - xs, xs - @as(I, @splat(e.b.b.x))));
            const ground = e.b.a.y + e.ground;
            const y0 = @max(lo, e.near.a.y);
            const y1 = @min(hi, e.near.b.y);
            var z = @max(cz * 16, e.near.a.z);
            while (z <= @min(cz * 16 + 15, e.near.b.z)) : (z += 1) {
                const dz = @max(0, @max(e.b.a.z - z, z - e.b.b.z));
                var y = y0;
                while (y <= y1) : (y += 1) {
                    const o = &q.sum[@intCast(y - minY)][@intCast(z & 15)];
                    const up = y - ground;
                    switch (e.how) {
                        .bury, .encapsulate => {
                            const half: f32 = if (e.how == .bury) 1 else 0.5;
                            const dy: f32 = @floatFromInt(if (e.how == .bury) up else @max(0, @max(e.b.a.y - y, y - e.b.b.y)));
                            const fx = @as(F, @floatFromInt(dx)) * @as(F, @splat(half));
                            const fz = @as(f32, @floatFromInt(dz)) * half;
                            const d = fx * fx + @as(F, @splat(dy * dy * 0.25 + fz * fz));
                            const v = @as(F, @splat(1)) - @sqrt(d) / @as(F, @splat(6));
                            const c = @select(f32, d >= @as(F, @splat(36)), @as(F, @splat(0)), v);
                            o.* += if (e.how == .bury) c else c * @as(F, @splat(0.8));
                        },
                        .beard_thin, .beard_box => {
                            const dy = if (e.how == .beard_thin) up else @max(0, @max(ground - y, y - e.b.b.y));
                            if (dy < -12 or dy > 11 or dz > 11) continue;
                            const xa: [16]i32 = dx;
                            var add2: [16]f32 = @splat(0);
                            for (&add2, xa) |*t, d| if (d < 12) {
                                t.* = if (e.how == .beard_thin) thin[@intCast(dy + 12)][@intCast(dz)][@intCast(d)] else slope(d, up, dz) * kern[@intCast(dy + 12)][@intCast(dz + 12)][@intCast(d + 12)];
                            };
                            o.* += @as(F, add2) * @as(F, @splat(0.8));
                        },
                        .none => unreachable,
                    }
                }
            }
        }
        for (q.j.items) |*e| {
            if (!e.near.hits(all)) continue;
            var z = @max(cz * 16, e.near.a.z);
            const at: usize = @intCast(cx * 16 - e.p.x + 12 + 16);
            while (z <= @min(cz * 16 + 15, e.near.b.z)) : (z += 1) {
                const dz = z - e.p.z;
                var y = @max(lo, e.near.a.y);
                while (y <= @min(hi, e.near.b.y)) : (y += 1) {
                    const dy = y - e.p.y;
                    q.sum[@intCast(y - minY)][@intCast(z & 15)] += joint[@intCast(dy + 12)][@intCast(dz + 12)][at..][0..16].*;
                }
            }
        }
        return .{ a, b };
    }
    /// Zuschläge auf Dichte und Bits anwenden
    pub fn apply(q: *Beard, minY: i32, high: i32, cx: i32, cz: i32, bits: *w.Region.Bits, vals: *w.Region.Vals) void {
        const r = q.chunk(minY, high, cx, cz) orelse return;
        for (r[0]..r[1]) |y| for (0..16) |z| {
            const s = q.sum[y][z];
            var m: u16 = @bitCast(s != @as(F, @splat(0)));
            if (m == 0) continue;
            const e: [16]f32 = s;
            var b = bits[y][z];
            while (m != 0) : (m &= m - 1) {
                const x: usize = @ctz(m);
                const v = vals.get(x, y, z) + e[x];
                vals.set(x, y, z, v);
                const t = @as(u16, 1) << @intCast(x);
                if (v > 0) b |= t else b &= ~t;
            }
            bits[y][z] = b;
        };
    }
};
