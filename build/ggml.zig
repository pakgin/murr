//! ggml from transcribe.cpp's vendored copy, compiled as transcribe.cpp's CMake
//! build compiles it (ROADMAP.md section 7.3): the `ggml-base`, `ggml`,
//! `ggml-cpu` and, with `-Dmetal`, `ggml-metal` targets in one static library,
//! with llamafile's tinyBLAS on, OpenMP off, Accelerate on macOS, and the Metal
//! kernels embedded.

const std = @import("std");

/// `GGML_VERSION_*` in ggml/CMakeLists.txt and the `sha` in ggml/UPSTREAM, for
/// the transcribe.cpp tag pinned in build.zig.zon.
const version = .{ .major = 1, .minor = 1, .patch = 0 };
const commit = "2ca3266";

/// One CMake target, or part of one: its sources under a root directory and its own flags.
pub const Group = struct {
    c: []const []const u8 = &.{},
    cpp: []const []const u8 = &.{},
    objc: []const []const u8 = &.{},
    flags: []const []const u8 = &.{},
};

/// `ggml-base` in ggml/src/CMakeLists.txt.
const base: Group = .{
    .c = &.{ "ggml.c", "ggml-alloc.c", "ggml-quants.c" },
    .cpp = &.{ "ggml.cpp", "ggml-backend.cpp", "ggml-backend-meta.cpp", "ggml-opt.cpp", "ggml-threading.cpp", "gguf.cpp" },
};

/// `ggml`, the backend registry. `GGML_USE_CPU` and `GGML_USE_METAL` register
/// the backends compiled in.
const registry: Group = .{ .cpp = &.{ "ggml-backend-dl.cpp", "ggml-backend-reg.cpp" } };
const registry_flags = [_][]const u8{"-DGGML_USE_CPU"};
const registry_flags_metal = registry_flags ++ [_][]const u8{"-DGGML_USE_METAL"};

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

/// `ggml-metal` in ggml/src/ggml-metal/CMakeLists.txt, with
/// `GGML_METAL_EMBED_LIBRARY`, ggml's default when Metal is on. ggml's CMake
/// doesn't enable Objective-C, so it compiles the `.m` files with the C flags.
const metal: Group = .{
    .cpp = &.{
        "ggml-metal/ggml-metal.cpp",        "ggml-metal/ggml-metal-device.cpp", "ggml-metal/ggml-metal-common.cpp",
        "ggml-metal/ggml-metal-fusion.cpp", "ggml-metal/ggml-metal-ops.cpp",    "ggml-metal/ggml-metal-tuning.cpp",
    },
    .objc = &.{ "ggml-metal/ggml-metal-device.m", "ggml-metal/ggml-metal-context.m" },
    .flags = &.{"-DGGML_METAL_EMBED_LIBRARY"},
};

/// `METALLIB_KERNEL_SOURCES` in ggml/src/ggml-metal/CMakeLists.txt: the kernels
/// in ggml-metal/kernels/ that build/metal_embed.zig embeds. ggml-metal-device.m
/// declares a symbol pair for each, so a missing name fails the link.
const metal_kernels = [_][]const u8{
    "fa_aux",      "fa_f16",          "fa_f32",     "fa_q4_0",    "fa_q4_1",     "fa_q5_0",       "fa_q5_1",
    "fa_q8_0",     "fa_tensor",       "fa_vec_f16", "fa_vec_f32", "fa_vec_q4_0", "fa_vec_q4_1",   "fa_vec_q5_0",
    "fa_vec_q5_1", "fa_vec_q8_0",     "mul_mv",     "mul_mv_mma", "mul_mm",      "mul_mm_tensor", "quantize",
    "softmax",     "norm",            "unary",      "binbcast",   "reduce",      "tri",           "ssm",
    "wkv",         "gated_delta_net", "solve_tri",  "rope",       "conv",        "upscale",       "argsort",
    "pool",        "misc",
};

/// Every ggml/src file that this build compiles for some target and option.
/// build/upstream_check.zig compares the list with ggml's CMake.
pub const upstream_compiled: []const []const u8 = blk: {
    var files: []const []const u8 = &.{};
    for ([_]Group{ base, registry, cpu, cpu_arm, cpu_x86, metal }) |group| files = files ++ group.c ++ group.cpp ++ group.objc;
    for (metal_kernels) |kernel| files = files ++ .{"ggml-metal/kernels/" ++ kernel ++ ".metal"};
    break :blk files;
};

/// The ggml/src files ggml's CMake lists that this build never compiles.
pub const upstream_skipped: []const []const u8 = &.{
    // CPU architectures murr doesn't target, with SpacemiT's RISC-V kernels.
    "ggml-cpu/arch/powerpc/quants.c",
    "ggml-cpu/arch/loongarch/quants.c",
    "ggml-cpu/arch/riscv/quants.c",
    "ggml-cpu/arch/riscv/repack.cpp",
    "ggml-cpu/spacemit/ime.cpp",
    "ggml-cpu/spacemit/spine_mem_pool.cpp",
    "ggml-cpu/spacemit/repack.cpp",
    "ggml-cpu/spacemit/ime_env.cpp",
    "ggml-cpu/spacemit/rvv_kernels.cpp",
    "ggml-cpu/spacemit/ime1_kernels.cpp",
    "ggml-cpu/spacemit/ime2_kernels.cpp",
    "ggml-cpu/arch/s390/quants.c",
    "ggml-cpu/arch/s390/repack.cpp",
    "ggml-cpu/arch/wasm/quants.c",
    // KleidiAI, which GGML_CPU_KLEIDIAI leaves off by default.
    "ggml-cpu/kleidiai/kleidiai.cpp",
    "ggml-cpu/kleidiai/kernels.cpp",
};

/// Returns the static library. `ggml_dir` is the `ggml/` directory of the
/// transcribe.cpp package.
pub fn library(
    b: *std.Build,
    ggml_dir: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    with_metal: bool,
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
    addGroup(b, module, src, base);
    addGroup(b, module, src, .{ .cpp = registry.cpp, .flags = if (with_metal) &registry_flags_metal else &registry_flags });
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
    if (with_metal) {
        if (target.result.os.tag != .macos) {
            lib.step.dependOn(&b.addFail("-Dmetal needs a macOS target").step);
            return lib;
        }
        addGroup(b, module, src, metal);
        module.linkFramework("Foundation", .{});
        module.linkFramework("Metal", .{});
        const embed = b.addRunArtifact(b.addExecutable(.{
            .name = "metal_embed",
            .root_module = b.createModule(.{
                .root_source_file = b.path("build/metal_embed.zig"),
                .target = b.graph.host,
            }),
        }));
        embed.addDirectoryArg(src);
        const kernels = embed.addOutputFileArg("ggml-metal-embed.s");
        embed.addArgs(&metal_kernels);
        module.addAssemblyFile(kernels);
    }
    return lib;
}

/// Adds the group's sources with the language standards transcribe.cpp's top-level
/// CMakeLists.txt sets for every target, ggml's included: C11 and C++17, with
/// `CMAKE_CXX_EXTENSIONS OFF` and CMake's default GNU extensions for C.
/// Objective-C gets the C standard.
pub fn addGroup(b: *std.Build, module: *std.Build.Module, root: std.Build.LazyPath, group: Group) void {
    for ([_]struct { []const []const u8, []const u8 }{
        .{ group.c, "-std=gnu11" },
        .{ group.cpp, "-std=c++17" },
        .{ group.objc, "-std=gnu11" },
    }) |pair| {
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
