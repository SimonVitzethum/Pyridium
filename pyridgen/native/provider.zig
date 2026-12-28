//! Zufallswerte aus den Daten: Zahlen, Kommazahlen, Höhen
const std = @import("std");
const gr = @import("graph.zig");
const J = std.json.Value;
pub fn num(v: J) f32 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => std.math.nan(f32),
    };
}
fn is(v: J, n: []const u8) bool {
    return std.mem.eql(u8, v.object.get("type").?.string, n);
}
pub const Float = struct {
    t: enum { konst, uniform, trapez, normal },
    a: f32 = 0,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 0,
    pub fn read(v: J) !Float {
        if (v != .object) return .{ .t = .konst, .a = num(v) };
        const o = v.object;
        if (is(v, "minecraft:constant")) return .{ .t = .konst, .a = num(o.get("value").?) };
        if (is(v, "minecraft:uniform")) return .{ .t = .uniform, .a = num(o.get("min_inclusive").?), .b = num(o.get("max_exclusive").?) };
        if (is(v, "minecraft:trapezoid")) return .{ .t = .trapez, .a = num(o.get("min").?), .b = num(o.get("max").?), .c = num(o.get("plateau").?) };
        if (is(v, "minecraft:clamped_normal")) return .{ .t = .normal, .a = num(o.get("mean").?), .b = num(o.get("deviation").?), .c = num(o.get("min").?), .d = num(o.get("max").?) };
        return error.Kommazahl;
    }
    pub fn get(q: *const Float, r: anytype) f32 {
        switch (q.t) {
            .konst => return q.a,
            .uniform => return r.float() * (q.b - q.a) + q.a,
            .trapez => {
                const n = q.b - q.a;
                const s = (n - q.c) / 2.0;
                const e = n - s;
                const x = r.float();
                return q.a + x * e + r.float() * s;
            },
            .normal => return std.math.clamp(q.a + @as(f32, @floatCast(gauss(r))) * q.b, q.c, q.d),
        }
    }
};
pub fn gauss(r: anytype) f64 {
    if (@hasDecl(@TypeOf(r.*), "gauss")) return r.gauss();
    while (true) {
        const a = 2.0 * r.double() - 1.0;
        const b = 2.0 * r.double() - 1.0;
        const s = a * a + b * b;
        if (s < 1 and s != 0) return a * @sqrt(-2.0 * @log(s) / s);
    }
}
pub const Int = struct {
    t: enum { konst, uniform, biased, very, normal, trapez, clamp, weights },
    a: i32 = 0,
    b: i32 = 0,
    m: f32 = 0,
    d: f32 = 0,
    kid: ?*const Int = null,
    list: []const Int = &.{},
    w: []const i32 = &.{},
    pub fn read(al: std.mem.Allocator, v: J) anyerror!Int {
        if (v == .integer) return .{ .t = .konst, .a = @intCast(v.integer) };
        const o = v.object;
        const n = struct {
            fn f(x: std.json.ObjectMap, k: []const u8) i32 {
                return @intCast((x.get(k) orelse J{ .integer = 0 }).integer);
            }
        }.f;
        if (is(v, "minecraft:constant")) return .{ .t = .konst, .a = n(o, "value") };
        const lo = n(o, "min_inclusive");
        const hi = n(o, "max_inclusive");
        if (is(v, "minecraft:uniform")) return .{ .t = .uniform, .a = lo, .b = hi };
        if (is(v, "minecraft:biased_to_bottom")) return .{ .t = .biased, .a = lo, .b = hi };
        if (is(v, "minecraft:very_biased_to_bottom")) return .{ .t = .very, .a = lo, .b = hi };
        if (is(v, "minecraft:clamped_normal")) return .{ .t = .normal, .a = lo, .b = hi, .m = num(o.get("mean").?), .d = num(o.get("deviation").?) };
        if (is(v, "minecraft:trapezoid")) return .{ .t = .trapez, .a = n(o, "min"), .b = n(o, "max"), .m = num(o.get("plateau") orelse J{ .integer = 0 }) };
        if (is(v, "minecraft:clamped")) {
            const k = try al.create(Int);
            k.* = try read(al, o.get("source").?);
            return .{ .t = .clamp, .a = lo, .b = hi, .kid = k };
        }
        if (is(v, "minecraft:weighted_list")) {
            const l = o.get("distribution").?.array.items;
            const k = try al.alloc(Int, l.len);
            const we = try al.alloc(i32, l.len);
            var sum: i32 = 0;
            for (l, k, we) |e, *x, *y| {
                x.* = try read(al, e.object.get("data").?);
                sum += n(e.object, "weight");
                y.* = sum;
            }
            return .{ .t = .weights, .list = k, .w = we };
        }
        return error.Zahl;
    }
    pub fn get(q: *const Int, r: anytype) i32 {
        switch (q.t) {
            .konst => return q.a,
            .uniform => return q.a + r.int(q.b - q.a + 1),
            .biased => return q.a + r.int(r.int(q.b - q.a + 1) + 1),
            .very => return q.a + r.int(r.int(r.int(q.b - q.a + 1) + 1) + 1),
            .normal => return @intFromFloat(std.math.clamp(q.m + @as(f32, @floatCast(gauss(r))) * q.d, @as(f32, @floatFromInt(q.a)), @as(f32, @floatFromInt(q.b)))),
            .trapez => {
                if (q.m == 0 and q.a == -q.b) {
                    const k = r.int(q.b + 1);
                    return k - r.int(q.b + 1);
                }
                const n = q.b - q.a;
                const p: i32 = @intFromFloat(q.m);
                if (p == n) return q.a + r.int(n + 1);
                const s = @divTrunc(n - p, 2);
                const x = r.int(n - s + 1);
                return q.a + x + r.int(s + 1);
            },
            .clamp => return std.math.clamp(q.kid.?.get(r), q.a, q.b),
            .weights => {
                const k = r.int(q.w[q.w.len - 1]);
                for (q.w, 0..) |v, i| if (k < v) return q.list[i].get(r);
                unreachable;
            },
        }
    }
    /// Kleinster möglicher Wert
    pub fn least(q: *const Int) i32 {
        if (q.t != .weights) return q.a;
        var m = q.list[0].least();
        for (q.list) |*e| m = @min(m, e.least());
        return m;
    }
    /// Größter möglicher Wert
    pub fn most(q: *const Int) i32 {
        return switch (q.t) {
            .konst => q.a,
            .weights => blk: {
                var m: i32 = 0;
                for (q.list) |*e| m = @max(m, e.most());
                break :blk m;
            },
            else => q.b,
        };
    }
};
pub const Anchor = struct {
    t: enum { abs, bottom, top, sea },
    v: i32,
    pub fn read(v: J) !Anchor {
        const o = v.object;
        if (o.get("absolute")) |x| return .{ .t = .abs, .v = @intCast(x.integer) };
        if (o.get("above_bottom")) |x| return .{ .t = .bottom, .v = @intCast(x.integer) };
        if (o.get("below_top")) |x| return .{ .t = .top, .v = @intCast(x.integer) };
        if (o.get("relative_to_sea_level")) |x| return .{ .t = .sea, .v = @intCast(x.integer) };
        return error.Anker;
    }
    pub fn get(q: Anchor, g: *const gr.Graph) i32 {
        return switch (q.t) {
            .abs => q.v,
            .bottom => g.minY + q.v,
            .sea => g.sea + q.v,
            .top => g.minY + g.height - 1 - q.v,
        };
    }
};
pub const Height = struct {
    t: enum { konst, uniform, trapez, biased, very },
    a: Anchor,
    b: Anchor,
    n: i32 = 0,
    pub fn read(v: J) !Height {
        const o = v.object;
        if (o.get("type") == null) {
            const a = try Anchor.read(v);
            return .{ .t = .konst, .a = a, .b = a };
        }
        if (is(v, "minecraft:constant")) {
            const a = try Anchor.read(o.get("value").?);
            return .{ .t = .konst, .a = a, .b = a };
        }
        const a = try Anchor.read(o.get("min_inclusive").?);
        const b = try Anchor.read(o.get("max_inclusive").?);
        if (is(v, "minecraft:uniform")) return .{ .t = .uniform, .a = a, .b = b };
        if (is(v, "minecraft:trapezoid")) return .{ .t = .trapez, .a = a, .b = b, .n = if (o.get("plateau")) |p| @intCast(p.integer) else 0 };
        if (is(v, "minecraft:very_biased_to_bottom")) return .{ .t = .very, .a = a, .b = b, .n = if (o.get("inner")) |p| @intCast(p.integer) else 1 };
        if (is(v, "minecraft:biased_to_bottom")) return .{ .t = .biased, .a = a, .b = b, .n = if (o.get("inner")) |p| @intCast(p.integer) else 1 };
        return error.Hoehe;
    }
    pub fn get(q: *const Height, r: anytype, g: *const gr.Graph) i32 {
        const lo = q.a.get(g);
        const hi = q.b.get(g);
        if (q.t == .konst) return lo;
        switch (q.t) {
            .uniform => return if (lo > hi) lo else lo + r.int(hi - lo + 1),
            .trapez => {
                if (lo > hi) return lo;
                const n = hi - lo;
                if (q.n >= n) return lo + r.int(n + 1);
                const s = @divTrunc(n - q.n, 2);
                const x = r.int(n - s + 1);
                return lo + x + r.int(s + 1);
            },
            .biased => {
                if (hi - lo - q.n + 1 <= 0) return lo;
                const x = r.int(hi - lo - q.n + 1);
                return lo + r.int(x + q.n);
            },
            .very => {
                if (hi - lo - q.n + 1 <= 0) return lo;
                const x = lo + q.n + r.int(hi - lo - q.n + 1);
                const y = lo + r.int(x - 1 - lo + 1);
                return lo + r.int(y - 1 - lo + q.n + 1);
            },
            .konst => unreachable,
        }
    }
};
