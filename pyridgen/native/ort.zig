//! Bauwerke: wo sie stehen, wie sie zusammengesetzt sind und wie sie in die Chunks kommen
const std = @import("std");
const gr = @import("graph.zig");
const dt = @import("data.zig");
const pv = @import("provider.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const bau = @import("bau.zig");
const auf = @import("aufnahme.zig");
const Ground = @import("grund.zig").Ground;
const Legacy = @import("simplex.zig").Legacy;
const J = dt.J;
const P = dt.P;
const Box = bau.Box;
const V = vw.View;
const pi = std.math.pi;
pub const Elem = struct {
    kind: enum { empty, single, legacy, feature, list },
    t: *const bau.Template = undefined,
    parts: []const *const Elem = &.{},
    procs: []const bau.Proc = &.{},
    rigid: bool = true,
    dry: ?bool = null,
    feat: *const ft.Placed = undefined,
    turn: [4][]const Live = @splat(&.{}), // Anschlüsse je Drehung am Ursprung
    size: [4]Box = undefined,
    flat: bool = true, // alle Anschlüsse gleichrangig
    fn box(e: *const Elem, at: P, rot: u8) Box {
        switch (e.kind) {
            .single, .legacy => return e.t.box(at, rot, bau.O, 0),
            .list => {
                var b: ?Box = null;
                for (e.parts) |p| if (p.kind != .empty) {
                    const c = p.box(at, rot);
                    b = if (b) |x| x.join(c) else c;
                };
                return b.?;
            },
            else => return .{ .a = at, .b = at },
        }
    }
    fn jigs(e: *const Elem) []const bau.Jig {
        return switch (e.kind) {
            .single, .legacy => e.t.jig,
            .list => e.parts[0].jigs(),
            .feature => &.{.{ .name = ANY, .target = ANY - 1, .pool = "minecraft:empty", .roll = true, .place = 0, .select = 0, .last = null, .front = 0, .top = 3, .at = bau.O }},
            .empty => &.{},
        };
    }
};
const ANY = std.math.maxInt(u32);
const Live = struct { at: P, front: u8, top: u8, j: *const bau.Jig };
pub const Pool = struct { e: []const *const Elem = &.{}, fall: ?*Pool = null, high: i32 = 0, none: bool = false };
const Alias = union(enum) {
    direct: [2][]const u8,
    random: struct { a: []const u8, w: []const i32, t: []const []const u8 },
    group: struct { w: []const i32, g: []const []const Alias },
};
pub const Jigs = struct { pool: []const u8, anchor: ?u32, depth: i32, high: pv.Height, hack: bool, map: ?u8, far: [2]i32, alias: []const Alias, pad: ?[2]i32, dry: bool };
pub const Adapt = enum { none, bury, beard_thin, beard_box, encapsulate };
pub const Struct = struct { name: []const u8, step: u8, idx: i32, bio: u128, adapt: Adapt, how: union(enum) { jig: Jigs, rec: *const auf.Kind, none } };
const Reduce = enum { default, legacy_type_1, legacy_type_2, legacy_type_3 };
pub const Set = struct {
    name: []const u8,
    gap: i32 = 1,
    sep: i32 = 0,
    salt: i32,
    tri: bool = false,
    p: f32 = 1,
    red: Reduce = .default,
    not: ?struct { s: []const u8, n: i32 } = null,
    rings: ?struct { bio: u128, list: []Ring } = null,
    e: []const struct { s: *const Struct, w: i32 },
    time: u64 = 0,
};
const Ring = struct { x: i32, z: i32, r: Legacy, ok: std.atomic.Value(u8) = .init(0), cx: i32 = 0, cz: i32 = 0 };
pub const Piece = struct { e: *const Elem, at: P, rot: u8, box: Box, ground: i32 };
pub const Junc = struct { p: u16, x: i32, y: i32, z: i32 };
pub const Start = struct {
    s: *const Struct,
    x: i32,
    z: i32,
    box: Box, // alles, mit Rand für die Geländeanpassung
    ref: P = bau.O,
    pieces: []const Piece = &.{},
    junc: []const Junc = &.{},
    rec: ?auf.Placed = null,
    used: std.atomic.Value(u32) = .init(0), // zuletzt von einer Kachel gebraucht
    ar: std.heap.ArenaAllocator.State = .{},
};
/// Startwerte
pub fn salted(seed: i64, x: i32, z: i32, b: i32) Legacy {
    return .init(@as(i64, x) *% 341873128712 +% @as(i64, z) *% 132897987541 +% seed +% b);
}
pub fn large(seed: i64, x: i32, z: i32) Legacy {
    var r = Legacy.init(seed);
    const a = r.long();
    const b = r.long();
    return .init(@as(i64, x) *% a ^ @as(i64, z) *% b ^ seed);
}
pub fn shuffle(comptime T: type, l: []T, r: *Legacy) void {
    var i = l.len;
    while (i > 1) : (i -= 1) std.mem.swap(T, &l[i - 1], &l[@intCast(r.int(@intCast(i)))]);
}
fn weighted(w: []const i32, r: *Legacy) usize {
    var n: i32 = 0;
    for (w) |x| n += x;
    var k = r.int(n);
    for (w, 0..) |x, i| {
        k -= x;
        if (k < 0) return i;
    }
    unreachable;
}
const Slot = struct { ok: std.atomic.Value(u8) = .init(0), seen: std.atomic.Value(u32), s: ?*const Start = null };
const Shard = struct { lock: std.atomic.Value(u8) = .init(0), m: std.AutoHashMapUnmanaged(u64, *Slot) = .empty };
pub const World = struct {
    al: std.mem.Allocator,
    lib: *bau.Lib,
    l: *ft.Loader,
    g: *const gr.Graph,
    seed: i64,
    structs: []*Struct = &.{},
    sets: []Set = &.{},
    pools: std.StringHashMapUnmanaged(*Pool) = .empty,
    shards: [64]Shard = @splat(.{}),
    miss: std.StringHashMapUnmanaged(void) = .empty,
    pub fn init(l: *ft.Loader, seed: i64, recs: ?*const auf.Lib) !*World {
        const al = l.al;
        const q = try al.create(World);
        q.* = .{ .al = al, .lib = l.lib, .l = l, .g = l.d.g, .seed = seed };
        const js = l.lib.js.object;
        // Nummer je Schritt in der Reihenfolge der Namen
        const all = js.get("worldgen/structure").?.object;
        const names = try al.dupe([]const u8, all.keys());
        std.mem.sort([]const u8, names, {}, struct {
            fn f(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.f);
        var cnt: [16]i32 = @splat(0);
        const ss = try al.alloc(*Struct, names.len);
        for (ss, names) |*o, n| {
            const v = all.get(n).?;
            const e = v.object;
            const step: u8 = for ([_][]const u8{ "raw_generation", "lakes", "local_modifications", "underground_structures", "surface_structures", "strongholds", "underground_ores", "underground_decoration", "fluid_springs", "vegetal_decoration", "top_layer_modification" }, 0..) |x, i| {
                if (std.mem.eql(u8, x, e.get("step").?.string)) break @intCast(i);
            } else return error.Schritt;
            o.* = try al.create(Struct);
            o.*.* = .{ .name = n, .step = step, .idx = cnt[step], .bio = try q.biomes(e.get("biomes").?), .adapt = if (e.get("terrain_adaptation")) |a| std.meta.stringToEnum(Adapt, a.string) orelse return error.Anpassung else .none, .how = .none };
            cnt[step] += 1;
            if (o.*.bio == 0) continue; // andere Welt
            if (std.mem.eql(u8, dt.short(e.get("type").?.string), "jigsaw")) o.*.how = .{ .jig = try q.jigsaw(e) } else if (recs) |r| {
                if (try r.kind(q, n, e)) |k| o.*.how = .{ .rec = k };
            }
        }
        q.structs = ss;
        var sets: std.ArrayList(Set) = .empty;
        var it = js.get("worldgen/structure_set").?.object.iterator();
        while (it.next()) |kv| {
            const o = kv.value_ptr.object;
            const p = o.get("placement").?.object;
            const list = o.get("structures").?.array.items;
            const e = try al.alloc(@typeInfo(@FieldType(Set, "e")).pointer.child, list.len);
            var use = false;
            for (e, list) |*x, y| {
                const n = y.object.get("structure").?.string;
                x.* = .{ .w = @intCast(y.object.get("weight").?.integer), .s = for (ss) |s| {
                    if (std.mem.eql(u8, s.name, n)) break s;
                } else return error.Name };
                if (x.s.bio != 0 and x.s.how != .none) use = true;
            }
            if (!use) continue;
            var s = Set{ .name = kv.key_ptr.*, .salt = @intCast(p.get("salt").?.integer), .e = e };
            if (std.mem.eql(u8, dt.short(p.get("type").?.string), "concentric_rings")) {
                try q.ring(&s, p);
            } else {
                s.gap = @intCast(p.get("spacing").?.integer);
                s.sep = @intCast(p.get("separation").?.integer);
                if (p.get("spread_type")) |x| s.tri = std.mem.eql(u8, x.string, "triangular");
                if (p.get("frequency")) |x| s.p = pv.num(x);
                if (p.get("frequency_reduction_method")) |x| s.red = std.meta.stringToEnum(Reduce, x.string).?;
                if (p.get("exclusion_zone")) |x| s.not = .{ .s = x.object.get("other_set").?.string, .n = @intCast(x.object.get("chunk_count").?.integer) };
            }
            try sets.append(al, s);
        }
        q.sets = sets.items;
        return q;
    }
    pub fn biomes(q: *World, v: J) !u128 {
        var m: u128 = 0;
        if (v == .array) {
            for (v.array.items) |x| m |= try q.biomes(x);
            return m;
        }
        if (v.string[0] == '#') {
            const t = q.lib.js.object.get("tags/worldgen/biome").?.object.get(v.string[1..]) orelse return error.Biomliste;
            return q.biomes(if (t == .array) t else t.object.get("values").?);
        }
        if (q.l.d.biome(v.string)) |i| m = @as(u128, 1) << i;
        return m;
    }
    fn ring(q: *World, s: *Set, p: std.json.ObjectMap) !void {
        const n: usize = @intCast(p.get("count").?.integer);
        const d: i32 = @intCast(p.get("distance").?.integer);
        var spread: i32 = @intCast(p.get("spread").?.integer);
        const l = try q.al.alloc(Ring, n);
        var r = Legacy.init(q.seed);
        var a = r.double() * pi * 2.0;
        var in: i32 = 0;
        var c: i32 = 0;
        for (l, 0..) |*o, i| {
            const f = @as(f64, @floatFromInt(4 * d + d * c * 6)) + (r.double() - 0.5) * (@as(f64, @floatFromInt(d)) * 2.5);
            const x: i32 = @intFromFloat(@floor(@cos(a) * f + 0.5));
            const z: i32 = @intFromFloat(@floor(@sin(a) * f + 0.5));
            o.* = .{ .x = x, .z = z, .r = .init(r.long()) };
            a += pi * 2.0 / @as(f64, @floatFromInt(spread));
            in += 1;
            if (in == spread) {
                c += 1;
                in = 0;
                spread += @divTrunc(2 * spread, c + 1);
                spread = @min(spread, @as(i32, @intCast(n - i)));
                a += r.double() * pi * 2.0;
            }
        }
        s.rings = .{ .bio = try q.biomes(p.get("preferred_biomes").?), .list = l };
    }
    fn alias(q: *World, l: []const J) anyerror![]const Alias {
        const o = try q.al.alloc(Alias, l.len);
        for (o, l) |*x, v| {
            const e = v.object;
            const t = dt.short(e.get("type").?.string);
            if (std.mem.eql(u8, t, "direct")) {
                x.* = .{ .direct = .{ e.get("alias").?.string, e.get("target").?.string } };
                _ = try q.pool(x.direct[1]);
                continue;
            }
            const rnd = std.mem.eql(u8, t, "random");
            const a = e.get(if (rnd) "targets" else "groups").?.array.items;
            const w = try q.al.alloc(i32, a.len);
            for (w, a) |*y, z| y.* = @intCast(z.object.get("weight").?.integer);
            if (rnd) {
                const g = try q.al.alloc([]const u8, a.len);
                for (g, a) |*y, z| {
                    y.* = z.object.get("data").?.string;
                    _ = try q.pool(y.*);
                }
                x.* = .{ .random = .{ .a = e.get("alias").?.string, .w = w, .t = g } };
            } else {
                const g = try q.al.alloc([]const Alias, a.len);
                for (g, a) |*y, z| y.* = try q.alias(z.object.get("data").?.array.items);
                x.* = .{ .group = .{ .w = w, .g = g } };
            }
        }
        return o;
    }
    fn jigsaw(q: *World, o: std.json.ObjectMap) !Jigs {
        const far = o.get("max_distance_from_center").?;
        const f: [2]i32 = if (far == .integer) @splat(@intCast(far.integer)) else .{ @intCast(far.object.get("horizontal").?.integer), if (far.object.get("vertical")) |v| @intCast(v.integer) else 4064 };
        var pad: ?[2]i32 = null;
        if (o.get("dimension_padding")) |p| pad = if (p == .integer) @splat(@intCast(p.integer)) else .{ @intCast(ft.Loader.int(p.object, "bottom", 0)), @intCast(ft.Loader.int(p.object, "top", 0)) };
        if (pad) |p| if (p[0] == 0 and p[1] == 0) {
            pad = null;
        };
        const first = o.get("start_pool").?.string;
        _ = try q.pool(first);
        return .{
            .pool = first,
            .anchor = if (o.get("start_jigsaw_name")) |n| try q.lib.id(n.string) else null,
            .depth = @intCast(o.get("size").?.integer),
            .high = try pv.Height.read(o.get("start_height").?),
            .hack = ft.Loader.flag(o, "use_expansion_hack", false),
            .map = if (o.get("project_start_to_heightmap")) |m| try ft.Loader.hm(m.string) else null,
            .far = f,
            .alias = if (o.get("pool_aliases")) |a| try q.alias(a.array.items) else &.{},
            .pad = pad,
            .dry = if (o.get("liquid_settings")) |x| std.mem.eql(u8, x.string, "ignore_waterlogging") else false,
        };
    }
    /// Vorrat samt allem, was von ihm aus erreichbar ist
    fn pool(q: *World, name: []const u8) anyerror!*Pool {
        if (q.pools.get(name)) |p| return p;
        const p = try q.al.create(Pool);
        p.* = .{};
        try q.pools.put(q.al, name, p);
        if (std.mem.eql(u8, name, "minecraft:empty")) {
            p.none = true;
            return p;
        }
        const v = (q.lib.reg("worldgen/template_pool", name) catch {
            _ = q.pools.remove(name);
            return error.Name;
        }).object;
        var l: std.ArrayList(*const Elem) = .empty;
        for (v.get("elements").?.array.items) |x| {
            const e = @constCast(try q.elem(x.object.get("element").?));
            try q.turns(e);
            for (0..@intCast(x.object.get("weight").?.integer)) |_| try l.append(q.al, e);
            if (e.kind != .empty) {
                const b = e.box(bau.O, 0);
                p.high = @max(p.high, b.b.y - b.a.y + 1);
            }
        }
        p.e = l.items;
        p.fall = try q.pool(v.get("fallback").?.string);
        return p;
    }
    fn elem(q: *World, v: J) anyerror!*const Elem {
        const o = v.object;
        const t = dt.short(o.get("element_type").?.string);
        const e = try q.al.create(Elem);
        e.* = .{ .kind = .empty };
        if (o.get("projection")) |x| e.rigid = std.mem.eql(u8, x.string, "rigid");
        if (std.mem.eql(u8, t, "empty_pool_element")) return e;
        if (std.mem.eql(u8, t, "feature_pool_element")) {
            e.kind = .feature;
            e.feat = try q.l.place(o.get("feature").?);
            return e;
        }
        if (std.mem.eql(u8, t, "list_pool_element")) {
            e.kind = .list;
            const a = o.get("elements").?.array.items;
            const l = try q.al.alloc(*const Elem, a.len);
            for (l, a) |*x, y| {
                const c = @constCast(try q.elem(y));
                c.rigid = e.rigid;
                x.* = c;
            }
            e.parts = l;
            return e;
        }
        const old = std.mem.eql(u8, t, "legacy_single_pool_element");
        if (!old and !std.mem.eql(u8, t, "single_pool_element")) return error.Bauteil;
        e.kind = if (old) .legacy else .single;
        e.t = try q.lib.get(o.get("location").?.string);
        if (o.get("override_liquid_settings")) |x| e.dry = std.mem.eql(u8, x.string, "ignore_waterlogging");
        var l: std.ArrayList(bau.Proc) = .empty;
        const d = q.l.d;
        const sb = try d.set(.{ .string = "minecraft:structure_block" });
        if (!old) try l.append(q.al, .{ .drop = sb });
        try l.append(q.al, .jig);
        try l.appendSlice(q.al, try q.lib.procs(q.l, o.get("processors").?));
        if (!e.rigid) try l.append(q.al, .{ .fall = .{ .h = 4, .off = -1 } });
        if (old) try l.append(q.al, .{ .drop = try d.merge(&.{ sb, try d.set(.{ .string = "minecraft:air" }) }, 0) });
        e.procs = l.items;
        // alles Erreichbare gleich mitladen, damit später niemand schreibt
        for (e.t.jig) |*j| _ = q.pool(j.pool) catch |x| if (x != error.Name) return x;
        return e;
    }
    /// Ob ein Bauwerk dieser Gruppe in diesem Chunk anfangen darf
    pub fn allowed(q: *World, s: *const Set, gd: *Ground, x: i32, z: i32) bool {
        if (s.rings) |*r| {
            for (r.list) |*e| {
                const d = @as(i64, e.x - x) * (e.x - x) + @as(i64, e.z - z) * (e.z - z);
                if (d > 40 * 40) continue;
                q.resolve(e, r.bio, gd);
                if (e.cx == x and e.cz == z) return true;
            }
            return false;
        }
        const c = q.spot(s, @divFloor(x, s.gap), @divFloor(z, s.gap));
        if (c[0] != x or c[1] != z) return false;
        return q.keep(s, gd, x, z);
    }
    fn spot(q: *World, s: *const Set, gx: i32, gz: i32) [2]i32 {
        const lim = s.gap - s.sep;
        if (lim == 1) return .{ gx * s.gap, gz * s.gap };
        var r = salted(q.seed, gx, gz, s.salt);
        const f = struct {
            fn f(t: bool, u: *Legacy, n: i32) i32 {
                const a = u.int(n);
                return if (t) @divTrunc(a + u.int(n), 2) else a;
            }
        }.f;
        const x = f(s.tri, &r, lim);
        const z = f(s.tri, &r, lim);
        return .{ gx * s.gap + x, gz * s.gap + z };
    }
    fn keep(q: *World, s: *const Set, gd: *Ground, x: i32, z: i32) bool {
        if (s.p < 1) switch (s.red) {
            .default => {
                var r = salted(q.seed, s.salt, x, z);
                if (!(r.float() < s.p)) return false;
            },
            .legacy_type_1 => {
                var r = Legacy.init(@as(i64, (x >> 4) ^ ((z >> 4) << 4)) ^ q.seed);
                _ = r.next(32);
                if (r.int(@intFromFloat(1.0 / s.p)) != 0) return false;
            },
            .legacy_type_2 => {
                var r = salted(q.seed, x, z, 10387320);
                if (!(r.float() < s.p)) return false;
            },
            .legacy_type_3 => {
                var r = large(q.seed, x, z);
                if (!(r.double() < @as(f64, s.p))) return false;
            },
        };
        if (s.not) |n| for (q.sets) |*o| if (std.mem.eql(u8, o.name, n.s)) {
            if (o.rings != null) {
                var a = -n.n;
                while (a <= n.n) : (a += 1) {
                    var b = -n.n;
                    while (b <= n.n) : (b += 1) if (q.allowed(o, gd, x + a, z + b)) return false;
                }
            } else {
                var gx = @divFloor(x - n.n, o.gap);
                while (gx <= @divFloor(x + n.n, o.gap)) : (gx += 1) {
                    var gz = @divFloor(z - n.n, o.gap);
                    while (gz <= @divFloor(z + n.n, o.gap)) : (gz += 1) {
                        const c = q.spot(o, gx, gz);
                        if (@abs(c[0] - x) <= n.n and @abs(c[1] - z) <= n.n and q.keep(o, gd, c[0], c[1])) return false;
                    }
                }
            }
        };
        return true;
    }
    fn resolve(q: *World, e: *Ring, ok: u128, gd: *Ground) void {
        _ = q;
        while (true) switch (e.ok.load(.acquire)) {
            2 => return,
            0 => if (e.ok.cmpxchgStrong(0, 1, .acquire, .acquire) == null) break,
            else => std.Thread.yield() catch {},
        };
        const mx = (e.x * 16 + 8) >> 2;
        const mz = (e.z * 16 + 8) >> 2;
        const R = 28;
        var row: [16][16]u8 = undefined; // ein Streifen Chunks
        var n: i32 = 0;
        var r = e.r;
        e.cx = e.x;
        e.cz = e.z;
        const x0 = (mx - R) >> 2;
        var z: i32 = mz - R;
        var last: i32 = std.math.minInt(i32);
        while (z <= mz + R) : (z += 1) {
            if (z >> 2 != last) {
                last = z >> 2;
                for (&row, 0..) |*o, i| o.* = gd.biomes(x0 + @as(i32, @intCast(i)), 0, last);
            }
            var x: i32 = mx - R;
            while (x <= mx + R) : (x += 1) {
                const b = row[@intCast((x >> 2) - x0)][@intCast((z & 3) * 4 + (x & 3))];
                if (ok >> @intCast(b) & 1 == 0) continue;
                if (n == 0 or r.int(n + 1) == 0) {
                    e.cx = x >> 2;
                    e.cz = z >> 2;
                }
                n += 1;
            }
        }
        e.ok.store(2, .release);
    }
    /// Alle Anfänge, die in die Chunks hineinreichen können
    pub fn near(q: *World, gd: *Ground, cx: i32, cz: i32, n: i32, time: u32, out: *std.ArrayList(*const Start), al: std.mem.Allocator) void {
        const lo = [2]i32{ cx - 8, cz - 8 };
        const hi = [2]i32{ cx + n + 7, cz + n + 7 };
        const all = Box{ .a = .{ .x = cx * 16, .y = -9999, .z = cz * 16 }, .b = .{ .x = (cx + n) * 16 - 1, .y = 9999, .z = (cz + n) * 16 - 1 } };
        const from = out.items.len;
        for (q.sets, 0..) |*s, i| {
            const t0 = ft.ticks();
            defer _ = @atomicRmw(u64, &s.time, .Add, ft.ticks() - t0, .monotonic);
            if (s.rings) |*r| {
                for (r.list) |*e| {
                    if (e.x < lo[0] - 8 or e.x > hi[0] + 8 or e.z < lo[1] - 8 or e.z > hi[1] + 8) continue;
                    q.resolve(e, r.bio, gd);
                    if (e.cx < lo[0] or e.cx > hi[0] or e.cz < lo[1] or e.cz > hi[1]) continue;
                    q.add(gd, s, i, e.cx, e.cz, all, time, out, al);
                }
                continue;
            }
            var gz = @divFloor(lo[1], s.gap);
            while (gz <= @divFloor(hi[1], s.gap)) : (gz += 1) {
                var gx = @divFloor(lo[0], s.gap);
                while (gx <= @divFloor(hi[0], s.gap)) : (gx += 1) {
                    const c = q.spot(s, gx, gz);
                    if (c[0] < lo[0] or c[0] > hi[0] or c[1] < lo[1] or c[1] > hi[1]) continue;
                    if (s.p < 1 and !q.keep(s, gd, c[0], c[1])) continue;
                    q.add(gd, s, i, c[0], c[1], all, time, out, al);
                }
            }
        }
        std.mem.sort(*const Start, out.items[from..], {}, struct {
            fn f(_: void, a: *const Start, b: *const Start) bool {
                if (a.s.step != b.s.step) return a.s.step < b.s.step;
                if (a.s.idx != b.s.idx) return a.s.idx < b.s.idx;
                return if (a.z != b.z) a.z < b.z else a.x < b.x;
            }
        }.f);
    }
    fn add(q: *World, gd: *Ground, s: *const Set, i: usize, x: i32, z: i32, all: Box, time: u32, out: *std.ArrayList(*const Start), al: std.mem.Allocator) void {
        const e = q.start(gd, s, i, x, z, time) orelse return;
        if (e.box.hits(all)) out.append(al, e) catch @panic("Speicher");
    }
    fn start(q: *World, gd: *Ground, s: *const Set, i: usize, x: i32, z: i32, time: u32) ?*const Start {
        const key = @as(u64, i) << 56 | @as(u64, @as(u28, @truncate(@as(u32, @bitCast(x))))) << 28 | @as(u28, @truncate(@as(u32, @bitCast(z))));
        const h = &q.shards[(key *% 0x9e3779b97f4a7c15) >> 58];
        while (h.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        const got = h.m.getOrPut(@import("vault.zig").allocator, key) catch @panic("Speicher");
        if (got.found_existing) {
            const e = got.value_ptr.*;
            if (e.seen.raw < time) e.seen.raw = time;
            h.lock.store(0, .release);
            while (e.ok.load(.acquire) == 0) std.Thread.yield() catch {};
            return e.s;
        }
        const e = @import("vault.zig").allocator.create(Slot) catch @panic("Speicher");
        e.* = .{ .seen = .init(time) };
        got.value_ptr.* = e;
        h.lock.store(0, .release);
        if (s.not == null or s.p < 1 or q.keep(s, gd, x, z)) e.s = q.choose(gd, s, x, z);
        e.ok.store(1, .release);
        return e.s;
    }
    /// Anfänge vergessen, die seit `min` niemand mehr gebraucht hat
    pub fn sweep(q: *World, min: u32) void {
        for (&q.shards) |*h| {
            while (h.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
            defer h.lock.store(0, .release);
            var dead: [256]u64 = undefined;
            var n: usize = 256;
            while (n == 256) {
                n = 0;
                var it = h.m.iterator();
                while (it.next()) |e| {
                    if (e.value_ptr.*.seen.raw >= min) continue;
                    if (e.value_ptr.*.s) |s| if (s.used.load(.monotonic) >= min) continue;
                    dead[n] = e.key_ptr.*;
                    n += 1;
                    if (n == 256) break;
                }
                for (dead[0..n]) |k| {
                    const e = h.m.fetchRemove(k).?.value;
                    if (e.s) |s| {
                        var ar = s.ar.promote(@import("vault.zig").allocator);
                        ar.deinit();
                    }
                    @import("vault.zig").allocator.destroy(e);
                }
            }
        }
    }
    pub fn amount(q: *World) u32 {
        var n: u32 = 0;
        for (&q.shards) |*h| n += h.m.count();
        return n;
    }
    pub fn choose(q: *World, gd: *Ground, s: *const Set, x: i32, z: i32) ?*const Start {
        if (s.e.len == 1) return q.make(gd, s.e[0].s, x, z);
        var r = large(q.seed, x, z);
        var l: [64]u8 = undefined;
        var n = s.e.len;
        var sum: i32 = 0;
        for (s.e, 0..) |e, i| {
            l[i] = @intCast(i);
            sum += e.w;
        }
        while (n > 0) {
            var k = r.int(sum);
            const i = for (l[0..n], 0..) |e, i| {
                k -= s.e[e].w;
                if (k < 0) break i;
            } else unreachable;
            const e = s.e[l[i]];
            if (q.make(gd, e.s, x, z)) |o| return o;
            std.mem.copyForwards(u8, l[i .. n - 1], l[i + 1 .. n]);
            n -= 1;
            sum -= e.w;
        }
        return null;
    }
    pub fn make(q: *World, gd: *Ground, s: *const Struct, x: i32, z: i32) ?*const Start {
        if (s.bio == 0 or s.how == .none) return null;
        var ar = std.heap.ArenaAllocator.init(@import("vault.zig").allocator);
        const o = ar.allocator().create(Start) catch @panic("Speicher");
        o.* = .{ .s = s, .x = x, .z = z, .box = undefined };
        const ok = switch (s.how) {
            .jig => |*j| q.build(ar.allocator(), gd, j, o),
            .rec => |k| k.start(ar.allocator(), q, gd, o),
            .none => false,
        };
        if (!ok) {
            ar.deinit();
            return null;
        }
        if (s.adapt != .none) o.box = o.box.grow(12);
        o.ar = ar.state;
        // Zustand liegt in der Halde selbst; vor dem Freigeben kopieren
        return o;
    }
    const Free = struct { out: Box, l: std.ArrayList(Box) = .empty };
    const Item = struct { i: u16, free: usize, depth: i32, pri: i32 };
    const Look = struct {
        a: []const u8,
        b: []const u8,
    };
    fn resolveAlias(l: []const Alias, r: *Legacy, o: *std.ArrayList(Look), al: std.mem.Allocator) void {
        for (l) |*a| switch (a.*) {
            .direct => |d| o.append(al, .{ .a = d[0], .b = d[1] }) catch @panic("Speicher"),
            .random => |*d| o.append(al, .{ .a = d.a, .b = d.t[weighted(d.w, r)] }) catch @panic("Speicher"),
            .group => |*d| resolveAlias(d.g[weighted(d.w, r)], r, o, al),
        };
    }
    fn find(q: *World, l: []const Look, n: []const u8) ?*const Pool {
        for (l) |e| if (std.mem.eql(u8, e.a, n)) return q.pools.get(e.b);
        return q.pools.get(n);
    }
    /// Anschlüsse eines Bauteils, gemischt und nach Rang sortiert
    fn live(e: *const Elem, at: P, rot: u8, r: *Legacy, buf: []Live) []Live {
        const l = e.turn[rot];
        const o = buf[0..l.len];
        @memcpy(o, l);
        shuffle(Live, o, r);
        for (o) |*x| x.at = x.at.add(at.x, at.y, at.z);
        if (!e.flat) std.mem.sort(Live, o, {}, struct { // stabil
            fn f(_: void, a: Live, b: Live) bool {
                return a.j.select > b.j.select;
            }
        }.f);
        return o;
    }
    fn turns(q: *World, e: *Elem) !void {
        const l = e.jigs();
        for (&e.turn, &e.size, 0..) |*t, *z, i| {
            const rot: u8 = @intCast(i);
            if (e.kind != .empty) z.* = e.box(bau.O, rot);
            const o = try q.al.alloc(Live, l.len);
            for (o, l) |*x, *j| x.* = if (e.kind == .feature) .{ .at = bau.O, .front = 0, .top = 3, .j = j } else .{ .at = bau.shift(j.at, 0, rot, bau.O), .front = bau.spinDir(j.front, rot), .top = bau.spinDir(j.top, rot), .j = j };
            t.* = o;
        }
        for (l) |j| if (j.select != l[0].select) {
            e.flat = false;
        };
    }
    fn build(q: *World, al: std.mem.Allocator, gd: *Ground, j: *const Jigs, o: *Start) bool {
        const oom = "Speicher";
        var tmp = std.heap.ArenaAllocator.init(@import("vault.zig").allocator);
        defer tmp.deinit();
        const ta = tmp.allocator();
        var r = large(q.seed, o.x, o.z);
        const g = q.g;
        const minY = g.minY;
        const maxY = g.minY + g.height - 1; // Bauhöhe der Welt
        const pos = P{ .x = o.x * 16, .y = j.high.get(&r, g), .z = o.z * 16 };
        var look: std.ArrayList(Look) = .empty;
        if (j.alias.len > 0) {
            var a = Legacy.init(q.seed);
            var b = Legacy.init(bau.seedAt(pos) ^ a.long());
            resolveAlias(j.alias, &b, &look, ta);
        }
        const rot: u8 = @intCast(r.int(4));
        const cp = q.find(look.items, j.pool) orelse return false;
        if (cp.e.len == 0) return false;
        const ce = cp.e[@intCast(r.int(@intCast(cp.e.len)))];
        if (ce.kind == .empty) return false;
        var buf: [256]Live = undefined;
        var off = bau.O;
        if (j.anchor) |n| {
            const l = live(ce, pos, rot, &r, &buf);
            const p = for (l) |e| {
                if (e.j.name == n) break e.at;
            } else return false;
            off = p.add(-pos.x, -pos.y, -pos.z);
        }
        var at = pos.add(-off.x, -off.y, -off.z);
        var box = ce.box(at, rot);
        const mx = @divTrunc(box.b.x + box.a.x, 2);
        const mz = @divTrunc(box.b.z + box.a.z, 2);
        const low = if (j.map) |m| pos.y + (if (m & 1 != 0) gd.floor(mx, mz) else gd.tall(mx, mz)) else at.y;
        const up = low - (box.a.y + 1);
        at = at.add(0, up, 0);
        box = box.move(0, up, 0);
        if (j.pad) |p| if (box.a.y < minY + p[0] or box.b.y > maxY - p[1]) return false;
        const my = low + off.y;
        if (o.s.bio >> @intCast(gd.biome(mx >> 2, my >> 2, mz >> 2)) & 1 == 0) return false;
        var ps: std.ArrayList(Piece) = .empty;
        var jc: std.ArrayList(Junc) = .empty;
        ps.append(al, .{ .e = ce, .at = at, .rot = rot, .box = box, .ground = 1 }) catch @panic(oom);
        var free: std.ArrayList(Free) = .empty;
        const pad = j.pad orelse [2]i32{ 0, 0 };
        free.append(ta, .{ .out = .{ .a = .{ .x = mx - j.far[0], .y = @max(my - j.far[1], minY + pad[0]), .z = mz - j.far[0] }, .b = .{ .x = mx + j.far[0], .y = @min(my + j.far[1] + 1, maxY + 1 - pad[1]) - 1, .z = mz + j.far[0] } } }) catch @panic(oom);
        free.items[0].l.append(ta, box) catch @panic(oom);
        var todo: std.ArrayList(Item) = .empty;
        if (j.depth > 0) todo.append(ta, .{ .i = 0, .free = 0, .depth = 0, .pri = 0 }) catch @panic(oom);
        var list: std.ArrayList(*const Elem) = .empty;
        while (todo.items.len > 0) {
            var bi: usize = 0;
            for (todo.items, 0..) |t, i| if (t.pri > todo.items[bi].pri) {
                bi = i;
            };
            const t = todo.orderedRemove(bi);
            const src = ps.items[t.i];
            const sb = src.box;
            var inside: ?usize = null;
            next: for (live(src.e, src.at, src.rot, &r, &buf)) |sj| {
                const sp = sj.at;
                const tp = sp.go(sj.front, 1);
                const sy = sp.y - sb.a.y;
                var base: ?i32 = null;
                const pl = q.find(look.items, sj.j.pool) orelse continue;
                if (pl.e.len == 0 and !pl.none) continue;
                const none: []const *const Elem = &.{};
                const fl = if (pl.fall) |f| (if (f.e.len == 0 and !f.none) continue else f.e) else none;
                const fi = if (sb.has(tp)) blk: {
                    if (inside == null) {
                        inside = free.items.len;
                        free.append(ta, .{ .out = sb }) catch @panic(oom);
                    }
                    break :blk inside.?;
                } else t.free;
                list.clearRetainingCapacity();
                if (t.depth != j.depth) {
                    list.appendSlice(ta, pl.e) catch @panic(oom);
                    shuffle(*const Elem, list.items, &r);
                }
                const k = list.items.len;
                list.appendSlice(ta, fl) catch @panic(oom);
                shuffle(*const Elem, list.items[k..], &r);
                for (list.items) |te| {
                    if (te.kind == .empty) break;
                    var rs = [4]u8{ 0, 1, 2, 3 };
                    shuffle(u8, &rs, &r);
                    for (rs) |tr| {
                        var b2: [256]Live = undefined;
                        const tl = live(te, bau.O, tr, &r, &b2);
                        const hb = te.size[tr];
                        var grow: i32 = 0;
                        if (j.hack and hb.b.y - hb.a.y + 1 <= 16) for (tl) |e| {
                            if (!hb.has(e.at.go(e.front, 1))) continue;
                            const c = q.find(look.items, e.j.pool) orelse continue;
                            grow = @max(grow, @max(c.high, if (c.fall) |f| f.high else 0));
                        };
                        for (tl) |tj| {
                            if (sj.front != tj.front ^ 1 or !(sj.j.roll or sj.top == tj.top)) continue;
                            if (tj.j.name != ANY and sj.j.target != tj.j.name) continue;
                            const raw = tp.add(-tj.at.x, -tj.at.y, -tj.at.z);
                            const rb = hb.move(raw.x, raw.y, raw.z);
                            const dy = sy - tj.at.y + dt.step[sj.front][1];
                            var by: i32 = undefined;
                            if (src.e.rigid and te.rigid) by = sb.a.y + dy else {
                                if (base == null) base = gd.tall(sp.x, sp.z);
                                by = base.? - tj.at.y;
                            }
                            const yo = by - rb.a.y;
                            var tb = rb.move(0, yo, 0);
                            const ta2 = raw.add(0, yo, 0);
                            if (grow > 0) tb.b.y = @max(tb.b.y, tb.a.y + @max(grow + 1, tb.b.y - tb.a.y));
                            const f = &free.items[fi];
                            if (!(tb.a.x >= f.out.a.x and tb.b.x <= f.out.b.x and tb.a.z >= f.out.a.z and tb.b.z <= f.out.b.z and tb.a.y >= f.out.a.y and tb.b.y <= f.out.b.y)) continue;
                            const hit = for (f.l.items) |e| {
                                if (e.hits(tb)) break true;
                            } else false;
                            if (hit) continue;
                            f.l.append(ta, tb) catch @panic(oom);
                            const gl = if (te.rigid) src.ground - dy else 1;
                            var jy: i32 = undefined;
                            if (src.e.rigid) jy = sb.a.y + sy else if (te.rigid) jy = by + tj.at.y else {
                                if (base == null) base = gd.tall(sp.x, sp.z);
                                jy = base.? + @divTrunc(dy, 2);
                            }
                            jc.append(al, .{ .p = t.i, .x = tp.x, .y = jy - sy + src.ground, .z = tp.z }) catch @panic(oom);
                            const ni: u16 = @intCast(ps.items.len);
                            jc.append(al, .{ .p = ni, .x = sp.x, .y = jy - tj.at.y + gl, .z = sp.z }) catch @panic(oom);
                            ps.append(al, .{ .e = te, .at = ta2, .rot = tr, .box = tb, .ground = gl }) catch @panic(oom);
                            if (t.depth + 1 <= j.depth) todo.append(ta, .{ .i = ni, .free = fi, .depth = t.depth + 1, .pri = sj.j.place }) catch @panic(oom);
                            continue :next;
                        }
                    }
                }
            }
        }
        o.pieces = ps.items;
        o.junc = jc.items;
        o.box = ps.items[0].box;
        for (ps.items[1..]) |p| o.box = o.box.join(p.box);
        const c = ps.items[0].box;
        const m = c.mid();
        o.ref = .{ .x = m.x, .y = c.a.y, .z = m.z };
        return true;
    }
};
/// Teile eines Anfangs, die in den Chunk ragen
pub fn place(v: *V, s: *const Start, cx: i32, cz: i32) void {
    const b = Box{ .a = .{ .x = cx * 16, .y = v.minY + 1, .z = cz * 16 }, .b = .{ .x = cx * 16 + 15, .y = v.minY + v.high - 1, .z = cz * 16 + 15 } };
    if (s.rec) |*r| return r.place(v, s, b);
    for (s.pieces) |*p| if (p.box.hits(b)) {
        _ = part(v, s, p, p.e, b);
    };
}
fn part(v: *V, s: *const Start, p: *const Piece, e: *const Elem, b: Box) bool {
    switch (e.kind) {
        .empty => return true,
        .feature => return ft.placeAt(v, e.feat, p.at),
        .list => {
            for (e.parts) |x| if (!part(v, s, p, x, b)) return false;
            return true;
        },
        .single, .legacy => return bau.put(v, e.t, p.at, .{ .rot = p.rot, .box = b, .ref = s.ref, .procs = e.procs, .known = true, .dry = e.dry orelse s.s.how.jig.dry }),
    }
}
