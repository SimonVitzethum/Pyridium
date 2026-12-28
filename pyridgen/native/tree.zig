//! Bäume: Stämme, Kronen, Wurzeln, Schmuck
const std = @import("std");
const pv = @import("provider.zig");
const dt = @import("data.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const carve = @import("carve.zig");
const J = dt.J;
const P = dt.P;
const V = vw.View;
const Prov = dt.Prov;
const Set = dt.Set;
const Obj = std.json.ObjectMap;
const Trunk = union(enum) {
    straight,
    fancy,
    fork,
    giant,
    jungle,
    dark,
    cherry: struct { n: pv.Int, len: pv.Int, a: [2]i32, end: pv.Int },
    bend: struct { min: i32, len: pv.Int },
    poplar: struct { up: pv.Int, n: pv.Int },
    up: struct { steps: pv.Int, p: f32, len: pv.Int, through: *const Set },
};
const Crown = union(enum) {
    acacia,
    blob: i32,
    bush: i32,
    fancy: i32,
    cherry: struct { h: pv.Int, wide: f32, corner: f32, hang: f32, more: f32 },
    dark,
    jungle: i32,
    pineBig: pv.Int,
    pine: pv.Int,
    poplar: struct { h: pv.Int, hole: f32 },
    spread: struct { h: pv.Int, n: i32 },
    spruce: pv.Int,
};
const Root = struct { off: pv.Int, s: Prov, above: ?Prov, chance: f32, through: *const Set, muddy: *const Set, mud: Prov, wide: i32, len: i32, skew: f32 };
pub const Deco = union(enum) {
    ground: Prov,
    leaves: struct { p: f32, xz: i32, y: i32, s: Prov, free: i32, d: []const u8 },
    logs: struct { p: f32, s: Prov, d: []const u8 },
    hive: struct { p: f32, s: u16 },
    cocoa: struct { p: f32, s: [3]u16 },
    heart: struct { p: f32, s: u16 },
    vines: struct { p: f32, s: u16 },
    moss: struct { leaf: f32, trunk: f32, ground: f32, body: u16, tip: u16, f: ?*const ft.Placed },
    litter: struct { n: i32, r: i32, h: i32, s: Prov },
    shelf: struct { p: f32, s: [2]u16 },
    trunkVine: u16,
};
pub const Tree = struct {
    log: Prov,
    leaf: Prov,
    under: Prov,
    trunk: Trunk,
    h: [3]i32,
    crown: Crown,
    r: pv.Int,
    off: pv.Int,
    root: ?Root,
    size: [6]i32, // Grenze, obere Grenze, unten, Mitte, oben; kleinste gekappte Höhe
    three: bool,
    deco: []const Deco,
    vines: bool,
};
pub const Fallen = struct { trunk: Prov, len: pv.Int, stump: []const Deco, log: []const Deco };
fn kind(v: J) []const u8 {
    return dt.short(v.object.get("type").?.string);
}
const eq = std.mem.eql;
pub fn decos(l: *ft.Loader, v: J) anyerror![]const Deco {
    const a = v.array.items;
    const out = try l.al.alloc(Deco, a.len);
    const d = l.d;
    const g = d.g;
    for (out, a) |*x, e| {
        const o = e.object;
        const t = kind(e);
        const p = if (o.get("probability")) |q| pv.num(q) else 0;
        const dirs = if (o.get("directions")) |q| blk: {
            const r = try l.al.alloc(u8, q.array.items.len);
            for (r, q.array.items) |*y, z| y.* = try dt.dir(z.string);
            break :blk r;
        } else &.{};
        const i = ft.Loader.int;
        x.* = if (eq(u8, t, "alter_ground")) .{ .ground = try d.provider(o.get("provider").?) } else if (eq(u8, t, "attached_to_leaves")) .{ .leaves = .{ .p = p, .xz = @intCast(i(o, "exclusion_radius_xz", 0)), .y = @intCast(i(o, "exclusion_radius_y", 0)), .s = try d.provider(o.get("block_provider").?), .free = @intCast(i(o, "required_empty_blocks", 1)), .d = dirs } } else if (eq(u8, t, "attached_to_logs")) .{ .logs = .{ .p = p, .s = try d.provider(o.get("block_provider").?), .d = dirs } } else if (eq(u8, t, "beehive")) .{ .hive = .{ .p = p, .s = d.face[3][g.named("minecraft:bee_nest")] } } else if (eq(u8, t, "cocoa")) .{ .cocoa = .{ .p = p, .s = .{ (try d.prop("age", "0"))[g.named("minecraft:cocoa")], (try d.prop("age", "1"))[g.named("minecraft:cocoa")], (try d.prop("age", "2"))[g.named("minecraft:cocoa")] } } } else if (eq(u8, t, "creaking_heart")) .{ .heart = .{ .p = p, .s = (try d.prop("natural", "true"))[(try d.prop("creaking_heart_state", "dormant"))[g.named("minecraft:creaking_heart")]] } } else if (eq(u8, t, "leave_vine")) .{ .vines = .{ .p = p, .s = g.named("minecraft:vine") } } else if (eq(u8, t, "pale_moss")) .{ .moss = .{ .leaf = pv.num(o.get("leaves_probability").?), .trunk = pv.num(o.get("trunk_probability").?), .ground = pv.num(o.get("ground_probability").?), .body = (try d.prop("tip", "false"))[g.named("minecraft:pale_hanging_moss")], .tip = (try d.prop("tip", "true"))[g.named("minecraft:pale_hanging_moss")], .f = blk: {
            const r = try l.al.create(ft.Placed);
            r.* = .{ .mods = &.{}, .f = try l.feat(.{ .string = "minecraft:pale_moss_patch" }) };
            break :blk r;
        } } } else if (eq(u8, t, "place_on_ground")) .{ .litter = .{ .n = @intCast(i(o, "tries", 128)), .r = @intCast(i(o, "radius", 2)), .h = @intCast(i(o, "height", 1)), .s = try d.provider(o.get("block_state_provider").?) } } else if (eq(u8, t, "shelf_mushroom")) .{ .shelf = .{ .p = p, .s = .{ (try d.prop("age", "0"))[g.named("minecraft:shelf_mushroom")], (try d.prop("age", "1"))[g.named("minecraft:shelf_mushroom")] } } } else if (eq(u8, t, "trunk_vine")) .{ .trunkVine = g.named("minecraft:vine") } else return error.Schmuck;
    }
    return out;
}
pub fn read(l: *ft.Loader, o: Obj) anyerror!Tree {
    const d = l.d;
    const al = l.al;
    const I = struct {
        fn f(a: std.mem.Allocator, q: Obj, k: []const u8) !pv.Int {
            return pv.Int.read(a, q.get(k) orelse return error.Baumwert);
        }
        fn i(q: Obj, k: []const u8, def: i64) i32 {
            return @intCast(ft.Loader.int(q, k, def));
        }
        fn range(q: J) [2]i32 {
            return .{ @intCast(q.object.get("min_inclusive").?.integer), @intCast(q.object.get("max_inclusive").?.integer) };
        }
    };
    const tv = o.get("trunk_placer").?;
    const to = tv.object;
    const t = kind(tv);
    if (to.get("trunk_width")) |e| {
        const one = if (e == .object) eq(u8, kind(e), "constant") and e.object.get("value").?.integer == 1 else e.integer == 1;
        if (!one) return error.Stammbreite;
    }
    const trunk: Trunk = if (eq(u8, t, "straight_trunk_placer")) .straight else if (eq(u8, t, "fancy_trunk_placer")) .fancy else if (eq(u8, t, "forking_trunk_placer")) .fork else if (eq(u8, t, "giant_trunk_placer")) .giant else if (eq(u8, t, "mega_jungle_trunk_placer")) .jungle else if (eq(u8, t, "dark_oak_trunk_placer")) .dark else if (eq(u8, t, "cherry_trunk_placer")) .{ .cherry = .{ .n = try I.f(al, to, "branch_count"), .len = try I.f(al, to, "branch_horizontal_length"), .a = I.range(to.get("branch_start_offset_from_top").?), .end = try I.f(al, to, "branch_end_offset_from_top") } } else if (eq(u8, t, "bending_trunk_placer")) .{ .bend = .{ .min = I.i(to, "min_height_for_leaves", 1), .len = try I.f(al, to, "bend_length") } } else if (eq(u8, t, "poplar_trunk_placer")) .{ .poplar = .{ .up = try I.f(al, to, "trunk_height_above_branches"), .n = try I.f(al, to, "branch_amount") } } else if (eq(u8, t, "upwards_branching_trunk_placer")) .{ .up = .{ .steps = try I.f(al, to, "extra_branch_steps"), .p = pv.num(to.get("place_branch_per_log_probability").?), .len = try I.f(al, to, "extra_branch_length"), .through = try d.set(to.get("can_grow_through").?) } } else return error.Stamm;
    const cv = o.get("foliage_placer").?;
    const co = cv.object;
    const c = kind(cv);
    const has = struct {
        fn f(n: []const u8, k: []const u8) bool {
            return eq(u8, n[0 .. n.len - "_foliage_placer".len], k);
        }
    }.f;
    const crown: Crown = if (has(c, "acacia")) .acacia else if (has(c, "blob")) .{ .blob = I.i(co, "height", 0) } else if (has(c, "bush")) .{ .bush = I.i(co, "height", 0) } else if (has(c, "fancy")) .{ .fancy = I.i(co, "height", 0) } else if (has(c, "cherry")) .{ .cherry = .{ .h = try I.f(al, co, "height"), .wide = pv.num(co.get("wide_bottom_layer_hole_chance").?), .corner = pv.num(co.get("corner_hole_chance").?), .hang = pv.num(co.get("hanging_leaves_chance").?), .more = pv.num(co.get("hanging_leaves_extension_chance").?) } } else if (has(c, "dark_oak")) .dark else if (has(c, "jungle")) .{ .jungle = I.i(co, "height", 0) } else if (has(c, "mega_pine")) .{ .pineBig = try I.f(al, co, "crown_height") } else if (has(c, "pine")) .{ .pine = try I.f(al, co, "height") } else if (has(c, "poplar")) .{ .poplar = .{ .h = try I.f(al, co, "height"), .hole = pv.num(co.get("side_hole_chance").?) } } else if (has(c, "random_spread")) .{ .spread = .{ .h = try I.f(al, co, "foliage_height"), .n = I.i(co, "leaf_placement_attempts", 0) } } else if (has(c, "spruce")) .{ .spruce = try I.f(al, co, "trunk_height") } else return error.Krone;
    const so = o.get("minimum_size").?.object;
    const three = eq(u8, kind(o.get("minimum_size").?), "three_layers_feature_size");
    var root: ?Root = null;
    if (o.get("root_placer")) |rv| {
        const ro = rv.object;
        const m = (ro.get("mangrove_root_placement") orelse return error.Wurzel).object;
        const ab = ro.get("above_root_placement");
        root = .{ .off = try I.f(al, ro, "trunk_offset_y"), .s = try d.provider(ro.get("root_provider").?), .above = if (ab) |q| try d.provider(q.object.get("above_root_provider").?) else null, .chance = if (ab) |q| pv.num(q.object.get("above_root_placement_chance").?) else 0, .through = try d.set(m.get("can_grow_through").?), .muddy = try d.set(m.get("muddy_roots_in").?), .mud = try d.provider(m.get("muddy_roots_provider").?), .wide = I.i(m, "max_root_width", 8), .len = I.i(m, "max_root_length", 15), .skew = pv.num(m.get("random_skew_chance").?) };
    }
    return .{ .log = try d.provider(o.get("trunk_provider").?), .leaf = try d.provider(o.get("foliage_provider").?), .under = try d.provider(o.get("below_trunk_provider").?), .trunk = trunk, .h = .{ I.i(to, "base_height", 0), I.i(to, "height_rand_a", 0), I.i(to, "height_rand_b", 0) }, .crown = crown, .r = try I.f(al, co, "radius"), .off = try I.f(al, co, "offset"), .root = root, .size = .{ I.i(so, "limit", 1), I.i(so, "upper_limit", 1), I.i(so, "lower_size", 0), I.i(so, "middle_size", 1), I.i(so, "upper_size", 1), I.i(so, "min_clipped_height", -1) }, .three = three, .deco = try decos(l, o.get("decorators") orelse J{ .array = .init(al) }), .vines = ft.Loader.flag(o, "ignore_vines", false) };
}
/// Reihenfolge einer Java-Menge von Positionen, ohne Doppelte; gibt die neue Zahl zurück
pub fn order(l: []P) usize {
    const S = struct {
        threadlocal var slot: [16384]struct { gen: u32, p: P } = undefined;
        threadlocal var gen: u32 = 0;
        threadlocal var key: [8192]u64 = undefined;
        threadlocal var old: [8192]P = undefined;
    };
    S.gen +%= 1;
    if (S.gen == 0) {
        for (&S.slot) |*s| s.gen = 0;
        S.gen = 1;
    }
    var n: usize = 0;
    for (l) |p| {
        const h = hash(p);
        var i = h *% 0x9e3779b1 >> 18;
        while (S.slot[i].gen == S.gen and !S.slot[i].p.eq(p)) i = (i + 1) & 16383;
        if (S.slot[i].gen == S.gen) continue;
        S.slot[i] = .{ .gen = S.gen, .p = p };
        l[n] = p;
        n += 1;
        if (n == 8192) break;
    }
    var cap: u32 = 16;
    while (n > cap / 4 * 3) cap *= 2;
    for (l[0..n], 0..) |p, i| {
        S.key[i] = @as(u64, hash(p) & (cap - 1)) << 32 | i;
        S.old[i] = p;
    }
    std.sort.pdq(u64, S.key[0..n], {}, std.sort.asc(u64));
    for (l[0..n], S.key[0..n]) |*o, k| o.* = S.old[@as(u32, @truncate(k))];
    return n;
}
fn hash(p: P) u32 {
    const h: u32 = @bitCast((p.y +% p.z *% 31) *% 31 +% p.x);
    return h ^ h >> 16;
}
fn byHeight(_: void, a: P, b: P) bool {
    return a.y < b.y;
}
const FA = struct { p: P, r: i32, two: bool };
const Work = struct {
    v: *V,
    t: *const Tree,
    logs: []P,
    leaves: []P,
    roots: []P,
    nl: usize = 0,
    nf: usize = 0,
    nr: usize = 0,
    fa: [64]FA = undefined,
    na: usize = 0,
    fn add(l: []P, n: *usize, p: P) void {
        if (n.* < l.len) {
            l[n.*] = p;
            n.* += 1;
        }
    }
    fn attach(w: *Work, p: P, r: i32, two: bool) void {
        if (w.na < w.fa.len) {
            w.fa[w.na] = .{ .p = p, .r = r, .two = two };
            w.na += 1;
        }
    }
    fn valid(w: *Work, p: P) bool {
        const s = w.v.get(p);
        return w.v.d.treeRep.has(s) or w.t.trunk == .up and w.t.trunk.up.through.has(s);
    }
    fn free(w: *Work, p: P) bool {
        return w.valid(p) or w.v.d.log.has(w.v.get(p));
    }
    fn log(w: *Work, p: P, ax: ?u8) bool {
        if (!w.valid(p)) return false;
        const s = w.v.sure(&w.t.log, p);
        w.v.put(p, if (ax) |a| w.v.d.axis[a][s] else s);
        add(w.logs, &w.nl, p);
        return true;
    }
    fn logFree(w: *Work, p: P) void {
        if (w.free(p)) _ = w.log(p, null);
    }
    fn under(w: *Work, p: P) void {
        if (w.v.state(&w.t.under, p)) |s| {
            w.v.put(p, s);
            add(w.logs, &w.nl, p);
        }
    }
    fn under4(w: *Work, o: P) void {
        const b = o.add(0, -1, 0);
        w.under(b);
        w.under(b.add(1, 0, 0));
        w.under(b.add(0, 0, 1));
        w.under(b.add(1, 0, 1));
    }
    fn leaf(w: *Work, p: P) bool {
        const v = w.v;
        const d = v.d;
        const s = v.get(p);
        if (!d.treeRep.has(s)) return false;
        if (d.leaves.has(s) and std.mem.indexOf(u8, d.g.states[s], "persistent=true") != null) return false;
        const f = v.sure(&w.t.leaf, p);
        v.put(p, d.wl[@intFromBool(d.ex[s].water and d.ex[s].src)][f]);
        add(w.leaves, &w.nf, p);
        return true;
    }
    /// Abstand des Laubs zum Stamm, sonst zerfällt es im Spiel
    fn reach(w: *Work) void {
        const d = w.v.d;
        if (w.nf == 0) return;
        var lo = w.leaves[0];
        var hi = lo;
        for ([_][]P{ w.logs[0..w.nl], w.leaves[0..w.nf], w.roots[0..w.nr] }) |l| for (l) |p| {
            lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y), .z = @min(lo.z, p.z) };
            hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y), .z = @max(hi.z, p.z) };
        };
        // ringsum eine Schicht, die nie betreten wird
        const nx: usize = @intCast(hi.x - lo.x + 3);
        const nz: usize = @intCast(hi.z - lo.z + 3);
        const ny: usize = @intCast(hi.y - lo.y + 3);
        if (nx * nz * ny > Flood.seen.len) return;
        const seen = Flood.seen[0 .. nx * nz * ny];
        @memset(seen, 1);
        for (1..ny - 1) |y| for (1..nz - 1) |z| @memset(seen[(y * nz + z) * nx + 1 ..][0 .. nx - 2], 0);
        const at = struct {
            fn at(p: P, o: P, a: usize, b: usize) u32 {
                return @intCast((@as(usize, @intCast(p.y - o.y + 1)) * b + @as(usize, @intCast(p.z - o.z + 1))) * a + @as(usize, @intCast(p.x - o.x + 1)));
            }
        }.at;
        for (w.roots[0..w.nr]) |p| seen[at(p, lo, nx, nz)] = 1;
        var n: [7]usize = @splat(0);
        for (w.logs[0..w.nl]) |p| {
            Flood.list[0][n[0]] = at(p, lo, nx, nz);
            n[0] += 1;
        }
        const step = [6]isize{ 1, -1, @intCast(nx), -@as(isize, @intCast(nx)), @intCast(nx * nz), -@as(isize, @intCast(nx * nz)) };
        var k: usize = 0;
        while (k < 7) {
            if (n[k] == 0) {
                k += 1;
                continue;
            }
            n[k] -= 1;
            const i = Flood.list[k][n[k]];
            if (k > 0) {
                if (seen[i] == 1) continue;
                const p = P{ .x = lo.x + @as(i32, @intCast(i % nx)) - 1, .y = lo.y + @as(i32, @intCast(i / (nx * nz))) - 1, .z = lo.z + @as(i32, @intCast(i / nx % nz)) - 1 };
                const s = w.v.get(p);
                if (d.dist[k][s] != s) w.v.put(p, d.dist[k][s]);
            }
            seen[i] = 1;
            const next = k + 1;
            for (step) |q| {
                const j: usize = @intCast(@as(isize, @intCast(i)) + q);
                if (seen[j] == 1) continue;
                const p = P{ .x = lo.x + @as(i32, @intCast(j % nx)) - 1, .y = lo.y + @as(i32, @intCast(j / (nx * nz))) - 1, .z = lo.z + @as(i32, @intCast(j / nx % nz)) - 1 };
                const f = d.far[w.v.get(p)];
                const m = @min(f, next);
                if (f == 255 or m >= 7) continue;
                // seen merkt sich auch den besten bisher eingereihten Abstand
                if (seen[j] != 0 and seen[j] <= m + 2) continue;
                seen[j] = @intCast(m + 2);
                if (n[m] < Flood.list[m].len) {
                    Flood.list[m][n[m]] = @intCast(j);
                    n[m] += 1;
                }
                k = @min(k, m);
            }
        }
    }
    fn isLeaf(w: *Work, p: P) bool {
        for (w.leaves[0..w.nf]) |q| if (q.eq(p)) return true;
        return false;
    }
    fn stems(w: *Work, h: i32, o: P) void {
        const v = w.v;
        const r = &v.r;
        const t = w.t;
        switch (t.trunk) {
            .straight => {
                w.under(o.add(0, -1, 0));
                var y: i32 = 0;
                while (y < h) : (y += 1) _ = w.log(o.add(0, y, 0), null);
                w.attach(o.add(0, h, 0), 0, false);
            },
            .fancy => w.fancy(h, o),
            .fork => {
                w.under(o.add(0, -1, 0));
                const lean = dt.plane[@intCast(r.int(4))];
                const from = h - r.int(4) - 1;
                var steps = 3 - r.int(3);
                var c = o;
                var top: ?i32 = null;
                var y: i32 = 0;
                while (y < h) : (y += 1) {
                    if (y >= from and steps > 0) {
                        c = c.go(lean, 1);
                        steps -= 1;
                    }
                    if (w.log(.{ .x = c.x, .y = o.y + y, .z = c.z }, null)) top = o.y + y + 1;
                }
                if (top) |q| w.attach(.{ .x = c.x, .y = q, .z = c.z }, 1, false);
                c = o;
                const b = dt.plane[@intCast(r.int(4))];
                if (b != lean) {
                    y = from - r.int(2) - 1;
                    var n = 1 + r.int(3);
                    top = null;
                    while (y < h and n > 0) : (n -= 1) {
                        if (y >= 1) {
                            c = c.go(b, 1);
                            if (w.log(.{ .x = c.x, .y = o.y + y, .z = c.z }, null)) top = o.y + y + 1;
                        }
                        y += 1;
                    }
                    if (top) |q| w.attach(.{ .x = c.x, .y = q, .z = c.z }, 0, false);
                }
            },
            .giant, .jungle => {
                w.under4(o);
                var y: i32 = 0;
                while (y < h) : (y += 1) {
                    w.logFree(o.add(0, y, 0));
                    if (y < h - 1) {
                        w.logFree(o.add(1, y, 0));
                        w.logFree(o.add(1, y, 1));
                        w.logFree(o.add(0, y, 1));
                    }
                }
                w.attach(o.add(0, h, 0), 0, true);
                if (t.trunk == .giant) return;
                y = h - 2 - r.int(4);
                while (y > @divTrunc(h, 2)) : (y -= 2 + r.int(4)) {
                    const a = r.float() * @as(f32, std.math.pi * 2.0);
                    var x: i32 = 0;
                    var z: i32 = 0;
                    for (0..5) |b| {
                        x = @intFromFloat(1.5 + carve.cos(a) * @as(f32, @floatFromInt(b)));
                        z = @intFromFloat(1.5 + carve.sin(a) * @as(f32, @floatFromInt(b)));
                        _ = w.log(o.add(x, y - 3 + @as(i32, @intCast(b / 2)), z), null);
                    }
                    w.attach(o.add(x, y, z), -2, false);
                }
            },
            .dark => {
                w.under4(o);
                const lean = dt.plane[@intCast(r.int(4))];
                const from = h - r.int(4);
                var steps = 2 - r.int(3);
                var c = o;
                const top = o.y + h - 1;
                var y: i32 = 0;
                while (y < h) : (y += 1) {
                    if (y >= from and steps > 0) {
                        c = c.go(lean, 1);
                        steps -= 1;
                    }
                    const p = P{ .x = c.x, .y = o.y + y, .z = c.z };
                    const s = v.get(p);
                    if (v.d.ex[s].air or v.d.leaves.has(s)) {
                        _ = w.log(p, null);
                        _ = w.log(p.add(1, 0, 0), null);
                        _ = w.log(p.add(0, 0, 1), null);
                        _ = w.log(p.add(1, 0, 1), null);
                    }
                }
                w.attach(.{ .x = c.x, .y = top, .z = c.z }, 0, true);
                var x: i32 = -1;
                while (x <= 2) : (x += 1) {
                    var z: i32 = -1;
                    while (z <= 2) : (z += 1) if ((x < 0 or x > 1 or z < 0 or z > 1) and r.int(3) <= 0) {
                        const n = r.int(3) + 2;
                        var b: i32 = 0;
                        while (b < n) : (b += 1) _ = w.log(.{ .x = o.x + x, .y = top - b - 1, .z = o.z + z }, null);
                        w.attach(.{ .x = o.x + x, .y = top, .z = o.z + z }, 0, false);
                    };
                }
            },
            .cherry => |*q| {
                w.under(o.add(0, -1, 0));
                const a = @max(0, h - 1 + r.between(q.a[0], q.a[1]));
                // der zweite Ast nutzt den Bereich ohne den obersten Wert
                var b = @max(0, h - 1 + r.between(q.a[0], q.a[1] - 1));
                if (b >= a) b += 1;
                const n = q.n.get(r);
                const th = if (n == 3) h else if (n >= 2) @max(a, b) + 1 else a + 1;
                var y: i32 = 0;
                while (y < th) : (y += 1) _ = w.log(o.add(0, y, 0), null);
                if (n == 3) w.attach(o.add(0, th, 0), 0, false);
                const k = dt.plane[@intCast(r.int(4))];
                w.branch(q, h, o, k, dt.axis[k], a, a < th - 1);
                if (n >= 2) w.branch(q, h, o, k ^ 1, dt.axis[k], b, b < th - 1);
            },
            .bend => |*q| {
                const k = dt.plane[@intCast(r.int(4))];
                var p = o;
                w.under(o.add(0, -1, 0));
                var i: i32 = 0;
                while (i <= h - 1) : (i += 1) {
                    if (i + 1 >= h - 1 + r.int(2)) p = p.go(k, 1);
                    if (v.d.treeRep.has(v.get(p))) _ = w.log(p, null);
                    if (i >= q.min) w.attach(p, 0, false);
                    p.y += 1;
                }
                const n = q.len.get(r);
                i = 0;
                while (i <= n) : (i += 1) {
                    if (v.d.treeRep.has(v.get(p))) _ = w.log(p, null);
                    w.attach(p, 0, false);
                    p = p.go(k, 1);
                }
            },
            .poplar => |*q| {
                w.under(o.add(0, -1, 0));
                const up = h - q.up.get(r);
                var y: i32 = 0;
                while (y < h) : (y += 1) {
                    _ = w.log(o.add(0, y, 0), null);
                    var l = [6]u8{ 0, 1, 2, 3, 4, 5 };
                    r.shuffle(u8, &l);
                    if (up - 1 == y) {
                        var n = q.n.get(r);
                        for (l) |k| if (k > 1 and n > 0) {
                            n -= 1;
                            _ = w.log(o.add(0, y, 0).go(k, 1), dt.axis[k]);
                        };
                    }
                }
                w.attach(o.add(0, up, 0), 0, false);
            },
            .up => |*q| {
                var i: i32 = 0;
                while (i < h) : (i += 1) {
                    const y = o.y + i;
                    if (w.log(.{ .x = o.x, .y = y, .z = o.z }, null) and i < h - 1 and r.float() < q.p) {
                        const k = dt.plane[@intCast(r.int(4))];
                        const len = q.len.get(r);
                        const from = @max(0, len - q.len.get(r) - 1);
                        var n = q.steps.get(r);
                        var along = y + from;
                        var c = o;
                        var j = from;
                        while (j < h and n > 0) {
                            if (j >= 1) {
                                c = c.go(k, 1);
                                c.y = y + j;
                                along = c.y;
                                if (w.log(c, null)) along += 1;
                                w.attach(c, 0, false);
                            }
                            j += 1;
                            n -= 1;
                        }
                        if (along - y > 1) {
                            w.attach(.{ .x = c.x, .y = along, .z = c.z }, 0, false);
                            w.attach(.{ .x = c.x, .y = along - 2, .z = c.z }, 0, false);
                        }
                    }
                    if (i == h - 1) w.attach(.{ .x = o.x, .y = y + 1, .z = o.z }, 0, false);
                }
            },
        }
    }
    fn branch(w: *Work, q: anytype, h: i32, o: P, k: u8, ax: u8, from: i32, on: bool) void {
        const r = &w.v.r;
        var p = o.add(0, from, 0);
        const end = h - 1 + q.end.get(r);
        const away = on or end < from;
        const goal = o.go(k, q.len.get(r) + @intFromBool(away)).add(0, end, 0);
        for (0..if (away) 2 else 1) |_| {
            p = p.go(k, 1);
            _ = w.log(p, ax);
        }
        const vert: u8 = @intFromBool(goal.y > p.y);
        while (true) {
            const far = p.far(goal);
            if (far == 0) return w.attach(goal.add(0, 1, 0), 0, false);
            const c = @as(f32, @floatFromInt(@abs(goal.y - p.y))) / @as(f32, @floatFromInt(far));
            const up = r.float() < c;
            p = p.go(if (up) vert else k, 1);
            _ = w.log(p, if (up) null else ax);
        }
    }
    fn limb(w: *Work, a: P, b: P, put: bool) bool {
        if (!put and a.eq(b)) return true;
        const n: i32 = @intCast(@max(@abs(b.x - a.x), @max(@abs(b.y - a.y), @abs(b.z - a.z))));
        const nf: f32 = @floatFromInt(n);
        const d = [3]f32{ @as(f32, @floatFromInt(b.x - a.x)) / nf, @as(f32, @floatFromInt(b.y - a.y)) / nf, @as(f32, @floatFromInt(b.z - a.z)) / nf };
        var i: i32 = 0;
        while (i <= n) : (i += 1) {
            const f: f32 = @floatFromInt(i);
            const s = struct {
                fn down(x: f32) i32 {
                    return @intFromFloat(@floor(x));
                }
            }.down;
            const p = if (n == 0) a else a.add(s(0.5 + f * d[0]), s(0.5 + f * d[1]), s(0.5 + f * d[2]));
            if (put) {
                const x = @abs(p.x - a.x);
                const z = @abs(p.z - a.z);
                _ = w.log(p, if (@max(x, z) == 0) 1 else if (x >= z) 0 else 2);
            } else if (!w.free(p)) return false;
        }
        return true;
    }
    fn fancy(w: *Work, th: i32, o: P) void {
        const r = &w.v.r;
        const h = th + 2;
        const hf: f64 = @floatFromInt(h);
        const trunk: i32 = @intFromFloat(@floor(hf * 0.618));
        w.under(o.add(0, -1, 0));
        const per = @min(1, @as(i32, @intFromFloat(@floor(1.382 + (1.0 * hf / 13.0) * (1.0 * hf / 13.0)))));
        const top = o.y + trunk;
        var y = h - 5;
        var l: [48]struct { p: P, b: i32 } = undefined;
        var n: usize = 1;
        l[0] = .{ .p = o.add(0, y, 0), .b = top };
        while (y >= 0) : (y -= 1) {
            const s = shape(h, y);
            if (s < 0) continue;
            var i: i32 = 0;
            while (i < per) : (i += 1) {
                const rad = 1.0 * @as(f64, s) * @as(f64, @as(f64, r.float()) + 0.328);
                const a = @as(f64, r.float() * 2.0) * std.math.pi;
                const x = rad * @sin(a) + 0.5;
                const z = rad * @cos(a) + 0.5;
                const p = o.add(@intFromFloat(@floor(x)), y - 1, @intFromFloat(@floor(z)));
                if (!w.limb(p, p.add(0, 5, 0), false)) continue;
                const dx = o.x - p.x;
                const dz = o.z - p.z;
                const bh = @as(f64, @floatFromInt(p.y)) - @sqrt(@as(f64, @floatFromInt(dx * dx + dz * dz))) * 0.381;
                const bt: i32 = if (bh > @as(f64, @floatFromInt(top))) top else @intFromFloat(bh);
                if (w.limb(.{ .x = o.x, .y = bt, .z = o.z }, p, false) and n < l.len) {
                    l[n] = .{ .p = p, .b = bt };
                    n += 1;
                }
            }
        }
        _ = w.limb(o, o.add(0, trunk, 0), true);
        const low = struct {
            fn f(a: f64, b: i32) bool {
                return @as(f64, @floatFromInt(b)) >= a * 0.2;
            }
        }.f;
        for (l[0..n]) |e| {
            const b = P{ .x = o.x, .y = e.b, .z = o.z };
            if (!b.eq(e.p) and low(hf, e.b - o.y)) _ = w.limb(b, e.p, true);
        }
        for (l[0..n]) |e| if (low(hf, e.b - o.y)) w.attach(e.p, 0, false);
    }
    fn shape(h: i32, y: i32) f32 {
        const hf: f32 = @floatFromInt(h);
        const yf: f32 = @floatFromInt(y);
        if (yf < hf * 0.3) return -1;
        const r = hf / 2.0;
        const a = r - yf;
        var d = @sqrt(r * r - a * a);
        if (a == 0) d = r else if (@abs(a) >= r) return 0;
        return d * 0.5;
    }
    fn row(w: *Work, o: P, rad: i32, y: i32, two: bool, comptime skip: anytype, c: anytype) void {
        const e = rad + @intFromBool(two);
        var dx = -rad;
        while (dx <= e) : (dx += 1) {
            var dz = -rad;
            while (dz <= e) : (dz += 1) {
                const ax: i32 = @intCast(if (two) @min(@abs(dx), @abs(dx - 1)) else @abs(dx));
                const az: i32 = @intCast(if (two) @min(@abs(dz), @abs(dz - 1)) else @abs(dz));
                if (skip(w, c, ax, y, az, rad, two, dx, dz)) continue;
                _ = w.leaf(o.add(dx, y, dz));
            }
        }
    }
    fn hang(w: *Work, chance: f32, lp: P, p: P) bool {
        if (p.far(lp) >= 7) return false;
        return if (w.v.r.float() > chance) false else w.leaf(p);
    }
    fn hanging(w: *Work, o: P, rad: i32, y: i32, two: bool, c: anytype) void {
        w.row(o, rad, y, two, skipCherry, c);
        const off: i32 = @intFromBool(two);
        for (dt.plane) |along| {
            const to = dt.cw[along];
            var p = o.add(0, y - 1, 0).go(to, if (to & 1 == 1) rad + off else rad).go(along, -rad);
            var i = -rad;
            while (i < rad + off) : (i += 1) {
                if (w.isLeaf(p.add(0, 1, 0)) and w.hang(c.hang, o.add(0, -1, 0), p)) _ = w.hang(c.more, o.add(0, -1, 0), p.add(0, -1, 0));
                p = p.go(along, 1);
            }
        }
    }
    const S = struct {
        fn acacia(_: *Work, _: void, x: i32, y: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            return if (y == 0) (x > 1 or z > 1) and x != 0 and z != 0 else x == r and z == r and r > 0;
        }
        fn blob(w: *Work, _: void, x: i32, y: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            return x == r and z == r and (w.v.r.int(2) == 0 or y == 0);
        }
        fn bush(w: *Work, _: void, x: i32, _: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            return x == r and z == r and w.v.r.int(2) == 0;
        }
        fn fancy(_: *Work, _: void, x: i32, _: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            const a = @as(f32, @floatFromInt(x)) + 0.5;
            const b = @as(f32, @floatFromInt(z)) + 0.5;
            return a * a + b * b > @as(f32, @floatFromInt(r * r));
        }
        fn dark(_: *Work, _: void, x: i32, y: i32, z: i32, r: i32, two: bool, dx: i32, dz: i32) bool {
            if (y == 0 and two and (dx == -r or dx >= r) and (dz == -r or dz >= r)) return true;
            if (y == -1 and !two) return x == r and z == r;
            return y == 1 and x + z > r * 2 - 2;
        }
        fn round(_: *Work, _: void, x: i32, _: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            return x + z >= 7 or x * x + z * z > r * r;
        }
        fn corner(_: *Work, _: void, x: i32, _: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
            return x == r and z == r and r > 0;
        }
    };
    fn skipCherry(w: *Work, c: anytype, x: i32, y: i32, z: i32, r: i32, _: bool, _: i32, _: i32) bool {
        const rn = &w.v.r;
        if (y == -1 and (x == r or z == r) and rn.float() < c.wide) return true;
        const co = x == r and z == r;
        return if (r > 2) co or x + z > r * 2 - 2 and rn.float() < c.corner else co and rn.float() < c.corner;
    }
    fn crown(w: *Work, a: FA, h: i32, fh: i32, rad: i32) void {
        _ = h;
        const r = &w.v.r;
        const off = w.t.off.get(r);
        const p = a.p;
        const up = p.add(0, off, 0);
        const two = a.two;
        switch (w.t.crown) {
            .acacia => {
                w.row(up, rad + a.r, -1 - fh, two, S.acacia, {});
                w.row(up, rad - 1, -fh, two, S.acacia, {});
                w.row(up, rad + a.r - 1, 0, two, S.acacia, {});
            },
            .blob => {
                var y = off;
                while (y >= off - fh) : (y -= 1) w.row(p, @max(rad + a.r - 1 - @divTrunc(y, 2), 0), y, two, S.blob, {});
            },
            .bush => {
                var y = off;
                while (y >= off - fh) : (y -= 1) w.row(p, rad + a.r - 1 - y, y, two, S.bush, {});
            },
            .fancy => {
                var y = off;
                while (y >= off - fh) : (y -= 1) w.row(p, rad + @as(i32, @intFromBool(y != off and y != off - fh)), y, two, S.fancy, {});
            },
            .cherry => |*c| {
                const cr = rad + a.r - 1;
                w.row(up, cr - 2, fh - 3, two, skipCherry, c);
                w.row(up, cr - 1, fh - 4, two, skipCherry, c);
                var y = fh - 5;
                while (y >= 0) : (y -= 1) w.row(up, cr, y, two, skipCherry, c);
                w.hanging(up, cr, -1, two, c);
                w.hanging(up, cr - 1, -2, two, c);
            },
            .dark => {
                w.row(up, rad + 2, -1, two, S.dark, {});
                if (two) {
                    w.row(up, rad + 3, 0, two, S.dark, {});
                    w.row(up, rad + 2, 1, two, S.dark, {});
                    if (r.yes()) w.row(up, rad, 2, two, S.dark, {});
                } else w.row(up, rad + 1, 0, two, S.dark, {});
            },
            .jungle => {
                const lh = if (two) fh else 1 + r.int(2);
                var y = off;
                while (y >= off - lh) : (y -= 1) w.row(p, rad + a.r + 1 - y, y, two, S.round, {});
            },
            .pineBig => {
                var prev: i32 = 0;
                var yy = p.y - fh + off;
                while (yy <= p.y + off) : (yy += 1) {
                    const yo = p.y - yy;
                    const s = rad + a.r + @as(i32, @intFromFloat(@floor(@as(f32, @floatFromInt(yo)) / @as(f32, @floatFromInt(fh)) * 3.5)));
                    w.row(.{ .x = p.x, .y = yy, .z = p.z }, if (yo > 0 and s == prev and yy & 1 == 0) s + 1 else s, 0, two, S.round, {});
                    prev = s;
                }
            },
            .pine => {
                var cr: i32 = 0;
                var y = off;
                while (y >= off - fh) : (y -= 1) {
                    w.row(p, cr, y, two, S.corner, {});
                    if (cr >= 1 and y == off - fh + 1) cr -= 1 else if (cr < rad + a.r) cr += 1;
                }
            },
            .spruce => {
                var cr = r.int(2);
                var hi: i32 = 1;
                var lo: i32 = 0;
                var y = off;
                while (y >= -fh) : (y -= 1) {
                    w.row(p, cr, y, two, S.corner, {});
                    if (cr >= hi) {
                        cr = lo;
                        lo = 1;
                        hi = @min(hi + 1, rad + a.r);
                    } else cr += 1;
                }
            },
            .spread => |*c| for (0..@intCast(c.n)) |_| {
                const x = r.int(rad) - r.int(rad);
                const y = r.int(fh) - r.int(fh);
                _ = w.leaf(p.add(x, y, r.int(rad) - r.int(rad)));
            },
            .poplar => |*c| {
                const cr = rad + a.r - 1;
                const X = struct {
                    w: *Work,
                    fh: i32,
                    flip: bool,
                    hole: f32,
                    two: bool,
                    o: P,
                    fn cut(x: @This(), dx: i32, dz: i32, q: i32, part: bool) i32 {
                        const same = dx > 0 and dz > 0 or dz < 0 and dx < 0;
                        const cross = dx > 0 and dz < 0 or dz > 0 and dx < 0;
                        return if (if (x.flip) same else cross) q - 1 else if (part) q + 1 else q;
                    }
                    fn row(x: @This(), q: i32, y: i32) void {
                        const e = q + @intFromBool(x.two);
                        const part = x.fh - 1 == y or x.fh - 2 == y;
                        var dx = -q;
                        while (dx <= e) : (dx += 1) {
                            var dz = -q;
                            while (dz <= e) : (dz += 1) {
                                const ax: i32 = @intCast(@abs(dx));
                                const az: i32 = @intCast(@abs(dz));
                                if (part and (ax == q or az == q)) continue;
                                const more = @intFromBool(x.w.v.r.float() <= x.hole);
                                if (ax + az <= q * 2 - (x.cut(dx, dz, q, part) + more)) _ = x.w.leaf(x.o.add(dx, y, dz));
                            }
                        }
                    }
                };
                const x = X{ .w = w, .fh = fh, .flip = r.yes(), .hole = c.hole, .two = two, .o = up };
                x.row(cr - 2, fh - 1);
                x.row(cr - 1, fh - 2);
                x.row(cr - 1, fh - 3);
                var y = fh - 4;
                while (y >= 1) : (y -= 1) x.row(cr, y);
                y = fh - 4;
                var dx = -cr;
                while (dx <= cr + @intFromBool(two)) : (dx += 1) {
                    var dz = -cr;
                    while (dz <= cr + @intFromBool(two)) : (dz += 1) {
                        const ax: i32 = @intCast(@abs(dx));
                        const az: i32 = @intCast(@abs(dz));
                        if (ax + az <= cr * 2 - (x.cut(dx, dz, cr, fh - 1 == y or fh - 2 == y) + 2) and (az == 0 and cr - ax >= 4 or ax == 0 and cr - az >= 4)) {
                            const q = up.add(dx, y, dz);
                            if (w.v.d.leaves.has(w.v.get(q))) {
                                w.v.put(q, w.v.d.axis[if (az == 0) 0 else 2][w.v.sure(&w.t.log, q)]);
                                add(w.leaves, &w.nf, q);
                            }
                        }
                    }
                }
                x.row(cr - 1, 0);
                x.row(std.math.clamp(cr - 2, 1, 2), -1);
            },
        }
    }
    fn canRoot(w: *Work, q: *const Root, p: P) bool {
        const s = w.v.get(p);
        return w.v.d.treeRep.has(s) or q.through.has(s);
    }
    fn simulate(w: *Work, q: *const Root, p: P, k: u8, o: P, l: []P, n: *usize, layer: i32) bool {
        if (layer == q.len or n.* > q.len) return false;
        const r = &w.v.r;
        const b = p.add(0, -1, 0);
        const nx = p.go(k, 1);
        const wide = p.far(o);
        var c: [2]P = .{ b, b };
        var m: usize = 1;
        if (wide > q.wide - 3 and wide <= q.wide) {
            if (r.float() < q.skew) {
                c[1] = nx.add(0, -1, 0);
                m = 2;
            }
        } else if (wide > q.wide) {} else if (r.float() < q.skew) {} else if (r.yes()) c[0] = nx;
        for (c[0..m]) |e| if (w.canRoot(q, e)) {
            if (n.* >= l.len) return false;
            l[n.*] = e;
            n.* += 1;
            if (!w.simulate(q, e, k, o, l, n, layer + 1)) return false;
        };
        return true;
    }
    fn placeRoots(w: *Work, q: *const Root, o: P, to: P) bool {
        const v = w.v;
        var c = o;
        while (c.y < to.y) : (c.y += 1) if (!w.canRoot(q, c)) return false;
        var l: [160]P = undefined;
        var n: usize = 1;
        l[0] = to.add(0, -1, 0);
        for (dt.plane) |k| {
            var part: [32]P = undefined;
            var m: usize = 0;
            const p = to.go(k, 1);
            if (!w.simulate(q, p, k, to, &part, &m, 0)) return false;
            @memcpy(l[n .. n + m], part[0..m]);
            n += m;
            l[n] = p;
            n += 1;
        }
        for (l[0..n]) |p| {
            const s = v.get(p);
            const wet = @intFromBool(v.d.ex[s].water);
            if (q.muddy.has(s)) {
                v.put(p, v.d.wl[wet][v.sure(&q.mud, p)]);
                add(w.roots, &w.nr, p);
            } else if (w.canRoot(q, p)) {
                v.put(p, v.d.wl[wet][v.sure(&q.s, p)]);
                add(w.roots, &w.nr, p);
                if (q.above) |*a| {
                    const u = p.add(0, 1, 0);
                    if (v.r.float() < q.chance and v.isAir(u)) {
                        v.put(u, v.sure(a, u));
                        add(w.roots, &w.nr, u);
                    }
                }
            }
        }
        return true;
    }
};
const Flood = struct {
    threadlocal var seen: [96 * 96 * 64]u8 = undefined;
    threadlocal var list: [7][8192]u32 = undefined;
};
const Buf = struct {
    threadlocal var logs: [4096]P = undefined;
    threadlocal var leaves: [8192]P = undefined;
    threadlocal var roots: [512]P = undefined;
};
fn crownHeight(t: *const Tree, r: anytype, h: i32) i32 {
    return switch (t.crown) {
        .acacia => 0,
        .blob, .bush, .fancy, .jungle => |x| x,
        .dark => 4,
        .cherry => |*c| c.h.get(r),
        .pineBig, .pine => |*c| c.get(r),
        .poplar => |*c| c.h.get(r),
        .spread => |*c| c.h.get(r),
        .spruce => |*c| @max(4, h - c.get(r)),
    };
}
pub fn place(v: *V, t: *const Tree, o: P) bool {
    const r = &v.r;
    const h = t.h[0] + r.int(t.h[1] + 1) + r.int(t.h[2] + 1);
    const fh = crownHeight(t, r, h);
    var rad = t.r.get(r);
    if (t.crown == .pine) rad += r.int(@max(h - fh + 1, 1));
    const to = if (t.root) |*q| o.add(0, q.off.get(r), 0) else o;
    if (@min(o.y, to.y) < v.minY + 1 or @max(o.y, to.y) + h + 1 > v.minY + 384) return false;
    var w = Work{ .v = v, .t = t, .logs = &Buf.logs, .leaves = &Buf.leaves, .roots = &Buf.roots };
    // freie Höhe
    var clip = h;
    var y: i32 = 0;
    find: while (y <= h + 1) : (y += 1) {
        const n = if (y < t.size[0]) t.size[2] else if (!t.three) t.size[4] else if (y >= h - t.size[1]) t.size[4] else t.size[3];
        var x = -n;
        while (x <= n) : (x += 1) {
            var z = -n;
            while (z <= n) : (z += 1) {
                const p = to.add(x, y, z);
                if (!w.free(p) or !t.vines and v.d.block[v.get(p)] == v.d.block[v.d.g.named("minecraft:vine")]) {
                    clip = y - 2;
                    break :find;
                }
            }
        }
    }
    if (clip < h and (t.size[5] < 0 or clip < t.size[5])) return false;
    if (t.root) |*q| if (!w.placeRoots(q, o, to)) return false;
    w.stems(clip, to);
    for (w.fa[0..w.na]) |a| w.crown(a, clip, fh, rad);
    if (w.nl == 0 and w.nf == 0) return false;
    decorate(v, t.deco, w.logs[0..w.nl], w.leaves[0..w.nf], w.roots[0..w.nr]);
    w.reach();
    return true;
}
pub fn decorate(v: *V, l: []const Deco, a: []P, b: []P, c: []P) void {
    if (l.len == 0) return;
    const r = &v.r;
    const d = v.d;
    const logs = a[0..order(a)];
    const leaves = b[0..order(b)];
    const roots = c[0..order(c)];
    std.sort.block(P, logs, {}, byHeight);
    std.sort.block(P, leaves, {}, byHeight);
    std.sort.block(P, roots, {}, byHeight);
    const S = struct {
        threadlocal var copy: [8192]P = undefined;
        threadlocal var hives: [512]P = undefined;
    };
    for (l) |*e| switch (e.*) {
        .ground => |*q| {
            for ([_][]P{ logs, roots }, 0..) |s, i| {
                if (i == 0 and !(roots.len == 0 or logs.len > 0 and roots[0].y == logs[0].y)) continue;
                if (s.len == 0) continue;
                const y = s[0].y;
                for (s) |p| if (p.y == y) {
                    circle(v, q, p.add(-1, 0, -1));
                    circle(v, q, p.add(2, 0, -1));
                    circle(v, q, p.add(-1, 0, 2));
                    circle(v, q, p.add(2, 0, 2));
                    for (0..5) |_| {
                        const k = r.int(64);
                        const x = @rem(k, 8);
                        const z = @divTrunc(k, 8);
                        if (x == 0 or x == 7 or z == 0 or z == 7) circle(v, q, p.add(-3 + x, 0, -3 + z));
                    }
                };
            }
        },
        .leaves => |*q| {
            const s = S.copy[0..leaves.len];
            @memcpy(s, leaves);
            r.shuffle(P, s);
            var no: [256]P = undefined;
            var n: usize = 0;
            for (s) |p| {
                const k = q.d[@intCast(r.int(@intCast(q.d.len)))];
                const at = p.go(k, 1);
                const bad = for (no[0..n]) |x| {
                    if (@abs(x.x - at.x) <= q.xz and @abs(x.z - at.z) <= q.xz and @abs(x.y - at.y) <= q.y) break true;
                } else false;
                if (bad or !(r.float() < q.p)) continue;
                const free = for (1..@intCast(q.free + 1)) |i| {
                    if (!v.isAir(p.go(k, @intCast(i)))) break false;
                } else true;
                if (!free) continue;
                if (n < no.len) {
                    no[n] = at;
                    n += 1;
                }
                v.put(at, v.sure(&q.s, at));
            }
        },
        .logs => |*q| {
            const s = S.copy[0..logs.len];
            @memcpy(s, logs);
            r.shuffle(P, s);
            for (s) |p| {
                const at = p.go(q.d[@intCast(r.int(@intCast(q.d.len)))], 1);
                if (r.float() <= q.p and v.isAir(at)) v.put(at, v.sure(&q.s, at));
            }
        },
        .hive => |*q| {
            if (logs.len == 0 or r.float() >= q.p) continue;
            const y = if (leaves.len > 0) @max(leaves[0].y - 1, logs[0].y + 1) else @min(logs[0].y + 1 + r.int(3), logs[logs.len - 1].y);
            var n: usize = 0;
            for (logs) |p| if (p.y == y) for ([_]u8{ 5, 3, 4 }) |k| if (n < S.hives.len) {
                S.hives[n] = p.go(k, 1);
                n += 1;
            };
            if (n == 0) continue;
            r.shuffle(P, S.hives[0..n]);
            for (S.hives[0..n]) |p| if (v.isAir(p) and v.isAir(p.go(3, 1))) {
                v.put(p, q.s);
                const bees = 2 + r.int(2);
                for (0..@intCast(bees)) |_| _ = r.int(599);
                break;
            };
        },
        .cocoa => |*q| {
            if (r.float() >= q.p or logs.len == 0) continue;
            for (logs) |p| if (p.y - logs[0].y <= 2) for (dt.plane) |k| if (r.float() <= 0.25) {
                const at = p.go(k ^ 1, 1);
                if (v.isAir(at)) v.put(at, d.face[k][q.s[@intCast(r.int(3))]]);
            };
        },
        .heart => |*q| {
            if (logs.len == 0 or r.float() >= q.p) continue;
            const s = S.copy[0..logs.len];
            @memcpy(s, logs);
            r.shuffle(P, s);
            for (s) |p| {
                const in = for (0..6) |k| {
                    if (!d.log.has(v.get(p.go(@intCast(k), 1)))) break false;
                } else true;
                if (in) {
                    v.put(p, q.s);
                    break;
                }
            }
        },
        .vines => |*q| for (leaves) |p| for ([_]u8{ 4, 5, 2, 3 }) |k| if (r.float() < q.p) {
            var at = p.go(k, 1);
            if (!v.isAir(at)) continue;
            const s = d.side[k ^ 1][1][q.s];
            v.put(at, s);
            for (0..4) |_| {
                at.y -= 1;
                if (!v.isAir(at)) break;
                v.put(at, s);
            }
        },
        .trunkVine => |s| for (logs) |p| for ([_]u8{ 4, 5, 2, 3 }) |k| if (r.int(3) > 0) {
            const at = p.go(k, 1);
            if (v.isAir(at)) v.put(at, d.side[k ^ 1][1][s]);
        },
        .moss => |*q| {
            const s = S.copy[0..logs.len];
            @memcpy(s, logs);
            r.shuffle(P, s);
            if (logs.len == 0) continue;
            var o = s[0];
            for (s) |p| if (p.y < o.y) {
                o = p;
            };
            if (r.float() < q.ground) _ = ft.placeAt(v, q.f.?, o.add(0, 1, 0));
            for ([_][]P{ logs, leaves }, [_]f32{ q.trunk, q.leaf }) |m, c1| for (m) |p| if (r.float() < c1) {
                var at = p.add(0, -1, 0);
                if (!v.isAir(at)) continue;
                while (v.isAir(at.add(0, -1, 0)) and !(r.float() < 0.5)) {
                    v.put(at, q.body);
                    at.y -= 1;
                }
                v.put(at, q.tip);
            };
        },
        .litter => |*q| {
            const s = if (roots.len == 0 or logs.len > 0 and roots[0].y == logs[0].y) logs else roots;
            if (s.len == 0) continue;
            var lo = s[0];
            var hi = s[0];
            for ([_][]P{ s, if (s.ptr == logs.ptr) roots else s }) |m| for (m) |p| if (p.y == s[0].y) {
                lo.x = @min(lo.x, p.x);
                hi.x = @max(hi.x, p.x);
                lo.z = @min(lo.z, p.z);
                hi.z = @max(hi.z, p.z);
            };
            for (0..@intCast(q.n)) |_| {
                const x = r.between(lo.x - q.r, hi.x + q.r);
                const y = r.between(lo.y - q.h, lo.y + q.h);
                const p = P{ .x = x, .y = y, .z = r.between(lo.z - q.r, hi.z + q.r) };
                const u = p.add(0, 1, 0);
                const us = v.get(u);
                if ((d.ex[us].air or d.block[us] == d.block[d.g.named("minecraft:vine")]) and v.ex(p).opaque_ and v.height(3, p.x, p.z) <= u.y) v.put(u, v.sure(&q.s, u));
            }
        },
        .shelf => |*q| {
            if (r.float() >= q.p or logs.len == 0) continue;
            const is = struct {
                fn f(w: *V, p: P, s: u16) bool {
                    return w.d.block[w.get(p)] == w.d.block[s];
                }
                fn near(w: *V, p: P, s: u16) bool {
                    for (dt.plane) |k| if (f(w, p.go(k, 1), s)) return true;
                    return false;
                }
                fn open(w: *V, p: P) bool {
                    if (!w.ex(p).repl or w.has(p, w.d.waterSet)) return false;
                    for (dt.plane) |k| if (w.has(p.go(k, 1), w.d.waterSet)) return false;
                    return true;
                }
            };
            const lies = logs[0].y == logs[logs.len - 1].y;
            if (lies) {
                const two = if (logs[0].x != logs[logs.len - 1].x) [2]u8{ 2, 3 } else [2]u8{ 5, 4 };
                for (logs) |p| for (two) |k| if (!(r.float() > 0.25)) {
                    const at = p.go(k, 1);
                    if (is.open(v, at) and !is.near(v, at, q.s[0]) and !is.near(v, p, q.s[0])) v.put(at, d.face[k][q.s[@intCast(r.int(2))]]);
                };
            } else {
                const k0 = dt.plane[@intCast(r.int(4))];
                for (logs) |p| if (p.y - logs[0].y >= 1 and p.y - logs[0].y <= 4) for ([2]u8{ k0, dt.cw[k0] }) |k| if (!(r.float() > 0.25)) {
                    const at = p.go(k, 1);
                    if (!is.open(v, at) or is.f(v, at.add(0, -1, 0), q.s[0])) continue;
                    v.put(at, d.face[k][q.s[@intCast(r.int(2))]]);
                    break;
                };
            }
        },
    };
}
fn circle(v: *V, q: *const Prov, o: P) void {
    var x: i32 = -2;
    while (x <= 2) : (x += 1) {
        var z: i32 = -2;
        while (z <= 2) : (z += 1) if (@abs(x) != 2 or @abs(z) != 2) {
            var y: i32 = 2;
            while (y >= -3) : (y -= 1) {
                const p = o.add(x, y, z);
                if (v.state(q, p)) |s| {
                    v.put(p, s);
                    break;
                }
                if (y < 0 and !v.isAir(p)) break;
            }
        };
    }
}
pub fn fallen(v: *V, q: *const Fallen, o: P) bool {
    const r = &v.r;
    const d = v.d;
    v.put(o, v.sure(&q.trunk, o));
    var one = [1]P{o};
    decorate(v, q.stump, &one, &.{}, &.{});
    const k = dt.plane[@intCast(r.int(4))];
    const n = q.len.get(r) - 2;
    var c = o.go(k, 2 + r.int(2)).add(0, 1, 0);
    for (0..6) |_| {
        if (d.treeRep.has(v.get(c)) and v.sturdy(c.add(0, -1, 0), 1)) break;
        c.y -= 1;
    }
    var gap: i32 = 0;
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        const p = c.go(k, i);
        if (!d.treeRep.has(v.get(p))) return true;
        if (!v.sturdy(p.add(0, -1, 0), 1)) {
            gap += 1;
            if (gap > 2) return true;
        } else gap = 0;
    }
    i = 0;
    while (i < n) : (i += 1) {
        const p = c.go(k, i);
        v.put(p, d.axis[dt.axis[k]][v.sure(&q.trunk, p)]);
        Buf.logs[@intCast(i)] = p;
    }
    decorate(v, q.log, Buf.logs[0..@intCast(@max(n, 0))], &.{}, &.{});
    return true;
}
