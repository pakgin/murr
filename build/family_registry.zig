//! Rewrites transcribe.cpp's `src/transcribe-arch.cpp` so that its registry
//! lists only the families named on the command line, and the engine links
//! only those families (ROADMAP.md section 7.3). build/transcribe.zig runs it:
//!
//!     family_registry <transcribe-arch.cpp> <output> <family>...

const std = @import("std");

/// Upstream's file is about 8 KiB.
const source_max_bytes = 1024 * 1024;

const registry_open = "static const Arch * const k_archs[] = {\n";

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4) {
        std.log.err("usage: family_registry <transcribe-arch.cpp> <output> <family>...", .{});
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const upstream = try cwd.readFileAlloc(init.io, args[1], init.gpa, .limited(source_max_bytes));
    defer init.gpa.free(upstream);
    const registry = registrySource(init.gpa, upstream, args[3..]) catch |err| switch (err) {
        error.RegistryNotFound => {
            std.log.err("{s}: expected one `{s}` array to rewrite", .{ args[1], registry_open[0 .. registry_open.len - 1] });
            return 1;
        },
        error.OutOfMemory => return err,
    };
    defer init.gpa.free(registry);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = registry });
    return 0;
}

/// Returns `upstream` with the entries of its `k_archs` array replaced by one
/// `&<family>::arch,` line per family. The extern declarations of the other
/// families stay: a declaration nothing uses links nothing. The caller owns
/// the returned memory.
fn registrySource(
    gpa: std.mem.Allocator,
    upstream: []const u8,
    families: []const [:0]const u8,
) error{ RegistryNotFound, OutOfMemory }![]u8 {
    const open = std.mem.indexOf(u8, upstream, registry_open) orelse return error.RegistryNotFound;
    const entries_start = open + registry_open.len;
    if (std.mem.indexOfPos(u8, upstream, entries_start, registry_open) != null) return error.RegistryNotFound;
    const close = std.mem.indexOfPos(u8, upstream, entries_start, "};") orelse return error.RegistryNotFound;
    // The line that closes the array keeps its indentation.
    const entries_end = (std.mem.lastIndexOfScalar(u8, upstream[0..close], '\n') orelse return error.RegistryNotFound) + 1;

    var source: std.ArrayList(u8) = .empty;
    errdefer source.deinit(gpa);
    try source.appendSlice(gpa, upstream[0..entries_start]);
    for (families) |family| try source.print(gpa, "        &{s}::arch,\n", .{family});
    try source.appendSlice(gpa, upstream[entries_end..]);
    return source.toOwnedSlice(gpa);
}

/// The shape of upstream's registry, cut down to three families.
const upstream_excerpt =
    \\namespace whisper {
    \\extern const Arch arch;
    \\}
    \\
    \\const Arch * find_arch(const char * name) {
    \\    static const Arch * const k_archs[] = {
    \\        &parakeet::arch,     &whisper::arch,
    \\        &silero_vad::arch,
    \\    };
    \\    constexpr size_t k_n = sizeof(k_archs) / sizeof(k_archs[0]);
    \\
;

test "family registry lists exactly the requested families" {
    const gpa = std.testing.allocator;
    const registry = try registrySource(gpa, upstream_excerpt, &.{ "whisper", "silero_vad" });
    defer gpa.free(registry);
    try std.testing.expectEqualStrings(
        \\namespace whisper {
        \\extern const Arch arch;
        \\}
        \\
        \\const Arch * find_arch(const char * name) {
        \\    static const Arch * const k_archs[] = {
        \\        &whisper::arch,
        \\        &silero_vad::arch,
        \\    };
        \\    constexpr size_t k_n = sizeof(k_archs) / sizeof(k_archs[0]);
        \\
    , registry);
}

test "family registry refuses a source without exactly one k_archs array" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.RegistryNotFound, registrySource(gpa, "namespace transcribe {}\n", &.{"whisper"}));
    try std.testing.expectError(error.RegistryNotFound, registrySource(gpa, upstream_excerpt ++ upstream_excerpt, &.{"whisper"}));
    try std.testing.expectError(error.RegistryNotFound, registrySource(gpa, "    " ++ registry_open ++ "        &whisper::arch,\n", &.{"whisper"}));
}
