//! The macOS SDK that the engine's system frameworks come from (ROADMAP.md
//! section 7.2). Zig finds the SDK itself only for the native target: once
//! `-Dtarget` names macOS, linking a framework fails with `unable to find system
//! framework`. Every macOS target uses this lookup, native included, so both
//! link against the same SDK.

const std = @import("std");

pub const Sdk = union(enum) {
    path: []const u8,
    /// A step that fails the build with why no SDK was found.
    missing: *std.Build.Step,
};

/// Returns null for targets other than macOS. `override` is `-Dmacos-sdk`;
/// without it the SDK is what `xcrun --sdk macosx --show-sdk-path` prints,
/// the lookup Zig itself does for the native target.
pub fn find(b: *std.Build, target: std.Build.ResolvedTarget, override: ?[]const u8) ?Sdk {
    if (target.result.os.tag != .macos) return null;
    if (override) |path| return .{ .path = path };
    const path = std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result) orelse return .{
        .missing = &b.addFail("no macOS SDK: `xcrun --sdk macosx --show-sdk-path` failed. " ++
            "Install Xcode or the Command Line Tools, or pass -Dmacos-sdk=<path>").step,
    };
    // The configuration cache can't see xcrun's answer. Watching the SDK
    // directory reruns the lookup once an Xcode update removes it.
    b.dependOnDirectoryMetadata(.{ .cwd_relative = path });
    return .{ .path = path };
}

/// Lets `compile` find the SDK's frameworks, or fails it when there is no SDK.
/// The SDK's headers come after Zig's own libc headers, and supply those that
/// framework headers include and Zig doesn't ship, such as `libDER/`. Its
/// libraries resolve the frameworks' own dependencies, such as Foundation's
/// `/usr/lib/libobjc.A.dylib`.
pub fn use(b: *std.Build, compile: *std.Build.Step.Compile, sdk: Sdk) void {
    switch (sdk) {
        .path => |path| {
            compile.root_module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ path, "System/Library/Frameworks" }) });
            compile.root_module.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ path, "usr/include" }) });
            compile.root_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ path, "usr/lib" }) });
        },
        .missing => |fail| compile.step.dependOn(fail),
    }
}
