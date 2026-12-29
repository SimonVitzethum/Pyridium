//! Übersicht über alles Gespeicherte: je Region die Oberfläche im Abstand von vier Blöcken. Daraus
//! zeigen die Ringe auch weit draußen, was dort wirklich steht, statt neu berechnetes Gelände.
//!
//! Eigene Fäden lesen dafür jede Region der Welt einmal (nur lesend) und legen das Ergebnis im
//! Zwischenspeicher ab, `<Ordner>/r.<x>.<z>.karte`. Im Speicher bleibt je Region nur die gröbste Stufe.

const std = @import("std");
const files = @import("files.zig");
const regions = @import("regions.zig");
const Spot = @import("rings.zig").Spot;
const Atlas = @This();
const gpa = @import("pyrit").vault;

const magic: u64 = 0x0003_6574_7261_6b70;
/// Block einer Spalte, die niemand gespeichert hat
pub const missing = 0xffff;
const block = 256; // Spalten einer Kachel, 16x16
const fine = 4; // Abstand der Spalten in der feinsten Stufe
/// Kacheln je Kante in den Stufen 4, 8, 16 und 32
const edges = [4]usize{ 8, 4, 2, 1 };
const tiles = 8 * 8 + 4 * 4 + 2 * 2 + 1;
const Page = [tiles][block]Spot; // die gröbste zuerst
const Head = extern struct { magic: u64 = magic, look: u64, stamp: [3]i64 };
const recheck = 45_000.0; // Millisekunden

/// Was ein Zustand von oben gesehen ist
pub const Sort = enum(u8) { nothing, cover, leaf, water, snow };
const Entry = struct { stamp: [3]i64, coarse: [block]Spot };
const Todo = struct { r: [2]i32, stamp: [3]i64 };

folder: []u8 = &.{},
cache: []u8 = &.{},
look: u64 = 0,
names: *const regions.Names = undefined,
sorts: []const Sort = &.{},
snow: u16 = 0,
eye: [2]f64 = @splat(0),
lead: ?std.Thread = null,
stop: std.atomic.Value(bool) = .init(false),
lock: std.atomic.Mutex = .unlocked, // für alles Folgende
held: std.AutoHashMapUnmanaged([2]i32, *Entry) = .empty,
lo: [2]i32 = @splat(std.math.maxInt(i32)),
hi: [2]i32 = @splat(std.math.minInt(i32)),
fresh: std.ArrayList([2]i32) = .empty, // neu, und die Ringe wissen es noch nicht
some: std.atomic.Value(bool) = .init(false), // etwas Gespeichertes ist bekannt
news: std.atomic.Value(u32) = .init(0),
busy: std.atomic.Value(bool) = .init(false),
first: std.atomic.Value(bool) = .init(false), // liest gerade alles zum ersten Mal
begun: f64 = 0,
todo: []Todo = &.{},

pub fn open(a: *Atlas, folder: []const u8, cache: []const u8, eye: [3]f64) !void {
    a.close();
    if (folder.len == 0) return;
    a.folder = try gpa.dupe(u8, folder);
    a.cache = try gpa.dupe(u8, cache);
    a.eye = .{ eye[0], eye[2] };
    a.busy.store(true, .monotonic);
    a.begun = files.now();
    a.first.store(true, .monotonic);
    errdefer a.first.store(false, .monotonic);
    a.lead = try std.Thread.spawn(.{}, run, .{a});
}
pub fn close(a: *Atlas) void {
    a.stop.store(true, .release);
    if (a.lead) |t| t.join();
    a.lead = null;
    a.stop.store(false, .release);
    var it = a.held.valueIterator();
    while (it.next()) |e| gpa.destroy(e.*);
    a.held.clearAndFree(gpa);
    a.fresh.clearAndFree(gpa);
    a.lo = @splat(std.math.maxInt(i32));
    a.hi = @splat(std.math.minInt(i32));
    a.some.store(false, .monotonic);
    a.news.store(0, .monotonic);
    a.busy.store(false, .monotonic);
    a.first.store(false, .monotonic);
    gpa.free(a.folder);
    gpa.free(a.cache);
    a.folder = &.{};
    a.cache = &.{};
}

/// Kachel x, z aus 16x16 Spalten im Abstand `step`; was nicht gespeichert ist, trägt `missing`.
/// Wie viele Spalten bekannt sind
pub fn ask(a: *Atlas, step: i32, x: i32, z: i32, out: *[block]Spot) usize {
    if (!a.some.load(.monotonic)) return 0;
    const wide = 16 * step; // Blöcke je Kante
    var n: usize = 0;
    if (step < 32) {
        const r = [2]i32{ @divFloor(x * wide, 512), @divFloor(z * wide, 512) };
        files.seize(&a.lock);
        const there = a.held.contains(r);
        a.lock.unlock();
        if (!there) return 0;
        const level: usize = std.math.log2_int(u32, @intCast(@divExact(step, fine)));
        var first: usize = 0;
        for (edges[level + 1 ..]) |e| first += e * e;
        const e: i32 = @intCast(edges[level]);
        const i: usize = @intCast(@mod(x, e) + e * @mod(z, e));
        var path: [4200]u8 = undefined;
        const f = files.File.open(a.name(&path, r, "") catch return 0) orelse return 0;
        defer f.close();
        if (f.read(std.mem.asBytes(out), @sizeOf(Head) + (first + i) * @sizeOf([block]Spot)) != @sizeOf([block]Spot)) return 0;
        for (out) |*o| n += @intFromBool(o.block != missing);
        return n;
    }
    const k = @divExact(step, 32);
    files.seize(&a.lock);
    defer a.lock.unlock();
    for ([2]i32{ x, z }, a.lo, a.hi) |t, lo, hi| {
        if (@as(i64, t) * wide > @as(i64, hi) * 512 + 511 or (@as(i64, t) + 1) * wide <= @as(i64, lo) * 512) return 0;
    }
    var last: ?[2]i32 = null;
    var entry: ?*Entry = null;
    for (out, 0..) |*o, i| {
        const at = [2]i32{ (x * 16 + @as(i32, @intCast(i & 15))) * k, (z * 16 + @as(i32, @intCast(i >> 4))) * k };
        const r = [2]i32{ @divFloor(at[0], 16), @divFloor(at[1], 16) };
        if (last == null or !std.meta.eql(last.?, r)) entry = a.held.get(r);
        last = r;
        o.* = if (entry) |e| e.coarse[@intCast(@mod(at[0], 16) + 16 * @mod(at[1], 16))] else none;
        n += @intFromBool(o.block != missing);
    }
    return n;
}
/// Lohnt es sich, noch zu warten? Auf einer langsamen Platte nicht ewig
pub fn soon(a: *const Atlas) bool {
    return a.first.load(.monotonic) and files.now() - a.begun < 8000;
}
/// Regionen, die seit dem letzten Mal dazukamen oder anders sind; gehört dem, der fragt
pub fn take(a: *Atlas) std.ArrayList([2]i32) {
    files.seize(&a.lock);
    defer a.lock.unlock();
    defer a.fresh = .empty;
    a.news.store(0, .monotonic);
    return a.fresh;
}

const none = Spot{ .high = 0, .grown = 0, .block = missing, .leaf = 0, .sea = 0, .water = 0 };

fn name(a: *const Atlas, buf: []u8, r: [2]i32, end: []const u8) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/r.{d}.{d}.karte{s}", .{ a.cache, r[0], r[1], end }, 0);
}
fn run(a: *Atlas) void {
    files.title("Pyridium-Karte");
    while (true) {
        a.busy.store(true, .monotonic);
        a.round() catch {};
        a.first.store(false, .monotonic);
        a.busy.store(false, .monotonic);
        const from = files.now();
        while (files.now() - from < recheck) {
            if (a.stop.load(.acquire)) return;
            files.sleep(20);
        }
    }
}
/// Einmal alles ansehen: zuerst, was schon im Zwischenspeicher liegt, dann rechnen, was fehlt
fn round(a: *Atlas) !void {
    var list: std.ArrayList([2]i32) = .empty;
    defer list.deinit(gpa);
    try files.list(gpa, a.folder, &list);
    const Near = struct {
        fn less(eye: [2]f64, p: [2]i32, q: [2]i32) bool {
            return far(eye, p) < far(eye, q);
        }
        fn far(eye: [2]f64, r: [2]i32) f64 {
            return @max(@abs(@as(f64, @floatFromInt(r[0])) * 512 + 256 - eye[0]), @abs(@as(f64, @floatFromInt(r[1])) * 512 + 256 - eye[1]));
        }
    };
    std.mem.sort([2]i32, list.items, a.eye, Near.less);
    var todo: std.ArrayList(Todo) = .empty;
    defer todo.deinit(gpa);
    for (list.items) |r| {
        if (a.stop.load(.monotonic)) return;
        var path: [4200]u8 = undefined;
        const stamp = files.stamp(try std.fmt.bufPrintSentinel(&path, "{s}/r.{d}.{d}.mca", .{ a.folder, r[0], r[1] }, 0)) orelse continue;
        if (stamp[2] < 8192) continue; // noch ohne Inhalt
        files.seize(&a.lock);
        const old: ?[3]i64 = if (a.held.get(r)) |e| e.stamp else null;
        a.lock.unlock();
        if (old) |o| {
            if (std.meta.eql(o, stamp)) continue;
        } else if (try a.recall(r)) |was| {
            if (std.meta.eql(was, stamp)) continue; // sonst taugt das Alte, bis das Neue gerechnet ist
        }
        try todo.append(gpa, .{ .r = r, .stamp = stamp });
    }
    if (todo.items.len == 0) return;
    a.todo = todo.items;
    const cores = std.Thread.getCpuCount() catch 4;
    var next = std.atomic.Value(usize).init(0);
    var threads: [64]?std.Thread = @splat(null);
    const n = @min(threads.len, @min(todo.items.len, cores));
    for (threads[0..n]) |*t| t.* = std.Thread.spawn(.{ .stack_size = 1 << 20 }, work, .{ a, &next }) catch null;
    for (threads) |t| if (t) |x| x.join();
}
fn recall(a: *Atlas, r: [2]i32) !?[3]i64 {
    var path: [4200]u8 = undefined;
    const f = files.File.open(try a.name(&path, r, "")) orelse return null;
    defer f.close();
    var x: extern struct { head: Head, coarse: [block]Spot } = undefined;
    if (f.read(std.mem.asBytes(&x), 0) != @sizeOf(@TypeOf(x)) or x.head.magic != magic or x.head.look != a.look) return null;
    try a.give(r, x.head.stamp, &x.coarse);
    return x.head.stamp;
}
fn give(a: *Atlas, r: [2]i32, stamp: [3]i64, coarse: *const [block]Spot) !void {
    const e = try gpa.create(Entry);
    e.* = .{ .stamp = stamp, .coarse = coarse.* };
    files.seize(&a.lock);
    defer a.lock.unlock();
    errdefer gpa.destroy(e);
    try a.fresh.ensureUnusedCapacity(gpa, 1);
    const slot = try a.held.getOrPut(gpa, r);
    if (slot.found_existing) gpa.destroy(slot.value_ptr.*);
    slot.value_ptr.* = e;
    a.fresh.appendAssumeCapacity(r);
    for (r, &a.lo, &a.hi) |q, *lo, *hi| {
        lo.* = @min(lo.*, q);
        hi.* = @max(hi.*, q);
    }
    a.some.store(true, .monotonic);
    _ = a.news.fetchAdd(1, .monotonic);
}
fn work(a: *Atlas, next: *std.atomic.Value(usize)) void {
    files.title("Pyridium-Karte");
    files.gentle(1); // vor allem anderen im Hintergrund: was die Ringe solange rechnen, wäre gleich überholt
    const s = regions.Survey.create(gpa) catch return;
    defer s.destroy(gpa);
    const page = gpa.create(Page) catch return;
    defer gpa.destroy(page);
    while (!a.stop.load(.monotonic)) {
        const i = next.fetchAdd(1, .monotonic);
        if (i >= a.todo.len) return;
        a.make(a.todo[i], s, page) catch {};
    }
}
fn make(a: *Atlas, t: Todo, s: *regions.Survey, page: *Page) !void {
    var p0: [4200]u8 = undefined;
    try s.load(gpa, try std.fmt.bufPrintSentinel(&p0, "{s}/r.{d}.{d}.mca", .{ a.folder, t.r[0], t.r[1] }, 0));
    const top = tiles - 8 * 8; // hier beginnt die feinste Stufe
    for (page) |*x| for (x) |*o| {
        o.* = none;
    };
    for (0..32) |cz| for (0..32) |cx| {
        if (a.stop.load(.monotonic)) return;
        if (!(s.open(cx, cz) catch false)) continue;
        const sight = Sight.of(a, s) catch continue;
        for (0..4) |j| for (0..4) |i| {
            const x = cx * 4 + i;
            const z = cz * 4 + j;
            page[top + x / 16 + 8 * (z / 16)][x % 16 + 16 * (z % 16)] = a.column(sight, i * fine, j * fine);
        };
    };
    // jede weitere Stufe nimmt jede zweite Spalte, wie auch die Weltgenerierung
    var from: usize = top;
    for (edges[0..3], edges[1..]) |e, half| {
        const to = from - half * half;
        for (0..half * 16) |z| for (0..half * 16) |x| {
            page[to + x / 16 + half * (z / 16)][x % 16 + 16 * (z % 16)] = page[from + 2 * x / 16 + e * (2 * z / 16)][2 * x % 16 + 16 * (2 * z % 16)];
        };
        from = to;
    }
    var p1: [4200]u8 = undefined;
    var p2: [4200]u8 = undefined;
    const part = try a.name(&p1, t.r, ".neu");
    {
        const f = files.File.create(part) orelse return error.CannotWrite;
        errdefer files.remove(part);
        defer f.close();
        const head = Head{ .look = a.look, .stamp = t.stamp };
        if (!f.write(std.mem.asBytes(&head), 0) or !f.write(std.mem.asBytes(page), @sizeOf(Head))) return error.CannotWrite;
    }
    if (!files.replace(part, try a.name(&p2, t.r, ""))) return error.CannotWrite;
    try a.give(t.r, t.stamp, &page[0]);
}
/// Ein geöffneter Chunk, von dem nur die Abschnitte zählen, in denen etwas zu sehen ist
const Sight = struct {
    s: *const regions.Survey,
    some: std.StaticBitSet(regions.tall / 16),
    fn of(a: *const Atlas, s: *regions.Survey) !Sight {
        var q = Sight{ .s = s, .some = .empty };
        var n: usize = regions.tall / 16;
        var solid = false;
        while (n > 0 and !solid) {
            n -= 1;
            if (s.parts[n].count == 0) continue;
            for (try s.palette(n, a.names)) |id| if (id < a.sorts.len and a.sorts[id] != .nothing) q.some.set(n);
            // ein Abschnitt aus lauter festen Blöcken: tiefer sieht niemand
            solid = for (s.parts[n].ids.?) |id| {
                if (id >= a.sorts.len or a.sorts[id] != .cover) break false;
            } else true;
        }
        return q;
    }
    inline fn state(q: Sight, x: usize, y: usize, z: usize) ?u16 {
        if (!q.some.isSet(y / 16)) return null;
        return q.s.state(y / 16, x, y % 16, z);
    }
};
/// Was man von oben sieht: der höchste feste Block, das Laub darüber, das Wasser darauf
fn column(a: *const Atlas, from: anytype, x: usize, z: usize) Spot {
    var o = Spot{ .high = 0, .grown = 0, .block = 0, .leaf = 0, .sea = 0, .water = 0 };
    var crown: usize = 0; // Oberkante des Laubs
    var cap: u16 = 0;
    var y: usize = regions.tall;
    while (y > 0) {
        y -= 1;
        const state = from.state(x, y, z) orelse { // hier ist im ganzen Abschnitt nichts
            y &= ~@as(usize, 15);
            continue;
        };
        switch (if (state < a.sorts.len) a.sorts[state] else .nothing) {
            .nothing => {},
            .snow => if (o.leaf == 0 and o.sea == 0) {
                cap = a.snow;
            },
            .leaf => if (o.sea == 0 and o.leaf == 0) {
                o.leaf = state;
                crown = y + 1;
            },
            .water => if (o.sea == 0) {
                o.sea = @intCast(y + 1);
                o.water = state;
            },
            .cover => {
                o.high = @intCast(y + 1);
                o.block = if (cap != 0 and o.leaf == 0) cap else state;
                break;
            },
        }
    }
    if (o.block == 0) { // schwebendes Laub oder Wasser ohne Grund
        if (o.leaf != 0) {
            o.block = o.leaf;
            o.high = @intCast(crown);
        } else if (o.sea != 0) {
            o.block = o.water;
            o.high = o.sea;
        }
        return .{ .high = o.high, .grown = 0, .block = o.block, .leaf = 0, .sea = 0, .water = 0 };
    }
    if (o.leaf != 0) {
        if (o.sea != 0) o.leaf = 0 else {
            o.grown = @intCast(crown - o.high);
            o.water = cap;
        }
    }
    return o;
}

test "Spalten: Laub, Wasser, Schnee" {
    var a = Atlas{ .sorts = &.{ .nothing, .cover, .leaf, .water, .snow, .nothing }, .snow = 1 };
    const Whole = struct {
        c: *regions.Chunk,
        fn state(q: @This(), x: usize, y: usize, z: usize) ?u16 {
            return q.c[x + 16 * (z + 16 * y)];
        }
    };
    const chunk = try std.testing.allocator.create(regions.Chunk);
    defer std.testing.allocator.destroy(chunk);
    @memset(chunk, 0);
    chunk[256 * 9] = 1;
    chunk[256 * 10] = 5;
    chunk[256 * 14] = 2;
    chunk[256 * 15] = 4;
    try std.testing.expectEqual(Spot{ .high = 10, .grown = 5, .block = 1, .leaf = 2, .sea = 0, .water = 1 }, a.column(Whole{ .c = chunk }, 0, 0));
    chunk[1 + 256 * 9] = 1;
    chunk[1 + 256 * 20] = 3;
    try std.testing.expectEqual(Spot{ .high = 10, .grown = 0, .block = 1, .leaf = 0, .sea = 21, .water = 3 }, a.column(Whole{ .c = chunk }, 1, 0));
    try std.testing.expectEqual(0, a.column(Whole{ .c = chunk }, 2, 0).block);
}
