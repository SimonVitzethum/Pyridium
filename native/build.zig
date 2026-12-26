const std = @import("std");

//   zig build          libpyridium.so (Oberfläche und Ausgabe) und libpyridium_world.so (Pyrit und die
//                      Brücke zu Minecraft); mit -Dtarget=x86_64-windows-gnu die DLLs für Windows
//   zig build test     Tests ohne GPU

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "debug, safe, fast (Vorgabe) oder small") orelse .fast;

    // ---------------------------------------------------- Oberfläche: Zig -> LLVM-IR -> PTX
    const nvptx = b.resolveTargetQuery(.{ .cpu_arch = .nvptx64, .os_tag = .cuda, .cpu_model = .{ .explicit = &std.Target.nvptx.cpu.sm_75 } });
    const kernels = b.addObject(.{ .name = "gui_kernels", .root_module = b.createModule(.{ .root_source_file = b.path("gui/kernels.zig"), .target = nvptx, .optimize = .fast }) });
    // Zig stellt Exporte als LLVM-Alias dar; NVPTX erlaubt keine Aliasse auf Kernel
    const fixup = b.addExecutable(.{ .name = "ptx_fixup", .root_module = b.createModule(.{ .root_source_file = b.path("gui/ptx_fixup.zig"), .target = b.graph.host, .optimize = .debug }) });
    const run = b.addRunArtifact(fixup);
    run.addFileArg(kernels.getEmittedLlvmIr());
    const ir = run.addOutputFileArg("gui.ll");
    const cc = b.addSystemCommand(&.{ b.graph.zig_exe, "cc", "-target", "nvptx64-cuda", "-mcpu=sm_75", "-O3", "-S", "-Wno-unused-command-line-argument" });
    cc.addFileArg(ir);
    cc.addArg("-o");
    const gui = b.createModule(.{ .root_source_file = b.path("gui/root.zig"), .target = target, .optimize = optimize, .link_libc = true });
    gui.addAnonymousImport("pyridium_ptx", .{ .root_source_file = cc.addOutputFileArg("gui.ptx") });
    b.installArtifact(b.addLibrary(.{ .name = "pyridium", .root_module = gui, .linkage = .dynamic }));

    // ---------------------------------------------------- Welt: Pyrit, sein PTX geht nur durch den Präprozessor
    const pyrit = b.createModule(.{ .root_source_file = b.path("renderer/src/root.zig"), .target = target, .optimize = optimize, .link_libc = true });
    for (0..16) |i| { // je Fähigkeit ein Bit, siehe Gpu.enable
        var defines: [6][]const u8 = undefined;
        defines[0] = "-DRAYS";
        defines[1] = "-DSPLIT";
        var n: usize = 2;
        for ([_][]const u8{ "-DTEXTURES", "-DMOVERS", "-DGLASS", "-DDUST" }, 0..) |d, k| if (i >> @intCast(k) & 1 != 0) {
            defines[n] = d;
            n += 1;
        };
        pyrit.addAnonymousImport(b.fmt("rays{d}_ptx", .{i}), .{ .root_source_file = preprocess(b, "pyrit.ptx.S", defines[0..n], b.fmt("rays{d}.ptx", .{i})) });
    }
    pyrit.addAnonymousImport("image_ptx", .{ .root_source_file = preprocess(b, "pyrit.ptx.S", &.{"-DIMAGE"}, "image.ptx") });
    pyrit.addAnonymousImport("field_ptx", .{ .root_source_file = preprocess(b, "field.ptx.S", &.{}, "field.ptx") });
    const world = b.createModule(.{ .root_source_file = b.path("world/world.zig"), .target = target, .optimize = optimize, .link_libc = true });
    world.addImport("pyrit", pyrit);
    b.installArtifact(b.addLibrary(.{ .name = "pyridium_world", .root_module = world, .linkage = .dynamic }));

    // ---------------------------------------------------- Tests
    const tests = b.step("test", "Tests ohne GPU");
    for ([_][]const u8{ "world/files.zig", "world/regions.zig", "world/cache.zig", "world/crowd.zig" }) |path| {
        const m = b.createModule(.{ .root_source_file = b.path(path), .target = target, .optimize = optimize, .link_libc = true });
        m.addImport("pyrit", pyrit);
        tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
    }
}
fn preprocess(b: *std.Build, file: []const u8, defines: []const []const u8, name: []const u8) std.Build.LazyPath {
    const cpp = b.addSystemCommand(&.{ b.graph.zig_exe, "cc", "-E", "-P", "-undef", "-nostdinc", "-x", "c" });
    cpp.addArgs(defines);
    cpp.addFileArg(b.path(b.fmt("renderer/src/{s}", .{file})));
    cpp.addArg("-o");
    return cpp.addOutputFileArg(name);
}
