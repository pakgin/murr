//! The transcription worker that handyz starts (ROADMAP.md section 4.4).
//! A stub until v0.1 adds the engine protocol and transcribe.cpp.

const std = @import("std");
const Io = std.Io;
const brand = @import("brand");
const build_options = @import("build_options");

/// ROADMAP.md section 4.12: 1 is a general error.
const exit_not_implemented: u8 = 1;

pub fn main(init: std.process.Init) !u8 {
    var stderr_buffer: [256]u8 = undefined;
    var stderr: Io.File.Writer = .init(.stderr(), init.io, &stderr_buffer);
    try stderr.interface.print("{s} {s}: the worker is not implemented yet\n", .{ brand.engine_name, build_options.version });
    try stderr.interface.flush();
    return exit_not_implemented;
}
