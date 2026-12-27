//! GPU-Kernel von Pyridium (nvptx64 -> PTX, eingebettet in libpyridium).
//!
//! Kein Vertex-, Mesh- oder Shaderpfad: die Welt rendert Pyrit, und die
//! Oberfläche (Menüs, HUD, Text) besteht aus 2D-Sprites, die Java aus den
//! GUI-Draws von Minecraft liest. Dieser Compositor blendet sie der Reihe nach
//! in ein RGBA8-Ziel (Zeile 0 = unten, wie Minecrafts Render-Targets).

const std = @import("std");
const builtin = @import("builtin");
const t = @import("types.zig");

pub const panic = std.debug.no_panic;

const kernel: std.builtin.CallingConvention = .nvptx_kernel;

inline fn unorm(v: u32, shift: u5) f32 {
    return @as(f32, @floatFromInt((v >> shift) & 0xff)) * (1.0 / 255.0);
}

inline fn unpack(v: u32) [4]f32 {
    return .{ unorm(v, 0), unorm(v, 8), unorm(v, 16), unorm(v, 24) };
}

inline fn to8(x: f32) u32 {
    const c = std.math.clamp(x, 0.0, 1.0);
    return @intFromFloat(@round(c * 255.0));
}

inline fn pack(c: [4]f32) u32 {
    return to8(c[0]) | (to8(c[1]) << 8) | (to8(c[2]) << 16) | (to8(c[3]) << 24);
}

fn factor(f: u32, s: [4]f32, d: [4]f32, comp: usize) f32 {
    return switch (f) {
        2 => d[3], // DST_ALPHA
        3 => d[comp], // DST_COLOR
        4 => 1.0, // ONE
        5, 6 => 1.0,
        7 => 1.0 - d[3], // ONE_MINUS_DST_ALPHA
        8 => 1.0 - d[comp], // ONE_MINUS_DST_COLOR
        9 => 1.0 - s[3], // ONE_MINUS_SRC_ALPHA
        10 => 1.0 - s[comp], // ONE_MINUS_SRC_COLOR
        11 => s[3], // SRC_ALPHA
        12 => if (comp == 3) 1.0 else @min(s[3], 1.0 - d[3]),
        13 => s[comp], // SRC_COLOR
        else => 0.0, // ZERO, CONSTANT_*
    };
}

fn op(o: u32, s: f32, d: f32) f32 {
    return switch (o) {
        1 => s - d,
        2 => d - s,
        3 => @min(s, d),
        4 => @max(s, d),
        else => s + d,
    };
}

fn blend(b: u32, s: [4]f32, d: [4]f32) [4]f32 {
    var r = s;
    if (b & t.blend_enable != 0) {
        const sc = b & 15;
        const dc = (b >> 4) & 15;
        const oc = (b >> 8) & 7;
        const sa = (b >> 11) & 15;
        const da = (b >> 15) & 15;
        const oa = (b >> 19) & 7;
        for (0..3) |i| {
            const minmax = oc == 3 or oc == 4;
            const fs = if (minmax) 1.0 else factor(sc, s, d, i);
            const fd = if (minmax) 1.0 else factor(dc, s, d, i);
            r[i] = op(oc, s[i] * fs, d[i] * fd);
        }
        const mm = oa == 3 or oa == 4;
        r[3] = op(oa, s[3] * (if (mm) 1.0 else factor(sa, s, d, 3)), d[3] * (if (mm) 1.0 else factor(da, s, d, 3)));
    }
    const wm = (b >> 24) & 15;
    if (wm != 15) {
        inline for (0..4) |i| {
            if (wm & (1 << i) == 0) r[i] = d[i];
        }
    }
    return r;
}

fn texel(tx: *const t.Tex, x: i32, y: i32) [4]f32 {
    const w: i32 = @intCast(tx.w);
    const h: i32 = @intCast(tx.h);
    var xi = x;
    var yi = y;
    if (tx.clamp != 0) {
        xi = std.math.clamp(xi, 0, w - 1);
        yi = std.math.clamp(yi, 0, h - 1);
    } else {
        xi = @mod(xi, w);
        yi = @mod(yi, h);
    }
    const idx: u64 = @as(u64, @intCast(yi)) * tx.w + @as(u64, @intCast(xi));
    const base: u64 = tx.ptr + idx * tx.bpp;
    if (tx.bpp == 1) {
        const p: *const u8 = @ptrFromInt(base);
        const v = @as(f32, @floatFromInt(p.*)) * (1.0 / 255.0);
        return .{ v, v, v, v };
    }
    const p: *const u32 = @ptrFromInt(base);
    return unpack(p.*);
}

fn sample(tx: *const t.Tex, u: f32, v: f32) [4]f32 {
    const fw: f32 = @floatFromInt(tx.w);
    const fh: f32 = @floatFromInt(tx.h);
    if (tx.linear == 0) {
        return texel(tx, @intFromFloat(@floor(u * fw)), @intFromFloat(@floor(v * fh)));
    }
    const x = u * fw - 0.5;
    const y = v * fh - 0.5;
    const fx = @floor(x);
    const fy = @floor(y);
    const ax = x - fx;
    const ay = y - fy;
    const ix: i32 = @intFromFloat(fx);
    const iy: i32 = @intFromFloat(fy);
    const a = texel(tx, ix, iy);
    const b = texel(tx, ix + 1, iy);
    const c = texel(tx, ix, iy + 1);
    const d = texel(tx, ix + 1, iy + 1);
    var r: [4]f32 = undefined;
    for (0..4) |i| {
        const top = a[i] + (b[i] - a[i]) * ax;
        const bot = c[i] + (d[i] - c[i]) * ax;
        r[i] = top + (bot - top) * ay;
    }
    return r;
}

inline fn cross(ax: f32, ay: f32, bx: f32, by: f32) f32 {
    return ax * by - ay * bx;
}

/// Parameter (u, v) des Punkts im bilinearen Viereck a,b,c,d
/// (P = a + e u + f v + g u v); false, wenn außerhalb.
fn invBilinear(s: *const t.Sprite, px: f32, py: f32, out_u: *f32, out_v: *f32) bool {
    const ex = s.x[1] - s.x[0];
    const ey = s.y[1] - s.y[0];
    const fx = s.x[3] - s.x[0];
    const fy = s.y[3] - s.y[0];
    const gx = s.x[0] - s.x[1] + s.x[2] - s.x[3];
    const gy = s.y[0] - s.y[1] + s.y[2] - s.y[3];
    const hx = px - s.x[0];
    const hy = py - s.y[0];
    const k2 = cross(gx, gy, fx, fy);
    const k1 = cross(ex, ey, fx, fy) + cross(hx, hy, gx, gy);
    const k0 = cross(hx, hy, ex, ey);
    var u: f32 = undefined;
    var v: f32 = undefined;
    if (@abs(k2) < 1e-6 * @max(@abs(k1), 1e-12)) {
        if (k1 == 0) return false;
        v = -k0 / k1;
        const den = ex + gx * v;
        const deny = ey + gy * v;
        u = if (@abs(den) > @abs(deny)) (hx - fx * v) / den else (hy - fy * v) / deny;
    } else {
        var w = k1 * k1 - 4.0 * k0 * k2;
        if (w < 0) return false;
        w = @sqrt(w);
        const ik2 = 0.5 / k2;
        v = (-k1 - w) * ik2;
        if (v < 0 or v >= 1) v = (-k1 + w) * ik2;
        const den = ex + gx * v;
        const deny = ey + gy * v;
        u = if (@abs(den) > @abs(deny)) (hx - fx * v) / den else (hy - fy * v) / deny;
    }
    if (!(u >= 0 and u < 1 and v >= 0 and v < 1)) return false;
    out_u.* = u;
    out_v.* = v;
    return true;
}

/// Gewichte der drei Ecken; false, wenn außerhalb. Eine gemeinsame Kante gehört genau einem von zwei Dreiecken.
fn insideTri(s: *const t.Sprite, px: f32, py: f32, w: *[4]f32) bool {
    const area = cross(s.x[1] - s.x[0], s.y[1] - s.y[0], s.x[2] - s.x[0], s.y[2] - s.y[0]);
    if (area == 0) return false;
    const turn: f32 = if (area < 0) -1 else 1;
    inline for (.{ .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 0, 1, 2 } }) |e| {
        const dx = (s.x[e[1]] - s.x[e[0]]) * turn;
        const dy = (s.y[e[1]] - s.y[e[0]]) * turn;
        const d = cross(dx, dy, px - s.x[e[0]], py - s.y[e[0]]);
        if (d < 0 or (d == 0 and !(dy < 0 or (dy == 0 and dx > 0)))) return false;
        w[e[2]] = d / @abs(area);
    }
    w[3] = 0;
    return true;
}

inline fn mix4(v: *const [4]f32, w: *const [4]f32) f32 {
    return v[0] * w[0] + v[1] * w[1] + v[2] * w[2] + v[3] * w[3];
}

fn passes(how: u32, z: f32, old: f32) bool {
    return switch (how) {
        1 => z < old,
        2 => z <= old,
        3 => z == old,
        4 => z != old,
        5 => z >= old,
        6 => z > old,
        7 => false,
        else => true,
    };
}

/// `top` über `under`, beide mit vorab multipliziertem Alpha
fn over(top: [4]f32, under: [4]f32) [4]f32 {
    var r: [4]f32 = undefined;
    for (0..4) |i| r[i] = top[i] + under[i] * (1 - top[3]);
    return r;
}

/// Siehe mode_icon
fn icon(s: *const t.Sprite, uv: *const t.Sprite, texs: [*]const t.Tex, w: *const [4]f32) [4]f32 {
    const tu = mix4(&s.u, w);
    const tv = mix4(&s.v, w);
    const tint = unpack(s.color[0]);
    var c = sample(&texs[s.tex - 1], tu, tv);
    for (0..3) |i| c[i] *= tint[i];
    const iu = mix4(&uv.u, w);
    const iv = mix4(&uv.v, w);
    if (iu >= 0 and iu <= 1 and iv >= 0 and iv <= 1) c = over(sample(&texs[(s.color[1] & 0xffff) - 1], iu, iv), c);
    const edge = unpack(s.color[2]);
    if (edge[3] > 0.5) {
        var o = sample(&texs[(s.color[1] >> 16) - 1], tu, tv);
        for (0..3) |i| o[i] *= edge[i];
        c = over(o, c);
    }
    c[3] *= tint[3];
    const all = unpack(s.color[3]);
    for (0..4) |i| c[i] *= all[i];
    return c;
}

/// Blendet Sprites in Reihenfolge ins Ziel, Gitter: 16x16-Blöcke über das Rechteck region (x0, y0, x1, y1).
/// Welche Sprites eine Kachel aus `tile` Bildpunkten Kantenlänge berühren, steht in `list`, von starts[Kachel] bis
/// starts[Kachel + 1]: Text sind Tausende kleine Sprites, von denen jeder Bildpunkt nur eine Handvoll ansehen muss.
export fn pyd_k_composite(
    target: u64,
    tw: u32,
    th: u32,
    sprites: [*]const t.Sprite,
    starts: [*]const u32,
    list: [*]const u32,
    texs: [*]const t.Tex,
    rx0: i32,
    ry0: i32,
    rx1: i32,
    ry1: i32,
    tile: u32,
    depth: u64,
    depth_step: u32,
) callconv(kernel) void {
    const ax: u32 = @workGroupId(0) * 16 + @workItemId(0);
    const ay: u32 = @workGroupId(1) * 16 + @workItemId(1);
    const px = rx0 + @as(i32, @intCast(ax));
    const py = ry0 + @as(i32, @intCast(ay));
    if (px >= rx1 or py >= ry1 or px < 0 or py < 0 or px >= tw or py >= th) return;
    const wide = (@as(u32, @intCast(rx1 - rx0)) + tile - 1) / tile;
    const bin = ay / tile * wide + ax / tile;
    var at = starts[bin];
    const end = starts[bin + 1];
    if (at == end) return;
    const pix: *u32 = @ptrFromInt(target + (@as(u64, @intCast(py)) * tw + @as(u64, @intCast(px))) * 4);
    var dst: [4]f32 = unpack(pix.*);
    var dirty = false;
    const deep: *f32 = @ptrFromInt(if (depth != 0) depth + (@as(u64, @intCast(py)) * tw + @as(u64, @intCast(px))) * depth_step else 4);
    var near: f32 = 0;
    var known = false;
    var nearer = false;
    const fx: f32 = @as(f32, @floatFromInt(px)) + 0.5;
    const fy: f32 = @as(f32, @floatFromInt(py)) + 0.5;
    while (at < end) : (at += 1) {
        const s = &sprites[list[at]];
        const bb = &s.bbox;
        if (px < bb[0] or py < bb[1] or px >= bb[2] or py >= bb[3]) continue;
        var u: f32 = 0;
        var v: f32 = 0;
        var w: [4]f32 = undefined;
        if (s.flags & t.sprite_tri != 0) {
            if (!insideTri(s, fx, fy, &w)) continue;
        } else if (s.flags & t.sprite_rect != 0) {
            // achsenparallel: halboffene Kanten exakt über die Pixelmitte
            const x0 = @min(s.x[0], s.x[2]);
            const x1 = @max(s.x[0], s.x[2]);
            const y0 = @min(s.y[0], s.y[2]);
            const y1 = @max(s.y[0], s.y[2]);
            if (!(fx >= x0 and fx < x1 and fy >= y0 and fy < y1)) continue;
            if (!invBilinear(s, @min(@max(fx, x0), x1 - 1e-3), @min(@max(fy, y0), y1 - 1e-3), &u, &v)) continue;
        } else if (!invBilinear(s, fx, fy, &u, &v)) continue;
        // Farbe und UV bilinear über die Ecken
        if (s.flags & t.sprite_tri == 0) w = .{ (1 - u) * (1 - v), u * (1 - v), u * v, (1 - u) * v };
        const w0 = w[0];
        const w1 = w[1];
        const w2 = w[2];
        const w3 = w[3];
        var z: f32 = 0;
        var writes = false;
        if (s.flags & t.sprite_deep != 0 and depth != 0) {
            const more = &sprites[list[at] + 1];
            z = mix4(&more.x, &w);
            if (!known) near = deep.*;
            known = true;
            if (!passes(more.mode, z, near)) continue;
            writes = more.tex != 0;
        }
        if (s.mode == t.mode_icon) {
            dst = blend(s.blend, icon(s, &sprites[list[at] + 1], texs, &w), dst);
            dirty = true;
            continue;
        }
        if (s.mode == t.mode_copy or s.mode == t.mode_interp) {
            // Atlas-Aufbau: Texel kopieren (bzw. zwei Bilder überblenden), ohne Verwerfen
            const cu = s.u[0] * w0 + s.u[1] * w1 + s.u[2] * w2 + s.u[3] * w3;
            const cv = s.v[0] * w0 + s.v[1] * w1 + s.v[2] * w2 + s.v[3] * w3;
            var a = sample(&texs[s.tex - 1], cu, cv);
            if (s.mode == t.mode_interp and s.color[0] != 0) {
                const b = sample(&texs[s.color[0] - 1], cu, cv);
                const f: f32 = @bitCast(s.color[1]);
                for (0..4) |i| a[i] = a[i] + (b[i] - a[i]) * f;
            }
            dst = blend(s.blend, a, dst);
            dirty = true;
            continue;
        }
        const c0 = unpack(s.color[0]);
        const c1 = unpack(s.color[1]);
        const c2 = unpack(s.color[2]);
        const c3 = unpack(s.color[3]);
        var col: [4]f32 = undefined;
        for (0..4) |i| col[i] = c0[i] * w0 + c1[i] * w1 + c2[i] * w2 + c3[i] * w3;
        const mode = s.mode;
        if (mode == t.mode_color) {
            if (col[3] <= 0.0) continue;
        } else if (mode != t.mode_raw) {
            const tu = s.u[0] * w0 + s.u[1] * w1 + s.u[2] * w2 + s.u[3] * w3;
            const tv = s.v[0] * w0 + s.v[1] * w1 + s.v[2] * w2 + s.v[3] * w3;
            var tc: [4]f32 = if (s.tex != 0) sample(&texs[s.tex - 1], tu, tv) else .{ 1, 1, 1, 1 };
            if (mode == t.mode_text_gray) tc = .{ tc[0], tc[0], tc[0], tc[0] };
            if (mode == t.mode_coverage) {
                if (tc[3] >= 0.999) continue;
                tc = .{ 0, 0, 0, tc[3] };
                col = .{ 1, 1, 1, 1 };
            }
            for (0..4) |i| col[i] *= tc[i];
            if (mode == t.mode_gray) {
                if (col[3] == 0) continue;
                col = @splat(col[0] * 0.299 + col[1] * 0.587 + col[2] * 0.114);
            }
            if (mode == t.mode_tex and col[3] <= 0.0) continue;
            if ((mode == t.mode_text or mode == t.mode_text_gray) and col[3] < 0.1) continue;
        }
        dst = blend(s.blend, col, dst);
        dirty = true;
        if (writes) {
            near = z;
            nearer = true;
        }
    }
    if (nearer) deep.* = near;
    if (dirty) pix.* = pack(dst);
}

/// Rechteck eines Ziels mit einem Muster füllen (bis 16 Bytes je Pixel)
export fn pyd_k_fill(dst: u64, w: u32, bpp: u32, x0: u32, y0: u32, rw: u32, rh: u32, v0: u32, v1: u32, v2: u32, v3: u32) callconv(kernel) void {
    const x = @workGroupId(0) * 16 + @workItemId(0);
    const y = @workGroupId(1) * 16 + @workItemId(1);
    if (x >= rw or y >= rh) return;
    const off = (@as(u64, y0 + y) * w + (x0 + x)) * bpp;
    const vals = [4]u32{ v0, v1, v2, v3 };
    if (bpp % 4 == 0) {
        const p: [*]u32 = @ptrFromInt(dst + off);
        for (0..bpp / 4) |i| p[i] = vals[i];
    } else {
        const p: [*]u8 = @ptrFromInt(dst + off);
        const bytes: [16]u8 = @bitCast(vals);
        for (0..bpp) |i| p[i] = bytes[i];
    }
}

/// Minecraft-Ziel (RGBA8, Zeile 0 unten) -> Wayland XRGB8888 (Zeile 0 oben)
export fn pyd_k_present(src: u64, sw: u32, sh: u32, dst: u64, dw: u32, dh: u32, dpitch: u32) callconv(kernel) void {
    const x = @workGroupId(0) * 16 + @workItemId(0);
    const y = @workGroupId(1) * 16 + @workItemId(1);
    if (x >= dw or y >= dh) return;
    var v: u32 = 0xff000000;
    if (x < sw and y < sh) {
        const s: *const u32 = @ptrFromInt(src + (@as(u64, sh - 1 - y) * sw + x) * 4);
        const c = s.*;
        v = 0xff000000 | ((c & 0xff) << 16) | (c & 0xff00) | ((c >> 16) & 0xff);
    }
    const d: *u32 = @ptrFromInt(dst + @as(u64, y) * dpitch + @as(u64, x) * 4);
    d.* = v;
}

/// Pyrits Bild (BGRA8, Zeile 0 oben) in ein Minecraft-Ziel (Zeile 0 unten)
export fn pyd_k_flip_copy(src: u64, dst: u64, w: u32, h: u32) callconv(kernel) void {
    const x = @workGroupId(0) * 16 + @workItemId(0);
    const y = @workGroupId(1) * 16 + @workItemId(1);
    if (x >= w or y >= h) return;
    const s: *const u32 = @ptrFromInt(src + (@as(u64, y) * w + x) * 4);
    const d: *u32 = @ptrFromInt(dst + (@as(u64, h - 1 - y) * w + x) * 4);
    const c = s.*;
    d.* = 0xff000000 | ((c & 0xff) << 16) | (c & 0xff00) | ((c >> 16) & 0xff);
}
