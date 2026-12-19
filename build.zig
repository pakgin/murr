const std = @import("std");
const zon = @import("build.zig.zon");
const brand = @import("src/brand.zig");
const ggml = @import("build/ggml.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filters = b.option([]const []const u8, "test-filter", "Run only tests whose name matches") orelse &.{};

    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    const build_options = options.createModule();
    const brand_module = b.createModule(.{ .root_source_file = b.path("src/brand.zig") });

    const daemon = b.addExecutable(.{
        .name = brand.name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "brand", .module = brand_module },
                .{ .name = "build_options", .module = build_options },
            },
        }),
    });
    const engine = b.addExecutable(.{
        .name = brand.engine_name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/engine/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "brand", .module = brand_module },
                .{ .name = "build_options", .module = build_options },
            },
        }),
    });
    // Only the engine links ggml (R1.3).
    const transcribe_cpp = b.dependency("transcribe_cpp", .{});
    engine.root_module.linkLibrary(ggml.library(b, transcribe_cpp.path("ggml"), target, optimize));
    b.installArtifact(daemon);
    b.installArtifact(engine);

    const test_step = b.step("test", "Run unit and integration tests");
    for ([_]*std.Build.Step.Compile{ daemon, engine }) |exe| {
        const tests = b.addTest(.{ .root_module = exe.root_module, .filters = test_filters });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}
