//! ggml from transcribe.cpp's vendored copy, compiled as transcribe.cpp's CMake
//! build compiles it for the CPU backend (ROADMAP.md section 7.3): the
//! `ggml-base`, `ggml` and `ggml-cpu` targets in one static library, with
//! llamafile's tinyBLAS on, OpenMP off, and Accelerate on macOS.

const std = @import("std");

/// `GGML_VERSION_*` in ggml/CMakeLists.txt and the `sha` in ggml/UPSTREAM, for
/// the transcribe.cpp tag pinned in build.zig.zon.
const version = .{ .major = 1, .minor = 1, .patch = 0 };
const commit = "2ca3266";

/// One CMake target, or part of one: its sources under a root directory and its own flags.
pub const Group = struct {
    c: []const []const u8 = &.{},
    cpp: []const []const u8 = &.{},
    flags: []const []const u8 = &.{},
};

/// `ggml-base` in ggml/src/CMakeLists.txt.
const base: Group = .{
    .c = &.{ "ggml.c", "ggml-alloc.c", "ggml-quants.c" },
    .cpp = &.{ "ggml.cpp", "ggml-backend.cpp", "ggml-backend-meta.cpp", "ggml-opt.cpp", "ggml-threading.cpp", "gguf.cpp" },
};

/// `ggml`, the backend registry. `GGML_USE_CPU` registers the compiled-in CPU backend.
const registry: Group = .{
    .cpp = &.{ "ggml-backend-dl.cpp", "ggml-backend-reg.cpp" },
    .flags = &.{"-DGGML_USE_CPU"},
};

/// `ggml-cpu` in ggml/src/ggml-cpu/CMakeLists.txt. Its groups get `cpu_flags`, or `cpu_flags_accelerate` on macOS.
const cpu: Group = .{
    .c = &.{ "ggml-cpu/ggml-cpu.c", "ggml-cpu/quants.c" },
    .cpp = &.{
        "ggml-cpu/ggml-cpu.cpp",        "ggml-cpu/repack.cpp",             "ggml-cpu/hbm.cpp",
        "ggml-cpu/traits.cpp",          "ggml-cpu/amx/amx.cpp",            "ggml-cpu/amx/mmq.cpp",
        "ggml-cpu/tiled/tiled.cpp",     "ggml-cpu/tiled/tiled-kernel.cpp", "ggml-cpu/binary-ops.cpp",
        "ggml-cpu/unary-ops.cpp",       "ggml-cpu/vec.cpp",                "ggml-cpu/ops.cpp",
        "ggml-cpu/llamafile/sgemm.cpp",
    },
};
const cpu_arm: Group = .{ .c = &.{"ggml-cpu/arch/arm/quants.c"}, .cpp = &.{"ggml-cpu/arch/arm/repack.cpp"} };
const cpu_x86: Group = .{ .c = &.{"ggml-cpu/arch/x86/quants.c"}, .cpp = &.{"ggml-cpu/arch/x86/repack.cpp"} };

/// `GGML_LLAMAFILE`, which transcribe.cpp forces on, and `GGML_CPU_REPACK` and,
/// on Apple, `GGML_ACCELERATE`, which are ggml's defaults.
const cpu_flags = [_][]const u8{ "-DGGML_USE_LLAMAFILE", "-DGGML_USE_CPU_REPACK" };
const cpu_flags_accelerate = cpu_flags ++ [_][]const u8{ "-DGGML_USE_ACCELERATE", "-DACCELERATE_NEW_LAPACK", "-DACCELERATE_LAPACK_ILP64" };

/// Returns the static library. `ggml_dir` is the `ggml/` directory of the
/// transcribe.cpp package.
pub fn library(
    b: *std.Build,
    ggml_dir: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    const module = b.createModule(.{
        .target = cpuTarget(b, target),
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
        // ggml trips UBSan in Debug builds; CMake builds it without sanitizers too.
        .sanitize_c = .off,
    });
    const lib = b.addLibrary(.{ .name = "ggml", .root_module = module });

    module.addIncludePath(ggml_dir.path(b, "include"));
    module.addIncludePath(ggml_dir.path(b, "src"));
    module.addIncludePath(ggml_dir.path(b, "src/ggml-cpu"));
    module.addConfigHeader(b.addConfigHeader(.{
        .style = .{ .cmake = ggml_dir.path(b, "src/ggml-version.h.in") },
        .include_path = "ggml-version.h",
    }, .{
        .GGML_VERSION = std.fmt.comptimePrint("{d}.{d}.{d}", .{ version.major, version.minor, version.patch }),
        .GGML_BUILD_COMMIT = commit,
        .GGML_VERSION_MAJOR = version.major,
        .GGML_VERSION_MINOR = version.minor,
        .GGML_VERSION_PATCH = version.patch,
    }));

    // Definitions ggml/src/CMakeLists.txt adds to every target in the directory.
    module.addCMacro("GGML_SCHED_MAX_COPIES", "4");
    module.addCMacro("_XOPEN_SOURCE", "600");
    switch (target.result.os.tag) {
        .linux => module.addCMacro("_GNU_SOURCE", ""),
        .macos => module.addCMacro("_DARWIN_C_SOURCE", ""),
        else => {},
    }

    const src = ggml_dir.path(b, "src");
    for ([_]Group{ base, registry }) |group| addGroup(b, module, src, group);
    const cpu_arch: Group = switch (target.result.cpu.arch) {
        .aarch64 => cpu_arm,
        .x86_64 => cpu_x86,
        else => |arch| {
            lib.step.dependOn(&b.addFail(b.fmt("ggml: no CPU backend sources for {t}", .{arch})).step);
            return lib;
        },
    };
    const accelerate = target.result.os.tag == .macos;
    if (accelerate) module.linkFramework("Accelerate", .{});
    for ([_]Group{ cpu, cpu_arch }) |group| addGroup(b, module, src, .{
        .c = group.c,
        .cpp = group.cpp,
        .flags = if (accelerate) &cpu_flags_accelerate else &cpu_flags,
    });
    return lib;
}

/// Adds the group's sources with the language standards transcribe.cpp's top-level
/// CMakeLists.txt sets for every target, ggml's included: C11 and C++17, with
/// `CMAKE_CXX_EXTENSIONS OFF` and CMake's default GNU extensions for C.
pub fn addGroup(b: *std.Build, module: *std.Build.Module, root: std.Build.LazyPath, group: Group) void {
    for ([_]struct { []const []const u8, []const u8 }{ .{ group.c, "-std=gnu11" }, .{ group.cpp, "-std=c++17" } }) |pair| {
        const files, const std_flag = pair;
        if (files.len == 0) continue;
        module.addCSourceFiles(.{
            .root = root,
            .files = files,
            .flags = std.mem.concat(b.allocator, []const u8, &.{ &.{std_flag}, group.flags }) catch @panic("OOM"),
        });
    }
}

/// On Apple silicon ggml is always built for the baseline CPU, the M1, whatever
/// `-Dcpu` says. Tuning for an M2 or newer enables i8mm, ggml then compiles
/// tinyBLAS out, and CPU inference runs 1.2 to 2.1 times slower (transcribe.cpp
/// issue 194; its CMake turns `GGML_NATIVE` off there). The engine test on
/// `ggml_cpu_has_matmul_int8` pins this.
fn cpuTarget(b: *std.Build, target: std.Build.ResolvedTarget) std.Build.ResolvedTarget {
    if (target.result.cpu.arch != .aarch64 or !target.result.os.tag.isDarwin()) return target;
    var query = target.query;
    query.cpu_model = .baseline;
    query.cpu_features_add = .empty;
    query.cpu_features_sub = .empty;
    return b.resolveTargetQuery(query);
}
