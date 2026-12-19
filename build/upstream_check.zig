//! `zig build check-upstream` (ROADMAP.md section 7.3, R6.7). It fails when
//! transcribe.cpp's or ggml's CMake names a source file that build/transcribe.zig
//! or build/ggml.zig neither compiles nor skips, or no longer names one they
//! compile or skip. Headers, glob patterns, and paths CMake computes such as
//! `ggml-cpu/arch/${arch}/cpu-feats.cpp`, are not compared. build.zig runs it:
//!
//!     upstream_check <transcribe.cpp package>

const std = @import("std");
const ggml = @import("ggml.zig");
const transcribe = @import("transcribe.zig");

/// The largest file read. ggml-cpu's CMakeLists.txt, the largest, is about 32 KiB.
const cmake_max_bytes = 1024 * 1024;

/// The extensions of the files CMake compiles. Headers are left out: a header
/// needs no line in our build.
const source_extensions = [_][]const u8{ ".c", ".cc", ".cpp", ".cxx", ".m", ".mm", ".metal", ".s", ".S" };
/// Bytes that mark an argument as a computed path or a glob, or as more than
/// one path.
const not_in_source = "$*? \t\r\n";

/// A build file and the CMake files whose source lists it mirrors.
const Mirror = struct {
    build_file: []const u8,
    /// The package directory that `compiled`, `skipped` and the CMake files'
    /// paths are relative to.
    root: []const u8,
    cmake_files: []const CmakeFile,
    compiled: []const []const u8,
    /// Files the CMake files name that the build file never compiles.
    skipped: []const []const u8 = &.{},
};

const CmakeFile = struct {
    path: []const u8,
    /// The directory, under `Mirror.root`, that the file's own paths start at.
    dir: []const u8 = "",
};

const mirrors = [_]Mirror{
    .{
        .build_file = "build/transcribe.zig",
        .root = "src",
        .cmake_files = &.{.{ .path = "CMakeLists.txt" }},
        .compiled = transcribe.upstream_compiled,
    },
    .{
        .build_file = "build/ggml.zig",
        .root = "ggml/src",
        .cmake_files = &.{
            .{ .path = "CMakeLists.txt" },
            // Its paths start at ggml/src, whose CMakeLists.txt calls its function.
            .{ .path = "ggml-cpu/CMakeLists.txt" },
            .{ .path = "ggml-metal/CMakeLists.txt", .dir = "ggml-metal/" },
        },
        .compiled = ggml.upstream_compiled,
        .skipped = ggml.upstream_skipped,
    },
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.log.err("usage: upstream_check <transcribe.cpp package>", .{});
        return 2;
    }
    const io = init.io;
    const package = try std.Io.Dir.cwd().openDir(io, args[1], .{});
    defer package.close(io);
    var drifted = false;
    for (mirrors) |mirror| {
        const texts = try arena.alloc([]const u8, mirror.cmake_files.len);
        for (texts, mirror.cmake_files) |*text, cmake| {
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ mirror.root, cmake.path });
            text.* = package.readFileAlloc(io, path, arena, .limited(cmake_max_bytes)) catch |err| {
                std.log.err("cannot read {s}/{s}: {t}", .{ args[1], path, err });
                return 1;
            };
        }
        for (try check(arena, mirror, texts)) |message| {
            std.log.err("{s}", .{message});
            drifted = true;
        }
    }
    return @intFromBool(drifted);
}

/// One message for each file that `mirror` and its CMake files disagree on;
/// none when they agree. `cmake_texts` holds each of `mirror.cmake_files`, in
/// order. Everything returned is allocated in `arena`.
fn check(arena: std.mem.Allocator, mirror: Mirror, cmake_texts: []const []const u8) error{OutOfMemory}![]const []const u8 {
    var messages: std.ArrayList([]const u8) = .empty;
    var listed: std.ArrayList([]const u8) = .empty;
    for (mirror.cmake_files, cmake_texts) |cmake, text| {
        for (try cmakeSources(arena, text)) |source| {
            const file = try std.mem.concat(arena, u8, &.{ cmake.dir, source });
            if (contains(listed.items, file)) continue;
            try listed.append(arena, file);
            if (contains(mirror.compiled, file) or contains(mirror.skipped, file)) continue;
            try messages.append(arena, try std.fmt.allocPrint(arena, "{s}/{s} lists {s}/{s}, which {s} neither compiles nor skips", .{
                mirror.root, cmake.path, mirror.root, file, mirror.build_file,
            }));
        }
    }
    for ([_]struct { []const u8, []const []const u8 }{ .{ "compiles", mirror.compiled }, .{ "skips", mirror.skipped } }) |pair| {
        const verb, const files = pair;
        for (files) |file| {
            if (contains(listed.items, file)) continue;
            try messages.append(arena, try std.fmt.allocPrint(arena, "{s} {s} {s}/{s}, but its CMake files no longer list it", .{
                mirror.build_file, verb, mirror.root, file,
            }));
        }
    }
    return messages.toOwnedSlice(arena);
}

fn contains(files: []const []const u8, file: []const u8) bool {
    for (files) |candidate| {
        if (std.mem.eql(u8, candidate, file)) return true;
    }
    return false;
}

/// The source files a CMake file names: its unquoted and quoted arguments
/// that end in a source extension and hold no whitespace, no `$`, which starts
/// variable references and generator expressions, and no `*` or `?`, which
/// make a glob pattern. Comments and bracket arguments are skipped. The
/// returned slices point into `text`; the caller owns the slice of them.
fn cmakeSources(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const []const u8 {
    var sources: std.ArrayList([]const u8) = .empty;
    errdefer sources.deinit(gpa);
    var index: usize = 0;
    while (index < text.len) {
        switch (text[index]) {
            ' ', '\t', '\r', '\n', '(', ')' => index += 1,
            '#' => index = bracketEnd(text, index + 1) orelse lineEnd(text, index),
            '"' => {
                const close = quotedClose(text, index + 1);
                try appendSource(gpa, &sources, text[index + 1 .. close]);
                index = @min(close + 1, text.len);
            },
            else => if (bracketEnd(text, index)) |end| {
                index = end;
            } else {
                const end = unquotedEnd(text, index);
                try appendSource(gpa, &sources, text[index..end]);
                index = end;
            },
        }
    }
    return sources.toOwnedSlice(gpa);
}

fn appendSource(gpa: std.mem.Allocator, sources: *std.ArrayList([]const u8), argument: []const u8) error{OutOfMemory}!void {
    if (std.mem.indexOfAny(u8, argument, not_in_source) != null) return;
    const extension = std.fs.path.extension(argument);
    for (source_extensions) |source_extension| {
        if (std.mem.eql(u8, extension, source_extension)) return sources.append(gpa, argument);
    }
}

/// The end of a bracket argument or comment body, `[==[ ... ]==]`, that opens
/// at `start`, or null when none opens there. An unclosed one runs to the end.
fn bracketEnd(text: []const u8, start: usize) ?usize {
    if (start >= text.len or text[start] != '[') return null;
    var body = start + 1;
    while (body < text.len and text[body] == '=') body += 1;
    if (body >= text.len or text[body] != '[') return null;
    const equals = text[start + 1 .. body];
    var index = body + 1;
    while (std.mem.indexOfScalarPos(u8, text, index, ']')) |close| {
        const after = close + 1 + equals.len;
        if (after < text.len and std.mem.eql(u8, text[close + 1 .. after], equals) and text[after] == ']') return after + 1;
        index = close + 1;
    }
    return text.len;
}

fn lineEnd(text: []const u8, start: usize) usize {
    return std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
}

/// The closing quote of a quoted argument whose content starts at `start`, or
/// the end of the text when it is unclosed.
fn quotedClose(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len) : (index += 1) switch (text[index]) {
        '"' => return index,
        '\\' => index += 1,
        else => {},
    };
    return text.len;
}

fn unquotedEnd(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len) : (index += 1) switch (text[index]) {
        ' ', '\t', '\r', '\n', '(', ')', '#', '"' => break,
        '\\' => index += 1,
        else => {},
    };
    return @min(index, text.len);
}

const fixture_cmake =
    \\# Sources; see history.cpp.
    \\add_library(demo
    \\    demo.c   # the C half
    \\    demo.cpp
    \\    "quoted.cpp"
    \\    include/demo.h
    \\    ${CMAKE_CURRENT_SOURCE_DIR}/generated.cpp
    \\    $<$<BOOL:ON>:genex.cpp>
    \\)
    \\#[[ bracket.cpp ]]
    \\message(STATUS "Compiling message.cpp \"now\"")
    \\set_source_files_properties(demo.c PROPERTIES COMPILE_OPTIONS "-w")
    \\set(KERNELS kernels/k.metal [=[ bracket-argument.cpp ]=])
    \\install(DIRECTORY kernels FILES_MATCHING PATTERN "*.metal" PATTERN k?.cpp)
    \\
;

const fixture_mirror: Mirror = .{
    .build_file = "build/demo.zig",
    .root = "src",
    .cmake_files = &.{.{ .path = "CMakeLists.txt" }},
    .compiled = &.{ "demo.c", "demo.cpp", "quoted.cpp" },
    .skipped = &.{"kernels/k.metal"},
};

test "upstream check reads source arguments, not comments, headers, computed paths or globs" {
    const gpa = std.testing.allocator;
    const sources = try cmakeSources(gpa, fixture_cmake);
    defer gpa.free(sources);
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{ "demo.c", "demo.cpp", "quoted.cpp", "demo.c", "kernels/k.metal" }), sources);
}

test "fuzz upstream check's CMake parser" {
    const Context = struct {
        fn testOne(_: @This(), smith: *std.testing.Smith) anyerror!void {
            var buffer: [4096]u8 = undefined;
            const text = buffer[0..smith.slice(&buffer)];
            const gpa = std.testing.allocator;
            const sources = try cmakeSources(gpa, text);
            defer gpa.free(sources);
            for (sources) |source| {
                try std.testing.expect(@intFromPtr(source.ptr) >= @intFromPtr(text.ptr));
                try std.testing.expect(@intFromPtr(source.ptr) + source.len <= @intFromPtr(text.ptr) + text.len);
                try std.testing.expect(std.mem.indexOfAny(u8, source, not_in_source) == null);
                try std.testing.expect(std.fs.path.extension(source).len > 0);
            }
        }
    };
    try std.testing.fuzz(Context{}, Context.testOne, .{ .corpus = &.{fixture_cmake} });
}

test "upstream check names each file a modified CMake fixture adds or drops" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqual(0, (try check(arena, fixture_mirror, &.{fixture_cmake})).len);

    const added = try std.mem.replaceOwned(u8, arena, fixture_cmake, "    demo.cpp\n", "    demo.cpp\n    added.cpp\n");
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "src/CMakeLists.txt lists src/added.cpp, which build/demo.zig neither compiles nor skips",
    }), try check(arena, fixture_mirror, &.{added}));

    const dropped = try std.mem.replaceOwned(u8, arena, fixture_cmake, "kernels/k.metal ", "");
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "build/demo.zig skips src/kernels/k.metal, but its CMake files no longer list it",
    }), try check(arena, fixture_mirror, &.{dropped}));

    const renamed = try std.mem.replaceOwned(u8, arena, fixture_cmake, "    demo.cpp\n", "    renamed.cpp\n");
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "src/CMakeLists.txt lists src/renamed.cpp, which build/demo.zig neither compiles nor skips",
        "build/demo.zig compiles src/demo.cpp, but its CMake files no longer list it",
    }), try check(arena, fixture_mirror, &.{renamed}));
}

test "upstream check's lists name each file once" {
    inline for (mirrors) |mirror| {
        for (mirror.compiled ++ mirror.skipped, 0..) |file, index| {
            for ((mirror.compiled ++ mirror.skipped)[index + 1 ..]) |later| {
                if (std.mem.eql(u8, file, later)) {
                    std.debug.print("{s} lists {s} twice\n", .{ mirror.build_file, file });
                    return error.DuplicateFile;
                }
            }
        }
    }
}
