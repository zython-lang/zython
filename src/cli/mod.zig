//! The `zy` command line: `build`, `run`, `check`, `emit`, `bindgen`, ...; runs
//! the pipeline and the Zig backend, and turns Zig errors into Python lines.

const std = @import("std");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const typechecker = @import("../typechecker.zig");
const mono = @import("../mono.zig");
const codegen = @import("../codegen.zig");
const buildzy = @import("../buildzy.zig");
const modules = @import("../modules/mod.zig");
const desugar = @import("../desugar.zig");
const web_host = @import("web_host.zig");
const bindgen = @import("bindgen.zig");
const backend = @import("backend.zig");

const Io = std.Io;
const Dir = std.Io.Dir;
const Writer = std.Io.Writer;

pub const VERSION = "0.1.1";

/// Whether compiler diagnostics get ANSI color (matches CPython 3.14 and
/// runtime tracebacks): PYTHON_COLORS (0/1) first, then NO_COLOR, FORCE_COLOR,
/// TERM=dumb, and whether stderr is a terminal.
fn cliUseColor() bool {
    if (cli_env) |env| {
        if (env.get("PYTHON_COLORS")) |v| {
            if (std.mem.eql(u8, v, "0")) return false;
            if (std.mem.eql(u8, v, "1")) return true;
        }
        if (env.get("NO_COLOR")) |v| if (v.len > 0) return false;
        if (env.get("FORCE_COLOR")) |v| if (v.len > 0) return true;
        if (env.get("TERM")) |v| if (std.mem.eql(u8, v, "dumb")) return false;
    }
    if (@import("builtin").os.tag == .linux) {
        var t: std.os.linux.termios = undefined;
        return std.os.linux.ioctl(2, std.os.linux.T.CGETS, @intFromPtr(&t)) == 0;
    }
    return false;
}

/// A compiler error with source location, rendered uniformly to the user.
pub const SourceError = struct {
    file: []const u8,
    msg: []const u8,
    line: usize,
    col: usize,

    /// El texto del fichero, si no está entre los de la compilación.
    src: ?[]const u8 = null,

    /// `error: f.py:3:9: mensaje`, and underneath the source line with a caret
    /// underline (colored when stderr is a terminal or FORCE_COLOR/PYTHON_COLORS=1).
    fn print(self: SourceError, w: *Writer) void {
        const col = cliUseColor();
        const c_err = if (col) "\x1b[1;31m" else "";
        const c_bold = if (col) "\x1b[1m" else "";
        const c_cyan = if (col) "\x1b[36m" else "";
        const c_rst = if (col) "\x1b[0m" else "";
        if (self.col == 0) {
            w.print("{s}error:{s} {s}{s}:{d}:{s} {s}\n", .{ c_err, c_rst, c_bold, self.file, self.line, c_rst, self.msg }) catch {};
        } else {
            w.print("{s}error:{s} {s}{s}:{d}:{d}:{s} {s}\n", .{ c_err, c_rst, c_bold, self.file, self.line, self.col, c_rst, self.msg }) catch {};
        }
        const text = self.src orelse blk: {
            for (ast.files.items, 0..) |f, i| {
                if (std.mem.eql(u8, f, self.file) and i < ast.sources.items.len) break :blk ast.sources.items[i];
            }
            break :blk null;
        } orelse return;
        var it = std.mem.splitScalar(u8, text, '\n');
        var k: usize = 1;
        while (it.next()) |l| : (k += 1) {
            if (k != self.line) continue;
            const line = std.mem.trimEnd(u8, l, "\r");
            if (std.mem.trim(u8, line, " \t").len == 0) return;
            if (col) {
                w.print("{s}{d:>4} |{s} {s}\n", .{ c_cyan, self.line, c_rst, line }) catch {};
            } else {
                w.print("    {s}\n", .{line}) catch {};
            }
            if (self.col == 0) return;
            if (col) {
                w.print("{s}     |{s} ", .{ c_cyan, c_rst }) catch {};
            } else {
                w.writeAll("    ") catch {};
            }
            var c: usize = 1;
            while (c < self.col and c <= line.len) : (c += 1) w.writeAll(if (line[c - 1] == '\t') "\t" else " ") catch {};
            w.print("{s}^{s}\n", .{ c_err, c_rst }) catch {};
            return;
        }
    }
};

const CompileResult = struct {
    zig_src: []const u8,
    /// Banderas de enlazado que aportan las librerías de la biblioteca estándar
    /// que el programa importó, con las rutas ya resueltas contra el directorio
    /// de cada una.
    link_flags: []const []const u8 = &.{},
};

/// `ZYTHON_STDLIB`, si el entorno la trae. Se apunta al arrancar porque la
/// tabla del entorno solo está a mano en el punto de entrada.
var stdlib_override: ?[]const u8 = null;
/// Los argumentos de `zy run prog.py ...` que siguen al programa.
var program_args: []const []const u8 = &.{};

/// `ZY_DEBUG`: conservar los símbolos de depuración del ejecutable. Ver la
/// explicación de `-fstrip` en `runBuild`.
var keep_debug: bool = false;
/// `ZY_OPT=Debug|ReleaseSafe|ReleaseSmall|ReleaseFast`: the optimization
/// mode for the generated program (default ReleaseFast). The test suites
/// use Debug: about ten times faster to compile, with Zig's safety checks.
var opt_flag: []const u8 = "-OReleaseFast";
/// `--memcheck`: build the program twice (frees disabled; freed memory
/// poisoned and never reused) and compare what the two print (`runMemcheck`).
var memcheck: bool = false;

/// Dónde vive la biblioteca estándar escrita en Zython.
///
/// Se busca al lado del propio compilador (`<raíz>/stdlib`, con el binario en
/// `zig-out/bin/zy`), de modo que `import lumo` funcione desde cualquier
/// directorio sin instalar nada. `ZYTHON_STDLIB` lo sobreescribe, que es lo que
/// hace falta para probar una copia sin tocar la instalada.
/// Zig rechazó el código generado: es un fallo de Zython, pero el usuario
/// tiene que saber qué línea de su programa lo provoca. Cada error de Zig se
/// traduce a la línea de Python por la marca `// py N [fichero]` más cercana
/// por encima (codegen/stmt.zig `emitStmt`). El texto de Zig va debajo, como
/// nota; `ZY_VERBOSE=1` lo muestra entero.
fn reportZigError(err: *Writer, zig_err: []const u8, zig_src: []const u8, main_file: []const u8) void {
    if (verbose_zig) {
        err.writeAll(zig_err) catch {};
    }
    // Una biblioteca del sistema que el programa (o una librería que importa,
    // con su `link:`) necesita y no está instalada: eso, en claro.
    const miss = "unable to find dynamic system library '";
    if (std.mem.indexOf(u8, zig_err, miss)) |p| {
        const rest = zig_err[p + miss.len ..];
        const name = rest[0 .. std.mem.indexOfScalar(u8, rest, '\'') orelse rest.len];
        err.print("error: the system library '{s}' is not installed, and this program links against it\n", .{name}) catch {};
        if (std.mem.startsWith(u8, name, "SDL3")) {
            err.writeAll(
                \\note: `lumo` draws with SDL3 and SDL3_ttf. Install them once:
                \\  Arch:          sudo pacman -S sdl3 sdl3_ttf
                \\  Fedora:        sudo dnf install SDL3-devel SDL3_ttf-devel
                \\  Debian/Ubuntu: sudo apt install libsdl3-dev libsdl3-ttf-dev
                \\  macOS:         brew install sdl3 sdl3_ttf
                \\  (lumo on Windows is coming in a future release)
                \\
            ) catch {};
        } else {
            err.writeAll("note: install its development package, or remove it from the `link:` section of build.zy\n") catch {};
        }
        return;
    }
    var shown: usize = 0;
    var it = std.mem.splitScalar(u8, zig_err, '\n');
    while (it.next()) |l| {
        // `zy-out/main.zig:12:5: error: ...`
        const p = std.mem.indexOf(u8, l, "main.zig:") orelse continue;
        const rest = l[p + 9 ..];
        const c1 = std.mem.indexOfScalar(u8, rest, ':') orelse continue;
        const zline = std.fmt.parseInt(usize, rest[0..c1], 10) catch continue;
        const e = std.mem.indexOf(u8, rest, "error: ") orelse continue;
        const msg = rest[e + 7 ..];
        // La marca más cercana por encima de esa línea del generado.
        var py_line: usize = 0;
        var py_file: u16 = 0;
        var lines = std.mem.splitScalar(u8, zig_src, '\n');
        var k: usize = 1;
        while (lines.next()) |zl| : (k += 1) {
            if (k > zline) break;
            const t = std.mem.trimStart(u8, zl, " ");
            if (!std.mem.startsWith(u8, t, "// py ")) continue;
            var f = std.mem.tokenizeScalar(u8, t[6..], ' ');
            py_line = std.fmt.parseInt(usize, f.next() orelse continue, 10) catch continue;
            py_file = if (f.next()) |x| std.fmt.parseInt(u16, x, 10) catch 0 else 0;
        }
        if (py_line == 0) continue;
        // Not a bug of Zython but of the program: a value only known when
        // running passed where `Static[T]` (or `static_range`) needs a constant.
        if (std.mem.indexOf(u8, msg, "unable to resolve comptime value") != null or
            std.mem.indexOf(u8, msg, "unable to evaluate comptime expression") != null)
        {
            const se2 = SourceError{
                .file = srcName(py_file, main_file),
                .msg = "this value is only known when the program runs, but a `Static` parameter (or `static_range`) needs a constant here",
                .line = py_line,
                .col = 0,
            };
            se2.print(err);
            shown += 1;
            if (shown >= 3) break;
            continue;
        }
        const se = SourceError{
            .file = srcName(py_file, main_file),
            .msg = "Zython generated code that does not compile for this line (a Zython bug; please report it)",
            .line = py_line,
            .col = 0,
        };
        se.print(err);
        err.print("note: zig: {s}\n", .{msg}) catch {};
        shown += 1;
        if (shown >= 3) break;
    }
    if (shown == 0 and !verbose_zig) err.writeAll(zig_err) catch {};
    err.writeAll("error: zig build failed for generated code\n") catch {};
}

/// `ZY_VERBOSE=1`: los errores de Zig enteros (ver `reportZigError`).
var verbose_zig = false;
/// The environment `zy` runs with: the program `zy run` starts gets it, and
/// its script's name to be its `sys.argv[0]` (`ZY_ARGV0`), as `python x.py`.
var cli_env: ?*std.process.Environ.Map = null;
/// `ZY_WASM_THREADS=0`: no generar la versión con hilos de un ejecutable
/// fusionado para WebAssembly.
var wasm_threads_on = true;

/// El fichero de un diagnóstico: el del módulo importado si el error está en
/// uno (ver `ast.Node.file`), si no el programa.
fn srcName(fid: u16, main: []const u8) []const u8 {
    if (fid != 0 and fid < ast.files.items.len) return ast.files.items[fid];
    return main;
}

/// Una construcción como la escribió el programa, para un mensaje de error:
/// `asyncio.gather(...)`, `await`, `x.metodo(...)`, o el tipo de nodo.
fn describeNode(arena: std.mem.Allocator, n: *const ast.Node, cg: *codegen.Codegen) []const u8 {
    // An operator: of the operand types the generator got, what to change
    // is then clear.
    if (n.kind == .binary_op) {
        const ts = @import("../types.zig").typeSuffix;
        const b = n.data.binary_op;
        const l = if (cg.typeOf(b.left)) |t| (ts(arena, t) catch "?") else "?";
        const r = if (cg.typeOf(b.right)) |t| (ts(arena, t) catch "?") else "?";
        return std.fmt.allocPrint(arena, "binary_op {s} ({s}, {s})", .{ @tagName(b.op), l, r }) catch "binary_op";
    }
    if (n.kind != .call) return @tagName(n.kind);
    const callee = n.data.call.callee;
    if (callee.kind == .member) return std.fmt.allocPrint(arena, "call to .{s}(...)", .{callee.data.member.name}) catch "call";
    if (callee.kind != .identifier) return "call";
    const name = callee.data.identifier.name;
    if (std.mem.eql(u8, name, "__zy_await")) return "await";
    // Un símbolo del stdlib (`__zy_asyncio_gather`): `asyncio.gather`.
    if (std.mem.startsWith(u8, name, "__zy_")) {
        const rest = name[5..];
        if (std.mem.indexOfScalar(u8, rest, '_')) |u|
            return std.fmt.allocPrint(arena, "{s}.{s}(...)", .{ rest[0..u], rest[u + 1 ..] }) catch name;
    }
    return std.fmt.allocPrint(arena, "{s}(...)", .{ast.displayName(name)}) catch name;
}

/// La ruta absoluta de un fichero (o la misma si no se puede resolver).
fn absPath(arena: std.mem.Allocator, p: []const u8) []const u8 {
    if (@import("builtin").os.tag != .linux) return p;
    if (p.len > 0 and p[0] == '/') return p;
    var buf: [4096]u8 = undefined;
    const rc = std.os.linux.getcwd(&buf, buf.len);
    if (std.os.linux.errno(rc) != .SUCCESS) return p;
    const cwd = std.mem.sliceTo(&buf, 0);
    return std.fs.path.resolve(arena, &.{ cwd, p }) catch p;
}

/// El `zig` que usa `zy`: `ZY_ZIG` si está; si no, el que dejó el
/// instalador junto a `zy` (`<prefijo>/zig/zig`, con `zy` en
/// `<prefijo>/bin`); si no, el del PATH.
pub var zig_exe: []const u8 = "zig";
/// Zython's build cache (cli/cache.zig); null when there is no home dir.
var cache_root: ?[]const u8 = null;
/// `ZY_THINLTO=0`: ReleaseFast by Zig's own build (`buildThin`).
var thin_enabled = true;
var cache_max: usize = 600;
const zcache = @import("cache.zig");
/// `ZY_CUDA_HOST_IR=1`: también la variante de los núcleos CUDA para la CPU.
var cuda_host_ir = false;
fn stdlibDir(arena: std.mem.Allocator, io: Io) ?[]const u8 {
    if (stdlib_override) |v| {
        if (v.len > 0) return v;
    }
    var buf: [4096]u8 = undefined;
    // La ruta del propio ejecutable, en cualquier sistema (en Linux sale de
    // `/proc/self/exe`; en macOS y Windows, de sus llamadas equivalentes).
    const n = std.process.executablePath(io, &buf) catch return null;
    const exe = buf[0..n];
    const cut = std.mem.lastIndexOfAny(u8, exe, "/\\") orelse return null;
    const exe_dir = exe[0..cut];
    // `<raíz>/zig-out/bin/zy` -> `<raíz>/stdlib`, y también el caso de un
    // binario instalado en `<prefijo>/bin`.
    var dir: []const u8 = exe_dir;
    var up: usize = 0;
    while (up < 3) : (up += 1) {
        const cand = std.fmt.allocPrint(arena, "{s}/stdlib", .{dir}) catch return null;
        if (Dir.cwd().statFile(io, cand, .{})) |_| return cand else |_| {}
        const slash = std.mem.lastIndexOfAny(u8, dir, "/\\") orelse return null;
        dir = dir[0..slash];
    }
    return null;
}

/// Las banderas de enlazado que aportan las librerías importadas.
///
/// Cada paquete de la biblioteca estándar puede traer su `build.zy` con una
/// sección `link:`; sus rutas relativas se resuelven contra el directorio del
/// paquete, no contra el del programa, que es lo que permite que la librería
/// sea autocontenida y el programa no declare nada.
fn packageLinkFlags(
    arena: std.mem.Allocator,
    io: Io,
    dirs: []const []const u8,
    err_writer: *Writer,
) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (dirs) |dir| {
        const path = try std.fmt.allocPrint(arena, "{s}/build.zy", .{dir});
        const src = Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch continue;
        var bp = buildzy.Parser.init(arena, src);
        const cfg = bp.parse() catch {
            err_writer.print("error: {s}: could not read the `link:` section\n", .{path}) catch {};
            continue;
        };
        for (cfg.link.items) |flag| {
            if (flag.len > 0 and flag[0] != '-' and std.mem.indexOfScalar(u8, flag, '*') != null) {
                try expandGlob(arena, io, dir, flag, &out);
            } else try out.append(arena, try resolveLinkFlag(arena, dir, flag));
        }
    }
    return out.toOwnedSlice(arena);
}

/// `carpeta/*.cpp`: cada archivo de esa carpeta que encaja, en orden, con
/// su ruta completa. Las fuentes de C y C++ de una librería se compilan con
/// el programa (y Zig guarda el resultado en su caché: solo la primera vez).
fn expandGlob(arena: std.mem.Allocator, io: Io, dir: []const u8, pat: []const u8, out: *std.ArrayList([]const u8)) !void {
    const slash = std.mem.lastIndexOfScalar(u8, pat, '/');
    const sub = if (slash) |k| pat[0..k] else ".";
    const name_pat = if (slash) |k| pat[k + 1 ..] else pat;
    const star = std.mem.indexOfScalar(u8, name_pat, '*') orelse return;
    const pre = name_pat[0..star];
    const suf = name_pat[star + 1 ..];
    const full = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, sub });
    var d = Dir.cwd().openDir(io, full, .{ .iterate = true }) catch return;
    defer d.close(io);
    var names = std.ArrayList([]const u8).empty;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .file) continue;
        if (e.name.len < pre.len + suf.len) continue;
        if (!std.mem.startsWith(u8, e.name, pre) or !std.mem.endsWith(u8, e.name, suf)) continue;
        try names.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ full, e.name }));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    try out.appendSlice(arena, names.items);
}

/// Una bandera con ruta relativa, resuelta contra el directorio de la librería.
/// `-L` y `-I` llevan la ruta pegada; un objeto suelto es la bandera entera.
fn resolveLinkFlag(arena: std.mem.Allocator, dir: []const u8, flag: []const u8) ![]const u8 {
    const prefixes = [_][]const u8{ "-L", "-I", "-F" };
    for (prefixes) |pre| {
        if (std.mem.startsWith(u8, flag, pre) and flag.len > pre.len and flag[pre.len] != '/') {
            return std.fmt.allocPrint(arena, "{s}{s}/{s}", .{ pre, dir, flag[pre.len..] });
        }
    }
    if (flag.len > 0 and flag[0] != '-' and flag[0] != '/') {
        return std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, flag });
    }
    return flag;
}

/// Run the full front-to-back pipeline on a single source file, producing Zig.
/// On error, prints a clear diagnostic with filename/line/column and returns error.
/// `ZY_ALLOC_PROFILE=1`: where each round's memory goes (cli/alloc_profile.zig).
var alloc_profile = false;
/// `ZY_TIMES=1`: cuánto tarda cada fase del compilador (a stderr).
var show_times: bool = false;

/// Los programas que se fusionan con el principal (`zy build a.py b.py`).
var fusion_files: []const []const u8 = &.{};
/// Los nombres de módulo de todos los compartimentos (el enlazador los trata
/// aparte).
var fusion_modules: []const []const u8 = &.{};

const Fusion = struct { path: []const u8, src: []const u8 };

/// Los programas Python que `progs` lanzan con `subprocess` (un literal
/// `"x.py"` en una línea que nombra `subprocess`, `Popen` o
/// `sys.executable`) y que existen junto a ellos; y los que lanzan esos, a
/// su vez.
fn subprocessChildren(arena: std.mem.Allocator, io: Io, progs: []const []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var queue = std.ArrayList([]const u8).empty;
    try queue.appendSlice(arena, progs);
    var qi: usize = 0;
    while (qi < queue.items.len) : (qi += 1) {
        const pf = queue.items[qi];
        const src = readFileAlloc(arena, io, pf) catch continue;
        const dir = if (std.mem.lastIndexOfAny(u8, pf, "/\\")) |i| pf[0 .. i + 1] else "";
        var lines = std.mem.splitScalar(u8, src, '\n');
        while (lines.next()) |ln| {
            if (std.mem.indexOf(u8, ln, "subprocess") == null and std.mem.indexOf(u8, ln, "Popen") == null and
                std.mem.indexOf(u8, ln, "sys.executable") == null) continue;
            var i: usize = 0;
            while (i < ln.len) : (i += 1) {
                const q = ln[i];
                if (q != '"' and q != '\'') continue;
                const end = std.mem.indexOfScalarPos(u8, ln, i + 1, q) orelse break;
                const lit = ln[i + 1 .. end];
                i = end;
                if (!std.mem.endsWith(u8, lit, ".py") or lit.len < 4) continue;
                const path = if (std.fs.path.isAbsolute(lit)) lit else try std.fmt.allocPrint(arena, "{s}{s}", .{ dir, lit });
                if (!fileExists(io, path)) continue;
                const base = path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |k| k + 1 else 0..];
                var seen = false;
                for (queue.items) |e| {
                    const eb = e[if (std.mem.lastIndexOfAny(u8, e, "/\\")) |k| k + 1 else 0..];
                    if (std.mem.eql(u8, eb, base)) seen = true;
                }
                if (seen) continue;
                try queue.append(arena, path);
                try out.append(arena, path);
            }
        }
    }
    return out.items;
}

/// `--parallel`: la fusión con un montón y un GIL por compartimento. Cada
/// programa se compila aparte (su runtime entero, `compN.zig`) y corre en su
/// propio hilo del sistema; los canales entre ellos van por el montón de
/// intercambio (`malloc`) de las tablas del compartimento 0.
var fusion_parallel: bool = false;
/// `zy build --lib`: a shared and a static library with a C header.
var lib_build: bool = false;
/// `zy build --pyext`: a CPython extension module (`<name>.so`).
var pyext_build: bool = false;
/// `zy check --symbols [--stdin]`: the names and inferred types as JSON
/// (for `zy lsp`); with `--stdin` the source comes from standard input.
var check_symbols: bool = false;
var check_bce: bool = false;
var check_json: bool = false;
var check_stdin: bool = false;
/// `zy emit --gpu`: the GPU kernels instead of the whole program.
var emit_gpu: bool = false;

/// La raíz del ejecutable paralelo: publica las tablas de canales, lanza un
/// hilo por compartimento y espera a todos. Un compartimento que muere con
/// una excepción cierra sus conexiones (el otro lado lo ve como la muerte de
/// un proceso) y su hilo se queda dormido; el estado de salida es 1.
fn fusionParallelRoot(arena: std.mem.Allocator, n: usize, children: []const []const u8, threaded: bool) ![]const u8 {
    var s = std.ArrayList(u8).empty;
    try s.appendSlice(arena, "const std = @import(\"std\");\n");
    for (0..n + children.len) |i| try s.print(arena, "const c{d} = @import(\"comp{d}.zig\");\n", .{ i, i });
    // Los hijos de `subprocess`: el proceso nuevo (tras el `fork`) salta a
    // la entrada del compartimento con su propio `sys.argv`.
    try s.appendSlice(arena,
        \\var init_saved: std.process.Init.Minimal = undefined;
        \\var in_child = false;
        \\fn childArgs(argv: []const []const u8) std.process.Init.Minimal {
        \\    in_child = true;
        \\    // En Windows el hijo es un proceso nuevo con sus propios argumentos.
        \\    if (comptime @import("builtin").os.tag == .windows) return init_saved;
        \\    const A = std.heap.c_allocator;
        \\    const v = A.alloc([*:0]const u8, argv.len) catch std.process.exit(1);
        \\    for (argv, 0..) |a, i| v[i] = (A.dupeZ(u8, a) catch std.process.exit(1)).ptr;
        \\    return .{ .environ = init_saved.environ, .args = .{ .vector = v } };
        \\}
        \\
    );
    for (children, 0..) |_, k| try s.print(arena, "fn child{d}(argv: []const []const u8) u8 {{\n    c{d}.__zy_comp_run(childArgs(argv));\n    return 0;\n}}\n", .{ k, n + k });
    try s.appendSlice(arena, "pub const __zy_sp_children = .{\n");
    for (children, 0..) |ch, k| {
        const base = ch[if (std.mem.lastIndexOfAny(u8, ch, "/\\")) |i| i + 1 else 0..];
        try s.print(arena, "    .{{ \"{s}\", &child{d} }},\n", .{ base, k });
    }
    try s.appendSlice(arena, "};\n");
    // Windows: `ZY_SP_CHILD=<hijo.py>` en el entorno hace de este proceso
    // ese hijo (rt_subprocess.zig, `__zy_spw.spawn`).
    try s.appendSlice(arena,
        \\fn runChildByEnv(init: std.process.Init.Minimal) void {
        \\    if (comptime @import("builtin").os.tag != .windows) return;
        \\    const getenv = @extern(*const fn ([*:0]const u8) callconv(.c) ?[*:0]const u8, .{ .name = "getenv" });
        \\    const name = std.mem.span(getenv("ZY_SP_CHILD") orelse return);
        \\    _ = &name;
        \\    init_saved = init;
        \\
    );
    for (children, 0..) |ch, k| {
        const base = ch[if (std.mem.lastIndexOfAny(u8, ch, "/\\")) |i| i + 1 else 0..];
        try s.print(arena, "    if (std.mem.eql(u8, name, \"{s}\")) {{\n        in_child = true;\n        c{d}.__zy_comp_run(init);\n        std.process.exit(0);\n    }}\n", .{ base, n + k });
    }
    try s.appendSlice(arena, "}\n");
    if (!threaded) {
        // Un solo programa (con hijos): corre en el hilo principal.
        try s.appendSlice(arena,
            \\pub const __zy_fu = c0.__ZyFuImpl;
            \\pub const panic = c0.panic;
            \\pub fn __zy_comp_died() noreturn {
            \\    std.process.exit(1);
            \\}
            \\pub fn main(init: std.process.Init.Minimal) void {
            \\    runChildByEnv(init);
            \\    init_saved = init;
            \\    c0.__zy_comp_run(init);
            \\}
            \\
        );
        return s.items;
    }
    try s.appendSlice(arena,
        \\pub const __zy_fu = c0.__ZyFuImpl;
        \\pub const panic = c0.panic;
        \\
        \\var mu: std.c.pthread_mutex_t = .{};
        \\var cv: std.c.pthread_cond_t = .{};
        \\var done: usize = 0;
        \\var failed: bool = false;
        \\extern "c" fn pause() c_int;
        \\
        \\fn finish(dead: bool) void {
        \\    __zy_fu.closeOwnedByWasm(c0.__zy_par_self);
        \\    _ = std.c.pthread_mutex_lock(&mu);
        \\    done += 1;
        \\    if (dead) failed = true;
        \\    _ = std.c.pthread_cond_signal(&cv);
        \\    _ = std.c.pthread_mutex_unlock(&mu);
        \\}
        \\
        \\/// Lo llama `__zy_exit_uncaught` de un compartimento: no sale del
        \\/// proceso, solo de ese compartimento.
        \\pub fn __zy_comp_died() noreturn {
        \\    // En el proceso de un hijo de `subprocess`: termina ese proceso.
        \\    if (in_child) std.process.exit(1);
        \\    finish(true);
        \\    while (true) _ = pause();
        \\}
        \\
        \\fn go(comptime C: type, i: usize, init: std.process.Init.Minimal) void {
        \\    c0.__zy_par_self = i;
        \\    C.__zy_comp_run(init);
        \\    finish(false);
        \\}
        \\
        \\pub fn main(init: std.process.Init.Minimal) void {
        \\    runChildByEnv(init);
        \\    init_saved = init;
        \\
    );
    for (0..n) |i| try s.print(arena, "    const t{d} = std.Thread.spawn(.{{}}, go, .{{ c{d}, {d}, init }}) catch std.process.exit(1);\n    t{d}.detach();\n", .{ i, i, i, i });
    try s.print(arena,
        \\    _ = std.c.pthread_mutex_lock(&mu);
        \\    while (done < {d}) _ = std.c.pthread_cond_wait(&cv, &mu);
        \\    const bad = failed;
        \\    _ = std.c.pthread_mutex_unlock(&mu);
        \\    std.process.exit(if (bad) 1 else 0);
        \\}}
        \\
    , .{n});
    return s.items;
}

/// El programa principal de un ejecutable fusionado: importa cada programa
/// como módulo-compartimento y arranca cada uno en su propio hilo.
fn fusionSource(arena: std.mem.Allocator, first: []const u8, rest: []const []const u8, err: *Writer) !Fusion {
    var files = std.ArrayList([]const u8).empty;
    try files.append(arena, first);
    try files.appendSlice(arena, rest);
    const dir = if (std.mem.lastIndexOfAny(u8, first, "/\\")) |i| first[0..i] else ".";
    var mods = std.ArrayList([]const u8).empty;
    var s = std.ArrayList(u8).empty;
    try s.appendSlice(arena, "import threading\n");
    for (files.items) |f| {
        const fdir = if (std.mem.lastIndexOfAny(u8, f, "/\\")) |i| f[0..i] else ".";
        if (!std.mem.eql(u8, fdir, dir)) {
            try err.print("error: programs built together must be in the same directory ({s} is not in {s})\n", .{ f, dir });
            return error.FusionDir;
        }
        const base = f[if (std.mem.lastIndexOfAny(u8, f, "/\\")) |i| i + 1 else 0..];
        const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |d| base[0..d] else base;
        for (stem) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) {
            try err.print("error: '{s}': to build programs together, each file name must be a valid Python identifier\n", .{f});
            return error.FusionName;
        };
        try mods.append(arena, stem);
        try s.print(arena, "import {s}\n", .{stem});
    }
    for (mods.items, 0..) |m, i| try s.print(arena, "__zy_h{d} = threading.Thread(target={s}.__zy_arranque)\n", .{ i, m });
    for (mods.items, 0..) |_, i| try s.print(arena, "__zy_h{d}.start()\n", .{i});
    for (mods.items, 0..) |_, i| try s.print(arena, "__zy_h{d}.join()\n", .{i});
    fusion_modules = mods.items;
    codegen.fused.* = true;
    return .{ .path = try std.fmt.allocPrint(arena, "{s}/__zy_fusion__.py", .{dir}), .src = s.items };
}

const PhaseTimer = struct {
    io: ?Io,
    last: i96 = 0,

    fn start(io: ?Io) PhaseTimer {
        var t = PhaseTimer{ .io = io };
        if (show_times) if (io) |iov| {
            t.last = Io.Clock.awake.now(iov).nanoseconds;
        };
        return t;
    }

    fn mark(t: *PhaseTimer, name: []const u8) void {
        if (!show_times) return;
        const iov = t.io orelse return;
        const now = Io.Clock.awake.now(iov).nanoseconds;
        std.debug.print("[zy] {s}: {d} ms\n", .{ name, @divTrunc(now - t.last, 1_000_000) });
        t.last = now;
    }
};

/// What the front end gives: the program and its types.
pub const Analysis = struct {
    prog: *ast.Node,
    store: *types.TypeStore,
    mono: *mono.Monomorphizer,
    lib_flags: []const []const u8,
};

/// The front end of the compiler, up to monomorphization: what `zy check`,
/// `zy build` and the language server share. On an error the diagnostic is
/// left in `diag` (not printed).
pub fn analyzeSource(
    arena: std.mem.Allocator,
    /// Null in unit tests, which compile a single in-memory source: module
    /// linking needs the filesystem.
    io: ?Io,
    file_name: []const u8,
    src: []const u8,
    config: ?*buildzy.BuildConfig,
    err_writer: *Writer,
    diag: *?SourceError,
    timer: *PhaseTimer,
) !Analysis {
    const ty = try typedSource(arena, io, file_name, src, config, err_writer, diag, timer);
    const no_modules: std.StringHashMapUnmanaged(void) = .empty;
    const m = try monoSource(arena, ty.store, ty.prog, .empty, &no_modules, file_name, diag);
    return .{ .prog = ty.prog, .store = ty.store, .mono = m, .lib_flags = ty.lib_flags };
}

/// The program parsed, linked, rewritten and typed: the front end up to the
/// monomorphizer.
const Typed = struct {
    prog: *ast.Node,
    store: *types.TypeStore,
    lib_flags: []const []const u8,
};

fn typedSource(
    arena: std.mem.Allocator,
    io: ?Io,
    file_name: []const u8,
    src: []const u8,
    config: ?*buildzy.BuildConfig,
    err_writer: *Writer,
    diag: *?SourceError,
    timer: *PhaseTimer,
) !Typed {
    // Lexing.
    var lex = lexer.Lexer.init(arena, src);
    const toks = lex.tokenize() catch |e| {
        const se = SourceError{
            .file = file_name,
            .msg = lex.err_msg orelse "lexical error",
            .line = lex.err_line,
            .col = lex.err_col,
            .src = src,
        };
        diag.* = se;
        return e;
    };

    timer.mark("léxico");
    // Parsing.
    var p = parser.Parser.init(arena, toks);
    const prog = p.parseProgram() catch |e| {
        const se = SourceError{
            .file = file_name,
            .msg = p.err_msg orelse "parse error",
            .line = p.err_line,
            .col = p.err_col,
            .src = src,
        };
        diag.* = se;
        return e;
    };

    try @import("../decorators.zig").functionalEnums(arena, prog);
    timer.mark("sintaxis");
    // Module linking: `import` pulls in other .zy files, which are flattened
    // into this program (see src/modules/mod.zig).
    var lib_flags: []const []const u8 = &.{};
    if (io) |iov| {
    var linker = modules.Linker.init(arena, iov);
    for (fusion_modules) |m| try linker.compartments.put(arena, m, {});
    linker.stdlib_dir = stdlibDir(arena, iov) orelse "";
    linker.main_src = src;
    // `math.grad(f)`: antes de enlazar, porque añade un `import`.
    try desugar.gradPrelink(arena, prog);
    linker.linkProgram(prog, file_name) catch |e| {
        if (linker.diag) |d| {
            const se = SourceError{
                .file = if (d.file.len > 0) d.file else file_name,
                .msg = d.msg,
                .line = d.line,
                .col = d.col,
            };
            diag.* = se;
        } else {
            diag.* = .{ .file = file_name, .msg = std.fmt.allocPrint(arena, "module linking failed: {s}", .{@errorName(e)}) catch "module linking failed", .line = 0, .col = 0 };
        }
        return e;
    };
    lib_flags = try packageLinkFlags(arena, iov, linker.used_packages.items, err_writer);
    // Las rutas de los módulos, absolutas: así las muestra Python en una
    // traza y así se encuentran al leer su línea desde otro directorio.
    if (!codegen.target_web.*) for (ast.files.items[@min(1, ast.files.items.len)..]) |*f| {
        f.* = absPath(arena, f.*);
    };
    } else {
        @import("../desugar/dataclasses.zig").reset();
        ast.files.* = .empty;
        ast.sources.* = .empty;
        ast.modules.* = .empty;
        ast.module_prefixes.* = .empty;
    }

    timer.mark("módulos");
    // Reescrituras fuente-a-fuente (src/desugar.zig): convierten idiomas de
    // Python en la forma que el resto del compilador ya entiende.
    desugar.run(arena, prog) catch |e| {
        if (desugar.diag) |d| {
            const se = SourceError{ .file = srcName(d.file, file_name), .msg = d.msg, .line = d.line, .col = d.col };
            diag.* = se;
        } else {
            diag.* = .{ .file = file_name, .msg = @errorName(e), .line = 0, .col = 0 };
        }
        return e;
    };

    timer.mark("desugar");
    // Type store shared across phases.
    const store = try arena.create(types.TypeStore);
    store.* = types.TypeStore.init(arena);

    // Type checking (with optional build.zy hints).
    var tc = typechecker.TypeChecker.init(arena, store);
    var hints: typechecker.TypeHints = undefined;
    if (config) |cfg| {
        hints = try cfg.toTypeHints(store);
        tc.setHints(&hints);
    }
    tc.check(prog) catch |e| {
        if (tc.diag) |d| {
            const se = SourceError{ .file = srcName(d.file, file_name), .msg = d.msg, .line = d.line, .col = d.col };
            diag.* = se;
        } else {
            diag.* = .{ .file = file_name, .msg = @errorName(e), .line = 0, .col = 0 };
        }
        return e;
    };

    timer.mark("tipos");
    return .{ .prog = prog, .store = store, .lib_flags = lib_flags };
}

/// Monomorphization of the typed program. `widen`: the places the generator
/// found a container of fixed item types going into a dynamic value
/// (`Monomorphizer.widen_seeds`).
fn monoSource(
    arena: std.mem.Allocator,
    store: *types.TypeStore,
    prog: *ast.Node,
    widen: std.AutoHashMapUnmanaged(u64, void),
    modules_run: *const std.StringHashMapUnmanaged(void),
    file_name: []const u8,
    diag: *?SourceError,
) !*mono.Monomorphizer {
    const m = try arena.create(mono.Monomorphizer);
    m.* = mono.Monomorphizer.init(arena, store);
    m.widen_seeds = widen;
    m.modules_run = modules_run;
    m.run(prog) catch |e| {
        if (m.diag) |d| {
            const se = SourceError{ .file = srcName(d.file, file_name), .msg = d.msg, .line = d.line, .col = d.col };
            diag.* = se;
        } else {
            diag.* = .{ .file = file_name, .msg = @errorName(e), .line = 0, .col = 0 };
        }
        return e;
    };
    return m;
}

/// The most rounds of monomorphization and generation a program takes
/// (`compileSource`): each one only widens types, so they end long before.
const max_widen_rounds = 8;

fn compileSource(
    arena: std.mem.Allocator,
    /// Null in unit tests, which compile a single in-memory source: module
    /// linking needs the filesystem.
    io: ?Io,
    file_name: []const u8,
    src: []const u8,
    config: ?*buildzy.BuildConfig,
    err_writer: *Writer,
) !CompileResult {
    var timer = PhaseTimer.start(io);
    var diag: ?SourceError = null;
    const ty = typedSource(arena, io, file_name, src, config, err_writer, &diag, &timer) catch |e| {
        if (diag) |d| d.print(err_writer);
        return e;
    };
    const prog = ty.prog;
    const store = ty.store;
    var lib_flags = ty.lib_flags;
    // Where the generator finds a container of fixed item types going into
    // a dynamic value (codegen/widen.zig), the monomorphizer gives it items
    // of any type, and both run again on the typed program as it was before
    // with its types (ast/snapshot.zig, `TypeStore.save`), until no new
    // place turns up.
    //
    // Each round works in memory of its own (`round_mem`): what a round
    // that is run again made is freed with it, after everything it changed
    // that outlives it is put back (the tree, the types, the captures of the
    // bodies it copied). The last round's stays: it is the program.
    const snap = try @import("../ast/snapshot.zig").Snapshot.take(arena, prog);
    const saved_types = try store.save();
    var saved_captures = try desugar.copy_captures.clone(std.heap.page_allocator);
    defer saved_captures.deinit(std.heap.page_allocator);
    var widen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    // The modules whose code the generator found runs (a function of theirs
    // it specialized): from the start of the next round (`lazyBlocks`).
    var modules_run: std.StringHashMapUnmanaged(void) = .empty;
    var round: usize = 0;
    const zig_src = while (true) : (round += 1) {
        const round_mem = try arena.create(std.heap.ArenaAllocator);
        round_mem.* = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        // (`ZY_ALLOC_PROFILE`: the round's memory, counted by call stack.)
        const prof: ?*@import("alloc_profile.zig").Profiler = if (alloc_profile) blk: {
            const p = try arena.create(@import("alloc_profile.zig").Profiler);
            p.* = .{ .child = round_mem.allocator() };
            break :blk p;
        } else null;
        defer if (prof) |p| p.report(4000);
        const ra = if (prof) |p| p.allocator() else round_mem.allocator();
        store.arena = ra;
        const m = monoSource(ra, store, prog, widen, &modules_run, file_name, &diag) catch |e| {
            if (diag) |d| d.print(err_writer);
            return e;
        };
        timer.mark("monomorfización");
        // Code generation.
        var cg = codegen.Codegen.init(ra, store, m);
        // La ruta absoluta, como la muestra Python en una traza.
        // En la web no hay ficheros: la ruta tal como se escribió.
        cg.src_file = if (codegen.target_web.*) file_name else absPath(ra, file_name);
        const out = try emitProgram(ra, &cg, prog, file_name, err_writer);
        timer.mark("generación");
        if (show_times) if (round > 0) {
            var it2 = cg.widen.iterator();
            while (it2.next()) |e| if (widen.contains(e.key_ptr.*)) showPlace("still", e.value_ptr.*, file_name);
        };
        // What the monomorphizer found itself (`found_seeds`) is applied
        // from the start of any round that follows; found once its fixed
        // point had ended, it takes one. (A place it found that the
        // generator notes as well is not a new one.)
        var grew = m.found_seeds.count() > m.loop_seeds;
        // The modules whose code this round found runs: from the start of
        // every later round (each starts from the snapshot of the tree, and
        // what it decides must not lose code an earlier round reached). One
        // the generator found after the monomorphizer's last walk takes
        // another round.
        if (m.lazy_activations > m.lazy_activations_walked) grew = true;
        {
            var bit = m.block_active.iterator();
            while (bit.next()) |e| if (e.value_ptr.*) if (!modules_run.contains(e.key_ptr.*))
                try modules_run.put(arena, try arena.dupe(u8, e.key_ptr.*), {});
        }
        var cloned = false;
        var fit = m.found_seeds.keyIterator();
        while (fit.next()) |k| if (!widen.contains(k.*)) {
            if (!cloned) widen = try widen.clone(arena);
            cloned = true;
            try widen.put(arena, k.*, {});
        };
        var it = cg.widen.iterator();
        while (it.next()) |e| if (!widen.contains(e.key_ptr.*)) {
            if (!cloned) widen = try widen.clone(arena);
            cloned = true;
            grew = true;
            try widen.put(arena, e.key_ptr.*, {});
            if (show_times) showPlace("widen", e.value_ptr.*, file_name);
        };
        if (!grew) break out;
        if (round + 1 >= max_widen_rounds) {
            err_writer.print("error: {s}: internal: widening the types of containers that go into dynamic values did not settle after {d} rounds\n", .{ file_name, max_widen_rounds }) catch {};
            return error.WideningDidNotSettle;
        }
        if (show_times) std.debug.print("  widening: round {d}, {d} places\n", .{ round + 2, widen.count() });
        snap.restore();
        try store.restore(&saved_types);
        desugar.copy_captures.deinit(std.heap.page_allocator);
        desugar.copy_captures.* = try saved_captures.clone(std.heap.page_allocator);
        round_mem.deinit();
    };
    // Con un módulo de extensión de CPython, el ejecutable exporta la C-API
    // (rt_capi.zig) para que la extensión la encuentre al cargarse.
    if (@import("../modules/mod.zig").cext_paths.items.len > 0) {
        lib_flags = try std.mem.concat(arena, []const u8, &.{ lib_flags, &.{"-rdynamic"} });
    }
    return .{ .zig_src = zig_src, .link_flags = lib_flags };
}

/// `ZY_TIMES`: a place the generator noted for widening (codegen/widen.zig).
fn showPlace(what: []const u8, place: u64, file_name: []const u8) void {
    const fi: usize = @intCast(place >> 48);
    std.debug.print("  {s} {s}:{d}:{d}\n", .{ what, if (fi < ast.files.items.len) ast.files.items[fi] else file_name, (place >> 20) & 0xffffff, place & 0xfffff });
}

/// The Zig module of the monomorphized program; on an error, where and what
/// is printed.
fn emitProgram(arena: std.mem.Allocator, cg: *codegen.Codegen, prog: *ast.Node, file_name: []const u8, err_writer: *Writer) ![]const u8 {
    return cg.emit(prog) catch |e| {
        // Dónde y qué: el nodo más interno que no se supo generar.
        if (cg.err_node) |n| {
            const what = switch (e) {
                error.UnsupportedConstruct => "this construct is not supported yet",
                else => @errorName(e),
            };
            const msg = cg.err_msg orelse (std.fmt.allocPrint(arena, "{s}: {s}", .{ what, describeNode(arena, n, cg) }) catch what);
            const se = SourceError{ .file = srcName(n.file, file_name), .msg = msg, .line = n.line, .col = n.col };
            se.print(err_writer);
        } else {
            err_writer.print("error: {s}: code generation failed: {s}\n", .{ file_name, @errorName(e) }) catch {};
        }
        return e;
    };
}

/// CUDA: los núcleos de arrays del programa (`codegen.arrgen.cuda_kernels`)
/// en un módulo LLVM IR, bajado a PTX con `zig cc` en `zy-out/<name>.ptx`,
/// que el programa incrusta (`__zy_cuda_ptx`, ver codegen/rt_cuda.zig). Sin
/// núcleos, o si `zig cc` no puede, el archivo queda vacío: el programa
/// sigue con Vulkan o la CPU.
fn emitCudaPtx(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, name: []const u8) !void {
    const ptx_path = try std.fmt.allocPrint(arena, "zy-out/{s}.ptx", .{name});
    const hip_path = try std.fmt.allocPrint(arena, "zy-out/{s}.hip", .{name});
    const msl_path = try std.fmt.allocPrint(arena, "zy-out/{s}.metal", .{name});
    const kernels = codegen.arrgen.cuda_kernels.items;
    // And the hand-written ones (`@gpu.kernel`, codegen/gpu_kernel.zig).
    const custom = @import("../codegen/gpu_kernel.zig").kernels.items;
    if (kernels.len == 0 and custom.len == 0) {
        for ([_][]const u8{ ptx_path, hip_path, msl_path }) |p| try Dir.cwd().writeFile(io, .{ .sub_path = p, .data = "" });
        return;
    }
    // ROCm: el texto C++ de HIP (lo compila hiprtc en ejecución); Metal: MSL
    // (lo compila Metal al arrancar).
    const gpu_cpp = @import("../codegen/gpu_cpp.zig");
    const kt = @import("../codegen/gpu_kernel_text.zig");
    for ([_]kt.Dialect{ .hip, .metal }, [_][]const u8{ hip_path, msl_path }) |d, path| {
        var src = std.ArrayList(u8).empty;
        try src.appendSlice(arena, try gpu_cpp.emitSource(arena, kernels, if (d == .hip) .hip else .metal));
        if (custom.len > 0) try src.appendSlice(arena, kt.prelude(d));
        for (custom) |*ck| {
            if (d == .metal and !kt.supportedMetal(ck)) continue;
            try src.appendSlice(arena, try kt.emitKernel(arena, ck, d));
        }
        try Dir.cwd().writeFile(io, .{ .sub_path = path, .data = src.items });
    }
    const gpu_llvm = @import("../codegen/gpu_llvm.zig");
    const ll = try gpu_llvm.emitModuleAll(arena, kernels, custom, .nvptx);
    // Pruebas (tests/gpu_emu): la variante para la CPU, que ejecuta el driver
    // de CUDA simulado.
    if (cuda_host_ir) {
        const hl = try gpu_llvm.emitModuleAll(arena, kernels, custom, .host);
        try Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "zy-out/{s}_host.ll", .{name}), .data = hl });
    }
    const ll_path = try std.fmt.allocPrint(arena, "zy-out/{s}.ll", .{name});
    try Dir.cwd().writeFile(io, .{ .sub_path = ll_path, .data = ll });
    // sm_52 (Maxwell) y PTX 4.1: el driver lo compila para cualquier GPU
    // posterior.
    const r = std.process.run(gpa, io, .{ .argv = &.{ zig_exe, "cc", "-target", "nvptx64-cuda", "-mcpu=sm_52", "-O2", "-S", ll_path, "-o", ptx_path } }) catch null;
    const ok = if (r) |rr| blk: {
        defer gpa.free(rr.stdout);
        defer gpa.free(rr.stderr);
        break :blk rr.term == .exited and rr.term.exited == 0;
    } else false;
    if (!ok) try Dir.cwd().writeFile(io, .{ .sub_path = ptx_path, .data = "" });
}

fn fileExists(io: Io, path: []const u8) bool {
    Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn readFileAlloc(arena: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    return Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20));
}

/// Discover Zython source files. If `explicit` is given, use it; otherwise look
/// for `main.zy` in the current directory, then any `*.zy` file.
fn findSourceFile(arena: std.mem.Allocator, io: Io, explicit: ?[]const u8) !?[]const u8 {
    if (explicit) |e| return e;
    if (fileExists(io, "main.zy")) return "main.zy";
    if (fileExists(io, "src/main.zy")) return "src/main.zy";

    var dir = Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".zy") and
            !std.mem.eql(u8, entry.name, "build.zy"))
        {
            return try arena.dupe(u8, entry.name);
        }
    }
    return null;
}

/// Load build.zy if present, surfacing parse errors.
fn loadConfig(arena: std.mem.Allocator, io: Io, err_writer: *Writer) !?*buildzy.BuildConfig {
    if (!fileExists(io, "build.zy")) return null;
    const data = try readFileAlloc(arena, io, "build.zy");
    var bp = buildzy.Parser.init(arena, data);
    const cfg = bp.parse() catch |e| {
        if (bp.diag) |d| {
            const se = SourceError{ .file = "build.zy", .msg = d.msg, .line = d.line, .col = d.col };
            se.print(err_writer);
        } else {
            err_writer.print("error: build.zy: {s}\n", .{@errorName(e)}) catch {};
        }
        return e;
    };
    // `unsafe:` limits which modules may use `bare` / `zython.lowlevel`.
    @import("../modules/mod.zig").unsafe_modules = cfg.unsafe.items;
    return cfg;
}

const Command = enum {
    build,
    run,
    check,
    version,
    help,
    emit,
    bindgen,
    @"test",
    lsp,
    dap,
    doc,
    add,
    fmt,
    upgrade,
    unknown,
};

fn parseCommand(arg: []const u8) Command {
    if (std.mem.eql(u8, arg, "build")) return .build;
    if (std.mem.eql(u8, arg, "run")) return .run;
    if (std.mem.eql(u8, arg, "check")) return .check;
    if (std.mem.eql(u8, arg, "bindgen")) return .bindgen;
    if (std.mem.eql(u8, arg, "test")) return .@"test";
    if (std.mem.eql(u8, arg, "lsp")) return .lsp;
    if (std.mem.eql(u8, arg, "dap")) return .dap;
    if (std.mem.eql(u8, arg, "doc")) return .doc;
    if (std.mem.eql(u8, arg, "add")) return .add;
    if (std.mem.eql(u8, arg, "fmt")) return .fmt;
    if (std.mem.eql(u8, arg, "upgrade") or std.mem.eql(u8, arg, "update")) return .upgrade;
    if (std.mem.eql(u8, arg, "emit") or std.mem.eql(u8, arg, "--emit-zig")) return .emit;
    if (std.mem.eql(u8, arg, "version")) return .version;
    if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-v")) return .version;
    if (std.mem.eql(u8, arg, "help") or std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return .help;
    return .unknown;
}

const usage_text =
    \\Zython compiler (zy)
    \\
    \\Usage:
    \\  zy build [file.zy]   Parse build.zy, compile sources to Zig, run `zig build-exe`.
    \\  zy run   [file.zy]   Build and execute the program.
    \\  zy check [file.zy]   Typecheck only, without compiling.
    \\  zy emit  [file.zy]   Print the generated Zig to stdout (--emit-zig);
    \\                       --gpu: the code of each @gpu.kernel for every backend.
    \\  zy bindgen lib.h [-o lib.py] [--prefix P] [-I dir]
    \\                       Generate Zython declarations for a C library.
    \\  zy test  [paths]     Run the tests: test_*.py and *_test.py files (unittest
    \\                       cases, or their test_* functions), with a summary.
    \\  zy lsp               Language server (LSP over stdio) for editors:
    \\                       diagnostics, hover with inferred types, go to
    \\                       definition, completion, document symbols.
    \\  zy dap               Debug adapter (DAP over stdio) for editors: breakpoints,
    \\                       stepping, call stack and parameters on the .py source.
    \\  zy doc   file.py     Its API in Markdown: functions and classes with the
    \\                       inferred types and their docstrings.
    \\  zy add   pkg[==v]    Install pure-Python packages from PyPI (and their
    \\                       dependencies) into zy_packages/, where imports find them.
    \\  zy fmt  [--check] [paths]
    \\                       Format .py/.zy files in place to the standard layout
    \\                       (--check: only report; `-`: stdin to stdout).
    \\  zy upgrade [--check] [--version <ver>] [--force]
    \\                       Check for and install the latest Zython release (alias: update).
    \\  zy version           Print the version.
    \\  zy help              Show this help.
    \\
    \\Options for build/run:
    \\  --lib                Build a library: zy-out/lib<name>.so (.dylib, .dll),
    \\                       zy-out/lib<name>.a and zy-out/<name>.h with the
    \\                       functions marked @export, callable from C.
    \\  --pyext              Build a CPython extension module zy-out/<name>.so:
    \\                       `import <name>` in Python calls its @export functions.
    \\  --memcheck           Look for uses of freed memory: build twice (frees
    \\                       disabled; freed memory poisoned and never reused),
    \\                       run both and compare their output. `build` leaves
    \\                       zy-out/program and zy-out/program.nofree.
    \\  --target native      This machine (default).
    \\  --target wasi        WebAssembly + WASI (zy-out/program.wasm; `run` uses node).
    \\  --target web         WebAssembly for the browser: zy-out/web/ with
    \\                       index.html, zython.js and app.wasm.
    \\  --target windows     Cross-compile: zy-out/program.exe (x86-64).
    \\  --target macos       Cross-compile for macOS (x86-64; macos-arm: Apple silicon).
    \\  --target linux       Cross-compile for Linux (x86-64; linux-arm: aarch64).
    \\
    \\Several programs (`zy build a.py b.py`) become one fused executable whose
    \\programs talk over in-memory sockets:
    \\  (default)            Compartments as fibers: lowest latency, one core.
    \\  --parallel           One thread, heap and GIL per compartment: all cores.
    \\
;

/// Dónde va a correr el programa.
const Target = enum {
    native,
    /// WebAssembly con WASI: node, deno, wasmtime.
    wasi,
    /// WebAssembly para el navegador, con el runtime de `zython.js`.
    web,
    /// Compilación cruzada a un ejecutable de otro sistema (Zig trae las libc
    /// de todos): `program.exe` para Windows, `program` para macOS y Linux.
    windows,
    macos,
    macos_arm,
    linux,
    linux_arm,
    /// No operating system (Zython Core): a kernel, a firmware, a driver.
    free_x86_64,
    free_aarch64,
    free_riscv64,
    /// A UEFI application (also Zython Core): `BOOTX64.EFI` / `BOOTAA64.EFI`.
    uefi_x86_64,
    uefi_aarch64,
    /// Project-defined target alias resolved via `targets:` in `build.zy`.
    custom,

    fn freestanding(t: Target) bool {
        if (t == .custom) {
            if (custom_triple) |tr| return std.mem.indexOf(u8, tr, "freestanding") != null or std.mem.indexOf(u8, tr, "uefi") != null;
            return false;
        }
        return t == .free_x86_64 or t == .free_aarch64 or t == .free_riscv64 or t == .uefi_x86_64 or t == .uefi_aarch64;
    }

    /// El triple de Zig de un destino cruzado.
    fn triple(t: Target) ?[]const u8 {
        return switch (t) {
            .windows => "x86_64-windows-gnu",
            .macos => "x86_64-macos",
            .macos_arm => "aarch64-macos",
            .linux => "x86_64-linux-gnu",
            .linux_arm => "aarch64-linux-gnu",
            .free_x86_64 => "x86_64-freestanding-none",
            .free_aarch64 => "aarch64-freestanding-none",
            .free_riscv64 => "riscv64-freestanding-none",
            .uefi_x86_64 => "x86_64-uefi",
            .uefi_aarch64 => "aarch64-uefi",
            .custom => custom_triple,
            else => null,
        };
    }
};

var custom_target_name: ?[]const u8 = null;
var custom_triple: ?[]const u8 = null;

fn parseTarget(s: []const u8) ?Target {
    if (std.mem.eql(u8, s, "native")) return .native;
    if (std.mem.eql(u8, s, "wasi") or std.mem.eql(u8, s, "wasm")) return .wasi;
    if (std.mem.eql(u8, s, "web") or std.mem.eql(u8, s, "browser")) return .web;
    if (std.mem.eql(u8, s, "windows")) return .windows;
    if (std.mem.eql(u8, s, "macos")) return .macos;
    if (std.mem.eql(u8, s, "macos-arm") or std.mem.eql(u8, s, "macos-arm64")) return .macos_arm;
    if (std.mem.eql(u8, s, "linux")) return .linux;
    if (std.mem.eql(u8, s, "linux-arm") or std.mem.eql(u8, s, "linux-arm64")) return .linux_arm;
    if (std.mem.eql(u8, s, "x86_64-freestanding") or std.mem.eql(u8, s, "x86-64-freestanding")) return .free_x86_64;
    if (std.mem.eql(u8, s, "aarch64-freestanding") or std.mem.eql(u8, s, "arm64-freestanding")) return .free_aarch64;
    if (std.mem.eql(u8, s, "riscv64-freestanding")) return .free_riscv64;
    if (std.mem.eql(u8, s, "x86_64-uefi") or std.mem.eql(u8, s, "uefi")) return .uefi_x86_64;
    if (std.mem.eql(u8, s, "aarch64-uefi")) return .uefi_aarch64;
    return null;
}

/// Entry point for the CLI. `main.zig` delegates here.
pub fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    cli_env = init.environ_map;
    stdlib_override = init.environ_map.get("ZYTHON_STDLIB");
    thin_enabled = !std.mem.eql(u8, init.environ_map.get("ZY_THINLTO") orelse "1", "0");
    cuda_host_ir = init.environ_map.get("ZY_CUDA_HOST_IR") != null;
    codegen.all_frames.* = init.environ_map.get("ZY_ALL_FRAMES") != null;
    keep_debug = init.environ_map.get("ZY_DEBUG") != null;
    @import("../mono/instances.zig").trace_dyn = init.environ_map.get("ZY_TRACE_DYN") != null;
    @import("../codegen/widen.zig").trace = init.environ_map.get("ZY_TRACE_WIDEN") != null;
    if (init.environ_map.get("ZY_OPT")) |o| {
        for ([_][]const u8{ "Debug", "ReleaseSafe", "ReleaseSmall", "ReleaseFast" }) |m| if (std.mem.eql(u8, o, m)) {
            opt_flag = std.fmt.allocPrint(arena, "-O{s}", .{m}) catch opt_flag;
        };
    }
    @import("../modules/mod.zig").debug_link = init.environ_map.get("ZY_DEBUG_LINK") != null;
    @import("../modules/mod.zig").pyext_path = init.environ_map.get("ZYTHON_PYEXT_PATH");
    show_times = init.environ_map.get("ZY_TIMES") != null;
    alloc_profile = init.environ_map.get("ZY_ALLOC_PROFILE") != null;
    @import("../codegen/mem_graph.zig").enabled = init.environ_map.get("ZY_MEM_REPORT") != null;
    // (`ZY_CPU_PROFILE=<file>`: the compiler's call stacks, sampled.)
    const cpu_prof = init.environ_map.get("ZY_CPU_PROFILE");
    if (cpu_prof != null) @import("cpu_profile.zig").start();
    defer if (cpu_prof) |path| @import("cpu_profile.zig").stop(path);
    @import("../mono/mod.zig").show_passes = init.environ_map.get("ZY_MONO_PASSES") != null;
    @import("../mono/mod.zig").trace_caller = init.environ_map.get("ZY_TRACE_CALLER");
    @import("../codegen/exceptions.zig").trace_raisers = init.environ_map.get("ZY_TRACE_RAISERS") != null;
    cache_root = zcache.root(arena, init.environ_map);
    cache_max = zcache.maxEntries(init.environ_map);
    if (init.environ_map.get("ZY_SPMD")) |v| codegen.spmd_off.* = std.mem.eql(u8, v, "0");
    if (init.environ_map.get("ZY_VERBOSE")) |v| verbose_zig = !std.mem.eql(u8, v, "0");
    if (init.environ_map.get("ZY_WASM_THREADS")) |v| wasm_threads_on = !std.mem.eql(u8, v, "0");
    const gpa = init.gpa;
    const io = init.io;

    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    // En modo streaming (write, no pwrite): `zy run` comparte stdout y stderr
    // con el programa, y con escrituras posicionales, cuando la salida va a un
    // archivo, el programa pisaba lo que `zy` ya había escrito.
    var out_w = Io.File.stdout().writerStreaming(io, &out_buf);
    var err_w = Io.File.stderr().writerStreaming(io, &err_buf);
    const out = &out_w.interface;
    const err = &err_w.interface;
    defer out.flush() catch {};
    defer err.flush() catch {};

    // Collect command line arguments.
    var arg_list = std.ArrayList([]const u8).empty;
    var arg_it = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
    defer arg_it.deinit();
    _ = arg_it.skip(); // program name
    while (arg_it.next()) |a| {
        try arg_list.append(arena, try arena.dupe(u8, a));
    }
    const args = arg_list.items;

    if (args.len < 1) {
        try err.writeAll(usage_text);
        try err.flush();
        std.process.exit(2);
    }

    const cmd = parseCommand(args[0]);
    // El compilador de Zig de detrás: se busca solo para lo que compila y, si
    // falta, se instala la primera vez (backend.zig).
    if (cmd == .add) {
        const code = @import("add.zig").run(arena, io, args[1..], out, err) catch 1;
        out.flush() catch {};
        err.flush() catch {};
        std.process.exit(code);
    }
    if (cmd == .fmt) {
        const code = @import("fmt.zig").run(arena, io, args[1..], out, err) catch 1;
        out.flush() catch {};
        err.flush() catch {};
        std.process.exit(code);
    }
    if (cmd == .upgrade) {
        const code = @import("upgrade.zig").run(arena, io, init.environ_map, args[1..], out, err) catch 1;
        out.flush() catch {};
        err.flush() catch {};
        std.process.exit(code);
    }
    if (cmd == .dap) {
        @import("dap.zig").run(gpa, arena, io, init.environ_map, out) catch {};
        std.process.exit(0);
    }
    if (cmd == .lsp) {
        @import("lsp.zig").run(gpa, arena, io, out) catch {};
        std.process.exit(0);
    }
    if (cmd == .@"test") {
        const code = runTests(arena, gpa, io, args[1..], out, err) catch 1;
        out.flush() catch {};
        err.flush() catch {};
        std.process.exit(code);
    }
    if (cmd == .build or cmd == .run or cmd == .bindgen) zig_exe = try backend.ensure(arena, gpa, io, init.environ_map, err);
    if (cmd == .bindgen) {
        runBindgen(arena, gpa, io, args[1..], out, err) catch {
            try err.flush();
            std.process.exit(1);
        };
        return;
    }
    // `--target native|wasi|web` puede ir en cualquier posición; el archivo es
    // el primer argumento que no es una opción.
    var target: Target = .native;
    var explicit_file: ?[]const u8 = null;
    var prog_args = std.ArrayList([]const u8).empty;
    var fusion_list = std.ArrayList([]const u8).empty;
    {
        var i: usize = 1;
        while (i < args.len) : (i += 1) {
            // Tras `--`, todo es del programa.
            if (std.mem.eql(u8, args[i], "--")) {
                try prog_args.appendSlice(arena, args[i + 1 ..]);
                break;
            }
            if (std.mem.eql(u8, args[i], "--parallel")) {
                fusion_parallel = true;
                continue;
            }
            // `--safe` / `--safe=a,b`: Zig's runtime checks kept in those
            // modules (or all) in an optimized build.
            if (std.mem.eql(u8, args[i], "--safe")) {
                codegen.safe_all.* = true;
                continue;
            }
            if (std.mem.startsWith(u8, args[i], "--safe=")) {
                var list = std.ArrayList([]const u8).empty;
                var it = std.mem.tokenizeScalar(u8, args[i]["--safe=".len..], ',');
                while (it.next()) |m| try list.append(arena, std.fs.path.stem(m));
                codegen.safe_modules.* = list.items;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--lib")) {
                lib_build = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--memcheck")) {
                memcheck = true;
                continue;
            }
            // Internal: one of the two builds `--memcheck` asks of itself.
            if (std.mem.startsWith(u8, args[i], "--memcheck-mode=")) {
                const v = args[i]["--memcheck-mode=".len..];
                @import("../codegen/mod.zig").memcheck_mode = if (std.mem.eql(u8, v, "1")) 1 else if (std.mem.eql(u8, v, "2")) 2 else 0;
                opt_flag = "-OReleaseSafe";
                continue;
            }
            if (std.mem.eql(u8, args[i], "--debug-hooks")) {
                // Built for the debugger (`zy dap`): every statement reports
                // its line, and nothing is optimized away.
                codegen.debug_hooks.* = true;
                codegen.all_frames.* = true;
                opt_flag = "-ODebug";
                continue;
            }
            if (std.mem.eql(u8, args[i], "--symbols")) {
                check_symbols = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--bce")) {
                check_bce = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--json")) {
                check_json = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--gpu")) {
                emit_gpu = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--stdin")) {
                check_stdin = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--pyext")) {
                lib_build = true;
                pyext_build = true;
                continue;
            }
            if (std.mem.eql(u8, args[i], "--target")) {
                if (i + 1 >= args.len) {
                    try err.writeAll("error: --target needs a value: native, wasi, web, windows, macos, macos-arm, linux, linux-arm, x86_64-freestanding, aarch64-freestanding, riscv64-freestanding, x86_64-uefi, aarch64-uefi\n");
                    try err.flush();
                    std.process.exit(2);
                }
                i += 1;
                if (parseTarget(args[i])) |pt| {
                    target = pt;
                    custom_target_name = null;
                    custom_triple = null;
                } else {
                    target = .custom;
                    custom_target_name = args[i];
                }
                continue;
            }
            // El primero es el programa; los siguientes, sus argumentos
            // (`zy run juego.py nivel2`), que ve en `sys.argv[1:]`.
            // Más archivos de programa (que existen) son compartimentos de un
            // ejecutable fusionado; el resto, argumentos del programa.
            if (explicit_file == null) {
                explicit_file = args[i];
            } else if ((std.mem.endsWith(u8, args[i], ".py") or std.mem.endsWith(u8, args[i], ".zy")) and fileExists(io, args[i])) {
                try fusion_list.append(arena, args[i]);
            } else try prog_args.append(arena, args[i]);
        }
    }
    program_args = prog_args.items;
    fusion_files = fusion_list.items;

    if (memcheck and (cmd == .run or cmd == .build)) {
        try runMemcheck(arena, gpa, io, explicit_file, cmd == .run, target, out, err);
        return;
    }

    switch (cmd) {
        .version => {
            try out.print("zy {s}\n", .{VERSION});
        },
        .help => {
            try out.writeAll(usage_text);
        },
        .check => {
            try runCheck(arena, io, explicit_file, out, err);
        },
        .doc => {
            try runDoc(arena, io, explicit_file, out, err);
        },
        .emit => {
            try runEmit(arena, io, explicit_file, out, err);
        },
        .build => {
            try runBuild(arena, gpa, io, explicit_file, false, target, out, err);
        },
        .run => {
            try runBuild(arena, gpa, io, explicit_file, true, target, out, err);
        },
        .bindgen, .@"test", .lsp, .dap, .add, .fmt, .upgrade => unreachable,
        .unknown => {
            try err.print("error: unknown command '{s}'\n\n", .{args[0]});
            try err.writeAll(usage_text);
            try err.flush();
            std.process.exit(2);
        },
    }
}

/// `zy bindgen cabecera.h [-o salida.py] [--prefix P]... [-I dir] [-D X]`.
fn runBindgen(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, args: []const []const u8, out: *Writer, err: *Writer) !void {
    var opts = bindgen.Options{ .header = "" };
    var cflags = std.ArrayList([]const u8).empty;
    var prefixes = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const needs_value = std.mem.eql(u8, a, "-o") or std.mem.eql(u8, a, "--prefix") or
            std.mem.eql(u8, a, "-I") or std.mem.eql(u8, a, "-D");
        if (needs_value and i + 1 >= args.len) {
            try err.print("error: {s} necesita un valor\n", .{a});
            return error.BindgenFailed;
        }
        if (std.mem.eql(u8, a, "-o")) {
            i += 1;
            opts.output = args[i];
        } else if (std.mem.eql(u8, a, "--prefix")) {
            i += 1;
            try prefixes.append(arena, args[i]);
        } else if (std.mem.eql(u8, a, "-I") or std.mem.eql(u8, a, "-D")) {
            i += 1;
            try cflags.append(arena, try std.fmt.allocPrint(arena, "{s}{s}", .{ a, args[i] }));
        } else if (std.mem.startsWith(u8, a, "-I") or std.mem.startsWith(u8, a, "-D")) {
            try cflags.append(arena, a);
        } else if (opts.header.len == 0) {
            opts.header = a;
        } else {
            try err.print("error: unexpected argument: {s}\n", .{a});
            return error.BindgenFailed;
        }
    }
    if (opts.header.len == 0) {
        try err.writeAll("error: falta la cabecera: zy bindgen cabecera.h [-o salida.py] [--prefix P] [-I dir]\n");
        return error.BindgenFailed;
    }
    opts.cflags = cflags.items;
    opts.prefixes = prefixes.items;
    try bindgen.run(arena, gpa, io, opts, out, err);
}

fn runCheck(arena: std.mem.Allocator, io: Io, explicit: ?[]const u8, out: *Writer, err: *Writer) !void {
    if (check_symbols) return runSymbols(arena, io, explicit orelse "main.py", out);
    if (check_json) return runCheckJson(arena, io, explicit orelse "main.py", out);
    if (check_bce) return runBce(arena, io, explicit, out, err);
    const config = loadConfig(arena, io, err) catch {
        try err.flush();
        std.process.exit(1);
    };
    const file = (try findSourceFile(arena, io, explicit)) orelse {
        try err.writeAll("error: no Zython source file found (expected main.zy or *.zy)\n");
        try err.flush();
        std.process.exit(1);
    };
    const src = readFileAlloc(arena, io, file) catch {
        try err.print("error: cannot read source file '{s}'\n", .{file});
        try err.flush();
        std.process.exit(1);
    };
    _ = compileSource(arena, io, file, src, config, err) catch {
        try err.flush();
        std.process.exit(1);
    };
    try out.print("ok: {s} typechecks\n", .{file});
}

/// `zy emit`: write the generated Zig to stdout, for inspecting what the
/// compiler produces without building it.
fn runEmit(arena: std.mem.Allocator, io: Io, explicit: ?[]const u8, out: *Writer, err: *Writer) !void {
    const config = loadConfig(arena, io, err) catch null;
    const file = (findSourceFile(arena, io, explicit) catch null) orelse {
        try err.writeAll("error: no .zy source file found\n");
        try err.flush();
        std.process.exit(1);
    };
    const src = readFileAlloc(arena, io, file) catch {
        try err.print("error: cannot read source file '{s}'\n", .{file});
        try err.flush();
        std.process.exit(1);
    };
    const result = compileSource(arena, io, file, src, config, err) catch {
        try err.flush();
        std.process.exit(1);
    };
    if (emit_gpu) return emitGpuKernels(arena, out);
    try out.writeAll(result.zig_src);
}

/// `zy emit --gpu`: the program's hand-written kernels (`@gpu.kernel`) as
/// each backend gets them.
fn emitGpuKernels(arena: std.mem.Allocator, out: *Writer) !void {
    const gk = @import("../codegen/gpu_kernel.zig");
    const kt = @import("../codegen/gpu_kernel_text.zig");
    const kl = @import("../codegen/gpu_kernel_llvm.zig");
    if (gk.kernels.items.len == 0) {
        try out.writeAll("(no GPU kernels: the program launches no @gpu.kernel)\n");
        return;
    }
    for (gk.kernels.items) |*k| {
        try out.print("// ==== kernel {s} ({s})\n", .{ @import("../ast.zig").displayName(k.py_name), k.name });
        var decls: std.StringHashMapUnmanaged(void) = .empty;
        if (kl.supported(k)) {
            try out.writeAll("\n// ---- CUDA (LLVM IR, lowered to PTX)\n");
            try out.writeAll(try kl.emitKernel(arena, k, .nvptx, &decls));
        } else try out.writeAll("\n// ---- CUDA: not on CUDA (it needs float64 transcendental functions or asin/acos/atan); another backend or the CPU\n");
        try out.writeAll("\n// ---- ROCm (HIP)\n");
        try out.writeAll(try kt.emitKernel(arena, k, .hip));
        if (kt.supportedMetal(k)) {
            try out.writeAll("// ---- Metal (MSL)\n");
            try out.writeAll(try kt.emitKernel(arena, k, .metal));
        } else try out.writeAll("// ---- Metal: not on Metal (it needs float64 or 64-bit atomics); another backend or the CPU\n\n");
        try out.writeAll("// ---- CPU (Zig)\n");
        try out.writeAll(try gk.emitHost(arena, k));
        try out.writeAll("\n");
    }
}

/// `zy run --memcheck p.py` / `zy build --memcheck p.py`: a dual oracle for
/// the use of freed memory. The program is built twice with `-OReleaseSafe`:
/// mode 1 ignores every explicit free of the runtime; mode 2 fills what is
/// freed with 0xAA and never hands it out again. A program that reads memory
/// it freed prints something else in mode 2, and the two outputs differ.
/// `run` executes both with the same arguments and input and compares stdout,
/// stderr and the exit code; `build` leaves `zy-out/program` (mode 2) and
/// `zy-out/program.nofree` (mode 1).
fn runMemcheck(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, explicit: ?[]const u8, execute: bool, target: Target, out: *Writer, err: *Writer) !void {
    if (target != .native or lib_build) {
        try err.writeAll("error: --memcheck builds a native program for this system\n");
        try err.flush();
        std.process.exit(2);
    }
    const file = (try findSourceFile(arena, io, explicit)) orelse {
        try err.writeAll("error: no Zython source file found (expected main.zy or *.zy)\n");
        try err.flush();
        std.process.exit(1);
    };
    var exe_buf: [4096]u8 = undefined;
    const exe_len = std.process.executablePath(io, &exe_buf) catch {
        try err.writeAll("error: --memcheck cannot find the path of the compiler\n");
        try err.flush();
        std.process.exit(1);
    };
    const self_exe = try arena.dupe(u8, exe_buf[0..exe_len]);
    const exe_poison = "zy-out/program";
    const exe_nofree = "zy-out/program.nofree";
    for ([_]u8{ 1, 2 }) |mode| {
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(arena, &.{ self_exe, "build", file, try std.fmt.allocPrint(arena, "--memcheck-mode={d}", .{mode}) });
        try argv.appendSlice(arena, fusion_files);
        const r = std.process.run(gpa, io, .{ .argv = argv.items }) catch |e| {
            try err.print("error: --memcheck: cannot run the compiler: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
        defer gpa.free(r.stdout);
        defer gpa.free(r.stderr);
        const ok = switch (r.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok) {
            try err.print("error: --memcheck: the build with {s} failed ({any})\n", .{ if (mode == 1) "frees disabled" else "freed memory poisoned", r.term });
            try err.writeAll(r.stderr);
            try err.writeAll(r.stdout);
            try err.flush();
            std.process.exit(1);
        }
        if (mode == 1) Dir.cwd().rename("zy-out/program", Dir.cwd(), exe_nofree, io) catch |e| {
            try err.print("error: --memcheck: cannot keep the first build: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
    }
    if (!execute) {
        try out.print("built: {s} (freed memory poisoned)\nbuilt: {s} (frees disabled)\n", .{ exe_poison, exe_nofree });
        try out.flush();
        return;
    }
    // The same input for both: standard input goes to a file when it is not
    // a terminal.
    const stdin_file = "zy-out/memcheck.stdin";
    {
        var c = std.process.spawn(io, .{ .argv = &.{ "sh", "-c", "if [ -t 0 ]; then : > zy-out/memcheck.stdin; else cat > zy-out/memcheck.stdin; fi" } }) catch |e| {
            try err.print("error: --memcheck: cannot read the input: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
        _ = c.wait(io) catch {};
    }
    var codes: [2]u8 = .{ 0, 0 };
    var outs: [2][]const u8 = .{ "", "" };
    var errs: [2][]const u8 = .{ "", "" };
    const exes = [2][]const u8{ exe_poison, exe_nofree };
    for (exes, 0..) |exe, k| {
        const o_path = try std.fmt.allocPrint(arena, "zy-out/memcheck.{d}.out", .{k});
        const e_path = try std.fmt.allocPrint(arena, "zy-out/memcheck.{d}.err", .{k});
        const script = try std.fmt.allocPrint(arena, "exec \"$0\" \"$@\" < {s} > {s} 2> {s}", .{ stdin_file, o_path, e_path });
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(arena, &.{ "sh", "-c", script, try std.fmt.allocPrint(arena, "./{s}", .{exe}) });
        try argv.appendSlice(arena, program_args);
        var child = std.process.spawn(io, .{ .argv = argv.items }) catch |e| {
            try err.print("error: failed to run program: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
        const term = child.wait(io) catch {
            try err.writeAll("error: failed to run program\n");
            try err.flush();
            std.process.exit(1);
        };
        codes[k] = switch (term) {
            .exited => |code| code,
            else => 255,
        };
        outs[k] = readFileAlloc(arena, io, o_path) catch "";
        errs[k] = readFileAlloc(arena, io, e_path) catch "";
    }
    // What the program printed (the poisoned run), then the verdict.
    try out.writeAll(outs[0]);
    try out.flush();
    try err.writeAll(errs[0]);
    const same = codes[0] == codes[1] and std.mem.eql(u8, outs[0], outs[1]) and std.mem.eql(u8, errs[0], errs[1]);
    if (same) {
        try err.writeAll("memcheck: ok\n");
        try err.flush();
        if (codes[0] != 0) std.process.exit(codes[0]);
        return;
    }
    try err.writeAll("memcheck: outputs differ\n");
    if (codes[0] != codes[1]) try err.print("  exit code: poisoned {d}, frees disabled {d}\n", .{ codes[0], codes[1] });
    const names = [2][]const u8{ "stdout", "stderr" };
    const pairs = [2][2][]const u8{ .{ outs[0], outs[1] }, .{ errs[0], errs[1] } };
    for (pairs, 0..) |pr, w| {
        if (std.mem.eql(u8, pr[0], pr[1])) continue;
        var la = std.mem.splitScalar(u8, pr[0], '\n');
        var lb = std.mem.splitScalar(u8, pr[1], '\n');
        var n: usize = 1;
        while (true) : (n += 1) {
            const x = la.next();
            const y = lb.next();
            if (x == null and y == null) break;
            const xs = x orelse "<end of output>";
            const ys = y orelse "<end of output>";
            if (!std.mem.eql(u8, xs, ys)) {
                try err.print("  {s} line {d}:\n    poisoned:       {s}\n    frees disabled: {s}\n", .{ names[w], n, xs, ys });
                break;
            }
        }
    }
    try err.flush();
    std.process.exit(1);
}

fn runBuild(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, explicit: ?[]const u8, execute: bool, target: Target, out: *Writer, err: *Writer) !void {
    codegen.target_web.* = target == .web;
    if (lib_build and (execute or target == .web or target == .wasi)) {
        try err.writeAll("error: --lib builds a native library: use `zy build --lib` (not `run`, wasi or web)\n");
        try err.flush();
        std.process.exit(2);
    }
    codegen.lib_mode.* = lib_build;
    const config = loadConfig(arena, io, err) catch {
        try err.flush();
        std.process.exit(1);
    };
    if (target == .custom) {
        const cname = custom_target_name orelse "";
        if (config) |cfg| {
            if (cfg.targets.get(cname)) |tr| {
                custom_triple = tr;
            }
        }
        if (custom_triple == null) {
            try err.print("error: unknown target '{s}' (native, wasi, web, windows, macos, macos-arm, linux, linux-arm, x86_64-freestanding, aarch64-freestanding, riscv64-freestanding, x86_64-uefi, aarch64-uefi, or defined under `targets:` in build.zy)\n", .{cname});
            try err.flush();
            std.process.exit(2);
        }
    }
    // Zython Core: no operating system. Built, not run (it runs where it boots).
    codegen.core_mode.* = target.freestanding();
    @import("../mono/mod.zig").core_profile = target.freestanding();
    @import("../modules/mod.zig").allow_bare = target.freestanding();
    desugar.core_strict_noalloc = if (config) |cfg| cfg.core_strict_noalloc else false;
    codegen.free_threaded.* = if (config) |cfg| cfg.free_threaded else false;
    if (target.freestanding() and (execute or lib_build)) {
        try err.writeAll("error: a freestanding program is built (`zy build --target ...-freestanding`), not run here; boot it (QEMU, hardware) or load it\n");
        try err.flush();
        std.process.exit(2);
    }
    const file = (try findSourceFile(arena, io, explicit)) orelse {
        try err.writeAll("error: no Zython source file found (expected main.zy or *.zy)\n");
        try err.flush();
        std.process.exit(1);
    };
    // Varios programas: un ejecutable fusionado, un compartimento por
    // programa (docs/INVESTIGACION_BYPASS.md, sección 9).
    const par = fusion_parallel and fusion_files.len > 0 and target != .web and target != .wasi;
    // Los programas Python que lanza con `subprocess` y están a su lado: van
    // dentro del ejecutable, como compartimentos (rt_subprocess.zig).
    // (En Windows el hijo es este mismo ejecutable con `ZY_SP_CHILD`.)
    const posix_target = switch (target) {
        .native, .windows, .linux, .linux_arm, .macos, .macos_arm => true,
        .custom => !target.freestanding(),
        else => false,
    };
    const children: []const []const u8 = if (posix_target and (par or fusion_files.len == 0))
        try subprocessChildren(arena, io, try std.mem.concat(arena, []const u8, &.{ &.{file}, if (par) fusion_files else &.{} }))
    else
        &.{};
    const fused_src: ?Fusion = if (fusion_files.len > 0 and !par) try fusionSource(arena, file, fusion_files, err) else null;
    const src = if (fused_src) |fz| fz.src else readFileAlloc(arena, io, file) catch {
        try err.print("error: cannot read source file '{s}'\n", .{file});
        try err.flush();
        std.process.exit(1);
    };
    const main_file = if (fused_src) |fz| fz.path else file;
    // A library's module is named after its file (`__name__`).
    if (lib_build) modules.lib_module_name = libStem(file);
    if (pyext_build) codegen.pyext_name.* = libStem(file);

    // Write generated Zig into a build output directory.
    Dir.cwd().createDirPath(io, "zy-out") catch |e| {
        try err.print("error: cannot create output directory: {s}\n", .{@errorName(e)});
        try err.flush();
        std.process.exit(1);
    };
    const gen_path = "zy-out/main.zig";
    // En paralelo, cada programa es un compartimento compilado aparte
    // (`compN.zig`) y `main.zig` es la raíz que los junta.
    var all_src = std.ArrayList(u8).empty;
    var all_flags = std.ArrayList([]const u8).empty;
    if (par or children.len > 0) {
        const progs = try std.mem.concat(arena, []const u8, &.{ &.{file}, if (par) fusion_files else &.{}, children });
        codegen.fused_parallel.* = true;
        defer codegen.fused_parallel.* = false;
        for (progs, 0..) |pf, ci| {
            codegen.comp_index.* = ci;
            const psrc = readFileAlloc(arena, io, pf) catch {
                try err.print("error: cannot read source file '{s}'\n", .{pf});
                try err.flush();
                std.process.exit(1);
            };
            const r = compileSource(arena, io, pf, psrc, config, err) catch {
                try err.flush();
                std.process.exit(1);
            };
            try Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "zy-out/comp{d}.zig", .{ci}), .data = r.zig_src });
            try emitCudaPtx(arena, gpa, io, try std.fmt.allocPrint(arena, "kernels_c{d}", .{ci}));
            try all_src.appendSlice(arena, r.zig_src);
            for (r.link_flags) |fl| {
                for (all_flags.items) |g| {
                    if (std.mem.eql(u8, g, fl)) break;
                } else try all_flags.append(arena, fl);
            }
        }
        try Dir.cwd().writeFile(io, .{ .sub_path = gen_path, .data = try fusionParallelRoot(arena, progs.len - children.len, children, par) });
    } else {
        const result = compileSource(arena, io, main_file, src, config, err) catch {
            try err.flush();
            std.process.exit(1);
        };
        try Dir.cwd().writeFile(io, .{ .sub_path = gen_path, .data = result.zig_src });
        try emitCudaPtx(arena, gpa, io, "kernels");
        all_src = .fromOwnedSlice(@constCast(result.zig_src));
        try all_flags.appendSlice(arena, result.link_flags);
    }
    const result = .{ .zig_src = all_src.items, .link_flags = all_flags.items };
    // `eval`/`exec` (codegen/rt_eval.zig): el programa lleva el lexer y el
    // parser de Zython para leer el código que recibe en ejecución.
    if (std.mem.indexOf(u8, result.zig_src, "@import(\"zyeval/parser.zig\")") != null) {
        const files = .{
            .{ "lexer.zig", @embedFile("../lexer.zig") },
            .{ "lexer/mod.zig", @embedFile("../lexer/mod.zig") },
            .{ "lexer/token.zig", @embedFile("../lexer/token.zig") },
            .{ "parser.zig", @embedFile("../parser.zig") },
            .{ "parser/mod.zig", @embedFile("../parser/mod.zig") },
            .{ "parser/expr.zig", @embedFile("../parser/expr.zig") },
            .{ "parser/stmt.zig", @embedFile("../parser/stmt.zig") },
            .{ "parser/pattern.zig", @embedFile("../parser/pattern.zig") },
            .{ "parser/dataclass.zig", @embedFile("../parser/dataclass.zig") },
            .{ "ast.zig", @embedFile("../ast.zig") },
            .{ "ast/kinds.zig", @embedFile("../ast/kinds.zig") },
            .{ "ast/nodes.zig", @embedFile("../ast/nodes.zig") },
            .{ "ast/ops.zig", @embedFile("../ast/ops.zig") },
        };
        inline for (.{ "zy-out/zyeval/lexer", "zy-out/zyeval/parser", "zy-out/zyeval/ast" }) |d| {
            Dir.cwd().createDirPath(io, d) catch {};
        }
        inline for (files) |f| {
            try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/zyeval/" ++ f[0], .data = f[1] });
        }
    }
    // The Unicode database (`@import("zy_unicode.zig")`): Zig only reads
    // it when the program uses something beyond ASCII.
    inline for (.{
        .{ "zy-out/zy_unicode.zig", @embedFile("../codegen/rt_unicode.zig") },
        .{ "zy-out/zy_unicode_norm.zig", @embedFile("../codegen/rt_unicode_norm.zig") },
        .{ "zy-out/zy_unicode_names.txt", @embedFile("../data/unicode_names.txt") },
        // `dir()` of the built-in types: what a type held as a value has
        // (`hasattr(int, name)`, runtime `__ZyClassObj`).
        .{ "zy-out/zy_builtin_dir.zig", @embedFile("../codegen/builtin_dir.zig") },
    }) |uf| {
        // Rewritten only when missing or out of date (they are large).
        const same = if (Dir.cwd().statFile(io, uf[0], .{})) |st| st.size == uf[1].len else |_| false;
        if (!same) try Dir.cwd().writeFile(io, .{ .sub_path = uf[0], .data = uf[1] });
    }
    // El lienzo de dibujo incrusta su fuente (`@embedFile`), que tiene que
    // estar junto al código generado.
    if (std.mem.indexOf(u8, result.zig_src, "@embedFile(\"DejaVuSans.ttf\")") != null) {
        const sd = stdlibDir(arena, io) orelse "";
        const font_src = try std.fmt.allocPrint(arena, "{s}/math/fonts/DejaVuSans.ttf", .{sd});
        const font = readFileAlloc(arena, io, font_src) catch {
            try err.print("error: cannot read the font '{s}'\n", .{font_src});
            try err.flush();
            std.process.exit(1);
        };
        try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/DejaVuSans.ttf", .data = font });
    }
    // `zy run` es `python programa.py`: lo único que sale es el programa.
    if (!execute) try out.print("generated: {s}\n", .{gen_path});

    // Compile the generated Zig with the system `zig` compiler.
    if (target == .web) {
        Dir.cwd().createDirPath(io, "zy-out/web") catch |e| {
            try err.print("error: cannot create output directory: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
    }
    const lib_stem = libStem(file);
    const lib_shared_ext: []const u8 = switch (target) {
        .windows => ".dll",
        .macos, .macos_arm => ".dylib",
        .native => if (@import("builtin").os.tag == .macos) ".dylib" else if (@import("builtin").os.tag == .windows) ".dll" else ".so",
        else => ".so",
    };
    const exe_path: []const u8 = if (pyext_build) try std.fmt.allocPrint(arena, "zy-out/{s}{s}", .{ lib_stem, if (target == .windows) ".pyd" else ".so" }) else if (lib_build) try std.fmt.allocPrint(arena, "zy-out/lib{s}{s}", .{ lib_stem, lib_shared_ext }) else switch (target) {
        .native, .macos, .macos_arm, .linux, .linux_arm, .free_x86_64, .free_aarch64, .free_riscv64, .custom => "zy-out/program",
        .uefi_x86_64 => "zy-out/BOOTX64.EFI",
        .uefi_aarch64 => "zy-out/BOOTAA64.EFI",
        .windows => "zy-out/program.exe",
        .wasi => "zy-out/program.wasm",
        .web => "zy-out/web/app.wasm",
    };
    // Un ejecutable de otro sistema no se puede ejecutar aquí.
    const cross = target.triple() != null;
    if (cross and execute) {
        try err.writeAll("error: `zy run` no ejecuta un programa de otro sistema; usa `zy build --target ...`\n");
        try err.flush();
        std.process.exit(2);
    }
    // Una librería que enlaza bibliotecas del sistema (lumo: SDL3) necesita
    // las del sistema de destino, que aquí no están: se compila allí.
    if (result.link_flags.len > 0 and (target == .wasi or target == .web)) {
        try err.writeAll("error: this program uses a desktop library that links system libraries (for example `lumo`, which uses SDL3);\n" ++
            "       it cannot run in WebAssembly. For the browser, use the `web`, `webgl` and `webaudio` modules\n");
        try err.flush();
        std.process.exit(1);
    }
    if (cross and result.link_flags.len > 0) {
        try err.writeAll("error: this program uses a library that links system libraries (for example `lumo`, which uses SDL3);\n" ++
            "       build it on the system it targets: run `zy build` there (every platform `zy` supports can do it)\n");
        try err.flush();
        std.process.exit(1);
    }
    // `-lc`: the built-in modules (time, os, random seeding) call into libc.
    //
    // `-fstrip`: sin él, **el 85% del ejecutable es información de
    // depuración**. Un "hola mundo" pesaba 3,58 MB, de los cuales 3,03 MB eran
    // secciones `.debug_*` y solo 356 KB código. Y no es solo el archivo: Zig
    // mira esta bandera para decidir si su manejador de pánico puede imprimir
    // una traza, así que sin ella mete además dentro del binario un lector de
    // DWARF, un desenrollador de pila y un descompresor —los símbolos más
    // grandes del programa— para algo que Zython no usa: los errores salen con
    // su propio `Traceback` de Python, que se construye aparte. Con la bandera,
    // ese "hola mundo" queda en 266 KB y se comporta exactamente igual.
    //
    // `ZY_DEBUG=1` la quita, que es lo que hace falta para leer un error de
    // `zig` sobre el código generado o para pasarle `addr2line` a una
    // dirección.
    // The executable of an earlier build goes first: one still running
    // (another `zy run` in this directory) keeps its own, and this build
    // writes a new file instead of the one in use (FileBusy).
    Dir.cwd().deleteFile(io, exe_path) catch {};
    var argv_list = std.ArrayList([]const u8).empty;
    defer argv_list.deinit(gpa);
    for ([_][]const u8{ zig_exe, if (lib_build) "build-lib" else "build-exe", gen_path, opt_flag, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{exe_path}) }) |a| {
        try argv_list.append(gpa, a);
    }
    // `ZY_VERBOSE=1`: where in the generated code each error comes from.
    if (verbose_zig) try argv_list.append(gpa, "-freference-trace=12");
    // No libc without an operating system; LLVM for the entry's assembly.
    if (!target.freestanding()) try argv_list.append(gpa, "-lc") else try argv_list.append(gpa, "-fllvm");
    // riscv64 kernels live at 0x80000000 and up: addresses anywhere.
    if (target == .free_riscv64) try argv_list.append(gpa, "-mcmodel=medany");
    // Freestanding ring-0 kernel flags (`kernel = true` in build.zy):
    // disable x86-64 128-byte red zone, stack probes, and kernel SSE/AVX use
    // so hardware interrupts never clobber kernel locals or user FPU state.
    if (config) |cfg| {
        if (cfg.opt) |o| {
            for ([_][]const u8{ "Debug", "ReleaseSafe", "ReleaseSmall", "ReleaseFast" }) |m| if (std.mem.eql(u8, o, m)) {
                argv_list.items[3] = try std.fmt.allocPrint(arena, "-O{s}", .{m});
            };
        }
        const is_x86_64 = target == .free_x86_64 or target == .linux or
            (target == .native and @import("builtin").cpu.arch == .x86_64) or
            (target == .custom and custom_triple != null and std.mem.startsWith(u8, custom_triple.?, "x86_64-"));
        const is_aarch64 = target == .free_aarch64 or target == .linux_arm or
            (target == .native and @import("builtin").cpu.arch == .aarch64) or
            (target == .custom and custom_triple != null and std.mem.startsWith(u8, custom_triple.?, "aarch64-"));
        if (cfg.kernel and is_x86_64 and target.freestanding()) {
            try argv_list.append(gpa, "-mno-red-zone");
            try argv_list.append(gpa, "-fno-stack-check");
            try argv_list.append(gpa, "-fno-stack-protector");
            var cpu_buf = std.ArrayList(u8).empty;
            try cpu_buf.appendSlice(arena, "-mcpu=x86_64-mmx-sse-sse2-avx-avx2+soft_float");
            if (cfg.retpoline) try cpu_buf.appendSlice(arena, "+retpoline_indirect_calls+retpoline_indirect_branches");
            if (cfg.cet_ibt) try cpu_buf.appendSlice(arena, "+shstk");
            try argv_list.append(gpa, cpu_buf.items);
        } else if (cfg.kernel and is_aarch64 and target.freestanding()) {
            try argv_list.append(gpa, "-fno-stack-check");
            try argv_list.append(gpa, "-fno-stack-protector");
            var cpu_buf = std.ArrayList(u8).empty;
            try cpu_buf.appendSlice(arena, "-mcpu=generic-fp_armv8-neon");
            if (cfg.cet_ibt) try cpu_buf.appendSlice(arena, "+pauth+bti");
            try argv_list.append(gpa, cpu_buf.items);
        } else if ((cfg.retpoline or cfg.cet_ibt) and is_x86_64) {
            var cpu_buf = std.ArrayList(u8).empty;
            try cpu_buf.appendSlice(arena, "-mcpu=x86_64");
            if (cfg.retpoline) try cpu_buf.appendSlice(arena, "+retpoline_indirect_calls+retpoline_indirect_branches");
            if (cfg.cet_ibt) try cpu_buf.appendSlice(arena, "+shstk");
            try argv_list.append(gpa, cpu_buf.items);
        } else if (cfg.cet_ibt and is_aarch64) {
            try argv_list.append(gpa, "-mcpu=generic+pauth+bti");
        }
        if (cfg.code_model) |cm| {
            try argv_list.append(gpa, try std.fmt.allocPrint(arena, "-mcmodel={s}", .{cm}));
        }
    }
    // `linker_script` of build.zy: sections and addresses the program chose.
    if (config) |cfg| if (cfg.linker_script) |ls| {
        try argv_list.append(gpa, "--script");
        try argv_list.append(gpa, ls);
    };
    if (lib_build) {
        try argv_list.append(gpa, "-dynamic");
        // The library's own name (`lib<stem>`), not the root file's.
        try argv_list.append(gpa, "--name");
        try argv_list.append(gpa, lib_stem);
    }
    // Zython's own bounded caches, not `.zig-cache` here and `~/.cache/zig`.
    if (cache_root) |cr| for (try zcache.zigArgs(arena, cr)) |a| try argv_list.append(gpa, a);
    if (target.triple()) |tr| {
        try argv_list.append(gpa, "-target");
        try argv_list.append(gpa, tr);
    } else if (target != .native) {
        // WebAssembly con WASI: la libc es wasi-libc. `-rdynamic` exporta las
        // funciones marcadas `export:`, que es por donde JavaScript llama al
        // programa (un evento, un fotograma).
        try argv_list.append(gpa, "-target");
        try argv_list.append(gpa, "wasm32-wasi");
        try argv_list.append(gpa, "-rdynamic");
        // SIMD de 128 bits: lo soportan todos los navegadores y runtimes
        // actuales, y es lo que deja vectorizar los bucles también aquí.
        try argv_list.append(gpa, "-mcpu=generic+simd128+bulk_memory+nontrapping_fptoint+sign_ext");
    }
    // LTO: el pipeline de optimización propio de `zig build-exe` (Zig 0.16)
    // no vectoriza bucles en CPUs con AVX —el mismo IR pasado por
    // `loop-vectorize` sí se vectoriza (4 lanes)—, y el de LTO en el enlazador
    // sí lo hace. Medido: el bucle de pi de Codon pasa de 8,6 ms a 4,0 ms, lo
    // mismo que Codon, por ~1 s más de compilación.
    //
    // El enlazador de Mach-O de Zig no acepta objetos de LTO, y con la libc de
    // MinGW el de COFF pierde símbolos de la libc (`frexpf`, `wmemcpy`...):
    // para macOS y Windows se compila sin él.
    // In Debug (`ZY_OPT=Debug`, the test suites) there is nothing for it to
    // optimize, and Zig's Debug backend does not take it.
    // (Not for a library: its static archive would hold LLVM bitcode that
    // other linkers cannot read.)
    // (`ZY_DEBUG=1`, for a profiler: the debug info alone already needs much
    // memory to build.)
    if (!lib_build and !keep_debug and target != .macos and target != .macos_arm and target != .windows and !std.mem.eql(u8, opt_flag, "-ODebug")) try argv_list.append(gpa, "-flto");
    if (!keep_debug) {
        try argv_list.append(gpa, "-fstrip");
        // Cada función en su propia sección y el enlazador tira las que nadie
        // alcanza. En el código de Zig apenas cambia nada —ya se poda al
        // generarlo—, pero deja preparado el terreno para las bibliotecas de C
        // que se enlacen con `link:`, que es donde sí hay de sobra.
        try argv_list.append(gpa, "-ffunction-sections");
        try argv_list.append(gpa, "--gc-sections");
    }
    if (config) |cfg| {
        for (cfg.link.items) |flag| try argv_list.append(gpa, flag);
    }
    // Y las de las librerías de la biblioteca estándar que el programa usa.
    for (result.link_flags) |flag| try argv_list.append(gpa, flag);
    // En macOS las bibliotecas de Homebrew no están en las rutas del sistema.
    if (@import("builtin").os.tag == .macos and target == .native and result.link_flags.len > 0) {
        for ([_][]const u8{ "/opt/homebrew", "/usr/local" }) |pre| {
            const inc = try std.fmt.allocPrint(arena, "{s}/include", .{pre});
            if (Dir.cwd().statFile(io, inc, .{})) |_| {
                try argv_list.append(gpa, try std.fmt.allocPrint(arena, "-I{s}", .{inc}));
                try argv_list.append(gpa, try std.fmt.allocPrint(arena, "-L{s}/lib", .{pre}));
            } else |_| {}
        }
    }
    const build_argv = argv_list.items;
    defer if (cache_root) |cr| zcache.bound(arena, io, cr, cache_max);
    // Content-addressed executable cache: identical generated Zig + flags
    // skips Zig/LLVM compilation completely while preserving full ReleaseFast
    // execution speed. Disabled by ZY_NO_CACHE=1 or when external files could
    // change outside `zig_src` (libraries, @embedFile, zyeval, linker scripts,
    // custom .o/.a/.c inputs, parallel fusion, web/wasi multi-artifact builds).
    const no_cache = if (cli_env) |ev| std.mem.eql(u8, ev.get("ZY_NO_CACHE") orelse "0", "1") else false;
    const has_ext_link = blk: {
        for (result.link_flags) |fl| {
            if (std.mem.endsWith(u8, fl, ".o") or std.mem.endsWith(u8, fl, ".a") or
                std.mem.endsWith(u8, fl, ".c") or std.mem.endsWith(u8, fl, ".s") or std.mem.endsWith(u8, fl, ".S")) break :blk true;
        }
        if (config) |cfg| for (cfg.link.items) |fl| {
            if (std.mem.endsWith(u8, fl, ".o") or std.mem.endsWith(u8, fl, ".a") or
                std.mem.endsWith(u8, fl, ".c") or std.mem.endsWith(u8, fl, ".s") or std.mem.endsWith(u8, fl, ".S")) break :blk true;
        };
        break :blk false;
    };
    const has_dyn_embed = blk: {
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, result.zig_src, pos, "@embedFile(")) |at| {
            const rest = result.zig_src[at + "@embedFile(".len ..];
            if (!std.mem.startsWith(u8, rest, "\"zy_unicode_names.txt\")") and
                !std.mem.startsWith(u8, rest, "\"DejaVuSans.ttf\")"))
            {
                break :blk true;
            }
            pos = at + "@embedFile(".len;
        }
        break :blk false;
    };
    const can_bin_cache = !no_cache and cache_root != null and !lib_build and !pyext_build and
        !par and children.len == 0 and target != .web and target != .wasi and
        (config == null or config.?.linker_script == null) and !has_ext_link and
        !has_dyn_embed and
        std.mem.indexOf(u8, result.zig_src, "@import(\"zyeval/") == null;
    const bin_key_opt: ?[64]u8 = if (can_bin_cache) zcache.binKey(result.zig_src, build_argv, thin_enabled) else null;
    const bin_cache_hit = if (bin_key_opt) |*k| zcache.binLookup(arena, io, cache_root.?, k, exe_path) else false;
    // ReleaseFast on this machine: LLVM's optimization in parallel (`buildThin`),
    // else Zig's own build, in one thread.
    const thin_ok = bin_cache_hit or (!lib_build and !keep_debug and target == .native and @import("builtin").os.tag == .linux and
        std.mem.eql(u8, opt_flag, "-OReleaseFast") and (config == null or config.?.linker_script == null) and
        thin_enabled and
        buildThin(arena, io, gen_path, exe_path, if (config) |cfg| cfg.link.items else &.{}, result.link_flags));
    var build_proc = if (thin_ok) std.process.RunResult{ .term = .{ .exited = 0 }, .stdout = try gpa.alloc(u8, 0), .stderr = try gpa.alloc(u8, 0) } else std.process.run(gpa, io, .{ .argv = build_argv }) catch |e| {
        try err.print("error: failed to invoke zig: {s}\n", .{@errorName(e)});
        try err.flush();
        std.process.exit(1);
    };
    // Zig's own Debug backend does not emit module-level assembly (the fiber
    // switch of threads and asyncio where it is not a naked function, off
    // x86-64 System V): such a program is built with LLVM.
    // Its x86 assembler also takes only part of the AT&T syntax that inline
    // assembly (`zython.lowlevel.asm`) may use.
    const asm_retry = std.mem.indexOf(u8, build_proc.stderr, "invalid memory operand") != null or
        std.mem.indexOf(u8, build_proc.stderr, "no matching constraint") != null or
        std.mem.indexOf(u8, build_proc.stderr, "invalid operand") != null or
        std.mem.indexOf(u8, build_proc.stderr, "invalid mnemonic") != null or
        std.mem.indexOf(u8, build_proc.stderr, "unsupported mnemonic") != null;
    if (std.mem.eql(u8, opt_flag, "-ODebug") and (asm_retry or std.mem.indexOf(u8, build_proc.stderr, "undefined symbol: __zy_fiber_switch") != null)) {
        gpa.free(build_proc.stdout);
        gpa.free(build_proc.stderr);
        try argv_list.append(gpa, "-fllvm");
        build_proc = std.process.run(gpa, io, .{ .argv = argv_list.items }) catch |e| {
            try err.print("error: failed to invoke zig: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
    }
    defer gpa.free(build_proc.stdout);
    defer gpa.free(build_proc.stderr);
    const build_ok = switch (build_proc.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!build_ok) {
        if (verbose_zig) err.print("zig ended: {any}\n", .{build_proc.term}) catch {};
        reportZigError(err, build_proc.stderr, result.zig_src, main_file);
        try err.flush();
        std.process.exit(1);
    }
    if (!bin_cache_hit) {
        if (bin_key_opt) |*k| zcache.binStore(arena, io, cache_root.?, k, exe_path);
    }
    if (lib_build and !pyext_build) try finishLib(arena, gpa, io, argv_list.items, exe_path, lib_stem, out, err);
    if (!execute) try out.print("built: {s}\n", .{exe_path});

    // Un ejecutable fusionado para WebAssembly: también la versión con un
    // Worker por compartimento y memoria compartida (rt_fusion.zig,
    // `__zy_wasm_threads`; E16, docs/INVESTIGACION_BYPASS.md §9.4f). El
    // turno entre compartimentos lo pasa el propio módulo con atómicas, sin
    // promesas: 0,5 µs la ida y vuelta frente a 0,7–1 µs con JSPI. El
    // anfitrión la usa si puede (Node siempre; un navegador, con las
    // cabeceras de aislamiento de origen cruzado) y si no, la de JSPI.
    // `ZY_WASM_THREADS=0` no la genera.
    // También un programa con `threading` en WASI: cada hilo es un Worker
    // (rt_wasm_hilos.zig). En el navegador no: el hilo principal no puede
    // esperar a otro (`join`), así que allí siguen corriendo en el acto.
    const uses_threads = std.mem.indexOf(u8, result.zig_src, "const __zy_threads = true") != null;
    const wasm_threads = wasm_threads_on and ((fused_src != null and (target == .wasi or target == .web)) or (target == .wasi and uses_threads));
    if (!wasm_threads) {
        // Que no quede una versión con hilos de una compilación anterior.
        Dir.cwd().deleteFile(io, if (target == .web) "zy-out/web/app.threads.wasm" else "zy-out/program.threads.wasm") catch {};
    }
    if (wasm_threads) {
        const th_path = if (target == .web) "zy-out/web/app.threads.wasm" else "zy-out/program.threads.wasm";
        var th_argv = std.ArrayList([]const u8).empty;
        for (argv_list.items) |a| {
            if (std.mem.startsWith(u8, a, "-femit-bin=")) {
                try th_argv.append(arena, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{th_path}));
            } else if (std.mem.startsWith(u8, a, "-mcpu=")) {
                try th_argv.append(arena, "-mcpu=generic+simd128+bulk_memory+nontrapping_fptoint+sign_ext+atomics");
            } else try th_argv.append(arena, a);
        }
        // Un hilo de Zig (el turno hace de GIL: nunca corren dos a la vez),
        // pero la memoria, compartida e importada.
        for ([_][]const u8{ "-fsingle-threaded", "--shared-memory", "--import-memory", "--export-memory", "--initial-memory=134217728", "--max-memory=4294967296" }) |a| try th_argv.append(arena, a);
        const th_proc = std.process.run(gpa, io, .{ .argv = th_argv.items }) catch null;
        if (th_proc) |p| {
            defer gpa.free(p.stdout);
            defer gpa.free(p.stderr);
            const ok = switch (p.term) {
                .exited => |code| code == 0,
                else => false,
            };
            // Si no se pudo, queda la de JSPI, que es igual de correcta.
            if (!ok) Dir.cwd().deleteFile(io, th_path) catch {};
        }
    }

    if (target == .web) {
        // El runtime de JavaScript siempre al día; la página, solo si la app
        // no trae la suya (se deja la que haya).
        try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/web/zython.js", .data = web_host.runtime_js });
        // La página de la app: un `index.html` al lado del programa, si lo hay.
        const src_dir = if (std.mem.lastIndexOfScalar(u8, file, '/')) |k| file[0..k] else ".";
        const app_html = try std.fmt.allocPrint(arena, "{s}/index.html", .{src_dir});
        if (readFileAlloc(arena, io, app_html)) |page| {
            try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/web/index.html", .data = page });
        } else |_| if (Dir.cwd().statFile(io, "zy-out/web/index.html", .{})) |_| {} else |_| {
            try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/web/index.html", .data = web_host.index_html });
        }
        try out.writeAll("web: zy-out/web/ (index.html, zython.js, app.wasm)\n");
        if (execute) {
            try out.writeAll("serve it with: python3 -m http.server -d zy-out/web 8000\n");
        }
        return;
    }
    if (target == .wasi) {
        try Dir.cwd().writeFile(io, .{ .sub_path = "zy-out/run_wasi.mjs", .data = web_host.node_wasi_runner });
    }

    if (execute) {
        try out.flush();
        const run_argv: []const []const u8 = if (target == .wasi)
            &.{ "node", "--no-warnings", "zy-out/run_wasi.mjs", exe_path }
        else
            &.{ try std.fmt.allocPrint(arena, "./{s}", .{exe_path}) };
        // El programa hereda la terminal: su salida aparece según se produce
        // y `input()` lee del teclado, como al ejecutarlo a mano.
        try err.flush();
        var argv_run = std.ArrayList([]const u8).empty;
        try argv_run.appendSlice(arena, run_argv);
        try argv_run.appendSlice(arena, program_args);
        var child_env: ?std.process.Environ.Map = null;
        if (cli_env) |m| if (target != .wasi) {
            child_env = try m.clone(arena);
            try child_env.?.put("ZY_ARGV0", file);
        };
        var child = std.process.spawn(io, .{ .argv = argv_run.items, .environ_map = if (child_env) |*e| e else null }) catch |e| {
            try err.print("error: failed to run program: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
        const term = child.wait(io) catch |e| {
            try err.print("error: failed to run program: {s}\n", .{@errorName(e)});
            try err.flush();
            std.process.exit(1);
        };
        switch (term) {
            .exited => |code| if (code != 0) std.process.exit(code),
            else => std.process.exit(1),
        }
    }
}

// ====================== TESTS ======================

const testing = std.testing;

test "parseCommand" {
    try testing.expectEqual(Command.build, parseCommand("build"));
    try testing.expectEqual(Command.run, parseCommand("run"));
    try testing.expectEqual(Command.check, parseCommand("check"));
    try testing.expectEqual(Command.version, parseCommand("version"));
    try testing.expectEqual(Command.version, parseCommand("--version"));
    try testing.expectEqual(Command.help, parseCommand("help"));
    try testing.expectEqual(Command.unknown, parseCommand("frobnicate"));
}

test "compileSource produces zig for valid program" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    r = add(2, 3)
        \\    return
    ;
    var discard = Writer.Discarding.init(&.{});
    const result = try compileSource(a, null, "test.zy", src, null, &discard.writer);
    try testing.expect(std.mem.indexOf(u8, result.zig_src, "pub fn main") != null);
    try testing.expect(std.mem.indexOf(u8, result.zig_src, "add_int_int") != null);
}

test "compileSource promotes type-changing variable to dynamic (Fase 1)" {
    // Fase 1 (tipado dinámico): variables that are reassigned to an incompatible
    // type are promoted to `dynamic` (ZyAny) instead of being rejected.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "x = 5\nx = 3.14";
    var discard = Writer.Discarding.init(&.{});
    const result = try compileSource(a, null, "test.zy", src, null, &discard.writer);
    // The generated Zig should contain ZyAny (the dynamic type).
    try testing.expect(std.mem.indexOf(u8, result.zig_src, "ZyAny") != null);
}

test "compileSource uses build config hints" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const zy =
        \\types:
        \\    edad = u8
    ;
    var bp = buildzy.Parser.init(a, zy);
    const cfg = try bp.parse();

    const src = "edad = leer()";
    var discard = Writer.Discarding.init(&.{});
    _ = try compileSource(a, null, "test.zy", src, cfg, &discard.writer);
}

/// `lib<stem>`: the library's name from its source file.
fn libStem(file: []const u8) []const u8 {
    const base = if (std.mem.lastIndexOfAny(u8, file, "/\\")) |i| file[i + 1 ..] else file;
    return if (std.mem.lastIndexOfScalar(u8, base, '.')) |d| base[0..d] else base;
}

/// The size of a program's LLVM IR (text) up to which `buildThin` compiles it
/// directly in a single `-O3` pass with zero LTO overhead (inlining any
/// `@__zy_r(add|mul|min|max)_f32/f64` reductions directly in the IR) and links
/// natively via `lld`. Above this threshold it splits across CPU cores with
/// `-O1 -flto=thin` + parallel cached `-O3` ThinLTO link (never running `-O3`
/// twice).
const single_unit_max: u64 = 512 << 10;

/// Replace any `declare ... @__zy_r(add|mul|min|max)_f(32|64)(...)` lines in a
/// single-unit LLVM IR file with `alwaysinline` definitions so full `-O3` +
/// `reassoc` SIMD vectorization happens in ONE `clang -O3 -c` pass without
/// paying for a second whole-module LTO pass.
fn inlineRaddIntoIr(arena: std.mem.Allocator, io: Io, path: []const u8) bool {
    const text = Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch return false;
    if (std.mem.indexOf(u8, text, "@__zy_radd_f") == null and
        std.mem.indexOf(u8, text, "@__zy_rmul_f") == null and
        std.mem.indexOf(u8, text, "@__zy_rmin_f") == null and
        std.mem.indexOf(u8, text, "@__zy_rmax_f") == null)
    {
        return true;
    }
    const Def = struct { pat: []const u8, body: []const u8 };
    const defs = [_]Def{
        .{ .pat = "@__zy_radd_f32(", .body = "define dso_local float @__zy_radd_f32(float %a, float %b) #999999 {\n  %r = fadd reassoc float %a, %b\n  ret float %r\n}\n" },
        .{ .pat = "@__zy_radd_f64(", .body = "define dso_local double @__zy_radd_f64(double %a, double %b) #999999 {\n  %r = fadd reassoc double %a, %b\n  ret double %r\n}\n" },
        .{ .pat = "@__zy_rmul_f32(", .body = "define dso_local float @__zy_rmul_f32(float %a, float %b) #999999 {\n  %r = fmul reassoc float %a, %b\n  ret float %r\n}\n" },
        .{ .pat = "@__zy_rmul_f64(", .body = "define dso_local double @__zy_rmul_f64(double %a, double %b) #999999 {\n  %r = fmul reassoc double %a, %b\n  ret double %r\n}\n" },
        .{ .pat = "@__zy_rmin_f32(", .body = "define dso_local float @__zy_rmin_f32(float %a, float %b) #999999 {\n  %c = fcmp nnan nsz olt float %b, %a\n  %r = select nnan nsz i1 %c, float %b, float %a\n  ret float %r\n}\n" },
        .{ .pat = "@__zy_rmin_f64(", .body = "define dso_local double @__zy_rmin_f64(double %a, double %b) #999999 {\n  %c = fcmp nnan nsz olt double %b, %a\n  %r = select nnan nsz i1 %c, double %b, double %a\n  ret double %r\n}\n" },
        .{ .pat = "@__zy_rmax_f32(", .body = "define dso_local float @__zy_rmax_f32(float %a, float %b) #999999 {\n  %c = fcmp nnan nsz ogt float %b, %a\n  %r = select nnan nsz i1 %c, float %b, float %a\n  ret float %r\n}\n" },
        .{ .pat = "@__zy_rmax_f64(", .body = "define dso_local double @__zy_rmax_f64(double %a, double %b) #999999 {\n  %c = fcmp nnan nsz ogt double %b, %a\n  %r = select nnan nsz i1 %c, double %b, double %a\n  ret double %r\n}\n" },
    };
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(arena, text.len + 2048) catch return false;
    var used = [_]bool{false} ** defs.len;
    var any = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "declare ")) {
            var matched = false;
            for (defs, 0..) |d, idx| {
                if (std.mem.indexOf(u8, line, d.pat) != null) {
                    used[idx] = true;
                    any = true;
                    matched = true;
                    break;
                }
            }
            if (matched) continue;
        }
        out.appendSlice(arena, line) catch return false;
        out.append(arena, '\n') catch return false;
    }
    if (!any) return true;
    for (defs, 0..) |d, idx| {
        if (used[idx]) out.appendSlice(arena, d.body) catch return false;
    }
    out.appendSlice(arena, "attributes #999999 = { alwaysinline nounwind }\n") catch return false;
    Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items }) catch return false;
    return true;
}

/// After the shared library: the static one (same build without
/// `-dynamic`) and the C header with the exported functions.
/// A ReleaseFast program built with LLVM's optimization:
/// - Single-unit IR (< `single_unit_max`): inline `@simd` reduction helpers
///   directly into the IR, compile ONCE with `clang -O3 -c` (no double-O3
///   LTO), and link natively with `lld` (~20 ms link, 100% full `-O3` speed).
/// - Larger IR (>= `single_unit_max`): `llvm-split` across cores, parallel
///   `clang -O1 -flto=thin -c`, then parallel cached `lld` ThinLTO at `-O3`
///   (`-Wl,--lto-O3`), avoiding double `-O3` while preserving full cross-part
///   inlining and `@simd` vectorization.
fn buildThin(arena: std.mem.Allocator, io: Io, gen_path: []const u8, exe_path: []const u8, cfg_link: []const []const u8, link_flags: []const []const u8) bool {
    const dir = "zy-out/.thin";
    Dir.cwd().createDirPath(io, dir) catch return false;
    // (Textual IR, not bitcode: Zig's LLVM and the system's are different
    // versions, and a newer one reads some wide constants of an older one's
    // bitcode wrong (2^64-1 in an i200 came back as all ones: a u200
    // printed its low 64 bits). Text writes every constant out in decimal.)
    const bc = dir ++ "/zy.ll";
    const ok = struct {
        fn run(io_: Io, argv: []const []const u8) bool {
            var child = std.process.spawn(io_, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return false;
            const term = child.wait(io_) catch return false;
            return switch (term) {
                .exited => |c| c == 0,
                else => false,
            };
        }
    }.run;
    // 1. The IR, before LLVM optimizes it. Of a copy of the program that
    // takes `__zy_radd_f32/f64` (the sums of `@simd` reductions) as externs
    // (`__zy_thin`: runtime 18_math.zig), next to it so its imports resolve.
    var src_path = gen_path;
    {
        const marker = "const __zy_thin = false;";
        const text = Dir.cwd().readFileAlloc(io, gen_path, arena, .limited(1 << 30)) catch return false;
        if (std.mem.indexOf(u8, text, marker)) |at| {
            const thin_path = std.fmt.allocPrint(arena, "{s}_thin.zig", .{gen_path[0 .. gen_path.len - ".zig".len]}) catch return false;
            const out = std.mem.concat(arena, u8, &.{ text[0..at], "const __zy_thin = true;", text[at + marker.len ..] }) catch return false;
            Dir.cwd().writeFile(io, .{ .sub_path = thin_path, .data = out }) catch return false;
            src_path = thin_path;
        }
    }
    var zargs = std.ArrayList([]const u8).empty;
    zargs.appendSlice(arena, &.{ zig_exe, "build-obj", src_path, "-OReleaseFast", "-fllvm", "-fstrip", "-lc", "-fno-emit-bin", "--verbose-llvm-ir=" ++ bc }) catch return false;
    if (cache_root) |cr| for (zcache.zigArgs(arena, cr) catch return false) |a| zargs.append(arena, a) catch return false;
    // (Include paths and defines of the C a module imports.)
    for (link_flags) |f| if (std.mem.startsWith(u8, f, "-I") or std.mem.startsWith(u8, f, "-D")) zargs.append(arena, f) catch return false;
    if (!ok(io, zargs.items)) return false;
    // 2. Single-unit fast path (< single_unit_max): ONE `clang -O3 -c` pass
    // (no `-flto` double-O3!), then instant native `lld` link.
    const ir_bytes: u64 = if (Dir.cwd().statFile(io, bc, .{})) |st| st.size else |_| 0;
    if (ir_bytes > 0 and ir_bytes < single_unit_max) {
        if (!inlineRaddIntoIr(arena, io, bc)) return false;
        const obj0 = dir ++ "/p0.o";
        if (!ok(io, &.{ "clang", "-O3", "-Wno-override-module", "-ffunction-sections", "-c", "-x", "ir", bc, "-o", obj0 })) return false;
        var largs = std.ArrayList([]const u8).empty;
        largs.appendSlice(arena, &.{ "clang", "-fuse-ld=lld", "-Wl,--gc-sections", "-o", exe_path, obj0 }) catch return false;
        for (cfg_link) |f| largs.append(arena, f) catch return false;
        for (link_flags) |f| if (!std.mem.startsWith(u8, f, "-I") and !std.mem.startsWith(u8, f, "-D")) largs.append(arena, f) catch return false;
        largs.appendSlice(arena, &.{ "-lc", "-lm" }) catch return false;
        return ok(io, largs.items);
    }
    // 3. Multi-core ThinLTO path (>= single_unit_max): split across cores,
    // compile parts cheaply at `-O1 -flto=thin`, then run full `-O3` ThinLTO
    // ONCE in parallel inside `lld` with persistent caching.
    const n: usize = std.math.clamp(std.Thread.getCpuCount() catch 4, 2, 16);
    const nstr = std.fmt.allocPrint(arena, "{d}", .{n}) catch return false;
    if (!ok(io, &.{ "llvm-split", "-j", nstr, "-o", dir ++ "/p", bc })) return false;
    Dir.cwd().deleteFile(io, bc) catch {};
    const children = arena.alloc(?std.process.Child, n) catch return false;
    const objs = arena.alloc([]const u8, n) catch return false;
    var part_bytes: u64 = 0;
    for (0..n) |i| {
        const part = std.fmt.allocPrint(arena, dir ++ "/p{d}", .{i}) catch return false;
        if (Dir.cwd().statFile(io, part, .{})) |st| {
            part_bytes = @max(part_bytes, st.size);
        } else |_| {}
    }
    const jobs = thinJobs(arena, io, part_bytes, n);
    var all = true;
    var start: usize = 0;
    while (start < n) : (start += jobs) {
        const end = @min(n, start + jobs);
        for (start..end) |i| {
            const part = std.fmt.allocPrint(arena, dir ++ "/p{d}", .{i}) catch return false;
            objs[i] = std.fmt.allocPrint(arena, "{s}.o", .{part}) catch return false;
            children[i] = std.process.spawn(io, .{ .argv = &.{ "clang", "-O1", "-flto=thin", "-Wno-override-module", "-c", "-x", "ir", part, "-o", objs[i] }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch null;
            if (children[i] == null) all = false;
        }
        for (children[start..end]) |*c| if (c.*) |*ch| {
            const term = ch.wait(io) catch {
                all = false;
                continue;
            };
            if (term != .exited or term.exited != 0) all = false;
        };
    }
    if (!all) return false;
    // The operations of `@simd` reductions that LLVM may regroup: `fadd` /
    // `fmul reassoc` (nothing else of fast-math: NaN and infinities stay
    // IEEE's), and min / max that may assume no NaN (as an OpenMP
    // `reduction(min:)`); ThinLTO inlines them into the loops, which then
    // vectorize.
    const radd_ll = dir ++ "/radd.ll";
    const radd_o = dir ++ "/radd.o";
    Dir.cwd().writeFile(io, .{ .sub_path = radd_ll, .data =
        \\define float @__zy_radd_f32(float %a, float %b) #0 {
        \\  %r = fadd reassoc float %a, %b
        \\  ret float %r
        \\}
        \\define double @__zy_radd_f64(double %a, double %b) #0 {
        \\  %r = fadd reassoc double %a, %b
        \\  ret double %r
        \\}
        \\define float @__zy_rmul_f32(float %a, float %b) #0 {
        \\  %r = fmul reassoc float %a, %b
        \\  ret float %r
        \\}
        \\define double @__zy_rmul_f64(double %a, double %b) #0 {
        \\  %r = fmul reassoc double %a, %b
        \\  ret double %r
        \\}
        \\define float @__zy_rmin_f32(float %a, float %b) #0 {
        \\  %c = fcmp nnan nsz olt float %b, %a
        \\  %r = select nnan nsz i1 %c, float %b, float %a
        \\  ret float %r
        \\}
        \\define double @__zy_rmin_f64(double %a, double %b) #0 {
        \\  %c = fcmp nnan nsz olt double %b, %a
        \\  %r = select nnan nsz i1 %c, double %b, double %a
        \\  ret double %r
        \\}
        \\define float @__zy_rmax_f32(float %a, float %b) #0 {
        \\  %c = fcmp nnan nsz ogt float %b, %a
        \\  %r = select nnan nsz i1 %c, float %b, float %a
        \\  ret float %r
        \\}
        \\define double @__zy_rmax_f64(double %a, double %b) #0 {
        \\  %c = fcmp nnan nsz ogt double %b, %a
        \\  %r = select nnan nsz i1 %c, double %b, double %a
        \\  ret double %r
        \\}
        \\attributes #0 = { alwaysinline nounwind }
        \\
    }) catch return false;
    if (!ok(io, &.{ "clang", "-O1", "-flto=thin", "-Wno-override-module", "-c", "-x", "ir", radd_ll, "-o", radd_o })) return false;
    // 4. Linked with ThinLTO over the parts at `-O3`, in as many threads as
    // the memory takes (its cache bounded: 1 GB, a week).
    const tcache = if (cache_root) |cr| (std.fmt.allocPrint(arena, "{s}/thinlto", .{cr}) catch return false) else dir ++ "/cache";
    var largs = std.ArrayList([]const u8).empty;
    largs.appendSlice(arena, &.{ "clang", "-O3", "-flto=thin", "-fuse-ld=lld", "-Wl,--lto-O3", "-Wno-unused-command-line-argument" }) catch return false;
    var obj_bytes: u64 = 0;
    for (objs) |o| if (Dir.cwd().statFile(io, o, .{})) |st| {
        obj_bytes = @max(obj_bytes, st.size);
    } else |_| {};
    largs.append(arena, std.fmt.allocPrint(arena, "-Wl,--thinlto-jobs={d}", .{thinJobs(arena, io, obj_bytes, n)}) catch return false) catch return false;
    largs.append(arena, std.fmt.allocPrint(arena, "-Wl,--thinlto-cache-dir={s}", .{tcache}) catch return false) catch return false;
    largs.appendSlice(arena, &.{ "-Wl,--thinlto-cache-policy=cache_size_bytes=1g:prune_after=168h", "-Wl,--gc-sections", "-o", exe_path }) catch return false;
    largs.appendSlice(arena, objs) catch return false;
    largs.append(arena, radd_o) catch return false;
    for (cfg_link) |f| largs.append(arena, f) catch return false;
    for (link_flags) |f| if (!std.mem.startsWith(u8, f, "-I") and !std.mem.startsWith(u8, f, "-D")) largs.append(arena, f) catch return false;
    largs.appendSlice(arena, &.{ "-lc", "-lm" }) catch return false;
    return ok(io, largs.items);
}

/// How many parts of `bytes` (the largest) LLVM may optimize at once: as
/// many as `n`, while the memory free for them (what the system has
/// available, and what is left under this process's cgroup limit, a
/// `systemd-run -p MemoryMax=` scope) takes one each; an optimization of a
/// module takes some 40 times its size (measured on the solver: 26 MB parts,
/// about 1 GB each).
fn thinJobs(arena: std.mem.Allocator, io: Io, bytes: u64, n: usize) usize {
    const per = @max(bytes *| 40, 256 << 20);
    var budget: u64 = std.math.maxInt(u64);
    if (Dir.cwd().readFileAlloc(io, "/proc/meminfo", arena, .limited(1 << 16))) |mi| {
        var it = std.mem.splitScalar(u8, mi, '\n');
        while (it.next()) |line| if (std.mem.startsWith(u8, line, "MemAvailable:")) {
            var f = std.mem.tokenizeScalar(u8, line["MemAvailable:".len..], ' ');
            if (f.next()) |kb| if (std.fmt.parseInt(u64, kb, 10)) |v| {
                budget = v * 1024;
            } else |_| {};
        };
    } else |_| {}
    // (cgroup v2: `0::/path`; its `memory.max` less `memory.current`.)
    if (Dir.cwd().readFileAlloc(io, "/proc/self/cgroup", arena, .limited(1 << 16))) |cg| {
        var it = std.mem.splitScalar(u8, cg, '\n');
        while (it.next()) |line| if (std.mem.startsWith(u8, line, "0::")) {
            const path = std.mem.trim(u8, line[3..], " \r");
            const rd = struct {
                fn num(a: std.mem.Allocator, io_: Io, p: []const u8, file: []const u8) ?u64 {
                    const fp = std.fmt.allocPrint(a, "/sys/fs/cgroup{s}/{s}", .{ p, file }) catch return null;
                    const t = Dir.cwd().readFileAlloc(io_, fp, a, .limited(256)) catch return null;
                    return std.fmt.parseInt(u64, std.mem.trim(u8, t, " \n"), 10) catch null;
                }
            };
            if (rd.num(arena, io, path, "memory.max")) |mx| {
                const cur = rd.num(arena, io, path, "memory.current") orelse 0;
                budget = @min(budget, mx -| cur);
            }
        };
    } else |_| {}
    return std.math.clamp(@as(usize, @intCast(@min(budget / per, n))), 1, n);
}

fn finishLib(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, shared_argv: []const []const u8, shared_path: []const u8, stem: []const u8, out: *Writer, err: *Writer) !void {
    const a_path = try std.fmt.allocPrint(arena, "zy-out/lib{s}.a", .{stem});
    var argv = std.ArrayList([]const u8).empty;
    for (shared_argv) |x| {
        if (std.mem.eql(u8, x, "-dynamic")) continue;
        if (std.mem.startsWith(u8, x, "-femit-bin=")) {
            try argv.append(arena, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{a_path}));
            continue;
        }
        try argv.append(arena, x);
    }
    const r = std.process.run(gpa, io, .{ .argv = argv.items }) catch |e| {
        try err.print("error: failed to invoke zig: {s}\n", .{@errorName(e)});
        try err.flush();
        std.process.exit(1);
    };
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    const ok = switch (r.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        try err.print("error: building the static library failed:\n{s}\n", .{r.stderr});
        try err.flush();
        std.process.exit(1);
    }
    var h = std.ArrayList(u8).empty;
    var guard = std.ArrayList(u8).empty;
    for (stem) |ch| try guard.append(arena, if (std.ascii.isAlphanumeric(ch)) std.ascii.toUpper(ch) else '_');
    try h.print(arena, "/* {s}.h: generated by `zy build --lib` */\n#ifndef {s}_H\n#define {s}_H\n\n#include <stdint.h>\n#include <stdbool.h>\n\n#ifdef __cplusplus\nextern \"C\" {{\n#endif\n\n", .{ stem, guard.items, guard.items });
    try h.appendSlice(arena, codegen.lib_header.items);
    try h.appendSlice(arena, "\n#ifdef __cplusplus\n}\n#endif\n\n#endif\n");
    const h_path = try std.fmt.allocPrint(arena, "zy-out/{s}.h", .{stem});
    Dir.cwd().writeFile(io, .{ .sub_path = h_path, .data = h.items }) catch |e| {
        try err.print("error: cannot write {s}: {s}\n", .{ h_path, @errorName(e) });
        try err.flush();
        std.process.exit(1);
    };
    _ = shared_path;
    try out.print("built: {s}\nbuilt: {s}\n", .{ a_path, h_path });
}

/// `zy test [paths]`: every `test_*.py` / `*_test.py` under the paths (the
/// current folder by default). A file that uses `unittest` runs as it is; in
/// any other, each `test_*()` function runs and an exception fails it. Each
/// file is a `zy run` of its own; the exit status is 1 when anything failed.
fn runTests(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, paths_in: []const []const u8, out: *Writer, err: *Writer) !u8 {
    var files = std.ArrayList([]const u8).empty;
    const paths: []const []const u8 = if (paths_in.len == 0) &.{"."} else paths_in;
    for (paths) |p| {
        if (std.mem.endsWith(u8, p, ".py")) {
            try files.append(arena, p);
        } else try collectTestFiles(arena, io, p, &files, 0);
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    if (files.items.len == 0) {
        try out.writeAll("no test files (test_*.py, *_test.py) found\n");
        return 0;
    }
    var exe_buf: [4096]u8 = undefined;
    const n = std.process.executablePath(io, &exe_buf) catch 0;
    const self_exe = if (n > 0) exe_buf[0..n] else "zy";
    var failed_files: usize = 0;
    var passed: usize = 0;
    var failed: usize = 0;
    for (files.items) |f| {
        const src = readFileAlloc(arena, io, f) catch {
            try err.print("error: cannot read {s}\n", .{f});
            failed_files += 1;
            continue;
        };
        const slash = std.mem.lastIndexOfScalar(u8, f, '/');
        const dir = if (slash) |i| f[0..i] else ".";
        const base = if (slash) |i| f[i + 1 ..] else f;
        var run_name = base;
        var tmp: ?[]const u8 = null;
        if (std.mem.indexOf(u8, src, "unittest") == null) {
            // The test functions, run one by one.
            var names = std.ArrayList([]const u8).empty;
            var lines = std.mem.splitScalar(u8, src, '\n');
            while (lines.next()) |line| {
                if (!std.mem.startsWith(u8, line, "def test")) continue;
                const open = std.mem.indexOfScalar(u8, line, '(') orelse continue;
                const nm = std.mem.trim(u8, line[4..open], " ");
                if (!std.mem.startsWith(u8, line[open..], "()")) continue;
                try names.append(arena, nm);
            }
            if (names.items.len == 0) continue;
            var h = std.ArrayList(u8).empty;
            try h.appendSlice(arena, src);
            try h.appendSlice(arena, "\n\n_zt_passed = 0\n_zt_failed = 0\n");
            for (names.items) |nm| {
                try h.print(arena,
                    \\try:
                    \\    {s}()
                    \\    print("PASS {s}::{s}")
                    \\    _zt_passed += 1
                    \\except Exception as _zt_e:
                    \\    print("FAIL {s}::{s}:", type(_zt_e).__name__ + ":", _zt_e)
                    \\    _zt_failed += 1
                    \\
                , .{ nm, base, nm, base, nm });
            }
            try h.appendSlice(arena, "print(\"ZYTEST\", _zt_passed, _zt_failed)\nif _zt_failed:\n    raise SystemExit(1)\n");
            run_name = try std.fmt.allocPrint(arena, ".zytest_{s}", .{base});
            const tp = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, run_name });
            Dir.cwd().writeFile(io, .{ .sub_path = tp, .data = h.items }) catch {
                try err.print("error: cannot write {s}\n", .{tp});
                failed_files += 1;
                continue;
            };
            tmp = tp;
        }
        try out.print("== {s}\n", .{f});
        try out.flush();
        const r = std.process.run(gpa, io, .{ .argv = &.{ self_exe, "run", run_name }, .cwd = .{ .path = dir } }) catch |e| {
            try err.print("error: cannot run {s}: {s}\n", .{ f, @errorName(e) });
            failed_files += 1;
            continue;
        };
        defer gpa.free(r.stdout);
        defer gpa.free(r.stderr);
        if (tmp) |tp| Dir.cwd().deleteFile(io, tp) catch {};
        // The harness's own summary line is for counting, not for the reader.
        var it = std.mem.splitScalar(u8, r.stdout, '\n');
        var counted = false;
        while (it.next()) |line| {
            if (std.mem.startsWith(u8, line, "ZYTEST ")) {
                var parts = std.mem.splitScalar(u8, line[7..], ' ');
                passed += std.fmt.parseInt(usize, parts.next() orelse "0", 10) catch 0;
                failed += std.fmt.parseInt(usize, parts.next() orelse "0", 10) catch 0;
                counted = true;
                continue;
            }
            if (line.len > 0) try out.print("{s}\n", .{line});
        }
        try out.writeAll(r.stderr);
        const ok = switch (r.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok) failed_files += 1;
        // A unittest run: its own report (`Ran N tests`, `FAILED (failures=1,
        // errors=2)`).
        if (!counted) if (std.mem.indexOf(u8, r.stderr, "\nRan ")) |ri| {
            const rest = r.stderr[ri + 5 ..];
            const sp = std.mem.indexOfScalar(u8, rest, ' ') orelse 0;
            const total = std.fmt.parseInt(usize, rest[0..sp], 10) catch 0;
            var bad: usize = 0;
            for ([_][]const u8{ "failures=", "errors=" }) |key| if (std.mem.indexOf(u8, r.stderr, key)) |ki| {
                const num = r.stderr[ki + key.len ..];
                var e: usize = 0;
                while (e < num.len and std.ascii.isDigit(num[e])) e += 1;
                bad += std.fmt.parseInt(usize, num[0..e], 10) catch 0;
            };
            passed += total -| bad;
            failed += bad;
            counted = true;
        };
        if (!counted) {
            if (ok) passed += 1 else failed += 1;
        }
    }
    try out.print("\n{d} passed, {d} failed ({d} file{s})\n", .{ passed, failed, files.items.len, if (files.items.len == 1) "" else "s" });
    return if (failed_files > 0 or failed > 0) 1 else 0;
}

fn collectTestFiles(arena: std.mem.Allocator, io: Io, dir: []const u8, out: *std.ArrayList([]const u8), depth: usize) !void {
    if (depth > 16) return;
    var d = Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.name.len == 0 or e.name[0] == '.' or std.mem.eql(u8, e.name, "zy-out") or std.mem.eql(u8, e.name, "__pycache__")) continue;
        const full = if (std.mem.eql(u8, dir, ".")) try arena.dupe(u8, e.name) else try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, e.name });
        if (e.kind == .directory) {
            try collectTestFiles(arena, io, full, out, depth + 1);
        } else if (e.kind == .file and std.mem.endsWith(u8, e.name, ".py") and
            (std.mem.startsWith(u8, e.name, "test_") or std.mem.endsWith(u8, e.name, "_test.py")))
        {
            try out.append(arena, full);
        }
    }
}

/// `zy check --bce <file>`: report eliminated and remaining bounds checks per
/// line (goose `--bce-lines`), failing with exit 1 if any `@checkfree`
/// function retains an unproven bounds check.
fn runBce(arena: std.mem.Allocator, io: Io, explicit: ?[]const u8, out: *Writer, err: *Writer) !void {
    const config = loadConfig(arena, io, err) catch {
        try err.flush();
        std.process.exit(1);
    };
    const file = (try findSourceFile(arena, io, explicit)) orelse {
        try err.writeAll("error: no Zython source file found\n");
        try err.flush();
        std.process.exit(1);
    };
    const src = readFileAlloc(arena, io, file) catch {
        try err.print("error: cannot read source file '{s}'\n", .{file});
        try err.flush();
        std.process.exit(1);
    };
    var diag: ?SourceError = null;
    var timer = PhaseTimer.start(io);
    const an = analyzeSource(arena, io, file, src, config, err, &diag, &timer) catch {
        if (diag) |d| d.print(err);
        try err.flush();
        std.process.exit(1);
    };
    var cg_inst = codegen.Codegen.init(arena, an.store, an.mono);
    @import("../codegen/bce.zig").analyzeProgram(&cg_inst, an.prog);
    var elim: usize = 0;
    var kept: usize = 0;
    var violations: usize = 0;
    for (cg_inst.bce_report.items) |e| {
        if (std.mem.indexOf(u8, e.file, "/stdlib/") != null) continue;
        if (e.proven) {
            elim += 1;
            try out.print("eliminated {s}:{d}:{d} ({s}) {s}[...]\n", .{ e.file, e.line, e.col, e.fn_name, e.target });
        } else {
            kept += 1;
            if (e.check_free) violations += 1;
            try out.print("check      {s}:{d}:{d} ({s}) {s}[...]{s}\n", .{ e.file, e.line, e.col, e.fn_name, e.target, if (e.check_free) " [@checkfree violation]" else "" });
        }
    }
    try out.print("bce summary: {d} eliminated, {d} kept\n", .{ elim, kept });
    try out.flush();
    if (violations > 0) std.process.exit(1);
}

/// `zy check --json <file>`: structured JSON diagnostics with parser error
/// recovery (collecting all syntax errors in one pass).
fn runCheckJson(arena: std.mem.Allocator, io: Io, file: []const u8, out: *Writer) !void {
    const src = if (check_stdin) blk: {
        var buf: [8192]u8 = undefined;
        var r = Io.File.stdin().readerStreaming(io, &buf);
        break :blk r.interface.allocRemaining(arena, .limited(64 << 20)) catch "";
    } else readFileAlloc(arena, io, file) catch "";
    var lex = lexer.Lexer.init(arena, src);
    const toks = lex.tokenize() catch {
        try out.writeAll("{\"ok\":false,\"diagnostics\":[{\"file\":");
        try std.json.Stringify.value(file, .{}, out);
        try out.print(",\"line\":{d},\"col\":{d},\"severity\":\"error\",\"msg\":", .{ lex.err_line, lex.err_col });
        try std.json.Stringify.value(lex.err_msg orelse "lexical error", .{}, out);
        try out.writeAll("}]}\n");
        return;
    };
    var p = parser.Parser.init(arena, toks);
    p.recover = true;
    _ = p.parseProgram() catch {
        try out.writeAll("{\"ok\":false,\"diagnostics\":[");
        if (p.errors.items.len > 0) {
            for (p.errors.items, 0..) |e, i| {
                if (i > 0) try out.writeAll(",");
                try out.writeAll("{\"file\":");
                try std.json.Stringify.value(file, .{}, out);
                try out.print(",\"line\":{d},\"col\":{d},\"severity\":\"error\",\"msg\":", .{ e.line, e.col });
                try std.json.Stringify.value(e.msg, .{}, out);
                try out.writeAll("}");
            }
        } else {
            try out.writeAll("{\"file\":");
            try std.json.Stringify.value(file, .{}, out);
            try out.print(",\"line\":{d},\"col\":{d},\"severity\":\"error\",\"msg\":", .{ p.err_line, p.err_col });
            try std.json.Stringify.value(p.err_msg orelse "syntax error", .{}, out);
            try out.writeAll("}");
        }
        try out.writeAll("]}\n");
        return;
    };
    var sink_buf: [256]u8 = undefined;
    var sink = std.Io.Writer.Discarding.init(&sink_buf);
    var diag: ?SourceError = null;
    var timer = PhaseTimer.start(io);
    const config = loadConfig(arena, io, &sink.writer) catch null;
    const an = analyzeSource(arena, io, file, src, config, &sink.writer, &diag, &timer) catch |e| {
        const d = diag orelse SourceError{ .file = file, .msg = @errorName(e), .line = 1, .col = 0 };
        try out.writeAll("{\"ok\":false,\"diagnostics\":[{\"file\":");
        try std.json.Stringify.value(d.file, .{}, out);
        try out.print(",\"line\":{d},\"col\":{d},\"severity\":\"error\",\"msg\":", .{ d.line, d.col });
        try std.json.Stringify.value(d.msg, .{}, out);
        try out.writeAll("}]}\n");
        return;
    };
    if (try @import("symbols.zig").findStaticTypeError(arena, an.prog, an.mono)) |d| {
        try out.writeAll("{\"ok\":false,\"diagnostics\":[{\"file\":");
        try std.json.Stringify.value(d.file, .{}, out);
        try out.print(",\"line\":{d},\"col\":{d},\"severity\":\"error\",\"msg\":", .{ d.line, d.col });
        try std.json.Stringify.value(d.msg, .{}, out);
        try out.writeAll("}]}\n");
        return;
    }
    try out.writeAll("{\"ok\":true,\"diagnostics\":[]}\n");
}

/// `zy check --symbols`: `{"ok":false,"error":{...}}` with the first error,
/// or the program's symbols (symbols.zig). Always exit status 0: the JSON
/// says what happened.
fn runSymbols(arena: std.mem.Allocator, io: Io, file: []const u8, out: *Writer) !void {
    const src = if (check_stdin) blk: {
        var buf: [8192]u8 = undefined;
        var r = Io.File.stdin().readerStreaming(io, &buf);
        break :blk r.interface.allocRemaining(arena, .limited(64 << 20)) catch "";
    } else readFileAlloc(arena, io, file) catch "";
    // Recover multiple syntax errors for the LSP before running full analysis.
    {
        var lex = lexer.Lexer.init(arena, src);
        if (lex.tokenize()) |toks| {
            var p = parser.Parser.init(arena, toks);
            p.recover = true;
            _ = p.parseProgram() catch {
                if (p.errors.items.len > 1) {
                    const e0 = p.errors.items[0];
                    try out.writeAll("{\"ok\":false,\"error\":{\"file\":");
                    try std.json.Stringify.value(file, .{}, out);
                    try out.print(",\"line\":{d},\"col\":{d},\"msg\":", .{ e0.line, e0.col });
                    try std.json.Stringify.value(e0.msg, .{}, out);
                    try out.writeAll("},\"diagnostics\":[");
                    for (p.errors.items, 0..) |e, i| {
                        if (i > 0) try out.writeAll(",");
                        try out.writeAll("{\"file\":");
                        try std.json.Stringify.value(file, .{}, out);
                        try out.print(",\"line\":{d},\"col\":{d},\"msg\":", .{ e.line, e.col });
                        try std.json.Stringify.value(e.msg, .{}, out);
                        try out.writeAll("}");
                    }
                    try out.writeAll("]}\n");
                    return;
                }
            };
        } else |_| {}
    }
    var sink_buf: [256]u8 = undefined;
    var sink = std.Io.Writer.Discarding.init(&sink_buf);
    var diag: ?SourceError = null;
    var timer = PhaseTimer.start(io);
    const config = loadConfig(arena, io, &sink.writer) catch null;
    const an = analyzeSource(arena, io, file, src, config, &sink.writer, &diag, &timer) catch |e| {
        try out.writeAll("{\"ok\":false,\"error\":{\"file\":");
        const d = diag orelse SourceError{ .file = file, .msg = @errorName(e), .line = 1, .col = 0 };
        try std.json.Stringify.value(d.file, .{}, out);
        try out.print(",\"line\":{d},\"col\":{d},\"msg\":", .{ d.line, d.col });
        try std.json.Stringify.value(d.msg, .{}, out);
        try out.writeAll("}}\n");
        return;
    };
    if (try @import("symbols.zig").findStaticTypeError(arena, an.prog, an.mono)) |d| {
        try out.writeAll("{\"ok\":false,\"error\":{\"file\":");
        try std.json.Stringify.value(d.file, .{}, out);
        try out.print(",\"line\":{d},\"col\":{d},\"msg\":", .{ d.line, d.col });
        try std.json.Stringify.value(d.msg, .{}, out);
        try out.writeAll("}}\n");
        return;
    }
    try @import("symbols.zig").dump(arena, an.prog, an.mono, out);
}

/// `zy doc file.py`: the program's API as Markdown (symbols.zig).
fn runDoc(arena: std.mem.Allocator, io: Io, explicit: ?[]const u8, out: *Writer, err: *Writer) !void {
    const file = (try findSourceFile(arena, io, explicit)) orelse {
        try err.writeAll("error: no source file given\n");
        try err.flush();
        std.process.exit(1);
    };
    const src = readFileAlloc(arena, io, file) catch {
        try err.print("error: cannot read source file '{s}'\n", .{file});
        try err.flush();
        std.process.exit(1);
    };
    const config = loadConfig(arena, io, err) catch null;
    var diag: ?SourceError = null;
    var timer = PhaseTimer.start(io);
    const an = analyzeSource(arena, io, file, src, config, err, &diag, &timer) catch {
        if (diag) |d| d.print(err);
        try err.flush();
        std.process.exit(1);
    };
    try @import("symbols.zig").markdown(arena, an.prog, an.mono, libStem(file), out);
}
