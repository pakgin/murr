//! Embeds ggml-metal's kernel sources in the engine, as `GGML_METAL_EMBED_LIBRARY`
//! does in ggml/src/ggml-metal/CMakeLists.txt. Each kernel source gets the
//! headers it includes prepended, with their includes dropped and `ggml-common.h`
//! and `ggml-metal-impl.h` inlined, and the result goes between the
//! `ggml_metallib_<kernel>_start` and `_end` symbols that ggml-metal-device.m
//! reads. ggml compiles the sources on the GPU when the engine registers the
//! Metal device. build/ggml.zig runs it:
//!
//!     metal_embed <ggml/src> <output.s> <kernel>...

const std = @import("std");

/// The largest file read. The largest input, mul_mv.metal, is about 136 KiB.
const source_max_bytes = 1024 * 1024;

/// The kernel headers in the order CMake prepends them. common.h always comes
/// first; each other header comes only when the kernel source includes it.
const kernel_headers = [_][]const u8{ "common.h", "dequantize.h", "quantize.h", "fa_common.metal", "fa_vec_common.metal" };

/// The files a kernel library is built from, read once.
const Inputs = struct {
    /// Indexed like `kernel_headers`.
    headers: [kernel_headers.len][]const u8,
    ggml_common: []const u8,
    metal_impl: []const u8,
};

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4) {
        std.log.err("usage: metal_embed <ggml/src> <output.s> <kernel>...", .{});
        return 2;
    }
    const io = init.io;
    const arena = init.arena.allocator();
    const src = try std.Io.Dir.cwd().openDir(io, args[1], .{});
    defer src.close(io);
    var inputs: Inputs = .{
        .headers = undefined,
        .ggml_common = try src.readFileAlloc(io, "ggml-common.h", arena, .limited(source_max_bytes)),
        .metal_impl = try src.readFileAlloc(io, "ggml-metal/ggml-metal-impl.h", arena, .limited(source_max_bytes)),
    };
    for (&inputs.headers, kernel_headers) |*header, name| {
        header.* = try src.readFileAlloc(io, try std.fmt.allocPrint(arena, "ggml-metal/kernels/{s}", .{name}), arena, .limited(source_max_bytes));
    }

    var assembly: std.ArrayList(u8) = .empty;
    try assembly.appendSlice(arena, ".section __DATA,__ggml_metallib\n");
    for (args[3..]) |kernel| {
        const path = try std.fmt.allocPrint(arena, "ggml-metal/kernels/{s}.metal", .{kernel});
        const kernel_source = try src.readFileAlloc(io, path, arena, .limited(source_max_bytes));
        try appendLibrary(arena, &assembly, kernel, try librarySource(arena, inputs, kernel_source));
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = assembly.items });
    return 0;
}

/// The source ggml compiles for one kernel. Caller owns the returned memory.
fn librarySource(gpa: std.mem.Allocator, inputs: Inputs, kernel_source: []const u8) error{OutOfMemory}![]u8 {
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    for (inputs.headers, kernel_headers, 0..) |header, name, index| {
        const include = try std.fmt.allocPrint(gpa, "#include \"{s}\"", .{name});
        defer gpa.free(include);
        if (index == 0 or std.mem.indexOf(u8, kernel_source, include) != null) try joined.appendSlice(gpa, header);
    }
    try joined.appendSlice(gpa, kernel_source);

    var text = try joined.toOwnedSlice(gpa);
    for (kernel_headers) |name| {
        const include = try std.fmt.allocPrint(gpa, "#include \"{s}\"", .{name});
        defer gpa.free(include);
        text = try replaceLines(gpa, text, include, "");
    }
    text = try replaceLines(gpa, text, "#pragma once", "");
    text = try replaceLines(gpa, text, "__embed_ggml-common.h__", inputs.ggml_common);
    return replaceLines(gpa, text, "#include \"ggml-metal-impl.h\"", inputs.metal_impl);
}

/// Replaces each line that contains `needle` with `replacement`, as
/// `sed -e '/needle/r file' -e '/needle/d'` does. Frees `text` and returns
/// memory the caller owns.
fn replaceLines(gpa: std.mem.Allocator, text: []u8, needle: []const u8, replacement: []const u8) error{OutOfMemory}![]u8 {
    defer gpa.free(text);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest: []const u8 = text;
    while (rest.len > 0) {
        const line_end = if (std.mem.indexOfScalar(u8, rest, '\n')) |newline| newline + 1 else rest.len;
        const line = rest[0..line_end];
        try out.appendSlice(gpa, if (std.mem.indexOf(u8, line, needle) != null) replacement else line);
        rest = rest[line_end..];
    }
    return out.toOwnedSlice(gpa);
}

/// Appends `source` as data between the kernel's start and end symbols.
fn appendLibrary(gpa: std.mem.Allocator, assembly: *std.ArrayList(u8), kernel: []const u8, source: []const u8) error{OutOfMemory}!void {
    try assembly.print(gpa, ".globl _ggml_metallib_{s}_start\n_ggml_metallib_{s}_start:\n", .{ kernel, kernel });
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const newline = lines.index != null;
        if (line.len == 0 and !newline) break;
        try assembly.appendSlice(gpa, ".ascii \"");
        for (line) |byte| switch (byte) {
            '"', '\\' => try assembly.print(gpa, "\\{c}", .{byte}),
            '\t' => try assembly.appendSlice(gpa, "\\t"),
            ' '...'!', '#'...'[', ']'...'~' => try assembly.append(gpa, byte),
            else => try assembly.print(gpa, "\\{o:0>3}", .{byte}),
        };
        try assembly.appendSlice(gpa, if (newline) "\\n\"\n" else "\"\n");
    }
    try assembly.print(gpa, ".globl _ggml_metallib_{s}_end\n_ggml_metallib_{s}_end:\n", .{ kernel, kernel });
}

const test_inputs: Inputs = .{
    .headers = .{
        "#pragma once\n// common\n",
        "#pragma once\n#include \"common.h\"\n__embed_ggml-common.h__\n// dequantize\n",
        "// quantize\n",
        "// fa_common\n",
        "// fa_vec_common\n",
    },
    .ggml_common = "// ggml-common\n",
    .metal_impl = "// metal-impl\n",
};

test "metal embed prepends only the headers a kernel includes and inlines ggml's" {
    const gpa = std.testing.allocator;
    const source = try librarySource(gpa, test_inputs,
        \\#include "dequantize.h"
        \\#include "ggml-metal-impl.h"
        \\kernel void k() {}
        \\
    );
    defer gpa.free(source);
    try std.testing.expectEqualStrings(
        \\// common
        \\// ggml-common
        \\// dequantize
        \\// metal-impl
        \\kernel void k() {}
        \\
    , source);
}

test "metal embed writes the source byte for byte between ggml's symbols" {
    const gpa = std.testing.allocator;
    var assembly: std.ArrayList(u8) = .empty;
    defer assembly.deinit(gpa);
    try appendLibrary(gpa, &assembly, "mul_mv", "a \"b\" \\ c\td\n\xc2\xb5\nlast");
    try std.testing.expectEqualStrings(
        \\.globl _ggml_metallib_mul_mv_start
        \\_ggml_metallib_mul_mv_start:
        \\.ascii "a \"b\" \\ c\td\n"
        \\.ascii "\302\265\n"
        \\.ascii "last"
        \\.globl _ggml_metallib_mul_mv_end
        \\_ggml_metallib_mul_mv_end:
        \\
    , assembly.items);
}
