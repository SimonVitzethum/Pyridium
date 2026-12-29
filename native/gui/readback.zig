//! Was seit wann in den Texturen neu ist. Eine Rücklesung läuft neben dem Bild auf eigener Spur und wartet nur auf das, was genau ihren
//! Ausschnitt zuletzt beschrieben hat, statt auf alles davor, also auch auf das ganze Bild der Welt.
const std = @import("std");

/// Zeilen im Speicher der Karte: `rows` Stück zu `bytes`, die nächste jeweils `pitch` weiter
pub const Rect = struct {
    at: u64,
    pitch: u64,
    bytes: u64,
    rows: u64,

    pub fn line(at: u64, bytes: u64) Rect {
        return .{ .at = at, .pitch = @max(bytes, 1), .bytes = bytes, .rows = 1 };
    }
    fn end(r: Rect) u64 {
        return r.at + (r.rows - 1) * r.pitch + r.bytes;
    }
    pub fn meets(a: Rect, b: Rect) bool {
        if (a.rows == 0 or b.rows == 0 or a.bytes == 0 or b.bytes == 0) return false;
        if (a.end() <= b.at or b.end() <= a.at) return false;
        if (a.pitch != b.pitch or a.rows == 1 or b.rows == 1) return true;
        // gleiche Textur: der Abstand ist so viele Zeilen und so viele Bytes, nach rechts oder nach links
        const lo, const hi = if (a.at <= b.at) .{ a, b } else .{ b, a };
        const down = (hi.at - lo.at) / lo.pitch;
        const right = (hi.at - lo.at) % lo.pitch;
        if (down < lo.rows and right < lo.bytes) return true;
        return down + 1 < lo.rows and lo.pitch - right < hi.bytes;
    }
};

pub const Fresh = struct {
    list: [256]Rect = undefined,
    count: usize = 0,
    all: bool = false, // zu viele: alles gilt als neu

    pub fn add(f: *Fresh, r: Rect) void {
        if (f.count == f.list.len) f.all = true;
        if (f.all) return;
        f.list[f.count] = r;
        f.count += 1;
    }
    pub fn holds(f: *const Fresh, r: Rect) bool {
        if (f.all) return true;
        for (f.list[0..f.count]) |x| if (x.meets(r)) return true;
        return false;
    }
    pub fn take(f: *Fresh, from: *Fresh) void {
        for (from.list[0..from.count]) |r| f.add(r);
        f.all = f.all or from.all;
        from.clear();
    }
    pub fn clear(f: *Fresh) void {
        f.count = 0;
        f.all = false;
    }
};

test "Ausschnitte wie Byte für Byte verglichen" {
    var seed = std.Random.DefaultPrng.init(7);
    const r = seed.random();
    for (0..20000) |_| {
        var on: [2][400]bool = @splat(@splat(false));
        var x: [2]Rect = undefined;
        for (&x, &on) |*q, *o| {
            const pitch: u64 = 16;
            q.* = .{ .pitch = pitch, .bytes = r.intRangeAtMost(u64, 1, pitch), .rows = r.intRangeAtMost(u64, 2, 6), .at = 0 };
            q.at = r.uintLessThan(u64, 10) * pitch + r.uintAtMost(u64, pitch - q.bytes);
            for (0..q.rows) |y| for (0..q.bytes) |i| {
                o[q.at + y * pitch + i] = true;
            };
        }
        var same = false;
        for (on[0], on[1]) |a, b| same = same or (a and b);
        try std.testing.expectEqual(same, x[0].meets(x[1]));
        try std.testing.expectEqual(same, x[1].meets(x[0]));
    }
}
