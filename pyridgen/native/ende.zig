//! Welten mit groben Zellen (das Ende: 8x4x8). Dort liegt über dem einzigen Feld nur eine steigende
//! Funktion, also genügt das Vorzeichen des Feldes.
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
const Simplex = @import("simplex.zig").Simplex;
const V = gr.V;
const C = 2 * w.N + 1;
const NY = 65;
pub const Coarse = struct {
    node: u16, // Eingang des Feldes
    grid: [C][C][NY]f32 = undefined, // z, x, y
    tops: [w.N][w.N]i32 = undefined,
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph) !?*Coarse {
        var n = g.root("final");
        const nd = g.nodes.items;
        while (true) switch (nd[n].op) {
            .add => n = if (nd[nd[n].b].op == .konst and nd[nd[n].b].f[0] == 0) nd[n].a else return null,
            .squeeze => n = nd[n].a,
            else => break,
        };
        if (nd[n].op != .interp or nd[n].i[0] == 4) return null;
        if (nd[n].i[0] != 8 or nd[n].i[1] != 4 or g.height > 256) return error.Zellgroesse;
        const c = try al.create(Coarse);
        c.* = .{ .node = nd[n].a };
        return c;
    }
    pub fn density(c: *Coarse, r: *w.Region) void {
        const g = r.a.g;
        const ny: usize = @intCast(@divTrunc(g.height, 4) + 1);
        r.st.start(r.cx * 16, r.cz * 16);
        for (0..C) |z| for (0..C) |x| {
            const D = @Vector(8, f64);
            var p = ev.State.Pts{ .x = @splat(@floatFromInt(r.cx * 16 + @as(i32, @intCast(x * 8)))), .z = @splat(@floatFromInt(r.cz * 16 + @as(i32, @intCast(z * 8)))) };
            var y: usize = 0;
            while (y < ny) : (y += 8) {
                p.y = (std.simd.iota(f64, 8) + @as(D, @splat(@floatFromInt(y)))) * @as(D, @splat(4)) + @as(D, @splat(@floatFromInt(g.minY)));
                const v: [8]f32 = r.st.point(c.node, p, false);
                for (v, 0..) |e, k| if (y + k < ny) {
                    c.grid[z][x][y + k] = e;
                };
            }
        };
        for (0..w.N) |z| for (0..w.N) |x| {
            var t: i32 = -1000;
            for (0..3) |a| for (0..3) |b| for (c.grid[z * 2 + a][x * 2 + b][0..ny], 0..) |v, k| if (v > 0) {
                t = @max(t, g.minY + @as(i32, @intCast(k * 4 + 3)));
            };
            c.tops[z][x] = @min(t, g.minY + g.height - 1);
        };
    }
    pub fn fill(c: *const Coarse, g: *const gr.Graph, ix: usize, iz: usize, o: *w.Region.Bits) void {
        const lay: usize = @intCast(@divTrunc(g.height, 4));
        @memset(o, @splat(0));
        for (0..2) |qz| for (0..2) |qx| {
            const e = [4]*const [NY]f32{ &c.grid[iz * 2 + qz][ix * 2 + qx], &c.grid[iz * 2 + qz][ix * 2 + qx + 1], &c.grid[iz * 2 + qz + 1][ix * 2 + qx], &c.grid[iz * 2 + qz + 1][ix * 2 + qx + 1] };
            const sh: u4 = @intCast(qx * 8);
            for (0..lay) |l| {
                var hi: f32 = -1;
                var lo: f32 = 1;
                for (e) |q| {
                    hi = @max(hi, @max(q[l], q[l + 1]));
                    lo = @min(lo, @min(q[l], q[l + 1]));
                }
                if (hi <= 0) continue;
                if (lo > 1e-4) {
                    for (0..4) |y| for (0..8) |z| {
                        o[l * 4 + y][qz * 8 + z] |= @as(u16, 255) << sh;
                    };
                    continue;
                }
                const ax: V = std.simd.iota(f32, 8) * @as(V, @splat(0.125));
                for (0..8) |z| {
                    const az = @as(f32, @floatFromInt(z)) * 0.125;
                    var end: [2][2]f32 = undefined;
                    for (0..2) |y| for (0..2) |x| {
                        end[y][x] = e[x][l + y] + az * (e[x + 2][l + y] - e[x][l + y]);
                    };
                    const s = gr.s;
                    const v0 = s(end[0][0]) + ax * s(end[0][1] - end[0][0]);
                    const v1 = s(end[1][0]) + ax * s(end[1][1] - end[1][0]);
                    const step = (v1 - v0) * s(0.25);
                    var v = v0;
                    for (0..4) |y| {
                        o[l * 4 + y][qz * 8 + z] |= @as(u16, @as(u8, @bitCast(v > s(0)))) << sh;
                        v += step;
                    }
                }
            }
        };
    }
};
/// Höhe der Inseln an einer Stelle (Achtelblöcke); teuer, deshalb mit Merkspeicher je Chunk und je Stelle
const Slot = struct { x: i32 = std.math.minInt(i32), z: i32 = 0, v: f32 = 0 };
threadlocal var chunks: [8192]Slot = @splat(.{});
threadlocal var spots: [4096]Slot = @splat(.{});
fn slot(l: []Slot, x: i32, z: i32) *Slot {
    return &l[@as(usize, @intCast((@as(u32, @bitCast(x)) *% 0x9e3779b1 +% @as(u32, @bitCast(z)) *% 0x85ebca6b) >> 7)) & (l.len - 1)];
}
/// Größe der Insel eines Chunks, 0 ohne
fn isle(s: *const Simplex, x: i32, z: i32) f32 {
    const q = slot(&chunks, x, z);
    if (q.x == x and q.z == z) return q.v;
    var v: f32 = 0;
    if (@as(i64, x) * x + @as(i64, z) * z > 4096 and s.get(@floatFromInt(x), @floatFromInt(z)) < -0.9)
        v = @rem(@abs(@as(f32, @floatFromInt(x))) * 3439.0 + @abs(@as(f32, @floatFromInt(z))) * 147.0, 13.0) + 9.0;
    q.* = .{ .x = x, .z = z, .v = v };
    return v;
}
pub fn island(s: *const Simplex, bx: i32, bz: i32) f32 {
    const sx = @divTrunc(bx, 8);
    const sz = @divTrunc(bz, 8);
    const q = slot(&spots, sx, sz);
    if (q.x == sx and q.z == sz) return q.v;
    const cx = @divTrunc(sx, 2);
    const cz = @divTrunc(sz, 2);
    const rx = @rem(sx, 2);
    const rz = @rem(sz, 2);
    const len = struct {
        fn f(x: f32, z: f32) f32 {
            return @sqrt(x * x + z * z);
        }
    }.f;
    var d: f32 = -100;
    var x: i32 = -12;
    while (x <= 12) : (x += 1) {
        var z: i32 = -12;
        while (z <= 12) : (z += 1) {
            const size = isle(s, cx + x, cz + z);
            if (size == 0) continue;
            d = @max(d, std.math.clamp(100.0 - len(@floatFromInt(rx - x * 2), @floatFromInt(rz - z * 2)) * size, -100.0, 80.0));
        }
    }
    const v = (d - 8.0) / 128.0;
    q.* = .{ .x = sx, .z = sz, .v = v };
    return v;
}
