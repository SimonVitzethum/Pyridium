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
fn build(out: []Entry, bits: u4, lengths: []const u8, meaning: []const Entry) !void {
    var count: [16]u16 = @splat(0);
    for (lengths) |l| count[l] += 1;
    const used = lengths.len - count[0];
    count[0] = 0;
    @memset(out[0 .. @as(usize, 1) << bits], .{});
    if (used == 0) return;
    var left: i32 = 1;
    for (1..16) |l| {
        left = left * 2 - count[l];
        if (left < 0) return error.BadChunk;
    }
    // unvollständig darf nur eine Tafel mit einem einzigen Zeichen sein
    if (left > 0 and used > 1) return error.BadChunk;
    if (left > 0) @memset(out[0 .. @as(usize, 1) << bits], .{});
    // nach Länge geordnet, darin nach Nummer
    var at: [17]u16 = undefined;
    at[1] = 0;
    for (1..16) |l| at[l + 1] = at[l] + count[l];
    var order_: [288]u16 = undefined;
    for (lengths, 0..) |l, i| if (l != 0) {
        order_[at[l]] = @intCast(i);
        at[l] += 1;
    };
    // `code` steht schon gespiegelt da. Jede Stufe verdoppelt, was es bisher gibt
    var code: u32 = 0;
    var k: usize = 0;
    var end: usize = @as(usize, 1) << bits;
    out[0] = .{};
    var prefix: u32 = std.math.maxInt(u32);
    var wide: u5 = 0; // so viele Bits hat die Tafel dahinter
    for (1..16) |l_| {
        const l: u5 = @intCast(l_);
        const all = (@as(u32, 1) << l) - 1;
        if (l <= bits) @memcpy(out[@as(usize, 1) << (l - 1) ..][0 .. @as(usize, 1) << (l - 1)], out[0 .. @as(usize, 1) << (l - 1)]);
        for (0..count[l]) |nth| {
            var e = meaning[order_[k]];
            k += 1;
            if (l <= bits) {
                e.own = @intCast(l);
                e.all += l;
                out[code] = e;
            } else {
                const first = code & ((@as(u32, 1) << bits) - 1);
                if (first != prefix) {
                    prefix = first;
                    wide = l - bits;
                    var room: usize = count[l] - nth;
                    while (room < @as(usize, 1) << wide and wide + bits < 15) {
                        wide += 1;
                        room = 2 * room + count[wide + bits];
                    }
                    const size = @as(usize, 1) << wide;
                    if (end + size > out.len) return error.BadChunk;
                    out[first] = .{ .kind = .sub, .value = @intCast(end), .all = bits, .own = @intCast(wide) };
                    end += size;
                }
                e.own = @intCast(l - bits);
                e.all += l - bits;
                var i: usize = code >> bits;
                while (i < @as(usize, 1) << wide) : (i += @as(usize, 1) << (l - bits)) out[end - (@as(usize, 1) << wide) + i] = e;
            }
            if (code == all) break;
            const bit = @as(u32, 1) << @intCast(31 - @clz(code ^ all));
            code = code & (bit - 1) | bit;
        }
    }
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
const Vec = @Vector(16, u8);
/// Kleinstes Vielfaches ab 16
const whole = blk: {
    var t: [17]u8 = @splat(16);
    for (t[1..], 1..) |*o, n| o.* = (15 + n) / n * n;
    break :blk t;
};
/// Woher jedes Byte kommt, wenn sich die ersten n wiederholen
const patterns = blk: {
    var t: [17]Vec = @splat(@splat(0));
    for (t[1..], 1..) |*o, n| for (0..16) |i| {
        o[i] = i % n;
    };
    break :blk t;
};
inline fn spread(from: Vec, by: Vec) Vec {
    if (comptime @import("builtin").cpu.has(.x86, .avx)) return asm ("vpshufb %[by], %[from], %[to]"
        : [to] "=x" (-> Vec),
        : [from] "x" (from),
          [by] "x" (by),
    );
    var o: [16]u8 = undefined;
    const f: [16]u8 = from;
    const k: [16]u8 = by;
    for (0..16) |i| o[i] = f[k[i]];
    return o;
}
inline fn cut(b: u64, n: u32) u64 { // die untersten n Bits
    return b & ((@as(u64, 1) << @truncate(n)) - 1);
}
fn body(t: *const Tables, state: *Bits, out: []u8, from: usize, most: usize) !usize {
    // Alles in lokalen Werten; `n` zählt nur in den unteren acht Bits, darüber darf Müll stehen
    const in = state.in;
    const stop = state.end + 8;
    var p = state.p;
    var b = state.b;
    var n: u32 = state.n;
    var w = out.ptr + from;
    const edge = @intFromPtr(out.ptr) + most;
    const Fill = struct {
        inline fn run(i: [*]const u8, p_: *usize, b_: *u64, n_: *u32) void {
            b_.* |= std.mem.readInt(u64, i[p_.*..][0..8], .little) << @truncate(n_.*);
            p_.* += (63 - (n_.* & 63)) >> 3;
            n_.* |= 56;
        }
    };
    if (p > stop) return error.BadChunk;
    Fill.run(in, &p, &b, &n);
    var e: u32 = @bitCast(t.long[@intCast(cut(b, first_l))]);
    while (true) {
        // hier sind mindestens 56 - 15 Bits da
        if (p > stop or @intFromPtr(w) > edge) return error.BadChunk;
        if (e & kinds == literal) {
            b >>= @truncate(e);
            n -%= e & 255;
            w[0] = @truncate(e >> 16);
            w += 1;
            e = @bitCast(t.long[@intCast(cut(b, first_l))]);
            if (e & kinds == literal) {
                b >>= @truncate(e);
                n -%= e & 255;
                w[0] = @truncate(e >> 16);
                w += 1;
                Fill.run(in, &p, &b, &n);
                e = @bitCast(t.long[@intCast(cut(b, first_l))]);
                continue;
            }
            Fill.run(in, &p, &b, &n);
        }
        if (e & kinds != base) {
            @branchHint(.unlikely);
            if (e & kinds == sub) {
                b >>= first_l;
                n -%= first_l;
                e = @bitCast(t.long[(e >> 16) + @as(usize, @intCast(cut(b, e >> 8 & 63)))]);
                if (e & kinds == literal) {
                    b >>= @truncate(e);
                    n -%= e & 255;
                    w[0] = @truncate(e >> 16);
                    w += 1;
                    Fill.run(in, &p, &b, &n);
                    e = @bitCast(t.long[@intCast(cut(b, first_l))]);
                    continue;
                }
            }
            if (e & kinds != base) {
                if (e >> 16 == 0) return error.BadChunk;
                b >>= @truncate(e >> 8 & 63);
                n -%= e >> 8 & 63;
                state.* = .{ .in = in, .end = state.end, .p = p, .b = b, .n = n & 63 };
                return @intFromPtr(w) - @intFromPtr(out.ptr);
            }
        }
        const len = (e >> 16) + @as(usize, @intCast(cut(b, e & 255) >> @truncate(e >> 8 & 63)));
        b >>= @truncate(e);
        n -%= e & 255;
        var d: u32 = @bitCast(t.dist[@intCast(cut(b, first_d))]);
        if (d & kinds != base) {
            @branchHint(.unlikely);
            if (d & kinds != sub) return error.BadChunk;
            b >>= first_d;
            n -%= first_d;
            d = @bitCast(t.dist[(d >> 16) + @as(usize, @intCast(cut(b, d >> 8 & 63)))]);
            if (d & kinds != base) return error.BadChunk;
        }
        const back = (d >> 16) + @as(usize, @intCast(cut(b, d & 255) >> @truncate(d >> 8 & 63)));
        b >>= @truncate(d);
        n -%= d & 255;
        const to = w;
        if (back > @intFromPtr(to) - @intFromPtr(out.ptr) or @intFromPtr(to) + len > edge) return error.BadChunk;
        w += len;
        // das nächste Zeichen schon holen, während kopiert wird
        Fill.run(in, &p, &b, &n);
        e = @bitCast(t.long[@intCast(cut(b, first_l))]);
        // Ein Weg für jeden Abstand, denn welcher kommt, ist nicht vorherzusagen: die ersten 16 Bytes als
        // Muster, danach wiederholt es sich auch in einem Vielfachen des Abstands, das weit genug weg liegt
        const near = @min(back, 16);
        to[0..16].* = spread((to - back)[0..16].*, patterns[near]);
        const far = to - if (back >= 16) back else whole[near];
        to[16..32].* = far[16..32].*;
        to[32..48].* = far[32..48].*;
        if (len > 48) {
            @branchHint(.unlikely);
            var i: usize = 48;
            while (true) {
                to[i..][0..16].* = far[i..][0..16].*;
                to[i + 16 ..][0..16].* = far[i + 16 ..][0..16].*;
                i += 32;
                if (i >= len) break;
            }
        }
    }
}
const kinds = 3 << 14;
const literal = @as(u32, @backingInt(Kind.literal)) << 14;
const base = @as(u32, @backingInt(Kind.base)) << 14;
const sub = @as(u32, @backingInt(Kind.sub)) << 14;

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
