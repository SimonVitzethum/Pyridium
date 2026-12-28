//! Baustoffregeln: je Biommenge vereinfacht, dann für 16 Spalten auf einmal ausgewertet
const std = @import("std");
const gr = @import("graph.zig");
const ev = @import("eval.zig");
const w = @import("world.zig");
const aq = @import("aquifer.zig");
const sx = @import("simplex.zig");
const Row = aq.Row;
const S = @Vector(16, i16);
const D = @Vector(8, f64);
const Tree = struct { t: enum { block, seq, cond, bands, vein }, id: u16 = 0, c: u16 = 0, kid: ?*const Tree = null, kids: []const *const Tree = &.{} };
const Know = struct { bio: u128, above: ?bool = null, floor: ?bool = null, ceil: ?bool = null, y: ?i32 = null };
/// Fertige Regeln für eine Menge von Biomen
const Set = struct {
    row: [384]?*const Tree, // von der Oberfläche unabhängig, je Schicht
    pre: [384]?*const Tree, // davon der Teil, der vor der Oberfläche kommt
    surf: ?*const Tree,
    all: bool, // Oberflächenregeln gelten auch in der Tiefe
    deep: u128, // Biome, deren Regeln jeden Block brauchen
    depth: [8][3]i32, // Tiefenbedingungen am Boden: Versatz, Oberflächentiefe, zweite Spanne
    nd: usize,
};
pub const Sys = struct {
    g: *const gr.Graph,
    veins: std.AutoHashMapUnmanaged(u16, u8), // Regel -> Ausdruck im Plan
    eroded: i32,
    frozen: u128,
    snow: u16,
    ice: u16,
    pub fn init(al: std.mem.Allocator, g: *const gr.Graph) !Sys {
        var s = Sys{ .g = g, .veins = .empty, .eroded = -1, .frozen = 0, .snow = g.named("minecraft:snow_block"), .ice = g.named("minecraft:packed_ice") };
        var n: u8 = 1;
        for (g.rules.items, 0..) |r, i| if (r.t == .vein) {
            try s.veins.put(al, @intCast(i), n);
            n += 1;
        };
        for (g.biomes.items, 0..) |b, i| {
            if (std.mem.eql(u8, b.name, "minecraft:eroded_badlands")) s.eroded = @intCast(i);
            if (std.mem.eql(u8, b.name, "minecraft:frozen_ocean") or std.mem.eql(u8, b.name, "minecraft:deep_frozen_ocean")) s.frozen |= @as(u128, 1) << @intCast(i);
        }
        return s;
    }
};
pub const Surf = struct {
    sys: *const Sys,
    g: *const gr.Graph,
    al: std.mem.Allocator,
    arena: std.heap.ArenaAllocator, // vereinfachte Regeln
    steps: [385]bool = @splat(false), // Schichten, an denen sich Regeln ändern können
    sets: std.AutoHashMapUnmanaged(u128, *Set) = .empty,
    // je Chunk
    cx: i32 = 0,
    cz: i32 = 0,
    a: *w.Area = undefined,
    reg: *const w.Region = undefined,
    ix: usize = 0,
    iz: usize = 0,
    vein: []w.Region.Bits,
    high: i32 = 0, // höchste Säule oder höchster Eisberg
    veinTop: [4]i32 = @splat(-1),
    b: *aq.Blocks = undefined,
    h: [16][16]i16 = undefined, // höchster nicht leerer Block + 1, z x
    lay: [96]u8 = undefined, // Biom einer Viertelschicht, 255 gemischt
    near: [3][3]*w.Col = undefined,
    fid: [96][6][6][3]f64 = undefined,
    fidOk: [96]bool = undefined,
    memo: [][16]u16, // Rauschbedingungen je Zeile
    memoOk: []u16,
    noise: [][16][16]f32,
    noiseOk: []bool,
    layU: u16 = 0xffff,
    layY: i32 = 0,
    layN: [16][16]f32 = undefined,
    lines: [6][16][16]f32 = undefined, // Rauschen der Eisberge und Säulen
    lineOk: [6]bool = undefined,
    // je Zeile
    z: usize = 0,
    y: i32 = 0,
    above: S = undefined,
    water: S = undefined,
    depth: S = undefined,
    minS: S = undefined,
    sec: [16]f32 = undefined,
    secOk: bool = false,
    bio: [16]u8 = undefined,
    bioOk: u8 = 0, // 0 fehlt, 1 einheitlich, 2 gemischt
    out: Row = undefined,
    dep: [16][16]i16 = undefined,
    ms: [16][16]i16 = undefined, // unterste Schicht der Oberflächenregeln
    set: *const Set = undefined,
    lone: bool = false, // einzelner Block, darunter gilt als offen
    far: i32 = 0, // Fernsicht: Abstand der Spalten in Blöcken, sonst 0
    ys: S = undefined, // Höhe je Spalte in der Fernsicht
    one: [128]?*const Tree = @splat(null), // Oberflächenregeln je Biom
    oneOk: u128 = 0,

    pub fn init(al: std.mem.Allocator, sys: *const Sys) !*Surf {
        const q = try al.create(Surf);
        const g = sys.g;
        q.* = .{ .sys = sys, .g = g, .al = al, .arena = .init(@import("vault.zig").empty), .vein = try al.alloc(w.Region.Bits, sys.veins.count() + 1), .memo = try al.alloc([16]u16, g.conds.items.len), .memoOk = try al.alloc(u16, g.conds.items.len), .noise = try al.alloc([16][16]f32, g.uses.items.len), .noiseOk = try al.alloc(bool, g.uses.items.len) };
        q.steps[0] = true;
        for (g.conds.items) |c| switch (c.t) {
            .y => q.step(c.a),
            .vg => {
                q.step(c.a + 1);
                q.step(c.b);
            },
            else => {},
        };
        return q;
    }
    fn step(q: *Surf, y: i32) void {
        if (y >= q.g.minY and y < q.g.minY + 384) q.steps[@intCast(y - q.g.minY)] = true;
    }
    // --- Regeln vereinfachen ---
    fn known(q: *Surf, id: u16, k: Know) ?bool {
        const c = &q.g.conds.items[id];
        return switch (c.t) {
            .not => if (q.known(c.kid, k)) |v| !v else null,
            .bio => if (c.set & k.bio == 0) false else if (k.bio & ~c.set == 0) true else null,
            .above => k.above,
            .depth => if (c.d != 0) k.ceil else k.floor,
            .y => if (k.y != null and c.b == 0 and c.c == 0) k.y.? >= c.a else null,
            .vg => if (k.y) |y| (if (y <= c.a) true else if (y >= c.b) false else null) else null,
            else => null,
        };
    }
    fn make(q: *Surf, id: u16, k: Know) !?*const Tree {
        const r = &q.g.rules.items[id];
        const t = try q.arena.allocator().create(Tree);
        switch (r.t) {
            .block => t.* = .{ .t = .block, .id = r.id },
            .bands => t.* = .{ .t = .bands },
            .vein => t.* = .{ .t = .vein, .id = id, .c = q.sys.veins.get(id).? },
            .cond => {
                const v = q.known(r.cond, k);
                if (v == false) return null;
                const kid = try q.make(r.kid, k) orelse return null;
                if (v == true) return kid;
                t.* = .{ .t = .cond, .c = r.cond, .kid = kid };
            },
            .seq => {
                var l: std.ArrayList(*const Tree) = .empty;
                for (r.kids) |c| if (try q.make(c, k)) |x| {
                    try l.append(q.arena.allocator(), x);
                    if (x.t == .block or x.t == .bands) break;
                };
                return try q.seq(l.items);
            },
        }
        return t;
    }
    fn seq(q: *Surf, l: []const *const Tree) !?*const Tree {
        if (l.len == 0) return null;
        if (l.len == 1) return l[0];
        const t = try q.arena.allocator().create(Tree);
        t.* = .{ .t = .seq, .kids = l };
        return t;
    }
    fn plainCond(q: *Surf, id: u16) bool {
        const c = &q.g.conds.items[id];
        return switch (c.t) {
            .not => q.plainCond(c.kid),
            .bio, .vg, .noise => true,
            .y => c.b == 0 and c.c == 0,
            else => false,
        };
    }
    fn plain(q: *Surf, id: u16) bool {
        const r = &q.g.rules.items[id];
        return switch (r.t) {
            .block, .vein => true,
            .bands => false,
            .cond => q.plainCond(r.cond) and q.plain(r.kid),
            .seq => for (r.kids) |k| {
                if (!q.plain(k)) break false;
            } else true,
        };
    }
    fn depths(q: *Surf, s: *Set, t: *const Tree) !void {
        switch (t.t) {
            .seq => for (t.kids) |k| try q.depths(s, k),
            .cond => {
                var c = &q.g.conds.items[t.c];
                while (c.t == .not) c = &q.g.conds.items[c.kid];
                if (c.t == .depth and c.d == 0) {
                    const v = [3]i32{ c.a, c.b, c.c };
                    for (s.depth[0..s.nd]) |o| {
                        if (std.mem.eql(i32, &o, &v)) break;
                    } else {
                        if (s.nd == 8) return error.ZuVieleTiefen;
                        s.depth[s.nd] = v;
                        s.nd += 1;
                    }
                }
                try q.depths(s, t.kid.?);
            },
            else => {},
        }
    }
    fn get(q: *Surf, bio: u128) *Set {
        if (q.sets.get(bio)) |s| return s;
        // der Vorrat bleibt klein, auch in sehr großen Welten
        if (q.sets.count() >= 512) {
            q.sets.clearRetainingCapacity();
            _ = q.arena.reset(.retain_capacity);
        }
        const s = q.build(bio) catch @panic("Regeln");
        q.sets.put(q.al, bio, s) catch @panic("Regeln");
        return s;
    }
    fn build(q: *Surf, bio: u128) !*Set {
        const s = try q.arena.allocator().create(Set);
        s.* = .{ .row = undefined, .pre = undefined, .surf = null, .all = false, .deep = 0, .depth = undefined, .nd = 0 };
        const only = [1]u16{q.g.rule};
        const root = &q.g.rules.items[q.g.rule];
        const kids: []const u16 = if (root.t == .seq) root.kids else &only;
        // erste und letzte Regel, die von der Oberfläche abhängt
        var ka = kids.len;
        var kb: usize = 0;
        for (kids, 0..) |k, i| if (!q.plain(k)) {
            ka = @min(ka, i);
            kb = i + 1;
        };
        const mark = struct {
            fn list(p: *Surf, l: []const u16, k: Know) !?*const Tree {
                var o: std.ArrayList(*const Tree) = .empty;
                for (l) |r| if (try p.make(r, k)) |x| {
                    try o.append(p.arena.allocator(), x);
                    if (x.t == .block or x.t == .bands) break;
                };
                return p.seq(o.items);
            }
        }.list;
        if (ka < kb) {
            s.surf = try mark(q, kids[ka..kb], .{ .bio = bio, .above = true });
            if (try mark(q, kids[ka..kb], .{ .bio = bio, .above = false }) != null) {
                s.all = true;
                s.surf = try mark(q, kids[ka..kb], .{ .bio = bio });
            }
            var b = bio;
            while (b != 0) : (b &= b - 1) {
                const m = b & (~b +% 1);
                if (try mark(q, kids[ka..kb], .{ .bio = m, .floor = false }) != null) s.deep |= m;
            }
            if (s.surf) |t| try q.depths(s, t);
        }
        for (0..384) |i| {
            if (!q.steps[i]) {
                s.pre[i] = s.pre[i - 1];
                s.row[i] = s.row[i - 1];
                continue;
            }
            const k = Know{ .bio = bio, .y = q.g.minY + @as(i32, @intCast(i)) };
            s.pre[i] = try mark(q, kids[0..@min(ka, kids.len)], k);
            s.row[i] = s.pre[i];
            if (kb > ka and kb < kids.len) {
                if (s.pre[i] != null and (s.pre[i].?.t == .block)) continue;
                const post = try mark(q, kids[kb..], k);
                if (post) |p| s.row[i] = if (s.pre[i]) |e| try q.seq(try q.arena.allocator().dupe(*const Tree, &.{ e, p })) else p;
            }
        }
        return s;
    }
    // --- Auswertung ---
    fn vec(v: anytype) S {
        return @splat(@intCast(v));
    }
    fn noiseRow(q: *Surf, u: u16, z: usize) *const [16]f32 {
        if (!q.noiseOk[u]) {
            q.noiseOk[u] = true;
            if (q.far != 0) ev.noiseGrid(&q.g.uses.items[u], @divExact(q.cx * 16, q.far), 0, @divExact(q.cz * 16, q.far), @floatFromInt(q.far), &q.noise[u]) else ev.noiseGrid(&q.g.uses.items[u], q.cx * 16, 0, q.cz * 16, 1, &q.noise[u]);
        }
        return &q.noise[u][z];
    }
    /// Schicht eines räumlichen Rauschens; bleibt stehen, solange y gleich ist
    fn layer(q: *Surf, u: u16) *const [16]f32 {
        if (q.layU != u or q.layY != q.y) {
            q.layU = u;
            q.layY = q.y;
            if (q.far != 0) ev.noiseGrid(&q.g.uses.items[u], @divExact(q.cx * 16, q.far), @divFloor(q.y, q.far), @divExact(q.cz * 16, q.far), @floatFromInt(q.far), &q.layN) else ev.noiseGrid(&q.g.uses.items[u], q.cx * 16, q.y, q.cz * 16, 1, &q.layN);
        }
        return &q.layN[q.z];
    }
    /// Höhe je Spalte
    inline fn yl(q: *const Surf) S {
        return if (q.far != 0) q.ys else vec(q.y);
    }
    fn test1(q: *Surf, id: u16, want: u16) u16 {
        const c = &q.g.conds.items[id];
        switch (c.t) {
            .not => return ~q.test1(c.kid, want),
            .bio => {
                if (q.bioOk == 0) q.biomeRow();
                if (q.bioOk == 1) return if (c.set >> @intCast(q.bio[0]) & 1 != 0) 0xffff else 0;
                var m: u16 = 0;
                for (q.bio, 0..) |b, x| m |= @as(u16, @truncate(c.set >> @intCast(b) & 1)) << @intCast(x);
                return m;
            },
            .noise => {
                if (c.a != 0) {
                    var m: u16 = 0;
                    for (q.layer(c.kid), 0..) |f, x| {
                        const v: f64 = f;
                        if (v >= c.lo and v <= c.hi) m |= @as(u16, 1) << @intCast(x);
                    }
                    return m;
                }
                const bit = @as(u16, 1) << @intCast(q.z);
                if (q.memoOk[id] & bit == 0) {
                    q.memoOk[id] |= bit;
                    var m: u16 = 0;
                    for (q.noiseRow(c.kid, q.z), 0..) |f, x| {
                        const v: f64 = f;
                        if (v >= c.lo and v <= c.hi) m |= @as(u16, 1) << @intCast(x);
                    }
                    q.memo[id][q.z] = m;
                }
                return q.memo[id][q.z];
            },
            .vg => {
                if (q.far != 0) return @bitCast(q.ys < vec(@divFloor(c.a + c.b, 2)));
                if (q.y <= c.a) return 0xffff;
                if (q.y >= c.b) return 0;
                const t = @as(f64, @floatFromInt(q.y - c.a)) / @as(f64, @floatFromInt(c.b - c.a));
                const p = 1.0 + t * (0.0 - 1.0);
                return w.randRow(q.g.rands.items[c.kid], q.cx * 16, q.y, q.cz * 16 + @as(i32, @intCast(q.z)), p);
            },
            .water => {
                const l = q.yl() + if (c.c != 0) q.above else vec(0);
                const r = q.water +% vec(c.a) +% q.depth * vec(c.b);
                return @as(u16, @bitCast(q.water == vec(-32768))) | @as(u16, @bitCast(l >= r));
            },
            .y => {
                const l = q.yl() + if (c.c != 0) q.above else vec(0);
                return @bitCast(l >= vec(c.a) + q.depth * vec(c.b));
            },
            .depth => {
                var lim = vec(1 + c.a);
                if (c.b != 0) lim += q.depth;
                if (c.c != 0) lim += q.second(c.c);
                if (c.d == 0) return @bitCast(q.above <= lim);
                if (q.far != 0) return 0;
                if (q.lone) return @bitCast(vec(1) <= lim);
                // Abstand bis zum nächsten nicht festen Block darunter
                const ls: [16]i16 = lim;
                var most: i32 = 0;
                for (ls) |v| most = @max(most, v);
                var m: u16 = 0;
                var k: i32 = 1;
                while (k <= most and m & want != want) : (k += 1) {
                    const i = q.y - k - q.g.minY;
                    if (i < 0) break; // der Boden der Welt ist keine Decke
                    const open = ~solid(q.b[@intCast(i)][q.z], q.g);
                    m |= open & @as(u16, @bitCast(lim >= vec(k)));
                }
                return m;
            },
            .hole => return @bitCast(q.depth <= vec(0)),
            .steep => {
                const p: S = q.h[@min(q.z + 1, 15)];
                const n: S = q.h[@max(q.z, 1) - 1];
                const r: S = q.h[q.z];
                const e = @shuffle(i16, r, undefined, [16]i32{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15 });
                const f = @shuffle(i16, r, undefined, [16]i32{ 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14 });
                const lim = vec(4 * @max(q.far, 1));
                return @as(u16, @bitCast(f - e >= lim)) | @as(u16, @bitCast(p - n >= lim));
            },
            .above => return if (q.far != 0) 0xffff else @bitCast(vec(q.y) >= q.minS),
            .temp => {
                if (q.bioOk == 0) q.biomeRow();
                var m: u16 = 0;
                const ys: [16]i16 = q.yl();
                const st = @max(q.far, 1);
                for (q.bio, ys, 0..) |b, y, x| if (want >> @intCast(x) & 1 != 0 and sx.freezing(&q.g.biomes.items[b], q.cx * 16 + @as(i32, @intCast(x)) * st, y, q.cz * 16 + @as(i32, @intCast(q.z)) * st, q.g.sea)) {
                    m |= @as(u16, 1) << @intCast(x);
                };
                return m;
            },
        }
    }
    fn second(q: *Surf, range: i32) S {
        const v = q.noiseRow(q.g.noises.get("minecraft:surface_secondary").?, q.z);
        var o: [16]i16 = undefined;
        for (&o, v) |*r, f| r.* = @intFromFloat((@as(f64, f) + 1.0) / 2.0 * @as(f64, @floatFromInt(range)));
        return o;
    }
    /// Zerlegt eine Regel für eine ganze Schicht in die Teile, die dort noch zählen; false: zu viele
    fn flat(q: *Surf, t: *const Tree, i: usize, l: *[12]*const Tree, n: *usize) bool {
        if (n.* > 0 and l[n.* - 1].t == .block) return true; // dahinter kommt nichts mehr an
        switch (t.t) {
            .seq => {
                for (t.kids) |k| if (!q.flat(k, i, l, n)) return false;
                return true;
            },
            .cond => {
                var c = &q.g.conds.items[t.c];
                var no = false;
                while (c.t == .not) {
                    no = !no;
                    c = &q.g.conds.items[c.kid];
                }
                const sure: ?bool = switch (c.t) {
                    .bio => blk: {
                        if (q.bioOk == 0) q.biomeRow();
                        break :blk if (q.bioOk == 1) c.set >> @intCast(q.bio[0]) & 1 != 0 else null;
                    },
                    .vg => if (q.y <= c.a) true else if (q.y >= c.b) false else null,
                    else => null,
                };
                if (sure) |v| return v == no or q.flat(t.kid.?, i, l, n);
            },
            .vein => {
                if (q.y > q.veinTop[t.c]) return true;
                const some: @Vector(16, u16) = q.vein[t.c][i];
                if (@reduce(.Or, some) == 0) return true;
            },
            else => {},
        }
        if (n.* == l.len) return false;
        l[n.*] = t;
        n.* += 1;
        return true;
    }
    fn run(q: *Surf, t: *const Tree, want: u16) u16 {
        switch (t.t) {
            .block => {
                q.out = aq.pick(want, @splat(t.id), q.out);
                return want;
            },
            .cond => {
                const m = want & q.test1(t.c, want);
                return if (m == 0) 0 else q.run(t.kid.?, m);
            },
            .seq => {
                var m = want;
                for (t.kids) |k| {
                    m &= ~q.run(k, m);
                    if (m == 0) break;
                }
                return want & ~m;
            },
            .bands => {
                const v = q.noiseRow(q.g.noises.get("minecraft:clay_bands_offset").?, q.z);
                var o: [16]u16 = q.out;
                const ys: [16]i16 = q.yl();
                for (0..16) |x| if (want >> @intCast(x) & 1 != 0) {
                    const off: i32 = @intFromFloat(@floor(v[x] * 4.0 + 0.5));
                    o[x] = q.g.bands[@intCast(@mod(ys[x] + off + 192, 192))];
                };
                q.out = o;
                return want;
            },
            .vein => {
                const e = t.c;
                const i: usize = @intCast(q.y - q.g.minY);
                if (q.y > q.veinTop[e]) return 0;
                var m = want & q.vein[e][i][q.z];
                if (m == 0) return 0;
                const r = &q.g.rules.items[t.id];
                var o: [16]u16 = q.out;
                var hit: u16 = 0;
                while (m != 0) : (m &= m - 1) {
                    const x: usize = @ctz(m);
                    const p = [3]i32{ q.cx * 16 + @as(i32, @intCast(x)), q.y, q.cz * 16 + @as(i32, @intCast(q.z)) };
                    var rn = w.Xoro.at(q.g.rand("minecraft:ore"), p[0], p[1], p[2]);
                    if (rn.float() > q.reg.value(r.n[0], q.ix * 16 + x, i, q.iz * 16 + q.z)) continue;
                    hit |= @as(u16, 1) << @intCast(x);
                    o[x] = if (rn.float() < q.reg.value(r.n[1], q.ix * 16 + x, i, q.iz * 16 + q.z) and q.a.single(r.n[2], p) < 0)
                        (if (rn.float() < r.chance) r.b[1] else r.b[0])
                    else
                        r.b[2];
                }
                q.out = o;
                return hit;
            },
        }
    }
    // --- Biome je Block ---
    fn corner(q: *const Surf, l: usize, z: usize, x: usize) u8 {
        const zz = z + 3;
        const xx = x + 3;
        return q.near[zz >> 2][xx >> 2].biome[l][(zz & 3) * 4 + (xx & 3)];
    }
    fn fiddle(q: *Surf, l: usize) *const [6][6][3]f64 {
        if (!q.fidOk[l]) {
            q.fidOk[l] = true;
            const py = @divFloor(q.g.minY, 4) + @as(i32, @intCast(l));
            for (0..6) |z| for (0..6) |x| {
                q.fid[l][z][x] = fidd(q.g.zoom, q.cx * 4 + @as(i32, @intCast(x)) - 1, py, q.cz * 4 + @as(i32, @intCast(z)) - 1);
            };
        }
        return &q.fid[l];
    }
    fn biomeRow(q: *Surf) void {
        const ay = q.y - 2 - q.g.minY;
        const l0: usize = @intCast(std.math.clamp(ay >> 2, 0, 95));
        const l1: usize = @intCast(std.math.clamp((ay >> 2) + 1, 0, 95));
        if (q.lay[l0] != 255 and q.lay[l0] == q.lay[l1]) {
            q.bio = @splat(q.lay[l0]);
            q.bioOk = 1;
            return;
        }
        const F = @Vector(4, f64);
        const fy = @as(f64, @floatFromInt(ay & 3)) / 4.0;
        const az = @as(i32, @intCast(q.z)) - 2;
        const fz = @as(f64, @floatFromInt(az & 3)) / 4.0;
        const pz: usize = @intCast((az >> 2) + 1);
        // Ecken: Zellen mit lauter gleichen brauchen keinen Abstand
        var cs: [4][6]u8 = undefined;
        for (0..6) |x| {
            cs[0][x] = q.corner(l0, pz, x);
            cs[1][x] = q.corner(l0, pz + 1, x);
            cs[2][x] = q.corner(l1, pz, x);
            cs[3][x] = q.corner(l1, pz + 1, x);
        }
        // außerhalb der Welt gilt die Randschicht, das Verschieben rechnet aber mit der echten Lage
        const low = if (ay < 0) q.under() else null;
        var f: [2]*const [6][6][3]f64 = undefined;
        var have = false;
        var res: [20]u8 = undefined;
        for (0..5) |p| {
            const v = cs[0][p];
            if (v == cs[0][p + 1] and v == cs[1][p] and v == cs[1][p + 1] and v == cs[2][p] and v == cs[2][p + 1] and v == cs[3][p] and v == cs[3][p + 1]) {
                res[p * 4 ..][0..4].* = @splat(v);
                continue;
            }
            if (!have) {
                have = true;
                f = .{ if (low) |*e| e else q.fiddle(l0), q.fiddle(l1) };
            }
            var best: F = @splat(std.math.inf(f64));
            var who: F = @splat(0);
            inline for (0..2) |xi| inline for (0..2) |yi| inline for (0..2) |zi| {
                const c = &f[yi][pz + zi][p + xi];
                const dx = F{ 0, 0.25, 0.5, 0.75 } - @as(F, @splat(xi)) + @as(F, @splat(c[0]));
                const dy = fy - @as(f64, yi) + c[1];
                const dz = fz - @as(f64, zi) + c[2];
                const d = @as(F, @splat(dz * dz + dy * dy)) + dx * dx;
                const m = best > d;
                best = @select(f64, m, d, best);
                who = @select(f64, m, @as(F, @splat(@floatFromInt(cs[yi * 2 + zi][p + xi]))), who);
            };
            const wo: [4]f64 = who;
            for (0..4) |k| res[p * 4 + k] = @intFromFloat(wo[k]);
        }
        q.bio = res[2..18].*;
        q.bioOk = 2;
    }
    fn under(q: *const Surf) [6][6][3]f64 {
        var o: [6][6][3]f64 = undefined;
        for (0..6) |z| for (0..6) |x| {
            o[z][x] = fidd(q.g.zoom, q.cx * 4 + @as(i32, @intCast(x)) - 1, @divFloor(q.g.minY, 4) - 1, q.cz * 4 + @as(i32, @intCast(z)) - 1);
        };
        return o;
    }
    /// Baustoffe eines Chunks; `top` ist die höchste Schicht, in der etwas liegen kann
    pub fn chunk(q: *Surf, reg: *const w.Region, st: *ev.State, ix: usize, iz: usize, b: *aq.Blocks, top0: i32) void {
        const g = q.g;
        const a = reg.a;
        q.reg = reg;
        q.a = a;
        q.ix = ix;
        q.iz = iz;
        q.cx = reg.cx + @as(i32, @intCast(ix));
        q.cz = reg.cz + @as(i32, @intCast(iz));
        q.b = b;
        @memset(q.memoOk, 0);
        @memset(q.noiseOk, false);
        q.layU = 0xffff;
        q.lineOk = @splat(false);
        @memset(&q.fidOk, false);
        var bio: u128 = 0;
        for (0..3) |z| for (0..3) |x| {
            q.near[z][x] = a.biomes(st, q.cx + @as(i32, @intCast(x)) - 1, q.cz + @as(i32, @intCast(z)) - 1);
        };
        for (0..96) |l| {
            const m = q.near[1][1].lay[l];
            var same = m != 255;
            for (q.near) |r| for (r) |c| {
                same = same and c.lay[l] == m;
            };
            if (!same) {
                same = true;
                const f = q.corner(l, 0, 0);
                for (0..6) |z| for (0..6) |x| {
                    const v = q.corner(l, z, x);
                    same = same and v == f;
                    bio |= @as(u128, 1) << @intCast(v);
                };
                q.lay[l] = if (same) f else 255;
            } else {
                q.lay[l] = m;
                bio |= @as(u128, 1) << @intCast(m);
            }
        }
        const set = q.get(bio);
        q.set = set;
        q.lone = false;
        // höchste nicht leere Blöcke
        var top = top0;
        for (0..16) |z| {
            var h: S = vec(g.minY);
            var left: u16 = 0xffff;
            var y = top0;
            while (left != 0 and y >= g.minY) : (y -= 1) {
                const m = left & @as(u16, @bitCast(b[@intCast(y - g.minY)][z] != @as(Row, @splat(0))));
                if (m == 0) continue;
                h = @select(i16, @as(@Vector(16, bool), @bitCast(m)), vec(y + 1), h);
                left &= ~m;
            }
            q.h[z] = h;
        }
        const su = g.noises.get("minecraft:surface").?;
        const sr = g.rand("system");
        for (0..16) |z| {
            const n = q.noiseRow(su, z);
            for (0..16) |x| {
                var rn = w.Xoro.at(sr, q.cx * 16 + @as(i32, @intCast(x)), 0, q.cz * 16 + @as(i32, @intCast(z)));
                q.dep[z][x] = @intFromFloat(@as(f64, n[x]) * 2.75 + 3.0 + rn.double() * 0.25);
            }
        }
        // Biom an der Oberfläche, nur für die zwei Sonderformen
        var special: [16][16]u8 = undefined;
        const need = bio & (q.sys.frozen | if (q.sys.eroded >= 0) @as(u128, 1) << @intCast(q.sys.eroded) else 0) != 0;
        const h0 = q.h;
        if (need) for (0..16) |z| for (0..16) |x| {
            q.y = q.h[z][x];
            q.z = z;
            q.bioOk = 0;
            q.biomeRow();
            special[z][x] = q.bio[x];
            if (q.bio[x] == q.sys.eroded) q.pillar(x, z, &top);
        };
        // Tiefe: unabhängig von der Oberfläche
        for (0..@intCast(top - g.minY + 1)) |i| {
            const t = set.row[i] orelse continue;
            q.y = g.minY + @as(i32, @intCast(i));
            q.bioOk = 0;
            // was für die ganze Schicht feststeht, gleich auflösen
            var parts: [12]*const Tree = undefined;
            var n: usize = 0;
            if (!q.flat(t, i, &parts, &n)) {
                parts[0] = t;
                n = 1;
            }
            if (n == 0) continue;
            const rock: Row = @splat(g.stone);
            if (parts[0].t == .block) {
                const to: Row = @splat(parts[0].id);
                for (&b[i]) |*v| v.* = @select(u16, v.* == rock, to, v.*);
                continue;
            }
            const last = parts[n - 1];
            const rest: ?Row = if (last.t == .block) @splat(last.id) else null;
            if (rest != null) n -= 1;
            for (0..16) |z| {
                const v = b[i][z];
                const is = v == rock;
                var m: u16 = @bitCast(is);
                if (m == 0) continue;
                q.z = z;
                if (q.bioOk != 1) q.bioOk = 0;
                q.out = if (rest) |x| @select(u16, is, x, v) else v;
                for (parts[0..n]) |p| {
                    if (p.t == .vein and q.vein[p.c][i][z] & m == 0) continue;
                    m &= ~q.run(p, m);
                    if (m == 0) break;
                }
                b[i][z] = q.out;
            }
        }
        const surf = set.surf orelse return;
        const pre = [4]f32{ q.near[1][1].corner, q.near[1][2].corner, q.near[2][1].corner, q.near[2][2].corner };
        for (0..16) |z| {
            q.z = z;
            q.depth = q.dep[z];
            q.secOk = false;
            const l = pre[0] + @as(f32, @floatFromInt(z)) * 0.0625 * (pre[2] - pre[0]);
            const r = pre[1] + @as(f32, @floatFromInt(z)) * 0.0625 * (pre[3] - pre[1]);
            var low: i32 = 32767;
            for (&q.ms[z], q.dep[z], 0..) |*o, d, x| {
                o.* = @intCast(@as(i32, @intFromFloat(@floor(l + @as(f32, @floatFromInt(x)) * 0.0625 * (r - l)))) + d - 8);
                low = @min(low, o.*);
            }
            q.minS = q.ms[z];
            if (set.all) low = g.minY;
            low = @max(low, g.minY);
            var lim = vec(-1000);
            for (set.depth[0..set.nd]) |d| {
                var v = vec(1 + d[0]);
                if (d[1] != 0) v += q.depth;
                if (d[2] != 0) v += q.second(d[2]);
                lim = @max(lim, v);
            }
            q.above = vec(0);
            q.water = vec(-32768);
            const hs: S = q.h[z];
            var y: i32 = @reduce(.Max, hs) - 1;
            while (y >= low) : (y -= 1) {
                const i: usize = @intCast(y - g.minY);
                const v = b[i][z];
                const air = v == @as(Row, @splat(0));
                const sol: @Vector(16, bool) = @bitCast(solid(v, g));
                const wet: @Vector(16, bool) = @bitCast(~(@as(u16, @bitCast(air)) | @as(u16, @bitCast(sol))));
                q.above = @select(i16, air, vec(0), @select(i16, sol, q.above + vec(1), q.above));
                q.water = @select(i16, air, vec(-32768), @select(i16, wet, @max(q.water, vec(y + 1)), q.water));
                var m: u16 = @bitCast(sol);
                if (!set.all) m &= @bitCast(vec(y) >= q.minS);
                const nearTop: u16 = @bitCast(q.above <= lim);
                if (m & ~nearTop != 0 and set.deep != 0) {
                    q.y = y;
                    q.bioOk = 0;
                    q.biomeRow();
                    var dm: u16 = 0;
                    for (q.bio, 0..) |e, x| dm |= @as(u16, @truncate(set.deep >> @intCast(e) & 1)) << @intCast(x);
                    m &= nearTop | dm;
                } else {
                    m &= nearTop;
                    q.bioOk = 0;
                }
                if (m == 0) continue;
                q.y = y;
                q.out = v;
                // was vor der Oberfläche kommt, bleibt
                if (set.pre[i]) |t| {
                    m &= ~q.run(t, m);
                    if (m == 0) continue;
                }
                if (q.run(surf, m) != 0) b[i][z] = q.out;
            }
        }
        if (need) for (0..16) |x| for (0..16) |z| if (q.sys.frozen >> @intCast(special[z][x]) & 1 != 0) {
            q.berg(special[z][x], x, z, h0[z][x], @as(i32, @intFromFloat(@floor(blk: {
                const l = pre[0] + @as(f32, @floatFromInt(z)) * 0.0625 * (pre[2] - pre[0]);
                const r = pre[1] + @as(f32, @floatFromInt(z)) * 0.0625 * (pre[3] - pre[1]);
                break :blk l + @as(f32, @floatFromInt(x)) * 0.0625 * (r - l);
            }))) + q.dep[z][x] - 8);
        };
    }
    fn single(q: *Surf, b: u8) ?*const Tree {
        const bit = @as(u128, 1) << @intCast(b);
        if (q.oneOk & bit == 0) {
            q.oneOk |= bit;
            q.one[b] = q.lonely(bit) catch @panic("Regeln");
        }
        return q.one[b];
    }
    fn lonely(q: *Surf, bio: u128) !?*const Tree {
        const only = [1]u16{q.g.rule};
        const root = &q.g.rules.items[q.g.rule];
        const kids: []const u16 = if (root.t == .seq) root.kids else &only;
        var o: std.ArrayList(*const Tree) = .empty;
        for (kids) |r| if (!q.plain(r)) if (try q.make(r, .{ .bio = bio, .above = true, .ceil = false })) |x| {
            try o.append(q.arena.allocator(), x);
            if (x.t == .block or x.t == .bands) break;
        };
        return q.seq(o.items);
    }
    /// Oberster Block von 16x16 Spalten im Abstand `far`; h ist der höchste feste Block + 1 (wird für Säulen erhöht)
    pub fn distant(q: *Surf, cx: i32, cz: i32, h: *[16][16]i16, bio: *const [16][16]u8, out: *[16][16]u16) void {
        const g = q.g;
        q.cx = cx;
        q.cz = cz;
        @memset(q.memoOk, 0);
        @memset(q.noiseOk, false);
        q.layU = 0xffff;
        q.lineOk = @splat(false);
        q.lone = false;
        const sea = vec(g.sea);
        if (q.sys.eroded >= 0) for (h, bio, 0..) |*r, br, z| {
            const e = @as(@Vector(16, u8), br) == @as(@Vector(16, u8), @splat(@intCast(q.sys.eroded)));
            if (!@reduce(.Or, e)) continue;
            for (r, br, 0..) |*v, b, x| if (b == q.sys.eroded and v.* >= g.sea) {
                const p = @min(@abs(@as(f64, q.line(3, "minecraft:badlands_surface", z, 1)[x]) * 8.25), @as(f64, q.line(4, "minecraft:badlands_pillar", z, 0.2)[x] * 15.0));
                if (p <= 0) continue;
                const f = @abs(@as(f64, q.line(5, "minecraft:badlands_pillar_roof", z, 0.75)[x]) * 1.5);
                v.* = @max(v.*, @as(i16, @intFromFloat(@floor(64.0 + @min(p * p * 2.5, @ceil(f * 50.0) + 24.0)))) + 1);
            };
        };
        q.h = h.*;
        const su = g.noises.get("minecraft:surface").?;
        for (0..16) |z| {
            q.z = z;
            const n: @Vector(16, f32) = q.noiseRow(su, z).*;
            q.depth = @intFromFloat(n * @as(@Vector(16, f32), @splat(2.75)) + @as(@Vector(16, f32), @splat(3.125)));
            const hs: S = h[z];
            q.ys = hs - vec(1);
            q.y = q.ys[0];
            q.above = vec(1);
            q.water = @select(i16, hs < sea, sea, vec(-32768));
            q.bio = bio[z];
            q.out = @splat(g.stone);
            const B = @Vector(16, u8);
            const br: B = bio[z];
            var left: u16 = 0xffff;
            while (left != 0) {
                const b = q.bio[@ctz(left)];
                const m = left & @as(u16, @bitCast(br == @as(B, @splat(b))));
                left &= ~m;
                q.bioOk = 2;
                if (q.single(b)) |t| _ = q.run(t, m);
            }
            out[z] = q.out;
        }
    }
    /// Höhe eines Eisbergs über dem Wasser, 0 wenn keiner
    pub fn distantBerg(q: *Surf, b: u8, x: usize, z: usize) i32 {
        const g = q.g;
        const p = @min(@abs(@as(f64, q.line(0, "minecraft:iceberg_surface", z, 1)[x]) * 8.25), @as(f64, q.line(1, "minecraft:iceberg_pillar", z, 1.28)[x] * 15.0));
        if (p <= 1.8) return 0;
        const f = @abs(@as(f64, q.line(2, "minecraft:iceberg_pillar_roof", z, 1.17)[x]) * 1.5);
        var top = @min(p * p * 1.2, @ceil(f * 40.0) + 14.0);
        if (sx.temperature(&g.biomes.items[b], q.cx * 16 + @as(i32, @intCast(x)) * q.far, g.sea, q.cz * 16 + @as(i32, @intCast(z)) * q.far, g.sea) > 0.1) top -= 2;
        return if (top <= 2) 0 else @intFromFloat(top);
    }
    /// Baustoff eines Blocks, der durch eine Höhle zur Oberfläche wurde
    pub fn exposed(q: *Surf, x: usize, z: usize, y: i32, wet: bool) ?u16 {
        const i: usize = @intCast(y - q.g.minY);
        const set = q.set;
        q.z = z;
        q.y = y;
        q.depth = q.dep[z];
        q.minS = q.ms[z];
        q.above = vec(1);
        q.water = vec(if (wet) y + 1 else -32768);
        q.lone = true;
        defer q.lone = false;
        q.bioOk = 0;
        const m = @as(u16, 1) << @intCast(x);
        const hit = hit: {
            if (set.pre[i]) |t| if (q.run(t, m) != 0) break :hit true;
            if (set.surf) |t| if ((set.all or y >= q.dep2(z, x)) and q.run(t, m) != 0) break :hit true;
            if (set.row[i]) |t| if (q.run(t, m) != 0) break :hit true;
            break :hit false;
        };
        const o: [16]u16 = q.out;
        return if (hit) o[x] else null;
    }
    fn dep2(q: *const Surf, z: usize, x: usize) i32 {
        return q.ms[z][x];
    }
    fn cell(q: *Surf, y: i32) *[16][16]u16 {
        return @ptrCast(&q.b[@intCast(y - q.g.minY)]);
    }
    fn line(q: *Surf, k: usize, name: []const u8, z: usize, f: f64) *const [16]f32 {
        if (!q.lineOk[k]) {
            q.lineOk[k] = true;
            const st = @max(q.far, 1);
            ev.noiseGrid(q.g.noise(name), @divExact(q.cx * 16, st), 0, @divExact(q.cz * 16, st), f * @as(f64, @floatFromInt(st)), &q.lines[k]);
        }
        return &q.lines[k][z];
    }
    fn pillar(q: *Surf, x: usize, z: usize, top: *i32) void {
        const g = q.g;
        const p = @min(@abs(@as(f64, q.line(3, "minecraft:badlands_surface", z, 1)[x]) * 8.25), @as(f64, q.line(4, "minecraft:badlands_pillar", z, 0.2)[x] * 15.0));
        if (p <= 0) return;
        const f = @abs(@as(f64, q.line(5, "minecraft:badlands_pillar_roof", z, 0.75)[x]) * 1.5);
        const y0: i32 = @intFromFloat(@floor(64.0 + @min(p * p * 2.5, @ceil(f * 50.0) + 24.0)));
        if (q.h[z][x] > y0) return;
        var y = y0;
        while (y >= g.minY) : (y -= 1) {
            const v = q.cell(y)[z][x];
            if (v == g.stone) break;
            if (v == g.water) return;
        }
        y = y0;
        if (q.cell(y)[z][x] == 0) q.h[z][x] = @intCast(y0 + 1);
        top.* = @max(top.*, y0);
        q.high = @max(q.high, y0);
        while (y >= g.minY and q.cell(y)[z][x] == 0) : (y -= 1) q.cell(y)[z][x] = g.stone;
    }
    fn berg(q: *Surf, b: u8, x: usize, z: usize, height: i32, low: i32) void {
        const g = q.g;
        const p = @min(@abs(@as(f64, q.line(0, "minecraft:iceberg_surface", z, 1)[x]) * 8.25), @as(f64, q.line(1, "minecraft:iceberg_pillar", z, 1.28)[x] * 15.0));
        if (p <= 1.8) return;
        const f = @abs(@as(f64, q.line(2, "minecraft:iceberg_pillar_roof", z, 1.17)[x]) * 1.5);
        var top = @min(p * p * 1.2, @ceil(f * 40.0) + 14.0);
        const bx = q.cx * 16 + @as(i32, @intCast(x));
        const bz = q.cz * 16 + @as(i32, @intCast(z));
        if (sx.temperature(&g.biomes.items[b], bx, g.sea, bz, g.sea) > 0.1) top -= 2;
        if (top <= 2) return;
        const sea: f64 = @floatFromInt(g.sea);
        const bot: i32 = @intFromFloat(sea - top - 7.0);
        const t: i32 = @intFromFloat(top + sea);
        q.high = @max(q.high, t + 1);
        var rn = w.Xoro.at(g.rand("system"), bx, 0, bz);
        const maxSnow = 2 + rn.int(4);
        const minSnow = g.sea + 18 + rn.int(10);
        var sd: i32 = 0;
        var y = @max(height, t + 1);
        while (y >= @max(low, g.minY)) : (y -= 1) {
            const v = &q.cell(y)[z][x];
            if ((v.* == 0 and y < t and rn.double() > 0.01) or (v.* == g.water and y > bot and y < g.sea and rn.double() > 0.15)) {
                if (sd <= maxSnow and y > minSnow) {
                    v.* = q.sys.snow;
                    sd += 1;
                } else v.* = q.sys.ice;
            }
        }
    }
};
fn solid(v: Row, g: *const gr.Graph) u16 {
    return @as(u16, @bitCast(v != @as(Row, @splat(0)))) & @as(u16, @bitCast(v != @as(Row, @splat(g.water)))) & @as(u16, @bitCast(v != @as(Row, @splat(g.lava))));
}
fn lcg(r: u64, v: u64) u64 {
    return r *% (r *% 6364136223846793005 +% 1442695040888963407) +% v;
}
pub fn fidd(seed: u64, x: i32, y: i32, z: i32) [3]f64 {
    const e = struct {
        fn f(v: i32) u64 {
            return @bitCast(@as(i64, v));
        }
        fn g(r: u64) f64 {
            const u = @as(f64, @floatFromInt((r >> 24) & 1023)) / 1024.0;
            return (u - 0.5) * 0.9;
        }
    };
    var r = lcg(lcg(lcg(seed, e.f(x)), e.f(y)), e.f(z));
    r = lcg(lcg(lcg(r, e.f(x)), e.f(y)), e.f(z));
    const a = e.g(r);
    r = lcg(r, seed);
    const b = e.g(r);
    r = lcg(r, seed);
    return .{ a, b, e.g(r) };
}
