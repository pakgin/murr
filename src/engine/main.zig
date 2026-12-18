//! The transcription worker that murr starts (ROADMAP.md section 4.4).
//! A stub until v0.1 adds the engine protocol and transcribe.cpp.

const std = @import("std");
const Io = std.Io;
const brand = @import("brand");
const build_options = @import("build_options");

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
    try stderr.interface.print(stub_message, .{ brand.engine_name, build_options.version });
    try stderr.interface.flush();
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

    const expected = std.fmt.comptimePrint("earlier line\n" ++ stub_message, .{ brand.engine_name, build_options.version });
    var buffer: [expected.len + 1]u8 = undefined;
    try std.testing.expectEqualStrings(expected, buffer[0..try file.readPositionalAll(io, &buffer, 0)]);
}
