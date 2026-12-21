//! Command line entry point: parses arguments and dispatches (R1.2).

const std = @import("std");
const Io = std.Io;
const brand = @import("brand");
const build_options = @import("build_options");

/// Exit codes from ROADMAP.md section 4.12.
const ExitCode = enum(u8) {
    ok = 0,
    usage = 2,
};

const Command = enum { help, version };

const commands: std.StaticStringMap(Command) = .initComptime(.{
    .{ "-h", .help },
    .{ "--help", .help },
    .{ "version", .version },
});

const usage_text =
    "usage: " ++ brand.name ++ " <command>\n" ++
    "\n" ++
    "commands:\n" ++
    "  version      print the version\n" ++
    "\n" ++
    "options:\n" ++
    "  -h, --help   print this help\n";

pub fn main(init: std.process.Init) !u8 {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    return @backingInt(try runFiles(init.io, commandArgs(argv), .stdout(), .stderr()));
}

/// Writes both streams at the descriptor's offset. A positional writer starts at
/// offset 0 and overwrites what a redirected file already holds: macOS `pwrite`
/// ignores `O_APPEND`, and a descriptor shared with another process moves.
fn runFiles(io: Io, args: []const [:0]const u8, stdout_file: Io.File, stderr_file: Io.File) !ExitCode {
    var stdout_buffer: [1024]u8 = undefined;
    var stdout: Io.File.Writer = .initStreaming(stdout_file, io, &stdout_buffer);
    var stderr_buffer: [1024]u8 = undefined;
    var stderr: Io.File.Writer = .initStreaming(stderr_file, io, &stderr_buffer);

    const code = try run(args, &stdout.interface, &stderr.interface);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return code;
}

/// Drops the program name. A process can be started with an empty argv.
fn commandArgs(argv: []const [:0]const u8) []const [:0]const u8 {
    return if (argv.len == 0) argv else argv[1..];
}

fn run(args: []const [:0]const u8, stdout: *Io.Writer, stderr: *Io.Writer) Io.Writer.Error!ExitCode {
    if (args.len == 0) return usageError(stderr, "missing command", .{});
    const command = commands.get(args[0]) orelse
        return usageError(stderr, "unknown command '{s}'", .{args[0]});
    if (args.len > 1) return usageError(stderr, "unexpected argument '{s}'", .{args[1]});

    switch (command) {
        .help => try stdout.writeAll(usage_text),
        .version => try stdout.print("{s} {s}\n", .{ brand.name, build_options.version }),
    }
    return .ok;
}

fn usageError(stderr: *Io.Writer, comptime reason: []const u8, args: anytype) Io.Writer.Error!ExitCode {
    try stderr.print(brand.name ++ ": " ++ reason ++ "\n\n", args);
    try stderr.writeAll(usage_text);
    return .usage;
}

fn expectRun(args: []const [:0]const u8, code: ExitCode, stdout_text: []const u8, stderr_text: []const u8) !void {
    var stdout_buffer: [1024]u8 = undefined;
    var stdout: Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [1024]u8 = undefined;
    var stderr: Io.Writer = .fixed(&stderr_buffer);

    try std.testing.expectEqual(code, try run(args, &stdout, &stderr));
    try std.testing.expectEqualStrings(stdout_text, stdout.buffered());
    try std.testing.expectEqualStrings(stderr_text, stderr.buffered());
}

test "cli version prints the name and the build.zig.zon version" {
    try expectRun(&.{"version"}, .ok, brand.name ++ " " ++ build_options.version ++ "\n", "");
}

test "cli help prints usage to stdout" {
    try expectRun(&.{"--help"}, .ok, usage_text, "");
    try expectRun(&.{"-h"}, .ok, usage_text, "");
}

test "cli usage errors exit 2 with the reason and usage on stderr" {
    const prefix = brand.name ++ ": ";
    try expectRun(&.{}, .usage, "", prefix ++ "missing command\n\n" ++ usage_text);
    try expectRun(&.{"bogus"}, .usage, "", prefix ++ "unknown command 'bogus'\n\n" ++ usage_text);
    try expectRun(&.{"help"}, .usage, "", prefix ++ "unknown command 'help'\n\n" ++ usage_text);
    try expectRun(&.{ "version", "extra" }, .usage, "", prefix ++ "unexpected argument 'extra'\n\n" ++ usage_text);
}

test "cli argv without a program name has no command" {
    try std.testing.expectEqual(0, commandArgs(&.{}).len);
    try std.testing.expectEqual(0, commandArgs(&.{brand.name}).len);
    try std.testing.expectEqualStrings("version", commandArgs(&.{ brand.name, "version" })[0]);
}

test "cli output lands after what a redirected file already holds" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // One file for both streams, as `>> file 2>&1` gives. Text already written moves its offset.
    const file = try tmp.dir.createFile(io, "out.txt", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "earlier line\n");

    try std.testing.expectEqual(.ok, try runFiles(io, &.{"version"}, file, file));
    try std.testing.expectEqual(.usage, try runFiles(io, &.{"bogus"}, file, file));

    const expected = "earlier line\n" ++
        brand.name ++ " " ++ build_options.version ++ "\n" ++
        brand.name ++ ": unknown command 'bogus'\n\n" ++ usage_text;
    var buffer: [expected.len + 1]u8 = undefined;
    try std.testing.expectEqualStrings(expected, buffer[0..try file.readPositionalAll(io, &buffer, 0)]);
}

test {
    _ = @import("audio/ring.zig");
    _ = @import("audio/wav.zig");
    _ = @import("config/paths.zig");
    _ = @import("config/schema.zig");
    _ = @import("daemon/loop.zig");
    _ = @import("errors.zig");
    _ = @import("proto/engine.zig");
}
