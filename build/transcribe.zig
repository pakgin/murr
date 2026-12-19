//! transcribe.cpp compiled as its CMake build compiles the `transcribe` target
//! in src/CMakeLists.txt (ROADMAP.md section 7.3), with only the model families
//! named in `-Dfamilies`.

const std = @import("std");
const ggml = @import("ggml.zig");

/// The commit that tag v0.6.0, pinned in build.zig.zon, points to. CMake stamps
/// `git rev-parse --short HEAD` and falls back to "unknown" for a source archive.
/// The version is in include/transcribe.h.
const commit = "fcdf11c";

pub const default_families = "whisper,silero_vad";

/// The directories in src/arch/. Each name is also the family's C++ namespace.
const Family = enum {
    canary,
    canary_qwen,
    cohere,
    cohere_v2,
    ecapa_tdnn,
    funasr_nano,
    gigaam,
    granite,
    granite5_ctc,
    granite_nar,
    medasr,
    moonshine,
    moonshine_streaming,
    moss,
    nemotron3_diar,
    parakeet,
    qwen3_asr,
    sava,
    sensevoice,
    silero_vad,
    smart_turn,
    sortformer,
    voxtral,
    voxtral_realtime,
    whisper,
};

/// The encoders families share, one source file each under src/.
const Encoder = enum {
    causal_lm,
    conformer,
    granite_conformer,
    sanm,

    fn file(encoder: Encoder) []const u8 {
        return switch (encoder) {
            .causal_lm => "causal_lm/causal_lm.cpp",
            .conformer => "conformer/conformer.cpp",
            .granite_conformer => "granite_conformer/shaw_attn.cpp",
            .sanm => "sanm/sanm.cpp",
        };
    }
};

const Sources = struct {
    /// Under src/arch/<family>/, in src/CMakeLists.txt's order.
    files: []const []const u8,
    encoders: []const Encoder = &.{},
    /// Other families whose code this family's code calls.
    families: []const Family = &.{},
    /// Files CMake compiles with `-ffp-contract=off`: they reproduce PyTorch's
    /// float arithmetic bit for bit, so multiplies and adds must not fuse.
    exact_float_files: []const []const u8 = &.{},
};

const family_sources: std.EnumArray(Family, Sources) = .init(.{
    .canary = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.conformer} },
    .canary_qwen = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{ .causal_lm, .conformer } },
    .cohere = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.conformer} },
    .cohere_v2 = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp", "longform.cpp", "text.cpp", "align.cpp" }, .encoders = &.{.conformer} },
    .ecapa_tdnn = .{ .files = &.{ "graph.cpp", "model.cpp", "weights.cpp" } },
    .funasr_nano = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp", "adaptor.cpp" }, .encoders = &.{ .causal_lm, .conformer, .sanm } },
    .gigaam = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp", "mel.cpp" }, .encoders = &.{.conformer} },
    .granite = .{ .files = &.{ "model.cpp", "diarize.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "projector.cpp", "decoder.cpp" }, .encoders = &.{ .causal_lm, .conformer, .granite_conformer } },
    .granite5_ctc = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{ .conformer, .granite_conformer } },
    .granite_nar = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "projector.cpp", "decoder.cpp" }, .encoders = &.{ .conformer, .granite_conformer } },
    .medasr = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp" }, .encoders = &.{.conformer} },
    .moonshine = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.conformer} },
    .moonshine_streaming = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.conformer} },
    .moss = .{ .files = &.{ "model.cpp", "capabilities.cpp", "diarize.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{ .causal_lm, .conformer } },
    .nemotron3_diar = .{ .files = &.{ "model.cpp", "weights.cpp" }, .exact_float_files = &.{"stream.cpp"} },
    .parakeet = .{ .files = &.{ "model.cpp", "longform.cpp", "multitalker.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.conformer}, .families = &.{.sortformer} },
    .qwen3_asr = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{.causal_lm} },
    .sava = .{ .files = &.{ "graph.cpp", "model.cpp", "weights.cpp" } },
    .sensevoice = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp" }, .encoders = &.{ .conformer, .sanm } },
    .silero_vad = .{ .files = &.{ "decoder.cpp", "encoder.cpp", "model.cpp", "weights.cpp" } },
    .smart_turn = .{ .files = &.{"model.cpp"}, .families = &.{.whisper} },
    .sortformer = .{ .files = &.{ "model.cpp", "stream.cpp", "weights.cpp" }, .encoders = &.{.conformer}, .families = &.{.parakeet} },
    .voxtral = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{ .causal_lm, .conformer } },
    .voxtral_realtime = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp" }, .encoders = &.{ .causal_lm, .conformer } },
    .whisper = .{ .files = &.{ "model.cpp", "capabilities.cpp", "weights.cpp", "encoder.cpp", "decoder.cpp", "bin_load.cpp", "public.cpp" }, .encoders = &.{.conformer} },
});

/// The family registry, which build/family_registry.zig rewrites.
const registry_file = "transcribe-arch.cpp";
/// Vendored miniz, the deflate compressor behind Whisper's compression-ratio check.
const miniz_file = "third_party/miniz/miniz.c";

/// src/*.cpp in src/CMakeLists.txt's order, without `registry_file`.
const core_files: []const []const u8 = &.{
    "transcribe.cpp",              "transcribe-asr.cpp",          "transcribe-diarize.cpp",
    "transcribe-langid.cpp",       "transcribe-vad.cpp",          "transcribe-turn.cpp",
    "transcribe-loader.cpp",       "transcribe-meta.cpp",         "transcribe-kaldi-fbank.cpp",
    "transcribe-mel.cpp",          "transcribe-model.cpp",        "transcribe-tokenizer.cpp",
    "transcribe-prompting.cpp",    "transcribe-phrase-boost.cpp", "transcribe-unicode.cpp",
    "transcribe-unicode-data.cpp", "transcribe-debug.cpp",        "transcribe-env.cpp",
    "transcribe-flash-policy.cpp", "transcribe-backend.cpp",      "transcribe-load-common.cpp",
    "transcribe-mmap.cpp",         "transcribe-weights-util.cpp", "transcribe-bin-loader.cpp",
    "transcribe-batch-util.cpp",
};

/// Every src/ file that this build compiles for some `-Dfamilies`, with
/// `registry_file`, which it compiles rewritten. build/upstream_check.zig
/// compares the list with src/CMakeLists.txt.
pub const upstream_compiled: []const []const u8 = blk: {
    @setEvalBranchQuota(10_000);
    var files: []const []const u8 = core_files ++ .{ registry_file, miniz_file };
    for (std.enums.values(Encoder)) |encoder| files = files ++ .{encoder.file()};
    for (std.enums.values(Family)) |family| {
        const sources = family_sources.get(family);
        for (sources.files ++ sources.exact_float_files) |file| files = files ++ .{"arch/" ++ @tagName(family) ++ "/" ++ file};
    }
    break :blk files;
};

/// transcribe.cpp's model loader reads legacy `.bin` files through these
/// families whatever the registry holds, so every `-Dfamilies` list needs them.
const loader_families = [_]Family{ .whisper, .silero_vad };

const valid_names = blk: {
    var names: []const u8 = "";
    for (std.meta.fieldNames(Family), 0..) |name, index| names = names ++ (if (index == 0) "" else ", ") ++ name;
    break :blk names;
};

const Selection = union(enum) {
    families: std.EnumSet(Family),
    /// Why the list can't link, for the user.
    invalid: []const u8,
};

/// Parses `-Dfamilies`, a comma-separated list. Every family the core or a
/// listed family calls must be listed too, so the list is exactly what the
/// engine holds. The message is allocated in `arena`.
fn selectFamilies(arena: std.mem.Allocator, option: []const u8) error{OutOfMemory}!Selection {
    var families: std.EnumSet(Family) = .empty;
    var names = std.mem.tokenizeScalar(u8, option, ',');
    while (names.next()) |name| {
        const family = std.meta.stringToEnum(Family, name) orelse return .{ .invalid = try std.fmt.allocPrint(
            arena,
            "-Dfamilies: unknown family '{s}'. Valid families: {s}",
            .{ name, valid_names },
        ) };
        families.insert(family);
    }
    for (loader_families) |needed| {
        if (!families.contains(needed)) return .{ .invalid = try std.fmt.allocPrint(
            arena,
            "-Dfamilies: add {t}, which transcribe.cpp's model loader calls",
            .{needed},
        ) };
    }
    var listed = families.iterator();
    while (listed.next()) |family| {
        for (family_sources.get(family).families) |needed| {
            if (!families.contains(needed)) return .{ .invalid = try std.fmt.allocPrint(
                arena,
                "-Dfamilies: add {t}, which {t} calls",
                .{ needed, family },
            ) };
        }
    }
    return .{ .families = families };
}

/// Returns the static library. `package` is the transcribe.cpp dependency.
/// The engine links ggml's library as well.
pub fn library(
    b: *std.Build,
    package: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    families_option: []const u8,
    with_metal: bool,
) *std.Build.Step.Compile {
    const module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
        // CMake builds it without sanitizers unless TRANSCRIBE_SANITIZE is on.
        .sanitize_c = .off,
    });
    const lib = b.addLibrary(.{ .name = "transcribe", .root_module = module });
    const families = switch (selectFamilies(b.allocator, families_option) catch @panic("OOM")) {
        .families => |families| families,
        .invalid => |message| {
            lib.step.dependOn(&b.addFail(message).step);
            return lib;
        },
    };

    module.addIncludePath(package.path("include"));
    module.addIncludePath(package.path("src"));
    module.addIncludePath(package.path("ggml/include"));
    // The definitions src/CMakeLists.txt gives the target. TRANSCRIBE_BUILD and
    // TRANSCRIBE_STATIC only choose Windows DLL attributes.
    module.addCMacro("TRANSCRIBE_COMMIT", "\"" ++ commit ++ "\"");
    for ([_][]const u8{ "MINIZ_NO_INFLATE_APIS", "MINIZ_NO_STDIO", "MINIZ_NO_TIME", "MINIZ_NO_ZLIB_COMPATIBLE_NAMES" }) |name| {
        module.addCMacro(name, "");
    }
    if (target.result.os.tag == .macos) {
        // The mel frontend uses Accelerate on every Apple build, and CMake sets
        // TRANSCRIBE_HAS_BLAS there so the decoders use its cblas too.
        module.addCMacro("TRANSCRIBE_HAS_BLAS", "1");
        module.linkFramework("Accelerate", .{});
    }
    // Lets the loader ask a Metal backend whether its GPU has simdgroup matrix
    // multiply, and keep ggml-metal's overlapped command buffer commits.
    if (with_metal) module.addCMacro("TRANSCRIBE_HAS_METAL", "1");

    const src = package.path("src");
    ggml.addGroup(b, module, src, .{ .cpp = core_files });
    // miniz is third-party C; CMake silences its warnings.
    ggml.addGroup(b, module, src, .{ .c = &.{miniz_file}, .flags = &.{"-w"} });
    var encoders: std.EnumSet(Encoder) = .empty;
    var listed = families.iterator();
    while (listed.next()) |family| {
        const sources = family_sources.get(family);
        const dir = src.path(b, b.fmt("arch/{t}", .{family}));
        ggml.addGroup(b, module, dir, .{ .cpp = sources.files });
        ggml.addGroup(b, module, dir, .{ .cpp = sources.exact_float_files, .flags = &.{"-ffp-contract=off"} });
        for (sources.encoders) |encoder| encoders.insert(encoder);
    }
    var shared = encoders.iterator();
    while (shared.next()) |encoder| ggml.addGroup(b, module, src, .{ .cpp = &.{encoder.file()} });

    const generator = b.addRunArtifact(b.addExecutable(.{
        .name = "family_registry",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/family_registry.zig"),
            .target = b.graph.host,
        }),
    }));
    generator.addFileArg(src.path(b, registry_file));
    const registry = generator.addOutputFileArg(registry_file);
    listed = families.iterator();
    while (listed.next()) |family| generator.addArg(@tagName(family));
    ggml.addGroup(b, module, registry.dirname(), .{ .cpp = &.{registry_file} });
    return lib;
}

test "families option lists exactly what the engine links" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const default = try selectFamilies(arena, default_families);
    try std.testing.expectEqual(std.EnumSet(Family).initMany(&.{ .whisper, .silero_vad }), default.families);

    const parakeet = try selectFamilies(arena, "whisper,silero_vad,parakeet,sortformer,parakeet");
    try std.testing.expectEqual(std.EnumSet(Family).initMany(&.{ .whisper, .silero_vad, .parakeet, .sortformer }), parakeet.families);

    const unknown = try selectFamilies(arena, "whisper,silero_vad,whisperx");
    try std.testing.expectStringStartsWith(unknown.invalid, "-Dfamilies: unknown family 'whisperx'. Valid families: canary, canary_qwen,");
    try std.testing.expectEqualStrings("-Dfamilies: add silero_vad, which transcribe.cpp's model loader calls", (try selectFamilies(arena, "whisper")).invalid);
    try std.testing.expectEqualStrings("-Dfamilies: add sortformer, which parakeet calls", (try selectFamilies(arena, "whisper,silero_vad,parakeet")).invalid);
}
