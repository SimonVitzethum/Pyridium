//! Bewuchs der Fernsicht: je Biom, wie oft, wie hoch und womit eine Stelle überwachsen ist.
//! Gelernt aus fertig gerechneten Chunks, damit es mit jedem Datenpaket stimmt.
const std = @import("std");
const w = @import("world.zig");
const gen = @import("gen.zig");
const vw = @import("view.zig");
const ft = @import("feature.zig");
const la = @import("laden.zig");
const Ground = @import("grund.zig").Ground;
pub const Q = 32; // Beispiele je Biom
pub const Crown = struct {
    part: [128]u32 = @splat(0), // Anteil überwachsener Stellen, 2^32 = alle
    high: [128][Q]u8 = @splat(@splat(0)),
    leaf: [128][Q]u16 = @splat(@splat(0)),
};
const S = 6; // Chunks je Seite eines Beispiels, innen geschmückt
/// Bewuchs über den ersten beiden Blöcken: Kronen, Stämme, Pilze, Chorus
pub fn learn(al: std.mem.Allocator, a: *const la.All, seed: i64, each: usize, threads: usize) !*Crown {
    const o = try al.create(Crown);
    o.* = .{};
    const T = struct { x: i32, z: i32, b: u8 };
    var todo: std.ArrayList(T) = .empty;
    var tmp = std.heap.ArenaAllocator.init(@import("vault.zig").empty);
    defer tmp.deinit();
    const gd = try Ground.init(tmp.allocator(), a.g, a.bt, a.plan);
    var seen: [128]u8 = @splat(0);
    var r: @import("rnd.zig").Rng = undefined;
    r.seed(seed ^ 77);
    for (0..6000) |_| {
        const x = r.int(4000) - 2000;
        const z = r.int(4000) - 2000;
        const b = gd.biome(x * 4 + 2, @divFloor(gd.tall(x * 16 + 8, z * 16 + 8), 4), z * 4 + 2);
        if (seen[b] >= each) continue;
        seen[b] += 1;
        try todo.append(tmp.allocator(), .{ .x = x, .z = z, .b = b });
    }
    const Hit = struct { h: u8, s: u16 };
    const Job = struct {
        a: *const la.All,
        todo: []const T,
        seed: i64,
        next: std.atomic.Value(usize) = .init(0),
        lock: std.atomic.Value(u8) = .init(0),
        n: [128]u32 = @splat(0),
        hit: [128]std.ArrayList(Hit) = @splat(.empty),
        fn run(j: *@This()) void {
            j.work() catch @panic("Bewuchs");
        }
        fn work(j: *@This()) !void {
            var ar = std.heap.ArenaAllocator.init(@import("vault.zig").empty);
            defer ar.deinit();
            const aa = ar.allocator();
            const area = try w.Area.init(aa, j.a.g, j.a.bt, j.a.cv, 0, 0, 1);
            defer area.deinit();
            var q = try gen.Worker.init(aa, area, j.a.plan, j.a.sys);
            const cs = try aa.alloc(vw.Chunk, S * S);
            var v = vw.View.init(j.a.d);
            while (true) {
                const i = j.next.fetchAdd(1, .monotonic);
                if (i >= j.todo.len) return;
                const t = j.todo[i];
                q.r.st.time = area.tick.fetchAdd(1, .monotonic) + 1;
                area.sweep(q.r.st.time);
                q.r.density(t.x, t.z);
                var have: u128 = 0;
                for (cs, 0..) |*c, k| {
                    q.blk = &c.blk;
                    c.top = @intCast(q.chunk(k % S, k / S, 3, 384));
                    c.biomes(area.biomes(&q.r.st, t.x + @as(i32, @intCast(k % S)), t.z + @as(i32, @intCast(k / S))));
                    c.heights(j.a.d);
                    have |= c.mask;
                }
                for (1..S - 1) |z| for (1..S - 1) |x| {
                    for (&v.c, 0..) |*c, k| c.* = &cs[(z + k / 3 - 1) * S + x + k % 3 - 1];
                    ft.chunk(&v, j.a.steps, j.seed, t.x + @as(i32, @intCast(x)), t.z + @as(i32, @intCast(z)), have, &.{});
                };
                while (j.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
                defer j.lock.store(0, .release);
                for (2..S - 2) |z| for (2..S - 2) |x| {
                    const c = &cs[z * S + x];
                    for (0..256) |k| {
                        const h0: i32 = c.h[4][k]; // vor den Merkmalen
                        var h: i32 = c.h[0][k];
                        const yb: usize = @intCast(@divFloor(@max(h0, j.a.g.sea) - j.a.g.minY, 4));
                        const row: [16]u8 = c.bio.biome[@min(yb, 95)];
                        const b = row[k >> 6 << 2 | (k & 15) >> 2];
                        j.n[b] += 1;
                        if (h - h0 < 3 or h - h0 > 60) continue;
                        // Schnee, Ranken und anderes Dünne liegt nur auf dem, was den Umriss macht
                        const top = while (h - h0 >= 3) : (h -= 1) {
                            const cells: [16]u16 = c.blk[@intCast(h - 1 - j.a.g.minY)][k >> 4];
                            const x_ = cells[k & 15];
                            if (j.a.d.leaves.has(x_) or j.a.d.ex[x_].top) break x_;
                        } else continue;
                        try j.hit[b].append(@import("vault.zig").allocator, .{ .h = @intCast(h - h0), .s = top });
                    }
                };
            }
        }
    };
    const job = try tmp.allocator().create(Job);
    job.* = .{ .a = a, .todo = todo.items, .seed = seed };
    const ths = try tmp.allocator().alloc(std.Thread, threads);
    for (ths) |*t| t.* = try std.Thread.spawn(.{}, Job.run, .{job});
    for (ths) |t| t.join();
    for (&job.hit, job.n, 0..) |*l, n, b| {
        defer l.deinit(@import("vault.zig").allocator);
        if (l.items.len == 0 or n < 2000) continue; // zu wenig gesehen
        // nach Höhe und Block geordnet gleichmäßig auswählen
        std.mem.sort(Hit, l.items, {}, struct {
            fn f(_: void, x: Hit, y: Hit) bool {
                return if (x.s != y.s) x.s < y.s else x.h < y.h;
            }
        }.f);
        o.part[b] = @intCast(@as(u64, l.items.len) * 0xffffffff / n);
        for (&o.high[b], &o.leaf[b], 0..) |*h, *s, i| {
            const e = l.items[(i * 2 + 1) * l.items.len / (2 * Q)];
            h.* = e.h;
            s.* = e.s;
        }
    }
    return o;
}
