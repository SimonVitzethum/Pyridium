//! Gemeinsamer Vorrat je Chunksäule und Dichte einer Region als Blockbits
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const bio = @import("biome.zig");
const carve = @import("carve.zig");
const aq = @import("aquifer.zig");
const Coarse = @import("ende.zig").Coarse;
const Legacy = @import("simplex.zig").Legacy;
const bart = @import("bart.zig");
const V = gr.V;
const I = gr.I;
const s = gr.s;
pub const N = 8;
pub const G = 4 * N + 1;
const T = N + 1;
const CELLS: u64 = (1 << 48) - 1;

/// Was für eine Chunksäule nur von x und z abhängt; einmal rechnen, alle Nachbarn nutzen es
pub const Col = struct {
    flats: [24][2]V align(64),
    prelim: [16]i32, // vorläufige Oberfläche je Viertelsäule
    centers: [36][3]i32, // Mittelpunkte der Grundwasserzellen
    status: [36]i32, // Pegel*2 + Lava, siehe aquifer.zig
    biome: [96][16]u8,
    lay: [96]u8, // Biom der ganzen Viertelschicht, 255 gemischt
    corner: f32, // vorläufige Oberfläche an der Ecke, genauer Wert
    one: i32, // alle gleich: Nummer, sonst -1
    caves: carve.List,
    x: i32,
    z: i32,
    next: std.atomic.Value(?*Col), // Kette des Fachs
    seen: std.atomic.Value(u32), // Zeitpunkt der letzten Nutzung
    stage: [4]std.atomic.Value(u8),
};
const Mem = @import("vault.zig").allocator;
/// Säulen in einer Streutabelle. Suchen und Einfügen laufen ohne Sperre; entfernt wird nur,
/// was seit dem ältesten laufenden Auftrag niemand mehr angefasst hat (siehe `sweep`).
pub const Area = struct {
    g: *const gr.Graph,
    al: std.mem.Allocator,
    x0: i32,
    z0: i32,
    slots: []std.atomic.Value(?*Col),
    tick: std.atomic.Value(u32) = .init(1),
    count: std.atomic.Value(u32) = .init(0),
    lock: std.atomic.Value(u8) = .init(0),
    pool: ?*Col = null,
    gone: std.ArrayList(struct { c: *Col, t: u32 }) = .empty, // ausgehängt, aber vielleicht noch gelesen
    blocks: std.ArrayList([]Col) = .empty,
    front: []u16, // flache Knoten, die dreidimensionale brauchen
    bt: *const bio.Table,
    cv: *const carve.Carvers,
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph, bt: *const bio.Table, cv: *const carve.Carvers, x0: i32, z0: i32, w: usize) !*Area {
        const a = try al.create(Area);
        a.* = .{ .g = g, .al = al, .x0 = x0, .z0 = z0, .slots = try al.alloc(std.atomic.Value(?*Col), 1 << 16), .front = undefined, .bt = bt, .cv = cv };
        _ = w;
        @memset(a.slots, .init(null));
        var use = try al.alloc(bool, g.nodes.items.len);
        @memset(use, false);
        const nd = g.nodes.items;
        for (nd) |n| if (!n.flat and g.clim.items.len > 0) {
            const l = [3]u16{ n.a, n.b, n.c };
            for (l, 0..) |k, i| {
                if (i > 0 and n.b == 0 and n.c == 0) break;
                if (nd[k].flat and nd[k].op != .konst) use[k] = true;
            }
        };
        var it = g.roots.valueIterator();
        while (it.next()) |r| if (g.clim.items.len > 0 and nd[r.*].flat and nd[r.*].op != .interp and nd[r.*].op != .find) {
            use[r.*] = true;
        };
        var f: std.ArrayList(u16) = .empty;
        for (use, 0..) |u, i| if (u) try f.append(al, @intCast(i));
        a.front = f.items;
        if (a.front.len > 24) return error.ZuVieleFlache;
        return a;
    }
    fn make(a: *Area, st: *ev.State, c: *Col, cx: i32, cz: i32) void {
        st.start(cx * 16, cz * 16);
        for (a.front, 0..) |n, k| c.flats[k] = st.evalFlat(n);
        const cs = a.g.root("chunk_surface");
        if (cs != 0xffff) c.corner = st.evalFlat(if (a.g.nodes.items[cs].op == .interp) a.g.nodes.items[cs].a else cs)[0][0];
        const sl = a.g.root("surface_level");
        if (sl != 0xffff) {
            const p = st.evalFlat(sl);
            c.prelim = @bitCast([2]I{ @intFromFloat(@floor(p[0])), @intFromFloat(@floor(p[1])) });
            const r = a.g.rand("minecraft:aquifer");
            for (&c.centers, 0..) |*m, i| {
                const gy = @divFloor(a.g.minY + 1, 12) - 1 + @as(i32, @intCast(i));
                var rn = Xoro.at(r, cx, gy, cz);
                m.* = .{ (cx << 4) + rn.int(10), gy * 12 + rn.int(9), (cz << 4) + rn.int(10) };
            }
        }
    }
    fn hold(a: *Area) void {
        while (a.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }
    fn fresh(a: *Area, cx: i32, cz: i32, time: u32) *Col {
        a.hold();
        defer a.lock.store(0, .release);
        if (a.pool == null) {
            const l = @import("vault.zig").allocator.alloc(Col, 64) catch @panic("Speicher");
            a.blocks.append(Mem, l) catch @panic("Speicher");
            for (l) |*c| {
                c.next = .init(a.pool);
                a.pool = c;
            }
        }
        const c = a.pool.?;
        a.pool = c.next.raw;
        c.x = cx;
        c.z = cz;
        c.seen = .init(time);
        c.stage = @splat(.init(0));
        c.caves = &.{};
        return c;
    }
    pub fn deinit(a: *Area) void {
        for (a.slots) |*q| {
            var c = q.raw;
            while (c) |e| : (c = e.next.raw) carve.release(e);
        }
        for (a.gone.items) |e| carve.release(e.c);
        a.gone.deinit(Mem);
        for (a.blocks.items) |l| @import("vault.zig").allocator.free(l);
        a.blocks.deinit(Mem);
    }
    /// Alles vergessen; nur, wenn gerade niemand rechnet
    pub fn clear(a: *Area) void {
        a.hold();
        defer a.lock.store(0, .release);
        for (a.slots) |*q| {
            var c = q.raw;
            while (c) |e| : (c = e.next.raw) carve.release(e);
            q.raw = null;
        }
        for (a.gone.items) |e| carve.release(e.c);
        a.gone.clearAndFree(Mem);
        for (a.blocks.items) |l| @import("vault.zig").allocator.free(l);
        a.blocks.clearAndFree(Mem);
        a.pool = null;
        a.count.store(0, .release);
    }
    fn find(a: *Area, time: u32, cx: i32, cz: i32) *Col {
        const h = &a.slots[((@as(u32, @bitCast(cx)) *% 0x9e3779b1) ^ (@as(u32, @bitCast(cz)) *% 0x85ebca6b)) >> 16];
        var new: ?*Col = null;
        while (true) {
            const first = h.load(.acquire);
            var c = first;
            while (c) |e| : (c = e.next.load(.acquire)) if (e.x == cx and e.z == cz) {
                if (e.seen.load(.monotonic) < time) _ = e.seen.fetchMax(time, .acq_rel);
                if (new) |n| { // ein anderer war schneller
                    a.hold();
                    n.next = .init(a.pool);
                    a.pool = n;
                    a.lock.store(0, .release);
                }
                return e;
            };
            if (new == null) new = a.fresh(cx, cz, time);
            new.?.next.raw = first;
            if (h.cmpxchgStrong(first, new, .acq_rel, .acquire) == null) {
                _ = a.count.fetchAdd(1, .monotonic);
                return new.?;
            }
        }
    }
    /// Säulen vergessen, die seit `min` keiner brauchte; `min` ist der Beginn des ältesten laufenden Auftrags
    pub fn sweep(a: *Area, min: u32) void {
        a.hold();
        defer a.lock.store(0, .release);
        var n: usize = 0;
        for (a.gone.items) |e| if (e.t < min) {
            carve.release(e.c);
            e.c.next = .init(a.pool);
            a.pool = e.c;
        } else {
            a.gone.items[n] = e;
            n += 1;
        };
        a.gone.items.len = n;
        const now = a.tick.load(.acquire);
        for (a.slots) |*h| {
            var link = h;
            var c = link.load(.acquire);
            while (c) |e| {
                const next = e.next.load(.acquire);
                if (e.seen.load(.acquire) < min and link.cmpxchgStrong(e, next, .acq_rel, .acquire) == null) {
                    a.gone.append(Mem, .{ .c = e, .t = now }) catch @panic("Speicher");
                    _ = a.count.fetchSub(1, .monotonic);
                } else link = &e.next;
                c = next;
            }
        }
    }
    /// Stufen einer Säule: 0 flache Werte, 1 Pegel, 2 Biome
    fn once(a: *Area, st: *ev.State, cx: i32, cz: i32, k: u2, comptime f: anytype) *Col {
        const c = a.find(st.time, cx, cz);
        const q = &c.stage[k];
        while (true) {
            const v = q.load(.acquire);
            if (v == 2) return c;
            if (v == 0 and q.cmpxchgStrong(0, 1, .acquire, .acquire) == null) {
                f(a, st, c, cx, cz);
                q.store(2, .release);
                return c;
            }
            std.atomic.spinLoopHint();
        }
    }
    pub fn col(a: *Area, st: *ev.State, cx: i32, cz: i32) *Col {
        return a.once(st, cx, cz, 0, make);
    }
    pub fn levels(a: *Area, st: *ev.State, cx: i32, cz: i32) *Col {
        return a.once(st, cx, cz, 1, struct {
            fn f(b: *Area, s1: *ev.State, c: *Col, x: i32, z: i32) void {
                _ = b.col(s1, x, z);
                aq.levels(b, s1, c, x, z);
            }
        }.f);
    }
    pub fn biomes(a: *Area, st: *ev.State, cx: i32, cz: i32) *Col {
        return a.once(st, cx, cz, 2, struct {
            fn f(b: *Area, s1: *ev.State, c: *Col, x: i32, z: i32) void {
                b.begin(s1, x, z);
                b.bt.chunk(s1, c);
                for (&c.lay, c.biome) |*o, v| {
                    const q: @Vector(16, u8) = v;
                    o.* = if (@reduce(.And, q == @as(@Vector(16, u8), @splat(v[0])))) v[0] else 255;
                }
            }
        }.f);
    }
    /// Rauschausdruck an einem einzelnen Block
    pub fn single(a: *const Area, n: u16, p: [3]i32) f32 {
        const nd = &a.g.nodes.items[n];
        switch (nd.op) {
            .konst => return nd.f[0],
            .grad => return nd.gradAt(p[1]),
            .noise => {
                const u = &a.g.uses.items[nd.use];
                const D = @Vector(8, f64);
                return ev.sumNoise(u, @as(D, @splat(@as(f64, @floatFromInt(p[0])) * u.xz)), @as(D, @splat(@as(f64, @floatFromInt(p[1])) * u.ys)), @as(D, @splat(@as(f64, @floatFromInt(p[2])) * u.xz)))[0];
            },
            .add, .sub, .mul, .div, .min, .max => return ev.two(nd.op, s(a.single(nd.a, p)), s(a.single(nd.b, p)))[0],
            else => return ev.un(nd, s(a.single(nd.a, p)))[0],
        }
    }
    pub fn caves(a: *Area, st: *ev.State, cx: i32, cz: i32) *Col {
        return a.once(st, cx, cz, 3, struct {
            fn f(b: *Area, s1: *ev.State, c: *Col, x: i32, z: i32) void {
                b.cv.source(b, s1, c, x, z);
            }
        }.f);
    }
    pub fn barrier(a: *const Area, x: i32, y: i32, z: i32) f64 {
        const n = &a.g.nodes.items[a.g.root("barrier")];
        const u = &a.g.uses.items[n.use];
        const f = struct {
            fn f(v: i32, k: f64) @Vector(8, f64) {
                return @splat(@as(f64, @floatFromInt(v)) * k);
            }
        }.f;
        return ev.sumNoise(u, f(x, u.xz), f(y, u.ys), f(z, u.xz))[0];
    }
    /// Kachel beginnen, flache Werte aus dem Vorrat
    pub fn begin(a: *Area, st: *ev.State, cx: i32, cz: i32) void {
        const c = a.col(st, cx, cz);
        st.start(cx * 16, cz * 16);
        for (a.front, 0..) |n, k| {
            st.flat[n] = c.flats[k];
            st.fv[n] = true;
        }
    }
};
/// Bits der 16 Blöcke ab x, deren Zufallszahl unter p liegt
pub fn randRow(r: gr.Rand, x: i32, y: i32, z: i32, p: f64) u16 {
    const Q = @Vector(4, u64);
    const lim: u64 = @intFromFloat(@ceil(p * 0x1p24));
    if (r.old) {
        var o: u16 = 0;
        for (0..16) |i| {
            const at = Xoro.at(r, x + @as(i32, @intCast(i)), y, z);
            var l = Legacy{ .s = at.a };
            o |= @as(u16, @intFromBool(l.next(24) < @as(i64, @intCast(lim)))) << @intCast(i);
        }
        return o;
    }
    const zz = (@as(i64, z) *% 116129781) ^ @as(i64, y);
    var m: u16 = 0;
    inline for (0..4) |i| {
        var v: [4]u64 = undefined;
        for (&v, 0..) |*o, k| o.* = @bitCast(@as(i64, (x + @as(i32, @intCast(i * 4 + k))) *% 3129871) ^ zz);
        const q0: Q = v;
        const q = q0 *% q0 *% @as(Q, @splat(42317861)) +% q0 *% @as(Q, @splat(11));
        const lo = @as(Q, @bitCast(@as(@Vector(4, i64), @bitCast(q)) >> @splat(16))) ^ @as(Q, @splat(r.lo));
        const t = lo +% @as(Q, @splat(r.hi));
        const n = ((t << @splat(17)) | (t >> @splat(47))) +% lo;
        m |= @as(u16, @as(u4, @bitCast((n >> @splat(40)) < @as(Q, @splat(lim))))) << (i * 4);
    }
    return m;
}
pub const Xoro = struct {
    a: u64,
    b: u64,
    old: bool = false,
    pub fn at(r: gr.Rand, x: i32, y: i32, z: i32) Xoro {
        var q: i64 = @as(i64, x *% 3129871) ^ (@as(i64, z) *% 116129781) ^ @as(i64, y);
        q = q *% q *% 42317861 +% q *% 11;
        const k = @as(u64, @bitCast(q >> 16)) ^ r.lo;
        if (r.old) return .{ .a = Legacy.init(@bitCast(k)).s, .b = 0, .old = true };
        return .{ .a = k, .b = r.hi };
    }
    pub inline fn next(r: *Xoro) u64 {
        const p = r.a;
        const q = r.b ^ r.a;
        const v = std.math.rotl(u64, r.a +% r.b, 17) +% r.a;
        r.a = std.math.rotl(u64, p, 49) ^ q ^ (q << 21);
        r.b = std.math.rotl(u64, q, 28);
        return v;
    }
    fn legacy(r: *Xoro, comptime f: anytype, a: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
        @branchHint(.unlikely);
        var l = Legacy{ .s = r.a };
        defer r.a = l.s;
        return @call(.auto, f, .{&l} ++ a);
    }
    pub fn int(r: *Xoro, n: u32) i32 {
        if (r.old) return r.legacy(Legacy.int, .{@as(i32, @intCast(n))});
        var m = @as(u64, @as(u32, @truncate(r.next()))) * n;
        var f: u32 = @truncate(m);
        if (f < n) {
            const t = (~n +% 1) % n;
            while (f < t) {
                m = @as(u64, @as(u32, @truncate(r.next()))) * n;
                f = @truncate(m);
            }
        }
        return @intCast(m >> 32);
    }
    pub fn float(r: *Xoro) f32 {
        if (r.old) return r.legacy(Legacy.float, .{});
        return @as(f32, @floatFromInt(r.next() >> 40)) * 5.9604645E-8;
    }
    pub fn double(r: *Xoro) f64 {
        if (r.old) return r.legacy(Legacy.double, .{});
        return @as(f64, @floatFromInt(r.next() >> 11)) * @as(f64, @as(f32, 1.110223E-16));
    }
};

/// Ein Ausdruck auf Blockebene über interpolierten Feldern
pub const Expr = struct { root: u16, list: []u16, fields: []u16, in: [][3]u8, out: []u8, slots: usize };
pub const Plan = struct {
    ex: []Expr, // 0: Dichte, danach Adern
    fields: []u16, // Knoten, deren Eingang an den Zellecken gebraucht wird
    slot: []u16, // Knoten -> Feld
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph, roots: []const u16) !Plan {
        var p = Plan{ .ex = try al.alloc(Expr, roots.len), .fields = &.{}, .slot = try al.alloc(u16, g.nodes.items.len) };
        @memset(p.slot, 0xffff);
        var all: std.ArrayList(u16) = .empty;
        for (p.ex, roots) |*e, r| {
            var l: std.ArrayList(u16) = .empty;
            var f: std.ArrayList(u16) = .empty;
            try walk(al, g, r, &l);
            for (l.items) |n| if (g.nodes.items[n].op == .interp) {
                try f.append(al, n);
                if (p.slot[n] == 0xffff) {
                    p.slot[n] = @intCast(all.items.len);
                    try all.append(al, n);
                }
            };
            if (l.items.len > 48) return error.ZuGross;
            const in = try al.alloc([3]u8, l.items.len);
            for (in, l.items) |*q, n| {
                const nd = &g.nodes.items[n];
                if (nd.op == .lerp or nd.op == .lerp_cf) return error.MischenJeBlock;
                for (q, [3]u16{ nd.a, nd.b, nd.c }) |*o, k| o.* = @intCast(std.mem.indexOfScalar(u16, l.items, k) orelse 0);
            }
            // Zwischenplätze nach Lebensdauer vergeben; Konstanten und Verläufe bleiben liegen
            const out = try al.alloc(u8, l.items.len);
            var last: [48]usize = undefined;
            for (in, l.items, 0..) |q, n, i| {
                last[i] = i;
                const cnt: usize = switch (g.nodes.items[n].op) {
                    .konst, .grad, .interp => 0,
                    .range => 3,
                    .add, .sub, .mul, .div, .min, .max => 2,
                    else => 1,
                };
                for (q[0..cnt]) |k| last[k] = i;
            }
            last[l.items.len - 1] = 99;
            for (l.items, 0..) |n, i| switch (g.nodes.items[n].op) {
                .konst, .grad => last[i] = 99,
                else => {},
            };
            var busy: [48]usize = @splat(0); // frei ab diesem Schritt
            var top: usize = 0;
            // bleibende zuerst: ihr Platz darf auch vorher niemandem gehören
            for (out, 0..) |*o, i| if (last[i] == 99 and i + 1 < out.len) {
                o.* = @intCast(top);
                busy[top] = 99;
                top += 1;
            };
            for (out, 0..) |*o, i| {
                if (last[i] == 99 and i + 1 < out.len) continue;
                const at = for (0..48) |k| {
                    if (busy[k] <= i) break k;
                } else return error.ZuGross;
                busy[at] = last[i];
                if (last[i] == i) busy[at] = i + 1;
                o.* = @intCast(at);
                top = @max(top, at + 1);
            }
            for (in) |*q| for (q) |*k| {
                k.* = out[k.*];
            };
            e.* = .{ .root = r, .list = l.items, .fields = f.items, .in = in, .out = out, .slots = top };
        }
        p.fields = all.items;
        if (p.fields.len > MF) return error.ZuVieleFelder;
        return p;
    }
    fn walk(al: std.mem.Allocator, g: *const gr.Graph, n: u16, l: *std.ArrayList(u16)) !void {
        for (l.items) |x| if (x == n) return;
        const nd = &g.nodes.items[n];
        switch (nd.op) {
            .konst, .grad, .interp => {},
            .noise, .noise_xz, .shift_b, .spline, .find, .select => return error.RauschenJeBlock,
            .add, .sub, .mul, .div, .min, .max => {
                try walk(al, g, nd.a, l);
                try walk(al, g, nd.b, l);
            },
            .lerp, .range => {
                try walk(al, g, nd.a, l);
                try walk(al, g, nd.b, l);
                try walk(al, g, nd.c, l);
            },
            .lerp_cf => {
                try walk(al, g, nd.a, l);
                try walk(al, g, nd.c, l);
            },
            else => try walk(al, g, nd.a, l),
        }
        try l.append(al, n);
    }
};
const MF = 12;

pub const Region = struct {
    st: ev.State,
    a: *Area,
    p: *const Plan,
    cx: i32 = 0,
    cz: i32 = 0,
    /// Werte an den Zellecken: Feld, Säule, Stufe
    grid: *[MF][G][G][56]f32,
    have: *[MF][G][G]u64, // welche Stufen gerechnet sind
    air: *[G][G]u64, // Ecke sicher negativ
    ex: *[G][G]u64, // Zellen mit genauer Dichte
    wet: [N][N]aq.Local = undefined,
    tunnels: std.ArrayList([]const carve.Blob) = .empty, // alle Gänge, die die Region erreichen
    tunnelsOk: bool = false,
    // Ergebnis der Zellen je Ausdruck
    yes: *[4][G][G]u64,
    open: *[4][G][G]u64,
    prog: [4][]const Ins = undefined,
    still: [4][6]Cell = undefined,
    fix: [4]Bounds = undefined, // Schranken, solange noch kein Feld gerechnet ist, je Stufe
    can: [4]u64 = @splat(CELLS), // Stufen, in denen der Ausdruck überhaupt positiv werden kann
    fin: *[4][G][G]u64, // alles Nötige gerechnet
    need: *Need,
    rough: ?*Coarse = null, // Welt mit groben Zellen
    beard: ?*bart.Beard = null, // Anpassung an Bauwerke
    force: *[G][G]u64, // Zellen, deren Dichte wegen Bauwerken genau sein muss
    forced: bool = false,

    pub fn init(al: std.mem.Allocator, a: *Area, p: *const Plan) !*Region {
        const r = try al.create(Region);
        r.* = .{ .st = try ev.State.init(al, a.g), .a = a, .p = p, .grid = try al.create([MF][G][G][56]f32), .have = try al.create([MF][G][G]u64), .air = try al.create([G][G]u64), .ex = try al.create([G][G]u64), .yes = try al.create([4][G][G]u64), .open = try al.create([4][G][G]u64), .fin = try al.create([4][G][G]u64), .need = try al.create(Need), .force = try al.create([G][G]u64) };
        @memset(std.mem.asBytes(r.have), 0);
        r.rough = try Coarse.init(al, a.g);
        if (r.rough != null) return r;
        for (p.ex, 0..) |e, k| {
            for (0..6) |b| r.still[k][b] = .{ .r = r, .x = 0, .z = 0, .b = b };
            r.can[k] = 0;
            r.prog[k] = try program(al, r, e.root);
            var bounds: Bounds = undefined;
            for (0..6) |b| {
                Cell.lohi(&r.still[k], r.prog[k], &r.fix[k]);
                Cell.lohi(&.{.{ .r = r, .x = 0, .z = 0, .b = b }}, r.prog[k], &bounds);
                const v = bounds[r.prog[k].len - 1][0];
                r.can[k] |= @as(u64, @as(u8, @bitCast(v[1] > s(0)))) << @intCast(b * 8);
            }
        }
        return r;
    }
    fn tileMask(tx: usize, tz: usize) u16 {
        var m: u16 = 0xffff;
        if (tx == N) m &= 0x1111;
        if (tz == N) m &= 0x000f;
        return m;
    }
    /// Zellenschranken eines Ausdrucks für acht übereinanderliegende Zellen
    const Ins = struct { kind: enum { fest, feld, rechnen }, nd: *const gr.Node, a: u8 = 0, b: u8 = 0, c: u8 = 0, slot: u16 = 0, lo: f32 = 0, hi: f32 = 0, rows: [6][2]V = undefined };
    const QN = 16; // Anfragen je Durchgang
    const Bounds = [96][QN][2]V;
    fn program(al: std.mem.Allocator, r: *const Region, root: u16) ![]Ins {
        const S = struct {
            fn go(l: *std.ArrayList(Ins), ids: *std.ArrayList(u16), g: *const gr.Graph, p: *const Plan, m: std.mem.Allocator, n: u16) !u8 {
                for (ids.items, 0..) |x, i| if (x == n) return @intCast(i);
                const nd = &g.nodes.items[n];
                var e = Ins{ .kind = .rechnen, .nd = nd };
                switch (nd.op) {
                    .konst => {
                        e.kind = .fest;
                        e.rows = @splat(.{ s(nd.f[0]), s(nd.f[0]) });
                    },
                    .grad => {
                        e.kind = .fest;
                        for (0..6) |b| {
                            var o: [2][8]f32 = undefined;
                            for (0..8) |i| {
                                const y = @as(i32, @intCast((b * 8 + i) * 8)) + g.minY;
                                const u = nd.gradAt(y);
                                const v = nd.gradAt(y + 7);
                                o[0][i] = @min(u, v);
                                o[1][i] = @max(u, v);
                            }
                            e.rows[b] = .{ o[0], o[1] };
                        }
                    },
                    .interp => {
                        e.kind = .feld;
                        e.slot = @intCast(p.slot[n]);
                        e.lo = g.nodes.items[nd.a].lo;
                        e.hi = g.nodes.items[nd.a].hi;
                    },
                    else => {
                        e.a = try go(l, ids, g, p, m, nd.a);
                        const tw = nd.op == .add or nd.op == .sub or nd.op == .mul or nd.op == .div or nd.op == .min or nd.op == .max or nd.op == .lerp or nd.op == .range;
                        if (tw) e.b = try go(l, ids, g, p, m, nd.b);
                        if (nd.op == .lerp or nd.op == .range or nd.op == .lerp_cf) e.c = try go(l, ids, g, p, m, nd.c);
                    },
                }
                try l.append(m, e);
                try ids.append(m, n);
                return @intCast(l.items.len - 1);
            }
        };
        var l: std.ArrayList(Ins) = .empty;
        var ids: std.ArrayList(u16) = .empty;
        _ = try S.go(&l, &ids, r.a.g, r.p, al, root);
        if (l.items.len > 96) return error.AusdruckZuGross;
        return l.items;
    }
    const Cell = struct {
        r: *const Region,
        x: usize,
        z: usize,
        b: usize,
        /// Schranken aller Knoten eines Ausdrucks, Kinder zuerst; Ergebnis steht am Ende
        fn lohi(q: []const Cell, l: []const Ins, v: *Bounds) void {
            const r = q[0].r;
            for (l, 0..) |*e, i| switch (e.kind) {
                .fest => for (q, v[i][0..q.len]) |c, *o| {
                    o.* = e.rows[c.b];
                },
                .feld => {
                    const g = &r.grid[e.slot];
                    for (q, v[i][0..q.len]) |p, *o| {
                        const y = p.b * 8;
                        var lo: V = undefined;
                        var hi: V = undefined;
                        inline for (0..4) |k| {
                            const c = &g[p.z + (k >> 1)][p.x + (k & 1)];
                            const u: V = c[y..][0..8].*;
                            const w: V = c[y + 1 ..][0..8].*;
                            lo = if (k == 0) @min(u, w) else @min(lo, @min(u, w));
                            hi = if (k == 0) @max(u, w) else @max(hi, @max(u, w));
                        }
                        const have = p.eval(e.slot);
                        // Mischen zweier Werte kann um eine Rundung hinausschießen
                        lo -= @abs(lo) * s(1e-6);
                        hi += @abs(hi) * s(1e-6);
                        o.* = .{ @select(f32, have, lo, s(e.lo)), @select(f32, have, hi, s(e.hi)) };
                    }
                },
                .rechnen => {
                    const x = v[e.a][0..q.len];
                    const y = v[e.b][0..q.len];
                    const z = v[e.c][0..q.len];
                    switch (e.nd.op) {
                        inline else => |op| for (v[i][0..q.len], x, y, z) |*o, a, b, c| {
                            o.* = ev.vb(op, e.nd, a, b, c);
                        },
                    }
                },
            };
        }
        /// Zellen, deren acht Ecken im Feld k gerechnet sind
        fn eval(q: Cell, k: usize) @Vector(8, bool) {
            const h = &q.r.have[k];
            var m = h[q.z][q.x] & h[q.z][q.x + 1] & h[q.z + 1][q.x] & h[q.z + 1][q.x + 1];
            m &= m >> 1;
            return @bitCast(@as(u8, @truncate(m >> @intCast(q.b * 8))));
        }
        /// Trägt ein, welche Felder für die Zellen `m` als Nächstes gebraucht werden; gibt zurück, wo nichts mehr fehlt
        fn need(q: Cell, l: []const Ins, v: *const Bounds, j: usize, n: usize, m: u8, w: *[MF][G + 1][G + 1]u64, first: bool) u8 {
            if (m == 0) return 0;
            const i = &l[n];
            const nd = i.nd;
            switch (nd.op) {
                .konst, .grad => return m,
                .interp => {
                    const k = i.slot;
                    const miss = m & ~@as(u8, @bitCast(q.eval(k)));
                    if (miss != 0) {
                        var c = @as(u64, miss) << @intCast(q.b * 8);
                        c |= c << 1;
                        w[k][q.z][q.x] |= c;
                        w[k][q.z][q.x + 1] |= c;
                        w[k][q.z + 1][q.x] |= c;
                        w[k][q.z + 1][q.x + 1] |= c;
                    }
                    return m & ~miss;
                },
                .range => {
                    const a = v[i.a][j];
                    const in: u8 = @as(u8, @bitCast(a[0] >= s(nd.f[0]))) & @as(u8, @bitCast(a[1] < s(nd.f[1])));
                    const no: u8 = @as(u8, @bitCast(a[1] < s(nd.f[0]))) | @as(u8, @bitCast(a[0] >= s(nd.f[1])));
                    const ok = q.need(l, v, j, i.a, m & ~in & ~no, w, false);
                    var res = m & ~(ok | in | no);
                    const mb = m & (in | ok);
                    const mc = m & (no | ok);
                    res |= mb & ~q.need(l, v, j, i.b, mb, w, false);
                    res |= mc & ~q.need(l, v, j, i.c, mc, w, false);
                    return m & ~res;
                },
                .add, .sub, .mul, .div, .min, .max => {
                    const a = q.need(l, v, j, i.a, m, w, first);
                    // oben nacheinander: die rechte Seite nur, wo die linke noch nichts entscheidet
                    return a & q.need(l, v, j, i.b, if (first) a else m, w, first);
                },
                .lerp => return q.need(l, v, j, i.a, m, w, false) & q.need(l, v, j, i.b, m, w, false) & q.need(l, v, j, i.c, m, w, false),
                .lerp_cf => return q.need(l, v, j, i.a, m, w, false) & q.need(l, v, j, i.c, m, w, false),
                else => return q.need(l, v, j, i.a, m, w, first),
            }
        }
    };
    const Need = [MF][G + 1][G + 1]u64;
    /// Prüft Zellen und merkt vor, was ihnen noch fehlt; true, wenn etwas fehlt
    fn round(r: *Region, e: usize, l: []const Cell, ms: []const u8, bounds: *Bounds, w: *Need) bool {
        Cell.lohi(l, r.prog[e], bounds);
        var more = false;
        for (l, ms, 0..) |q, m, j| more = r.judge(e, q, m, j, bounds, w) or more;
        return more;
    }
    fn judge(r: *Region, e: usize, q: Cell, m: u8, j: usize, bounds: *const Bounds, w: *Need) bool {
        var more = false;
        {
            const v = bounds[r.prog[e].len - 1][j];
            var pos: u8 = m & @as(u8, @bitCast(v[0] > s(0)));
            var non: u8 = m & @as(u8, @bitCast(v[1] <= s(0)));
            const sh: u6 = @intCast(q.b * 8);
            if (e == 0) {
                non &= ~@as(u8, @truncate(r.ex[q.z][q.x] >> sh));
                if (r.forced) {
                    const f = ~@as(u8, @truncate(r.force[q.z][q.x] >> sh));
                    pos &= f;
                    non &= f;
                }
            }
            r.yes[e][q.z][q.x] |= @as(u64, pos) << sh;
            r.open[e][q.z][q.x] &= ~(@as(u64, pos | non) << sh);
            const rest = m & ~pos & ~non;
            if (rest == 0) return false;
            const ok = q.need(r.prog[e], bounds, j, r.prog[e].len - 1, rest, w, true);
            r.fin[e][q.z][q.x] |= @as(u64, ok) << sh;
            if (ok != rest) more = true;
        }
        return more;
    }
    pub fn density(r: *Region, cx: i32, cz: i32) void {
        r.cx = cx;
        r.cz = cz;
        r.tunnelsOk = false;
        if (r.rough) |c| {
            for (0..N) |z| for (0..N) |x| {
                r.wet[z][x] = .init(r.a, &r.st, cx + @as(i32, @intCast(x)), cz + @as(i32, @intCast(z)));
            };
            return c.density(r);
        }
        const nf = r.p.fields.len;
        const ne = r.p.ex.len;
        r.forced = r.beard != null and r.beard.?.any();
        if (r.forced) r.beard.?.cells(r.a.g.minY, cx, cz, r.force);
        for (0..nf) |k| @memset(std.mem.asBytes(&r.have[k]), 0);
        // sicher leerer Himmel: Schranken des ersten Feldes
        const f0 = r.a.g.nodes.items[r.p.fields[0]].a;
        for (0..T) |tz| for (0..T) |tx| {
            r.a.begin(&r.st, cx + @as(i32, @intCast(tx)), cz + @as(i32, @intCast(tz)));
            var cm = tileMask(tx, tz);
            var neg: [16]u64 = @splat(0);
            r.st.heaven(f0, cm, &neg);
            while (cm != 0) : (cm &= cm - 1) {
                const c: usize = @ctz(cm);
                r.air[tz * 4 + c / 4][tx * 4 + c % 4] = neg[c];
            }
        };
        // Zellen, deren Ecken alle sicher negativ sind, haben überall eine Schranke unter null:
        // das Feld gilt dort als gerechnet mit dem Wert -1
        const nb: f64 = if (r.a.g.root("barrier") == 0xffff) 0 else @min(2, r.a.g.nodes.items[r.a.g.root("barrier")].hi);
        for (0..N) |z| for (0..N) |x| {
            const l = &r.wet[z][x];
            l.* = .init(r.a, &r.st, cx + @as(i32, @intCast(x)), cz + @as(i32, @intCast(z)));
            for (l.exact(r.a.g, nb), 0..) |e, j| r.ex[z * 4 + j][x * 4 ..][0..4].* = e;
        };
        for (0..ne) |e| for (0..G) |z| for (0..G) |x| {
            r.yes[e][z][x] = 0;
            r.open[e][z][x] = 0;
            r.fin[e][z][x] = 0;
        };
        for (0..G - 1) |z| for (0..G - 1) |x| {
            var a = r.air[z][x] & r.air[z][x + 1] & r.air[z + 1][x] & r.air[z + 1][x + 1];
            a &= a >> 1;
            r.open[0][z][x] = r.a.g.cells() & (~a | r.ex[z][x] | if (r.forced) r.force[z][x] else 0);
            for (1..ne) |e| r.open[e][z][x] = r.can[e] & r.a.g.cells();
        };
        const w = r.need;
        var bounds: Bounds = undefined;
        for (0..6) |turn| {
            for (0..nf) |k| @memset(std.mem.asBytes(&w[k]), 0);
            var more = false;
            for (0..ne) |e| {
                var list: [QN]Cell = undefined;
                var ms: [QN]u8 = undefined;
                var cnt: usize = 0;
                for (0..G - 1) |z| for (0..G - 1) |x| {
                    const op = r.open[e][z][x] & ~r.fin[e][z][x];
                    if (op == 0) continue;
                    for (0..6) |b| {
                        const m: u8 = @truncate(op >> @intCast(b * 8));
                        if (m == 0) continue;
                        if (turn == 0) {
                            const q = Cell{ .r = r, .x = x, .z = z, .b = b };
                            const known = for (r.prog[e]) |*i| {
                                if (i.kind == .feld and @reduce(.Or, q.eval(i.slot))) break true;
                            } else false;
                            if (!known) {
                                if (r.judge(e, q, m, b, &r.fix[e], w)) more = true;
                                continue;
                            }
                        }
                        list[cnt] = .{ .r = r, .x = x, .z = z, .b = b };
                        ms[cnt] = m;
                        cnt += 1;
                        if (cnt == QN) {
                            if (r.round(e, &list, &ms, &bounds, w)) more = true;
                            cnt = 0;
                        }
                    }
                };
                if (cnt > 0 and r.round(e, list[0..cnt], ms[0..cnt], &bounds, w)) more = true;
            }
            if (!more) break;
            for (0..T) |tz| for (0..T) |tx| {
                var begun = false;
                for (0..nf) |k| {
                    var want: ev.M = 0;
                    var cm = tileMask(tx, tz);
                    while (cm != 0) : (cm &= cm - 1) {
                        const c: usize = @ctz(cm);
                        const m = w[k][tz * 4 + c / 4][tx * 4 + c % 4] & ~r.have[k][tz * 4 + c / 4][tx * 4 + c % 4];
                        for (0..7) |b| if ((m >> @intCast(b * 8)) & 255 != 0) {
                            want |= @as(ev.M, 1) << @intCast(c * 7 + b);
                        };
                    }
                    if (want == 0) continue;
                    if (!begun) {
                        r.a.begin(&r.st, cx + @as(i32, @intCast(tx)), cz + @as(i32, @intCast(tz)));
                        begun = true;
                    }
                    const n = r.a.g.nodes.items[r.p.fields[k]].a;
                    r.st.eval(n, want);
                    while (ev.next(&want)) |i| {
                        const c = i / 7;
                        const x = tx * 4 + c % 4;
                        const z = tz * 4 + c / 4;
                        r.grid[k][z][x][i % 7 * 8 ..][0..8].* = r.st.get(n, i);
                        r.have[k][z][x] |= @as(u64, 255) << @intCast(i % 7 * 8);
                    }
                }
            };
        }
    }
    pub const Bits = [384][16]u16;
    /// Dichte der offenen Zellen, je acht Zellen dicht gepackt
    pub const Vals = struct {
        at: [4][4][48]u16, // z, x, Stufe -> Bündel*8 + Spur
        v: [96][4][8][4]V, // Bündel, z, y, x
        pub inline fn get(q: *const Vals, x: usize, i: usize, z: usize) f32 {
            const k = q.at[z >> 2][x >> 2][i >> 3];
            const v: [8]f32 = q.v[k >> 3][z & 3][i & 7][x & 3];
            return v[k & 7];
        }
        pub inline fn set(q: *Vals, x: usize, i: usize, z: usize, f: f32) void {
            const k = q.at[z >> 2][x >> 2][i >> 3];
            const v: *[8]f32 = @ptrCast(&q.v[k >> 3][z & 3][i & 7][x & 3]);
            v[k & 7] = f;
        }
    };
    const Slice = [8][4]V; // y, x
    /// Bits (Ausdruck > 0) eines Chunks; `vals` erhält die Werte aller offenen Zellen
    pub fn fill(r: *const Region, e: usize, ix: usize, iz: usize, o: *Bits, vals: ?*Vals) void {
        if (r.rough) |c| return c.fill(r.a.g, ix, iz, o);
        const ex = &r.p.ex[e];
        const N16 = @Vector(16, u16);
        var list: [768]u16 = undefined;
        var n: usize = 0;
        if (vals) |q| @memset(std.mem.asBytes(&q.at), 0); // geschlossene Zellen: beliebiger, aber gültiger Platz
        var yes: [4][4]u64 = undefined;
        for (0..4) |z| for (0..4) |x| {
            yes[z][x] = r.yes[e][iz * 4 + z][ix * 4 + x];
            var m = r.open[e][iz * 4 + z][ix * 4 + x];
            while (m != 0) : (m &= m - 1) {
                const l: u16 = @ctz(m);
                list[n] = l << 4 | @as(u16, @intCast(z * 4 + x));
                if (vals) |q| q.at[z][x][l] = @intCast(n);
                n += 1;
            }
        };
        for (0..48) |l| {
            var full: [16]u16 = undefined;
            for (0..4) |z| {
                var m: u16 = 0;
                for (0..4) |x| m |= @as(u16, @truncate(yes[z][x] >> @intCast(l) & 1)) * (@as(u16, 15) << @intCast(x * 4));
                for (0..4) |k| full[z * 4 + k] = m;
            }
            const f: N16 = full;
            for (0..8) |y| o[l * 8 + y] = f;
        }
        var tmp: [48]Slice align(64) = undefined;
        var at: usize = 0;
        while (at < n) : (at += 8) {
            const cnt = @min(8, n - at);
            var cell: [8]u16 = undefined;
            for (&cell, 0..) |*c, k| c.* = list[at + @min(k, cnt - 1)];
            // Eckwerte je Feld: y, z, x
            var edge: [MF][2][2][2]V = undefined;
            for (ex.fields) |f| {
                const k = r.p.slot[f];
                // je Zelle liegen unten und oben nebeneinander: paarweise laden und umsortieren
                inline for (0..2) |dz| inline for (0..2) |dx| {
                    var p: [8]@Vector(2, f32) = undefined;
                    inline for (0..8) |l| {
                        const c = cell[l];
                        p[l] = r.grid[k][iz * 4 + (c >> 2 & 3) + dz][ix * 4 + (c & 3) + dx][c >> 4 ..][0..2].*;
                    }
                    const F4 = @Vector(4, f32);
                    var h: [4]F4 = undefined;
                    inline for (0..4) |j| h[j] = @shuffle(f32, p[j], p[j + 4], [4]i32{ 0, 1, -1, -2 });
                    const u: V = @shuffle(f32, h[0], h[1], [8]i32{ 0, -1, 1, -2, 2, -3, 3, -4 });
                    const w: V = @shuffle(f32, h[2], h[3], [8]i32{ 0, -1, 1, -2, 2, -3, 3, -4 });
                    // u = a0 b0 a1 b1 | a4 b4 a5 b5 (unten je Zelle a, dann oben), w ebenso für 2 und 3
                    edge[k][0][dz][dx] = @shuffle(f32, u, w, [8]i32{ 0, 1, -1, -2, 4, 5, -5, -6 });
                    edge[k][1][dz][dx] = @shuffle(f32, u, w, [8]i32{ 2, 3, -3, -4, 6, 7, -7, -8 });
                };
            }
            for (0..4) |z| {
                for (ex.list, 0..) |nn, i| {
                    const nd = &r.a.g.nodes.items[nn];
                    const d = &tmp[ex.out[i]];
                    const in = &ex.in[i];
                    switch (nd.op) {
                        .konst => if (z == 0) for (d) |*q| {
                            q.* = @splat(s(nd.f[0]));
                        },
                        .grad => if (z == 0) for (d, 0..) |*q, y| {
                            var v: [8]f32 = undefined;
                            for (&v, cell) |*f, c| f.* = nd.gradAt(r.a.g.minY + @as(i32, @intCast((c >> 4) * 8 + y)));
                            q.* = @splat(v);
                        },
                        .interp => {
                            const p = &edge[r.p.slot[nn]];
                            const az = s(@as(f32, @floatFromInt(z)) * 0.25);
                            var q: [2][2]V = undefined;
                            inline for (0..2) |dy| inline for (0..2) |dx| {
                                q[dy][dx] = p[dy][0][dx] + az * (p[dy][1][dx] - p[dy][0][dx]);
                            };
                            inline for (0..4) |x| {
                                const ax = s(@as(f32, @floatFromInt(x)) * 0.25);
                                const u = q[0][0] + ax * (q[0][1] - q[0][0]);
                                const v = q[1][0] + ax * (q[1][1] - q[1][0]);
                                const st = (v - u) * s(0.125);
                                var c = u;
                                for (0..8) |y| {
                                    d[y][x] = c;
                                    c += st;
                                }
                            }
                        },
                        .add, .sub, .mul, .div, .min, .max => {
                            const u = &tmp[in[0]];
                            const v = &tmp[in[1]];
                            switch (nd.op) {
                                inline .add, .sub, .mul, .div, .min, .max => |op| for (0..8) |y| for (0..4) |x| {
                                    d[y][x] = ev.two(op, u[y][x], v[y][x]);
                                },
                                else => unreachable,
                            }
                        },
                        .range => {
                            const u = &tmp[in[0]];
                            const v = &tmp[in[1]];
                            const w = &tmp[in[2]];
                            for (0..8) |y| for (0..4) |x| {
                                d[y][x] = @select(f32, ev.inRange(u[y][x], nd), v[y][x], w[y][x]);
                            };
                        },
                        .lerp, .lerp_cf => unreachable, // beim Planen abgelehnt
                        inline .abs, .square, .cube, .leaky, .squeeze, .clamp, .cadd, .cmul, .cmin, .cmax, .neg, .csub, .cdiv => |op| {
                            const u = &tmp[in[0]];
                            for (0..8) |y| for (0..4) |x| {
                                d[y][x] = ev.un1(op, nd, u[y][x]);
                            };
                        },
                        else => unreachable,
                    }
                }
                const res = &tmp[ex.out[ex.list.len - 1]];
                if (vals) |q| q.v[at >> 3][z] = res.*;
                for (0..8) |y| {
                    var m: [4]u8 = undefined;
                    inline for (0..4) |x| m[x] = @bitCast(res[y][x] > s(0));
                    const u: u32 = @bitCast(m);
                    if (u == 0) continue;
                    for (cell[0..cnt], 0..) |c, l| {
                        const b = u >> @intCast(l) & 0x01010101;
                        const nib: u16 = @truncate((b *% 0x01020408) >> 24 & 15);
                        o[(c >> 4) * 8 + y][(c >> 2 & 3) * 4 + z] |= nib << @intCast((c & 3) * 4);
                    }
                }
            }
        }
    }
    /// Höchste Schicht, in der ein Ausdruck positiv sein kann; -1000 wenn nirgends
    pub fn top(r: *const Region, e: usize, ix: usize, iz: usize) i32 {
        if (r.rough) |c| return c.tops[iz][ix];
        var m: u64 = 0;
        for (0..4) |z| for (0..4) |x| {
            m |= r.yes[e][iz * 4 + z][ix * 4 + x] | r.open[e][iz * 4 + z][ix * 4 + x];
        };
        if (m == 0) return -1000;
        return r.a.g.minY + (64 - @as(i32, @clz(m))) * 8 - 1;
    }
    /// Ein Ausdruck über Feldern an einem Block (y ab Weltboden)
    pub fn value(r: *const Region, n: u16, x: usize, y: usize, z: usize) f32 {
        const nd = &r.a.g.nodes.items[n];
        switch (nd.op) {
            .konst => return nd.f[0],
            .grad => return nd.gradAt(r.a.g.minY + @as(i32, @intCast(y))),
            .interp => {
                const k = r.p.slot[n];
                const f = struct {
                    fn f(a: f32, b: f32, t: f32) f32 {
                        return a + t * (b - a);
                    }
                }.f;
                var q: [2]f32 = undefined;
                for (&q, 0..) |*o, t| {
                    const g = &r.grid[k];
                    const i = y / 8 + t;
                    const az = @as(f32, @floatFromInt(z % 4)) * 0.25;
                    const u = f(g[z / 4][x / 4][i], g[z / 4 + 1][x / 4][i], az);
                    const v = f(g[z / 4][x / 4 + 1][i], g[z / 4 + 1][x / 4 + 1][i], az);
                    o.* = f(u, v, @as(f32, @floatFromInt(x % 4)) * 0.25);
                }
                const st = (q[1] - q[0]) * 0.125;
                var v = q[0];
                for (0..y % 8) |_| v += st;
                return v;
            },
            .range => {
                const a = r.value(nd.a, x, y, z);
                return r.value(if (a >= nd.f[0] and a < nd.f[1]) nd.b else nd.c, x, y, z);
            },
            .add, .sub, .mul, .div, .min, .max => return ev.two(nd.op, s(r.value(nd.a, x, y, z)), s(r.value(nd.b, x, y, z)))[0],
            else => return ev.un(nd, s(r.value(nd.a, x, y, z)))[0],
        }
    }
};
