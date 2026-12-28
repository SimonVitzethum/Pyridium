//! Ganze Chunks erzeugen: Arbeiter mit eigenem Speicher, gemeinsamer Vorrat an Säulen
const std = @import("std");
const gr = @import("graph.zig");
const w = @import("world.zig");
const aq = @import("aquifer.zig");
const sf = @import("surface.zig");
const carve = @import("carve.zig");
pub const Worker = struct {
    r: *w.Region,
    su: *sf.Surf,
    bits: *w.Region.Bits,
    vals: *w.Region.Vals,
    mask: *carve.Mask,
    blk: *aq.Blocks,
    pub fn init(al: std.mem.Allocator, a: *w.Area, p: *const w.Plan, sys: *const sf.Sys) !Worker {
        const q = Worker{ .r = try w.Region.init(al, a, p), .su = try sf.Surf.init(al, sys), .bits = try al.create(w.Region.Bits), .vals = try al.create(w.Region.Vals), .mask = try al.create(carve.Mask), .blk = try al.create(aq.Blocks) };
        @memset(std.mem.asBytes(q.mask), 0);
        return q;
    }
    /// Gelände eines Chunks der gerechneten Region; `stage` 1 Stoffe, 2 Oberfläche, 3 Höhlen
    /// Über `dirty` Schichten ist der Speicher schon leer; Ergebnis: ab dieser Schicht ist alles Luft
    pub fn chunk(q: *Worker, ix: usize, iz: usize, stage: u8, dirty: usize) usize {
        const r = q.r;
        const cx = r.cx + @as(i32, @intCast(ix));
        const cz = r.cz + @as(i32, @intCast(iz));
        r.fill(0, ix, iz, q.bits, q.vals);
        if (r.forced) r.beard.?.apply(r.a.g.minY, r.a.g.height, cx, cz, q.bits, q.vals);
        const hi: usize = @intCast(@max(@max(r.top(0, ix, iz), r.wet[iz][ix].skip), r.a.g.sea) + 1 - r.a.g.minY);
        r.wet[iz][ix].fill(r.a, cx, cz, q.bits, q.vals, q.blk, hi);
        if (dirty > hi) @memset(q.blk[hi..dirty], @splat(@splat(0)));
        q.su.high = 0;
        if (stage >= 2) q.surface(ix, iz);
        if (stage >= 3) r.a.cv.chunk(r, q.su, q.mask, ix, iz, q.blk);
        return @max(hi, @as(usize, @intCast(@max(0, q.su.high + 1 - r.a.g.minY))));
    }
    pub fn surface(q: *Worker, ix: usize, iz: usize) void {
        const r = q.r;
        for (1..r.p.ex.len) |e| {
            q.su.veinTop[e] = r.top(e, ix, iz);
            if (q.su.veinTop[e] > -1000) r.fill(e, ix, iz, &q.su.vein[e], null);
        }
        q.su.chunk(r, &r.st, ix, iz, q.blk, @max(@max(r.top(0, ix, iz), r.wet[iz][ix].skip + 1), r.a.g.sea));
    }
};
