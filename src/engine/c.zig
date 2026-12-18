//! Hand-written externs for the C libraries murr-engine links; AGENTS.md rules out `@cImport`.

/// `struct ggml_backend_device` in ggml/include/ggml-backend.h.
pub const BackendDevice = opaque {};

/// ggml/include/ggml.h. Both return static strings.
pub extern fn ggml_version() [*:0]const u8;
pub extern fn ggml_commit() [*:0]const u8;

/// ggml/include/ggml-backend.h. `ggml_backend_dev_get` asserts that the index
/// is below the count, and device names are owned by ggml.
pub extern fn ggml_backend_dev_count() usize;
pub extern fn ggml_backend_dev_get(index: usize) *BackendDevice;
pub extern fn ggml_backend_dev_name(device: *BackendDevice) [*:0]const u8;

/// ggml/include/ggml-cpu.h: 1 when ggml-cpu was compiled with i8mm.
pub extern fn ggml_cpu_has_matmul_int8() c_int;
