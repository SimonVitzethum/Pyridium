//! Merkmale: Platzierung und Ausführung, ganz aus den Daten
const std = @import("std");
const ort = @import("ort.zig");
const gr = @import("graph.zig");
const pv = @import("provider.zig");
const dt = @import("data.zig");
const vw = @import("view.zig");
const tree = @import("tree.zig");
const rock = @import("rock.zig");
const mehr = @import("mehr.zig");
const bau = @import("bau.zig");
const sx = @import("simplex.zig");
const aq = @import("aquifer.zig");
const J = dt.J;
const P = dt.P;
const V = vw.View;
const Set = dt.Set;
const Pred = dt.Pred;
const Prov = dt.Prov;
pub const Mod = union(enum) {
    count: pv.Int,
    square,
    hmap: u8,
    height: pv.Height,
    rare: f32,
    biome,
    depth: i32,
    rel: struct { h: u8, lo: i64, hi: i64 },
    scan: struct { d: u8, goal: Pred, ok: Pred, n: i32 },
    noise: struct { r: f64, f: f64, o: f64 },
    thresh: struct { l: f64, lo: i32, hi: i32 },
    pred: Pred,
    off: [3]pv.Int,
    pick: []const Mod,
    box: struct { xz: pv.Int, y: pv.Int, edge: bool, in: bool },
    layers: pv.Int,
    fixed: []const P,
};
pub const Placed = struct {
    mods: []const Mod,
    f: *const Feat,
    bio: u128 = 0,
    name: []const u8 = "",
    need: ?*const Set = null, // Block, der am gewürfelten Ort stehen muss, sonst passiert sicher nichts
};
pub const Ore = struct {
    pub const Part = struct { s: *const Set, few: [8]u16, n: u8, lo: i32, hi: i32, to: u16 };
    p: []const Part,
    size: i32,
    skip: f32,
    forms: []const []const Row = &.{}, // Vorrat fertiger Aderformen
    const Row = packed struct(u64) { x: u32, y: u16, z: u16 };
};
pub const Feat = union(enum) {
    none, // Art noch nicht umgesetzt
    ore: Ore,
    simple: Prov,
    column: struct { h: []const pv.Int, s: []const Prov, d: u8, ok: Pred, tip: bool },
    disk: struct { s: Prov, on: Pred, r: pv.Int, h: i32 },
    spring: struct { s: u16, below: bool, rocks: i32, holes: i32, ok: *const Set },
    freeze: struct { ice: u16, snow: u16 },
    patch: struct { rep: *const Set, ground: Prov, veg: *const Placed, up: bool, depth: pv.Int, extra: f32, range: i32, chance: f32, r: pv.Int, edge: f32, wet: bool },
    bamboo: struct { p: f32, trunk: u16, last: u16, large: u16, small: u16, podzol: u16, on: *const Set },
    random: struct { c: []const f32, f: []const *const Placed, last: *const Placed },
    weighted: struct { w: []const i32, f: []const *const Placed },
    anyOf: []const *const Placed,
    flip: [2]*const Placed,
    seq: []const *const Placed,
    over: []const *const Placed,
    fallen: tree.Fallen,
    mush: struct { cap: Prov, stem: Prov, r: i32, on: Pred, red: bool, rep: *const Set },
    blob: struct { s: u16, on: Pred },
    vines: u16,
    roots: struct { f: *const Placed, need: i32, dist: i32, dev: i32, r: i32, rep: *const Set, s: Prov, n: i32, high: i32, hr: i32, hv: i32, hs: Prov, hn: i32, water: i32, ok: Pred },
    tree: tree.Tree,
    coralTree: *const Placed,
    coralClaw: *const Placed,
    rock: rock.Rock,
    more: mehr.More,
};
pub const Step = struct { f: []const *const Placed, id: []const i32 };
pub const Loader = struct {
    d: *dt.Data,
    al: std.mem.Allocator,
    lib: *bau.Lib,
    placed: std.StringHashMapUnmanaged(*const Placed) = .empty,
    feats: std.StringHashMapUnmanaged(*const Feat) = .empty,
    miss: std.StringHashMapUnmanaged(void) = .empty,
    forms: std.ArrayList(*Shape) = .empty,
    fn obj(l: *Loader, reg: []const u8, n: []const u8) !J {
        return l.d.js.object.get(reg).?.object.get(n) orelse error.Name;
    }
    pub fn place(l: *Loader, v: J) anyerror!*const Placed {
        if (v == .string) {
            if (l.placed.get(v.string)) |p| return p;
            const p = try l.make(try l.obj("placed_feature", v.string));
            p.name = v.string;
            // Biome mit diesem Merkmal
            var it = l.d.js.object.get("biome").?.object.iterator();
            while (it.next()) |b| if (l.d.biome(b.key_ptr.*)) |i| {
                for (b.value_ptr.object.get("features").?.array.items) |s| for (if (s == .array) s.array.items else &[1]J{s}) |f| if (std.mem.eql(u8, f.string, v.string)) {
                    p.bio |= @as(u128, 1) << i;
                };
            };
            try l.placed.put(l.al, v.string, p);
            return p;
        }
        return l.make(v);
    }
    fn make(l: *Loader, v: J) !*Placed {
        const p = try l.al.create(Placed);
        const m = v.object.get("placement").?.array.items;
        const o = try l.al.alloc(Mod, m.len);
        for (o, m) |*x, e| x.* = try l.mod(e);
        p.* = .{ .mods = o, .f = try l.feat(v.object.get("feature").?) };
        // viele Versuche an zufälligen Orten: die meisten scheitern schon am ersten Block
        if (o.len >= 4 and (o[0] == .count or o[0] == .noise or o[0] == .thresh) and ((o[1] == .square and o[2] == .height) or (o[1] == .height and o[2] == .square))) {
            var plain = true;
            for (o[3..]) |*x| switch (x.*) {
                .biome, .depth, .rel, .pred => {},
                .scan => |*q| {
                    if (plain and q.ok == .set and std.meta.eql(q.ok.set.o, P{ .x = 0, .y = 0, .z = 0 })) p.need = q.ok.set.s;
                    plain = false;
                    break;
                },
                else => {
                    plain = false;
                    break;
                },
            };
            if (plain) switch (p.f.*) {
                .vines => p.need = l.d.air,
                .rock => |*q| if (q.* == .grow) {
                    p.need = try l.d.merge(&.{ l.d.air, l.d.waterSet }, 0);
                },
                else => {},
            };
        }
        return p;
    }
    pub fn hm(n: []const u8) !u8 {
        const N = [_][]const u8{ "WORLD_SURFACE", "OCEAN_FLOOR", "MOTION_BLOCKING", "MOTION_BLOCKING_NO_LEAVES", "WORLD_SURFACE_WG", "OCEAN_FLOOR_WG" };
        for (N, 0..) |x, i| if (std.mem.eql(u8, x, n)) return @intCast(i);
        return error.Hoehenkarte;
    }
    fn mod(l: *Loader, v: J) anyerror!Mod {
        const o = v.object;
        const t = dt.short(o.get("type").?.string);
        const eq = std.mem.eql;
        const al = l.al;
        if (eq(u8, t, "count")) return .{ .count = try pv.Int.read(al, o.get("count").?) };
        if (eq(u8, t, "in_square")) return .square;
        if (eq(u8, t, "biome")) return .biome;
        if (eq(u8, t, "heightmap")) return .{ .hmap = try hm(o.get("heightmap").?.string) };
        if (eq(u8, t, "height_range")) return .{ .height = try pv.Height.read(o.get("height").?) };
        if (eq(u8, t, "rarity_filter")) return .{ .rare = 1.0 / pv.num(o.get("chance").?) };
        if (eq(u8, t, "random_chance")) return .{ .rare = pv.num(o.get("chance").?) };
        if (eq(u8, t, "surface_water_depth_filter")) return .{ .depth = @intCast(o.get("max_water_depth").?.integer) };
        if (eq(u8, t, "surface_relative_threshold_filter")) return .{ .rel = .{ .h = try hm(o.get("heightmap").?.string), .lo = int(o, "min_inclusive", -0x80000000), .hi = int(o, "max_inclusive", 0x7fffffff) } };
        if (eq(u8, t, "environment_scan")) return .{ .scan = .{ .d = try dt.dir(o.get("direction_of_search").?.string), .goal = try l.d.pred(o.get("target_condition").?), .ok = if (o.get("allowed_search_condition")) |q| try l.d.pred(q) else .yes, .n = @intCast(int(o, "max_steps", 1)) } };
        if (eq(u8, t, "noise_based_count")) return .{ .noise = .{ .r = pv.num(o.get("noise_to_count_ratio").?), .f = flt(o, "noise_factor", 1), .o = flt(o, "noise_offset", 0) } };
        if (eq(u8, t, "noise_threshold_count")) return .{ .thresh = .{ .l = flt(o, "noise_level", 0), .lo = @intCast(int(o, "below_noise", 0)), .hi = @intCast(int(o, "above_noise", 0)) } };
        if (eq(u8, t, "block_predicate_filter")) return .{ .pred = try l.d.pred(o.get("predicate").?) };
        if (eq(u8, t, "offset")) return .{ .off = .{ try pv.Int.read(al, o.get("x") orelse J{ .integer = 0 }), try pv.Int.read(al, o.get("y") orelse J{ .integer = 0 }), try pv.Int.read(al, o.get("z") orelse J{ .integer = 0 }) } };
        if (eq(u8, t, "randomly_selected")) {
            const a = o.get("placements").?.array.items;
            const r = try al.alloc(Mod, a.len);
            for (r, a) |*x, e| x.* = try l.mod(e);
            return .{ .pick = r };
        }
        if (eq(u8, t, "cuboid")) return .{ .box = .{ .xz = try pv.Int.read(al, o.get("xz_size").?), .y = try pv.Int.read(al, o.get("y_size").?), .edge = flag(o, "include_edges", true), .in = flag(o, "include_interior", true) } };
        if (eq(u8, t, "count_on_every_layer")) return .{ .layers = try pv.Int.read(al, o.get("count").?) };
        if (eq(u8, t, "fixed_placement")) {
            const a = o.get("positions").?.array.items;
            const r = try al.alloc(P, a.len);
            for (r, a) |*x, e| x.* = dt.Data.vec(e);
            return .{ .fixed = r };
        }
        return error.Platzierung;
    }
    pub fn int(o: std.json.ObjectMap, k: []const u8, def: i64) i64 {
        return if (o.get(k)) |v| v.integer else def;
    }
    pub fn flt(o: std.json.ObjectMap, k: []const u8, def: f64) f64 {
        return if (o.get(k)) |v| switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            else => def,
        } else def;
    }
    pub fn flag(o: std.json.ObjectMap, k: []const u8, def: bool) bool {
        return if (o.get(k)) |v| v.bool else def;
    }
    pub fn feat(l: *Loader, v: J) anyerror!*const Feat {
        if (v == .string) {
            if (l.feats.get(v.string)) |f| return f;
            const f = try l.feat(try l.obj("feature", v.string));
            try l.feats.put(l.al, v.string, f);
            return f;
        }
        const p = try l.al.create(Feat);
        p.* = l.read(v) catch |e| b: {
            const t = v.object.get("type").?.string;
            try l.miss.put(l.al, try std.fmt.allocPrint(l.al, "{s} {s}", .{ t, @errorName(e) }), {});
            break :b .none;
        };
        return p;
    }
    fn listOf(l: *Loader, v: J) ![]const *const Placed {
        const a = v.array.items;
        const r = try l.al.alloc(*const Placed, a.len);
        for (r, a) |*x, e| x.* = try l.place(e);
        return r;
    }
    fn read(l: *Loader, v: J) anyerror!Feat {
        const o = v.object;
        const t = dt.short(o.get("type").?.string);
        const eq = std.mem.eql;
        const d = l.d;
        const al = l.al;
        const g = d.g;
        if (eq(u8, t, "ore")) return .{ .ore = try l.ore(o) };
        if (eq(u8, t, "simple_block")) return .{ .simple = try d.provider(o.get("to_place").?) };
        if (eq(u8, t, "block_column")) {
            const a = o.get("layers").?.array.items;
            const h = try al.alloc(pv.Int, a.len);
            const s = try al.alloc(Prov, a.len);
            for (a, h, s) |e, *x, *y| {
                x.* = try pv.Int.read(al, e.object.get("height").?);
                y.* = try d.provider(e.object.get("provider").?);
            }
            return .{ .column = .{ .h = h, .s = s, .d = try dt.dir(o.get("direction").?.string), .ok = try d.pred(o.get("allowed_placement").?), .tip = flag(o, "prioritize_tip", false) } };
        }
        if (eq(u8, t, "disk")) return .{ .disk = .{ .s = try d.provider(o.get("state_provider").?), .on = try d.pred(o.get("target").?), .r = try pv.Int.read(al, o.get("radius").?), .h = @intCast(int(o, "half_height", 0)) } };
        if (eq(u8, t, "spring_feature")) {
            const s = g.named(o.get("state").?.object.get("id").?.string); // Quellen sehen als Block immer gleich aus
            return .{ .spring = .{ .s = s, .below = flag(o, "requires_block_below", true), .rocks = @intCast(int(o, "rock_count", 4)), .holes = @intCast(int(o, "hole_count", 1)), .ok = try d.set(o.get("valid_blocks").?) } };
        }
        if (eq(u8, t, "freeze_top_layer")) return .{ .freeze = .{ .ice = g.named("minecraft:ice"), .snow = g.named("minecraft:snow") } };
        const wet = eq(u8, t, "waterlogged_vegetation_patch");
        if (wet or eq(u8, t, "vegetation_patch")) return .{ .patch = .{ .rep = try d.set(o.get("replaceable").?), .ground = try d.provider(o.get("ground_state").?), .veg = try l.place(o.get("vegetation_feature").?), .up = eq(u8, o.get("surface").?.string, "ceiling"), .depth = try pv.Int.read(al, o.get("depth").?), .extra = pv.num(o.get("extra_bottom_block_chance").?), .range = @intCast(int(o, "vertical_range", 1)), .chance = pv.num(o.get("vegetation_chance").?), .r = try pv.Int.read(al, o.get("xz_radius").?), .edge = pv.num(o.get("extra_edge_column_chance").?), .wet = wet } };
        if (eq(u8, t, "bamboo")) {
            const b = struct {
                fn f(q: *dt.Data, lv: []const u8, st: []const u8) !u16 {
                    return q.g.full.get(try std.fmt.allocPrint(q.al, "minecraft:bamboo[age=1,leaves={s},stage={s}]", .{ lv, st })) orelse error.Block;
                }
            }.f;
            return .{ .bamboo = .{ .p = pv.num(o.get("probability").?), .trunk = try b(d, "none", "0"), .last = try b(d, "large", "1"), .large = try b(d, "large", "0"), .small = try b(d, "small", "0"), .podzol = g.named("minecraft:podzol"), .on = try d.tag("beneath_bamboo_podzol_replaceable") } };
        }
        if (eq(u8, t, "random_selector")) {
            const a = o.get("features").?.array.items;
            const c = try al.alloc(f32, a.len);
            const f = try al.alloc(*const Placed, a.len);
            for (a, c, f) |e, *x, *y| {
                x.* = pv.num(e.object.get("chance").?);
                y.* = try l.place(e.object.get("feature").?);
            }
            return .{ .random = .{ .c = c, .f = f, .last = try l.place(o.get("default").?) } };
        }
        if (eq(u8, t, "weighted_random_selector")) {
            const a = o.get("features").?.array.items;
            const c = try al.alloc(i32, a.len);
            const f = try al.alloc(*const Placed, a.len);
            var sum: i32 = 0;
            for (a, c, f) |e, *x, *y| {
                sum += @intCast(int(e.object, "weight", 1));
                x.* = sum;
                y.* = try l.place(e.object.get("data").?);
            }
            return .{ .weighted = .{ .w = c, .f = f } };
        }
        if (eq(u8, t, "simple_random_selector")) return .{ .anyOf = try l.listOf(o.get("features").?) };
        if (eq(u8, t, "random_boolean_selector")) return .{ .flip = .{ try l.place(o.get("feature_true").?), try l.place(o.get("feature_false").?) } };
        if (eq(u8, t, "sequence")) return .{ .seq = try l.listOf(o.get("features").?) };
        if (eq(u8, t, "overlay")) return .{ .over = try l.listOf(o.get("features").?) };
        if (eq(u8, t, "fallen_tree")) return .{ .fallen = .{ .trunk = try d.provider(o.get("trunk_provider").?), .len = try pv.Int.read(al, o.get("log_length").?), .stump = try tree.decos(l, o.get("stump_decorators").?), .log = try tree.decos(l, o.get("log_decorators").?) } };
        const red = eq(u8, t, "huge_red_mushroom");
        if (red or eq(u8, t, "huge_brown_mushroom")) return .{ .mush = .{ .cap = try d.provider(o.get("cap_provider").?), .stem = try d.provider(o.get("stem_provider").?), .r = @intCast(int(o, "foliage_radius", 2)), .on = try d.pred(o.get("can_place_on").?), .red = red, .rep = try d.merge(&.{ d.air, try d.tag("replaceable_by_mushrooms") }, 0) } };
        if (eq(u8, t, "block_blob")) return .{ .blob = .{ .s = try d.state(o.get("state").?), .on = try d.pred(o.get("can_place_on").?) } };
        if (eq(u8, t, "vines")) return .{ .vines = g.named("minecraft:vine") };
        if (eq(u8, t, "root_system")) return .{ .roots = .{ .f = try l.place(o.get("feature").?), .need = @intCast(int(o, "required_vertical_space_for_tree", 1)), .dist = @intCast(int(o, "level_test_distance", 0)), .dev = @intCast(int(o, "max_level_deviation", 0)), .r = @intCast(int(o, "root_radius", 1)), .rep = try d.set(o.get("root_replaceable").?), .s = try d.provider(o.get("root_state_provider").?), .n = @intCast(int(o, "root_placement_attempts", 1)), .high = @intCast(int(o, "root_column_max_height", 1)), .hr = @intCast(int(o, "hanging_root_radius", 1)), .hv = @intCast(int(o, "hanging_roots_vertical_span", 0)), .hs = try d.provider(o.get("hanging_root_state_provider").?), .hn = @intCast(int(o, "hanging_root_placement_attempts", 1)), .water = @intCast(int(o, "allowed_vertical_water_for_tree", 1)), .ok = try d.pred(o.get("allowed_tree_position").?) } };
        if (eq(u8, t, "tree")) return .{ .tree = try tree.read(l, o) };
        if (eq(u8, t, "coral_tree")) return .{ .coralTree = try l.place(o.get("feature").?) };
        if (eq(u8, t, "coral_claw")) return .{ .coralClaw = try l.place(o.get("feature").?) };
        if (mehr.read(l, t, o)) |m| return .{ .more = m } else |e| if (e != error.Art) return e;
        return .{ .rock = try rock.read(l, t, o) };
    }
    pub const Alt = struct { s: *const Set, lo: i32, hi: i32 };
    pub fn rule(l: *Loader, v: J) anyerror![]const Alt {
        const o = v.object;
        const t = dt.short(o.get("predicate_type").?.string);
        const eq = std.mem.eql;
        const d = l.d;
        const one = struct {
            fn f(q: *Loader, s: *const Set, a: i32, b: i32) ![]const Alt {
                const r = try q.al.alloc(Alt, 1);
                r[0] = .{ .s = s, .lo = a, .hi = b };
                return r;
            }
        }.f;
        if (eq(u8, t, "tag_match")) return one(l, try d.set(.{ .string = try std.fmt.allocPrint(l.al, "#{s}", .{o.get("tag").?.string}) }), -9999, 9999);
        if (eq(u8, t, "block_match")) return one(l, try d.set(o.get("block").?), -9999, 9999);
        if (eq(u8, t, "blockstate_match")) {
            const s = try d.fresh();
            s.put(try d.state(o.get("block_state").?));
            return one(l, s, -9999, 9999);
        }
        const every = try d.merge(&.{d.none}, 2);
        if (eq(u8, t, "always_true")) return one(l, every, -9999, 9999);
        if (eq(u8, t, "height_match")) return one(l, every, @intCast(@max(-9999, int(o, "min_inclusive", -9999))), @intCast(@min(9999, int(o, "max_inclusive", 9999))));
        if (eq(u8, t, "not")) {
            const a = try l.rule(o.get("rule").?);
            if (a.len != 1 or a[0].lo != -9999 or a[0].hi != 9999) return error.Regel;
            return one(l, try d.merge(&.{a[0].s}, 2), -9999, 9999);
        }
        if (eq(u8, t, "any_of")) {
            var r: std.ArrayList(Alt) = .empty;
            for (o.get("rules").?.array.items) |e| try r.appendSlice(l.al, try l.rule(e));
            return r.items;
        }
        if (eq(u8, t, "all_of")) {
            var cur = try one(l, every, -9999, 9999);
            for (o.get("rules").?.array.items) |e| {
                var r: std.ArrayList(Alt) = .empty;
                for (try l.rule(e)) |a| for (cur) |b| if (@max(a.lo, b.lo) <= @min(a.hi, b.hi)) try r.append(l.al, .{ .s = try d.merge(&.{ a.s, b.s }, 1), .lo = @max(a.lo, b.lo), .hi = @min(a.hi, b.hi) });
                cur = r.items;
            }
            return cur;
        }
        return error.Regel;
    }
    /// Die Formen einer Adergröße rechnet ein anderer Faden; fertig sind sie nach `join`
    fn shape(l: *Loader, size: i32) ![]const []const Ore.Row {
        for (l.forms.items) |j| if (j.size == size) return j.out;
        const j = try l.al.create(Shape);
        j.* = .{ .al = l.al, .size = size, .out = try l.al.alloc([]const Ore.Row, 64) };
        for (j.out) |*e| e.* = &.{};
        try l.forms.append(l.al, j);
        j.t = std.Thread.spawn(.{}, Shape.run, .{j}) catch null;
        if (j.t == null) j.run();
        return j.out;
    }
    pub fn join(l: *Loader) void {
        for (l.forms.items) |j| {
            if (j.t) |t| t.join();
            j.t = null;
        }
    }
    const Shape = struct {
        al: std.mem.Allocator,
        size: i32,
        out: [][]const Ore.Row,
        t: ?std.Thread = null,
        fn run(j: *Shape) void {
            shapes(j.al, j.size, j.out) catch {}; // ohne Speicher bleiben die Adern leer
        }
    };
    pub fn ore(l: *Loader, o: std.json.ObjectMap) !Ore {
        var r: std.ArrayList(Ore.Part) = .empty;
        for (o.get("targets").?.array.items) |e| {
            const to = try l.d.state(e.object.get("state").?);
            for (try l.rule(e.object.get("target").?)) |a| {
                var p = Ore.Part{ .s = a.s, .few = @splat(0xffff), .n = 0, .lo = a.lo, .hi = a.hi, .to = to };
                for (a.s.b, 0..) |b, i| {
                    var m = b;
                    while (m != 0) : (m &= m - 1) {
                        if (p.n < 8) p.few[p.n] = @intCast(i * 64 + @ctz(m));
                        if (p.n < 9) p.n += 1;
                    }
                }
                try r.append(l.al, p);
            }
        }
        const size: i32 = @intCast(int(o, "size", 0));
        return .{ .p = r.items, .size = size, .forms = try l.shape(size), .skip = pv.num(o.get("discard_chance_on_air_exposure").?) };
    }
    /// Schritte in fester Reihenfolge: Zeilen „Schritt Nummer Name“
    pub fn steps(l: *Loader, text: []const u8) ![]Step {
        var out: std.ArrayList(Step) = .empty;
        var it = std.mem.tokenizeScalar(u8, text, '\n');
        var f: std.ArrayList(*const Placed) = .empty;
        var id: std.ArrayList(i32) = .empty;
        var cur: usize = 0;
        while (it.next()) |ln| {
            var q = std.mem.tokenizeScalar(u8, ln, ' ');
            const s = try std.fmt.parseInt(usize, q.next().?, 10);
            while (cur < s) : (cur += 1) {
                try out.append(l.al, .{ .f = f.items, .id = id.items });
                f = .empty;
                id = .empty;
            }
            try id.append(l.al, try std.fmt.parseInt(i32, q.next().?, 10));
            try f.append(l.al, try l.place(.{ .string = q.next().? }));
        }
        try out.append(l.al, .{ .f = f.items, .id = id.items });
        return out.items;
    }
};
/// Alle Merkmale eines Chunks; `have` die Biome der 3x3 Chunks
pub fn chunk(v: *V, steps: []const Step, seed: i64, cx: i32, cz: i32, have: u128, starts: []const *const ort.Start) void {
    v.start(cx, cz);
    v.have = have;
    v.world(seed);
    v.r.seed(seed);
    const a = v.r.long() | 1;
    const b = v.r.long() | 1;
    const deco = (@as(i64, cx * 16) *% a +% @as(i64, cz * 16) *% b) ^ seed;
    const o = P{ .x = cx * 16, .y = v.minY, .z = cz * 16 };
    const own = bau.Box{ .a = .{ .x = o.x, .y = -9999, .z = o.z }, .b = .{ .x = o.x + 15, .y = 9999, .z = o.z + 15 } };
    var at: usize = 0;
    for (steps, 0..) |s, k| {
        var last: i32 = -1;
        while (at < starts.len and starts[at].s.step <= k) : (at += 1) {
            const e = starts[at];
            if (!e.box.hits(own)) continue;
            if (e.s.idx != last) v.r.seed(deco +% e.s.idx +% 10000 * @as(i64, @intCast(k)));
            last = e.s.idx;
            const t = if (costs != null) ticks() else 0;
            ort.place(v, e, cx, cz);
            if (costs) |c| (c.getOrPutValue(std.heap.page_allocator, e.s.name, 0) catch unreachable).value_ptr.* += ticks() - t;
        }
        for (s.f, s.id) |f, id| if (f.bio & have != 0) {
            if (only) |n| if (!std.mem.eql(u8, n, f.name)) continue;
            v.r.seed(deco +% id +% 10000 * @as(i64, @intCast(k)));
            const t = if (costs != null) ticks() else 0;
            _ = run(v, f, 0, o, f);
            if (costs) |c| (c.getOrPutValue(std.heap.page_allocator, f.name, 0) catch unreachable).value_ptr.* += ticks() - t;
        };
    }
}
pub var only: ?[]const u8 = null;
pub var costs: ?*std.StringHashMapUnmanaged(u64) = null; // Takte je Merkmal
pub fn ticks() u64 {
    var hi: u32 = undefined;
    var lo: u32 = undefined;
    asm volatile ("rdtsc"
        : [hi] "={edx}" (hi),
          [lo] "={eax}" (lo),
    );
    return @as(u64, hi) << 32 | lo;
}
pub fn placeAt(v: *V, p: *const Placed, o: P) bool {
    return run(v, p, 0, o, p);
}
fn run(v: *V, p: *const Placed, i: usize, o: P, top: *const Placed) bool {
    if (i == p.mods.len) return feature(v, p.f, o);
    return modify(v, p, &p.mods[i], i, o, top);
}
fn modify(v: *V, p: *const Placed, m: *const Mod, i: usize, o: P, top: *const Placed) bool {
    const r = &v.r;
    switch (m.*) {
        .count, .noise, .thresh => {
            const n = switch (m.*) {
                .count => |*c| c.get(r),
                .noise => |c| @as(i32, @intFromFloat(@ceil((@as(f64, sx.biomeInfo(@as(f64, @floatFromInt(o.x)) / c.f, @as(f64, @floatFromInt(o.z)) / c.f)) + c.o) * c.r))),
                .thresh => |c| if (@as(f64, sx.biomeInfo(@as(f64, @floatFromInt(o.x)) / 200.0, @as(f64, @floatFromInt(o.z)) / 200.0)) < c.l) c.lo else c.hi,
                else => unreachable,
            };
            var any = false;
            var k: i32 = 0;
            if (i == 0) if (p.need) |set| {
                const first = p.mods[1] == .square;
                while (k < n) : (k += 1) {
                    var c = o;
                    if (!first) c.y = p.mods[1].height.get(r, v.d.g);
                    c.x += r.int(16);
                    c.z += r.int(16);
                    if (first) c.y = p.mods[2].height.get(r, v.d.g);
                    if (!set.has(v.get(c))) continue;
                    any = run(v, p, 3, c, top) or any;
                }
                return any;
            };
            // Gruppe um einen Punkt: liegt schon der Punkt im falschen Biom, entfällt sie ganz
            if (!strict and i > 0 and i + 2 < p.mods.len and p.mods[i + 1] == .off and p.mods[i + 2] == .biome and
                v.have & ~top.bio != 0 and top.bio >> @intCast(v.biome(o)) & 1 == 0) return false;
            while (k < n) : (k += 1) any = run(v, p, i + 1, o, top) or any;
            return any;
        },
        .square => {
            const x = r.int(16);
            return run(v, p, i + 1, o.add(x, 0, r.int(16)), top);
        },
        .hmap => |h| {
            const y = v.height(h, o.x, o.z);
            return y > v.minY and run(v, p, i + 1, .{ .x = o.x, .y = y, .z = o.z }, top);
        },
        .height => |*h| return run(v, p, i + 1, .{ .x = o.x, .y = h.get(r, v.d.g), .z = o.z }, top),
        .rare => |c| if (!(r.float() < c)) return false,
        .biome => if (v.have & ~top.bio != 0 and top.bio >> @intCast(v.biome(o)) & 1 == 0) return false,
        .depth => |n| if (v.height(0, o.x, o.z) - v.height(1, o.x, o.z) > n) return false,
        .rel => |q| {
            const h: i64 = v.height(q.h, o.x, o.z);
            if (o.y < h + q.lo or o.y > h + q.hi) return false;
        },
        .scan => |*q| {
            var c = o;
            // über der Oberfläche kommt nur noch Luft
            if (q.d == 1 and q.goal == .set and o.y >= v.height(0, o.x, o.z) and q.goal.set.o.y >= 0 and !q.goal.set.s.has(0)) return false;
            if (!v.test_(&q.ok, c)) return false;
            var k: i32 = 0;
            while (k < q.n) : (k += 1) {
                if (v.test_(&q.goal, c)) return run(v, p, i + 1, c, top);
                c = c.go(q.d, 1);
                if (c.y < v.minY or c.y >= v.minY + v.high) return false;
                if (!v.test_(&q.ok, c)) break;
            }
            return v.test_(&q.goal, c) and run(v, p, i + 1, c, top);
        },
        .pred => |*q| if (!v.test_(q, o)) return false,
        .off => |*q| {
            const x = q[0].get(r);
            const y = q[1].get(r);
            return run(v, p, i + 1, o.add(x, y, q[2].get(r)), top);
        },
        .layers => |*c| {
            // erst alle Orte suchen, dann setzen
            var l: [4096]P = undefined;
            var n: usize = 0;
            var k: i32 = 0;
            while (true) : (k += 1) {
                var got = false;
                var j: i32 = 0;
                while (j < c.get(r)) : (j += 1) {
                    const x = o.x + r.int(16);
                    const z = o.z + r.int(16);
                    const y = ground(v, x, z, k) orelse continue;
                    if (n < l.len) l[n] = .{ .x = x, .y = y, .z = z };
                    n += 1;
                    got = true;
                }
                if (!got) break;
            }
            var any = false;
            for (l[0..@min(n, l.len)]) |q| any = run(v, p, i + 1, q, top) or any;
            return any;
        },
        .fixed => |l| {
            var any = false;
            for (l) |c| if (c.x >> 4 == o.x >> 4 and c.z >> 4 == o.z >> 4) {
                any = run(v, p, i + 1, c, top) or any;
            };
            return any;
        },
        .pick => |l| return modify(v, p, &l[@intCast(r.int(@intCast(l.len)))], i, o, top),
        .box => |*q| {
            const h = q.y.get(r);
            const a = q.xz.get(r);
            const b = q.xz.get(r);
            var any = false;
            var x: i32 = 0;
            while (x <= a) : (x += 1) {
                var y: i32 = 0;
                while (y <= h) : (y += 1) {
                    var z: i32 = 0;
                    while (z <= b) : (z += 1) {
                        const ex = x == 0 or x == a;
                        const ey = y == 0 or y == h;
                        const ez = z == 0 or z == b;
                        if ((q.edge or !(ex and ey) and !(ez and ey) and !(ex and ez)) and (q.in or ex or ey or ez)) any = run(v, p, i + 1, o.add(x, y, z), top) or any;
                    }
                }
            }
            return any;
        },
    }
    return run(v, p, i + 1, o, top);
}
/// n-ter Boden von oben, unter dem Luft oder Flüssigkeit liegt
fn ground(v: *V, x: i32, z: i32, n: i32) ?i32 {
    const d = v.d;
    var p = P{ .x = x, .y = v.height(2, x, z), .z = z };
    var k = n;
    const open = struct {
        fn f(q: *const dt.Data, s: u16) bool {
            return q.ex[s].air or q.ex[s].liquid;
        }
    }.f;
    var was = open(d, v.get(p));
    while (p.y >= v.minY + 1) {
        p.y -= 1;
        const s = v.get(p);
        const now = open(d, s);
        if (was and !now and s != d.bedrock) {
            if (k == 0) return p.y + 1;
            k -= 1;
        }
        was = now;
    }
    return null;
}
pub fn feature(v: *V, f: *const Feat, o: P) bool {
    const d = v.d;
    const r = &v.r;
    switch (f.*) {
        .none => return false,
        .ore => |*q| return ores(v, q, o),
        .simple => |*q| {
            const s = v.state(q, o) orelse return false;
            if (!v.alive(s, o)) return false;
            if (d.ex[s].dbl) {
                const a = o.add(0, 1, 0);
                const e = v.ex(a);
                if (!e.air and (e.fluid != d.ex[s].fluid or !e.repl)) return false;
                v.put(o, d.half[0][d.wl[@intFromBool(v.ex(o).water)][s]]);
                v.put(a, d.half[1][d.wl[@intFromBool(e.water)][s]]);
            } else v.put(o, s);
            return true;
        },
        .column => |*q| {
            var h: [8]i32 = undefined;
            var sum: i32 = 0;
            for (q.h, 0..) |*x, i| {
                h[i] = x.get(r);
                sum += h[i];
            }
            if (sum == 0) return false;
            var n = o.go(q.d, 1);
            var y: i32 = 0;
            while (y < sum) : (y += 1) {
                if (!v.test_(&q.ok, n)) {
                    var cut = sum - y;
                    for (0..q.h.len) |i| {
                        const k = if (q.tip) i else q.h.len - 1 - i;
                        const c = @min(h[k], cut);
                        cut -= c;
                        h[k] -= c;
                        if (cut <= 0) break;
                    }
                    break;
                }
                n = n.go(q.d, 1);
            }
            var c = o;
            for (q.s, 0..) |*s, i| {
                var k: i32 = 0;
                while (k < h[i]) : (k += 1) {
                    v.put(c, v.sure(s, c));
                    c = c.go(q.d, 1);
                }
            }
            return true;
        },
        .disk => |*q| {
            var any = false;
            const n = q.r.get(r);
            var dz = -n;
            while (dz <= n) : (dz += 1) {
                var dx = -n;
                while (dx <= n) : (dx += 1) if (dx * dx + dz * dz <= n * n) {
                    var y = o.y + q.h;
                    while (y > o.y - q.h - 1) : (y -= 1) {
                        const c = P{ .x = o.x + dx, .y = y, .z = o.z + dz };
                        if (v.test_(&q.on, c)) if (v.state(&q.s, c)) |s| {
                            v.put(c, s);
                            any = true;
                        };
                    }
                };
            }
            return any;
        },
        .spring => |*q| {
            if (!v.has(o.add(0, 1, 0), q.ok)) return false;
            const low = v.get(o.add(0, -1, 0));
            if (q.below and !q.ok.has(low)) return false;
            const c = v.get(o);
            if (!d.ex[c].air and !q.ok.has(c)) return false;
            var rocks: i32 = 0;
            var holes: i32 = 0;
            for ([_]u8{ 4, 5, 2, 3, 0 }) |k| {
                const s = v.get(o.go(k, 1));
                rocks += @intFromBool(q.ok.has(s));
                holes += @intFromBool(d.ex[s].air);
            }
            if (rocks != q.rocks or holes != q.holes) return false;
            v.put(o, q.s);
            return true;
        },
        .freeze => |*q| {
            freeze(v, o, q.ice, q.snow);
            return true;
        },
        .patch => return patch(v, &f.patch, o),
        .bamboo => |*q| {
            if (!v.isAir(o) or !v.alive(q.trunk, o)) return false;
            const h = r.int(12) + 5;
            if (r.float() < q.p) {
                const n = r.int(4) + 1;
                var x = -n;
                while (x <= n) : (x += 1) {
                    var z = -n;
                    while (z <= n) : (z += 1) if (x * x + z * z <= n * n) {
                        const c = P{ .x = o.x + x, .y = v.height(0, o.x + x, o.z + z) - 1, .z = o.z + z };
                        if (v.has(c, q.on)) v.put(c, q.podzol);
                    };
                }
            }
            var c = o;
            var i: i32 = 0;
            while (i < h and v.isAir(c)) : (i += 1) {
                v.put(c, q.trunk);
                c.y += 1;
            }
            if (c.y - o.y >= 3) {
                v.put(c, q.last);
                v.put(c.add(0, -1, 0), q.large);
                v.put(c.add(0, -2, 0), q.small);
            }
            return true;
        },
        .random => |*q| {
            for (q.c, q.f) |c, p| if (r.float() < c) return placeAt(v, p, o);
            return placeAt(v, q.last, o);
        },
        .weighted => |*q| {
            const k = r.int(q.w[q.w.len - 1]);
            for (q.w, q.f) |c, p| if (k < c) return placeAt(v, p, o);
            unreachable;
        },
        .anyOf => |l| return placeAt(v, l[@intCast(r.int(@intCast(l.len)))], o),
        .flip => |l| return placeAt(v, if (r.yes()) l[0] else l[1], o),
        .seq => |l| {
            for (l) |p| if (!placeAt(v, p, o)) return false;
            return true;
        },
        .over => |l| {
            var any = false;
            for (l) |p| any = placeAt(v, p, o) or any;
            return any;
        },
        .fallen => |*q| return tree.fallen(v, q, o),
        .tree => |*q| return tree.place(v, q, o),
        .mush => return mushroom(v, &f.mush, o),
        .blob => |*q| {
            var c = o;
            while (c.y > v.minY + 3 and !v.test_(&q.on, c.add(0, -1, 0))) c.y -= 1;
            if (c.y <= v.minY + 3) return false;
            for (0..3) |_| {
                const x = r.int(2);
                const y = r.int(2);
                const z = r.int(2);
                const t = @as(f32, @floatFromInt(x + y + z)) * 0.333 + 0.5;
                var dz = -z;
                while (dz <= z) : (dz += 1) {
                    var dy = -y;
                    while (dy <= y) : (dy += 1) {
                        var dx = -x;
                        while (dx <= x) : (dx += 1) if (@as(f32, @floatFromInt(dx * dx + dy * dy + dz * dz)) <= t * t) v.put(c.add(dx, dy, dz), q.s);
                    }
                }
                const a = -1 + r.int(2);
                const b = -r.int(2);
                c = c.add(a, b, -1 + r.int(2));
            }
            return true;
        },
        .vines => |s| {
            if (!v.isAir(o)) return false;
            for ([_]u8{ 1, 2, 3, 4, 5 }) |k| if (v.sturdy(o.go(k, 1), k ^ 1)) {
                v.put(o, d.side[k][1][s]);
                return true;
            };
            return false;
        },
        .roots => return roots(v, &f.roots, o),
        .coralTree => |p| {
            var c = o;
            const h = r.int(3) + 1;
            for (0..@intCast(h)) |_| {
                if (!placeAt(v, p, c)) return true;
                c.y += 1;
            }
            const topp = c;
            const n: usize = @intCast(r.int(3) + 2);
            var l = dt.plane;
            r.shuffle(u8, &l);
            for (l[0..n]) |k| {
                c = topp.go(k, 1);
                const bh = r.int(5) + 2;
                var seg: i32 = 0;
                var j: i32 = 0;
                while (j < bh and placeAt(v, p, c)) : (j += 1) {
                    seg += 1;
                    c.y += 1;
                    if (j == 0 or seg >= 2 and r.float() < 0.25) {
                        c = c.go(k, 1);
                        seg = 0;
                    }
                }
            }
            return true;
        },
        .coralClaw => |p| {
            if (!placeAt(v, p, o)) return false;
            const claw = dt.plane[@intCast(r.int(4))];
            const n: usize = @intCast(r.int(2) + 2);
            var l = [3]u8{ claw, dt.cw[claw], dt.cw[claw] ^ 1 };
            r.shuffle(u8, &l);
            for (l[0..n]) |k| {
                const side = r.int(2) + 1;
                var c = o.go(k, 1);
                var in: i32 = undefined;
                var seg: u8 = undefined;
                if (k == claw) {
                    seg = claw;
                    in = r.int(3) + 2;
                } else {
                    c.y += 1;
                    seg = if (r.int(2) == 0) k else 1;
                    in = r.int(3) + 3;
                }
                var i: i32 = 0;
                while (i < side and placeAt(v, p, c)) : (i += 1) c = c.go(seg, 1);
                c = c.go(seg, -1).add(0, 1, 0);
                i = 0;
                while (i < in) : (i += 1) {
                    c = c.go(claw, 1);
                    if (!placeAt(v, p, c)) break;
                    if (r.float() < 0.25) c.y += 1;
                }
            }
            return true;
        },
        .rock => |*q| return rock.place(v, q, o),
        .more => |*q| return mehr.place(v, q, o),
    }
}
fn roots(v: *V, q: anytype, o: P) bool {
    const r = &v.r;
    if (!v.isAir(o)) return false;
    var c = o;
    var y: i32 = 0;
    const ok = while (y < q.high) : (y += 1) {
        c.y += 1;
        if (v.height(0, c.x, c.z) < c.y) break false;
        if (!v.test_(&q.ok, c)) continue;
        const space = for (1..@intCast(q.need + 1)) |i| {
            const e = v.ex(c.add(0, @intCast(i), 0));
            if (!e.air and !(@as(i32, @intCast(i)) + 1 <= q.water and e.water)) break false;
        } else if (q.dist > 0) for ([_]u8{ 3, 4, 2, 5 }) |k| {
            const s = c.go(k, q.dist);
            if (v.isAir(s.add(0, -q.dev, 0)) or !v.isAir(s.add(0, q.dev, 0))) break false;
        } else true else true;
        if (!space) continue;
        const b = v.ex(c.add(0, -1, 0));
        if (b.lava or !b.solid) break false;
        if (placeAt(v, q.f, c)) {
            var h = o.y;
            while (h < o.y + y) : (h += 1) for (0..@intCast(q.n)) |_| {
                const x = r.int(q.r) - r.int(q.r);
                const s = P{ .x = o.x + x, .y = h, .z = o.z + r.int(q.r) - r.int(q.r) };
                if (v.has(s, q.rep)) v.put(s, v.sure(&q.s, s));
            };
            break true;
        }
    } else false;
    if (ok) for (0..@intCast(q.hn)) |_| {
        const x = r.int(q.hr) - r.int(q.hr);
        const yy = r.int(q.hv) - r.int(q.hv);
        const s = o.add(x, yy, r.int(q.hr) - r.int(q.hr));
        if (v.isAir(s)) {
            const t = v.sure(&q.hs, s);
            if (v.alive(t, s) and v.sturdy(s.add(0, 1, 0), 0)) v.put(s, t);
        }
    };
    return true;
}
fn mushroom(v: *V, q: anytype, o: P) bool {
    const r = &v.r;
    const d = v.d;
    var h = r.int(3) + 4;
    if (r.int(12) == 0) h *= 2;
    if (o.y < v.minY + 1 or o.y + h + 1 > v.minY + 383) return false;
    if (!v.test_(&q.on, o.add(0, -1, 0))) return false;
    var dy: i32 = 0;
    while (dy <= h) : (dy += 1) {
        const n: i32 = if (q.red) 0 else if (dy <= 3) 0 else q.r;
        var x = -n;
        while (x <= n) : (x += 1) {
            var z = -n;
            while (z <= n) : (z += 1) {
                const s = v.get(o.add(x, dy, z));
                if (!d.ex[s].air and !d.leaves.has(s)) return false;
            }
        }
    }
    const put = struct {
        fn f(w: *V, e: anytype, p: P, s: u16) void {
            if (w.has(p, e.rep)) w.put(p, s);
        }
    }.f;
    dy = if (q.red) h - 3 else h;
    while (dy <= h) : (dy += 1) {
        const n = if (q.red and dy >= h) q.r - 1 else q.r;
        const c = q.r - 2;
        var x = -n;
        while (x <= n) : (x += 1) {
            var z = -n;
            while (z <= n) : (z += 1) {
                const xe = x == -n or x == n;
                const ze = z == -n or z == n;
                if (if (q.red) dy < h and xe == ze else xe and ze) continue;
                var s = v.sure(&q.cap, o);
                if (q.red) {
                    s = d.side[1][@intFromBool(dy >= h - 1)][s];
                    s = d.side[4][@intFromBool(x < -c)][s];
                    s = d.side[5][@intFromBool(x > c)][s];
                    s = d.side[2][@intFromBool(z < -c)][s];
                    s = d.side[3][@intFromBool(z > c)][s];
                } else {
                    s = d.side[4][@intFromBool(x == -n or ze and x == 1 - n)][s];
                    s = d.side[5][@intFromBool(x == n or ze and x == n - 1)][s];
                    s = d.side[2][@intFromBool(z == -n or xe and z == 1 - n)][s];
                    s = d.side[3][@intFromBool(z == n or xe and z == n - 1)][s];
                }
                put(v, q, o.add(x, dy, z), s);
            }
        }
    }
    dy = 0;
    while (dy < h) : (dy += 1) put(v, q, o.add(0, dy, 0), v.sure(&q.stem, o));
    return true;
}
fn isWarm(b: anytype) bool {
    return !b.frozen and b.temp - 0.25 > 0.15 + 0.3;
}
fn freeze(v: *V, o: P, ice: u16, snow: u16) void {
    const d = v.d;
    const g = d.g;
    var some = false;
    for (g.biomes.items, 0..) |*b, i| if (v.have >> @intCast(i) & 1 != 0 and !isWarm(b)) {
        some = true;
    };
    if (!some) return;
    const hs: @Vector(256, i16) = v.c[4].h[2];
    const same = v.uniform(@reduce(.Min, hs), @reduce(.Max, hs));
    var last: u8 = 255;
    var warm = false; // Biom friert auch ganz oben nicht
    var wr: [16]?u16 = @splat(null);
    var lr: [16]?[16]f32 = @splat(null);
    const S = struct {
        fn frost(w1: *[16]?u16, l1: *[16]?[16]f32, e: anytype, q: P, y: i32, dx: usize, dz: usize, sea: i32) bool {
            const up = y - sea - 17;
            // ohne Rauschen entscheidbar?
            const t0 = @min(e.temp, if (e.frozen) 0.2 else e.temp);
            const t1 = if (e.frozen) @max(e.temp, 0.2) else e.temp;
            const f: f32 = @floatFromInt(@max(up, 0));
            const r: f32 = if (up > 0) 8.01 else 0;
            if (t1 - (f - r) * 0.00125 < 0.1499) return true;
            if (t0 - (f + r) * 0.00125 > 0.1501) return false;
            var t = e.temp;
            if (e.frozen) {
                if (w1[dz] == null) w1[dz] = sx.warmRow(q.x, q.z + @as(i32, @intCast(dz)));
                if (w1[dz].? >> @intCast(dx) & 1 != 0) t = 0.2;
            }
            if (up > 0) {
                if (l1[dz] == null) l1[dz] = sx.liftRow(q.x, q.z + @as(i32, @intCast(dz)));
                t -= (l1[dz].?[dx] + @as(f32, @floatFromInt(y)) - @as(f32, @floatFromInt(sea + 17))) * 0.05 / 40.0;
            }
            return t < 0.15;
        }
    };
    for (0..16) |dx| for (0..16) |dz| {
        const x = o.x + @as(i32, @intCast(dx));
        const z = o.z + @as(i32, @intCast(dz));
        const y = v.height(2, x, z);
        const p = P{ .x = x, .y = y, .z = z };
        const b = same orelse v.biome(p);
        const bio = &g.biomes.items[b];
        if (b != last) {
            last = b;
            warm = isWarm(bio);
        }
        if (warm) continue;
        const u = p.add(0, -1, 0);
        const us = v.get(u);
        if (d.waterSet.has(us) and d.ex[us].src and S.frost(&wr, &lr, bio, o, u.y, dx, dz, v.sea)) v.put(u, ice);
        if (bio.rain) {
            const s = v.get(p);
            // Rauschen zuletzt, es ist das Teuerste
            if ((d.ex[s].air or d.block[s] == d.block[snow]) and v.alive(snow, p) and S.frost(&wr, &lr, bio, o, y, dx, dz, v.sea)) {
                v.put(p, snow);
                v.put(u, d.snowy[v.get(u)]);
            }
        }
    };
}
fn patch(v: *V, q: anytype, o: P) bool {
    const r = &v.r;
    const d = v.d;
    const rx = q.r.get(r) + 1;
    const rz = q.r.get(r) + 1;
    const in: u8 = @intFromBool(q.up);
    const out = in ^ 1;
    var list: [1024]P = undefined;
    var n: usize = 0;
    var dx = -rx;
    while (dx <= rx) : (dx += 1) {
        var dz = -rz;
        while (dz <= rz) : (dz += 1) {
            const ex = dx == -rx or dx == rx;
            const ez = dz == -rz or dz == rz;
            if (ex and ez) continue;
            if ((ex or ez) and (q.edge == 0 or r.float() > q.edge)) continue;
            var c = o.add(dx, 0, dz);
            var k: i32 = 0;
            while (k < q.range and v.isAir(c)) : (k += 1) c = c.go(in, 1);
            k = 0;
            while (k < q.range and !v.isAir(c)) : (k += 1) c = c.go(out, 1);
            const u = c.go(in, 1);
            if (!v.isAir(c) or !v.sturdy(u, out)) continue;
            const deep = q.depth.get(r) + @as(i32, @intFromBool(q.extra > 0 and r.float() < q.extra));
            var b = u;
            const ok = for (0..@intCast(deep)) |i| {
                const s = v.sure(&q.ground, b);
                const have = v.get(b);
                if (d.block[s] != d.block[have]) {
                    if (!q.rep.has(have)) break i != 0;
                    v.put(b, s);
                    b = b.go(in, 1);
                }
            } else true;
            if (ok and n < list.len) {
                list[n] = u;
                n += 1;
            }
        }
    }
    n = tree.order(list[0..n]);
    if (q.wet) {
        var k: usize = 0;
        for (list[0..n]) |p| {
            const open = for ([_]u8{ 2, 5, 3, 4, 0 }) |f| {
                if (!v.sturdy(p.go(f, 1), f ^ 1)) break true;
            } else false;
            if (!open) {
                list[k] = p;
                k += 1;
            }
        }
        n = tree.order(list[0..k]);
        for (list[0..n]) |p| v.put(p, d.g.water);
    }
    for (list[0..n]) |p| if (q.chance > 0 and r.float() < q.chance) {
        if (q.wet) {
            if (placeAt(v, q.veg, p)) v.put(p, d.wl[1][v.get(p)]);
        } else _ = placeAt(v, q.veg, p.go(out, 1));
    };
    return n > 0;
}
const F = @Vector(8, f32);
fn balls(r: anytype, sz: i32, ang: f32, y0: i32, y1: i32, o: P, bx: *[64]f64, by: *[64]f64, bz: *[64]f64, br: *[64]f64) void {
    const size: usize = @intCast(sz);
    const sf: f32 = @floatFromInt(sz);
    const spread = sf / 8.0;
    const sn = @as(f64, @floatCast(@sin(@as(f64, ang)))) * spread;
    const cn = @as(f64, @floatCast(@cos(@as(f64, ang)))) * spread;
    const ox: f64 = @floatFromInt(o.x);
    const oy: f64 = @floatFromInt(o.y);
    const oz: f64 = @floatFromInt(o.z);
    const ya = oy + @as(f64, @floatFromInt(y0));
    const yb = oy + @as(f64, @floatFromInt(y1));
    for (0..size) |i| {
        const s: f64 = @as(f32, @floatFromInt(i)) / sf;
        bx[i] = (ox + sn) + s * ((ox - sn) - (ox + sn));
        by[i] = ya + s * (yb - ya);
        bz[i] = (oz + cn) + s * ((oz - cn) - (oz + cn));
        const ss = r.double() * @as(f64, @floatFromInt(sz)) / 16.0;
        br[i] = (@as(f64, jsin(@as(f64, @as(f32, std.math.pi) * (@as(f32, @floatFromInt(i)) / sf))) + 1.0) * ss + 1.0) / 2.0;
    }
    // Die Kugeln liegen gleich weit auseinander auf einer Strecke: was ganz in einer anderen steckt, fällt weg
    const dx = 2.0 * sn / @as(f64, @floatFromInt(size));
    const dy = (yb - ya) / @as(f64, @floatFromInt(size));
    const dz = 2.0 * cn / @as(f64, @floatFromInt(size));
    const gap = @sqrt(dx * dx + dy * dy + dz * dz) * 1.0000001;
    var m1: f64 = 0;
    for (0..size) |i| {
        m1 -= gap;
        if (br[i] < m1) br[i] = -1 else m1 = br[i];
    }
    m1 = 0;
    for (0..size) |k| {
        const i = size - 1 - k;
        m1 -= gap;
        if (br[i] < m1) br[i] = -1 else m1 = br[i];
    }
}
fn ores(v: *V, q: *const Ore, o: P) bool {
    const r = &v.r;
    const size: usize = @intCast(q.size);
    const sf: f32 = @floatFromInt(q.size);
    const ang = r.float() * @as(f32, std.math.pi);
    const spread = sf / 8.0;
    const rad: i32 = @intFromFloat(@ceil((sf / 16.0 * 2.0 + 1.0) / 2.0));
    const y0 = r.int(3) - 2;
    const y1 = r.int(3) - 2;
    const cs: i32 = @intFromFloat(@ceil(spread));
    const at = P{ .x = o.x - cs - rad, .y = o.y - 2 - rad, .z = o.z - cs - rad };
    const wide = 2 * (cs + rad);
    const tall = 2 * (2 + rad);
    // liegt irgendwo Grund hoch genug?
    var most: i32 = -9999;
    {
        const xa: usize = @intCast(std.math.clamp((at.x - v.x0) >> 4, 0, 2));
        const xb: usize = @intCast(std.math.clamp((at.x + wide - v.x0) >> 4, 0, 2));
        const za: usize = @intCast(std.math.clamp((at.z - v.z0) >> 4, 0, 2));
        const zb: usize = @intCast(std.math.clamp((at.z + wide - v.z0) >> 4, 0, 2));
        for (za..zb + 1) |z| for (xa..xb + 1) |x| {
            most = @max(most, v.c[z * 3 + x].most);
        };
    }
    if (at.y > most) return false;
    find: {
        var x: i32 = 0;
        while (x < wide) : (x += 1) {
            var z: i32 = 0;
            while (z < wide) : (z += 1) if (at.y <= v.height(5, at.x + x, at.z + z)) break :find;
        }
        return false;
    }
    if (!strict) {
        // Zufallszahlen wie sonst verbrauchen, damit alle Orte stimmen
        const t: usize = @intFromFloat(r.double() * 128.0);
        for (1..size) |_| _ = r.long();
        return stamp(v, q, at, q.forms[t & 63], t & 64 != 0, wide, 2 * rad + 1);
    }
    var bx: [64]f64 = undefined;
    var by: [64]f64 = undefined;
    var bz: [64]f64 = undefined;
    var br: [64]f64 = undefined;
    balls(r, q.size, ang, y0, y1, o, &bx, &by, &bz, &br);
    if (q.skip <= 0 or q.skip >= 1) return fill(v, q, at, bx[0..size], by[0..size], bz[0..size], br[0..size], @intCast(wide), @intCast(tall));
    var rows: [40][20]u64 = undefined;
    for (rows[0..@intCast(wide + 1)]) |*a| @memset(a[0..@intCast(tall + 1)], 0);
    var any = false;
    const lowY = v.minY - at.y;
    const highY = v.minY + 383 - at.y;
    const ax: f64 = @floatFromInt(at.x);
    const ay: f64 = @floatFromInt(at.y);
    const az: f64 = @floatFromInt(at.z);
    for (0..size) |i| {
        const rr = br[i];
        if (rr < 0) continue;
        const cx = bx[i] - ax;
        const cy = by[i] - ay;
        const cz = bz[i] - az;
        const xl = @max(@as(i32, @intFromFloat(@floor(cx - rr))), 0);
        const yl = @max(@max(@as(i32, @intFromFloat(@floor(cy - rr))), 0), lowY);
        const zl = @max(@as(i32, @intFromFloat(@floor(cz - rr))), 0);
        const xh = @max(@as(i32, @intFromFloat(@floor(cx + rr))), xl);
        const yh = @min(@max(@as(i32, @intFromFloat(@floor(cy + rr))), yl), highY);
        const zh = @max(@as(i32, @intFromFloat(@floor(cz + rr))), zl);
        {
            var x = xl;
            while (x <= xh) : (x += 1) {
                const xd = sq((@as(f64, @floatFromInt(x)) + 0.5 - cx) / rr);
                if (xd >= 1) continue;
                var y = yl;
                while (y <= yh) : (y += 1) {
                    const yd = xd + sq((@as(f64, @floatFromInt(y)) + 0.5 - cy) / rr);
                    if (yd >= 1) continue;
                    var z = zl;
                    while (z <= zh) : (z += 1) {
                        if (yd + sq((@as(f64, @floatFromInt(z)) + 0.5 - cz) / rr) >= 1) continue;
                        const w = &rows[@intCast(z)][@intCast(y)];
                        const m = @as(u64, 1) << @intCast(x);
                        if (w.* & m != 0) continue;
                        w.* |= m;
                    }
                }
            }
        }
    }
    // Säule für Säule, dazwischen ohne Lücken
    for (0..@intCast(wide)) |x| for (0..@intCast(wide)) |z| {
        const m = @as(u64, 1) << @intCast(x);
        var lo: i32 = 0;
        var hi: i32 = -1;
        for (rows[z][0..@intCast(tall + 1)], 0..) |w, y| if (w & m != 0) {
            if (hi < 0) lo = @intCast(y);
            hi = @intCast(y);
        };
        while (lo <= hi) : (lo += 1) {
            const p = at.add(@intCast(x), lo, @intCast(z));
            const s = v.get(p);
            for (q.p) |*t| if (p.y >= t.lo and p.y <= t.hi and t.s.has(s)) {
                if (r.float() >= q.skip or !nearAir(v, p)) {
                    v.put(p, t.to);
                    any = true;
                }
                break;
            };
        }
    };
    return any;
}
inline fn sq(x: f64) f64 {
    return x * x;
}
fn nearAir(v: *const V, p: P) bool {
    for (0..6) |k| if (v.isAir(p.go(@intCast(k), 1))) return true;
    return false;
}
const jsin = @import("carve.zig").sin;

/// Zufall je Erzblock genau in der Reihenfolge von Java (nur für Vergleiche)
pub var strict = false;
const F8 = @Vector(8, f32);
const I8 = @Vector(8, i32);
const U8 = @Vector(8, u32);
/// Vereinigung der Kugeln als Bitzeilen, dann ganze Zeilen auf einmal ersetzen
const Grid = [20][40]u32;
fn mesh(rows: *Grid, at: P, ylo: i32, yhi: i32, bx: []const f64, by: []const f64, bz: []const f64, br: []const f64, wide: usize, tall: usize) void {
    for (rows[0 .. tall + 1]) |*a| @memset(a[0 .. (wide | 7) + 1], 0);
    const iota: F8 = comptime .{ 0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5 };
    for (bx, by, bz, br) |x, y, z, rad| {
        if (rad < 0) continue;
        const cx: f32 = @floatCast(x - @as(f64, @floatFromInt(at.x)));
        const cy: f32 = @floatCast(y - @as(f64, @floatFromInt(at.y)));
        const cz: f32 = @floatCast(z - @as(f64, @floatFromInt(at.z)));
        const rr: f32 = @floatCast(rad);
        const r2: F8 = @splat(rr * rr);
        const mid: F8 = @splat(cx - 0.5);
        var j = @max(ylo, @as(i32, @intFromFloat(@floor(cy - rr))));
        const jh = @min(yhi, @as(i32, @intFromFloat(@floor(cy + rr))));
        const zl: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(cz - rr)))));
        const zh: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(@floor(cz + rr))), 0, @as(i32, @intCast(wide))));
        const one: U8 = @splat(1);
        while (j <= jh) : (j += 1) {
            const dy = @as(f32, @floatFromInt(j)) + 0.5 - cy;
            const left = r2 - @as(F8, @splat(dy * dy));
            var k = zl;
            while (k <= zh) : (k += 8) {
                k = @min(k, (wide | 7) - 7);
                const dz = iota + @as(F8, @splat(@as(f32, @floatFromInt(k)) - cz));
                const w2 = left - dz * dz;
                const w = @sqrt(@max(w2, @as(F8, @splat(0))));
                const lo: I8 = @intFromFloat(@max(@ceil(mid - w), @as(F8, @splat(0))));
                const hi: I8 = @intFromFloat(@floor(mid + w));
                // Bits lo..hi; leer, wenn hi < lo
                const a = one << @as(@Vector(8, u5), @intCast(lo));
                const b = one << @as(@Vector(8, u5), @intCast(@max(hi + @as(I8, @splat(1)), lo)));
                const m = @select(u32, w2 > @as(F8, @splat(0)), b -% a, @as(U8, @splat(0)));
                const o: *align(4) U8 = @ptrCast(rows[@intCast(j)][k..][0..8]);
                o.* |= m;
            }
        }
    }
}
fn fill(v: *V, q: *const Ore, at: P, bx: []const f64, by: []const f64, bz: []const f64, br: []const f64, wide: usize, tall: usize) bool {
    var rows: Grid = undefined;
    const ylo = @max(0, v.minY - at.y);
    const yhi = @min(@as(i32, @intCast(tall)), v.minY + 383 - at.y);
    mesh(&rows, at, ylo, yhi, bx, by, bz, br, wide, tall);
    var any = false;
    var j = ylo;
    while (j <= yhi) : (j += 1) for (rows[@intCast(j)][0 .. wide + 1], 0..) |m, k| {
        if (m != 0 and swap(v, q, at.x, at.y + j, at.z + @as(i32, @intCast(k)), m)) any = true;
    };
    return any;
}
fn stamp(v: *V, q: *const Ore, at: P, form: []const Ore.Row, flip: bool, wide: i32, mid: i32) bool {
    var any = false;
    for (form) |e| {
        const y = at.y + if (flip) mid - @as(i32, e.y) else @as(i32, e.y);
        if (y < v.minY or y > v.minY + 383) continue;
        const z = at.z + if (flip) wide - 1 - @as(i32, e.z) else @as(i32, e.z);
        any = swap(v, q, at.x, y, z, e.x) or any;
    }
    return any;
}
/// Vorrat an Formen einer Adergröße, y zuerst, damit der Speicher der Reihe nach kommt
fn shapes(al: std.mem.Allocator, size: i32, out: [][]const Ore.Row) !void {
    const all = try al.alloc([]const Ore.Row, 64 * 32);
    var r: @import("rnd.zig").Rng = undefined;
    r.seed(size);
    const cs: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(size)) / 8.0));
    const rad: i32 = @intFromFloat(@ceil((@as(f32, @floatFromInt(size)) / 16.0 * 2.0 + 1.0) / 2.0));
    const wide: usize = @intCast(2 * (cs + rad));
    const tall: usize = @intCast(2 * (2 + rad));
    var n: usize = 0;
    while (n < all.len) {
        var b: [4][64]f64 = undefined;
        const ang = r.float() * @as(f32, std.math.pi);
        const y0 = r.int(3) - 2;
        const y1 = r.int(3) - 2;
        balls(&r, size, ang, y0, y1, .{ .x = cs + rad, .y = 2 + rad, .z = cs + rad }, &b[0], &b[1], &b[2], &b[3]);
        var rows: Grid = undefined;
        const s: usize = @intCast(size);
        mesh(&rows, .{ .x = 0, .y = 0, .z = 0 }, 0, @intCast(tall), b[0][0..s], b[1][0..s], b[2][0..s], b[3][0..s], wide, tall);
        var o: std.ArrayList(Ore.Row) = .empty;
        for (0..tall + 1) |j| for (rows[j][0 .. wide + 1], 0..) |m, k| if (m != 0) try o.append(al, .{ .x = m, .y = @intCast(j), .z = @intCast(k) });
        all[n] = o.items;
        n += 1;
    }
    // gleichmäßig nach Größe auswählen, damit die Mengen im Mittel stimmen
    const S = struct {
        fn big(a: []const Ore.Row) u32 {
            var c: u32 = 0;
            for (a) |e| c += @popCount(e.x);
            return c;
        }
        fn less(_: void, a: []const Ore.Row, b: []const Ore.Row) bool {
            return big(a) < big(b);
        }
    };
    std.mem.sort([]const Ore.Row, all, {}, S.less);
    for (out, 0..) |*e, i| e.* = try al.dupe(Ore.Row, all[i * 32 + 16]);
}
/// eine Zeile einer Ader einsetzen: Bit i steht für x + i
fn swap(v: *V, q: *const Ore, x: i32, wy: i32, z: i32, m0: u32) bool {
    const r = &v.r;
    const zz: u32 = @bitCast(z - v.z0);
    if (zz >= 48) return false;
    const y: usize = @intCast(wy - v.minY);
    const sx0 = x - v.x0;
    const part = q.skip > 0 and q.skip < 1;
    var any = false;
    var bits: u64 = if (sx0 >= 0) @as(u64, m0) << @intCast(@min(sx0, 63)) else @as(u64, m0) >> @intCast(@min(-sx0, 63));
    bits &= (1 << 48) - 1;
    while (bits != 0) {
        const c: usize = @ctz(bits) >> 4;
        var rest: u16 = @truncate(bits >> @intCast(c * 16));
        bits &= ~(@as(u64, 0xffff) << @intCast(c * 16));
        const row = &v.c[(zz >> 4) * 3 + c].blk[y][zz & 15];
        for (q.p) |*t| {
            if (wy < t.lo or wy > t.hi) continue;
            var hit: u16 = 0;
            if (t.n <= 8) {
                for (t.few[0..t.n]) |s| hit |= @bitCast(row.* == @as(aq.Row, @splat(s)));
                hit &= rest;
            } else {
                var b = rest;
                const cells: [16]u16 = row.*;
                while (b != 0) : (b &= b - 1) if (t.s.has(cells[@ctz(b)])) {
                    hit |= @as(u16, 1) << @intCast(@ctz(b));
                };
            }
            if (hit == 0) continue;
            if (q.skip > 0) {
                // was an Luft grenzt, bleibt mit der Wahrscheinlichkeit weg
                var drop = hit & airNear(v, c, y, zz);
                if (part) {
                    var b = hit;
                    while (b != 0) : (b &= b - 1) if (r.float() >= q.skip) {
                        drop &= ~(b & -%b);
                    };
                }
                hit &= ~drop;
            }
            any = any or hit != 0;
            row.* = @select(u16, @as(@Vector(16, bool), @bitCast(hit)), @as(aq.Row, @splat(t.to)), row.*);
            if (v.cls.len > 0 and hit != 0) v.c[(zz >> 4) * 3 + c].lit(y, zz & 15, hit, v.cls[t.to]);
            rest &= ~hit;
        }
    }
    return any;
}
/// Bits der Zeile, die an Luft grenzen; c Spalte der Chunks, y und z in der Sicht
fn airNear(v: *const V, c: usize, y: usize, z: u32) u16 {
    const S = struct {
        fn air(w: *const V, i: usize, b: usize, k: u32) u16 {
            const row = w.c[(k >> 4) * 3 + i].blk[b][k & 15];
            var m: u16 = 0;
            for (w.d.airs) |s| m |= @bitCast(row == @as(aq.Row, @splat(s)));
            return m;
        }
    };
    const own = S.air(v, c, y, z);
    var m = own << 1 | own >> 1;
    if (y > 0) m |= S.air(v, c, y - 1, z);
    if (y < 383) m |= S.air(v, c, y + 1, z);
    if (z > 0) m |= S.air(v, c, y, z - 1);
    if (z < 47) m |= S.air(v, c, y, z + 1);
    const airs = v.d.air;
    if (c > 0) m |= @intFromBool(airs.has(v.c[(z >> 4) * 3 + c - 1].blk[y][z & 15][15]));
    if (c < 2 and airs.has(v.c[(z >> 4) * 3 + c + 1].blk[y][z & 15][0])) m |= 0x8000;
    return m;
}
