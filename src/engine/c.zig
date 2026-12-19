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

/// include/transcribe.h. Both return static strings.
pub extern fn transcribe_version() [*:0]const u8;
pub extern fn transcribe_version_commit() [*:0]const u8;

/// `transcribe_abi_struct` in include/transcribe.h, with the IDs the engine uses.
pub const AbiStruct = enum(c_int) {
    model_load_params = 0,
    _,
};

/// include/transcribe.h: the size of the struct, or 0 for an ID it doesn't know.
pub extern fn transcribe_abi_struct_size(which: AbiStruct) usize;
