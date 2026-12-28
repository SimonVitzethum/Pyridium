//! Merkmale von Nether und Ende sowie Vorlagen
const std = @import("std");
const pv = @import("provider.zig");
const dt = @import("data.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const bau = @import("bau.zig");
const Legacy = @import("simplex.zig").Legacy;
const J = dt.J;
const P = dt.P;
const V = vw.View;
const Set = dt.Set;
const Prov = dt.Prov;
const Pred = dt.Pred;
pub const More = union(enum) {
    nothing,
    blobs: struct { on: *const Set, s: u16, r: pv.Int },
    patchy: struct { s: Prov, thru: Pred, size: pv.Int, max: i32 },
    pillar: struct { s: Prov, rep: Pred, d: u8, go: f32, cap: ?*const ft.Placed },
    chorus: struct { on: *const Set, plant: *const Set, near: *const Set, s: u16, flower: u16 },
    fungus: struct { base: *const Set, stem: u16, hat: u16, decor: u16, hats: *const Set, rep: Pred, planted: bool, vines: bool, vine: [3]u16, body: u16 },
    delta: struct { in: u16, rim: u16, own: *const Set, keep: *const Set, size: pv.Int, rs: pv.Int },
    ore: ft.Ore,
    pile: Prov,
    spread: struct { s: Prov, near: *const Set, rep: Pred, n: pv.Int, xz: pv.Int, y: pv.Int },
    steps: struct { s: Prov, thru: Pred, rep: Pred, not: *const Set, reach: pv.Int, n: pv.Int, col: pv.Int, h: pv.Int },
    gate: struct { s: u16, rock: u16 },
    island: u16,
    platform: u16,
    spikes: struct { s: u16, bars: u16, rock: u16, fire: u16 },
    template: struct { w: []const i32, t: []const *const bau.Template, rot: []const []const u8, p: []const bau.Proc },
    crevasse: struct { wide: i32, long: i32, least: usize, seek: i32, colSeek: i32, twist: f32, taper: f32, turn: f32, deep: pv.Int, fill: pv.Int, top: Prov, in: Prov, on: Pred, wall: Pred },
    fossil: struct { a: []const *const bau.Template, b: []const *const bau.Template, pa: []const bau.Proc, pb: []const bau.Proc, max: i32 },
};
pub fn read(l: *ft.Loader, t: []const u8, o: std.json.ObjectMap) anyerror!More {
    const d = l.d;
    const g = d.g;
    const al = l.al;
    const eq = std.mem.eql;
    const S = struct {
        fn one(q: *dt.Data, n: []const u8) !*const Set {
            return q.set(.{ .string = n });
        }
        fn own(q: *dt.Data, s: u16) !*const Set {
            return one(q, dt.Data.base(q.g.states[s]));
        }
    };
    if (eq(u8, t, "no_op") or eq(u8, t, "append_loot")) return .nothing;
    if (eq(u8, t, "crevasse")) {
        const n = ft.Loader.int;
        const f = struct {
            fn f(q: std.json.ObjectMap, k: []const u8) f32 {
                return pv.num(q.get(k).?);
            }
        }.f;
        return .{ .crevasse = .{ .wide = @intCast(n(o, "max_width", 2)), .long = @intCast(n(o, "max_length", 4)), .least = @intCast(n(o, "min_footprint", 1)), .seek = @intCast(n(o, "cursor_surface_search_range", 1)), .colSeek = @intCast(n(o, "column_surface_search_range", 1)), .twist = f(o, "twistiness"), .taper = f(o, "tapering"), .turn = f(o, "turn_factor"), .deep = try pv.Int.read(al, o.get("carve_depth").?), .fill = try pv.Int.read(al, o.get("fill_depth").?), .top = try d.provider(o.get("surface_block").?), .in = try d.provider(o.get("fill_block").?), .on = try d.pred(o.get("carvable_blocks").?), .wall = try d.pred(o.get("acceptable_barrier").?) } };
    }
    if (eq(u8, t, "netherrack_replace_blobs")) return .{ .blobs = .{ .on = try S.own(d, try d.state(o.get("target").?)), .s = try d.state(o.get("state").?), .r = try pv.Int.read(al, o.get("radius").?) } };
    if (eq(u8, t, "projected_random_patchy_square")) return .{ .patchy = .{ .s = try d.provider(o.get("block").?), .thru = try d.pred(o.get("project_through").?), .size = try pv.Int.read(al, o.get("size").?), .max = @intCast(ft.Loader.int(o, "max_projection_height", 0)) } };
    if (eq(u8, t, "single_block_pillar")) return .{ .pillar = .{ .s = try d.provider(o.get("block").?), .rep = if (o.get("can_replace")) |p| try d.pred(p) else .yes, .d = try dt.dir(o.get("direction").?.string), .go = @floatCast(ft.Loader.flt(o, "chance_to_continue", 1)), .cap = if (o.get("cap_feature")) |c| try l.place(c) else null } };
    if (eq(u8, t, "chorus_plant")) {
        const on = try d.tag("supports_chorus_plant");
        const pl = try S.one(d, "minecraft:chorus_plant");
        return .{ .chorus = .{ .on = on, .plant = pl, .near = try d.merge(&.{ pl, try S.one(d, "minecraft:chorus_flower") }, 0), .s = g.named("minecraft:chorus_plant"), .flower = (try d.prop("age", "5"))[g.named("minecraft:chorus_flower")] } };
    }
    if (eq(u8, t, "huge_fungus")) {
        const hat = try d.state(o.get("hat_state").?);
        var vine: [3]u16 = undefined;
        for (&vine, [_][]const u8{ "23", "24", "25" }) |*x, n| x.* = (try d.prop("age", n))[g.named("minecraft:weeping_vines")];
        return .{ .fungus = .{ .base = try S.own(d, try d.state(o.get("valid_base_block").?)), .stem = try d.state(o.get("stem_state").?), .hat = hat, .decor = try d.state(o.get("decor_state").?), .hats = try S.own(d, hat), .rep = try d.pred(o.get("replaceable_blocks").?), .planted = ft.Loader.flag(o, "planted", false), .vines = eq(u8, dt.Data.base(g.states[hat]), "minecraft:nether_wart_block"), .vine = vine, .body = g.named("minecraft:weeping_vines_plant") } };
    }
    if (eq(u8, t, "delta_feature")) {
        const in = try d.state(o.get("contents").?);
        var k: [7]*const Set = undefined;
        for (&k, [_][]const u8{ "bedrock", "nether_bricks", "nether_brick_fence", "nether_brick_stairs", "nether_wart", "chest", "spawner" }) |*x, n| x.* = try S.one(d, try std.fmt.allocPrint(al, "minecraft:{s}", .{n}));
        return .{ .delta = .{ .in = in, .rim = try d.state(o.get("rim").?), .own = try S.own(d, in), .keep = try d.merge(&k, 0), .size = try pv.Int.read(al, o.get("size").?), .rs = try pv.Int.read(al, o.get("rim_size").?) } };
    }
    if (eq(u8, t, "scattered_ore")) return .{ .ore = try l.ore(o) };
    if (eq(u8, t, "block_pile")) return .{ .pile = try d.provider(o.get("state_provider").?) };
    if (eq(u8, t, "random_neighbor_spread")) return .{ .spread = .{ .s = try d.provider(o.get("block").?), .near = try d.set(o.get("accepted_neighbors").?), .rep = try d.pred(o.get("can_replace").?), .n = try pv.Int.read(al, o.get("attempts").?), .xz = try pv.Int.read(al, o.get("xz_offset").?), .y = try pv.Int.read(al, o.get("y_offset").?) } };
    if (eq(u8, t, "stepped_column_cluster")) return .{ .steps = .{ .s = try d.provider(o.get("block").?), .thru = try d.pred(o.get("continue_through").?), .rep = try d.pred(o.get("can_replace").?), .not = try d.set(o.get("cannot_place_on").?), .reach = try pv.Int.read(al, o.get("cluster_reach").?), .n = try pv.Int.read(al, o.get("column_count").?), .col = try pv.Int.read(al, o.get("column_reach").?), .h = try pv.Int.read(al, o.get("height").?) } };
    if (eq(u8, t, "end_gateway")) return .{ .gate = .{ .s = g.named("minecraft:end_gateway"), .rock = g.named("minecraft:bedrock") } };
    if (eq(u8, t, "end_island")) return .{ .island = g.named("minecraft:end_stone") };
    if (eq(u8, t, "end_platform")) return .{ .platform = g.named("minecraft:obsidian") };
    if (eq(u8, t, "end_spike")) return .{ .spikes = .{ .s = g.named("minecraft:obsidian"), .bars = g.named("minecraft:iron_bars"), .rock = g.named("minecraft:bedrock"), .fire = g.named("minecraft:fire") } };
    if (eq(u8, t, "template")) {
        const a = o.get("templates").?.array.items;
        const w = try al.alloc(i32, a.len);
        const m = try al.alloc(*const bau.Template, a.len);
        const rot = try al.alloc([]const u8, a.len);
        var sum: i32 = 0;
        for (a, w, m, rot) |e, *x, *y, *z| {
            sum += @intCast(ft.Loader.int(e.object, "weight", 1));
            x.* = sum;
            const q = e.object.get("data").?.object;
            y.* = try l.lib.get(q.get("id").?.string);
            z.* = &.{ 0, 1, 2, 3 };
            if (q.get("rotations")) |r| {
                const b = try al.alloc(u8, r.array.items.len);
                for (b, r.array.items) |*c, n| c.* = try bau.turn(n.string);
                z.* = b;
            }
        }
        return .{ .template = .{ .w = w, .t = m, .rot = rot, .p = if (o.get("processors")) |p| try l.lib.procs(l, p) else &.{} } };
    }
    if (eq(u8, t, "fossil")) {
        var m: [2][]*const bau.Template = undefined;
        for (&m, [_][]const u8{ "fossil_structures", "overlay_structures" }) |*x, n| {
            const a = o.get(n).?.array.items;
            x.* = try al.alloc(*const bau.Template, a.len);
            for (x.*, a) |*y, e| y.* = try l.lib.get(e.string);
        }
        return .{ .fossil = .{ .a = m[0], .b = m[1], .pa = try l.lib.procs(l, o.get("fossil_processors").?), .pb = try l.lib.procs(l, o.get("overlay_processors").?), .max = @intCast(o.get("max_empty_corners_allowed").?.integer) } };
    }
    return error.Art;
}
/// Punkte nach Abstand geordnet wie in Java, bis `max`
const Near = struct {
    o: P,
    r: [3]i32,
    max: i32,
    depth: i32 = 0,
    mx: i32 = 0,
    my: i32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    mir: ?P = null,
    fn next(s: *Near) ?P {
        if (s.mir) |p| {
            s.mir = null;
            return p;
        }
        while (true) {
            defer s.y += 1;
            if (s.y > s.my) {
                s.x += 1;
                if (s.x > s.mx) {
                    s.depth += 1;
                    if (s.depth > s.max or s.depth > s.r[0] + s.r[1] + s.r[2]) return null;
                    s.mx = @min(s.r[0], s.depth);
                    s.x = -s.mx;
                }
                s.my = @min(s.r[1], s.depth - ab(s.x));
                s.y = -s.my;
            }
            const z = s.depth - ab(s.x) - ab(s.y);
            if (z <= s.r[2]) {
                if (z != 0) s.mir = s.o.add(s.x, s.y, -z);
                return s.o.add(s.x, s.y, z);
            }
        }
    }
};
inline fn ab(x: i32) i32 {
    return if (x < 0) -x else x;
}
/// Säulen einer Spalte im Boden
const Split = struct {
    const R = 16;
    const N = 2 * R + 1;
    const Cut = struct { has: bool = false, y: i32 = 0, low: i32 = 0, s: u16 = 0 };
    o: P,
    c: [N * N]Cut = @splat(.{}),
    fn at(s: *Split, x: i32, z: i32) ?*Cut {
        const a: u32 = @bitCast(x - s.o.x + R);
        const b: u32 = @bitCast(z - s.o.z + R);
        return if (a < N and b < N) &s.c[a * N + b] else null;
    }
    fn top(v: *V, on: *const Pred, c: P, range: i32) ?i32 {
        var p = c.add(0, @divTrunc(range, 2), 0);
        const low = @max(v.minY, p.y - range);
        var free = v.isAir(p.add(0, 1, 0));
        while (p.y >= low) : (p.y -= 1) {
            if (free and v.test_(on, p)) return p.y;
            free = v.isAir(p);
        }
        return null;
    }
    fn steep(s: *Split, x: i32, z: i32) bool {
        const c = s.at(x, z).?;
        for (dt.plane) |k| {
            const p = (P{ .x = x, .y = 0, .z = z }).go(k, 1);
            const n = s.at(p.x, p.z) orelse continue;
            if (n.has and @abs(n.y - c.y) > 1) return true;
        }
        return false;
    }
    /// Nur was ohne Stufen mit der Mitte zusammenhängt, bleibt; liefert die Anzahl
    fn join(s: *Split) usize {
        const mid = s.at(s.o.x, s.o.z).?;
        if (!mid.has or s.steep(s.o.x, s.o.z)) return 0;
        var l: [N * N][2]i32 = undefined;
        var seen: [N * N]bool = @splat(false);
        l[0] = .{ s.o.x, s.o.z };
        seen[R * N + R] = true;
        var n: usize = 1;
        var i: usize = 0;
        while (i < n) : (i += 1) for (dt.plane) |k| {
            const p = (P{ .x = l[i][0], .y = 0, .z = l[i][1] }).go(k, 1);
            const c = s.at(p.x, p.z) orelse continue;
            const j = (@intFromPtr(c) - @intFromPtr(&s.c)) / @sizeOf(Cut);
            if (!c.has or seen[j] or s.steep(p.x, p.z)) continue;
            seen[j] = true;
            l[n] = .{ p.x, p.z };
            n += 1;
        };
        for (&s.c, seen) |*c, k| c.has = c.has and k;
        return n;
    }
    fn close(v: *V, wall: *const Pred, c: *const Cut, p: P, by: u16) void {
        if (!v.test_(wall, p) and v.d.block[v.get(p)] != v.d.block[by]) v.put(p, c.s);
    }
    fn seal(s: *Split, v: *V, wall: *const Pred, c: *const Cut, p: P, by: u16) void {
        for (dt.plane) |k| {
            const e = p.go(k, 1);
            if (s.at(e.x, e.z)) |n| if (n.has and e.y >= n.low and e.y <= n.y) continue;
            close(v, wall, c, e, by);
        }
    }
};
pub fn place(v: *V, f: *const More, o: P) bool {
    const r = &v.r;
    const d = v.d;
    switch (f.*) {
        .nothing => return true,
        .crevasse => |*q| {
            const deep = q.deep.get(r);
            if (o.y <= v.minY + deep) return false;
            const yaw = r.float() * (std.math.pi * 2.0);
            const down = q.fill.get(r);
            var s = Split{ .o = o };
            for (0..2) |k| {
                var a: f32 = yaw + @as(f32, @floatFromInt(k)) * @as(f32, std.math.pi);
                var x: f64 = @floatFromInt(o.x);
                var z: f64 = @floatFromInt(o.z);
                var y = o.y;
                var acc: f32 = 0;
                const n = @divTrunc(q.long, 2);
                var i: i32 = 0;
                while (i < n) : (i += 1) {
                    x += @cos(@as(f64, a));
                    z += @sin(@as(f64, a));
                    const dir: f32 = @floatCast(r.gauss());
                    acc = acc * 0.5 + dir * r.float() * q.twist;
                    a += acc * q.turn;
                    const at = P{ .x = @intFromFloat(@floor(x)), .y = y, .z = @intFromFloat(@floor(z)) };
                    y = Split.top(v, &q.on, at, q.seek) orelse continue;
                    const thin = 1.0 - @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * q.taper;
                    const rad = @max(@as(f32, @floatFromInt(q.wide)) * 0.5 * thin, 0.5);
                    const most = @max(@as(i32, @intFromFloat(@as(f32, @floatFromInt(deep)) * thin)), 1);
                    const e: i32 = @intFromFloat(@ceil(rad));
                    var dx = -e;
                    while (dx <= e) : (dx += 1) {
                        var dz = -e;
                        while (dz <= e) : (dz += 1) {
                            if (@as(f32, @floatFromInt(dx * dx + dz * dz)) > rad * rad) continue;
                            const c = s.at(at.x + dx, at.z + dz) orelse continue;
                            if (c.has) continue;
                            const t = Split.top(v, &q.on, .{ .x = at.x + dx, .y = y, .z = at.z + dz }, q.colSeek) orelse continue;
                            var m: i32 = 1;
                            while (m < most and v.test_(&q.on, .{ .x = at.x + dx, .y = t - m, .z = at.z + dz })) m += 1;
                            c.* = .{ .has = true, .y = t, .low = t - m + 1, .s = v.get(.{ .x = at.x + dx, .y = t, .z = at.z + dz }) };
                        }
                    }
                }
            }
            if (s.join() < q.least) return false;
            var low: i32 = o.y - down;
            for (&s.c) |*c| if (c.has) {
                low = @min(low, c.y - 1);
            };
            for (&s.c, 0..) |*c, i| if (c.has) {
                const x = o.x - Split.R + @as(i32, @intCast(i / Split.N));
                const z = o.z - Split.R + @as(i32, @intCast(i % Split.N));
                var p = P{ .x = x, .y = c.y, .z = z };
                while (p.y >= c.low) : (p.y -= 1) {
                    const in = v.state(&q.in, p);
                    const wet = in != null and p.y <= low;
                    if (!wet) {
                        for (dt.plane) |k| {
                            if (v.ex(p.go(k, 1)).fluid) break;
                        } else {
                            s.seal(v, &q.wall, c, p, 0);
                            v.put(p, 0);
                            continue;
                        }
                        break;
                    }
                    s.seal(v, &q.wall, c, p, in.?);
                    v.put(p, in.?);
                    if (p.y == c.low) Split.close(v, &q.wall, c, p.add(0, -1, 0), in.?);
                }
                if (p.y < c.y) if (v.state(&q.top, .{ .x = x, .y = c.y, .z = z })) |b| v.put(.{ .x = x, .y = c.y, .z = z }, b);
            };
            return true;
        },
        .blobs => |*q| {
            var c = o;
            c.y = std.math.clamp(c.y, v.minY + 1, v.minY + v.high - 1);
            while (c.y > v.minY + 1) : (c.y -= 1) {
                if (v.has(c, q.on)) break;
            } else return false;
            const a = q.r.get(r);
            const b = q.r.get(r);
            const e = q.r.get(r);
            var it = Near{ .o = c, .r = .{ a, b, e }, .max = @max(a, b, e) };
            var any = false;
            while (it.next()) |p| if (v.has(p, q.on)) {
                v.put(p, q.s);
                any = true;
            };
            return any;
        },
        .patchy => |*q| {
            const n = q.size.get(r);
            const bound = n * n + 1;
            var x = -n;
            while (x <= n) : (x += 1) {
                var z = -n;
                while (z <= n) : (z += 1) if (r.int(bound) < bound - ab(x) * ab(z)) {
                    var p = o.add(x, 0, z);
                    var k = q.max;
                    while (v.test_(&q.thru, p.add(0, -1, 0))) {
                        p.y -= 1;
                        k -= 1;
                        if (k <= 0) break;
                    }
                    if (v.state(&q.s, p)) |s| v.put(p, s);
                };
            }
            return true;
        },
        .pillar => |*q| {
            var p = o;
            while (v.test_(&q.rep, p) and r.float() < q.go and p.y >= v.minY and p.y < v.minY + v.high) {
                v.put(p, v.sure(&q.s, p));
                p = p.go(q.d, 1);
            }
            p = p.go(q.d, -1);
            if (q.cap) |c| _ = ft.placeAt(v, c, p);
            return true;
        },
        .chorus => |*q| {
            if (!v.isAir(o) or !v.has(o.add(0, -1, 0), q.on)) return false;
            stem(v, q, o);
            branch(v, q, o, o, 0);
            return true;
        },
        .fungus => |*q| return fungus(v, q, o),
        .delta => |*q| {
            const rim = r.double() < 0.9;
            const x = if (rim) q.rs.get(r) else 0;
            const z = if (rim) q.rs.get(r) else 0;
            const has = rim and x != 0 and z != 0;
            const a = q.size.get(r);
            const b = q.size.get(r);
            var it = Near{ .o = o, .r = .{ a, 0, b }, .max = @max(a, b) };
            var any = false;
            while (it.next()) |p| if (clear(v, q, p)) {
                if (has) {
                    any = true;
                    v.put(p, q.rim);
                }
                const e = p.add(x, 0, z);
                if (clear(v, q, e)) {
                    any = true;
                    v.put(e, q.in);
                }
            };
            return any;
        },
        .ore => |*q| {
            const n = r.int(q.size + 1);
            var i: i32 = 0;
            while (i < n) : (i += 1) {
                const k: f32 = @floatFromInt(@min(i, 7));
                var e: [3]i32 = undefined;
                for (&e) |*x| {
                    const a = r.float();
                    x.* = @intFromFloat(@floor((a - r.float()) * k + 0.5));
                }
                const p = o.add(e[0], e[1], e[2]);
                const s = v.get(p);
                for (q.p) |*t| if (t.s.has(s) and p.y >= t.lo and p.y <= t.hi) {
                    if (!(q.skip <= 0 or q.skip < 1 and r.float() >= q.skip)) {
                        const bare = for (0..6) |j| {
                            if (v.isAir(p.go(@intCast(j), 1))) break true;
                        } else false;
                        if (bare) continue;
                    }
                    v.put(p, t.to);
                    break;
                };
            }
            return true;
        },
        .pile => |*q| {
            if (o.y < v.minY + 5) return false;
            const xr = 2 + r.int(2);
            const zr = 2 + r.int(2);
            const path = d.g.named("minecraft:dirt_path");
            var z = -zr;
            while (z <= zr) : (z += 1) for (0..2) |y| {
                var x = -xr;
                while (x <= xr) : (x += 1) {
                    const a = r.float() * 10.0;
                    if (!(@as(f32, @floatFromInt(x * x + z * z)) <= a - r.float() * 6.0) and !(@as(f64, r.float()) < 0.031)) continue;
                    const p = o.add(x, @intCast(y), z);
                    if (!v.isAir(p)) continue;
                    const b = p.add(0, -1, 0);
                    if (if (v.get(b) == path) r.yes() else v.sturdy(b, 1)) v.put(p, v.sure(q, p));
                }
            };
            return true;
        },
        .spread => |*q| {
            v.put(o, v.sure(&q.s, o));
            var n = q.n.get(r);
            while (n > 0) : (n -= 1) {
                const x = q.xz.get(r);
                const y = q.y.get(r);
                const p = o.add(x, y, q.xz.get(r));
                if (!v.test_(&q.rep, p)) continue;
                var k: u32 = 0;
                for (0..6) |j| k += @intFromBool(v.has(p.go(@intCast(j), 1), q.near));
                if (k == 1) v.put(p, v.sure(&q.s, p));
            }
            return true;
        },
        .steps => |*q| {
            if (!footing(v, q, o)) return false;
            const h = q.h.get(r);
            const reach = @min(h, q.reach.get(r));
            var n = q.n.get(r);
            var any = false;
            while (n > 0) : (n -= 1) {
                const x = r.int(2 * reach + 1) - reach;
                _ = r.int(1);
                const z = r.int(2 * reach + 1) - reach;
                const k = h - ab(x) - ab(z);
                if (k >= 0) any = column(v, q, o.add(x, 0, z), k, q.col.get(r)) or any;
            }
            return any;
        },
        .gate => |q| {
            for (0..45) |i| {
                const x = @as(i32, @intCast(i % 3)) - 1;
                const y = @as(i32, @intCast(i / 3 % 5)) - 2;
                const z = @as(i32, @intCast(i / 15)) - 1;
                const mid = x == 0 and z == 0;
                const s = if (y == 0) (if (mid) q.s else 0) else if (ab(y) == 2 and mid or ab(y) != 2 and (x == 0 or z == 0)) q.rock else 0;
                v.put(o.add(x, y, z), s);
            }
            return true;
        },
        .island => |s| {
            var size = @as(f32, @floatFromInt(r.int(3))) + 4;
            var y: i32 = 0;
            while (size > 0.5) : (y -= 1) {
                var x: i32 = @intFromFloat(@floor(-size));
                const e: i32 = @intFromFloat(@ceil(size));
                while (x <= e) : (x += 1) {
                    var z: i32 = @intFromFloat(@floor(-size));
                    while (z <= e) : (z += 1) if (@as(f32, @floatFromInt(x * x + z * z)) <= (size + 1) * (size + 1)) v.put(o.add(x, y, z), s);
                }
                size -= @as(f32, @floatFromInt(r.int(2))) + 0.5;
            }
            return true;
        },
        .platform => |s| {
            for (0..100) |i| {
                const y = @as(i32, @intCast(i % 4)) - 1;
                v.put(o.add(@as(i32, @intCast(i / 4 % 5)) - 2, y, @as(i32, @intCast(i / 20)) - 2), if (y == -1) s else 0);
            }
            return true;
        },
        .spikes => |q| {
            if (ab(o.x) > 80 or ab(o.z) > 80) return true;
            var a = Legacy.init(v.seed);
            var l = Legacy.init(a.long() & 65535);
            var size: [10]i32 = undefined;
            for (&size, 0..) |*s, i| s.* = @intCast(i);
            var i: usize = 10;
            while (i > 1) : (i -= 1) std.mem.swap(i32, &size[i - 1], &size[@intCast(l.int(@intCast(i)))]);
            for (size, 0..) |s, k| {
                const w = 2.0 * (-std.math.pi + (std.math.pi / 10.0) * @as(f64, @floatFromInt(k)));
                const c = P{ .x = @intFromFloat(@floor(42.0 * @cos(w))), .y = 76 + s * 3, .z = @intFromFloat(@floor(42.0 * @sin(w))) };
                if (c.x >> 4 != o.x >> 4 or c.z >> 4 != o.z >> 4) continue;
                const rad = 2 + @divTrunc(s, 3);
                var x = -rad;
                while (x <= rad) : (x += 1) {
                    var z = -rad;
                    while (z <= rad) : (z += 1) {
                        const in = x * x + z * z <= rad * rad + 1;
                        var y = v.minY;
                        while (y <= c.y + 10) : (y += 1) if (in and y < c.y) v.put(.{ .x = c.x + x, .y = y, .z = c.z + z }, q.s) else if (y > 65) v.put(.{ .x = c.x + x, .y = y, .z = c.z + z }, 0);
                    }
                }
                if (s == 1 or s == 2) for (0..100) |j| {
                    const dx = @as(i32, @intCast(j / 20)) - 2;
                    const dz = @as(i32, @intCast(j / 4 % 5)) - 2;
                    const top = j % 4 == 3;
                    if (ab(dx) != 2 and ab(dz) != 2 and !top) continue;
                    const xe = ab(dx) == 2 or top;
                    const ze = ab(dz) == 2 or top;
                    var b = q.bars;
                    b = d.side[2][@intFromBool(xe and dz != -2)][b];
                    b = d.side[3][@intFromBool(xe and dz != 2)][b];
                    b = d.side[4][@intFromBool(ze and dx != -2)][b];
                    b = d.side[5][@intFromBool(ze and dx != 2)][b];
                    v.put(c.add(dx, @intCast(j % 4), dz), b);
                };
                _ = r.float();
                v.put(c, q.rock);
                v.put(c.add(0, 1, 0), q.fire);
            }
            return true;
        },
        .template => |*q| {
            const k = r.int(q.w[q.w.len - 1]);
            var i: usize = 0;
            while (k >= q.w[i]) i += 1;
            const t = q.t[i];
            const rot = q.rot[i][@intCast(r.int(@intCast(q.rot[i].len)))];
            const hx = @divTrunc(t.size.x, 2);
            const hz = @divTrunc(t.size.z, 2);
            const e = bau.spin(.{ .x = -hx, .y = 0, .z = -hz }, rot);
            const p = o.add(e.x, 0, e.z);
            return bau.put(v, t, p, .{ .rot = rot, .ref = p, .same = true, .procs = q.p });
        },
        .fossil => |*q| {
            const rot: u8 = @intCast(r.int(4));
            const i: usize = @intCast(r.int(@intCast(q.a.len)));
            const s = q.a[i].turned(rot);
            const low = o.add(-@divTrunc(s.x, 2), 0, -@divTrunc(s.z, 2));
            var y = o.y;
            var x: i32 = 0;
            while (x < s.x) : (x += 1) {
                var z: i32 = 0;
                while (z < s.z) : (z += 1) y = @min(y, v.height(5, low.x + x, low.z + z));
            }
            const ty = @max(y - 15 - r.int(10), v.minY + 10);
            const c = q.a[i].zero(.{ .x = low.x, .y = ty, .z = low.z }, rot);
            const b = q.a[i].box(c, rot, .{ .x = 0, .y = 0, .z = 0 }, 0);
            var n: i32 = 0;
            for (0..8) |k| {
                const e = v.get(.{ .x = if (k & 1 != 0) b.b.x else b.a.x, .y = if (k & 2 != 0) b.b.y else b.a.y, .z = if (k & 4 != 0) b.b.z else b.a.z });
                n += @intFromBool(d.ex[e].air or d.ex[e].liquid);
            }
            if (n > q.max) return false;
            _ = bau.put(v, q.a[i], c, .{ .rot = rot, .ref = c, .same = true, .procs = q.pa });
            _ = bau.put(v, q.b[i], c, .{ .rot = rot, .ref = c, .same = true, .procs = q.pb });
            return true;
        },
    }
}
fn clear(v: *V, q: anytype, p: P) bool {
    const s = v.get(p);
    if (q.own.has(s) or q.keep.has(s)) return false;
    for (0..6) |k| if (v.isAir(p.go(@intCast(k), 1)) != (k == 1)) return false;
    return true;
}
fn stem(v: *V, q: anytype, p: P) void {
    var s = q.s;
    for (0..6) |k| {
        const n = v.get(p.go(@intCast(k), 1));
        s = v.d.side[k][@intFromBool(q.near.has(n) or k == 0 and q.on.has(n))][s];
    }
    v.put(p, s);
}
fn alone(v: *V, p: P, but: u8) bool {
    for (dt.plane) |k| if (k != but and !v.isAir(p.go(k, 1))) return false;
    return true;
}
fn branch(v: *V, q: anytype, c: P, o: P, depth: u32) void {
    const r = &v.r;
    const h = r.int(4) + 1 + @as(i32, @intFromBool(depth == 0));
    var i: i32 = 1;
    while (i <= h) : (i += 1) {
        const p = c.add(0, i, 0);
        if (!alone(v, p, 9)) return;
        stem(v, q, p);
        stem(v, q, p.add(0, -1, 0));
    }
    var any = false;
    const top = c.add(0, h, 0);
    if (depth < 4) {
        var n = r.int(4) + @as(i32, @intFromBool(depth == 0));
        while (n > 0) : (n -= 1) {
            const k = dt.plane[@intCast(r.int(4))];
            const p = top.go(k, 1);
            if (ab(p.x - o.x) < 8 and ab(p.z - o.z) < 8 and v.isAir(p) and v.isAir(p.add(0, -1, 0)) and alone(v, p, k ^ 1)) {
                any = true;
                stem(v, q, p);
                stem(v, q, top);
                branch(v, q, p, o, depth + 1);
            }
        }
    }
    if (!any) v.put(top, q.flower);
}
fn fungus(v: *V, q: anytype, o: P) bool {
    const r = &v.r;
    if (!v.has(o.add(0, -1, 0), q.base)) return false;
    var h = r.between(4, 13);
    if (r.int(12) == 0) h *= 2;
    if (!q.planted and o.y + h + 1 >= v.d.g.height) return false;
    const huge = !q.planted and r.float() < 0.06;
    v.put(o, 0);
    const w: i32 = @intFromBool(huge);
    var x = -w;
    while (x <= w) : (x += 1) {
        var z = -w;
        while (z <= w) : (z += 1) {
            const corner = huge and x != 0 and z != 0;
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                const p = o.add(x, y, z);
                if (!v.ex(p).repl and !v.test_(&q.rep, p)) continue;
                if (!corner or r.float() < 0.1) v.put(p, q.stem);
            }
        }
    }
    const hh = @min(r.int(1 + @divTrunc(h, 3)) + 5, h);
    const from = h - hh;
    var y = from;
    while (y <= h) : (y += 1) {
        var n: i32 = if (y < h - r.int(3)) 2 else 1;
        if (hh > 8 and y < from + 4) n = 3;
        n += w;
        x = -n;
        while (x <= n) : (x += 1) {
            var z = -n;
            while (z <= n) : (z += 1) {
                const ex = ab(x) == n;
                const ez = ab(z) == n;
                const in = !ex and !ez and y != h;
                const p = o.add(x, y, z);
                if (!v.ex(p).repl) continue;
                if (y < from + 3) {
                    if (in) continue;
                    if (v.has(p.add(0, -1, 0), q.hats)) v.put(p, q.hat) else if (@as(f64, r.float()) < 0.15) {
                        v.put(p, q.hat);
                        if (q.vines and r.int(11) == 0) hang(v, q, p);
                    }
                    continue;
                }
                const c: [3]f32 = if (in) .{ 0.1, 0.2, 0.1 } else if (ex and ez) .{ 0.01, 0.7, 0.083 } else .{ 5.0E-4, 0.98, 0.07 };
                if (r.float() < c[0]) v.put(p, q.decor) else if (r.float() < c[1]) {
                    v.put(p, q.hat);
                    if (r.float() < if (q.vines) c[2] else 0) hang(v, q, p);
                }
            }
        }
    }
    return true;
}
fn hang(v: *V, q: anytype, o: P) void {
    var p = o.add(0, -1, 0);
    if (!v.isAir(p)) return;
    const r = &v.r;
    var n = r.between(1, 5);
    if (r.int(7) == 0) n *= 2;
    var i: i32 = 0;
    while (i <= n) : (i += 1) {
        if (v.isAir(p)) {
            if (i == n or !v.isAir(p.add(0, -1, 0))) {
                v.put(p, q.vine[@intCast(r.int(3))]);
                return;
            }
            v.put(p, q.body);
        }
        p.y -= 1;
    }
}
fn footing(v: *V, q: anytype, p: P) bool {
    if (!v.test_(&q.rep, p)) return false;
    const s = v.get(p.add(0, -1, 0));
    return !v.d.ex[s].air and !q.not.has(s);
}
fn column(v: *V, q: anytype, o: P, h: i32, reach: i32) bool {
    var any = false;
    var z = -reach;
    while (z <= reach) : (z += 1) {
        var x = -reach;
        while (x <= reach) : (x += 1) {
            const far = ab(x) + ab(z);
            var p = o.add(x, 0, z);
            var k = far;
            if (v.test_(&q.rep, p)) {
                while (p.y > v.minY + 1 and k > 0) : (p.y -= 1) {
                    k -= 1;
                    if (footing(v, q, p)) break;
                } else continue;
            } else {
                while (p.y < v.minY + v.high and k > 0) : (p.y += 1) {
                    k -= 1;
                    const s = v.get(p);
                    if (q.not.has(s)) {
                        k = -1;
                        break;
                    }
                    if (v.d.ex[s].air) break;
                } else continue;
                if (k < 0) continue;
            }
            var n = h - @divTrunc(far, 2);
            while (n >= 0) : (n -= 1) {
                if (v.test_(&q.rep, p)) {
                    v.put(p, v.sure(&q.s, p));
                    any = true;
                } else if (!v.test_(&q.thru, p)) break;
                p.y += 1;
            }
        }
    }
    return any;
}
