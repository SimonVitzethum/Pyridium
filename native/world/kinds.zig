//! Ein Spiel hat Zehntausende Blockzustände, eine Welt zeigt wenige davon. Eine Nummer im Feld, ihre
//! Voxel, Stoffe und Texturen bekommt eine Form deshalb erst, wenn sie gebraucht wird.
//!
//! Form: wie ein Zustand aussieht (1 .. `forms`, 0: Luft). Nummer: wie sie im Feld heißt. Die Nummern
//! stehen in einer Datei, damit das Feld auf der Platte sie beim nächsten Mal noch kennt.

const std = @import("std");
const p = @import("pyrit");
const regions = @import("regions.zig");
const c = std.c;
const gpa = std.heap.smp_allocator;
const Kinds = @This();

pub const most = p.inner - 2;
pub const most_facets = 8192;
/// Durchsichtig muss ein Stoff sein, bevor es Zellen gibt; so viele sind dafür vorgesehen
const first_clear = 3584;
const limits = [2]u16{ first_clear - 1, 4095 };
pub const Set = std.StaticBitSet(p.inner);
pub const Material = extern struct { tiles: [3]u32, kind: u32, glow: f32, clear: [3]f32, ior: f32 };
pub const Shape = extern struct {
    voxels: [4096]u16, // Stoffe ab 1, x + 16 (y + 16 z)
    light: f32,
    color: [3]f32,
    parts: u32, // 1: Undurchsichtiges, 2: Durchsichtiges, 0: leer
    solid: u32,
    liquid: u32, // siehe `Liquid`
};
/// Dreieck in der Zelle, 0..1; Stoff ab 1
pub const Facet = extern struct { corners: [3][3]f32, stuff: u32 };
pub const Painter = extern struct {
    /// aus jedem Faden
    shape: *const fn (form: u32, out: *Shape) callconv(.c) void,
    /// Flüssigkeit allein, mit einer Höhe 1 .. 16 je Säule x + 16 z
    fluid: *const fn (lava: u32, heights: *const [256]u8, out: *Shape) callconv(.c) void,
    /// Dreiecke einer Form, die nicht auf dem Raster der Voxel liegt; 0: die Voxel genügen. Nur im Faden des Bilds
    mesh: *const fn (form: u32, out: *[most_facets]Facet) callconv(.c) u32,
    stuff: *const fn (index: u32, out: *Material) callconv(.c) void,
    /// Kacheln: je `size` x `size` RGBA, Farbe (Alpha: Höhe) und Oberfläche
    bake: *const fn (count: u32, tiles: [*]const u32, color: [*]u8, surface: [*]u8) callconv(.c) void,
};
/// Flüssigkeit in einer Zelle. level: 0 keine, 1 .. 8 Neuntel, 9: reicht an die Decke
pub const Liquid = packed struct(u8) { level: u4 = 0, lava: bool = false, mixed: bool = false, spare: u2 = 0 };
/// Fließende Flüssigkeit: eine runde Fläche über vier Ecken (x + 2 z). Höhen in 1/16 weniger 1,
/// Steigungen in 1/8 um 8 herum; beides hängt nur an den Zellen um die Ecke, darum passen Nachbarn zusammen
const Slope = packed struct(u64) { heights: u16, x: u16, z: u16, lava: bool, spare: u14 = 0, mark: bool = true };
pub const Lamp = struct { light: f32 = 0, color: [3]f32 = @splat(0) };

size: u32,
painter: Painter,
known: []std.atomic.Value(u32), // je Form Nummer + 1, sobald alles über sie bekannt ist
planned: []u16, // je Form die Nummer, 0: noch keine
slopes: std.AutoHashMapUnmanaged(u64, u16) = .empty, // Nummern der `Slope`
of: []u64, // je Nummer die Form oder `Slope`
count: u16 = 0,
lock: std.atomic.Mutex = .unlocked,
// je Nummer; 0 ist Luft
parts: []u8,
solid: []bool,
lamps: []Lamp,
liquids: []Liquid,
voxels: []?*[4096]u16, // bis zur Anmeldung
awake: Set = .empty,
// Stoffe
stuffs: []Material,
index: []u16, // Stoff bei Pyrit, 0: noch keiner
next: [2]u16 = .{ 1, first_clear }, // Undurchsichtiges, Durchsichtiges
users: std.ArrayList(std.ArrayList([2]u32)) = .empty, // je Kachel alle Stoffe und Seiten damit
home: std.ArrayList([2]u32) = .empty, // je Kachel Stoff und Seite, die das Bild haben
// Datei
file: c_int = -1,
seed: u64 = 0, // 0: keine Datei, dann taugen die Nummern nicht für die Platte

pub fn open(size: u32, painter: Painter, forms: u32, path: []const u8) !Kinds {
    var q = Kinds{
        .size = size,
        .painter = painter,
        .known = try gpa.alloc(std.atomic.Value(u32), forms + 1),
        .planned = try gpa.alloc(u16, forms + 1),
        .of = try gpa.alloc(u64, most + 1),
        .parts = try gpa.alloc(u8, most + 1),
        .solid = try gpa.alloc(bool, most + 1),
        .lamps = try gpa.alloc(Lamp, most + 1),
        .liquids = try gpa.alloc(Liquid, most + 1),
        .voxels = try gpa.alloc(?*[4096]u16, most + 1),
        .stuffs = try gpa.alloc(Material, 65535),
        .index = try gpa.alloc(u16, 65535),
    };
    @memset(q.known, .init(0));
    q.known[0] = .init(1);
    @memset(q.planned, 0);
    @memset(q.of, 0);
    @memset(q.parts, 0);
    @memset(q.solid, false);
    @memset(q.lamps, .{});
    @memset(q.liquids, .{});
    @memset(q.voxels, null);
    @memset(q.index, 0);
    if (path.len != 0) q.table(path);
    return q;
}
pub fn close(q: *Kinds) void {
    if (q.file >= 0) _ = c.close(q.file);
    for (q.voxels) |v| if (v) |x| gpa.destroy(x);
    q.home.deinit(gpa);
    for (q.users.items) |*u| u.deinit(gpa);
    q.users.deinit(gpa);
    q.slopes.deinit(gpa);
    inline for (.{ "known", "planned", "of", "parts", "solid", "lamps", "liquids", "voxels", "stuffs", "index" }) |f| gpa.free(@field(q, f));
}

/// Liest die Nummern vom letzten Mal. Nur ein Spiel zur Zeit darf sie fortschreiben
fn table(q: *Kinds, path: []const u8) void {
    var buf: [4200]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return;
    const f = c.open(name, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, @as(c.mode_t, 0o644));
    if (f < 0) return;
    if (c.flock(f, 2 | 4) != 0) { // allein, ohne Warten
        _ = c.close(f);
        return;
    }
    q.file = f;
    var seed: u64 = 0;
    if (c.pread(f, std.mem.asBytes(&seed), 8, 0) == 8 and seed != 0) {
        const got = c.pread(f, std.mem.sliceAsBytes(q.of[1..]).ptr, most * 8, 8);
        const n: usize = if (got > 0) @as(usize, @intCast(got)) / 8 else 0;
        for (q.of[1..][0..n], 1..) |form, k| {
            if (@as(Slope, @bitCast(form)).mark) {
                q.slopes.put(gpa, form, @intCast(k)) catch break;
            } else {
                if (form == 0 or form >= q.planned.len or q.planned[form] != 0) break;
                q.planned[form] = @intCast(k);
            }
            q.count = @intCast(k);
        }
        if (q.count == n and n < most * 9 / 10) {
            q.seed = seed;
            return;
        }
        // beschädigt oder fast voll: von vorn, was mit den alten Nummern gespeichert ist, verfällt
        @memset(q.planned, 0);
        q.slopes.clearRetainingCapacity();
        q.count = 0;
    }
    if (c.ftruncate(f, 0) != 0) return;
    var t: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &t);
    seed = std.hash.Wyhash.hash(@bitCast(@as(i64, t.nsec)), std.mem.asBytes(&t.sec)) | 1;
    if (c.pwrite(f, std.mem.asBytes(&seed), 8, 0) == 8) q.seed = seed;
}

/// Einmal, bevor es Zellen gibt
pub fn reserve(ctx: *p.Context) !void {
    for (first_clear..limits[1] + 1) |i| try check(p.pyr_set_material(ctx, @intCast(i), &.{ .color = .{ 0.5, 0.5, 0.5 }, .emission = 0, .kind = 1, .ior = 0 }));
}

fn hold(q: *Kinds) void {
    while (!q.lock.tryLock()) std.Thread.yield() catch {};
}
/// Die Nummer einer Form; aus jedem Faden
pub fn number(q: *Kinds, form: u32) !u16 {
    const have = q.known[form].load(.acquire);
    if (have != 0) return @intCast(have - 1);
    const s = try gpa.create(Shape);
    defer gpa.destroy(s);
    s.* = std.mem.zeroes(Shape);
    q.painter.shape(form, s);
    q.hold();
    defer q.lock.unlock();
    const now = q.known[form].load(.monotonic);
    if (now != 0) return @intCast(now - 1);
    const k = if (s.parts == 0) 0 else try q.enter(form, q.planned[form], s); // 0: nichts zu sehen
    if (k != 0) q.planned[form] = k;
    q.known[form].store(@as(u32, k) + 1, .release);
    return k;
}
fn slopeNumber(q: *Kinds, w: Slope) !u16 {
    const key: u64 = @bitCast(w);
    {
        q.hold();
        defer q.lock.unlock();
        if (q.slopes.get(key)) |k| if (q.parts[k] != 0) return k;
    }
    const s = try gpa.create(Shape);
    defer gpa.destroy(s);
    s.* = std.mem.zeroes(Shape);
    const patch = Patch.of(w);
    var heights: [256]u8 = undefined;
    for (&heights, 0..) |*h, i| h.* = @intFromFloat(std.math.clamp(@round(patch.at((@as(f32, @floatFromInt(i & 15)) + 0.5) / 16, (@as(f32, @floatFromInt(i >> 4)) + 0.5) / 16) * 16), 1, 16));
    q.painter.fluid(@intFromBool(w.lava), &heights, s);
    q.hold();
    defer q.lock.unlock();
    const have = q.slopes.get(key) orelse 0;
    if (have != 0 and q.parts[have] != 0) return have;
    if (s.parts == 0) return error.NoFluid;
    const k = try q.enter(key, have, s);
    try q.slopes.put(gpa, key, k);
    return k;
}
/// Trägt alles über eine Form ein, unter `planned` oder der nächsten freien Nummer; die Sperre hält der Rufer
fn enter(q: *Kinds, form: u64, planned: u16, s: *const Shape) !u16 {
    var k = planned;
    if (k == 0) {
        if (q.count == most) return 1; // so viele zeigt keine Welt
        k = q.count + 1;
        if (q.seed != 0 and c.pwrite(q.file, std.mem.asBytes(&form), 8, 8 * @as(c.off_t, k)) != 8) q.seed = 0;
        q.count = k;
        q.of[k] = form;
    }
    const v = try gpa.create([4096]u16);
    v.* = s.voxels;
    q.solid[k] = s.solid != 0;
    q.lamps[k] = .{ .light = s.light, .color = s.color };
    q.liquids[k] = @bitCast(@as(u8, @intCast(s.liquid)));
    q.voxels[k] = v;
    q.parts[k] = @intCast(s.parts);
    return k;
}

/// Die runde Fläche dazu: kubisch in beiden Richtungen, entlang jeder Kante nur aus deren Ecken
const Patch = struct {
    h: [4]f32,
    x: [4]f32,
    z: [4]f32,
    fn of(w: Slope) Patch {
        var q: Patch = undefined;
        for (0..4) |i| {
            const s: u4 = @intCast(4 * i);
            q.h[i] = @as(f32, @floatFromInt((w.heights >> s & 15) + 1)) / 16;
            q.x[i] = (@as(f32, @floatFromInt(w.x >> s & 15)) - 8) / 8;
            q.z[i] = (@as(f32, @floatFromInt(w.z >> s & 15)) - 8) / 8;
        }
        return q;
    }
    fn mix(a: f32, b: f32, t: f32) f32 {
        return a + (b - a) * t;
    }
    fn curve(a: f32, b: f32, da: f32, db: f32, t: f32) f32 {
        const u = 1 - t;
        return a * u * u * (1 + 2 * t) + b * t * t * (3 - 2 * t) + da * t * u * u - db * t * t * u;
    }
    fn at(q: *const Patch, x: f32, z: f32) f32 {
        const front = curve(q.h[0], q.h[1], q.x[0], q.x[1], x);
        const back = curve(q.h[2], q.h[3], q.x[2], q.x[3], x);
        const t = x * x * (3 - 2 * x);
        const y = curve(front, back, mix(q.z[0], q.z[1], t), mix(q.z[2], q.z[3], t), z);
        return std.math.clamp(y, 0.02, 1);
    }
    fn normal(q: *const Patch, x: f32, z: f32) [3]f32 {
        const e = 1e-2;
        const dx = (q.at(@min(x + e, 1), z) - q.at(@max(x - e, 0), z)) / (@min(x + e, 1) - @max(x - e, 0));
        const dz = (q.at(x, @min(z + e, 1)) - q.at(x, @max(z - e, 0))) / (@min(z + e, 1) - @max(z - e, 0));
        const l = @sqrt(dx * dx + dz * dz + 1);
        return .{ -dx / l, 1 / l, -dz / l };
    }
};

/// Oberfläche einer Flüssigkeit wie im Spiel: jede Ecke im Mittel der vier Zellen um sie herum.
/// here: 3 x 3 Nummern, erst x, dann z, die Zelle selbst in der Mitte; over: eine Lage darüber
pub fn slope(q: *Kinds, here: *const [9]u16, over: *const [9]u16) !u16 {
    const own = here[4];
    const l = q.liquids[own];
    if (l.level == 0 or l.level == 9 or l.mixed) return own;
    var calm = true;
    for (here, over) |a, b| calm = calm and a == own and q.liquids[b].level == 0;
    if (calm) return own;
    var h: [9]f32 = undefined; // -1: zählt nicht
    for (&h, here, over) |*o, a, b| {
        const m = q.liquids[a];
        const up = q.liquids[b];
        o.* = if (m.level != 0 and m.lava == l.lava)
            (if (m.level == 9 or (up.level != 0 and up.lava == l.lava)) 1 else @as(f32, @floatFromInt(m.level)) / 9)
        else if (q.solid[a]) -1 else 0;
    }
    if (h[4] == 1) return own;
    var out = Slope{ .heights = 0, .x = 0, .z = 0, .lava = l.lava };
    // je Ecke die vier Zellen um sie herum, x + 2 z
    for ([4][4]usize{ .{ 0, 1, 3, 4 }, .{ 1, 2, 4, 5 }, .{ 3, 4, 6, 7 }, .{ 4, 5, 7, 8 } }, 0..) |around, i| {
        var v: [4]f32 = undefined;
        for (&v, around) |*x, a| x.* = h[a];
        const nx = v[(3 - i) ^ 1]; // Nachbarn der eigenen Zelle an dieser Ecke
        const nz = v[(3 - i) ^ 2];
        if (nx <= 0 and nz <= 0) v[i] = -1; // dahinter fließt nichts herüber
        var height: f32 = 1;
        if (std.mem.max(f32, &v) < 1) {
            var sum: f32 = 0;
            var weight: f32 = 0;
            for (v) |x| {
                const g: f32 = if (x >= 0.8) 10 else if (x >= 0) 1 else 0;
                sum += x * g;
                weight += g;
            }
            height = sum / weight;
        }
        const s: u4 = @intCast(4 * i);
        out.heights |= @as(u16, @intFromFloat(std.math.clamp(@round(height * 16), 1, 16) - 1)) << s;
        // Steigung; wo nichts zählt, geht es eben weiter
        const e = struct {
            fn step(a: f32, b: f32) f32 {
                return if (a < 0 or b < 0) 0 else b - a;
            }
            fn code(x: f32) u16 {
                return @intFromFloat(std.math.clamp(@round(x * 8), -7, 7) + 8);
            }
        };
        out.x |= e.code((e.step(v[0], v[1]) + e.step(v[2], v[3])) / 2) << s;
        out.z |= e.code((e.step(v[0], v[2]) + e.step(v[1], v[3])) / 2) << s;
    }
    if (l.level == 8 and out.heights == 0xdddd and out.x == 0x8888 and out.z == 0x8888) return own;
    return q.slopeNumber(out);
}
/// Alles über Nummern, die von der Platte kommen; falsch, wenn es sie nicht gibt
pub fn learn(q: *Kinds, set: *const Set) !bool {
    var it = set.iterator(.{});
    while (it.next()) |k| {
        if (k == 0) continue;
        q.hold();
        const form = if (k <= q.count) q.of[k] else 0;
        q.lock.unlock();
        if (form == 0) return false;
        const slant: Slope = @bitCast(form);
        if ((if (slant.mark) try q.slopeNumber(slant) else try q.number(@intCast(form))) != k) return false;
    }
    return true;
}

pub fn check(rc: c_int) error{Pyrit}!void {
    if (rc != 0) return error.Pyrit;
}

const Press = struct {
    size: u32,
    color: []const u8,
    surface: []const u8,
    out: []u8,
    bytes: usize,
    failed: *std.atomic.Value(bool),
    fn run(q: Press, i: usize) void {
        const n = @as(usize, q.size) * q.size * 4;
        if (p.pyr_compress_texture(q.size, @ptrCast(q.color.ptr + i * n), @ptrCast(q.surface.ptr + i * n), q.out[i * q.bytes ..].ptr) != 0) q.failed.store(true, .monotonic);
    }
};
/// Zeigt auf einer Kachel ein anderes Bild einer Bewegung
pub fn show(q: *Kinds, ctx: *p.Context, tile: u32, id: u32) !void {
    if (tile < q.users.items.len) for (q.users.items[tile].items) |u| try check(p.pyr_use_texture(ctx, u[0], u[1], id));
}
/// Ein Stoff kommt vor: gibt ihm einen Platz bei Pyrit
fn want(q: *Kinds, m: u16, fresh: *std.ArrayList(u16), tiles: *std.ArrayList(u32)) !void {
    if (m == 0 or q.index[m - 1] != 0) return;
    const s = &q.stuffs[m - 1];
    q.painter.stuff(m - 1, s);
    for (s.tiles) |t| while (q.home.items.len <= t) {
        try q.home.append(gpa, .{ 0, 0 });
        try q.users.append(gpa, .empty);
    };
    const next = &q.next[@intFromBool(s.kind != 0)];
    if (next.* > limits[@intFromBool(s.kind != 0)]) { // voll: dann etwas mit derselben Seite
        q.index[m - 1] = @intCast(if (s.kind != 0) next.* - 1 else @max(1, q.home.items[s.tiles[0]][0]));
        return;
    }
    q.index[m - 1] = next.*;
    next.* += 1;
    try fresh.append(gpa, m);
    if (s.kind != 1) for (s.tiles) |t| if (q.home.items[t][0] == 0 and std.mem.indexOfScalar(u32, tiles.items, t) == null) try tiles.append(gpa, t);
}
/// Meldet Zellen `list` (Nummern ab 1) an; das Feld muss es geben
pub fn wake(q: *Kinds, ctx: *p.Context, list: []const u16) !void {
    var fresh: std.ArrayList(u16) = .empty; // Stoffe
    defer fresh.deinit(gpa);
    const room = try gpa.create([most_facets]Facet);
    defer gpa.destroy(room);
    var facets: std.ArrayList(Facet) = .empty;
    defer facets.deinit(gpa);
    const ends = try gpa.alloc(usize, list.len); // Dreiecke je Zelle
    defer gpa.free(ends);
    for (list, ends) |k, *end| {
        if (!@as(Slope, @bitCast(q.of[k])).mark) try facets.appendSlice(gpa, room[0..q.painter.mesh(@intCast(q.of[k]), room)]);
        end.* = facets.items.len;
    }
    var tiles: std.ArrayList(u32) = .empty;
    defer tiles.deinit(gpa);
    for (list) |k| {
        var last: u16 = 0;
        for (q.voxels[k].?) |m| if (m != last) {
            last = m;
            try q.want(m, &fresh, &tiles);
        };
    }
    for (facets.items) |f| try q.want(@intCast(f.stuff), &fresh, &tiles);
    const n = tiles.items.len;
    const plain = @as(usize, q.size) * q.size * 4;
    const bytes = p.pyr_texture_bytes(q.size, 1);
    const at_once = 64;
    const raw = try gpa.alloc(u8, 2 * plain * @min(n, at_once));
    defer gpa.free(raw);
    const pressed = try gpa.alloc(u8, bytes * n);
    defer gpa.free(pressed);
    var from: usize = 0;
    while (from < n) : (from += at_once) {
        const k = @min(n - from, at_once);
        const color = raw[0 .. k * plain];
        const surface = raw[k * plain ..][0 .. k * plain];
        q.painter.bake(@intCast(k), tiles.items[from..].ptr, color.ptr, surface.ptr);
        var failed: std.atomic.Value(bool) = .init(false);
        regions.parallel(k, @min(k, 16), Press{ .size = q.size, .color = color, .surface = surface, .out = pressed[from * bytes ..], .bytes = bytes, .failed = &failed }, Press.run);
        if (failed.load(.monotonic)) return error.BadTexture;
    }
    for (fresh.items) |m| {
        const s = q.stuffs[m - 1];
        const i = q.index[m - 1];
        try check(p.pyr_set_material(ctx, i, &.{ .color = if (s.kind == 0) .{ 0.5, 0.5, 0.5 } else s.clear, .emission = s.glow, .kind = s.kind, .ior = s.ior }));
        if (s.kind == 1) continue; // Wasser hat keine Textur
        for (0..3) |k| {
            var faces: u32 = 0;
            for (0..3) |j| if (s.tiles[j] == s.tiles[k]) {
                faces |= @as(u32, 1) << @intCast(j);
            };
            if (@ctz(faces) != k) continue; // schon mit einer früheren Seite
            const t = s.tiles[k];
            const h = &q.home.items[t];
            try q.users.items[t].append(gpa, .{ i, faces });
            if (h[0] != 0) {
                try check(p.pyr_share_texture(ctx, i, faces, h[0], h[1]));
                continue;
            }
            const j = std.mem.indexOfScalar(u32, tiles.items, t).?;
            try check(p.pyr_set_compressed_texture(ctx, i, faces, pressed[j * bytes ..].ptr, bytes));
            h.* = .{ i, @as(u32, 1) << @intCast(k) };
        }
    }
    for (list, 0..) |k, i| {
        const own = facets.items[if (i == 0) 0 else ends[i - 1]..ends[i]];
        var v = q.voxels[k].?.*;
        for (&v) |*m| m.* = if (m.* != 0) q.index[m.* - 1] else 0;
        var h: u32 = 0;
        const slant: Slope = @bitCast(q.of[k]);
        if (slant.mark) {
            try prism(ctx, slant, &v, &h);
        } else if (own.len != 0) {
            const spots = try gpa.alloc([3][3]f32, own.len);
            defer gpa.free(spots);
            const mats = try gpa.alloc(u16, own.len);
            defer gpa.free(mats);
            for (own, spots, mats) |f, *t, *m| {
                t.* = f.corners;
                m.* = q.index[f.stuff - 1];
            }
            try check(p.pyr_create_shape(ctx, @ptrCast(spots.ptr), @intCast(3 * own.len), null, null, @intCast(own.len), mats.ptr, &v, &h));
        } else try check(p.pyr_create_cell(ctx, &v, &h));
        try check(p.pyr_set_field_cell(ctx, k, h));
        q.awake.set(k);
        gpa.destroy(q.voxels[k].?);
        q.voxels[k] = null;
    }
}
/// Flüssigkeit mit runder Oberfläche: nah ein Netz, fern ihre Voxel
fn prism(ctx: *p.Context, w: Slope, voxels: *const [4096]u16, out: *u32) !void {
    const patch = Patch.of(w);
    const n = 4; // Stücke je Kante
    const count = n * n * 6 + 4 * n * 6 + 6;
    var spots: [count][3]f32 = undefined;
    var normals: [count][3]f32 = undefined;
    var k: usize = 0;
    const Add = struct {
        fn three(to: *[count][3]f32, up: *[count][3]f32, at: *usize, a: [3][3]f32, m: [3][3]f32) void {
            to[at.*..][0..3].* = a;
            up[at.*..][0..3].* = m;
            at.* += 3;
        }
    };
    var top: [n + 1][n + 1][3]f32 = undefined;
    var up: [n + 1][n + 1][3]f32 = undefined;
    for (0..n + 1) |j| for (0..n + 1) |i| {
        const x = @as(f32, @floatFromInt(i)) / n;
        const z = @as(f32, @floatFromInt(j)) / n;
        top[j][i] = .{ x, patch.at(x, z), z };
        up[j][i] = patch.normal(x, z);
        // an den Rändern stimmt die Steigung quer dazu nur an den Ecken: dort zählt deren Mittel
        const l: V = .{ patch.x[0], patch.x[1], patch.x[2], patch.x[3] };
        const m: V = .{ patch.z[0], patch.z[1], patch.z[2], patch.z[3] };
        const g: V = .{ (1 - x) * (1 - z), x * (1 - z), (1 - x) * z, x * z };
        if (i == 0 or i == n or j == 0 or j == n) {
            const dx = @reduce(.Add, l * g);
            const dz = @reduce(.Add, m * g);
            const len = @sqrt(dx * dx + dz * dz + 1);
            up[j][i] = .{ -dx / len, 1 / len, -dz / len };
        }
    };
    for (0..n) |j| for (0..n) |i| {
        Add.three(&spots, &normals, &k, .{ top[j][i], top[j + 1][i], top[j + 1][i + 1] }, .{ up[j][i], up[j + 1][i], up[j + 1][i + 1] });
        Add.three(&spots, &normals, &k, .{ top[j][i], top[j + 1][i + 1], top[j][i + 1] }, .{ up[j][i], up[j + 1][i + 1], up[j][i + 1] });
    };
    for ([4][3]f32{ .{ -1, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 }, .{ 0, 0, -1 } }, 0..) |m, side| for (0..n) |i| {
        // von oben gesehen gegen den Uhrzeiger
        const a, const b = switch (side) {
            0 => .{ top[i][0], top[i + 1][0] },
            1 => .{ top[n][i], top[n][i + 1] },
            2 => .{ top[n - i][n], top[n - i - 1][n] },
            else => .{ top[0][n - i], top[0][n - i - 1] },
        };
        const a0 = [3]f32{ a[0], 0, a[2] };
        const b0 = [3]f32{ b[0], 0, b[2] };
        Add.three(&spots, &normals, &k, .{ a0, b0, b }, @splat(m));
        Add.three(&spots, &normals, &k, .{ a0, b, a }, @splat(m));
    };
    const down: [3][3]f32 = @splat(.{ 0, -1, 0 });
    Add.three(&spots, &normals, &k, .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 0, 1 } }, down);
    Add.three(&spots, &normals, &k, .{ .{ 0, 0, 0 }, .{ 1, 0, 1 }, .{ 0, 0, 1 } }, down);
    const m: [count / 3]u16 = @splat(for (voxels) |x| {
        if (x != 0) break x;
    } else 1);
    try check(p.pyr_create_shape(ctx, &spots, count, null, &normals, m.len, &m, voxels, out));
}
const V = @Vector(4, f32);
/// Weckt, was in `wanted` noch schläft, höchstens `limit`; wahr, wenn nichts mehr fehlt
pub fn dress(q: *Kinds, ctx: *p.Context, wanted: *const Set, limit: usize) !bool {
    var list: std.ArrayList(u16) = .empty;
    defer list.deinit(gpa);
    var missing = wanted.differenceWith(q.awake);
    missing.unset(0);
    var it = missing.iterator(.{});
    while (it.next()) |k| {
        if (list.items.len == limit) break;
        try list.append(gpa, @intCast(k));
    }
    if (list.items.len != 0) try q.wake(ctx, list.items);
    return missing.count() == list.items.len;
}
