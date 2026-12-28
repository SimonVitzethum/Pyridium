//! Kacheln malen: Schichten von Texturen übereinander, dazu Höhe, Normale, Rauheit und Glanz aus den Karten des Pakets
const std = @import("std");
const regions = @import("regions.zig");

/// Bildpunkte ARGB
pub const Image = extern struct {
    at: ?[*]const u32,
    w: i32,
    h: i32,
    inline fn get(q: Image, u: f32, v: f32) u32 {
        const y = std.math.clamp(@as(i32, @intFromFloat(@floor(v * @as(f32, @floatFromInt(q.h))))), 0, q.h - 1);
        const x = std.math.clamp(@as(i32, @intFromFloat(@floor(u * @as(f32, @floatFromInt(q.w))))), 0, q.w - 1);
        return q.at.?[@intCast(y * q.w + x)];
    }
};
/// (u, v) = m · (i, j, 1); box: Bereich in 1/256
pub const Layer = extern struct { m: [6]f32, tint: u32, boxed: u32, box: [4]f32, color: Image, normal: Image, specular: Image };
/// clear: der vierte Kanal der Farbe sagt, wie viel die Textur verdeckt, statt der Höhe
pub const Tile = extern struct { first: u32, count: u32, clear: u32 };

const hole = 0.1;
const Job = struct {
    size: usize,
    tiles: [*]const Tile,
    layers: [*]const Layer,
    color: [*]u8,
    surface: [*]u8,
    fn run(q: Job, i: usize) void {
        const n = q.size * q.size;
        const t = q.tiles[i];
        paint(q.size, q.layers[t.first..][0..t.count], t.clear != 0, q.color[4 * n * i ..][0 .. 4 * n], q.surface[4 * n * i ..][0 .. 4 * n]) catch {};
    }
};
inline fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}
inline fn byte(x: u32, comptime at: u5) f32 {
    return @floatFromInt(x >> at & 255);
}
inline fn unit(x: f32) u8 {
    return @intFromFloat(std.math.clamp(@floor(x * 255 + 0.5), 0, 255));
}
fn paint(size: usize, layers: []const Layer, clear: bool, color: []u8, surface: []u8) !void {
    const gpa = std.heap.smp_allocator;
    const n = size * size;
    const c = try gpa.alloc([4]f32, n);
    defer gpa.free(c);
    const f = try gpa.alloc([5]f32, n);
    defer gpa.free(f);
    @memset(c, @splat(0));
    @memset(f, .{ 0.5, 0.5, 0.85, 0.04, 1 });
    const s: f32 = @floatFromInt(size);
    for (layers) |l| {
        const m = l.m;
        const si = @max(std.math.hypot(m[0], m[3]), 1e-6);
        const sj = @max(std.math.hypot(m[1], m[4]), 1e-6);
        const tint = [3]f32{ byte(l.tint, 16) / 255, byte(l.tint, 8) / 255, byte(l.tint, 0) / 255 };
        for (0..size) |y| for (0..size) |x| {
            const i = (@as(f32, @floatFromInt(x)) + 0.5) / s;
            const j = (@as(f32, @floatFromInt(y)) + 0.5) / s;
            if (l.boxed != 0 and (i * 256 < l.box[0] or j * 256 < l.box[1] or i * 256 >= l.box[2] or j * 256 >= l.box[3])) continue;
            var u = m[0] * i + m[1] * j + m[2];
            var w = m[3] * i + m[4] * j + m[5];
            if (l.boxed == 0) { // das Muster geht über die Fläche hinaus weiter
                u -= @floor(u);
                w -= @floor(w);
            }
            const p = l.color.get(u, w);
            const at = y * size + x;
            const a = byte(p, 24) / 255;
            if (a < hole) continue;
            var shade: f32 = 1;
            const g = &f[at];
            if (l.normal.at != null) {
                const k = l.normal.get(u, w);
                const nu = byte(k, 16) / 127.5 - 1;
                const nv = byte(k, 8) / 127.5 - 1;
                shade = 0.4 + 0.6 * byte(k, 0) / 255;
                g[0] = mix(g[0], 0.5 + 0.5 * (nu * m[0] + nv * m[3]) / si, a);
                g[1] = mix(g[1], 0.5 + 0.5 * (nu * m[1] + nv * m[4]) / sj, a);
                g[4] = mix(g[4], std.math.clamp(1 - (1 - byte(k, 24) / 255) * 3, 0, 1), a);
            }
            if (l.specular.at != null) {
                const k = l.specular.get(u, w);
                g[2] = mix(g[2], 1 - byte(k, 16) / 255, a);
                if (a > 0.5) g[3] = @max(byte(k, 8) / 255, 0.02);
            }
            const o = &c[at];
            o[0] = mix(o[0], byte(p, 16) / 255 * tint[0] * shade, a);
            o[1] = mix(o[1], byte(p, 8) / 255 * tint[1] * shade, a);
            o[2] = mix(o[2], byte(p, 0) / 255 * tint[2] * shade, a);
            o[3] += a * (1 - o[3]);
        };
    }
    var mean: [4]f32 = @splat(0);
    for (c) |*o| if (o[3] > 0) {
        for (0..3) |k| {
            o[k] /= o[3];
            mean[k] += o[k];
        }
        mean[3] += 1;
    };
    for (c, f, 0..) |o, g, i| {
        // Löcher sind in den Voxeln schon Luft; ihr Rand soll nicht dunkel werden
        for (0..3) |k| color[4 * i + k] = unit(if (o[3] == 0) mean[k] / @max(mean[3], 1) else o[k]);
        color[4 * i + 3] = unit(if (clear) o[3] else g[4]);
        for (0..4) |k| surface[4 * i + k] = unit(g[k]);
    }
}
export fn pmc_paint(size: u32, count: u32, tiles: [*]const Tile, layers: [*]const Layer, color: [*]u8, surface: [*]u8) void {
    regions.parallel(count, @max(1, count / 4), Job{ .size = size, .tiles = tiles, .layers = layers, .color = color, .surface = surface }, Job.run);
}
