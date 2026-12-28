//! Biome aus den sechs Klimawerten
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
const V = gr.V;
const I = gr.I;
const s = gr.s;
const R = 20001;
/// Eine Schicht: Punkte gleicher Tiefe, die den Rest des Klimaraums lückenlos füllen
const Layer = struct { d: [2]i32, off: i32, r: [5][2]i32, cell: []u16 };
pub const Table = struct {
    g: *const gr.Graph,
    layers: []Layer,
    rest: []gr.Clim,
    idx: [5][]u8, // Klimawert -> Fach
    n: [5]usize,
    box: [5][][2]i32,
    roots: [6]u16,
    const dims = [5]usize{ 0, 1, 2, 3, 5 };
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph) !*Table {
        const t = try al.create(Table);
        t.g = g;
        for ([_][]const u8{ "temperature", "vegetation", "continents", "erosion", "depth", "ridges" }, 0..) |n, i| t.roots[i] = g.root(n);
        if (g.clim.items.len == 0) { // das Ende: Biome aus der Inselhöhe
            t.layers = &.{};
            t.rest = &.{};
            t.n = @splat(0);
            return t;
        }
        var total: usize = 1;
        for (dims, 0..) |d, k| {
            var e: std.ArrayList(i32) = .empty;
            for (g.clim.items) |c| for (c.p[d]) |v| {
                const at = for (e.items, 0..) |x, i| {
                    if (x >= v) break i;
                } else e.items.len;
                if (at == e.items.len or e.items[at] != v) try e.insert(al, at, v);
            };
            // Fächer: zwischen zwei Grenzen
            t.n[k] = @max(e.items.len, 2) - 1;
            t.box[k] = try al.alloc([2]i32, t.n[k]);
            for (t.box[k], 0..) |*b, i| b.* = .{ e.items[i], e.items[@min(i + 1, e.items.len - 1)] };
            t.idx[k] = try al.alloc(u8, 2 * R);
            for (t.idx[k], 0..) |*o, i| {
                const v = @as(i32, @intCast(i)) - R;
                var f: usize = 0;
                while (f + 1 < t.n[k] and v >= t.box[k][f][1]) f += 1;
                o.* = @intCast(f);
            }
            total *= t.n[k];
        }
        var ls: std.ArrayList(Layer) = .empty;
        var rest: std.ArrayList(gr.Clim) = .empty;
        var done: std.ArrayList([3]i32) = .empty;
        outer: for (g.clim.items) |c| {
            const key = [3]i32{ c.p[4][0], c.p[4][1], c.off };
            for (done.items) |x| if (std.mem.eql(i32, &x, &key)) continue :outer;
            try done.append(al, key);
            const cell = try al.alloc(u16, total);
            @memset(cell, none);
            var rg: [5][2]i32 = @splat(.{ std.math.maxInt(i32), std.math.minInt(i32) });
            for (g.clim.items) |q| {
                if (q.p[4][0] != key[0] or q.p[4][1] != key[1] or q.off != key[2]) continue;
                t.each(q, cell);
                for (dims, 0..) |d, k| rg[k] = .{ @min(rg[k][0], q.p[d][0]), @max(rg[k][1], q.p[d][1]) };
            }
            if (ls.items.len < 8 and t.close(rg, cell)) {
                try ls.append(al, .{ .d = .{ key[0], key[1] }, .off = key[2], .r = rg, .cell = cell });
            } else for (g.clim.items) |q| {
                if (q.p[4][0] == key[0] and q.p[4][1] == key[1] and q.off == key[2]) try rest.append(al, q);
            }
        }
        t.layers = ls.items;
        t.rest = rest.items;
        if (t.rest.len > maxRest) return error.ZuVieleBiompunkte;
        return t;
    }
    const none = 65535;
    const maxRest = 16384;
    /// Fächer außerhalb des Bereichs bekommen den nächsten Wert innerhalb; falsch, wenn innen Lücken sind
    fn close(t: *const Table, rg: [5][2]i32, cell: []u16) bool {
        for (cell, 0..) |*c, i| {
            var rem = i;
            var f: [5]usize = undefined;
            var k: usize = 5;
            while (k > 0) {
                k -= 1;
                f[k] = rem % t.n[k];
                rem /= t.n[k];
                while (t.box[k][f[k]][1] <= rg[k][0] and f[k] + 1 < t.n[k]) f[k] += 1;
                while (t.box[k][f[k]][0] >= rg[k][1] and f[k] > 0) f[k] -= 1;
            }
            const v = cell[(((f[0] * t.n[1] + f[1]) * t.n[2] + f[2]) * t.n[3] + f[3]) * t.n[4] + f[4]];
            if (v == none) return false;
            c.* = v;
        }
        return true;
    }
    fn each(t: *const Table, q: gr.Clim, cell: []u16) void {
        var lo: [5]usize = undefined;
        var hi: [5]usize = undefined;
        for (dims, 0..) |d, k| {
            lo[k] = t.n[k];
            hi[k] = 0;
            for (t.box[k], 0..) |b, i| if (b[0] >= q.p[d][0] and b[1] <= q.p[d][1]) {
                lo[k] = @min(lo[k], i);
                hi[k] = i + 1;
            };
        }
        for (lo[0]..@max(hi[0], lo[0])) |a| for (lo[1]..@max(hi[1], lo[1])) |b| for (lo[2]..@max(hi[2], lo[2])) |c| for (lo[3]..@max(hi[3], lo[3])) |d| for (lo[4]..@max(hi[4], lo[4])) |e| {
            const i = (((a * t.n[1] + b) * t.n[2] + c) * t.n[3] + d) * t.n[4] + e;
            if (cell[i] == none) cell[i] = @intCast(q.biome);
        };
    }
    inline fn dist(v: i32, p: [2]i32) i32 {
        return @max(@max(v - p[1], p[0] - v), 0);
    }
    /// Biom eines Chunks im Ende, aus der Inselhöhe
    pub fn ends(t: *const Table, st: *ev.State) u8 {
        const D = @Vector(8, f64);
        const cx = st.bx >> 4;
        const cz = st.bz >> 4;
        var name: []const u8 = "minecraft:the_end";
        if (@as(i64, cx) * cx + @as(i64, cz) * cz > 4096) {
            const v = st.point(t.roots[3], .{ .x = @as(D, @splat(@floatFromInt(st.bx + 8))), .z = @as(D, @splat(@floatFromInt(st.bz + 8))) }, false)[0];
            name = if (v > 0.25) "minecraft:end_highlands" else if (v >= -0.0625) "minecraft:end_midlands" else if (v < -0.21875) "minecraft:small_end_islands" else "minecraft:end_barrens";
        }
        return for (t.g.biomes.items, 0..) |e, i| {
            if (std.mem.eql(u8, e.name, name)) break @intCast(i);
        } else unreachable;
    }
    /// Alle Viertelwürfel eines Chunks; die Kachel des Zustands muss stehen
    pub fn chunk(t: *const Table, st: *ev.State, c: *w.Col) void {
        if (t.g.clim.items.len == 0) {
            const b = t.ends(st);
            c.biome = @splat(@splat(b));
            c.one = b;
            return;
        }
        var cl: [6][16]f32 = undefined;
        for (0..6) |k| if (k != 4) {
            cl[k] = @bitCast(st.evalFlat(t.roots[k]));
        };
        const min: i32 = t.g.minY;
        c.one = -2;
        for (0..16) |x| {
            var q: [6]i32 = undefined;
            for (0..6) |k| if (k != 4) {
                q[k] = @intFromFloat(cl[k][x] * 10000);
            };
            var f: [5]usize = undefined;
            for (dims, 0..) |d, k| {
                f[k] = t.idx[k][@intCast(std.math.clamp(q[d], -R, R - 1) + R)];
            }
            const ci = (((f[0] * t.n[1] + f[1]) * t.n[2] + f[2]) * t.n[3] + f[3]) * t.n[4] + f[4];
            var base: [8]i32 = undefined; // Abstand zum Bereich der Schicht
            for (t.layers, 0..) |*l, i| {
                base[i] = l.off * l.off;
                for (dims, 0..) |d, k| {
                    const e = dist(q[d], l.r[k]);
                    base[i] += e * e;
                }
            }
            var far: [maxRest]i32 = undefined;
            for (t.rest, 0..) |*p, i| {
                var e: i32 = p.off * p.off;
                for (dims) |d| {
                    const v = dist(q[d], p.p[d]);
                    e +%= v * v;
                }
                far[i] = e;
            }
            var yb: usize = 0;
            while (yb < 96) : (yb += 8) {
                var ys: @Vector(8, f64) = .{ 0, 4, 8, 12, 16, 20, 24, 28 };
                ys += @splat(@floatFromInt(min + @as(i32, @intCast(yb)) * 4));
                const dv = t.depth(st, x, ys);
                const dq: I = @intFromFloat(dv * s(10000));
                var best: I = @splat(std.math.maxInt(i32));
                var who: I = @splat(0);
                for (t.layers, 0..) |*l, li| {
                    const e = @max(@max(dq - ispl(l.d[1]), ispl(l.d[0]) - dq), ispl(0));
                    const u = e * e + ispl(base[li]);
                    const m = u < best;
                    best = @select(i32, m, u, best);
                    who = @select(i32, m, ispl(l.cell[ci]), who);
                }
                for (t.rest, 0..) |*p, i| {
                    const e = @max(@max(dq - ispl(p.p[4][1]), ispl(p.p[4][0]) - dq), ispl(0));
                    const u = e * e + ispl(far[i]);
                    const m = u < best;
                    best = @select(i32, m, u, best);
                    who = @select(i32, m, ispl(p.biome), who);
                }
                const o: [8]i32 = who;
                for (0..8) |i| {
                    c.biome[yb + i][x] = @intCast(o[i]);
                    if (c.one == -2) c.one = o[i];
                    if (c.one != o[i]) c.one = -1;
                }
            }
        }
    }
    /// Biom der 16 Säulen der Kachel an der Oberfläche
    pub fn surface(t: *const Table, st: *ev.State, ys: *const [16]i16, out: *[16]u8) void {
        const I16 = @Vector(16, i32);
        const F16 = @Vector(16, f32);
        var q: [5][16]i32 = undefined;
        for (dims, 0..) |d, k| q[k] = @as(I16, @intFromFloat(@as(F16, @bitCast(st.evalFlat(t.roots[d]))) * @as(F16, @splat(10000))));
        var ci: [16]usize = @splat(0);
        for (0..5) |k| for (&ci, q[k]) |*c, v| {
            c.* = c.* * t.n[k] + t.idx[k][@intCast(std.math.clamp(v, -R, R - 1) + R)];
        };
        const zero: I16 = @splat(0);
        var dep: [2]V = undefined;
        for (0..2) |h| dep[h] = st.point(t.roots[4], .{ .x = st.cols(h).x, .y = blk: {
            const y: @Vector(8, i16) = ys[h * 8 ..][0..8].*;
            break :blk @floatFromInt(y & @as(@Vector(8, i16), @splat(-4)));
        }, .z = st.cols(h).z, .h = h }, false);
        const dq: I16 = @intFromFloat(@as(F16, @bitCast(dep)) * @as(F16, @splat(10000)));
        var best: I16 = @splat(std.math.maxInt(i32));
        var who: I16 = @splat(0);
        for (t.layers) |*l| {
            var e = @max(@max(dq - @as(I16, @splat(l.d[1])), @as(I16, @splat(l.d[0])) - dq), zero);
            var u = e * e + @as(I16, @splat(l.off * l.off));
            for (0..5) |k| {
                const v: I16 = q[k];
                e = @max(@max(v - @as(I16, @splat(l.r[k][1])), @as(I16, @splat(l.r[k][0])) - v), zero);
                u += e * e;
            }
            const m = u < best;
            if (!@reduce(.Or, m)) continue;
            var c: [16]i32 = undefined;
            for (&c, ci) |*o, i| o.* = l.cell[i];
            best = @select(i32, m, u, best);
            who = @select(i32, m, @as(I16, c), who);
        }
        for (t.rest) |*p| {
            var e = @max(@max(dq - @as(I16, @splat(p.p[4][1])), @as(I16, @splat(p.p[4][0])) - dq), zero);
            var u = e * e + @as(I16, @splat(p.off * p.off));
            if (!@reduce(.Or, u < best)) continue;
            for (dims, 0..) |d, k| {
                const v: I16 = q[k];
                e = @max(@max(v - @as(I16, @splat(p.p[d][1])), @as(I16, @splat(p.p[d][0])) - v), zero);
                u += e * e;
            }
            const m = u < best;
            best = @select(i32, m, u, best);
            who = @select(i32, m, @as(I16, @splat(p.biome)), who);
        }
        const o: [16]i32 = who;
        for (out, o) |*r, v| r.* = @intCast(v);
    }
    /// Kleinster Abstand eines Bioms an einer Stelle (nur zur Prüfung)
    pub fn fit(t: *const Table, st: *ev.State, x: usize, y: i32, b: i32) i32 {
        var q: [6]i32 = undefined;
        for (0..6) |k| if (k != 4) {
            const v: [16]f32 = @bitCast(st.evalFlat(t.roots[k]));
            q[k] = @intFromFloat(v[x] * 10000);
        };
        const d: [8]f32 = t.depth(st, x, @splat(@floatFromInt(y)));
        q[4] = @intFromFloat(d[0] * 10000);
        var best: i32 = std.math.maxInt(i32);
        for (t.g.clim.items) |*p| if (p.biome == b) {
            var e: i32 = p.off * p.off;
            for (0..6) |k| e += dist(q[k], p.p[k]) * dist(q[k], p.p[k]);
            best = @min(best, e);
        };
        return best;
    }
    inline fn ispl(v: i32) I {
        return @splat(v);
    }
    /// Tiefe einer Säule über y
    fn depth(t: *const Table, st: *ev.State, x: usize, ys: @Vector(8, f64)) V {
        const n = &t.g.nodes.items[t.roots[4]];
        const N = t.g.nodes.items;
        // üblicher Fall: Verlauf plus flacher Wert
        if (n.op == .add and N[n.a].op == .grad and N[n.b].flat) {
            const f: [16]f32 = @bitCast(st.evalFlat(n.b));
            return st.point(n.a, .{ .x = @splat(0), .y = ys, .z = @splat(0) }, false) + s(f[x]);
        }
        return st.point(t.roots[4], .{ .x = @splat(@floatFromInt(st.bx + @as(i32, @intCast(x % 4)) * 4)), .y = ys, .z = @splat(@floatFromInt(st.bz + @as(i32, @intCast(x / 4)) * 4)) }, false);
    }
};
