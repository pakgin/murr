//! Frames between murr and murr-engine (ROADMAP.md section 4.4). Both
//! executables encode and decode with this file, so neither can drift from the
//! other's layout (R1.4).
//!
//! A frame is a header of `header_bytes`, the payload's length as a
//! little-endian `u32` and the message type as a `u8`, then a payload of at
//! most `payload_max_bytes`. The payload holds the message's fields in order,
//! with no padding:
//!
//! - an integer, or the bits of an `f32`, is little-endian;
//! - an enum is its `u8` value;
//! - a packed struct of flags is one byte whose unused bits are zero;
//! - a slice is its element count as a `u32`, then its elements. A string is
//!   a slice of bytes, not checked for UTF-8, since paths needn't be UTF-8.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const errors = @import("../errors.zig");

/// The protocol version in `hello`. A change to any message, type value or
/// encoding rule bumps it (R5.3).
pub const version: u16 = 1;
pub const header_bytes = 5;
pub const payload_max_bytes = 1024 * 1024;

/// What murr sends murr-engine.
pub const ToEngine = union(enum(u8)) {
    hello: Hello = 0x01,
    load: Load = 0x02,
    begin: Begin = 0x03,
    audio: Audio = 0x04,
    end: Job = 0x05,
    cancel: Job = 0x06,
    shutdown: void = 0x07,

    pub const Hello = struct { proto: u16 = version };

    pub const Load = struct {
        model_path: []const u8,
        vad_model_path: []const u8,
        backend: Backend,
        /// 0 lets transcribe.cpp choose.
        n_threads: u16,
    };

    pub const Begin = struct {
        job_id: u32,
        /// "auto" or an ISO 639-1 code.
        language: []const u8,
        task: Task,
        /// In priority order.
        vocabulary: []const []const u8,
        prompt: []const u8,
        vad: VadParams,
    };

    pub const Audio = struct {
        job_id: u32,
        /// 16 kHz mono.
        samples: []const f32,
    };
};

/// What murr-engine sends murr. These types have the high bit set, so a frame
/// sent the wrong way decodes as an unknown type.
pub const ToDaemon = union(enum(u8)) {
    hello: Hello = 0x81,
    loaded: Loaded = 0x82,
    vad: Vad = 0x83,
    result: Result = 0x84,
    no_speech: Job = 0x85,
    @"error": Error = 0x86,

    pub const Hello = struct {
        proto: u16 = version,
        transcribe_version: []const u8,
        transcribe_commit: []const u8,
    };

    pub const Loaded = struct {
        arch: []const u8,
        variant: []const u8,
        /// The backend in use, as transcribe.cpp names it, for example "metal".
        backend: []const u8,
        /// For example "Apple M1", or the Vulkan GPU's name.
        device: []const u8,
        capabilities: Capabilities,
        /// The language codes the model accepts, as transcribe.cpp reports them.
        languages: []const []const u8,
        load_ms: u32,
    };

    pub const Capabilities = packed struct(u2) {
        translate: bool,
        vocabulary: bool,
    };

    pub const Vad = struct {
        job_id: u32,
        event: VadEvent,
        /// From the start of the job's audio.
        at_ms: u32,
    };

    pub const VadEvent = enum(u8) { speech_start, speech_end };

    pub const Result = struct {
        job_id: u32,
        text: []const u8,
        /// Empty when `begin` named the language or the model reports none.
        detected_language: []const u8,
        audio_ms: u32,
        speech_ms: u32,
        vad_ms: u32,
        stt_ms: u32,
        total_ms: u32,
    };

    pub const Error = struct {
        /// 0 when the error belongs to no job.
        job_id: u32,
        code: errors.Code,
        message: []const u8,
    };
};

/// The fields of `end`, `cancel` and `no_speech`. Job IDs start at 1.
pub const Job = struct { job_id: u32 };

/// The values of `murr-engine --backend`.
pub const Backend = enum(u8) { auto, metal, vulkan, cpu };

pub const Task = enum(u8) { transcribe, translate };

pub const VadParams = struct {
    threshold: f32,
    pad_ms: u32,
};

pub const EncodeError = Io.Writer.Error || error{PayloadTooLarge};

/// Writes `message` as one frame. Nothing is written when its payload would
/// be longer than `payload_max_bytes`.
pub fn encode(comptime Message: type, writer: *Io.Writer, message: Message) EncodeError!void {
    const payload_len = switch (message) {
        inline else => |fields| encodedLen(fields),
    };
    if (payload_len > payload_max_bytes) return error.PayloadTooLarge;
    try writer.writeInt(u32, @intCast(payload_len), .little);
    try writer.writeByte(@backingInt(std.meta.activeTag(message)));
    switch (message) {
        inline else => |fields| try encodeValue(writer, fields),
    }
}

/// The length of the frame that `header` starts, which a reader needs before
/// it can pass the whole frame to `decode`.
pub fn frameLen(header: *const [header_bytes]u8) error{PayloadTooLarge}!usize {
    const payload_len = std.mem.readInt(u32, header[0..4], .little);
    if (payload_len > payload_max_bytes) return error.PayloadTooLarge;
    return header_bytes + payload_len;
}

pub const DecodeError = error{
    /// The frame ends before its header or its payload does, or a field
    /// reaches past the payload.
    Truncated,
    /// The header gives a payload longer than `payload_max_bytes`.
    PayloadTooLarge,
    /// Bytes follow the frame, or the payload's last field.
    TrailingBytes,
    UnknownType,
    /// An enum or a packed struct holds a value it doesn't define.
    InvalidValue,
    /// A `hello` from a peer on another protocol version.
    VersionMismatch,
    OutOfMemory,
};

/// Decodes `frame`, which holds one whole frame as `frameLen` measures it.
/// Every slice in the result is copied into `arena`, so `frame` can be reused
/// at once; free the slices by freeing the arena, which a failed decode can
/// leave allocations in too. The allocations are bounded by the frame: a list
/// of empty strings, the worst case, takes 16 bytes for each 4 it encodes.
pub fn decode(comptime Message: type, arena: Allocator, frame: []const u8) DecodeError!Message {
    if (frame.len < header_bytes) return error.Truncated;
    const frame_len = try frameLen(frame[0..header_bytes]);
    if (frame.len < frame_len) return error.Truncated;
    if (frame.len > frame_len) return error.TrailingBytes;
    const frame_type = std.enums.fromInt(std.meta.Tag(Message), frame[4]) orelse return error.UnknownType;
    const payload = frame[header_bytes..];
    // `hello` keeps its type and its leading `proto` in every version, so a peer
    // on another version reads as a mismatch whatever the rest of its layout.
    if (frame_type == .hello and payload.len >= @sizeOf(u16) and
        std.mem.readInt(u16, payload[0..2], .little) != version) return error.VersionMismatch;

    var cursor: Cursor = .{ .bytes = payload, .arena = arena };
    const message: Message = switch (frame_type) {
        inline else => |tag| @unionInit(Message, @tagName(tag), try cursor.take(@FieldType(Message, @tagName(tag)))),
    };
    if (cursor.bytes.len != 0) return error.TrailingBytes;
    return message;
}

/// Element types whose bytes in memory are their encoding, so a slice of them
/// is copied whole. `audio` frames go out about every 20 ms while recording.
fn copiesWhole(comptime T: type) bool {
    return T == u8 or (T == f32 and builtin.cpu.arch.endian() == .little);
}

/// How many bytes `value` encodes to. It saturates, so that a length past the
/// cap stays past it.
fn encodedLen(value: anytype) usize {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => return 0,
        .int, .float, .@"enum" => return @sizeOf(T),
        .@"struct" => |info| {
            if (info.layout == .@"packed") return @sizeOf(std.math.ByteAlignedInt(info.backing_integer.?));
            var len: usize = 0;
            inline for (info.field_names) |name| len +|= encodedLen(@field(value, name));
            return len;
        },
        .pointer => |info| {
            if (comptime copiesWhole(info.child)) return @sizeOf(u32) +| value.len *| @sizeOf(info.child);
            var len: usize = @sizeOf(u32);
            for (value) |item| len +|= encodedLen(item);
            return len;
        },
        else => @compileError("engine frames can't hold a " ++ @typeName(T)),
    }
}

fn encodeValue(writer: *Io.Writer, value: anytype) Io.Writer.Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => {},
        .int => try writer.writeInt(T, value, .little),
        .float => try writer.writeInt(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value), .little),
        .@"enum" => |info| try writer.writeInt(info.tag_type, @backingInt(value), .little),
        .@"struct" => |info| {
            if (info.layout == .@"packed") {
                return writer.writeInt(std.math.ByteAlignedInt(info.backing_integer.?), @backingInt(value), .little);
            }
            inline for (info.field_names) |name| try encodeValue(writer, @field(value, name));
        },
        .pointer => |info| {
            // `encode` checked the payload's length, so every count fits.
            try writer.writeInt(u32, @intCast(value.len), .little);
            if (comptime copiesWhole(info.child)) return writer.writeAll(std.mem.sliceAsBytes(value));
            for (value) |item| try encodeValue(writer, item);
        },
        else => @compileError("engine frames can't hold a " ++ @typeName(T)),
    }
}

/// The fewest bytes that an element of a slice encodes to.
fn minEncodedLen(comptime T: type) usize {
    return switch (@typeInfo(T)) {
        .int, .float => @sizeOf(T),
        .pointer => @sizeOf(u32),
        else => @compileError("engine frames have no slices of " ++ @typeName(T)),
    };
}

/// The part of a payload that is not decoded yet.
const Cursor = struct {
    bytes: []const u8,
    arena: Allocator,

    fn take(cursor: *Cursor, comptime T: type) DecodeError!T {
        switch (@typeInfo(T)) {
            .void => return {},
            .int => return std.mem.readInt(T, (try cursor.takeBytes(@sizeOf(T)))[0..@sizeOf(T)], .little),
            .float => return @bitCast(try cursor.take(@Int(.unsigned, @bitSizeOf(T)))),
            .@"enum" => |info| return std.enums.fromInt(T, try cursor.take(info.tag_type)) orelse error.InvalidValue,
            .@"struct" => |info| {
                if (info.layout == .@"packed") {
                    const Bits = info.backing_integer.?;
                    const bits = std.math.cast(Bits, try cursor.take(std.math.ByteAlignedInt(Bits))) orelse return error.InvalidValue;
                    const flags: T = @fromBackingInt(bits);
                    return flags;
                }
                var result: T = undefined;
                inline for (info.field_names, info.field_types) |name, Field| @field(result, name) = try cursor.take(Field);
                return result;
            },
            .pointer => |info| {
                const len = try cursor.take(u32);
                // Refuse a count the payload can't hold before allocating for it.
                if (len > cursor.bytes.len / minEncodedLen(info.child)) return error.Truncated;
                const items = try cursor.arena.alloc(info.child, len);
                if (comptime copiesWhole(info.child)) {
                    @memcpy(std.mem.sliceAsBytes(items), try cursor.takeBytes(len * @sizeOf(info.child)));
                } else for (items) |*item| {
                    item.* = try cursor.take(info.child);
                }
                return items;
            },
            else => @compileError("engine frames can't hold a " ++ @typeName(T)),
        }
    }

    fn takeBytes(cursor: *Cursor, len: usize) error{Truncated}![]const u8 {
        if (len > cursor.bytes.len) return error.Truncated;
        defer cursor.bytes = cursor.bytes[len..];
        return cursor.bytes[0..len];
    }
};

const to_engine_examples = [_]ToEngine{
    .{ .hello = .{} },
    .{ .load = .{
        .model_path = "/Users/example/models/whisper-small-Q8_0.gguf",
        .vad_model_path = "/Users/example/models/silero-vad-v6.2.gguf",
        .backend = .metal,
        .n_threads = 4,
    } },
    .{ .begin = .{
        .job_id = 7,
        .language = "auto",
        .task = .translate,
        .vocabulary = &.{ "Zig", "ggml", "", "Hyprland" },
        .prompt = "Notes about build systems.",
        .vad = .{ .threshold = 0.5, .pad_ms = 200 },
    } },
    .{ .begin = .{
        .job_id = 8,
        .language = "en",
        .task = .transcribe,
        .vocabulary = &.{},
        .prompt = "",
        .vad = .{ .threshold = 0.35, .pad_ms = 0 },
    } },
    .{ .audio = .{ .job_id = 7, .samples = &.{ 0.0, -1.0, 0.25, 1.0, 1e-40 } } },
    .{ .audio = .{ .job_id = 7, .samples = &.{} } },
    .{ .end = .{ .job_id = 7 } },
    .{ .cancel = .{ .job_id = 8 } },
    .shutdown,
};

const to_daemon_examples = [_]ToDaemon{
    .{ .hello = .{ .transcribe_version = "0.4.0", .transcribe_commit = "0123abc" } },
    .{ .loaded = .{
        .arch = "whisper",
        .variant = "small",
        .backend = "metal",
        .device = "Apple M1",
        .capabilities = .{ .translate = true, .vocabulary = false },
        .languages = &.{ "en", "de", "yue" },
        .load_ms = 850,
    } },
    .{ .vad = .{ .job_id = 7, .event = .speech_start, .at_ms = 120 } },
    .{ .vad = .{ .job_id = 7, .event = .speech_end, .at_ms = 1940 } },
    .{ .result = .{
        .job_id = 7,
        .text = "Hello from murr.",
        .detected_language = "en",
        .audio_ms = 2000,
        .speech_ms = 1820,
        .vad_ms = 4,
        .stt_ms = 180,
        .total_ms = 190,
    } },
    .{ .no_speech = .{ .job_id = 8 } },
    .{ .@"error" = .{ .job_id = 0, .code = .model_missing, .message = "/Users/example/models/gone.gguf: file not found" } },
};

/// Fails unless `examples` has a message of every type, so that a new message
/// can't miss the round-trip, truncation and fuzz tests.
fn expectEveryType(comptime Message: type, examples: []const Message) !void {
    const Type = std.meta.Tag(Message);
    inline for (@typeInfo(Type).@"enum".field_names) |name| {
        for (examples) |example| {
            if (std.meta.activeTag(example) == @field(Type, name)) break;
        } else {
            std.debug.print("no example of {s} in {s}\n", .{ name, @typeName(Message) });
            return error.TestExpectedExample;
        }
    }
}

fn expectRoundTrip(comptime Message: type, message: Message) !void {
    var frame: Io.Writer.Allocating = .init(std.testing.allocator);
    defer frame.deinit();
    try encode(Message, &frame.writer, message);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualDeep(message, try decode(Message, arena.allocator(), frame.written()));
}

test "proto engine messages to the engine survive a round trip" {
    try expectEveryType(ToEngine, &to_engine_examples);
    for (to_engine_examples) |message| try expectRoundTrip(ToEngine, message);
}

test "proto engine messages to the daemon survive a round trip" {
    try expectEveryType(ToDaemon, &to_daemon_examples);
    for (to_daemon_examples) |message| try expectRoundTrip(ToDaemon, message);
}

fn expectFrame(comptime Message: type, message: Message, expected: []const u8) !void {
    var frame: Io.Writer.Allocating = .init(std.testing.allocator);
    defer frame.deinit();
    try encode(Message, &frame.writer, message);
    try std.testing.expectEqualSlices(u8, expected, frame.written());
}

test "proto engine frames keep the layout of protocol version 1" {
    // These bytes change only together with `version` (R5.3).
    try std.testing.expectEqual(1, version);
    try expectFrame(ToEngine, .{ .hello = .{} }, "\x02\x00\x00\x00\x01" ++ "\x01\x00");
    try expectFrame(ToEngine, .shutdown, "\x00\x00\x00\x00\x07");
    try expectFrame(ToEngine, .{ .begin = .{
        .job_id = 1,
        .language = "en",
        .task = .translate,
        .vocabulary = &.{"Zig"},
        .prompt = "",
        .vad = .{ .threshold = 0.5, .pad_ms = 200 },
    } }, "\x22\x00\x00\x00\x03" ++
        "\x01\x00\x00\x00" ++
        "\x02\x00\x00\x00en" ++
        "\x01" ++
        "\x01\x00\x00\x00" ++ "\x03\x00\x00\x00Zig" ++
        "\x00\x00\x00\x00" ++
        "\x00\x00\x00\x3f" ++ "\xc8\x00\x00\x00");
    try expectFrame(ToEngine, .{ .audio = .{ .job_id = 2, .samples = &.{ 1.0, -2.0 } } }, "\x10\x00\x00\x00\x04" ++
        "\x02\x00\x00\x00" ++
        "\x02\x00\x00\x00" ++ "\x00\x00\x80\x3f" ++ "\x00\x00\x00\xc0");
    try expectFrame(ToDaemon, .{ .loaded = .{
        .arch = "w",
        .variant = "",
        .backend = "cpu",
        .device = "",
        .capabilities = .{ .translate = false, .vocabulary = true },
        .languages = &.{"en"},
        .load_ms = 1000,
    } }, "\x23\x00\x00\x00\x82" ++
        "\x01\x00\x00\x00w" ++
        "\x00\x00\x00\x00" ++
        "\x03\x00\x00\x00cpu" ++
        "\x00\x00\x00\x00" ++
        "\x02" ++
        "\x01\x00\x00\x00" ++ "\x02\x00\x00\x00en" ++
        "\xe8\x03\x00\x00");
    try expectFrame(ToDaemon, .{ .@"error" = .{ .job_id = 3, .code = .model_invalid, .message = "x" } }, "\x0a\x00\x00\x00\x86" ++
        "\x03\x00\x00\x00" ++
        "\x03" ++
        "\x01\x00\x00\x00x");
}

/// A frame of `frame_type` whose header gives the length of `payload`.
fn testFrame(comptime frame_type: u8, comptime payload: []const u8) []const u8 {
    const frame = comptime frame: {
        var header: [header_bytes]u8 = undefined;
        std.mem.writeInt(u32, header[0..4], payload.len, .little);
        header[4] = frame_type;
        break :frame header ++ payload[0..payload.len].*;
    };
    return &frame;
}

fn expectDecodeError(comptime Message: type, expected: DecodeError, frame: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(expected, decode(Message, arena.allocator(), frame));
}

fn expectTruncatedPrefixes(comptime Message: type, examples: []const Message) !void {
    for (examples) |message| {
        var frame: Io.Writer.Allocating = .init(std.testing.allocator);
        defer frame.deinit();
        try encode(Message, &frame.writer, message);
        const bytes = frame.written();
        for (0..bytes.len) |len| try expectDecodeError(Message, error.Truncated, bytes[0..len]);
    }
}

test "proto engine decode rejects every truncated frame" {
    try expectTruncatedPrefixes(ToEngine, &to_engine_examples);
    try expectTruncatedPrefixes(ToDaemon, &to_daemon_examples);
}

/// Job ID 7, as the hand-built frames below encode it.
const job_7 = "\x07\x00\x00\x00";
/// An empty string or list, or a `u32` of 0.
const empty = "\x00\x00\x00\x00";

test "proto engine decode rejects bytes after the frame or after its last field" {
    try expectDecodeError(ToEngine, error.TrailingBytes, "\x04\x00\x00\x00\x05" ++ job_7 ++ "\x00");
    try expectDecodeError(ToEngine, error.TrailingBytes, testFrame(0x05, job_7 ++ "\x00"));
    try expectDecodeError(ToEngine, error.TrailingBytes, testFrame(0x07, "\x00"));
    try expectDecodeError(ToDaemon, error.TrailingBytes, testFrame(0x85, job_7 ++ "\x00"));
}

test "proto engine frames over the payload cap fail from their header" {
    var header: [header_bytes]u8 = .{ 0, 0, 0, 0, 0x04 };
    std.mem.writeInt(u32, header[0..4], payload_max_bytes, .little);
    try std.testing.expectEqual(header_bytes + payload_max_bytes, try frameLen(&header));
    for ([_]u32{ payload_max_bytes + 1, std.math.maxInt(u32) }) |payload_len| {
        std.mem.writeInt(u32, header[0..4], payload_len, .little);
        try std.testing.expectError(error.PayloadTooLarge, frameLen(&header));
        try expectDecodeError(ToEngine, error.PayloadTooLarge, &header);
        try expectDecodeError(ToDaemon, error.PayloadTooLarge, &header);
    }
}

test "proto engine encode fills the payload cap and writes nothing past it" {
    const gpa = std.testing.allocator;
    // `audio` spends 8 bytes on the job ID and the sample count.
    const samples = try gpa.alloc(f32, (payload_max_bytes - 8) / @sizeOf(f32) + 1);
    defer gpa.free(samples);
    for (samples, 0..) |*sample, index| sample.* = @floatFromInt(index % 100);
    var frame: Io.Writer.Allocating = .init(gpa);
    defer frame.deinit();

    try std.testing.expectError(error.PayloadTooLarge, encode(ToEngine, &frame.writer, .{ .audio = .{ .job_id = 1, .samples = samples } }));
    try std.testing.expectEqual(0, frame.written().len);

    const fitting = samples[0 .. samples.len - 1];
    try encode(ToEngine, &frame.writer, .{ .audio = .{ .job_id = 1, .samples = fitting } });
    try std.testing.expectEqual(header_bytes + payload_max_bytes, frame.written().len);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const decoded = try decode(ToEngine, arena.allocator(), frame.written());
    try std.testing.expectEqualSlices(f32, fitting, decoded.audio.samples);
}

test "proto engine decode rejects unknown types and frames sent the wrong way" {
    for ([_]u8{ 0x00, 0x08, 0x80, 0x87, 0xff }) |frame_type| {
        const frame = [header_bytes]u8{ 0, 0, 0, 0, frame_type };
        try expectDecodeError(ToEngine, error.UnknownType, &frame);
        try expectDecodeError(ToDaemon, error.UnknownType, &frame);
    }
    try expectDecodeError(ToEngine, error.UnknownType, testFrame(0x85, job_7));
    try expectDecodeError(ToDaemon, error.UnknownType, testFrame(0x05, job_7));
}

test "proto engine decode refuses lengths past the payload before allocating" {
    // The failing allocator turns any allocation into error.OutOfMemory.
    for ([_][]const u8{
        // `begin` whose language claims 4 GiB.
        testFrame(0x03, job_7 ++ "\xff\xff\xff\xff" ++ "en"),
        // `begin` with 2 words in vocabulary and 4 bytes left, which hold at most 1.
        testFrame(0x03, job_7 ++ empty ++ "\x00" ++ "\x02\x00\x00\x00" ++ empty),
        // `audio` with 3 samples in 8 bytes.
        testFrame(0x04, job_7 ++ "\x03\x00\x00\x00" ++ empty ++ empty),
        // `audio` with half a sample.
        testFrame(0x04, job_7 ++ "\x01\x00\x00\x00" ++ "\x00\x00"),
    }) |frame| {
        try std.testing.expectError(error.Truncated, decode(ToEngine, std.testing.failing_allocator, frame));
    }
    // A word, and an error message, that claim more bytes than follow them.
    try expectDecodeError(ToEngine, error.Truncated, testFrame(0x03, job_7 ++ empty ++ "\x00" ++ "\x01\x00\x00\x00" ++ "\x09\x00\x00\x00Zig"));
    try expectDecodeError(ToDaemon, error.Truncated, testFrame(0x86, empty ++ "\x01" ++ "\x05\x00\x00\x00oops"));
}

test "proto engine decode rejects values that enums and flags don't define" {
    // `load` with backend 0xff.
    try expectDecodeError(ToEngine, error.InvalidValue, testFrame(0x02, empty ++ empty ++ "\xff" ++ "\x00\x00"));
    // `begin` with task 0xff.
    try expectDecodeError(ToEngine, error.InvalidValue, testFrame(0x03, job_7 ++ empty ++ "\xff"));
    // `vad` with event 0xff.
    try expectDecodeError(ToDaemon, error.InvalidValue, testFrame(0x83, job_7 ++ "\xff" ++ empty));
    // `error` with codes 0 and 0xff.
    try expectDecodeError(ToDaemon, error.InvalidValue, testFrame(0x86, empty ++ "\x00" ++ empty));
    try expectDecodeError(ToDaemon, error.InvalidValue, testFrame(0x86, empty ++ "\xff" ++ empty));
    // `loaded` with an unused capability bit set.
    try expectDecodeError(ToDaemon, error.InvalidValue, testFrame(0x82, empty ++ empty ++ empty ++ empty ++ "\x04" ++ empty ++ empty));
}

test "proto engine hello from another protocol version is a mismatch, whatever follows" {
    var frame: Io.Writer.Allocating = .init(std.testing.allocator);
    defer frame.deinit();
    try encode(ToEngine, &frame.writer, .{ .hello = .{ .proto = version + 1 } });
    try expectDecodeError(ToEngine, error.VersionMismatch, frame.written());
    // A later version may lay out the rest of its hello differently.
    try expectDecodeError(ToDaemon, error.VersionMismatch, testFrame(0x81, "\x02\x00" ++ "\xff\xff"));
    try expectDecodeError(ToDaemon, error.VersionMismatch, testFrame(0x81, "\x00\x00"));
    try expectDecodeError(ToEngine, error.Truncated, testFrame(0x01, "\x01"));
}

/// Bigger than every example frame, and small enough to fuzz quickly.
const fuzz_frame_max_bytes = 4096;

/// Decoding `frame` fails or gives a message that encodes back to `frame`,
/// so the decoder accepts no frame the encoder wouldn't write.
fn expectDecodeCanonical(comptime Message: type, frame: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const message = decode(Message, arena.allocator(), frame) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    var buffer: [fuzz_frame_max_bytes]u8 = undefined;
    var encoded: Io.Writer = .fixed(&buffer);
    try encode(Message, &encoded, message);
    try std.testing.expectEqualSlices(u8, frame, encoded.buffered());
}

fn fuzzDecode(_: void, smith: *std.testing.Smith) !void {
    var buffer: [fuzz_frame_max_bytes]u8 = undefined;
    const frame = buffer[0..smith.slice(&buffer)];
    // A header that matches the payload lets most inputs reach the payload's fields.
    if (frame.len >= header_bytes and smith.boolWeighted(1, 3)) {
        std.mem.writeInt(u32, frame[0..4], @intCast(frame.len - header_bytes), .little);
    }
    try expectDecodeCanonical(ToEngine, frame);
    try expectDecodeCanonical(ToDaemon, frame);
}

/// Adds each example as the input `fuzzDecode` reads: a `u32` length, then the frame.
fn appendCorpus(comptime Message: type, arena: Allocator, corpus: *std.ArrayList([]const u8), examples: []const Message) !void {
    for (examples) |message| {
        var input: Io.Writer.Allocating = .init(arena);
        try input.writer.writeInt(u32, 0, .little);
        try encode(Message, &input.writer, message);
        const bytes = input.written();
        std.mem.writeInt(u32, bytes[0..4], @intCast(bytes.len - @sizeOf(u32)), .little);
        try corpus.append(arena, bytes);
    }
}

test "proto engine decode survives any input and accepts only what encode writes" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var corpus: std.ArrayList([]const u8) = .empty;
    try appendCorpus(ToEngine, arena, &corpus, &to_engine_examples);
    try appendCorpus(ToDaemon, arena, &corpus, &to_daemon_examples);
    try std.testing.fuzz({}, fuzzDecode, .{ .corpus = corpus.items });
}
