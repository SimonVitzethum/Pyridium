//! Chunks auf Anfrage: dieselbe feste Reihenfolge wie in full.zig, aber auf einem unbegrenzten Raster.
//! Eine Kachel (8x8 Chunks) ist fertig, wenn alles, was in sie hineinragen kann, gesetzt ist; dafür braucht
//! es das Gelände von 5x3 Kacheln. Was herumliegt, bleibt für die Nachbarn liegen, bis der Platz knapp wird.
//! Vergessenes wird nie einzeln nachgerechnet (Merkmale würden doppelt gesetzt), sondern in einem neuen
//! Zeitalter; das Ergebnis ist dasselbe.
const std = @import("std");
const builtin = @import("builtin");
const w = @import("world.zig");
const gen = @import("gen.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const li = @import("light.zig");
const ort = @import("ort.zig");
const bart = @import("bart.zig");
const la = @import("laden.zig");
const Ground = @import("grund.zig").Ground;
const rock = @import("rock.zig");
const N = w.N;
const STRIP = 4;
const bau = @import("bau.zig");
const far = @import("far.zig");
const krone = @import("krone.zig");
const Crown = krone.Crown;
const big = std.heap.page_allocator; // leer, darauf verlassen sich Kacheln und Licht
const gpa = @import("vault.zig").allocator;

// ------------------------------------------------------------ Schloss mit Warteliste
const Lock = if (builtin.os.tag == .windows) struct {
    m: usize = 0,
    extern "kernel32" fn AcquireSRWLockExclusive(*usize) callconv(.winapi) void;
    extern "kernel32" fn ReleaseSRWLockExclusive(*usize) callconv(.winapi) void;
    fn hold(l: *Lock) void {
        AcquireSRWLockExclusive(&l.m);
    }
    fn free(l: *Lock) void {
        ReleaseSRWLockExclusive(&l.m);
    }
} else struct {
    m: std.c.pthread_mutex_t = .{},
    fn hold(l: *Lock) void {
        _ = std.c.pthread_mutex_lock(&l.m);
    }
    fn free(l: *Lock) void {
        _ = std.c.pthread_mutex_unlock(&l.m);
    }
};
const Bell = if (builtin.os.tag == .windows) struct {
    c: usize = 0,
    extern "kernel32" fn SleepConditionVariableSRW(*usize, *usize, u32, u32) callconv(.winapi) c_int;
    extern "kernel32" fn WakeAllConditionVariable(*usize) callconv(.winapi) void;
    extern "kernel32" fn WakeConditionVariable(*usize) callconv(.winapi) void;
    fn wait(b: *Bell, l: *Lock) void {
        _ = SleepConditionVariableSRW(&b.c, &l.m, 0xffffffff, 0);
    }
    /// false: Zeit abgelaufen
    fn until(b: *Bell, l: *Lock, seconds: u32) bool {
        return SleepConditionVariableSRW(&b.c, &l.m, seconds * 1000, 0) != 0;
    }
    fn all(b: *Bell) void {
        WakeAllConditionVariable(&b.c);
    }
    fn one(b: *Bell) void {
        WakeConditionVariable(&b.c);
    }
} else struct {
    c: std.c.pthread_cond_t = .{},
    fn wait(b: *Bell, l: *Lock) void {
        _ = std.c.pthread_cond_wait(&b.c, &l.m);
    }
    fn until(b: *Bell, l: *Lock, seconds: u32) bool {
        var t: std.c.timespec = undefined;
        _ = std.c.clock_gettime(.REALTIME, &t);
        t.sec += seconds;
        return std.c.pthread_cond_timedwait(&b.c, &l.m, &t) == .SUCCESS;
    }
    fn all(b: *Bell) void {
        _ = std.c.pthread_cond_broadcast(&b.c);
    }
    fn one(b: *Bell) void {
        _ = std.c.pthread_cond_signal(&b.c);
    }
};

/// Wird dem Rechner der Speicher knapp?
fn scarce() bool {
    if (builtin.os.tag == .windows) {
        const Status = extern struct { size: u32 = 64, load: u32 = 0, rest: [7]u64 = @splat(0) };
        const F = struct {
            extern "kernel32" fn GlobalMemoryStatusEx(*Status) callconv(.winapi) c_int;
        };
        var m = Status{};
        return F.GlobalMemoryStatusEx(&m) != 0 and m.rest[1] < 2 << 30;
    }
    const f = std.c.open("/proc/meminfo", .{});
    if (f < 0) return false;
    defer _ = std.c.close(f);
    var t: [256]u8 = undefined;
    const n = std.c.read(f, &t, t.len);
    if (n <= 0) return false;
    var it = std.mem.tokenizeAny(u8, t[0..@intCast(n)], ": \n");
    while (it.next()) |k| if (std.mem.eql(u8, k, "MemAvailable")) return (std.fmt.parseInt(u64, it.next() orelse "", 10) catch return false) < 2 << 20;
    return false;
}

// ------------------------------------------------------------ Raster
pub const Tile = struct { c: [N * N]vw.Chunk, starts: std.ArrayList(*const ort.Start) };
const Kind = enum(u8) { land, vert, hori, corner, end };
fn bin(t: *Tile) void {
    t.starts.deinit(gpa);
    big.destroy(t);
    _ = held.fetchSub(1, .monotonic);
}
/// Rechenplatz für Fragen nach Anfängen
const Hand = struct {
    ar: std.heap.ArenaAllocator,
    gd: *Ground,
    fn free(h: *Hand) void {
        var a = h.ar;
        a.deinit();
    }
};
/// Platz, um das Licht einer Kachel zu rechnen; nur so viele, wie es zugleich braucht
const Lamp = struct { ar: std.heap.ArenaAllocator, ws: *li.Ws };
const Plain = struct { ar: std.heap.ArenaAllocator, f: far.Far, t: far.Tile };
/// Eine Spalte der weiten Ferne; Höhen zählen ab dem Boden der Dimension
pub const Spot = extern struct {
    high: u16, // so viele Blöcke hoch ist das Gelände
    grown: u16, // so viele stehen als Bewuchs darauf
    block: u16, // oberster Block; für 0 steht hier nichts
    leaf: u16, // Bewuchs
    sea: u16, // so hoch steht Wasser oder Eis, 0: keines
    water: u16, // und das ist es
};
const State = enum { none, asked, there, lost };
const Node = struct {
    x: i32,
    z: i32,
    t: ?*Tile = null,
    st: State = .none,
    need: [5]u8 = .{ 0, 2, 4, 2, 4 },
    pins: u32 = 0, // Aufträge, die diese Kachel noch brauchen
    raw: u32 = 0, // Leser der Blöcke
    use: u32 = 0, // Aufgaben, die sie gerade anfassen
    full: bool = false, // für das Spiel verlangt: Licht und Verpacken
    ended: bool = false, // alle Merkmale gesetzt
    busy: bool = false, // Verpacken läuft
    seen: u64 = 0,
};
const Epoch = struct { m: std.AutoHashMapUnmanaged([2]i32, *Node) = .empty, open: u32 = 0, jobs: u32 = 0 };
const Task = struct { k: Kind, e: *Epoch, n: *Node };
const Pack = struct { data: []u8, seen: u64 };
const Own = struct { gd: *Ground, beard: bart.Beard, born: std.atomic.Value(u32) = .init(std.math.maxInt(u32)) };
pub const Done = extern struct { x: i32, z: i32 };

const least = 24; // so viele Kacheln braucht ein Auftrag
const share = 48; // so viele bekommt jede Welt, auch wenn andere das Budget belegen
var held: std.atomic.Value(usize) = .init(0); // Kacheln aller Welten zusammen
const sweeps = 40; // so viele Kacheln, bis Säulen und Anfänge aufgeräumt werden
const rest = 5; // Sekunden ohne Arbeit, bis ein Faden alles hergibt

pub const Service = struct {
    awake: usize = 0, // Fäden, die ihren Speicher haben
    arena: std.heap.ArenaAllocator,
    all: la.All,
    area: *w.Area,
    cls: li.Class,
    seed: i64,
    build: bool, // Bauwerke
    layers: usize, // Höhe der Dimension in Abschnitten
    wide: u5, // Bit je Block, wenn die Palette nicht reicht
    lock: Lock = .{},
    work_: Bell = .{},
    ready: Bell = .{},
    stop: bool = false,
    epochs: std.ArrayList(*Epoch) = .empty,
    tasks: std.ArrayList(Task) = .empty, // alles nach dem Gelände, letztes zuerst
    first: std.ArrayList(Task) = .empty, // Gelände, das das Spiel braucht
    later: std.ArrayList(Task) = .empty, // Gelände für die Ferne
    ends: std.ArrayList(Done) = .empty,
    packs: std.AutoHashMapUnmanaged([2]i32, Pack) = .empty,
    packed_: usize = 0,
    pool: std.ArrayList(*Tile) = .empty,
    live: usize = 0,
    most: usize, // so viele Kacheln, bevor alte weichen
    clock: u64 = 0,
    swept: u32 = 0,
    owns: []Own,
    threads: []std.Thread,
    lamps: std.ArrayList(*Lamp) = .empty,
    hands: std.ArrayList(*Hand) = .empty, // für Fragen nach Anfängen

    plains: std.ArrayList(*Plain) = .empty, // für die weite Ferne, einer je Faden, der gerade fragt
    crown: ?*const Crown = null,
    crowning: Lock = .{},
    flat: bool = true, // falsch: diese Dimension hat keine Landform, die man von oben sieht

    pub fn open(own: []const u8, all: []const u8, seed: i64, build: bool, layers: usize, threads: usize, bytes: usize) !*Service {
        const s = try big.create(Service);
        errdefer big.destroy(s);
        s.* = .{ .arena = .init(big), .all = undefined, .area = undefined, .cls = undefined, .seed = seed, .build = build, .layers = layers, .wide = undefined, .most = @max(least, bytes / @sizeOf(Tile)), .owns = undefined, .threads = &.{} };
        errdefer s.arena.deinit();
        const aa = s.arena.allocator();
        s.all = try la.All.open(aa, own, all, seed);
        if (s.all.l.miss.count() > 0) return error.UnbekannteMerkmale;
        if (build and s.all.world.miss.count() > 0) return error.UnbekannteBauwerke;
        rock.contents = false;
        s.area = try w.Area.init(aa, s.all.g, s.all.bt, s.all.cv, 0, 0, 0);
        s.cls = try li.classes(aa, try s.all.text(aa, "licht.txt"));
        s.wide = @intCast(std.math.log2_int_ceil(usize, s.cls.len));
        s.owns = try aa.alloc(Own, threads);
        const l = try aa.alloc(std.Thread, threads);
        for (l, s.owns, 0..) |*t, *o, i| {
            o.* = .{ .gd = undefined, .beard = undefined };
            t.* = std.Thread.spawn(.{ .stack_size = 16 << 20 }, run, .{ s, o }) catch |e| {
                s.threads = l[0..i];
                s.halt();
                return e;
            };
        }
        s.threads = l;
        return s;
    }
    fn halt(s: *Service) void {
        s.lock.hold();
        s.stop = true;
        s.lock.free();
        s.work_.all();
        s.ready.all();
        for (s.threads) |t| t.join();
    }
    pub fn close(s: *Service) void {
        s.halt();
        for (s.plains.items) |q| {
            var a = q.ar;
            a.deinit();
        }
        s.plains.deinit(gpa);
        if (s.crown) |c| big.destroy(c);
        for (s.epochs.items) |e| s.forget(e);
        s.epochs.deinit(gpa);
        for (s.pool.items) |t| {
            bin(t);
        }
        s.pool.deinit(gpa);
        var it = s.packs.valueIterator();
        while (it.next()) |p| gpa.free(p.data);
        s.packs.deinit(gpa);
        s.tasks.deinit(gpa);
        s.first.deinit(gpa);
        s.later.deinit(gpa);
        s.ends.deinit(gpa);
        s.spare();
        s.hands.deinit(gpa);
        s.lamps.deinit(gpa);
        s.all.world.sweep(std.math.maxInt(u32));
        s.area.deinit();
        s.all.close();
        s.arena.deinit();
        big.destroy(s);
    }
    fn forget(s: *Service, e: *Epoch) void {
        var it = e.m.valueIterator();
        while (it.next()) |n| {
            if (n.*.t) |t| {
                s.pool.append(gpa, t) catch {};
                s.live -= 1;
            }
            gpa.destroy(n.*);
        }
        e.m.deinit(gpa);
        gpa.destroy(e);
    }

    // -------------------------------------------------------- Planung, alles unter dem Schloss
    fn node(e: *Epoch, x: i32, z: i32) *Node {
        const g = e.m.getOrPut(gpa, .{ x, z }) catch @panic("Speicher");
        if (!g.found_existing) {
            const n = gpa.create(Node) catch @panic("Speicher");
            n.* = .{ .x = x, .z = z };
            g.value_ptr.* = n;
        }
        return g.value_ptr.*;
    }
    /// Zeitalter, in dem sich diese Kachel noch fertigstellen lässt
    fn epoch(s: *Service, x: i32, z: i32) *Epoch {
        if (s.epochs.getLastOrNull()) |e| {
            const ok = for (0..15) |i| {
                const n = e.m.get(.{ x + @as(i32, @intCast(i % 5)) - 2, z + @as(i32, @intCast(i / 5)) - 1 }) orelse continue;
                if (n.st == .lost) break false;
            } else true;
            if (ok) return e;
            if (e.open == 0 and e.jobs == 0) {
                _ = s.epochs.pop();
                s.forget(e);
            }
        }
        const e = gpa.create(Epoch) catch @panic("Speicher");
        e.* = .{};
        s.epochs.append(gpa, e) catch @panic("Speicher");
        return e;
    }
    fn pin(s: *Service, e: *Epoch, x: i32, z: i32, now: bool) *Node {
        s.clock += 1;
        e.open += 1;
        for (0..15) |i| {
            const n = node(e, x + @as(i32, @intCast(i % 5)) - 2, z + @as(i32, @intCast(i / 5)) - 1);
            n.pins += 1;
            n.seen = s.clock;
            if (n.st == .none) {
                n.st = .asked;
                e.jobs += 1;
                (if (now) &s.first else &s.later).append(gpa, .{ .k = .land, .e = e, .n = n }) catch @panic("Speicher");
            }
        }
        s.work_.all();
        return e.m.get(.{ x, z }).?;
    }
    fn unpin(s: *Service, e: *Epoch, x: i32, z: i32) void {
        for (0..15) |i| e.m.get(.{ x + @as(i32, @intCast(i % 5)) - 2, z + @as(i32, @intCast(i / 5)) - 1 }).?.pins -= 1;
        e.open -= 1;
        s.leave(e);
    }
    /// ein altes Zeitalter, das niemand mehr braucht, verschwindet
    fn leave(s: *Service, e: *Epoch) void {
        if (e.open == 0 and e.jobs == 0 and s.epochs.getLast() != e) for (s.epochs.items, 0..) |q, i| if (q == e) {
            _ = s.epochs.orderedRemove(i);
            s.forget(e);
            break;
        };
    }
    /// eine Vorbedingung ist erfüllt
    fn met(s: *Service, e: *Epoch, k: Kind, x: i32, z: i32) void {
        const n = node(e, x, z);
        const q = &n.need[@intFromEnum(k)];
        q.* -= 1;
        if (q.* != 0) return;
        if (k == .end) return s.over(e, n);
        s.queue(.{ .k = k, .e = e, .n = n });
    }
    /// Kacheln, die eine Aufgabe anfasst: Ecke und Zahl je Richtung
    fn reach(t: Task) [4]i32 {
        return switch (t.k) {
            .land => .{ t.n.x, t.n.z, 1, 1 },
            .vert => .{ t.n.x, t.n.z, 2, 1 },
            .hori => .{ t.n.x, t.n.z, 1, 2 },
            .corner => .{ t.n.x, t.n.z, 2, 2 },
            .end => .{ t.n.x - 1, t.n.z - 1, 3, 3 },
        };
    }
    fn queue(s: *Service, t: Task) void {
        const r = reach(t);
        const n: usize = @intCast(r[2] * r[3]);
        // Ist etwas davon schon vergessen, braucht diese Aufgabe niemand mehr
        for (0..n) |i| if (node(t.e, r[0] + @rem(@as(i32, @intCast(i)), r[2]), r[1] + @divTrunc(@as(i32, @intCast(i)), r[2])).st != .there) return;
        for (0..n) |i| node(t.e, r[0] + @rem(@as(i32, @intCast(i)), r[2]), r[1] + @divTrunc(@as(i32, @intCast(i)), r[2])).use += 1;
        t.e.jobs += 1;
        s.tasks.append(gpa, t) catch @panic("Speicher");
    }
    fn done(s: *Service, t: Task) void {
        const r = reach(t);
        if (t.k != .land) for (0..@intCast(r[2] * r[3])) |i| {
            node(t.e, r[0] + @rem(@as(i32, @intCast(i)), r[2]), r[1] + @divTrunc(@as(i32, @intCast(i)), r[2])).use -= 1;
        };
        t.e.jobs -= 1;
        s.leave(t.e);
    }
    /// alle Merkmale der Kachel stehen
    fn over(s: *Service, e: *Epoch, n: *Node) void {
        n.ended = true;
        if (n.full) s.wrap(e, n);
        if (n.raw > 0) s.ready.all();
    }
    fn wrap(s: *Service, e: *Epoch, n: *Node) void {
        if (n.busy) return;
        n.busy = true;
        s.queue(.{ .k = .end, .e = e, .n = n });
        s.work_.one();
    }
    fn blank(s: *Service) *Tile {
        s.live += 1;
        const most = if (s.live > least and s.live <= s.most and s.pool.items.len == 0 and scarce()) least else most: {
            const others = held.load(.monotonic) -| (s.live - 1 + s.pool.items.len);
            break :most @min(s.most, @max(share, s.most -| others));
        };
        if (s.live > most) while (true) {
            // Die am längsten unberührte Kachel weicht
            var old: ?*Node = null;
            for (s.epochs.items) |e| {
                var it = e.m.valueIterator();
                while (it.next()) |n| if (n.*.t != null and n.*.st == .there and n.*.pins == 0 and n.*.use == 0 and (old == null or n.*.seen < old.?.seen)) {
                    old = n.*;
                };
            }
            const n = old orelse break;
            n.st = .lost;
            s.live -= 1;
            const t = n.t.?;
            n.t = null;
            if (s.live <= most) return t;
            bin(t);
        };
        if (s.pool.pop()) |t| return t;
        const t = big.create(Tile) catch @panic("Speicher");
        _ = held.fetchAdd(1, .monotonic);
        la.thin(t[0..1]);
        t.starts = .empty;
        if (std.debug.runtime_safety) @memset(std.mem.asBytes(&t.c), 0);
        for (&t.c) |*c| c.top = 0; // frische Seiten sind Luft und kosten erst etwas, wenn dort ein Block steht
        return t;
    }

    // -------------------------------------------------------- weite Ferne
    /// 16x16 Spalten im Abstand `step`, nur Landform, Oberfläche und Bewuchs. Rechnet auf dem Faden, der fragt
    pub fn plain(s: *Service, step: i32, x: i32, z: i32, out: *[256]Spot) bool {
        s.crowning.hold();
        if (s.flat and s.crown == null) s.crown = krone.learn(big, &s.all, s.seed, 6, @max(1, s.threads.len / 2)) catch null;
        const flat = s.flat;
        s.crowning.free();
        if (!flat) return false;
        s.lock.hold();
        const idle = s.plains.pop();
        const stop = s.stop;
        s.lock.free();
        if (stop and idle == null) return false;
        const q = idle orelse new: {
            var ar = std.heap.ArenaAllocator.init(big);
            const n = ar.allocator().create(Plain) catch @panic("Speicher");
            n.f = far.Far.init(ar.allocator(), s.all.g, s.all.bt, s.all.sys) catch {
                ar.deinit();
                s.crowning.hold();
                defer s.crowning.free();
                s.flat = false;
                return false;
            };
            n.f.crown = s.crown;
            n.ar = ar;
            break :new n;
        };
        defer {
            s.lock.hold();
            s.plains.append(gpa, q) catch @panic("Speicher");
            s.lock.free();
        }
        q.f.pace(step);
        q.f.tile(x, z, &q.t);
        const g = s.all.g;
        const level: i32 = g.sea - g.minY;
        var bed: u16 = g.stone; // der letzte feste Boden
        for (out, 0..) |*o, i| {
            const a = i >> 4;
            const b = i & 15;
            const h: i32 = q.t.h[a][b] - g.minY;
            const cold = q.t.ice[a] >> @intCast(b) & 1 != 0;
            o.* = .{ .high = @intCast(@max(h, 0)), .grown = 0, .block = q.t.block[a][b], .leaf = 0, .sea = 0, .water = 0 };
            if (q.f.rough != null) {
                if (h <= 0) o.block = 0;
            } else if (h < level) {
                o.sea = @intCast(level);
                o.water = if (cold) s.all.sys.ice else g.water;
            } else if (h > 0 and s.all.d.block[o.block] == s.all.d.block[g.water]) {
                // Pfützen in Sümpfen: die Oberfläche selbst ist Wasser
                o.sea = o.high;
                o.water = if (cold) s.all.sys.ice else g.water;
                o.high -= 1;
                o.block = bed;
            } else if (q.t.high[a][b] != 0) {
                o.grown = q.t.high[a][b];
                o.leaf = q.t.leaf[a][b];
                if (cold) o.water = s.all.sys.snow; // liegt auf dem Laub
            } else if (cold) o.block = s.all.sys.snow;
            if (o.sea == 0 and o.block != 0) bed = o.block;
        }
        return true;
    }
    // -------------------------------------------------------- Fragen von außen
    /// Das Spiel braucht diese Kachel; sie erscheint in `next`
    pub fn want(s: *Service, x: i32, z: i32) void {
        s.lock.hold();
        defer s.lock.free();
        for (s.epochs.items) |e| if (e.m.get(.{ x, z })) |n| if (n.full) return;
        const e = s.epoch(x, z);
        const n = s.pin(e, x, z, true);
        n.full = true;
        if (n.ended) s.wrap(e, n);
    }
    /// wartet auf die nächste fertige Kachel; null beim Schließen
    pub fn next(s: *Service) ?Done {
        s.lock.hold();
        defer s.lock.free();
        while (true) {
            if (s.stop) return null;
            if (s.ends.items.len > 0) return s.ends.orderedRemove(0);
            s.ready.wait(&s.lock);
        }
    }
    /// verpackter Chunk; gehört danach dem Aufrufer (`drop`)
    pub fn take(s: *Service, cx: i32, cz: i32) ?[]u8 {
        s.lock.hold();
        defer s.lock.free();
        const p = (s.packs.fetchRemove(.{ cx, cz }) orelse return null).value;
        s.packed_ -= p.data.len;
        return p.data;
    }
    pub fn drop(p: []u8) void {
        gpa.free(p);
    }
    /// Die Blöcke einer Kachel festhalten, bis `release` kommt
    pub fn hold(s: *Service, x: i32, z: i32) *Epoch {
        s.lock.hold();
        defer s.lock.free();
        const e = s.epoch(x, z);
        s.pin(e, x, z, false).raw += 1;
        return e;
    }
    pub fn release(s: *Service, e: *Epoch, x: i32, z: i32) void {
        s.lock.hold();
        defer s.lock.free();
        e.m.get(.{ x, z }).?.raw -= 1;
        s.unpin(e, x, z);
    }
    /// wartet, bis die gehaltene Kachel fertig ist; null beim Schließen
    pub fn wait(s: *Service, e: *Epoch, x: i32, z: i32) ?*Tile {
        s.lock.hold();
        defer s.lock.free();
        const n = e.m.get(.{ x, z }).?;
        while (!n.ended) {
            if (s.stop) return null;
            s.ready.wait(&s.lock);
        }
        return n.t.?;
    }
    /// Gleicher Anfang wie beim Bauen; für das Spiel, das ihn sich merken muss: Fassung, dann Höhe je Teil
    pub fn start(s: *Service, name: []const u8, cx: i32, cz: i32, o: *[16]i32) bool {
        const q = s.all.world;
        const st = for (q.structs) |e| {
            if (std.mem.eql(u8, e.name, name)) break e;
        } else return false;
        s.lock.hold();
        const old = s.hands.pop();
        s.lock.free();
        const hand = old orelse new: {
            var ar = std.heap.ArenaAllocator.init(big);
            const h = ar.allocator().create(Hand) catch return false;
            h.ar = ar; // ab hier nur noch über den endgültigen Platz
            h.gd = Ground.init(h.ar.allocator(), s.all.g, s.all.bt, s.all.plan) catch {
                h.free();
                return false;
            };
            break :new h;
        };
        const gd = hand.gd;
        defer {
            s.lock.hold();
            s.hands.append(gpa, hand) catch {};
            s.lock.free();
        }
        const e = q.make(gd, st, cx, cz) orelse return false;
        defer {
            var ar = e.ar.promote(gpa);
            ar.deinit();
        }
        const r = &(e.rec orelse return false);
        o.* = @splat(r.at.y);
        o[0] = @intCast(r.index());
        for (o[1..][0..@min(15, r.dy.len)], r.dy[0..@min(15, r.dy.len)]) |*a, b| a.* = b;
        return true;
    }

    pub fn blocks(s: *Service, cx: i32, cz: i32, nx: u32, nz: u32, ctx: *anyopaque, need: Need, sink: Sink) bool {
        const Hold = struct { e: *Epoch, x: i32, z: i32, m: u64 };
        const x0 = @divFloor(cx, N);
        const z0 = @divFloor(cz, N);
        const wide_: usize = @intCast(@divFloor(cx + @as(i32, @intCast(nx)) - 1, N) - x0 + 1);
        const long: usize = @intCast(@divFloor(cz + @as(i32, @intCast(nz)) - 1, N) - z0 + 1);
        // Zeile für Zeile und nur wenig im Voraus, sonst hielte eine große Fläche alles auf einmal fest
        // Ein kleines Stück dagegen wird gleich gebraucht: alles auf einmal
        var ring: [128]Hold = undefined;
        const ahead = if (wide_ * long <= ring.len) ring.len else @min(32, wide_ + 4);
        var from: usize = 0;
        var to: usize = 0;
        var next_: usize = 0;
        var ok = true;
        while (true) {
            while (ok and to - from < ahead and next_ < wide_ * long) : (next_ += 1) {
                const tx = x0 + @as(i32, @intCast(next_ % wide_));
                const tz = z0 + @as(i32, @intCast(next_ / wide_));
                var m: u64 = 0;
                for (0..N * N) |i| {
                    const x = tx * N + @as(i32, @intCast(i % N));
                    const z = tz * N + @as(i32, @intCast(i / N));
                    if (x < cx or z < cz or x >= cx + @as(i32, @intCast(nx)) or z >= cz + @as(i32, @intCast(nz))) continue;
                    if (need(ctx, x, z) != 0) m |= @as(u64, 1) << @intCast(i);
                }
                if (m == 0) continue;
                ring[to % ring.len] = .{ .e = s.hold(tx, tz), .x = tx, .z = tz, .m = m };
                to += 1;
            }
            if (from == to) return ok;
            const q = ring[from % ring.len];
            from += 1;
            defer s.release(q.e, q.x, q.z);
            if (!ok) continue;
            const t = s.wait(q.e, q.x, q.z) orelse {
                ok = false;
                continue;
            };
            for (&t.c, 0..) |*c, i| if (q.m >> @intCast(i) & 1 != 0 and ok) {
                ok = sink(ctx, q.x * N + @as(i32, @intCast(i % N)), q.z * N + @as(i32, @intCast(i / N)), @ptrCast(&c.blk)) != 0;
            };
        }
    }
    // -------------------------------------------------------- Arbeit
    fn run(s: *Service, own: *Own) void {
        if (builtin.os.tag == .linux) {
            _ = setpriority(0, 0, 10); // gilt unter Linux je Faden
            _ = std.os.linux.syscall2(.prctl, 15, @intFromPtr("Worker-Pyridgen")); // PR_SET_NAME; Pyridium hält Kerne vor ihnen frei
        }
        while (true) {
            s.lock.hold();
            while (!s.stop and s.tasks.items.len + s.first.items.len + s.later.items.len == 0) s.work_.wait(&s.lock);
            const stop = s.stop;
            if (!stop) s.awake += 1;
            s.lock.free();
            if (stop) return;
            s.shift(own);
            bau.leave();
        }
    }
    fn spare(s: *Service) void {
        for (s.hands.items) |h| h.free();
        s.hands.clearRetainingCapacity();
        for (s.lamps.items) |l| {
            var a = l.ar;
            a.deinit();
        }
        s.lamps.clearRetainingCapacity();
    }
    /// Alle Fäden ruhen: weg mit allem, was sich neu rechnen lässt. Unter dem Schloss
    fn clean(s: *Service) void {
        var i = s.epochs.items.len;
        while (i > 0) {
            i -= 1;
            const e = s.epochs.items[i];
            if (e.open != 0 or e.jobs != 0) continue;
            _ = s.epochs.orderedRemove(i);
            s.forget(e);
        }
        for (s.pool.items) |t| {
            bin(t);
        }
        s.pool.clearRetainingCapacity();
        s.spare();
        s.area.clear();
        if (s.epochs.items.len == 0) s.all.world.sweep(std.math.maxInt(u32));
    }
    /// Arbeitet, bis es eine Weile nichts mehr gibt
    fn shift(s: *Service, own: *Own) void {
        var ar = std.heap.ArenaAllocator.init(big);
        defer ar.deinit();
        const aa = ar.allocator();
        var q = gen.Worker.init(aa, s.area, s.all.plan, s.all.sys) catch @panic("Speicher");
        var v = vw.View.init(s.all.d);
        v.cls = s.cls;
        own.beard = .{ .al = aa };
        if (s.build) {
            own.gd = Ground.init(aa, s.all.g, s.all.bt, s.all.plan) catch @panic("Speicher");
            q.r.beard = &own.beard;
        }
        const o = aa.create(li.Out) catch @panic("Speicher");
        while (true) {
            s.lock.hold();
            const found: ?Task = while (!s.stop) {
                if (s.tasks.pop()) |t| break t;
                const l = if (s.first.items.len > 0) &s.first else &s.later;
                if (l.items.len > 0) {
                    const t = l.orderedRemove(0);
                    t.n.t = s.blank();
                    break t;
                }
                if (!s.work_.until(&s.lock, rest) and s.tasks.items.len + s.first.items.len + s.later.items.len == 0) break null;
            } else null;
            const t = found orelse {
                s.awake -= 1;
                if (s.awake == 0 and !s.stop) s.clean();
                s.lock.free();
                return;
            };
            s.lock.free();
            const e = t.e;
            const x = t.n.x;
            const z = t.n.z;
            switch (t.k) {
                .land => {
                    s.land(&q, &v, own, t);
                    s.lock.hold();
                    t.n.st = .there;
                    // Erst jetzt: dazwischen wüsste das Aufräumen nicht, dass das Stück seine Bauwerke noch braucht
                    own.born.store(std.math.maxInt(u32), .release);
                    s.met(e, .vert, x, z);
                    s.met(e, .vert, x - 1, z);
                },
                .vert => {
                    s.box(e, &v, x * N + N - 1, z * N + 1, 2, N - 2);
                    s.lock.hold();
                    for ([_]i32{ 0, -1 }) |a| for ([_]i32{ 0, 1 }) |b| s.met(e, .hori, x + b, z + a);
                },
                .hori => {
                    s.box(e, &v, x * N + 1, z * N + N - 1, N - 2, 2);
                    s.lock.hold();
                    s.met(e, .corner, x, z);
                    s.met(e, .corner, x - 1, z);
                },
                .corner => {
                    s.box(e, &v, x * N + N - 1, z * N + N - 1, 2, 2);
                    s.lock.hold();
                    for ([_]i32{ 0, 1 }) |a| for ([_]i32{ 0, 1 }) |b| s.met(e, .end, x + b, z + a);
                },
                .end => {
                    s.lock.hold();
                    const idle = s.lamps.pop();
                    s.lock.free();
                    const ws = idle orelse new: {
                        var a = std.heap.ArenaAllocator.init(big);
                        const l = a.allocator().create(Lamp) catch @panic("Speicher");
                        l.ar = a;
                        l.ws = li.Ws.init(l.ar.allocator()) catch @panic("Speicher");
                        break :new l;
                    };
                    var out: [N * N][]u8 = undefined;
                    s.finish(t, ws.ws, o, &out);
                    s.lock.hold();
                    s.lamps.append(gpa, ws) catch @panic("Speicher");
                    s.clock += 1;
                    for (out, 0..) |d, i| {
                        const old = s.packs.fetchPut(gpa, .{ x * N + @as(i32, @intCast(i % N)), z * N + @as(i32, @intCast(i / N)) }, .{ .data = d, .seen = s.clock }) catch @panic("Speicher");
                        s.packed_ += d.len;
                        if (old) |p| {
                            s.packed_ -= p.value.data.len;
                            gpa.free(p.value.data);
                        }
                    }
                    t.n.busy = false;
                    t.n.full = false;
                    s.unpin(e, x, z);
                    s.ends.append(gpa, .{ .x = x, .z = z }) catch @panic("Speicher");
                    s.trim();
                    s.ready.all();
                },
            }
            s.done(t);
            if (s.tasks.items.len > 1) s.work_.all() else if (s.tasks.items.len == 1) s.work_.one();
            s.lock.free();
        }
    }
    /// Verpacktes, das niemand abholt
    fn trim(s: *Service) void {
        while (s.packed_ > 256 << 20) {
            var min: u64 = std.math.maxInt(u64);
            var it = s.packs.valueIterator();
            while (it.next()) |p| min = @min(min, p.seen);
            var dead: [N * N][2]i32 = undefined;
            var n: usize = 0;
            var again = s.packs.iterator();
            while (again.next()) |p| if (p.value_ptr.seen == min and n < dead.len) {
                dead[n] = p.key_ptr.*;
                n += 1;
            };
            for (dead[0..n]) |k| {
                const p = s.packs.fetchRemove(k).?.value;
                s.packed_ -= p.data.len;
                gpa.free(p.data);
            }
            if (n == 0) return;
        }
    }
    fn land(s: *Service, q: *gen.Worker, v: *vw.View, own: *Own, t: Task) void {
        const m = t.n.t.?;
        // Angemeldet vor dem Zählen: wer uns beim Aufräumen übersieht, hat eine kleinere Nummer als wir
        own.born.store(s.area.tick.load(.seq_cst), .seq_cst);
        const born = s.area.tick.fetchAdd(1, .seq_cst) + 1;
        own.born.store(born, .seq_cst);
        s.lock.hold();
        if (born -% s.swept >= sweeps) {
            s.swept = born;
            var min = born;
            for (s.owns) |*o| min = @min(min, o.born.load(.seq_cst));
            for (s.epochs.items) |e| {
                var it = e.m.valueIterator();
                while (it.next()) |n| if (n.*.t) |c| if (n.*.st == .there) for (c.starts.items) |x| @constCast(x).used.store(min, .monotonic);
            }
            s.area.sweep(min);
            s.all.world.sweep(min);
        }
        s.lock.free();
        q.r.st.time = born;
        const cx = t.n.x * N;
        const cz = t.n.z * N;
        m.starts.clearRetainingCapacity();
        if (s.build) {
            s.all.world.near(own.gd, cx, cz, N, born, &m.starts, gpa);
            own.beard.gather(m.starts.items, cx, cz, N);
        }
        q.r.density(cx, cz);
        for (0..N * N) |j| {
            const k = j / (STRIP * N) * STRIP + j % (STRIP * N) / STRIP * N + j % STRIP;
            const c = &m.c[k];
            q.blk = &c.blk;
            c.top = @intCast(q.chunk(k % N, k / N, 3, @intCast(c.top)));
            c.biomes(s.area.biomes(&q.r.st, cx + @as(i32, @intCast(k % N)), cz + @as(i32, @intCast(k / N))));
            c.heights(s.all.d);
            c.light(s.cls);
            if (k % N >= 2 and k / N >= 2) {
                for (&v.c, 0..) |*y, i| y.* = &m.c[k - N - 1 - (N + 1) + i / 3 * N + i % 3];
                s.deco(v, cx + @as(i32, @intCast(k % N)) - 1, cz + @as(i32, @intCast(k / N)) - 1, m.starts.items);
            }
        }
    }
    fn deco(s: *Service, v: *vw.View, cx: i32, cz: i32, starts: []const *const ort.Start) void {
        var have: u128 = 0;
        for (v.c) |c| have |= c.mask;
        ft.chunk(v, s.all.steps, s.seed, cx, cz, have, starts);
    }
    fn box(s: *Service, e: *Epoch, v: *vw.View, x0: i32, z0: i32, nx: i32, nz: i32) void {
        // Die vier Kacheln rechts und unten; mehr berührt keine Aufgabe
        const tx = @divFloor(x0 - 1, N);
        const tz = @divFloor(z0 - 1, N);
        var t: [4]?*Tile = undefined;
        s.lock.hold();
        for (&t, 0..) |*o, i| o.* = if (e.m.get(.{ tx + @as(i32, @intCast(i % 2)), tz + @as(i32, @intCast(i / 2)) })) |n| n.t else null;
        s.lock.free();
        var z = z0;
        while (z < z0 + nz) : (z += 1) {
            var x = x0;
            while (x < x0 + nx) : (x += 1) {
                for (&v.c, 0..) |*o, i| {
                    const ax = x + @as(i32, @intCast(i % 3)) - 1 - tx * N;
                    const az = z + @as(i32, @intCast(i / 3)) - 1 - tz * N;
                    o.* = &t[@intCast(@divTrunc(az, N) * 2 + @divTrunc(ax, N))].?.c[@intCast(@rem(az, N) * N + @rem(ax, N))];
                }
                const m = t[@intCast(@divTrunc(z - tz * N, N) * 2 + @divTrunc(x - tx * N, N))].?;
                s.deco(v, x, z, m.starts.items);
            }
        }
    }
    fn finish(s: *Service, t: Task, ws: *li.Ws, o: *li.Out, out: *[N * N][]u8) void {
        var tiles: [9]*Tile = undefined;
        s.lock.hold();
        for (&tiles, 0..) |*q, i| q.* = t.e.m.get(.{ t.n.x + @as(i32, @intCast(i % 3)) - 1, t.n.z + @as(i32, @intCast(i / 3)) - 1 }).?.t.?;
        s.lock.free();
        const M = N + 2;
        var near: [M * M]*const vw.Chunk = undefined;
        for (&near, 0..) |*c, k| {
            const x = k % M + N - 1;
            const z = k / M + N - 1;
            c.* = &tiles[z / N * 3 + x / N].c[z % N * N + x % N];
        }
        ws.run(s.cls, &near, M);
        for (out, 0..) |*d, k| {
            const i = (k / N + 1) * M + k % N + 1;
            ws.get(k % N + 1, k / N + 1, o);
            d.* = s.pack(.{ near[i], near[i - M], near[i + M], near[i - 1], near[i + 1] }, o) catch @panic("Speicher");
        }
    }
    /// So, wie das Spiel es ohne Umrechnen übernimmt (hohe Bytes zuerst):
    /// je Abschnitt Länge u32 und Palettenbehälter; je Lichtart und Abschnitt 0 dunkel, 1 voll, 2 mit 2048 Byte;
    /// dann je Abschnitt Anzahl u16 und Stellen, an denen Flüssigkeit weiterfließen will
    fn pack(s: *Service, c: [5]*const vw.Chunk, o: *const li.Out) ![]u8 {
        var b: Buf = .{ .d = &room };
        const ex = s.all.d.ex;
        for (0..s.layers) |y| {
            const at = b.n;
            b.n += 4;
            const l: *const [4096]u16 = @ptrCast(c[0].blk[y * 16 ..][0..16]);
            var pal: [256]u16 = undefined;
            var ix: [4096]u8 = undefined;
            var n: usize = 0;
            var last: u16 = 0xffff;
            var cur: u8 = 0;
            const many = for (l, &ix) |v, *q| {
                if (v != last) {
                    last = v;
                    cur = for (pal[0..n], 0..) |p, i| {
                        if (p == v) break @intCast(i);
                    } else blk: {
                        if (n == 256) break true;
                        pal[n] = v;
                        n += 1;
                        break :blk @intCast(n - 1);
                    };
                }
                q.* = cur;
            } else false;
            if (n == 1) {
                b.put(u8, 0);
                b.vari(pal[0]);
            } else {
                const bits: u6 = if (many) s.wide else @intCast(@max(4, std.math.log2_int_ceil(usize, n)));
                b.put(u8, bits);
                if (!many) {
                    b.vari(@intCast(n));
                    for (pal[0..n]) |p| b.vari(p);
                }
                const each = 64 / @as(usize, bits);
                var i: usize = 0;
                while (i < 4096) : (i += each) {
                    var word: u64 = 0;
                    for (i..@min(4096, i + each), 0..) |k, j| word |= @as(u64, if (many) l[k] else ix[k]) << @intCast(j * bits);
                    b.put(u64, word);
                }
            }
            std.mem.writeInt(u32, b.d[at..][0..4], @intCast(b.n - at - 4), .big);
        }
        for (0..2) |k| for (0..s.layers) |y| {
            b.put(u8, @intFromEnum(o.kind[k][y]));
            if (o.kind[k][y] == .data) b.bytes(std.mem.asBytes(if (k == 0) &o.sky[y] else &o.glow[y]));
        };
        for (0..s.layers) |y| {
            const at = b.n;
            b.n += 2;
            var n: u16 = 0;
            for (y * 16..y * 16 + 16) |h| {
                if (h >= @as(usize, @intCast(c[0].top))) break;
                for (0..16) |z| {
                    const row = c[0].blk[h][z];
                    if (@reduce(.Or, row) == 0) continue;
                    const q: [16]u16 = row;
                    for (q, 0..) |v, x| {
                        if (!ex[v].liquid) continue;
                        const T = struct {
                            fn f(e: anytype, a: *const vw.Chunk, y1: usize, z1: usize, x1: usize) bool {
                                return e[@as([16]u16, a.blk[y1][z1])[x1]].air;
                            }
                        }.f;
                        const free = (h > 0 and (T(ex, c[0], h - 1, z, x) or s.all.d.wake[@as([16]u16, c[0].blk[h - 1][z])[x]])) or
                            (if (x > 0) T(ex, c[0], h, z, x - 1) else T(ex, c[3], h, z, 15)) or (if (x < 15) T(ex, c[0], h, z, x + 1) else T(ex, c[4], h, z, 0)) or
                            (if (z > 0) T(ex, c[0], h, z - 1, x) else T(ex, c[1], h, 15, x)) or (if (z < 15) T(ex, c[0], h, z + 1, x) else T(ex, c[2], h, 0, x));
                        if (!free) continue;
                        b.put(u16, @intCast(x | (h & 15) << 4 | z << 8));
                        n += 1;
                    }
                }
            }
            std.mem.writeInt(u16, b.d[at..][0..2], n, .big);
        }
        return gpa.dupe(u8, b.d[0..b.n]);
    }
};
extern "c" fn setpriority(c_int, c_uint, c_int) c_int;
threadlocal var room: [24 * (16 + 768 + 8192 + 4096 + 8194)]u8 = undefined;
const Buf = struct {
    d: *@TypeOf(room),
    n: usize = 0,
    inline fn put(b: *Buf, comptime T: type, v: T) void {
        std.mem.writeInt(T, b.d[b.n..][0..@sizeOf(T)], v, .big);
        b.n += @sizeOf(T);
    }
    fn vari(b: *Buf, v: u32) void {
        var x = v;
        while (x > 127) : (x >>= 7) b.put(u8, @intCast(x & 127 | 128));
        b.put(u8, @intCast(x));
    }
    fn bytes(b: *Buf, l: []const u8) void {
        @memcpy(b.d[b.n..][0..l.len], l);
        b.n += l.len;
    }
};

// ------------------------------------------------------------ Schnittstelle in C
threadlocal var fault: [256:0]u8 = @splat(0);
fn fail(e: anyerror) void {
    _ = std.fmt.bufPrintSentinel(&fault, "{s}", .{@errorName(e)}, 0) catch {};
}
/// Kachel x, z aus 16x16 Spalten im Abstand `step` (4 mal eine Zweierpotenz); 0: gibt es hier nicht
pub const Land = *const fn (h: i64, step: i32, x: i32, z: i32, out: *[256]Spot) callconv(.c) c_int;
export fn pg_land(h: i64, step: i32, x: i32, z: i32, out: *[256]Spot) c_int {
    const g = Guest.in(h) orelse return 0;
    defer g.out();
    return @intFromBool(g.s.plain(step, x, z, out));
}
export fn pg_error() [*:0]const u8 {
    return &fault;
}
/// Griffe statt Zeiger: ein verspäteter Aufruf nach dem Schließen findet einfach nichts mehr
var gate: Lock = .{};
var left_: Bell = .{};
var live: [64]struct { id: i64 = 0, s: ?*Service = null, guests: u32 = 0 } = @splat(.{});
var ids: i64 = 0;
const Guest = struct {
    s: *Service,
    i: usize,
    fn in(h: i64) ?Guest {
        gate.hold();
        defer gate.free();
        for (&live, 0..) |*e, i| if (e.id == h and e.s != null) {
            e.guests += 1;
            return .{ .s = e.s.?, .i = i };
        };
        return null;
    }
    fn out(g: Guest) void {
        gate.hold();
        defer gate.free();
        live[g.i].guests -= 1;
        if (live[g.i].guests == 0) left_.all();
    }
};
/// build: 1 Bauwerke, 2 Erzadern genau statt aus vorbereiteten Formen (gilt für alle)
/// threads 0: alle Kerne bis auf zwei; bytes: Platz für unfertige Kacheln. 0: ging nicht, siehe pg_error
export fn pg_open(own: [*:0]const u8, all: [*:0]const u8, seed: i64, build: c_int, layers: u32, threads: u32, bytes: u64) i64 {
    const cores = std.Thread.getCpuCount() catch 4;
    ft.strict = build & 2 != 0;
    const s = Service.open(std.mem.span(own), std.mem.span(all), seed, build & 1 != 0, layers, if (threads > 0) threads else @max(1, cores -| 2), bytes) catch |e| {
        fail(e);
        return 0;
    };
    gate.hold();
    defer gate.free();
    for (&live) |*e| if (e.s == null) {
        ids += 1;
        e.* = .{ .id = ids, .s = s };
        return ids;
    };
    fail(error.ZuVieleWelten);
    return 0;
}
/// Weckt alle, die noch warten, und kehrt zurück, wenn niemand mehr darin ist
export fn pg_close(h: i64) void {
    gate.hold();
    const e = for (&live) |*e| {
        if (e.id == h and e.s != null) break e;
    } else return gate.free();
    const s = e.s.?;
    e.id = -1;
    gate.free();
    s.lock.hold();
    s.stop = true;
    s.lock.free();
    s.ready.all();
    gate.hold();
    while (e.guests > 0) left_.wait(&gate);
    e.* = .{};
    gate.free();
    s.close();
}
export fn pg_want(h: i64, tx: i32, tz: i32) void {
    const g = Guest.in(h) orelse return;
    defer g.out();
    g.s.want(tx, tz);
}
export fn pg_next(h: i64, o: *Done) c_int {
    const g = Guest.in(h) orelse return 0;
    defer g.out();
    o.* = g.s.next() orelse return 0;
    return 1;
}
export fn pg_take(h: i64, cx: i32, cz: i32, len: *u64) ?[*]u8 {
    const g = Guest.in(h) orelse return null;
    defer g.out();
    const d = g.s.take(cx, cz) orelse return null;
    len.* = d.len;
    return d.ptr;
}
export fn pg_drop(p: [*]u8, len: u64) void {
    Service.drop(p[0..len]);
}
export fn pg_start(h: i64, name: [*:0]const u8, cx: i32, cz: i32, o: *[16]i32) c_int {
    const g = Guest.in(h) orelse return 0;
    defer g.out();
    return @intFromBool(g.s.start(std.mem.span(name), cx, cz, o));
}
/// Blöcke eines Rechtecks von Chunks: `sink` bekommt jeden Chunk als x + 16 (z + 16 y), y ab dem Boden.
/// Gibt `sink` 0 zurück, ist Schluss. Gefragt wird vorher mit `need`, ob der Chunk überhaupt fehlt
pub const Sink = *const fn (ctx: *anyopaque, cx: i32, cz: i32, blocks: *const [98304]u16) callconv(.c) c_int;
pub const Need = *const fn (ctx: *anyopaque, cx: i32, cz: i32) callconv(.c) c_int;
export fn pg_blocks(h: i64, cx: i32, cz: i32, nx: u32, nz: u32, ctx: *anyopaque, need: Need, sink: Sink) c_int {
    const g = Guest.in(h) orelse return 0;
    defer g.out();
    return @intFromBool(g.s.blocks(cx, cz, nx, nz, ctx, need, sink));
}
