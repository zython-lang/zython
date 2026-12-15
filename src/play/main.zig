//! `zyplay.wasm`: el compilador de Zython para el playground del sitio.
//!
//! JavaScript (un Web Worker, `zython-site-dist/assets/js/zyplay-worker.js`)
//! escribe el programa en `zy_src_buf`, llama a `zy_compile(len)` y recibe un
//! módulo wasm (`zy_result_ptr`/`zy_result_len`) o el texto del error. Ese
//! módulo importa el runtime (`rt.zig`) y la memoria de este mismo
//! `zyplay.wasm`; su `run()` ejecuta el programa y la salida llega por
//! `js_write`.
//!
//! Frontend: el mismo del compilador (léxico, sintaxis, desazucarado, tipos,
//! monomorfización). Backend: `src/wasmgen/gen.zig`, porque el compilador de
//! Zig no corre en el navegador.
const std = @import("std");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const desugar = @import("../desugar.zig");
const types = @import("../types.zig");
const typechecker = @import("../typechecker.zig");
const mono = @import("../mono.zig");
const ast = @import("../ast.zig");
const gen = @import("../wasmgen/gen.zig");
pub const rt = @import("rt.zig");

comptime {
    _ = rt;
}

/// El programa que escribe JavaScript.
export var zy_src_buf: [1 << 20]u8 = undefined;
/// Los textos constantes del módulo generado van aquí (su segmento de datos
/// se carga en esta dirección de la memoria compartida).
var data_area: [4 << 20]u8 align(8) = undefined;

var result: []const u8 = "";
export fn zy_result_ptr() [*]const u8 {
    return result.ptr;
}
export fn zy_result_len() usize {
    return result.len;
}

var compile_arena = std.heap.ArenaAllocator.init(std.heap.wasm_allocator);

/// 0: `result` es el módulo; 1: `result` es el mensaje de error.
export fn zy_compile(len: usize) i32 {
    _ = compile_arena.reset(.free_all);
    const a = compile_arena.allocator();
    const src = zy_src_buf[0..len];
    result = compile(a, src) catch |e| {
        if (e == error.CompileError) return 1;
        result = std.fmt.allocPrint(a, "internal error: {s}", .{@errorName(e)}) catch "internal error";
        return 1;
    };
    return 0;
}

const file_name = "main.py";

fn errorAt(a: std.mem.Allocator, src: []const u8, line: usize, col: usize, msg: []const u8) error{CompileError} {
    // Como el compilador de escritorio: dónde, qué y la línea con su marca.
    var it = std.mem.splitScalar(u8, src, '\n');
    var k: usize = 1;
    var text: []const u8 = "";
    while (it.next()) |l| : (k += 1) if (k == line) {
        text = l;
        break;
    };
    const caret_pad = if (col > 1) col - 1 else 0;
    result = std.fmt.allocPrint(a, "{s}:{d}:{d}: error: {s}\n    {s}\n    {s}^\n", .{
        file_name, line, col, msg, text, (a.alloc(u8, caret_pad) catch &[_]u8{}),
    }) catch msg;
    // Los espacios de la marca.
    if (std.mem.lastIndexOfScalar(u8, result, '^')) |caret| {
        const r = @constCast(result);
        var i = caret;
        var n = caret_pad;
        while (n > 0 and i > 0) : (n -= 1) {
            i -= 1;
            r[i] = ' ';
        }
    }
    return error.CompileError;
}

fn compile(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    ast.files.clearRetainingCapacity();
    ast.sources.clearRetainingCapacity();
    try ast.files.append(a, file_name);
    try ast.sources.append(a, src);

    var lex = lexer.Lexer.init(a, src);
    const toks = lex.tokenize() catch
        return errorAt(a, src, lex.err_line, lex.err_col, lex.err_msg orelse "lexical error");
    var p = parser.Parser.init(a, toks);
    const prog = p.parseProgram() catch
        return errorAt(a, src, p.err_line, p.err_col, p.err_msg orelse "parse error");
    try desugar.run(a, prog);

    const store = try a.create(types.TypeStore);
    store.* = types.TypeStore.init(a);
    var tc = typechecker.TypeChecker.init(a, store);
    tc.check(prog) catch |e| {
        if (tc.diag) |d| return errorAt(a, src, d.line, d.col, d.msg);
        return e;
    };
    const m = try a.create(mono.Monomorphizer);
    m.* = mono.Monomorphizer.init(a, store);
    m.run(prog) catch |e| {
        if (m.diag) |d| return errorAt(a, src, d.line, d.col, d.msg);
        return e;
    };

    var g = gen.Gen.init(a, m, store);
    g.mod.data_base = @intCast(@intFromPtr(&data_area));
    const bin = g.emitProgram(prog) catch |e| {
        if (e == error.Unsupported) {
            const n = g.err_node.?;
            const msg = std.fmt.allocPrint(a, "{s}\n    (the in-browser compiler covers the core of the language; install Zython to run everything: https://zython-lang.org/install/)", .{g.err_msg}) catch g.err_msg;
            return errorAt(a, src, n.line, n.col, msg);
        }
        return e;
    };
    if (g.mod.data.items.len > data_area.len) return errorAt(a, src, 1, 1, "too many string constants for the browser playground");
    return bin;
}

pub fn main() void {}
