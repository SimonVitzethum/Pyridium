//! Höhlen- und Schluchtenschnitzer: je Quellchunk einmal würfeln, Ellipsoide merken
const std = @import("std");
const gr = @import("graph.zig");
const w = @import("world.zig");
const ev = @import("eval.zig");
const aq = @import("aquifer.zig");
const sf = @import("surface.zig");
const pv = @import("provider.zig");
const Legacy = @import("simplex.zig").Legacy;
const J = std.json.Value;
pub const Mask = [384][16]u16;
/// Eine Kugel oder der Kopf eines Gangs; `end` ist der erste Eintrag nach dem Gang samt Abzweigen
pub const Blob = struct { x: f64, y: f64, z: f64, hr: f64, vr: f64, low: f64, far: f64, end: u32, wide: ?[*]const f32 };
pub const List = []const Blob;
const Cave = struct { p: f32, y: pv.Height, n: pv.Int, thick: pv.Float, weird: bool, room: pv.Float, hm: pv.Float, vm: pv.Float, start: pv.Float, floor: pv.Float };
const Canyon = struct { p: f32, y: pv.Height, rot: pv.Float, dist: pv.Float, thick: pv.Float, smooth: i32, hf: pv.Float, def: f32, mid: f32, ys: pv.Float };
const Carver = union(enum) { cave: Cave, canyon: Canyon };
var SIN: [65536]f32 = undefined;
pub fn sin(i: f64) f32 {
    return SIN[@intCast(@as(i64, @intFromFloat(i * 10430.378350470453)) & 65535)];
}
pub fn cos(i: f64) f32 {
    return SIN[@intCast(@as(i64, @intFromFloat(i * 10430.378350470453 + 16384.0)) & 65535)];
}
const Mem = @import("vault.zig").allocator;
/// Speicher der Gänge einer Säule zurückgeben
pub fn release(c: *w.Col) void {
    var last: ?[*]const f32 = null;
    for (c.caves) |*b| if (b.wide) |p| {
        if (p != last) Mem.free(p[0..384]);
        last = p;
    };
    if (c.caves.len > 0) Mem.free(c.caves);
    c.caves = &.{};
}
threadlocal var scratch: std.ArrayList(Blob) = .empty;
const PI: f32 = @floatCast(std.math.pi);
pub const Carvers = struct {
    all: []Carver,
    by: [][]const u8, // je Biom die Nummern
    same: ?[]const u8, // alle Biome der Welt gleich: Biom unnötig
    grass: [2]u16,
    dirt: u16,
    easy: [6]u16, // häufige, sicher schnitzbare Blöcke

    pub fn init(al: std.mem.Allocator, g: *const gr.Graph, js: J) !Carvers {
        for (&SIN, 0..) |*v, i| v.* = @floatCast(@sin(@as(f64, @floatFromInt(i)) / 10430.378350470453));
        var c = Carvers{ .all = undefined, .by = undefined, .same = null, .grass = .{ g.named("minecraft:grass_block"), g.named("minecraft:mycelium") }, .dirt = g.named("minecraft:dirt"), .easy = .{ 0, g.stone, g.water, g.lava, g.named("minecraft:deepslate"), g.named("minecraft:dirt") } };
        for (c.easy) |e| if (g.flags[e].uncarvable) return error.Schnitzbar;
        const map = js.object.get("carver").?.object;
        c.all = try al.alloc(Carver, map.count());
        for (map.values(), c.all) |v, *o| {
            const t = v.object;
            const ty = t.get("type").?.string;
            const p: f32 = pv.num(t.get("probability").?);
            if (std.mem.eql(u8, ty, "minecraft:cave")) {
                o.* = .{ .cave = .{ .p = p, .y = try .read(t.get("y").?), .n = try .read(al, t.get("count").?), .thick = try .read(t.get("thickness").?), .weird = if (t.get("weird_thickness_bias")) |b| b.bool else false, .room = try .read(t.get("room_vertical_radius_multiplier").?), .hm = try .read(t.get("horizontal_radius_multiplier").?), .vm = try .read(t.get("vertical_radius_multiplier").?), .start = if (t.get("start_vertical_radius_multiplier")) |b| try .read(b) else .{ .t = .konst, .a = 1 }, .floor = try .read(t.get("floor_level").?) } };
            } else if (std.mem.eql(u8, ty, "minecraft:canyon")) {
                const s = t.get("shape").?.object;
                o.* = .{ .canyon = .{ .p = p, .y = try .read(t.get("y").?), .rot = try .read(t.get("vertical_rotation").?), .dist = try .read(s.get("distance_factor").?), .thick = try .read(s.get("thickness").?), .smooth = @intCast(s.get("width_smoothness").?.integer), .hf = try .read(s.get("horizontal_radius_factor").?), .def = pv.num(s.get("vertical_radius_default_factor").?), .mid = pv.num(s.get("vertical_radius_center_factor").?), .ys = try .read(s.get("y_scale").?) } };
            } else return error.Schnitzer;
        }
        c.by = try al.alloc([]const u8, g.biomes.items.len);
        for (c.by, g.biomes.items) |*o, b| {
            o.* = &.{};
            const e = js.object.get("biome").?.object.get(b.name) orelse continue;
            const l = e.object.get("carvers") orelse continue;
            const n = if (l == .array) l.array.items.len else 1;
            const q = try al.alloc(u8, n);
            for (q, 0..) |*x, i| x.* = @intCast(map.getIndex(if (l == .array) l.array.items[i].string else l.string) orelse return error.Schnitzer);
            o.* = q;
        }
        c.same = if (g.clim.items.len == 0) &.{} else c.by[g.clim.items[0].biome];
        for (g.clim.items) |p| if (!std.mem.eql(u8, c.by[p.biome], c.same.?)) {
            c.same = null;
            break;
        };
        return c;
    }
    const Out = struct {
        al: std.mem.Allocator,
        l: std.ArrayList(Blob) = .empty,
        g: *const gr.Graph,
        fn add(o: *Out, b: Blob) void {
            o.l.append(o.al, b) catch @panic("Speicher");
        }
    };
    pub fn source(c: *const Carvers, a: *w.Area, st: *ev.State, col: *w.Col, cx: i32, cz: i32) void {
        col.caves = &.{};
        const l = c.same orelse c.by[a.biomes(st, cx, cz).biome[@intCast(std.math.clamp(-@divFloor(a.g.minY, 4), 0, 95))][0]];
        var o = Out{ .al = @import("vault.zig").allocator, .g = a.g, .l = scratch };
        o.l.clearRetainingCapacity();
        defer scratch = o.l;
        for (l, 0..) |id, i| {
            const seed: i64 = @bitCast(a.g.seed +% i);
            var r = Legacy.init(seed);
            const sx = r.long();
            const sz = r.long();
            r = Legacy.init((@as(i64, cx) *% sx) ^ (@as(i64, cz) *% sz) ^ seed);
            switch (c.all[id]) {
                .cave => |*q| if (r.float() <= q.p) cave(a, q, &r, &o, cx, cz),
                .canyon => |*q| if (r.float() <= q.p) canyon(a, q, &r, &o, cx, cz),
            }
        }
        if (o.l.items.len > 0) col.caves = Mem.dupe(Blob, o.l.items) catch @panic("Speicher");
    }
    fn cave(a: *w.Area, q: *const Cave, r: *Legacy, o: *Out, cx: i32, cz: i32) void {
        const n = q.n.get(r);
        var i: i32 = 0;
        while (i < n) : (i += 1) {
            const x: f64 = @floatFromInt(cx * 16 + r.int(16));
            const y: f64 = @floatFromInt(q.y.get(r, a.g));
            const z: f64 = @floatFromInt(cz * 16 + r.int(16));
            const hm: f64 = q.hm.get(r);
            const vm: f64 = q.vm.get(r);
            const sv: f64 = q.start.get(r);
            const low: f64 = q.floor.get(r);
            var tunnels: i32 = 1;
            if (r.int(4) == 0) {
                const ys: f64 = q.room.get(r);
                const th = 1.0 + r.float() * 6.0;
                const hr = 1.5 + @as(f64, sin(@as(f32, @floatCast(std.math.pi / 2.0))) * th);
                const k = head(o);
                o.add(.{ .x = x + 1.0, .y = y, .z = z, .hr = hr, .vr = hr * ys, .low = low, .far = std.math.inf(f64), .end = 0, .wide = null });
                close(o, k);
                tunnels += r.int(4);
            }
            var j: i32 = 0;
            while (j < tunnels) : (j += 1) {
                const h = r.float() * @as(f32, @floatCast(std.math.pi * 2.0));
                const v = (r.float() - 0.5) / 4.0;
                var th = q.thick.get(r);
                if (q.weird and r.int(10) == 0) th *= r.float() * r.float() * 3.0 + 1.0;
                const d = 112 - r.int(112 / 4);
                tunnel(o, r.long(), .{ x, y, z }, hm, vm, th, h, v, 0, d, sv, low);
            }
        }
    }
    fn head(o: *Out) usize {
        o.add(.{ .x = 0, .y = 0, .z = 0, .hr = -1, .vr = 0, .low = 0, .far = 0, .end = 0, .wide = null });
        return o.l.items.len - 1;
    }
    /// Kopf bekommt den Umkreis des ganzen Gangs
    fn close(o: *Out, k: usize) void {
        const l = o.l.items;
        const e: u32 = @intCast(l.len);
        var b = [6]f64{ 1e9, -1e9, 1e9, -1e9, 1e9, -1e9 };
        var i = k + 1;
        while (i < l.len) : (i += 1) {
            const q = &l[i];
            if (q.end == 0) q.end = e;
            if (q.hr < 0) continue;
            b = .{ @min(b[0], q.x - q.hr), @max(b[1], q.x + q.hr), @min(b[2], q.z - q.hr), @max(b[3], q.z + q.hr), @min(b[4], q.y - q.vr), @max(b[5], q.y + q.vr) };
        }
        l[k] = .{ .x = b[0], .y = b[1], .z = b[2], .vr = b[3], .low = b[4], .far = b[5], .hr = -1, .end = e, .wide = null };
    }
    fn reach(rest: i32, th: f32) f64 {
        const rr: f64 = th + 2.0 + 16.0;
        const m: f64 = @floatFromInt(rest);
        // dx²+dz² - rest² <= rr²; rest² ist ganz, die Summe bleibt genau genug
        return rr * rr + m * m;
    }
    fn tunnel(o: *Out, seed: i64, p: [3]f64, hm: f64, vm: f64, th: f32, h0: f32, v0: f32, step: i32, dist: i32, ys: f64, low: f64) void {
        const k = head(o);
        defer close(o, k);
        var r = Legacy.init(seed);
        const split = r.int(@divTrunc(dist, 2)) + @divTrunc(dist, 4);
        const steep = r.int(6) == 0;
        var x = p[0];
        var y = p[1];
        var z = p[2];
        var h = h0;
        var v = v0;
        var yr: f32 = 0;
        var xr: f32 = 0;
        var i = step;
        while (i < dist) : (i += 1) {
            const hr = 1.5 + @as(f64, sin(PI * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dist))) * th);
            const vr = hr * ys;
            const cx = cos(v);
            x += @as(f64, cos(h) * cx);
            y += @as(f64, sin(v));
            z += @as(f64, sin(h) * cx);
            v *= if (steep) 0.92 else 0.7;
            v += xr * 0.1;
            h += yr * 0.1;
            xr *= 0.9;
            yr *= 0.75;
            xr += (r.float() - r.float()) * r.float() * 2.0;
            yr += (r.float() - r.float()) * r.float() * 4.0;
            if (i == split and th > 1.0) {
                const s1 = r.long();
                const t1 = r.float() * 0.5 + 0.5;
                const half: f32 = @floatCast(std.math.pi / 2.0);
                tunnel(o, s1, .{ x, y, z }, hm, vm, t1, h - half, v / 3.0, i, dist, 1.0, low);
                const s2 = r.long();
                const t2 = r.float() * 0.5 + 0.5;
                tunnel(o, s2, .{ x, y, z }, hm, vm, t2, h + half, v / 3.0, i, dist, 1.0, low);
                return;
            }
            if (r.int(4) != 0) o.add(.{ .x = x, .y = y, .z = z, .hr = hr * hm, .vr = vr * vm, .low = low, .far = reach(dist - i, th), .end = 0, .wide = null });
        }
    }
    fn canyon(a: *w.Area, q: *const Canyon, r: *Legacy, o: *Out, cx: i32, cz: i32) void {
        var x: f64 = @floatFromInt(cx * 16 + r.int(16));
        var y: f64 = @floatFromInt(q.y.get(r, a.g));
        var z: f64 = @floatFromInt(cz * 16 + r.int(16));
        var h = r.float() * @as(f32, @floatCast(std.math.pi * 2.0));
        var v = q.rot.get(r);
        const ys: f64 = q.ys.get(r);
        const th = q.thick.get(r);
        const dist: i32 = @intFromFloat(@as(f32, 112) * q.dist.get(r));
        var n = Legacy.init(r.long());
        const wide = Mem.alloc(f32, 384) catch @panic("Speicher");
        var f: f32 = 1;
        for (wide, 0..) |*e, i| {
            if (i == 0 or n.int(q.smooth) == 0) f = 1.0 + n.float() * n.float();
            e.* = f * f;
        }
        const k = head(o);
        defer close(o, k);
        var yr: f32 = 0;
        var xr: f32 = 0;
        var i: i32 = 0;
        while (i < dist) : (i += 1) {
            const fi: f32 = @floatFromInt(i);
            const fd: f32 = @floatFromInt(dist);
            var hr = 1.5 + @as(f64, sin(fi * PI / fd) * th);
            var vr = hr * ys;
            hr *= q.hf.get(&n);
            const m = 1.0 - @abs(0.5 - fi / fd) * 2.0;
            vr = @as(f64, q.def + q.mid * m) * vr * (n.float() * (1.0 - 0.75) + 0.75);
            const c = cos(v);
            const s = sin(v);
            x += @as(f64, cos(h) * c);
            y += @as(f64, s);
            z += @as(f64, sin(h) * c);
            v *= 0.7;
            v += xr * 0.05;
            h += yr * 0.05;
            xr *= 0.8;
            yr *= 0.5;
            xr += (n.float() - n.float()) * n.float() * 2.0;
            yr += (n.float() - n.float()) * n.float() * 4.0;
            if (n.int(4) != 0) o.add(.{ .x = x, .y = y, .z = z, .hr = hr, .vr = vr, .low = -1e9, .far = reach(dist - i, th), .end = 0, .wide = wide.ptr });
        }
    }
    /// Alle Höhlen in einen Chunk schneiden
    pub fn chunk(c: *const Carvers, reg: *w.Region, su: *sf.Surf, m: *Mask, ix: usize, iz: usize, b: *aq.Blocks) void {
        const a = reg.a;
        const g = a.g;
        const cx = reg.cx + @as(i32, @intCast(ix));
        const cz = reg.cz + @as(i32, @intCast(iz));
        const mx: f64 = @floatFromInt(cx * 16 + 8);
        const mz: f64 = @floatFromInt(cz * 16 + 8);
        var lo: usize = 384;
        var hi: usize = 0;
        if (!reg.tunnelsOk) {
            reg.tunnelsOk = true;
            reg.tunnels.clearRetainingCapacity();
            const x0: f64 = @floatFromInt(reg.cx * 16 - 1);
            const z0: f64 = @floatFromInt(reg.cz * 16 - 1);
            const e = 16.0 * w.N + 2.0;
            for (0..w.N + 16) |dx| for (0..w.N + 16) |dz| {
                const l = a.caves(&reg.st, reg.cx + @as(i32, @intCast(dx)) - 8, reg.cz + @as(i32, @intCast(dz)) - 8).caves;
                var i: usize = 0;
                while (i < l.len) {
                    // oberste Köpfe; Abzweige liegen darin
                    const q = &l[i];
                    if (q.x < x0 + e and q.y > x0 and q.z < z0 + e and q.vr > z0) reg.tunnels.append(@import("vault.zig").allocator, l[i..q.end]) catch @panic("Speicher");
                    i = q.end;
                }
            };
        }
        for (reg.tunnels.items) |l| {
            const base = l[0].end - l.len; // Nummer des ersten Eintrags in seiner Liste
            const h = &l[0];
            if (h.x > mx + 9 or h.y < mx - 9 or h.z > mz + 9 or h.vr < mz - 9) continue;
            var i: usize = 1;
            while (i < l.len) {
                const q = &l[i];
                if (q.hr < 0) {
                    i = if (q.x > mx + 9 or q.y < mx - 9 or q.z > mz + 9 or q.vr < mz - 9) q.end - base else i + 1;
                    continue;
                }
                const ddx = q.x - mx;
                const ddz = q.z - mz;
                if (ddx * ddx + ddz * ddz > q.far) {
                    i = q.end - base;
                    continue;
                }
                i += 1;
                if (@abs(ddx) > 9 + q.hr or @abs(ddz) > 9 + q.hr) continue;
                ball(g, q, cx * 16, cz * 16, m, &lo, &hi);
            }
        }
        if (lo > hi) return;
        const Row = aq.Row;
        var green: [384][16]u16 = undefined;
        var any = false;
        var run: [16]u16 = @splat(0);
        var y = hi + 1;
        while (y > lo) {
            y -= 1;
            if (@reduce(.Or, @as(@Vector(16, u16), m[y])) == 0) {
                run = @splat(0);
                if (any) green[y] = @splat(0);
                continue;
            }
            for (0..16) |z| {
                var k = m[y][z];
                if (k == 0) {
                    run[z] = 0;
                    if (any) green[y][z] = 0;
                    continue;
                }
                const v = b[y][z];
                var ok: u16 = 0;
                inline for (0..6) |e| ok |= @bitCast(v == @as(Row, @splat(c.easy[e])));
                var rest = k & ~ok;
                const vv: [16]u16 = v;
                while (rest != 0) : (rest &= rest - 1) {
                    const x: usize = @ctz(rest);
                    if (g.flags[vv[x]].uncarvable) k &= ~(@as(u16, 1) << @intCast(x));
                }
                const gm = k & ~ok & (@as(u16, @bitCast(v == @as(Row, @splat(c.grass[0])))) | @as(u16, @bitCast(v == @as(Row, @splat(c.grass[1])))));
                run[z] = (run[z] & m[y][z]) | gm;
                if (run[z] != 0 and !any) {
                    any = true;
                    for (y..hi + 1) |q| green[q] = @splat(0);
                    for (0..z) |q| green[y][q] = run[q];
                }
                if (any) green[y][z] = run[z];
                m[y][z] = k;
            }
        }
        for (m[lo .. hi + 1]) |*k| k.* = ~@as(@Vector(16, u16), k.*);
        reg.wet[iz][ix].open(a, cx, cz, m, b, lo, hi + 1);
        if (any) {
            y = hi + 1;
            while (y > @max(lo, 1)) {
                y -= 1;
                for (0..16) |z| {
                    var k = green[y][z] & ~m[y][z];
                    if (k == 0) continue;
                    k &= @bitCast(b[y - 1][z] == @as(Row, @splat(c.dirt)));
                    while (k != 0) : (k &= k - 1) {
                        const x: usize = @ctz(k);
                        const up: *[16]u16 = @ptrCast(&b[y][z]);
                        if (su.exposed(x, z, g.minY + @as(i32, @intCast(y)) - 1, g.flags[up[x]].fluid)) |n| {
                            const dn: *[16]u16 = @ptrCast(&b[y - 1][z]);
                            dn[x] = n;
                        }
                    }
                }
            }
        }
        for (lo..hi + 1) |i| m[i] = @splat(0);
    }
    fn ball(g: *const gr.Graph, q: *const Blob, bx: i32, bz: i32, m: *Mask, lo: *usize, hi: *usize) void {
        const f = struct {
            fn f(v: f64) i32 {
                return @intFromFloat(@floor(v));
            }
        }.f;
        const x0 = @max(f(q.x - q.hr) - bx - 1, 0);
        const x1 = @min(f(q.x + q.hr) - bx, 15);
        const z0 = @max(f(q.z - q.hr) - bz - 1, 0);
        const z1 = @min(f(q.z + q.hr) - bz, 15);
        const y0 = @max(f(q.y - q.vr) - 1, g.minY + 1) + 1;
        const y1 = @min(f(q.y + q.vr) + 1, g.minY + g.height - 8);
        if (x0 > x1 or z0 > z1 or y0 > y1) return;
        const span = @as(u16, @truncate((@as(u32, 2) << @intCast(x1)) - (@as(u32, 1) << @intCast(x0))));
        const D = @Vector(8, f64);
        var xx: [2]D = undefined;
        for (&xx, 0..) |*v, i| {
            const p = D{ 0, 1, 2, 3, 4, 5, 6, 7 } + @as(D, @splat(@floatFromInt(bx + @as(i32, @intCast(i)) * 8)));
            const d = (p + @as(D, @splat(0.5)) - @as(D, @splat(q.x))) / @as(D, @splat(q.hr));
            v.* = d * d;
        }
        const one: D = @splat(1);
        var used = false;
        var z = z0;
        while (z <= z1) : (z += 1) {
            const zd = (@as(f64, @floatFromInt(bz + z)) + 0.5 - q.z) / q.hr;
            const zz: D = @splat(zd * zd);
            const flat = span & (@as(u16, @as(u8, @bitCast(xx[0] + zz < one))) | @as(u16, @as(u8, @bitCast(xx[1] + zz < one))) << 8);
            if (flat == 0) continue;
            used = true;
            var y = y0;
            while (y <= y1) : (y += 1) {
                const yd = (@as(f64, @floatFromInt(y)) - 0.5 - q.y) / q.vr;
                const i: usize = @intCast(y - g.minY);
                var r: u16 = 0;
                if (q.wide) |wd| {
                    const k: D = @splat(@as(f64, wd[i - 1]));
                    const yy: D = @splat(yd * yd / 6.0);
                    inline for (0..2) |h| r |= @as(u16, @as(u8, @bitCast((xx[h] + zz) * k + yy < one))) << (h * 8);
                } else {
                    if (yd <= q.low) continue;
                    const yy: D = @splat(yd * yd);
                    inline for (0..2) |h| r |= @as(u16, @as(u8, @bitCast(xx[h] + yy + zz < one))) << (h * 8);
                }
                m[i][@intCast(z)] |= r & flat;
            }
        }
        if (!used) return;
        lo.* = @min(lo.*, @as(usize, @intCast(y0 - g.minY)));
        hi.* = @max(hi.*, @as(usize, @intCast(y1 - g.minY)));
    }
};
