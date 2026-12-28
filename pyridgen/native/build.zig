const std = @import("std");

/// libpyridgen: Weltgenerierung als Dienst, siehe dienst.zig
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 } } });
    const lib = b.addLibrary(.{
        .name = "pyridgen",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("dienst.zig"),
            .target = target,
            .optimize = b.option(std.builtin.OptimizeMode, "optimize", "Standard: ReleaseFast") orelse .ReleaseFast,
            .link_libc = true,
            .strip = true,
        }),
    });
    b.installArtifact(lib);
}
