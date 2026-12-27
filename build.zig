const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const filters = b.option([]const []const u8, "test-filter", "Only run tests whose name contains this") orelse &.{};

    const zebu = b.addModule("zebu", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{
        .root_module = zebu,
        .filters = filters,
    });
    b.step("test", "Run the test suite").dependOn(&b.addRunArtifact(tests).step);

    const bench = b.addExecutable(.{
        .name = "zebu-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bench_main.zig"),
            .target = target,
            .optimize = .ReleaseFast,
        }),
    });
    b.step("bench", "Run the group-by benchmark binary").dependOn(&b.addRunArtifact(bench).step);
}
