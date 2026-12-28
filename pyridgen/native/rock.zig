//! Höhlen, Seen, Eis und andere Gesteinsmerkmale
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const pv = @import("provider.zig");
const dt = @import("data.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const sx = @import("simplex.zig");
const carve = @import("carve.zig");
const J = dt.J;
const P = dt.P;
const V = vw.View;
const Set = dt.Set;
const Prov = dt.Prov;
const Pred = dt.Pred;
const F8 = @Vector(8, f64);
const Lake = struct { fluid: Prov, wall: Prov, on: Pred, open: Pred, rep: Pred, air: u16, ice: u16 };
const Geode = struct { fill: Prov, in: Prov, alt: Prov, mid: Prov, out: Prov, buds: []const u16, keep: *const Set, bad: *const Set, l: [4]f64, crack: f32, base: f64, coff: i32, use: f64, alt0: f64, need: bool, wall: pv.Int, n: pv.Int, off: pv.Int, lo: i32, hi: i32, noise: f64, max: i32, u: *const gr.Use, wmax: i32 };
const Tip = struct {
    base: u16,
    rep: *const Set,
    isBase: *const Set,
    s: [2][5]u16, // Richtung; Spitze, Spitze verbunden, Stumpf, Mitte, Fuß
    held: ?[]const u16 = null, // Fuß als angewachsen
    fn read(d: *dt.Data, b: J, p: ?J, rep: *const Set) !Tip {
        var t: Tip = undefined;
        t.held = null;
        t.base = try d.state(b);
        t.rep = rep;
        t.isBase = try d.merge(&.{ rep, try d.set(.{ .string = dt.Data.base(d.g.states[t.base]) }) }, 0);
        if (p) |q| for (&t.s, 0..) |*o, k| for (o, [_][]const u8{ "tip", "tip_merge", "frustum", "middle", "base" }) |*x, n| {
            x.* = (try d.prop("thickness", n))[(try d.prop("vertical_direction", dt.names6[k]))[try d.state(q)]];
        };
        return t;
    }
    fn put(t: *const Tip, v: *V, p: P) bool {
        if (!v.has(p, t.rep)) return false;
        v.put(p, t.base);
        return true;
    }
    fn grow(t: *const Tip, v: *V, o: P, k: u8, n: i32, merge: bool) void {
        if (!v.has(o.go(k ^ 1, 1), t.isBase)) return;
        var p = o;
        var i = n;
        while (i > 0) : (i -= 1) {
            var s = t.s[k][if (i == 1) @intFromBool(merge) else if (i == 2) 2 else if (i == n) 4 else 3];
            if (i == n) if (t.held) |l| {
                s = l[s];
            };
            v.put(p, v.d.wl[@intFromBool(v.ex(p).water)][s]);
            p = p.go(k, 1);
        }
    }
};
const Large = struct { t: Tip, edge: *const Set, stone: *const Set, range: i32, r: pv.Int, scale: pv.Float, ratio: f32, tite: pv.Float, mite: pv.Float, wind: pv.Float, minR: i32, minB: f32 };
const Cluster = struct { t: Tip, point: *const Set, stone: *const Set, lava: *const Set, water: u16, range: i32, h: pv.Int, r: pv.Int, diff: i32, dev: f32, thick: pv.Int, dens: pv.Float, wet: pv.Float, far: f32, edge: i32, bias: i32, floor: bool, ceil: bool, wetToo: bool };
const Sculk = struct { n: i32, amount: i32, tries: i32, grow: i32, spread: i32, vein: Face, sculk: u16, ends: *const Set, rep: *const Set, repW: *const Set, inhibit: *const Set, sensor: u16, shriek: u16, kind: *const Set, fire: *const Set };
/// Block mit Flächen an den Seiten
const Face = struct {
    s: u16, // ohne Fläche
    own: *const Set,
    has: [6]*const Set,
    fn read(d: *dt.Data, n: J) !Face {
        var f: Face = undefined;
        var s = try d.state(n);
        for (d.side) |a| s = a[0][s];
        f.s = d.wl[0][s];
        f.own = try d.set(.{ .string = dt.Data.base(d.g.states[s]) });
        for (&f.has, 0..) |*o, k| {
            const q = try d.fresh();
            for (d.g.states, 0..) |_, i| if (f.own.has(@intCast(i)) and d.side[k][1][i] == i) q.put(i);
            o.* = q;
        }
        return f;
    }
    fn hold(v: *V, p: P, k: u8) bool {
        return v.sturdy(p.go(k, 1), k ^ 1);
    }
    fn can(f: *const Face, v: *V, p: P, k: u8) bool {
        return !f.has[k].has(v.get(p)) and hold(v, p, k);
    }
    fn put(f: *const Face, v: *V, p: P, k: u8) void {
        const d = v.d;
        const old = v.get(p);
        const s = if (f.own.has(old)) old else d.wl[@intFromBool(d.ex[old].water and d.ex[old].src)][f.s];
        v.put(p, d.side[k][1][s]);
    }
    fn spot(p: P, dir: u8, from: u8, kind: usize) struct { p: P, k: u8 } {
        return switch (kind) {
            0 => .{ .p = p, .k = dir },
            1 => .{ .p = p.go(dir, 1), .k = from },
            else => .{ .p = p.go(dir, 1).go(from, 1), .k = dir ^ 1 },
        };
    }
};
pub const Rock = union(enum) {
    lake: Lake,
    geode: Geode,
    drip: struct { t: Tip, tall: f32, side: f32, r2: f32, r3: f32 },
    cluster: Cluster,
    large: Large,
    grow: struct { f: Face, range: i32, d: []const u8, p: f32, on: *const Set },
    sculk: Sculk,
    magma: struct { range: i32, r: i32, p: f32, s: u16 },
    room: struct { keep: *const Set, air: u16, cob: u16, moss: u16, chest: u16, box: *const Set, spawn: u16 },
    berg: struct { s: u16, snow: u16, ice: *const Set, layer: *const Set, open: *const Set, water: u16 },
    blue: struct { s: u16, own: *const Set, pack: *const Set, open: *const Set },
    spike: struct { s: u16, on: Pred, rep: Pred },
};
fn opt(o: std.json.ObjectMap, k: []const u8, def: f64) f64 {
    return ft.Loader.flt(o, k, def);
}
pub fn read(l: *ft.Loader, t: []const u8, o: std.json.ObjectMap) anyerror!Rock {
    const d = l.d;
    const g = d.g;
    const al = l.al;
    const eq = std.mem.eql;
    const I = struct {
        fn f(a: std.mem.Allocator, q: std.json.ObjectMap, k: []const u8, x: i32, y: i32) !pv.Int {
            if (q.get(k)) |v| return pv.Int.read(a, v);
            return pv.Int.read(a, try std.json.parseFromSliceLeaky(J, a, try std.fmt.allocPrint(a, "{{\"type\":\"minecraft:uniform\",\"min_inclusive\":{d},\"max_inclusive\":{d}}}", .{ x, y }), .{}));
        }
        fn i(q: std.json.ObjectMap, k: []const u8, def: i64) i32 {
            return @intCast(ft.Loader.int(q, k, def));
        }
        fn one(q: *dt.Data, n: []const u8) !*const Set {
            return q.set(.{ .string = n });
        }
        fn many(q: *dt.Data, n: []const []const u8) !*const Set {
            var s: [6]*const Set = undefined;
            for (n, 0..) |x, k| s[k] = try q.set(.{ .string = x });
            return q.merge(s[0..n.len], 0);
        }
        fn or0(q: std.json.ObjectMap, k: []const u8) pv.Float {
            return pv.Float.read(q.get(k).?) catch unreachable;
        }
    };
    const i = I.i;
    if (eq(u8, t, "lake")) return .{ .lake = .{ .fluid = try d.provider(o.get("fluid").?), .wall = try d.provider(o.get("barrier").?), .on = try d.pred(o.get("can_place_feature").?), .open = try d.pred(o.get("can_replace_with_air_or_fluid").?), .rep = try d.pred(o.get("can_replace_with_barrier").?), .air = g.named("minecraft:cave_air"), .ice = g.named("minecraft:ice") } };
    if (eq(u8, t, "geode")) {
        const b = o.get("blocks").?.object;
        const ly = o.get("layers").?.object;
        const c = o.get("crack").?.object;
        const buds = b.get("inner_placements").?.array.items;
        const bs = try al.alloc(u16, buds.len);
        for (bs, buds) |*x, e| x.* = try d.state(e);
        const wall = try I.f(al, o, "outer_wall_distance", 4, 5);
        return .{ .geode = .{ .fill = try d.provider(b.get("filling_provider").?), .in = try d.provider(b.get("inner_layer_provider").?), .alt = try d.provider(b.get("alternate_inner_layer_provider").?), .mid = try d.provider(b.get("middle_layer_provider").?), .out = try d.provider(b.get("outer_layer_provider").?), .buds = bs, .keep = try d.set(b.get("cannot_replace").?), .bad = try d.set(b.get("invalid_blocks").?), .l = .{ opt(ly, "filling", 1.7), opt(ly, "inner_layer", 2.2), opt(ly, "middle_layer", 3.2), opt(ly, "outer_layer", 4.2) }, .crack = @floatCast(opt(c, "generate_crack_chance", 1)), .base = opt(c, "base_crack_size", 2), .coff = i(c, "crack_point_offset", 2), .use = opt(o, "use_potential_placements_chance", 0.35), .alt0 = opt(o, "use_alternate_layer0_chance", 0), .need = ft.Loader.flag(o, "placements_require_layer0_alternate", true), .wall = wall, .wmax = wall.most(), .n = try I.f(al, o, "distribution_points", 3, 4), .off = try I.f(al, o, "point_offset", 1, 2), .lo = i(o, "min_gen_offset", -16), .hi = i(o, "max_gen_offset", 16), .noise = opt(o, "noise_multiplier", 0.05), .max = i(o, "invalid_blocks_threshold", 0), .u = &d.noises.uses.items[d.noises.noises.get("geode") orelse return error.Rauschen] } };
    }
    if (eq(u8, t, "speleothem")) return .{ .drip = .{ .t = try Tip.read(d, o.get("base_block").?, o.get("pointed_block").?, try d.set(o.get("replaceable_blocks").?)), .tall = @floatCast(opt(o, "chance_of_taller_generation", 0.2)), .side = @floatCast(opt(o, "chance_of_directional_spread", 0.7)), .r2 = @floatCast(opt(o, "chance_of_spread_radius2", 0.5)), .r3 = @floatCast(opt(o, "chance_of_spread_radius3", 0.5)) } };
    if (eq(u8, t, "speleothem_cluster")) {
        var tip = try Tip.read(d, o.get("base_block").?, o.get("pointed_block").?, try d.set(o.get("replaceable_blocks").?));
        var mode: []const u8 = "floor_and_ceiling";
        var wetToo = true;
        if (o.get("placement_options")) |e| {
            mode = e.object.get("placement_mode").?.string;
            wetToo = e.object.get("allow_water_placement").?.bool;
            const how = e.object.get("base_block_transformer").?.string;
            if (eq(u8, how, "set_attached")) tip.held = try d.prop("attached", "true") else if (!eq(u8, how, "none")) return error.Zapfen;
        }
        return .{ .cluster = .{ .floor = !eq(u8, mode, "ceiling_only"), .ceil = !eq(u8, mode, "floor_only"), .wetToo = wetToo, .t = tip, .point = try d.merge(&.{ d.waterSet, try I.one(d, dt.Data.base(g.states[try d.state(o.get("base_block").?)])), try I.one(d, dt.Data.base(g.states[try d.state(o.get("pointed_block").?)])) }, 0), .stone = try d.tag("base_stone_overworld"), .lava = try I.one(d, "minecraft:lava"), .water = g.named("minecraft:water"), .range = i(o, "floor_to_ceiling_search_range", 30), .h = try pv.Int.read(al, o.get("height").?), .r = try pv.Int.read(al, o.get("radius").?), .diff = i(o, "max_stalagmite_stalactite_height_diff", 1), .dev = @floatCast(opt(o, "height_deviation", 1)), .thick = try pv.Int.read(al, o.get("speleothem_block_layer_thickness").?), .dens = I.or0(o, "density"), .wet = I.or0(o, "wetness"), .far = @floatCast(opt(o, "chance_of_speleothem_at_max_distance_from_center", 0)), .edge = i(o, "max_distance_from_edge_affecting_chance_of_speleothem", 1), .bias = i(o, "max_distance_from_center_affecting_height_bias", 1) } };
    }
    if (eq(u8, t, "large_speleothem")) {
        const tip = try Tip.read(d, o.get("base_block").?, null, try d.set(o.get("replaceable_blocks").?));
        return .{ .large = .{ .t = tip, .edge = try d.merge(&.{ tip.isBase, try I.one(d, "minecraft:lava") }, 0), .stone = try d.tag("base_stone_overworld"), .range = i(o, "floor_to_ceiling_search_range", 30), .r = try pv.Int.read(al, o.get("column_radius").?), .scale = I.or0(o, "height_scale"), .ratio = pv.num(o.get("max_column_radius_to_cave_height_ratio").?), .tite = I.or0(o, "stalactite_bluntness"), .mite = I.or0(o, "stalagmite_bluntness"), .wind = I.or0(o, "wind_speed"), .minR = i(o, "min_radius_for_wind", 0), .minB = pv.num(o.get("min_bluntness_for_wind").?) } };
    }
    if (eq(u8, t, "multiface_growth")) {
        var k: std.ArrayList(u8) = .empty;
        if (ft.Loader.flag(o, "can_place_on_ceiling", false)) try k.append(al, 1);
        if (ft.Loader.flag(o, "can_place_on_floor", false)) try k.append(al, 0);
        if (ft.Loader.flag(o, "can_place_on_wall", false)) try k.appendSlice(al, &dt.plane);
        return .{ .grow = .{ .f = try Face.read(d, o.get("block").?), .range = i(o, "search_range", 10), .d = k.items, .p = @floatCast(opt(o, "chance_of_spreading", 0.5)), .on = try d.set(o.get("can_be_placed_on").?) } };
    }
    if (eq(u8, t, "sculk_patch")) return .{ .sculk = .{ .n = i(o, "charge_count", 0), .amount = i(o, "amount_per_charge", 0), .tries = i(o, "spread_attempts", 0), .grow = i(o, "growth_rounds", 0), .spread = i(o, "spread_rounds", 0), .vein = try Face.read(d, .{ .string = "minecraft:sculk_vein" }), .sculk = g.named("minecraft:sculk"), .ends = try I.many(d, &.{ "minecraft:sculk", "minecraft:sculk_catalyst", "minecraft:moving_piston" }), .rep = try d.tag("sculk_replaceable"), .repW = try d.tag("sculk_replaceable_world_gen"), .inhibit = try d.tag("sculk_growth_inhibitors"), .sensor = g.named("minecraft:sculk_sensor"), .shriek = (try d.prop("can_summon", "true"))[g.named("minecraft:sculk_shrieker")], .kind = try I.many(d, &.{ "minecraft:sculk", "minecraft:sculk_vein" }), .fire = try d.tag("fire") } };
    if (eq(u8, t, "underwater_magma")) return .{ .magma = .{ .range = i(o, "floor_search_range", 1), .r = i(o, "placement_radius_around_floor", 0), .p = pv.num(o.get("placement_probability_per_valid_position").?), .s = g.named("minecraft:magma_block") } };
    if (eq(u8, t, "monster_room")) return .{ .room = .{ .keep = try d.tag("features_cannot_replace"), .air = g.named("minecraft:cave_air"), .cob = g.named("minecraft:cobblestone"), .moss = g.named("minecraft:mossy_cobblestone"), .chest = g.named("minecraft:chest"), .box = try I.many(d, &.{ "minecraft:chest", "minecraft:spawner" }), .spawn = g.named("minecraft:spawner") } };
    if (eq(u8, t, "iceberg")) return .{ .berg = .{ .s = try d.state(o.get("state").?), .snow = g.named("minecraft:snow_block"), .ice = try I.many(d, &.{ "minecraft:packed_ice", "minecraft:snow_block", "minecraft:blue_ice" }), .layer = try I.one(d, "minecraft:snow"), .open = try d.merge(&.{ d.air, try I.many(d, &.{ "minecraft:snow_block", "minecraft:ice", "minecraft:water" }) }, 0), .water = g.named("minecraft:water") } };
    if (eq(u8, t, "blue_ice")) return .{ .blue = .{ .s = g.named("minecraft:blue_ice"), .own = try I.one(d, "minecraft:blue_ice"), .pack = try I.one(d, "minecraft:packed_ice"), .open = try d.merge(&.{ d.air, try I.many(d, &.{ "minecraft:packed_ice", "minecraft:ice", "minecraft:water" }) }, 0) } };
    if (eq(u8, t, "spike")) return .{ .spike = .{ .s = try d.state(o.get("state").?), .on = try d.pred(o.get("can_place_on").?), .rep = try d.pred(o.get("can_replace").?) } };
    return error.Art;
}
/// Kisten und Käfige verbrauchen in Java Zufall, wenn der Blockinhalt anlegbar ist
pub var contents = true;
fn empty(v: *V, p: P) bool {
    const s = v.get(p);
    return v.d.ex[s].air or v.d.waterSet.has(s);
}
fn dry(v: *V, p: P) bool {
    return v.isAir(p);
}
fn hollow(v: *V, p: P) bool {
    const s = v.get(p);
    return v.d.ex[s].air or v.d.ex[s].liquid;
}
const Col = struct { lo: ?i32, hi: ?i32 };
/// Boden und Decke einer Säule; edge null: alles außerhalb gilt
fn column(v: *V, o: P, range: i32, comptime in: fn (*V, P) bool, edge: ?*const Set) ?Col {
    if (!in(v, o)) return null;
    var c: [2]?i32 = undefined;
    for (&c, 0..) |*e, k| {
        var p = o;
        var i: i32 = 1;
        while (i < range and in(v, p)) : (i += 1) p = p.go(@intCast(k), 1);
        e.* = if (if (edge) |s| v.has(p, s) else !in(v, p)) p.y else null;
    }
    return .{ .lo = c[0], .hi = c[1] };
}
fn wet(v: *V, p: P) bool {
    return v.has(p, v.d.waterSet);
}
pub fn place(v: *V, f: *const Rock, o: P) bool {
    const r = &v.r;
    const d = v.d;
    switch (f.*) {
        .lake => |*q| return lake(v, q, o),
        .geode => |*q| return geode(v, q, o),
        .drip => |*q| {
            const a = v.has(o.add(0, 1, 0), q.t.isBase);
            const b = v.has(o.add(0, -1, 0), q.t.isBase);
            const k: u8 = if (a and b) @intFromBool(!r.yes()) else if (a) 0 else if (b) 1 else return false;
            const w = o.go(k ^ 1, 1);
            _ = q.t.put(v, w);
            for (dt.plane) |e| if (!(r.float() > q.side)) {
                var p = w.go(e, 1);
                _ = q.t.put(v, p);
                if (r.float() > q.r2) continue;
                p = p.go(@intCast(r.int(6)), 1);
                _ = q.t.put(v, p);
                if (r.float() > q.r3) continue;
                p = p.go(@intCast(r.int(6)), 1);
                _ = q.t.put(v, p);
            };
            const h: i32 = if (r.float() < q.tall and empty(v, o.go(k, 1))) 2 else 1;
            q.t.grow(v, o, k, h, false);
            return true;
        },
        .cluster => |*q| return cluster(v, q, o),
        .large => |*q| return large(v, q, o),
        .grow => |*q| {
            if (!empty(v, o)) return false;
            var a: [6]u8 = undefined;
            const l = a[0..q.d.len];
            @memcpy(l, q.d);
            r.shuffle(u8, l);
            if (sprout(v, q, o, l)) |x| if (x) return true;
            for (l) |k| {
                var b: [6]u8 = undefined;
                var n: usize = 0;
                for (q.d) |e| if (e != k ^ 1) {
                    b[n] = e;
                    n += 1;
                };
                r.shuffle(u8, b[0..n]);
                // Minecraft prüft in jedem Schritt denselben Nachbarn
                const p = o.go(k, 1);
                const s = v.get(p);
                if (!empty(v, p) and !q.f.own.has(s)) continue;
                if (sprout(v, q, p, b[0..n])) |x| if (x) return true;
            }
            return false;
        },
        .sculk => |*q| return sculk(v, q, o),
        .magma => |*q| {
            const c = column(v, o, q.range, wet, null) orelse return false;
            const y = c.lo orelse return false;
            var any = false;
            var z = -q.r;
            while (z <= q.r) : (z += 1) {
                var dy = -q.r;
                while (dy <= q.r) : (dy += 1) {
                    var x = -q.r;
                    while (x <= q.r) : (x += 1) if (r.float() < q.p) {
                        const p = P{ .x = o.x + x, .y = y + dy, .z = o.z + z };
                        if (empty(v, p) or !v.ex(p.add(0, -1, 0)).opaque_) continue;
                        const shut = for (dt.plane) |k| {
                            if (!v.ex(p.go(k, 1)).opaque_) break false;
                        } else true;
                        if (!shut) continue;
                        v.put(p, q.s);
                        any = true;
                    };
                }
            }
            return any;
        },
        .room => return room(v, &f.room, o),
        .berg => return berg(v, &f.berg, o),
        .blue => |*q| {
            if (o.y > v.sea - 1 or !wet(v, o) and !wet(v, o.add(0, -1, 0))) return false;
            const near = for (1..6) |k| {
                if (v.has(o.go(@intCast(k), 1), q.pack)) break true;
            } else false;
            if (!near) return false;
            v.put(o, q.s);
            for (0..200) |_| {
                const a = r.int(5);
                const y = a - r.int(6);
                const n = if (y < 2) 3 + @divTrunc(y, 2) else 3;
                if (n < 1) continue;
                const x = r.int(n) - r.int(n);
                const p = o.add(x, y, r.int(n) - r.int(n));
                if (v.has(p, q.open)) for (0..6) |k| if (v.has(p.go(@intCast(k), 1), q.own)) {
                    v.put(p, q.s);
                    break;
                };
            }
            return true;
        },
        .spike => |*q| {
            var c = o;
            while (v.isAir(c) and c.y > v.minY + 2) c.y -= 1;
            if (!v.test_(&q.on, c)) return false;
            c.y += r.int(4);
            const h = r.int(4) + 7;
            const w = @divTrunc(h, 4) + r.int(2);
            if (w > 1 and r.int(60) == 0) c.y += 10 + r.int(30);
            const set = struct {
                fn set(x: *V, s: anytype, p: P) bool {
                    if (!x.isAir(p) and !x.test_(&s.rep, p)) return false;
                    x.put(p, s.s);
                    return true;
                }
            }.set;
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                const sc = (1.0 - @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h))) * @as(f32, @floatFromInt(w));
                const n: i32 = @intFromFloat(@ceil(sc));
                var x = -n;
                while (x <= n) : (x += 1) {
                    const dx = @as(f32, @floatFromInt(@abs(x))) - 0.25;
                    var z = -n;
                    while (z <= n) : (z += 1) {
                        const dz = @as(f32, @floatFromInt(@abs(z))) - 0.25;
                        if ((x != 0 or z != 0) and dx * dx + dz * dz > sc * sc) continue;
                        if ((x == -n or x == n or z == -n or z == n) and r.float() > 0.75) continue;
                        _ = set(v, q, c.add(x, y, z));
                        if (y != 0 and n > 1) _ = set(v, q, c.add(x, -y, z));
                    }
                }
            }
            const n = std.math.clamp(w - 1, 0, 1);
            var x = -n;
            while (x <= n) : (x += 1) {
                var z = -n;
                while (z <= n) : (z += 1) {
                    var p = c.add(x, -1, z);
                    var run: i32 = if (x != 0 and z != 0) r.int(5) else 50;
                    while (p.y > 50) {
                        if (!set(v, q, p) and v.get(p) != q.s) break;
                        p.y -= 1;
                        run -= 1;
                        if (run <= 0) {
                            p.y -= r.int(5) + 1;
                            run = r.int(5);
                        }
                    }
                }
            }
            return true;
        },
    }
    _ = d;
}
/// null: kein Halt gefunden, false: Fläche schon belegt
fn sprout(v: *V, q: anytype, o: P, l: []const u8) ?bool {
    const r = &v.r;
    for (l) |k| if (v.has(o.go(k, 1), q.on)) {
        if (!q.f.can(v, o, k)) return false;
        q.f.put(v, o, k);
        if (r.float() < q.p) {
            var a = [6]u8{ 0, 1, 2, 3, 4, 5 };
            r.shuffle(u8, &a);
            const has = v.get(o);
            for (a) |e| {
                if (dt.axis[e] == dt.axis[k] or q.f.has[e].has(has)) continue;
                const done = for (0..3) |t| {
                    const s = Face.spot(o, e, k, t);
                    const x = v.get(s.p);
                    if ((v.d.ex[x].air or q.f.own.has(x) or v.d.waterSet.has(x) and v.d.ex[x].src) and q.f.can(v, s.p, s.k)) {
                        q.f.put(v, s.p, s.k);
                        break true;
                    }
                } else false;
                if (done) break;
            }
        }
        return true;
    };
    return null;
}
fn lake(v: *V, q: *const Lake, at: P) bool {
    const r = &v.r;
    const d = v.d;
    if (at.y <= v.minY + 4) return false;
    const o = at.add(-8, -4, -8);
    var grid: [2048]bool = @splat(false);
    const n = r.int(4) + 4;
    for (0..@intCast(n)) |_| {
        const xr = r.double() * 6.0 + 3.0;
        const yr = r.double() * 4.0 + 2.0;
        const zr = r.double() * 6.0 + 3.0;
        const xp = r.double() * (16.0 - xr - 2.0) + 1.0 + xr / 2.0;
        const yp = r.double() * (8.0 - yr - 4.0) + 2.0 + yr / 2.0;
        const zp = r.double() * (16.0 - zr - 2.0) + 1.0 + zr / 2.0;
        for (1..15) |x| for (1..15) |z| for (1..7) |y| {
            const a = (@as(f64, @floatFromInt(x)) - xp) / (xr / 2.0);
            const b = (@as(f64, @floatFromInt(y)) - yp) / (yr / 2.0);
            const c = (@as(f64, @floatFromInt(z)) - zp) / (zr / 2.0);
            if (a * a + b * b + c * c < 1.0) grid[(x * 16 + z) * 8 + y] = true;
        };
    }
    const fluid = v.sure(&q.fluid, at);
    const rim = struct {
        fn f(g: *const [2048]bool, i: usize) bool {
            const x = i >> 7;
            const z = i >> 3 & 15;
            const y = i & 7;
            return !g[i] and (x < 15 and g[i + 128] or x > 0 and g[i - 128] or z < 15 and g[i + 8] or z > 0 and g[i - 8] or y < 7 and g[i + 1] or y > 0 and g[i - 1]);
        }
        fn p(b: P, i: usize) P {
            return b.add(@intCast(i >> 7), @intCast(i & 7), @intCast(i >> 3 & 15));
        }
    };
    for (0..2048) |i| if (rim.f(&grid, i)) {
        const p = rim.p(o, i);
        const s = v.get(p);
        if (i & 7 >= 4) {
            if (d.ex[s].liquid) return false;
        } else if (!d.ex[s].solid and s != fluid) return false;
        if (!v.test_(&q.on, p)) return false;
    };
    for (0..2048) |i| if (grid[i]) {
        const p = rim.p(o, i);
        if (v.test_(&q.open, p)) v.put(p, if (i & 7 >= 4) q.air else fluid);
    };
    const wall = v.sure(&q.wall, at);
    if (!d.ex[wall].air) for (0..2048) |i| if (rim.f(&grid, i) and (i & 7 < 4 or r.int(2) != 0)) {
        const p = rim.p(o, i);
        if (v.ex(p).solid and v.test_(&q.rep, p)) v.put(p, wall);
    };
    if (d.ex[fluid].water) for (0..16) |x| for (0..16) |z| {
        const p = o.add(@intCast(x), 4, @intCast(z));
        const s = v.get(p);
        if (d.waterSet.has(s) and d.ex[s].src and sx.freezing(&d.g.biomes.items[v.biome(p)], p.x, p.y, p.z, v.sea) and v.test_(&q.open, p)) v.put(p, q.ice);
    };
    return true;
}
fn geode(v: *V, q: *const Geode, o: P) bool {
    const r = &v.r;
    const d = v.d;
    const n: usize = @intCast(q.n.get(r));
    var pt: [32]struct { p: P, w: f64 } = undefined;
    const adj = @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(q.wmax));
    const air = 1.0 / @sqrt(q.l[0]);
    const in = 1.0 / @sqrt(q.l[1] + adj);
    const mid = 1.0 / @sqrt(q.l[2] + adj);
    const out = 1.0 / @sqrt(q.l[3] + adj);
    const size = 1.0 / @sqrt(q.base + r.double() / 2.0 + (if (n > 3) adj else 0.0));
    const crack = r.float() < q.crack;
    var bad: i32 = 0;
    for (0..n) |i| {
        const x = q.wall.get(r);
        const y = q.wall.get(r);
        const p = o.add(x, y, q.wall.get(r));
        const s = v.get(p);
        if (d.ex[s].air or q.bad.has(s)) {
            bad += 1;
            if (bad > q.max) return false;
        }
        pt[i] = .{ .p = p, .w = @floatFromInt(q.off.get(r)) };
    }
    var cp: [3]P = undefined;
    if (crack) {
        const k = r.int(4);
        const c: i32 = @intCast(n * 2 + 1);
        const x = if (k == 0 or k == 2) c else 0;
        const z = if (k == 1 or k == 2) c else 0;
        cp = .{ o.add(x, 7, z), o.add(x, 5, z), o.add(x, 1, z) };
    }
    const Pot = struct {
        threadlocal var l: [8192]P = undefined;
    };
    var pots: usize = 0;
    const nf: f64 = @floatFromInt(n);
    const set = struct {
        fn f(w: *V, g: *const Geode, p: P, s: u16) void {
            if (!w.has(p, g.keep)) w.put(p, s);
        }
    }.f;
    // Das Rauschen ändert sich langsam: auf einem groben Gitter schätzen und nur rechnen, wo es zählt
    const GS = 4;
    const GN = 16;
    var grid: [GN][GN][GN]f32 = undefined;
    const cells: usize = @min(GN - 1, @as(usize, @intCast(@divTrunc(q.hi - q.lo, GS) + 1)));
    for (0..cells + 1) |gz| for (0..cells + 1) |gy| for (0..2) |h| {
        const ix: @Vector(8, i32) = @as(@Vector(8, i32), @splat(o.x + q.lo + @as(i32, @intCast(h * 8 * GS)))) + std.simd.iota(i32, 8) * @as(@Vector(8, i32), @splat(GS));
        if (h * 8 <= cells) grid[gz][gy][h * 8 ..][0..8].* = ev.sumNoise(q.u, @floatFromInt(ix), @splat(@floatFromInt(o.y + q.lo + @as(i32, @intCast(gy * GS)))), @splat(@floatFromInt(o.z + q.lo + @as(i32, @intCast(gz * GS)))));
    };
    const strict = @import("feature.zig").strict;
    const F = @Vector(8, f32);
    var top: f32 = -9;
    if (!strict) for (0..cells + 1) |gz| for (0..cells + 1) |gy| for (0..cells + 1) |gx| {
        top = @max(top, grid[gz][gy][gx]);
    };
    const amp: f32 = @floatCast(q.noise * nf);
    const cut: f32 = @floatCast(out);
    const steps = comptime blk: {
        var f: [8]f32 = undefined;
        for (0..8) |i| f[i] = @as(f32, @floatFromInt(i)) / GS;
        break :blk f;
    };
    var z = q.lo;
    while (z <= q.hi) : (z += 1) {
        var y = q.lo;
        while (y <= q.hi) : (y += 1) {
            var line: [GN]f32 = undefined;
            var rest: [32]f32 = undefined;
            if (!strict) {
                // Ganze Zeile zu weit weg?
                var most: f32 = 0;
                for (pt[0..n], rest[0..n]) |e, *t| {
                    const dy: f32 = @floatFromInt(o.y + y - e.p.y);
                    const dz: f32 = @floatFromInt(o.z + z - e.p.z);
                    t.* = dy * dy + dz * dz + @as(f32, @floatCast(e.w));
                    most += 1 / @sqrt(t.*);
                }
                if (most + top * amp < cut) continue;
                const gz: usize = @intCast(@divTrunc(z - q.lo, GS));
                const gy: usize = @intCast(@divTrunc(y - q.lo, GS));
                const tz = @as(f32, @floatFromInt(@mod(z - q.lo, GS))) / GS;
                const ty = @as(f32, @floatFromInt(@mod(y - q.lo, GS))) / GS;
                const L = @Vector(GN, f32);
                const k = .{ (1 - tz) * (1 - ty), (1 - tz) * ty, tz * (1 - ty), tz * ty };
                line = @as(L, grid[gz][gy]) * @as(L, @splat(k[0])) + @as(L, grid[gz][gy + 1]) * @as(L, @splat(k[1])) +
                    @as(L, grid[gz + 1][gy]) * @as(L, @splat(k[2])) + @as(L, grid[gz + 1][gy + 1]) * @as(L, @splat(k[3]));
            }
            var x0 = q.lo;
            while (x0 <= q.hi) : (x0 += 8) {
                const b = o.add(x0, y, z);
                if (!strict) {
                    const fx = @as(F, @splat(@floatFromInt(b.x - o.x))) + std.simd.iota(f32, 8);
                    var near: F = @splat(0);
                    for (pt[0..n], rest[0..n]) |e, t| {
                        const dx = fx - @as(F, @splat(@floatFromInt(e.p.x - o.x)));
                        near += @as(F, @splat(1)) / @sqrt(dx * dx + @as(F, @splat(t)));
                    }
                    if (@reduce(.Max, near) + top * amp < cut) continue;
                    const g: usize = @intCast(@divTrunc(x0 - q.lo, GS));
                    const l0 = line[g];
                    const l1 = line[g + 1];
                    const l2 = if (g + 2 < GN) line[g + 2] else l1;
                    const lo4: F = @splat(l0);
                    const hi4: F = @splat(l1);
                    const f: F = steps;
                    const na = @select(f32, f < @as(F, @splat(1)), lo4 + (hi4 - lo4) * f, hi4 + (@as(F, @splat(l2)) - hi4) * (f - @as(F, @splat(1)))) * @as(F, @splat(@floatCast(q.noise)));
                    const sh8 = near + na * @as(F, @splat(@floatCast(nf)));
                    var m: u32 = @as(u8, @bitCast(sh8 >= @as(F, @splat(cut))));
                    m &= (@as(u32, 1) << @intCast(@min(8, q.hi - x0 + 1))) - 1;
                    if (m == 0) continue;
                    var gap: F = @splat(0);
                    if (crack) for (cp) |e| {
                        const dx = fx - @as(F, @splat(@floatFromInt(e.x - o.x)));
                        const dy: f32 = @floatFromInt(b.y - e.y);
                        const dz: f32 = @floatFromInt(b.z - e.z);
                        gap += @as(F, @splat(1)) / @sqrt(dx * dx + @as(F, @splat(dy * dy + dz * dz + @as(f32, @floatFromInt(q.coff))))) + na;
                    };
                    const ga: [8]f32 = gap;
                    const sa: [8]f32 = sh8;
                    while (m != 0) : (m &= m - 1) {
                        const i = @ctz(m);
                        const p = b.add(@intCast(i), 0, 0);
                        const sh = sa[i];
                        if (sh >= air) {
                            set(v, q, p, v.sure(&q.fill, p));
                        } else if (crack and ga[i] >= size) {
                            set(v, q, p, 0);
                        } else if (sh >= in) {
                            const alt = r.float() < q.alt0;
                            set(v, q, p, v.sure(if (alt) &q.alt else &q.in, p));
                            if ((!q.need or alt) and r.float() < q.use and pots < Pot.l.len) {
                                Pot.l[pots] = p;
                                pots += 1;
                            }
                        } else set(v, q, p, v.sure(if (sh >= mid) &q.mid else &q.out, p));
                    }
                    continue;
                }
                const ix: @Vector(8, i32) = @as(@Vector(8, i32), @splat(b.x)) + std.simd.iota(i32, 8);
                const fx: F8 = @floatFromInt(ix);
                var sum: F8 = @splat(0);
                for (pt[0..n]) |e| {
                    const dx = fx - @as(F8, @splat(@floatFromInt(e.p.x)));
                    const dy: f64 = @floatFromInt(b.y - e.p.y);
                    const dz: f64 = @floatFromInt(b.z - e.p.z);
                    sum += @as(F8, @splat(1)) / @sqrt(dx * dx + @as(F8, @splat(dy * dy + dz * dz + e.w)));
                }
                const gz: usize = @intCast(@divTrunc(z - q.lo, GS));
                const gy: usize = @intCast(@divTrunc(y - q.lo, GS));
                const gx: usize = @intCast(@divTrunc(x0 - q.lo, GS));
                var est: f32 = -9;
                for (gz..gz + 2) |k| for (gy..gy + 2) |j| {
                    est = @max(est, @reduce(.Max, @as(@Vector(3, f32), grid[k][j][gx..][0..3].*)));
                };
                if (@reduce(.Max, sum) + (est + 0.1) * q.noise * nf < out) continue;
                const noise = @as(F8, ev.sumNoise(q.u, fx, @splat(@floatFromInt(b.y)), @splat(@floatFromInt(b.z)))) * @as(F8, @splat(q.noise));
                const sa: [8]f64 = sum;
                const na: [8]f64 = noise;
                for (0..@intCast(@min(8, q.hi - x0 + 1))) |i| {
                    const p = b.add(@intCast(i), 0, 0);
                    const sh = sa[i] + nf * na[i];
                    if (sh < out) continue;
                    if (sh >= air) {
                        set(v, q, p, v.sure(&q.fill, p));
                        continue;
                    }
                    if (crack) {
                        var c: f64 = 0;
                        for (cp) |e| {
                            const dx: f64 = @floatFromInt(p.x - e.x);
                            const dy: f64 = @floatFromInt(p.y - e.y);
                            const dz: f64 = @floatFromInt(p.z - e.z);
                            c += 1.0 / @sqrt(dx * dx + dy * dy + dz * dz + @as(f64, @floatFromInt(q.coff))) + na[i];
                        }
                        if (c >= size) {
                            set(v, q, p, 0);
                            continue;
                        }
                    }
                    if (sh >= in) {
                        const alt = r.float() < q.alt0;
                        set(v, q, p, v.sure(if (alt) &q.alt else &q.in, p));
                        if ((!q.need or alt) and r.float() < q.use and pots < Pot.l.len) {
                            Pot.l[pots] = p;
                            pots += 1;
                        }
                    } else set(v, q, p, v.sure(if (sh >= mid) &q.mid else &q.out, p));
                }
            }
        }
    }
    for (Pot.l[0..pots]) |p| {
        const s = q.buds[@intCast(r.int(@intCast(q.buds.len)))];
        for (0..6) |k| {
            const at = p.go(@intCast(k), 1);
            const e = v.ex(at);
            if (e.air or wet(v, at) and e.src) {
                set(v, q, at, d.wl[@intFromBool(e.src and e.water)][d.face[k][s]]);
                break;
            }
        }
    }
    return true;
}
fn cluster(v: *V, q: *const Cluster, o: P) bool {
    const r = &v.r;
    if (!empty(v, o)) return false;
    const h = q.h.get(r);
    const wetness = q.wet.get(r);
    const dens = q.dens.get(r);
    const xr = q.r.get(r);
    const zr = q.r.get(r);
    const H = struct {
        fn get(c: *const Cluster, w: *V, a: i32, dn: f32, max: i32) i32 {
            if (w.r.float() > dn) return 0;
            const t = @min(1.0, @as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(c.bias)));
            const half = @as(f64, @floatFromInt(max)) / 2.0;
            const mean: f32 = @floatCast(half + t * (0.0 - half));
            return @intFromFloat(std.math.clamp(mean + @as(f32, @floatCast(w.r.gauss())) * c.dev, 0.0, @as(f32, @floatFromInt(max))));
        }
        fn room(c: *const Cluster, w: *V, p: P, k: u8, n: i32) i32 {
            var m: i32 = 0;
            while (m < n and (if (c.wetToo) empty(w, p.go(k, m)) else w.isAir(p.go(k, m)))) m += 1;
            return m;
        }
        fn side(c: *const Cluster, w: *V, p: P) bool {
            const s = w.get(p);
            return c.stone.has(s) or w.d.ex[s].water;
        }
        fn pool(c: *const Cluster, w: *V, p: P) bool {
            if (w.has(p, c.point) or w.ex(p.add(0, 1, 0)).water) return false;
            for (dt.plane) |k| if (!side(c, w, p.go(k, 1))) return false;
            return side(c, w, p.add(0, -1, 0));
        }
    };
    var dx = -xr;
    while (dx <= xr) : (dx += 1) {
        var dz = -zr;
        while (dz <= zr) : (dz += 1) {
            const ax: i32 = @intCast(@abs(dx));
            const az: i32 = @intCast(@abs(dz));
            const t = std.math.clamp(@as(f32, @floatFromInt(@min(xr - ax, zr - az))) / @as(f32, @floatFromInt(q.edge)), 0.0, 1.0);
            const chance: f64 = q.far + t * (1.0 - q.far);
            const p = o.add(dx, 0, dz);
            var c = (if (q.wetToo) column(v, p, q.range, empty, null) else column(v, p, q.range, dry, null)) orelse continue;
            if (!q.wetToo) {
                if (c.lo) |e| if (empty(v, .{ .x = p.x, .y = e, .z = p.z })) {
                    c.lo = null;
                };
                if (c.hi) |e| if (empty(v, .{ .x = p.x, .y = e, .z = p.z })) {
                    c.hi = null;
                };
            }
            const most = if (!(q.floor and q.ceil) and c.lo != null and c.hi != null) @min(h, c.hi.? - c.lo.? - 1) else h;
            if (!q.floor) c.lo = null;
            if (!q.ceil) c.hi = null;
            if (c.lo == null and c.hi == null) continue;
            const y = struct {
                fn f(a: P, b: i32) P {
                    return .{ .x = a.x, .y = b, .z = a.z };
                }
            }.f;
            if (r.float() < wetness and c.lo != null and H.pool(q, v, y(p, c.lo.?))) {
                v.put(y(p, c.lo.?), q.water);
                c.lo = c.lo.? - 1;
            }
            const a = r.double() < chance;
            var up: i32 = 0;
            if (c.hi != null and a and !v.has(y(p, c.hi.?), q.lava)) {
                const th = q.thick.get(r);
                var i: i32 = 0;
                while (i < th and q.t.put(v, y(p, c.hi.? + i))) i += 1;
                up = H.get(q, v, ax + az, dens, if (c.lo) |f| @min(h, c.hi.? - f) else most);
            }
            const b = r.double() < chance;
            var dn: i32 = 0;
            if (c.lo != null and b and !v.has(y(p, c.lo.?), q.lava)) {
                const th = q.thick.get(r);
                var i: i32 = 0;
                while (i < th and q.t.put(v, y(p, c.lo.? - i))) i += 1;
                dn = if (c.hi != null) @max(0, up + r.between(-q.diff, q.diff)) else H.get(q, v, ax + az, dens, most);
            }
            if (c.hi != null and c.lo != null and c.hi.? - up <= c.lo.? + dn) {
                const lo = @max(c.hi.? - up, c.lo.? + 1);
                const hi = @min(c.lo.? + dn, c.hi.? - 1);
                const m = r.between(lo, hi + 1);
                up = c.hi.? - m;
                dn = m - 1 - c.lo.?;
            }
            if (c.hi) |e| up = H.room(q, v, y(p, e - 1), 0, up);
            if (c.lo) |e| dn = H.room(q, v, y(p, e + 1), 1, dn);
            const merge = r.yes() and up > 0 and dn > 0 and c.hi != null and c.lo != null and up + dn == c.hi.? - c.lo.? - 1;
            if (c.hi) |e| q.t.grow(v, y(p, e - 1), 0, up, merge);
            if (c.lo) |e| q.t.grow(v, y(p, e + 1), 1, dn, merge);
        }
    }
    return true;
}
const Cone = struct {
    p: P,
    up: bool,
    r: i32,
    b: f64,
    s: f64,
    fn height(c: *const Cone, x: f64) i32 {
        const rf: f64 = @floatFromInt(c.r);
        const q = @max(x, c.b) / rf * 0.384;
        const a = 0.75 * std.math.pow(f64, q, 1.3333333333333333);
        const b = std.math.pow(f64, q, 0.6666666666666666);
        const e = 0.3333333333333333 * @log(q);
        return @intFromFloat(@max(c.s * (a - b - e), 0.0) / 0.384 * rf);
    }
};
const Wind = struct {
    y: i32 = 0,
    s: ?[2]f64 = null,
    max: i32 = 0,
    fn at(w: *const Wind, p: P) P {
        const s = w.s orelse return p;
        const dy: f64 = @floatFromInt(w.y - p.y);
        const f = struct {
            fn f(a: f64, m: i32) i32 {
                return std.math.clamp(@as(i32, @intFromFloat(@floor(a))), -m, m);
            }
        }.f;
        return p.add(f(s[0] * dy, w.max), 0, f(s[1] * dy, w.max));
    }
};
fn large(v: *V, q: *const Large, o: P) bool {
    const r = &v.r;
    if (!empty(v, o)) return false;
    const c = column(v, o, q.range, empty, q.edge) orelse return false;
    const lo = c.lo orelse return false;
    const hi = c.hi orelse return false;
    if (hi - lo - 1 < 4) return false;
    const mx = std.math.clamp(@as(i32, @intFromFloat(@as(f32, @floatFromInt(hi - lo - 1)) * q.ratio)), q.r.least(), q.r.most());
    const rad = r.between(q.r.least(), mx);
    var l: [2]Cone = undefined;
    for (&l, 0..) |*e, i| {
        e.* = .{ .p = .{ .x = o.x, .y = if (i == 0) hi - 1 else lo + 1, .z = o.z }, .up = i == 1, .r = rad, .b = (if (i == 0) &q.tite else &q.mite).get(r), .s = undefined };
        e.s = q.scale.get(r);
    }
    var w = Wind{};
    if (rad >= q.minR and l[0].b >= q.minB and l[1].b >= q.minB) {
        const speed = q.wind.get(r);
        const a = r.float() * @as(f32, std.math.pi);
        w = .{ .y = o.y, .max = 16 - rad, .s = .{ carve.cos(a) * speed, carve.sin(a) * speed } };
    }
    const stone = struct {
        fn f(x: *V, p: P, n: i32) bool {
            if (hollow(x, p)) return false;
            const nf: f32 = @floatFromInt(n);
            var a: f32 = 0;
            while (a < @as(f32, std.math.pi * 2.0)) : (a += 6.0 / nf) {
                if (hollow(x, p.add(@intFromFloat(carve.cos(a) * nf), 0, @intFromFloat(carve.sin(a) * nf)))) return false;
            }
            return true;
        }
    }.f;
    var ok: [2]bool = .{ false, false };
    for (&l, &ok) |*e, *k| find: while (e.r > 1) : (e.r = @divTrunc(e.r, 2)) {
        var p = e.p;
        const n = @min(10, e.height(0));
        var i: i32 = 0;
        while (i < n) : (i += 1) {
            const x = v.ex(p);
            if (x.lava and x.liquid) break :find;
            if (stone(v, w.at(p), e.r)) {
                e.p = p;
                k.* = true;
                break :find;
            }
            p.y += if (e.up) -1 else 1;
        }
    };
    for (&l, ok) |*e, k| if (k) {
        var dx = -e.r;
        while (dx <= e.r) : (dx += 1) {
            var dz = -e.r;
            while (dz <= e.r) : (dz += 1) {
                const far = @sqrt(@as(f32, @floatFromInt(dx * dx + dz * dz)));
                if (far > @as(f32, @floatFromInt(e.r))) continue;
                var h = e.height(far);
                if (h <= 0) continue;
                if (@as(f64, r.float()) < 0.2) h = @intFromFloat(@as(f32, @floatFromInt(h)) * (r.float() * (@as(f32, 1.0) - 0.8) + 0.8));
                var p = e.p.add(dx, 0, dz);
                var out = false;
                const top = if (e.up) v.height(4, p.x, p.z) else std.math.maxInt(i32);
                var i: i32 = 0;
                while (i < h and p.y < top) : (i += 1) {
                    const at = w.at(p);
                    if (hollow(v, at)) {
                        out = true;
                        v.put(at, q.t.base);
                    } else if (out and v.has(at, q.stone)) break;
                    p.y += if (e.up) 1 else -1;
                }
            }
        }
    };
    return true;
}
const near18 = blk: {
    var l: [18]P = undefined;
    var n = 0;
    for (0..3) |z| for (0..3) |y| for (0..3) |x| {
        if ((x == 1 or y == 1 or z == 1) and !(x == 1 and y == 1 and z == 1)) {
            l[n] = .{ .x = @as(i32, x) - 1, .y = @as(i32, y) - 1, .z = @as(i32, z) - 1 };
            n += 1;
        }
    };
    break :blk l;
};
const Ader = struct {
    v: *V,
    q: *const Sculk,
    fn into(a: Ader, from: P, p: P, k: u8) bool {
        const v = a.v;
        const x = v.get(p);
        const e = v.d.ex[x];
        if (e.fluid and !e.water or a.q.fire.has(x)) return false;
        if (!e.repl and !e.air and !a.q.vein.own.has(x)) return false;
        if (a.q.vein.has[k].has(x)) return false;
        if (v.has(p.go(k, 1), a.q.ends)) return false;
        if (from.far(p) == 2 and v.sturdy(from.go(k ^ 1, 1), k)) return false;
        return a.q.vein.can(v, p, k);
    }
    /// von allen Flächen in alle Richtungen
    fn all(a: Ader, s: u16, p: P, kinds: usize) bool {
        const f = &a.q.vein;
        const other = !f.own.has(s);
        var any = false;
        // Voller Block in einer Richtung: dorthin geht weder dieselbe Ebene noch um die Ecke
        const d = a.v.d;
        const e0 = d.ex[s];
        const here = e0.repl or e0.air or !other;
        var shut: u8 = 0;
        for (0..6) |to| {
            const x = a.v.get(p.go(@intCast(to), 1));
            const e = d.ex[x];
            if (e.cube and !e.repl and !e.air and !f.own.has(x)) shut |= @as(u8, 1) << @intCast(to);
        }
        for (0..6) |from| if (other or f.has[from].has(s)) for (0..6) |to| {
            if (dt.axis[from] == dt.axis[to] or !other and f.has[to].has(s)) continue;
            const closed = shut >> @intCast(to) & 1 != 0;
            if (closed and !here) continue;
            for (@intFromBool(!here)..if (closed) @min(kinds, 1) else kinds) |t| {
                const c = Face.spot(p, @intCast(to), @intCast(from), t);
                if (a.into(p, c.p, c.k)) {
                    f.put(a.v, c.p, c.k);
                    any = true;
                    break;
                }
            }
        };
        return any;
    }
    fn done(a: Ader, s0: u16, p: P) void {
        const f = &a.q.vein;
        if (!f.own.has(s0)) return;
        const d = a.v.d;
        var s = s0;
        for (0..6) |k| if (f.has[k].has(s) and a.v.get(p.go(@intCast(k), 1)) == a.q.sculk) {
            s = d.side[k][0][s];
        };
        if (s == d.wl[0][f.s] or s == d.wl[1][f.s]) s = if (d.ex[s].water) d.g.named("minecraft:water") else 0;
        a.v.put(p, s);
    }
    fn turn(a: Ader, p: P) bool {
        const f = &a.q.vein;
        const s = a.v.get(p);
        var l = [6]u8{ 0, 1, 2, 3, 4, 5 };
        a.v.r.shuffle(u8, &l);
        for (l) |k| if (f.has[k].has(s)) {
            const b = p.go(k, 1);
            if (!a.v.has(b, a.q.repW)) continue;
            a.v.put(b, a.q.sculk);
            _ = a.all(a.q.sculk, b, 3);
            for (0..6) |e| if (e != k ^ 1) {
                const c = b.go(@intCast(e), 1);
                a.done(a.v.get(c), c);
            };
            return true;
        };
        return false;
    }
    fn move(a: Ader, p: P, o: P) ?P {
        const v = a.v;
        if (!@import("feature.zig").strict) return a.moveFast(p, o);
        var l = near18;
        v.r.shuffle(P, &l);
        var best: ?P = null;
        for (l) |e| {
            const c = p.add(e.x, e.y, e.z);
            if ((o.x - c.x) * (o.x - c.x) + (o.z - c.z) * (o.z - c.z) > 144) continue;
            const s = v.get(c);
            if (!a.q.kind.has(s)) continue;
            if (p.far(c) != 1) {
                const X: u8 = if (e.x < 0) 4 else 5;
                const Y: u8 = if (e.y < 0) 0 else 1;
                const Z: u8 = if (e.z < 0) 2 else 3;
                const w: [2]u8 = if (e.x == 0) .{ Y, Z } else if (e.y == 0) .{ X, Z } else .{ X, Y };
                if (v.sturdy(p.go(w[0], 1), w[0] ^ 1) and v.sturdy(p.go(w[1], 1), w[1] ^ 1)) continue;
            }
            best = c;
            if (a.q.vein.own.has(s)) {
                const root = for (0..6) |k| {
                    if (a.q.vein.has[k].has(s) and v.has(c.go(@intCast(k), 1), a.q.rep)) break true;
                } else false;
                if (root) break;
            }
        }
        return best;
    }
    /// Gleiche Verteilung ohne Mischen: ein zufälliger Platz mit verankerter Ader, sonst irgendein gültiger
    fn moveFast(a: Ader, p: P, o: P) ?P {
        const v = a.v;
        var ok: u32 = 0;
        var root: u32 = 0;
        for (near18, 0..) |e, i| {
            const c = p.add(e.x, e.y, e.z);
            const s = v.get(c);
            if (!a.q.kind.has(s)) continue;
            if ((o.x - c.x) * (o.x - c.x) + (o.z - c.z) * (o.z - c.z) > 144) continue;
            const bit = @as(u32, 1) << @intCast(i);
            ok |= bit;
            if (a.q.vein.own.has(s)) for (0..6) |k| {
                if (a.q.vein.has[k].has(s) and v.has(c.go(@intCast(k), 1), a.q.rep)) {
                    root |= bit;
                    break;
                }
            };
        }
        for ([2]u32{ root, ok & ~root }) |set0| {
            var set = set0;
            while (set != 0) {
                var n = v.r.int(@popCount(set));
                var m = set;
                while (n > 0) : (n -= 1) m &= m - 1;
                const i = @ctz(m);
                set &= ~(@as(u32, 1) << @intCast(i));
                const e = near18[i];
                const c = p.add(e.x, e.y, e.z);
                if (p.far(c) != 1) {
                    const X: u8 = if (e.x < 0) 4 else 5;
                    const Y: u8 = if (e.y < 0) 0 else 1;
                    const Z: u8 = if (e.z < 0) 2 else 3;
                    const w: [2]u8 = if (e.x == 0) .{ Y, Z } else if (e.y == 0) .{ X, Z } else .{ X, Y };
                    if (v.sturdy(p.go(w[0], 1), w[0] ^ 1) and v.sturdy(p.go(w[1], 1), w[1] ^ 1)) continue;
                }
                return c;
            }
        }
        return null;
    }
};
fn sculk(v: *V, q: *const Sculk, o: P) bool {
    const d = v.d;
    const s0 = v.get(o);
    if (!q.kind.has(s0)) {
        if (!d.ex[s0].air and !(d.waterSet.has(s0) and d.ex[s0].src)) return false;
        const near = for (0..6) |k| {
            if (v.ex(o.go(@intCast(k), 1)).cube) break true;
        } else false;
        if (!near) return false;
    }
    const a = Ader{ .v = v, .q = q };
    const Cur = struct { p: P, c: i32, wait: i32 = 0, age: i32 = 1, f: ?u8 = null };
    var round: i32 = 0;
    while (round < q.spread + q.grow) : (round += 1) {
        var l: [32]Cur = undefined;
        var n: usize = 0;
        for (0..@intCast(q.n)) |_| {
            var c = q.amount;
            while (c > 0) : (c -= 1000) if (n < 32) {
                l[n] = .{ .p = o, .c = @min(c, 1000) };
                n += 1;
            };
        }
        const veins = round < q.spread;
        for (0..@intCast(q.tries)) |_| {
            var m: usize = 0;
            for (0..n) |i| {
                var c = l[i];
                step(a, &c, o, veins);
                if (c.c > 0) {
                    l[m] = c;
                    m += 1;
                }
            }
            n = m;
        }
    }
    return true;
}
fn step(a: Ader, c: anytype, o: P, veins: bool) void {
    const v = a.v;
    const q = a.q;
    const d = v.d;
    const r = &v.r;
    if (c.wait > 0) {
        c.wait -= 1;
        return;
    }
    var s = v.get(c.p);
    const kind = struct {
        fn f(x: *const Sculk, t: u16) u8 {
            return if (t == x.sculk) 2 else if (x.vein.own.has(t)) 1 else 0;
        }
    }.f;
    var k = kind(q, s);
    if (veins) {
        const ok = if (k != 0) a.all(s, c.p, 3) else if (c.f) |f| if (f != 0) blk: {
            if (!d.ex[s].air and !d.ex[s].water) break :blk false;
            var t = q.vein.s;
            for (0..6) |e| if (f >> @intCast(e) & 1 != 0 and Face.hold(v, c.p, @intCast(e))) {
                t = d.side[e][1][t];
            };
            if (t == q.vein.s) break :blk false;
            v.put(c.p, d.wl[@intFromBool(d.ex[s].fluid)][t]);
            break :blk true;
        } else a.all(s, c.p, 3) else a.all(s, c.p, 1);
        if (ok and k != 2) {
            s = v.get(c.p);
            k = kind(q, s);
        }
    }
    // Ladung verbrauchen
    switch (k) {
        0 => if (c.age <= 0) {
            c.c = 0;
        },
        1 => if (veins and a.turn(c.p)) {
            c.c -= 1;
        } else if (r.int(5) == 0) {
            c.c = @divTrunc(c.c, 2);
        },
        else => if (r.int(5) == 0) {
            const dx = c.p.x - o.x;
            const dy = c.p.y - o.y;
            const dz = c.p.z - o.z;
            const d2 = dx * dx + dy * dy + dz * dz;
            const close = d2 < 1;
            const up = c.p.add(0, 1, 0);
            if (!close and room4(v, q, up)) {
                if (r.int(50) < c.c) {
                    const g = if (r.int(11) == 0) q.shriek else q.sensor;
                    v.put(up, d.wl[@intFromBool(v.ex(up).fluid)][g]);
                }
                c.c = @max(0, c.c - 50);
            } else if (r.int(10) == 0) {
                const w = @as(f32, @floatCast(@sqrt(@as(f64, @floatFromInt(d2))))) - 1;
                c.c -= if (close) 1 else @max(1, @as(i32, @intFromFloat(@as(f32, @floatFromInt(c.c)) * @min(1.0, w * w / 529.0) * 0.5)));
            }
        },
    }
    if (c.c <= 0) return if (k == 1) a.done(s, c.p);
    const to = a.move(c.p, o);
    if (k == 1) a.done(s, c.p);
    c.p = to orelse {
        c.c = 0;
        return;
    };
    s = v.get(c.p);
    if (q.kind.has(s)) {
        var f: u8 = 0;
        for (0..6) |e| if (q.vein.has[e].has(s)) {
            f |= @as(u8, 1) << @intCast(e);
        };
        c.f = f;
    }
    c.age = if (k == 0) @max(c.age - 1, 0) else 1;
    c.wait = 1;
}
fn room4(v: *V, q: *const Sculk, p: P) bool {
    if (!v.isAir(p) and !wet(v, p)) return false;
    var n: i32 = 0;
    var y: i32 = 0;
    while (y <= 2) : (y += 1) {
        var z: i32 = -4;
        while (z <= 4) : (z += 1) {
            var x: i32 = -4;
            while (x <= 4) : (x += 1) if (v.has(p.add(x, y - 1, z), q.inhibit)) {
                n += 1;
                if (n > 2) return false;
            };
        }
    }
    return true;
}
fn room(v: *V, q: anytype, o: P) bool {
    const r = &v.r;
    const xr = r.int(2) + 2;
    const zr = r.int(2) + 2;
    const mx = xr + 1;
    const mz = zr + 1;
    var holes: i32 = 0;
    var x = -mx;
    while (x <= mx) : (x += 1) {
        var y: i32 = -1;
        while (y <= 4) : (y += 1) {
            var z = -mz;
            while (z <= mz) : (z += 1) {
                const p = o.add(x, y, z);
                if ((y == -1 or y == 4) and !v.ex(p).solid) return false;
                if ((x == -mx or x == mx or z == -mz or z == mz) and y == 0 and v.isAir(p) and v.isAir(p.add(0, 1, 0))) holes += 1;
            }
        }
    }
    if (holes < 1 or holes > 5) return false;
    const set = struct {
        fn f(w: *V, k: *const Set, p: P, s: u16) void {
            if (!w.has(p, k)) w.put(p, s);
        }
    }.f;
    x = -mx;
    while (x <= mx) : (x += 1) {
        var y: i32 = 3;
        while (y >= -1) : (y -= 1) {
            var z = -mz;
            while (z <= mz) : (z += 1) {
                const p = o.add(x, y, z);
                const s = v.get(p);
                if (x == -mx or y == -1 or z == -mz or x == mx or z == mz) {
                    if (p.y >= v.minY and !v.ex(p.add(0, -1, 0)).solid) v.put(p, q.air) else if (v.d.ex[s].solid and v.d.block[s] != v.d.block[q.chest]) set(v, q.keep, p, if (y == -1 and r.int(4) != 0) q.moss else q.cob);
                } else if (!q.box.has(s)) set(v, q.keep, p, q.air);
            }
        }
    }
    for (0..2) |_| for (0..3) |_| {
        const cx = r.int(xr * 2 + 1) - xr;
        const p = o.add(cx, 0, r.int(zr * 2 + 1) - zr);
        if (!v.isAir(p)) continue;
        var n: i32 = 0;
        var k: u8 = 2;
        var full: i32 = 0;
        for (dt.plane) |e| {
            const w = v.ex(p.go(e, 1));
            n += @intFromBool(w.solid);
            if (w.opaque_) {
                full += 1;
                k = e ^ 1;
            }
        }
        if (n != 1) continue;
        set(v, q.keep, p, v.d.face[if (full == 1) k else 2][q.chest]);
        if (contents) _ = r.long();
        break;
    };
    set(v, q.keep, o, q.spawn);
    if (contents) _ = r.int(4);
    return true;
}
const Berg = struct {
    fn sq(a: i32) f64 {
        return @floatFromInt(a * a);
    }
    fn ceil(a: f32) i32 {
        return @intFromFloat(@ceil(a / 2.0));
    }
    fn round(r: anytype, y: i32, h: i32, w: i32) i32 {
        const k = 3.5 - r.float();
        const hf: f32 = @floatFromInt(h);
        const wf: f32 = @floatFromInt(w);
        var s = (1.0 - @as(f32, @floatCast(sq(y))) / (hf * k)) * wf;
        if (h > 15 + r.int(5)) {
            const t = if (y < 3 + r.int(6)) @divTrunc(y, 2) else y;
            s = (1.0 - @as(f32, @floatFromInt(t)) / (hf * k * 0.4)) * wf;
        }
        return ceil(s);
    }
    fn oval(y: i32, h: i32, w: i32) i32 {
        return ceil((1.0 - @as(f32, @floatCast(sq(y))) / @as(f32, @floatFromInt(h))) * @as(f32, @floatFromInt(w)));
    }
    fn steep(r: anytype, y: i32, h: i32, w: i32) i32 {
        const k = 1.0 + r.float() / 2.0;
        return ceil((1.0 - @as(f32, @floatFromInt(y)) / (@as(f32, @floatFromInt(h)) * k)) * @as(f32, @floatFromInt(w)));
    }
    fn dist(x: i32, z: i32, a: i32, c: i32, sc: [2]f64) f64 {
        const xf: f64 = @floatFromInt(x);
        const zf: f64 = @floatFromInt(z);
        const p = (xf * sc[1] - zf * sc[0]) / @as(f64, @floatFromInt(a));
        const q = (xf * sc[0] + zf * sc[1]) / @as(f64, @floatFromInt(c));
        return p * p + q * q - 1.0;
    }
};
fn berg(v: *V, q: anytype, at: P) bool {
    const r = &v.r;
    const o = P{ .x = at.x, .y = v.sea, .z = at.z };
    const snow = r.double() > 0.7;
    const ang = r.double() * 2.0 * std.math.pi;
    const sc = [2]f64{ @sin(ang), @cos(ang) };
    const ea = 11 - r.int(5);
    const ec = 3 + r.int(3);
    const oval = r.double() > 0.7;
    var h = if (oval) r.int(6) + 6 else r.int(15) + 3;
    if (!oval and r.double() > 0.9) h += r.int(19) + 7;
    const deep = @min(h + r.int(11), 18);
    const w0 = h + r.int(7);
    const w = @min(w0 - r.int(5), 11);
    const a = if (oval) ea else 11;
    const set = struct {
        fn f(x: *V, b: anytype, p: P, hd: i32, hh: i32, ov: bool, sn: bool) void {
            const s = x.get(p);
            if (!b.open.has(s)) return;
            const e = !ov or x.r.double() > 0.05;
            const white = sn and !x.d.waterSet.has(s) and @as(f64, @floatFromInt(hd)) <= @as(f64, @floatFromInt(x.r.int(@max(1, @divTrunc(hh, if (ov) @as(i32, 3) else 2))))) + @as(f64, @floatFromInt(hh)) * 0.6 and e;
            x.put(p, if (white) b.snow else b.s);
        }
    }.f;
    for ([_]bool{ true, false }) |top| {
        const hh = if (top) h else deep;
        var x = -a;
        while (x < a) : (x += 1) {
            var z = -a;
            while (z < a) : (z += 1) {
                var y: i32 = if (top) 0 else -1;
                while (if (top) y < h else y > -deep) : (y += if (top) 1 else -1) {
                    const rad = if (!top) Berg.steep(r, -y, deep, w) else if (oval) Berg.oval(y, h, w) else Berg.round(r, y, h, w);
                    const na: i32 = if (oval and !top) @intFromFloat(@ceil(@as(f32, @floatFromInt(a)) * (1.0 - @as(f32, @floatCast(Berg.sq(y))) / (@as(f32, @floatFromInt(deep)) * 8.0)))) else a;
                    if (!(top and oval) and x >= rad) continue;
                    var dist: f64 = undefined;
                    if (oval) {
                        const c = if (y > 0 and hh - y <= 3) ec - (4 - (hh - y)) else ec;
                        dist = Berg.dist(x, z, na, c, sc);
                    } else {
                        const off = 10.0 * std.math.clamp(r.float(), 0.2, 0.8) / @as(f32, @floatFromInt(rad));
                        dist = @as(f64, off) + Berg.sq(x) + Berg.sq(z) - Berg.sq(rad);
                    }
                    if (!(dist < 0)) continue;
                    const cmp: f64 = if (oval) -0.5 else @floatFromInt(-6 - r.int(3));
                    if (dist > cmp and r.double() > 0.9) continue;
                    set(v, q, o.add(x, y, z), hh - y, hh, oval, snow);
                }
            }
        }
        if (!top) break;
        const m = if (oval) ea else @divTrunc(w, 2);
        x = -m;
        while (x <= m) : (x += 1) {
            var z = -m;
            while (z <= m) : (z += 1) {
                var y: i32 = 0;
                while (y <= h) : (y += 1) {
                    const p = o.add(x, y, z);
                    const s = v.get(p);
                    const ice = q.ice.has(s);
                    if (!ice and !q.layer.has(s)) continue;
                    if (v.isAir(p.add(0, -1, 0))) {
                        v.put(p, 0);
                        v.put(p.add(0, 1, 0), 0);
                    } else if (ice) {
                        var n: i32 = 0;
                        for (dt.plane) |k| n += @intFromBool(!v.has(p.go(k, 1), q.ice));
                        if (n >= 3) v.put(p, 0);
                    }
                }
            }
        }
    }
    if (!(if (oval) r.double() > 0.1 else r.double() > 0.7)) return true;
    const sx1: i32 = if (r.yes()) -1 else 1;
    const sz1: i32 = if (r.yes()) -1 else 1;
    const half = @divTrunc(w, 2);
    var off: [2]i32 = undefined;
    for (&off) |*e| {
        e.* = r.int(@max(half - 2, 1));
        if (r.yes()) e.* = half + 1 - r.int(@max(w - half - 1, 1));
    }
    if (oval) off = @splat(r.int(@max(ea - 5, 1)));
    const lx = sx1 * off[0];
    const lz = sz1 * off[1];
    const an = if (oval) ang + std.math.pi / 2.0 else r.double() * 2.0 * std.math.pi;
    const cs = [2]f64{ @sin(an), @cos(an) };
    const cut = struct {
        fn f(x: *V, b: anytype, c: P, n: i32, y: i32, under: bool, l: [2]i32, s: [2]f64, xa: i32, xc: i32) void {
            const aa = n + 1 + @divTrunc(xa, 3);
            const cc = @min(n - 3, 3) + @divTrunc(xc, 2) - 1;
            var dx = -aa;
            while (dx < aa) : (dx += 1) {
                var dz = -aa;
                while (dz < aa) : (dz += 1) if (Berg.dist(dx - l[0], dz - l[1], aa, cc, s) < 0) {
                    const p = c.add(dx, y, dz);
                    if (!x.has(p, b.ice)) continue;
                    x.put(p, if (under) b.water else 0);
                    if (!under and x.has(p.add(0, 1, 0), b.layer)) x.put(p.add(0, 1, 0), 0);
                };
            }
        }
    }.f;
    var y: i32 = 0;
    while (y < h - 3) : (y += 1) cut(v, q, o, Berg.round(r, y, h, w), y, false, .{ lx, lz }, cs, ea, ec);
    y = -1;
    while (y > -h + r.int(5)) : (y -= 1) cut(v, q, o, Berg.steep(r, -y, h, w), y, true, .{ lx, lz }, cs, ea, ec);
    return true;
}
