//! Checks the declarations in c.zig against the linked transcribe.cpp and its
//! headers, without loading a model (R7.2).

const std = @import("std");
const c = @import("c.zig");

const headers = @embedFile("transcribe.h") ++ @embedFile("transcribe/vad.h");

test "engine structs have transcribe.cpp's size, alignment and fields" {
    const gpa = std.testing.allocator;
    const declarations = try withoutComments(gpa, headers);
    defer gpa.free(declarations);
    var checked: usize = 0;
    inline for (comptime std.meta.declarations(c)) |name| {
        const T = @field(c, name);
        if (@TypeOf(T) != type or @typeInfo(T) != .@"struct") continue;
        errdefer std.debug.print("c.{s} doesn't match the library\n", .{name});
        try std.testing.expectEqual(c.transcribe_abi_struct_size(T.abi), @sizeOf(T));
        try std.testing.expectEqual(c.transcribe_abi_struct_align(T.abi), @alignOf(T));
        // Padding can hide a field that is missing, and a swap changes no size.
        var fields = cFields(declarations, "struct transcribe_" ++ @tagName(T.abi) ++ " {") orelse return error.StructNotInHeaders;
        for (std.meta.fieldNames(T)) |field| try std.testing.expectEqualStrings(fields.next() orelse "", field);
        try std.testing.expectEqual(null, fields.next());
        checked += 1;
    }
    try std.testing.expectEqual(std.enums.values(c.AbiStruct).len, checked);
}

/// The caller owns the result.
fn withoutComments(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var rest = text;
    while (std.mem.cut(u8, rest, "/*")) |parts| {
        try result.appendSlice(gpa, parts[0]);
        _, rest = std.mem.cut(u8, parts[1], "*/") orelse return error.UnclosedComment;
    }
    try result.appendSlice(gpa, rest);
    return result.toOwnedSlice(gpa);
}

const CFields = struct {
    members: std.mem.SplitIterator(u8, .scalar),

    /// The name in a member declaration is its last identifier.
    fn next(fields: *CFields) ?[]const u8 {
        const member = std.mem.trimEnd(u8, fields.members.next().?, " \n");
        if (member.len == 0) return null;
        return member[std.mem.lastIndexOfAny(u8, member, " *").? + 1 ..];
    }
};

fn cFields(declarations: []const u8, opening: []const u8) ?CFields {
    _, const rest = std.mem.cut(u8, declarations, opening) orelse return null;
    const body, _ = std.mem.cut(u8, rest, "}") orelse return null;
    return .{ .members = std.mem.splitScalar(u8, body, ';') };
}

test "engine bindings were checked against this transcribe.cpp's headers" {
    const actual = std.mem.trim(u8, @embedFile("transcribe.abihash"), "\n");
    try std.testing.expectEqualStrings(c.transcribe_abi_hash, actual);
}

test "engine gets a status and no model for a missing model file" {
    var params: c.ModelLoadParams = undefined;
    c.transcribe_model_load_params_init(&params);
    params.backend = .cpu;
    var model: ?*c.Model = undefined;
    try std.testing.expectEqual(c.Status.file_not_found, c.transcribe_model_load_file("no-such-model.gguf", &params, &model));
    try std.testing.expectEqual(null, model);
}
