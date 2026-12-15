// Split into the `codegen/` directory (codegen/mod.zig). Re-exports the public
// surface so existing `@import("codegen.zig")` call sites keep working.
const mod = @import("codegen/mod.zig");

pub const CodegenError = mod.CodegenError;
pub const Codegen = mod.Codegen;

/// Bandera de diagnóstico: un marco de traza en **todas** las funciones, para
/// que el perfilador de memoria pueda decir cuál pidió cada reserva.
pub const all_frames = &mod.all_frames;
pub const target_web = &mod.target_web;
pub const lib_mode = &mod.lib_mode;
pub const core_mode = &mod.core_mode;
pub const free_threaded = &mod.free_threaded;
pub const safe_modules = &mod.safe_modules;
pub const safe_all = &mod.safe_all;
pub const fused = &mod.fused;
pub const fused_parallel = &mod.fused_parallel;
pub const comp_index = &mod.comp_index;
pub const spmd_off = &mod.spmd_off;
/// Los núcleos CUDA del programa (el CLI los baja a PTX; ver codegen/rt_cuda.zig).
pub const arrgen = mod.arrgen;
pub const lib_header = &mod.lib_header;
pub const pyext_name = &mod.pyext_name;
pub const debug_hooks = &mod.debug_hooks;
