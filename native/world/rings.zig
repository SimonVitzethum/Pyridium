//! Die weite Ferne: Ringe um die Kamera, jeder mit doppelt so breiten Zellen wie der vorige. Wie weit
//! einer reicht, folgt aus der Höhe des Bildes: der nächste beginnt erst dort, wo auch seine Zellen
//! nicht größer als ein Bildpunkt sind. Der erste zeigt einzelne Blöcke. Wo das Feld steht, vertreten
//! die Ringe nur, was noch fehlt; ist das genaue Gelände einer Region da, geben sie ihren Platz her.
//!
//! Der Inhalt kommt aus der Landform der Weltgenerierung (pg_land in Pyridgen). Stellen zählen ab dem
//! Nullpunkt der Welt: wandert die Kamera, bleibt alles, was weiter gebraucht wird, liegen.

const std = @import("std");
const p = @import("pyrit");
const files = @import("files.zig");
const Kinds = @import("kinds.zig");
const Data = @import("cache.zig").Data;
const Atlas = @import("atlas.zig");
const Rings = @This();
const gpa = p.vault;

pub const Spot = extern struct { high: u16, grown: u16, block: u16, leaf: u16, sea: u16, water: u16 };
/// pg_land: 16x16 Spalten im Abstand `step`, x und z in Kacheln dieser Größe; 0: gibt es nicht
pub const Land = *const fn (h: i64, step: i32, x: i32, z: i32, out: *[256]Spot) callconv(.c) c_int;
/// Was die Ringe zum Rechnen brauchen
pub const From = struct {
    land: ?Land, // was niemand gespeichert hat; null: das bleibt leer
    atlas: ?*Atlas, // was gespeichert ist
    handle: i64,
    floor: u32, // unterste Schicht der Dimension im Feld
    kinds: *Kinds,
    ctx: *anyopaque,
    cell: *const fn (ctx: *anyopaque, state: u16) anyerror!u16, // Nummer eines vollen Blocks
};

/// Blöcke je Kante einer Region und des Felds
const region = 512;
const span = 32 * region;
/// So weit reicht der äußerste Ring höchstens: 32768 Chunks
const reach_most = 1 << 19;
/// So weit darf sich die Kamera von der Mitte der Ringe entfernen, bis sie nachrücken
const loose = 1536;
/// Weiter reicht das Feld nie, von der Mitte der Ringe aus: es rückt 2048 vor seinem Rand nach
const field_most = span + loose;
/// Abstand der Spalten, aus denen feinere entstehen; dazwischen glättet auch das Spiel selbst
const knot = 4;
/// So weit rückt die Mitte höchstens auf einmal, ohne dass alles neu beginnt
const stride = 2048;
const rows = 32; // Abschnitte übereinander
const spare = 1000 << 20; // so viel Speicher der Karte bleibt immer frei

const Mask = std.StaticBitSet(256);
const Held = struct {
    places: std.ArrayList([3]i32) = .empty,
    data: std.ArrayList(Data) = .empty,
    done: Mask = .empty, // Abschnitte von oben gesehen, 16 je Reihe
    shown: bool = true,
};
const Level = struct {
    cell: i32,
    tile: i32, // Abschnitte je Kante einer Kachel
    id: u32,
    lo: [2]i32 = @splat(0), // Kacheln, von
    hi: [2]i32 = @splat(0), // bis davor
    held: p.Map([2]i32, *Held) = .empty,
    radius: i32,
    over: bool, // liegt vielleicht über dem Feld: eine Kachel ist höchstens eine Region
    left: u32 = 0, // Aufträge, die noch fehlen
    front: u32 = 0, // davon im Blickfeld
    fn size(l: *const Level) i32 {
        return l.tile * 16 * l.cell;
    }
};
const Late = struct { level: u8, at: [2]i32, keep: Mask };
const Job = struct { level: u8, at: [2]i32, need: Mask, front: bool = true };
const Result = struct { job: Job, places: std.ArrayList([3]i32) = .empty, data: std.ArrayList(Data) = .empty, used: Kinds.Set = .empty, fits: bool = true, next: ?*Result = null };

levels: [12]Level = undefined,
count: usize = 0,
opened: std.ArrayList(struct { cell: i32, tile: i32, across: i32, id: u32 }) = .empty, // was es in Pyrit schon gibt
pixel: f64 = 0, // so weit weg ist ein Block einen Bildpunkt groß; 0: keine Ringe
most: i32 = 1 << 18, // so weit soll der äußerste Ring reichen: 16384 Chunks
staged: i32 = 0, // dafür sind die Stufen gemacht
mid: [2]i32 = @splat(0),
facing: [2]f32 = @splat(0), // dorthin sah die Kamera beim letzten `plan`
keep: bool = false, // auch unter dem genauen Gelände liegt alles bereit, nur verborgen: das Feld zieht gleich um
threads: [64]?std.Thread = @splat(null),
stop: std.atomic.Value(bool) = .init(false),
alive: std.atomic.Value(u32) = .init(0), // so viele rechnen oder fangen gleich an
next: std.atomic.Value(usize) = .init(0),
jobs: std.ArrayList(Job) = .empty,
inbox: std.atomic.Value(?*Result) = .init(null), // frisch Gerechnetes, das Neueste zuerst; ohne Sperre, denn wer rechnet, wird verdrängt
ready: std.ArrayList(*Result) = .empty,
waiting: std.atomic.Value(u32) = .init(0), // Abschnitte, die noch niemand abgeholt hat
from: From = undefined,
bare: std.atomic.Value(bool) = .init(false), // diese Dimension hat keine Landform
reach: f64 = span / 2, // so weit steht alles
leaving: std.ArrayList([3]i32) = .empty, // geht beim nächsten `flush` aus dem Ring
dead: std.ArrayList(Data) = .empty,
later: std.ArrayList(Late) = .empty, // wird abgelöst: geht erst, wenn der Ersatz steht
steady: f64 = 0, // so weit steht auch beim Nachrücken noch alles
full: bool = false, // kein Platz mehr auf der Karte
unswept: bool = false, // `veil` ist noch nicht fertig
seams: ?*Seams = null,
each: f64 = 0.003, // Millisekunden, die `receive` für einen Abschnitt braucht

fn check(rc: c_int) !void {
    try Kinds.check(rc);
}
/// Holt Fertiges nach `ready`, in der Reihenfolge, in der es kam; nur für den einen Faden, der es abnimmt
fn collect(q: *Rings) !void {
    var n: usize = 0;
    var all = q.inbox.swap(null, .acquire);
    var it = all;
    while (it) |r| : (it = r.next) n += 1;
    q.ready.ensureUnusedCapacity(gpa, n) catch |e| {
        while (all) |r| {
            all = r.next;
            drop(r);
        }
        return e;
    };
    const from = q.ready.items.len;
    while (all) |r| : (all = r.next) q.ready.appendAssumeCapacity(r);
    std.mem.reverse(*Result, q.ready.items[from..]);
}

pub fn open(q: *const Rings) bool {
    return q.pixel != 0;
}
/// So weit weg ist ein Block in einem Bild dieser Höhe einen Bildpunkt groß
pub fn pixelFor(height: u32) f64 {
    return p.pyr_detail_distance(std.math.degreesToRadians(70), height, 1, 1);
}
/// Die Kamera ist zu weit von der Mitte weg
pub fn strayed(q: *const Rings, eye: [3]f64) bool {
    if (!q.open()) return false;
    for (q.mid, [2]f64{ eye[0], eye[2] }) |m, e| if (@abs(e - @as(f64, @floatFromInt(m))) > loose) return true;
    return false;
}

/// Es fehlt noch etwas, und die Kamera sieht inzwischen woanders hin
pub fn turned(q: *const Rings, facing: [2]f32) bool {
    const a = @sqrt(facing[0] * facing[0] + facing[1] * facing[1]);
    const b = @sqrt(q.facing[0] * q.facing[0] + q.facing[1] * q.facing[1]);
    if (q.full or a < 0.3 or b < 0.3 or facing[0] * q.facing[0] + facing[1] * q.facing[1] > 0.96 * a * b) return false;
    for (q.levels[0..q.count]) |*l| if (l.left != 0) return true;
    return false;
}

/// Für jede Stelle des Felds liegt ein Vertreter bereit
pub fn prepared(q: *const Rings) bool {
    return q.keep and q.standing();
}
/// Für alles, was dem Feld gerade fehlt oder es gleich verlässt
pub fn standing(q: *const Rings) bool {
    for (q.levels[0..q.count]) |*l| if (l.over and l.left != 0) return false;
    return true;
}
/// Macht für `plan` alles bereit, ohne auf jemanden zu warten; wahr, sobald es so weit ist
pub fn lull(q: *Rings, ctx: *p.Context, ms: f64) !bool {
    q.stop.store(true, .release);
    if (q.alive.load(.acquire) != 0) return false;
    try q.clean(ctx, ms, true);
    return q.later.items.len == 0;
}
/// Niemand rechnet mehr; was fertig ist, bleibt
fn pause(q: *Rings) void {
    q.stop.store(true, .release);
    for (&q.threads) |*t| if (t.*) |x| { // der Reihe nach: jeder startet den nächsten
        x.join();
        t.* = null;
    };
    q.stop.store(false, .release);
    q.jobs.clearRetainingCapacity();
    q.next.store(0, .monotonic);
}
pub fn halt(q: *Rings) void {
    q.pause();
    q.collect() catch {};
    for (q.ready.items) |r| drop(r);
    q.ready.clearRetainingCapacity();
    q.waiting.store(0, .monotonic);
}
fn drop(r: *Result) void {
    for (r.data.items) |d| d.free(gpa);
    r.data.deinit(gpa);
    r.places.deinit(gpa);
    gpa.destroy(r);
}
/// Alles weg, auch von der Karte
pub fn clear(q: *Rings, ctx: *p.Context) !void {
    q.halt();
    q.unseam();
    if (!q.open()) return;
    for (q.levels[0..q.count]) |*l| try q.vacate(ctx, l);
    q.pixel = 0;
    q.count = 0;
    q.keep = false;
    q.later.clearRetainingCapacity();
    q.steady = 0;
    q.full = false;
    q.reach = span / 2;
}
fn vacate(q: *Rings, ctx: *p.Context, l: *Level) !void {
    var it = l.held.iterator();
    while (it.next()) |e| try q.strip(l, e.value_ptr.*, .empty);
    try q.flush(ctx, l);
    q.forget(l);
}
fn forget(q: *Rings, l: *Level) void {
    _ = q;
    var it = l.held.valueIterator();
    while (it.next()) |h| free(h.*);
    l.held.deinit(gpa);
    l.held = .empty;
}
fn free(h: *Held) void {
    for (h.data.items) |d| d.free(gpa);
    h.data.deinit(gpa);
    h.places.deinit(gpa);
    gpa.destroy(h);
}
pub fn deinit(q: *Rings) void {
    q.halt();
    q.unseam();
    for (q.levels[0..q.count]) |*l| q.forget(l);
    q.opened.deinit(gpa);
    q.leaving.deinit(gpa);
    q.later.deinit(gpa);
    for (q.dead.items) |d| d.free(gpa);
    q.dead.deinit(gpa);
    q.jobs.deinit(gpa);
    q.ready.deinit(gpa);
}
/// Nimmt weg, was nicht in `keep` liegt; auf der Karte erst mit `flush`
fn strip(q: *Rings, l: *Level, h: *Held, keep: Mask) !void {
    h.done.setIntersection(keep);
    var i: usize = 0;
    while (i < h.places.items.len) {
        const at = h.places.items[i];
        if (keep.isSet(seat(l, at[0], at[2]))) {
            i += 1;
            continue;
        }
        try q.leaving.append(gpa, at);
        try q.dead.append(gpa, h.data.items[i]);
        _ = h.places.swapRemove(i);
        _ = h.data.swapRemove(i);
    }
}
/// Alles auf einmal: das kostet kaum mehr als eine einzelne Kachel
fn flush(q: *Rings, ctx: *p.Context, l: *Level) !void {
    const n = q.leaving.items.len;
    if (n == 0) return;
    const none = try gpa.alloc(?[*]const u8, n);
    defer gpa.free(none);
    @memset(none, null);
    try check(p.pyr_set_ring_sections(ctx, l.id, q.leaving.items.ptr, none.ptr, @intCast(n)));
    q.leaving.clearRetainingCapacity();
    for (q.dead.items) |d| d.free(gpa);
    q.dead.clearRetainingCapacity();
}
fn seat(l: *const Level, x: i32, z: i32) usize {
    return @intCast(@mod(x, l.tile) + 16 * @mod(z, l.tile));
}

/// Gilt ab dem nächsten `plan`
pub fn extend(q: *Rings, blocks: i64) void {
    q.most = @intCast(std.math.clamp(blocks, 16, reach_most));
}
/// Die Stufen für ein Bild, in dem ein Block ab `pixel` nur noch ein Bildpunkt ist. Was es davon
/// schon gibt, behält seinen Inhalt: mit `most` ändert sich nur, wo die äußerste endet
fn stage(q: *Rings, ctx: *p.Context, pixel: f64) !void {
    var before: i32 = 0;
    var cell: i32 = 1;
    const had = q.count;
    q.count = 0;
    while (before < q.most and q.count < q.levels.len) : (cell *= 2) {
        const whole: i32 = @intFromFloat(@min(reach_most + loose, 2 * pixel * @as(f64, @floatFromInt(cell)) + loose));
        const radius = @min(q.most + loose, whole);
        const over = before < field_most;
        const tile: i32 = if (over) std.math.clamp(@divFloor(region, 16 * cell), 1, 16) else 16;
        const across = @divFloor(2 * (whole + stride), tile * 16 * cell) + 3; // Altes und Neues zugleich
        const id = for (q.opened.items) |o| {
            if (o.cell == cell and o.tile == tile and o.across >= across) break o.id;
        } else new: {
            var n: u32 = 0;
            try check(p.pyr_open_ring(ctx, @intCast(cell), @intCast(tile), @intCast(across), &n));
            try q.opened.append(gpa, .{ .cell = cell, .tile = tile, .across = across, .id = n });
            break :new n;
        };
        const l = &q.levels[q.count];
        if (q.count < had) l.radius = radius else l.* = .{ .cell = cell, .tile = tile, .id = id, .radius = radius, .over = over };
        q.count += 1;
        before = radius;
    }
    for (q.levels[@min(q.count, had)..had]) |*l| try q.vacate(ctx, l);
    q.pixel = pixel;
    q.staged = q.most;
    q.bare.store(false, .monotonic);
}
/// Richtet alles auf die Kamera aus und rechnet, was dafür fehlt. `base`: wo das Feld beginnt;
/// `came`: ob das genaue Gelände einer Region schon da ist
pub fn plan(q: *Rings, ctx: *p.Context, from: From, base: [2]i32, height: u32, eye: [3]f64, facing: [2]f32, came: anytype) !void {
    q.pause();
    try q.collect();
    try q.settle(ctx, std.math.inf(f64));
    const pixel = pixelFor(height);
    if (q.pixel != pixel) try q.clear(ctx);
    if (q.pixel != pixel or q.staged != q.most) try q.stage(ctx, pixel);
    q.from = from;
    q.facing = facing;
    if (q.seams == null) if (gpa.create(Seams) catch null) |m| {
        for (&m.slots) |*x| x.* = .{};
        q.seams = m;
    };
    q.full = false;
    var gentle = q.count != 0;
    for (&q.mid, [2]f64{ eye[0], eye[2] }) |*m, e| {
        const to: i32 = @intFromFloat(@round(e / 1024) * 1024);
        gentle = gentle and @abs(to - m.*) <= stride;
        m.* = to;
    }
    // Was neu gespeichert ist, wird noch einmal gerechnet; bis dahin bleibt zu sehen, was dort steht
    var fresh = if (from.atlas) |a| a.take() else std.ArrayList([2]i32).empty;
    defer fresh.deinit(gpa);
    for (q.levels[0..q.count], 0..) |*l, number| {
        const s = l.size();
        var some: p.Map([2]i32, Mask) = .empty;
        defer some.deinit(gpa);
        for (fresh.items) |r| {
            // eine Zelle weiter: dort hängen die Seiten davon ab
            const w = 16 * l.cell;
            const from_ = [2]i32{ @divFloor(r[0] * region - l.cell, w), @divFloor(r[1] * region - l.cell, w) };
            const to = [2]i32{ @divFloor((r[0] + 1) * region - 1 + l.cell, w), @divFloor((r[1] + 1) * region - 1 + l.cell, w) };
            var z = from_[1];
            while (z <= to[1]) : (z += 1) {
                var x = from_[0];
                while (x <= to[0]) : (x += 1) {
                    const e = try some.getOrPut(gpa, .{ @divFloor(x * w, s), @divFloor(z * w, s) });
                    if (!e.found_existing) e.value_ptr.* = .empty;
                    e.value_ptr.set(seat(l, x, z));
                }
            }
        }
        var it = some.iterator();
        while (it.next()) |e| if (l.held.get(e.key_ptr.*)) |h| {
            h.done = h.done.differenceWith(e.value_ptr.*);
        };
        var kept: usize = 0;
        for (q.ready.items) |a| {
            if (a.job.level == number and some.contains(a.job.at)) {
                _ = q.waiting.fetchSub(@intCast(a.data.items.len), .monotonic);
                drop(a);
                continue;
            }
            q.ready.items[kept] = a;
            kept += 1;
        }
        q.ready.shrinkRetainingCapacity(kept);
    }
    q.steady = if (gentle) @min(q.reach, @as(f64, @floatFromInt(q.most))) else 0;
    try check(p.pyr_place_rings(ctx, &.{ -@as(i64, base[0]), 0, -@as(i64, base[1]) }));
    var waits: std.AutoHashMapUnmanaged([3]i32, void) = .empty;
    defer waits.deinit(gpa);
    for (q.ready.items) |a| {
        a.fits = false;
        try waits.put(gpa, .{ a.job.level, a.job.at[0], a.job.at[1] }, {});
    }
    var hole: [2][2]i32 = @splat(@splat(0)); // was der Ring davor deckt
    for (q.levels[0..q.count], 0..) |*l, number_| {
        const number: u8 = @intCast(number_);
        const s = l.size();
        for (q.mid, &l.lo, &l.hi) |m, *lo, *hi| {
            lo.* = @divFloor(m - l.radius, s);
            hi.* = -@divFloor(-(m + l.radius), s);
        }
        // was herausfällt, macht zuerst Platz
        var gone: std.ArrayList([2]i32) = .empty;
        defer gone.deinit(gpa);
        var it = l.held.keyIterator();
        while (it.next()) |t| if (t[0] < l.lo[0] or t[1] < l.lo[1] or t[0] >= l.hi[0] or t[1] >= l.hi[1]) try gone.append(gpa, t.*);
        for (gone.items) |t| if (gentle) try q.later.append(gpa, .{ .level = number, .at = t, .keep = .empty }) else try q.remove(l, t);
        l.left = 0;
        l.front = 0;
        const order = Near{ .s = @floatFromInt(s), .eye = eye, .facing = facing };
        const first = q.jobs.items.len;
        const w = 16 * l.cell;
        var whole = Mask.empty;
        for (0..@intCast(l.tile)) |j| for (0..@intCast(l.tile)) |i| whole.set(i + 16 * j);
        var z = l.lo[1];
        while (z < l.hi[1]) : (z += 1) {
            var x = l.lo[0];
            while (x < l.hi[0]) : (x += 1) {
                var want = Mask.empty;
                if (!l.over or q.keep or !came.has(regionOf(l, .{ x, z })) or came.leaves(regionOf(l, .{ x, z }))) {
                    const at = [2]i32{ x * s, z * s };
                    const inside = at[0] >= hole[0][0] and at[0] + s <= hole[0][1] and at[1] >= hole[1][0] and at[1] + s <= hole[1][1];
                    const apart = at[0] >= hole[0][1] or at[0] + s <= hole[0][0] or at[1] >= hole[1][1] or at[1] + s <= hole[1][0];
                    if (apart) want = whole else if (!inside) for (0..@intCast(l.tile)) |j| for (0..@intCast(l.tile)) |i| {
                        const bx = x * s + @as(i32, @intCast(i)) * w;
                        const bz = z * s + @as(i32, @intCast(j)) * w;
                        if (bx < hole[0][0] or bx >= hole[0][1] or bz < hole[1][0] or bz >= hole[1][1]) want.set(i + 16 * j);
                    };
                }
                if (want.count() == 0) {
                    if (!gentle) try q.remove(l, .{ x, z }) else if (l.held.contains(.{ x, z })) try q.later.append(gpa, .{ .level = number, .at = .{ x, z }, .keep = .empty });
                    continue;
                }
                var need = want;
                if (l.held.get(.{ x, z })) |h| {
                    if (!gentle) try q.strip(l, h, want) else if (!h.done.subsetOf(want)) try q.later.append(gpa, .{ .level = number, .at = .{ x, z }, .keep = want });
                    need = want.differenceWith(h.done);
                }
                // was schon fertig wartet, zählt mit, sofern es noch ganz hierher gehört
                if (waits.contains(.{ number, x, z })) for (q.ready.items) |a| if (a.job.level == number and a.job.at[0] == x and a.job.at[1] == z) {
                    a.fits = a.job.need.subsetOf(need);
                    if (a.fits) {
                        need = need.differenceWith(a.job.need);
                        l.left += 1;
                        a.job.front = order.front(a.job.at);
                        l.front += @intFromBool(a.job.front);
                    }
                };
                if (need.count() == 0) continue;
                const front = order.front(.{ x, z });
                try q.jobs.append(gpa, .{ .level = number, .at = .{ x, z }, .need = need, .front = front });
                l.left += 1;
                l.front += @intFromBool(front);
            }
        }
        try q.flush(ctx, l);
        std.mem.sort(Job, q.jobs.items[first..], order, Near.less);
        hole = .{ .{ l.lo[0] * s, l.hi[0] * s }, .{ l.lo[1] * s, l.hi[1] * s } };
    }
    var n_: usize = 0;
    for (q.ready.items) |a| if (a.fits) {
        q.ready.items[n_] = a;
        n_ += 1;
    } else {
        _ = q.waiting.fetchSub(@intCast(a.data.items.len), .monotonic);
        drop(a);
    };
    q.ready.shrinkRetainingCapacity(n_);
    // zuerst alles bis zum Horizont, wohin die Kamera sieht, dann der Rest ringsum
    std.mem.sort(Job, q.jobs.items, {}, struct {
        fn less(_: void, a: Job, b: Job) bool {
            return a.front and !b.front;
        }
    }.less);
    std.mem.reverse(Late, q.later.items); // die feinsten zuerst
    q.measure();
    if (q.jobs.items.len == 0 or q.bare.load(.monotonic)) return;
    const n = std.math.clamp(std.Thread.getCpuCount() catch 4, 2, q.threads.len);
    q.alive.store(@intCast(n), .release);
    q.start(0, n);
}
/// Startet Nummer `i` von `n`; der startet den nächsten, so wartet hier niemand darauf
fn start(q: *Rings, i: usize, n: usize) void {
    if (i == n) return;
    q.threads[i] = std.Thread.spawn(.{ .stack_size = 16 << 20 }, work, .{ q, i, n }) catch {
        _ = q.alive.fetchSub(@intCast(n - i), .release);
        return;
    };
}
fn regionOf(l: *const Level, t: [2]i32) [2]i32 {
    return .{ @divFloor(t[0] * l.size(), region), @divFloor(t[1] * l.size(), region) };
}
/// Räumt weg, was sein Ersatz abgelöst hat, höchstens `ms` lang
pub fn settle(q: *Rings, ctx: *p.Context, ms: f64) !void {
    return q.clean(ctx, ms, ms == std.math.inf(f64));
}
/// Mit `now` auch, wenn der Ersatz noch fehlt
fn clean(q: *Rings, ctx: *p.Context, ms: f64, now: bool) !void {
    const from = files.now();
    while (q.later.getLastOrNull()) |top| {
        if (!now) {
            // davor und dahinter muss alles stehen
            if (!q.full) for (q.levels[0..@min(q.count, top.level + 2)]) |*l| if (l.left != 0) return;
        }
        if (files.now() - from > ms) return;
        const l = &q.levels[top.level];
        var n: usize = 0;
        while (n < 1 or ms == std.math.inf(f64)) : (n += 1) {
            const x = q.later.getLastOrNull() orelse break;
            if (x.level != top.level) break;
            _ = q.later.pop();
            if (x.keep.count() == 0) try q.remove(l, x.at) else if (l.held.get(x.at)) |h| try q.strip(l, h, x.keep);
        }
        try q.flush(ctx, l);
    }
}
fn remove(q: *Rings, l: *Level, t: [2]i32) !void {
    const h = l.held.get(t) orelse return;
    try q.strip(l, h, .empty);
    _ = l.held.remove(t);
    free(h);
}
const Near = struct {
    s: f64,
    eye: [3]f64,
    facing: [2]f32, // waagrecht; kurz, wenn es steil nach unten geht
    /// Liegt die Kachel im Blickfeld, mit etwas Rand für ein Umsehen?
    fn front(n: Near, a: [2]i32) bool {
        const long = @sqrt(@as(f64, n.facing[0] * n.facing[0] + n.facing[1] * n.facing[1]));
        if (long < 0.3) return true;
        const x = (@as(f64, @floatFromInt(a[0])) + 0.5) * n.s - n.eye[0];
        const z = (@as(f64, @floatFromInt(a[1])) + 0.5) * n.s - n.eye[2];
        return (x * n.facing[0] + z * n.facing[1]) / long + n.s >= 0.5 * @sqrt(x * x + z * z);
    }
    fn d(n: Near, a: [2]i32) f64 {
        const x = (@as(f64, @floatFromInt(a[0])) + 0.5) * n.s - n.eye[0];
        const z = (@as(f64, @floatFromInt(a[1])) + 0.5) * n.s - n.eye[2];
        return x * x + z * z;
    }
    fn less(n: Near, a: Job, b: Job) bool {
        return n.d(a.at) < n.d(b.at);
    }
};
fn measure(q: *Rings) void {
    q.reach = @max(q.steady, span / 2);
    for (q.levels[0..q.count]) |*l| {
        if (l.front != 0) return; // die Luft wird klar, sobald im Blickfeld alles steht
        q.reach = @max(q.reach, @as(f64, @floatFromInt(l.radius)));
    }
}

fn work(q: *Rings, i_: usize, n: usize) void {
    q.start(i_ + 1, n);
    defer _ = q.alive.fetchSub(1, .release);
    while (!q.stop.load(.acquire)) {
        files.gentle(5); // nicht der Leerlauf-Rang: neben dem Erzeugen der Chunks bliebe die Ferne sonst Sekunden leer
        if (q.waiting.load(.monotonic) > 12 << 10 or if (q.from.atlas) |a| a.soon() else false) {
            files.sleep(4);
            continue;
        }
        const i = q.next.fetchAdd(1, .monotonic);
        if (i >= q.jobs.items.len) return;
        const r = q.make(q.jobs.items[i]) catch null orelse return;
        _ = q.waiting.fetchAdd(@intCast(r.data.items.len), .monotonic);
        r.next = q.inbox.load(.monotonic);
        while (q.inbox.cmpxchgWeak(r.next, r, .release, .monotonic)) |now| r.next = now;
    }
}
/// Die Spalten einer Kachel und eine Reihe ringsum
const Sheet = struct {
    const side = 16 * 16 + 2;
    spots: [side * side]Spot,
    bare: [side * side]u16, // so hoch über dem Boden beginnt das Laub
    fn index(x: i32, z: i32) usize { // ab der Ecke der Kachel, -1 bis Breite
        return @intCast(x + 1 + side * (z + 1));
    }
};
/// Block einer Spalte, die niemand berechnet hat
const unknown = 0xffff;

fn make(q: *Rings, job: Job) !?*Result {
    const l = &q.levels[job.level];
    const r = try gpa.create(Result);
    r.* = .{ .job = job };
    errdefer drop(r);
    const room = try gpa.create([rows]p.Section);
    defer gpa.destroy(room);
    const sheet = try gpa.create(Sheet);
    defer gpa.destroy(sheet);
    const n = 16 * l.tile;
    if (l.cell < knot) {
        const f = try gpa.create(Fine);
        defer gpa.destroy(f);
        if (!f.fetch(q, l, job.at)) {
            drop(r);
            return null;
        }
        var z: i32 = -1;
        while (z <= n) : (z += 1) {
            var x: i32 = -1;
            while (x <= n) : (x += 1) {
                const k = Sheet.index(x, z);
                sheet.spots[k] = f.column(x * l.cell, z * l.cell, &sheet.bare[k]);
            }
        }
    } else {
        @memset(&sheet.bare, 0);
        for (&sheet.spots) |*o| o.block = unknown;
        var it = job.need.iterator(.{});
        while (it.next()) |i| {
            const a: i32 = @intCast(i % 16);
            const b: i32 = @intCast(i / 16);
            var spots: [256]Spot = undefined;
            if (q.stop.load(.monotonic) or !q.ask(l.cell, job.at[0] * l.tile + a, job.at[1] * l.tile + b, &spots)) {
                drop(r);
                return null;
            }
            for (0..16) |z| @memcpy(sheet.spots[Sheet.index(a * 16, b * 16 + @as(i32, @intCast(z)))..][0..16], spots[16 * z ..][0..16]);
        }
    }
    var it = job.need.iterator(.{});
    while (it.next()) |i| {
        if (q.stop.load(.monotonic)) {
            drop(r);
            return null;
        }
        try q.build(l, r, @intCast(i % 16), @intCast(i / 16), sheet, room);
    }
    return r;
}
fn ask(q: *Rings, step: i32, x: i32, z: i32, out: *[256]Spot) bool {
    const known = if (q.from.atlas) |a| a.ask(step, x, z, out) else 0;
    if (known != 0) for (out) |*o| if (o.block != Atlas.missing) {
        o.high -|= @intCast(q.from.floor);
        o.sea -|= @intCast(q.from.floor);
    };
    if (known == out.len) return true;
    if (q.from.land) |land| {
        var made: [256]Spot = undefined;
        if (land(q.from.handle, step, x, z, if (known == 0) out else &made) != 0) {
            if (known != 0) for (out, made) |*o, m| {
                if (o.block == Atlas.missing) o.* = m;
            };
            return true;
        }
    }
    if (q.from.atlas) |a| if (a.some.load(.monotonic)) { // ringsum ist einfach nichts
        for (out) |*o| if (known == 0 or o.block == Atlas.missing) {
            o.* = std.mem.zeroes(Spot);
        };
        return true;
    };
    if (!q.stop.load(.monotonic)) q.bare.store(true, .monotonic);
    return false;
}
/// Randkacheln im Abstand `knot`: Jede brauchen auch die Nachbarn, gerechnet wird sie nur einmal
const Seams = struct {
    const wide = 128;
    const Slot = struct { busy: std.atomic.Mutex = .unlocked, at: [2]i32 = undefined, spots: ?*[256]Spot = null };
    slots: [wide * wide]Slot,

    fn slot(m: *Seams, x: i32, z: i32) ?*Slot {
        const s = &m.slots[@intCast(@mod(x, wide) + wide * @mod(z, wide))];
        return if (s.busy.tryLock()) s else null;
    }
    fn get(m: *Seams, x: i32, z: i32, out: *[256]Spot) bool {
        const s = m.slot(x, z) orelse return false;
        defer s.busy.unlock();
        const from = s.spots orelse return false;
        if (s.at[0] != x or s.at[1] != z) return false;
        out.* = from.*;
        return true;
    }
    fn put(m: *Seams, x: i32, z: i32, in: *const [256]Spot) void {
        const s = m.slot(x, z) orelse return;
        defer s.busy.unlock();
        const to = s.spots orelse gpa.create([256]Spot) catch return;
        to.* = in.*;
        s.spots = to;
        s.at = .{ x, z };
    }
};
/// Vergisst die Randkacheln; niemand rechnet gerade
fn unseam(q: *Rings) void {
    const m = q.seams orelse return;
    for (&m.slots) |*s| if (s.spots) |x| gpa.destroy(x);
    gpa.destroy(m);
    q.seams = null;
}
/// Feinere Spalten als `knot`: die Höhe dazwischen geglättet, alles andere von der nächsten Stelle,
/// und wo etwas wächst, runde Kronen statt Säulen
const Fine = struct {
    const most = region / (16 * knot) + 2;
    at: [most * most][256]Spot,
    fn fetch(f: *Fine, q: *Rings, l: *const Level, t: [2]i32) bool {
        const n = @divExact(l.size(), 16 * knot);
        for (0..@intCast(n + 2)) |j| for (0..@intCast(n + 2)) |i| { // ringsum eine mehr
            if (q.stop.load(.monotonic)) return false;
            const x = t[0] * n + @as(i32, @intCast(i)) - 1;
            const z = t[1] * n + @as(i32, @intCast(j)) - 1;
            const to = &f.at[i + most * j];
            const seams = if (@min(i, j) < 2 or @max(i, j) >= n) q.seams else null;
            if (seams) |m| if (m.get(x, z, to)) continue;
            if (!q.ask(knot, x, z, to)) return false;
            if (seams) |m| m.put(x, z, to);
        };
        return true;
    }
    /// Stelle x, z in Schritten von `knot` ab der Ecke der Kachel
    fn get(f: *const Fine, x: i32, z: i32) *const Spot {
        const a: usize = @intCast(x + 16);
        const b: usize = @intCast(z + 16);
        return &f.at[a / 16 + most * (b / 16)][a % 16 + 16 * (b % 16)];
    }
    fn column(f: *const Fine, x: i32, z: i32, bare: *u16) Spot {
        bare.* = 0;
        const a = @divFloor(x, knot);
        const b = @divFloor(z, knot);
        const u: usize = @intCast(x - a * knot);
        const v: usize = @intCast(z - b * knot);
        const own = [2]i32{ a + @intFromBool(u >= knot / 2), b + @intFromBool(v >= knot / 2) };
        var o = f.get(own[0], own[1]).*;
        var high: usize = 0;
        var lake: ?*const Spot = null;
        var shore: ?*const Spot = null; // die trockene Stelle mit dem größten Anteil
        var most_: usize = 0;
        for (0..4) |e| {
            const s = f.get(a + @as(i32, @intCast(e & 1)), b + @as(i32, @intCast(e >> 1)));
            if (s.block == 0) return o;
            if (s.sea != 0) lake = s;
            const part = (if (e & 1 != 0) u else knot - u) * (if (e >> 1 != 0) v else knot - v);
            if (s.sea == 0 and part > most_) {
                shore = s;
                most_ = part;
            }
            high += s.high * part;
        }
        o.high = @intCast((high + knot * knot / 2) / (knot * knot));
        const wet = o.sea != 0;
        o.sea = 0;
        o.grown = 0;
        o.leaf = 0;
        if (lake) |s| if (o.high < s.sea) {
            o.sea = s.sea;
            o.water = s.water;
            return o;
        };
        // was nur unter Wasser liegt, gehört nicht ans Ufer
        if (wet) if (shore) |s| {
            o.block = s.block;
        };
        o.water = 0;
        // jede Stelle mit Bewuchs trägt eine Krone, etwas neben ihrem Platz
        var j = own[1] - 2;
        while (j <= own[1] + 2) : (j += 1) {
            var i = own[0] - 2;
            while (i <= own[0] + 2) : (i += 1) {
                const s = f.get(i, j);
                if (s.grown == 0 or s.sea != 0) continue;
                const h = @as(u32, s.high) *% 0x9e3779b1 ^ @as(u32, @bitCast(i *% 73856093 ^ j *% 19349663)) *% 0x2c1b3c6d;
                const dx = @as(f32, @floatFromInt(x - i * knot)) - @as(f32, @floatFromInt(h >> 28 & 3)) + 1.5;
                const dz = @as(f32, @floatFromInt(z - j * knot)) - @as(f32, @floatFromInt(h >> 24 & 3)) + 1.5;
                const wide = 2.2 + @as(f32, @floatFromInt(h >> 16 & 15)) * 0.08;
                const d = (dx * dx + dz * dz) / (wide * wide);
                if (d > 1) continue;
                const top = @as(i32, s.high) + s.grown - @as(i32, @intFromFloat(d * @min(3, @as(f32, @floatFromInt(s.grown)) * 0.3)));
                const up = top - @as(i32, o.high);
                if (up <= o.grown) continue;
                o.grown = @intCast(up);
                o.leaf = s.leaf;
                o.water = s.water;
                bare.* = if (d < 0.06) 0 else @intCast(@divFloor(up * 2, 5));
            }
        }
        return o;
    }
};
/// Aus Abschnitt a_, b_ einer Kachel (von oben gesehen) alles, wovon etwas zu sehen ist
fn build(q: *Rings, l: *const Level, r: *Result, a_: i32, b_: i32, sheet: *const Sheet, room: *[rows]p.Section) !void {
    const c: i32 = l.cell;
    const F = q.from;
    const near = struct {
        fn of(a: i32, b: i32) i32 { // auf ganze Zellen
            return @divFloor(2 * a + b, 2 * b);
        }
    }.of;
    var tops: [18 * 18]i32 = undefined; // Zellen Gelände, mit den Nachbarn; -1: unbekannt
    var seas: [18 * 18]i32 = undefined;
    for (&tops, &seas, 0..) |*t, *w, i| {
        const s = &sheet.spots[Sheet.index(a_ * 16 + @as(i32, @intCast(i % 18)) - 1, b_ * 16 + @as(i32, @intCast(i / 18)) - 1)];
        w.* = 0;
        t.* = -1;
        if (s.block == unknown) continue;
        const high = @as(i32, s.high) + @as(i32, @intCast(F.floor));
        w.* = if (s.sea == 0) 0 else near(@as(i32, s.sea) + @as(i32, @intCast(F.floor)), c);
        t.* = if (s.block == 0) 0 else std.math.clamp(near(high, c), 1, 16 * rows);
        // am Wasser entscheidet, was es wirklich ist, nicht das Runden
        if (w.* != 0) t.* = std.math.clamp(t.*, 1, @max(1, w.* - 1));
    }
    var some: u32 = 0; // Abschnitte, in denen etwas liegt
    for (0..256) |i| {
        const a: i32 = @intCast(i & 15);
        const b: i32 = @intCast(i >> 4);
        const mid_: usize = @intCast(a + 1 + 18 * (b + 1));
        const t = tops[mid_];
        const w = seas[mid_];
        if (t <= 0) continue;
        const k_ = Sheet.index(a_ * 16 + a, b_ * 16 + b);
        const s = &sheet.spots[k_];
        // so weit hinunter ist die Seite zu sehen
        var low = t - 1;
        const beside = [4]i32{ tops[mid_ - 1], tops[mid_ + 1], tops[mid_ - 18], tops[mid_ + 18] };
        for (beside, 0..) |n, d| {
            low = @min(low, if (n == 0) t - @max(1, @divFloor(12, c)) // eine Insel hat einen Boden
            else if (n > 0) n else t - @max(1, @divFloor(32, c)) - 2 * @max(0, beside[d ^ 1] - t)); // unbekannt: reichlich
        }
        low = std.math.clamp(low, 0, t - 1);
        const ground = try F.cell(F.ctx, s.block);
        const leaf = if (s.leaf != 0) try F.cell(F.ctx, s.leaf) else 0;
        const grown: i32 = if (leaf != 0) near(s.grown, c) else 0;
        const bare: i32 = if (grown > 1) @min(grown - 1, @divFloor(sheet.bare[k_], c)) else 0; // darunter ist Luft
        const peak = @min(t + grown, 16 * rows);
        var y = low;
        while (y < peak) : (y += 1) if (y < t or y >= t + bare) put(room, &some, i, y, if (leaf != 0 and (y >= t or grown == 0 and y == t - 1)) leaf else ground);
        // auf dem Laub liegt vielleicht Schnee; breite Zellen zeigen von der Seite auch das Laub
        if (leaf != 0 and s.sea == 0 and s.water != 0 and (c <= 2 or (a + b) & 1 == 0)) {
            const cap = try F.cell(F.ctx, s.water);
            put(room, &some, i, peak - 1, cap);
            r.used.set(cap & (p.inner - 1));
        }
        r.used.set(ground & (p.inner - 1));
        if (leaf != 0) r.used.set(leaf & (p.inner - 1));
        if (w > t) {
            const wet = try F.cell(F.ctx, s.water);
            r.used.set(wet & (p.inner - 1));
            y = t;
            while (y < w) : (y += 1) put(room, &some, i, y, if (y == w - 1) wet else wet | p.inner);
        }
        // darunter ist Fels, den niemand sieht: so bleiben Bausteine aus einem Stück
        y = low - 1;
        while (y >= 0 and y >= low - 4) : (y -= 1) if (some >> @intCast(@divFloor(y, 16)) & 1 != 0) put(room, &some, i, y, p.unseen);
    }
    for (0..rows) |k| if (some >> @intCast(k) & 1 != 0) {
        var out: [p.section_bytes]u8 align(8) = undefined;
        const n = p.pyr_pack_section(F.kinds.parts.ptr, @intCast(F.kinds.parts.len - 1), &room[k], &out);
        if (n == 0) continue;
        const d = try Data.copy(gpa, out[0..n]);
        errdefer d.free(gpa);
        try r.places.append(gpa, .{ r.job.at[0] * l.tile + a_, @intCast(k), r.job.at[1] * l.tile + b_ });
        r.data.append(gpa, d) catch |e| {
            _ = r.places.pop();
            return e;
        };
    };
}
inline fn put(room: *[rows]p.Section, some: *u32, i: usize, y: i32, cell: u16) void {
    const k: u5 = @intCast(y >> 4);
    if (some.* >> k & 1 == 0) {
        some.* |= @as(u32, 1) << k;
        room[k] = @splat(0);
    }
    room[k][(i & 15) + 16 * (@as(usize, @intCast(y & 15)) + 16 * (i >> 4))] = cell;
}

/// Setzt ein, was fertig ist, höchstens `ms` lang; wahr, wenn sich etwas geändert hat
pub fn receive(q: *Rings, ctx: *p.Context, ms: f64, eye: [3]f64, came: anytype) !bool {
    if (!q.open() or q.full) return false;
    try q.collect();
    if (q.ready.items.len == 0) return false;
    var room: [2]u64 = undefined;
    try check(p.pyr_memory(ctx, &room[0], &room[1]));
    if (room[0] < spare) {
        q.full = true;
        return false;
    }
    const begun = files.now();
    var any = false;
    var batch: std.ArrayList(*Result) = .empty; // was zusammen hinübergeht: alles aus einer Stufe
    defer batch.deinit(gpa);
    var at: std.ArrayList([3]i32) = .empty;
    defer at.deinit(gpa);
    var packs: std.ArrayList(?[*]const u8) = .empty;
    defer packs.deinit(gpa);
    while (true) {
        const spent = files.now() - begun;
        if (spent >= ms) break;
        const most: usize = @intFromFloat(std.math.clamp((ms - spent) / q.each, 1, 1 << 15)); // Abschnitte
        batch.clearRetainingCapacity();
        at.clearRetainingCapacity();
        packs.clearRetainingCapacity();
        var sum: usize = 0;
        try q.collect();
        for (q.ready.items) |r| {
            if (batch.items.len != 0 and (r.job.level != batch.items[0].job.level or sum + r.data.items.len > most)) break;
            try batch.append(gpa, r);
            sum += r.data.items.len;
        }
        // Ihre Arten von Blöcken müssen da sein
        var n: usize = 0;
        while (n < batch.items.len and try q.from.kinds.dress(ctx, &batch.items[n].used, 4)) n += 1;
        if (n == 0) break;
        q.ready.replaceRangeAssumeCapacity(0, n, &.{});
        const before = files.now();
        defer for (batch.items[0..n]) |r| drop(r);
        const l = &q.levels[batch.items[0].job.level];
        var worn: std.ArrayList(Data) = .empty; // abgelöst, frei erst nach dem Tausch auf der Karte
        defer {
            for (worn.items) |d| d.free(gpa);
            worn.deinit(gpa);
        }
        for (batch.items[0..n]) |r| {
            _ = q.waiting.fetchSub(@intCast(r.data.items.len), .monotonic);
            l.left -= 1;
            l.front -= @intFromBool(r.job.front);
            const real = l.over and came.has(regionOf(l, r.job.at)); // inzwischen steht das Genaue
            if (real and !q.keep and !came.leaves(regionOf(l, r.job.at))) continue;
            const e = try l.held.getOrPut(gpa, r.job.at);
            if (!e.found_existing) {
                errdefer _ = l.held.remove(r.job.at);
                e.value_ptr.* = try gpa.create(Held);
                e.value_ptr.*.* = .{ .shown = !l.over or (!real or came.leaves(regionOf(l, r.job.at))) and clearOf(l, r.job.at, eye, came) };
                if (l.over) try check(p.pyr_show_ring_tile(ctx, l.id, &r.job.at, @intFromBool(e.value_ptr.*.shown)));
            }
            const h = e.value_ptr.*;
            // was dort bisher stand, löst das Neue im selben Zug ab
            var k: usize = 0;
            while (k < h.places.items.len) {
                const spot = h.places.items[k];
                if (!r.job.need.isSet(seat(l, spot[0], spot[2]))) {
                    k += 1;
                    continue;
                }
                const again = for (r.places.items) |x| {
                    if (std.meta.eql(x, spot)) break true;
                } else false;
                try worn.append(gpa, h.data.items[k]);
                _ = h.places.swapRemove(k);
                _ = h.data.swapRemove(k);
                if (again) continue;
                try at.append(gpa, spot);
                try packs.append(gpa, null);
            }
            h.done.setUnion(r.job.need);
            if (r.data.items.len == 0) continue;
            try h.places.ensureUnusedCapacity(gpa, r.data.items.len);
            try h.data.ensureUnusedCapacity(gpa, r.data.items.len);
            try at.appendSlice(gpa, r.places.items);
            for (r.data.items) |d| try packs.append(gpa, d.bytes.ptr);
            h.places.appendSliceAssumeCapacity(r.places.items);
            h.data.appendSliceAssumeCapacity(r.data.items);
            r.data.clearRetainingCapacity();
        }
        if (l.front == 0) q.measure();
        if (at.items.len == 0) continue;
        try check(p.pyr_set_ring_sections(ctx, l.id, at.items.ptr, packs.items.ptr, @intCast(at.items.len)));
        any = true;
        const each = (files.now() - before) / @as(f64, @floatFromInt(at.items.len));
        q.each += 0.3 * (std.math.clamp(each, 1e-4, 0.1) - q.each);
    }
    return any;
}
/// Vor der Kamera stehen die Chunks des Spiels selbst: wo sie das meiste decken, braucht es keinen Vertreter
fn clearOf(l: *const Level, t: [2]i32, eye: [3]f64, came: anytype) bool {
    const s = l.size();
    var chunk: [2]i32 = undefined;
    for (t, [2]f64{ eye[0], eye[2] }, &chunk) |a, e, *c| {
        if (@abs(@as(f64, @floatFromInt(a * s + @divExact(s, 2))) - e) > 1024) return true;
        c.* = @divExact(a * s, 16);
    }
    const n: usize = @intCast(@divExact(s, 32)); // jeder zweite genügt
    var there: usize = 0;
    for (0..n) |z| for (0..n) |x| {
        there += @intFromBool(came.stands(.{ chunk[0] + 2 * @as(i32, @intCast(x)), chunk[1] + 2 * @as(i32, @intCast(z)) }));
    };
    return 2 * there < n * n;
}
/// Wo das genaue Gelände jetzt steht, gehen die Ringe weg
pub fn veil(q: *Rings, ctx: *p.Context, eye: [3]f64, came: anytype, ms: f64) !bool {
    const from = files.now();
    q.unswept = false;
    var any = false;
    for (q.levels[0..q.count]) |*l| if (l.over) {
        var gone: std.ArrayList([2]i32) = .empty;
        defer gone.deinit(gpa);
        var it = l.held.iterator();
        while (it.next()) |e| {
            const at = e.key_ptr.*;
            const real = came.has(regionOf(l, at));
            if (real and !q.keep and !came.leaves(regionOf(l, at))) {
                try gone.append(gpa, at);
                if (!e.value_ptr.*.shown) continue;
                e.value_ptr.*.shown = false; // gleich nicht mehr zu sehen, weggeräumt nach und nach
                try check(p.pyr_show_ring_tile(ctx, l.id, &at, 0));
                any = true;
                continue;
            }
            const on = (!real or came.leaves(regionOf(l, at))) and clearOf(l, at, eye, came);
            if (e.value_ptr.*.shown == on) continue;
            e.value_ptr.*.shown = on;
            try check(p.pyr_show_ring_tile(ctx, l.id, &at, @intFromBool(on)));
            any = true;
        }
        for (gone.items, 0..) |t, i| {
            try q.flush(ctx, l); // eine Kachel nach der anderen: jede kostet Millisekunden
            if (i != 0 and files.now() - from > ms) {
                q.unswept = true;
                break;
            }
            try q.remove(l, t);
            any = true;
        }
        try q.flush(ctx, l);
    };
    return any;
}
