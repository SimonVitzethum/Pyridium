//! Alles, was sich bewegt: je Wesen seine Teile mit zwei Haltungen, dazwischen rechnet jedes Bild.
//! Das Spiel liefert neue Haltungen nur in seinem Takt (oder seltener) und aus mehreren Fäden,
//! jeder für andere Wesen. Stellen stehen in einem gemeinsamen Feld, das es selbst beschreibt.

const std = @import("std");
const p = @import("pyrit");
const Crowd = @This();

/// Wo ein Wesen beim letzten und bei diesem Takt steht
pub const Place = extern struct { old: [3]f64, now: [3]f64, state: enum(u32) { hidden, moving, fixed, _ }, pad: u32 };
/// Ein Teil in einer Haltung; `key` nennt es innerhalb seines Wesens, gleiche zählen der Reihe nach
pub const Row = extern struct { mesh: u32, key: u32, transform: [12]f32 };
const direct: u32 = 0x8000_0000;
const Part = struct { key: u32, id: u32, mesh: u32, fresh: bool, a: [12]f32, b: [12]f32 };
const Track = struct {
    parts: std.ArrayList(Part) = .empty,
    spare: std.ArrayList(Part) = .empty,
    start: u32 = 0,
    span: u32 = 0, // Takte von a nach b; 0: nur b
    still: bool = true,

    fn blend(t: *const Track, tick: u32, partial: f32) f32 {
        if (t.span == 0) return 1;
        return @min((@as(f32, @floatFromInt(tick -% t.start)) + partial) / @as(f32, @floatFromInt(t.span)), 1);
    }
};

gpa: std.mem.Allocator,
crew: p.Crew = .{},
places: []Place = &.{},
tracks: []Track = &.{},
offsets: std.ArrayList(u32) = .empty,
movers: std.ArrayList(p.Mover) = .empty,
/// Freie Nummern; erst zwei Bilder später wieder vergeben, sonst hielte Pyrit den Neuen für den Alten
free: std.ArrayList(struct { id: u32, frame: u32 }) = .empty,
head: usize = 0,
top: u32 = 0,
frame: u32 = 0,
lock: std.atomic.Mutex = .unlocked,

pub fn clear(q: *Crowd) void {
    q.crew.stop();
    for (q.tracks) |*t| {
        t.parts.deinit(q.gpa);
        t.spare.deinit(q.gpa);
    }
    q.gpa.free(q.tracks);
    q.gpa.free(q.places);
    q.offsets.deinit(q.gpa);
    q.movers.deinit(q.gpa);
    q.free.deinit(q.gpa);
    q.* = .{ .gpa = q.gpa };
}
/// Platz für `count` Wesen; das Feld der Stellen kann umziehen
pub fn room(q: *Crowd, count: usize) !void {
    const had = q.tracks.len;
    if (count <= had) return;
    if (q.places.len < count) {
        q.places = try q.gpa.realloc(q.places, count);
        @memset(q.places[had..], std.mem.zeroes(Place));
    }
    q.tracks = try q.gpa.realloc(q.tracks, count);
    @memset(q.tracks[had..], .{});
}
fn hold(q: *Crowd) void {
    while (!q.lock.tryLock()) std.atomic.spinLoopHint();
}
fn take(q: *Crowd) u32 {
    q.hold();
    defer q.lock.unlock();
    if (q.head < q.free.items.len and q.frame -% q.free.items[q.head].frame > 2) {
        defer q.head += 1;
        return q.free.items[q.head].id;
    }
    q.top += 1;
    return q.top;
}
fn release(q: *Crowd, parts: []const Part) !void {
    q.hold();
    defer q.lock.unlock();
    if (q.head > 4096 and q.head > q.free.items.len / 2) {
        const left = q.free.items.len - q.head;
        std.mem.copyForwards(@TypeOf(q.free.items[0]), q.free.items[0..left], q.free.items[q.head..]);
        q.free.shrinkRetainingCapacity(left);
        q.head = 0;
    }
    for (parts) |x| if (x.id != 0) try q.free.append(q.gpa, .{ .id = x.id, .frame = q.frame });
}
pub fn drop(q: *Crowd, slot: u32) !void {
    const t = &q.tracks[slot];
    q.places[slot] = std.mem.zeroes(Place);
    try q.release(t.parts.items);
    t.parts.clearRetainingCapacity();
    t.* = .{ .parts = t.parts, .spare = t.spare };
}

/// Neue Haltung, erreicht in `span` Takten ab `tick`. Gibt zurück, wie weit sich ein Teil gegen die
/// letzte Haltung höchstens bewegt hat (Blöcke). Verschiedene Wesen dürfen gleichzeitig.
pub fn pose(q: *Crowd, slot: u32, tick: u32, span: u32, rows: []const Row) !f32 {
    const t = &q.tracks[slot];
    const blend = t.blend(tick, 0);
    try t.spare.ensureTotalCapacity(q.gpa, rows.len);
    t.spare.clearRetainingCapacity();
    const old = t.parts.items;
    var next: usize = 0;
    var most: f32 = 0;
    var still = true;
    for (rows) |*r| {
        if (!usable(&r.transform)) continue;
        const at: ?usize = if (next < old.len and old[next].id != 0 and old[next].key == r.key) next else for (old, 0..) |*x, i| {
            if (x.id != 0 and x.key == r.key) break i;
        } else null;
        const n = t.spare.addOneAssumeCapacity();
        if (at) |i| {
            const o = &old[i];
            n.* = .{ .key = r.key, .id = o.id, .mesh = r.mesh, .fresh = false, .a = if (o.fresh or t.still or blend >= 1) o.b else mix(&o.a, &o.b, blend), .b = r.transform };
            most = @max(most, change(&o.b, &r.transform));
            if (still and !std.mem.eql(f32, &n.a, &n.b)) still = false;
            o.id = 0;
            next = i + 1;
        } else {
            n.* = .{ .key = r.key, .id = q.take(), .mesh = r.mesh, .fresh = true, .a = r.transform, .b = r.transform };
            most = @max(most, 1);
        }
    }
    try q.release(old);
    std.mem.swap(std.ArrayList(Part), &t.parts, &t.spare);
    t.start = tick;
    t.span = span;
    t.still = still;
    return most;
}
fn usable(t: *const [12]f32) bool {
    const det = t[0] * (t[5] * t[10] - t[6] * t[9]) + t[1] * (t[6] * t[8] - t[4] * t[10]) + t[2] * (t[4] * t[9] - t[5] * t[8]);
    return @abs(det) > 1e-20 and std.math.isFinite(det + t[3] + t[7] + t[11]);
}
fn change(a: *const [12]f32, b: *const [12]f32) f32 {
    const d = @as(@Vector(12, f32), b.*) - @as(@Vector(12, f32), a.*);
    const s = d * d;
    // ein Teil reicht etwa einen halben Block weit
    return @sqrt(s[3] + s[7] + s[11]) + 0.5 * @sqrt(@max(s[0] + s[4] + s[8], s[1] + s[5] + s[9], s[2] + s[6] + s[10]));
}
/// Dazwischen: Achsen behalten ihre Länge, sonst schrumpfte, was sich dreht
fn mix(a: *const [12]f32, b: *const [12]f32, k: f32) [12]f32 {
    const V = @Vector(4, f32);
    const va = [3]V{ a[0..4].*, a[4..8].*, a[8..12].* };
    const vb = [3]V{ b[0..4].*, b[4..8].*, b[8..12].* };
    var m: [3]V = undefined;
    var la: V = @splat(0);
    var lb: V = @splat(0);
    var lm: V = @splat(0);
    for (0..3) |i| {
        m[i] = va[i] + (vb[i] - va[i]) * @as(V, @splat(k));
        la += va[i] * va[i];
        lb += vb[i] * vb[i];
        lm += m[i] * m[i];
    }
    la = @sqrt(la);
    lb = @sqrt(lb);
    lm = @sqrt(lm);
    var f = (la + (lb - la) * @as(V, @splat(k))) / lm;
    // mehr als eine Vierteldrehung in einem Takt: dazwischen gibt es nichts Sinnvolles
    if (!(f[0] < 1.6 and f[1] < 1.6 and f[2] < 1.6)) return b.*;
    f[3] = 1;
    for (&m) |*r| r.* *= f;
    const out: [12]f32 = @bitCast(m);
    return if (usable(&out)) out else b.*;
}

const Showing = struct { q: *Crowd, tick: u32, partial: f32, base: [3]f64, out: []p.Mover };
/// Alles für dieses Bild; `base` ist Pyrits Ursprung in der Welt
pub fn show(q: *Crowd, tick: u32, partial: f32, base: [3]f64) ![]const p.Mover {
    q.frame +%= 1;
    try q.offsets.resize(q.gpa, q.tracks.len);
    var count: u32 = 0;
    for (q.offsets.items, q.tracks, q.places) |*o, *t, *s| {
        o.* = count;
        if (s.state != .hidden) count += @intCast(t.parts.items.len);
    }
    try q.movers.resize(q.gpa, count);
    const job = Showing{ .q = q, .tick = tick, .partial = partial, .base = base, .out = q.movers.items };
    q.crew.run(&job, some, q.tracks.len, 256);
    return q.movers.items;
}
fn some(j: *const Showing, from: usize, to: usize) void {
    for (j.q.tracks[from..to], j.q.places[from..to], j.q.offsets.items[from..to]) |*t, *s, offset| {
        if (s.state == .hidden) continue;
        const partial = if (s.state == .fixed) 1 else j.partial;
        const k = t.blend(j.tick, partial);
        var at: [3]f32 = undefined;
        for (&at, s.old, s.now, j.base) |*x, a, b, o| x.* = @floatCast(a + (b - a) * partial - o);
        for (t.parts.items, j.out[offset..][0..t.parts.items.len]) |*x, *o| {
            o.* = .{ .mesh = (x.mesh & ~direct) - 1, .id = x.id | (x.mesh & direct), .transform = if (t.still or x.fresh or k >= 1) x.b else mix(&x.a, &x.b, k) };
            for (0..3) |i| o.transform[4 * i + 3] += at[i];
        }
    }
}

fn turned(angle: f32, x: f32) [12]f32 {
    return .{ @cos(angle), -@sin(angle), 0, x, @sin(angle), @cos(angle), 0, 0, 0, 0, 1, 0 };
}
test "Haltung und Stelle laufen stetig, Nummern bleiben" {
    const t = std.testing;
    var q = Crowd{ .gpa = t.allocator };
    defer q.clear();
    try q.room(3);
    q.places[1] = .{ .old = .{ 100, 0, 0 }, .now = .{ 102, 0, 0 }, .state = .moving, .pad = 0 };
    _ = try q.pose(1, 10, 1, &.{ .{ .mesh = 5, .key = 7, .transform = turned(0, 0) }, .{ .mesh = 6 | direct, .key = 7, .transform = turned(0, 1) } });
    var m = try q.show(10, 0.5, .{ 100, 0, 0 });
    try t.expectEqual(2, m.len);
    try t.expectEqual(4, m[0].mesh);
    try t.expectEqual(5, m[1].mesh);
    try t.expect(m[1].id & direct != 0);
    try t.expectApproxEqAbs(1, m[0].transform[3], 1e-6);
    const id = m[0].id;
    // zwei Takte für eine Drehung: in der Mitte halb, Länge bleibt
    const c = try q.pose(1, 11, 2, &.{.{ .mesh = 5, .key = 7, .transform = turned(1, 0) }});
    try t.expect(c > 0.4 and c < 0.6);
    m = try q.show(12, 0, .{ 100, 0, 0 });
    try t.expectEqual(1, m.len);
    try t.expectEqual(id, m[0].id);
    try t.expectApproxEqAbs(@cos(0.5), m[0].transform[0], 1e-5);
    try t.expectApproxEqAbs(@sin(0.5), m[0].transform[4], 1e-5);
    // mitten im Weg eine neue Haltung: kein Sprung
    _ = try q.pose(1, 12, 1, &.{.{ .mesh = 5, .key = 7, .transform = turned(1.2, 0) }});
    m = try q.show(12, 0, .{ 100, 0, 0 });
    try t.expectApproxEqAbs(@sin(0.5), m[0].transform[4], 1e-5);
    m = try q.show(13, 0.3, .{ 100, 0, 0 });
    try t.expectApproxEqAbs(@sin(1.2), m[0].transform[4], 1e-5);
    // flach Gedrücktes fällt weg, die Nummer kommt wieder
    try q.drop(1);
    q.places[2] = .{ .old = @splat(0), .now = @splat(0), .state = .fixed, .pad = 0 };
    for (0..4) |_| try t.expectEqual(0, (try q.show(14, 0, @splat(0))).len);
    _ = try q.pose(2, 14, 1, &.{ .{ .mesh = 1, .key = 1, .transform = @splat(0) }, .{ .mesh = 1, .key = 1, .transform = turned(0, 0) } });
    m = try q.show(14, 0, @splat(0));
    try t.expectEqual(1, m.len);
    try t.expect(m[0].id <= 2);
}
test "viele aus vielen Fäden" {
    const t = std.testing;
    var q = Crowd{ .gpa = std.heap.smp_allocator };
    defer q.clear();
    const n = 4000;
    try q.room(n);
    for (q.places) |*s| s.* = .{ .old = @splat(0), .now = @splat(0), .state = .moving, .pad = 0 };
    for (0..20) |round| {
        const Job = struct {
            q: *Crowd,
            round: usize,
            fn part(j: *const @This(), a: usize, b: usize) void {
                for (a..b) |i| {
                    var rows: [6]Row = undefined;
                    for (&rows, 0..) |*r, k| r.* = .{ .mesh = 1, .key = @intCast(k), .transform = turned(0.1 * @as(f32, @floatFromInt(j.round)), 0) };
                    _ = j.q.pose(@intCast(i), @intCast(j.round), 1, rows[0 .. 1 + (i + j.round) % 6]) catch unreachable;
                }
            }
        };
        var helpers = p.Crew{};
        defer helpers.stop();
        const job = Job{ .q = &q, .round = round };
        helpers.run(&job, Job.part, n, 16);
        const m = try q.show(@intCast(round), 0.5, @splat(0));
        const seen = try t.allocator.alloc(bool, q.top + 1);
        defer t.allocator.free(seen);
        @memset(seen, false);
        for (m) |x| {
            try t.expect(!seen[x.id]);
            seen[x.id] = true;
        }
    }
}
