//! Ein Spiel hat Zehntausende Blockzustände, eine Welt zeigt wenige davon. Eine Nummer im Feld, ihre
//! Voxel, Stoffe und Texturen bekommt eine Form deshalb erst, wenn sie gebraucht wird.
//!
//! Form: wie ein Zustand aussieht (1 .. `forms`, 0: Luft). Nummer: wie sie im Feld heißt. Die Nummern
//! stehen in einer Datei, damit das Feld auf der Platte sie beim nächsten Mal noch kennt.

const std = @import("std");
const p = @import("pyrit");
const regions = @import("regions.zig");
const files = @import("files.zig");
const File = files.File;
const gpa = p.vault;
const Kinds = @This();

pub const most = p.inner - 2;
pub const most_facets = 8192;
/// Durchsichtig muss ein Stoff sein, bevor es Zellen gibt; so viele sind dafür vorgesehen
const first_clear = 3584;
const limits = [2]u16{ first_clear - 1, 4095 };
pub const Set = std.StaticBitSet(p.inner);
pub const Material = extern struct { tiles: [3]u32, kind: u32, glow: f32, clear: [3]f32, ior: f32, trait: p.Trait };
pub const Shape = extern struct {
    voxels: [4096]u16, // Stoffe ab 1, x + 16 (y + 16 z)
    light: f32,
    color: [3]f32,
    parts: u32, // 1: Undurchsichtiges, 2: Durchsichtiges, 0: leer
    solid: u32,
    liquid: u32, // siehe `Liquid`
    sway: [2]f32, // so weit trägt der Wind Fuß und Spitze; im Wasser eine Strömung
    flicker: f32, // wie unruhig das Licht ist
};
/// Dreieck in der Zelle, 0..1; Stoff ab 1
pub const Facet = extern struct { corners: [3][3]f32, stuff: u32 };
pub const Painter = extern struct {
    /// aus jedem Faden
    shape: *const fn (form: u32, out: *Shape) callconv(.c) void,
    /// Flüssigkeit allein, mit einer Höhe 0 .. 16 je Säule x + 16 z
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
/// Steigungen in 1/8 um 8 herum; beides hängt nur an den Zellen um die Ecke, darum passen Nachbarn zusammen.
/// rim: am Rand dünner Flüssigkeit statt der Höhe eine aus `rims`, zwei Bits je Ecke
const rims = [4]f32{ 0, 0.08, 0.03, -0.1 };
const Slope = packed struct(u64) { heights: u16, x: u16, z: u16, lava: bool, rim: u8 = 0, spare: u6 = 0, mark: bool = true };
pub const Lamp = struct { light: f32 = 0, color: [3]f32 = @splat(0), flicker: f32 = 0 };

size: u32,
painter: Painter,
known: []std.atomic.Value(u32), // je Form Nummer + 1, sobald alles über sie bekannt ist
planned: []u16, // je Form die Nummer, 0: noch keine
slopes: std.AutoHashMapUnmanaged(u64, u16) = .empty, // Nummern der `Slope`
of: []u64, // je Nummer die Form oder `Slope`
count: u16 = 0,
lock: std.atomic.Mutex = .unlocked, // für die Nummern
stocked: bool = false,
desk: std.atomic.Mutex = .unlocked, // für die Bilder: der Bildfaden wartet nie darauf, dass jemand Nummern vergibt
// je Nummer; 0 ist Luft
parts: []u8,
solid: []bool,
lamps: []Lamp,
sway: [][2]f32,
liquids: []Liquid,
voxels: []?*[4096]u16, // bis zur Anmeldung
awake: Set = .empty,
// Stoffe
stuffs: []Material,
index: []u16, // Stoff bei Pyrit, 0: noch keiner
next: [2]u16 = .{ 1 + special.len, first_clear }, // Undurchsichtiges, Durchsichtiges
users: std.ArrayList(std.ArrayList([2]u32)) = .empty, // je Kachel alle Stoffe und Seiten damit
home: std.ArrayList([2]u32) = .empty, // je Kachel Stoff und Seite, die das Bild haben
// Bilder der Kacheln, die ein Nebenfaden schon malt, bevor sie gebraucht werden
needs: p.Map(u16, []u32) = .empty, // je Zelle, die noch nicht angemeldet ist, ihre Kacheln
wishes: std.ArrayList(u32) = .empty, // unter `lock`
pressed: p.Map(u32, Painted) = .empty, // unter `lock`
pictures: p.Map(u32, Moving) = .empty, // unter `lock`, je Auftrag
ticket: u32 = 0,
baker: ?std.Thread = null,
baked: std.atomic.Value(bool) = .init(false), // der Nebenfaden ist fertig
quit: std.atomic.Value(bool) = .init(false),
// Datei
file: ?File = null,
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
        .sway = try gpa.alloc([2]f32, most + 1),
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
    @memset(q.sway, .{ 0, 0 });
    @memset(q.liquids, .{});
    @memset(q.voxels, null);
    @memset(q.index, 0);
    if (path.len != 0) q.table(path);
    return q;
}
/// Bevor der Renderer geht: Danach entsteht nichts mehr für ihn
pub fn halt(q: *Kinds, ctx: *p.Context) void {
    q.quit.store(true, .monotonic);
    if (q.baker) |t| t.join();
    q.baker = null;
    var done = q.pressed.valueIterator();
    while (done.next()) |x| if (x.* == .ready) p.pyr_free_prepared_texture(ctx, x.ready);
    q.pressed.clearRetainingCapacity();
    var left = q.pictures.valueIterator();
    while (left.next()) |x| switch (x.*) {
        .raw => |d| gpa.free(d),
        .done => |t| p.pyr_free_prepared_texture(ctx, t),
        else => {},
    };
    q.pictures.clearRetainingCapacity();
}
pub fn close(q: *Kinds) void {
    var needs = q.needs.valueIterator();
    while (needs.next()) |x| gpa.free(x.*);
    q.needs.deinit(gpa);
    q.pressed.deinit(gpa);
    q.pictures.deinit(gpa);
    q.wishes.deinit(gpa);
    if (q.file) |f| f.close();
    for (q.voxels) |v| if (v) |x| gpa.destroy(x);
    q.home.deinit(gpa);
    for (q.users.items) |*u| u.deinit(gpa);
    q.users.deinit(gpa);
    q.slopes.deinit(gpa);
    inline for (.{ "known", "planned", "of", "parts", "solid", "lamps", "sway", "liquids", "voxels", "stuffs", "index" }) |f| gpa.free(@field(q, f));
}

/// Liest die Nummern vom letzten Mal. Nur ein Spiel zur Zeit darf sie fortschreiben
fn table(q: *Kinds, path: []const u8) void {
    var buf: [4200]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return;
    const f = File.alone(name) orelse return;
    q.file = f;
    var seed: u64 = 0;
    if (f.read(std.mem.asBytes(&seed), 0) == 8 and seed != 0) {
        const n = f.read(std.mem.sliceAsBytes(q.of[1..])[0 .. most * 8], 8) / 8;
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
    if (!f.cut(0)) return;
    seed = files.chance() | 1;
    if (f.write(std.mem.asBytes(&seed), 0)) q.seed = seed;
}

/// Stoffe für Bewegtes, das seine Farben selbst mitbringt, ab 1; Reihenfolge wie in Shapes.java:
/// Haut, Schleim, Verzaubertes, Flammen, Blitze, Perlen
const special = [_]struct { emission: f32 = 0, trait: p.Trait }{
    .{ .trait = .{ .through = 0.3, .depth = 0.05, .stain = .{ 1.3, 0.7, 0.55 } } },
    .{ .trait = .{ .through = 0.6, .depth = 0.35, .stain = .{ 1, 1.1, 0.9 } } },
    .{ .trait = .{ .shimmer = 1, .stain = .{ 0.55, 0.24, 0.95 } } },
    .{ .emission = 4, .trait = .{ .flicker = 1 } },
    .{ .emission = 40, .trait = .{} },
    .{ .trait = .{ .film = 0.7 } },
};
/// Einmal, bevor es Zellen gibt
pub fn reserve(ctx: *p.Context) !void {
    for (first_clear..limits[1] + 1) |i| try check(p.pyr_set_material(ctx, @intCast(i), &.{ .color = .{ 0.5, 0.5, 0.5 }, .emission = 0, .kind = 1, .ior = 0 }));
    for (special, 1..) |s, i| {
        try check(p.pyr_set_material(ctx, @intCast(i), &.{ .color = .{ 0.5, 0.5, 0.5 }, .emission = s.emission }));
        try check(p.pyr_set_trait(ctx, @intCast(i), &s.trait));
    }
}

fn hold(q: *Kinds) void {
    files.seize(&q.lock);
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
    for (&heights, 0..) |*h, i| h.* = @intFromFloat(std.math.clamp(@round(patch.at((@as(f32, @floatFromInt(i & 15)) + 0.5) / 16, (@as(f32, @floatFromInt(i >> 4)) + 0.5) / 16) * 16), 0, 16));
    if (std.mem.max(u8, &heights) == 0) heights[120] = 1; // ganz leer gibt es nicht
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
        if (q.seed != 0 and !q.file.?.write(std.mem.asBytes(&form), 8 * @as(u64, k))) q.seed = 0;
        q.count = k;
        q.of[k] = form;
    }
    const v = try gpa.create([4096]u16);
    v.* = s.voxels;
    q.solid[k] = s.solid != 0;
    q.lamps[k] = .{ .light = s.light, .color = s.color, .flicker = s.flicker };
    q.sway[k] = s.sway;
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
            const rim = w.rim >> @intCast(2 * i) & 3;
            q.h[i] = if (rim != 0) rims[rim] else @as(f32, @floatFromInt((w.heights >> s & 15) + 1)) / 16;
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
        return @min(y, 1);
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
        // Dünnes läuft an der Luft aus: gerade Ränder enden fast bei null, Außenecken schneidet die Fläche ab.
        // Was zählt, sehen alle Zellen an der Ecke gleich
        var thin: f32 = 1;
        var wet: u32 = 0;
        var air: u32 = 0;
        for (v) |x| if (x > 0) {
            thin = @min(thin, x);
            wet += 1;
        } else if (x == 0) {
            air += 1;
        };
        if (air != 0 and thin <= 0.25) out.rim |= @as(u8, if (air > wet) 3 else if (air == wet) 2 else 1) << @intCast(2 * i);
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
    if (out.rim == 0xff) out.rim = 0x55; // eine Pfütze für sich
    if (l.level == 8 and out.heights == 0xdddd and out.rim == 0 and out.x == 0x8888 and out.z == 0x8888) return own;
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
/// Malt die Kacheln `tiles` und presst sie nach `out`
fn bake(q: *const Kinds, tiles: []const u32, out: []u8, threads: usize) !void {
    const plain = @as(usize, q.size) * q.size * 4;
    const bytes = p.pyr_texture_bytes(q.size, 1);
    const at_once = 64;
    const raw = try gpa.alloc(u8, 2 * plain * @min(tiles.len, at_once));
    defer gpa.free(raw);
    var from: usize = 0;
    while (from < tiles.len) : (from += at_once) {
        const k = @min(tiles.len - from, at_once);
        const color = raw[0 .. k * plain];
        const surface = raw[k * plain ..][0 .. k * plain];
        q.painter.bake(@intCast(k), tiles[from..].ptr, color.ptr, surface.ptr);
        var failed: std.atomic.Value(bool) = .init(false);
        regions.parallel(k, @min(k, threads), Press{ .size = q.size, .color = color, .surface = surface, .out = out[from * bytes ..], .bytes = bytes, .failed = &failed }, Press.run);
        if (failed.load(.monotonic)) return error.BadTexture;
    }
}
const Painted = union(enum) { work, ready: *p.Prepared, bad };
const Moving = union(enum) { raw: []u8, work, done: *p.Prepared, bad };
/// Ein gepresstes Bild soll auf die Karte; die Nummer des Auftrags. Danach fehlt noch `serve`
pub fn offer(q: *Kinds, data: []const u8) !u32 {
    const own = try gpa.dupe(u8, data);
    errdefer gpa.free(own);
    q.ticket += 1;
    files.seize(&q.desk);
    defer q.desk.unlock();
    try q.pictures.put(gpa, q.ticket, .{ .raw = own });
    return q.ticket;
}
/// Entsteht das Bild noch?
pub fn pending(q: *Kinds, ticket: u32) bool {
    files.seize(&q.desk);
    defer q.desk.unlock();
    const have = q.pictures.get(ticket) orelse return false;
    return have == .raw or have == .work;
}
/// Die Nummer des Bilds, sobald es da ist; 0: noch nicht, null: ging nicht
pub fn take(q: *Kinds, ctx: *p.Context, ticket: u32) !?u32 {
    files.seize(&q.desk);
    const have = q.pictures.get(ticket) orelse Moving.bad;
    if (have == .done or have == .bad) _ = q.pictures.remove(ticket);
    q.desk.unlock();
    switch (have) {
        .bad => return null,
        .done => |t| {
            var id: u32 = 0;
            errdefer p.pyr_free_prepared_texture(ctx, t);
            try check(p.pyr_add_prepared_texture(ctx, t, &id));
            return id;
        },
        else => {
            try q.serve(ctx); // der Nebenfaden könnte gerade aufgehört haben
            return 0;
        },
    }
}
/// Sorgt dafür, dass jemand die Aufträge abarbeitet
pub fn serve(q: *Kinds, ctx: *p.Context) !void {
    if (q.baker) |t| {
        if (!q.baked.load(.acquire)) return;
        t.join();
        q.baker = null;
    }
    q.baked.store(false, .monotonic);
    q.baker = try std.Thread.spawn(.{ .stack_size = 4 << 20 }, bakery, .{ q, ctx });
}
fn moving(q: *Kinds, ctx: *p.Context) bool {
    files.seize(&q.desk);
    var it = q.pictures.iterator();
    const next: ?struct { u32, []u8 } = while (it.next()) |e| {
        if (e.value_ptr.* == .raw) {
            const d = e.value_ptr.raw;
            e.value_ptr.* = .work;
            break .{ e.key_ptr.*, d };
        }
    } else null;
    q.desk.unlock();
    const x = next orelse return false;
    defer gpa.free(x[1]);
    var t: ?*p.Prepared = null;
    const good = p.pyr_prepare_texture(ctx, x[1].ptr, x[1].len, &t) == 0;
    files.seize(&q.desk);
    defer q.desk.unlock();
    q.pictures.putAssumeCapacity(x[0], if (good) .{ .done = t.? } else .bad);
    return true;
}
fn bakery(q: *Kinds, ctx: *p.Context) void {
    defer q.baked.store(true, .release);
    const bytes = p.pyr_texture_bytes(q.size, 1);
    if (!q.stocked) { // noch vor dem Betreten der Welt; ohne Vorrat geht es auch
        q.stocked = true;
        _ = p.pyr_stock_textures(ctx, q.size, 4096); // so viele Kacheln haben selbst große Packs kaum
    }
    while (!q.quit.load(.monotonic)) {
        files.gentle(5);
        files.seize(&q.desk);
        var some: [8]u32 = undefined;
        const n = @min(some.len, q.wishes.items.len);
        @memcpy(some[0..n], q.wishes.items[0..n]);
        q.wishes.replaceRangeAssumeCapacity(0, n, &.{});
        q.desk.unlock();
        if (n == 0) {
            if (q.moving(ctx)) continue;
            return;
        }
        const out = gpa.alloc(u8, bytes * n) catch return;
        defer gpa.free(out);
        // Was hier misslingt, malt `wake` selbst
        const good = if (q.bake(some[0..n], out, 4)) true else |_| false;
        for (some[0..n], 0..) |t, i| {
            var own: ?*p.Prepared = null;
            if (good and p.pyr_prepare_texture(ctx, out[i * bytes ..].ptr, bytes, &own) != 0) own = null;
            files.seize(&q.desk);
            defer q.desk.unlock();
            q.pressed.putAssumeCapacity(t, if (own) |x| .{ .ready = x } else .bad);
        }
    }
}
/// Sind alle Bilder der Zelle k gemalt? Sonst werden sie es nebenher
fn painted(q: *Kinds, k: u16, room: *[most_facets]Facet) !bool {
    const e = try q.needs.getOrPut(gpa, k);
    if (!e.found_existing) {
        errdefer _ = q.needs.remove(k);
        var tiles: std.ArrayList(u32) = .empty;
        defer tiles.deinit(gpa);
        const L = struct {
            fn add(x: *Kinds, list: *std.ArrayList(u32), m: u16) !void {
                if (m == 0 or x.index[m - 1] != 0) return;
                var s: Material = undefined;
                x.painter.stuff(m - 1, &s);
                if (s.kind != 1) for (s.tiles) |t| if (std.mem.indexOfScalar(u32, list.items, t) == null) try list.append(gpa, t);
            }
        };
        var last: u16 = 0;
        for (q.voxels[k].?) |m| if (m != last) {
            last = m;
            try L.add(q, &tiles, m);
        };
        if (!@as(Slope, @bitCast(q.of[k])).mark) for (room[0..q.painter.mesh(@intCast(q.of[k]), room)]) |f| try L.add(q, &tiles, @intCast(f.stuff));
        e.value_ptr.* = try tiles.toOwnedSlice(gpa);
    }
    var all = true;
    files.seize(&q.desk);
    defer q.desk.unlock();
    for (e.value_ptr.*) |t| {
        if (t < q.home.items.len and q.home.items[t][0] != 0) continue;
        if (q.pressed.get(t)) |x| {
            if (x == .work) all = false;
            continue;
        }
        all = false;
        try q.wishes.append(gpa, t);
        errdefer _ = q.wishes.pop();
        try q.pressed.put(gpa, t, .work);
    }
    return all;
}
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
    const bytes = p.pyr_texture_bytes(q.size, 1);
    // Das meiste liegt schon fertig auf der Karte
    const ready = try gpa.alloc(?*p.Prepared, n);
    defer gpa.free(ready);
    @memset(ready, null);
    defer for (ready) |x| p.pyr_free_prepared_texture(ctx, x);
    const place = try gpa.alloc(usize, n); // die übrigen in `rest`
    defer gpa.free(place);
    var left: std.ArrayList(u32) = .empty;
    defer left.deinit(gpa);
    try left.ensureTotalCapacity(gpa, n);
    {
        files.seize(&q.desk);
        defer q.desk.unlock();
        for (tiles.items, ready, place) |t, *x, *at| {
            const have = q.pressed.get(t) orelse Painted.bad;
            if (have != .work) _ = q.pressed.remove(t);
            if (have == .ready) {
                x.* = have.ready;
            } else {
                at.* = left.items.len;
                left.appendAssumeCapacity(t);
            }
        }
    }
    const rest = try gpa.alloc(u8, bytes * left.items.len);
    defer gpa.free(rest);
    if (left.items.len != 0) try q.bake(left.items, rest, 16);
    for (fresh.items) |m| {
        const s = q.stuffs[m - 1];
        const i = q.index[m - 1];
        try check(p.pyr_set_material(ctx, i, &.{ .color = if (s.kind == 0) .{ 0.5, 0.5, 0.5 } else s.clear, .emission = s.glow, .kind = s.kind, .ior = s.ior }));
        if (s.trait.through != 0 or s.trait.film != 0 or s.trait.flicker != 0) try check(p.pyr_set_trait(ctx, i, &s.trait));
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
            if (ready[j]) |x| {
                try check(p.pyr_set_prepared_texture(ctx, i, faces, x));
                ready[j] = null;
            } else try check(p.pyr_set_compressed_texture(ctx, i, faces, rest[place[j] * bytes ..].ptr, bytes));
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
        // Ganz Gefülltes lehnt Pyrit ab, etwa Laub ohne Lücken: das bleibt dann eben stehen
        if (h != 0 and (q.sway[k][0] != 0 or q.sway[k][1] != 0)) {
            _ = if (q.liquids[k].level != 0) p.pyr_set_current(ctx, h, q.sway[k][0], q.sway[k][1]) else p.pyr_set_sway(ctx, h, q.sway[k][0], q.sway[k][1]);
        }
        try check(p.pyr_set_field_cell(ctx, k, h));
        q.awake.set(k);
        gpa.destroy(q.voxels[k].?);
        q.voxels[k] = null;
        if (q.needs.fetchRemove(k)) |e| gpa.free(e.value);
    }
}
/// Flüssigkeit mit runder Oberfläche: nah ein Netz, fern ihre Voxel
fn prism(ctx: *p.Context, w: Slope, voxels: *const [4096]u16, out: *u32) !void {
    const patch = Patch.of(w);
    const n = 6; // Stücke je Kante
    // je Dreieck der Fläche bis zu zwei nach dem Schnitt am Boden, darunter dieselben als Boden; dazu die Wände
    const most_corners = (n * n * 2 * 2 * 2 + 4 * n * 2) * 3;
    var spots: [most_corners][3]f32 = undefined;
    var normals: [most_corners][3]f32 = undefined;
    var k: usize = 0;
    const Add = struct {
        const Corner = struct { at: V3, up: V3 };
        const V3 = @Vector(3, f32);
        fn cross(a: V3, b: V3) V3 {
            return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
        }
        /// Vieleck als Fächer; was keine Fläche hat, fehlt
        fn fan(to: *[most_corners][3]f32, up: *[most_corners][3]f32, at: *usize, list: []const Corner) void {
            for (1..@max(list.len, 2) - 1) |i| {
                const t = [3]Corner{ list[0], list[i], list[i + 1] };
                const area = cross(t[1].at - t[0].at, t[2].at - t[0].at);
                if (@reduce(.Add, area * area) < 1e-12) continue;
                for (t) |x| {
                    to[at.*] = x.at;
                    up[at.*] = x.up;
                    at.* += 1;
                }
            }
        }
        /// was von der Fläche über dem Boden liegt
        fn above(list: []const Corner, to: *[5]Corner) []const Corner {
            var len: usize = 0;
            for (list, 0..) |a, i| {
                const b = list[(i + 1) % list.len];
                if (a.at[1] >= 0) {
                    to[len] = a;
                    len += 1;
                }
                if ((a.at[1] > 0 and b.at[1] < 0) or (a.at[1] < 0 and b.at[1] > 0)) {
                    const t: V3 = @splat(a.at[1] / (a.at[1] - b.at[1]));
                    to[len] = .{ .at = a.at + (b.at - a.at) * t, .up = a.up + (b.up - a.up) * t };
                    to[len].at[1] = 0;
                    len += 1;
                }
            }
            return to[0..len];
        }
    };
    var top: [n + 1][n + 1]Add.Corner = undefined;
    for (0..n + 1) |j| for (0..n + 1) |i| {
        const x = @as(f32, @floatFromInt(i)) / n;
        const z = @as(f32, @floatFromInt(j)) / n;
        top[j][i] = .{ .at = .{ x, patch.at(x, z), z }, .up = patch.normal(x, z) };
        // an den Rändern stimmt die Steigung quer dazu nur an den Ecken: dort zählt deren Mittel
        const l: V = .{ patch.x[0], patch.x[1], patch.x[2], patch.x[3] };
        const m: V = .{ patch.z[0], patch.z[1], patch.z[2], patch.z[3] };
        const g: V = .{ (1 - x) * (1 - z), x * (1 - z), (1 - x) * z, x * z };
        if (i == 0 or i == n or j == 0 or j == n) {
            const dx = @reduce(.Add, l * g);
            const dz = @reduce(.Add, m * g);
            const len = @sqrt(dx * dx + dz * dz + 1);
            top[j][i].up = .{ -dx / len, 1 / len, -dz / len };
        }
    };
    for (0..n) |j| for (0..n) |i| for ([2][3]Add.Corner{ .{ top[j][i], top[j + 1][i], top[j + 1][i + 1] }, .{ top[j][i], top[j + 1][i + 1], top[j][i + 1] } }) |three| {
        var cut: [5]Add.Corner = undefined;
        const left = Add.above(&three, &cut);
        Add.fan(&spots, &normals, &k, left);
        var down: [5]Add.Corner = undefined;
        for (left, 0..) |x, o| down[left.len - 1 - o] = .{ .at = .{ x.at[0], 0, x.at[2] }, .up = .{ 0, -1, 0 } };
        Add.fan(&spots, &normals, &k, down[0..left.len]);
    };
    for ([4][3]f32{ .{ -1, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 }, .{ 0, 0, -1 } }, 0..) |m, side| for (0..n) |i| {
        // von oben gesehen gegen den Uhrzeiger
        const a, const b = switch (side) {
            0 => .{ top[i][0].at, top[i + 1][0].at },
            1 => .{ top[n][i].at, top[n][i + 1].at },
            2 => .{ top[n - i][n].at, top[n - i - 1][n].at },
            else => .{ top[0][n - i].at, top[0][n - i - 1].at },
        };
        const wall = [4]Add.Corner{ .{ .at = .{ a[0], 0, a[2] }, .up = m }, .{ .at = .{ b[0], 0, b[2] }, .up = m }, .{ .at = b, .up = m }, .{ .at = a, .up = m } };
        // eine Ecke unter dem Boden: die Wand endet, wo die Fläche ihn trifft
        if (a[1] > 0 and b[1] > 0) {
            Add.fan(&spots, &normals, &k, &wall);
        } else if (a[1] > 0 or b[1] > 0) {
            const t: Add.V3 = @splat(a[1] / (a[1] - b[1]));
            var foot = @as(Add.V3, a) + (@as(Add.V3, b) - @as(Add.V3, a)) * t;
            foot[1] = 0;
            Add.fan(&spots, &normals, &k, &if (a[1] > 0) .{ wall[0], .{ .at = foot, .up = m }, wall[3] } else .{ .{ .at = foot, .up = m }, wall[1], wall[2] });
        }
    };
    const m: [most_corners / 3]u16 = @splat(for (voxels) |x| {
        if (x != 0) break x;
    } else 1);
    try check(p.pyr_create_shape(ctx, &spots, @intCast(k), null, &normals, @intCast(k / 3), &m, voxels, out));
}
const V = @Vector(4, f32);
/// Weckt, was in `wanted` noch schläft, höchstens `limit`; wahr, wenn nichts mehr fehlt
/// So viele neue Zellen auf einmal: dann eilt es, und die Bilder entstehen gleich hier, sonst vorher nebenher
pub const at_once_most = 64;
const patience = 1; // ms, danach geht es im nächsten Bild weiter
pub fn dress(q: *Kinds, ctx: *p.Context, wanted: *const Set, limit: usize) !bool {
    var list: std.ArrayList(u16) = .empty;
    defer list.deinit(gpa);
    var missing = wanted.differenceWith(q.awake);
    missing.unset(0);
    if (missing.count() == 0) return true;
    var it = missing.iterator(.{});
    if (limit >= at_once_most) {
        while (it.next()) |k| {
            if (list.items.len == limit) break;
            try list.append(gpa, @intCast(k));
        }
    } else {
        const start = files.now();
        const room = try gpa.create([most_facets]Facet);
        defer gpa.destroy(room);
        var seen: usize = 0;
        while (it.next()) |k| : (seen += 1) {
            if (list.items.len == limit or seen == 8 * limit or files.now() - start > patience) break;
            if (try q.painted(@intCast(k), room)) try list.append(gpa, @intCast(k));
        }
        files.seize(&q.desk);
        const some = q.wishes.items.len != 0;
        q.desk.unlock();
        if (some) try q.serve(ctx);
        // In kleinen Stücken: eine einzige Zelle kann aus vielen Bildern und Dreiecken bestehen
        var done: usize = 0;
        while (done < list.items.len and (done == 0 or files.now() - start < 2 * patience)) {
            const until = @min(done + 2, list.items.len);
            try q.wake(ctx, list.items[done..until]);
            done = until;
        }
        return missing.count() == done;
    }
    if (list.items.len != 0) try q.wake(ctx, list.items);
    return missing.count() == list.items.len;
}
