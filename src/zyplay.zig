//! Raíz de `zyplay.wasm` (el compilador del playground, ver play/main.zig).
//! Está en `src/` para que los módulos del compilador que usa se importen
//! con `../` desde play/.
comptime {
    _ = @import("play/main.zig");
}
