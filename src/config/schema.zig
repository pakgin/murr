//! Config keys and their defaults, from ROADMAP.md section 4.13. The only place
//! defaults are defined (R1.7). It holds the keys v0.1 uses; the rest arrive with
//! TOML loading in v0.2.

const std = @import("std");

pub const Config = struct {
    model: Model = .{},
    vad: Vad = .{},

    pub const Model = struct {
        /// A catalog id, or a path to a `.gguf` file.
        id: []const u8 = "whisper-small",
        quant: []const u8 = "Q8_0",
    };

    pub const Vad = struct {
        /// The speech probability, from 0 to 1, that counts as speech.
        threshold: f32 = 0.5,
        /// Audio kept on each side of a speech segment.
        pad_ms: u32 = 200,
        /// Silence after speech that ends `murr once`.
        once_silence_ms: u32 = 1200,
    };
};

test "config defaults are the values in ROADMAP.md section 4.13" {
    const defaults: Config = .{};
    try std.testing.expectEqualStrings("whisper-small", defaults.model.id);
    try std.testing.expectEqualStrings("Q8_0", defaults.model.quant);
    try std.testing.expectEqual(0.5, defaults.vad.threshold);
    try std.testing.expectEqual(200, defaults.vad.pad_ms);
    try std.testing.expectEqual(1200, defaults.vad.once_silence_ms);
}
