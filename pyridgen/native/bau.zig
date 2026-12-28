//! Bauvorlagen: Drehen, Regeln, Setzen, Anschlussformen
const std = @import("std");
const thin = @import("laden.zig").thin;
const pv = @import("provider.zig");
const dt = @import("data.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const Legacy = @import("simplex.zig").Legacy;
const J = dt.J;
const P = dt.P;
const V = vw.View;
const Set = dt.Set;
const Prov = dt.Prov;
pub const Cell = packed struct(u64) { x: u8, y: u8, z: u8, kind: Kind, s: u16, i: u16 };
pub const Kind = enum(u8) { plain, data, loot, jig, mark };
pub const Jig = struct { name: u32, target: u32, pool: []const u8, roll: bool, place: i32, select: i32, last: ?u16, front: u8, top: u8, at: P };
pub const Box = struct {
    a: P,
    b: P,
    pub inline fn has(q: Box, p: P) bool {
        return p.x >= q.a.x and p.x <= q.b.x and p.z >= q.a.z and p.z <= q.b.z and p.y >= q.a.y and p.y <= q.b.y;
    }
    pub fn of(p: P, q: P) Box {
        return .{ .a = .{ .x = @min(p.x, q.x), .y = @min(p.y, q.y), .z = @min(p.z, q.z) }, .b = .{ .x = @max(p.x, q.x), .y = @max(p.y, q.y), .z = @max(p.z, q.z) } };
    }
    pub fn hits(q: Box, o: Box) bool {
        return q.b.x >= o.a.x and q.a.x <= o.b.x and q.b.z >= o.a.z and q.a.z <= o.b.z and q.b.y >= o.a.y and q.a.y <= o.b.y;
    }
    pub fn move(q: Box, x: i32, y: i32, z: i32) Box {
        return .{ .a = q.a.add(x, y, z), .b = q.b.add(x, y, z) };
    }
    pub fn join(q: Box, o: Box) Box {
        return .{ .a = .{ .x = @min(q.a.x, o.a.x), .y = @min(q.a.y, o.a.y), .z = @min(q.a.z, o.a.z) }, .b = .{ .x = @max(q.b.x, o.b.x), .y = @max(q.b.y, o.b.y), .z = @max(q.b.z, o.b.z) } };
    }
    pub fn grow(q: Box, n: i32) Box {
        return .{ .a = q.a.add(-n, -n, -n), .b = q.b.add(n, n, n) };
    }
    pub fn mid(q: Box) P {
        return .{ .x = q.a.x + @divTrunc(q.b.x - q.a.x + 1, 2), .y = q.a.y + @divTrunc(q.b.y - q.a.y + 1, 2), .z = q.a.z + @divTrunc(q.b.z - q.a.z + 1, 2) };
    }
    pub fn eq(q: Box, o: Box) bool {
        return q.a.eq(o.a) and q.b.eq(o.b);
    }
};
/// Drehung 0..3 im Uhrzeigersinn um den Ursprung
pub fn spin(p: P, rot: u8) P {
    return switch (rot & 3) {
        1 => .{ .x = -p.z, .y = p.y, .z = p.x },
        2 => .{ .x = -p.x, .y = p.y, .z = -p.z },
        3 => .{ .x = p.z, .y = p.y, .z = -p.x },
        else => p,
    };
}
/// Richtung drehen
pub fn spinDir(d: u8, rot: u8) u8 {
    var k = d;
    if (d < 2) return d;
    for (0..rot & 3) |_| k = dt.cw[k];
    return k;
}
pub fn turn(n: []const u8) !u8 {
    for ([_][]const u8{ "none", "clockwise_90", "180", "counterclockwise_90" }, 0..) |m, i| if (std.mem.eql(u8, m, n)) return @intCast(i);
    return error.Drehung;
}
/// Spiegeln (1 links-rechts, 2 vorn-hinten), dann um den Drehpunkt drehen
pub fn shift(q: P, mir: u8, rot: u8, piv: P) P {
    var p = q;
    if (mir == 1) p.z = -p.z;
    if (mir == 2) p.x = -p.x;
    return switch (rot) {
        3 => .{ .x = piv.x - piv.z + p.z, .y = p.y, .z = piv.x + piv.z - p.x },
        1 => .{ .x = piv.x + piv.z - p.z, .y = p.y, .z = piv.z - piv.x + p.x },
        2 => .{ .x = piv.x + piv.x - p.x, .y = p.y, .z = piv.z + piv.z - p.z },
        else => p,
    };
}
pub const O = P{ .x = 0, .y = 0, .z = 0 };
pub const Template = struct {
    name: []const u8,
    size: P,
    pal: []const []const Cell,
    jig: []const Jig,
    marks: []const []const u8,
    pub fn turned(t: *const Template, rot: u8) P {
        return if (rot & 1 != 0) .{ .x = t.size.z, .y = t.size.y, .z = t.size.x } else t.size;
    }
    pub fn zero(t: *const Template, o: P, rot: u8) P {
        const x = t.size.x - 1;
        const z = t.size.z - 1;
        return switch (rot) {
            3 => o.add(0, 0, x),
            1 => o.add(z, 0, 0),
            2 => o.add(x, 0, z),
            else => o,
        };
    }
    pub fn box(t: *const Template, at: P, rot: u8, piv: P, mir: u8) Box {
        const b = Box.of(shift(O, mir, rot, piv), shift(.{ .x = t.size.x - 1, .y = t.size.y - 1, .z = t.size.z - 1 }, mir, rot, piv));
        return b.move(at.x, at.y, at.z);
    }
};
const Test = struct {
    s: *const Set,
    lo: i32 = -9999,
    hi: i32 = 9999,
    p: f32 = 2,
    fn ok(t: *const Test, s: u16, y: i32, r: *Legacy) bool {
        return t.s.has(s) and y >= t.lo and y <= t.hi and (t.p > 1 or r.float() < t.p);
    }
};
const Rule = struct { in: Test, loc: Test, pos: ?struct { a: f32, b: f32, lo: i32, hi: i32, axis: ?u8 }, out: u16 };
pub const Proc = union(enum) {
    rule: struct { r: []const Rule, any: *const Set },
    rot: struct { s: ?*const Set, p: f32 },
    age: struct { moss: f32, a: *const Age },
    drop: *const Set, // Blöcke weglassen
    keep: *const Set, // geschützte Blöcke der Welt
    fall: struct { h: u8, off: i32 },
    map: []const u16,
    cap: struct { p: *const Proc, n: pv.Int },
    lava,
    jig,
};
const Age = struct { full: *const Set, stairs: *const Set, slabs: *const Set, walls: *const Set, obs: *const Set, cry: u16, crack: [2]u16, st: [2][4][2]u16, slab: [2]u16, mst: u16, msl: u16, mw: u16 };
pub const Opt = struct {
    rot: u8 = 0,
    mir: u8 = 0,
    piv: P = O,
    box: ?Box = null,
    ref: P = O,
    procs: []const Proc = &.{},
    known: bool = false, // Formen nicht an Nachbarn anpassen
    dry: bool = false, // Wasser verdrängen
    same: bool = false, // Zufall des Merkmals statt des Orts
};
pub fn seedAt(p: P) i64 {
    var s = @as(i64, p.x *% 3129871) ^ @as(i64, p.z) *% 116129781 ^ @as(i64, p.y);
    s = s *% s *% 42317861 +% s *% 11;
    return s >> 16;
}
pub fn full(al: std.mem.Allocator, n: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, n, ':') != null) return n;
    return std.fmt.allocPrint(al, "minecraft:{s}", .{n});
}
pub const Lib = struct {
    al: std.mem.Allocator,
    d: *dt.Data,
    js: J, // bau.json
    raw: []const u8,
    info: J,
    at: std.StringHashMapUnmanaged(usize) = .empty,
    got: std.StringHashMapUnmanaged(*const Template) = .empty,
    lists: std.StringHashMapUnmanaged([]const Proc) = .empty,
    ids: std.StringHashMapUnmanaged(u32) = .empty,
    ageT: ?*const Age = null,
    pub fn init(al: std.mem.Allocator, d: *dt.Data, js: J, info: J, raw: []const u8, spins: []const u8, form: []const u8) !*Lib {
        const l = try al.create(Lib);
        l.* = .{ .al = al, .d = d, .js = js, .info = info, .raw = raw };
        const n = d.g.states.len;
        for (&d.turn, 0..) |*t, k| {
            t.* = try al.alloc(u16, n);
            for (t.*, 0..) |*o, i| o.* = std.mem.readInt(u16, spins[(i * 5 + k) * 2 ..][0..2], .little);
        }
        d.form = try al.alloc(u32, n);
        for (d.form, 0..) |*o, i| o.* = std.mem.readInt(u32, form[i * 4 ..][0..4], .little);
        for (&d.wall, 0..) |*t, k| for (t, [_][]const u8{ "none", "low", "tall" }) |*o, v| {
            o.* = try d.prop(dt.names6[k + 2], v);
        };
        for (&d.stair, [_][]const u8{ "straight", "outer_left", "outer_right", "inner_left", "inner_right" }) |*o, v| o.* = try d.prop("shape", v);
        var i: usize = 0;
        while (i < raw.len) {
            const ln = l.u(i);
            const nm = raw[i + 2 ..][0..ln];
            i += 2 + ln;
            try l.at.put(al, nm, i);
            const np = l.u(i + 6);
            i += 8;
            for (0..np) |_| i += 4 + 8 * @as(usize, std.mem.readInt(u32, raw[i..][0..4], .big));
        }
        return l;
    }
    fn u(l: *const Lib, i: usize) usize {
        return std.mem.readInt(u16, l.raw[i..][0..2], .big);
    }
    pub fn reg(l: *const Lib, r: []const u8, n: []const u8) !J {
        return l.js.object.get(r).?.object.get(n) orelse error.Name;
    }
    pub fn id(l: *Lib, n: []const u8) !u32 {
        const e = try l.ids.getOrPutValue(l.al, n, @intCast(l.ids.count()));
        return e.value_ptr.*;
    }
    pub fn get(l: *Lib, name: []const u8) !*const Template {
        const n = try full(l.al, name);
        if (l.got.get(n)) |t| return t;
        const t = try l.al.create(Template);
        var i = l.at.get(n) orelse { // fehlende Vorlagen sind leer
            t.* = .{ .name = n, .size = O, .pal = try l.al.dupe([]const Cell, &.{&.{}}), .jig = &.{}, .marks = &.{} };
            try l.got.put(l.al, n, t);
            return t;
        };
        t.* = .{ .name = n, .size = .{ .x = @intCast(l.u(i)), .y = @intCast(l.u(i + 2)), .z = @intCast(l.u(i + 4)) }, .pal = undefined, .jig = &.{}, .marks = &.{} };
        const pal = try l.al.alloc([]const Cell, l.u(i + 6));
        i += 8;
        const o = l.info.object.get(n).?.object;
        var jig: []Jig = &.{};
        if (o.get("jig")) |a| {
            jig = try l.al.alloc(Jig, a.array.items.len);
            for (jig, a.array.items) |*x, e| {
                const q = e.object;
                const f = q.get("final").?.integer;
                x.* = .{ .name = try l.id(q.get("name").?.string), .target = try l.id(q.get("target").?.string), .pool = q.get("pool").?.string, .roll = q.get("roll").?.bool, .place = @intCast(q.get("place").?.integer), .select = @intCast(q.get("select").?.integer), .last = if (f < 0) null else @intCast(f), .front = @intCast(q.get("front").?.integer), .top = @intCast(q.get("top").?.integer), .at = undefined };
            }
        }
        for (pal) |*p| {
            const m = std.mem.readInt(u32, l.raw[i..][0..4], .big);
            i += 4;
            const c = try l.al.alloc(Cell, m);
            for (c) |*x| {
                const b = l.raw[i..][0..8];
                x.* = .{ .x = b[0], .y = b[1], .z = b[2], .kind = @enumFromInt(b[3]), .s = std.mem.readInt(u16, b[4..6], .big), .i = std.mem.readInt(u16, b[6..8], .big) };
                if (x.kind == .jig) jig[x.i].at = .{ .x = x.x, .y = x.y, .z = x.z };
                i += 8;
            }
            p.* = c;
        }
        if (o.get("data")) |a| {
            const m = try l.al.alloc([]const u8, a.array.items.len);
            for (m, a.array.items) |*x, e| x.* = e.string;
            t.marks = m;
        }
        t.pal = pal;
        t.jig = jig;
        try l.got.put(l.al, n, t);
        return t;
    }
    fn one(l: *Lib, n: []const u8) !*const Set {
        return l.d.set(.{ .string = try full(l.al, n) });
    }
    /// Regelliste: Name, Liste oder Objekt
    pub fn procs(l: *Lib, f: *ft.Loader, v: J) anyerror![]const Proc {
        if (v == .string) {
            const n = try full(l.al, v.string);
            if (l.lists.get(n)) |p| return p;
            const p = try l.procs(f, try l.reg("worldgen/processor_list", n));
            try l.lists.put(l.al, n, p);
            return p;
        }
        const a = if (v == .array) v.array.items else v.object.get("processors").?.array.items;
        const r = try l.al.alloc(Proc, a.len);
        for (r, a) |*x, e| x.* = try l.proc(f, e);
        return r;
    }
    pub fn proc(l: *Lib, f: *ft.Loader, v: J) anyerror!Proc {
        const o = v.object;
        const t = dt.short(o.get("processor_type").?.string);
        const eq = std.mem.eql;
        const d = l.d;
        if (eq(u8, t, "rule")) {
            const a = o.get("rules").?.array.items;
            var r: std.ArrayList(Rule) = .empty;
            var any = d.none;
            for (a) |e| {
                const q = e.object;
                const in = try l.tests(f, q.get("input_predicate").?);
                const loc = try l.tests(f, q.get("location_predicate").?);
                var x = Rule{ .in = undefined, .loc = undefined, .pos = null, .out = try d.state(q.get("output_state").?) };
                if (q.get("position_predicate")) |p| {
                    const po = p.object;
                    const ty = dt.short(po.get("predicate_type").?.string);
                    const ax = eq(u8, ty, "axis_aligned_linear_pos");
                    if (ax or eq(u8, ty, "linear_pos")) {
                        x.pos = .{ .a = @floatCast(ft.Loader.flt(po, "min_chance", 0)), .b = @floatCast(ft.Loader.flt(po, "max_chance", 0)), .lo = @intCast(ft.Loader.int(po, "min_dist", 0)), .hi = @intCast(ft.Loader.int(po, "max_dist", 0)), .axis = if (ax) (if (po.get("axis")) |s| s.string[0] - 'x' else 1) else null };
                    } else if (!eq(u8, ty, "always_true")) return error.Ortsregel;
                }
                for (in) |i| for (loc) |c| {
                    x.in = i;
                    x.loc = c;
                    any = try d.merge(&.{ any, i.s }, 0);
                    try r.append(l.al, x);
                };
            }
            return .{ .rule = .{ .r = r.items, .any = any } };
        }
        if (eq(u8, t, "block_rot")) return .{ .rot = .{ .s = if (o.get("rottable_blocks")) |s| try d.set(s) else null, .p = pv.num(o.get("integrity").?) } };
        if (eq(u8, t, "block_age")) return .{ .age = .{ .moss = pv.num(o.get("mossiness").?), .a = try l.age() } };
        if (eq(u8, t, "block_ignore")) {
            var s = d.none;
            for (o.get("blocks").?.array.items) |e| s = try d.merge(&.{ s, try l.one(dt.Data.base(d.g.states[try d.state(e)])) }, 0);
            return .{ .drop = s };
        }
        if (eq(u8, t, "protected_blocks")) return .{ .keep = try d.set(o.get("value").?) };
        if (eq(u8, t, "gravity")) return .{ .fall = .{ .h = try ft.Loader.hm(o.get("heightmap").?.string), .off = @intCast(ft.Loader.int(o, "offset", 0)) } };
        if (eq(u8, t, "blackstone_replace")) return .{ .map = try l.black() };
        if (eq(u8, t, "capped")) {
            const p = try l.al.create(Proc);
            p.* = try l.proc(f, o.get("delegate").?);
            return .{ .cap = .{ .p = p, .n = try pv.Int.read(l.al, o.get("limit").?) } };
        }
        if (eq(u8, t, "lava_submerged_block")) return .lava;
        if (eq(u8, t, "jigsaw_replacement")) return .jig;
        return error.Bauregel;
    }
    fn tests(l: *Lib, f: *ft.Loader, v: J) ![]const Test {
        const o = v.object;
        const t = dt.short(o.get("predicate_type").?.string);
        const r = try l.al.alloc(Test, 1);
        if (std.mem.eql(u8, t, "random_block_match")) {
            r[0] = .{ .s = try l.d.set(o.get("block").?), .p = pv.num(o.get("probability").?) };
            return r;
        }
        if (std.mem.eql(u8, t, "random_blockstate_match")) {
            const s = try l.d.fresh();
            s.put(try l.d.state(o.get("block_state").?));
            r[0] = .{ .s = s, .p = pv.num(o.get("probability").?) };
            return r;
        }
        const a = try f.rule(v);
        const q = try l.al.alloc(Test, a.len);
        for (q, a) |*x, e| x.* = .{ .s = e.s, .lo = e.lo, .hi = e.hi };
        return q;
    }
    pub fn black(l: *Lib) ![]const u16 {
        const M = [_][2][]const u8{ .{ "cobblestone", "blackstone" }, .{ "mossy_cobblestone", "blackstone" }, .{ "stone", "polished_blackstone" }, .{ "stone_bricks", "polished_blackstone_bricks" }, .{ "mossy_stone_bricks", "polished_blackstone_bricks" }, .{ "cobblestone_stairs", "blackstone_stairs" }, .{ "mossy_cobblestone_stairs", "blackstone_stairs" }, .{ "stone_stairs", "polished_blackstone_stairs" }, .{ "stone_brick_stairs", "polished_blackstone_brick_stairs" }, .{ "mossy_stone_brick_stairs", "polished_blackstone_brick_stairs" }, .{ "cobblestone_slab", "blackstone_slab" }, .{ "mossy_cobblestone_slab", "blackstone_slab" }, .{ "smooth_stone_slab", "polished_blackstone_slab" }, .{ "stone_slab", "polished_blackstone_slab" }, .{ "stone_brick_slab", "polished_blackstone_brick_slab" }, .{ "mossy_stone_brick_slab", "polished_blackstone_brick_slab" }, .{ "stone_brick_wall", "polished_blackstone_brick_wall" }, .{ "mossy_stone_brick_wall", "polished_blackstone_brick_wall" }, .{ "cobblestone_wall", "blackstone_wall" }, .{ "mossy_cobblestone_wall", "blackstone_wall" }, .{ "chiseled_stone_bricks", "chiseled_polished_blackstone" }, .{ "cracked_stone_bricks", "cracked_polished_blackstone_bricks" }, .{ "iron_bars", "iron_chain" } };
        const d = l.d;
        const m = try l.al.alloc(u16, d.g.states.len);
        for (m, 0..) |*o, i| o.* = @intCast(i);
        for (M) |e| {
            const s = try l.one(e[0]);
            const to = d.g.ids.get(try full(l.al, e[1])) orelse continue;
            for (m, 0..) |*o, i| if (s.has(@intCast(i))) {
                // nur Richtung, Hälfte und Stufenart bleiben erhalten
                var x = to;
                var buf: [512]u8 = undefined;
                const n = d.g.states[i];
                var j = (std.mem.indexOfScalar(u8, n, '[') orelse n.len) + 1;
                while (j < n.len) {
                    const c = std.mem.indexOfAnyPos(u8, n, j, ",]") orelse break;
                    const q = std.mem.indexOfScalarPos(u8, n, j, '=') orelse break;
                    const k = n[j..q];
                    if (std.mem.eql(u8, k, "facing") or std.mem.eql(u8, k, "half") or std.mem.eql(u8, k, "type")) x = d.with(x, k, n[q + 1 .. c], &buf) orelse x;
                    j = c + 1;
                }
                o.* = x;
            };
        }
        return m;
    }
    pub fn age(l: *Lib) !*const Age {
        if (l.ageT) |a| return a;
        const d = l.d;
        const g = d.g;
        const a = try l.al.create(Age);
        a.* = .{ .full = try d.merge(&.{ try l.one("stone_bricks"), try l.one("stone"), try l.one("chiseled_stone_bricks") }, 0), .stairs = try d.tag("stairs"), .slabs = try d.tag("slabs"), .walls = try d.tag("walls"), .obs = try l.one("obsidian"), .cry = g.named("minecraft:crying_obsidian"), .crack = .{ g.named("minecraft:cracked_stone_bricks"), g.named("minecraft:mossy_stone_bricks") }, .st = undefined, .slab = .{ g.named("minecraft:stone_slab"), g.named("minecraft:stone_brick_slab") }, .mst = g.named("minecraft:mossy_stone_brick_stairs"), .msl = g.named("minecraft:mossy_stone_brick_slab"), .mw = g.named("minecraft:mossy_stone_brick_wall") };
        for (&a.st, [_][]const u8{ "minecraft:stone_brick_stairs", "minecraft:mossy_stone_brick_stairs" }) |*x, n| for (x, dt.plane) |*y, k| for (y, [_][]const u8{ "top", "bottom" }) |*z, h| {
            z.* = (try d.prop("half", h))[d.face[k][g.named(n)]];
        };
        l.ageT = a;
        return a;
    }
};
const Item = struct { p: P, s: u16, n: bool, rel: P };
threadlocal var room: ?[]Item = null;
threadlocal var wet: ?[]P = null;
/// Dieser Faden ruht
pub fn leave() void {
    if (room) |b| std.heap.page_allocator.free(b);
    if (wet) |b| std.heap.page_allocator.free(b);
    room = null;
    wet = null;
}
fn space() []Item {
    if (room) |b| return b;
    room = std.heap.page_allocator.alloc(Item, 48 * 48 * 48) catch @panic("Speicher");
    wet = std.heap.page_allocator.alloc(P, 2 * 48 * 48 * 48) catch @panic("Speicher");
    thin(room.?);
    thin(wet.?);
    return room.?;
}
/// Kopie eines Blocks mit allen Eigenschaften, ohne Tabelle
fn like(v: *const V, to: u16, from: u16) u16 {
    return v.d.like(to, from);
}
fn step(v: *V, q: *const Proc, o: *const Opt, i: *Item) bool {
    const d = v.d;
    switch (q.*) {
        .rule => |*x| {
            if (!x.any.has(i.s)) return true;
            var r = Legacy.init(seedAt(i.p));
            for (x.r) |*e| {
                if (!e.in.ok(i.s, i.p.y, &r)) continue;
                if (!e.loc.ok(v.get(i.p), i.p.y, &r)) continue;
                if (e.pos) |*m| {
                    const dx: i32 = @intCast(@abs(i.p.x - o.ref.x));
                    const dy: i32 = @intCast(@abs(i.p.y - o.ref.y));
                    const dz: i32 = @intCast(@abs(i.p.z - o.ref.z));
                    const k = if (m.axis) |a| switch (a) {
                        0 => dx,
                        1 => dy,
                        else => dz,
                    } else dx + dy + dz;
                    const f = r.float();
                    const t = @as(f32, @floatFromInt(k - m.lo)) / @as(f32, @floatFromInt(m.hi - m.lo));
                    const c = if (t < 0) m.a else if (t > 1) m.b else m.a + t * (m.b - m.a);
                    if (!(f <= c)) continue;
                }
                i.s = e.out;
                return true;
            }
            return true;
        },
        .rot => |*x| {
            var f: f32 = undefined;
            if (x.s) |s| if (!s.has(i.s)) return true;
            if (o.same) f = v.r.float() else {
                var r = Legacy.init(seedAt(i.p));
                f = r.float();
            }
            return f <= x.p;
        },
        .age => |*x| {
            if (o.same) old(v, x.a, x.moss, &v.r, i) else {
                const a = x.a;
                if (!(a.full.has(i.s) or a.stairs.has(i.s) or a.slabs.has(i.s) or a.walls.has(i.s) or a.obs.has(i.s))) return true;
                var r = Legacy.init(seedAt(i.p));
                old(v, a, x.moss, &r, i);
            }
            return true;
        },
        .drop => |s| return !s.has(i.s),
        .keep => |s| return !s.has(v.get(i.p)),
        .fall => |*x| {
            i.p.y = v.height(x.h, i.p.x, i.p.z) + x.off + i.rel.y;
            return true;
        },
        .map => |m| {
            i.s = m[i.s];
            return true;
        },
        .lava => {
            if (v.ex(i.p).lava and d.form[i.s] & 1024 == 0) i.s = v.d.block[v.get(i.p)];
            return true;
        },
        .cap, .jig => return true,
    }
}
fn old(v: *V, a: *const Age, moss: f32, r: anytype, i: *Item) void {
    const s = i.s;
    if (a.full.has(s)) {
        if (r.float() >= 0.5) return;
        const x = a.st[0][@intCast(r.int(4))][@intCast(r.int(2))];
        const y = a.st[1][@intCast(r.int(4))][@intCast(r.int(2))];
        const m = r.float() < moss;
        i.s = if (r.int(2) == 0) a.crack[@intFromBool(m)] else if (m) y else x;
    } else if (a.stairs.has(s)) {
        if (r.float() >= 0.5) return;
        const m = r.float() < moss;
        const k: usize = @intCast(r.int(2));
        i.s = if (!m) a.slab[k] else if (k == 0) like(v, a.mst, s) else a.msl;
    } else if (a.slabs.has(s)) {
        if (r.float() < moss) i.s = like(v, a.msl, s);
    } else if (a.walls.has(s)) {
        if (r.float() < moss) i.s = like(v, a.mw, s);
    } else if (a.obs.has(s)) {
        if (r.float() < 0.15) i.s = a.cry;
    }
}
pub fn palette(v: *V, t: *const Template, at: P, o: *const Opt) usize {
    const n: i32 = @intCast(t.pal.len);
    if (o.same) return @intCast(v.r.int(n));
    if (n == 1) return 0;
    var r = Legacy.init(seedAt(at));
    return @intCast(r.int(n));
}
pub fn put(v: *V, t: *const Template, at: P, o: Opt) bool {
    const d = v.d;
    const buf = space();
    const cells = t.pal[palette(v, t, at, &o)];
    if (cells.len == 0) return false;
    var n: usize = 0;
    var whole = o.box == null;
    var capped = false;
    for (o.procs) |*q| if (q.* == .cap) {
        whole = true;
        capped = true;
    };
    for (cells) |c| {
        const rel = P{ .x = c.x, .y = c.y, .z = c.z };
        const e = shift(rel, o.mir, o.rot, o.piv);
        var i = Item{ .p = e.add(at.x, at.y, at.z), .s = c.s, .n = c.kind != .plain, .rel = rel };
        if (!whole and !o.box.?.has(i.p)) continue;
        const ok = for (o.procs) |*q| {
            if (q.* == .jig) {
                if (c.kind != .jig or !i.n) continue;
                i.s = t.jig[c.i].last orelse break false;
                i.n = false;
            } else if (!step(v, q, &o, &i)) break false;
        } else true;
        if (!ok) continue;
        buf[n] = i;
        n += 1;
    }
    if (capped and n > 0) for (o.procs) |*q| if (q.* == .cap) {
        var r = Legacy.init(v.fork ^ seedAt(at));
        const m = @min(q.cap.n.get(&r), @as(i32, @intCast(n)));
        if (m < 1) continue;
        const ix = std.heap.page_allocator.alloc(u32, n) catch @panic("Speicher");
        defer std.heap.page_allocator.free(ix);
        for (ix, 0..) |*x, i| x.* = @intCast(i);
        var i = n;
        while (i > 1) : (i -= 1) std.mem.swap(u32, &ix[i - 1], &ix[@intCast(r.int(@intCast(i)))]);
        var k: i32 = 0;
        for (ix) |x| {
            if (k >= m) break;
            var e = buf[x];
            if (!step(v, q.cap.p, &o, &e)) continue;
            if (e.s != buf[x].s) {
                k += 1;
                buf[x] = e;
            }
        }
    };
    const mir: ?[]const u16 = if (o.mir == 0) null else d.turn[2 + o.mir];
    const rot: ?[]const u16 = if (o.rot == 0) null else d.turn[o.rot - 1];
    const Q = 48 * 48 * 48;
    const fill = wet.?[0..Q];
    const lock = wet.?[Q..];
    var nf: usize = 0;
    var nl: usize = 0;
    var m: usize = 0;
    for (buf[0..n]) |*i| {
        if (o.box) |b| if (!b.has(i.p)) continue;
        if (i.p.y < v.minY or i.p.y >= v.minY + v.high) continue;
        const was = v.ex(i.p);
        if (mir) |x| i.s = x[i.s];
        if (rot) |x| i.s = x[i.s];
        v.put(i.p, i.s);
        if (i.n and @import("rock.zig").contents and d.form[i.s] & 2048 != 0) _ = v.r.long();
        if (!o.dry) {
            const e = d.ex[i.s];
            if (e.fluid and e.src) {
                lock[nl] = i.p;
                nl += 1;
            } else if (d.form[i.s] & 512 != 0) {
                if (was.water and was.src) v.put(i.p, d.wl[1][i.s]);
                if (!(was.fluid and was.src)) {
                    fill[nf] = i.p;
                    nf += 1;
                }
            }
        }
        buf[m] = i.*;
        m += 1;
    }
    var more = true;
    while (more and nf > 0) {
        more = false;
        var k: usize = 0;
        for (fill[0..nf]) |p| {
            var e = v.ex(p);
            if (!(e.fluid and e.src)) for ([_]u8{ 1, 2, 5, 3, 4 }) |s| {
                const q = p.go(s, 1);
                const f = v.ex(q);
                if (!(f.fluid and f.src)) continue;
                const shut = for (lock[0..nl]) |x| {
                    if (x.eq(q)) break true;
                } else false;
                if (!shut) {
                    e = f;
                    break;
                }
            };
            if (e.fluid and e.src) {
                if (e.water) v.put(p, d.wl[1][v.get(p)]);
                more = true;
            } else {
                fill[k] = p;
                k += 1;
            }
        }
        nf = k;
    }
    if (!o.known) for (buf[0..m]) |*i| {
        fit(v, i.p);
        for (0..6) |k| fit(v, i.p.go(@intCast(k), 1));
    };
    return true;
}
/// Zaun, Scheibe, Mauer und Treppe an die Nachbarn anschließen
pub fn fit(v: *V, p: P) void {
    const s = v.get(p);
    if (s == 0 or v.d.form[s] >> 5 & 7 == 0) return;
    const t = shape(v, s, p);
    if (t != s) v.put(p, t);
}
pub fn shape(v: *V, was: u16, p: P) u16 {
    const d = v.d;
    const f = d.form[was] >> 5 & 7;
    var s = was;
    switch (f) {
        1, 2, 3 => for (dt.plane) |k| {
            const n = v.get(p.go(k, 1));
            const c = d.form[n];
            const e = c >> 5 & 7;
            const hold = c & 256 == 0 and d.ex[n].sturdy >> @intCast(k ^ 1) & 1 != 0;
            const on = hold or if (f == 3) e == 3 or e == 4 else e == f or e == 6 and gate(d, n, k);
            s = d.side[k][@intFromBool(on)][s];
        },
        4 => {
            const up = v.get(p.add(0, 1, 0));
            const top = d.form[up];
            var side: [4]u8 = undefined;
            for (&side, 0..) |*o, i| {
                const k: u8 = @intCast(i + 2);
                const n = v.get(p.go(k, 1));
                const c = d.form[n];
                const e = c >> 5 & 7;
                const on = e == 4 or e == 3 or c & 256 == 0 and d.ex[n].sturdy >> @intCast(k ^ 1) & 1 != 0 or e == 6 and gate(d, n, k);
                o.* = if (!on) 0 else if (top >> @intCast(i) & 1 != 0) 2 else 1;
                s = d.wall[i][o.*][s];
            }
            const post = if (top >> 5 & 7 == 4 and d.side[1][1][up] == up) true else b: {
                const c = (side[0] == 0) != (side[1] == 0) or (side[2] == 0) != (side[3] == 0) or side[0] | side[1] | side[2] | side[3] == 0;
                if (c) break :b true;
                if (side[0] == 2 and side[1] == 2 or side[2] == 2 and side[3] == 2) break :b false;
                break :b top & 16 != 0;
            };
            s = d.side[1][@intFromBool(post)][s];
        },
        5 => {
            const a = way(d, s);
            const b = v.get(p.go(a, 1));
            var o: usize = 0;
            if (stairs(d, b, s)) {
                const e = way(d, b);
                if (dt.axis[e] != dt.axis[a] and free(v, s, a, p.go(e ^ 1, 1))) o = if (e == ccw(a)) 1 else 2;
            }
            if (o == 0) {
                const c = v.get(p.go(a ^ 1, 1));
                if (stairs(d, c, s)) {
                    const e = way(d, c);
                    if (dt.axis[e] != dt.axis[a] and free(v, s, a, p.go(e, 1))) o = if (e == ccw(a)) 3 else 4;
                }
            }
            s = d.stair[o][s];
        },
        else => {},
    }
    return s;
}
fn ccw(k: u8) u8 {
    return dt.cw[k] ^ 1;
}
pub fn way(d: *const dt.Data, s: u16) u8 {
    for (dt.plane) |k| if (d.face[k][s] == s) return k;
    return 2;
}
fn gate(d: *const dt.Data, n: u16, k: u8) bool {
    return dt.axis[way(d, n)] == dt.axis[dt.cw[k]];
}
fn stairs(d: *const dt.Data, n: u16, s: u16) bool {
    if (d.form[n] >> 5 & 7 != 5) return false;
    const top = d.topHalf;
    return (top[n] == n) == (top[s] == s);
}
fn free(v: *V, s: u16, a: u8, p: P) bool {
    const n = v.get(p);
    return !stairs(v.d, n, s) or way(v.d, n) != a;
}
