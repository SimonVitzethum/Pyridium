//! Entpackt zlib am Stück: Eingabe und Ausgabe liegen ganz im Speicher, das macht es mehrmals so
//! schnell wie über einen Strom. Beide Puffer brauchen hinter ihrem Ende etwas Luft.

const std = @import("std");

/// So viele lesbare Bytes müssen hinter der Eingabe liegen
pub const slack_in = 24;
/// So viele beschreibbare hinter der Ausgabe
pub const slack_out = 320;

/// Ein Eintrag: Bits 0-7 so viele Bits verbraucht er (mit den angehängten), 8-13 davon das Zeichen
/// selbst, 14-15 die Art, ab 16 der Wert
const Entry = packed struct(u32) { all: u8 = 0, own: u6 = 0, kind: Kind = .special, value: u16 = 0 };
const Kind = enum(u2) { literal, base, sub, special }; // special: Ende (Wert 1) oder ungültig (0)

const first_l = 11;
const first_d = 8;
const LongTable = [2400]Entry;
const DistTable = [1024]Entry;

const long_base = [29]u16{ 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
const long_more = [29]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
const dist_base = [30]u16{ 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 };
const dist_more = [30]u8{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

const order = [19]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

fn longEntry(s: usize) Entry {
    if (s < 256) return .{ .kind = .literal, .value = @intCast(s) };
    if (s == 256) return .{ .kind = .special, .value = 1 };
    if (s > 285) return .{};
    return .{ .kind = .base, .value = long_base[s - 257], .all = long_more[s - 257] };
}
fn distEntry(s: usize) Entry {
    if (s >= 30) return .{};
    return .{ .kind = .base, .value = dist_base[s], .all = dist_more[s] };
}
fn plainEntry(s: usize) Entry {
    return .{ .kind = .literal, .value = @intCast(s) };
}
const long_entries = table(288, longEntry);
const dist_entries = table(32, distEntry);
const plain_entries = table(19, plainEntry);
fn table(comptime n: usize, comptime f: fn (usize) Entry) [n]Entry {
    @setEvalBranchQuota(10_000);
    var t: [n]Entry = undefined;
    for (&t, 0..) |*e, i| e.* = f(i);
    return t;
}

/// Tafel aus den Längen der Zeichen: zuerst `bits` auf einmal, längere über eine zweite dahinter
fn build(out: []Entry, bits: u4, lengths: []const u8, kinds: []const Entry) !void {
    var count: [16]u16 = @splat(0);
    for (lengths) |l| count[l] += 1;
    const used = lengths.len - count[0];
    count[0] = 0;
    @memset(out[0 .. @as(usize, 1) << bits], .{});
    if (used == 0) return;
    var next: [17]u32 = undefined;
    var code: u32 = 0;
    var left: i32 = 1;
    for (1..16) |l| {
        left = left * 2 - count[l];
        if (left < 0) return error.BadChunk;
        code = (code + count[l - 1]) << 1;
        next[l] = code;
    }
    // unvollständig darf nur eine Tafel mit einem einzigen Zeichen sein
    if (left > 0 and used > 1) return error.BadChunk;
    var end: usize = @as(usize, 1) << bits;
    // längere Zeichen: je Anfang so breit, wie das längste davon verlangt
    var widest: [1 << first_l]u4 = undefined;
    const longer = for (count[@as(usize, bits) + 1 ..]) |c| {
        if (c != 0) break true;
    } else false;
    if (longer) {
        @memset(widest[0 .. @as(usize, 1) << bits], 0);
        var probe = next;
        for (lengths) |l| if (l != 0) {
            const c = probe[l];
            probe[l] += 1;
            if (l <= bits) continue;
            const r = @bitReverse(@as(u16, @intCast(c))) >> @intCast(16 - @as(u5, @intCast(l)));
            const w = &widest[r & ((@as(u16, 1) << bits) - 1)];
            w.* = @max(w.*, @as(u4, @intCast(l - bits)));
        };
        for (widest[0 .. @as(usize, 1) << bits], 0..) |w, i| if (w != 0) {
            const size = @as(usize, 1) << w;
            if (end + size > out.len) return error.BadChunk;
            out[i] = .{ .kind = .sub, .value = @intCast(end), .all = bits, .own = w };
            @memset(out[end..][0..size], .{});
            end += size;
        };
    }
    for (lengths, kinds[0..lengths.len]) |l, kind| if (l != 0) {
        const c = next[l];
        next[l] += 1;
        const r: usize = @bitReverse(@as(u16, @intCast(c))) >> @intCast(16 - @as(u5, @intCast(l)));
        var e = kind;
        if (l <= bits) {
            e.own = @intCast(l);
            e.all += l;
            var i = r;
            while (i < @as(usize, 1) << bits) : (i += @as(usize, 1) << @intCast(l)) out[i] = e;
        } else {
            const s = out[r & ((@as(usize, 1) << bits) - 1)];
            e.own = @intCast(l - bits);
            e.all += l - bits;
            var i = r >> bits;
            while (i < @as(usize, 1) << @intCast(s.own)) : (i += @as(usize, 1) << @intCast(l - bits)) out[s.value + i] = e;
        }
    };
}

const Bits = struct {
    in: [*]const u8,
    end: usize,
    p: usize = 0,
    b: u64 = 0,
    n: u32 = 0,
    /// Danach sind mindestens 56 Bits da; hinter dem Ende kommt, was dort eben liegt
    inline fn fill(s: *Bits) !void {
        if (s.p > s.end + 8) return error.BadChunk;
        s.b |= std.mem.readInt(u64, s.in[s.p..][0..8], .little) << @intCast(s.n);
        s.p += (63 - s.n) >> 3;
        s.n |= 56;
    }
    inline fn drop(s: *Bits, n: u32) void {
        s.b >>= @intCast(n);
        s.n -= n;
    }
    inline fn get(s: *Bits, n: u6) u32 {
        const v: u32 = @truncate(s.b & ((@as(u64, 1) << n) - 1));
        s.drop(n);
        return v;
    }
};

/// Tafeln eines Fadens
pub const Tables = struct { long: LongTable, dist: DistTable };

/// Entpackt `raw[0..n]` nach `out`; so viele Bytes. Hinter `n` liegen noch `slack_in` Bytes,
/// `out` ist um `slack_out` größer, als das Ergebnis werden darf
pub fn zlib(t: *Tables, raw: []const u8, n: usize, out: []u8) !usize {
    if (n < 6 or raw.len < n + slack_in or out.len <= slack_out) return error.BadChunk;
    if (raw[0] & 15 != 8 or (@as(u32, raw[0]) * 256 + raw[1]) % 31 != 0 or raw[1] & 32 != 0) return error.BadChunk;
    var s = Bits{ .in = raw.ptr, .end = n, .p = 2 };
    const most = out.len - slack_out;
    var w: usize = 0;
    while (true) {
        try s.fill();
        const last = s.get(1) != 0;
        switch (s.get(2)) {
            0 => {
                s.drop(s.n & 7);
                const at = s.p - s.n / 8;
                if (at + 4 > n) return error.BadChunk;
                const len = std.mem.readInt(u16, raw[at..][0..2], .little);
                if (len != ~std.mem.readInt(u16, raw[at + 2 ..][0..2], .little)) return error.BadChunk;
                if (at + 4 + len > n or w + len > most) return error.BadChunk;
                @memcpy(out[w..][0..len], raw[at + 4 ..][0..len]);
                w += len;
                s = .{ .in = raw.ptr, .end = n, .p = at + 4 + len };
            },
            1 => {
                var l: [288]u8 = undefined;
                @memset(l[0..144], 8);
                @memset(l[144..256], 9);
                @memset(l[256..280], 7);
                @memset(l[280..], 8);
                try build(&t.long, first_l, &l, &long_entries);
                const d: [32]u8 = @splat(5);
                try build(&t.dist, first_d, &d, &dist_entries);
                w = try body(t, &s, out, w, most);
            },
            2 => {
                const long = s.get(5) + 257;
                const dist = s.get(5) + 1;
                const codes = s.get(4) + 4;
                if (long > 286) return error.BadChunk;
                var c: [19]u8 = @splat(0);
                for (order[0..codes]) |i| {
                    if (s.n < 3) try s.fill();
                    c[i] = @intCast(s.get(3));
                }
                var plain: [128]Entry = undefined;
                try build(&plain, 7, &c, &plain_entries);
                var l: [320 + 138]u8 = undefined;
                var i: usize = 0;
                while (i < long + dist) {
                    try s.fill();
                    const e = plain[@intCast(s.b & 127)];
                    if (e.kind != .literal) return error.BadChunk;
                    s.drop(e.own);
                    if (e.value < 16) {
                        l[i] = @intCast(e.value);
                        i += 1;
                        continue;
                    }
                    if (e.value == 16 and i == 0) return error.BadChunk;
                    const v = if (e.value == 16) l[i - 1] else 0;
                    const times = switch (e.value) {
                        16 => 3 + s.get(2),
                        17 => 3 + s.get(3),
                        else => 11 + s.get(7),
                    };
                    @memset(l[i..][0..times], v);
                    i += times;
                }
                if (i != long + dist or l[256] == 0) return error.BadChunk;
                try build(&t.long, first_l, l[0..long], &long_entries);
                try build(&t.dist, first_d, l[long..][0..dist], &dist_entries);
                w = try body(t, &s, out, w, most);
            },
            else => return error.BadChunk,
        }
        if (s.p - s.n / 8 > n) return error.BadChunk;
        if (last) return w;
    }
}
inline fn step(s: *Bits, list: []const Entry, comptime bits: u6) Entry {
    var e = list[@intCast(s.b & ((1 << bits) - 1))];
    if (e.kind == .sub) {
        @branchHint(.unlikely);
        s.drop(bits);
        e = list[e.value + @as(usize, @intCast(s.b & ((@as(u64, 1) << e.own) - 1)))];
    }
    return e;
}
fn body(t: *const Tables, state: *Bits, out: []u8, from: usize, most: usize) !usize {
    var s = state.*;
    defer state.* = s;
    var w = from;
    while (true) {
        try s.fill();
        if (w > most) return error.BadChunk;
        var e = step(&s, &t.long, first_l);
        if (e.kind == .literal) { // bis zu drei auf einmal, dafür reichen die Bits
            s.drop(e.own);
            out[w] = @truncate(e.value);
            w += 1;
            e = step(&s, &t.long, first_l);
            if (e.kind == .literal) {
                s.drop(e.own);
                out[w] = @truncate(e.value);
                w += 1;
                e = step(&s, &t.long, first_l);
                if (e.kind == .literal) {
                    s.drop(e.own);
                    out[w] = @truncate(e.value);
                    w += 1;
                    continue;
                }
            }
            try s.fill();
        }
        if (e.kind != .base) {
            if (e.value == 0) return error.BadChunk;
            s.drop(e.own);
            return w;
        }
        const len = e.value + @as(usize, @intCast((s.b & ((@as(u64, 1) << @intCast(e.all)) - 1)) >> e.own));
        s.drop(e.all);
        const d = step(&s, &t.dist, first_d);
        if (d.kind != .base) return error.BadChunk;
        const back = d.value + @as(usize, @intCast((s.b & ((@as(u64, 1) << @intCast(d.all)) - 1)) >> d.own));
        s.drop(d.all);
        if (back > w or w + len > most) return error.BadChunk;
        const to = out[w..].ptr;
        const src = to - back;
        w += len;
        if (back >= 16) {
            var i: usize = 0;
            while (i < len) : (i += 16) to[i..][0..16].* = src[i..][0..16].*;
        } else if (back == 1) {
            @memset(to[0..len], src[0]);
        } else for (0..len) |i| {
            to[i] = src[i];
        }
    }
}

test "wie der Entpacker der Standardbibliothek" {
    const gpa = std.testing.allocator;
    var rnd = std.Random.DefaultPrng.init(7);
    const r = rnd.random();
    const t = try gpa.create(Tables);
    defer gpa.destroy(t);
    const plain = try gpa.alloc(u8, 200_000);
    defer gpa.free(plain);
    const got = try gpa.alloc(u8, plain.len + slack_out);
    defer gpa.free(got);
    const room = try gpa.alloc(u8, 400_000);
    defer gpa.free(room);
    const window = try gpa.alloc(u8, 2 * std.compress.flate.max_window_len);
    defer gpa.free(window);
    for (0..24) |round| {
        const len = r.uintLessThan(usize, plain.len);
        // von gleichförmig bis verrauscht, mit Wiederholungen
        for (plain[0..len], 0..) |*q, i| q.* = if (i > 40 and r.uintLessThan(u32, 20) < round) plain[i - 1 - r.uintLessThan(usize, 40)] else r.int(u8) & @as(u8, @intCast((@as(u16, 1) << @intCast(round % 8 + 1)) - 1));
        var writer = std.Io.Writer.fixed(room);
        var c = try std.compress.flate.Compress.init(&writer, window, .zlib, if (round % 3 == 0) .fastest else .default);
        try c.writer.writeAll(plain[0..len]);
        try c.finish();
        const n = writer.end;
        const out = try zlib(t, room, n, got);
        try std.testing.expectEqualSlices(u8, plain[0..len], got[0..out]);
        // Kaputtes darf nur scheitern, nie über den Rand schreiben
        for (0..200) |_| {
            const i = r.uintLessThan(usize, n);
            const old = room[i];
            room[i] = r.int(u8);
            _ = zlib(t, room, n, got) catch 0;
            _ = zlib(t, room, i, got) catch 0;
            room[i] = old;
        }
    }
}
