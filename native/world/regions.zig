//! Regionsdateien von Minecraft lesen (ab 1.18, zlib). Nur lesen: nichts hier schreibt je in eine Welt.
//! y beginnt bei 0 statt -64.

const std = @import("std");
const Allocator = std.mem.Allocator;
const File = @import("files.zig").File;
const inflate = @import("inflate.zig");

pub const tall = 384;
pub const Chunk = [tall * 256]u16; // x + 16 (z + 16 y)

pub fn parallel(count: usize, most: usize, context: anytype, comptime work: fn (@TypeOf(context), usize) void) void {
    const Shared = struct {
        next: std.atomic.Value(usize) = .init(0),
        n: usize,
        ctx: @TypeOf(context),
        fn run(s: *@This()) void {
            while (true) {
                const i = s.next.fetchAdd(1, .monotonic);
                if (i >= s.n) return;
                work(s.ctx, i);
            }
        }
    };
    var s = Shared{ .n = count, .ctx = context };
    var threads: [20]?std.Thread = @splat(null);
    const n = @min(threads.len, @min(most, @min(count, std.Thread.getCpuCount() catch 1)));
    for (threads[0..n -| 1]) |*t| t.* = std.Thread.spawn(.{}, Shared.run, .{&s}) catch null;
    s.run();
    for (threads) |t| if (t) |x| x.join();
}

/// Blockzustände des laufenden Spiels nach Namen: "mod:block|a=1|b=2", Eigenschaften nach Alphabet.
/// Zeile i ist Zustand i; `*` davor: Grundzustand seines Blocks
pub const Names = struct {
    gpa: Allocator,
    text: []u8,
    map: std.StringHashMapUnmanaged(u16) = .empty,
    base: std.StringHashMapUnmanaged([]const u8) = .empty, // Name -> ganzer Grundzustand

    pub fn open(gpa: Allocator, list: []const u8) !Names {
        var n = Names{ .gpa = gpa, .text = try gpa.dupe(u8, list) };
        errdefer n.deinit();
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, n.text, "\n"), '\n');
        var i: usize = 0;
        while (it.next()) |l| : (i += 1) {
            if (i > std.math.maxInt(u16)) return error.TooManyStates;
            const main = l.len != 0 and l[0] == '*';
            const s = if (main) l[1..] else l;
            try n.map.put(gpa, s, @intCast(i));
            if (main) try n.base.put(gpa, s[0 .. std.mem.indexOfScalar(u8, s, '|') orelse s.len], s);
        }
        return n;
    }
    pub fn deinit(n: *Names) void {
        n.map.deinit(n.gpa);
        n.base.deinit(n.gpa);
        n.gpa.free(n.text);
    }

    /// Nächster Eintrag einer Palette; 0 (Luft), wenn das Spiel ihn nicht kennt
    /// Eintrag: ein Compound, neuerdings für Grundzustände auch nur der Name, in gemischten Listen als {"": Name}
    fn find(n: *const Names, s: *Cursor, kind: u8) !u16 {
        if (kind == 8) return n.look(try s.text(), &.{});
        var name: []const u8 = "";
        var pairs: [32][2][]const u8 = undefined;
        var k: usize = 0;
        while (true) {
            const t = try s.int(u8);
            if (t == 0) break;
            const key = try s.text();
            if (t == 8 and (key.len == 0 or std.mem.eql(u8, key, "Name") or std.mem.eql(u8, key, "id"))) {
                name = try s.text();
            } else if (t == 10 and std.ascii.eqlIgnoreCase(key, "Properties")) while (true) {
                const q = try s.int(u8);
                if (q == 0) break;
                if (q != 8 or k == pairs.len) return error.BadChunk;
                pairs[k] = .{ try s.text(), try s.text() };
                k += 1;
            } else try s.skip(t);
        }
        return n.look(name, pairs[0..k]);
    }
    pub fn look(n: *const Names, name: []const u8, pairs: []const [2][]const u8) u16 {
        const whole = n.base.get(name) orelse return n.map.get(name) orelse 0;
        // Was fehlt, hat den Grundwert; was es nicht mehr gibt, fällt weg
        var room: [1024]u8 = undefined;
        var w: usize = name.len;
        if (w > room.len) return 0;
        @memcpy(room[0..w], name);
        var it = std.mem.splitScalar(u8, whole[name.len..], '|');
        _ = it.next();
        while (it.next()) |q| {
            const at = std.mem.indexOfScalar(u8, q, '=') orelse continue;
            const value = for (pairs) |x| {
                if (std.mem.eql(u8, x[0], q[0..at])) break x[1];
            } else q[at + 1 ..];
            w += (std.fmt.bufPrint(room[w..], "|{s}={s}", .{ q[0..at], value }) catch return 0).len;
        }
        return n.map.get(room[0..w]) orelse n.map.get(whole) orelse 0;
    }
};

const Cursor = struct {
    b: []const u8,
    p: usize = 0,

    fn bytes(s: *Cursor, n: usize) ![]const u8 {
        if (n > s.b.len - s.p) return error.BadChunk;
        defer s.p += n;
        return s.b[s.p..][0..n];
    }
    fn int(s: *Cursor, T: type) !T {
        return std.mem.readInt(T, (try s.bytes(@sizeOf(T)))[0..@sizeOf(T)], .big);
    }
    fn text(s: *Cursor) ![]const u8 {
        return s.bytes(try s.int(u16));
    }
    fn skip(s: *Cursor, tag: u8) error{BadChunk}!void {
        switch (tag) {
            1 => _ = try s.bytes(1),
            2 => _ = try s.bytes(2),
            3, 5 => _ = try s.bytes(4),
            4, 6 => _ = try s.bytes(8),
            7 => _ = try s.bytes(try s.int(u32)),
            8 => _ = try s.text(),
            9 => {
                const t = try s.int(u8);
                for (0..try s.int(u32)) |_| try s.skip(t);
            },
            10 => while (true) {
                const t = try s.int(u8);
                if (t == 0) break;
                _ = try s.text();
                try s.skip(t);
            },
            11 => _ = try s.bytes(@as(usize, try s.int(u32)) * 4),
            12 => _ = try s.bytes(@as(usize, try s.int(u32)) * 8),
            else => return error.BadChunk,
        }
    }
};

/// Arbeitsspeicher eines Fadens
pub const Scratch = struct {
    raw: [(1 << 20) + inflate.slack_in]u8 align(8),
    nbt: [(1 << 23) + inflate.slack_out]u8,
    tables: inflate.Tables,
    head: [1024]u32, // Verzeichnis der zuletzt benutzten Region
    region: ?[2]i32,
    file: ?File,
    size: usize = 0, // so groß war der letzte Chunk gepackt

    pub fn create(gpa: Allocator) !*Scratch {
        const s = try gpa.create(Scratch);
        s.region = null;
        s.file = null;
        return s;
    }
    pub fn destroy(s: *Scratch, gpa: Allocator) void {
        if (s.file) |f| f.close();
        gpa.destroy(s);
    }

    /// Vergisst die offene Region
    pub fn leave(s: *Scratch) void {
        if (s.file) |f| f.close();
        s.file = null;
        s.region = null;
    }
    /// Liest einen Chunk als Nummern aus `names`; false: nicht da oder nicht fertig
    pub fn read(s: *Scratch, folder: []const u8, cx: i32, cz: i32, names: *const Names, out: *Chunk) !bool {
        const len = try s.unpack(folder, cx, cz) orelse return false;
        return decode(s.nbt[0..len], names, out);
    }
    /// Entpackt einen Chunk nach `nbt`; so viele Bytes
    pub fn unpack(s: *Scratch, folder: []const u8, cx: i32, cz: i32) !?usize {
        const r = [2]i32{ cx >> 5, cz >> 5 };
        if (s.region == null or !std.meta.eql(s.region.?, r)) {
            if (s.file) |f| f.close();
            var path: [4200]u8 = undefined;
            s.file = null;
            s.file = File.open(try std.fmt.bufPrintSentinel(&path, "{s}/r.{d}.{d}.mca", .{ folder, r[0], r[1] }, 0));
            s.region = r;
            const got = if (s.file) |f| f.read(std.mem.asBytes(&s.head), 0) else 0;
            if (got != 4096) @memset(&s.head, 0);
        }
        const o = std.mem.bigToNative(u32, s.head[@intCast((cx & 31) + 32 * (cz & 31))]);
        if (o == 0) return null;
        const length = @min(s.raw.len - inflate.slack_in, @as(usize, o & 255) * 4096);
        const got = s.file.?.read(s.raw[0..length], @as(u64, o >> 8) * 4096);
        if (got < 5) return null;
        const n = std.mem.readInt(u32, s.raw[0..4], .big);
        if (s.raw[4] != 2 or n < 2 or n + 4 > got) return error.BadChunk;
        const len = try inflate.zlib(&s.tables, s.raw[5..], n - 1, &s.nbt);
        s.size = n;
        return len;
    }
};

pub fn decode(data: []const u8, names: *const Names, out: *Chunk) !bool {
    var s = Cursor{ .b = data };
    if (try s.int(u8) != 10) return error.BadChunk;
    _ = try s.text();
    var sections: ?Cursor = null;
    var full = false;
    while (true) {
        const t = try s.int(u8);
        if (t == 0) break;
        const name = try s.text();
        if (t == 9 and std.mem.eql(u8, name, "sections")) sections = s;
        if (t == 8 and std.mem.eql(u8, name, "Status")) {
            full = std.mem.endsWith(u8, try s.text(), "full");
        } else try s.skip(t);
    }
    if (!full) return false;
    @memset(out, 0); // Zustand 0 ist Luft
    s = sections orelse return false;
    if (try s.int(u8) != 10) return false;
    for (0..try s.int(u32)) |_| {
        var y: i32 = -99;
        var states: ?Cursor = null;
        while (true) {
            const t = try s.int(u8);
            if (t == 0) break;
            const name = try s.text();
            if (t == 1 and std.mem.eql(u8, name, "Y")) {
                y = try s.int(i8);
                continue;
            }
            if (t == 10 and std.mem.eql(u8, name, "block_states")) states = s;
            try s.skip(t);
        }
        if (states) |*q| if (y >= -4 and y < tall / 16 - 4) try section(q, names, out[@as(usize, @intCast(y + 4)) * 4096 ..][0..4096]);
    }
    return true;
}

fn section(s: *Cursor, names: *const Names, out: *[4096]u16) !void {
    var palette: [4096]u16 = undefined;
    var count: usize = 0;
    var words: []const u8 = "";
    while (true) {
        const t = try s.int(u8);
        if (t == 0) break;
        const name = try s.text();
        if (t == 12 and std.mem.eql(u8, name, "data")) {
            words = try s.bytes(@as(usize, try s.int(u32)) * 8);
        } else if (t == 9 and std.mem.eql(u8, name, "palette")) {
            const kind = try s.int(u8);
            if (kind != 10 and kind != 8) return error.BadChunk;
            count = try s.int(u32);
            if (count > 4096) return error.BadChunk;
            for (palette[0..count]) |*id| id.* = try names.find(s, kind);
        } else try s.skip(t);
    }
    if (count == 0) return;
    if (words.len == 0) return @memset(out, palette[0]);
    const bits: u6 = @intCast(@max(4, std.math.log2_int_ceil(usize, count)));
    const each = 64 / @as(usize, bits);
    if (words.len * each < 4096 * 8) return error.BadChunk;
    const mask = (@as(u64, 1) << bits) - 1;
    for (out, 0..) |*o, i| {
        const word = std.mem.readInt(u64, words[i / each * 8 ..][0..8], .big);
        o.* = palette[@min(count - 1, @as(usize, @intCast(word >> @intCast(i % each * bits) & mask)))];
    }
}

test "Zustände nach Namen" {
    var n = try Names.open(std.testing.allocator, "*air\n*m:a|x=1|y=2\nm:a|x=2|y=2\n*m:b\n");
    defer n.deinit();
    try std.testing.expectEqual(1, n.look("m:a", &.{}));
    try std.testing.expectEqual(2, n.look("m:a", &.{ .{ "y", "2" }, .{ "x", "2" } }));
    try std.testing.expectEqual(1, n.look("m:a", &.{.{ "x", "9" }}));
    try std.testing.expectEqual(3, n.look("m:b", &.{.{ "fort", "1" }}));
    try std.testing.expectEqual(0, n.look("m:c", &.{}));
}
test "Paletten: Compound, nur Name, gemischt" {
    var n = try Names.open(std.testing.allocator, "*air\n*m:a|x=1\nm:a|x=2\n");
    defer n.deinit();
    var a = Cursor{ .b = "\x00\x03m:a" };
    try std.testing.expectEqual(1, try n.find(&a, 8));
    var b = Cursor{ .b = "\x08\x00\x00\x00\x03m:a\x00" };
    try std.testing.expectEqual(1, try n.find(&b, 10));
    var d = Cursor{ .b = "\x0a\x00\x0aProperties\x08\x00\x01x\x00\x012\x00\x08\x00\x04Name\x00\x03m:a\x00" };
    try std.testing.expectEqual(2, try n.find(&d, 10));
}
