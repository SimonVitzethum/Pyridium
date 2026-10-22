//! Frontend of the datapack compiler: reads the registry export of the Minecraft hook (DpcExport.java: every world registry in datapack
//! JSON, the block state table and the block tags) and builds the module that the lowering passes work on. Stage 1: inventory of the
//! registries and of the feature / placement / structure element types the IR has to cover (logged by the hook).
const std = @import("std");

pub const Module = struct {
    arena: std.heap.ArenaAllocator,
    root: std.json.Value,

    pub fn registry(m: *const Module, name: []const u8) ?std.json.ObjectMap {
        const regs = m.root.object.get("registries") orelse return null;
        const r = regs.object.get(name) orelse return null;
        return if (r == .object) r.object else null;
    }

    pub fn deinit(m: *Module) void {
        m.arena.deinit();
    }
};

pub fn parse(json: []const u8) !Module {
    var m = Module{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .root = undefined };
    errdefer m.arena.deinit();
    m.root = try std.json.parseFromSliceLeaky(std.json.Value, m.arena.allocator(), json, .{});
    if (m.root != .object) return error.NotAnObject;
    return m;
}

/// "type" of every element of `obj` (and of nested placement lists for placed features) -> count
fn countTypes(alloc: std.mem.Allocator, map: *std.array_hash_map.String(u32), v: std.json.Value) !void {
    if (v != .object) return;
    if (v.object.get("type")) |t| if (t == .string) {
        const e = try map.getOrPut(alloc, t.string);
        if (!e.found_existing) e.value_ptr.* = 0;
        e.value_ptr.* += 1;
    };
}

const Writer = struct {
    buf: []u8,
    n: usize = 0,
    fn print(w: *Writer, comptime f: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(w.buf[w.n..], f, args) catch return;
        w.n += s.len;
    }
};

/// Inventory report (text) of the export: registries with element counts, feature types, placement modifier types, structure types.
export fn pyr_dpc_inventory(json: [*]const u8, len: usize, report: [*]u8, cap: usize) i64 {
    var m = parse(json[0..len]) catch return -1;
    defer m.deinit();
    const alloc = m.arena.allocator();
    var w = Writer{ .buf = report[0..cap] };
    if (m.root.object.get("registries")) |regs| {
        var it = regs.object.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.* != .object) continue;
            if (e.value_ptr.object.count() == 0) continue;
            w.print("{s}={d} ", .{ e.key_ptr.*, e.value_ptr.object.count() });
        }
    }
    if (m.root.object.get("block_states")) |s| if (s == .array) w.print("block_states={d} ", .{s.array.items.len});
    if (m.root.object.get("block_tags")) |s| if (s == .object) w.print("block_tags={d} ", .{s.object.count()});
    const groups = [_]struct { reg: []const u8, sub: ?[]const u8, label: []const u8 }{
        .{ .reg = "minecraft:worldgen/configured_feature", .sub = null, .label = "feature types" },
        .{ .reg = "minecraft:worldgen/placed_feature", .sub = "placement", .label = "placement types" },
        .{ .reg = "minecraft:worldgen/structure", .sub = null, .label = "structure types" },
    };
    for (groups) |g| {
        const reg = m.registry(g.reg) orelse continue;
        var types: std.array_hash_map.String(u32) = .empty;
        var it = reg.iterator();
        while (it.next()) |e| {
            if (g.sub) |sub| {
                if (e.value_ptr.* != .object) continue;
                const list = e.value_ptr.object.get(sub) orelse continue;
                if (list != .array) continue;
                for (list.array.items) |p| countTypes(alloc, &types, p) catch {};
            } else countTypes(alloc, &types, e.value_ptr.*) catch {};
        }
        w.print("| {s} ({d}):", .{ g.label, types.count() });
        var ti = types.iterator();
        while (ti.next()) |t| w.print(" {s}={d}", .{ t.key_ptr.*, t.value_ptr.* });
        w.print(" ", .{});
    }
    return @intCast(w.n);
}

test "inventory of a tiny export" {
    const j =
        \\{"registries":{"minecraft:worldgen/placed_feature":{"a:x":{"feature":"a:f","placement":[{"type":"minecraft:count","count":3},{"type":"minecraft:in_square"}]}},
        \\"minecraft:worldgen/configured_feature":{"a:f":{"type":"minecraft:simple_block","config":{}}}},"block_states":["minecraft:air"],"block_tags":{}}
    ;
    var buf: [1024]u8 = undefined;
    const n = pyr_dpc_inventory(j.ptr, j.len, &buf, buf.len);
    try std.testing.expect(n > 0);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..@intCast(n)], "minecraft:count=1") != null);
}
