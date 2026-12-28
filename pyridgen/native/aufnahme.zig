//! Bauwerke, die in Java nur als Code vorliegen: aufgenommene Fassungen mit je einem
//! Ergebnis für festen Grund, Luft und Flüssigkeit. Ort und Art stimmen mit Minecraft
//! überein, die Fassung wird aus dem Startwert gewählt.
const std = @import("std");
const bau = @import("bau.zig");
const dt = @import("data.zig");
const gr = @import("graph.zig");
const pv = @import("provider.zig");
const ort = @import("ort.zig");
const V = @import("view.zig").View;
const Ground = @import("grund.zig").Ground;
const Legacy = @import("simplex.zig").Legacy;
const Box = bau.Box;
const P = dt.P;
const FLAT = 90; // Bodenhöhe bei der Aufnahme
const KEEP = 0xffff;
const Type = enum { DesertPyramidStructure, IglooStructure, JungleTempleStructure, WoodlandMansionStructure, MineshaftStructure, OceanMonumentStructure, OceanRuinStructure, RuinedPortalStructure, ShipwreckStructure, StrongholdStructure, SwampHutStructure, NetherFortressStructure, NetherFossilStructure, EndCityStructure, BuriedTreasureStructure };
const Site = enum(u8) { land, buried, seabed, mountain, under, nether };
const Down = struct { at: u32, s: u16 };
const Piece = struct { x: i8, z: i8, down: []const Down, blk: []align(1) const u32 };
const Part = struct { ask: []const [2]i16, lo: i32, ch: []const Piece };
const Take = struct { box: Box, site: Site, air: bool, turn: u8 = 0, boxes: []const Box, parts: []const Part, area: Box };
const Trip = [3]u16;
pub const Kind = struct {
    t: Type,
    v: []const Take,
    tup: []const Trip,
    sea: bool = false, // Höhe vom Meeresgrund
    mesa: bool = false,
    high: ?pv.Height = null,
    ring: u128 = 0, // Biome, die um ein Monument liegen müssen
    chest: u16 = 0,
    sand: u16 = 0,
    rock: ?*const dt.Set = null,
    pub fn start(k: *const Kind, al: std.mem.Allocator, q: *ort.World, gd: *Ground, o: *ort.Start) bool {
        const g = q.g;
        const x0 = o.x * 16;
        const z0 = o.z * 16;
        const S = struct {
            fn ok(s: *const ort.Struct, e: *Ground, x: i32, y: i32, z: i32) bool {
                return s.bio >> @intCast(e.biome(x >> 2, y >> 2, z >> 2)) & 1 != 0;
            }
            /// tiefste belegte Höhe an vier Ecken
            fn low(e: *Ground, x: i32, z: i32, w: i32, d: i32) i32 {
                return @min(@min(e.tall(x, z), e.tall(x, z + d)), @min(e.tall(x + w, z), e.tall(x + w, z + d))) - 1;
            }
        };
        if (k.t == .BuriedTreasureStructure) {
            if (!S.ok(o.s, gd, x0 + 8, gd.floor(x0 + 8, z0 + 8) - 1, z0 + 8)) return false;
            o.box = .{ .a = .{ .x = x0 + 9, .y = g.minY, .z = z0 + 9 }, .b = .{ .x = x0 + 9, .y = g.minY + g.height, .z = z0 + 9 } };
            o.rec = .{ .k = k, .v = undefined, .at = o.box.a, .dy = &.{} };
            return true;
        }
        if (k.v.len == 0) return false;
        var r = ort.large(q.seed, o.x, o.z);
        // Der erste Wurf ist bei fast allen die Drehung: eine Fassung mit der gleichen suchen
        const turn: u8 = @intCast(r.int(4));
        const pair: usize = if (k.t == .RuinedPortalStructure) 2 else 1;
        var fit: i32 = 0;
        for (0..k.v.len / pair) |j| fit += @intFromBool(k.v[j * pair].turn == turn);
        var left = r.int(if (fit > 0) fit else @intCast(k.v.len / pair));
        const i = for (0..k.v.len / pair) |j| {
            if (fit > 0 and k.v[j * pair].turn != turn) continue;
            if (left == 0) break j * pair;
            left -= 1;
        } else unreachable;
        var v = &k.v[i];
        const span = v.box.b.y - v.box.a.y + 1;
        var dy: i32 = 0;
        var own = false; // jedes Teil hat seine eigene Höhe
        switch (k.t) {
            .MineshaftStructure, .StrongholdStructure => {
                if (k.mesa) {
                    const m = v.box.mid();
                    const top = gd.tall(x0 + m.x, z0 + m.z);
                    dy = (if (top <= g.sea) g.sea else g.sea + r.int(top - g.sea + 1)) - m.y;
                } else {
                    var y = span + g.minY + 1;
                    if (y < g.sea - 10) y += r.int(g.sea - 10 - y);
                    dy = y - v.box.b.y;
                }
                const fort = k.t == .StrongholdStructure;
                if (!S.ok(o.s, gd, if (fort) x0 else x0 + 8, if (fort) 0 else 50 + dy, z0)) return false;
            },
            .NetherFortressStructure => {
                const n = 70 - 48 + 1 - span;
                dy = 48 + (if (n > 1) r.int(n) else 0) - v.box.a.y;
                if (!S.ok(o.s, gd, x0, 64, z0)) return false;
            },
            .OceanMonumentStructure => {
                var c: [5][5]?[16]u8 = @splat(@splat(null));
                const qx = (x0 + 9 - 29) >> 2;
                const qz = (z0 + 9 - 29) >> 2;
                var z = qz;
                while (z <= (z0 + 9 + 29) >> 2) : (z += 1) {
                    var x = qx;
                    while (x <= (x0 + 9 + 29) >> 2) : (x += 1) {
                        const e = &c[@intCast((z >> 2) - (qz >> 2))][@intCast((x >> 2) - (qx >> 2))];
                        if (e.* == null) e.* = gd.biomes(x >> 2, g.sea >> 2, z >> 2);
                        if (k.ring >> @intCast(e.*.?[@intCast((z & 3) * 4 + (x & 3))]) & 1 == 0) return false;
                    }
                }
                if (!S.ok(o.s, gd, x0 + 8, gd.floor(x0 + 8, z0 + 8) - 1, z0 + 8)) return false;
            },
            .WoodlandMansionStructure, .EndCityStructure => {
                var y: i32 = 9999;
                for (v.parts[0].ask) |a| y = @min(y, (if (k.t == .EndCityStructure) gd.floor(x0 + a[0], z0 + a[1]) else gd.tall(x0 + a[0], z0 + a[1])) - 1);
                if (y < 60 or !S.ok(o.s, gd, x0 + 7, y, z0 + 7)) return false;
                dy = y - (FLAT - 1);
            },
            .NetherFossilStructure => {
                const a = v.parts[0].ask[0];
                const x = x0 + a[0];
                const z = z0 + a[1];
                var col: [384]bool = undefined;
                _ = gd.solid(x, z, &col);
                var y = k.high.?.get(&r, g);
                while (y > g.sea) {
                    const air = !col[@intCast(y - g.minY)];
                    y -= 1;
                    if (air and col[@intCast(y - g.minY)]) break;
                }
                if (y <= g.sea or !S.ok(o.s, gd, x, y, z)) return false;
                dy = y - (FLAT - 1);
            },
            .RuinedPortalStructure => {
                const b = v.box;
                const wet = v.site == .seabed;
                const m = b.mid();
                const top = (if (wet) gd.floor(x0 + m.x, z0 + m.z) else gd.tall(x0 + m.x, z0 + m.z)) - 1;
                const H = struct {
                    fn in(e: *Legacy, a: i32, c: i32) i32 {
                        return a + e.int(c - a + 1);
                    }
                    fn upTo(e: *Legacy, a: i32, c: i32) i32 {
                        return if (a < c) in(e, a, c) else c;
                    }
                };
                const min = g.minY + 15;
                var y = switch (v.site) {
                    .nether => if (v.air) H.in(&r, 32, 100) else if (r.float() < 0.5) H.in(&r, 27, 29) else H.in(&r, 29, 100),
                    .mountain => H.upTo(&r, 70, top - span),
                    .under => H.upTo(&r, min, top - span),
                    .buried => top - span + H.in(&r, 2, 8),
                    else => top,
                };
                var col: [4][384]bool = undefined;
                for (&col, 0..) |*c, j| _ = gd.solid(x0 + (if (j & 1 != 0) b.b.x else b.a.x), z0 + (if (j & 2 != 0) b.b.z else b.a.z), c);
                while (y > min) : (y -= 1) {
                    var n: u8 = 0;
                    for (&col) |*c| n += @intFromBool(c[@intCast(y - g.minY)] or (!wet and y < g.sea));
                    if (n >= 3) break;
                }
                dy = y - b.a.y;
                const bi = gd.biome(x0 >> 2, y >> 2, z0 >> 2);
                if (o.s.bio >> @intCast(bi) & 1 == 0) return false;
                if (g.biomes.items[bi].temp - @as(f32, @floatFromInt(@max(0, y - g.sea - 17))) * 0.00125 < 0.15) v = &k.v[i + 1];
            },
            else => {
                if (k.t == .DesertPyramidStructure and S.low(gd, x0, z0, 21, 21) < g.sea) return false;
                if (k.t == .JungleTempleStructure and S.low(gd, x0, z0, 12, 15) < g.sea) return false;
                if (!S.ok(o.s, gd, x0 + 8, (if (k.sea) gd.floor(x0 + 8, z0 + 8) else gd.tall(x0 + 8, z0 + 8)) - 1, z0 + 8)) return false;
                own = true;
            },
        }
        const dys = al.alloc(i32, v.parts.len) catch @panic("Speicher");
        for (dys, v.parts) |*d, *p| {
            d.* = dy;
            if (!own or p.ask.len == 0) continue;
            var sum: i32 = 0;
            var min: i32 = 9999;
            for (p.ask) |a| {
                const y = if (k.sea) gd.floor(x0 + a[0], z0 + a[1]) else gd.tall(x0 + a[0], z0 + a[1]);
                sum += y;
                min = @min(min, y);
            }
            d.* = switch (k.t) {
                .DesertPyramidStructure => min,
                .OceanRuinStructure => if (k.sea) gd.floor(x0 + p.ask[0][0], z0 + p.ask[0][1]) else min,
                .ShipwreckStructure => if (k.sea) @divTrunc(sum, @as(i32, @intCast(p.ask.len))) else min,
                else => @divTrunc(sum, @as(i32, @intCast(p.ask.len))),
            } - FLAT;
        }
        o.rec = .{ .k = k, .v = v, .at = .{ .x = x0, .y = dy, .z = z0 }, .dy = dys };
        o.box = v.area.move(x0, 0, z0);
        o.box.a.y = g.minY;
        o.box.b.y = g.minY + g.height;
        return true;
    }
};
pub const Placed = struct {
    k: *const Kind,
    v: *const Take,
    at: P,
    dy: []const i32,
    /// Nummer der Fassung
    pub fn index(r: *const Placed) usize {
        if (r.k.v.len == 0) return 0;
        return (@intFromPtr(r.v) - @intFromPtr(r.k.v.ptr)) / @sizeOf(Take);
    }
    pub fn boxes(r: *const Placed) []const Box {
        return if (r.k.t == .BuriedTreasureStructure) &.{} else r.v.boxes;
    }
    pub fn place(r: *const Placed, v: *V, s: *const ort.Start, b: Box) void {
        if (r.k.t == .BuriedTreasureStructure) return r.treasure(v, b);
        const cx = (b.a.x >> 4) - s.x;
        const cz = (b.a.z >> 4) - s.z;
        const ex = v.d.ex;
        for (r.v.parts, r.dy) |*p, dy| for (p.ch) |*c| {
            if (c.x != cx or c.z != cz) continue;
            const y0 = p.lo + dy;
            for (c.blk) |be| {
                const w = std.mem.bigToNative(u32, be);
                const at = P{ .x = b.a.x + @as(i32, @intCast(w >> 15 & 15)), .y = y0 + @as(i32, @intCast(w >> 23)), .z = b.a.z + @as(i32, @intCast(w >> 19 & 15)) };
                if (at.y < b.a.y or at.y > b.b.y) continue;
                const e = ex[v.get(at)];
                const to = r.k.tup[w & 0x7fff][if (e.liquid) 2 else @as(usize, @intFromBool(e.air))];
                if (to != KEEP) v.put(at, to);
            }
            const far: i32 = if (r.k.t == .MineshaftStructure) 20 else 999;
            for (c.down) |w| {
                const at = P{ .x = b.a.x + @as(i32, @intCast(w.at & 15)), .y = y0 + @as(i32, @intCast(w.at >> 8)), .z = b.a.z + @as(i32, @intCast(w.at >> 4 & 15)) };
                var y = @min(at.y, b.b.y);
                while (y > b.a.y and at.y - y <= far) : (y -= 1) {
                    const e = ex[v.get(.{ .x = at.x, .y = y, .z = at.z })];
                    if (!e.air and !e.liquid) break;
                }
                if (at.y - y > far) continue; // zu tief für eine Stütze
                while (y < at.y) {
                    y += 1;
                    v.put(.{ .x = at.x, .y = y, .z = at.z }, w.s);
                }
            }
        };
    }
    /// Vergrabene Kiste: auf dem ersten Fels unter dem Sand
    fn treasure(r: *const Placed, v: *V, b: Box) void {
        const x = r.at.x;
        const z = r.at.z;
        if (x < b.a.x or x > b.b.x or z < b.a.z or z > b.b.z) return;
        var p = P{ .x = x, .y = v.height(1, x, z), .z = z };
        while (p.y > v.minY + 1) : (p.y -= 1) {
            const under = v.get(p.add(0, -1, 0));
            if (!r.k.rock.?.has(under)) continue;
            const e = v.ex(p);
            const soft = if (!e.air and !e.liquid) v.get(p) else r.k.sand;
            for (0..6) |d| {
                const n = p.go(@intCast(d), 1);
                const f = v.ex(n);
                if (!f.air and !f.liquid) continue;
                const h = v.ex(n.add(0, -1, 0));
                v.put(n, if ((h.air or h.liquid) and d != 1) under else soft);
            }
            v.put(p, r.k.chest);
            return;
        }
    }
};
pub const Lib = struct {
    al: std.mem.Allocator,
    d: *dt.Data,
    raw: []const u8,
    tup: []const Trip,
    m: std.StringHashMapUnmanaged(struct { t: Type, n: usize, at: usize }) = .empty,
    pub fn init(al: std.mem.Allocator, d: *dt.Data, raw: []const u8) !*Lib {
        const l = try al.create(Lib);
        var r = Read{ .b = raw };
        const tup = try al.alloc(Trip, r.u(u32));
        for (tup) |*t| for (t) |*x| {
            x.* = r.u(u16);
        };
        l.* = .{ .al = al, .d = d, .raw = raw, .tup = tup };
        for (0..r.u(u32)) |_| {
            const n = r.take(r.u(u8));
            const t = r.take(r.u(u8));
            const c = r.u(u16);
            const size = r.u(u32);
            try l.m.put(al, n, .{ .t = std.meta.stringToEnum(Type, t) orelse return error.Bauwerk, .n = c, .at = r.i });
            r.i += size;
        }
        return l;
    }
    pub fn kind(l: *const Lib, q: *ort.World, n: []const u8, e: std.json.ObjectMap) !?*const Kind {
        const k = try l.al.create(Kind);
        if (std.mem.eql(u8, dt.short(e.get("type").?.string), "buried_treasure")) {
            const J = dt.J;
            k.* = .{ .t = .BuriedTreasureStructure, .v = &.{}, .tup = &.{}, .chest = try l.d.state(.{ .string = "minecraft:chest" }), .sand = l.d.g.named("minecraft:sand") };
            var s = l.d.none;
            for ([_][]const u8{ "sandstone", "stone", "andesite", "granite", "diorite" }) |x| s = try l.d.merge(&.{ s, try l.d.set(J{ .string = try std.fmt.allocPrint(l.al, "minecraft:{s}", .{x}) }) }, 0);
            k.rock = s;
            return k;
        }
        const w = l.m.get(n) orelse return null;
        var r = Read{ .b = l.raw, .i = w.at };
        const v = try l.al.alloc(Take, w.n);
        for (v) |*o| {
            o.box = r.box();
            o.site = @enumFromInt(r.u(u8));
            o.air = r.u(u8) != 0;
            o.turn = r.u(u8);
            const bx = try l.al.alloc(Box, r.u(u16));
            for (bx) |*b| b.* = r.box();
            o.boxes = bx;
            const ps = try l.al.alloc(Part, r.u(u16));
            var area = Box{ .a = .{ .x = 9999, .y = 0, .z = 9999 }, .b = .{ .x = -9999, .y = 0, .z = -9999 } };
            for (ps) |*p| {
                const ask = try l.al.alloc([2]i16, r.u(u8));
                for (ask) |*a| a.* = .{ r.u(i16), r.u(i16) };
                p.ask = ask;
                p.lo = r.u(i16);
                const ch = try l.al.alloc(Piece, r.u(u16));
                for (ch) |*c| {
                    c.x = r.u(i8);
                    c.z = r.u(i8);
                    const dn = try l.al.alloc(Down, r.u(u16));
                    const bl = r.u(u32);
                    for (dn) |*x| x.* = .{ .at = r.u(u32), .s = @intCast(r.u(u32)) };
                    c.down = dn;
                    c.blk = @ptrCast(r.take(@as(usize, bl) * 4)); // bleibt in der Datei
                    area = area.join(.{ .a = .{ .x = @as(i32, c.x) * 16, .y = 0, .z = @as(i32, c.z) * 16 }, .b = .{ .x = @as(i32, c.x) * 16 + 15, .y = 0, .z = @as(i32, c.z) * 16 + 15 } });
                }
                p.ch = ch;
            }
            o.parts = ps;
            o.area = area;
        }
        k.* = .{ .t = w.t, .v = v, .tup = l.tup };
        switch (w.t) {
            .OceanRuinStructure => k.sea = true,
            .ShipwreckStructure => k.sea = !(if (e.get("is_beached")) |x| x.bool else false),
            .MineshaftStructure => k.mesa = std.mem.eql(u8, e.get("mineshaft_type").?.string, "mesa"),
            .NetherFossilStructure => k.high = try pv.Height.read(e.get("height").?),
            .OceanMonumentStructure => k.ring = try q.biomes(.{ .string = "#minecraft:required_ocean_monument_surrounding" }),
            else => {},
        }
        return k;
    }
};
const Read = struct {
    b: []const u8,
    i: usize = 0,
    fn u(r: *Read, comptime T: type) T {
        const n = @sizeOf(T);
        defer r.i += n;
        return std.mem.readInt(T, r.b[r.i..][0..n], .big);
    }
    fn take(r: *Read, n: usize) []const u8 {
        defer r.i += n;
        return r.b[r.i..][0..n];
    }
    fn box(r: *Read) Box {
        var v: [6]i32 = undefined;
        for (&v) |*x| x.* = r.u(i16);
        return .{ .a = .{ .x = v[0], .y = v[1], .z = v[2] }, .b = .{ .x = v[3], .y = v[4], .z = v[5] } };
    }
};
