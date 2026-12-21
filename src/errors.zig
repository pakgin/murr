//! Error codes that users, IPC clients, logs and `doctor` see (ROADMAP.md
//! section 4.12). Each module keeps its own error set and maps the errors that
//! reach users to these codes. For now they are the codes that murr-engine's
//! `error` frames carry.

/// The names are what IPC and logs print. Engine `error` frames carry the
/// values, so changing this enum bumps `version` in proto/engine.zig (R5.3).
pub const Code = enum(u8) {
    /// murr-engine got a frame it couldn't decode, or one its state doesn't allow.
    protocol = 1,
    /// The model file doesn't exist.
    model_missing = 2,
    /// The file isn't a speech-to-text model that murr-engine can load.
    model_invalid = 3,
    /// The GPU backend failed. The CPU may still work.
    backend_failed = 4,
    out_of_memory = 5,
    /// transcribe.cpp failed on the job's audio or options.
    transcribe_failed = 6,
};
