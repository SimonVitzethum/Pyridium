//! Alter Zufallsgenerator und das zweidimensionale Simplexrauschen der Temperatur (feste Startwerte)
const std = @import("std");
const gr = @import("graph.zig");
pub const Legacy = struct {
    s: u64,
    pub fn init(seed: i64) Legacy {
        return .{ .s = (@as(u64, @bitCast(seed)) ^ 0x5DEECE66D) & ((1 << 48) - 1) };
    }
    pub inline fn next(r: *Legacy, comptime bits: u6) i32 {
        r.s = (r.s *% 0x5DEECE66D +% 11) & ((1 << 48) - 1);
        return @bitCast(@as(u32, @truncate(r.s >> (48 - bits))));
    }
    pub fn int(r: *Legacy, n: i32) i32 {
        if (n & (n - 1) == 0) return @intCast((@as(i64, n) * r.next(31)) >> 31);
        while (true) {
            const u = r.next(31);
            const v = @mod(u, n);
            if (u -% v +% (n - 1) >= 0) return v;
        }
    }
    pub fn long(r: *Legacy) i64 {
        const h: i64 = r.next(32);
        return (h << 32) +% r.next(32);
    }
    pub fn float(r: *Legacy) f32 {
        return @as(f32, @floatFromInt(r.next(24))) * 5.9604645E-8;
    }
    pub fn double(r: *Legacy) f64 {
        const h: i64 = r.next(26);
        return @as(f64, @floatFromInt((h << 27) + r.next(27))) * 0x1p-53;
    }
};
const rest: [256]u8 = blk: {
    var o: [256]u8 = undefined;
    for (&o, 0..) |*v, i| v.* = i % 12;
    break :blk o;
};
pub const Simplex = struct {
    p: [256]u8,
    fn init(r: *Legacy) Simplex {
        @setEvalBranchQuota(100000);
        for (0..3) |_| _ = r.double();
        var s: Simplex = undefined;
        for (&s.p, 0..) |*v, i| v.* = @intCast(i);
        for (0..256) |i| {
            const o: usize = @intCast(r.int(@intCast(256 - i)));
            std.mem.swap(u8, &s.p[i], &s.p[i + o]);
        }
        return s;
    }
    fn h(s: *const Simplex, x: i32) i32 {
        return s.p[@intCast(x & 255)];
    }
    pub fn get(s: *const Simplex, x: f64, y: f64) f32 {
        const s3 = @sqrt(3.0);
        const F2 = 0.5 * (s3 - 1.0);
        const G2 = (3.0 - s3) / 6.0;
        const k = (x + y) * F2;
        const i: i32 = @intFromFloat(@floor(x + k));
        const j: i32 = @intFromFloat(@floor(y + k));
        const t = @as(f64, @floatFromInt(i + j)) * G2;
        const x0 = x - (@as(f64, @floatFromInt(i)) - t);
        const y0 = y - (@as(f64, @floatFromInt(j)) - t);
        const a: i32 = @intFromBool(x0 > y0);
        const b = 1 - a;
        const x1 = x0 - @as(f64, @floatFromInt(a)) + G2;
        const y1 = y0 - @as(f64, @floatFromInt(b)) + G2;
        const x2 = x0 - 1.0 + 2.0 * G2;
        const y2 = y0 - 1.0 + 2.0 * G2;
        const ii = i & 255;
        const jj = j & 255;
        return @floatCast(70.0 * (c(s.h(ii + s.h(jj)), x0, y0) + c(s.h(ii + a + s.h(jj + b)), x1, y1) + c(s.h(ii + 1 + s.h(jj + 1)), x2, y2)));
    }
    const D = @Vector(8, f64);
    const I8 = @Vector(8, i32);
    /// acht Stellen auf einmal, dasselbe Ergebnis wie `get`
    fn row(s: *const Simplex, x: D, y: D) @Vector(8, f32) {
        const s3 = @sqrt(3.0);
        const F2: D = @splat(0.5 * (s3 - 1.0));
        const G2: D = @splat((3.0 - s3) / 6.0);
        const one: D = @splat(1);
        const k = (x + y) * F2;
        const fi = @floor(x + k);
        const fj = @floor(y + k);
        const i: I8 = @intFromFloat(fi);
        const j: I8 = @intFromFloat(fj);
        const t = (fi + fj) * G2;
        const x0 = x - (fi - t);
        const y0 = y - (fj - t);
        const m = x0 > y0;
        const a = @select(f64, m, one, @as(D, @splat(0)));
        const x1 = x0 - a + G2;
        const y1 = y0 - (one - a) + G2;
        const G3 = @as(D, @splat(2.0 * ((3.0 - s3) / 6.0)));
        const x2 = x0 - one + G3;
        const y2 = y0 - one + G3;
        var gx: [3][8]f64 = undefined;
        var gy: [3][8]f64 = undefined;
        const ia: [8]i32 = i;
        const ja: [8]i32 = j;
        const aa: [8]bool = m;
        for (0..8) |n| {
            const q: i32 = @intFromBool(aa[n]);
            const g = [3]usize{ rest[s.p[@intCast((ia[n] + s.h(ja[n])) & 255)]], rest[s.p[@intCast((ia[n] + q + s.h(ja[n] + 1 - q)) & 255)]], rest[s.p[@intCast((ia[n] + 1 + s.h(ja[n] + 1)) & 255)]] };
            for (0..3) |e| {
                gx[e][n] = GX[g[e]];
                gy[e][n] = GY[g[e]];
            }
        }
        return @floatCast(@as(D, @splat(70.0)) * (corner(gx[0], gy[0], x0, y0) + corner(gx[1], gy[1], x1, y1) + corner(gx[2], gy[2], x2, y2)));
    }
    inline fn corner(gx: D, gy: D, x: D, y: D) D {
        const z: D = @splat(0);
        const t = @as(D, @splat(0.5)) - x * x - y * y;
        const q = t * t;
        return @select(f64, t < z, z, q * q * (gx * x + gy * y));
    }
    const GX = [12]f64{ 1, -1, 1, -1, 1, -1, 1, -1, 0, 0, 0, 0 };
    const GY = [12]f64{ 1, 1, -1, -1, 0, 0, 0, 0, 1, -1, 1, -1 };
    fn c(g: i32, x: f64, y: f64) f64 {
        const gx = [12]f64{ 1, -1, 1, -1, 1, -1, 1, -1, 0, 0, 0, 0 };
        const gy = [12]f64{ 1, 1, -1, -1, 0, 0, 0, 0, 1, -1, 1, -1 };
        var t = 0.5 - x * x - y * y;
        if (t < 0) return 0;
        t *= t;
        const q: usize = rest[@intCast(g)];
        return t * t * (gx[q] * x + gy[q] * y);
    }
};
const temp = blk: {
    var r = Legacy.init(1234);
    break :blk Simplex.init(&r);
};
const info = blk: {
    var r = Legacy.init(2345);
    break :blk Simplex.init(&r);
};
const cold = blk: {
    var r = Legacy.init(3456);
    break :blk [3]Simplex{ .init(&r), .init(&r), .init(&r) };
};
pub fn biomeInfo(x: f64, z: f64) f32 {
    return info.get(x, z);
}
/// Friert es hier (Temperatur unter 0,15)? Rechnet nur so viel Rauschen wie nötig
pub fn freezing(b: *const gr.Biome, x: i32, y: i32, z: i32, sea: i32) bool {
    const up = @as(f32, @floatFromInt(@max(0, y - sea - 17)));
    const a: f32 = if (up > 0) 8.01 else 0;
    // Höhe macht kälter, das Rauschen verschiebt sie um höchstens acht Blöcke
    const lo = (up + a) * 0.05 / 40.0;
    const hi = (up - a) * 0.05 / 40.0;
    const least = b.temp;
    const most = if (b.frozen) @max(b.temp, 0.2) else b.temp;
    if (most - hi < 0.1499) return true;
    if (@min(least, most) - lo > 0.1501) return false;
    if (b.frozen and up == 0 and b.temp < 0.15) {
        const fx: f64 = @floatFromInt(x);
        const fz: f64 = @floatFromInt(z);
        var v = 4.0 * cold[2].get(fx * 0.05 * 0.25, fz * 0.05 * 0.25);
        if (v > 4.301) return true;
        v += 2.0 * cold[1].get(fx * 0.05 * 0.5, fz * 0.05 * 0.5);
        if (v > 2.301) return true;
    }
    return temperature(b, x, y, z, sea) < 0.15;
}
/// Spalten x..x+15 mit Stand für `freezing`: wo ein „frozen“-Biom warm ist, und die Höhenverschiebung
pub fn warmRow(x: i32, z: i32) u16 {
    const D = Simplex.D;
    var o: u16 = 0;
    const fz: f64 = @floatFromInt(z);
    for (0..2) |h| {
        const fx = D{ 0, 1, 2, 3, 4, 5, 6, 7 } + @as(D, @splat(@floatFromInt(x + @as(i32, @intCast(h)) * 8)));
        const px = fx * @as(D, @splat(0.05));
        const pz = fz * 0.05;
        const F = @Vector(8, f32);
        var v: F = @splat(0);
        v += @as(F, @splat(0.14285715)) * cold[0].row(px, @splat(pz));
        v += @as(F, @splat(0.2857143)) * cold[1].row(px * @as(D, @splat(0.5)), @splat(pz * 0.5));
        v += @as(F, @splat(0.5714286)) * cold[2].row(px * @as(D, @splat(0.25)), @splat(pz * 0.25));
        const a: D = v * @as(F, @splat(7.0));
        var m: u8 = @bitCast(a + @as(D, info.row(fx * @as(D, @splat(0.2)), @splat(fz * 0.2))) < @as(D, @splat(0.3)));
        if (m != 0) m &= @bitCast(info.row(fx * @as(D, @splat(0.09)), @splat(fz * 0.09)) < @as(F, @splat(0.8)));
        o |= @as(u16, m) << @intCast(h * 8);
    }
    return o;
}
pub fn liftRow(x: i32, z: i32) [16]f32 {
    var o: [2]@Vector(8, f32) = undefined;
    for (&o, 0..) |*v, h| {
        const fx = @Vector(8, f32){ 0, 1, 2, 3, 4, 5, 6, 7 } + @as(@Vector(8, f32), @splat(@floatFromInt(x + @as(i32, @intCast(h)) * 8)));
        v.* = temp.row(fx / @as(@Vector(8, f32), @splat(8.0)), @splat(@as(f32, @floatFromInt(z)) / 8.0)) * @as(@Vector(8, f32), @splat(8.0));
    }
    return @bitCast(o);
}
pub fn temperature(b: *const gr.Biome, x: i32, y: i32, z: i32, sea: i32) f32 {
    var t = b.temp;
    const fx: f64 = @floatFromInt(x);
    const fz: f64 = @floatFromInt(z);
    if (b.frozen) {
        const px = fx * 0.05;
        const pz = fz * 0.05;
        var v: f32 = 0;
        v += 0.14285715 * cold[0].get(px, pz);
        v += 0.2857143 * cold[1].get(px * 0.5, pz * 0.5);
        v += 0.5714286 * cold[2].get(px * 0.25, pz * 0.25);
        if (@as(f64, v * 7.0) + @as(f64, info.get(fx * 0.2, fz * 0.2)) < 0.3) {
            if (info.get(fx * 0.09, fz * 0.09) < 0.8) t = 0.2;
        }
    }
    const lv = sea + 17;
    if (y > lv) {
        const v = temp.get(@as(f32, @floatFromInt(x)) / 8.0, @as(f32, @floatFromInt(z)) / 8.0) * 8.0;
        return t - (v + @as(f32, @floatFromInt(y)) - @as(f32, @floatFromInt(lv))) * 0.05 / 40.0;
    }
    return t;
}
