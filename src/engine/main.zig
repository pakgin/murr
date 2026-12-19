//! The transcription worker that murr starts (ROADMAP.md section 4.4).
//! A stub until v0.1 adds the engine protocol: it reports the libraries it links.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const brand = @import("brand");
const build_options = @import("build_options");
const c = @import("c.zig");

/// ROADMAP.md section 4.12: 1 is a general error.
const exit_not_implemented: u8 = 1;

pub fn main(init: std.process.Init) !u8 {
    try reportStub(init.io, .stderr());
    return exit_not_implemented;
}

/// Writes at the descriptor's offset, for the reason `runFiles` in src/main.zig gives.
fn reportStub(io: Io, stderr_file: Io.File) !void {
    var stderr_buffer: [256]u8 = undefined;
    var stderr: Io.File.Writer = .initStreaming(stderr_file, io, &stderr_buffer);
    const out = &stderr.interface;
    try out.print(stub_message, .{ brand.engine_name, build_options.version });
    try out.print("ggml {s} ({s}), devices:", .{ std.mem.span(c.ggml_version()), std.mem.span(c.ggml_commit()) });
    for (0..c.ggml_backend_dev_count()) |index| {
        const device = c.ggml_backend_dev_get(index);
        try out.print("{s} {s} ({s})", .{
            if (index == 0) "" else ",",
            std.mem.span(c.ggml_backend_dev_name(device)),
            std.mem.span(c.ggml_backend_dev_description(device)),
        });
    }
    try out.print("\ntranscribe {s} ({s}), model load params: {d} bytes\n", .{
        std.mem.span(c.transcribe_version()),
        std.mem.span(c.transcribe_version_commit()),
        c.transcribe_abi_struct_size(.model_load_params),
    });
    try out.flush();
}

fn deviceName(index: usize) []const u8 {
    return std.mem.span(c.ggml_backend_dev_name(c.ggml_backend_dev_get(index)));
}

const stub_message = "{s} {s}: the worker is not implemented yet\n";

test "engine stub message lands after what stderr already holds" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(io, "err.txt", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "earlier line\n");

    try reportStub(io, file);

    const expected = std.fmt.comptimePrint("earlier line\n" ++ stub_message ++ "ggml ", .{ brand.engine_name, build_options.version });
    var buffer: [expected.len]u8 = undefined;
    try std.testing.expectEqualStrings(expected, buffer[0..try file.readPositionalAll(io, &buffer, 0)]);
}

test "engine links ggml with the CPU backend registered" {
    for (0..c.ggml_backend_dev_count()) |index| {
        if (std.mem.eql(u8, deviceName(index), "CPU")) return;
    }
    return error.NoCpuDevice;
}

test "engine ggml on Apple silicon is built without i8mm, which would turn tinyBLAS off" {
    if (builtin.cpu.arch != .aarch64 or !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    try std.testing.expectEqual(0, c.ggml_cpu_has_matmul_int8());
}

/// `GGML_METAL_NAME` in ggml/src/ggml-metal/ggml-metal.cpp.
const metal_reg_name = "MTL";

test "engine registers the Metal backend exactly when built with -Dmetal" {
    try std.testing.expectEqual(build_options.metal, c.ggml_backend_reg_by_name(metal_reg_name) != null);
}

test "engine starts a Metal backend on every Metal device, from the embedded kernels" {
    if (!build_options.metal) return error.SkipZigTest;
    // Registering the device compiles the kernels, and starting a backend
    // compiles them again if that failed, or returns null.
    const reg = c.ggml_backend_reg_by_name(metal_reg_name) orelse return error.NoMetalBackend;
    const count = c.ggml_backend_reg_dev_count(reg);
    try std.testing.expect(count > 0);
    for (0..count) |index| {
        const backend = c.ggml_backend_dev_init(c.ggml_backend_reg_dev_get(reg, index), null) orelse return error.MetalBackendFailed;
        c.ggml_backend_free(backend);
    }
}

test "engine links transcribe.cpp, whose ABI query sizes only the structs it knows" {
    try std.testing.expect(c.transcribe_abi_struct_size(.model_load_params) > 0);
    try std.testing.expectEqual(0, c.transcribe_abi_struct_size(@fromBackingInt(@intCast(1000))));
}
