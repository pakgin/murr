const std = @import("std");
const zon = @import("build.zig.zon");
const brand = @import("src/brand.zig");
const ggml = @import("build/ggml.zig");
const macos_sdk = @import("build/macos_sdk.zig");
const transcribe = @import("build/transcribe.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filters = b.option([]const []const u8, "test-filter", "Run only tests whose name matches") orelse &.{};
    const families = b.option([]const u8, "families", "transcribe.cpp families compiled into the engine, comma-separated") orelse transcribe.default_families;
    const macos_sdk_path = b.option([]const u8, "macos-sdk", "macOS SDK directory (default: what xcrun --sdk macosx --show-sdk-path prints)");
    const metal = b.option(bool, "metal", "Run the engine on Apple GPUs with Metal (default: on for Apple silicon)") orelse
        (target.result.os.tag == .macos and target.result.cpu.arch == .aarch64);

    const daemon_options = b.addOptions();
    daemon_options.addOption([]const u8, "version", zon.version);
    const engine_options = b.addOptions();
    engine_options.addOption([]const u8, "version", zon.version);
    engine_options.addOption(bool, "metal", metal);
    const brand_module = b.createModule(.{ .root_source_file = b.path("src/brand.zig") });

    const daemon = b.addExecutable(.{
        .name = brand.name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "brand", .module = brand_module },
                .{ .name = "build_options", .module = daemon_options.createModule() },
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
                .{ .name = "build_options", .module = engine_options.createModule() },
            },
        }),
    });
    // Only the engine links transcribe.cpp and ggml (R1.3).
    const transcribe_cpp = b.dependency("transcribe_cpp", .{});
    const engine_libraries = [_]*std.Build.Step.Compile{
        transcribe.library(b, transcribe_cpp, target, optimize, families, metal),
        ggml.library(b, transcribe_cpp.path("ggml"), target, optimize, metal),
    };
    for (engine_libraries) |library| engine.root_module.linkLibrary(library);
    // For src/engine/abi_test.zig.
    for ([_][]const u8{ "transcribe.h", "transcribe/vad.h", "transcribe.abihash" }) |header| {
        engine.root_module.addAnonymousImport(header, .{ .root_source_file = transcribe_cpp.path(b.pathJoin(&.{ "include", header })) });
    }
    // For src/platform/macos/loop.zig.
    if (target.result.os.tag == .macos) daemon.root_module.linkFramework("CoreFoundation", .{});
    if (macos_sdk.find(b, target, macos_sdk_path)) |sdk| {
        for (engine_libraries ++ .{ engine, daemon }) |compile| macos_sdk.use(b, compile, sdk);
    }
    b.installArtifact(daemon);
    b.installArtifact(engine);

    const upstream_check = b.addRunArtifact(b.addExecutable(.{
        .name = "upstream_check",
        .root_module = b.createModule(.{ .root_source_file = b.path("build/upstream_check.zig"), .target = b.graph.host }),
    }));
    upstream_check.addDirectoryArg(transcribe_cpp.path(""));
    b.step("check-upstream", "Fail if transcribe.cpp's or ggml's CMake source lists differ from build/").dependOn(&upstream_check.step);

    const boundary_check = b.addRunArtifact(b.addExecutable(.{
        .name = "boundary_check",
        .root_module = b.createModule(.{ .root_source_file = b.path("build/boundary_check.zig"), .target = b.graph.host }),
    }));
    boundary_check.addArtifactArg(daemon);
    boundary_check.addDirectoryArg(b.path("src/engine"));
    boundary_check.addArg("root");
    boundary_check.addFileArg(daemon.root_module.root_source_file.?);
    for (daemon.root_module.getGraph().modules) |module| {
        for (module.import_table.keys(), module.import_table.values()) |name, imported| {
            const file = imported.root_source_file orelse continue;
            boundary_check.addArg(name);
            boundary_check.addFileArg(file);
        }
    }
    b.step("check-boundaries", "Fail if the daemon imports src/engine/ or links ggml, transcribe.cpp or C++").dependOn(&boundary_check.step);

    const test_step = b.step("test", "Run unit and integration tests");
    for ([_]*std.Build.Step.Compile{ daemon, engine }) |exe| {
        const tests = b.addTest(.{ .root_module = exe.root_module, .filters = test_filters });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
    for ([_][]const u8{ "build/transcribe.zig", "build/family_registry.zig", "build/metal_embed.zig", "build/upstream_check.zig", "build/boundary_check.zig" }) |path| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{ .root_source_file = b.path(path), .target = b.graph.host }),
            .filters = test_filters,
        });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}
