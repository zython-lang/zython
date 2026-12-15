//! `zy bindgen cabecera.h`: genera las declaraciones de Zython de una
//! biblioteca de C a partir de su cabecera.
//!
//! La cabecera la lee `zig translate-c` (el mismo clang que usa Zig, con el
//! preprocesador completo), y de lo que devuelve se toman las funciones, las
//! constantes (`#define` numéricos y de texto, valores de `enum`), los structs
//! con campos de tipos simples y los tipos de callback. El resultado es un
//! módulo de Zython que se importa como cualquier otro:
//!
//! ```python
//! def demo_create(title: str, w: i32, h: i32) -> ptr:
//!     "extern: demo_create"
//!     return None
//! ```
//!
//! Lo que no tiene equivalente (funciones variádicas, structs pasados por
//! valor, `long double`) queda anotado en un comentario al final del archivo,
//! para que se vea qué falta en vez de desaparecer en silencio.
//!
//! Solo se exporta lo que pertenece a la biblioteca: los nombres que aparecen
//! en la propia cabecera, o los que empiezan por un prefijo de `--prefix`
//! (para cabeceras que incluyen otras de la misma biblioteca, como `SDL.h`).

const std = @import("std");
const Io = std.Io;
const Writer = std.Io.Writer;

pub const Options = struct {
    header: []const u8,
    /// Banderas para clang (`-I`, `-D`).
    cflags: []const []const u8 = &.{},
    prefixes: []const []const u8 = &.{},
    /// Archivo de salida; null es la salida estándar.
    output: ?[]const u8 = null,
};

const Field = struct { name: []const u8, ty: []const u8 };
const Struct = struct { name: []const u8, fields: []Field };
const Param = struct { name: []const u8, ty: []const u8 };
const Func = struct { name: []const u8, params: []Param, ret: []const u8, variadic: bool };
const Const = struct { name: []const u8, value: []const u8 };

const Parsed = struct {
    funcs: std.ArrayList(Func) = .empty,
    consts: std.ArrayList(Const) = .empty,
    structs: std.ArrayList(Struct) = .empty,
    /// `pub const Nombre = tipo;` (typedefs de enteros, de enums y de
    /// punteros a función).
    aliases: std.StringHashMapUnmanaged([]const u8) = .empty,
    opaques: std.StringHashMapUnmanaged(void) = .empty,
};

pub fn run(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, opts: Options, out: *Writer, err: *Writer) !void {
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(arena, &.{ @import("mod.zig").zig_exe, "translate-c", opts.header, "-lc" });
    try argv.appendSlice(arena, opts.cflags);
    const proc = std.process.run(gpa, io, .{ .argv = argv.items }) catch |e| {
        try err.print("error: could not read the C header ({s})\n", .{@errorName(e)});
        return error.BindgenFailed;
    };
    defer gpa.free(proc.stdout);
    defer gpa.free(proc.stderr);
    const ok = switch (proc.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        try err.writeAll(proc.stderr);
        try err.print("error: {s}: the header could not be read\n", .{opts.header});
        return error.BindgenFailed;
    }
    const header_src = std.Io.Dir.cwd().readFileAlloc(io, opts.header, arena, .limited(16 << 20)) catch "";

    var p = Parsed{};
    try parse(arena, try arena.dupe(u8, proc.stdout), &p);

    var buf = std.ArrayList(u8).empty;
    const n = try emit(arena, &p, opts, header_src, &buf);
    if (opts.output) |path| {
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = buf.items }) catch |e| {
            try err.print("error: could not write {s}: {s}\n", .{ path, @errorName(e) });
            return error.BindgenFailed;
        };
        try out.print("{s}: {d} functions, {d} constants, {d} structs ({d} declarations left for a C wrapper)\n", .{ path, n.funcs, n.consts, n.structs, n.skipped });
    } else {
        try out.writeAll(buf.items);
    }
}

// ── Lectura de la salida de translate-c ───────────────────────────────

fn parse(a: std.mem.Allocator, src: []const u8, p: *Parsed) !void {
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |raw| {
        // translate-c deja avisos al final de algunas líneas (`// ...`).
        const line = if (std.mem.indexOf(u8, raw, "; //")) |k| raw[0 .. k + 1] else raw;
        if (std.mem.startsWith(u8, line, "pub extern fn ")) {
            if (try parseFunc(a, line["pub extern fn ".len..])) |f| try p.funcs.append(a, f);
            continue;
        }
        if (!std.mem.startsWith(u8, line, "pub const ")) continue;
        const rest = line["pub const ".len..];
        // `pub const Nombre = extern struct {`: los campos, hasta `};`.
        if (std.mem.endsWith(u8, rest, "= extern struct {")) {
            const name = std.mem.trim(u8, rest[0 .. rest.len - "= extern struct {".len], " ");
            var fields = std.ArrayList(Field).empty;
            while (lines.next()) |fl| {
                if (std.mem.startsWith(u8, fl, "};")) break;
                const t = std.mem.trim(u8, fl, " ");
                if (std.mem.startsWith(u8, t, "pub ")) continue;
                const colon = std.mem.indexOfScalar(u8, t, ':') orelse continue;
                var ty = t[colon + 1 ..];
                if (std.mem.indexOf(u8, ty, " = ")) |eq| ty = ty[0..eq];
                ty = std.mem.trim(u8, ty, " ,");
                try fields.append(a, .{ .name = t[0..colon], .ty = ty });
            }
            try p.structs.append(a, .{ .name = name, .fields = fields.items });
            continue;
        }
        if (std.mem.endsWith(u8, rest, "= opaque {") or std.mem.endsWith(u8, rest, "= opaque {};")) {
            const eq = std.mem.indexOf(u8, rest, " = ").?;
            try p.opaques.put(a, rest[0..eq], {});
            continue;
        }
        const eq = std.mem.indexOf(u8, rest, " = ") orelse continue;
        if (!std.mem.endsWith(u8, rest, ";")) continue;
        var lhs = rest[0..eq];
        const rhs = rest[eq + 3 .. rest.len - 1];
        // `pub const DEMO_RED: c_int = 0;`
        if (std.mem.indexOfScalar(u8, lhs, ':')) |c| {
            lhs = lhs[0..c];
            if (literal(rhs)) |v| try p.consts.append(a, .{ .name = lhs, .value = v });
            continue;
        }
        // `pub const DEMO_VERSION = @as(c_int, 3);`, `= "demo";`, `= 7;`
        if (literal(rhs)) |v| {
            try p.consts.append(a, .{ .name = lhs, .value = v });
            continue;
        }
        // Un alias de tipo: `pub const DemoColor = c_uint;`
        try p.aliases.put(a, lhs, rhs);
    }
}

/// El valor de una constante, escrito como en Python (o null si no es un
/// número ni un texto).
fn literal(rhs_in: []const u8) ?[]const u8 {
    var rhs = std.mem.trim(u8, rhs_in, " ");
    // `__helpers.promoteIntLiteral(c_int, 0x8892, .hex)`: el valor es el
    // segundo argumento.
    if (std.mem.startsWith(u8, rhs, "__helpers.promoteIntLiteral(")) {
        var parts = std.mem.splitScalar(u8, rhs["__helpers.promoteIntLiteral(".len..], ',');
        _ = parts.next();
        const v = parts.next() orelse return null;
        return literal(v);
    }
    if (std.mem.startsWith(u8, rhs, "@as(")) {
        const comma = std.mem.indexOfScalar(u8, rhs, ',') orelse return null;
        if (!std.mem.endsWith(u8, rhs, ")")) return null;
        rhs = std.mem.trim(u8, rhs[comma + 1 .. rhs.len - 1], " ");
    }
    if (rhs.len == 0) return null;
    if (rhs[0] == '"') {
        // Solo textos sin escapes raros: lo demás no se arriesga.
        if (rhs.len < 2 or rhs[rhs.len - 1] != '"') return null;
        if (std.mem.indexOfScalar(u8, rhs[1 .. rhs.len - 1], '\\') != null) return null;
        return rhs;
    }
    var i: usize = 0;
    if (rhs[0] == '-') i = 1;
    if (i >= rhs.len) return null;
    for (rhs[i..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '_')) return null;
    }
    if (!std.ascii.isDigit(rhs[i])) return null;
    return rhs;
}

fn parseFunc(a: std.mem.Allocator, s: []const u8) !?Func {
    const open = std.mem.indexOfScalar(u8, s, '(') orelse return null;
    const name = s[0..open];
    // El paréntesis que cierra la lista (los tipos de callback llevan los suyos).
    var depth: usize = 0;
    var close: usize = open;
    for (s[open..], open..) |c, i| {
        if (c == '(') depth += 1;
        if (c == ')') {
            depth -= 1;
            if (depth == 0) {
                close = i;
                break;
            }
        }
    }
    const ret = std.mem.trim(u8, s[close + 1 ..], " ;");
    var params = std.ArrayList(Param).empty;
    var variadic = false;
    const inner = s[open + 1 .. close];
    var start: usize = 0;
    depth = 0;
    var k: usize = 0;
    while (k <= inner.len) : (k += 1) {
        const at_end = k == inner.len;
        if (!at_end) {
            const c = inner[k];
            if (c == '(') depth += 1;
            if (c == ')') depth -= 1;
            if (c != ',' or depth != 0) continue;
        }
        const piece = std.mem.trim(u8, inner[start..k], " ");
        start = k + 1;
        if (piece.len == 0) continue;
        if (std.mem.eql(u8, piece, "...")) {
            variadic = true;
            continue;
        }
        // Un prototipo sin nombres (`int f(int, char *)`) da solo el tipo.
        const colon = std.mem.indexOfScalar(u8, piece, ':');
        const fn_pos = std.mem.indexOf(u8, piece, "fn (");
        if (colon == null or (fn_pos != null and colon.? > fn_pos.?)) {
            try params.append(a, .{ .name = try std.fmt.allocPrint(a, "arg{d}", .{params.items.len}), .ty = piece });
            continue;
        }
        try params.append(a, .{ .name = piece[0..colon.?], .ty = std.mem.trim(u8, piece[colon.? + 1 ..], " ") });
    }
    return .{ .name = name, .params = params.items, .ret = ret, .variadic = variadic };
}

// ── Traducción de tipos ───────────────────────────────────────────────

const Ctx = struct {
    a: std.mem.Allocator,
    p: *Parsed,
    structs: std.StringHashMapUnmanaged(void) = .empty,
};

/// El tipo de Zython de un tipo de translate-c, o null si no tiene
/// equivalente. `ret` permite `None` (void).
fn mapType(c: *Ctx, t_in: []const u8, ret: bool) std.mem.Allocator.Error!?[]const u8 {
    const t = std.mem.trim(u8, t_in, " ");
    const eql = std.mem.eql;
    if (eql(u8, t, "void") or eql(u8, t, "anyopaque")) return if (ret) "None" else null;
    const simple = [_][2][]const u8{
        .{ "bool", "bool" },      .{ "c_int", "i32" },       .{ "c_uint", "u32" },
        .{ "c_short", "i16" },    .{ "c_ushort", "u16" },    .{ "c_long", "i64" },
        .{ "c_ulong", "u64" },    .{ "c_longlong", "i64" },  .{ "c_ulonglong", "u64" },
        .{ "c_char", "u8" },      .{ "u8", "u8" },           .{ "i8", "i8" },
        .{ "u16", "u16" },        .{ "i16", "i16" },         .{ "u32", "u32" },
        .{ "i32", "i32" },        .{ "u64", "u64" },         .{ "i64", "i64" },
        .{ "usize", "u64" },      .{ "isize", "i64" },       .{ "f32", "f32" },
        .{ "f64", "f64" },
    };
    for (simple) |m| if (eql(u8, t, m[0])) return m[1];
    // `const char *` es un texto; cualquier otro puntero, un `ptr`.
    if (eql(u8, t, "[*c]const u8") or eql(u8, t, "[*c]const c_char")) return "str";
    // `const GLubyte *`: un typedef de `unsigned char` también es texto.
    if (std.mem.startsWith(u8, t, "[*c]const ")) {
        var elem = t["[*c]const ".len..];
        var hops: usize = 0;
        while (c.p.aliases.get(elem)) |target| : (hops += 1) {
            if (hops > 8) break;
            elem = target;
        }
        if (eql(u8, elem, "u8") or eql(u8, elem, "c_char")) return "str";
    }
    if (std.mem.startsWith(u8, t, "[*c]") or std.mem.startsWith(u8, t, "?*") or
        std.mem.startsWith(u8, t, "*") or std.mem.startsWith(u8, t, "[*]"))
    {
        // Un puntero a función: un callback de Zython.
        if (std.mem.indexOf(u8, t, "fn (") != null) return try callbackType(c, t);
        return "ptr";
    }
    // Arrays de tamaño fijo (en campos): `[16]f32` → `array[f32, 16]`.
    if (t.len > 0 and t[0] == '[') {
        const close = std.mem.indexOfScalar(u8, t, ']') orelse return null;
        const n = t[1..close];
        for (n) |ch| if (!std.ascii.isDigit(ch)) return null;
        const inner = (try mapType(c, t[close + 1 ..], false)) orelse return null;
        if (eql(u8, inner, "str") or eql(u8, inner, "ptr")) return null;
        return try std.fmt.allocPrint(c.a, "array[{s}, {s}]", .{ inner, n });
    }
    // Un struct por valor no tiene equivalente (una instancia es un puntero).
    if (c.structs.contains(t)) return null;
    if (c.p.aliases.get(t)) |target| {
        if (eql(u8, target, t)) return null;
        return mapType(c, target, ret);
    }
    return null;
}

/// `?*const fn (code: c_int, user: ?*anyopaque) callconv(.c) void` →
/// `Callable[[i32, ptr], None]`.
fn callbackType(c: *Ctx, t: []const u8) !?[]const u8 {
    const fnpos = std.mem.indexOf(u8, t, "fn (").?;
    const f = (try parseFunc(c.a, try std.fmt.allocPrint(c.a, "cb{s}", .{t[fnpos + 3 ..]}))) orelse return "ptr";
    if (f.variadic) return "ptr";
    var ret = f.ret;
    if (std.mem.indexOf(u8, ret, "callconv(.c)")) |k| ret = std.mem.trim(u8, ret[k + "callconv(.c)".len ..], " ");
    var s = std.ArrayList(u8).empty;
    try s.appendSlice(c.a, "Callable[[");
    for (f.params, 0..) |prm, i| {
        const m = (try mapType(c, prm.ty, false)) orelse return "ptr";
        if (std.mem.startsWith(u8, m, "Callable")) return "ptr";
        if (i > 0) try s.appendSlice(c.a, ", ");
        try s.appendSlice(c.a, m);
    }
    try s.appendSlice(c.a, "], ");
    const r = (try mapType(c, ret, true)) orelse return "ptr";
    try s.appendSlice(c.a, r);
    try s.appendSlice(c.a, "]");
    return s.items;
}

/// Un cuerpo que da un valor del tipo: el archivo sigue siendo Python válido.
fn defaultValue(t: []const u8) []const u8 {
    const eql = std.mem.eql;
    if (eql(u8, t, "f32") or eql(u8, t, "f64")) return "0.0";
    if (eql(u8, t, "bool")) return "False";
    if (eql(u8, t, "str")) return "\"\"";
    if (eql(u8, t, "None") or eql(u8, t, "ptr") or std.mem.startsWith(u8, t, "Callable")) return "None";
    return "0";
}

// ── Filtro de nombres ─────────────────────────────────────────────────

/// ¿Es de la biblioteca? Los nombres que aparecen en la cabecera, o los que
/// empiezan por uno de los prefijos pedidos.
fn wanted(name: []const u8, opts: Options, header_src: []const u8) bool {
    if (name.len == 0 or name[0] == '_') return false;
    for (opts.prefixes) |pre| if (std.mem.startsWith(u8, name, pre)) return true;
    if (opts.prefixes.len > 0) return false;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, header_src, i, name)) |at| {
        const before_ok = at == 0 or !isIdent(header_src[at - 1]);
        const end = at + name.len;
        const after_ok = end >= header_src.len or !isIdent(header_src[end]);
        if (before_ok and after_ok) return true;
        i = at + 1;
    }
    return false;
}

fn isIdent(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

/// Un nombre de C que choca con una palabra reservada de Python.
fn pyName(a: std.mem.Allocator, n: []const u8) ![]const u8 {
    return pyNameEx(a, n, false);
}

/// Un parámetro tampoco tapa una función integrada que el cuerpo podría usar.
fn pyParam(a: std.mem.Allocator, n: []const u8) ![]const u8 {
    return pyNameEx(a, n, true);
}

fn pyNameEx(a: std.mem.Allocator, n: []const u8, param: bool) ![]const u8 {
    const kw = [_][]const u8{ "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield" };
    const builtins = [_][]const u8{ "type", "len", "id", "str", "list", "self" };
    // translate-c escribe `@"type"` para los nombres que Zig reserva.
    var name = n;
    if (std.mem.startsWith(u8, name, "@\"") and name.len > 3) name = name[2 .. name.len - 1];
    for (kw) |k| if (std.mem.eql(u8, name, k)) return std.fmt.allocPrint(a, "{s}_", .{name});
    if (param) for (builtins) |k| if (std.mem.eql(u8, name, k)) return std.fmt.allocPrint(a, "{s}_", .{name});
    return name;
}

// ── Escritura del módulo ──────────────────────────────────────────────

const Counts = struct { funcs: usize = 0, consts: usize = 0, structs: usize = 0, skipped: usize = 0 };

fn emit(a: std.mem.Allocator, p: *Parsed, opts: Options, header_src: []const u8, buf: *std.ArrayList(u8)) !Counts {
    var n = Counts{};
    var c = Ctx{ .a = a, .p = p };
    for (p.structs.items) |s| try c.structs.put(a, s.name, {});

    var w = buf;
    var skipped = std.ArrayList([]const u8).empty;
    const base = std.fs.path.basename(opts.header);
    try w.print(a, "# Declarations for {s}, generated by `zy bindgen`.\n", .{base});
    try w.appendSlice(a, "# The library is linked from build.zy (its `link:` section).\n");
    try w.appendSlice(a, "from typing import Callable\n");

    // Constantes, sin repetir (un `#define` y un enum pueden coincidir).
    var seen = std.StringHashMapUnmanaged(void).empty;
    var n_const: usize = 0;
    for (p.consts.items) |k| {
        if (!wanted(k.name, opts, header_src)) continue;
        if (seen.contains(k.name)) continue;
        try seen.put(a, k.name, {});
        if (n_const == 0) try w.appendSlice(a, "\n");
        n_const += 1;
        try w.print(a, "{s} = {s}\n", .{ try pyName(a, k.name), k.value });
    }

    // Structs con layout de C. translate-c nombra `struct_x` al de
    // `struct x {...}`; el typedef que lo nombra en la cabecera (`typedef
    // struct x x_t;`) es el nombre que se usa.
    var public_name = std.StringHashMapUnmanaged([]const u8).empty;
    {
        var it = p.aliases.iterator();
        while (it.next()) |e| {
            if (!c.structs.contains(e.value_ptr.*) or !wanted(e.key_ptr.*, opts, header_src)) continue;
            // Con varios typedefs (`z_stream_s`, `z_stream`), el más corto:
            // es el que usa el código.
            if (public_name.get(e.value_ptr.*)) |prev| if (prev.len <= e.key_ptr.len) continue;
            try public_name.put(a, e.value_ptr.*, e.key_ptr.*);
        }
    }
    for (p.structs.items) |s_in| {
        var s = s_in;
        if (public_name.get(s.name)) |pn| s.name = pn;
        if (!wanted(s.name, opts, header_src)) continue;
        var ok = s.fields.len > 0;
        var tys = try a.alloc([]const u8, s.fields.len);
        for (s.fields, 0..) |f, i| {
            const m = (try mapType(&c, f.ty, false)) orelse {
                ok = false;
                break;
            };
            if (std.mem.startsWith(u8, m, "Callable")) {
                tys[i] = "ptr";
            } else if (std.mem.eql(u8, m, "str")) {
                // Un `const char *` guardado en un struct no es un texto de
                // Zython: es un puntero.
                tys[i] = "ptr";
            } else tys[i] = m;
        }
        if (!ok) {
            try skipped.append(a, try std.fmt.allocPrint(a, "struct {s} (a field with no Python equivalent)", .{s.name}));
            continue;
        }
        n.structs += 1;
        try w.print(a, "\n\nclass {s}:\n    \"clayout\"\n\n    def __init__(self", .{s.name});
        for (s.fields, 0..) |f, i| try w.print(a, ", {s}: {s}", .{ try pyParam(a, f.name), tys[i] });
        try w.appendSlice(a, "):\n");
        for (s.fields) |f| {
            try w.print(a, "        self.{s} = {s}\n", .{ try pyName(a, f.name), try pyParam(a, f.name) });
        }
    }

    // Funciones.
    for (p.funcs.items) |f| {
        if (!wanted(f.name, opts, header_src)) continue;
        if (f.variadic) {
            try skipped.append(a, try std.fmt.allocPrint(a, "{s} (variadic)", .{f.name}));
            continue;
        }
        const ret = (try mapType(&c, f.ret, true)) orelse {
            try skipped.append(a, try std.fmt.allocPrint(a, "{s} (returns {s})", .{ f.name, f.ret }));
            continue;
        };
        var tys = try a.alloc([]const u8, f.params.len);
        var bad: ?[]const u8 = null;
        for (f.params, 0..) |prm, i| {
            tys[i] = (try mapType(&c, prm.ty, false)) orelse {
                bad = prm.ty;
                break;
            };
        }
        if (bad) |bt| {
            try skipped.append(a, try std.fmt.allocPrint(a, "{s} (parameter {s})", .{ f.name, bt }));
            continue;
        }
        n.funcs += 1;
        try w.print(a, "\n\ndef {s}(", .{try pyName(a, f.name)});
        for (f.params, 0..) |prm, i| {
            if (i > 0) try w.appendSlice(a, ", ");
            try w.print(a, "{s}: {s}", .{ try pyParam(a, prm.name), tys[i] });
        }
        try w.print(a, ") -> {s}:\n    \"extern: {s}\"\n    return {s}\n", .{ ret, f.name, defaultValue(ret) });
    }

    if (skipped.items.len > 0) {
        try w.appendSlice(a, "\n\n# Not declared here; call them through a small C wrapper:\n");
        for (skipped.items) |s| try w.print(a, "#   {s}\n", .{s});
    }
    n.consts = n_const;
    n.skipped = skipped.items.len;
    return n;
}
