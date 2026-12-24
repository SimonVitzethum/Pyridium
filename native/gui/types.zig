//! Gemeinsame Typen von Host (root.zig), Kerneln (kernels.zig) und Java
//! (simon.pyridium.client.gpu.Sprites). Layout nicht ändern ohne die Java-Seite.

/// Ein GUI-Sprite: Viereck mit Ecken in Pixeln (Zielzeilen, 0 = unten),
/// UV, Farbe je Ecke (RGBA8, mit ColorModulator), Rahmen inkl. Schere.
pub const Sprite = extern struct {
    x: [4]f32,
    y: [4]f32,
    u: [4]f32,
    v: [4]f32,
    color: [4]u32,
    /// x0, y0, x1, y1 (x1/y1 exklusiv), schon mit Schere geschnitten
    bbox: [4]i32,
    /// Textur-Index + 1, 0 = keine
    tex: u32,
    mode: u32,
    /// Mischung: Bits 0-3 Quelle Farbe, 4-7 Ziel Farbe, 8-10 Op Farbe,
    /// 11-14 Quelle Alpha, 15-18 Ziel Alpha, 19-21 Op Alpha, 22 an,
    /// 24-27 Schreibmaske (RGBA)
    blend: u32,
    flags: u32,
};

pub const Tex = extern struct {
    ptr: u64,
    w: u32,
    h: u32,
    /// 1 (R8) oder 4 (RGBA8)
    bpp: u32,
    linear: u32,
    clamp: u32,
    pad: u32 = 0,
};

pub const mode_color: u32 = 0;
pub const mode_tex: u32 = 1;
pub const mode_text: u32 = 2;
pub const mode_text_gray: u32 = 3;
/// Atlas: Textur kopieren / zwei Bilder überblenden (color[0] = Textur 2 + 1, color[1] = f32-Anteil)
pub const mode_copy: u32 = 4;
pub const mode_interp: u32 = 5;

pub const blend_enable: u32 = 1 << 22;
pub const sprite_rect: u32 = 1;

comptime {
    if (@sizeOf(Sprite) != 112) @compileError("Sprite-Layout");
    if (@sizeOf(Tex) != 32) @compileError("Tex-Layout");
}
