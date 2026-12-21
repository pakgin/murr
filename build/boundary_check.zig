//! `zig build check-boundaries` (ROADMAP.md section 7.1, R1.3). It fails when
//! the daemon's modules, or the files they reach, use engine code, or when the
//! built daemon holds symbols of ggml, transcribe.cpp or C++.
//!
//!     boundary_check <daemon executable> <engine directory> (<module> <root file>)...

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

/// A Debug daemon for Linux is about 13 MiB.
const executable_max_bytes = 256 * 1024 * 1024;
const source_max_bytes = 4 * 1024 * 1024;

/// Symbol prefixes of the code only murr-engine links. Zig names its own symbols
/// after their file, as in `main.run`, so they don't match.
const forbidden = [_]struct { prefix: []const u8, library: []const u8 }{
    .{ .prefix = "ggml_", .library = "ggml" },
    .{ .prefix = "transcribe_", .library = "transcribe.cpp" },
    .{ .prefix = "_Z", .library = "C++" },
};

const Module = struct { name: []const u8, root: []const u8 };

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 5 or args.len % 2 == 0) {
        std.log.err("usage: boundary_check <daemon executable> <engine directory> (<module> <root file>)...", .{});
        return 2;
    }
    const modules = try arena.alloc(Module, (args.len - 3) / 2);
    for (modules, 0..) |*module, index| module.* = .{ .name = args[3 + 2 * index], .root = args[4 + 2 * index] };
    const dir: Io.Dir = .cwd();
    const imports = try checkImports(arena, init.io, dir, args[2], modules);
    const image = try dir.readFileAlloc(init.io, args[1], arena, .limited(executable_max_bytes));
    const symbols = try checkSymbols(arena, args[1], image);
    for ([_][]const []const u8{ imports, symbols }) |messages| {
        for (messages) |message| std.log.err("{s}", .{message});
    }
    return @intFromBool(imports.len + symbols.len > 0);
}

/// One message for each of `modules` rooted under `engine_dir`, each import of a
/// file there, and each import of a module that isn't in `modules`, whose files
/// would go unchecked. Paths are relative to `dir`. Imports in code the target
/// doesn't compile count too, so one host checks every platform's files.
fn checkImports(arena: std.mem.Allocator, io: Io, dir: Io.Dir, engine_dir: []const u8, modules: []const Module) ![]const []const u8 {
    const engine = try std.fs.path.resolveAlloc(arena, &.{engine_dir});
    var messages: std.ArrayList([]const u8) = .empty;
    var files: std.array_hash_map.String(void) = .empty;
    for (modules) |module| {
        const root = try std.fs.path.resolveAlloc(arena, &.{module.root});
        if (isInside(root, engine)) {
            try messages.append(arena, try std.fmt.allocPrint(arena, "the daemon's module {s} is {s}, which only murr-engine may use", .{ module.name, root }));
        } else {
            try files.put(arena, root, {});
        }
    }
    var index: usize = 0;
    while (index < files.count()) : (index += 1) {
        const file = files.keys()[index];
        const source = dir.readFileAllocOptions(io, file, arena, .limited(source_max_bytes), .of(u8), 0) catch |err| {
            try messages.append(arena, try std.fmt.allocPrint(arena, "cannot read {s}: {t}", .{ file, err }));
            continue;
        };
        for (try importNames(arena, source)) |import| {
            // Zig treats every name without these endings as a module.
            if (!std.mem.endsWith(u8, import, ".zig") and !std.mem.endsWith(u8, import, ".zon")) {
                if (!isKnownModule(modules, import)) {
                    try messages.append(arena, try std.fmt.allocPrint(arena, "{s} imports the module {s}, which build.zig didn't pass to this check", .{ file, import }));
                }
                continue;
            }
            const imported = try std.fs.path.resolveAlloc(arena, &.{ std.fs.path.dirname(file) orelse ".", import });
            if (isInside(imported, engine)) {
                try messages.append(arena, try std.fmt.allocPrint(arena, "{s} imports {s}, which only murr-engine may use", .{ file, imported }));
            } else if (std.mem.endsWith(u8, imported, ".zig")) {
                try files.put(arena, imported, {});
            }
        }
    }
    return messages.toOwnedSlice(arena);
}

fn isInside(path: []const u8, dir: []const u8) bool {
    return path.len > dir.len and std.mem.startsWith(u8, path, dir) and std.fs.path.isSep(path[dir.len]);
}

fn isKnownModule(modules: []const Module, name: []const u8) bool {
    if (std.mem.eql(u8, name, "std") or std.mem.eql(u8, name, "builtin")) return true;
    for (modules) |module| {
        if (std.mem.eql(u8, module.name, name)) return true;
    }
    return false;
}

/// What `source` passes to `@import`.
fn importNames(arena: std.mem.Allocator, source: [:0]const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var tokenizer: std.zig.Tokenizer = .init(source);
    var token = tokenizer.next();
    while (token.tag != .eof) : (token = tokenizer.next()) {
        if (token.tag != .builtin or !std.mem.eql(u8, source[token.loc.start..token.loc.end], "@import")) continue;
        if (tokenizer.next().tag != .l_paren) continue;
        const argument = tokenizer.next();
        if (argument.tag != .string_literal) continue;
        try names.append(arena, try std.zig.string_literal.parseAlloc(arena, source[argument.loc.start..argument.loc.end]));
    }
    return names.toOwnedSlice(arena);
}

/// One message for each forbidden library with symbols in `image`, the
/// executable at `path`. A stripped executable fails, since it proves nothing.
fn checkSymbols(arena: std.mem.Allocator, path: []const u8, image: []const u8) ![]const []const u8 {
    var messages: std.ArrayList([]const u8) = .empty;
    const names = try symbolNames(arena, image);
    if (names.len == 0) {
        try messages.append(arena, try std.fmt.allocPrint(arena, "{s} has no symbol table to check; build it without stripping, as Debug does", .{path}));
    }
    for (forbidden) |rule| {
        for (names) |name| {
            if (!std.mem.startsWith(u8, name, rule.prefix)) continue;
            try messages.append(arena, try std.fmt.allocPrint(arena, "{s} links {s}: it holds the symbol {s}", .{ path, rule.library, name }));
            break;
        }
    }
    return messages.toOwnedSlice(arena);
}

/// The names in the symbol table of a 64-bit ELF or Mach-O image, as C spells
/// them. Empty when the image is stripped. The names point into `image`.
fn symbolNames(arena: std.mem.Allocator, image: []const u8) ![]const []const u8 {
    if (std.mem.startsWith(u8, image, std.elf.MAGIC)) return elfSymbolNames(arena, image);
    return machoSymbolNames(arena, image);
}

fn elfSymbolNames(arena: std.mem.Allocator, image: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var header_reader: Io.Reader = .fixed(image);
    const header: std.elf.Header = try .read(&header_reader);
    if (!header.is_64) return error.UnsupportedElf;
    var sections: std.ArrayList(std.elf.Elf64_Shdr) = .empty;
    var iterator = header.iterateSectionHeadersBuffer(image);
    while (try iterator.next()) |section| try sections.append(arena, section);
    for (sections.items) |section| {
        if (section.sh_type != std.elf.SHT_SYMTAB) continue;
        if (section.sh_link >= sections.items.len) return error.TruncatedImage;
        const strings_section = sections.items[section.sh_link];
        const strings = try part(image, strings_section.sh_offset, strings_section.sh_size);
        var symbols: Io.Reader = .fixed(try part(image, section.sh_offset, section.sh_size));
        for (0..@intCast(section.sh_size / @sizeOf(std.elf.Elf64_Sym))) |_| {
            const symbol = try symbols.takeStruct(std.elf.Elf64_Sym, header.endian);
            try appendName(arena, &names, strings, symbol.st_name);
        }
    }
    return names.toOwnedSlice(arena);
}

fn machoSymbolNames(arena: std.mem.Allocator, image: []const u8) ![]const []const u8 {
    const macho = std.macho;
    var names: std.ArrayList([]const u8) = .empty;
    var header_reader: Io.Reader = .fixed(image);
    const header = try header_reader.takeStruct(macho.mach_header_64, .little);
    if (header.magic != macho.MH_MAGIC_64) return error.NeitherElfNorMacho;
    var commands: macho.LoadCommandIterator = try .init(&header, image[@sizeOf(macho.mach_header_64)..]);
    while (try commands.next()) |command| {
        if (command.hdr.cmd != .SYMTAB) continue;
        const table = command.cast(macho.symtab_command) orelse return error.TruncatedImage;
        const strings = try part(image, table.stroff, table.strsize);
        var symbols: Io.Reader = .fixed(try part(image, table.symoff, @as(u64, table.nsyms) * @sizeOf(macho.nlist_64)));
        for (0..table.nsyms) |_| {
            const symbol = try symbols.takeStruct(macho.nlist_64, .little);
            try appendName(arena, &names, strings, symbol.n_strx);
        }
    }
    // Mach-O puts an underscore before every C name.
    for (names.items) |*name| name.* = std.mem.cutPrefix(u8, name.*, "_") orelse name.*;
    return names.toOwnedSlice(arena);
}

fn appendName(arena: std.mem.Allocator, names: *std.ArrayList([]const u8), strings: []const u8, offset: u32) !void {
    if (offset >= strings.len) return error.TruncatedImage;
    const name = std.mem.sliceTo(strings[offset..], 0);
    if (name.len > 0) try names.append(arena, name);
}

fn part(image: []const u8, offset: u64, size: u64) error{TruncatedImage}![]const u8 {
    if (offset > image.len or size > image.len - offset) return error.TruncatedImage;
    return image[@intCast(offset)..][0..@intCast(size)];
}

test "boundary check names each use of engine code" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "src/engine", "src/daemon", "src/proto" }) |path| try tmp.dir.createDirPath(io, path);
    for ([_]struct { []const u8, []const u8 }{
        .{
            "src/main.zig",
            \\const std = @import("std");
            \\const brand = @import("brand");
            \\const daemon = @import("daemon/daemon.zig");
            \\// const c = @import("engine/comment.zig");
            \\const text = "@import(\"engine/string.zig\")";
        },
        .{
            "src/daemon/daemon.zig",
            \\const main = @import("../main.zig");
            \\const proto = @import("../proto/engine.zig");
            \\const supervisor = @import("supervisor.zig");
        },
        .{ "src/daemon/supervisor.zig", "const x = 1;" },
        .{ "src/brand.zig", "const name = 1;" },
        .{ "src/proto/engine.zig", "const zon = @import(\"messages.zon\");" },
        .{ "src/engine/main.zig", "const c = @import(\"c.zig\");" },
    }) |file| try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });

    const modules: []const Module = &.{
        .{ .name = "root", .root = "./src/main.zig" },
        .{ .name = "brand", .root = "./src/brand.zig" },
    };
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{}), try checkImports(arena, io, tmp.dir, "./src/engine", modules));

    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "src/main.zig imports the module brand, which build.zig didn't pass to this check",
    }), try checkImports(arena, io, tmp.dir, "./src/engine", modules[0..1]));

    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "the daemon's module brand is src/engine/main.zig, which only murr-engine may use",
    }), try checkImports(arena, io, tmp.dir, "./src/engine", &.{ modules[0], .{ .name = "brand", .root = "./src/engine/main.zig" } }));

    try tmp.dir.writeFile(io, .{ .sub_path = "src/daemon/supervisor.zig", .data =
        \\const c = if (false) @import("../engine/c.zig") else struct {};
    });
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "src/daemon/supervisor.zig imports src/engine/c.zig, which only murr-engine may use",
    }), try checkImports(arena, io, tmp.dir, "./src/engine", modules));
}

fn forbiddenFixture() callconv(.c) void {}

comptime {
    if (builtin.is_test) {
        for ([_][]const u8{ "ggml_boundary_fixture", "transcribe_boundary_fixture", "_Z8boundaryv" }) |name| {
            @export(&forbiddenFixture, .{ .name = name });
        }
    }
}

test "boundary check finds forbidden symbols in a real executable: this test's own" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    const path = try std.process.executablePathAlloc(io, arena);
    const image = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(executable_max_bytes));
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        "murr links ggml: it holds the symbol ggml_boundary_fixture",
        "murr links transcribe.cpp: it holds the symbol transcribe_boundary_fixture",
        "murr links C++: it holds the symbol _Z8boundaryv",
    }), try checkSymbols(arena, "murr", image));
}

test "boundary check fails a stripped executable instead of passing it" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const header: std.macho.mach_header_64 = .{ .magic = std.macho.MH_MAGIC_64, .cputype = std.macho.CPU_TYPE_ARM64 };
    const messages = try checkSymbols(arena_state.allocator(), "murr", std.mem.asBytes(&header));
    try std.testing.expectEqual(1, messages.len);
    try std.testing.expect(std.mem.startsWith(u8, messages[0], "murr has no symbol table"));
}
