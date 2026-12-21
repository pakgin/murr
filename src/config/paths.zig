//! murr's directories, from `HOME` and the XDG base directory variables, with the
//! same defaults on macOS and Linux (ROADMAP.md sections 4.5 and 4.13). The caller
//! passes the environment in, so no other module reads it (R5.4).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const brand = @import("brand");

pub const Location = enum {
    config,
    models,
    state,
};

pub const PathError = error{HomeNotAbsolute} || Allocator.Error;
pub const OpenError = PathError || Io.Dir.CreateDirPathOpenError;

/// What to tell the user when `path` or `openOrCreate` returns `error.HomeNotAbsolute`.
pub const home_not_absolute_message = "HOME must be set to an absolute path";

const created_dir_permissions: Io.File.Permissions = .fromMode(0o700);

const Base = struct {
    variable: []const u8,
    home_default: []const u8,
    sub_path: []const u8,
};

fn base(location: Location) Base {
    return switch (location) {
        .config => .{ .variable = "XDG_CONFIG_HOME", .home_default = ".config", .sub_path = brand.name },
        .models => .{ .variable = "XDG_DATA_HOME", .home_default = ".local/share", .sub_path = brand.name ++ "/models" },
        .state => .{ .variable = "XDG_STATE_HOME", .home_default = ".local/state", .sub_path = brand.name },
    };
}

/// Returns the absolute path of `location`. The caller frees it with `gpa`.
pub fn path(gpa: Allocator, env: *const Environ.Map, location: Location) PathError![]u8 {
    const location_base = base(location);
    // The XDG Base Directory spec treats an empty variable as unset and ignores a
    // relative one; `isAbsolute` rejects both.
    if (env.get(location_base.variable)) |xdg_dir| {
        if (std.fs.path.isAbsolute(xdg_dir)) return std.fs.path.join(gpa, &.{ xdg_dir, location_base.sub_path });
    }
    const home = env.get("HOME") orelse return error.HomeNotAbsolute;
    if (!std.fs.path.isAbsolute(home)) return error.HomeNotAbsolute;
    return std.fs.path.join(gpa, &.{ home, location_base.home_default, location_base.sub_path });
}

/// Opens `location`, creating it and each missing parent with mode 0700. A
/// directory that already exists keeps its mode: it may be the user's own, and
/// the files murr writes are 0600 (R4.4). The caller closes the result.
pub fn openOrCreate(io: Io, gpa: Allocator, env: *const Environ.Map, location: Location) OpenError!Io.Dir {
    const dir_path = try path(gpa, env, location);
    defer gpa.free(dir_path);
    return Io.Dir.cwd().createDirPathOpen(io, dir_path, .{ .permissions = created_dir_permissions });
}

const Variables = []const [2][]const u8;

fn testEnv(variables: Variables) !Environ.Map {
    var env: Environ.Map = .init(std.testing.allocator);
    errdefer env.deinit();
    for (variables) |variable| try env.put(variable[0], variable[1]);
    return env;
}

fn expectPath(variables: Variables, location: Location, expected: PathError![]const u8) !void {
    const gpa = std.testing.allocator;
    var env = try testEnv(variables);
    defer env.deinit();
    const expected_path = expected catch |err| return std.testing.expectError(err, path(gpa, &env, location));
    const actual_path = try path(gpa, &env, location);
    defer gpa.free(actual_path);
    try std.testing.expectEqualStrings(expected_path, actual_path);
}

const example_home: [2][]const u8 = .{ "HOME", "/Users/example" };

test "config paths default under HOME when the XDG variables are unset" {
    const env: Variables = &.{example_home};
    try expectPath(env, .config, "/Users/example/.config/" ++ brand.name);
    try expectPath(env, .models, "/Users/example/.local/share/" ++ brand.name ++ "/models");
    try expectPath(env, .state, "/Users/example/.local/state/" ++ brand.name);
}

test "config paths use absolute XDG variables and need no HOME" {
    const env: Variables = &.{
        .{ "XDG_CONFIG_HOME", "/srv/example/config" },
        .{ "XDG_DATA_HOME", "/srv/example/data/" },
        .{ "XDG_STATE_HOME", "/" },
    };
    try expectPath(env, .config, "/srv/example/config/" ++ brand.name);
    try expectPath(env, .models, "/srv/example/data/" ++ brand.name ++ "/models");
    try expectPath(env, .state, "/" ++ brand.name);
}

test "config paths treat empty XDG variables as unset" {
    const env: Variables = &.{ example_home, .{ "XDG_CONFIG_HOME", "" }, .{ "XDG_DATA_HOME", "" }, .{ "XDG_STATE_HOME", "" } };
    try expectPath(env, .config, "/Users/example/.config/" ++ brand.name);
    try expectPath(env, .models, "/Users/example/.local/share/" ++ brand.name ++ "/models");
    try expectPath(env, .state, "/Users/example/.local/state/" ++ brand.name);
}

test "config paths ignore relative XDG variables" {
    const env: Variables = &.{ example_home, .{ "XDG_CONFIG_HOME", "config" }, .{ "XDG_DATA_HOME", "./data" }, .{ "XDG_STATE_HOME", "~/state" } };
    try expectPath(env, .config, "/Users/example/.config/" ++ brand.name);
    try expectPath(env, .models, "/Users/example/.local/share/" ++ brand.name ++ "/models");
    try expectPath(env, .state, "/Users/example/.local/state/" ++ brand.name);
}

test "config paths fail without an absolute HOME to fall back on" {
    const unset: Variables = &.{};
    const empty: Variables = &.{.{ "HOME", "" }};
    const relative: Variables = &.{.{ "HOME", "Users/example" }};
    for ([_]Variables{ unset, empty, relative }) |env| {
        for (std.enums.values(Location)) |location| try expectPath(env, location, error.HomeNotAbsolute);
    }
}

/// A temporary directory that `HOME` names, with no XDG variables set.
const TestHome = struct {
    tmp: std.testing.TmpDir,
    env: Environ.Map,

    fn init() !TestHome {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const home_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
        defer std.testing.allocator.free(home_path);
        return .{ .tmp = tmp, .env = try testEnv(&.{.{ "HOME", home_path }}) };
    }

    fn deinit(home: *TestHome) void {
        home.env.deinit();
        home.tmp.cleanup();
    }

    fn expectMode(home: *const TestHome, sub_path: []const u8, mode: std.posix.mode_t) !void {
        const stat = try home.tmp.dir.statFile(std.testing.io, sub_path, .{});
        try std.testing.expectEqual(.directory, stat.kind);
        try std.testing.expectEqual(mode, stat.permissions.toMode() & 0o777);
    }
};

test "config directories are created 0700 with each missing parent" {
    const io = std.testing.io;
    var home: TestHome = try .init();
    defer home.deinit();

    var models = try openOrCreate(io, std.testing.allocator, &home.env, .models);
    defer models.close(io);
    for ([_][]const u8{ ".local", ".local/share", ".local/share/" ++ brand.name, ".local/share/" ++ brand.name ++ "/models" }) |sub_path| {
        try home.expectMode(sub_path, 0o700);
    }
    // The handle is the directory itself.
    try models.writeFile(io, .{ .sub_path = "probe", .data = "" });
    _ = try home.tmp.dir.statFile(io, ".local/share/" ++ brand.name ++ "/models/probe", .{});
}

test "config directories that already exist keep their mode" {
    const io = std.testing.io;
    var home: TestHome = try .init();
    defer home.deinit();
    try home.tmp.dir.createDirPath(io, ".config/" ++ brand.name);
    try home.tmp.dir.setFilePermissions(io, ".config/" ++ brand.name, .fromMode(0o755), .{});

    var config = try openOrCreate(io, std.testing.allocator, &home.env, .config);
    config.close(io);
    try home.expectMode(".config/" ++ brand.name, 0o755);
}

test "config directories fail when a file is in the way" {
    const io = std.testing.io;
    var home: TestHome = try .init();
    defer home.deinit();
    try home.tmp.dir.createDirPath(io, ".local/state");
    try home.tmp.dir.writeFile(io, .{ .sub_path = ".local/state/" ++ brand.name, .data = "" });

    try std.testing.expectError(error.NotDir, openOrCreate(io, std.testing.allocator, &home.env, .state));
}
