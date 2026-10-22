//! Density function backend of the datapack compiler: CUDA source for the fused task groups of the exact terrain plan (the plan's task
//! table, TASK_WORDS ints per task, is the IR). The task table is embedded as a constexpr array, so every task parameter the op functions
//! read (cell sizes, volume origins, offsets, constants) is a compile-time constant and NVRTC folds it; each group becomes one kernel whose
//! body calls the op functions with literal task ids and resolved inputs (group-local slot or scratch offset).
const std = @import("std");

const TASK_WORDS = 24;
const OP_INTERP = 34;
const OP_GATHER = 35;
const OP_BROADCAST = 36;
const OP_ROUND = 38;
const LIVE_OUT = 1 << 8;

const Out = struct {
    buf: []u8,
    n: usize = 0,
    overflow: bool = false,
    fn print(o: *Out, comptime f: []const u8, args: anytype) void {
        if (o.overflow) return;
        const s = std.fmt.bufPrint(o.buf[o.n..], f, args) catch {
            o.overflow = true;
            return;
        };
        o.n += s.len;
    }
    fn raw(o: *Out, s: []const u8) void {
        if (o.overflow) return;
        if (o.n + s.len > o.buf.len) {
            o.overflow = true;
            return;
        }
        @memcpy(o.buf[o.n .. o.n + s.len], s);
        o.n += s.len;
    }
};

/// Body of one group (on one line: it becomes a macro): per task the op call with literal inputs, slot and scratch writes.
fn groupBody(o: *Out, tasks: []const i32, start: i32, count: i32) void {
    var k: i32 = 0;
    while (k < count) : (k += 1) {
        const t: usize = @intCast(start + k);
        const b = t * TASK_WORDS;
        const op = tasks[b];
        const pos = op == OP_INTERP or op == OP_GATHER or op == OP_BROADCAST;
        if (op == OP_ROUND) o.print("{{ float r = evalTask({d}, {d}, ", .{ t, op }) else o.print("{{ float r = op{d}({d}, ", .{ op, t });
        for (0..3) |i| {
            const src = tasks[b + 13 + i];
            if (src < 0 or pos) {
                o.raw("0.0f");
            } else {
                const sb: usize = @as(usize, @intCast(src)) * TASK_WORDS;
                if (tasks[sb + 21] == start and tasks[sb + 20] >= 0) o.print("gLocal[{d}]", .{tasks[sb + 20]}) else o.print("gScratch[chunkBase + {d} + idx]", .{tasks[sb + 1]});
            }
            o.raw(", ");
        }
        o.raw("chunk, chunkBase, idx, ix, iy, iz);");
        const slot = tasks[b + 20];
        if (slot >= 0) o.print(" gLocal[{d}] = r;", .{slot});
        if ((tasks[b + 12] & LIVE_OUT) != 0) o.print(" gScratch[chunkBase + {d} + idx] = r;", .{tasks[b + 1]});
        o.raw(" } ");
    }
}

/// One NVRTC program with a kernel per group (entry wg_group_<start>). groups: (start, count, point) triples. tpl_task / tpl_pt: the
/// sources of wg_exact_task.cu / wg_exact_task_pt.cu (passed in by the hook from the jar). Returns the source length or -1 (buffer full).
export fn pyr_dpc_density_source(tasks: [*]const i32, n_words: usize, groups: [*]const i32, n_groups: usize, tpl_task: [*]const u8, tpl_task_len: usize,
    tpl_pt: [*]const u8, tpl_pt_len: usize, out: [*]u8, cap: usize) i64 {
    const t = tasks[0..n_words];
    var o = Out{ .buf = out[0..cap] };
    o.raw("#include \"wg_prelude.cuh\"\n");
    // the task table as compile-time constants (T(task, w) in wg_exact_task_body.cuh reads it when WG_CG_TASKS is set)
    o.raw("#define WG_CG_TASKS 1\n__device__ constexpr int CG_TASKS[] = {");
    for (t, 0..) |w, i| {
        if (i % 24 == 0) o.raw("\n");
        o.print("{d},", .{w});
    }
    o.raw("0};\n");
    o.raw("#define VF_SCOPE_FILE\n#define WG_TASK_POINT\n#include \"wg_exact_task_body.cuh\"\n#undef VF_SCOPE_FILE\n#undef WG_TASK_POINT\n");
    for (0..n_groups) |gi| {
        const start = groups[gi * 3];
        const count = groups[gi * 3 + 1];
        const point = groups[gi * 3 + 2] != 0;
        o.raw("#undef VF_WG_EXACT_COMMON_MEMBER\n#undef VF_WG_EXACT_POINT_MEMBER\n#undef VF_WG_EXACT_TASK_BODY_MEMBER\n#undef WG_EXACT_POINT_MEMBER\n");
        o.print("#define WG_CODEGEN 1\n#define CG_START {d}\n#define CG_BODY ", .{start});
        groupBody(&o, t, start, count);
        o.print("\n#define VfKernel VfGroup_{d}\n#define {s} wg_group_{d}\n", .{ start, if (point) "wg_exact_task_pt" else "wg_exact_task", start });
        if (point) o.raw(tpl_pt[0..tpl_pt_len]) else o.raw(tpl_task[0..tpl_task_len]);
        o.print("\n#undef {s}\n#undef VfKernel\n#undef CG_BODY\n#undef CG_START\n#undef WG_CODEGEN\n#undef WG_TASK_POINT\n", .{if (point) "wg_exact_task_pt" else "wg_exact_task"});
    }
    if (o.overflow) return -1;
    return @intCast(o.n);
}

test "group body with literal inputs" {
    var tasks: [3 * TASK_WORDS]i32 = @splat(-1);
    for (0..3) |i| {
        tasks[i * TASK_WORDS] = 7; // OP_CADD
        tasks[i * TASK_WORDS + 1] = @intCast(100 * i);
        tasks[i * TASK_WORDS + 12] = 0;
        tasks[i * TASK_WORDS + 20] = @intCast(i);
        tasks[i * TASK_WORDS + 21] = 0;
    }
    tasks[1 * TASK_WORDS + 13] = 0;
    tasks[2 * TASK_WORDS + 12] = LIVE_OUT;
    var buf: [4096]u8 = undefined;
    var o = Out{ .buf = &buf };
    groupBody(&o, &tasks, 0, 3);
    const s = buf[0..o.n];
    try std.testing.expect(std.mem.indexOf(u8, s, "op7(1, gLocal[0], 0.0f, 0.0f,") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "gScratch[chunkBase + 200 + idx] = r;") != null);
}
