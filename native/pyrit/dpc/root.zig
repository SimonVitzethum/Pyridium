//! Pyridium datapack compiler (dpc): everything between the Minecraft registries and the GPU kernels that is not a Minecraft hook.
//! Java only exports what needs Minecraft code; IR, optimiser passes and code generation live here.
//!
//! Stage 1 (this file): optimiser passes on the feature record table of the exact feature engine (wgf_*.cuh layout). The table is the IR:
//!   placed feature  [nMods, featOff, modOff...]            (nMods < 0: not supported)
//!   modifier        [type, args...]                         (MOD_* below, same ids as wgf_core.cuh / wgf_mods.cuh)
//!   count modifier  [MOD_COUNT, intNode, steps, plen, psteps, prest]   <- written by the passes
//!   providers       nodes of 8 ints at table + node * 8     (wgv_provider.cuh)
//!
//! Pass "random schedule": for every count loop, prove that each attempt of the chain tail consumes the same number of Xoroshiro steps
//! independent of the world (draws only before the first filter, then draw-free steps and a lane-safe feature) -> `steps` (lane-parallel
//! attempts with jump-ahead); otherwise find the speculation prefix (single-output modifiers up to and including the first filter with
//! static draws) -> `plen`, `psteps` (lanes test 32 attempts assuming earlier ones failed, the first passing one runs exactly).
const std = @import("std");

const MOD_BIOME = 1;
const MOD_COUNT = 2;
const MOD_SQUARE = 3;
const MOD_HEIGHTRANGE = 4;
const MOD_RARITY = 5;
const MOD_OFFSET = 16;
const MOD_HEIGHTMAP = 17;
const MOD_PRED_FILTER = 18;
const MOD_RANDOM_CHANCE = 19;
const MOD_SURFACE_REL = 20;
const MOD_SURFACE_WATER = 21;
const MOD_ENV_SCAN = 25;

const FT_SIMPLE_BLOCK = 0x110;
const SP_SIMPLE = 0;
const SP_WEIGHTED = 1;
const SP_NOISE = 5;
const SP_DUAL = 7;
const PV_NODE = 8;

const Table = struct {
    w: []i32,

    fn at(t: Table, i: i64) ?i32 {
        if (i < 0 or i >= t.w.len) return null;
        return t.w[@intCast(i)];
    }

    /// Xoroshiro steps of an IntProvider node (wgv_provider.cuh pvInt), null if it depends on drawn values.
    fn intSteps(t: Table, node: i32, depth: u32) ?i32 {
        if (depth > 16) return null;
        const b: i64 = @as(i64, node) * PV_NODE;
        const kind = t.at(b) orelse return null;
        return switch (kind) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => t.intSteps(t.at(b + 1) orelse return null, depth + 1),
            5 => blk: {
                const mn = t.at(b + 1) orelse return null;
                const mx = t.at(b + 2) orelse return null;
                const pl = t.at(b + 3) orelse return null;
                if (pl == 0 and mx == -mn) break :blk 2;
                if (pl == mx - mn) break :blk 1;
                break :blk 2;
            },
            6 => 3,
            else => null,
        };
    }

    /// Xoroshiro steps of a HeightProvider node (pvHeight): uniform draws only if min <= max (anchors are resolved).
    fn heightSteps(t: Table, node: i32) ?i32 {
        const b: i64 = @as(i64, node) * PV_NODE;
        const kind = t.at(b) orelse return null;
        return switch (kind) {
            0 => 0,
            1 => if ((t.at(b + 1) orelse return null) > (t.at(b + 2) orelse return null)) 0 else 1,
            else => null,
        };
    }

    /// Lane-safe features (no warp-cooperative code, no arena) with a static step count.
    fn featureSteps(t: Table, feat: i32) ?i32 {
        const ty = t.at(feat) orelse return null;
        if (ty != FT_SIMPLE_BLOCK) return null;
        const prov = t.at(@as(i64, feat) + 1) orelse return null;
        return switch (t.at(prov) orelse return null) {
            SP_SIMPLE, SP_NOISE, SP_DUAL => 0,      // noise providers read noise only, no random draws
            SP_WEIGHTED => 1,
            else => null,
        };
    }

    const ModInfo = struct { steps: i32, filter: bool, single: bool };

    /// Static steps and kind of a single modifier record, null if not analysable.
    fn modInfo(t: Table, m: i32) ?ModInfo {
        const ty = t.at(m) orelse return null;
        const a1 = t.at(@as(i64, m) + 1);
        return switch (ty) {
            MOD_SQUARE => .{ .steps = 2, .filter = false, .single = true },
            MOD_OFFSET => blk: {
                const x = t.intSteps(a1 orelse return null, 0) orelse return null;
                const y = t.intSteps(t.at(@as(i64, m) + 2) orelse return null, 0) orelse return null;
                const z = t.intSteps(t.at(@as(i64, m) + 3) orelse return null, 0) orelse return null;
                break :blk .{ .steps = x + y + z, .filter = false, .single = true };
            },
            MOD_HEIGHTRANGE => .{ .steps = t.heightSteps(a1 orelse return null) orelse return null, .filter = false, .single = true },
            MOD_RARITY, MOD_RANDOM_CHANCE => .{ .steps = 1, .filter = true, .single = true },
            MOD_BIOME, MOD_PRED_FILTER, MOD_HEIGHTMAP, MOD_ENV_SCAN, MOD_SURFACE_REL, MOD_SURFACE_WATER => .{ .steps = 0, .filter = true, .single = true },
            else => null,
        };
    }

    /// Static steps of every attempt of the tail of placed feature `pf` from modifier `from`, or null.
    fn tailSteps(t: Table, pf: i32, from: i32, depth: u32) ?i32 {
        if (depth > 8) return null;
        const n = t.at(pf) orelse return null;
        const feat = t.at(@as(i64, pf) + 1) orelse return null;
        var steps: i32 = 0;
        var filtered = false;
        var i = from;
        while (i < n) : (i += 1) {
            const m = t.at(@as(i64, pf) + 2 + i) orelse return null;
            if ((t.at(m) orelse return null) == MOD_COUNT) {
                const node = t.at(@as(i64, m) + 1) orelse return null;
                const b: i64 = @as(i64, node) * PV_NODE;
                if ((t.at(b) orelse return null) != 0) return null;           // constant count only
                const c = t.at(b + 1) orelse return null;
                const inner = t.tailSteps(pf, i + 1, depth + 1) orelse return null;
                if (filtered and c * inner > 0) return null;
                return steps + c * inner;
            }
            const info = t.modInfo(m) orelse return null;
            if (filtered and info.steps > 0) return null;
            steps += info.steps;
            filtered = filtered or info.filter;
        }
        const f = t.featureSteps(feat) orelse return null;
        if (filtered and f > 0) return null;
        return steps + f;
    }

    /// Speculation prefix from modifier `from`: {modifier count, steps} up to and including the first filter.
    fn specPrefix(t: Table, pf: i32, from: i32) ?[2]i32 {
        const n = t.at(pf) orelse return null;
        var steps: i32 = 0;
        var i = from;
        while (i < n) : (i += 1) {
            const m = t.at(@as(i64, pf) + 2 + i) orelse return null;
            const info = t.modInfo(m) orelse return null;
            steps += info.steps;
            if (info.filter) return .{ i - from + 1, steps };
        }
        return null;
    }
};

// Two-path chains (prefix to the first filter with `psteps`, then a static lane-safe rest with `prest` > 0 steps): the device predicts the
// pass mask of 32 attempts, derives each lane's stream offset by a prefix sum and iterates to the fixed point (exact).

/// Pass "random schedule" over all placed feature records (offsets in `placed`). Writes words 2..4 of every count record.
/// stats: [0] count loops, [1] lane-parallel, [2] speculative, [3] of those with predicted two-path schedule. Returns 0, or -1 on malformed input.
export fn pyr_dpc_schedule(table: [*]i32, len: usize, placed: [*]const i32, n_placed: usize, stats: *[4]i32) i32 {
    const t = Table{ .w = table[0..len] };
    stats.* = .{ 0, 0, 0, 0 };
    for (placed[0..n_placed]) |pf| {
        const n = t.at(pf) orelse return -1;
        if (n < 0) continue;
        var i: i32 = 0;
        while (i < n) : (i += 1) {
            const m = t.at(@as(i64, pf) + 2 + i) orelse return -1;
            if ((t.at(m) orelse return -1) != MOD_COUNT) continue;
            if (m + 5 >= len) return -1;
            stats[0] += 1;
            const mi: usize = @intCast(m);
            t.w[mi + 2] = -1;
            t.w[mi + 3] = 0;
            t.w[mi + 4] = 0;
            t.w[mi + 5] = 0;
            if (t.tailSteps(pf, i + 1, 0)) |s| {
                t.w[mi + 2] = s;
                stats[1] += 1;
            } else if (t.specPrefix(pf, i + 1)) |p| {
                t.w[mi + 3] = p[0];
                t.w[mi + 4] = p[1];
                stats[2] += 1;
                if (t.tailSteps(pf, i + 1 + p[0], 0)) |rest| {
                    if (rest > 0) {
                        t.w[mi + 5] = rest;
                        stats[3] += 1;
                    }
                }
            }
        }
    }
    return 0;
}

test "simple block chain is static, ore chain speculative" {
    // providers at node indices: node 0 = const 4, node 1 = uniform
    var w: [64]i32 = @splat(0);
    w[0] = 0; w[1] = 4; // node 0 (words 0..7)
    w[8] = 1; w[9] = -2; w[10] = 2; // node 1 (words 8..15)
    // provider record SP_SIMPLE at 16, feature FT_SIMPLE_BLOCK at 18
    w[16] = SP_SIMPLE; w[17] = 7;
    w[18] = FT_SIMPLE_BLOCK; w[19] = 16;
    // modifiers: count at 24, offset at 30, pred filter at 34, square at 36
    w[24] = MOD_COUNT; w[25] = 0; // words 26..29 written by the pass
    w[30] = MOD_OFFSET; w[31] = 1; w[32] = 1; w[33] = 1;
    w[34] = MOD_PRED_FILTER;
    w[36] = MOD_SQUARE;
    // placed at 40: count, offset, filter -> simple block
    w[40] = 3; w[41] = 18; w[42] = 24; w[43] = 30; w[44] = 34;
    // placed at 48: count, square, filter -> feature 0 (not lane safe)
    w[48] = 3; w[49] = 0; w[50] = 24; w[51] = 36; w[52] = 34;
    var st: [4]i32 = undefined;
    const placed = [_]i32{40};
    try std.testing.expectEqual(@as(i32, 0), pyr_dpc_schedule(&w, w.len, &placed, 1, &st));
    try std.testing.expectEqual(@as(i32, 3), w[26]);
    const t = Table{ .w = &w };
    try std.testing.expect(t.tailSteps(48, 1, 0) == null);
    const p = t.specPrefix(48, 1).?;
    try std.testing.expectEqual(@as(i32, 2), p[0]);
    try std.testing.expectEqual(@as(i32, 2), p[1]);
}

comptime {
    _ = @import("ingest.zig");
}
comptime {
    _ = @import("density.zig");
}
