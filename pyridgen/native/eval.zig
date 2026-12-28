//! Wertet den Graphen für eine Kachel aus 4x4 Säulen (Abstand 4 Blöcke) aus, nur wo gebraucht
const std = @import("std");
const gr = @import("graph.zig");
const V = gr.V;
const I = gr.I;
const U = gr.U;
const D = @Vector(8, f64);
const D4 = gr.D4;
const YB = gr.YB;
const s = gr.s;
pub const BL = 16 * YB;
pub const M = u128;
pub const all: M = (1 << BL) - 1;

inline fn permf(t: V, i: I) V {
    return asm ("vpermps %[t], %[i], %[o]"
        : [o] "=x" (-> V),
        : [t] "x" (t),
          [i] "x" (i),
    );
}
inline fn permi(t: I, i: I) I {
    return asm ("vpermd %[t], %[i], %[o]"
        : [o] "=x" (-> I),
        : [t] "x" (t),
          [i] "x" (i),
    );
}
/// Lädt je Spur 4 Byte ab t[i]
inline fn gather(t: [*]const u8, i: I) I {
    var m: I = @splat(-1);
    var o: I = undefined;
    asm ("vpxor %[o], %[o], %[o]\n vpgatherdd %[m], (%[t],%[i]), %[o]"
        : [o] "=&x" (o),
          [m] "+&x" (m),
        : [t] "r" (t),
          [i] "x" (i),
        : .{ .memory = true });
    return o;
}
inline fn pick(t: [*]const u8, i: i32) i32 {
    return @bitCast(t[@intCast(i & 255)..][0..4].*);
}
inline fn i8x(x: i32) I {
    return @splat(x);
}
inline fn shl(v: I, comptime n: u5) I {
    return v << @splat(n);
}
inline fn shr(v: I, comptime n: u5) I {
    return @bitCast(@as(U, @bitCast(v)) >> @splat(n));
}
/// gy*r mit gy aus dem Code (Bit 2: null, Bit 7: negativ)
inline fn yterm(c: I, r: V) V {
    const zero = shl(c, 29) >> @splat(31);
    const sgn = shl(c, 24) & i8x(@bitCast(@as(u32, 0x80000000)));
    return @bitCast((~zero & @as(I, @bitCast(r))) ^ sgn);
}
/// gy als Zahl
inline fn gyOf(c: I) V {
    const one: I = @bitCast(s(1));
    const zero = shl(c, 29) >> @splat(31);
    return @bitCast((~zero & one) | (shl(c, 24) & i8x(@bitCast(@as(u32, 0x80000000))) & ~zero));
}
/// Verschmolzen gerechnet: letzte Stelle anders als Java, dafür schneller
pub const fused = !@import("std").mem.eql(u8, @tagName(@import("builtin").mode), "ReleaseSafe");
inline fn lerp(a: V, x: V, y: V) V {
    if (fused) return @mulAdd(V, a, y - x, x);
    return x + a * (y - x);
}
const Ax = struct { f: [4]i32, r: [4]f32, a: [4]f32 };
inline fn axis(c: D4, scale: f64, off: f64) Ax {
    const x = c * @as(D4, @splat(scale));
    const w = x - @floor(x * @as(D4, @splat(0x1p-25)) + @as(D4, @splat(0.5))) * @as(D4, @splat(0x1p25)) + @as(D4, @splat(off));
    const fl = @floor(w);
    const r: @Vector(4, f32) = @floatCast(w - fl);
    const k6: @Vector(4, f32) = @splat(6);
    const k15: @Vector(4, f32) = @splat(15);
    const k10: @Vector(4, f32) = @splat(10);
    return .{ .f = @as(@Vector(4, i32), @intFromFloat(fl)), .r = r, .a = r * r * r * (r * (r * k6 - k15) + k10) };
}

pub const State = struct {
    g: *const gr.Graph,
    buf: [][BL]V,
    valid: []M,
    flat: [][2]V,
    fv: []bool,
    lob: [][BL]V, // Schranken gemischter Knoten
    hib: [][BL]V,
    bv: []M,
    time: u32 = 1, // Beginn des laufenden Auftrags, siehe Area
    bx: i32 = 0,
    bz: i32 = 0,
    al: std.mem.Allocator,
    skyNode: u16 = 0xffff,
    skyPlan: std.ArrayList(Ins) = .empty,
    skyBuf: [][BL][2]V = &.{},
    step: i32 = 4, // Abstand der Säulen in Blöcken; anders nur in der Fernsicht
    coarse: f32 = 0, // Fernsicht: Oktaven unter diesem Anteil der Schranke fallen weg

    pub fn init(al: std.mem.Allocator, g: *const gr.Graph) !State {
        const n = g.nodes.items.len;
        return .{ .al = al, .g = g, .buf = try al.alloc([BL]V, n), .valid = try al.alloc(M, n), .flat = try al.alloc([2]V, n), .fv = try al.alloc(bool, n), .lob = try al.alloc([BL]V, n), .hib = try al.alloc([BL]V, n), .bv = try al.alloc(M, n) };
    }
    pub fn start(st: *State, bx: i32, bz: i32) void {
        st.bx = bx;
        st.bz = bz;
        @memset(st.valid, 0);
        @memset(st.bv, 0);
        @memset(st.fv, false);
    }
    pub fn evalFlat(st: *State, n: u16) [2]V {
        if (st.fv[n]) return st.flat[n];
        const nd = &st.g.nodes.items[n];
        var r: [2]V = undefined;
        switch (nd.op) {
            .konst => r = .{ s(nd.f[0]), s(nd.f[0]) },
            .noise, .noise_xz, .shift_b => r = st.noiseFlat(nd),
            .spline => for (&r, 0..) |*o, h| {
                o.* = st.spline(nd.use, h);
            },
            .mul => {
                const a = st.evalFlat(nd.a);
                // 0 * Rauschen: das Rauschen wird nicht gebraucht
                if (@reduce(.And, a[0] == s(0)) and @reduce(.And, a[1] == s(0))) r = a else {
                    const b = st.evalFlat(nd.b);
                    r = .{ a[0] * b[0], a[1] * b[1] };
                }
            },
            .add => {
                const a = st.evalFlat(nd.a);
                const b = st.evalFlat(nd.b);
                r = .{ a[0] + b[0], a[1] + b[1] };
            },
            .find => {
                const up = st.evalFlat(nd.b);
                for (&r, 0..) |*o, h| o.* = st.find(nd, up[h], st.cols(h));
            },
            .sub, .div, .min, .max, .lerp, .lerp_cf, .range => for (&r, 0..) |*o, h| {
                o.* = st.point(n, st.cols(h), true);
            },
            .interp => r = .{ s(std.math.nan(f32)), s(std.math.nan(f32)) }, // nur auf Blockebene
            else => {
                const a = st.evalFlat(nd.a);
                r = .{ un(nd, a[0]), un(nd, a[1]) };
            },
        }
        st.flat[n] = r;
        st.fv[n] = true;
        return r;
    }
    fn spline(st: *State, id: u16, h: usize) V {
        return st.splineAt(id, st.cols(h));
    }
    fn splineAt(st: *State, id: u16, p: Pts) V {
        const sp = &st.g.splines.items[id];
        if (sp.loc.len == 0) return s(sp.c);
        const x = st.point(sp.coord, p, false);
        // Anzahl der Stellen <= x
        var n = i8x(0);
        for (sp.loc) |l| n -= @select(i32, x < s(l), i8x(0), i8x(-1));
        var out = s(0);
        const last = sp.loc.len;
        var prev: V = undefined;
        var have: usize = 99;
        for (0..last + 1) |k| {
            const m = n == i8x(@intCast(k));
            if (!@reduce(.Or, m)) continue;
            var r: V = undefined;
            if (k == 0 or k == last) {
                const e = if (k == 0) 0 else last - 1;
                r = if (have == e) prev else st.splineAt(sp.kid[e], p);
                if (sp.der[e] != 0) r = r + s(sp.der[e]) * (x - s(sp.loc[e]));
            } else {
                const y1 = if (have == k - 1) prev else st.splineAt(sp.kid[k - 1], p);
                const y2 = st.splineAt(sp.kid[k], p);
                prev = y2;
                have = k;
                const x1 = sp.loc[k - 1];
                const dx = sp.loc[k] - x1;
                const t = (x - s(x1)) / s(dx);
                const a = s(sp.der[k - 1] * dx) - (y2 - y1);
                const b = s(-sp.der[k] * dx) + (y2 - y1);
                r = lerp(t, y1, y2) + t * (s(1) - t) * lerp(t, a, b);
            }
            out = @select(f32, m, r, out);
        }
        return out;
    }
    pub const Pts = struct { x: D, y: D = @splat(0), z: D, h: ?usize = null };
    /// Acht Säulen der Kachel
    pub fn cols(st: *const State, h: usize) Pts {
        const k: D = @splat(@floatFromInt(st.step));
        return .{ .x = D{ 0, 1, 2, 3, 0, 1, 2, 3 } * k + @as(D, @splat(@floatFromInt(st.bx))), .z = D{ 0, 0, 0, 0, 1, 1, 1, 1 } * k + @as(D, @splat(@floatFromInt(st.bz + @as(i32, @intCast(h)) * 2 * st.step))), .h = h };
    }
    fn find(st: *State, nd: *const gr.Node, up: V, p0: Pts) V {
        var p = p0;
        const cell: f32 = @floatFromInt(nd.i[1]);
        const low: f32 = @floatFromInt(nd.i[0]);
        const top = @floor(up / s(cell)) * s(cell);
        var y = @reduce(.Max, top);
        var res = s(low);
        var open = top > s(low);
        while (y >= low and @reduce(.Or, open)) : (y -= cell) {
            p.y = @splat(y);
            const hit = st.point(nd.a, p, false) > s(0);
            const act = @select(bool, top >= s(y), hit, @as(@Vector(8, bool), @splat(false)));
            const now = @select(bool, open, act, @as(@Vector(8, bool), @splat(false)));
            res = @select(f32, now, s(y), res);
            open = @select(bool, now, @as(@Vector(8, bool), @splat(false)), open);
        }
        return res;
    }
    /// Wert an acht beliebigen Punkten
    pub fn point(st: *State, n: u16, p: Pts, top: bool) V {
        const nd = &st.g.nodes.items[n];
        if (nd.op == .konst) return s(nd.f[0]);
        if (nd.flat and p.h != null and !top) return st.evalFlat(n)[p.h.?];
        switch (nd.op) {
            .grad => {
                const y: I = @intFromFloat(p.y);
                const c = @min(@max(y, i8x(nd.i[0])), i8x(nd.i[1])) - i8x(nd.i[2]);
                return s(nd.f[0]) + @as(V, @floatFromInt(c)) * s(nd.f[1]);
            },
            .noise, .noise_xz, .shift_b => {
                const u = &st.g.uses.items[nd.use];
                const k: D = @splat(u.xz);
                var q: [3]D = .{ p.x * k, p.y * @as(D, @splat(u.ys)), p.z * k };
                if (nd.op == .noise_xz) {
                    q[0] += @as(D, @floatCast(st.point(u.sx, p, false)));
                    q[2] += @as(D, @floatCast(st.point(u.sz, p, false)));
                }
                if (nd.op == .shift_b) q = .{ p.z * k, p.x * k, @splat(0) };
                return sumNoise(u, q[0], q[1], q[2]);
            },
            .spline => return st.splineAt(nd.use, p),
            .find => return st.find(nd, st.point(nd.b, p, false), p),
            .select => {
                const a = st.point(nd.a, p, false);
                var o = st.point(nd.kids[0], p, false);
                for (nd.th, nd.kids[1..]) |t, k| {
                    const m = a >= s(t);
                    if (@reduce(.Or, m)) o = @select(f32, m, st.point(k, p, false), o);
                }
                return o;
            },
            .add, .sub, .mul, .div, .min, .max => {
                const a = st.point(nd.a, p, false);
                const b = st.point(nd.b, p, false);
                return two(nd.op, a, b);
            },
            .lerp, .lerp_cf => {
                const a = st.point(nd.a, p, false);
                const x = if (nd.op == .lerp_cf) s(nd.f[0]) else st.point(nd.b, p, false);
                const y = st.point(nd.c, p, false);
                return @select(f32, a == s(0), x, @select(f32, a == s(1), y, lerp(a, x, y)));
            },
            .range => {
                const a = st.point(nd.a, p, false);
                const in = inRange(a, nd);
                if (@reduce(.And, in)) return st.point(nd.b, p, false);
                const c = st.point(nd.c, p, false);
                if (!@reduce(.Or, in)) return c;
                return @select(f32, in, st.point(nd.b, p, false), c);
            },
            .interp => return s(std.math.nan(f32)),
            .island => {
                const x: [8]i32 = @as(I, @intFromFloat(p.x));
                const z: [8]i32 = @as(I, @intFromFloat(p.z));
                var o: [8]f32 = undefined;
                for (&o, x, z) |*v, a, b| v.* = @import("ende.zig").island(st.g.simplex.?, a, b);
                return o;
            },
            .dist => {
                const x = s(@floatFromInt(nd.i[0])) - @as(V, @floatCast(p.x));
                const z = s(@floatFromInt(nd.i[2])) - @as(V, @floatCast(p.z));
                const y = s(@floatFromInt(nd.i[1]));
                return @sqrt(x * x + y * y + z * z);
            },
            else => return un(nd, st.point(nd.a, p, false)),
            .konst => unreachable,
        }
    }
    /// Schranken eines gemischten Knotens für die Blöcke `want`
    fn bnd(st: *State, n: u16, want: M) void {
        const nd = &st.g.nodes.items[n];
        if (nd.flat) {
            _ = st.evalFlat(n);
            return;
        }
        if (nd.cheap) return st.eval(n, want);
        if (!nd.mixed) return;
        const need = want & ~st.bv[n] & ~st.valid[n];
        if (need == 0) return;
        st.bv[n] |= need;
        const lo = &st.lob[n];
        const hi = &st.hib[n];
        const tw = nd.op == .add or nd.op == .sub or nd.op == .mul or nd.op == .div or nd.op == .min or nd.op == .max;
        if (nd.op == .select) {
            var it = need;
            while (next(&it)) |i| {
                lo[i] = s(nd.lo);
                hi[i] = s(nd.hi);
            }
            return;
        }
        st.bnd(nd.a, need);
        if (tw or nd.op == .lerp or nd.op == .range) st.bnd(nd.b, need);
        if (nd.op == .lerp or nd.op == .lerp_cf or nd.op == .range) st.bnd(nd.c, need);
        var it = need;
        while (next(&it)) |i| {
            const a = st.lohi(nd.a, i);
            const b = if (tw or nd.op == .lerp or nd.op == .range) st.lohi(nd.b, i) else a;
            const c = if (nd.op == .lerp or nd.op == .lerp_cf or nd.op == .range) st.lohi(nd.c, i) else a;
            const r = vbounds(nd, a, b, c);
            lo[i] = r[0];
            hi[i] = r[1];
        }
    }
    pub inline fn lohi(st: *State, n: u16, i: usize) [2]V {
        const nd = &st.g.nodes.items[n];
        if (nd.flat or st.valid[n] >> @intCast(i) & 1 != 0) {
            const v = st.get(n, i);
            return .{ v, v };
        }
        if (st.bv[n] >> @intCast(i) & 1 != 0) return .{ st.lob[n][i], st.hib[n][i] };
        return .{ s(nd.lo), s(nd.hi) };
    }
    const Ins = struct { nd: *const gr.Node, n: u16, kind: enum { flat, grad, exact, mixed, fixed }, a: u8 = 0, b: u8 = 0, c: u8 = 0 };
    fn plan(st: *State, l: *std.ArrayList(Ins), n: u16) !u8 {
        for (l.items, 0..) |e, i| if (e.n == n) return @intCast(i);
        const nd = &st.g.nodes.items[n];
        var e = Ins{ .nd = nd, .n = n, .kind = .mixed };
        if (nd.flat) e.kind = .flat else if (nd.op == .grad) e.kind = .grad else if ((!nd.cheap and !nd.mixed) or nd.op == .select) e.kind = .fixed else {
            if (nd.cheap) e.kind = .exact;
            e.a = try st.plan(l, nd.a);
            e.b = e.a;
            e.c = e.a;
            switch (nd.op) {
                .add, .sub, .mul, .div, .min, .max => e.b = try st.plan(l, nd.b),
                .lerp, .range => {
                    e.b = try st.plan(l, nd.b);
                    e.c = try st.plan(l, nd.c);
                },
                .lerp_cf => e.c = try st.plan(l, nd.c),
                else => {},
            }
        }
        try l.append(st.al, e);
        return @intCast(l.items.len - 1);
    }
    /// Sicher negative Stufen aller Säulen: erst je 64er-Abschnitt, genau nur dicht unter dem leeren Himmel
    pub fn heaven(st: *State, n: u16, columns: u16, out: *[16]u64) void {
        if (st.skyNode != n) _ = st.sky(n, 0, out);
        const B = st.skyBuf;
        for (st.skyPlan.items, B) |*e, *o| {
            const nd = e.nd;
            const x = &B[e.a];
            const y = &B[e.b];
            const z = &B[e.c];
            switch (e.kind) {
                .flat => {
                    const f: [16]f32 = @bitCast(st.evalFlat(e.n));
                    for (o[0..16], f) |*q, v| q.* = .{ s(v), s(v) };
                },
                .grad => {
                    var l: [2][8]f32 = undefined;
                    for (0..8) |b| {
                        const v: [8]f32 = nd.y[@min(b, YB - 1)];
                        l[0][b] = @min(v[0], v[7]);
                        l[1][b] = @max(v[0], v[7]);
                    }
                    for (o[0..16]) |*q| q.* = .{ l[0], l[1] };
                },
                .fixed => for (o[0..16]) |*q| {
                    q.* = .{ s(nd.lo), s(nd.hi) };
                },
                .exact, .mixed => switch (nd.op) {
                    inline else => |op| for (o[0..16], x[0..16], y[0..16], z[0..16]) |*q, a, b, c| {
                        q.* = vb(op, nd, a, b, c);
                    },
                },
            }
        }
        var want: M = 0;
        for (B[B.len - 1][0..16], 0..) |v, c| if (columns >> @intCast(c) & 1 != 0) {
            const m: u8 = @bitCast(v[1] < s(0));
            var b: usize = YB;
            while (b > 0 and m >> @intCast(b - 1) & 1 != 0) b -= 1;
            // Abschnitte ab b sind leer, die zwei darunter genau ansehen
            out[c] = if (b == YB) 0 else ~@as(u64, 0) << @intCast(b * 8);
            const low = b -| 3;
            want |= ((@as(M, 1) << @intCast(b - low)) - 1) << @intCast(c * YB + low);
        };
        st.sky(n, want, out);
    }
    /// Wie `negative`, aber Knoten für Knoten über alle Blöcke von `want`
    pub fn sky(st: *State, n: u16, want: M, out: *[16]u64) void {
        if (st.skyNode != n) {
            st.skyNode = n;
            st.skyPlan.clearRetainingCapacity();
            _ = st.plan(&st.skyPlan, n) catch @panic("Speicher");
            st.skyBuf = st.al.alloc([BL][2]V, st.skyPlan.items.len) catch @panic("Speicher");
        }
        if (want == 0) return;
        var idx: [BL]u8 = undefined;
        var cnt: usize = 0;
        var it = want;
        while (next(&it)) |i| {
            idx[cnt] = @intCast(i);
            cnt += 1;
        }
        const B = st.skyBuf;
        for (st.skyPlan.items, B) |*e, *o| {
            const nd = e.nd;
            const x = &B[e.a];
            const y = &B[e.b];
            const z = &B[e.c];
            switch (e.kind) {
                .flat => {
                    const f: [16]f32 = @bitCast(st.evalFlat(e.n));
                    for (o[0..cnt], idx[0..cnt]) |*q, i| q.* = .{ s(f[i / YB]), s(f[i / YB]) };
                },
                .grad => for (o[0..cnt], idx[0..cnt]) |*q, i| {
                    q.* = .{ nd.y[i % YB], nd.y[i % YB] };
                },
                .fixed => for (o[0..cnt]) |*q| {
                    q.* = .{ s(nd.lo), s(nd.hi) };
                },
                .exact => switch (nd.op) {
                    inline .add, .sub, .mul, .div, .min, .max => |op| for (o[0..cnt], x[0..cnt], y[0..cnt]) |*q, u, v| {
                        const r = two(op, u[0], v[0]);
                        q.* = .{ r, r };
                    },
                    .lerp, .lerp_cf, .range => for (o[0..cnt], x[0..cnt], y[0..cnt], z[0..cnt]) |*q, a, b, c| {
                        const r = switch (nd.op) {
                            .range => @select(f32, inRange(a[0], nd), b[0], c[0]),
                            else => blk: {
                                const p = if (nd.op == .lerp) b[0] else s(nd.f[0]);
                                break :blk @select(f32, a[0] == s(0), p, @select(f32, a[0] == s(1), c[0], lerp(a[0], p, c[0])));
                            },
                        };
                        q.* = .{ r, r };
                    },
                    inline .abs, .square, .cube, .leaky, .squeeze, .clamp, .cadd, .cmul, .cmin, .cmax, .neg, .csub, .cdiv => |op| for (o[0..cnt], x[0..cnt]) |*q, u| {
                        const r = un1(op, nd, u[0]);
                        q.* = .{ r, r };
                    },
                    else => unreachable,
                },
                .mixed => switch (nd.op) {
                    inline else => |op| for (o[0..cnt], x[0..cnt], y[0..cnt], z[0..cnt]) |*q, a, b, c| {
                        q.* = vb(op, nd, a, b, c);
                    },
                },
            }
        }
        for (B[B.len - 1][0..cnt], idx[0..cnt]) |v, i| {
            const m: u8 = @bitCast(v[1] < s(0));
            out[i / YB] |= @as(u64, m) << @intCast(i % YB * 8);
        }
    }
    /// Stufen, an denen der Knoten sicher negativ ist (Bit je Spur eines Blocks)
    pub fn negative(st: *State, n: u16, want: M, out: *[16]u64) void {
        st.bnd(n, want);
        var it = want;
        while (next(&it)) |i| {
            const m: u8 = @bitCast(st.lohi(n, i)[1] < s(0));
            out[i / YB] |= @as(u64, m) << @intCast(i % YB * 8);
        }
    }
    fn noiseFlat(st: *State, nd: *const gr.Node) [2]V {
        const u = &st.g.uses.items[nd.use];
        const xi = st.cols(0).x;
        var out: [2]V = undefined;
        var sx: [2]V = undefined;
        var sz: [2]V = undefined;
        if (nd.op == .noise_xz) {
            sx = st.evalFlat(u.sx);
            sz = st.evalFlat(u.sz);
        }
        for (0..2) |h| {
            const zi = st.cols(h).z;
            var sum = s(0);
            for (u.oct) |*o| {
                const f: D = @splat(o.freq);
                const sc: D = @splat(o.scale);
                const xz: D = @splat(u.xz);
                var X: D = undefined;
                var Y: D = undefined;
                var Z: D = undefined;
                switch (nd.op) {
                    .noise_xz => {
                        X = (xi * xz + @as(D, @floatCast(sx[h]))) * f;
                        Y = @splat(0);
                        Z = (zi * xz + @as(D, @floatCast(sz[h]))) * f;
                    },
                    .shift_b => {
                        X = zi * sc;
                        Y = xi * sc;
                        Z = @splat(0);
                    },
                    else => {
                        X = xi * sc;
                        Y = @splat(0);
                        Z = zi * sc;
                    },
                }
                sum += s(o.amp) * noisePoints(o, X, Y, Z);
            }
            out[h] = sum;
        }
        return out;
    }
    pub inline fn get(st: *State, n: u16, i: usize) V {
        const nd = &st.g.nodes.items[n];
        if (nd.flat) {
            const c = i / YB;
            return s(@as(*const [16]f32, @ptrCast(&st.flat[n]))[c]);
        }
        return st.buf[n][i];
    }
    /// Sorgt dafür, dass die Blöcke aus `want` gefüllt sind
    pub fn eval(st: *State, n: u16, want: M) void {
        const nd = &st.g.nodes.items[n];
        if (nd.flat) {
            _ = st.evalFlat(n);
            return;
        }
        const need = want & ~st.valid[n];
        if (need == 0) return;
        st.valid[n] |= need;
        const o = &st.buf[n];
        var it = need;
        switch (nd.op) {
            .grad => while (next(&it)) |i| {
                o[i] = nd.y[i % YB];
            },
            .noise => st.noise3(&st.g.uses.items[nd.use], o, need),
            .add, .sub, .div => {
                st.eval(nd.a, need);
                st.eval(nd.b, need);
                while (next(&it)) |i| o[i] = two(nd.op, st.get(nd.a, i), st.get(nd.b, i));
            },
            .mul => {
                st.eval(nd.a, need);
                var rest: M = 0;
                while (next(&it)) |i| {
                    if (@reduce(.And, st.get(nd.a, i) == s(0))) o[i] = s(0) else rest |= bit(i);
                }
                st.eval(nd.b, rest);
                while (next(&rest)) |i| o[i] = st.get(nd.a, i) * st.get(nd.b, i);
            },
            .min, .max => {
                // nach Schranken: vielleicht zählt nur eine Seite
                var ma = need;
                var mb: M = 0;
                if (st.g.nodes.items[nd.a].mixed or st.g.nodes.items[nd.b].mixed) {
                    st.bnd(nd.a, need);
                    st.bnd(nd.b, need);
                    var q = need;
                    while (next(&q)) |i| {
                        const a = st.lohi(nd.a, i);
                        const b = st.lohi(nd.b, i);
                        if (@reduce(.And, if (nd.op == .min) b[1] < a[0] else b[0] > a[1])) {
                            ma &= ~bit(i);
                            mb |= bit(i);
                        }
                    }
                }
                st.eval(nd.a, ma);
                const lim = s(nd.f[0]);
                var q = ma;
                while (next(&q)) |i| {
                    const a = st.get(nd.a, i);
                    const b = st.lohi(nd.b, i);
                    o[i] = a;
                    if (!@reduce(.And, if (nd.op == .min) @select(bool, a <= lim, @as(@Vector(8, bool), @splat(true)), a <= b[0]) else @select(bool, a >= lim, @as(@Vector(8, bool), @splat(true)), a >= b[1]))) mb |= bit(i);
                }
                st.eval(nd.b, mb);
                while (next(&mb)) |i| {
                    const b = st.get(nd.b, i);
                    if (ma & bit(i) == 0) o[i] = b else o[i] = two(nd.op, o[i], b);
                }
            },
            .clamp => {
                var rest = need;
                if (nd.mixed) {
                    st.bnd(n, need);
                    // bnd hat auch entschieden, wo der Wert feststeht
                    rest = 0;
                    while (next(&it)) |i| {
                        const b = [2]V{ st.lob[n][i], st.hib[n][i] };
                        if (@reduce(.And, b[0] == b[1])) o[i] = b[0] else rest |= bit(i);
                    }
                }
                st.eval(nd.a, rest);
                while (next(&rest)) |i| o[i] = un(nd, st.get(nd.a, i));
            },
            .lerp => {
                st.eval(nd.a, need);
                var m1: M = 0;
                var m2: M = 0;
                while (next(&it)) |i| {
                    const a = st.get(nd.a, i);
                    if (!@reduce(.And, a == s(1))) m1 |= bit(i);
                    if (!@reduce(.And, a == s(0))) m2 |= bit(i);
                }
                st.eval(nd.b, m1);
                st.eval(nd.c, m2);
                it = need;
                while (next(&it)) |i| {
                    const a = st.get(nd.a, i);
                    if (m1 & bit(i) == 0) {
                        o[i] = st.get(nd.c, i);
                    } else if (m2 & bit(i) == 0) {
                        o[i] = st.get(nd.b, i);
                    } else {
                        const x = st.get(nd.b, i);
                        const y = st.get(nd.c, i);
                        o[i] = @select(f32, a == s(0), x, @select(f32, a == s(1), y, lerp(a, x, y)));
                    }
                }
            },
            .lerp_cf => {
                st.eval(nd.a, need);
                var m2: M = 0;
                while (next(&it)) |i| {
                    if (!@reduce(.And, st.get(nd.a, i) == s(0))) m2 |= bit(i) else o[i] = s(nd.f[0]);
                }
                st.eval(nd.c, m2);
                while (next(&m2)) |i| {
                    const a = st.get(nd.a, i);
                    const y = st.get(nd.c, i);
                    o[i] = @select(f32, a == s(0), s(nd.f[0]), @select(f32, a == s(1), y, lerp(a, s(nd.f[0]), y)));
                }
            },
            .range => {
                var m1: M = 0;
                var m2: M = 0;
                var open = need;
                if (st.g.nodes.items[nd.a].mixed) {
                    st.bnd(nd.a, need);
                    open = 0;
                    while (next(&it)) |i| {
                        const a = st.lohi(nd.a, i);
                        if (@reduce(.And, a[0] >= s(nd.f[0])) and @reduce(.And, a[1] < s(nd.f[1]))) m1 |= bit(i) //
                        else if (@reduce(.And, a[1] < s(nd.f[0])) or @reduce(.And, a[0] >= s(nd.f[1]))) m2 |= bit(i) //
                        else open |= bit(i);
                    }
                }
                st.eval(nd.a, open);
                while (next(&open)) |i| {
                    const in = inRange(st.get(nd.a, i), nd);
                    if (@reduce(.Or, in)) m1 |= bit(i);
                    if (!@reduce(.And, in)) m2 |= bit(i);
                }
                st.eval(nd.b, m1);
                st.eval(nd.c, m2);
                it = need;
                while (next(&it)) |i| {
                    const b = bit(i);
                    o[i] = if (m2 & b == 0) st.get(nd.b, i) else if (m1 & b == 0) st.get(nd.c, i) else @select(f32, inRange(st.get(nd.a, i), nd), st.get(nd.b, i), st.get(nd.c, i));
                }
            },
            .select => {
                st.eval(nd.a, need);
                var ms: [8]M = @splat(0);
                while (next(&it)) |i| {
                    const a = st.get(nd.a, i);
                    // erstes k mit a < Schwelle
                    const lo = @reduce(.Min, a);
                    const hi = @reduce(.Max, a);
                    for (0..nd.kids.len) |k| {
                        if (k > 0 and !(hi >= nd.th[k - 1])) continue;
                        if (k < nd.th.len and !(lo < nd.th[k])) continue;
                        ms[k] |= bit(i);
                    }
                }
                for (nd.kids, 0..) |kid, k| {
                    st.eval(kid, ms[k]);
                    var m = ms[k];
                    while (next(&m)) |i| {
                        const v = st.get(kid, i);
                        if (k == 0) o[i] = v else {
                            // Stufen aufsteigend: höhere überschreiben ab ihrer Schwelle
                            o[i] = @select(f32, st.get(nd.a, i) >= s(nd.th[k - 1]), v, o[i]);
                        }
                    }
                }
            },
            .interp => @panic("Interpolation in der Zellebene"),
            else => {
                st.eval(nd.a, need);
                while (next(&it)) |i| o[i] = un(nd, st.get(nd.a, i));
            },
        }
    }

    fn noise3(st: *State, u: *const gr.Use, out: *[BL]V, need: M) void {
        var it = need;
        var ymask: u8 = 0;
        var cm: [16]u8 = undefined;
        for (0..16) |c| {
            cm[c] = @truncate((need >> @intCast(c * YB)) & 127);
            ymask |= cm[c];
        }
        while (next(&it)) |i| out[i] = s(0);
        const b0: usize = @ctz(ymask);
        const b1: usize = 7 - @as(usize, @clz(ymask));
        const k = D4{ 0, 1, 2, 3 } * @as(D4, @splat(@floatFromInt(st.step)));
        const X = k + @as(D4, @splat(@floatFromInt(st.bx)));
        const Z = k + @as(D4, @splat(@floatFromInt(st.bz)));
        const least = st.coarse * u.bound;
        for (u.oct) |*o| {
            if (@abs(o.amp) < least) continue;
            const ax = axis(X, o.scale, o.off[0]);
            const az = axis(Z, o.scale, o.off[2]);
            if (o.low) noiseLow(o, &ax, &az, out, &cm, b0, b1) else noiseHigh(o, &ax, &az, out, &cm);
        }
    }
};

inline fn bit(i: usize) M {
    return @as(M, 1) << @intCast(i);
}
pub inline fn next(m: *M) ?usize {
    if (m.* == 0) return null;
    const i = @ctz(m.*);
    m.* &= m.* - 1;
    return i;
}
pub inline fn inRange(a: V, nd: *const gr.Node) @Vector(8, bool) {
    return @select(bool, a >= s(nd.f[0]), a < s(nd.f[1]), @as(@Vector(8, bool), @splat(false)));
}
pub inline fn two(op: gr.Op, a: V, b: V) V {
    return switch (op) {
        .add => a + b,
        .sub => a - b,
        .mul => a * b,
        .div => a / b,
        .min => @select(f32, b < a, b, a),
        .max => @select(f32, b > a, b, a),
        else => unreachable,
    };
}
pub fn vbounds(nd: *const gr.Node, a: [2]V, b: [2]V, c: [2]V) [2]V {
    switch (nd.op) {
        inline else => |op| return vb(op, nd, a, b, c),
    }
}
pub inline fn vb(comptime op: gr.Op, nd: *const gr.Node, a: [2]V, b: [2]V, c: [2]V) [2]V {
    const no = @as(@Vector(8, bool), @splat(false));
    return switch (op) {
        .add => pad(a[0] + b[0], a[1] + b[1]),
        .sub => pad(a[0] - b[1], a[1] - b[0]),
        .cadd => pad(a[0] + s(nd.f[0]), a[1] + s(nd.f[0])),
        .csub => pad(s(nd.f[0]) - a[1], s(nd.f[0]) - a[0]),
        .cmul => if (nd.f[0] >= 0) pad(a[0] * s(nd.f[0]), a[1] * s(nd.f[0])) else pad(a[1] * s(nd.f[0]), a[0] * s(nd.f[0])),
        .min => .{ @min(a[0], b[0]), @min(a[1], b[1]) },
        .max => .{ @max(a[0], b[0]), @max(a[1], b[1]) },
        .cmin, .cmax, .clamp => .{ un1(op, nd, a[0]), un1(op, nd, a[1]) },
        .cube, .squeeze => pad(un1(op, nd, a[0]), un1(op, nd, a[1])),
        .range => blk: {
            const in = @select(bool, a[0] >= s(nd.f[0]), a[1] < s(nd.f[1]), no);
            const out = @select(bool, a[1] < s(nd.f[0]), @as(@Vector(8, bool), @splat(true)), a[0] >= s(nd.f[1]));
            break :blk .{ @select(f32, in, b[0], @select(f32, out, c[0], @min(b[0], c[0]))), @select(f32, in, b[1], @select(f32, out, c[1], @max(b[1], c[1]))) };
        },
        .lerp, .lerp_cf => blk: {
            const x = if (op == .lerp_cf) [2]V{ s(nd.f[0]), s(nd.f[0]) } else b;
            const all0 = @select(bool, a[0] == s(0), a[1] == s(0), no);
            const all1 = @select(bool, a[0] == s(1), a[1] == s(1), no);
            const mid = pad(@min(x[0], c[0]), @max(x[1], c[1]));
            break :blk .{ @select(f32, all0, x[0], @select(f32, all1, c[0], mid[0])), @select(f32, all0, x[1], @select(f32, all1, c[1], mid[1])) };
        },
        else => .{ s(nd.lo), s(nd.hi) },
    };
}
inline fn pad(lo: V, hi: V) [2]V {
    return .{ lo - @abs(lo) * s(1e-5), hi + @abs(hi) * s(1e-5) };
}
pub fn sumNoise(u: *const gr.Use, x: D, y: D, z: D) V {
    var v = s(0);
    for (u.oct) |*o| {
        const f: D = @splat(o.freq);
        v += s(o.amp) * noisePoints(o, x * f, y * f, z * f);
    }
    return v;
}
pub inline fn un(nd: *const gr.Node, x: V) V {
    const f = nd.f;
    return switch (nd.op) {
        .cadd => x + s(f[0]),
        .cmul => x * s(f[0]),
        .cmin => @select(f32, x < s(f[0]), x, s(f[0])),
        .cmax => @select(f32, x > s(f[0]), x, s(f[0])),
        .abs => @abs(x),
        .neg => -x,
        .csub => s(f[0]) - x,
        .cdiv => s(f[0]) / x,
        .squeeze => blk: {
            const c = @select(f32, x < s(-1), s(-1), @select(f32, x < s(1), x, s(1)));
            break :blk c / s(2) - c * c * c / s(24);
        },
        .square => x * x,
        .cube => x * x * x,
        .leaky => @select(f32, x > s(0), x, x * s(f[0])),
        .clamp => @select(f32, x < s(f[0]), s(f[0]), @select(f32, x < s(f[1]), x, s(f[1]))),
        else => unreachable,
    };
}
pub inline fn un1(comptime op: gr.Op, nd: *const gr.Node, x: V) V {
    const f = nd.f;
    return switch (op) {
        .cadd => x + s(f[0]),
        .cmul => x * s(f[0]),
        .cmin => @select(f32, x < s(f[0]), x, s(f[0])),
        .cmax => @select(f32, x > s(f[0]), x, s(f[0])),
        .abs => @abs(x),
        .neg => -x,
        .csub => s(f[0]) - x,
        .cdiv => s(f[0]) / x,
        .squeeze => blk: {
            const c = @select(f32, x < s(-1), s(-1), @select(f32, x < s(1), x, s(1)));
            break :blk c / s(2) - c * c * c / s(24);
        },
        .square => x * x,
        .cube => x * x * x,
        .leaky => @select(f32, x > s(0), x, x * s(f[0])),
        .clamp => @select(f32, x < s(f[0]), s(f[0]), @select(f32, x < s(f[1]), x, s(f[1]))),
        else => unreachable,
    };
}
/// Allgemeiner Fall: acht beliebige Punkte
pub fn noisePoints(o: *const gr.Octave, x: D, y: D, z: D) V {
    const w = struct {
        inline fn f(c: D, off: f64) struct { I, V } {
            const v = c - @floor(c * @as(D, @splat(0x1p-25)) + @as(D, @splat(0.5))) * @as(D, @splat(0x1p25)) + @as(D, @splat(off));
            const fl = @floor(v);
            return .{ @intFromFloat(fl), @floatCast(v - fl) };
        }
    }.f;
    const fx, const rx = w(x, o.off[0]);
    const fy, const ry_ = w(y, o.off[1]);
    var ry = ry_;
    if (o.fudge != 0) {
        const v = y - @floor(y * @as(D, @splat(0x1p-25)) + @as(D, @splat(0.5))) * @as(D, @splat(0x1p25)) + @as(D, @splat(o.off[1]));
        const r = v - @floor(v);
        const lim = @select(f64, y >= @as(D, @splat(0)), @select(f64, y < r, y, r), r);
        ry = @floatCast(r - @floor(lim / @as(D, @splat(o.fudge)) + @as(D, @splat(@as(f32, 1.0E-7)))) * @as(D, @splat(o.fudge)));
    }
    const fz, const rz = w(z, o.off[2]);
    const m = i8x(255);
    // Große Wellen: alle acht Punkte liegen oft im selben Gitterfeld, dann genügt ein Zugriff für alle
    const far = (fx ^ i8x(fx[0])) | (fy ^ i8x(fy[0])) | (fz ^ i8x(fz[0]));
    const c00, const c01, const c10, const c11 = if (@reduce(.Or, far) == 0) one: {
        const px = pick(o.p, fx[0]);
        const h0 = pick(o.p, (px & 255) +% fy[0]);
        const h1 = pick(o.p, (px >> 8 & 255) +% fy[0]);
        break :one .{ i8x(pick(o.q, (h0 & 255) +% fz[0])), i8x(pick(o.q, (h0 >> 8 & 255) +% fz[0])), i8x(pick(o.q, (h1 & 255) +% fz[0])), i8x(pick(o.q, (h1 >> 8 & 255) +% fz[0])) };
    } else each: {
        const px = gather(o.p, fx & m);
        const h0 = gather(o.p, ((px & m) + fy) & m);
        const h1 = gather(o.p, ((shr(px, 8) & m) + fy) & m);
        break :each .{
            gather(o.q, ((h0 & m) + fz) & m),
            gather(o.q, ((shr(h0, 8) & m) + fz) & m),
            gather(o.q, ((h1 & m) + fz) & m),
            gather(o.q, ((shr(h1, 8) & m) + fz) & m),
        };
    };
    const d = struct {
        inline fn f(c: I, a: V, b: V, e: V) V {
            return permf(gr.GX, c) * a + permf(gr.GZ, c) * e + yterm(c, b);
        }
    }.f;
    const one = s(1);
    const ax = gr.smooth(rx);
    const ay = gr.smooth(ry_);
    const az = gr.smooth(rz);
    const lo = lerp(ay, lerp(ax, d(c00, rx, ry, rz), d(c10, rx - one, ry, rz)), lerp(ax, d(c01, rx, ry - one, rz), d(c11, rx - one, ry - one, rz)));
    const hi = lerp(ay, lerp(ax, d(shr(c00, 8), rx, ry, rz - one), d(shr(c10, 8), rx - one, ry, rz - one)), lerp(ax, d(shr(c01, 8), rx, ry - one, rz - one), d(shr(c11, 8), rx - one, ry - one, rz - one)));
    return lerp(az, lo, hi);
}
/// Rauschen einer Schicht aus 16x16 Punkten im Abstand k, Zeilen z
pub fn noiseGrid(u: *const gr.Use, bx: i32, y: i32, bz: i32, k: f64, out: *[16][16]f32) void {
    var sum: [16][2]V = @splat(.{ s(0), s(0) });
    const m = i8x(255);
    const one = s(1);
    const kk: D = @splat(k);
    for (u.oct) |*o| {
        const f: D = @splat(o.freq);
        const oy = gr.wrap(@as(f64, @floatFromInt(y)) * k * o.freq) + o.off[1];
        const fy: i32 = @intFromFloat(@floor(oy));
        const ry = s(@floatCast(oy - @floor(oy)));
        const ay = gr.smooth(ry);
        const ry1 = ry - one;
        var h0: [2]I = undefined;
        var h1: [2]I = undefined;
        var gx: [2][2]V = undefined;
        var axx: [2]V = undefined;
        for (0..2) |i| {
            const p = (D{ 0, 1, 2, 3, 4, 5, 6, 7 } + @as(D, @splat(@floatFromInt(bx + @as(i32, @intCast(i)) * 8)))) * kk * f;
            const v = p - @floor(p * @as(D, @splat(0x1p-25)) + @as(D, @splat(0.5))) * @as(D, @splat(0x1p25)) + @as(D, @splat(o.off[0]));
            const fl = @floor(v);
            const px = gather(o.p, @as(I, @intFromFloat(fl)) & m);
            h0[i] = gather(o.p, ((px & m) + i8x(fy)) & m);
            h1[i] = gather(o.p, ((shr(px, 8) & m) + i8x(fy)) & m);
            const rx: V = @floatCast(v - fl);
            gx[i] = .{ rx, rx - one };
            axx[i] = gr.smooth(rx);
        }
        var last: i32 = std.math.minInt(i32);
        var c: [2][8]I = undefined;
        var fx: [2][8]V = undefined; // Anteil aus x und y, hängt nicht von z ab
        var ez: [2][8]V = undefined;
        for (0..16) |zi| {
            const oz = gr.wrap(@as(f64, @floatFromInt(bz + @as(i32, @intCast(zi)))) * k * o.freq) + o.off[2];
            const fz: i32 = @intFromFloat(@floor(oz));
            const rz = s(@floatCast(oz - @floor(oz)));
            const az = gr.smooth(rz);
            if (fz != last) {
                last = fz;
                inline for (0..2) |i| {
                    const q = [4]I{ gather(o.q, ((h0[i] & m) + i8x(fz)) & m), gather(o.q, ((h1[i] & m) + i8x(fz)) & m), gather(o.q, ((shr(h0[i], 8) & m) + i8x(fz)) & m), gather(o.q, ((shr(h1[i], 8) & m) + i8x(fz)) & m) };
                    inline for (0..8) |j| {
                        c[i][j] = if (j < 4) q[j] else shr(q[j - 4], 8);
                        fx[i][j] = permf(gr.GX, c[i][j]) * gx[i][j & 1];
                        ez[i][j] = permf(gr.GZ, c[i][j]);
                    }
                }
            }
            const rz1 = rz - one;
            inline for (0..2) |i| {
                var d: [8]V = undefined;
                inline for (0..8) |j| d[j] = fx[i][j] + ez[i][j] * (if (j < 4) rz else rz1) + yterm(c[i][j], if (j & 2 == 0) ry else ry1);
                const lo = lerp(ay, lerp(axx[i], d[0], d[1]), lerp(axx[i], d[2], d[3]));
                const hi = lerp(ay, lerp(axx[i], d[4], d[5]), lerp(axx[i], d[6], d[7]));
                sum[zi][i] += s(o.amp) * lerp(az, lo, hi);
            }
        }
    }
    out.* = @bitCast(sum);
}
inline fn tables(rx: f32, rz: f32) [4]V {
    const x0 = gr.GX * s(rx);
    const x1 = gr.GX * s(rx - 1);
    const z0 = gr.GZ * s(rz);
    const z1 = gr.GZ * s(rz - 1);
    return .{ x0 + z0, x1 + z0, x0 + z1, x1 + z1 };
}
inline fn finish(o: *const gr.Octave, b: usize, axx: V, azz: V, d: [8]V) V {
    const ay = o.ay[b];
    const lo = lerp(ay, lerp(axx, d[0], d[1]), lerp(axx, d[2], d[3]));
    const hi = lerp(ay, lerp(axx, d[4], d[5]), lerp(axx, d[6], d[7]));
    return s(o.amp) * lerp(azz, lo, hi);
}
/// Viele Gitterstufen je Block: jede Spur holt ihre Gradienten selbst
fn noiseHigh(o: *const gr.Octave, ax: *const Ax, az: *const Ax, out: *[BL]V, cm: *const [16]u8) void {
    const m = i8x(255);
    for (0..4) |xi| {
        const p0 = i8x(o.p[@as(u8, @truncate(@as(u32, @bitCast(ax.f[xi]))))]);
        const p1 = i8x(o.p[@as(u8, @truncate(@as(u32, @bitCast(ax.f[xi] +% 1))))]);
        const axx = s(ax.a[xi]);
        const colm = cm[xi] | cm[4 + xi] | cm[8 + xi] | cm[12 + xi];
        var bm = colm;
        while (bm != 0) : (bm &= bm - 1) {
            const b = @ctz(bm);
            const h0 = gather(o.p, (p0 + o.fy[b]) & m);
            const h1 = gather(o.p, (p1 + o.fy[b]) & m);
            const r0 = o.ry[b];
            const r1 = r0 - s(1);
            for (0..4) |zi| {
                const c = zi * 4 + xi;
                if (cm[c] >> @intCast(b) & 1 == 0) continue;
                const fz = i8x(az.f[zi]);
                const t = tables(ax.r[xi], az.r[zi]);
                const c00 = gather(o.q, ((h0 & m) + fz) & m);
                const c01 = gather(o.q, ((shr(h0, 8) & m) + fz) & m);
                const c10 = gather(o.q, ((h1 & m) + fz) & m);
                const c11 = gather(o.q, ((shr(h1, 8) & m) + fz) & m);
                out[c * YB + b] += finish(o, b, axx, s(az.a[zi]), .{
                    permf(t[0], c00) + yterm(c00, r0),                 permf(t[1], c10) + yterm(c10, r0),
                    permf(t[0], c01) + yterm(c01, r1),                 permf(t[1], c11) + yterm(c11, r1),
                    permf(t[2], shr(c00, 8)) + yterm(shr(c00, 8), r0), permf(t[3], shr(c10, 8)) + yterm(shr(c10, 8), r0),
                    permf(t[2], shr(c01, 8)) + yterm(shr(c01, 8), r1), permf(t[3], shr(c11, 8)) + yterm(shr(c11, 8), r1),
                });
            }
        }
    }
}
/// Wenige Gitterstufen: Gradienten je Stufe einmal, Spuren holen sie per Permute
fn noiseLow(o: *const gr.Octave, ax: *const Ax, az: *const Ax, out: *[BL]V, cm: *const [16]u8, b0: usize, b1: usize) void {
    const m = i8x(255);
    const base = o.lb[b0];
    const lv: usize = @intCast(o.lb[b1] + o.idx[b1][7] - base + 2); // Zahl der Stufen
    const nv = (lv + 7) / 8;
    // Zwischenstand je (x-Gitter): Hash der Stufen
    var hx: [2][9]I = undefined;
    var lastx: i32 = std.math.minInt(i32);
    var cs: [4][9]I = undefined; // Code je Stufe für 00,10 / z,z+1
    var gy: [4][80]f32 align(32) = undefined;
    var gyr: [4]V = undefined;
    var lastz: i32 = 0;
    var fresh = false;
    var cv: [4][80]f32 align(32) = undefined;
    for (0..4) |xi| {
        const colm = cm[xi] | cm[4 + xi] | cm[8 + xi] | cm[12 + xi];
        if (colm == 0) continue;
        if (ax.f[xi] != lastx) {
            lastx = ax.f[xi];
            fresh = false;
            for (0..2) |k| {
                const p: usize = @intCast((@as(i32, o.p[@as(u8, @truncate(@as(u32, @bitCast(lastx +% @as(i32, @intCast(k))))))]) + base) & 255);
                for (0..nv) |j| hx[k][j] = @as(@Vector(8, u8), o.p[p + j * 8 ..][0..8].*);
            }
        }
        const axx = s(ax.a[xi]);
        for (0..4) |zi| {
            const c = zi * 4 + xi;
            if (cm[c] == 0) continue;
            if (!fresh or az.f[zi] != lastz) {
                fresh = true;
                lastz = az.f[zi];
                for (0..2) |k| for (0..nv) |j| {
                    const q = gather(o.q, (hx[k][j] + i8x(lastz)) & m);
                    cs[k][j] = q;
                    cs[k + 2][j] = shr(q, 8);
                    if (nv == 1) {
                        gyr[k] = gyOf(q);
                        gyr[k + 2] = gyOf(shr(q, 8));
                    } else {
                        gy[k][j * 8 ..][0..8].* = gyOf(q);
                        gy[k + 2][j * 8 ..][0..8].* = gyOf(shr(q, 8));
                    }
                };
            }
            const t = tables(ax.r[xi], az.r[zi]);
            const azz = s(az.a[zi]);
            var bm = cm[c];
            if (nv == 1) {
                const cr = [4]V{ permf(t[0], cs[0][0]), permf(t[1], cs[1][0]), permf(t[2], cs[2][0]), permf(t[3], cs[3][0]) };
                while (bm != 0) : (bm &= bm - 1) {
                    const b = @ctz(bm);
                    const j0 = o.idx[b] + i8x(o.lb[b] - base);
                    const j1 = j0 + i8x(1);
                    const r0 = o.ry[b];
                    const r1 = r0 - s(1);
                    var d: [8]V = undefined;
                    inline for (0..4) |k| {
                        const p = (k & 1) + (k & 2) * 2;
                        d[p] = permf(cr[k], j0) + permf(gyr[k], j0) * r0;
                        d[p + 2] = permf(cr[k], j1) + permf(gyr[k], j1) * r1;
                    }
                    out[c * YB + b] += finish(o, b, axx, azz, d);
                }
                continue;
            }
            for (0..4) |k| for (0..nv) |j| {
                cv[k][j * 8 ..][0..8].* = permf(t[k], cs[k][j]);
            };
            while (bm != 0) : (bm &= bm - 1) {
                const b = @ctz(bm);
                const l: usize = @intCast(o.lb[b] - base);
                const ix = o.idx[b];
                const r0 = o.ry[b];
                const r1 = r0 - s(1);
                var d: [8]V = undefined;
                if (ix[7] == 0) {
                    inline for (0..4) |k| {
                        const p = (k & 1) + (k & 2) * 2;
                        d[p] = s(cv[k][l]) + s(gy[k][l]) * r0;
                        d[p + 2] = s(cv[k][l + 1]) + s(gy[k][l + 1]) * r1;
                    }
                } else inline for (0..4) |k| {
                    const p = (k & 1) + (k & 2) * 2;
                    d[p] = permf(cv[k][l..][0..8].*, ix) + permf(gy[k][l..][0..8].*, ix) * r0;
                    d[p + 2] = permf(cv[k][l + 1 ..][0..8].*, ix) + permf(gy[k][l + 1 ..][0..8].*, ix) * r1;
                }
                out[c * YB + b] += finish(o, b, axx, azz, d);
            }
        }
    }
}
