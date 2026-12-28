//! Das fertige Feld auf der Platte, eine Datei je Region: `<Ordner>/r.<x>.<z>.feld`. Gültig ist sie,
//! solange die Regionsdatei, ihre acht Nachbarn und das Aussehen der Blöcke dieselben sind. Geladen
//! wird mit mmap: die Seiten gehören dem Dateispeicher des Kernels, der sie jederzeit fallen lassen darf.

const std = @import("std");
const p = @import("pyrit");
const files = @import("files.zig");
const Allocator = std.mem.Allocator;
const Cache = @This();

const version = 4;
const magic: u64 = 0x646c_6566_7472_6970; // "pirtfeld"
const page = files.page;

/// Gepackter Abschnitt; leer: Luft
pub const Data = struct {
    bytes: []align(8) const u8 = &.{},
    owned: bool = false, // sonst liegt es in einer Datei

    pub fn copy(gpa: Allocator, from: []const u8) !Data {
        const x = try gpa.alignedAlloc(u8, .@"8", from.len);
        @memcpy(x, from);
        return .{ .bytes = x, .owned = true };
    }
    pub fn free(d: Data, gpa: Allocator) void {
        if (d.owned) gpa.free(d.bytes);
    }
};
pub const Made = struct { at: [3]i32, data: Data };
pub const Lamp = extern struct { chunk: [2]i32, light: p.Light };
const Head = extern struct { magic: u64 = magic, key: u64, entries: u32, lamps: u32, bytes: u64 };
const Entry = extern struct { at: [3]i32, len: u32, from: u64 };
const File = struct {
    entries: []const Entry,
    lamps: []const Lamp,
    room: []align(8) const u8,
    pub fn data(f: File, e: Entry) Data {
        return .{ .bytes = @alignCast(f.room[@intCast(e.from)..][0..e.len]) };
    }
};
comptime {
    std.debug.assert(@sizeOf(Head) % 8 == 0 and @sizeOf(Entry) % 8 == 0);
}

look: u64 = 0,
made: u64 = 0, // womit erzeugt wird, was in den Regionen fehlt
roof: bool = false,
folder: []u8 = &.{},
lock: std.atomic.Mutex = .unlocked,
maps: std.ArrayList([]align(page) const u8) = .empty,
hits: std.atomic.Value(u32) = .init(0),

pub fn on(s: *const Cache) bool {
    return s.folder.len != 0;
}
/// Anderer Ordner; nichts aus dem alten darf noch in Gebrauch sein
pub fn at(s: *Cache, gpa: Allocator, folder: []const u8, roof: bool) !void {
    s.forget();
    gpa.free(s.folder);
    s.folder = &.{};
    s.roof = roof;
    s.hits.store(0, .monotonic);
    s.folder = try gpa.dupe(u8, folder);
}
/// Gibt die Dateien her
pub fn forget(s: *Cache) void {
    for (s.maps.items) |m| files.unmap(m);
    s.maps.clearRetainingCapacity();
}
pub fn close(s: *Cache, gpa: Allocator) void {
    s.forget();
    s.maps.deinit(gpa);
    gpa.free(s.folder);
}

/// Woran man merkt, dass sich etwas geändert hat
pub fn key(s: *const Cache, regions: []const u8, r: [2]i32) u64 {
    var h = std.hash.Wyhash.init(version);
    h.update(std.mem.asBytes(&s.look));
    h.update(std.mem.asBytes(&s.made));
    h.update(&.{@intFromBool(s.roof)});
    var z = r[1] - 1;
    while (z <= r[1] + 1) : (z += 1) {
        var x = r[0] - 1;
        while (x <= r[0] + 1) : (x += 1) {
            var path: [4200]u8 = undefined;
            const none: [3]i64 = @splat(-1);
            const stamp = if (std.fmt.bufPrintSentinel(&path, "{s}/r.{d}.{d}.mca", .{ regions, x, z }, 0)) |text| files.stamp(text) orelse none else |_| none;
            h.update(std.mem.asBytes(&stamp));
        }
    }
    return h.final();
}
/// Bleibt gleich, solange nur die Regionen neuer sind: dann taugt das Alte, bis das Neue gerechnet ist
fn kind(s: *const Cache) u64 {
    var h = std.hash.Wyhash.init(version + 1);
    h.update(std.mem.asBytes(&s.look));
    h.update(std.mem.asBytes(&s.made));
    h.update(&.{@intFromBool(s.roof)});
    return h.final();
}
fn name(s: *const Cache, buf: []u8, r: [2]i32, end: []const u8) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/r.{d}.{d}.feld{s}", .{ s.folder, r[0], r[1], end }, 0);
}

pub fn store(s: *Cache, gpa: Allocator, r: [2]i32, k: u64, made: []const Made, lamps: []const Lamp) !void {
    var a: [4200]u8 = undefined;
    var b: [4200]u8 = undefined;
    const path = try s.name(&a, r, "");
    const part = try s.name(&b, r, ".neu");
    const entries = try gpa.alloc(Entry, made.len);
    defer gpa.free(entries);
    var n: u64 = 0;
    for (entries, made) |*e, m| {
        e.* = .{ .at = m.at, .len = @intCast(m.data.bytes.len), .from = n };
        n += std.mem.alignForward(u64, m.data.bytes.len, 8);
    }
    const f = files.File.create(part) orelse return error.CannotWrite;
    errdefer files.remove(part);
    {
        defer f.close();
        var out = Out{ .f = f };
        const head = Head{ .key = k, .entries = @intCast(made.len), .lamps = @intCast(lamps.len), .bytes = n };
        try out.put(std.mem.asBytes(&head));
        try out.put(std.mem.sliceAsBytes(entries));
        try out.put(std.mem.sliceAsBytes(lamps));
        for (made) |m| try out.put(m.data.bytes);
        try out.put(std.mem.asBytes(&s.kind()));
        try out.flush();
    }
    if (!files.replace(part, path)) return error.CannotWrite;
}
/// Schreibt alles auf Vielfache von acht Bytes hintereinander
const Out = struct {
    f: files.File,
    at: u64 = 0,
    n: usize = 0,
    buf: [1 << 16]u8 = undefined,

    fn put(o: *Out, x: []const u8) !void {
        const whole = std.mem.alignForward(usize, x.len, 8);
        if (o.n + whole > o.buf.len) try o.flush();
        if (whole > o.buf.len) {
            if (!o.f.write(x, o.at)) return error.CannotWrite;
            o.at += x.len;
            @memset(o.buf[0 .. whole - x.len], 0);
        } else {
            @memcpy(o.buf[o.n..][0..x.len], x);
            @memset(o.buf[o.n + x.len .. o.n + whole], 0);
            o.n += whole;
            return;
        }
        o.n = whole - x.len;
    }
    fn flush(o: *Out) !void {
        if (!o.f.write(o.buf[0..o.n], o.at)) return error.CannotWrite;
        o.at += o.n;
        o.n = 0;
    }
};

/// Null, wenn es die Datei nicht gibt oder sie nicht mehr passt. Was sie liefert, gilt bis `forget`
pub fn load(s: *Cache, gpa: Allocator, r: [2]i32, k: ?u64) !?File {
    var a: [4200]u8 = undefined;
    const path = try s.name(&a, r, "");
    const disk = files.File.open(path) orelse return null;
    defer disk.close();
    const size: usize = @intCast(disk.length() orelse return null);
    if (size < @sizeOf(Head)) return null;
    const m = files.map(disk, size) orelse return null;
    const f = check(m, k, s.kind()) orelse {
        files.unmap(m);
        return null;
    };
    while (!s.lock.tryLock()) std.Thread.yield() catch {};
    defer s.lock.unlock();
    s.maps.append(gpa, m) catch |e| {
        files.unmap(m);
        return e;
    };
    _ = s.hits.fetchAdd(1, .monotonic);
    return f;
}
/// Ohne `k` genügt, dass die Sorte stimmt
fn check(m: []align(page) const u8, k: ?u64, sort: u64) ?File {
    const h: *const Head = @ptrCast(m.ptr);
    if (h.magic != magic or h.key != k orelse h.key) return null;
    const e = @sizeOf(Head);
    const l = e + @as(u64, h.entries) * @sizeOf(Entry);
    const d = std.mem.alignForward(u64, l + @as(u64, h.lamps) * @sizeOf(Lamp), 8);
    if (h.bytes > m.len or h.bytes % 8 != 0) return null;
    const marked = d + h.bytes + 8 == m.len; // ältere Dateien nennen ihre Sorte nicht
    if (!marked and (k == null or d + h.bytes != m.len)) return null;
    if (k == null and @as(*const u64, @ptrCast(@alignCast(m.ptr + m.len - 8))).* != sort) return null;
    const f = File{
        .entries = @as([*]const Entry, @ptrCast(@alignCast(m.ptr + e)))[0..h.entries],
        .lamps = @as([*]const Lamp, @ptrCast(@alignCast(m.ptr + @as(usize, @intCast(l)))))[0..h.lamps],
        .room = @alignCast(m[@intCast(d)..][0..@intCast(h.bytes)]),
    };
    for (f.entries) |x| if (x.len > p.section_bytes or x.from % 8 != 0 or x.from > h.bytes or x.len > h.bytes - x.from) return null;
    return f;
}

test "Schreiben, Lesen, veraltet, abgeschnitten" {
    const gpa = std.testing.allocator;
    var made: [2]Made = .{ .{ .at = .{ 1, 2, 3 }, .data = try .copy(gpa, "0123456789") }, .{ .at = .{ -4, 5, -6 }, .data = try .copy(gpa, "abc") } };
    defer for (made) |m| m.data.free(gpa);
    const lamps = [_]Lamp{.{ .chunk = .{ 7, -8 }, .light = .{ .position = .{ 1, 2, 3 }, .intensity = 4, .color = .{ 5, 6, 7 } } }};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var s = Cache{};
    defer s.close(gpa);
    try s.at(gpa, folder, false);
    try std.testing.expect(try s.load(gpa, .{ 0, -1 }, 42) == null);
    try s.store(gpa, .{ 0, -1 }, 42, &made, &lamps);
    const f = (try s.load(gpa, .{ 0, -1 }, 42)).?;
    try std.testing.expectEqualStrings("0123456789", f.data(f.entries[0]).bytes);
    try std.testing.expectEqualStrings("abc", f.data(f.entries[1]).bytes);
    try std.testing.expectEqual(made[1].at, f.entries[1].at);
    try std.testing.expectEqual(lamps[0], f.lamps[0]);
    try std.testing.expect(try s.load(gpa, .{ 0, -1 }, 43) == null);
    var path: [4200]u8 = undefined;
    const file = try s.name(&path, .{ 0, -1 }, "");
    s.forget();
    const cut = files.File.alone(file).?;
    try std.testing.expect(cut.cut(60));
    cut.close();
    try std.testing.expect(try s.load(gpa, .{ 0, -1 }, 42) == null);
}
