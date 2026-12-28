//! Liest den Graphen der Dichtefunktion und macht daraus flache Tabellen
const std = @import("std");
const Simplex = @import("simplex.zig").Simplex;
pub const V = @Vector(8, f32);
pub const I = @Vector(8, i32);
pub const U = @Vector(8, u32);
pub const D4 = @Vector(4, f64);
pub const YB = 7; // Achterblöcke in y: 56 Stützpunkte, 49 gebraucht
pub const Op = enum { konst, grad, noise, noise_xz, shift_b, spline, add, mul, min, max, cadd, cmul, cmin, cmax, abs, square, cube, leaky, squeeze, clamp, lerp, lerp_cf, range, select, interp, sub, div, neg, csub, cdiv, find, island, dist };

pub const Octave = struct {
    p: *align(64) const [352]u8, // Permutation
    q: *align(64) const [352]u8, // Gradient dazu: Bit 0..2 Klasse von (gx,gz), Bit 2 heißt gy=0, Bit 7 Vorzeichen gy
    off: [3]f64,
    freq: f64,
    amp: f32, // schon mal der Amplitude der Nutzung
    scale: f64, // xz * freq
    fudge: f64 = 0,
    low: bool, // höchstens 7 Gitterstufen je Achterblock
    fy: [YB]I,
    idx: [YB]I, // Stufe innerhalb des Blocks
    lb: [YB]i32, // erste Stufe des Blocks
    ry: [YB]V,
    ay: [YB]V,
};
pub const Use = struct { oct: []Octave, xz: f64, ys: f64 = 1, sx: u16 = 0, sz: u16 = 0, bound: f32 };
pub const Spline = struct { c: f32 = 0, coord: u16 = 0, loc: []f32 = &.{}, der: []f32 = &.{}, kid: []u16 = &.{} };
pub const Node = struct {
    op: Op,
    flat: bool = false,
    a: u16 = 0,
    b: u16 = 0,
    c: u16 = 0,
    f: [3]f32 = .{ 0, 0, 0 },
    th: []f32 = &.{},
    kids: []u16 = &.{},
    use: u16 = 0,
    y: [YB]V = undefined,
    i: [4]i32 = .{ 0, 0, 0, 0 },
    /// billig: ohne dreidimensionales Rauschen; gemischt: enthält billige Teile, Schranken lohnen
    cheap: bool = false,
    mixed: bool = false,
    onlyy: bool = false, // hängt nur von y ab
    lo: f32 = -std.math.inf(f32),
    hi: f32 = std.math.inf(f32),

    pub fn gradAt(n: *const Node, y: i32) f32 {
        return n.f[0] + @as(f32, @floatFromInt(std.math.clamp(y, n.i[0], n.i[1]) - n.i[2])) * n.f[1];
    }
};
/// Bedingung und Regel für den Baustoff eines Blocks
pub const Cond = struct { t: enum { not, bio, noise, vg, water, y, depth, hole, steep, above, temp }, a: i32 = 0, b: i32 = 0, c: i32 = 0, d: i32 = 0, kid: u16 = 0, set: u128 = 0, lo: f64 = 0, hi: f64 = 0 };
pub const Rule = struct { t: enum { block, seq, cond, bands, vein }, id: u16 = 0, cond: u16 = 0, kid: u16 = 0, kids: []u16 = &.{}, b: [3]u16 = .{ 0, 0, 0 }, chance: f32 = 0, n: [3]u16 = .{ 0, 0, 0 } };
pub const Rand = struct { lo: u64, hi: u64, old: bool = false };
pub const Clim = struct { p: [6][2]i32, off: i32, biome: u16 };
pub const Flags = packed struct(u24) { air: bool, fluid: bool, solid: bool, uncarvable: bool, motion: bool, replace: bool, up: bool, down: bool, full: bool, water: bool, shape: bool, _: u5 = 0, glow: u4, damp: u4 };
pub const Biome = struct { name: []const u8, temp: f32, rain: bool, frozen: bool };

pub const Graph = struct {
    nodes: std.ArrayList(Node) = .empty,
    uses: std.ArrayList(Use) = .empty,
    splines: std.ArrayList(Spline) = .empty,
    map: []u16 = &.{}, // Nummer der Datei -> Knoten
    roots: std.StringHashMapUnmanaged(u16) = .empty,
    noises: std.StringHashMapUnmanaged(u16) = .empty, // Name -> Nutzung (Skala 1)
    rands: std.ArrayList(Rand) = .empty,
    randNames: std.StringHashMapUnmanaged(u16) = .empty,
    conds: std.ArrayList(Cond) = .empty,
    rules: std.ArrayList(Rule) = .empty,
    rule: u16 = 0,
    clim: std.ArrayList(Clim) = .empty,
    biomes: std.ArrayList(Biome) = .empty,
    bands: []u16 = &.{},
    minY: i32 = 0,
    height: i32 = 0,
    sea: i32 = 0,
    stone: u16 = 0,
    water: u16 = 0,
    lava: u16 = 0,
    seed: u64 = 0,
    simplex: ?*Simplex = null, // Inseln des Endes
    zoom: u64 = 0,

    states: [][]const u8 = &.{},
    flags: []Flags = &.{},
    ids: std.StringHashMapUnmanaged(u16) = .empty, // Name ohne Eigenschaften -> üblicher Zustand
    full: std.StringHashMapUnmanaged(u16) = .empty, // ganzer Name -> Zustand
    pub fn readStates(g: *Graph, al: std.mem.Allocator, text: []const u8) !void {
        const n = std.mem.count(u8, text, "\n");
        g.states = try al.alloc([]const u8, n);
        g.flags = try al.alloc(Flags, n);
        var it = std.mem.tokenizeScalar(u8, text, '\n');
        var i: usize = 0;
        while (it.next()) |l| : (i += 1) {
            var q = std.mem.tokenizeScalar(u8, l, ' ');
            const nm = q.next().?;
            const f = q.next().?;
            g.states[i] = nm;
            g.flags[i] = .{ .air = f[0] == 'a', .fluid = f[0] == 'f', .solid = f[0] == 's', .uncarvable = f[1] == 'u', .motion = f[2] == 'm', .replace = f[4] == 'r', .up = f[5] == 'U', .down = f[6] == 'D', .full = f[7] == 'o', .water = f[8] == 'w', .shape = f[9] == 'h', .glow = try std.fmt.parseInt(u4, q.next().?, 10), .damp = try std.fmt.parseInt(u4, q.next().?, 10) };
            try g.full.put(al, nm, @intCast(i));
            if (f[3] == 'd') try g.ids.put(al, nm[0 .. std.mem.indexOfScalar(u8, nm, '[') orelse nm.len], @intCast(i));
        }
    }
    /// Zellstufen, in denen es überhaupt Gelände gibt
    pub fn cells(g: *const Graph) u64 {
        return (@as(u64, 1) << @intCast(@divTrunc(g.height, 8))) - 1;
    }
    pub fn named(g: *const Graph, name: []const u8) u16 {
        return g.ids.get(name) orelse @panic(name);
    }
    pub fn root(g: *const Graph, name: []const u8) u16 {
        return g.roots.get(name) orelse 0xffff;
    }
    pub fn noise(g: *const Graph, name: []const u8) *const Use {
        return &g.uses.items[g.noises.get(name) orelse @panic(name)];
    }
    pub fn rand(g: *const Graph, name: []const u8) Rand {
        return g.rands.items[g.randNames.get(name) orelse @panic(name)];
    }
};
const Perm = struct { p: [352]u8 align(64), q: [352]u8 align(64), off: [3]f64, fudge: f64, smear: bool };
const Layer = struct { n: u16, freq: f64, amp: f32 };

pub fn smooth(x: V) V {
    return x * x * x * (x * (x * s(6.0) - s(15.0)) + s(10.0));
}
pub inline fn s(x: f32) V {
    return @splat(x);
}
pub fn wrap(x: f64) f64 {
    return x - @floor(x * 0x1p-25 + 0.5) * 0x1p25;
}
const gt = [16][3]i8{ .{ 1, 1, 0 }, .{ -1, 1, 0 }, .{ 1, -1, 0 }, .{ -1, -1, 0 }, .{ 1, 0, 1 }, .{ -1, 0, 1 }, .{ 1, 0, -1 }, .{ -1, 0, -1 }, .{ 0, 1, 1 }, .{ 0, -1, 1 }, .{ 0, 1, -1 }, .{ 0, -1, -1 }, .{ 1, 1, 0 }, .{ 0, -1, 1 }, .{ -1, 1, 0 }, .{ 0, -1, -1 } };
pub const GX = V{ 1, -1, 0, 0, 1, -1, 1, -1 };
pub const GZ = V{ 0, 0, 1, -1, 1, 1, -1, -1 };
fn code(h: u8) u8 {
    const g = gt[h & 15];
    for (0..8) |k| if (GX[k] == @as(f32, @floatFromInt(g[0])) and GZ[k] == @as(f32, @floatFromInt(g[2])))
        return @as(u8, @intCast(k)) | (if (g[1] < 0) @as(u8, 128) else 0);
    unreachable;
}
const It = std.mem.TokenIterator(u8, .scalar);
fn hexF(t: []const u8) f32 {
    return @bitCast(std.fmt.parseInt(u32, t, 16) catch @panic(t));
}
fn hexD(t: []const u8) f64 {
    return @bitCast(std.fmt.parseInt(u64, t, 16) catch @panic(t));
}
const Args = struct {
    line: []const u8,
    fn raw(a: Args, name: []const u8) []const u8 {
        var it = std.mem.tokenizeScalar(u8, a.line, ' ');
        while (it.next()) |t| if (std.mem.startsWith(u8, t, name) and t.len > name.len and t[name.len] == '=') return t[name.len + 2 ..];
        @panic(name);
    }
    fn f(a: Args, name: []const u8) f32 {
        return hexF(a.raw(name));
    }
    fn d(a: Args, name: []const u8) f64 {
        return hexD(a.raw(name));
    }
    fn i(a: Args, name: []const u8) i32 {
        return std.fmt.parseInt(i32, a.raw(name), 10) catch unreachable;
    }
    fn id(a: Args, name: []const u8) usize {
        return std.fmt.parseInt(usize, a.raw(name), 10) catch unreachable;
    }
};
fn list(al: std.mem.Allocator, t: []const u8, comptime float: bool, map: ?[]u16) []if (float) f32 else u16 {
    var it = std.mem.tokenizeScalar(u8, t, ',');
    const n = std.fmt.parseInt(usize, it.next().?, 10) catch unreachable;
    const o = al.alloc(if (float) f32 else u16, n) catch unreachable;
    for (o) |*x| x.* = if (float) hexF(it.next().?) else map.?[std.fmt.parseInt(usize, it.next().?, 10) catch unreachable];
    return o;
}

fn makeUse(al: std.mem.Allocator, st: []const Layer, perms: []?*Perm, xz: f64, ys: f64, amp: f32, minY: i32) !Use {
    var u = Use{ .oct = try al.alloc(Octave, st.len), .xz = xz, .ys = ys, .bound = 0 };
    for (u.oct, st) |*o, l| {
        const p = perms[l.n].?;
        o.* = .{ .p = &p.p, .q = &p.q, .off = p.off, .freq = l.freq, .amp = amp * l.amp, .scale = xz * l.freq, .fudge = if (p.smear) p.fudge else 0, .low = true, .fy = undefined, .idx = undefined, .lb = undefined, .ry = undefined, .ay = undefined };
        u.bound += (if (p.smear) @as(f32, 1.55) else 1.06) * @abs(o.amp);
        const sc = ys * l.freq;
        for (0..YB) |b| {
            var fy: [8]i32 = undefined;
            var ry: [8]f32 = undefined;
            var ay: [8]f32 = undefined;
            for (0..8) |j| {
                const oy = @as(f64, @floatFromInt(@as(i32, @intCast(b * 8 + j)) * 8 + minY)) * sc;
                const y = wrap(oy) + p.off[1];
                const r = y - @floor(y);
                fy[j] = @intFromFloat(@floor(y));
                ay[j] = @floatCast(r);
                ry[j] = @floatCast(r);
                if (p.smear) {
                    const lim = if (0 <= oy and oy < r) oy else r;
                    ry[j] = @floatCast(r - @floor(lim / p.fudge + @as(f64, @as(f32, 1.0E-7))) * p.fudge);
                }
            }
            o.lb[b] = fy[0];
            o.fy[b] = fy;
            o.idx[b] = o.fy[b] - @as(I, @splat(fy[0]));
            if (fy[7] - fy[0] > 7) o.low = false;
            o.ry[b] = ry;
            o.ay[b] = smooth(ay);
        }
    }
    return u;
}
fn readRule(al: std.mem.Allocator, g: *Graph, t: *It) !u16 {
    const I32 = struct {
        fn f(x: []const u8) i32 {
            return std.fmt.parseInt(i32, x, 10) catch @panic(x);
        }
    }.f;
    var r = Rule{ .t = .block };
    switch (t.next().?[0]) {
        'B' => r.id = @intCast(I32(t.next().?)),
        'S' => {
            r.t = .seq;
            r.kids = try al.alloc(u16, @intCast(I32(t.next().?)));
            for (r.kids) |*k| k.* = try readRule(al, g, t);
        },
        'C' => {
            r.t = .cond;
            r.cond = try readCond(al, g, t);
            r.kid = try readRule(al, g, t);
        },
        'L' => r.t = .bands,
        'V' => {
            r.t = .vein;
            for (&r.b) |*b| b.* = @intCast(I32(t.next().?));
            r.chance = hexF(t.next().?[1..]);
            for (&r.n) |*n| n.* = g.map[@intCast(I32(t.next().?))];
        },
        else => return error.Regel,
    }
    try g.rules.append(al, r);
    return @intCast(g.rules.items.len - 1);
}
fn readCond(al: std.mem.Allocator, g: *Graph, t: *It) !u16 {
    const N = struct {
        fn i(q: *It) i32 {
            const x = q.next().?;
            return std.fmt.parseInt(i32, x, 10) catch @panic(x);
        }
    };
    var c = Cond{ .t = std.meta.stringToEnum(@FieldType(Cond, "t"), t.next().?) orelse return error.Bedingung };
    switch (c.t) {
        .not => c.kid = try readCond(al, g, t),
        .bio => for (0..@intCast(N.i(t))) |_| {
            c.set |= @as(u128, 1) << @intCast(N.i(t));
        },
        .noise => {
            c.kid = g.noises.get(t.next().?).?;
            c.lo = hexD(t.next().?[1..]);
            c.hi = hexD(t.next().?[1..]);
            c.a = N.i(t);
        },
        .vg => {
            c.kid = g.randNames.get(t.next().?).?;
            c.a = N.i(t);
            c.b = N.i(t);
        },
        .water, .y => {
            c.a = N.i(t);
            c.b = N.i(t);
            c.c = N.i(t);
        },
        .depth => {
            c.a = N.i(t);
            c.b = N.i(t);
            c.c = N.i(t);
            c.d = N.i(t);
        },
        else => {},
    }
    // gleiche Bedingungen teilen sich eine Nummer
    for (g.conds.items, 0..) |o, i| if (std.meta.eql(o, c)) return @intCast(i);
    try g.conds.append(al, c);
    return @intCast(g.conds.items.len - 1);
}

pub fn parse(al: std.mem.Allocator, text: []const u8) !*Graph {
    const g = try al.create(Graph);
    g.* = .{};
    const cap = std.mem.count(u8, text, "\n") + 4096; // Nummern dürfen hinter einem anderen Text weiterzählen
    g.map = try al.alloc(u16, cap);
    const perms = try al.alloc(?*Perm, cap);
    const stacks = try al.alloc([]Layer, cap);
    const spl = try al.alloc(u16, cap);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var t = std.mem.tokenizeScalar(u8, line, ' ');
        const first = t.next().?;
        const P = struct {
            fn int(comptime T: type, x: []const u8) T {
                return std.fmt.parseInt(T, x, 10) catch @panic(x);
            }
        };
        if (first[0] < '0' or first[0] > '9') {
            if (std.mem.eql(u8, first, "root")) {
                const name = t.next().?;
                try g.roots.put(al, name, g.map[P.int(usize, t.next().?)]);
            } else if (std.mem.eql(u8, first, "set")) {
                g.minY = P.int(i32, t.next().?);
                g.height = P.int(i32, t.next().?);
                g.sea = P.int(i32, t.next().?);
                g.stone = P.int(u16, t.next().?);
                g.water = P.int(u16, t.next().?);
                g.seed = try std.fmt.parseInt(u64, t.next().?, 16);
                g.zoom = try std.fmt.parseInt(u64, t.next().?, 16);
                g.lava = P.int(u16, t.next().?);
            } else if (std.mem.eql(u8, first, "rand")) {
                try g.randNames.put(al, t.next().?, @intCast(g.rands.items.len));
                if (std.mem.startsWith(u8, t.next().?, "Legacy")) {
                    try g.rands.append(al, .{ .lo = try std.fmt.parseInt(u64, t.next().?, 16), .hi = 0, .old = true });
                    continue;
                }
                try g.rands.append(al, .{ .lo = try std.fmt.parseInt(u64, t.next().?, 16), .hi = try std.fmt.parseInt(u64, t.next().?, 16) });
            } else if (std.mem.eql(u8, first, "noise")) {
                const name = t.next().?;
                try g.noises.put(al, name, @intCast(g.uses.items.len));
                try g.uses.append(al, try makeUse(al, stacks[P.int(usize, t.next().?)], perms, 1, 1, 1, g.minY));
            } else if (std.mem.eql(u8, first, "bands")) {
                g.bands = try al.alloc(u16, 192);
                for (g.bands) |*b| b.* = P.int(u16, t.next().?);
            } else if (std.mem.eql(u8, first, "biome")) {
                _ = t.next();
                try g.biomes.append(al, .{ .name = t.next().?, .temp = hexF(t.next().?[1..]), .rain = t.next().?[0] == '1', .frozen = t.next().?[0] == 'F' });
            } else if (std.mem.eql(u8, first, "clim")) {
                var c: Clim = undefined;
                for (&c.p) |*q| for (q) |*v| {
                    v.* = P.int(i32, t.next().?);
                };
                c.off = P.int(i32, t.next().?);
                c.biome = P.int(u16, t.next().?);
                try g.clim.append(al, c);
            } else if (std.mem.eql(u8, first, "rule")) {
                g.rule = try readRule(al, g, &t);
            }
            continue;
        }
        const id = try std.fmt.parseInt(usize, first, 10);
        var k = t.next().?;
        const A = Args{ .line = line };
        if (std.mem.eql(u8, k, "perlin") or std.mem.eql(u8, k, "smeared")) {
            const p = try al.create(Perm);
            p.smear = k[0] == 's';
            for (&p.off) |*o| o.* = hexD(t.next().?[1..]);
            p.fudge = hexD(t.next().?[1..]);
            const h = t.next().?;
            for (0..352) |i| p.p[i] = try std.fmt.parseInt(u8, h[(i & 255) * 2 ..][0..2], 16);
            for (0..352) |i| p.q[i] = code(p.p[i]);
            perms[id] = p;
            continue;
        }
        if (std.mem.eql(u8, k, "simplex") or std.mem.startsWith(u8, k, "UNKNOWN") and std.mem.endsWith(u8, t.next().?, ".SimplexNoise")) {
            for (0..4) |_| if (!std.mem.eql(u8, t.next().?, "d0")) return error.Versatz;
            const h = t.next().?;
            g.simplex = try al.create(Simplex);
            for (&g.simplex.?.p, 0..) |*v, i| v.* = try std.fmt.parseInt(u8, h[i * 2 ..][0..2], 16);
            continue;
        }
        if (std.mem.eql(u8, k, "stack")) {
            const n = try std.fmt.parseInt(usize, t.next().?, 10);
            stacks[id] = try al.alloc(Layer, n);
            for (stacks[id]) |*l| l.* = .{ .n = try std.fmt.parseInt(u16, t.next().?, 10), .freq = hexD(t.next().?[1..]), .amp = hexF(t.next().?[1..]) };
            continue;
        }
        if (std.mem.eql(u8, k, "sconst") or std.mem.eql(u8, k, "spline")) {
            var sp = Spline{};
            if (k[1] == 'c') sp.c = hexF(t.next().?[1..]) else {
                sp.coord = g.map[try std.fmt.parseInt(usize, t.next().?[1..], 10)];
                sp.loc = list(al, t.next().?[1..], true, null);
                sp.der = list(al, t.next().?[1..], true, null);
                sp.kid = try al.alloc(u16, sp.loc.len);
                for (sp.kid) |*x| x.* = spl[try std.fmt.parseInt(usize, t.next().?, 10)];
            }
            spl[id] = @intCast(g.splines.items.len);
            try g.splines.append(al, sp);
            continue;
        }
        const eq = std.mem.eql;
        if (std.mem.lastIndexOfScalar(u8, k, '.')) |d| k = k[d + 1 ..];
        var n = Node{ .op = .konst };
        const nd = g.nodes.items;
        if (eq(u8, k, "ContextBoundSampler")) {
            g.map[id] = g.map[A.id("fallbackSampler")];
            continue;
        } else if (eq(u8, k, "SliceFunction$YSampler") or eq(u8, k, "CachingDensitySampler") or eq(u8, k, "BlendDensityFunction$Sampler")) {
            g.map[id] = g.map[A.id("input")];
            if (k[0] == 'S' and !nd[g.map[id]].flat) return error.Schnitt;
            continue;
        } else if (eq(u8, k, "SliceFunction$XzSampler")) {
            g.map[id] = g.map[A.id("input")];
            if (!nd[g.map[id]].onlyy) return error.Schnitt;
            continue;
        } else if (eq(u8, k, "FindTopSurfaceFunction$Sampler")) {
            n.op = .find;
            n.flat = true;
            n.a = g.map[A.id("density")];
            n.b = g.map[A.id("upperBound")];
            n.i = .{ A.i("lowerBound"), A.i("cellHeight"), 0, 0 };
        } else if (eq(u8, k, "EndIslandFunction$Sampler")) {
            n.op = .island;
            n.flat = true;
        } else if (eq(u8, k, "DistanceToPointFunction$Sampler")) {
            // nur in der Ebene y = 0 (dahinter steht immer ein Schnitt)
            if (!eq(u8, A.raw("metric"), "EUCLIDEAN")) return error.Abstand;
            n.op = .dist;
            n.flat = true;
            n.i = .{ A.i("x"), A.i("y"), A.i("z"), 0 };
        } else if (eq(u8, k, "ConstantFunction$Sampler")) {
            n.f[0] = A.f("value");
            n.flat = true;
        } else if (eq(u8, k, "GradientFunction$ClampedSampler")) {
            n.op = .grad;
            const lo = A.i("minCoordinate");
            const hi = A.i("maxCoordinate");
            const fc = A.i("fromCoordinate");
            if (!eq(u8, A.raw("axis"), "Y")) return error.Achse;
            n.i = .{ lo, hi, fc, 0 };
            n.f = .{ A.f("fromValue"), A.f("coordinateFactor"), 0 };
            for (0..YB) |b| {
                var v: [8]f32 = undefined;
                for (0..8) |j| {
                    const y: i32 = @as(i32, @intCast(b * 8 + j)) * 8 + g.minY;
                    v[j] = A.f("fromValue") + @as(f32, @floatFromInt(std.math.clamp(y, lo, hi) - fc)) * A.f("coordinateFactor");
                }
                n.y[b] = v;
            }
        } else if (std.mem.startsWith(u8, k, "NoiseFunction") or std.mem.startsWith(u8, k, "ShiftNoise")) {
            const sh = k[0] == 'S';
            const xzv = std.mem.indexOf(u8, k, "ShiftedXz") != null;
            n.op = if (sh) .shift_b else if (xzv) .noise_xz else .noise;
            const st = stacks[A.id(if (sh) "val$noise" else "noise")];
            const xz: f64 = if (sh) 0.25 else A.d("xzScale");
            const ys: f64 = if (sh) 0 else A.d("yScale");
            n.flat = ys == 0;
            var u = try makeUse(al, st, perms, xz, ys, if (sh) 4 else 1, g.minY);
            if (xzv) {
                u.sx = g.map[A.id("shiftX")];
                u.sz = g.map[A.id("shiftZ")];
            }
            n.use = @intCast(g.uses.items.len);
            try g.uses.append(al, u);
        } else if (eq(u8, k, "SplineFunction$Sampler")) {
            n.op = .spline;
            n.flat = true;
            n.use = spl[try std.fmt.parseInt(usize, t.next().?, 10)];
        } else if (std.mem.startsWith(u8, k, "BinaryFunction$")) {
            const o = k["BinaryFunction$".len..];
            n.a = g.map[A.id(if (std.mem.startsWith(u8, o, "ConstSub") or std.mem.startsWith(u8, o, "ConstDiv")) "right" else "left")];
            n.flat = nd[n.a].flat;
            if (std.mem.startsWith(u8, o, "ConstSub") or std.mem.startsWith(u8, o, "ConstDiv")) {
                n.op = if (o[5] == 'S') .csub else .cdiv;
                n.f[0] = A.f("left");
            } else if (std.mem.startsWith(u8, o, "Const")) {
                n.f[0] = A.f("right");
                n.op = if (std.mem.startsWith(u8, o[5..], "Add")) .cadd else if (std.mem.startsWith(u8, o[5..], "Mul")) .cmul else if (std.mem.startsWith(u8, o[5..], "Min")) .cmin else if (std.mem.startsWith(u8, o[5..], "Max")) .cmax else return error.Rechenart;
            } else {
                n.b = g.map[A.id("right")];
                n.flat = n.flat and nd[n.b].flat;
                n.op = if (std.mem.startsWith(u8, o, "Add")) .add else if (std.mem.startsWith(u8, o, "Mul")) .mul else if (std.mem.startsWith(u8, o, "MinS")) .min else if (std.mem.startsWith(u8, o, "MaxS")) .max else if (std.mem.startsWith(u8, o, "Sub")) .sub else if (std.mem.startsWith(u8, o, "Div")) .div else return error.Rechenart;
                if (n.op == .min) n.f[0] = A.f("rightMinValue");
                if (n.op == .max) n.f[0] = A.f("rightMaxValue");
            }
        } else if (std.mem.startsWith(u8, k, "UnaryFunction$")) {
            n.a = g.map[A.id("input")];
            n.flat = nd[n.a].flat;
            const o = k["UnaryFunction$".len..];
            n.op = if (std.mem.startsWith(u8, o, "Abs")) .abs else if (std.mem.startsWith(u8, o, "Cube")) .cube else if (std.mem.startsWith(u8, o, "Leaky")) .leaky else if (std.mem.startsWith(u8, o, "Square")) .square else if (std.mem.startsWith(u8, o, "Squeeze")) .squeeze else if (std.mem.startsWith(u8, o, "Negate")) .neg else return error.Rechenart;
            if (n.op == .leaky) n.f[0] = A.f("negativeFactor");
        } else if (eq(u8, k, "ClampFunction$Sampler")) {
            n = .{ .op = .clamp, .a = g.map[A.id("input")], .f = .{ A.f("min"), A.f("max"), 0 } };
            n.flat = nd[n.a].flat;
        } else if (std.mem.startsWith(u8, k, "LerpFunction")) {
            const cf = std.mem.indexOf(u8, k, "ConstFirst") != null;
            n.op = if (cf) .lerp_cf else .lerp;
            n.a = g.map[A.id("alpha")];
            n.c = g.map[A.id("second")];
            if (cf) n.f[0] = A.f("first") else n.b = g.map[A.id("first")];
            if (nd[n.a].op == .konst) {
                if (nd[n.a].f[0] != 1) return error.Alpha;
                g.map[id] = n.c;
                continue;
            }
        } else if (std.mem.startsWith(u8, k, "RangeChoiceFunction$")) {
            n.op = .range;
            n.a = g.map[A.id("input")];
            if (eq(u8, k, "RangeChoiceFunction$ConstSampler")) {
                n.b = try konst(al, g, A.f("whenInRange"));
                n.c = try konst(al, g, A.f("whenOutOfRange"));
            } else {
                n.b = g.map[A.id("whenInRange")];
                n.c = g.map[A.id("whenOutOfRange")];
            }
            n.flat = g.nodes.items[n.a].flat and g.nodes.items[n.b].flat and g.nodes.items[n.c].flat;
            n.f = .{ A.f("minInclusive"), A.f("maxExclusive"), 0 };
        } else if (eq(u8, k, "IntervalSelectFunction$Sampler")) {
            n.op = .select;
            n.a = g.map[A.id("input")];
            n.th = list(al, A.raw("thresholds"), true, null);
            n.kids = list(al, A.raw("samplers"), false, g.map);
        } else if (eq(u8, k, "InterpolatedFunction$Sampler")) {
            n.op = .interp;
            n.a = g.map[A.id("input")];
            n.i = .{ A.i("cellSizeXz"), A.i("cellSizeY"), 0, 0 };
            n.flat = nd[n.a].flat;
            if (!n.flat and (n.i[0] != 4 or n.i[1] != 8) and (n.i[0] != 8 or n.i[1] != 4)) return error.Zellgroesse;
        } else return error.Funktion;
        // gleiche Knoten zusammenlegen
        var same: ?usize = null;
        derive(g, &n);
        if (n.op != .noise and n.op != .noise_xz and n.op != .shift_b and n.op != .select) for (g.nodes.items, 0..) |m, i| {
            if (m.op == n.op and m.a == n.a and m.b == n.b and m.c == n.c and m.use == n.use and std.mem.eql(i32, &m.i, &n.i) and std.mem.eql(f32, &m.f, &n.f)) same = i;
        };
        if (same) |i| {
            g.map[id] = @intCast(i);
        } else {
            g.map[id] = @intCast(g.nodes.items.len);
            try g.nodes.append(al, n);
        }
    }
    return g;
}

fn konst(al: std.mem.Allocator, g: *Graph, v: f32) !u16 {
    var n = Node{ .op = .konst, .flat = true, .f = .{ v, 0, 0 } };
    derive(g, &n);
    try g.nodes.append(al, n);
    return @intCast(g.nodes.items.len - 1);
}
/// Abhängigkeiten und feste Schranken aus den Eingängen
fn derive(g: *const Graph, n: *Node) void {
    const N = g.nodes.items;
    const inf = std.math.inf(f32);
    const a = N[n.a % @max(N.len, 1) ..];
    n.onlyy = n.op == .konst or n.op == .grad;
    if (n.flat) {
        n.cheap = true;
        n.onlyy = n.op == .konst;
        if (n.op == .konst) {
            n.lo = n.f[0];
            n.hi = n.f[0];
        }
        return;
    }
    switch (n.op) {
        .grad => {
            n.cheap = true;
            const p = n.gradAt(n.i[0]);
            const q = n.gradAt(n.i[1]);
            n.lo = @min(p, q);
            n.hi = @max(p, q);
        },
        .noise => {
            n.lo = -g.uses.items[n.use].bound;
            n.hi = -n.lo;
        },
        .interp => {
            n.lo = a[0].lo;
            n.hi = a[0].hi;
        },
        .select => {
            n.lo = inf;
            n.hi = -inf;
            for (n.kids) |k| {
                n.lo = @min(n.lo, N[k].lo);
                n.hi = @max(n.hi, N[k].hi);
            }
        },
        else => {
            const two = switch (n.op) {
                .add, .sub, .mul, .div, .min, .max => true,
                else => false,
            };
            var list_: [3]u16 = .{ n.a, n.a, n.a };
            if (two) list_[1] = n.b;
            if (n.op == .lerp or n.op == .range) list_ = .{ n.a, n.b, n.c };
            if (n.op == .lerp_cf) list_[1] = n.c;
            n.cheap = true;
            n.onlyy = true;
            for (list_) |k| {
                n.cheap = n.cheap and N[k].cheap;
                n.mixed = n.mixed or N[k].cheap and N[k].op != .konst or N[k].mixed;
                n.onlyy = n.onlyy and N[k].onlyy;
            }
            const b = bounds(n, .{ a[0].lo, a[0].hi }, .{ N[n.b].lo, N[n.b].hi }, .{ N[n.c].lo, N[n.c].hi });
            n.lo = b[0];
            n.hi = b[1];
        },
    }
    if (n.cheap) n.mixed = false;
}
/// Intervallrechnung für einen Knoten
pub fn bounds(n: *const Node, a: [2]f32, b: [2]f32, c: [2]f32) [2]f32 {
    const inf = std.math.inf(f32);
    const pad = struct {
        fn f(x: f32, y: f32) [2]f32 { // Rundung einrechnen
            if (std.math.isNan(x) or std.math.isNan(y)) return .{ -inf, inf };
            return .{ x - @abs(x) * 1e-5, y + @abs(y) * 1e-5 };
        }
    }.f;
    const mul = struct {
        fn f(x: [2]f32, y: [2]f32) [2]f32 {
            const p = [4]f32{ x[0] * y[0], x[0] * y[1], x[1] * y[0], x[1] * y[1] };
            return pad(@min(p[0], p[1], p[2], p[3]), @max(p[0], p[1], p[2], p[3]));
        }
    }.f;
    const ab = [2]f32{ if (a[0] <= 0 and a[1] >= 0) 0 else @min(@abs(a[0]), @abs(a[1])), @max(@abs(a[0]), @abs(a[1])) };
    return switch (n.op) {
        .add => pad(a[0] + b[0], a[1] + b[1]),
        .sub => pad(a[0] - b[1], a[1] - b[0]),
        .mul => mul(a, b),
        .min => .{ @min(a[0], b[0]), @min(a[1], b[1]) },
        .max => .{ @max(a[0], b[0]), @max(a[1], b[1]) },
        .cadd => pad(a[0] + n.f[0], a[1] + n.f[0]),
        .csub => pad(n.f[0] - a[1], n.f[0] - a[0]),
        .cmul => mul(a, .{ n.f[0], n.f[0] }),
        .cmin => .{ @min(a[0], n.f[0]), @min(a[1], n.f[0]) },
        .cmax => .{ @max(a[0], n.f[0]), @max(a[1], n.f[0]) },
        .neg => .{ -a[1], -a[0] },
        .abs => ab,
        .square => pad(ab[0] * ab[0], ab[1] * ab[1]),
        .cube => pad(a[0] * a[0] * a[0], a[1] * a[1] * a[1]),
        .leaky => if (n.f[0] < 0) .{ -inf, inf } else pad(if (a[0] > 0) a[0] else a[0] * n.f[0], if (a[1] > 0) a[1] else a[1] * n.f[0]),
        .clamp => .{ std.math.clamp(a[0], n.f[0], n.f[1]), std.math.clamp(a[1], n.f[0], n.f[1]) },
        .squeeze => blk: { // steigend
            const q = struct {
                fn f(x: f32) f32 {
                    const k = std.math.clamp(x, -1, 1);
                    return k / 2 - k * k * k / 24;
                }
            }.f;
            break :blk pad(q(a[0]), q(a[1]));
        },
        .lerp, .lerp_cf => blk: {
            const x = if (n.op == .lerp_cf) [2]f32{ n.f[0], n.f[0] } else b;
            if (a[0] == a[1] and a[0] == 0) break :blk x;
            if (a[0] == a[1] and a[0] == 1) break :blk c;
            if (a[0] >= 0 and a[1] <= 1) break :blk pad(@min(x[0], c[0]), @max(x[1], c[1]));
            break :blk .{ -inf, inf };
        },
        .range => blk: {
            if (a[0] >= n.f[0] and a[1] < n.f[1]) break :blk b;
            if (a[1] < n.f[0] or a[0] >= n.f[1]) break :blk c;
            break :blk .{ @min(b[0], c[0]), @max(b[1], c[1]) };
        },
        else => .{ -inf, inf },
    };
}
