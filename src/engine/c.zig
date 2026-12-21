//! Hand-written externs for the C libraries murr-engine links; AGENTS.md rules out `@cImport`.

/// `struct ggml_backend_device` in ggml/include/ggml-backend.h.
pub const BackendDevice = opaque {};

/// ggml/include/ggml.h. Both return static strings.
pub extern fn ggml_version() [*:0]const u8;
pub extern fn ggml_commit() [*:0]const u8;

/// `struct ggml_backend_reg` and `struct ggml_backend` in ggml/include/ggml-backend.h.
pub const BackendReg = opaque {};
pub const Backend = opaque {};

/// ggml/include/ggml-backend.h. `ggml_backend_dev_get` and `ggml_backend_reg_dev_get`
/// assert that the index is below the count, and names and descriptions are
/// owned by ggml.
pub extern fn ggml_backend_dev_count() usize;
pub extern fn ggml_backend_dev_get(index: usize) *BackendDevice;
pub extern fn ggml_backend_dev_name(device: *BackendDevice) [*:0]const u8;
pub extern fn ggml_backend_dev_description(device: *BackendDevice) [*:0]const u8;
pub extern fn ggml_backend_reg_by_name(name: [*:0]const u8) ?*BackendReg;
pub extern fn ggml_backend_reg_dev_count(reg: *BackendReg) usize;
pub extern fn ggml_backend_reg_dev_get(reg: *BackendReg, index: usize) *BackendDevice;
/// Null when the device can't start a backend. `params` may be null.
pub extern fn ggml_backend_dev_init(device: *BackendDevice, params: ?[*:0]const u8) ?*Backend;
pub extern fn ggml_backend_free(backend: *Backend) void;

/// ggml/include/ggml-cpu.h: 1 when ggml-cpu was compiled with i8mm.
pub extern fn ggml_cpu_has_matmul_int8() c_int;

/// The digest in include/transcribe.abihash of the headers that the declarations
/// below match. It moves when a prototype, an enum value or a struct changes;
/// compare them with the headers before updating it.
pub const transcribe_abi_hash = "bbf5386cbd965136";

// The rest is include/transcribe.h, then include/transcribe/vad.h. Pass every
// `extern struct` to its `_init` function first: that sets `struct_size`, which
// the library checks, and the defaults.

/// Both return static strings.
pub extern fn transcribe_version() [*:0]const u8;
pub extern fn transcribe_version_commit() [*:0]const u8;

pub const Status = enum(c_int) {
    ok = 0,
    invalid_arg = 1,
    not_implemented = 2,
    file_not_found = 3,
    gguf = 4,
    unsupported_arch = 5,
    unsupported_variant = 6,
    oom = 7,
    backend = 8,
    sample_rate = 9,
    unsupported_language = 10,
    unsupported_task = 11,
    unsupported_timestamps = 12,
    aborted = 13,
    bad_struct_size = 14,
    unsupported_pnc = 15,
    unsupported_itn = 16,
    input_too_long = 17,
    output_truncated = 18,
    output_repetition = 19,
    unsupported_role = 20,
    input_too_short = 21,
    _,
};
/// A static string.
pub extern fn transcribe_status_string(status: Status) [*:0]const u8;

/// The IDs of the structs mirrored here. Each struct names its own as `abi`,
/// which abi_test.zig checks.
pub const AbiStruct = enum(c_int) {
    model_load_params = 0,
    session_params = 1,
    run_params = 2,
    capabilities = 4,
    timings = 5,
    vad_info = 24,
    vad_session_params = 25,
    vad_params = 26,
    vad_result = 27,
    vad_segment = 28,
};
/// Both return 0 for an ID the library doesn't know.
pub extern fn transcribe_abi_struct_size(which: AbiStruct) usize;
pub extern fn transcribe_abi_struct_align(which: AbiStruct) usize;

pub const LogLevel = enum(c_int) {
    none = 0,
    info = 1,
    warn = 2,
    err = 3,
    debug = 4,
    /// Continues the previous message's line.
    cont = 5,
    _,
};
pub const LogCallback = *const fn (level: LogLevel, message: [*:0]const u8, user_data: ?*anyopaque) callconv(.c) void;
/// Routes transcribe.cpp's and ggml's messages; null drops them. Call it once,
/// before any other thread uses the library.
pub extern fn transcribe_log_set(callback: ?LogCallback, user_data: ?*anyopaque) void;

pub extern fn transcribe_init_backends_default() Status;

pub const Model = opaque {};
/// `metal` fails the load when Metal isn't available; `auto` falls back to the CPU.
pub const BackendRequest = enum(c_int) { auto = 0, cpu = 1, metal = 2, _ };
pub const ModelLoadParams = extern struct {
    pub const abi: AbiStruct = .model_load_params;

    struct_size: u64,
    backend: BackendRequest,
    device: ?*anyopaque,
    no_mmap: bool,
    metadata_only: bool,
};
pub extern fn transcribe_model_load_params_init(params: *ModelLoadParams) void;
/// Sets `model` to null on failure. Null `params` means the defaults.
pub extern fn transcribe_model_load_file(path: [*:0]const u8, params: ?*const ModelLoadParams, model: *?*Model) Status;
/// Free every session of the model first. Null is a no-op.
pub extern fn transcribe_model_free(model: ?*Model) void;
/// These strings belong to the model. `backend` is the one in use, as in "metal".
pub extern fn transcribe_model_arch_string(model: *const Model) [*:0]const u8;
pub extern fn transcribe_model_variant_string(model: *const Model) [*:0]const u8;
pub extern fn transcribe_model_backend(model: *const Model) [*:0]const u8;

pub const Timestamps = enum(c_int) { none = 0, auto = 1, segment = 2, word = 3, token = 4, _ };
/// The arrays belong to the model, and are null when their count is 0.
pub const Capabilities = extern struct {
    pub const abi: AbiStruct = .capabilities;

    struct_size: u64,
    native_sample_rate: i32,
    n_languages: c_int,
    languages: ?[*]const [*:0]const u8,
    max_timestamp_kind: Timestamps,
    supports_language_detect: bool,
    supports_translate: bool,
    supports_streaming: bool,
    supports_spec_decode: bool,
    /// The longest audio one run takes; 0 means no practical limit.
    max_audio_ms: i64,
    n_translate_target_languages: c_int,
    translate_target_languages: ?[*]const [*:0]const u8,
};
pub extern fn transcribe_capabilities_init(capabilities: *Capabilities) void;
pub extern fn transcribe_model_get_capabilities(model: *const Model, capabilities: *Capabilities) Status;
/// The `RunParams` fields that only some models honor.
pub const Feature = enum(c_int) { vocabulary = 7, context_prompt = 8, _ };
pub extern fn transcribe_model_supports(model: *const Model, feature: Feature) bool;

/// Used by one thread at a time. The model must outlive it.
pub const Session = opaque {};
pub const SessionParams = extern struct {
    pub const abi: AbiStruct = .session_params;

    struct_size: u64,
    /// 0 lets the library choose.
    n_threads: c_int,
    kv_type: c_int,
    n_ctx: i32,
};
pub extern fn transcribe_session_params_init(params: *SessionParams) void;
pub extern fn transcribe_session_init(model: *Model, params: ?*const SessionParams, session: *?*Session) Status;
/// Null is a no-op.
pub extern fn transcribe_session_free(session: ?*Session) void;

/// Runs on the thread that called the library, between decode steps. Returning
/// true makes that call return `aborted`.
pub const AbortCallback = *const fn (user_data: ?*anyopaque) callconv(.c) bool;
pub extern fn transcribe_set_abort_callback(session: *Session, callback: ?AbortCallback, user_data: ?*anyopaque) void;

pub const Task = enum(c_int) { transcribe = 0, translate = 1, _ };
pub const RunParams = extern struct {
    pub const abi: AbiStruct = .run_params;

    struct_size: u64,
    task: Task,
    timestamps: Timestamps,
    pnc: c_int,
    itn: c_int,
    diarize: c_int,
    /// Null detects the language.
    language: ?[*:0]const u8,
    target_language: ?[*:0]const u8,
    keep_special_tags: bool,
    family: ?*const anyopaque,
    spec_k_drafts: i32,
    /// In priority order.
    vocabulary: ?[*]const [*:0]const u8,
    n_vocabulary: i32,
    prompt: ?[*:0]const u8,
    prefix: ?[*:0]const u8,
    transcript_style: c_int,
};
pub extern fn transcribe_run_params_init(params: *RunParams) void;
/// `pcm` is 16 kHz mono.
pub extern fn transcribe_run(session: *Session, pcm: [*]const f32, n_samples: c_int, params: ?*const RunParams) Status;
/// Both strings are valid until the session's next run or its free. The language
/// is empty when the run was given one or the model reports none.
pub extern fn transcribe_full_text(session: *const Session) [*:0]const u8;
pub extern fn transcribe_detected_language(session: *const Session) [*:0]const u8;

/// 0 means not measured.
pub const Timings = extern struct {
    pub const abi: AbiStruct = .timings;

    struct_size: u64,
    load_ms: f32,
    mel_ms: f32,
    encode_ms: f32,
    decode_ms: f32,
};
pub extern fn transcribe_timings_init(timings: *Timings) void;
pub extern fn transcribe_get_timings(session: *const Session, timings: *Timings) Status;

/// Used by one thread at a time. The model must outlive it.
pub const VadSession = opaque {};
pub const VadInfo = extern struct {
    pub const abi: AbiStruct = .vad_info;

    struct_size: u64,
    sample_rate: i32,
    frame_samples: i32,
};
pub extern fn transcribe_vad_info_init(info: *VadInfo) void;
pub extern fn transcribe_vad_get_info(model: *const Model, info: *VadInfo) Status;
pub const VadSessionParams = extern struct {
    pub const abi: AbiStruct = .vad_session_params;

    struct_size: u64,
    /// 0 lets the library choose.
    n_threads: i32,
};
pub extern fn transcribe_vad_session_params_init(params: *VadSessionParams) void;
pub extern fn transcribe_vad_session_init(model: *Model, params: ?*const VadSessionParams, session: *?*VadSession) Status;
/// Null is a no-op.
pub extern fn transcribe_vad_session_free(session: ?*VadSession) void;
pub extern fn transcribe_vad_set_abort_callback(session: *VadSession, callback: ?AbortCallback, user_data: ?*anyopaque) void;

pub const VadParams = extern struct {
    pub const abi: AbiStruct = .vad_params;

    struct_size: u64,
    threshold: f64,
    /// Negative derives it from `threshold`.
    neg_threshold: f64,
    min_speech_ms: i32,
    min_silence_ms: i32,
    speech_pad_ms: i32,
    /// 0 means no limit.
    max_speech_ms: i32,
};
pub extern fn transcribe_vad_params_init(params: *VadParams) void;
/// Finds the speech segments in a whole clip, and ends any stream. `pcm` is
/// 16 kHz mono here and in `transcribe_vad_stream_feed`.
pub extern fn transcribe_vad_run(session: *VadSession, pcm: [*]const f32, n_samples: c_int, params: ?*const VadParams) Status;
/// Scores the frames these samples complete, and keeps the rest for the next call.
/// A stream yields probabilities and never segments.
pub extern fn transcribe_vad_stream_feed(session: *VadSession, pcm: [*]const f32, n_samples: c_int) Status;
pub extern fn transcribe_vad_stream_reset(session: *VadSession) void;

/// What the last run or feed found.
pub const VadResult = extern struct {
    pub const abi: AbiStruct = .vad_result;

    struct_size: u64,
    n_probs: i32,
    /// The frame, from the start of the stream, that the first probability is for.
    first_frame: i64,
    /// Always 0 after a feed.
    n_segments: i32,
};
pub extern fn transcribe_vad_result_init(result: *VadResult) void;
pub extern fn transcribe_vad_get_result(session: *const VadSession, result: *VadResult) Status;
/// `n_probs` probabilities, valid until the next run, feed or free; null for none.
pub extern fn transcribe_vad_probs(session: *const VadSession) ?[*]const f32;
pub const VadSegment = extern struct {
    pub const abi: AbiStruct = .vad_segment;

    struct_size: u64,
    start_sample: i64,
    /// The first sample after the segment.
    end_sample: i64,
};
pub extern fn transcribe_vad_segment_init(segment: *VadSegment) void;
pub extern fn transcribe_vad_get_segment(session: *const VadSession, index: c_int, segment: *VadSegment) Status;
