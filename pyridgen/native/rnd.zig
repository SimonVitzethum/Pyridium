//! Zufallsquelle der Merkmale: Xoroshiro hinter der Bitschnittstelle von Java
const std = @import("std");
pub const Rng = struct {
    lo: u64 = 0,
    hi: u64 = 0,
    have: bool = false, // zweiter Wert der Normalverteilung bleibt über das Neusetzen erhalten
    keep: f64 = 0,
    fn mix(v: u64) u64 {
        var x = (v ^ (v >> 30)) *% 0xbf58476d1ce4e5b9;
        x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
        return x ^ (x >> 31);
    }
    pub fn seed(r: *Rng, s: i64) void {
        const l = @as(u64, @bitCast(s)) ^ 0x6a09e667f3bcc909;
        r.lo = mix(l);
        r.hi = mix(l +% 0x9e3779b97f4a7c15);
        if (r.lo | r.hi == 0) {
            r.lo = 0x9e3779b97f4a7c15;
            r.hi = 0x6a09e667f3bcc909;
        }
    }
    pub inline fn raw(r: *Rng) u64 {
        const a = r.lo;
        var b = r.hi;
        const o = std.math.rotl(u64, a +% b, 17) +% a;
        b ^= a;
        r.lo = std.math.rotl(u64, a, 49) ^ b ^ (b << 21);
        r.hi = std.math.rotl(u64, b, 28);
        return o;
    }
    inline fn next(r: *Rng, comptime bits: u6) u32 {
        return @intCast(r.raw() >> (64 - @as(u7, bits)));
    }
    pub inline fn int(r: *Rng, n: i32) i32 {
        const u: u32 = @intCast(n);
        if (u & (u - 1) == 0) return @intCast(@as(u64, u) * r.next(31) >> 31);
        while (true) {
            const s = r.next(31);
            const m = s % u;
            if (s - m + (u - 1) < 0x80000000) return @intCast(m);
        }
    }
    pub fn between(r: *Rng, a: i32, b: i32) i32 {
        return a + r.int(b - a + 1);
    }
    pub fn long(r: *Rng) i64 {
        const a: i32 = @bitCast(r.next(32));
        const b: i32 = @bitCast(r.next(32));
        return (@as(i64, a) << 32) +% b;
    }
    pub inline fn float(r: *Rng) f32 {
        return @as(f32, @floatFromInt(r.next(24))) * 5.9604645E-8;
    }
    pub inline fn double(r: *Rng) f64 {
        const a: u64 = r.next(26);
        return @as(f64, @floatFromInt((a << 27) + r.next(27))) * @as(f64, @as(f32, 1.110223E-16));
    }
    pub inline fn yes(r: *Rng) bool {
        return r.next(1) != 0;
    }
    pub fn gauss(r: *Rng) f64 {
        if (r.have) {
            r.have = false;
            return r.keep;
        }
        while (true) {
            const a = 2.0 * r.double() - 1.0;
            const b = 2.0 * r.double() - 1.0;
            const s = a * a + b * b;
            if (s < 1 and s != 0) {
                const m = @sqrt(-2.0 * @log(s) / s);
                r.keep = b * m;
                r.have = true;
                return a * m;
            }
        }
    }
    pub fn shuffle(r: *Rng, T: type, l: []T) void {
        var i = l.len;
        while (i > 1) : (i -= 1) std.mem.swap(T, &l[i - 1], &l[@intCast(r.int(@intCast(i)))]);
    }
};
