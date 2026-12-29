//! Brücke zwischen Minecraft und Pyrit. Die Java-Seite liefert, wie jeder Blockzustand aussieht,
//! und die geladenen Chunks; was weiter weg liegt, kommt im Hintergrund aus den Regionsdateien
//! (nur gelesen). Alles liegt als Feld auf der GPU, ohne Stufen in der Ferne.
//!
//! Koordinaten: nach außen die von Minecraft, innen ab `base` und y ab 0, damit f32 genügt.
//! Alle Aufrufe von demselben Faden.

const std = @import("std");
const p = @import("pyrit");
const files = @import("files.zig");
comptime {
    _ = @import("paint.zig");
    _ = @import("atlas.zig");
    _ = @import("files.zig");
}
const regions = @import("regions.zig");
const sky = @import("sky.zig");
const Cache = @import("cache.zig");
const Kinds = @import("kinds.zig");
const Crowd = @import("crowd.zig");
const Rings = @import("rings.zig");
const Atlas = @import("atlas.zig");
const Data = Cache.Data;
const Allocator = std.mem.Allocator;
const tall = regions.tall;
const layers = tall / 16;
const V3 = @Vector(3, f32);

/// Regionen je Kante des Felds
const edge = 32;
/// So viele Abschnitte ändern sich je Bild höchstens
/// Wie viele Stücke in eine kurze Zeit passen, gelernt aus den letzten
const Pace = struct {
    each: f64 = 0.2, // ms
    const slice = 1.5; // ms; länger hält das Bild nicht darauf an
    fn step(q: *const Pace, most: usize) usize {
        return @intFromFloat(std.math.clamp(slice / q.each, 1, @as(f64, @floatFromInt(most))));
    }
    fn note(q: *Pace, n: usize, ms: f64) void {
        if (n == 0) return;
        const e = std.math.clamp(ms / @as(f64, @floatFromInt(n)), 1e-3, slice);
        q.each += (if (e > q.each) @as(f64, 0.5) else 0.1) * (e - q.each); // schnell vorsichtiger, langsam mutiger
    }
};
const live_step = 15; // Abschnitte auf einmal, danach entscheidet die Zeit; so wenige rechnet ein Faden allein
const bundle_ms = 50; // so lange sammelt sich, was im Bild noch nicht vermisst wird
const work_ms = 5; // so lange arbeitet der Nebenfaden je Bild an dem, was sich aufschieben lässt: auch die Karte hat danach daran zu tun
const frame_ms = 14; // so lange soll die Karte an einem Bild höchstens sitzen, samt allem, was nebenher entsteht
const far_step = 384;
/// Dunst je Block, wenn man so weit sieht, wie das Feld reicht
const clear_air = 0.00042;
/// So viele Blöcke, bevor sie in Sicht kommt, wird eine Region bei kurzer Sicht geholt
const ahead = 512;
/// PYR_RESET
const forget = 2;
/// So viel Grafikspeicher bleibt frei für das Spiel und die Texturen anderer
const spare = 900 << 20;

pub const State = extern struct { form: u32, full: u32, liquid: u32 };
/// Wie die Blöcke aussehen
pub const Look = extern struct {
    size: u32, // Kante einer Kachel
    form_count: u32,
    painter: Kinds.Painter,
    hash: u64, // über die Formen
    states: [*]const State,
    names: [*]const u8,
    table: [*]const u8, // Ordner für die Nummern
    state_count: u32,
    name_bytes: u32,
    table_bytes: u32,
    stone: u32, // eine volle Form: steht für Verborgenes
};
pub const View = extern struct {
    eye: [3]f64,
    forward: [3]f32,
    up: [3]f32,
    fov_y: f32,
    time: f32,
    sun: [3]f32,
    day: f32,
    budget_ms: f32,
    rain: f32,
    drops: f32,
    snowing: f32, // rain: wie bedeckt der Himmel ist, drops: ob es hier regnet, snowing: ob es schneit
    cold: f32,
    clouds: f32,
    flash: f32,
    ripple_count: u32,
    flash_at: [3]f64,
    ripples: ?[*]const p.Ripple,
}; // cold: ob Schnee liegen bliebe, flash: Blitz gerade, ripples: Ringe im Wasser, vom Auge aus
pub const Stats = extern struct { trace_ms: f32 = 0, filter_ms: f32 = 0, cpu_ms: f32 = 0, sections: u32 = 0, waiting: u32 = 0, regions_left: u32 = 0, free_mb: u32 = 0, bodies: u32 = 0, from_disk: u32 = 0, share: f32 = 1 };

const gpa = p.vault;
var message: [512]u8 = @splat(0);
var world: ?*World = null;
var crowd = Crowd{ .gpa = gpa };

fn check(rc: c_int) !void {
    try Kinds.check(rc);
}
fn say(comptime fmt: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintSentinel(&message, fmt, args, 0) catch {};
}
fn done(r: anyerror!void) c_int {
    r catch |e| {
        if (e == error.Pyrit) say("{s}", .{std.mem.span(p.pyr_error())}) else say("{s}", .{@errorName(e)});
        return 1;
    };
    return 0;
}
const now = files.now;
const rest = files.sleep;

const Lock = struct {
    m: std.atomic.Mutex = .unlocked,
    fn lock(l: *Lock) void {
        files.seize(&l.m);
    }
    fn unlock(l: *Lock) void {
        l.m.unlock();
    }
};

const Column = struct {
    sections: [layers]?*[4096]u16 = @splat(null), // Zellen, x + 16 (z + 16 y); null: Luft
    stood: std.StaticBitSet(layers) = .empty, // liegt im Feld, wenn auch vielleicht noch nicht im letzten Stand
    got: std.StaticBitSet(layers) = .empty, // schon übergeben; bis dahin gilt, was vorher dort zu sehen war
};
/// Übergebene Abschnitte, je Region eine Tabelle: Eine einzige würde beim Wachsen Hunderttausende auf einmal umräumen
const Shown = struct {
    const Table = p.Map([3]i32, Data);
    of: std.AutoArrayHashMapUnmanaged([2]i32, *Table) = .empty,
    n: usize = 0,

    fn region(at: [3]i32) [2]i32 {
        return .{ @divFloor(at[0], 32), @divFloor(at[2], 32) };
    }
    fn get(q: *const Shown, at: [3]i32) ?Data {
        return (q.of.get(region(at)) orelse return null).get(at);
    }
    fn contains(q: *const Shown, at: [3]i32) bool {
        return (q.of.get(region(at)) orelse return false).contains(at);
    }
    fn count(q: *const Shown) usize {
        return q.n;
    }
    fn fetchPut(q: *Shown, a: Allocator, at: [3]i32, d: Data) !?Table.KV {
        const e = try q.of.getOrPut(a, region(at));
        if (!e.found_existing) {
            errdefer _ = q.of.swapRemove(region(at));
            e.value_ptr.* = try a.create(Table);
            e.value_ptr.*.* = .empty;
        }
        const old = try e.value_ptr.*.fetchPut(a, at, d);
        q.n += @intFromBool(old == null);
        return old;
    }
    fn fetchRemove(q: *Shown, at: [3]i32) ?Table.KV {
        const t = q.of.get(region(at)) orelse return null;
        const old = t.fetchRemove(at) orelse return null;
        q.n -= 1;
        if (t.count() == 0) {
            t.deinit(gpa);
            gpa.destroy(t);
            _ = q.of.swapRemove(region(at));
        }
        return old;
    }
    const Iterator = struct {
        q: *const Shown,
        i: usize = 0,
        it: ?Table.Iterator = null,
        fn next(s: *Iterator) ?Table.Entry {
            while (true) {
                if (s.it) |*x| if (x.next()) |e| return e;
                if (s.i == s.q.of.count()) return null;
                s.it = s.q.of.values()[s.i].iterator();
                s.i += 1;
            }
        }
    };
    fn iterator(q: *const Shown) Iterator {
        return .{ .q = q };
    }
    fn clear(q: *Shown) void {
        for (q.of.values()) |t| {
            t.deinit(gpa);
            gpa.destroy(t);
        }
        q.of.clearRetainingCapacity();
        q.n = 0;
    }
};
const Made = Cache.Made;
/// Wer Chunks liefert, die es auf der Platte noch nicht gibt: pg_blocks aus Pyridgen
const Source = struct {
    blocks: ?*const fn (h: i64, cx: i32, cz: i32, nx: u32, nz: u32, ctx: *anyopaque, need: *const fn (*anyopaque, i32, i32) callconv(.c) c_int, sink: *const fn (*anyopaque, i32, i32, *const regions.Chunk) callconv(.c) c_int) callconv(.c) c_int = null,
    land: ?Rings.Land = null, // pg_land: nur die Landform, für die weite Ferne
    handle: i64 = 0,
    floor: usize = 0, // unterste Schicht der Dimension im Feld
};
const Lamps = std.ArrayList(p.Light);
/// Fertig gerechnet von einem Faden für die Ferne
const Batch = struct { made: std.ArrayList(Made) = .empty, used: Kinds.Set = .empty, lamps: p.Map([2]i32, Lamps) = .empty, next: usize = 0, region: [2]i32 = .{ 0, 0 }, state: enum { some, whole, old } = .some }; // whole: dabei bleibt es, old: besser als nichts

const World = struct {
    ctx: *p.Context,
    width: u32,
    height: u32,
    states: []State,
    names: regions.Names,
    base: [2]i32 = .{ 0, 0 }, // dieser Block liegt im Nullpunkt der Szene
    opened: bool = false,
    share: f32 = 1, // Strahlen je Bildpunkt entlang einer Kante
    fixed: bool = false, // vom Benutzer vorgegeben
    pace: f64 = 0, // Rechenzeit der letzten Bilder zusammen, ms
    traced: f64 = 0, // davon die Strahlen
    paced: u32 = 0,
    settled: bool = false, // die Umgebung stand schon einmal ganz als Dreiecke da
    laid: bool = false, // das Feld gibt es; `base` darf sich ändern, solange es leer ist
    kinds: Kinds,
    stone: u32,
    columns: p.Map([2]i32, *Column) = .empty,
    dirty: std.AutoArrayHashMapUnmanaged([3]i32, void) = .empty,
    fresh: std.AutoArrayHashMapUnmanaged([2]i32, u64) = .empty, // in `came`, aber noch nicht gebaut: bis wohin der Renderer kommen muss
    picture_ms: f32 = 8, // Strahlen und Filter, gemittelt
    starved: u8 = 0, // so viele Bilder lang kam `receive` nicht an die Reihe
    veil_at: f64 = 0,
    shown: Shown = .{}, // was gerade gilt; gehört uns
    lamp_layers: p.Map([2]i32, u32) = .empty, // in welchen Schichten einer Spalte `lamps` etwas hat (ohne y = -1)
    lamps: p.Map([3]i32, Lamps) = .empty, // je Abschnitt; y = -1: ganze Spalte aus der Ferne
    lit: ?[2]i32 = null,
    lamps_changed: bool = false,
    lamps_at: f64 = 0,
    bodies: u32 = 0,
    stats: Stats = .{},
    due: ?Due = null,
    near_pace: Pace = .{},
    far_pace: Pace = .{ .each = 0.03 },
    owing: bool = false, // `pyr_commit` steht noch aus
    urgent: bool = false, // im geladenen Gebiet hat sich etwas geändert
    committed: f64 = 0, // wann es zuletzt so weit war
    put_off: u32 = 0, // so oft hat es schon gewartet, weil das Spiel an der Reihe war
    told: Stats = .{}, // `stats`, wie sie zwischen zwei Bildern gelten
    // Himmel
    sun: V3 = @splat(0),
    painter: ?std.Thread = null,
    painted: std.atomic.Value(bool) = .init(false),
    canvas: ?[]u8 = null, // fertig für `pyr_set_packed_environment`
    paint_sun: V3 = @splat(0),
    dull: f32 = 0, // so bedeckt ist der gemalte Himmel
    paint_dull: f32 = 0,
    wet: f32 = 0,
    wet_time: f32 = 0,
    snow: f32 = 0, // was davon liegt
    aurora: f32 = 0,
    rings: std.ArrayList(p.Ripple) = .empty,
    // Ferne
    folder: []u8 = &.{},
    source: Source = .{},
    eye: [3]f64 = @splat(0), // da begann das Feld
    cache: Cache = .{},
    roof: bool = false, // die Dimension hat eine Decke und keinen Himmel
    haze: ?V3 = null, // eigenes Licht statt Himmel und Sonne
    workers: [4]?std.Thread = @splat(null),
    stop: std.atomic.Value(bool) = .init(false),
    look: std.ArrayList([2]i32) = .empty, // Regionen, für die noch niemand auf der Platte nachgesehen hat; die nächste zuletzt
    todo: std.ArrayList([2]i32) = .empty, // ebenso, zu rechnen aus den Dateien der Welt
    groups: std.ArrayList(Group) = .empty, // dasselbe, wenn erzeugt wird: ein Streifen am Stück
    raw: std.ArrayList(Raw) = .empty, // fertig geholt, noch nicht aufbereitet
    feeders: u32 = 0,
    patch: ?Patch = null, // zuerst: was den Spieler gerade umgibt
    patched: ?[2]i32 = null, // Chunk, um den herum das zuletzt geschah
    quick: []u32 = &.{}, // je Zustand, was `fill` braucht; 0: noch nicht gefragt
    busy: std.atomic.Value(u32) = .init(0),
    lock: Lock = .{},
    ready: std.ArrayList(*Batch) = .empty,
    full: bool = false, // kein Platz mehr für Ferne
    came: p.Map([2]i32, bool) = .empty, // Regionen, aus denen nichts mehr kommt; true: auch nicht mit einer anderen Quelle
    aged: p.Map([2]i32, void) = .empty, // hier steht noch ein älterer Stand
    at: [3]f64 = @splat(0), // das Auge im letzten Bild
    landed: u32 = 0, // Bilder, seit alles da ist
    wide: Rings = .{}, // weiter als das Feld
    atlas: Atlas = .{}, // was außerhalb davon gespeichert ist
    sorts: []Atlas.Sort = &.{},
    told_at: f64 = 0, // da erfuhren die Ringe zuletzt davon
    sight: i64 = 1 << 18, // so weit soll man sehen, in Blöcken; 0: nur, was das Spiel selbst geladen hat
    holed: p.Map([2]i32, void) = .empty, // davon zeigt das Feld erst einen Teil
    asked: p.Map([2]i32, void) = .empty, // Regionen, die seit `halt` gesucht werden
    sought: [2]f64 = @splat(0), // dort stand die Kamera dabei
    corner: [2]i32 = .{ 0, 0 }, // hier beginnt das Feld in der Welt; es zieht mit der Kamera
    next: ?[2]i32 = null, // dorthin zieht es gerade
    rested: f64 = 0, // seit wann die Ringe dafür bereitstehen
    shed: usize = 0, // bis hierher ist geräumt, was dabei wegfällt
    early: ?p.RenderStats = null,
    facing: [2]f32 = .{ 0, 0 }, // dorthin sieht die Kamera, waagrecht
    mapped: bool = false, // die Übersicht dieser Dimension ist angefangen
    trim: bool = false, // das Feld hält mehr, als man noch sehen soll
    stand: bool = false, // ohne Ferne: die Ringe bleiben, bis die Chunks des Spiels wieder im Feld sind
    mist: f32 = clear_air, // Dunst, der gerade gilt
    veiled: [2]i32 = .{ 0, 0 }, // Region der Kamera, als Ring 0 zuletzt angepasst wurde
    narrow: bool = false, // die Ringe sind neu auszurichten, sobald die Umgebung steht
    unveiled: bool = false, // seitdem kam Gelände dazu
    landing: bool = false, // noch steht ein Ladebildschirm davor: Bilder dürfen dauern

    fn create(width: u32, height: u32, look: *const Look) !*World {
        const w = try gpa.create(World);
        errdefer gpa.destroy(w);
        var made: ?*p.Context = null;
        try check(p.pyr_create(&.{ .cells = .{ 512, tall, 512 }, .width = width, .height = height }, &made));
        const ctx = made orelse return error.Pyrit;
        errdefer p.pyr_destroy(ctx);
        try Kinds.reserve(ctx);
        var hash = std.hash.Wyhash.init(4);
        const states = try gpa.dupe(State, look.states[0..look.state_count]);
        errdefer gpa.free(states);
        const sorts = try gpa.alloc(Atlas.Sort, states.len);
        errdefer gpa.free(sorts);
        for (states, sorts) |*s, *o| {
            o.* = switch (s.liquid >> 1) {
                1 => .cover,
                2 => .leaf,
                3 => .snow,
                4 => .water,
                else => .nothing,
            };
            s.liquid &= 1;
        }
        for ([_][]const u8{ look.names[0..look.name_bytes], std.mem.sliceAsBytes(states), std.mem.asBytes(&look.hash) }) |x| hash.update(x);
        const seen = hash.final();
        var path: [4200]u8 = undefined;
        const table = if (look.table_bytes != 0) try std.fmt.bufPrint(&path, "{s}/formen-{x:0>16}", .{ look.table[0..look.table_bytes], seen }) else "";
        @import("files.zig").calm();
        w.* = .{ .ctx = ctx, .width = width, .height = height, .sorts = sorts, .states = states, .names = try .open(gpa, look.names[0..look.name_bytes]), .kinds = try .open(look.size, look.painter, look.form_count, table), .stone = look.stone };
        try check(p.pyr_set_fog(ctx, 0.00042, 127, 90)); // Meeresspiegel: 63 + 64
        w.cache.look = seen ^ w.kinds.seed;
        return w;
    }
    fn destroy(w: *World) void {
        w.halt();
        w.wide.deinit();
        w.atlas.close();
        gpa.free(w.sorts);
        if (w.painter) |t| t.join();
        if (w.canvas) |x| gpa.free(x);
        w.kinds.halt(w.ctx);
        p.pyr_destroy(w.ctx);
        for (w.ready.items) |b| drop(b);
        w.ready.deinit(gpa);
        w.todo.deinit(gpa);
        w.look.deinit(gpa);
        w.came.deinit(gpa);
        w.fresh.deinit(gpa);
        w.asked.deinit(gpa);
        w.holed.deinit(gpa);
        w.aged.deinit(gpa);
        w.groups.deinit(gpa);
        w.raw.deinit(gpa);
        gpa.free(w.quick);
        var it = w.columns.valueIterator();
        while (it.next()) |c| free(c.*);
        w.columns.deinit(gpa);
        w.rings.deinit(gpa);
        var is = w.shown.iterator();
        while (is.next()) |e| e.value_ptr.free(gpa);
        w.shown.clear();
        w.shown.of.deinit(gpa);
        w.cache.close(gpa);
        var il = w.lamps.valueIterator();
        while (il.next()) |l| l.deinit(gpa);
        w.lamps.deinit(gpa);
        w.lamp_layers.deinit(gpa);
        w.dirty.deinit(gpa);
        w.names.deinit();
        gpa.free(w.states);
        w.kinds.close();
        gpa.free(w.folder);
        gpa.destroy(w);
    }
    fn clone(b: *const Batch) !*Batch {
        const x = try gpa.create(Batch);
        x.* = .{};
        errdefer drop(x);
        for (b.made.items) |m| try x.made.append(gpa, .{ .at = m.at, .data = try Data.copy(gpa, m.data.bytes) });
        var it = b.lamps.iterator();
        while (it.next()) |e| try x.lamps.put(gpa, e.key_ptr.*, try e.value_ptr.clone(gpa));
        return x;
    }
    fn drop(b: *Batch) void {
        for (b.made.items[b.next..]) |m| m.data.free(gpa);
        b.made.deinit(gpa);
        var it = b.lamps.valueIterator();
        while (it.next()) |l| l.deinit(gpa);
        b.lamps.deinit(gpa);
        gpa.destroy(b);
    }
    fn free(c: *Column) void {
        for (c.sections) |s| if (s) |x| gpa.destroy(x);
        gpa.destroy(c);
    }

    // -------------------------------------------------------- Ort

    /// Legt das Feld um die Kamera; danach stimmt `base`
    fn open(w: *World, eye: [3]f64) !void {
        for (&w.base, &w.corner, [2]f64{ eye[0], eye[2] }) |*b, *c, e| {
            b.* = @as(i32, @intFromFloat(@round(e / 1024))) * 1024;
            c.* = b.* - edge * 256;
        } // auch die breitesten Zellen passen
        try w.lay();
        try check(p.pyr_slide_field(w.ctx, &.{ -edge * 256, 0, -edge * 256 }));
        w.opened = true;
        w.eye = eye;
        w.at = eye;
        try w.seek(eye);
        if (w.wide.open()) {
            w.wide.keep = false;
            try w.widen();
            _ = try w.wide.veil(w.ctx, eye, Known{ .w = w }, std.math.inf(f64));
        } else w.narrow = true;
    }
    /// Ringe um das Feld: was sie zeigen, kennt nur die Weltgenerierung
    fn widen(w: *World) !void {
        w.unveiled = true;
        w.narrow = false;
        if (w.source.land == null and !w.atlas.some.load(.monotonic)) return w.wide.halt();
        w.told_at = now();
        if (w.roof or !w.opened or w.sight == 0 and !w.stand) return w.wide.clear(w.ctx);
        const L = struct {
            fn cell(c: *anyopaque, state: u16) anyerror!u16 {
                const q: *World = @ptrCast(@alignCast(c));
                return q.kinds.number(q.states[@min(q.states.len - 1, state)].full);
            }
        };
        try w.wide.plan(w.ctx, .{ .land = w.source.land, .atlas = &w.atlas, .handle = w.source.handle, .floor = @intCast(w.source.floor), .kinds = &w.kinds, .ctx = w, .cell = L.cell }, w.base, w.height, w.at, w.facing, Known{ .w = w });
    }
    /// Fängt an, die ganze gespeicherte Welt zu überblicken
    fn chart(w: *World, eye: [3]f64) !void {
        w.mapped = true;
        if (w.roof or !w.cache.on()) return; // unter einer Decke sieht man nicht weit
        const a = &w.atlas;
        a.close();
        a.look = w.cache.look ^ std.hash.Wyhash.hash(1, std.mem.sliceAsBytes(w.sorts));
        a.names = &w.names;
        a.sorts = w.sorts;
        a.snow = w.names.look("minecraft:snow_block", &.{});
        try a.open(w.folder, w.cache.folder, eye);
    }
    const Known = struct {
        w: *const World,
        pub fn has(k: @This(), r: [2]i32) bool {
            return k.w.came.contains(r) and !k.w.holed.contains(r) and !k.w.fresh.contains(r);
        }
        pub fn leaves(k: @This(), r: [2]i32) bool {
            return k.w.leaves(r);
        }
        pub fn stands(k: @This(), chunk: [2]i32) bool {
            const c = k.w.columns.get(chunk) orelse return false;
            return c.stood.count() == layers; // vorher fehlt davon noch etwas im Feld
        }
    };
    /// Je weiter alles steht, desto klarer ist die Luft: am Rand bleibt gleich viel zu sehen
    fn clearUp(w: *World, dt: f32) !void {
        if (w.roof) return;
        const base: f32 = if (w.haze == null) clear_air else 0.0004;
        const to = base * @as(f32, @floatCast(edge * 256 / w.wide.reach));
        if (@abs(to / w.mist - 1) < 0.01) return;
        w.mist *= @exp(@log(to / w.mist) * std.math.clamp(1.5 * dt, 0, 1));
        try check(if (w.haze == null) p.pyr_set_fog(w.ctx, w.mist, 127, 90) else p.pyr_set_fog(w.ctx, w.mist, 0, 10_000));
    }
    fn lay(w: *World) !void {
        if (w.laid) return;
        const blank = try gpa.alloc(u32, Kinds.most);
        defer gpa.free(blank);
        @memset(blank, 0);
        try check(p.pyr_open_field(w.ctx, &.{ -edge * 256, 0, -edge * 256 }, &.{ edge * 512, tall, edge * 512 }, blank.ptr, @intCast(blank.len)));
        w.laid = true;
        const full = try w.kinds.number(w.stone);
        if (full != 0) try w.kinds.wake(w.ctx, &.{full});
    }
    /// Räumt das Feld. `stay`: die geladenen Chunks bleiben und kommen am neuen Ort wieder hinein
    fn empty(w: *World, stay: bool) !void {
        w.halt();
        for (w.ready.items) |b| drop(b);
        w.ready.clearRetainingCapacity();
        var places: std.ArrayList([3]u32) = .empty;
        defer places.deinit(gpa);
        var it = w.shown.iterator();
        while (it.next()) |e| if (e.value_ptr.bytes.len != 0) if (w.place(e.key_ptr.*)) |q| try places.append(gpa, q);
        const packs = try gpa.alloc(?[*]const u8, places.items.len);
        defer gpa.free(packs);
        @memset(packs, null);
        if (packs.len != 0) {
            try check(p.pyr_set_sections(w.ctx, places.items.ptr, packs.ptr, @intCast(packs.len), 0));
            try check(p.pyr_commit(w.ctx, null));
        }
        it = w.shown.iterator();
        while (it.next()) |e| e.value_ptr.free(gpa);
        w.shown.clear();
        w.came.clearRetainingCapacity();
        w.fresh.clearRetainingCapacity();
        w.holed.clearRetainingCapacity();
        w.aged.clearRetainingCapacity();
        w.cache.forget();
        var il = w.lamps.valueIterator();
        while (il.next()) |l| l.deinit(gpa);
        w.lamps.clearRetainingCapacity();
        w.lamp_layers.clearRetainingCapacity();
        w.lamps_changed = true;
        w.lit = null;
        w.dirty.clearRetainingCapacity();
        w.opened = false;
        w.next = null;
        w.settled = false;
        w.full = false;
        var ic = w.columns.iterator();
        while (ic.next()) |e| if (stay) {
            e.value_ptr.*.stood = .empty;
            for (0..layers) |y| try w.dirty.put(gpa, .{ e.key_ptr[0], @intCast(y), e.key_ptr[1] }, {});
        } else free(e.value_ptr.*);
        if (!stay) w.columns.clearRetainingCapacity();
    }
    fn local(w: *const World, at: [3]f64) [3]f32 {
        return .{ @floatCast(at[0] - @as(f64, @floatFromInt(w.base[0]))), @floatCast(at[1] + 64), @floatCast(at[2] - @as(f64, @floatFromInt(w.base[1]))) };
    }
    /// Stelle eines Abschnitts (Minecraft: x, z; y ab 0) im Feld
    fn place(w: *const World, q: [3]i32) ?[3]u32 {
        const x = q[0] - @divExact(w.corner[0], 16);
        const z = q[2] - @divExact(w.corner[1], 16);
        if (x < 0 or z < 0 or x >= edge * 32 or z >= edge * 32 or q[1] < 0 or q[1] >= layers) return null;
        return .{ @intCast(x), @intCast(q[1]), @intCast(z) };
    }

    /// `mark` steht für alles, wovon das Erzeugte abhängt
    fn feed(w: *World, source: Source, mark: u64) !void {
        w.halt();
        w.wide.halt(); // fragt noch die alte
        if (w.cache.made != mark) try w.wide.clear(w.ctx);
        w.source = source;
        const was = w.cache.made;
        w.cache.made = mark;
        if (!w.opened) return;
        if (was != mark) {
            // Etwas anderes erzeugt vielleicht anderes Gelände: was steht, bleibt, bis sein Ersatz fertig ist
            if (was != 0) {
                for (w.ready.items) |b| b.state = .old; // vielleicht steht schon ein Teil davon
                var it = w.came.keyIterator();
                while (it.next()) |r| try w.aged.put(gpa, r.*, {});
            }
            w.came.clearRetainingCapacity();
            w.fresh.clearRetainingCapacity();
        }
        try w.seek(w.eye);
        w.narrow = true;
    }
    fn enter(w: *World, folder: []const u8, cache: []const u8, roof: bool, haze: ?*const [3]f32) !void {
        try w.empty(false);
        try w.wide.clear(w.ctx);
        w.atlas.close();
        w.mapped = false;
        try check(p.pyr_commit(w.ctx, null));
        w.mist = if (haze == null) clear_air else 0.0004;
        gpa.free(w.folder);
        w.folder = &.{};
        w.folder = try gpa.dupe(u8, folder);
        try w.cache.at(gpa, cache, roof);
        w.roof = roof;
        w.landing = true;
        w.landed = 0;
        w.haze = if (haze) |h| h.* else null;
        w.sun = @splat(0); // neu malen
        try check(p.pyr_set_ambient(w.ctx, &.{ 0, 0, 0 }));
        if (w.haze == null) return check(p.pyr_set_fog(w.ctx, 0.00042, 127, 90));
        try check(p.pyr_set_sun(w.ctx, &.{ 0, 1, 0 }, &.{ 0, 0, 0 }));
        try w.glow(w.haze.?);
        try check(p.pyr_set_fog(w.ctx, if (roof) 0.006 else 0.0004, 0, 10_000)); // überall gleich dicht
    }

    /// Licht von überall; wandert mit der Gegend, z. B. zwischen den Biomen des Nethers
    fn glow(w: *World, h: V3) !void {
        const map = try gpa.alloc([4]f32, 64 * 64);
        defer gpa.free(map);
        for (map, 0..) |*q, i| {
            // Ohne Dach: dunkler Rand, das Licht kommt weich von oben
            const up = sky.direction(64, i % 64, i / 64)[1];
            const c = h * @as(V3, @splat(if (w.roof) 1 else 0.3 + 7 * @exp((up - 1) * 6)));
            q.* = .{ c[0], c[1], c[2], 1 };
        }
        try check(p.pyr_set_environment(w.ctx, 64, @ptrCast(map.ptr)));
        // Unter dem Dach des Nethers kommt vom Himmel nichts an
        if (w.roof) try check(p.pyr_set_ambient(w.ctx, &@as([3]f32, h * @as(V3, @splat(0.95)))));
        w.haze = h;
    }

    // -------------------------------------------------------- geladene Chunks

    /// `states`: 4096 Zustände, x + 16 (z + 16 y); null: alles `one`
    fn section(w: *World, at: [3]i32, states: ?*const [4096]u16, one: u16) !void {
        if (at[1] < 0 or at[1] >= layers) return;
        const e = try w.columns.getOrPut(gpa, .{ at[0], at[2] });
        if (!e.found_existing) {
            errdefer _ = w.columns.remove(.{ at[0], at[2] });
            const c = try gpa.create(Column);
            c.* = .{};
            e.value_ptr.* = c;
            // die Nachbarn hatten hier noch keinen Rand
            for ([_][2]i32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| if (w.columns.contains(.{ at[0] + d[0], at[2] + d[1] })) {
                for (0..layers) |y| try w.dirty.put(gpa, .{ at[0] + d[0], @intCast(y), at[2] + d[1] }, {});
            };
        }
        const c = e.value_ptr.*;
        const y: usize = @intCast(at[1]);
        const n = w.states.len;
        // was über der Decke des Abschnitts flüssig ist, macht die oberste Lage voll
        const above: ?*const [4096]u16 = if (y + 1 < layers) c.sections[y + 1] else null;
        var cells: [4096]u16 = undefined;
        var any = false;
        for (&cells, 0..) |*o, i| {
            const s = w.states[@min(n - 1, if (states) |x| x[i] else one)];
            var form = s.form;
            if (s.full != form) {
                const wet = if (i + 256 < 4096) w.states[@min(n - 1, if (states) |x| x[i + 256] else one)].liquid != 0 else if (above) |a| w.kinds.parts[a[i + 256 - 4096]] & 2 != 0 else false;
                if (wet) form = s.full;
            }
            o.* = try w.kinds.number(form);
            any = any or o.* != 0;
        }
        const first = !c.got.isSet(y);
        c.got.set(y);
        w.urgent = w.urgent or !first;
        const old = c.sections[y];
        if (if (old) |x| std.mem.eql(u16, x, &cells) else !any) {
            if (first or !w.shown.contains(at)) try w.dirty.put(gpa, at, {});
            return;
        }
        if (any) {
            const to = old orelse try gpa.create([4096]u16);
            // an welchen Rändern hat sich etwas geändert?
            var side: [6]bool = @splat(old == null);
            if (old != null) for (0..16) |j| for (0..16) |k| {
                inline for (.{ 16 * (j + 16 * k), 15 + 16 * (j + 16 * k), j + 16 * k, j + 16 * (k + 240), j + 256 * k, j + 16 * (15 + 16 * k) }, 0..) |i, a| side[a] = side[a] or to[i] != cells[i];
            };
            to.* = cells;
            c.sections[y] = to;
            try w.neighbours(at, side);
        } else {
            gpa.destroy(old.?);
            c.sections[y] = null;
            try w.neighbours(at, @splat(true));
        }
        try w.dirty.put(gpa, at, {});
    }
    /// -x +x -y +y -z +z
    fn neighbours(w: *World, at: [3]i32, side: [6]bool) !void {
        for ([6][3]i32{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, -1 }, .{ 0, 0, 1 } }, side) |d, s| {
            const q = [3]i32{ at[0] + d[0], at[1] + d[1], at[2] + d[2] };
            if (s and q[1] >= 0 and q[1] < layers and w.columns.contains(.{ q[0], q[2] })) try w.dirty.put(gpa, q, {});
        }
    }
    /// Der Chunk ist nicht mehr geladen; zu sehen bleibt er
    fn leave(w: *World, x: i32, z: i32) !void {
        // was noch aussteht, zuerst
        var list: [layers][3]i32 = undefined;
        var n: usize = 0;
        for (0..layers) |y| {
            const q = [3]i32{ x, @intCast(y), z };
            if (w.opened and w.dirty.swapRemove(q)) {
                list[n] = q;
                n += 1;
            }
        }
        if (n != 0) _ = try w.show(list[0..n], std.math.maxInt(usize));
        if (w.columns.fetchRemove(.{ x, z })) |e| free(e.value);
    }

    const Packing = struct {
        w: *World,
        at: []const [3]i32,
        out: []Data,
        lamps: []Lamps,
        same: []bool,
        used: *[p.inner / 64]std.atomic.Value(u64),
        failed: *std.atomic.Value(bool),
        fn run(q: Packing, i: usize) void {
            q.one(i) catch q.failed.store(true, .monotonic);
        }
        fn one(q: Packing, i: usize) !void {
            const w = q.w;
            const at = q.at[i];
            const mid = w.columns.get(.{ at[0], at[2] }) orelse {
                q.same[i] = true;
                return;
            };
            const y: usize = @intCast(at[1]);
            if (!mid.got.isSet(y)) {
                q.same[i] = true;
                return;
            }
            var pad: [18 * 18 * 18]u16 = @splat(0); // x + 18 (z + 18 y)
            if (mid.sections[y]) |s| {
                for (0..16) |j| for (0..16) |k| @memcpy(pad[1 + 18 * (k + 1 + 18 * (j + 1)) ..][0..16], s[16 * (k + 16 * j) ..][0..16]);
                for ([9]usize{ 4, 0, 1, 2, 3, 5, 6, 7, 8 }) |c| {
                    const dx = @as(i32, @intCast(c % 3)) - 1;
                    const dz = @as(i32, @intCast(c / 3)) - 1;
                    const column = if (c == 4) mid else w.columns.get(.{ at[0] + dx, at[2] + dz });
                    const nx: usize = if (dx == 0) 16 else 1;
                    const nz: usize = if (dz == 0) 16 else 1;
                    const tx: usize = @intCast(@max(0, dx * 16 + 1)); // Anfang im Rand, innen ab 1
                    const tz: usize = @intCast(@max(0, dz * 16 + 1));
                    const fx: usize = if (dx < 0) 15 else 0;
                    const fz: usize = if (dz < 0) 15 else 0;
                    for (0..18) |j| {
                        if (c == 4 and j != 0 and j != 17) continue;
                        const sy = y * 16 + j; // eins zu hoch, damit es nie negativ ist
                        const known = if (column) |x| (if (sy >= 1 and sy <= tall) x.sections[(sy - 1) / 16] else null) else null;
                        for (0..nz) |k| {
                            const to = tx + 18 * (tz + k + 18 * j);
                            if (known) |x| {
                                @memcpy(pad[to..][0..nx], x[fx + 16 * (fz + k + 16 * ((sy - 1) % 16)) ..][0..nx]);
                            } else if (column == null) {
                                // Zu nicht geladenen Nachbarn hin gilt der Rand als verbaut: sie kommen gleich oder sind Ferne
                                for (pad[to..][0..nx], 0..) |*o, u| {
                                    const own = @min(16, @max(1, tx + u)) + 18 * (@min(16, @max(1, tz + k)) + 18 * j);
                                    o.* = if (w.kinds.solid[pad[own]] or w.kinds.liquids[pad[own]].level != 0) pad[own] else 0;
                                }
                            }
                        }
                    }
                }
            }
            // Je Reihe entlang x ein Bit je Zelle: Nachbarn vergleichen heißt dann nur schieben
            const RowBits = struct {
                solid: u32 = 0,
                clear: u32 = 0,
                wet: u32 = 0,
                some: u32 = 0,
                special: u32 = 0,
                fn of(k: *const Kinds, cell: u16) @This() {
                    const parts = k.parts[cell];
                    return .{
                        .solid = @intFromBool(k.solid[cell]),
                        .clear = @intFromBool(parts & 2 != 0),
                        .wet = @intFromBool(parts == 2),
                        .some = @intFromBool(cell != 0),
                        .special = @intFromBool(cell != 0 and (k.liquids[cell].level != 0 or k.lamps[cell].light > 0)),
                    };
                }
            };
            var rows: [18 * 18]RowBits = @splat(.{});
            var prior: u16 = 0;
            var kind = RowBits.of(&w.kinds, 0);
            for (&rows, 0..) |*o, r| for (pad[18 * r ..][0..18], 0..) |cell, x| {
                if (cell != prior) {
                    prior = cell;
                    kind = .of(&w.kinds, cell);
                }
                const n: u5 = @intCast(x);
                o.solid |= kind.solid << n;
                o.clear |= kind.clear << n;
                o.wet |= kind.wet << n;
                o.some |= kind.some << n;
                o.special |= kind.special << n;
            };
            var v: p.Section = undefined;
            for (0..16) |j| for (0..16) |z| {
                const r = 1 + z + 18 * (1 + j);
                var shut = [2]u32{ ~@as(u32, 0), ~@as(u32, 0) }; // ringsum verbaut: für Festes, für Wasser
                shut[0] &= rows[r].solid << 1 & rows[r].solid >> 1;
                shut[1] &= (rows[r].solid | rows[r].clear) << 1 & (rows[r].solid | rows[r].clear) >> 1;
                for ([4]usize{ r - 1, r + 1, r - 18, r + 18 }) |n| {
                    shut[0] &= rows[n].solid;
                    shut[1] &= rows[n].solid | rows[n].clear;
                }
                const wet = rows[r].wet;
                const hidden = rows[r].some & ((wet & shut[1]) | (~wet & shut[0]));
                const RowCells = @Vector(16, u16);
                const cells: RowCells = pad[1 + 18 * r ..][0..16].*;
                const drowned: @Vector(16, bool) = @bitCast(@as(u16, @truncate((hidden & wet) >> 1)));
                const buried: @Vector(16, bool) = @bitCast(@as(u16, @truncate((hidden & ~wet) >> 1)));
                const to = v[16 * j + 256 * z ..][0..16];
                to.* = @select(u16, buried, @as(RowCells, @splat(p.unseen)), @select(u16, drowned, cells | @as(RowCells, @splat(p.inner)), cells));
                var todo = (rows[r].special & ~hidden) >> 1 & 0xffff;
                while (todo != 0) : (todo &= todo - 1) {
                    const x: usize = @ctz(todo);
                    const a = 1 + x + 18 * r;
                    const cell = pad[a];
                    if (w.kinds.liquids[cell].level != 0) {
                        var here: [9]u16 = undefined;
                        var over: [9]u16 = undefined;
                        for (&here, &over, 0..) |*e, *f, m| {
                            const b = a - 19 + m % 3 + 18 * (m / 3);
                            e.* = pad[b];
                            f.* = pad[b + 324];
                        }
                        to[x] = try w.kinds.slope(&here, &over);
                    }
                    if (w.kinds.lamps[cell].light > 0) try q.lamps[i].append(gpa, w.lamp(cell, .{ at[0] * 16 + @as(i32, @intCast(x)), at[1] * 16 + @as(i32, @intCast(j)), at[2] * 16 + @as(i32, @intCast(z)) }));
                }
            };
            var room: [p.section_bytes]u8 align(8) = undefined;
            const n = p.pyr_pack_section(w.kinds.parts.ptr, @intCast(w.kinds.parts.len - 1), &v, &room);
            if (w.shown.get(at)) |old| {
                if (std.mem.eql(u8, old.bytes, room[0..n])) {
                    q.same[i] = true;
                    return;
                }
            }
            if (n == 0) return;
            var last: u16 = 0;
            for (v) |k| if (k != last) {
                last = k;
                const c = k & (p.inner - 1);
                if (k == p.unseen or c == 0) continue;
                const bit = @as(u64, 1) << @intCast(c & 63);
                if (q.used[c >> 6].load(.monotonic) & bit == 0) _ = q.used[c >> 6].fetchOr(bit, .monotonic);
            };
            q.out[i] = try .copy(gpa, room[0..n]);
        }
    };
    fn lamp(w: *const World, cell: u16, at: [3]i32) p.Light {
        const s = w.kinds.lamps[cell];
        return .{ .position = .{ @as(f32, @floatFromInt(at[0] - w.base[0])) + 0.5, @as(f32, @floatFromInt(at[1])) + 0.7, @as(f32, @floatFromInt(at[2] - w.base[1])) + 0.5 }, .intensity = s.light, .color = s.color, .flicker = s.flicker };
    }
    /// Packt Abschnitte geladener Chunks und übergibt, was sich geändert hat
    /// Höchstens `stuffs` neue Stoffe; falsch: im nächsten Bild noch einmal
    fn show(w: *World, at: []const [3]i32, stuffs: usize) !bool {
        const n = at.len;
        const out = try gpa.alloc(Data, n);
        defer gpa.free(out);
        @memset(out, .{});
        const same = try gpa.alloc(bool, n);
        defer gpa.free(same);
        @memset(same, false);
        const lamps = try gpa.alloc(Lamps, n);
        defer gpa.free(lamps);
        @memset(lamps, .empty);
        var failed: std.atomic.Value(bool) = .init(false);
        var used: [p.inner / 64]std.atomic.Value(u64) = @splat(.init(0));
        regions.parallel(n, if (n < 16) 1 else 8, Packing{ .used = &used, .w = w, .at = at, .out = out, .lamps = lamps, .same = same, .failed = &failed }, Packing.run);
        if (failed.load(.monotonic)) return error.OutOfMemory;
        var want: Kinds.Set = .empty;
        for (&want.masks, &used) |*a, *b| a.* = b.load(.monotonic);
        if (!try w.kinds.dress(w.ctx, &want, stuffs)) {
            // Zu viel Neues für ein Bild: Der Rest der Stoffe kommt mit dem nächsten, und dann auch dies hier
            for (out, lamps) |d, *l| {
                d.free(gpa);
                l.deinit(gpa);
            }
            for (at) |q| try w.dirty.put(gpa, q, {});
            return false;
        }
        var k: usize = 0;
        for (at, out, same, lamps) |q, d, s, *l| {
            if (l.items.len != 0 or w.lamps.contains(q)) {
                const layer = try w.lamp_layers.getOrPut(gpa, .{ q[0], q[2] });
                if (!layer.found_existing) layer.value_ptr.* = 0;
                layer.value_ptr.* |= @as(u32, 1) << @intCast(q[1]);
                const e = try w.lamps.getOrPut(gpa, q);
                if (e.found_existing) {
                    const old = e.value_ptr;
                    if (old.items.len != l.items.len or !std.mem.eql(u8, std.mem.sliceAsBytes(old.items), std.mem.sliceAsBytes(l.items))) w.lamps_changed = true;
                    old.deinit(gpa);
                } else w.lamps_changed = true;
                e.value_ptr.* = l.*;
            }
            if (s) continue;
            out[k] = d;
            lamps[k] = undefined;
            k += 1;
        }
        // `at` ohne die unveränderten
        const places = try gpa.alloc([3]i32, k);
        defer gpa.free(places);
        k = 0;
        for (at, same) |q, s| if (!s) {
            places[k] = q;
            k += 1;
        };
        try w.give(places, out[0..k], false);
        for (at) |q| if (w.columns.get(.{ q[0], q[2] })) |c| c.stood.set(@intCast(q[1]));
        return true;
    }
    /// Übergibt gepackte Abschnitte; `data` gehört danach der Welt
    fn give(w: *World, at: []const [3]i32, data: []const Data, quiet: bool) !void {
        if (at.len == 0) return;
        const places = try gpa.alloc([3]u32, at.len);
        defer gpa.free(places);
        const packs = try gpa.alloc(?[*]const u8, at.len);
        defer gpa.free(packs);
        var old: std.ArrayList(Data) = .empty;
        defer {
            for (old.items) |x| x.free(gpa);
            old.deinit(gpa);
        }
        var k: usize = 0;
        for (at, data) |q, d| {
            const s = (if (w.leaves(.{ @divFloor(q[0], 32), @divFloor(q[2], 32) })) null else w.place(q)) orelse {
                d.free(gpa);
                continue;
            };
            places[k] = s;
            packs[k] = if (d.bytes.len != 0) d.bytes.ptr else null;
            k += 1;
            if (try w.shown.fetchPut(gpa, q, d)) |e| try old.append(gpa, e.value);
        }
        w.stats.sections = @intCast(w.shown.count());
        if (k != 0) try check(p.pyr_set_sections(w.ctx, places.ptr, packs.ptr, @intCast(k), @intFromBool(quiet)));
    }

    // -------------------------------------------------------- Ferne

    fn halt(w: *World) void {
        w.stop.store(true, .release);
        for (&w.workers) |*t| if (t.*) |x| {
            x.join();
            t.* = null;
        };
        w.stop.store(false, .release);
        w.look.clearRetainingCapacity();
        w.todo.clearRetainingCapacity();
        w.groups.clearRetainingCapacity();
        for (w.raw.items) |*q| q.deinit();
        w.raw.clearRetainingCapacity();
        w.feeders = 0;
        w.patch = null;
        w.patched = null;
        w.asked.clearRetainingCapacity();
    }
    /// Reicht die Sicht nicht einmal bis zum Rand des Felds?
    fn short(w: *const World) bool {
        return w.sight < edge * 256;
    }
    /// So weit stehen in jede Richtung Chunks des Spiels; dahinter sähe man in sie hinein. 0: noch keine
    fn loaded(w: *const World, eye: [3]f64) f32 {
        const c = [2]i32{ @intFromFloat(@floor(eye[0] / 16)), @intFromFloat(@floor(eye[2] / 16)) };
        var least: f64 = std.math.inf(f64);
        for ([4][2]i32{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } }) |d| {
            var n: i32 = 0;
            while (n < 512 and w.columns.contains(.{ c[0] + d[0] * (n + 1), c[1] + d[1] * (n + 1) })) n += 1;
            const axis: usize = if (d[0] != 0) 0 else 1;
            const side: i32 = if (d[axis] > 0) c[axis] + n + 1 else c[axis] - n;
            least = @min(least, @abs(@as(f64, @floatFromInt(side * 16)) - eye[2 * axis]));
        }
        return if (least < 32) 0 else @floatCast(least - 1);
    }
    /// Liegt etwas von der Region in Sicht oder kurz davor?
    fn wants(w: *const World, r: [2]i32, eye: [2]f64) bool {
        if (!w.short()) return true;
        if (w.sight == 0) return false;
        var d: f64 = 0;
        for (r, eye) |a, e| {
            const from = @as(f64, @floatFromInt(a)) * 512;
            const x = @max(0, from - e, e - from - 512);
            d += x * x;
        }
        const far = @as(f64, @floatFromInt(w.sight)) + ahead;
        return d < far * far;
    }
    /// Bei kurzer Sicht kommen die Regionen erst, wenn man sich ihnen nähert
    fn further(w: *World, eye: [3]f64) !void {
        if (!w.opened or !w.short() and std.math.isFinite(w.sought[0]) or w.sight == 0 or w.quick.len != w.states.len or w.folder.len == 0 and w.source.blocks == null) return;
        const at = [2]f64{ eye[0], eye[2] };
        if (@max(@abs(at[0] - w.sought[0]), @abs(at[1] - w.sought[1])) < ahead / 4) return;
        w.sought = at;
        var list: std.ArrayList([2]i32) = .empty;
        defer list.deinit(gpa);
        for (0..edge) |j| for (0..edge) |i| {
            const r = w.regionAt(i, j);
            if (w.came.contains(r) or w.asked.contains(r) or !w.wants(r, at)) continue;
            if (w.source.blocks != null or w.saved(r) or w.cache.made != 0) try list.append(gpa, r) else try w.came.put(gpa, r, false);
        };
        if (list.items.len == 0) return;
        for (list.items) |r| try w.asked.put(gpa, r, {});
        w.lock.lock();
        const idle = w.busy.load(.monotonic) == 0 and w.look.items.len + w.todo.items.len + w.groups.items.len + w.raw.items.len == 0;
        if (!idle) {
            defer w.lock.unlock();
            try w.look.appendSlice(gpa, list.items);
            return w.arrange(eye);
        }
        w.lock.unlock(); // dann hören alle gerade auf oder haben es schon
        for (&w.workers) |*t| if (t.*) |x| {
            x.join();
            t.* = null;
        };
        try w.look.appendSlice(gpa, list.items);
        w.arrange(eye);
        for (&w.workers) |*t| t.* = try std.Thread.spawn(.{}, work, .{w});
    }
    /// Liegt die Region hinter dem Feld, sobald es weitergezogen ist?
    fn leaves(w: *const World, r: [2]i32) bool {
        const to = w.next orelse return false;
        for (r, to) |a, b| if (a * 512 < b or a * 512 >= b + edge * 512) return true;
        return false;
    }
    /// Das Feld zieht mit der Kamera: hinten fallen Regionen weg, vorn kommen welche dazu, dazwischen
    /// rührt sich nichts. `off`: so weit ist sie von der Mitte weg
    fn wander(w: *World, off: f64) !void {
        if (w.next == null) {
            if (off <= 1536) return;
            var to: [2]i32 = undefined;
            for (&to, [2]f64{ w.at[0], w.at[2] }) |*a, e| a.* = @as(i32, @intFromFloat(@round(e / 1024))) * 1024 - edge * 256;
            w.next = to;
            w.shed = 0;
            w.rested = 0;
            w.narrow = true;
            return;
        }
        // Was gleich wegfällt, vertreten erst die Ringe; ist jemand zu schnell dafür, geht es auch so
        if (w.wide.open() and off < 4096 and !w.wide.full and (w.narrow or !w.wide.standing())) return;
        const start = now();
        if (w.rested == 0) {
            w.rested = start;
            w.unveiled = true;
        }
        if (off < 4096 and start - w.rested < 300) return; // erst sind sie zu sehen, dann geht das Alte
        if (!try w.drain(start + 1)) return;
        for (&w.corner, w.next.?) |*c, n| c.* = n;
        w.next = null;
        try check(p.pyr_slide_field(w.ctx, &.{ w.corner[0] - w.base[0], 0, w.corner[1] - w.base[1] }));
        w.sought = @splat(std.math.inf(f64)); // vorn fehlt jetzt etwas
        w.unveiled = true;
        w.narrow = true;
    }
    /// Nimmt aus dem Feld, was beim Weiterziehen herausfällt, Reihe für Reihe bis `until`. Wahr: alles ist draußen
    fn drain(w: *World, until: f64) !bool {
        var places: std.ArrayList([3]u32) = .empty;
        defer places.deinit(gpa);
        var old: std.ArrayList(Data) = .empty;
        defer {
            for (old.items) |d| d.free(gpa);
            old.deinit(gpa);
        }
        var all = false;
        while (true) {
            const nth = w.shed / 32;
            if (nth == edge * edge) {
                all = true;
                break;
            }
            const r = w.regionAt(nth % edge, nth / edge);
            if (!w.leaves(r)) {
                w.shed = (nth + 1) * 32;
                continue;
            }
            if (now() > until) break;
            const j: i32 = @intCast(w.shed % 32);
            for (0..32) |i| {
                const x = r[0] * 32 + @as(i32, @intCast(i));
                const z = r[1] * 32 + j;
                w.douse(.{ x, -1, z });
                if (w.lamp_layers.fetchRemove(.{ x, z })) |lit| {
                    var some = lit.value;
                    while (some != 0) : (some &= some - 1) w.douse(.{ x, @ctz(some), z });
                }
                for (0..layers) |y| {
                    const q = [3]i32{ x, @intCast(y), z };
                    const e = w.shown.fetchRemove(q) orelse continue;
                    try old.append(gpa, e.value);
                    if (e.value.bytes.len != 0) if (w.place(q)) |s| try places.append(gpa, s);
                }
            }
            w.shed += 1;
            if (j != 31) continue;
            _ = w.came.remove(r);
            _ = w.fresh.swapRemove(r);
            _ = w.holed.remove(r);
            _ = w.aged.remove(r);
            _ = w.asked.remove(r);
            w.unveiled = true;
        }
        if (places.items.len == 0) return all;
        const packs = try gpa.alloc(?[*]const u8, places.items.len);
        defer gpa.free(packs);
        @memset(packs, null);
        try check(p.pyr_set_sections(w.ctx, places.items.ptr, packs.ptr, @intCast(packs.len), 1));
        return all;
    }
    fn douse(w: *World, q: [3]i32) void {
        var e = w.lamps.fetchRemove(q) orelse return;
        e.value.deinit(gpa);
        w.lamps_changed = true;
    }
    /// Weit weg vom Nullpunkt der Szene würden Koordinaten ungenau: dann rückt er nach, zwischen zwei Bildern
    fn recenter(w: *World) !void {
        if (!w.opened) return;
        var by: [3]i32 = @splat(0);
        var far = false;
        for ([2]f64{ w.at[0], w.at[2] }, w.base, [2]usize{ 0, 2 }) |e, b, k| {
            const d = e - @as(f64, @floatFromInt(b));
            far = far or @abs(d) > 16384;
            by[k] = @as(i32, @intFromFloat(@round(d / 1024))) * 1024;
        }
        if (!far) return;
        var s: p.RenderStats = undefined;
        try check(p.pyr_finish_render(w.ctx, &s));
        w.early = s;
        try check(p.pyr_move_origin(w.ctx, &by));
        w.base[0] += by[0];
        w.base[1] += by[2];
    }
    fn regionAt(w: *const World, i: usize, j: usize) [2]i32 {
        return .{ @divExact(w.corner[0], 512) + @as(i32, @intCast(i)), @divExact(w.corner[1], 512) + @as(i32, @intCast(j)) };
    }
    /// Beim Betreten kommt zuerst ein kleines Stück um den Spieler: ganze Regionen dauern länger, als jemand warten
    /// will. Sie lösen es ab, wenn sie fertig sind. Nur mit `lock` oder ohne Arbeiter
    fn close(w: *World, eye: [3]f64) void {
        if (!w.landing or w.source.blocks == null) return;
        const c = [2]i32{ @intFromFloat(@floor(eye[0] / 16)), @intFromFloat(@floor(eye[2] / 16)) };
        if (w.patched) |q| if (@abs(q[0] - c[0]) <= 1 and @abs(q[1] - c[1]) <= 1) return;
        w.patched = c;
        var x = Patch{ .at = c };
        for (&x.regions, 0..) |*o, i| {
            const r = [2]i32{ @divFloor(c[0] + @as(i32, if (i & 1 == 0) -Patch.wide else Patch.wide), 32), @divFloor(c[1] + @as(i32, if (i & 2 == 0) -Patch.wide else Patch.wide), 32) };
            const twice = for (x.regions[0..i]) |q| {
                if (q != null and std.meta.eql(q.?, r)) break true;
            } else false;
            if (!twice and !(w.came.get(r) orelse false)) o.* = r;
        }
        w.patch = x;
    }
    /// Sammelt die Regionen um `eye`, die es gibt, und fängt an
    fn seek(w: *World, eye: [3]f64) !void {
        w.halt();
        if (w.folder.len == 0 and w.source.blocks == null or !w.opened) return;
        w.sought = .{ eye[0], eye[2] };
        for (0..edge) |j| for (0..edge) |i| {
            const r = w.regionAt(i, j);
            if (!w.wants(r, w.sought)) continue;
            if (w.came.get(r)) |whole| {
                if (whole) continue;
                _ = w.came.remove(r);
            }
            if (w.source.blocks != null or w.saved(r) or w.cache.made != 0) try w.look.append(gpa, r) else try w.came.put(gpa, r, false);
        };
        if (w.quick.len != w.states.len) {
            gpa.free(w.quick);
            w.quick = &.{};
            w.quick = try gpa.alloc(u32, w.states.len);
            @memset(w.quick, 0);
        }
        for (w.look.items) |r| try w.asked.put(gpa, r, {});
        w.arrange(eye);
        w.close(eye);
        w.stats.regions_left = @intCast(w.pending());
        for (&w.workers) |*t| t.* = try std.Thread.spawn(.{}, work, .{w});
    }
    /// Hat die Welt für diese Region eine Datei?
    fn saved(w: *const World, r: [2]i32) bool {
        var path: [4200]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&path, "{s}/r.{d}.{d}.mca", .{ w.folder, r[0], r[1] }, 0) catch return false;
        return w.folder.len != 0 and files.stamp(name) != null;
    }
    /// Sieht auf der Platte nach. Was fehlt oder veraltet ist, wird vorgemerkt
    fn search(w: *World, r: [2]i32) !void {
        var old = false;
        if (w.cache.on() and w.kinds.seed != 0) {
            if (try w.recall(r, w.cache.key(w.folder, r))) |b| {
                // Ohne Quelle fehlt vielleicht noch, was nur sie weiß; der Schlüssel nennt sie, also ist es ganz
                b.state = .whole;
                return w.offer(b, r);
            }
            if (try w.recall(r, null)) |b| {
                b.state = .old;
                w.offer(b, r);
                old = true;
            }
        }
        const makes = w.source.blocks != null;
        // Kommt die Quelle noch, rechnet erst sie es neu
        if (!makes and (old and w.cache.made != 0 or !w.saved(r))) return;
        w.lock.lock();
        defer w.lock.unlock();
        if (!makes) {
            try w.todo.append(gpa, r);
            return std.mem.sort([2]i32, w.todo.items, w.eye, Order.more);
        }
        const bit = @as(u8, 1) << @intCast((r[0] & 1) + 2 * (r[1] & 3));
        const g = Group{ .at = .{ r[0] >> 1, r[1] >> 2 }, .mask = bit, .old = old };
        // Was den Spieler umgibt, einzeln: so steht es am schnellsten da
        if (g.d(w.eye) > 1600 * 1600) for (w.groups.items) |*x| if (x.at[0] == g.at[0] and x.at[1] == g.at[1] and x.old == old and x.d(w.eye) > 1600 * 1600) {
            x.mask |= bit;
            return std.mem.sort(Group, w.groups.items, w.eye, Group.more);
        };
        try w.groups.append(gpa, g);
        std.mem.sort(Group, w.groups.items, w.eye, Group.more);
    }
    /// Die nächsten zuletzt
    fn arrange(w: *World, eye: [3]f64) void {
        w.eye = eye;
        std.mem.sort([2]i32, w.look.items, eye, Order.more);
        std.mem.sort([2]i32, w.todo.items, eye, Order.more);
        std.mem.sort(Group, w.groups.items, eye, Group.more);
    }
    const Order = struct {
        fn d(e: [3]f64, r: [2]i32) f64 {
            const x = @as(f64, @floatFromInt(r[0] * 512 + 256)) - e[0];
            const z = @as(f64, @floatFromInt(r[1] * 512 + 256)) - e[2];
            return x * x + z * z;
        }
        fn more(e: [3]f64, a: [2]i32, b: [2]i32) bool {
            return d(e, a) > d(e, b);
        }
    };
    /// 2 x 4 Regionen, die am Stück erzeugt werden: so rechnet der Dienst ihre gemeinsamen Ränder nur einmal
    const Group = struct {
        at: [2]i32,
        mask: u8,
        old: bool = false, // hier steht schon etwas: das Neue eilt nicht so wie das, was ganz fehlt
        /// Die Regionen darin: x, z der ersten und wie viele
        fn span(g: Group) [4]i32 {
            const across: [2]bool = .{ g.mask & 0x55 != 0, g.mask & 0xAA != 0 };
            var first: i32 = 3;
            var last: i32 = 0;
            for (0..4) |i| if (g.mask >> @intCast(2 * i) & 3 != 0) {
                first = @min(first, @as(i32, @intCast(i)));
                last = @max(last, @as(i32, @intCast(i)));
            };
            return .{ g.at[0] * 2 + @intFromBool(!across[0]), g.at[1] * 4 + first, @as(i32, @intFromBool(across[0])) + @intFromBool(across[1]), last - first + 1 };
        }
        fn d(g: Group, e: [3]f64) f64 {
            const s = g.span();
            const x = @as(f64, @floatFromInt(s[0] * 512 + s[2] * 256)) - e[0];
            const z = @as(f64, @floatFromInt(s[1] * 512 + s[3] * 256)) - e[2];
            return x * x + z * z;
        }
        fn more(e: [3]f64, a: Group, b: Group) bool {
            return a.rank(e) > b.rank(e);
        }
        fn rank(g: Group, e: [3]f64) f64 {
            return @sqrt(g.d(e)) + @as(f64, if (g.old) 3000 else 0);
        }
    };
    const Patch = struct {
        const wide = 14; // Chunks in jede Richtung: worauf `Arrival` wartet und der Rand, den das braucht
        at: [2]i32,
        regions: [4]?[2]i32 = @splat(null),
    };
    /// Die Blöcke einer Region, fertig zum Aufbereiten
    const Raw = struct {
        some: bool = false, // nur ein Stück davon
        q: Patchwork,
        there: []bool,
        r: [2]i32,
        key: u64,
        fn init(r: [2]i32, key: u64) !Raw {
            const there = try gpa.alloc(bool, 36 * 36);
            errdefer gpa.free(there);
            @memset(there, false);
            return .{ .q = try .init(), .there = there, .r = r, .key = key };
        }
        fn deinit(q: *Raw) void {
            q.q.deinit();
            gpa.free(q.there);
        }
    };
    /// Aus rohen Blöcken wird ein Stück Ferne, das der Bildfaden abholt
    fn finishRaw(w: *World, q: *Raw) void {
        defer q.deinit();
        const b = w.finish(q) catch return orelse return;
        if (q.some) {
            b.state = .old;
            w.offer(b, q.r);
        } else if (w.landing) {
            // erst zeigen, dann schreiben
            const x = clone(b) catch return;
            w.offer(b, q.r);
            defer drop(x);
            if (w.cache.on() and w.kinds.seed != 0) w.keep(x, q.r, q.key) catch {};
        } else w.offer(w.store(b, q.r, q.key), q.r);
    }
    const feeders_most = 1; // mehr Streifen zugleich verdrängen einander die Kacheln
    fn work(w: *World) void {
        while (!w.stop.load(.acquire)) {
            files.gentle(5);
            w.lock.lock();
            const waiting = w.ready.items.len;
            var raw: ?Raw = null;
            var group: ?Group = null;
            var r: ?[2]i32 = null;
            var look: ?[2]i32 = null;
            var patch: ?Patch = null;
            if (waiting < 4) {
                if (w.raw.items.len != 0) raw = w.raw.orderedRemove(0) else if (w.patch) |x| {
                    patch = x;
                    w.patch = null;
                } else if (w.feeders < feeders_most and w.groups.items.len != 0) {
                    group = w.groups.pop();
                    w.feeders += 1;
                } else {
                    look = w.look.pop();
                    if (look == null) r = w.todo.pop();
                }
            }
            const left = w.busy.load(.monotonic) + w.look.items.len + w.todo.items.len + w.groups.items.len + w.raw.items.len + w.feeders + @intFromBool(w.patch != null);
            const some = raw != null or group != null or r != null or look != null or patch != null;
            if (some) _ = w.busy.fetchAdd(1, .monotonic);
            w.lock.unlock();
            if (!some) {
                if (left == 0) return;
                rest(5);
                continue;
            }
            defer _ = w.busy.fetchSub(1, .monotonic);
            if (raw) |*q| {
                w.finishRaw(q);
            } else if (patch) |x| {
                w.piece(x) catch {};
            } else if (group) |g| {
                w.gather(g) catch {}; // was fehlt, fehlt eben
                w.lock.lock();
                w.feeders -= 1;
                w.lock.unlock();
            } else if (look) |x| {
                w.search(x) catch {};
            } else w.offer(w.fetch(r.?) catch continue orelse continue, r.?);
        }
    }
    /// Was noch aussteht; nur mit `lock` oder ohne Arbeiter
    fn pending(w: *const World) usize {
        var n: usize = w.look.items.len + w.todo.items.len + w.raw.items.len + w.ready.items.len + @intFromBool(w.patch != null) + w.busy.load(.monotonic);
        for (w.groups.items) |g| n += @popCount(g.mask);
        return n;
    }
    /// Reicht eine fertige Region an den Faden mit der Grafikkarte
    fn offer(w: *World, b: *Batch, r: [2]i32) void {
        b.region = r;
        for (b.made.items) |m| {
            var v: p.Section = undefined;
            p.pyr_unpack_section(m.data.bytes.ptr, &v);
            var last: u16 = 0;
            for (v) |k| if (k != last) {
                last = k;
                if (k != p.unseen) b.used.set(k & (p.inner - 1));
            };
        }
        b.used.unset(0);
        if (!(w.kinds.learn(&b.used) catch false)) return drop(b);
        w.lock.lock();
        defer w.lock.unlock();
        w.ready.append(gpa, b) catch drop(b);
    }
    /// Holt das Stück um den Spieler, soweit davon noch gar nichts bekannt ist
    fn piece(w: *World, x: Patch) !void {
        const f = w.source.blocks orelse return;
        var t: Taker = undefined;
        try t.init(w);
        defer t.deinit();
        const n = 2 * Patch.wide + 1;
        const from = [2]i32{ x.at[0] - Patch.wide, x.at[1] - Patch.wide };
        var any = false;
        for (x.regions, t.parts[0..4]) |o, *q| {
            const r = o orelse continue;
            if (w.cache.on() and w.kinds.seed != 0) if (try w.recall(r, null)) |b| {
                drop(b);
                continue;
            };
            var left: i32 = 1;
            for (from, r) |a, b| left *= @min(a + n, b * 32 + 34) - @max(a, b * 32 - 2);
            q.* = .{ .r = r, .left = @intCast(left), .some = true };
            any = true;
        }
        if (any) _ = f(w.source.handle, from[0], from[1], n, n, &t, Taker.need, Taker.sink);
    }
    /// Holt einen Streifen: was es schon gibt von der Platte, den Rest aus der Weltgenerierung
    fn gather(w: *World, g: Group) !void {
        var t: Taker = undefined;
        try t.init(w);
        defer t.deinit();
        for (&t.parts, 0..) |*q, i| if (g.mask >> @intCast(i) & 1 != 0) {
            const r = [2]i32{ g.at[0] * 2 + @as(i32, @intCast(i & 1)), g.at[1] * 4 + @as(i32, @intCast(i >> 1)) };
            const key = if (w.cache.on() and w.kinds.seed != 0) w.cache.key(w.folder, r) else 0;
            q.* = .{ .r = r, .key = key, .left = 36 * 36 };
        };
        const f = w.source.blocks orelse return;
        const s = g.span();
        _ = f(w.source.handle, s[0] * 32 - 2, s[1] * 32 - 2, @intCast(s[2] * 32 + 4), @intCast(s[3] * 32 + 4), &t, Taker.need, Taker.sink);
    }
    /// Aus den Dateien der Welt gerechnet
    fn fetch(w: *World, r: [2]i32) !?*Batch {
        // Solange die Quelle noch fehlt, ist es vielleicht nicht alles: das merkt sich niemand
        if (!w.cache.on() or w.kinds.seed == 0 or w.cache.made != 0) return w.region(r, 0);
        const key = w.cache.key(w.folder, r);
        return w.store(try w.region(r, key) orelse return null, r, key);
    }
    /// Liegt es auf der Platte, muss es nicht auch noch im Speicher liegen
    fn store(w: *World, b: *Batch, r: [2]i32, key: u64) *Batch {
        if (!w.cache.on() or w.kinds.seed == 0) return b;
        w.keep(b, r, key) catch return b;
        const x = (w.recall(r, key) catch null) orelse return b;
        drop(b);
        return x;
    }
    fn keep(w: *World, b: *Batch, r: [2]i32, key: u64) !void {
        var lamps: std.ArrayList(Cache.Lamp) = .empty;
        defer lamps.deinit(gpa);
        const off = w.offset(r);
        var it = b.lamps.iterator();
        while (it.next()) |e| for (e.value_ptr.items) |l| {
            var o = l;
            o.position[0] -= off[0];
            o.position[2] -= off[1];
            try lamps.append(gpa, .{ .chunk = e.key_ptr.*, .light = o });
        };
        try w.cache.store(gpa, r, key, b.made.items, lamps.items);
    }
    fn recall(w: *World, r: [2]i32, key: ?u64) !?*Batch {
        const f = try w.cache.load(gpa, r, key) orelse return null;
        const b = try gpa.create(Batch);
        b.* = .{};
        errdefer drop(b);
        try b.made.ensureTotalCapacity(gpa, f.entries.len);
        for (f.entries) |e| b.made.appendAssumeCapacity(.{ .at = e.at, .data = f.data(e) });
        const off = w.offset(r);
        for (f.lamps) |l| {
            const e = try b.lamps.getOrPut(gpa, l.chunk);
            if (!e.found_existing) e.value_ptr.* = .empty;
            var o = l.light;
            o.position[0] += off[0];
            o.position[2] += off[1];
            try e.value_ptr.append(gpa, o);
        }
        return b;
    }
    fn offset(w: *const World, r: [2]i32) [2]f32 {
        return .{ @floatFromInt(r[0] * 512 - w.base[0]), @floatFromInt(r[1] * 512 - w.base[1]) };
    }
    const rim = 32; // so viel vom Nachbarn: genug für `reach`
    const reach = 24; // so weit dringt der Blick von außen seitlich in Höhlen
    const n_ = 512 + 2 * rim;
    /// Verteilt Chunks auf die Regionen eines Streifens; jeder kommt genau einmal
    const Taker = struct {
        w: *World,
        s: *regions.Scratch,
        chunk: *regions.Chunk,
        parts: [8]struct { r: [2]i32 = .{ 0, 0 }, key: u64 = 0, left: u32 = 0, some: bool = false, raw: ?Raw = null } = @splat(.{}),
        failed: bool = false,
        fn init(t: *Taker, w: *World) !void {
            const s = try regions.Scratch.create(gpa);
            errdefer s.destroy(gpa);
            t.* = .{ .w = w, .s = s, .chunk = try gpa.create(regions.Chunk) };
        }
        fn deinit(t: *Taker) void {
            for (&t.parts) |*q| if (q.raw) |*x| x.deinit();
            t.s.destroy(gpa);
            gpa.destroy(t.chunk);
        }
        fn need(c: *anyopaque, x: i32, z: i32) callconv(.c) c_int {
            const t: *Taker = @ptrCast(@alignCast(c));
            const wanted = for (&t.parts) |*q| {
                if (q.left != 0 and @abs(2 * (x - q.r[0] * 32) - 31) < 36 and @abs(2 * (z - q.r[1] * 32) - 31) < 36) break true;
            } else false;
            if (!wanted or t.failed) return 0;
            if (!(t.s.read(t.w.folder, x, z, &t.w.names, t.chunk) catch false)) return 1;
            t.place(x, z, t.chunk, 0);
            return 0;
        }
        fn sink(c: *anyopaque, x: i32, z: i32, blocks: *const regions.Chunk) callconv(.c) c_int {
            const t: *Taker = @ptrCast(@alignCast(c));
            t.place(x, z, blocks, t.w.source.floor);
            return @intFromBool(!t.failed and !t.w.stop.load(.monotonic));
        }
        fn place(t: *Taker, x: i32, z: i32, blocks: *const regions.Chunk, floor: usize) void {
            const w = t.w;
            for (&t.parts) |*q| {
                const cx = x - q.r[0] * 32 + 2;
                const cz = z - q.r[1] * 32 + 2;
                if (q.left == 0 or cx < 0 or cz < 0 or cx >= 36 or cz >= 36) continue;
                if (q.raw == null) q.raw = Raw.init(q.r, q.key) catch return t.fail();
                const raw = &q.raw.?;
                raw.some = q.some;
                w.fill(&raw.q, @intCast(cx), @intCast(cz), blocks, floor) catch return t.fail();
                raw.there[@intCast(cx + 36 * cz)] = true;
                q.left -= 1;
                if (q.left != 0) continue;
                // fertig: aufbereiten kann es ein anderer Faden
                while (!w.stop.load(.monotonic)) {
                    w.lock.lock();
                    defer w.lock.unlock();
                    if (w.raw.items.len < 2) {
                        w.raw.append(gpa, raw.*) catch return t.fail();
                        q.raw = null;
                        break;
                    }
                    // Holt gerade niemand ab, nimmt auch kein anderer Faden mehr etwas an. Beim Verlassen der Welt wartet
                    // der Bildfaden auf den Server und der auf uns: also selbst fertig machen statt zu warten
                    if (w.ready.items.len >= 4) {
                        w.lock.unlock();
                        defer w.lock.lock();
                        w.finishRaw(raw);
                        q.raw = null;
                        break;
                    }
                    w.lock.unlock();
                    rest(3);
                    w.lock.lock();
                }
            }
        }
        fn fail(t: *Taker) void {
            t.failed = true;
        }
    };
    const lanes = 48; // 36 Chunks zu 16 Bit und an beiden Seiten leere, damit Schieben nie in die Nachbarzeile läuft
    const Row = @Vector(lanes / 4, u64);
    const Bits = []align(8) u16;
    /// Eine Region samt Rand als Nummern und Bitmasken, Zeilen entlang x
    const Patchwork = struct {
        g: []u16, // x + n (y + tall z); unberührte Seiten sind Luft und kosten nichts
        solid: Bits,
        wet: Bits, // enthält Wasser
        free: Bits, // vom Himmel her zu sehen
        top: usize = 0, // ab hier ist alles Luft
        const pages = p.empty; // nur dort ist alles leer
        fn init() !Patchwork {
            const g = try pages.alloc(u16, n_ * n_ * tall);
            errdefer pages.free(g);
            const m = try pages.alignedAlloc(u16, .@"8", 3 * lanes * tall * n_);
            const l = lanes * tall * n_;
            return .{ .g = g, .solid = m[0..l], .wet = @alignCast(m[l .. 2 * l]), .free = @alignCast(m[2 * l ..]) };
        }
        fn deinit(q: *Patchwork) void {
            pages.free(q.g);
            pages.free(@as(Bits, q.solid.ptr[0 .. 3 * lanes * tall * n_]));
        }
        inline fn lane(cx: usize, y: usize, z: usize) usize {
            return 4 + cx + lanes * (y + tall * z);
        }
        const Line = [lanes / 4]u64; // ein Vektor wäre im Speicher länger als sein Inhalt
        inline fn row(m: Bits, y: usize, z: usize) Row {
            return @as(*const Line, @ptrCast(@alignCast(m[lanes * (y + tall * z) ..].ptr))).*;
        }
        inline fn put(m: Bits, y: usize, z: usize, r: Row) void {
            @as(*Line, @ptrCast(@alignCast(m[lanes * (y + tall * z) ..].ptr))).* = r;
        }
        /// was vom Himmel her zu sehen ist, auf Wunsch ohne Wasser
        inline fn near(q: *const Patchwork, dry: bool, y: usize, z: usize) Row {
            const f = row(q.free, y, z);
            return if (dry) f & ~row(q.wet, y, z) else f;
        }
        /// die Nachbarn links und rechts
        inline fn beside(r: Row) Row {
            const zero: Row = @splat(0);
            const one: @Vector(lanes / 4, u6) = @splat(1);
            const all: @Vector(lanes / 4, u6) = @splat(63);
            return r << one | r >> one | std.simd.shiftElementsRight(r, 1, zero[0]) >> all | std.simd.shiftElementsLeft(r, 1, zero[0]) << all;
        }
    };
    /// Trägt einen Chunk ins Feld einer Region ein, `floor` Schichten höher
    fn fill(w: *World, q: *Patchwork, cx: usize, cz: usize, chunk: *const regions.Chunk, floor: usize) !void {
        for (0..tall - floor) |y| {
            const layer: @Vector(256, u16) = chunk[256 * y ..][0..256].*;
            if (@reduce(.Or, layer) == 0) continue; // Luft steht schon da
            q.top = @max(q.top, y + floor + 1);
            for (0..16) |j| {
                const from = 16 * (j + 16 * y);
                const cells = chunk[from..][0..16];
                const line: @Vector(16, u16) = cells.*;
                const z = cz * 16 + j;
                const to = q.g[cx * 16 + n_ * (y + floor + tall * z) ..][0..16];
                const at = Patchwork.lane(cx, y + floor, z);
                const first = try w.quickly(line[0]);
                if (!first.liquid and @reduce(.And, line == @as(@Vector(16, u16), @splat(line[0])))) {
                    if (line[0] == 0) continue;
                    to.* = @splat(first.k);
                    q.solid[at] = if (first.solid) 0xffff else 0;
                    q.wet[at] = if (first.wet) 0xffff else 0;
                    continue;
                }
                var full: u16 = 0;
                var damp: u16 = 0;
                for (to, 0..) |*o, i| {
                    var v = try w.quickly(cells[i]);
                    if (v.liquid and from + i + 256 < chunk.len and (try w.quickly(chunk[from + i + 256])).liquid) {
                        v.k = try w.kinds.number(w.states[@min(w.states.len - 1, cells[i])].full);
                        v.solid = w.kinds.solid[v.k];
                        v.wet = w.kinds.parts[v.k] & 2 != 0;
                    }
                    o.* = v.k;
                    full |= @as(u16, @intFromBool(v.solid)) << @intCast(i);
                    damp |= @as(u16, @intFromBool(v.wet)) << @intCast(i);
                }
                q.solid[at] = full;
                q.wet[at] = damp;
            }
        }
    }
    const Quick = packed struct(u32) { k: u16, solid: bool, wet: bool, liquid: bool, known: bool = true, pad: u12 = 0 };
    inline fn quickly(w: *World, state: u16) !Quick {
        const i = @min(w.quick.len - 1, state);
        const e = @atomicLoad(u32, &w.quick[i], .monotonic);
        if (e != 0) return @bitCast(e);
        const k = try w.kinds.number(w.states[i].form);
        const v = Quick{ .k = k, .solid = w.kinds.solid[k], .wet = w.kinds.parts[k] & 2 != 0, .liquid = w.states[i].liquid != 0 };
        @atomicStore(u32, &w.quick[i], @bitCast(v), .monotonic);
        return v;
    }
    /// Wohin man von außen sieht: vom freien Himmel aus `reach` Schritte durch alles, was nicht voll ist
    fn flood(w: *World, q: *Patchwork, there: []const bool, high: usize) void {
        if (w.roof) { // unter einer Decke gibt es kein Draußen: alles Freie zählt
            for (0..n_) |z| for (0..high) |y| {
                Patchwork.put(q.free, y, z, ~Patchwork.row(q.solid, y, z));
            };
            return;
        }
        for (0..36) |cz| for (0..36) |cx| {
            if (!there[cx + 36 * cz]) continue; // was es nicht gibt, ist kein Himmel
            for (cz * 16..cz * 16 + 16) |z| {
                var sky_: u16 = 0xffff;
                var y = high;
                while (y != 0 and sky_ != 0) {
                    y -= 1;
                    const at = Patchwork.lane(cx, y, z);
                    sky_ &= ~q.solid[at];
                    q.free[at] = sky_;
                }
            }
        };
        const edge_: Row = @bitCast(@as([4]u16, @splat(0)) ++ @as([36]u16, @splat(0xffff)) ++ @as([8]u16, @splat(0)));
        const zero: Row = @splat(0);
        for (0..reach) |_| {
            var before: [tall]Row = @splat(zero); // die vorige Scheibe vor diesem Schritt
            var any = zero;
            for (0..n_) |z| {
                var under = zero;
                for (0..high) |y| {
                    const was = Patchwork.row(q.free, y, z);
                    const near = Patchwork.beside(was) | under | before[y] | (if (y + 1 < high) Patchwork.row(q.free, y + 1, z) else zero) | (if (z + 1 < n_) Patchwork.row(q.free, y, z + 1) else zero);
                    const next = was | (near & ~Patchwork.row(q.solid, y, z) & edge_);
                    any |= next ^ was;
                    Patchwork.put(q.free, y, z, next);
                    under = was;
                    before[y] = was;
                }
            }
            if (@reduce(.Or, any) == 0) break;
        }
    }
    /// Eine Region: was man sehen kann. Weg bleibt, was auf allen Seiten an Volles stößt, und Höhlen ohne Licht
    fn region(w: *World, r: [2]i32, key: u64) !?*Batch {
        const s = try regions.Scratch.create(gpa);
        defer s.destroy(gpa);
        const chunk = try gpa.create(regions.Chunk);
        defer gpa.destroy(chunk);
        var raw = try Raw.init(r, key);
        defer raw.deinit();
        for (0..36) |cz| for (0..36) |cx| {
            if (w.stop.load(.monotonic)) return null;
            const x = r[0] * 32 + @as(i32, @intCast(cx)) - 2;
            const z = r[1] * 32 + @as(i32, @intCast(cz)) - 2;
            if (!(s.read(w.folder, x, z, &w.names, chunk) catch false)) continue;
            raw.there[cx + 36 * cz] = true;
            try w.fill(&raw.q, cx, cz, chunk, 0);
        };
        return w.finish(&raw);
    }
    fn finish(w: *World, raw: *Raw) !?*Batch {
        const q = &raw.q;
        const there = raw.there;
        const any = for (0..32) |z| {
            if (std.mem.indexOfScalar(bool, there[2 + 36 * (z + 2) ..][0..32], true) != null) break true;
        } else false;
        if (!any) return null;
        const high = @min(tall, q.top + 1); // eine Schicht Himmel darüber genügt
        w.flood(q, there, high);
        const b = try gpa.create(Batch);
        b.* = .{};
        errdefer drop(b);
        // Beim Betreten wartet jemand darauf: dann helfen alle Kerne
        var rows = Rows{ .w = w, .raw = raw, .high = high };
        errdefer for (&rows.done) |*o| if (o.*) |x| drop(x);
        regions.parallel(32, if (w.landing) 16 else 1, &rows, Rows.run);
        for (&rows.done) |o| if (o == null) return error.OutOfMemory;
        for (&rows.done) |*o| {
            const x = o.*.?;
            try b.made.ensureUnusedCapacity(gpa, x.made.items.len);
            var it = x.lamps.iterator();
            while (it.next()) |e| {
                try b.lamps.put(gpa, e.key_ptr.*, e.value_ptr.*);
                e.value_ptr.* = .empty;
            }
            b.made.appendSliceAssumeCapacity(x.made.items);
            x.made.clearRetainingCapacity();
            drop(x);
            o.* = null;
        }
        return b;
    }
    /// Chunkzeilen einer Region, jede für sich zu rechnen
    const Rows = struct {
        w: *World,
        raw: *Raw,
        high: usize,
        done: [32]?*Batch = @splat(null),
        fn run(o: *Rows, sz: usize) void {
            const b = gpa.create(Batch) catch return;
            b.* = .{};
            o.w.rowOf(o.raw, o.high, b, sz) catch return drop(b);
            o.done[sz] = b;
        }
    };
    fn rowOf(w: *World, raw: *Raw, high: usize, b: *Batch, sz: usize) !void {
        const q = &raw.q;
        const there = raw.there;
        const r = raw.r;
        const seen = try gpa.alloc([2][lanes]u16, 16 * tall); // davor liegt Freies; Freies außer Wasser
        defer gpa.free(seen);
        for (0..16) |j| {
            const z = rim + sz * 16 + j;
            for (0..high) |y| {
                var near: [2]Row = undefined;
                inline for (&near, 0..) |*o, k| {
                    o.* = Patchwork.beside(q.near(k == 1, y, z)) | q.near(k == 1, y, z - 1) | q.near(k == 1, y, z + 1);
                    if (y > 0) o.* |= q.near(k == 1, y - 1, z);
                    o.* |= if (y + 1 < tall) (if (y + 1 < high) q.near(k == 1, y + 1, z) else @as(Row, @splat(0))) else @as(Row, @splat(~@as(u64, 0))); // oben ist Himmel
                }
                for (&seen[y + tall * j], near) |*o, e| o.* = @bitCast(@as(Patchwork.Line, e));
            }
        }
        for (0..32) |sx| {
            if (!there[sx + 2 + 36 * (sz + 2)]) continue;
            for (0..std.math.divCeil(usize, high, 16) catch unreachable) |sy| try w.part(q, b, r, seen, sx, sy, sz, @min(16, high - sy * 16));
        }
    }
    /// Ein Abschnitt von 16³
    fn part(w: *World, q: *const Patchwork, b: *Batch, r: [2]i32, seen: []const [2][lanes]u16, sx: usize, sy: usize, sz: usize, rows: usize) !void {
        const parts = w.kinds.parts;
        const n = n_;
        const cx = r[0] * 32 + @as(i32, @intCast(sx));
        const cz = r[1] * 32 + @as(i32, @intCast(sz));
        const Line = @Vector(16, u16);
        const Mask = @Vector(16, bool);
        var v: p.Section = @splat(0);
        for (0..16) |z| for (0..rows) |y| {
            const from = rim + sx * 16 + n * (sy * 16 + y + tall * (rim + sz * 16 + z));
            const cells = q.g[from..][0..16];
            const line: Line = cells.*;
            const block: u16 = @bitCast(line != @as(Line, @splat(0)));
            if (block == 0) continue;
            const lane = Patchwork.lane(sx + 2, sy * 16 + y, rim + sz * 16 + z);
            const near = &seen[sy * 16 + y + tall * z];
            const may = block & (q.solid[lane] | q.free[lane]);
            var bare = may & near[0][4 + sx + 2];
            const out = v[16 * (y + 16 * z) ..][0..16];
            var o: [16]u16 = @select(u16, line != @as(Line, @splat(0)), @as(Line, @splat(p.unseen)), @as(Line, @splat(0)));
            var damp = may & q.wet[lane];
            while (damp != 0) : (damp &= damp - 1) {
                const x: u4 = @intCast(@ctz(damp));
                const bit = @as(u16, 1) << x;
                if (parts[cells[x]] != 2) continue;
                o[x] = cells[x] | p.inner;
                bare = (bare & ~bit) | (near[1][4 + sx + 2] & bit);
            }
            out.* = @select(u16, @as(Mask, @bitCast(bare)), line, @as(Line, o));
            while (bare != 0) : (bare &= bare - 1) {
                const x: usize = @ctz(bare);
                const k = cells[x];
                const liquid = w.kinds.liquids[k].level != 0;
                if (liquid) {
                    const at = from + x;
                    var here: [9]u16 = undefined;
                    var over: [9]u16 = @splat(0);
                    for (&here, &over, 0..) |*e, *f, m| { // der Rand ist breiter als eins
                        const u = at - n * tall - 1 + m % 3 + n * tall * (m / 3);
                        e.* = q.g[u];
                        if (sy * 16 + y + 1 < tall) f.* = q.g[u + n];
                    }
                    out[x] = try w.kinds.slope(&here, &over);
                }
                if (w.kinds.lamps[k].light > 0) {
                    const e = try b.lamps.getOrPut(gpa, .{ cx, cz });
                    if (!e.found_existing) e.value_ptr.* = .empty;
                    // Lavaseen: einige genügen
                    const l = w.lamp(k, .{ cx * 16 + @as(i32, @intCast(x)), @intCast(sy * 16 + y), cz * 16 + @as(i32, @intCast(z)) });
                    if (!liquid or (x * 7 + z * 3) % 7 == 0) try e.value_ptr.append(gpa, l);
                }
            }
        };
        var room: [p.section_bytes]u8 align(8) = undefined;
        const len = p.pyr_pack_section(parts.ptr, @intCast(parts.len - 1), &v, &room);
        if (len == 0) return;
        const x = try Data.copy(gpa, room[0..len]);
        b.made.append(gpa, .{ .at = .{ cx, @intCast(sy), cz }, .data = x }) catch |e| {
            x.free(gpa);
            return e;
        };
    }
    /// Nimmt Fertiges aus der Ferne an; geladene Chunks wissen es besser
    fn receive(w: *World) !bool {
        if (w.full) return false;
        w.lock.lock();
        const b = if (w.ready.items.len != 0) w.ready.items[0] else null;
        w.lock.unlock();
        const q = b orelse return false;
        const all = try w.kinds.dress(w.ctx, &q.used, if (w.landing) 160 else 4);
        if (!all) return false; // was darin neu ist, zuerst und nach und nach
        if (q.state == .old and (w.came.get(q.region) orelse false)) { // zu spät, es ist schon alles da
            w.lock.lock();
            defer w.lock.unlock();
            _ = w.ready.orderedRemove(0);
            drop(q);
            return true;
        }
        const over = q.state != .old and w.aged.contains(q.region); // löst den älteren Stand ab
        if (q.next == 0) {
            var it = q.lamps.iterator();
            while (it.next()) |e| {
                const at = [3]i32{ e.key_ptr[0], -1, e.key_ptr[1] };
                if (w.columns.contains(e.key_ptr.*) or !over and w.lamps.contains(at)) {
                    e.value_ptr.deinit(gpa);
                } else if (try w.lamps.fetchPut(gpa, at, e.value_ptr.*)) |x| {
                    var gone = x.value;
                    gone.deinit(gpa);
                }
                e.value_ptr.* = .empty;
            }
            w.lamps_changed = true;
        }
        const until = @min(q.made.items.len, q.next + @as(usize, if (w.landing) far_step else w.far_pace.step(far_step))); // in kleinen Stücken: das Bild wartet vielleicht
        const from = now();
        const first = q.next;
        defer w.far_pace.note(until - first, now() - from);
        var at: [far_step][3]i32 = undefined;
        var data: [far_step]Data = undefined;
        var n: usize = 0;
        for (q.made.items[q.next..until]) |m| {
            if (w.shown.get(m.at)) |d| if (!over or w.columns.contains(.{ m.at[0], m.at[2] }) or std.mem.eql(u8, d.bytes, m.data.bytes)) { // was das Spiel schon gebracht hat, aber noch wartet, verdeckt solange die Ferne
                m.data.free(gpa);
                continue;
            };
            at[n] = m.at;
            data[n] = m.data;
            n += 1;
        }
        q.next = until;
        try w.give(at[0..n], data[0..n], false);
        if (until == q.made.items.len) {
            w.lock.lock();
            _ = w.ready.orderedRemove(0);
            w.lock.unlock();
            if (over) try w.renew(q) else if (q.state == .old) try w.aged.put(gpa, q.region, {});
            const gone = w.leaves(q.region) or w.place(.{ q.region[0] * 32, 0, q.region[1] * 32 }) == null; // das Feld ist weitergezogen
            if (!gone) try w.came.put(gpa, q.region, q.state == .whole);
            if (!gone and !w.landing) { // zu sehen ist es erst, wenn der Renderer es gebaut hat; bis dahin bleibt der Ring
                var given: u64 = 0;
                var seen: u64 = 0;
                p.pyr_field_progress(w.ctx, &given, &seen);
                try w.fresh.put(gpa, q.region, given);
            }
            if (!gone and q.state != .whole and !w.dense(q)) try w.holed.put(gpa, q.region, {}) else _ = w.holed.remove(q.region);
            w.unveiled = true;
            drop(q);
            var room: [2]u64 = undefined;
            try check(p.pyr_memory(w.ctx, &room[0], &room[1]));
            w.stats.free_mb = @intCast(room[0] >> 20);
            if (room[0] < spare) w.full = true;
        }
        return n != 0;
    }

    /// Steht in jedem Chunk der Region etwas?
    fn dense(w: *const World, b: *const Batch) bool {
        var full: std.StaticBitSet(1024) = .empty;
        for (b.made.items) |m| full.set(@intCast(@mod(m.at[0], 32) + 32 * @mod(m.at[2], 32)));
        for (0..1024) |i| {
            const c = [2]i32{ b.region[0] * 32 + @as(i32, @intCast(i % 32)), b.region[1] * 32 + @as(i32, @intCast(i / 32)) };
            if (!full.isSet(i) and !w.columns.contains(c)) return false;
        }
        return true;
    }
    /// Der ältere Stand hatte hier noch etwas, das es nicht mehr gibt
    fn renew(w: *World, b: *const Batch) !void {
        _ = w.aged.remove(b.region);
        var fresh: std.AutoHashMapUnmanaged([3]i32, void) = .empty;
        defer fresh.deinit(gpa);
        for (b.made.items) |m| try fresh.put(gpa, m.at, {});
        var gone: std.ArrayList([3]i32) = .empty;
        defer gone.deinit(gpa);
        for (0..32) |j| for (0..32) |i| {
            const c = [2]i32{ b.region[0] * 32 + @as(i32, @intCast(i)), b.region[1] * 32 + @as(i32, @intCast(j)) };
            if (w.columns.contains(c)) continue;
            for (0..layers) |y| {
                const at = [3]i32{ c[0], @intCast(y), c[1] };
                if (w.shown.get(at)) |d| if (d.bytes.len != 0 and !fresh.contains(at)) try gone.append(gpa, at);
            }
        };
        const none = try gpa.alloc(Data, gone.items.len);
        defer gpa.free(none);
        @memset(none, .{});
        try w.give(gone.items, none, false);
    }

    // -------------------------------------------------------- Licht

    fn light(w: *World, eye: [3]f64) !bool {
        const at = [2]i32{ @intFromFloat(@floor(eye[0] / 64)), @intFromFloat(@floor(eye[2] / 64)) };
        const near = if (w.lit) |q| @abs(q[0] - at[0]) <= 1 and @abs(q[1] - at[1]) <= 1 else false;
        if (near and !(w.lamps_changed and now() - w.lamps_at > 150)) return false;
        w.lit = at;
        w.lamps_changed = false;
        w.lamps_at = now();
        var list: std.ArrayList(p.Light) = .empty;
        defer list.deinit(gpa);
        const r = 14; // Chunks
        const cx: i32 = @intFromFloat(@floor(eye[0] / 16));
        const cz: i32 = @intFromFloat(@floor(eye[2] / 16));
        var z = cz - r;
        while (z <= cz + r) : (z += 1) {
            var x = cx - r;
            while (x <= cx + r) : (x += 1) {
                if (!w.columns.contains(.{ x, z })) {
                    if (w.lamps.get(.{ x, -1, z })) |l| {
                        try list.appendSlice(gpa, l.items);
                        continue;
                    }
                }
                var some = w.lamp_layers.get(.{ x, z }) orelse continue;
                while (some != 0) : (some &= some - 1) if (w.lamps.get(.{ x, @ctz(some), z })) |l| try list.appendSlice(gpa, l.items);
            }
        }
        try check(p.pyr_set_lights(w.ctx, list.items.ptr, @intCast(list.items.len)));
        return true;
    }

    /// Wie viele Chunks im Umkreis von `r` noch fehlen: [0] kommen aus der Ferne, [1] kann nur das Spiel liefern
    fn around(w: *World, r: i32) [2]u32 {
        const cx: i32 = @intFromFloat(@floor(w.at[0] / 16));
        const cz: i32 = @intFromFloat(@floor(w.at[2] / 16));
        var n = [2]u32{ 0, 0 };
        var z = cz - r;
        while (z <= cz + r) : (z += 1) {
            var x = cx - r;
            while (x <= cx + r) : (x += 1) {
                const real = w.columns.contains(.{ x, z });
                var any = false;
                var waits = false;
                for (0..layers) |y| {
                    const q = [3]i32{ x, @intCast(y), z };
                    any = any or w.shown.contains(q);
                    waits = waits or w.dirty.contains(q);
                }
                const g = [2]i32{ @divFloor(x, 32), @divFloor(z, 32) };
                // Solange die Quelle noch aufgeht, ist aus den Dateien der Welt vielleicht nicht alles da
                const came = w.aged.contains(g) or if (w.came.get(g)) |whole| whole or w.cache.made == 0 or w.source.blocks != null else false;
                // eine Region kommt Stück für Stück: erst zum Schluss zählt, was von ihr da ist
                const there = real and !waits or any and came;
                if (there) continue;
                const far = !real and !w.full and w.stats.regions_left != 0 and !came;
                n[if (far) 0 else 1] += 1;
            }
        }
        // steht die Sonne noch deutlich woanders, fehlt auch etwas
        if (w.haze == null and w.painter != null and @reduce(.Add, w.paint_sun * w.sun) < 0.9997) n[0] += 1;
        return n;
    }

    const sky_size = 1024;
    fn paint(w: *World) void {
        // Der erste Himmel eilt, die übrigen weichen dem Bild
        if (@reduce(.Add, w.sun * w.sun) != 0) @import("files.zig").gentle(10);
        w.canvas = w.canopy() catch null;
        w.painted.store(true, .release);
    }
    /// Der Himmel folgt der Sonne: neu gemalt wird er nebenher, sobald sie weit genug gewandert ist
    /// `wait`: es muss einer da sein
    fn heaven(w: *World, sun: [3]f32, rain: f32, wait: bool) !void {
        if (w.haze != null) return; // steht schon
        const s: V3 = sun;
        const none = @reduce(.Add, w.sun * w.sun) == 0;
        if (wait and none and w.painter != null) while (!w.painted.load(.acquire)) rest(1);
        if (w.painter) |t| if (w.painted.load(.acquire)) {
            t.join();
            w.painter = null;
            if (w.canvas) |map| {
                defer gpa.free(map);
                w.canvas = null;
                w.sun = w.paint_sun;
                w.dull = w.paint_dull;
                try w.shine(map);
            }
        };
        const dull = std.math.clamp(rain, 0, 1);
        // auch das letzte Stück bis ganz klar oder ganz bedeckt
        const turned = @abs(dull - w.dull) > 0.06 or (dull != w.dull and (dull == 0 or dull == 1));
        if (w.painter == null and (turned or @reduce(.Add, s * w.sun) < 0.99996)) {
            w.paint_dull = dull;
            w.paint_sun = s;
            w.painted.store(false, .monotonic);
            w.painter = try std.Thread.spawn(.{}, paint, .{w});
            if (wait and @reduce(.Add, w.sun * w.sun) == 0) try w.heaven(sun, rain, true); // ohne Himmel kein erstes Bild
        }
    }
    fn canopy(w: *World) ![]u8 {
        const map = try sky.build(gpa, sky_size, w.paint_sun, 6, w.paint_dull);
        defer gpa.free(map);
        for (map) |*q| {
            for (q[0..3], [3]f32{ 0.0016, 0.0024, 0.0048 }) |*c, n| c.* = if (std.math.isFinite(c.*)) @max(c.*, 0) + n else n;
        }
        const out = try gpa.alloc(u8, p.pyr_environment_bytes(sky_size));
        errdefer gpa.free(out);
        try check(p.pyr_pack_environment(sky_size, @ptrCast(map.ptr), out.ptr));
        return out;
    }
    fn shine(w: *World, map: []const u8) !void {
        // Unter dem Horizont scheint der Mond von gegenüber: schwach und bläulich
        const up = w.sun[1];
        const day = std.math.clamp((up + 0.06) / 0.12, 0, 1);
        const moon = day < 0.5;
        const from = if (moon) -w.sun else w.sun;
        const flat = V3{ from[0], @max(from[1], 0.05), from[2] };
        const color = if (moon) V3{ 0.045, 0.06, 0.10 } * @as(V3, @splat(1 - 2 * day)) else sky.sunlight(flat) * @as(V3, @splat(6 * (2 * day - 1)));
        const dir: [3]f32 = flat / @as(V3, @splat(@sqrt(@reduce(.Add, flat * flat))));
        try check(p.pyr_set_sun(w.ctx, &dir, &@as([3]f32, color * @as(V3, @splat(1 - 0.9 * w.dull)))));
        try check(p.pyr_set_packed_environment(w.ctx, sky_size, map.ptr));
    }

    // -------------------------------------------------------- Bild

    /// So viele Strahlen, wie die Karte in der Zeit schafft: das Bild behält seine Größe, der Verlauf
    /// ergänzt den Rest. Wechselt selten, denn der Verlauf beginnt dabei von vorn.
    fn balance(w: *World) !void {
        const span = 60;
        if (w.fixed or w.columns.count() == 0) return;
        w.pace += w.stats.trace_ms + w.stats.filter_ms;
        w.traced += w.stats.trace_ms;
        w.paced += 1;
        if (w.paced < span) return;
        const ms = w.pace / span;
        const traced = w.traced / span;
        w.pace = 0;
        w.traced = 0;
        w.paced = 0;
        const steps = [_]f32{ 1, 0.7, 0.5 };
        const at = std.mem.indexOfScalar(f32, &steps, w.share) orelse 0;
        if (at == 0 and ms > 7.5 or at == 1 and ms > 10) return w.rays(steps[at + 1]);
        // zurück nur, wenn es danach sicher reicht: die Zeit wächst mit der Zahl der Strahlen
        if (at != 0) {
            const more = steps[at - 1] / w.share;
            const limit: f64 = if (at == 1) 6.7 else 8.5;
            if (traced * more * more + (ms - traced) * more < limit) return w.rays(steps[at - 1]);
        }
    }
    fn rays(w: *World, share: f32) !void {
        try check(p.pyr_set_scale(w.ctx, share));
        w.share = share;
        w.stats.share = share;
    }

    /// Wolken, Schnee, Blitz, Regenbogen, Polarlicht und Schaum
    fn weather(w: *World, v: *const View, dt: f32) !void {
        const outside = w.haze == null;
        const rain = std.math.clamp(v.rain, 0, 1);
        // Hoch über den Bergen; der Wind trägt sie, das Feld kann mitten im Spiel woanders beginnen
        const clouds = p.Clouds{ .low = 384 + 64, .high = 620 + 64, .size = 330, .cover = -0.04 + 1.1 * rain, .drift = .{ @as(f64, v.time) * 6 - @as(f64, @floatFromInt(w.base[0])), @as(f64, v.time) * 2.1 - @as(f64, @floatFromInt(w.base[1])) }, .change = v.time * 0.004, .shadow = 0.85 * (1 - w.dull) };
        try check(p.pyr_set_clouds(w.ctx, if (outside and v.clouds > 0) &clouds else null));
        // Eine geschlossene Decke braucht zwei Minuten Schneefall; wo es taut, ist sie bald weg
        w.snow = std.math.clamp(w.snow + if (v.snowing > 0) dt * v.snowing / 120 else if (v.cold > 0) -dt / 1200 else -dt / 25, 0, 1);
        try check(p.pyr_set_snow(w.ctx, if (outside) w.snow else 0));
        // Nach dem Regen, solange es noch nass ist und die Sonne scheint
        const bow = std.math.clamp(2 * w.wet, 0, 1) * std.math.clamp(1.2 - 2 * rain, 0, 1) * std.math.clamp(8 * v.sun[1], 0, 1);
        const night = std.math.clamp(-5 * v.sun[1] - 0.8, 0, 1) * (1 - rain) * v.cold;
        w.aurora += (night - w.aurora) * std.math.clamp(dt / 6, 0, 1);
        if (w.aurora < 0.004) w.aurora = 0;
        try check(p.pyr_set_heavens(w.ctx, if (outside) bow else 0, if (outside) w.aurora else 0));
        const at = w.local(v.flash_at);
        const k = if (outside) std.math.clamp(v.flash, 0, 1) else 0;
        try check(p.pyr_set_flash(w.ctx, &at, &.{ 7 * k, 7.6 * k, 9.5 * k }));
        w.rings.clearRetainingCapacity();
        if (v.ripples) |list| {
            const eye = w.local(v.eye);
            try w.rings.appendSlice(gpa, list[0..v.ripple_count]);
            for (w.rings.items) |*r| for (&r.position, eye) |*a, b| {
                a.* += b;
            };
        }
        try check(p.pyr_set_foam(w.ctx, 1, w.rings.items.ptr, @intCast(w.rings.items.len)));
    }

    /// Schon vor dem ersten Bild holen, was den Spieler gleich umgibt. Jeder Aufruf tut nur ein Stück
    fn prepare(w: *World, eye: [3]f64, view: ?*const View) !bool {
        w.at = eye;
        try check(p.pyr_finish_render(w.ctx, null));
        if (!w.opened) {
            try w.open(eye);
            try check(p.pyr_commit(w.ctx, null));
            return true;
        }
        if (view) |v| try w.heaven(v.sun, v.rain, false);
        const start = now();
        var any = false;
        while (now() - start < 40 and try w.receive()) any = true;
        if (any) try check(p.pyr_commit(w.ctx, null));
        const at = w.local(eye);
        var complete: c_int = 0;
        try check(p.pyr_follow(w.ctx, &at, 4, &complete));
        w.lock.lock();
        defer w.lock.unlock();
        if (w.stats.regions_left != 0) w.close(eye);
        w.stats.regions_left = @intCast(w.pending());
        return any or complete == 0;
    }

    fn frame(w: *World, v: *const View) !void {
        // Das vorige Bild ist jetzt fertig oder fast; dieses wartet nicht auf sein Ende: während die
        // Karte zeichnet, bereitet das Spiel das nächste vor
        w.at = v.eye;
        w.facing = .{ v.forward[0], v.forward[2] };
        const start = now();
        var near_edge = false;
        if (w.opened) {
            var off: f64 = 0;
            for (w.corner, [2]f64{ v.eye[0], v.eye[2] }) |c, e| off = @max(off, @abs(e - @as(f64, @floatFromInt(c + edge * 256))));
            // weit gesprungen: hier ist alles neu
            if (off > edge * 256 - 1024) try w.empty(true) else try w.wander(off);
        }
        if (w.trim and w.opened) {
            // Neu aufsetzen gibt den Platz zurück; die Ringe vertreten es so lange. Ohne sie wäre es kurz
            // leer: dann bleibt es liegen, zu sehen ist es nicht mehr
            near_edge = true;
            if (!w.wide.open()) {
                w.trim = false;
            } else if (!w.wide.keep) {
                w.wide.keep = true;
                w.narrow = true;
            } else if (!w.narrow and w.wide.prepared()) {
                try w.empty(true);
                w.trim = false;
            }
        } else if (w.stand and w.opened and w.dirty.count() == 0) {
            w.stand = false;
            w.narrow = true;
        }
        if (w.wide.keep and !near_edge) { // umgekehrt: der Vorrat kann weg
            w.wide.keep = false;
            w.unveiled = true;
        }
        try w.balance();
        const first = !w.opened;
        if (first) try w.open(v.eye);
        const eye = w.local(v.eye);
        try w.heaven(v.sun, v.rain, true);
        if (first) try check(p.pyr_commit(w.ctx, null));
        // Im Freien weht es immer ein wenig, bei Regen kräftig; unter einer Decke und im Leeren nicht
        try check(p.pyr_set_wind(w.ctx, &.{ 1, 0.35 }, if (w.haze == null) 0.7 + 0.8 * std.math.clamp(v.rain, 0, 1) else 0, v.time));
        // Nach einer halben Minute Regen ist alles nass, zum Trocknen braucht es zwei
        const dt = std.math.clamp(v.time - w.wet_time, 0, 1);
        w.wet_time = v.time;
        w.wet = std.math.clamp(w.wet + if (v.drops > 0) dt * v.drops / 30 else -dt / 120, 0, 1);
        const outside = w.haze == null;
        try check(p.pyr_set_wet(w.ctx, if (outside) w.wet else 0, if (outside) std.math.clamp(v.drops, 0, 1) * 0.8 else 0));
        try w.weather(v, dt);
        const settings = p.Settings{ .exposure = 0.92, .adapt = 0.4, .time = v.time, .budget_ms = v.budget_ms, .reach = if (w.sight == 0) w.loaded(v.eye) else if (w.short()) @floatFromInt(w.sight) else 0, .flags = p.overlap | @as(u32, if (w.landed == 1) forget else 0) };
        const camera = p.Camera{ .eye = eye, .forward = v.forward, .up = v.up, .fov_y = v.fov_y };
        // Bis hier ging alles neben dem vorigen Bild. Was dieses von der Welt braucht, steht schon an, wenn die
        // Karte mit ihm fertig ist
        const pause = now();
        try check(p.pyr_ready_render(w.ctx, &camera));
        const from = now();
        var s: p.RenderStats = undefined;
        try check(p.pyr_finish_render(w.ctx, &s));
        aside.drawn(now() - from > 0.2);
        if (w.early) |e| s = e; // `recenter` hat schon gewartet
        w.early = null;
        w.stats.trace_ms = s.trace_ms;
        w.stats.filter_ms = s.filter_ms;
        const waited = now() - pause;
        // Was das letzte Bild bis `frame_ms` übrig ließ, geht an das, was nebenher entsteht
        w.picture_ms += 0.3 * (s.trace_ms + s.filter_ms - w.picture_ms);
        try check(p.pyr_set_side_work(w.ctx, if (w.landing) 20 else std.math.clamp(frame_ms - w.picture_ms, 0.5, 4)));
        try check(p.pyr_begin_render(w.ctx, &camera, &settings));
        aside.begun = now();
        w.stats.cpu_ms = @floatCast(now() - start - waited);
        w.due = .{ .eye = v.eye, .dt = dt };
    }
    fn showBodies(w: *World, tick: u32, partial: f32) !void {
        if (!w.opened) return;
        const list = try crowd.show(tick, partial, .{ @floatFromInt(w.base[0]), -64, @floatFromInt(w.base[1]) });
        w.stats.bodies = @intCast(list.len);
        try check(p.pyr_set_movers(w.ctx, list.ptr, @intCast(list.len)));
    }
    fn showDust(w: *World, list: []p.Particle, origin: [3]f64) !void {
        if (!w.opened) return;
        const at = w.local(origin);
        for (list) |*q| for (&q.position, at) |*a, b| {
            a.* += b;
        };
        try check(p.pyr_set_particles(w.ctx, list.ptr, @intCast(list.len)));
    }
    /// Was nach dem Beginn eines Bilds zu tun bleibt: Die GPU arbeitet schon, die CPU macht das nächste fertig
    const Due = struct { eye: [3]f64, dt: f32 };
    /// Was sich nicht teilen lässt, wartet auf ein Bild mit mehr Zeit, aber nicht ewig
    fn putOff(w: *World) bool {
        if (!aside.wanted.load(.monotonic) or w.put_off >= 4) return false;
        w.put_off += 1;
        return true;
    }
    fn tend(w: *World, v: Due) !void {
        const start = now();
        const eye = w.local(v.eye);
        const near = w.dirty.count() != 0;
        const until = now() + if (w.landing) 40 else if (aside.here) std.math.clamp(aside.free() - aside.tail - start, 2, work_ms) else 5; // früher bei `aside.wanted`
        while (w.dirty.count() != 0) {
            // was sich im Blick des Spielers tut, zuerst: das zuletzt Gemeldete
            var list: [live_step][3]i32 = undefined;
            const n = @min(w.dirty.count(), if (w.landing) list.len else w.near_pace.step(list.len));
            for (list[0..n]) |*q| q.* = w.dirty.pop().?.key;
            const from = now();
            if (!try w.show(list[0..n], if (w.landing) std.math.maxInt(usize) else 16)) break;
            w.near_pace.note(n, now() - from);
            if (now() > until or aside.wanted.load(.monotonic)) break;
        }
        try w.further(v.eye);
        var far = false;
        if (w.landing) {
            const from = now();
            while (now() - from < 40 and try w.receive()) far = true;
        } else if (now() < until and !aside.wanted.load(.monotonic) or w.starved >= 3) {
            w.starved = 0; // auch wenn sich dauernd etwas tut, kommt das übrige Feld an die Reihe
            while (try w.receive()) {
                far = true;
                if (now() > until or aside.wanted.load(.monotonic)) break;
            }
        } else w.starved += 1;
        if (!w.mapped and !w.landing) try w.chart(v.eye);
        if (w.atlas.news.load(.monotonic) != 0 and now() - w.told_at > if (w.atlas.busy.load(.monotonic)) @as(f64, 5000) else 300) w.narrow = true;
        if (now() - w.told_at > 1000 and w.wide.turned(w.facing)) w.narrow = true;
        if (w.wide.strayed(v.eye)) w.narrow = true; // bleibt so: ab jetzt rechnet niemand mehr
        if (w.narrow and !w.landing and try w.wide.lull(w.ctx, 1) and !w.putOff()) {
            try w.widen();
            far = true;
        }
        const end_from = now();
        if (!w.landing and !w.full) while (try w.wide.receive(w.ctx, 0.5, v.eye, Known{ .w = w })) {
            far = true;
            if (now() > until or aside.wanted.load(.monotonic)) break;
        };
        if (w.wide.later.items.len != 0) {
            const n = w.wide.later.items.len;
            try w.wide.settle(w.ctx, 0.5);
            far = far or w.wide.later.items.len != n;
        }
        const here = [2]i32{ @intFromFloat(@floor(v.eye[0] / 512)), @intFromFloat(@floor(v.eye[2] / 512)) };
        if (w.unveiled or near and now() - w.veil_at > 100 or !std.meta.eql(here, w.veiled)) {
            w.veil_at = now();
            far = try w.wide.veil(w.ctx, v.eye, Known{ .w = w }, if (w.landing) std.math.inf(f64) else 1.5) or far;
        }
        w.veiled = here;
        w.unveiled = w.wide.unswept;
        try w.clearUp(v.dt);
        const lit = try w.light(v.eye);
        var given: u64 = 0;
        var seen: u64 = 0;
        p.pyr_field_progress(w.ctx, &given, &seen);
        w.owing = w.owing or near or far or lit or given != seen;
        // Danach fügt die Karte den Baum der Szene neu, statt ihn nur anzupassen: was nicht eilt, kommt gemeinsam
        if (w.owing and (w.urgent or now() - w.committed > bundle_ms) and !w.putOff()) {
            w.committed = now();
            w.urgent = w.urgent and w.dirty.count() != 0;
            try check(p.pyr_commit(w.ctx, null));
            w.owing = false;
            w.put_off = 0;
        }
        if (w.fresh.count() != 0) {
            p.pyr_field_progress(w.ctx, &given, &seen);
            var i = w.fresh.count();
            while (i > 0) {
                i -= 1;
                if (w.fresh.values()[i] > seen) continue;
                w.fresh.swapRemoveAt(i);
                w.unveiled = true; // dann im nächsten Bild
            }
        }
        if (aside.here) aside.tail += (now() - end_from - aside.tail) * @as(f64, if (now() - end_from > aside.tail) 0.5 else 0.05);
        // Solange die Umgebung noch fehlt, darf sie mehr Zeit kosten als später beim Laufen
        var complete: c_int = 0;
        try check(p.pyr_follow(w.ctx, &eye, if (aside.here) @floatCast(std.math.clamp(aside.free() - now(), 0.5, 8)) else if (w.settled) 1 else 4, &complete));
        // `regions_left` stammt vom letzten Bild: erst nach dem Laden zählt es
        if (complete != 0 and w.dirty.count() == 0 and w.stats.regions_left == 0 and w.columns.count() != 0) w.settled = true;
        w.stats.cpu_ms += @floatCast(now() - start);
        w.stats.waiting = @intCast(w.dirty.count());
        w.lock.lock();
        defer w.lock.unlock();
        w.stats.from_disk = w.cache.hits.load(.monotonic);
        if (w.landing and w.stats.regions_left != 0) w.close(v.eye);
        w.stats.regions_left = @intCast(w.pending());
        // Die Reihenfolge folgt dem Spieler
        if (w.stats.regions_left != 0 and @abs(v.eye[0] - w.eye[0]) + @abs(v.eye[2] - w.eye[2]) > 512) w.arrange(v.eye);
    }
};

// ------------------------------------------------------------ C

/// Der Faden neben dem Bild. Die Welt gehört immer nur einem: solange er arbeitet, ihm, sonst dem Spiel (`mine`)
const aside = struct {
    var lock: p.system.Mutex = .{};
    var turn: p.system.Cond = .{};
    var job: ?*World = null;
    var open = false;
    var rc: c_int = 0;
    var wanted: std.atomic.Value(bool) = .init(false); // das Spiel wartet schon
    // Das Spiel ist meist vor der Karte fertig und wartet dann auf sie. Solange sie noch zeichnet, hält dieser
    // Faden niemanden auf; er teilt sich seine Zeit so ein, dass er kurz vor ihr fertig ist.
    var begun: f64 = 0; // das laufende Bild
    var takes: f64 = 0; // so lange zeichnet die Karte ein Bild
    var asked: f64 = 0; // wann das Spiel die Welt zum ersten Mal zurückwollte, 0: noch nicht
    var before: f64 = 0; // so lange vor dem Beginn des nächsten Bilds braucht es sie
    var tail: f64 = 3; // so lange braucht, was nach dem Unterbrechbaren noch kommt

    /// So viel früher fängt die Vorbereitung des nächsten Bilds an: sie läuft auf der Karte neben dem laufenden
    const lead_ms = 8;
    /// Bis dahin hält er niemanden auf
    fn free() f64 {
        return begun + takes - before - 0.5;
    }
    fn beginFrame() void {
        const t = now();
        before += if (asked == 0) -0.1 * before else (t - asked - before) * @as(f64, if (t - asked > before) 1 else 0.1);
    }
    /// Die Karte ist fertig; mit `waited` musste das Spiel darauf warten, sonst war sie es schon früher
    fn drawn(waited: bool) void {
        const t = now() - begun;
        // lieber zu kurz: dann bleibt etwas liegen, sonst wartet das Spiel
        if (t < takes) takes = t else if (waited) takes += 0.2 * (@min(t, 50) - takes);
    }
    var fresh = false;
    threadlocal var here = false;
    threadlocal var draws = false; // dieser Faden beginnt die Bilder

    fn begin(w: *World) bool {
        lock.lock();
        defer lock.unlock();
        if (!open) {
            const t = std.Thread.spawn(.{ .stack_size = 16 << 20 }, run, .{}) catch return false;
            t.detach();
            open = true;
        }
        job = w;
        wanted.store(false, .monotonic);
        p.pyr_hurry(w.ctx, 0);
        fresh = true;
        asked = 0;
        turn.broadcast();
        return true;
    }
    fn run() void {
        here = true;
        files.title("Pyridium-Feld");
        lock.lock();
        while (true) {
            const w = job orelse {
                turn.wait(&lock);
                continue;
            };
            lock.unlock();
            work(w);
            lock.lock();
            job = null;
            turn.broadcast();
        }
    }
    fn work(w: *World) void {
        const v = w.due orelse return;
        w.due = null;
        files.urgent();
        const given = inbox.empty(w, @max(now() + 1, @min(now() + work_ms, free() - tail)));
        rc = done(w.tend(v));
        if (rc == 0) rc = done(w.recenter());
        if (rc == 0) rc = given;
        const last = inbox.last(w); // was schon da ist, geht hinüber, solange die Karte noch zeichnet
        if (rc == 0) rc = last;
        w.told = w.stats;
    }
    /// Holt die Welt zurück: Der Faden hört beim nächsten Schritt auf, den Rest macht er im nächsten Bild.
    /// Mit `patient` erst, wenn auch die Karte bald fertig ist: vorher könnte das Spiel nichts mit ihr anfangen.
    fn end(w: *World, patient: bool) void {
        lock.lock();
        if (patient) while (job != null) {
            const left = free() - lead_ms - now();
            if (left < 0.1 or p.pyr_render_done(w.ctx) != 0) break;
            turn.waitFor(&lock, @min(left, 0.5));
        };
        // Wer auf ihn warten musste, hat verpasst, wann die Karte fertig war
        if (patient and p.pyr_render_done(w.ctx) != 0) takes = @min(takes, now() - begun);
        if (job != null) {
            wanted.store(true, .monotonic);
            p.pyr_hurry(w.ctx, 1);
        }
        while (job != null) turn.wait(&lock);
        wanted.store(false, .monotonic);
        p.pyr_hurry(w.ctx, 0);
        if (draws and asked == 0) asked = now();
        const first = fresh and draws;
        if (draws) fresh = false;
        lock.unlock();
        if (draws and w.due != null) work(w);
        const given = if (patient) 0 else inbox.empty(w, std.math.inf(f64));
        const last = inbox.last(w);
        if (rc == 0) rc = if (given != 0) given else last;
        if (!first) return;
    }
};
/// Die Welt für einen Aufruf aus dem Spiel; auch für das, was die Welt selbst beim Spiel nachfragt
fn mine() ?*World {
    const w = world orelse return null;
    if (!aside.here) aside.end(w, false);
    return w;
}
/// Was das Spiel abgibt, ohne auf die Welt zu warten: der Nebenfaden arbeitet meist noch darin
const inbox = struct {
    const Item = union(enum) {
        section: struct { at: [3]i32, states: ?*[4096]u16, one: u16 },
        leave: [2]i32,
        picture: struct { tile: u32, id: u32 },
        serve,
    };
    var items: std.ArrayList(Item) = .empty;
    var taken: std.ArrayList(Item) = .empty; // was `empty` gerade abarbeitet
    var next: usize = 0; // so weit ist es damit
    var bodies: ?struct { tick: u32, partial: f32 } = null;
    var dust: ?struct { list: [*]p.Particle, count: u32, origin: [3]f64 } = null;

    /// Falsch: gleich selbst machen
    fn open() bool {
        const w = world orelse return false;
        return aside.open and aside.draws and !aside.here and !w.landing;
    }
    fn put(x: Item) c_int {
        aside.lock.lock();
        defer aside.lock.unlock();
        items.append(gpa, x) catch |e| {
            drop(x);
            return done(e);
        };
        return 0;
    }
    fn drop(x: Item) void {
        if (x == .section) if (x.section.states) |q| gpa.destroy(q);
    }
    /// Das Spiel erledigt alles, wenn es die Welt ohnehin hat; der Nebenfaden zu Beginn seiner Arbeit nur,
    /// was bis `until` geht: Chunks kommen in Schüben. Die Reihenfolge bleibt.
    fn empty(w: *World, until: f64) c_int {
        var bad: c_int = 0;
        while (true) {
            if (next == taken.items.len) {
                taken.clearRetainingCapacity();
                next = 0;
                aside.lock.lock();
                std.mem.swap(std.ArrayList(Item), &items, &taken);
                aside.lock.unlock();
                if (taken.items.len == 0) return bad;
            }
            const x = taken.items[next];
            next += 1;
            defer drop(x);
            const rc = done(switch (x) {
                .section => |q| w.section(q.at, q.states, q.one),
                .leave => |q| w.leave(q[0], q[1]),
                .picture => |q| w.kinds.show(w.ctx, q.tile, q.id),
                .serve => w.kinds.serve(w.ctx),
            });
            if (rc != 0) bad = rc;
            if (now() > until or until != std.math.inf(f64) and aside.wanted.load(.monotonic)) return bad;
        }
    }
    /// Was schon ins nächste Bild gehört
    fn last(w: *World) c_int {
        aside.lock.lock();
        const crew = bodies;
        const motes = dust;
        bodies = null;
        dust = null;
        aside.lock.unlock();
        var bad: c_int = 0;
        if (crew) |q| {
            const rc = done(w.showBodies(q.tick, q.partial));
            if (rc != 0) bad = rc;
        }
        if (motes) |q| {
            const rc = done(w.showDust(q.list[0..q.count], q.origin));
            if (rc != 0) bad = rc;
        }
        return bad;
    }
};
export fn pmc_error() [*:0]const u8 {
    return @ptrCast(&message);
}
export fn pmc_create(width: u32, height: u32, look: *const Look) c_int {
    pmc_destroy();
    world = World.create(width, height, look) catch |e| return done(e);
    return 0;
}
export fn pmc_destroy() void {
    if (mine()) |w| w.destroy();
    aside.rc = 0;
    world = null;
}
export fn pmc_resize(width: u32, height: u32) c_int {
    if (world) |w| if (w.width == width and w.height == height) return 0; // nur hier ändern sie sich
    const w = mine() orelse return 1;
    if (p.pyr_resize(w.ctx, width, height) != 0) return done(check(1));
    const other = w.wide.open() and height != w.height;
    w.width = width;
    w.height = height;
    if (other) return done(w.widen());
    return 0;
}
/// Anteil der Strahlen je Kante, 0,25 bis 1; 0: richtet sich nach der Rechenzeit
export fn pmc_scale(share: f32) c_int {
    const w = mine() orelse return 1;
    w.fixed = share != 0;
    return if (share == 0) 0 else done(w.rays(share));
}
/// So weit reicht die Ferne in jede Richtung, in Chunks; 0: nur, was das Spiel selbst geladen hat
export fn pmc_reach(chunks: c_int) c_int {
    const w = mine() orelse return 1;
    const sight = @as(i64, @max(0, chunks)) * 16;
    if (sight == w.sight) return 0;
    w.trim = sight < w.sight and sight < edge * 256;
    w.stand = sight == 0 and w.wide.open();
    w.sight = sight;
    w.sought = @splat(std.math.inf(f64)); // gleich nachsehen, was fehlt
    w.wide.extend(sight);
    w.narrow = true;
    return 0;
}
/// Eine andere Dimension: alles vergessen. `folder`: ihre Regionsdateien (nur gelesen; leer: keine
/// Ferne), `cache`: hier liegt das fertige Feld (leer: nirgends). `haze`: Licht von überall statt
/// Himmel und Sonne; null: Himmel
export fn pmc_enter(folder: [*]const u8, folder_len: usize, cache: [*]const u8, cache_len: usize, roof: c_int, haze: ?*const [3]f32) c_int {
    const w = mine() orelse return 1;
    return done(w.enter(folder[0..folder_len], cache[0..cache_len], roof != 0, haze));
}
/// Weltgenerierung für Chunks, die es noch nicht gibt; `blocks` 0: keine. Gilt bis zum nächsten Aufruf
export fn pmc_source(blocks: u64, land: u64, handle: i64, mark: u64, floor: c_int) c_int {
    const w = mine() orelse return 1;
    return done(w.feed(.{ .blocks = @ptrFromInt(@as(usize, @intCast(blocks))), .land = @ptrFromInt(@as(usize, @intCast(land))), .handle = handle, .floor = @intCast(std.math.clamp(floor, 0, tall)) }, mark));
}
/// Anderes Licht von überall, nur in Dimensionen ohne Himmel
export fn pmc_haze(r: f32, g: f32, b: f32) c_int {
    const w = mine() orelse return 1;
    return if (w.haze == null) 0 else done(w.glow(.{ r, g, b }));
}
/// y in Abschnitten ab dem Boden (-64)
export fn pmc_section(x: i32, y: i32, z: i32, states: ?*const [4096]u16, one: u32) c_int {
    const at = [3]i32{ x, y, z };
    const all: u16 = @intCast(@min(one, 65535));
    if (inbox.open()) {
        const own = if (states != null) gpa.create([4096]u16) catch |e| return done(e) else null;
        if (own) |q| q.* = states.?.*;
        return inbox.put(.{ .section = .{ .at = at, .states = own, .one = all } });
    }
    const w = mine() orelse return 1;
    return done(w.section(at, states, all));
}
export fn pmc_leave(x: i32, z: i32) c_int {
    if (inbox.open()) return inbox.put(.{ .leave = .{ x, z } });
    const w = mine() orelse return 1;
    return done(w.leave(x, z));
}
/// Fehlende Chunks um das Auge: untere Hälfte aus der Ferne, obere nur vom Spiel
export fn pmc_around(chunks: c_int) u64 {
    const w = mine() orelse return 0;
    if (!w.opened) return std.math.maxInt(u32);
    const n = w.around(chunks);
    return @as(u64, n[1]) << 32 | n[0];
}
/// Ist um den Spieler alles da? `around`, `close`: Chunks, siehe `around`. `anyway`: auch wenn nicht
export fn pmc_land(around: c_int, close: c_int, anyway: c_int) c_int {
    const w = mine() orelse return 1;
    if (!w.landing) return 1;
    if (anyway == 0) {
        if (w.landed == 0 and (!w.opened or w.around(around)[0] != 0 or w.around(close)[1] != 0)) return 0;
        // Danach noch ein paar Bilder: der Verlauf beginnt neu und kennt die leere Welt nicht mehr
        w.landed += 1;
        if (w.landed < 3) return 0;
    }
    w.landing = false;
    return 1;
}
/// Ohne Bild: alles um `eye` schon laden
export fn pmc_prepare(eye: *const [3]f64, view: ?*const View) c_int {
    const w = mine() orelse return 1;
    // -1: es ging voran
    const more = w.prepare(eye.*, view) catch |e| return done(e);
    return if (more) -1 else 0;
}
export fn pmc_frame(view: *const View) c_int {
    const w = world orelse return 1;
    if (!aside.here) aside.end(w, aside.draws and !w.landing);
    if (aside.rc != 0) return aside.rc;
    aside.draws = true;
    aside.beginFrame();
    files.urgent();
    const x = done(w.frame(view));
    w.told = w.stats;
    return x;
}
/// Alles, was noch zu diesem Bild gehört, während das Spiel seinen Teil tut. Ohne diesen Aufruf geschieht es,
/// sobald das Spiel wieder etwas von der Welt will
export fn pmc_aside() c_int {
    const w = world orelse return 1;
    if (w.due == null) return 0;
    if (w.landing or !aside.begin(w)) _ = mine();
    return aside.rc;
}
/// Was in diesem CUDA-Strom folgt, wartet auf der Karte auf das Bild
export fn pmc_order(stream: ?*anyopaque) c_int {
    const w = world orelse return 1;
    return done(check(p.pyr_follow_render(w.ctx, stream)));
}
/// Grafikspeicher mit dem Bild: BGRA, oben zuerst; nach jedem `pmc_frame` ein anderer
export fn pmc_image() u64 {
    return if (world) |w| p.pyr_image_pointer(w.ctx) else 0; // noch vor `pmc_aside`
}
export fn pmc_stats(out: *Stats) void {
    out.* = if (world) |w| w.told else .{};
}
/// Ein Körper aus farbigen Dreiecken; 0: Fehler
export fn pmc_mesh(facets: [*]const p.Facet, count: u32) u32 {
    const w = mine() orelse return 0;
    var mesh: u32 = 0;
    if (done(check(p.pyr_create_facet_mesh(w.ctx, facets, count, &mesh))) != 0) return 0;
    return mesh + 1;
}
export fn pmc_free_mesh(mesh: u32) c_int {
    const w = mine() orelse return 1;
    return done(check(p.pyr_destroy_mesh(w.ctx, mesh - 1)));
}
/// Platz für `count` Wesen: das Feld ihrer Stellen, gültig bis zum nächsten Mal
export fn pmc_crowd_room(count: u32) ?[*]Crowd.Place {
    if (done(crowd.room(count)) != 0) return null;
    return crowd.places.ptr;
}
export fn pmc_crowd_drop(slot: u32) c_int {
    return done(crowd.drop(slot));
}
export fn pmc_crowd_clear() void {
    crowd.clear();
}
/// Aus jedem Faden, für verschiedene Wesen zugleich; < 0: Fehler
export fn pmc_crowd_pose(slot: u32, tick: u32, span: u32, rows: [*]const Crowd.Row, count: u32) f32 {
    return crowd.pose(slot, tick, span, rows[0..count]) catch -1;
}
/// Alles Bewegte für das nächste Bild
export fn pmc_crowd_show(tick: u32, partial: f32) c_int {
    if (inbox.open()) {
        aside.lock.lock();
        defer aside.lock.unlock();
        inbox.bodies = .{ .tick = tick, .partial = partial };
        return 0;
    }
    const w = mine() orelse return 1;
    return done(w.showBodies(tick, partial));
}
export fn pmc_particles(list: [*]p.Particle, count: u32, origin: *const [3]f64) c_int {
    if (inbox.open()) {
        aside.lock.lock();
        defer aside.lock.unlock();
        inbox.dust = .{ .list = list, .count = count, .origin = origin.* };
        return 0;
    }
    const w = mine() orelse return 1;
    return done(w.showDust(list[0..count], origin.*));
}
/// Aus jedem Faden, ohne Welt
export fn pmc_picture_bytes(size: u32) usize {
    return p.pyr_texture_bytes(size, 1);
}
export fn pmc_press(size: u32, color: [*]const u8, surface: [*]const u8, out: [*]u8) c_int {
    return p.pyr_compress_texture(size, @ptrCast(color), @ptrCast(surface), out);
}
/// Bild einer Bewegung: Es kommt nebenher auf die Karte. Nummer des Auftrags; 0: ging nicht
export fn pmc_offer_picture(data: [*]const u8, bytes: usize) u32 {
    const w = world orelse return 0;
    const x = w.kinds.offer(data[0..bytes]) catch |e| {
        _ = done(e);
        return 0;
    };
    const rc = if (inbox.open()) inbox.put(.serve) else if (mine()) |q| done(q.kinds.serve(q.ctx)) else 1;
    return if (rc == 0) x else 0;
}
/// Nummer des Bilds; 0: noch nicht, -1: ging nicht
export fn pmc_take_picture(ticket: u32) c_int {
    if (inbox.open() and world.?.kinds.pending(ticket)) return if (inbox.put(.serve) == 0) 0 else -1; // der Nebenfaden könnte aufgehört haben
    const w = mine() orelse return -1;
    const id = w.kinds.take(w.ctx, ticket) catch |e| {
        _ = done(e);
        return -1;
    };
    return if (id) |x| @intCast(x) else -1;
}
export fn pmc_show_picture(tile: u32, id: u32) c_int {
    if (inbox.open()) return inbox.put(.{ .picture = .{ .tile = tile, .id = id } });
    const w = mine() orelse return 1;
    return done(w.kinds.show(w.ctx, tile, id));
}
export fn pmc_sprite(index: u32, size: u32, rgba: [*]const u8) c_int {
    const w = mine() orelse return 1;
    return done(check(p.pyr_set_sprite(w.ctx, index, size, @ptrCast(rgba))));
}
