//! Alles für eine Welt laden; WELT=nether nimmt ex-nether
const std = @import("std");
const gr = @import("graph.zig");
const w = @import("world.zig");
const bio = @import("biome.zig");
const carve = @import("carve.zig");
const sf = @import("surface.zig");
const dt = @import("data.zig");
const ft = @import("feature.zig");
const bau = @import("bau.zig");
const ort = @import("ort.zig");
const auf = @import("aufnahme.zig");
pub extern fn printf([*:0]const u8, ...) c_int;
extern fn fopen([*:0]const u8, [*:0]const u8) ?*anyopaque;
extern fn fseek(*anyopaque, c_long, c_int) c_int;
extern fn ftell(*anyopaque) c_long;
extern fn fclose(*anyopaque) c_int;
extern fn fread(*anyopaque, usize, usize, *anyopaque) usize;
pub extern fn getenv([*:0]const u8) ?[*:0]const u8;
pub extern fn atoi([*:0]const u8) c_int;
const Ts = extern struct { s: i64, n: i64 };
extern fn clock_gettime(c_int, *Ts) c_int;
pub fn now() f64 {
    var t: Ts = undefined;
    _ = clock_gettime(1, &t);
    return @as(f64, @floatFromInt(t.s)) + @as(f64, @floatFromInt(t.n)) * 1e-9;
}
const al = std.heap.page_allocator;
pub fn way(n: []const u8) [*:0]const u8 {
    const e: []const u8 = if (getenv("WELT")) |x| std.mem.span(x) else "";
    return (std.fmt.allocPrintSentinel(al, "ex{s}{s}/{s}", .{ if (e.len > 0) "-" else "", e, n }, 0) catch unreachable).ptr;
}
pub fn load(path: [*:0]const u8, max: usize) ![]u8 {
    const f = fopen(path, "rb") orelse return error.Datei;
    defer _ = fclose(f);
    _ = fseek(f, 0, 2);
    const n = @min(max, @as(usize, @intCast(ftell(f))));
    _ = fseek(f, 0, 0);
    const b = try al.alloc(u8, n);
    return b[0..fread(b.ptr, 1, n, f)];
}
fn read(a: std.mem.Allocator, path: [*:0]const u8) ![]u8 {
    const f = fopen(path, "rb") orelse return error.Datei;
    defer _ = fclose(f);
    _ = fseek(f, 0, 2);
    const b = try a.alloc(u8, @intCast(ftell(f)));
    _ = fseek(f, 0, 0);
    return b[0..fread(b.ptr, 1, b.len, f)];
}
/// Große Seiten belegen auch, was nie berührt wird; für lückenhaft benutzten Platz lieber kleine
pub fn thin(p: anytype) void {
    if (@import("builtin").os.tag != .linux) return;
    const b = std.mem.sliceAsBytes(p);
    const m = std.heap.page_size_min;
    const a = std.mem.alignForward(usize, @intFromPtr(b.ptr), m);
    const e = std.mem.alignBackward(usize, @intFromPtr(b.ptr) + b.len, m);
    if (e > a) _ = std.os.linux.madvise(@ptrFromInt(a), e - a, std.os.linux.MADV.NOHUGEPAGE);
}
const Maps = std.ArrayList([]align(std.heap.page_size_min) const u8);
/// Datei einblenden statt laden: das System liest, was gebraucht wird, und darf es jederzeit vergessen
fn show(a: std.mem.Allocator, m: *Maps, path: [*:0]const u8) ![]const u8 {
    if (@import("builtin").os.tag == .windows) return read(a, path);
    const f = std.c.open(path, .{ .CLOEXEC = true });
    if (f < 0) return error.Datei;
    defer _ = std.c.close(f);
    const n: usize = @intCast(std.c.lseek(f, 0, 2));
    if (n == 0) return error.Datei;
    const q = std.c.mmap(null, n, .{ .READ = true }, .{ .TYPE = .PRIVATE }, f, 0);
    if (q == std.c.MAP_FAILED) return error.Datei;
    const l = @as([*]align(std.heap.page_size_min) const u8, @ptrCast(@alignCast(q)))[0..n];
    try m.append(a, l);
    return l;
}
fn either(a: std.mem.Allocator, own: []const u8, all: []const u8, n: []const u8) ![]u8 {
    return read(a, try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ own, n }, 0)) catch read(a, try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ all, n }, 0));
}
pub const All = struct {
    maps: Maps,
    g: *gr.Graph,
    sys: *const sf.Sys,
    bt: *const bio.Table,
    cv: *const carve.Carvers,
    plan: *const w.Plan,
    d: *dt.Data,
    l: *ft.Loader,
    steps: []const ft.Step,
    world: *ort.World,
    own: []const u8 = "",
    all: []const u8 = "",
    pub fn close(q: *All) void {
        if (@import("builtin").os.tag == .windows) return;
        for (q.maps.items) |m| _ = std.c.munmap(@constCast(m.ptr), m.len);
    }
    /// eine weitere Datei der Welt
    pub fn text(q: *const All, a: std.mem.Allocator, n: []const u8) ![]u8 {
        return either(a, q.own, q.all, n);
    }
    pub fn init(aa: std.mem.Allocator, seed: i64) !All {
        return open(aa, std.fs.path.dirname(std.mem.span(way("x"))).?, "ex", seed);
    }
    /// `own`: was von Welt und Startwert abhängt, `all`: was für alle Welten gilt
    pub fn open(aa: std.mem.Allocator, own: []const u8, all: []const u8, seed: i64) !All {
        const Js = std.json.Value;
        const F = struct {
            a: std.mem.Allocator,
            own: []const u8,
            all: []const u8,
            m: *Maps,
            fn get(f: @This(), n: []const u8) ![]u8 {
                return either(f.a, f.own, f.all, n);
            }
            fn same(f: @This(), n: []const u8) ![]const u8 {
                return show(f.a, f.m, try std.fmt.allocPrintSentinel(f.a, "{s}/{s}", .{ f.all, n }, 0));
            }
            /// Aufnahmen: liegen da oder dort, wohin aufnahme.txt zeigt
            fn takes(f: @This()) ![]const u8 {
                const to = f.get("aufnahme.txt") catch return show(f.a, f.m, try std.fmt.allocPrintSentinel(f.a, "{s}/aufnahme.bin", .{f.own}, 0));
                return show(f.a, f.m, try std.fmt.allocPrintSentinel(f.a, "{s}", .{to}, 0));
            }
            fn json(f: @This(), n: []const u8) !Js {
                return std.json.parseFromSliceLeaky(Js, f.a, try f.same(n), .{});
            }
        };
        var maps: Maps = .empty;
        const f = F{ .a = aa, .own = own, .all = all, .m = &maps };
        // Die großen Listen lesen andere Fäden
        const Aside = struct {
            a: std.mem.Allocator,
            text: []const u8,
            r: anyerror!Js = error.Json,
            t: ?std.Thread = null,
            fn run(o: *@This()) void {
                o.r = std.json.parseFromSliceLeaky(Js, o.a, o.text, .{});
            }
            fn start(o: *@This()) void {
                o.t = std.Thread.spawn(.{}, run, .{o}) catch null;
                if (o.t == null) o.run();
            }
            fn wait(o: *@This()) anyerror!Js {
                if (o.t) |t| t.join();
                o.t = null;
                return o.r;
            }
        };
        var rules = Aside{ .a = aa, .text = try f.same("bau.json") };
        var builds = Aside{ .a = aa, .text = try f.same("bauten.json") };
        rules.start();
        defer _ = rules.wait() catch {};
        builds.start();
        defer _ = builds.wait() catch {};
        const g = try gr.parse(aa, try f.get("export.txt"));
        try g.readStates(aa, try f.get("states.txt"));
        const sys = try aa.create(sf.Sys);
        sys.* = try sf.Sys.init(aa, g);
        const js = try f.json("data.json");
        const cv = try aa.create(carve.Carvers);
        cv.* = try carve.Carvers.init(aa, g, js);
        var roots: std.ArrayList(u16) = .empty;
        try roots.append(aa, g.root("final"));
        for (g.rules.items) |r| if (r.t == .vein) try roots.append(aa, r.n[0]);
        const plan = try aa.create(w.Plan);
        plan.* = try w.Plan.init(aa, g, roots.items);
        const d = try dt.Data.init(aa, g, js, try f.get("states2.txt"), try f.get("rauschen.txt"));
        const lib = try bau.Lib.init(aa, d, try rules.wait(), try builds.wait(), try f.same("bauten.bin"), try f.same("drehung.bin"), try f.same("form.bin"));
        const l = try aa.create(ft.Loader);
        l.* = .{ .d = d, .al = aa, .lib = lib };
        defer l.join();
        const steps = try l.steps(try f.get("reihe.txt"));
        @import("bart.zig").setup();
        const world = try ort.World.init(l, seed, try auf.Lib.init(aa, d, try f.takes()));
        return .{ .maps = maps, .g = g, .sys = sys, .bt = try bio.Table.init(aa, g), .cv = cv, .plan = plan, .d = d, .l = l, .steps = steps, .world = world, .own = own, .all = all };
    }
};
