//! RIFF WAVE files of 16 kHz mono audio, the format murr captures in (ROADMAP.md
//! section 4.3). `murr transcribe`, the `file:` audio backend and the test fixtures
//! read them with `read`; history recordings are written with `write`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const sample_rate_hz: u32 = 16_000;
const channel_count = 1;

/// 300 s, the default `audio.max_record_secs`, which ROADMAP.md section 4.3 sizes the
/// utterance copy for (9.6 MB as 16-bit). `read` allocates at most 19.2 MB for it, and
/// `write` refuses more, so murr never writes a file it can't read back (R3.8).
pub const max_samples: u32 = 300 * sample_rate_hz;

const format_tag_pcm = 0x0001;
const format_tag_ieee_float = 0x0003;
const format_tag_extensible = 0xfffe;
/// WAVEFORMAT plus the bits per sample, without the `cbSize` extension PCM leaves out.
const format_chunk_min_bytes = 16;
/// WAVEFORMATEXTENSIBLE: 18 bytes of WAVEFORMATEX and `extensible_extra_bytes`.
const extensible_chunk_bytes = 40;
const extensible_extra_bytes = 22;
const chunk_header_bytes = 8;
/// What `write` puts before the samples: the RIFF header, a 16-byte fmt chunk and the
/// data chunk's header.
const write_header_bytes = 44;
/// A standard subformat GUID is the 16-bit format tag followed by these bytes.
const subformat_guid_tail = [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 };
/// Dividing by 32768 maps -32768 to -1.0 exactly and 32767 to just under 1.0.
const pcm16_full_scale: f32 = 32768;
const pcm16_batch_samples = 2048;

const Encoding = enum(u16) {
    pcm16 = format_tag_pcm,
    float32 = format_tag_ieee_float,

    fn sampleBytes(encoding: Encoding) u16 {
        return switch (encoding) {
            .pcm16 => 2,
            .float32 => 4,
        };
    }
};

/// The variant picks the encoding `write` uses.
pub const Samples = union(Encoding) {
    pcm16: []const i16,
    float32: []const f32,
};

/// What a fmt chunk declares. For WAVE_FORMAT_EXTENSIBLE with a standard subformat,
/// `tag` is the subformat's tag.
pub const Format = struct {
    tag: u16,
    channels: u16,
    sample_rate_hz: u32,
    bits_per_sample: u16,

    pub fn format(found: Format, writer: *Io.Writer) Io.Writer.Error!void {
        switch (found.tag) {
            format_tag_pcm => try writer.print("{d}-bit PCM", .{found.bits_per_sample}),
            format_tag_ieee_float => try writer.print("{d}-bit float", .{found.bits_per_sample}),
            else => try writer.print("format tag 0x{x:0>4}, {d} bits", .{ found.tag, found.bits_per_sample }),
        }
        try writer.print(", {d} Hz, {d} channel{s}", .{ found.sample_rate_hz, found.channels, if (found.channels == 1) "" else "s" });
    }
};

pub const ReadError = Allocator.Error || error{
    ReadFailed,
    NotWave,
    /// The stream ends inside a header or a chunk.
    Truncated,
    /// No fmt chunk comes before the data chunk.
    MissingFormatChunk,
    DuplicateFormatChunk,
    /// The fmt chunk is too short, or its block alignment contradicts its format.
    InvalidFormatChunk,
    /// Not 16 kHz mono 16-bit PCM or 32-bit float. `found` says what it is.
    UnsupportedFormat,
    MissingDataChunk,
    /// The data chunk's size is not a whole number of samples.
    PartialSample,
    /// A float sample is NaN or infinite, which no capture backend produces.
    NonFiniteSample,
    /// More than `max_samples`.
    TooLong,
};

/// Decodes the first data chunk: 16-bit PCM to [-1, 1), float as stored. Other chunks
/// are skipped, and nothing after the data chunk is read. The caller owns the returned
/// slice and frees it with `gpa`. On `error.UnsupportedFormat`, `found` holds the
/// format the file declares.
pub fn read(gpa: Allocator, reader: *Io.Reader, found: *Format) ReadError![]f32 {
    // The RIFF size isn't checked: chunk sizes and the end of the stream bound every read.
    var header: [12]u8 = undefined;
    reader.readSliceAll(&header) catch |err| return truncated(err);
    if (!std.mem.eql(u8, header[0..4], "RIFF") or !std.mem.eql(u8, header[8..12], "WAVE")) return error.NotWave;

    var encoding: ?Encoding = null;
    while (try readChunkHeader(reader)) |chunk| {
        if (std.mem.eql(u8, &chunk.id, "data")) {
            return readData(gpa, reader, encoding orelse return error.MissingFormatChunk, chunk.size);
        }
        if (std.mem.eql(u8, &chunk.id, "fmt ")) {
            if (encoding != null) return error.DuplicateFormatChunk;
            encoding = try readFormat(reader, chunk.size, found);
        } else {
            try skip(reader, chunk.size);
        }
        try skip(reader, chunk.size % 2);
    }
    return if (encoding == null) error.MissingFormatChunk else error.MissingDataChunk;
}

const ChunkHeader = struct {
    id: [4]u8,
    size: u32,
};

/// Null at the end of the stream.
fn readChunkHeader(reader: *Io.Reader) ReadError!?ChunkHeader {
    var bytes: [chunk_header_bytes]u8 = undefined;
    const len = try reader.readSliceShort(&bytes);
    if (len == 0) return null;
    if (len < bytes.len) return error.Truncated;
    return .{ .id = bytes[0..4].*, .size = std.mem.readInt(u32, bytes[4..8], .little) };
}

fn readFormat(reader: *Io.Reader, size: u32, found: *Format) ReadError!Encoding {
    if (size < format_chunk_min_bytes) return error.InvalidFormatChunk;
    var bytes: [extensible_chunk_bytes]u8 = undefined;
    const fields = bytes[0..@min(size, bytes.len)];
    reader.readSliceAll(fields) catch |err| return truncated(err);
    try skip(reader, size - fields.len);

    found.* = .{
        .tag = std.mem.readInt(u16, bytes[0..2], .little),
        .channels = std.mem.readInt(u16, bytes[2..4], .little),
        .sample_rate_hz = std.mem.readInt(u32, bytes[4..8], .little),
        .bits_per_sample = std.mem.readInt(u16, bytes[14..16], .little),
    };
    if (found.tag == format_tag_extensible) {
        if (fields.len < extensible_chunk_bytes or
            std.mem.readInt(u16, bytes[16..18], .little) < extensible_extra_bytes) return error.InvalidFormatChunk;
        if (std.mem.eql(u8, bytes[26..40], &subformat_guid_tail)) found.tag = std.mem.readInt(u16, bytes[24..26], .little);
    }

    const encoding = std.enums.fromInt(Encoding, found.tag) orelse return error.UnsupportedFormat;
    if (found.bits_per_sample != encoding.sampleBytes() * 8 or
        found.channels != channel_count or
        found.sample_rate_hz != sample_rate_hz) return error.UnsupportedFormat;
    if (std.mem.readInt(u16, bytes[12..14], .little) != encoding.sampleBytes()) return error.InvalidFormatChunk;
    return encoding;
}

fn readData(gpa: Allocator, reader: *Io.Reader, encoding: Encoding, size: u32) ReadError![]f32 {
    if (size % encoding.sampleBytes() != 0) return error.PartialSample;
    const len = size / encoding.sampleBytes();
    if (len > max_samples) return error.TooLong;
    const samples = try gpa.alloc(f32, len);
    errdefer gpa.free(samples);

    switch (encoding) {
        .pcm16 => {
            var batch: [pcm16_batch_samples]i16 = undefined;
            var done: usize = 0;
            while (done < len) {
                const pcm = batch[0..@min(batch.len, len - done)];
                reader.readSliceEndian(i16, pcm, .little) catch |err| return truncated(err);
                for (pcm, samples[done..][0..pcm.len]) |sample, *out| out.* = @as(f32, @floatFromInt(sample)) / pcm16_full_scale;
                done += pcm.len;
            }
        },
        .float32 => {
            const bits: []u32 = @ptrCast(samples);
            reader.readSliceEndian(u32, bits, .little) catch |err| return truncated(err);
            for (samples) |sample| if (!std.math.isFinite(sample)) return error.NonFiniteSample;
        },
    }
    return samples;
}

fn skip(reader: *Io.Reader, len: usize) ReadError!void {
    reader.discardAll(len) catch |err| return truncated(err);
}

fn truncated(err: Io.Reader.Error) ReadError {
    return switch (err) {
        error.EndOfStream => error.Truncated,
        error.ReadFailed => error.ReadFailed,
    };
}

pub const WriteError = Io.Writer.Error || error{TooLong};

/// Writes a 44-byte header and the samples. The caller flushes `writer`.
pub fn write(writer: *Io.Writer, samples: Samples) WriteError!void {
    const encoding = std.meta.activeTag(samples);
    const len = switch (samples) {
        inline else => |values| values.len,
    };
    if (len > max_samples) return error.TooLong;
    const data_bytes: u32 = @intCast(len * encoding.sampleBytes());

    try writer.writeAll("RIFF");
    try writer.writeInt(u32, write_header_bytes - chunk_header_bytes + data_bytes, .little);
    try writer.writeAll("WAVEfmt ");
    try writer.writeInt(u32, format_chunk_min_bytes, .little);
    try writer.writeInt(u16, @backingInt(encoding), .little);
    try writer.writeInt(u16, channel_count, .little);
    try writer.writeInt(u32, sample_rate_hz, .little);
    try writer.writeInt(u32, sample_rate_hz * encoding.sampleBytes(), .little);
    try writer.writeInt(u16, encoding.sampleBytes(), .little);
    try writer.writeInt(u16, encoding.sampleBytes() * 8, .little);
    try writer.writeAll("data");
    try writer.writeInt(u32, data_bytes, .little);
    switch (samples) {
        .pcm16 => |pcm| try writer.writeSliceEndian(i16, pcm, .little),
        .float32 => |float| try writer.writeSliceEndian(u32, @ptrCast(float), .little),
    }
}

fn le16(comptime value: u16) [2]u8 {
    var bytes: [2]u8 = undefined;
    std.mem.writeInt(u16, &bytes, value, .little);
    return bytes;
}

fn le32(comptime value: u32) [4]u8 {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, value, .little);
    return bytes;
}

fn testChunk(comptime id: *const [4]u8, comptime body: []const u8) []const u8 {
    return comptime id ++ le32(body.len) ++ body ++ if (body.len % 2 == 1) "\x00" else "";
}

fn testWave(comptime chunks: []const u8) []const u8 {
    return comptime "RIFF" ++ le32("WAVE".len + chunks.len) ++ "WAVE" ++ chunks;
}

fn testFormat(comptime tag: u16, comptime channels: u16, comptime rate_hz: u32, comptime bits: u16) []const u8 {
    const block_bytes = channels * bits / 8;
    return comptime testChunk("fmt ", &(le16(tag) ++ le16(channels) ++ le32(rate_hz) ++ le32(rate_hz * block_bytes) ++ le16(block_bytes) ++ le16(bits)));
}

fn testExtensible(comptime subformat_guid: []const u8, comptime channels: u16, comptime rate_hz: u32, comptime bits: u16) []const u8 {
    const block_bytes = channels * bits / 8;
    return comptime testChunk("fmt ", le16(format_tag_extensible) ++ le16(channels) ++ le32(rate_hz) ++ le32(rate_hz * block_bytes) ++
        le16(block_bytes) ++ le16(bits) ++ le16(extensible_extra_bytes) ++ le16(bits) ++ le32(0) ++ subformat_guid);
}

const test_pcm16_format = testFormat(format_tag_pcm, 1, sample_rate_hz, 16);
const test_float32_format = testFormat(format_tag_ieee_float, 1, sample_rate_hz, 32);
const test_pcm16_data = testChunk("data", &(le16(0x4000) ++ le16(0xc000)));
const test_skipped_chunks = testWave(testChunk("JUNK", "odd") ++ test_pcm16_format ++ testChunk("LIST", "INFOx") ++
    testChunk("fact", &le32(2)) ++ test_pcm16_data ++ testChunk("id3 ", "after data"));

fn testRead(bytes: []const u8) ReadError![]f32 {
    var reader: Io.Reader = .fixed(bytes);
    var found: Format = undefined;
    return read(std.testing.allocator, &reader, &found);
}

test "wav 16-bit PCM round trip is exact and writes the canonical header" {
    const pcm = [_]i16{ std.math.minInt(i16), -1, 0, 1, std.math.maxInt(i16) };
    var buffer: [64]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try write(&writer, .{ .pcm16 = &pcm });
    try std.testing.expectEqualSlices(u8, "RIFF\x2e\x00\x00\x00WAVEfmt \x10\x00\x00\x00" ++
        "\x01\x00\x01\x00\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00" ++
        "data\x0a\x00\x00\x00\x00\x80\xff\xff\x00\x00\x01\x00\xff\x7f", writer.buffered());

    const samples = try testRead(writer.buffered());
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqualSlices(f32, &.{ -1, -1.0 / 32768.0, 0, 1.0 / 32768.0, 32767.0 / 32768.0 }, samples);
}

test "wav 32-bit float round trip keeps every bit" {
    const float = [_]f32{ -1, 1, 0.25, -0.0, std.math.floatTrueMin(f32), 3 };
    var buffer: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try write(&writer, .{ .float32 = &float });
    try std.testing.expectEqualSlices(u8, "RIFF\x3c\x00\x00\x00WAVEfmt \x10\x00\x00\x00" ++
        "\x03\x00\x01\x00\x80\x3e\x00\x00\x00\xfa\x00\x00\x04\x00\x20\x00data\x18\x00\x00\x00", writer.buffered()[0..44]);

    const samples = try testRead(writer.buffered());
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqualSlices(u32, @ptrCast(&float), @ptrCast(samples));
}

test "wav reads and writes max_samples and refuses one more" {
    const gpa = std.testing.allocator;
    const pcm = try gpa.alloc(i16, max_samples + 1);
    defer gpa.free(pcm);
    @memset(pcm, 0);
    var discard_buffer: [64]u8 = undefined;
    var discarding: Io.Writer.Discarding = .init(&discard_buffer);
    try std.testing.expectError(error.TooLong, write(&discarding.writer, .{ .pcm16 = pcm }));

    var file: Io.Writer.Allocating = .init(gpa);
    defer file.deinit();
    try write(&file.writer, .{ .pcm16 = pcm[0..max_samples] });
    const samples = try testRead(file.written());
    defer gpa.free(samples);
    try std.testing.expectEqual(max_samples, samples.len);

    // failing_allocator proves the length is checked before anything is allocated.
    var reader: Io.Reader = .fixed(testWave(test_pcm16_format ++ "data" ++ le32((max_samples + 1) * 2)));
    var found: Format = undefined;
    try std.testing.expectError(error.TooLong, read(std.testing.failing_allocator, &reader, &found));
}

test "wav read skips unknown chunks, their pad bytes and everything after the data" {
    const samples = try testRead(test_skipped_chunks ++ "trailing");
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, -0.5 }, samples);
}

test "wav read works through a reader that returns one byte at a time" {
    var buffer: [1]u8 = undefined;
    var one_byte: std.testing.Reader = .init(&buffer, &.{.{ .buffer = test_skipped_chunks }});
    one_byte.artificial_limit = .limited(1);
    var found: Format = undefined;
    const samples = try read(std.testing.allocator, &one_byte.interface, &found);
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, -0.5 }, samples);
}

test "wav read accepts WAVE_FORMAT_EXTENSIBLE with a PCM or float subformat" {
    const pcm = try testRead(testWave(testExtensible(&le16(format_tag_pcm) ++ subformat_guid_tail, 1, sample_rate_hz, 16) ++ test_pcm16_data));
    defer std.testing.allocator.free(pcm);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, -0.5 }, pcm);

    const float = try testRead(testWave(testExtensible(&le16(format_tag_ieee_float) ++ subformat_guid_tail, 1, sample_rate_hz, 32) ++
        testChunk("data", &le32(@bitCast(@as(f32, -0.75))))));
    defer std.testing.allocator.free(float);
    try std.testing.expectEqualSlices(f32, &.{-0.75}, float);
}

test "wav read rejects other formats and names the one it found" {
    const cases = comptime [_]struct { format_chunk: []const u8, found: []const u8 }{
        .{ .format_chunk = testFormat(format_tag_pcm, 2, 44_100, 16), .found = "16-bit PCM, 44100 Hz, 2 channels" },
        .{ .format_chunk = testFormat(format_tag_pcm, 1, sample_rate_hz, 24), .found = "24-bit PCM, 16000 Hz, 1 channel" },
        .{ .format_chunk = testFormat(format_tag_pcm, 1, 8_000, 16), .found = "16-bit PCM, 8000 Hz, 1 channel" },
        .{ .format_chunk = testFormat(format_tag_ieee_float, 1, sample_rate_hz, 64), .found = "64-bit float, 16000 Hz, 1 channel" },
        .{ .format_chunk = testFormat(0x0007, 1, sample_rate_hz, 8), .found = "format tag 0x0007, 8 bits, 16000 Hz, 1 channel" },
        .{
            .format_chunk = testExtensible(&le16(format_tag_pcm) ++ subformat_guid_tail, 2, 48_000, 24),
            .found = "24-bit PCM, 48000 Hz, 2 channels",
        },
        .{
            .format_chunk = testExtensible(&@as([16]u8, @splat(0x01)), 1, sample_rate_hz, 16),
            .found = "format tag 0xfffe, 16 bits, 16000 Hz, 1 channel",
        },
    };
    inline for (cases) |case| {
        var reader: Io.Reader = .fixed(testWave(case.format_chunk ++ test_pcm16_data));
        var found: Format = undefined;
        try std.testing.expectError(error.UnsupportedFormat, read(std.testing.allocator, &reader, &found));
        try std.testing.expectFmt(case.found, "{f}", .{found});
    }
}

test "wav read rejects malformed, truncated and oversized files" {
    const extensible_pcm16 = comptime le16(format_tag_extensible) ++ test_pcm16_format[10..24];
    const cases = comptime [_]struct { name: []const u8, bytes: []const u8, err: ReadError }{
        .{ .name = "empty", .bytes = "", .err = error.Truncated },
        .{ .name = "short RIFF header", .bytes = "RIFF", .err = error.Truncated },
        .{ .name = "big-endian RIFX", .bytes = "RIFX" ++ le32(4) ++ "WAVE", .err = error.NotWave },
        .{ .name = "RIFF of another form", .bytes = "RIFF" ++ le32(4) ++ "AVI ", .err = error.NotWave },
        .{ .name = "no chunks", .bytes = testWave(""), .err = error.MissingFormatChunk },
        .{ .name = "no fmt", .bytes = testWave(test_pcm16_data), .err = error.MissingFormatChunk },
        .{ .name = "data before fmt", .bytes = testWave(test_pcm16_data ++ test_pcm16_format), .err = error.MissingFormatChunk },
        .{ .name = "no data", .bytes = testWave(test_pcm16_format ++ testChunk("LIST", "INFO")), .err = error.MissingDataChunk },
        .{ .name = "two fmt", .bytes = testWave(test_pcm16_format ++ test_pcm16_format ++ test_pcm16_data), .err = error.DuplicateFormatChunk },
        .{ .name = "fmt under 16 bytes", .bytes = testWave(testChunk("fmt ", "short") ++ test_pcm16_data), .err = error.InvalidFormatChunk },
        .{
            .name = "block align of 4 for 16-bit mono",
            .bytes = testWave(testChunk("fmt ", test_pcm16_format[8..20] ++ le16(4) ++ le16(16)) ++ test_pcm16_data),
            .err = error.InvalidFormatChunk,
        },
        .{
            .name = "extensible without its extension",
            .bytes = testWave(testChunk("fmt ", extensible_pcm16) ++ test_pcm16_data),
            .err = error.InvalidFormatChunk,
        },
        .{
            .name = "extensible with cbSize 0",
            .bytes = testWave(testChunk("fmt ", extensible_pcm16 ++ le16(0) ++ @as([22]u8, @splat(0))) ++ test_pcm16_data),
            .err = error.InvalidFormatChunk,
        },
        .{ .name = "odd 16-bit data", .bytes = testWave(test_pcm16_format ++ testChunk("data", "abc")), .err = error.PartialSample },
        .{ .name = "float data of 6 bytes", .bytes = testWave(test_float32_format ++ testChunk("data", "abcdef")), .err = error.PartialSample },
        .{ .name = "cut inside a chunk header", .bytes = testWave(test_pcm16_format) ++ "dat", .err = error.Truncated },
        .{ .name = "fmt past the end", .bytes = testWave(test_pcm16_format[0..12]), .err = error.Truncated },
        .{ .name = "data past the end", .bytes = testWave(test_pcm16_format ++ "data" ++ le32(8) ++ le16(1) ++ le16(2)), .err = error.Truncated },
        .{ .name = "huge unknown chunk", .bytes = testWave(test_pcm16_format ++ "LIST" ++ le32(0xffff_ffff) ++ "INFO"), .err = error.Truncated },
        .{ .name = "missing pad byte", .bytes = testWave(test_pcm16_format ++ "LIST" ++ le32(3) ++ "abc"), .err = error.Truncated },
        .{ .name = "huge data", .bytes = testWave(test_pcm16_format ++ "data" ++ le32(0xffff_fffe)), .err = error.TooLong },
        .{ .name = "NaN", .bytes = testWave(test_float32_format ++ testChunk("data", &le32(0x7fc0_0000))), .err = error.NonFiniteSample },
        .{ .name = "infinity", .bytes = testWave(test_float32_format ++ testChunk("data", &le32(0xff80_0000))), .err = error.NonFiniteSample },
    };
    for (cases) |case| {
        errdefer std.debug.print("case: {s}\n", .{case.name});
        try std.testing.expectError(case.err, testRead(case.bytes));
    }
}

const fuzz_input_max_bytes = 4096;

/// `std.testing.Smith.slice` reads a 32-bit length before the bytes.
fn fuzzInput(comptime bytes: []const u8) []const u8 {
    return comptime le32(bytes.len) ++ bytes;
}

test "wav read fuzz: any input gives finite samples or an error" {
    try std.testing.fuzz({}, fuzzRead, .{ .corpus = &.{
        fuzzInput(test_skipped_chunks),
        fuzzInput(testWave(test_float32_format ++ testChunk("data", &le32(@bitCast(@as(f32, 0.5)))))),
        fuzzInput(testWave(testExtensible(&le16(format_tag_ieee_float) ++ subformat_guid_tail, 1, sample_rate_hz, 32) ++ test_pcm16_data)),
    } });
}

fn fuzzRead(_: void, smith: *std.testing.Smith) anyerror!void {
    var input: [fuzz_input_max_bytes]u8 = undefined;
    const len = smith.slice(&input);
    var reader: Io.Reader = .fixed(input[0..len]);
    var found: Format = undefined;
    // Every error is a valid answer to arbitrary bytes; the fuzzer looks for crashes,
    // hangs, leaks and samples the bytes can't hold.
    const samples = read(std.testing.allocator, &reader, &found) catch return;
    defer std.testing.allocator.free(samples);
    try std.testing.expect(samples.len * 2 <= len);
    for (samples) |sample| try std.testing.expect(std.math.isFinite(sample));
}
