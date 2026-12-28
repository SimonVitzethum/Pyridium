//! Daten der Merkmale: Zustandswerte, Blockmengen, Prüfungen, Blockquellen
const std = @import("std");
const gr = @import("graph.zig");
const pv = @import("provider.zig");
pub const J = std.json.Value;
pub const P = struct {
    x: i32,
    y: i32,
    z: i32,
    pub inline fn add(a: P, x: i32, y: i32, z: i32) P {
        return .{ .x = a.x + x, .y = a.y + y, .z = a.z + z };
    }
    pub inline fn go(a: P, d: u8, n: i32) P {
        const s = step[d];
        return .{ .x = a.x + s[0] * n, .y = a.y + s[1] * n, .z = a.z + s[2] * n };
    }
    pub inline fn eq(a: P, b: P) bool {
        return a.x == b.x and a.y == b.y and a.z == b.z;
    }
    pub fn far(a: P, b: P) i32 {
        return @intCast(@abs(a.x - b.x) + @abs(a.y - b.y) + @abs(a.z - b.z));
    }
};
// Richtungen wie in Java: unten, oben, Nord, Süd, West, Ost
pub const step = [6][3]i32{ .{ 0, -1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, -1 }, .{ 0, 0, 1 }, .{ -1, 0, 0 }, .{ 1, 0, 0 } };
pub const names6 = [6][]const u8{ "down", "up", "north", "south", "west", "east" };
pub const plane = [4]u8{ 2, 5, 3, 4 }; // Reihenfolge der Ebene
pub const cw = [6]u8{ 0, 0, 5, 4, 2, 3 };
pub const axis = [6]u8{ 1, 1, 2, 2, 0, 0 };
pub fn dir(n: []const u8) !u8 {
    for (names6, 0..) |m, i| if (std.mem.eql(u8, m, n)) return @intCast(i);
    return error.Richtung;
}
pub const Set = struct {
    b: []u64,
    pub inline fn has(s: *const Set, i: u16) bool {
        return s.b[i >> 6] >> @intCast(i & 63) & 1 != 0;
    }
    pub fn put(s: *Set, i: usize) void {
        s.b[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
    }
};
pub const Ext = packed struct(u32) {
    solid: bool,
    hm: u4, // Höhenkarten: Oberfläche, Grund, Bewegung, Bewegung ohne Laub
    sturdy: u6,
    water: bool, // auch fließend oder darin stehend
    src: bool, // Quelle
    lava: bool,
    fluid: bool,
    liquid: bool,
    cube: bool,
    top: bool, // Kollision oben voll
    midU: bool,
    midD: bool,
    air: bool,
    repl: bool,
    opaque_: bool,
    sv: u8 = 0,
    dbl: bool = false,
};
pub const Sv = enum(u8) { yes, below, sturdy, sturdyNot, tallSea, mushroom, cactus, cane, lily, drip, smallDrip, kelp, cave, roots, snow, propagule, spore, carpet, cactusFlower, cluster, moss, faces, speleo, no };
pub const Pred = union(enum) {
    yes,
    no,
    set: struct { o: P, s: *const Set },
    all: []const Pred,
    any: []const Pred,
    not: *const Pred,
    inside: P,
    height: [2]i32,
    vol: struct { a: P, b: P, p: *const Pred },
    alive: struct { o: P, s: u16 },
    under: u2, // unter dieser Höhenkarte
    bio: u128,
};
pub const Prov = union(enum) {
    one: u16,
    weights: struct { w: []const i32, s: []const u16 },
    rules: struct { p: []const Pred, s: []const Prov, last: ?*const Prov },
    noise: struct { u: *const gr.Use, k: f32, s: []const u16 },
    dual: struct { u: *const gr.Use, k: f32, s: []const u16, slow: *const gr.Use, sk: f32, lo: i32, hi: i32 },
    thresh: struct { u: *const gr.Use, k: f32, t: f32, high: f32, def: u16, lows: []const u16, highs: []const u16 },
    int: struct { src: *const Prov, name: []const u8, v: pv.Int },
    rot: struct { src: *const Prov, d: ?u8 },
    copy: *const Prov,
    pick: []const u16,
};
pub const Data = struct {
    al: std.mem.Allocator,
    g: *gr.Graph,
    js: J,
    ex: []Ext,
    wake: []bool, // das Wasser darüber wird beim Laden angestoßen (Blasensäulen)
    block: []u16, // Zustand -> erster Zustand des Blocks
    sets: std.StringHashMapUnmanaged(*const Set) = .empty,
    props: std.StringHashMapUnmanaged([]u16) = .empty,
    sv: [256]*const Set = undefined,
    sup: []u8, // Gruppe der Blöcke darunter
    supS: [48]*const Set = undefined,
    supN: u8 = 5,
    none: *const Set,
    noises: *gr.Graph,
    log: *const Set = undefined,
    leaves: *const Set = undefined,
    treeRep: *const Set = undefined,
    waterSet: *const Set = undefined,
    air: *const Set = undefined,
    airs: [3]u16 = undefined,
    axis: [3][]u16 = undefined,
    face: [6][]u16 = undefined,
    side: [6][2][]u16 = undefined, // north=true usw.
    wl: [2][]u16 = undefined,
    dist: [8][]u16 = undefined,
    far: []u8 = undefined, // Abstand zum nächsten Stamm: 0 Stamm, 1..7 Laub, 255 weder noch
    half: [2][]u16 = undefined,
    snowy: []u16 = undefined,
    turn: [5][]u16 = undefined, // Drehung 90, 180, 270, dann die zwei Spiegelungen
    form: []u32 = undefined, // Anschlussart je Zustand
    wall: [4][3][]u16 = undefined,
    stair: [5][]u16 = undefined,
    topHalf: []u16 = undefined,
    bedrock: u16 = 0,
    pub fn init(al: std.mem.Allocator, g: *gr.Graph, js: J, more: []const u8, noise: []const u8) !*Data {
        const d = try al.create(Data);
        const n = g.states.len;
        d.* = .{ .al = al, .g = g, .js = js, .ex = try al.alloc(Ext, n), .wake = try al.alloc(bool, n), .block = try al.alloc(u16, n), .sup = try al.alloc(u8, n), .none = undefined, .noises = try gr.parse(al, noise) };
        d.none = try d.fresh();
        var it = std.mem.tokenizeScalar(u8, more, '\n');
        var last: []const u8 = "";
        var first: u16 = 0;
        var chain: []const u8 = "";
        for (d.ex, d.block, 0..) |*e, *b, i| {
            const l = it.next() orelse return error.Zustaende;
            const nm = base(g.states[i]);
            if (!std.mem.eql(u8, nm, last)) {
                first = @intCast(i);
                last = nm;
            }
            b.* = first;
            const f = g.flags[i];
            const q = l[7];
            d.wake[i] = l[12] == 'a';
            e.* = .{ .solid = l[0] == 's', .hm = @as(u4, @intFromBool(!f.air)) | @as(u4, @intFromBool(f.motion)) << 1 | @as(u4, @intFromBool(l[1] == 'b')) << 2 | @as(u4, @intFromBool(l[2] == 'n')) << 3, .sturdy = 0, .water = q == 'w' or q == 'W', .src = q == 'w' or q == 'l', .lava = q == 'l' or q == 'L', .fluid = q != '-', .liquid = l[12] == 'q', .cube = l[8] == 'c', .top = l[9] == 'k', .midU = l[10] == 'U', .midD = l[11] == 'D', .air = f.air, .repl = f.replace, .opaque_ = f.full };
            e.sturdy = @as(u6, @intFromBool(f.down)) | @as(u6, @intFromBool(f.up)) << 1;
            for (0..4) |k| if (l[3 + k] == 'x') {
                e.sturdy |= @as(u6, 4) << @intCast(k);
            };
            // Zustände desselben Blocks folgen aufeinander und haben dieselben Klassen
            if (i != 0 and std.mem.eql(u8, l[14..], chain)) {
                e.sv = d.ex[i - 1].sv;
                e.dbl = d.ex[i - 1].dbl;
                d.sup[i] = d.sup[i - 1];
                continue;
            }
            chain = l[14..];
            e.sv = @intFromEnum(d.alive(chain));
            e.dbl = std.mem.indexOf(u8, l, "DoublePlantBlock") != null;
            d.sup[i] = 0;
            for ([_][]const u8{ "AzaleaBlock", "DryVegetationBlock", "Bamboo", "MangrovePropagule" }, 1..) |t, k| if (std.mem.indexOf(u8, l, t) != null) {
                d.sup[i] = @intCast(k);
            };
        }
        d.sv = @splat(d.none);
        for (d.supS[0..5], [_][]const u8{ "supports_vegetation", "supports_azalea", "supports_dry_vegetation", "supports_bamboo", "supports_mangrove_propagule" }) |*o, t| o.* = try d.tag(t);
        // Pflanzen mit eigener Gruppe: supports_<Name>
        const tb = js.object.get("tags_block").?.object;
        for (d.ex, 0..) |e, i| if (e.sv == @intFromEnum(Sv.below) and d.sup[i] == 0 and d.block[i] == i) {
            const t = try std.fmt.allocPrint(al, "supports_{s}", .{short(base(g.states[i]))});
            if (tb.get(try std.fmt.allocPrint(al, "minecraft:{s}", .{t})) == null or d.supN == d.supS.len) continue;
            d.supS[d.supN] = try d.tag(t);
            for (d.sup, d.block) |*o, b| if (b == i) {
                o.* = d.supN;
            };
            d.supN += 1;
        };
        const S = struct { k: Sv, t: []const u8 };
        for ([_]S{ .{ .k = .sturdyNot, .t = "cannot_support_seagrass" }, .{ .k = .tallSea, .t = "cannot_support_seagrass" }, .{ .k = .mushroom, .t = "overrides_mushroom_light_requirement" }, .{ .k = .cactus, .t = "supports_cactus" }, .{ .k = .cane, .t = "supports_sugar_cane" }, .{ .k = .lily, .t = "supports_lily_pad" }, .{ .k = .drip, .t = "supports_big_dripleaf" }, .{ .k = .smallDrip, .t = "supports_small_dripleaf" }, .{ .k = .kelp, .t = "cannot_support_kelp" }, .{ .k = .cactusFlower, .t = "support_override_cactus_flower" }, .{ .k = .propagule, .t = "supports_hanging_mangrove_propagule" } }) |s| d.sv[@intFromEnum(s.k)] = try d.tag(s.t);
        const snow = try d.fresh();
        const can = try d.tag("support_override_snow_layer");
        const cant = try d.tag("cannot_support_snow_layer");
        const eight = g.full.get("minecraft:snow[layers=8]") orelse 0;
        for (d.ex, 0..) |e, i| if (!cant.has(@intCast(i)) and (can.has(@intCast(i)) or e.top or i == eight and i != 0)) snow.put(i);
        d.sv[@intFromEnum(Sv.snow)] = snow;
        d.log = try d.tag("logs");
        d.leaves = try d.tag("leaves");
        const tr = try d.fresh();
        const rt = try d.tag("replaceable_by_trees");
        const airs = try d.fresh();
        const ws = try d.fresh();
        const water = d.block[g.named("minecraft:water")];
        for (d.ex, 0..) |e, i| {
            if (e.air or rt.has(@intCast(i))) tr.put(i);
            if (e.air) airs.put(i);
            if (d.block[i] == water) ws.put(i);
        }
        d.treeRep = tr;
        d.air = airs;
        for (&d.airs, [_][]const u8{ "minecraft:air", "minecraft:cave_air", "minecraft:void_air" }) |*o, m| o.* = g.named(m);
        d.waterSet = ws;
        for (&d.axis, [_][]const u8{ "x", "y", "z" }) |*a, s| a.* = try d.prop("axis", s);
        for (&d.face, names6) |*a, s| a.* = try d.prop("facing", s);
        for (&d.side, names6) |*a, s| for (a, [_][]const u8{ "false", "true" }) |*b, t| {
            b.* = try d.prop(s, t);
        };
        for (&d.wl, [_][]const u8{ "false", "true" }) |*a, s| a.* = try d.prop("waterlogged", s);
        for (&d.dist, 0..) |*a, i| a.* = try d.prop("distance", try std.fmt.allocPrint(al, "{d}", .{@max(i, 1)}));
        d.far = try al.alloc(u8, g.states.len);
        const trunk = d.tag("prevents_nearby_leaf_decay") catch d.log;
        for (d.far, g.states, 0..) |*o, name, i| {
            o.* = if (std.mem.indexOf(u8, name, "distance=")) |k| name[k + 9] - '0' else 255;
            if (trunk.has(@intCast(i))) o.* = 0;
        }
        for (&d.half, [_][]const u8{ "lower", "upper" }) |*a, s| a.* = try d.prop("half", s);
        d.snowy = try d.prop("snowy", "true");
        d.bedrock = g.named("minecraft:bedrock");
        d.topHalf = try d.prop("half", "top");
        return d;
    }
    pub fn base(n: []const u8) []const u8 {
        return n[0 .. std.mem.indexOfScalar(u8, n, '[') orelse n.len];
    }
    pub fn fresh(d: *const Data) !*Set {
        const s = try d.al.create(Set);
        s.b = try d.al.alloc(u64, (d.g.states.len + 63) / 64);
        @memset(s.b, 0);
        return s;
    }
    fn alive(d: *Data, chain: []const u8) Sv {
        const T = struct { n: []const u8, k: Sv };
        const list = [_]T{ .{ .n = "MushroomBlock", .k = .mushroom }, .{ .n = "LeafLitterBlock", .k = .sturdy }, .{ .n = "SeagrassBlock", .k = .sturdyNot }, .{ .n = "TallSeagrassBlock", .k = .tallSea }, .{ .n = "LilyPadBlock", .k = .lily }, .{ .n = "CactusBlock", .k = .cactus }, .{ .n = "SugarCaneBlock", .k = .cane }, .{ .n = "BigDripleafBlock", .k = .drip }, .{ .n = "BigDripleafStemBlock", .k = .drip }, .{ .n = "SmallDripleafBlock", .k = .smallDrip }, .{ .n = "KelpBlock", .k = .kelp }, .{ .n = "KelpPlantBlock", .k = .kelp }, .{ .n = "CaveVinesBlock", .k = .cave }, .{ .n = "CaveVinesPlantBlock", .k = .cave }, .{ .n = "HangingRootsBlock", .k = .roots }, .{ .n = "SnowLayerBlock", .k = .snow }, .{ .n = "MangrovePropaguleBlock", .k = .propagule }, .{ .n = "SporeBlossomBlock", .k = .spore }, .{ .n = "CarpetBlock", .k = .carpet }, .{ .n = "MossyCarpetBlock", .k = .carpet }, .{ .n = "CactusFlowerBlock", .k = .cactusFlower }, .{ .n = "AbstractCrystalClusterBlock", .k = .cluster }, .{ .n = "HangingMossBlock", .k = .moss }, .{ .n = "MultifaceBlock", .k = .faces }, .{ .n = "SpeleothemBlock", .k = .speleo }, .{ .n = "SeaPickleBlock", .k = .sturdy }, .{ .n = "BaseCoralPlantTypeBlock", .k = .sturdy }, .{ .n = "VegetationBlock", .k = .below }, .{ .n = "BambooStalkBlock", .k = .below }, .{ .n = "BambooSaplingBlock", .k = .below } };
        var it = std.mem.tokenizeScalar(u8, chain, '<');
        _ = d;
        while (it.next()) |c| for (list) |l| if (std.mem.eql(u8, l.n, c)) return l.k;
        return .yes;
    }
    pub fn tag(d: *Data, n: []const u8) !*const Set {
        return d.set(.{ .string = try std.fmt.allocPrint(d.al, "#minecraft:{s}", .{n}) });
    }
    fn addName(d: *Data, s: *Set, n: []const u8) !void {
        if (n[0] == '#') {
            const l = d.js.object.get("tags_block").?.object.get(n[1..]) orelse return error.Blockmenge;
            for (l.array.items) |e| try d.addName(s, e.string);
            return;
        }
        const i = d.g.ids.get(n) orelse return error.Block;
        const b = d.block[i];
        var k: usize = b;
        while (k < d.block.len and d.block[k] == b) : (k += 1) s.put(k);
    }
    /// Blockmenge aus Name, #Gruppe oder Liste
    pub fn set(d: *Data, v: J) !*const Set {
        if (v == .string) if (d.sets.get(v.string)) |s| return s;
        const s = try d.fresh();
        switch (v) {
            .string => |t| {
                try d.addName(s, t);
                try d.sets.put(d.al, t, s);
            },
            .array => |l| for (l.items) |e| try d.addName(s, e.string),
            else => return error.Blockmenge,
        }
        return s;
    }
    /// Tabelle Zustand -> Zustand mit gesetzter Eigenschaft (unverändert, wo es sie nicht gibt)
    pub fn prop(d: *Data, name: []const u8, val: []const u8) ![]u16 {
        const key = try std.fmt.allocPrint(d.al, "{s}={s}", .{ name, val });
        if (d.props.get(key)) |t| return t;
        const t = try d.al.alloc(u16, d.g.states.len);
        var buf: [512]u8 = undefined;
        const has = try std.fmt.allocPrint(d.al, "{s}=", .{name});
        var none = false; // alle Zustände eines Blocks haben dieselben Eigenschaften
        for (t, d.block, 0..) |*o, b, i| {
            if (b == i) none = std.mem.indexOf(u8, d.g.states[i], has) == null;
            o.* = if (none) @intCast(i) else d.with(@intCast(i), name, val, &buf) orelse @intCast(i);
        }
        try d.props.put(d.al, key, t);
        return t;
    }
    pub fn with(d: *const Data, s: u16, name: []const u8, val: []const u8, buf: []u8) ?u16 {
        const n = d.g.states[s];
        const a = std.mem.indexOfScalar(u8, n, '[') orelse return null;
        var i = a + 1;
        while (i < n.len) {
            const e = std.mem.indexOfAnyPos(u8, n, i, ",]") orelse return null;
            const q = std.mem.indexOfScalarPos(u8, n, i, '=') orelse return null;
            if (std.mem.eql(u8, n[i..q], name)) {
                const r = std.fmt.bufPrint(buf, "{s}{s}{s}", .{ n[0 .. q + 1], val, n[e..] }) catch return null;
                return d.g.full.get(r);
            }
            i = e + 1;
        }
        return null;
    }
    /// `s` mit allen Eigenschaften von `o`, die es auch hat
    pub fn like(d: *const Data, s: u16, o: u16) u16 {
        const n = d.g.states[o];
        var i = (std.mem.indexOfScalar(u8, n, '[') orelse return s) + 1;
        var r = s;
        var buf: [512]u8 = undefined;
        while (i < n.len) {
            const e = std.mem.indexOfAnyPos(u8, n, i, ",]") orelse break;
            const q = std.mem.indexOfScalarPos(u8, n, i, '=') orelse break;
            r = d.with(r, n[i..q], n[q + 1 .. e], &buf) orelse r;
            i = e + 1;
        }
        return r;
    }
    pub fn state(d: *Data, v: J) !u16 {
        if (v == .string) return d.g.ids.get(v.string) orelse error.Block;
        var s = d.g.ids.get((v.object.get("id") orelse (v.object.get("Name") orelse return error.Zustand)).string) orelse return error.Block;
        const pr = v.object.get("properties") orelse v.object.get("Properties") orelse return s;
        var it = pr.object.iterator();
        var buf: [512]u8 = undefined;
        while (it.next()) |e| s = d.with(s, e.key_ptr.*, e.value_ptr.string, &buf) orelse return error.Eigenschaft;
        return s;
    }
    fn states(d: *Data, v: J) ![]const u16 {
        const o = try d.al.alloc(u16, v.array.items.len);
        for (o, v.array.items) |*x, e| x.* = try d.state(e);
        return o;
    }
    fn one(d: *Data, T: type, v: T) !*const T {
        const p = try d.al.create(T);
        p.* = v;
        return p;
    }
    fn getNoise(d: *Data, o: std.json.ObjectMap, k: []const u8) !*const gr.Use {
        const key = try std.fmt.allocPrint(d.al, "{d}:{d}", .{ o.get("seed").?.integer, o.get(k).?.object.get("base_octave").?.integer });
        return &d.noises.uses.items[d.noises.noises.get(key) orelse return error.Rauschen];
    }
    pub fn provider(d: *Data, v: J) anyerror!Prov {
        if (v == .string) {
            if (d.js.object.get("block_state_provider").?.object.get(v.string)) |r| return d.provider(r);
            return .{ .one = try d.state(v) };
        }
        const o = v.object;
        const ty = o.get("type") orelse return .{ .one = try d.state(v) };
        const t = short(ty.string);
        const eq = std.mem.eql;
        if (eq(u8, t, "simple")) return .{ .one = try d.state(o.get("state").?) };
        if (eq(u8, t, "weighted")) {
            const l = o.get("entries").?.array.items;
            const we = try d.al.alloc(i32, l.len);
            const s = try d.al.alloc(u16, l.len);
            var sum: i32 = 0;
            for (l, we, s) |e, *a, *b| {
                sum += @intCast(if (e.object.get("weight")) |w| w.integer else 1);
                a.* = sum;
                b.* = try d.state(e.object.get("data").?);
            }
            return .{ .weights = .{ .w = we, .s = s } };
        }
        if (eq(u8, t, "rule_based")) {
            const l = o.get("rules").?.array.items;
            const p = try d.al.alloc(Pred, l.len);
            const s = try d.al.alloc(Prov, l.len);
            for (l, p, s) |e, *a, *b| {
                a.* = try d.pred(e.object.get("if_true").?);
                b.* = try d.provider(e.object.get("then").?);
            }
            return .{ .rules = .{ .p = p, .s = s, .last = if (o.get("fallback")) |f| try d.one(Prov, try d.provider(f)) else null } };
        }
        if (eq(u8, t, "noise")) return .{ .noise = .{ .u = try d.getNoise(o, "noise"), .k = pv.num(o.get("scale").?), .s = try d.states(o.get("states").?) } };
        if (eq(u8, t, "dual_noise")) return .{ .dual = .{ .u = try d.getNoise(o, "noise"), .k = pv.num(o.get("scale").?), .s = try d.states(o.get("states").?), .slow = try d.getNoise(o, "slow_noise"), .sk = pv.num(o.get("slow_scale").?), .lo = @intCast(o.get("variety").?.array.items[0].integer), .hi = @intCast(o.get("variety").?.array.items[1].integer) } };
        if (eq(u8, t, "noise_threshold")) return .{ .thresh = .{ .u = try d.getNoise(o, "noise"), .k = pv.num(o.get("scale").?), .t = pv.num(o.get("threshold").?), .high = pv.num(o.get("high_chance").?), .def = try d.state(o.get("default_state").?), .lows = try d.states(o.get("low_states").?), .highs = try d.states(o.get("high_states").?) } };
        if (eq(u8, t, "randomized_int")) {
            const iv = try pv.Int.read(d.al, o.get("values").?);
            return .{ .int = .{ .src = try d.one(Prov, try d.provider(o.get("source").?)), .name = o.get("property").?.string, .v = iv } };
        }
        if (eq(u8, t, "rotated") or eq(u8, t, "rotated_block")) return .{ .rot = .{ .src = try d.one(Prov, try d.provider(o.get("state").?)), .d = if (o.get("direction")) |q| try dir(q.string) else null } };
        if (eq(u8, t, "copy_properties")) return .{ .copy = try d.one(Prov, try d.provider(o.get("source").?)) };
        if (eq(u8, t, "random_block")) {
            const l = o.get("blocks").?;
            if (l == .array) return .{ .pick = try d.states(l) };
            const m = d.js.object.get("tags_block").?.object.get(l.string[1..]) orelse return error.Blockmenge;
            return .{ .pick = try d.states(m) };
        }
        return error.Blockquelle;
    }
    pub fn vec(v: ?J) P {
        const q = v orelse return .{ .x = 0, .y = 0, .z = 0 };
        const a = q.array.items;
        return .{ .x = @intCast(a[0].integer), .y = @intCast(a[1].integer), .z = @intCast(a[2].integer) };
    }
    pub fn pred(d: *Data, v: J) anyerror!Pred {
        const o = v.object;
        const t = short(o.get("type").?.string);
        const eq = std.mem.eql;
        const off = if (eq(u8, t, "volume_match")) P{ .x = 0, .y = 0, .z = 0 } else vec(o.get("offset"));
        if (eq(u8, t, "true")) return .yes;
        if (eq(u8, t, "matching_blocks")) return .{ .set = .{ .o = off, .s = try d.set(o.get("blocks").?) } };
        if (eq(u8, t, "matching_block_tag")) return .{ .set = .{ .o = off, .s = try d.set(.{ .string = try std.fmt.allocPrint(d.al, "#{s}", .{o.get("tag").?.string}) }) } };
        if (eq(u8, t, "not")) {
            const p = try d.pred(o.get("predicate").?);
            return switch (p) {
                .yes => .no,
                .no => .yes,
                .set => |s| .{ .set = .{ .o = s.o, .s = try d.merge(&.{s.s}, 2) } },
                else => .{ .not = try d.one(Pred, p) },
            };
        }
        const by = struct {
            fn f(q: *Data, of: P, x: anytype) !Pred {
                const s = try q.fresh();
                for (q.ex, 0..) |e, i| if (x.is(e)) s.put(i);
                return .{ .set = .{ .o = of, .s = s } };
            }
        }.f;
        if (eq(u8, t, "solid")) return by(d, off, struct {
            fn is(e: Ext) bool {
                return e.solid;
            }
        });
        if (eq(u8, t, "replaceable")) return by(d, off, struct {
            fn is(e: Ext) bool {
                return e.repl;
            }
        });
        if (eq(u8, t, "has_sturdy_face")) {
            const k = try dir(o.get("direction").?.string);
            const s = try d.fresh();
            for (d.ex, 0..) |e, i| if (e.sturdy >> @intCast(k) & 1 != 0) s.put(i);
            return .{ .set = .{ .o = off, .s = s } };
        }
        if (eq(u8, t, "matching_fluids")) {
            const f = o.get("fluids").?;
            const s = try d.fresh();
            const one_ = [1]J{f};
            for (if (f == .array) f.array.items else one_[0..]) |x| {
                const n = short(x.string);
                for (d.ex, 0..) |e, i| if (eq(u8, n, "water") and e.water and e.src or eq(u8, n, "lava") and e.lava and e.src or eq(u8, n, "flowing_water") and e.water and !e.src or eq(u8, n, "flowing_lava") and e.lava and !e.src or eq(u8, n, "empty") and !e.fluid) s.put(i);
            }
            return .{ .set = .{ .o = off, .s = s } };
        }
        if (eq(u8, t, "inside_world_bounds")) return .{ .inside = off };
        if (eq(u8, t, "height_range")) return .{ .height = .{ (try pv.Anchor.read(o.get("min_inclusive").?)).get(d.g), (try pv.Anchor.read(o.get("max_inclusive").?)).get(d.g) } };
        if (eq(u8, t, "volume_match")) return .{ .vol = .{ .a = vec(o.get("min")), .b = vec(o.get("max")), .p = try d.one(Pred, try d.pred(o.get("match").?)) } };
        if (eq(u8, t, "would_survive")) return .{ .alive = .{ .o = off, .s = try d.state(o.get("state").?) } };
        if (eq(u8, t, "unobstructed")) return .yes;
        if (eq(u8, t, "below_heightmap")) for ([_][]const u8{ "WORLD_SURFACE", "OCEAN_FLOOR", "MOTION_BLOCKING", "MOTION_BLOCKING_NO_LEAVES" }, 0..) |n, k| {
            if (eq(u8, o.get("heightmap").?.string, n)) return .{ .under = @intCast(k) };
        };
        if (eq(u8, t, "matching_biomes")) return .{ .bio = try d.biomes(o.get("biomes").?) };
        const all = eq(u8, t, "all_of");
        if (all or eq(u8, t, "any_of")) {
            var l: std.ArrayList(Pred) = .empty;
            for (o.get("predicates").?.array.items) |e| {
                const p = try d.pred(e);
                if (p == .set and l.items.len > 0 and l.items[l.items.len - 1] == .set and l.items[l.items.len - 1].set.o.eq(p.set.o)) {
                    l.items[l.items.len - 1].set.s = try d.merge(&.{ l.items[l.items.len - 1].set.s, p.set.s }, @intFromBool(all));
                } else try l.append(d.al, p);
            }
            if (l.items.len == 1) return l.items[0];
            return if (all) .{ .all = l.items } else .{ .any = l.items };
        }
        return error.Bedingung;
    }
    /// 0 vereinigen, 1 schneiden, 2 umkehren
    pub fn merge(d: *Data, l: []const *const Set, how: u8) !*const Set {
        const s = try d.fresh();
        for (s.b, 0..) |*o, i| {
            o.* = l[0].b[i];
            for (l[1..]) |e| o.* = if (how == 0) o.* | e.b[i] else o.* & e.b[i];
            if (how == 2) o.* = ~o.*;
        }
        return s;
    }
    pub fn biome(d: *const Data, n: []const u8) ?u7 {
        for (d.g.biomes.items, 0..) |b, i| if (std.mem.eql(u8, b.name, n)) return @intCast(i);
        return null;
    }
    fn biomes(d: *Data, v: J) !u128 {
        var m: u128 = 0;
        const one_ = [1]J{v};
        for (if (v == .array) v.array.items else one_[0..]) |e| {
            if (e.string[0] == '#') {
                const t = d.js.object.get("tags_biome").?.object.get(e.string[1..]) orelse return error.Biom;
                m |= try d.biomes(t);
            } else if (d.biome(e.string)) |b| m |= @as(u128, 1) << b;
        }
        return m;
    }
};
pub fn short(n: []const u8) []const u8 {
    return n[(std.mem.indexOfScalar(u8, n, ':') orelse return n) + 1 ..];
}
