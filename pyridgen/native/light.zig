//! Himmels- und Blocklicht einer ganzen Kachel samt Rand auf einmal:
//! je Stufe eine Ausbreitung um einen Block, 256 Blöcke je Vektor.
const std = @import("std");
const vw = @import("view.zig");
const aq = @import("aquifer.zig");
const R = @Vector(4, u64);
const no: R = @splat(0);
const yes: R = @splat(~@as(u64, 0));
pub const Class = []const u8; // je Zustand: 0 durchsichtig, 1 dämpft, 2 dicht; obere Hälfte Leuchtkraft
pub fn classes(al: std.mem.Allocator, text: []const u8) ![]u8 {
    var l: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |e| {
        var q = std.mem.tokenizeScalar(u8, e, ' ');
        const damp = try std.fmt.parseInt(u8, q.next().?, 10);
        const glow = try std.fmt.parseInt(u8, q.next().?, 10);
        try l.append(al, @min(damp, 2) | glow << 4);
    }
    return l.items;
}
const NZ = 160;
const H = 384;
const Layer = [NZ + 2]R;
pub const Kind = enum(u8) { dark, full, data };
/// Licht eines Chunks: je Abschnitt dunkel, voll oder 2048 Byte wie in Minecraft
pub const Out = struct { kind: [2][24]Kind, sky: [24][256]u64, glow: [24][256]u64 };
const Span = struct { a: u16 = 999, b: u16 = 0 }; // geänderte Zeilen a..b
pub const Lit = struct {
    s: *[H + 2]Layer, // schon erreicht
    p: *[H + 2][NZ + 2][4]R, // Stufe je Block als vier Bitebenen
    used: [H + 2]bool, // Ebenen beschrieben
    chg: [H + 2]Span,
    sun: [H + 2]bool = @splat(false), // Ebene hat Säulen mit vollem Himmelslicht (stehen in `top`)
    fn init(al: std.mem.Allocator) !Lit {
        var l = Lit{ // frische Seiten sind null; unberührte kosten nichts
            .s = try al.create([H + 2]Layer), .p = try al.create([H + 2][NZ + 2][4]R), .used = @splat(false), .chg = undefined };
        _ = &l;
        return l;
    }
    inline fn mark(l: *Lit, y: usize, z: usize, new: R, lv: u4) void {
        inline for (0..4) |k| if (lv >> k & 1 != 0) {
            l.p[y][z][k] |= new;
        };
    }
};
const Src = struct { y: u16, z: u16, x: u16 };
pub const Ws = struct {
    pass: *[H + 2]Layer,
    open: *[H + 2]Layer,
    top: *[H + 2]Layer, // Himmelslicht 15
    l: [2]Lit,
    src: [16]std.ArrayList(Src),
    al: std.mem.Allocator,
    hi: usize = 0,
    pub fn init(al: std.mem.Allocator) !*Ws {
        const w = try al.create(Ws);
        w.* = .{ .pass = try al.create([H + 2]Layer),   .open = try al.create([H + 2]Layer), .top = try al.create([H + 2]Layer), .l = .{ try .init(al), try .init(al) }, .src = @splat(.empty), .al = al };
        const thin = @import("laden.zig").thin;
        for ([_]*[H + 2]Layer{ w.pass, w.open, w.top, w.l[0].s, w.l[1].s }) |p| thin(p[0..]);
        for (w.l) |l| thin(l.p[0..]);
        return w;
    }
    /// `c` sind n*n Chunks samt Rand
    pub fn run(w: *Ws, cls: Class, c: []const *const vw.Chunk, n: usize) void {
        for (&w.src) |*s| s.clearRetainingCapacity();
        var hi: usize = 1;
        for (c) |e| { // eine Schicht Luft darüber, über Lichtquellen so weit, wie sie reichen
            const top: usize = @intCast(e.top);
            hi = @max(hi, top + 1);
            for (1..@min(15, top + 1)) |k| if (e.glow[top - k] != 0) {
                hi = @max(hi, top - k + 15);
                break;
            };
        }
        hi = @min(hi, H);
        w.hi = hi;
        for (c, 0..) |e, i| w.masks(cls, e, i % n, i / n, hi);
        const nz = n * 16;
        // von oben offen: volles Licht
        const s = &w.l[0];
        for (&w.l) |*l| for (1..H + 1) |y| if (l.used[y]) {
            l.used[y] = false;
            @memset(std.mem.asBytes(&l.p[y]), 0);
        };
        var wide: [4]u64 = @splat(0);
        for (0..nz) |b| wide[b >> 6] |= @as(u64, 1) << @intCast(b & 63);
        var cur: [NZ]R = @splat(wide);
        s.chg = @splat(.{});
        s.sun = @splat(false);
        var y = hi;
        var some = true;
        while (y >= 1) : (y -= 1) {
            if (!some) {
                @memset(&s.s[y], no);
                continue;
            }
            var or_ = no;
            for (cur[0..nz], 1..) |*q, z| {
                q.* &= w.open[y][z];
                s.s[y][z] = q.*;
                or_ |= q.*;
                w.top[y][z] = q.*;
            }
            some = @reduce(.Or, or_) != 0;
            s.sun[y] = some;
            if (some) s.chg[y] = .{ .a = 1, .b = @intCast(nz) };
        }
        @memset(&s.s[hi + 1], no);
        var lv: u4 = 14;
        while (lv > 0) : (lv -= 1) w.spread(s, lv, nz, false);
        // Lichtquellen
        const b = &w.l[1];
        for (1..hi + 1) |k| @memset(&b.s[k], no);
        b.chg = @splat(.{});
        var any = false;
        lv = 15;
        while (lv > 0) : (lv -= 1) {
            if (any) w.spread(b, lv, nz, true);
            for (w.src[lv].items) |q| {
                const v = &@as(*[4]u64, @ptrCast(&b.s[q.y][q.z]))[q.x >> 6];
                const m = @as(u64, 1) << @intCast(q.x & 63);
                if (v.* & m != 0) continue;
                v.* |= m;
                var one: [4]u64 = @splat(0);
                one[q.x >> 6] = m;
                b.mark(q.y, q.z, one, lv);
                b.used[q.y] = true;
                b.chg[q.y] = .{ .a = @min(b.chg[q.y].a, q.z), .b = @max(b.chg[q.y].b, q.z) };
                any = true;
            }
        }
    }
    fn masks(w: *Ws, cls: Class, c: *const vw.Chunk, cx: usize, cz: usize, hi: usize) void {
        for (0..hi) |y| {
            for (0..16) |z| {
                @as(*[16]u16, @ptrCast(&w.pass[y + 1][cz * 16 + z + 1]))[cx] = c.pass[y][z];
                @as(*[16]u16, @ptrCast(&w.open[y + 1][cz * 16 + z + 1]))[cx] = c.open[y][z];
            }
            var r = c.glow[y];
            while (r != 0) : (r &= r - 1) {
                const z = @ctz(r);
                const q: [16]u16 = c.blk[y][z];
                for (q, 0..) |s, x| if (cls[s] > 15) w.src[cls[s] >> 4].append(w.al, .{ .y = @intCast(y + 1), .z = @intCast(cz * 16 + z + 1), .x = @intCast(cx * 16 + x) }) catch @panic("Speicher");
            }
        }
    }
    fn spread(w: *Ws, l: *Lit, lv: u4, nz: usize, all: bool) void {
        _ = all;
        var chg: [H + 2]Span = @splat(.{});
        var below: [NZ + 2]R = undefined; // alte Werte der Schicht darunter
        var here: [NZ + 2]R = undefined;
        var fresh: usize = 0; // Schicht, deren alter Stand in `below` liegt
        for (1..w.hi + 1) |y| {
            const za = @max(2, @min(l.chg[y - 1].a, l.chg[y].a, l.chg[y + 1].a)) - 1;
            const zb = @min(nz, @max(l.chg[y - 1].b, l.chg[y].b, l.chg[y + 1].b) + 1);
            if (zb == 1) continue;
            const pass = &w.pass[y];
            const s = &l.s[y];
            const low: *const Layer = if (fresh == y - 1 and y > 1) &below else &l.s[y - 1];
            const up = &l.s[y + 1];
            var old = s[za - 1]; // alter Wert von z-1
            var span = Span{};
            for (za..zb + 1) |z| {
                const v = s[z];
                here[z] = v;
                const left = v << @splat(1) | @shuffle(u64, v >> @splat(63), no, @Vector(4, i32){ -1, 0, 1, 2 });
                const right = v >> @splat(1) | @shuffle(u64, v << @splat(63), no, @Vector(4, i32){ 1, 2, 3, -1 });
                const new = (left | right | old | s[z + 1] | low[z] | up[z]) & pass[z] & ~v;
                old = v;
                if (@reduce(.Or, new) != 0) {
                    s[z] = v | new;
                    l.mark(y, z, new, lv);
                    span = .{ .a = @min(span.a, @as(u16, @intCast(z))), .b = @intCast(z) };
                }
            }
            if (span.b != 0) {
                chg[y] = span;
                l.used[y] = true;
                // Zeilen außerhalb blieben, wie sie sind
                @memcpy(below[1..za], s[1..za]);
                @memcpy(below[za .. zb + 1], here[za .. zb + 1]);
                @memcpy(below[zb + 1 .. nz + 2], s[zb + 1 .. nz + 2]);
                fresh = y;
            }
        }
        l.chg = chg;
    }
    /// Ergebnis eines Chunks (Nummer samt Rand)
    pub fn get(w: *const Ws, cx: usize, cz: usize, o: *Out) void {
        for (&w.l, 0..) |*l, which| for (0..24) |sec| {
            const to = if (which == 0) &o.sky[sec] else &o.glow[sec];
            var a: u16 = 0xffff;
            var b: u16 = 0;
            var part: [16][16][4]u16 = undefined;
            for (0..16) |dy| {
                const y = sec * 16 + dy + 1;
                if (y > w.hi) {
                    const v: u16 = if (which == 0) 0xffff else 0;
                    part[dy] = @splat(@splat(v));
                    a &= v;
                    b |= v;
                    continue;
                }
                const sun = which == 0 and l.sun[y];
                if (!l.used[y] and !sun) {
                    part[dy] = @splat(@splat(0));
                    a = 0;
                    continue;
                }
                for (0..16) |z| {
                    const full = if (sun) @as(*const [16]u16, @ptrCast(&w.top[y][cz * 16 + z + 1]))[cx] else 0;
                    for (0..4) |k| {
                        const v = full | if (l.used[y]) @as(*const [16]u16, @ptrCast(&l.p[y][cz * 16 + z + 1][k]))[cx] else 0;
                        part[dy][z][k] = v;
                        a &= v;
                        b |= v;
                    }
                }
            }
            o.kind[which][sec] = if (a == 0xffff) .full else if (b == 0) .dark else .data;
            if (o.kind[which][sec] != .data) continue;
            for (&part, 0..) |*q, dy| for (q, 0..) |*p, z| {
                to[dy * 16 + z] = pdep(p[0], 0x1111111111111111) | pdep(p[1], 0x2222222222222222) | pdep(p[2], 0x4444444444444444) | pdep(p[3], 0x8888888888888888);
            };
        };
    }
};
inline fn pdep(v: u64, m: u64) u64 {
    return asm ("pdepq %[m], %[v], %[o]"
        : [o] "=r" (-> u64),
        : [v] "r" (v),
          [m] "r" (m),
    );
}
