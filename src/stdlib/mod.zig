// Built-in standard library modules (FASE G).
//
// `import math` has no `math.zy` on disk: the module linker recognizes the
// name here and rewrites `math.sqrt` to the flat symbol `__zy_math_sqrt`,
// which the type checker, the monomorphizer and the code generator know as a
// builtin. The implementations live in the runtime prelude
// (codegen/runtime.zig, "stdlib" section).
const std = @import("std");
const types = @import("../types.zig");
const arrays = @import("arrays.zig");

/// How an argument is passed to the generated Zig function.
pub const ArgKind = enum {
    /// Coerced to f64 (Python's numeric tower).
    float,
    /// Coerced to a native i64.
    int,
    /// Passed as a boxed ZyInt.
    zyint,
    /// Passed through unchanged (strings, containers, any value).
    value,
};

/// What the call produces, for type inference.
pub const RetKind = enum {
    float,
    int,
    bool,
    str,
    none,
    /// list[str]
    str_list,
    /// Same type as the first argument (copy, deepcopy).
    same_as_arg0,
    /// `list[tuple[int, int, int]]`: los tramos de `par(...)`.
    par_chunks,
    /// El tipo del segundo argumento, o None si no está
    /// (`asyncio.sleep(d, result)`).
    arg1_or_none,
    /// `os.walk(top)`: list[tuple[str, list[str], list[str]]].
    os_walk,
    /// Element type of the first argument (random.choice).
    elem_of_arg0,
    /// Una lista del elemento del primer argumento (`random.sample`).
    list_of_elem_arg0,
    /// An instance of a built-in object type (see `obj_type`).
    obj,
    /// `(pid, estado)`, lo que devuelven `os.wait()` y `os.waitpid()`.
    int_pair,
    /// `(mantisa, exponente)`, lo que devuelve `math.frexp()`.
    float_int_pair,
    /// `(fraccion, entero)`, lo que devuelve `math.modf()`.
    float_pair,
    /// `(raiz, extension)`, lo que devuelve `os.path.splitext()`.
    str_pair,
    /// Un valor dinámico (`ZyAny`): lo que produce `json.loads`.
    dynamic,
    /// `?str`: un texto que puede no estar, como el de `os.getenv`.
    opt_str,
    /// dict[str, str] (`os.environ`).
    str_dict,
    /// Un par de objetos de `obj_type` (`multiprocessing.Pipe()`).
    obj_pair,
    /// `bytes` (`bytes.fromhex`, `f.read()` en modo binario).
    bytes,
    /// `(reader, writer)`, lo que da `asyncio.open_connection`.
    aio_streams,
    /// `?int`: `Popen.poll()`, `Popen.returncode`.
    opt_int,
    /// `(bytes, bytes)`: `Popen.communicate()` sin `text=True`.
    bytes_pair,
    /// dict[int, dinámico] (`str.maketrans`).
    int_dyn_dict,
    /// dict[str, any value] (`sys.modules`).
    str_dyn_dict,
    /// Un entero de Python (`ZyInt`, sin tope): `int.from_bytes`.
    zyint_ret,
    /// `os.getenv(k)` da `?str`; con un `default` que es un texto, `str`.
    getenv_ret,
    /// `e.__cause__`: otra excepción capturada, o None.
    opt_excval,
    /// What the receiver holds (`task.result()`: the task's result type);
    /// the monomorphizer reads it from the receiver's type.
    recv_elem,
    /// `(bytes, int)`: an encoder's bytes and the characters it took.
    bytes_int_pair,
    /// `(str, int)`: a decoder's text and the bytes it took.
    str_int_pair,
};

/// El tipo que produce una llamada del stdlib. Es la única traducción de
/// `RetKind` a tipo: la usan el typechecker y el monomorfizador, y si cada uno
/// tuviera la suya, lo que uno sabe tipar el otro no (`t0 = time.time()` a
/// nivel de módulo no compilaba porque el typechecker no conocía `.float`).
pub fn retType(store: *types.TypeStore, ret: RetKind, obj_type: ?[]const u8, args: []const *types.Type) !*types.Type {
    return switch (ret) {
        .float => try store.mkFloat(64),
        .int => try store.mkInt(64, true),
        .bool => try store.mkBool(),
        .str => try store.mkString(),
        .none => try store.mkVoid(),
        .str_list => try store.mkList(try store.mkString()),
        .opt_str => try store.mkOptional(try store.mkString()),
        .str_dict => try store.mkDict(try store.mkString(), try store.mkString()),
        .same_as_arg0 => if (args.len > 0) args[0] else try store.mkUnknown(),
        .arg1_or_none => if (args.len > 1) args[1] else try store.mkVoid(),
        .par_chunks => blk: {
            const tri = try store.arena.alloc(*types.Type, 3);
            for (tri) |*t| t.* = try store.mkInt(64, true);
            break :blk try store.mkList(try store.mkTuple(tri));
        },
        .os_walk => blk: {
            const sl = try store.mkList(try store.mkString());
            // En el arena: el tipo vive más que esta función.
            const tri = try store.arena.alloc(*types.Type, 3);
            tri[0] = try store.mkString();
            tri[1] = sl;
            tri[2] = sl;
            break :blk try store.mkList(try store.mkTuple(tri));
        },
        .elem_of_arg0 => if (args.len > 0 and args[0].elem != null) args[0].elem.? else if (args.len > 0 and args[0].kind == .range) try store.mkInt(64, true) else if (args.len > 0 and args[0].kind == .string) try store.mkString() else try store.mkUnknown(),
        .list_of_elem_arg0 => try store.mkList(if (args.len > 0 and args[0].elem != null) args[0].elem.? else if (args.len > 0 and args[0].kind == .range) try store.mkInt(64, true) else if (args.len > 0 and args[0].kind == .string) try store.mkString() else try store.mkUnknown()),
        // Un objeto integrado (estado de hash, datetime) se tipa como instancia
        // de una clase cuyo nombre empieza por `__Zy`.
        .obj => try store.mkInstance(obj_type orelse "__ZyUnknown"),
        .int_pair => try mkPair(store, try store.mkInt(64, true), try store.mkInt(64, true)),
        .float_int_pair => try mkPair(store, try store.mkFloat(64), try store.mkInt(64, true)),
        .float_pair => try mkPair(store, try store.mkFloat(64), try store.mkFloat(64)),
        .str_pair => try mkPair(store, try store.mkString(), try store.mkString()),
        .obj_pair => try mkPair(store, try store.mkInstance(obj_type orelse "__ZyUnknown"), try store.mkInstance(obj_type orelse "__ZyUnknown")),
        .dynamic => try store.mkDynamic(),
        .bytes => try store.mkBytes(),
        .aio_streams => try mkPair(store, try store.mkInstance("__ZyAioReader"), try store.mkInstance("__ZyAioWriter")),
        .opt_int => try store.mkOptional(try store.mkInt(64, true)),
        .bytes_pair => try mkPair(store, try store.mkBytes(), try store.mkBytes()),
        .bytes_int_pair => try mkPair(store, try store.mkBytes(), try store.mkInt(64, true)),
        .str_int_pair => try mkPair(store, try store.mkString(), try store.mkInt(64, true)),
        .int_dyn_dict => try store.mkDict(try store.mkInt(64, true), try store.mkDynamic()),
        .str_dyn_dict => try store.mkDict(try store.mkString(), try store.mkDynamic()),
        .zyint_ret => try store.mkInt(64, true),
        .opt_excval => try store.mkOptional(try store.mkInstance("__ZyExcVal")),
        .recv_elem => try store.mkUnknown(),
        .getenv_ret => if (args.len >= 2 and args[1].kind == .string) try store.mkString() else try store.mkOptional(try store.mkString()),
    };
}

fn mkPair(store: *types.TypeStore, a: *types.Type, b: *types.Type) !*types.Type {
    const pair = try store.arena.alloc(*types.Type, 2);
    pair[0] = a;
    pair[1] = b;
    return store.mkTuple(pair);
}

/// A method of a built-in object type (`h.hexdigest()`).
pub const ObjMethod = struct {
    name: []const u8,
    symbol: []const u8,
    args: []const ArgKind = &.{},
    ret: RetKind,
    obj_type: ?[]const u8 = null,
    /// Las excepciones de Python que esta llamada puede lanzar. Cuando el
    /// programa tiene un `except` capaz de capturar alguna, el generador emite
    /// la variante `<symbol>_try`, que devuelve `__zy_RErr!T` y lanza de
    /// verdad; si no, la forma normal, que aborta con el traceback. Así una
    /// stdlib que puede fallar no cuesta nada en el programa que no la escucha.
    raises: []const []const u8 = &.{},
    /// The name of each parameter and the Zig expression of each default
    /// (empty: required), bound as `Member`'s (codegen/call/native_args.zig).
    arg_names: []const []const u8 = &.{},
    defaults: []const []const u8 = &.{},
    pos_only: usize = 0,
    kw_only: usize = 0,
    vararg: bool = false,
    /// A coroutine method (`q.get()`): called without `await`, it is a
    /// coroutine object, as in CPython.
    coro: bool = false,
};

/// A read-only attribute of a built-in object type (`d.year`).
pub const ObjAttr = struct {
    name: []const u8,
    symbol: []const u8,
    ret: RetKind,
    /// Con `ret = .obj`: el objeto integrado que da (`p.stdout`).
    obj_type: ?[]const u8 = null,
    /// What `obj.attr = v` calls (`t.daemon = True`), null for one that is
    /// read only.
    set_symbol: ?[]const u8 = null,
};

/// An opaque object the standard library hands back (a hash state, a
/// datetime). It is typed like an instance of a class whose name starts with
/// `__Zy`, and its methods live in the runtime prelude.
pub const ObjType = struct {
    name: []const u8,
    methods: []const ObjMethod,
    attrs: []const ObjAttr = &.{},
    /// El símbolo que libera este objeto al salir de un `with`. Un fichero, un
    /// socket y un pool son gestores de contexto en Python sin tener
    /// `__enter__`/`__exit__` de usuario: lo que hace el `with` con ellos es
    /// cerrarlos, y es esto.
    exit_symbol: ?[]const u8 = null,
    /// El símbolo que se ejecuta al **entrar** en un `with`. Un candado se
    /// toma al entrar y se suelta al salir, que es lo que `with lock:` hace en
    /// Python.
    enter_symbol: ?[]const u8 = null,
};

pub const Member = struct {
    /// Attribute name inside the module (`sqrt` in `math.sqrt`).
    name: []const u8,
    /// Flat symbol in the generated program.
    symbol: []const u8,
    /// Null for constants such as `math.pi`.
    args: ?[]const ArgKind = null,
    ret: RetKind,
    /// Zig expression for a constant member.
    value: ?[]const u8 = null,
    /// Un atributo que se calcula al leerlo (`sys.argv`): `symbol` es una
    /// función sin argumentos y `mod.nombre` se emite como `symbol()`.
    attr: bool = false,
    /// When `ret` is `.obj`, the built-in object type produced.
    obj_type: ?[]const u8 = null,
    /// Ver `ObjMethod.raises`.
    raises: []const []const u8 = &.{},
    /// The name of each parameter, as CPython's: a call is bound to them by
    /// CPython's rule (codegen/call/native_args.zig), positional arguments,
    /// then by name, then the defaults; anything else is a TypeError.
    arg_names: []const []const u8 = &.{},
    /// The Zig expression of each parameter's default; empty (or past the
    /// end) is a required parameter.
    defaults: []const []const u8 = &.{},
    /// How many of the first parameters are positional-only.
    pos_only: usize = 0,
    /// How many of the last parameters are keyword-only.
    kw_only: usize = 0,
    /// The last positional parameter is `*args` (`math.gcd(*integers)`): it
    /// takes the rest of the positional arguments, as a slice.
    vararg: bool = false,
    /// A coroutine function (`asyncio.sleep`): called without `await`, it is
    /// a coroutine object, as in CPython.
    coro: bool = false,
    /// The functions given to it are values it keeps and calls when the
    /// program runs (`atexit`'s runner), not names it calls itself.
    fn_values: bool = false,
};

pub const Module = struct {
    name: []const u8,
    members: []const Member,
    /// Un módulo abierto (`math`) tiene además miembros fuera de su tabla:
    /// los de la ruta de arrays, `<prefijo><nombre>`, cuyas reglas de tipos
    /// viven aparte (stdlib/arrays.zig) porque dependen de los argumentos.
    /// Dice si `nombre` es uno de ellos.
    open: ?*const fn (name: []const u8) bool = null,
};

fn f(name: []const u8, symbol: []const u8, args: []const ArgKind, ret: RetKind) Member {
    return .{ .name = name, .symbol = symbol, .args = args, .ret = ret };
}

fn o(name: []const u8, symbol: []const u8, args: []const ArgKind, obj: []const u8) Member {
    return .{ .name = name, .symbol = symbol, .args = args, .ret = .obj, .obj_type = obj };
}

/// Marca un miembro como capaz de lanzar un error de red. `requests` de
/// Python lanza `requests.exceptions.ConnectionError`, que hereda de
/// `OSError`; aquí se lanza `ConnectionError`, que también, de modo que un
/// `except OSError` o `except ConnectionError` se comporta igual.
fn r(m: Member) Member {
    var out = m;
    out.raises = &net_errs;
    return out;
}

fn c(name: []const u8, symbol: []const u8, ret: RetKind, value: []const u8) Member {
    return .{ .name = name, .symbol = symbol, .ret = ret, .value = value };
}

const one_float = [_]ArgKind{.float};
const two_float = [_]ArgKind{ .float, .float };
const one_int = [_]ArgKind{.int};
const three_int = [_]ArgKind{ .int, .int, .int };
const six_int = [_]ArgKind{ .int, .int, .int, .int, .int, .int };
const two_int = [_]ArgKind{ .int, .int };
const one_value = [_]ArgKind{.value};
const two_value = [_]ArgKind{ .value, .value };
const three_value = [_]ArgKind{ .value, .value, .value };
const four_value = [_]ArgKind{ .value, .value, .value, .value };
const five_value = [_]ArgKind{ .value, .value, .value, .value, .value };
const four_float = [_]ArgKind{ .float, .float, .float, .float };
const float_int = [_]ArgKind{ .float, .int };
const no_args = [_]ArgKind{};

/// Los errores de `math` (dominio: ValueError; rango: OverflowError).
const math_val_errs = [_][]const u8{"ValueError"};
const math_ovf_errs = [_][]const u8{ "OverflowError", "ArithmeticError" };
const math_both_errs = [_][]const u8{ "ValueError", "OverflowError", "ArithmeticError" };
const math_log_errs = [_][]const u8{ "ValueError", "ZeroDivisionError", "ArithmeticError" };

fn rm(m: Member, errs: []const []const u8) Member {
    var out = m;
    out.raises = errs;
    return out;
}

const math_members = [_]Member{
    c("pi", "__zy_math_pi", .float, "3.141592653589793"),
    c("e", "__zy_math_e", .float, "2.718281828459045"),
    c("tau", "__zy_math_tau", .float, "6.283185307179586"),
    c("inf", "__zy_math_inf", .float, "std.math.inf(f64)"),
    c("nan", "__zy_math_nan", .float, "std.math.nan(f64)"),
    rm(.{ .name = "sqrt", .symbol = "__zy_math_sqrt", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    .{ .name = "fabs", .symbol = "__zy_math_fabs", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    rm(.{ .name = "exp", .symbol = "__zy_math_exp", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_ovf_errs),
    .{
        .name = "log",
        .symbol = "__zy_math_log",
        .args = &two_float,
        .ret = .float,
        .arg_names = &.{ "x", "base" },
        // 0 no es una base válida en Python, así que sirve de "no la trajo".
        .defaults = &.{ "", "0.0" },
        .pos_only = 2,
        .raises = &math_log_errs,
    },
    rm(.{ .name = "log2", .symbol = "__zy_math_log2", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    rm(.{ .name = "log10", .symbol = "__zy_math_log10", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    .{ .name = "sin", .symbol = "__zy_math_sin", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "cos", .symbol = "__zy_math_cos", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "tan", .symbol = "__zy_math_tan", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    rm(.{ .name = "asin", .symbol = "__zy_math_asin", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    rm(.{ .name = "acos", .symbol = "__zy_math_acos", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    .{ .name = "atan", .symbol = "__zy_math_atan", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "atan2", .symbol = "__zy_math_atan2", .args = &two_float, .ret = .float, .arg_names = &.{ "y", "x" }, .pos_only = 2 },
    .{ .name = "hypot", .symbol = "__zy_math_hypot", .args = &one_float, .ret = .float, .arg_names = &.{"coordinates"}, .vararg = true },
    rm(.{ .name = "pow", .symbol = "__zy_math_pow", .args = &two_float, .ret = .float, .arg_names = &.{ "x", "y" }, .pos_only = 2 }, &math_both_errs),
    .{ .name = "degrees", .symbol = "__zy_math_degrees", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "radians", .symbol = "__zy_math_radians", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "floor", .symbol = "__zy_math_floor", .args = &one_value, .ret = .int, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "ceil", .symbol = "__zy_math_ceil", .args = &one_value, .ret = .int, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "trunc", .symbol = "__zy_math_trunc", .args = &one_value, .ret = .int, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "isnan", .symbol = "__zy_math_isnan", .args = &one_float, .ret = .bool, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "isinf", .symbol = "__zy_math_isinf", .args = &one_float, .ret = .bool, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "isfinite", .symbol = "__zy_math_isfinite", .args = &one_float, .ret = .bool, .arg_names = &.{"x"}, .pos_only = 1 },
    .{
        .name = "isclose",
        .symbol = "__zy_math_isclose",
        .args = &four_float,
        .ret = .bool,
        .arg_names = &.{ "a", "b", "rel_tol", "abs_tol" },
        .defaults = &.{ "", "", "1e-09", "0.0" },
        .kw_only = 2,
    },
    .{ .name = "gcd", .symbol = "__zy_math_gcd", .args = &one_value, .ret = .int, .arg_names = &.{"integers"}, .vararg = true },
    .{ .name = "lcm", .symbol = "__zy_math_lcm", .args = &one_value, .ret = .int, .arg_names = &.{"integers"}, .vararg = true },
    .{ .name = "factorial", .symbol = "__zy_math_factorial", .args = &one_int, .ret = .int, .arg_names = &.{"n"}, .pos_only = 1 },
    .{ .name = "fsum", .symbol = "__zy_math_fsum", .args = &one_value, .ret = .float, .arg_names = &.{"seq"}, .pos_only = 1 },
    .{ .name = "prod", .symbol = "__zy_math_prod", .args = &two_value, .ret = .dynamic, .arg_names = &.{ "iterable", "start" }, .defaults = &.{ "", "ZyInt.fromI64(1)" }, .pos_only = 1, .kw_only = 1 },
    .{ .name = "dist", .symbol = "__zy_math_dist", .args = &two_value, .ret = .float, .arg_names = &.{ "p", "q" }, .pos_only = 2 },
    // ── el resto del `math` de Python ──────────────────────────────
    rm(.{ .name = "sinh", .symbol = "__zy_math_sinh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_ovf_errs),
    rm(.{ .name = "cosh", .symbol = "__zy_math_cosh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_ovf_errs),
    .{ .name = "tanh", .symbol = "__zy_math_tanh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "asinh", .symbol = "__zy_math_asinh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    rm(.{ .name = "acosh", .symbol = "__zy_math_acosh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    rm(.{ .name = "atanh", .symbol = "__zy_math_atanh", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    .{ .name = "cbrt", .symbol = "__zy_math_cbrt", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    rm(.{ .name = "exp2", .symbol = "__zy_math_exp2", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_ovf_errs),
    rm(.{ .name = "expm1", .symbol = "__zy_math_expm1", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_ovf_errs),
    rm(.{ .name = "log1p", .symbol = "__zy_math_log1p", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_val_errs),
    .{ .name = "erf", .symbol = "__zy_math_erf", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "erfc", .symbol = "__zy_math_erfc", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    rm(.{ .name = "gamma", .symbol = "__zy_math_gamma", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_both_errs),
    rm(.{ .name = "lgamma", .symbol = "__zy_math_lgamma", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 }, &math_both_errs),
    .{ .name = "ulp", .symbol = "__zy_math_ulp", .args = &one_float, .ret = .float, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "copysign", .symbol = "__zy_math_copysign", .args = &two_float, .ret = .float, .arg_names = &.{ "x", "y" }, .pos_only = 2 },
    rm(.{ .name = "fmod", .symbol = "__zy_math_fmod", .args = &two_float, .ret = .float, .arg_names = &.{ "x", "y" }, .pos_only = 2 }, &math_val_errs),
    .{ .name = "remainder", .symbol = "__zy_math_remainder", .args = &two_float, .ret = .float, .arg_names = &.{ "x", "y" }, .pos_only = 2 },
    .{ .name = "nextafter", .symbol = "__zy_math_nextafter", .args = &.{ .float, .float, .value }, .ret = .float, .arg_names = &.{ "x", "y", "steps" }, .defaults = &.{ "", "", "null" }, .pos_only = 2, .kw_only = 1, .raises = &math_val_errs },
    rm(.{ .name = "ldexp", .symbol = "__zy_math_ldexp", .args = &float_int, .ret = .float, .arg_names = &.{ "x", "i" }, .pos_only = 2 }, &math_ovf_errs),
    .{ .name = "isqrt", .symbol = "__zy_math_isqrt", .args = &one_value, .ret = .int, .arg_names = &.{"n"}, .pos_only = 1 },
    .{ .name = "comb", .symbol = "__zy_math_comb", .args = &two_int, .ret = .int, .arg_names = &.{ "n", "k" }, .pos_only = 2 },
    .{ .name = "perm", .symbol = "__zy_math_perm", .args = &.{ .int, .value }, .ret = .int, .arg_names = &.{ "n", "k" }, .defaults = &.{ "", "null" }, .pos_only = 2 },
    .{ .name = "frexp", .symbol = "__zy_math_frexp", .args = &one_float, .ret = .float_int_pair, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "modf", .symbol = "__zy_math_modf", .args = &one_float, .ret = .float_pair, .arg_names = &.{"x"}, .pos_only = 1 },
    .{ .name = "sumprod", .symbol = "__zy_math_sumprod", .args = &two_value, .ret = .float, .arg_names = &.{ "p", "q" }, .pos_only = 2 },
};

const time_members = [_]Member{
    // A struct_time used as the tuple it is (mono `structTimeTuple`).
    .{ .name = "__zy_st_tuple", .symbol = "__zy_time___zy_st_tuple", .args = &one_value, .ret = .dynamic },
    f("time", "__zy_time_time", &no_args, .float),
    f("monotonic", "__zy_time_monotonic", &no_args, .float),
    f("perf_counter", "__zy_time_perf_counter", &no_args, .float),
    f("time_ns", "__zy_time_time_ns", &no_args, .int),
    f("monotonic_ns", "__zy_time_monotonic_ns", &no_args, .int),
    f("perf_counter_ns", "__zy_time_monotonic_ns", &no_args, .int),
    // The CPU time of the process and of the thread that asks.
    f("process_time", "__zy_time_process_time", &no_args, .float),
    f("process_time_ns", "__zy_time_process_time_ns", &no_args, .int),
    f("thread_time", "__zy_time_thread_time", &no_args, .float),
    f("thread_time_ns", "__zy_time_thread_time_ns", &no_args, .int),
    // Suelta el GIL mientras duerme, como Python (los demás hilos siguen).
    .{ .name = "sleep", .symbol = "__zy_time_sleep", .args = &one_float, .ret = .none, .arg_names = &.{"object"}, .pos_only = 1 },
    // La hora civil: `struct_time` y su formato.
    .{ .name = "localtime", .symbol = "__zy_time_localtime", .args = &one_value, .ret = .obj, .obj_type = "__ZyStructTime", .arg_names = &.{"seconds"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "gmtime", .symbol = "__zy_time_gmtime", .args = &one_value, .ret = .obj, .obj_type = "__ZyStructTime", .arg_names = &.{"seconds"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "mktime", .symbol = "__zy_time_mktime", .args = &one_value, .ret = .float, .arg_names = &.{"object"}, .pos_only = 1 },
    .{ .name = "strftime", .symbol = "__zy_time_strftime", .args = &two_value, .ret = .str, .arg_names = &.{ "format", "tuple" }, .defaults = &.{ "", "null" }, .pos_only = 2 },
    .{ .name = "asctime", .symbol = "__zy_time_asctime", .args = &one_value, .ret = .str, .arg_names = &.{"tuple"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "ctime", .symbol = "__zy_time_ctime", .args = &one_value, .ret = .str, .arg_names = &.{"seconds"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "timezone", .symbol = "__zy_time_timezone", .ret = .int, .attr = true },
    // Para `datetime.timestamp()`: los segundos de una hora civil local.
    f("_mktime6", "__zy_time__mktime6", &six_int, .float),
};

/// `os.stat(p)`: los campos `st_*`.
const stat_result_attrs = [_]ObjAttr{
    .{ .name = "st_mode", .symbol = "__zy_stat_mode", .ret = .int },
    .{ .name = "st_ino", .symbol = "__zy_stat_ino", .ret = .int },
    .{ .name = "st_dev", .symbol = "__zy_stat_dev", .ret = .int },
    .{ .name = "st_nlink", .symbol = "__zy_stat_nlink", .ret = .int },
    .{ .name = "st_uid", .symbol = "__zy_stat_uid", .ret = .int },
    .{ .name = "st_gid", .symbol = "__zy_stat_gid", .ret = .int },
    .{ .name = "st_size", .symbol = "__zy_stat_size", .ret = .int },
    .{ .name = "st_atime", .symbol = "__zy_stat_atime", .ret = .float },
    .{ .name = "st_mtime", .symbol = "__zy_stat_mtime", .ret = .float },
    .{ .name = "st_ctime", .symbol = "__zy_stat_ctime", .ret = .float },
    .{ .name = "st_atime_ns", .symbol = "__zy_stat_atime_ns", .ret = .int },
    .{ .name = "st_mtime_ns", .symbol = "__zy_stat_mtime_ns", .ret = .int },
    .{ .name = "st_ctime_ns", .symbol = "__zy_stat_ctime_ns", .ret = .int },
};

/// A built-in exception class used as a value (`cat = UserWarning`).
const excclass_attrs = [_]ObjAttr{
    .{ .name = "__name__", .symbol = "__zy_excclass_name", .ret = .str },
    .{ .name = "__qualname__", .symbol = "__zy_excclass_name", .ret = .str },
    .{ .name = "__module__", .symbol = "__zy_excclass_module", .ret = .str },
};

const struct_time_attrs = [_]ObjAttr{
    .{ .name = "tm_year", .symbol = "__zy_st_year", .ret = .int },
    .{ .name = "tm_mon", .symbol = "__zy_st_mon", .ret = .int },
    .{ .name = "tm_mday", .symbol = "__zy_st_mday", .ret = .int },
    .{ .name = "tm_hour", .symbol = "__zy_st_hour", .ret = .int },
    .{ .name = "tm_min", .symbol = "__zy_st_min", .ret = .int },
    .{ .name = "tm_sec", .symbol = "__zy_st_sec", .ret = .int },
    .{ .name = "tm_wday", .symbol = "__zy_st_wday", .ret = .int },
    .{ .name = "tm_yday", .symbol = "__zy_st_yday", .ret = .int },
    .{ .name = "tm_isdst", .symbol = "__zy_st_isdst", .ret = .int },
    .{ .name = "tm_gmtoff", .symbol = "__zy_st_gmtoff", .ret = .int },
};

const atexit_members = [_]Member{
    // The function the program runs when it ends (`stdlib/_ext/atexit.py`).
    .{ .name = "_zy_set_runner", .symbol = "__zy_atexit__zy_set_runner", .args = &one_value, .ret = .none, .arg_names = &.{"f"}, .fn_values = true },
};

const random_members = [_]Member{
    .{ .name = "seed", .symbol = "__zy_random_seed", .args = &.{ .value, .int }, .ret = .none, .raises = &.{"TypeError"}, .arg_names = &.{ "a", "version" }, .defaults = &.{ "null", "2" } },
    f("random", "__zy_random_random", &no_args, .float),
    .{ .name = "uniform", .symbol = "__zy_random_uniform", .args = &two_float, .ret = .float, .arg_names = &.{ "a", "b" } },
    .{ .name = "randint", .symbol = "__zy_random_randint", .args = &two_int, .ret = .int, .arg_names = &.{ "a", "b" }, .raises = &.{"ValueError"} },
    .{
        .name = "randrange",
        .symbol = "__zy_random_randrange",
        .args = &three_int,
        .ret = .int,
        .arg_names = &.{ "start", "stop", "step" },
        .raises = &.{ "ValueError", "TypeError" },
        // Sin `stop`, el único argumento es el tope (`randrange(10)`).
        .defaults = &.{ "", "std.math.minInt(i64)", "1" },
    },
    .{ .name = "choice", .symbol = "__zy_random_choice", .args = &one_value, .ret = .elem_of_arg0, .arg_names = &.{"seq"}, .raises = &.{"IndexError"} },
    .{ .name = "shuffle", .symbol = "__zy_random_shuffle", .args = &one_value, .ret = .none, .arg_names = &.{"x"} },
    .{ .name = "sample", .symbol = "__zy_random_sample", .args = &.{ .value, .int, .value }, .ret = .list_of_elem_arg0, .arg_names = &.{ "population", "k", "counts" }, .defaults = &.{ "", "", "null" }, .kw_only = 1, .raises = &.{"ValueError"} },
    .{ .name = "choices", .symbol = "__zy_random_choices", .args = &.{ .value, .value, .value, .int }, .ret = .list_of_elem_arg0, .arg_names = &.{ "population", "weights", "cum_weights", "k" }, .defaults = &.{ "", "null", "null", "1" }, .kw_only = 2 },
    .{ .name = "gauss", .symbol = "__zy_random_gauss", .args = &two_float, .ret = .float, .arg_names = &.{ "mu", "sigma" }, .defaults = &.{ "0.0", "1.0" } },
    .{ .name = "normalvariate", .symbol = "__zy_random_normalvariate", .args = &two_float, .ret = .float, .arg_names = &.{ "mu", "sigma" }, .defaults = &.{ "0.0", "1.0" } },
    .{ .name = "lognormvariate", .symbol = "__zy_random_lognormvariate", .args = &two_float, .ret = .float, .arg_names = &.{ "mu", "sigma" } },
    .{ .name = "expovariate", .symbol = "__zy_random_expovariate", .args = &one_float, .ret = .float, .arg_names = &.{"lambd"}, .defaults = &.{"1.0"} },
    .{ .name = "triangular", .symbol = "__zy_random_triangular", .args = &.{ .float, .float, .value }, .ret = .float, .arg_names = &.{ "low", "high", "mode" }, .defaults = &.{ "0.0", "1.0", "null" } },
    .{ .name = "getrandbits", .symbol = "__zy_random_getrandbits", .args = &one_int, .ret = .int, .arg_names = &.{"k"}, .pos_only = 1 },
    .{ .name = "getstate", .symbol = "__zy_random_getstate", .args = &no_args, .ret = .dynamic },
    // `random.Random` objects: a generator of their own, by number, and
    // the module's functions turned to it while a method runs.
    f("_zy_gen_new", "__zy_random_gen_new", &no_args, .int),
    .{ .name = "_zy_gen_swap", .symbol = "__zy_random_gen_swap", .args = &one_int, .ret = .int, .arg_names = &.{"h"} },
    .{ .name = "setstate", .symbol = "__zy_random_setstate", .args = &one_value, .ret = .none, .raises = &.{ "TypeError", "ValueError" }, .arg_names = &.{"state"} },
};

const sys_members = [_]Member{
    // A name bound nowhere, read: Python's NameError when it runs (mono
    // writes the read as this call).
    .{ .name = "__zy_undefined", .symbol = "__zy_sys___zy_undefined", .args = &one_value, .ret = .dynamic, .raises = &.{"NameError"} },
    // An operation on a value of a type that does not support it: Python's
    // TypeError when it runs.
    .{ .name = "__zy_type_error", .symbol = "__zy_sys___zy_type_error", .args = &one_value, .ret = .dynamic, .raises = &.{"TypeError"} },
    .{ .name = "__zy_value_error", .symbol = "__zy_sys___zy_value_error", .args = &one_value, .ret = .dynamic, .raises = &.{"ValueError"} },
    .{ .name = "__zy_index_error", .symbol = "__zy_sys___zy_index_error", .args = &one_value, .ret = .dynamic, .raises = &.{"IndexError"} },
    // The same, after the value it is about is computed (`for x in f()`
    // with `f()` an int: `f()` runs, then the TypeError).
    .{ .name = "__zy_type_error_after", .symbol = "__zy_sys___zy_type_error_after", .args = &two_value, .ret = .dynamic, .raises = &.{"TypeError"} },
    .{ .name = "__zy_attr_error", .symbol = "__zy_sys___zy_attr_error", .args = &one_value, .ret = .dynamic, .raises = &.{"AttributeError"} },
    // `obj.m(...)` with `m` no method nor field of its class: the attribute
    // the object holds when it runs (`setattr(obj, name, f)`), else the
    // AttributeError.
    .{ .name = "__zy_attr_get", .symbol = "__zy_sys___zy_attr_get", .args = &two_value, .ret = .dynamic, .raises = &.{"AttributeError"} },
    // `cls.__subclasses__()`: the classes built on it, when it runs
    // (`__zy_class_subclasses`).
    .{ .name = "__zy_subclasses", .symbol = "__zy_sys___zy_subclasses", .args = &one_value, .ret = .dynamic },
    // `C[int]` of a generic class of the program as a value (desugar
    // `classGetitem`): its `GenericAlias`.
    .{ .name = "__zy_generic_alias", .symbol = "__zy_sys___zy_generic_alias", .args = &two_value, .ret = .dynamic },
    .{ .name = "__zy_typing_alias", .symbol = "__zy_sys___zy_typing_alias", .args = &three_value, .ret = .dynamic },
    .{ .name = "__zy_set_main_module", .symbol = "__zy_sys___zy_set_main_module", .args = &one_value, .ret = .none },
    // `mod.x` a module has not: what the program stored there (by its key,
    // `__zy_undefined_set`), else the AttributeError.
    .{ .name = "__zy_attr_missing", .symbol = "__zy_sys___zy_attr_missing", .args = &two_value, .ret = .dynamic, .raises = &.{"AttributeError"} },
    // A function of a class as a value: its qualified name, and 0 a
    // function, 1 a @staticmethod, 2 a @classmethod (rt_dynmeth.zig).
    .{ .name = "__zy_method_value", .symbol = "__zy_sys___zy_method_value", .args = &five_value, .ret = .dynamic },
    // `Point.x` of a named tuple: the field's descriptor, by its class and
    // field (`Point.x`) and its index (rt_dynmeth.zig `__ZyTupleGetter`).
    .{ .name = "__zy_tuplegetter", .symbol = "__zy_sys___zy_tuplegetter", .args = &two_value, .ret = .dynamic },
    // `staticmethod(f)` / `classmethod(f)` called as functions: 1 or 2.
    .{ .name = "__zy_descr_wrap", .symbol = "__zy_sys___zy_descr_wrap", .args = &two_value, .ret = .dynamic },
    // `property(fget, fset, fdel, doc)` called as a function (desugar
    // `propertyCalls`): the descriptor (rt_rtclass.zig `__ZyProperty`).
    .{ .name = "__zy_property", .symbol = "__zy_sys___zy_property", .args = &four_value, .ret = .dynamic },
    // `__import__(name)` of a name known only when it runs: the program's
    // modules are linked when it is built, so no other one can be found.
    // `builtins` among them: the module as a value (rt_dynmeth.zig
    // `__ZyBuiltinsModule`).
    .{ .name = "__zy_builtins_module", .symbol = "__zy_sys___zy_builtins_module", .ret = .dynamic },
    c("__zy_builtins_name", "__zy_sys___zy_builtins_name", .str, "\"builtins\""),
    c("__zy_builtins_package", "__zy_sys___zy_builtins_package", .str, "\"\""),
    c("__zy_builtins_doc", "__zy_sys___zy_builtins_doc", .str, "\"Built-in functions, types, exceptions, and other objects.\""),
    .{ .name = "__zy_builtins_none", .symbol = "__zy_sys___zy_builtins_none", .ret = .dynamic, .attr = true },
    .{ .name = "__zy_reload_module", .symbol = "__zy_sys___zy_reload_module", .args = &one_value, .ret = .none, .raises = &.{"Exception"} },
    // `f(*xs)` of a function of a fixed number of arguments (mono
    // `walkCallExpr`): `xs[i]`, where `len(xs)` is `n`.
    .{ .name = "__zy_star_item", .symbol = "__zy_sys___zy_star_item", .args = &three_value, .ret = .elem_of_arg0 },
    // `gc.collect()`: a collection now; how many objects with `__del__` it
    // found unreachable.
    .{ .name = "__zy_gc_collect", .symbol = "__zy_sys___zy_gc_collect", .args = &no_args, .ret = .int },
    // Audit events (`sys.audit("pickle.find_class", m, n)`): each hook
    // `sys.addaudithook` added is called with the event and its arguments.
    .{ .name = "audit", .symbol = "__zy_sys_audit", .args = &two_value, .ret = .none, .arg_names = &.{ "event", "args" }, .vararg = true, .pos_only = 2 },
    .{ .name = "addaudithook", .symbol = "__zy_sys_addaudithook", .args = &one_value, .ret = .none, .arg_names = &.{"hook"}, .fn_values = true },
    .{ .name = "exit", .symbol = "__zy_sys_exit", .args = &one_value, .ret = .none, .raises = &.{"SystemExit"}, .arg_names = &.{"status"}, .defaults = &.{"{}"}, .pos_only = 1 },
    .{ .name = "argv", .symbol = "__zy_sys_argv", .ret = .str_list, .attr = true },
    .{ .name = "modules", .symbol = "__zy_sys_modules", .ret = .str_dyn_dict, .attr = true },
    .{ .name = "stdout", .symbol = "__zy_sys_stdout", .ret = .obj, .obj_type = "__ZyFile", .attr = true },
    .{ .name = "stderr", .symbol = "__zy_sys_stderr", .ret = .obj, .obj_type = "__ZyFile", .attr = true },
    .{ .name = "stdin", .symbol = "__zy_sys_stdin", .ret = .obj, .obj_type = "__ZyFile", .attr = true },
    .{ .name = "executable", .symbol = "__zy_sys_executable", .ret = .str, .attr = true },
    // Los nombres de Python: "linux", "darwin", "win32".
    c("platform", "__zy_sys_platform", .str, "switch (@import(\"builtin\").os.tag) { .macos => \"darwin\", .windows => \"win32\", .wasi => \"wasi\", .freestanding, .emscripten => \"emscripten\", else => @tagName(@import(\"builtin\").os.tag) }"),
    c("byteorder", "__zy_sys_byteorder", .str, "if (@import(\"builtin\").cpu.arch.endian() == .little) \"little\" else \"big\""),
    c("version", "__zy_sys_version", .str, "\"3.14.7 (Zython 0.1.0)\""),
    // `sys.version_info` lo escribe desugar como la tupla (o sus campos).
    .{ .name = "version_info", .symbol = "__zy_sys_version_info", .ret = .none, .attr = true },
    .{ .name = "path", .symbol = "__zy_sys_path", .ret = .str_list, .attr = true },
    .{ .name = "setrecursionlimit", .symbol = "__zy_sys_setrecursionlimit", .args = &one_value, .ret = .none, .arg_names = &.{"limit"}, .pos_only = 1 },
    f("getrecursionlimit", "__zy_sys_getrecursionlimit", &no_args, .int),
    // The exception being handled (`except` running), or None.
    f("exception", "__zy_sys_exception", &no_args, .dynamic),
    f("exc_info", "__zy_sys_exc_info", &no_args, .dynamic),
    // 2**63 - 1 no cabe en el entero rápido (63 bits): se calcula al leerlo.
    .{ .name = "maxsize", .symbol = "__zy_sys_maxsize", .ret = .int, .attr = true },
};

const os_members = [_]Member{
    f("getcwd", "__zy_os_getcwd", &no_args, .str),
    // The five fields of `uname(2)`; `os.uname()` (stdlib/_ext/os.py) makes
    // the result object from them.
    .{ .name = "_uname", .symbol = "__zy_os__uname", .ret = .str_list, .raises = &os_errs },
    .{ .name = "getenv", .symbol = "__zy_os_getenv", .args = &.{ .value, .value }, .ret = .getenv_ret, .arg_names = &.{ "key", "default" }, .defaults = &.{ "", "null" } },
    .{ .name = "environ", .symbol = "__zy_os_environ", .ret = .str_dict, .attr = true },
    .{ .name = "listdir", .symbol = "__zy_os_listdir", .args = &one_value, .ret = .str_list, .arg_names = &.{"path"}, .defaults = &.{"\".\""} },
    .{ .name = "_zy_statvfs", .symbol = "__zy_os__zy_statvfs", .args = &one_value, .ret = .dynamic, .raises = &os_errs, .arg_names = &.{"path"} },
    .{ .name = "mkdir", .symbol = "__zy_os_mkdir", .args = &.{ .value, .int, .value }, .ret = .none, .raises = &os_errs, .arg_names = &.{ "path", "mode", "dir_fd" }, .defaults = &.{ "", "0o777", "null" }, .kw_only = 1 },
    .{ .name = "makedirs", .symbol = "__zy_os_makedirs", .args = &.{ .value, .int, .value }, .ret = .none, .raises = &os_errs, .arg_names = &.{ "name", "mode", "exist_ok" }, .defaults = &.{ "", "0o777", "false" } },
    .{ .name = "remove", .symbol = "__zy_os_remove", .args = &two_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "path", "dir_fd" }, .defaults = &.{ "", "null" }, .kw_only = 1 },
    .{ .name = "unlink", .symbol = "__zy_os_remove", .args = &two_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "path", "dir_fd" }, .defaults = &.{ "", "null" }, .kw_only = 1 },
    .{ .name = "rmdir", .symbol = "__zy_os_rmdir", .args = &two_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "path", "dir_fd" }, .defaults = &.{ "", "null" }, .kw_only = 1 },
    .{ .name = "rename", .symbol = "__zy_os_rename", .args = &four_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "src", "dst", "src_dir_fd", "dst_dir_fd" }, .defaults = &.{ "", "", "null", "null" }, .kw_only = 2 },
    .{ .name = "replace", .symbol = "__zy_os_rename", .args = &four_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "src", "dst", "src_dir_fd", "dst_dir_fd" }, .defaults = &.{ "", "", "null", "null" }, .kw_only = 2 },
    .{ .name = "chdir", .symbol = "__zy_os_chdir", .args = &one_value, .ret = .none, .raises = &os_errs, .arg_names = &.{"path"} },
    f("cpu_count", "__zy_os_cpu_count", &no_args, .int),
    .{ .name = "urandom", .symbol = "__zy_os_urandom", .args = &one_int, .ret = .bytes, .arg_names = &.{"size"}, .pos_only = 1 },
    c("name", "__zy_os_name", .str, "if (__zy_is_windows) \"nt\" else \"posix\""),
    c("linesep", "__zy_os_linesep", .str, "if (__zy_is_windows) \"\\r\\n\" else \"\\n\""),
    c("devnull", "__zy_os_devnull", .str, "if (__zy_is_windows) \"nul\" else \"/dev/null\""),
    .{ .name = "system", .symbol = "__zy_os_system", .args = &one_value, .ret = .int, .arg_names = &.{"command"} },
    // (`fork` is Python, stdlib/_ext/os.py: it runs the `register_at_fork`
    // hooks around `posix.fork`.)
    f("wait", "__zy_os_wait", &no_args, .int_pair),
    .{ .name = "waitpid", .symbol = "__zy_os_waitpid", .args = &two_int, .ret = .int_pair, .arg_names = &.{ "pid", "options" }, .pos_only = 2 },
    f("getpid", "__zy_os_getpid", &no_args, .int),
    .{ .name = "isatty", .symbol = "__zy_os_isatty", .args = &one_int, .ret = .bool, .arg_names = &.{"fd"}, .pos_only = 1 },
    f("_term_size", "__zy_os__term_size", &no_args, .int_pair),
    f("getppid", "__zy_os_getppid", &no_args, .int),
    .{ .name = "_exit", .symbol = "__zy_os__exit", .args = &one_int, .ret = .none, .arg_names = &.{"status"} },
    c("sep", "__zy_os_sep", .str, "\"/\""),
    c("SEEK_SET", "__zy_os_SEEK_SET", .int, "ZyInt.fromI64(0)"),
    c("SEEK_CUR", "__zy_os_SEEK_CUR", .int, "ZyInt.fromI64(1)"),
    c("SEEK_END", "__zy_os_SEEK_END", .int, "ZyInt.fromI64(2)"),
    // Flags of `os.open` (the values of the host system).
    c("O_RDONLY", "__zy_os_O_RDONLY", .int, "ZyInt.fromI64(0)"),
    c("O_WRONLY", "__zy_os_O_WRONLY", .int, "ZyInt.fromI64(1)"),
    c("O_RDWR", "__zy_os_O_RDWR", .int, "ZyInt.fromI64(2)"),
    c("O_CREAT", "__zy_os_O_CREAT", .int, "ZyInt.fromI64(if (@import(\"builtin\").os.tag == .macos) 0x200 else 0o100)"),
    c("O_EXCL", "__zy_os_O_EXCL", .int, "ZyInt.fromI64(if (@import(\"builtin\").os.tag == .macos) 0x800 else 0o200)"),
    c("O_TRUNC", "__zy_os_O_TRUNC", .int, "ZyInt.fromI64(if (@import(\"builtin\").os.tag == .macos) 0x400 else 0o1000)"),
    c("O_APPEND", "__zy_os_O_APPEND", .int, "ZyInt.fromI64(if (@import(\"builtin\").os.tag == .macos) 0x8 else 0o2000)"),
    c("O_NONBLOCK", "__zy_os_O_NONBLOCK", .int, "ZyInt.fromI64(if (@import(\"builtin\").os.tag == .macos) 0x4 else 0o4000)"),
    c("O_BINARY", "__zy_os_O_BINARY", .int, "ZyInt.fromI64(0)"),
    c("curdir", "__zy_os_curdir", .str, "\".\""),
    c("pardir", "__zy_os_pardir", .str, "\"..\""),
    c("extsep", "__zy_os_extsep", .str, "\".\""),
    c("pathsep", "__zy_os_pathsep", .str, "if (__zy_is_windows) \";\" else \":\""),
    f("getuid", "__zy_os_getuid", &no_args, .int),
    f("geteuid", "__zy_os_geteuid", &no_args, .int),
    f("getgid", "__zy_os_getgid", &no_args, .int),
    f("getegid", "__zy_os_getegid", &no_args, .int),
    .{ .name = "strerror", .symbol = "__zy_os_strerror", .args = &one_int, .ret = .str, .arg_names = &.{"code"}, .pos_only = 1 },
    .{ .name = "stat", .symbol = "__zy_os_stat", .args = &three_value, .ret = .obj, .obj_type = "__ZyStatResult", .raises = &os_errs, .arg_names = &.{ "path", "dir_fd", "follow_symlinks" }, .defaults = &.{ "", "null", "true" }, .kw_only = 2 },
    .{ .name = "fstat", .symbol = "__zy_os_fstat", .args = &.{.value}, .ret = .obj, .obj_type = "__ZyStatResult", .raises = &os_errs, .arg_names = &.{"fd"} },
    .{ .name = "open", .symbol = "__zy_os_open", .args = &four_value, .ret = .int, .raises = &os_errs, .arg_names = &.{ "path", "flags", "mode", "dir_fd" }, .defaults = &.{ "", "", "0o777", "null" }, .kw_only = 1 },
    .{ .name = "close", .symbol = "__zy_os_close", .args = &.{.value}, .ret = .none, .raises = &os_errs, .arg_names = &.{"fd"} },
    .{ .name = "write", .symbol = "__zy_os_write", .args = &.{ .value, .value }, .ret = .int, .raises = &os_errs, .arg_names = &.{ "fd", "data" }, .pos_only = 2 },
    .{ .name = "read", .symbol = "__zy_os_read", .args = &.{ .value, .value }, .ret = .bytes, .raises = &os_errs, .arg_names = &.{ "fd", "length" }, .pos_only = 2 },
    .{ .name = "utime", .symbol = "__zy_os_utime", .args = &five_value, .ret = .none, .raises = &os_utime_errs, .arg_names = &.{ "path", "times", "ns", "dir_fd", "follow_symlinks" }, .defaults = &.{ "", "null", "null", "null", "true" }, .kw_only = 2 },
    .{ .name = "chmod", .symbol = "__zy_os_chmod", .args = &four_value, .ret = .none, .raises = &os_errs, .arg_names = &.{ "path", "mode", "dir_fd", "follow_symlinks" }, .defaults = &.{ "", "", "null", "true" }, .kw_only = 2 },
    .{ .name = "fdopen", .symbol = "__zy_os_fdopen_open", .args = &.{ .value, .value, .int, .value, .value, .value, .value, .value }, .ret = .obj, .obj_type = "__ZyFile", .raises = &.{ "ValueError", "OSError" }, .arg_names = &.{ "fd", "mode", "buffering", "encoding", "errors", "newline", "closefd", "opener" }, .defaults = &.{ "", "\"r\"", "-1", "null", "null", "null", "true", "null" } },
    .{ .name = "lstat", .symbol = "__zy_os_lstat", .args = &two_value, .ret = .obj, .obj_type = "__ZyStatResult", .raises = &os_errs, .arg_names = &.{ "path", "dir_fd" }, .defaults = &.{ "", "null" }, .kw_only = 1 },
    .{ .name = "readlink", .symbol = "__zy_os_readlink", .args = &two_value, .ret = .same_as_arg0, .raises = &os_errs, .arg_names = &.{ "path", "dir_fd" }, .defaults = &.{ "", "null" }, .kw_only = 1 },
};

const os_errs = [_][]const u8{ "FileNotFoundError", "FileExistsError", "PermissionError", "NotADirectoryError", "IsADirectoryError", "OSError", "NotImplementedError" };
const os_utime_errs = os_errs ++ [_][]const u8{ "ValueError", "TypeError" };


// `json` sobre las estructuras dinámicas: `loads` produce exactamente
// `ZyList(ZyAny)` / `ZyDict(ZyAny, ZyAny)` / escalares, que es para lo que
// existen.
// `threading` con un GIL de verdad (FASE I). `Thread` no está aquí: su
// objetivo es una función, no un valor, así que el monomorfizador y el
// generador lo resuelven como caso especial, igual que `Process`.
const threading_members = [_]Member{
    o("Thread", "__zy_threading_Thread", &no_args, "__ZyThread"),
    o("Lock", "__zy_threading_Lock", &no_args, "__ZyLock"),
    o("RLock", "__zy_threading_RLock", &no_args, "__ZyLock"),
    .{ .name = "Semaphore", .symbol = "__zy_threading_Semaphore", .args = &one_int, .ret = .obj, .obj_type = "__ZySemaphore", .raises = &.{"ValueError"}, .arg_names = &.{"value"}, .defaults = &.{"1"} },
    .{ .name = "BoundedSemaphore", .symbol = "__zy_threading_BoundedSemaphore", .args = &one_int, .ret = .obj, .obj_type = "__ZySemaphore", .raises = &.{"ValueError"}, .arg_names = &.{"value"}, .defaults = &.{"1"} },
    o("Event", "__zy_threading_Event", &no_args, "__ZyEvent"),
    .{ .name = "Barrier", .symbol = "__zy_threading_Barrier", .args = &one_int, .ret = .obj, .obj_type = "__ZyBarrier", .raises = &.{"ValueError"}, .arg_names = &.{"parties"} },
    f("active_count", "__zy_threading_active_count", &no_args, .int),
    f("get_ident", "__zy_threading_get_ident", &no_args, .int),
    o("current_thread", "__zy_threading_current_thread", &no_args, "__ZyThread"),
    o("main_thread", "__zy_threading_main_thread", &no_args, "__ZyThread"),
};

const queue_members = [_]Member{
    .{ .name = "Queue", .symbol = "__zy_queue_Queue", .args = &one_int, .ret = .obj, .obj_type = "__ZyQueue", .arg_names = &.{"maxsize"}, .defaults = &.{"0"} },
    o("SimpleQueue", "__zy_queue_SimpleQueue", &no_args, "__ZyQueue"),
};

const thread_methods = [_]ObjMethod{
    .{ .name = "start", .symbol = "__zy_thread_start", .ret = .none, .raises = &.{"RuntimeError"} },
    .{ .name = "join", .symbol = "__zy_thread_join_opt", .args = &one_value, .ret = .none, .raises = &.{"RuntimeError"}, .arg_names = &.{"timeout"}, .defaults = &.{"null"} },
    .{ .name = "is_alive", .symbol = "__zy_thread_is_alive", .ret = .bool },
    .{ .name = "getName", .symbol = "__zy_thread_name", .ret = .str },
    .{ .name = "isDaemon", .symbol = "__zy_thread_daemon", .ret = .bool },
};

const thread_attrs = [_]ObjAttr{
    .{ .name = "name", .symbol = "__zy_thread_name", .ret = .str, .set_symbol = "__zy_thread_set_name" },
    .{ .name = "daemon", .symbol = "__zy_thread_daemon", .ret = .bool, .set_symbol = "__zy_thread_set_daemon" },
    .{ .name = "ident", .symbol = "__zy_thread_ident", .ret = .opt_int },
    .{ .name = "native_id", .symbol = "__zy_thread_ident", .ret = .opt_int },
};

const lock_methods = [_]ObjMethod{
    .{ .name = "acquire", .symbol = "__zy_lock_acquire_opt", .args = &two_value, .ret = .bool, .arg_names = &.{ "blocking", "timeout" }, .defaults = &.{ "true", "-1" } },
    // What `Condition` uses (CPython's RLock has them too).
    .{ .name = "_is_owned", .symbol = "__zy_lock_is_owned", .ret = .bool },
    .{ .name = "_release_save", .symbol = "__zy_lock_release_save", .ret = .int },
    .{ .name = "_acquire_restore", .symbol = "__zy_lock_acquire_restore", .args = &one_value, .ret = .none, .arg_names = &.{"state"}, .pos_only = 1 },
    .{ .name = "release", .symbol = "__zy_lock_release", .ret = .none },
    .{ .name = "locked", .symbol = "__zy_lock_locked", .ret = .bool },
    .{ .name = "_at_fork_reinit", .symbol = "__zy_lock_at_fork_reinit", .ret = .none },
};

const sem_methods = [_]ObjMethod{
    .{ .name = "acquire", .symbol = "__zy_sem_acquire_opt", .args = &two_value, .ret = .bool, .raises = &.{"ValueError"}, .arg_names = &.{ "blocking", "timeout" }, .defaults = &.{ "true", "null" } },
    .{ .name = "release", .symbol = "__zy_sem_release_n", .args = &one_int, .ret = .none, .raises = &.{"ValueError"}, .arg_names = &.{"n"}, .defaults = &.{"1"} },
};

const event_methods = [_]ObjMethod{
    .{ .name = "set", .symbol = "__zy_event_set", .ret = .none },
    .{ .name = "clear", .symbol = "__zy_event_clear", .ret = .none },
    .{ .name = "is_set", .symbol = "__zy_event_is_set", .ret = .bool },
    .{ .name = "wait", .symbol = "__zy_event_wait", .args = &one_value, .ret = .bool, .arg_names = &.{"timeout"}, .defaults = &.{"null"} },
};

const barrier_methods = [_]ObjMethod{
    .{ .name = "wait", .symbol = "__zy_barrier_wait", .ret = .int },
};

const queue_methods = [_]ObjMethod{
    .{ .name = "put", .symbol = "__zy_queue_put", .args = &three_value, .ret = .none, .raises = &.{ "queue.Full", "ValueError" }, .arg_names = &.{ "item", "block", "timeout" }, .defaults = &.{ "", "true", "null" } },
    .{ .name = "put_nowait", .symbol = "__zy_queue_put_nowait", .args = &one_value, .ret = .none, .raises = &.{"queue.Full"}, .arg_names = &.{"item"} },
    .{
        .name = "get",
        .symbol = "__zy_queue_get",
        .args = &.{ .value, .value },
        .ret = .dynamic,
        .raises = &.{"queue.Empty"},
        .arg_names = &.{ "block", "timeout" },
        .defaults = &.{ "true", "null" },
    },
    .{ .name = "get_nowait", .symbol = "__zy_queue_get_nowait", .ret = .dynamic, .raises = &.{"queue.Empty"} },
    .{ .name = "qsize", .symbol = "__zy_queue_qsize", .ret = .int },
    .{ .name = "empty", .symbol = "__zy_queue_empty", .ret = .bool },
    .{ .name = "full", .symbol = "__zy_queue_full", .ret = .bool },
    .{ .name = "task_done", .symbol = "__zy_queue_task_done", .ret = .none, .raises = &.{"ValueError"} },
    .{ .name = "join", .symbol = "__zy_queue_join", .ret = .none },
};

const queue_attrs = [_]ObjAttr{
    .{ .name = "maxsize", .symbol = "__zy_queue_maxsize", .ret = .int },
};

/// `posix`: what `os` is made of in CPython; here, what stdlib/_ext/os.py
/// builds on.
const posix_members = [_]Member{
    f("fork", "__zy_os_fork", &no_args, .int),
};

const json_members = [_]Member{
    // (`json.loads`/`json.load` themselves are stdlib/_ext/json.py: these
    // natives are their fast path, with no hooks.)
    .{ .name = "_zy_loads", .symbol = "__zy_json_loads", .args = &one_value, .ret = .dynamic, .raises = &.{ "json.JSONDecodeError", "TypeError" }, .arg_names = &.{"s"} },
    .{ .name = "_zy_load", .symbol = "__zy_json_load", .args = &one_value, .ret = .dynamic, .raises = &.{"json.JSONDecodeError"}, .arg_names = &.{"fp"} },
    .{ .name = "_zy_dumps", .symbol = "__zy_json_dumps", .args = &.{ .value, .value, .value, .value, .value, .value }, .ret = .str, .raises = &.{ "TypeError", "ValueError" }, .arg_names = &.{ "obj", "indent", "separators", "sort_keys", "ensure_ascii", "allow_nan" }, .defaults = &.{ "", "null", "null", "false", "true", "true" }, .kw_only = 5 },
    // (`dump` is Python, stdlib/_ext/json.py: `fp` is any object with `write`.)
};

/// Lo que la biblioteca de gráficos necesita del runtime: escribir un PNG.
const zyimage_members = [_]Member{
    f("write_png", "__zy__zyimage_write_png", &[_]ArgKind{ .value, .int, .int, .value }, .none),
    o("canvas", "__zy__zyimage_canvas", &two_int, "__ZyCanvas"),
    f("default_font_bytes", "__zy__zyimage_default_font_bytes", &no_args, .bytes),
};

/// `_zywindow`: native windowing, input, clipboard, GPU surface & audio hooks (rt_window.zig).
const zywindow_members = [_]Member{
    f("has_display", "__zy__zywindow_has_display", &no_args, .bool),
    f("create", "__zy__zywindow_create", &[_]ArgKind{ .int, .int, .value, .int }, .int),
    f("close", "__zy__zywindow_close", &one_int, .none),
    f("backend", "__zy__zywindow_backend", &one_int, .str),
    f("surface_handles", "__zy__zywindow_surface_handles", &one_int, .int_pair),
    f("present", "__zy__zywindow_present", &[_]ArgKind{ .int, .int, .int, .value }, .none),
    f("read_rgba", "__zy__zywindow_read_rgba", &one_int, .bytes),
    f("set_title", "__zy__zywindow_set_title", &[_]ArgKind{ .int, .value }, .none),
    f("poll_count", "__zy__zywindow_poll_count", &one_int, .int),
    f("pop_event", "__zy__zywindow_pop_event", &one_int, .str),
    f("push_event", "__zy__zywindow_push_event", &[_]ArgKind{ .int, .value, .int, .int, .value }, .none),
    f("clipboard_get", "__zy__zywindow_clipboard_get", &no_args, .str),
    f("clipboard_set", "__zy__zywindow_clipboard_set", &one_value, .none),
    f("audio_open", "__zy__zywindow_audio_open", &[_]ArgKind{ .int, .int, .int, .int }, .int),
    f("audio_write", "__zy__zywindow_audio_write", &[_]ArgKind{ .int, .value }, .int),
    f("audio_read", "__zy__zywindow_audio_read", &two_int, .bytes),
    f("audio_close", "__zy__zywindow_audio_close", &one_int, .none),
};

/// `_zyunicode`: the Unicode database, for stdlib/unicodedata.py.
const zyunicode_members = [_]Member{
    f("category", "__zy__zyunicode_category", &[_]ArgKind{.int}, .str),
    f("bidirectional", "__zy__zyunicode_bidirectional", &[_]ArgKind{.int}, .str),
    f("east_asian_width", "__zy__zyunicode_east_asian_width", &[_]ArgKind{.int}, .str),
    f("combining", "__zy__zyunicode_combining", &[_]ArgKind{.int}, .int),
    f("mirrored", "__zy__zyunicode_mirrored", &[_]ArgKind{.int}, .int),
    f("decimal", "__zy__zyunicode_decimal", &[_]ArgKind{.int}, .int),
    f("digit", "__zy__zyunicode_digit", &[_]ArgKind{.int}, .int),
    f("numeric", "__zy__zyunicode_numeric", &[_]ArgKind{.int}, .float),
    f("name", "__zy__zyunicode_name", &[_]ArgKind{.int}, .str),
    f("lookup", "__zy__zyunicode_lookup", &[_]ArgKind{.value}, .int),
    f("decomposition", "__zy__zyunicode_decomposition", &[_]ArgKind{.int}, .str),
    f("compose", "__zy__zyunicode_compose", &[_]ArgKind{ .int, .int }, .int),
};

/// `_zyzlib`: deflate streams and checksums, for stdlib/zlib.py and gzip.py.
const zyzlib_raises = [_][]const u8{"ValueError"};
const zyzlib_members = [_]Member{
    .{ .name = "compress", .symbol = "__zy__zyzlib_compress", .args = &[_]ArgKind{ .value, .int, .int }, .ret = .bytes, .raises = &zyzlib_raises },
    .{ .name = "decompress", .symbol = "__zy__zyzlib_decompress", .args = &[_]ArgKind{ .value, .int }, .ret = .bytes, .raises = &zyzlib_raises },
    f("inflate_new", "__zy__zyzlib_inflate_new", &[_]ArgKind{.int}, .int),
    .{ .name = "inflate", .symbol = "__zy__zyzlib_inflate", .args = &[_]ArgKind{ .int, .value, .int }, .ret = .bytes, .raises = &zyzlib_raises },
    f("inflate_eof", "__zy__zyzlib_inflate_eof", &[_]ArgKind{.int}, .int),
    f("inflate_unused", "__zy__zyzlib_inflate_unused", &[_]ArgKind{.int}, .bytes),
    f("inflate_tail", "__zy__zyzlib_inflate_tail", &[_]ArgKind{.int}, .bytes),
    f("inflate_free", "__zy__zyzlib_inflate_free", &[_]ArgKind{.int}, .int),
    f("inflate_copy", "__zy__zyzlib_inflate_copy", &[_]ArgKind{.int}, .int),
    f("crc32", "__zy__zyzlib_crc32", &[_]ArgKind{ .value, .int }, .int),
    f("adler32", "__zy__zyzlib_adler32", &[_]ArgKind{ .value, .int }, .int),
};

/// `_zyframe`: the frames of the call stack, for `sys._getframe`
/// (stdlib/_ext/sys.py). Level 0 is the innermost.
const zyframe_members = [_]Member{
    f("count", "__zy__zyframe_count", &no_args, .int),
    f("name", "__zy__zyframe_name", &one_int, .str),
    f("file", "__zy__zyframe_file", &one_int, .str),
    f("line", "__zy__zyframe_line", &one_int, .int),
    f("module", "__zy__zyframe_module", &one_int, .str),
};

/// `_zyselect`: poll(2), for stdlib/select.py.
const zyselect_members = [_]Member{
    .{ .name = "poll", .symbol = "__zy__zyselect_poll", .args = &[_]ArgKind{ .value, .value, .int }, .ret = .dynamic, .raises = &[_][]const u8{"OSError"} },
};

/// `_zysocket`: the system's sockets by descriptor, for stdlib/_socket.py.
const zysocket_raises = [_][]const u8{ "OSError", "ConnectionError", "ConnectionRefusedError", "ConnectionResetError", "ConnectionAbortedError", "BrokenPipeError", "TimeoutError", "PermissionError", "BlockingIOError", "InterruptedError", "FileNotFoundError", "FileExistsError", "TypeError", "OverflowError", "ValueError" };
const zysocket_members = [_]Member{
    .{ .name = "socket", .symbol = "__zy__zysocket_socket", .args = &[_]ArgKind{ .int, .int, .int }, .ret = .int, .raises = &zysocket_raises },
    .{ .name = "close", .symbol = "__zy__zysocket_close", .args = &[_]ArgKind{.int}, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "dup", .symbol = "__zy__zysocket_dup", .args = &[_]ArgKind{.int}, .ret = .int, .raises = &zysocket_raises },
    .{ .name = "wait", .symbol = "__zy__zysocket_wait", .args = &[_]ArgKind{ .int, .int, .float }, .ret = .bool, .raises = &zysocket_raises },
    .{ .name = "setblocking", .symbol = "__zy__zysocket_setblocking", .args = &[_]ArgKind{ .int, .int }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "connect", .symbol = "__zy__zysocket_connect", .args = &[_]ArgKind{ .int, .int, .value, .float }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "bind", .symbol = "__zy__zysocket_bind", .args = &[_]ArgKind{ .int, .int, .value }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "listen", .symbol = "__zy__zysocket_listen", .args = &[_]ArgKind{ .int, .int }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "accept", .symbol = "__zy__zysocket_accept", .args = &[_]ArgKind{.int}, .ret = .dynamic, .raises = &zysocket_raises },
    .{ .name = "send", .symbol = "__zy__zysocket_send", .args = &[_]ArgKind{ .int, .value, .int }, .ret = .int, .raises = &zysocket_raises },
    .{ .name = "sendto", .symbol = "__zy__zysocket_sendto", .args = &[_]ArgKind{ .int, .value, .int, .int, .value }, .ret = .int, .raises = &zysocket_raises },
    .{ .name = "recv", .symbol = "__zy__zysocket_recv", .args = &[_]ArgKind{ .int, .int, .int }, .ret = .bytes, .raises = &zysocket_raises },
    .{ .name = "recvfrom", .symbol = "__zy__zysocket_recvfrom", .args = &[_]ArgKind{ .int, .int, .int }, .ret = .dynamic, .raises = &zysocket_raises },
    .{ .name = "shutdown", .symbol = "__zy__zysocket_shutdown", .args = &[_]ArgKind{ .int, .int }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "name", .symbol = "__zy__zysocket_name", .args = &[_]ArgKind{ .int, .int }, .ret = .dynamic, .raises = &zysocket_raises },
    .{ .name = "setsockopt", .symbol = "__zy__zysocket_setsockopt", .args = &[_]ArgKind{ .int, .int, .int, .value }, .ret = .none, .raises = &zysocket_raises },
    .{ .name = "getsockopt", .symbol = "__zy__zysocket_getsockopt", .args = &[_]ArgKind{ .int, .int, .int, .int }, .ret = .dynamic, .raises = &zysocket_raises },
    .{ .name = "socketpair", .symbol = "__zy__zysocket_socketpair", .args = &[_]ArgKind{ .int, .int, .int }, .ret = .dynamic, .raises = &zysocket_raises },
    .{ .name = "getaddrinfo", .symbol = "__zy__zysocket_getaddrinfo", .args = &[_]ArgKind{ .value, .value, .int, .int, .int, .int }, .ret = .dynamic, .raises = &zysocket_raises },
    f("gai_strerror", "__zy__zysocket_gai_strerror", &[_]ArgKind{.int}, .str),
    .{ .name = "gethostbyaddr", .symbol = "__zy__zysocket_gethostbyaddr", .args = &[_]ArgKind{.value}, .ret = .dynamic, .raises = &zysocket_raises },
    f("inet_pton", "__zy__zysocket_inet_pton", &[_]ArgKind{ .int, .value }, .dynamic),
    f("inet_ntop", "__zy__zysocket_inet_ntop", &[_]ArgKind{ .int, .value }, .str),
    f("gethostname", "__zy__zysocket_gethostname", &no_args, .str),
    c("AF_UNSPEC", "__zy__zysocket_AF_UNSPEC", .int, "__zy_sockc(\"AF\", \"UNSPEC\", 0)"),
    c("AF_INET", "__zy__zysocket_AF_INET", .int, "__zy_sockc(\"AF\", \"INET\", 2)"),
    c("AF_INET6", "__zy__zysocket_AF_INET6", .int, "__zy_sockc(\"AF\", \"INET6\", 10)"),
    c("AF_UNIX", "__zy__zysocket_AF_UNIX", .int, "__zy_sockc(\"AF\", \"UNIX\", 1)"),
    c("SOCK_STREAM", "__zy__zysocket_SOCK_STREAM", .int, "__zy_sockc(\"SOCK\", \"STREAM\", 1)"),
    c("SOCK_DGRAM", "__zy__zysocket_SOCK_DGRAM", .int, "__zy_sockc(\"SOCK\", \"DGRAM\", 2)"),
    c("SOCK_RAW", "__zy__zysocket_SOCK_RAW", .int, "__zy_sockc(\"SOCK\", \"RAW\", 3)"),
    c("SOCK_RDM", "__zy__zysocket_SOCK_RDM", .int, "__zy_sockc(\"SOCK\", \"RDM\", 4)"),
    c("SOCK_SEQPACKET", "__zy__zysocket_SOCK_SEQPACKET", .int, "__zy_sockc(\"SOCK\", \"SEQPACKET\", 5)"),
    c("SOCK_NONBLOCK", "__zy__zysocket_SOCK_NONBLOCK", .int, "__zy_sockc(\"SOCK\", \"NONBLOCK\", 2048)"),
    c("SOCK_CLOEXEC", "__zy__zysocket_SOCK_CLOEXEC", .int, "__zy_sockc(\"SOCK\", \"CLOEXEC\", 524288)"),
    c("SOL_SOCKET", "__zy__zysocket_SOL_SOCKET", .int, "__zy_sockc(\"SOL\", \"SOCKET\", 1)"),
    c("SO_DEBUG", "__zy__zysocket_SO_DEBUG", .int, "__zy_sockc(\"SO\", \"DEBUG\", 1)"),
    c("SO_REUSEADDR", "__zy__zysocket_SO_REUSEADDR", .int, "__zy_sockc(\"SO\", \"REUSEADDR\", 2)"),
    c("SO_TYPE", "__zy__zysocket_SO_TYPE", .int, "__zy_sockc(\"SO\", \"TYPE\", 3)"),
    c("SO_ERROR", "__zy__zysocket_SO_ERROR", .int, "__zy_sockc(\"SO\", \"ERROR\", 4)"),
    c("SO_DONTROUTE", "__zy__zysocket_SO_DONTROUTE", .int, "__zy_sockc(\"SO\", \"DONTROUTE\", 5)"),
    c("SO_BROADCAST", "__zy__zysocket_SO_BROADCAST", .int, "__zy_sockc(\"SO\", \"BROADCAST\", 6)"),
    c("SO_SNDBUF", "__zy__zysocket_SO_SNDBUF", .int, "__zy_sockc(\"SO\", \"SNDBUF\", 7)"),
    c("SO_RCVBUF", "__zy__zysocket_SO_RCVBUF", .int, "__zy_sockc(\"SO\", \"RCVBUF\", 8)"),
    c("SO_KEEPALIVE", "__zy__zysocket_SO_KEEPALIVE", .int, "__zy_sockc(\"SO\", \"KEEPALIVE\", 9)"),
    c("SO_OOBINLINE", "__zy__zysocket_SO_OOBINLINE", .int, "__zy_sockc(\"SO\", \"OOBINLINE\", 10)"),
    c("SO_LINGER", "__zy__zysocket_SO_LINGER", .int, "__zy_sockc(\"SO\", \"LINGER\", 13)"),
    c("SO_REUSEPORT", "__zy__zysocket_SO_REUSEPORT", .int, "__zy_sockc(\"SO\", \"REUSEPORT\", 15)"),
    c("SO_RCVLOWAT", "__zy__zysocket_SO_RCVLOWAT", .int, "__zy_sockc(\"SO\", \"RCVLOWAT\", 18)"),
    c("SO_SNDLOWAT", "__zy__zysocket_SO_SNDLOWAT", .int, "__zy_sockc(\"SO\", \"SNDLOWAT\", 19)"),
    c("SO_RCVTIMEO", "__zy__zysocket_SO_RCVTIMEO", .int, "__zy_sockc(\"SO\", \"RCVTIMEO\", 20)"),
    c("SO_SNDTIMEO", "__zy__zysocket_SO_SNDTIMEO", .int, "__zy_sockc(\"SO\", \"SNDTIMEO\", 21)"),
    c("SO_ACCEPTCONN", "__zy__zysocket_SO_ACCEPTCONN", .int, "__zy_sockc(\"SO\", \"ACCEPTCONN\", 30)"),
    c("IPPROTO_IP", "__zy__zysocket_IPPROTO_IP", .int, "__zy_sockc(\"IPPROTO\", \"IP\", 0)"),
    c("IPPROTO_ICMP", "__zy__zysocket_IPPROTO_ICMP", .int, "__zy_sockc(\"IPPROTO\", \"ICMP\", 1)"),
    c("IPPROTO_TCP", "__zy__zysocket_IPPROTO_TCP", .int, "__zy_sockc(\"IPPROTO\", \"TCP\", 6)"),
    c("IPPROTO_UDP", "__zy__zysocket_IPPROTO_UDP", .int, "__zy_sockc(\"IPPROTO\", \"UDP\", 17)"),
    c("IPPROTO_IPV6", "__zy__zysocket_IPPROTO_IPV6", .int, "__zy_sockc(\"IPPROTO\", \"IPV6\", 41)"),
    c("IPPROTO_ICMPV6", "__zy__zysocket_IPPROTO_ICMPV6", .int, "__zy_sockc(\"IPPROTO\", \"ICMPV6\", 58)"),
    c("IPPROTO_RAW", "__zy__zysocket_IPPROTO_RAW", .int, "__zy_sockc(\"IPPROTO\", \"RAW\", 255)"),
    c("TCP_NODELAY", "__zy__zysocket_TCP_NODELAY", .int, "__zy_sockc(\"TCP\", \"NODELAY\", 1)"),
    c("TCP_MAXSEG", "__zy__zysocket_TCP_MAXSEG", .int, "__zy_sockc(\"TCP\", \"MAXSEG\", 2)"),
    c("TCP_KEEPIDLE", "__zy__zysocket_TCP_KEEPIDLE", .int, "__zy_sockc(\"TCP\", \"KEEPIDLE\", 4)"),
    c("TCP_KEEPINTVL", "__zy__zysocket_TCP_KEEPINTVL", .int, "__zy_sockc(\"TCP\", \"KEEPINTVL\", 5)"),
    c("TCP_KEEPCNT", "__zy__zysocket_TCP_KEEPCNT", .int, "__zy_sockc(\"TCP\", \"KEEPCNT\", 6)"),
    c("IPV6_V6ONLY", "__zy__zysocket_IPV6_V6ONLY", .int, "__zy_sockc(\"IPV6\", \"V6ONLY\", 26)"),
    c("IPV6_UNICAST_HOPS", "__zy__zysocket_IPV6_UNICAST_HOPS", .int, "__zy_sockc(\"IPV6\", \"UNICAST_HOPS\", 16)"),
    c("IPV6_MULTICAST_IF", "__zy__zysocket_IPV6_MULTICAST_IF", .int, "__zy_sockc(\"IPV6\", \"MULTICAST_IF\", 17)"),
    c("IPV6_MULTICAST_HOPS", "__zy__zysocket_IPV6_MULTICAST_HOPS", .int, "__zy_sockc(\"IPV6\", \"MULTICAST_HOPS\", 18)"),
    c("IPV6_MULTICAST_LOOP", "__zy__zysocket_IPV6_MULTICAST_LOOP", .int, "__zy_sockc(\"IPV6\", \"MULTICAST_LOOP\", 19)"),
    c("IPV6_JOIN_GROUP", "__zy__zysocket_IPV6_JOIN_GROUP", .int, "__zy_sockc(\"IPV6\", \"JOIN_GROUP\", 20)"),
    c("IPV6_LEAVE_GROUP", "__zy__zysocket_IPV6_LEAVE_GROUP", .int, "__zy_sockc(\"IPV6\", \"LEAVE_GROUP\", 21)"),
    c("IP_TOS", "__zy__zysocket_IP_TOS", .int, "__zy_sockc(\"IP\", \"TOS\", 1)"),
    c("IP_TTL", "__zy__zysocket_IP_TTL", .int, "__zy_sockc(\"IP\", \"TTL\", 2)"),
    c("IP_MULTICAST_IF", "__zy__zysocket_IP_MULTICAST_IF", .int, "__zy_sockc(\"IP\", \"MULTICAST_IF\", 32)"),
    c("IP_MULTICAST_TTL", "__zy__zysocket_IP_MULTICAST_TTL", .int, "__zy_sockc(\"IP\", \"MULTICAST_TTL\", 33)"),
    c("IP_MULTICAST_LOOP", "__zy__zysocket_IP_MULTICAST_LOOP", .int, "__zy_sockc(\"IP\", \"MULTICAST_LOOP\", 34)"),
    c("IP_ADD_MEMBERSHIP", "__zy__zysocket_IP_ADD_MEMBERSHIP", .int, "__zy_sockc(\"IP\", \"ADD_MEMBERSHIP\", 35)"),
    c("IP_DROP_MEMBERSHIP", "__zy__zysocket_IP_DROP_MEMBERSHIP", .int, "__zy_sockc(\"IP\", \"DROP_MEMBERSHIP\", 36)"),
    c("MSG_OOB", "__zy__zysocket_MSG_OOB", .int, "__zy_sockc(\"MSG\", \"OOB\", 1)"),
    c("MSG_PEEK", "__zy__zysocket_MSG_PEEK", .int, "__zy_sockc(\"MSG\", \"PEEK\", 2)"),
    c("MSG_DONTROUTE", "__zy__zysocket_MSG_DONTROUTE", .int, "__zy_sockc(\"MSG\", \"DONTROUTE\", 4)"),
    c("MSG_TRUNC", "__zy__zysocket_MSG_TRUNC", .int, "__zy_sockc(\"MSG\", \"TRUNC\", 32)"),
    c("MSG_DONTWAIT", "__zy__zysocket_MSG_DONTWAIT", .int, "__zy_sockc(\"MSG\", \"DONTWAIT\", 64)"),
    c("MSG_EOR", "__zy__zysocket_MSG_EOR", .int, "__zy_sockc(\"MSG\", \"EOR\", 128)"),
    c("MSG_WAITALL", "__zy__zysocket_MSG_WAITALL", .int, "__zy_sockc(\"MSG\", \"WAITALL\", 256)"),
    c("MSG_NOSIGNAL", "__zy__zysocket_MSG_NOSIGNAL", .int, "__zy_sockc(\"MSG\", \"NOSIGNAL\", 16384)"),
    c("SHUT_RD", "__zy__zysocket_SHUT_RD", .int, "__zy_sockc(\"SHUT\", \"RD\", 0)"),
    c("SHUT_WR", "__zy__zysocket_SHUT_WR", .int, "__zy_sockc(\"SHUT\", \"WR\", 1)"),
    c("SHUT_RDWR", "__zy__zysocket_SHUT_RDWR", .int, "__zy_sockc(\"SHUT\", \"RDWR\", 2)"),
    c("AI_PASSIVE", "__zy__zysocket_AI_PASSIVE", .int, "__zy_sockc(\"AI\", \"PASSIVE\", 1)"),
    c("AI_CANONNAME", "__zy__zysocket_AI_CANONNAME", .int, "__zy_sockc(\"AI\", \"CANONNAME\", 2)"),
    c("AI_NUMERICHOST", "__zy__zysocket_AI_NUMERICHOST", .int, "__zy_sockc(\"AI\", \"NUMERICHOST\", 4)"),
    c("AI_V4MAPPED", "__zy__zysocket_AI_V4MAPPED", .int, "__zy_sockc(\"AI\", \"V4MAPPED\", 8)"),
    c("AI_ALL", "__zy__zysocket_AI_ALL", .int, "__zy_sockc(\"AI\", \"ALL\", 16)"),
    c("AI_ADDRCONFIG", "__zy__zysocket_AI_ADDRCONFIG", .int, "__zy_sockc(\"AI\", \"ADDRCONFIG\", 32)"),
    c("AI_NUMERICSERV", "__zy__zysocket_AI_NUMERICSERV", .int, "__zy_sockc(\"AI\", \"NUMERICSERV\", 1024)"),
    c("NI_NUMERICHOST", "__zy__zysocket_NI_NUMERICHOST", .int, "__zy_sockc(\"NI\", \"NUMERICHOST\", 1)"),
    c("NI_NUMERICSERV", "__zy__zysocket_NI_NUMERICSERV", .int, "__zy_sockc(\"NI\", \"NUMERICSERV\", 2)"),
    c("NI_NOFQDN", "__zy__zysocket_NI_NOFQDN", .int, "__zy_sockc(\"NI\", \"NOFQDN\", 4)"),
    c("NI_NAMEREQD", "__zy__zysocket_NI_NAMEREQD", .int, "__zy_sockc(\"NI\", \"NAMEREQD\", 8)"),
    c("NI_DGRAM", "__zy__zysocket_NI_DGRAM", .int, "__zy_sockc(\"NI\", \"DGRAM\", 16)"),
    c("SOMAXCONN", "__zy__zysocket_SOMAXCONN", .int, "ZyInt.fromI64(4096)"),
};

/// `_zybz2`: the bzip2 format, for stdlib/bz2.py.
const zybz2_raises = [_][]const u8{ "ValueError", "EOFError" };
const zybz2_members = [_]Member{
    f("compress", "__zy__zybz2_compress", &[_]ArgKind{ .value, .int }, .bytes),
    .{ .name = "decompress", .symbol = "__zy__zybz2_decompress", .args = &[_]ArgKind{.value}, .ret = .bytes, .raises = &zybz2_raises },
    f("stream_len", "__zy__zybz2_stream_len", &[_]ArgKind{.value}, .int),
};

/// `_zycodecs`: the codecs of runtime/34_codecs.zig, for stdlib/_codecs.py.
const zycodecs_enc_raises = [_][]const u8{ "UnicodeEncodeError", "LookupError" };
const zycodecs_dec_raises = [_][]const u8{ "UnicodeDecodeError", "LookupError" };
const zycodecs_cmap_enc_raises = [_][]const u8{ "UnicodeEncodeError", "LookupError", "TypeError", "Exception" };
const zycodecs_cmap_dec_raises = [_][]const u8{ "UnicodeDecodeError", "LookupError", "TypeError", "Exception" };
const zycodecs_members = [_]Member{
    .{ .name = "encode", .symbol = "__zy__zycodecs_encode", .args = &[_]ArgKind{ .value, .value, .value }, .ret = .bytes_int_pair, .raises = &zycodecs_enc_raises },
    .{ .name = "decode", .symbol = "__zy__zycodecs_decode", .args = &[_]ArgKind{ .value, .value, .value, .value }, .ret = .str_int_pair, .raises = &zycodecs_dec_raises },
    .{ .name = "charmap_encode", .symbol = "__zy__zycodecs_charmap_encode", .args = &[_]ArgKind{ .value, .value, .value }, .ret = .bytes_int_pair, .raises = &zycodecs_cmap_enc_raises },
    .{ .name = "charmap_encode_packed", .symbol = "__zy__zycodecs_charmap_encode_packed", .args = &[_]ArgKind{ .value, .value, .value }, .ret = .bytes_int_pair, .raises = &zycodecs_enc_raises },
    .{ .name = "charmap_decode", .symbol = "__zy__zycodecs_charmap_decode", .args = &[_]ArgKind{ .value, .value, .value }, .ret = .str_int_pair, .raises = &zycodecs_cmap_dec_raises },
    f("charmap_build", "__zy__zycodecs_charmap_build", &[_]ArgKind{.value}, .bytes),
    f("escape_encode", "__zy__zycodecs_escape_encode", &[_]ArgKind{.value}, .bytes),
    .{ .name = "escape_decode", .symbol = "__zy__zycodecs_escape_decode", .args = &[_]ArgKind{ .value, .value }, .ret = .bytes_int_pair, .raises = &[_][]const u8{"ValueError"} },
    .{ .name = "set_error_handler", .symbol = "__zy__zycodecs_set_error_handler", .args = &two_value, .ret = .none, .arg_names = &.{ "name", "handler" }, .fn_values = true },
    f("del_error_handler", "__zy__zycodecs_del_error_handler", &one_value, .none),
};

const copy_members = [_]Member{
    .{ .name = "copy", .symbol = "__zy_copy_copy", .args = &one_value, .ret = .same_as_arg0, .arg_names = &.{"x"} },
    .{ .name = "deepcopy", .symbol = "__zy_copy_deepcopy_memo", .args = &.{ .value, .value }, .ret = .same_as_arg0, .arg_names = &.{ "x", "memo" }, .defaults = &.{ "", "null" } },
};

/// `collections`: la lista y el dict del runtime con un modo (el tipado vive
/// en mono/collections.zig y la construcción en codegen/pycollections.zig).
/// `namedtuple` con argumentos literales lo resuelve el parser como una
/// clase; si no, es el de stdlib/_ext/collections.py (una clase hecha al
/// ejecutar).
const collections_members = [_]Member{
    f("deque", "__zy_collections_deque", &one_value, .none),
    .{ .name = "Counter", .symbol = "__zy_collections_Counter", .args = &one_value, .ret = .none, .arg_names = &.{"iterable"}, .pos_only = 1 },
    f("defaultdict", "__zy_collections_defaultdict", &one_value, .none),
    f("OrderedDict", "__zy_collections_OrderedDict", &one_value, .none),
};

const secrets_members = [_]Member{
    .{ .name = "randbelow", .symbol = "__zy_secrets_randbelow", .args = &one_int, .ret = .int, .arg_names = &.{"exclusive_upper_bound"} },
    .{ .name = "token_hex", .symbol = "__zy_secrets_token_hex", .args = &one_int, .ret = .str, .arg_names = &.{"nbytes"}, .defaults = &.{"32"} },
    .{ .name = "choice", .symbol = "__zy_secrets_choice", .args = &one_value, .ret = .elem_of_arg0, .arg_names = &.{"seq"} },
};

const logging_members = [_]Member{
    f("debug", "__zy_logging_debug", &one_value, .none),
    f("info", "__zy_logging_info", &one_value, .none),
    f("warning", "__zy_logging_warning", &one_value, .none),
    f("error", "__zy_logging_error", &one_value, .none),
    f("critical", "__zy_logging_critical", &one_value, .none),
    f("basicConfig", "__zy_logging_basicConfig", &one_int, .none),
    c("DEBUG", "__zy_logging_DEBUG", .int, "ZyInt.fromI64(10)"),
    c("INFO", "__zy_logging_INFO", .int, "ZyInt.fromI64(20)"),
    c("WARNING", "__zy_logging_WARNING", .int, "ZyInt.fromI64(30)"),
    c("ERROR", "__zy_logging_ERROR", .int, "ZyInt.fromI64(40)"),
    c("CRITICAL", "__zy_logging_CRITICAL", .int, "ZyInt.fromI64(50)"),
};

/// La C-API (codegen/rt_capi.zig): lo que desugar.zig pone en lugar de
/// `ext.f(...)` y `ext.X` para un módulo de extensión de CPython.
const capi_errs = [_][]const u8{ "Exception", "ValueError", "TypeError", "KeyError", "IndexError", "ZeroDivisionError", "RuntimeError", "OverflowError", "AttributeError", "OSError", "NotImplementedError", "StopIteration", "ArithmeticError", "LookupError", "AssertionError", "NameError", "FileNotFoundError" };
const capi_members = [_]Member{
    .{ .name = "call", .symbol = "__zy___zycapi_call", .args = &.{ .value, .value, .value, .value }, .ret = .dynamic, .raises = &capi_errs },
    .{ .name = "get", .symbol = "__zy___zycapi_get", .args = &.{ .value, .value }, .ret = .dynamic, .raises = &capi_errs },
};

/// `subprocess` (codegen/rt_subprocess.zig). `text=True` (o
/// `universal_newlines=True`, `encoding=...`) elige al compilar la variante
/// de texto, `<símbolo>_t` (desugar.zig: `subprocessText`).
const sp_run_names = [_][]const u8{ "args", "stdin", "input", "stdout", "stderr", "capture_output", "shell", "cwd", "timeout", "check", "env" };
const sp_run_defaults = [_][]const u8{ "", "null", "null", "null", "null", "false", "false", "null", "null", "false", "null" };
const sp_co_names = [_][]const u8{ "args", "stdin", "input", "stderr", "shell", "cwd", "timeout", "env" };
const sp_co_defaults = [_][]const u8{ "", "null", "null", "null", "false", "null", "null", "null" };
const sp_call_names = [_][]const u8{ "args", "stdin", "stdout", "stderr", "shell", "cwd", "timeout", "env" };
const sp_call_defaults = [_][]const u8{ "", "null", "null", "null", "false", "null", "null", "null" };
const sp_popen_names = [_][]const u8{ "args", "stdin", "stdout", "stderr", "shell", "cwd", "env" };
const sp_popen_defaults = [_][]const u8{ "", "null", "null", "null", "false", "null", "null" };
const sp_errs = [_][]const u8{ "subprocess.CalledProcessError", "subprocess.TimeoutExpired", "FileNotFoundError", "OSError" };
fn spm(name: []const u8, symbol: []const u8, comptime n: usize, names: *const [n][]const u8, defaults: *const [n][]const u8, ret: RetKind, obj: ?[]const u8) Member {
    return .{ .name = name, .symbol = symbol, .args = &([_]ArgKind{.value} ** n), .ret = ret, .obj_type = obj, .arg_names = names, .defaults = defaults, .raises = &sp_errs };
}
const subprocess_members = [_]Member{
    spm("run", "__zy_subprocess_run", 11, &sp_run_names, &sp_run_defaults, .obj, "__ZyCompletedB"),
    spm("run_t", "__zy_subprocess_run_t", 11, &sp_run_names, &sp_run_defaults, .obj, "__ZyCompletedT"),
    spm("check_output", "__zy_subprocess_check_output", 8, &sp_co_names, &sp_co_defaults, .bytes, null),
    spm("check_output_t", "__zy_subprocess_check_output_t", 8, &sp_co_names, &sp_co_defaults, .str, null),
    spm("call", "__zy_subprocess_call", 8, &sp_call_names, &sp_call_defaults, .int, null),
    spm("check_call", "__zy_subprocess_check_call", 8, &sp_call_names, &sp_call_defaults, .int, null),
    spm("Popen", "__zy_subprocess_Popen", 7, &sp_popen_names, &sp_popen_defaults, .obj, "__ZyPopenB"),
    spm("Popen_t", "__zy_subprocess_Popen_t", 7, &sp_popen_names, &sp_popen_defaults, .obj, "__ZyPopenT"),
    .{ .name = "getoutput", .symbol = "__zy_subprocess_getoutput", .args = &one_value, .ret = .str, .arg_names = &.{"cmd"} },
    c("PIPE", "__zy_subprocess_PIPE", .int, "ZyInt.fromI64(-1)"),
    c("STDOUT", "__zy_subprocess_STDOUT", .int, "ZyInt.fromI64(-2)"),
    c("DEVNULL", "__zy_subprocess_DEVNULL", .int, "ZyInt.fromI64(-3)"),
};

const completed_t_attrs = [_]ObjAttr{
    .{ .name = "returncode", .symbol = "__zy_spc_returncode", .ret = .int },
    .{ .name = "stdout", .symbol = "__zy_spc_stdout_t", .ret = .str },
    .{ .name = "stderr", .symbol = "__zy_spc_stderr_t", .ret = .str },
};
const completed_b_attrs = [_]ObjAttr{
    .{ .name = "returncode", .symbol = "__zy_spc_returncode", .ret = .int },
    .{ .name = "stdout", .symbol = "__zy_spc_stdout_b", .ret = .bytes },
    .{ .name = "stderr", .symbol = "__zy_spc_stderr_b", .ret = .bytes },
};
const completed_methods = [_]ObjMethod{
    .{ .name = "check_returncode", .symbol = "__zy_spc_check_returncode", .ret = .none, .raises = &.{"subprocess.CalledProcessError"} },
};
const popen_t_attrs = [_]ObjAttr{
    .{ .name = "pid", .symbol = "__zy_spp_pid", .ret = .int },
    .{ .name = "returncode", .symbol = "__zy_spp_returncode", .ret = .opt_int },
    .{ .name = "stdin", .symbol = "__zy_spp_stdin_t", .ret = .obj, .obj_type = "__ZyFile" },
    .{ .name = "stdout", .symbol = "__zy_spp_stdout_t", .ret = .obj, .obj_type = "__ZyFile" },
    .{ .name = "stderr", .symbol = "__zy_spp_stderr_t", .ret = .obj, .obj_type = "__ZyFile" },
};
const popen_b_attrs = [_]ObjAttr{
    .{ .name = "pid", .symbol = "__zy_spp_pid", .ret = .int },
    .{ .name = "returncode", .symbol = "__zy_spp_returncode", .ret = .opt_int },
    .{ .name = "stdin", .symbol = "__zy_spp_stdin_b", .ret = .obj, .obj_type = "__ZyFileB" },
    .{ .name = "stdout", .symbol = "__zy_spp_stdout_b", .ret = .obj, .obj_type = "__ZyFileB" },
    .{ .name = "stderr", .symbol = "__zy_spp_stderr_b", .ret = .obj, .obj_type = "__ZyFileB" },
};
const sp_comm_names = [_][]const u8{ "input", "timeout" };
const sp_comm_defaults = [_][]const u8{ "null", "null" };
const sp_wait_names = [_][]const u8{"timeout"};
const sp_wait_defaults = [_][]const u8{"null"};
const popen_t_methods = [_]ObjMethod{
    .{ .name = "communicate", .symbol = "__zy_spp_communicate_t", .args = &.{ .value, .value }, .ret = .str_pair, .arg_names = &sp_comm_names, .defaults = &sp_comm_defaults, .raises = &.{"subprocess.TimeoutExpired"} },
    .{ .name = "wait", .symbol = "__zy_spp_wait", .args = &.{.value}, .ret = .int, .arg_names = &sp_wait_names, .defaults = &sp_wait_defaults, .raises = &.{"subprocess.TimeoutExpired"} },
    .{ .name = "poll", .symbol = "__zy_spp_poll", .ret = .opt_int },
    .{ .name = "kill", .symbol = "__zy_spp_kill", .ret = .none },
    .{ .name = "terminate", .symbol = "__zy_spp_terminate", .ret = .none },
    .{ .name = "send_signal", .symbol = "__zy_spp_send_signal", .args = &.{.int}, .ret = .none, .arg_names = &.{"sig"} },
};
const popen_b_methods = [_]ObjMethod{
    .{ .name = "communicate", .symbol = "__zy_spp_communicate_b", .args = &.{ .value, .value }, .ret = .bytes_pair, .arg_names = &sp_comm_names, .defaults = &sp_comm_defaults, .raises = &.{"subprocess.TimeoutExpired"} },
    .{ .name = "wait", .symbol = "__zy_spp_wait", .args = &.{.value}, .ret = .int, .arg_names = &sp_wait_names, .defaults = &sp_wait_defaults, .raises = &.{"subprocess.TimeoutExpired"} },
    .{ .name = "poll", .symbol = "__zy_spp_poll", .ret = .opt_int },
    .{ .name = "kill", .symbol = "__zy_spp_kill", .ret = .none },
    .{ .name = "terminate", .symbol = "__zy_spp_terminate", .ret = .none },
    .{ .name = "send_signal", .symbol = "__zy_spp_send_signal", .args = &.{.int}, .ret = .none, .arg_names = &.{"sig"} },
};


/// `hashlib.sha256(data=b'', *, usedforsecurity=True, string=None)`.
const hash_args = [_]ArgKind{ .value, .value, .value };
const hash_names = [_][]const u8{ "data", "usedforsecurity", "string" };
const hash_defaults = [_][]const u8{ "null", "true", "null" };
const blake2_args = [_]ArgKind{ .value, .value, .value, .value, .value, .value, .value };
const blake2_names = [_][]const u8{ "data", "digest_size", "key", "salt", "person", "usedforsecurity", "string" };
const blake2_defaults = [_][]const u8{ "null", "null", "\"\"", "\"\"", "\"\"", "true", "null" };
const hashlib_members = [_]Member{
    .{ .name = "md5", .symbol = "__zy_hashlib_md5", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha1", .symbol = "__zy_hashlib_sha1", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha224", .symbol = "__zy_hashlib_sha224", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha256", .symbol = "__zy_hashlib_sha256", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha384", .symbol = "__zy_hashlib_sha384", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha512", .symbol = "__zy_hashlib_sha512", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha3_224", .symbol = "__zy_hashlib_sha3_224", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha3_256", .symbol = "__zy_hashlib_sha3_256", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha3_384", .symbol = "__zy_hashlib_sha3_384", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "sha3_512", .symbol = "__zy_hashlib_sha3_512", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "shake_128", .symbol = "__zy_hashlib_shake_128", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "shake_256", .symbol = "__zy_hashlib_shake_256", .args = &hash_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{"TypeError"}, .arg_names = &hash_names, .defaults = &hash_defaults, .kw_only = 2 },
    .{ .name = "blake2b", .symbol = "__zy_hashlib_blake2b", .args = &blake2_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{ "ValueError", "TypeError" }, .arg_names = &blake2_names, .defaults = &blake2_defaults, .kw_only = 6 },
    .{ .name = "blake2s", .symbol = "__zy_hashlib_blake2s", .args = &blake2_args, .ret = .obj, .obj_type = "__ZyHash", .raises = &.{ "ValueError", "TypeError" }, .arg_names = &blake2_names, .defaults = &blake2_defaults, .kw_only = 6 },
};

// `datetime` como módulo: `datetime.date(...)` y `datetime.datetime(...)` son
// constructores, además de los espacios de nombres `datetime.date` y
// `datetime.datetime` con sus propios miembros.
const datetime_mod_members = [_]Member{
    o("date", "__zy_datetime_date", &three_int, "__ZyDateTime"),
    o("datetime", "__zy_datetime_datetime", &six_int, "__ZyDateTime"),
};

const datetime_members = [_]Member{
    o("now", "__zy_datetime_datetime_now", &no_args, "__ZyDateTime"),
    o("utcnow", "__zy_datetime_datetime_now", &no_args, "__ZyDateTime"),
    o("fromtimestamp", "__zy_datetime_datetime_fromtimestamp", &one_float, "__ZyDateTime"),
};

const date_members = [_]Member{
    o("today", "__zy_datetime_date_today", &no_args, "__ZyDateTime"),
};

const hash_methods = [_]ObjMethod{
    // `length`: shake's (the others take none).
    .{ .name = "hexdigest", .symbol = "__zy_hash_hexdigest", .args = &one_value, .ret = .str, .raises = &.{ "TypeError", "ValueError" }, .arg_names = &.{"length"}, .defaults = &.{"null"} },
    .{ .name = "update", .symbol = "__zy_hash_update", .args = &one_value, .ret = .none, .arg_names = &.{"obj"}, .pos_only = 1 },
    .{ .name = "digest", .symbol = "__zy_hash_digest", .args = &one_value, .ret = .bytes, .raises = &.{ "TypeError", "ValueError" }, .arg_names = &.{"length"}, .defaults = &.{"null"} },
    .{ .name = "copy", .symbol = "__zy_hash_copy", .ret = .obj, .obj_type = "__ZyHash" },
};
// En Python son atributos: `h.digest_size`, `h.name`, `h.block_size`.
const hash_attrs = [_]ObjAttr{
    .{ .name = "digest_size", .symbol = "__zy_hash_digest_size", .ret = .int },
    .{ .name = "name", .symbol = "__zy_hash_name", .ret = .str },
    .{ .name = "block_size", .symbol = "__zy_hash_block_size", .ret = .int },
};

const datetime_methods = [_]ObjMethod{
    .{ .name = "isoformat", .symbol = "__zy_dt_isoformat", .ret = .str },
    .{ .name = "timestamp", .symbol = "__zy_dt_timestamp", .ret = .float },
    .{ .name = "strftime", .symbol = "__zy_dt_strftime", .args = &one_value, .ret = .str },
    .{ .name = "date", .symbol = "__zy_dt_date", .ret = .obj, .obj_type = "__ZyDateTime" },
};

const datetime_attrs = [_]ObjAttr{
    .{ .name = "year", .symbol = "__zy_dt_year", .ret = .int },
    .{ .name = "month", .symbol = "__zy_dt_month", .ret = .int },
    .{ .name = "day", .symbol = "__zy_dt_day", .ret = .int },
    .{ .name = "hour", .symbol = "__zy_dt_hour", .ret = .int },
    .{ .name = "minute", .symbol = "__zy_dt_minute", .ret = .int },
    .{ .name = "second", .symbol = "__zy_dt_second", .ret = .int },
};


const net_errs = [_][]const u8{ "ConnectionRefusedError", "ConnectionError", "TimeoutError", "PermissionError", "OSError" };
const recv_errs = net_errs ++ [_][]const u8{"ValueError"};


// `requests` sobre std.http.Client: una petición completa por llamada, con el
// cuerpo ya leído en memoria, que es como se usa `requests.get(...).text`.
const requests_members = [_]Member{
    r(.{ .name = "get", .symbol = "__zy_requests_get", .args = &one_value, .ret = .obj, .obj_type = "__ZyResponse", .arg_names = &.{"url"} }),
    r(.{ .name = "post", .symbol = "__zy_requests_post", .args = &two_value, .ret = .obj, .obj_type = "__ZyResponse", .arg_names = &.{ "url", "data" }, .defaults = &.{ "", "\"\"" } }),
    r(.{ .name = "put", .symbol = "__zy_requests_put", .args = &two_value, .ret = .obj, .obj_type = "__ZyResponse", .arg_names = &.{ "url", "data" }, .defaults = &.{ "", "\"\"" } }),
    r(.{ .name = "delete", .symbol = "__zy_requests_delete", .args = &one_value, .ret = .obj, .obj_type = "__ZyResponse", .arg_names = &.{"url"} }),
    r(.{ .name = "head", .symbol = "__zy_requests_head", .args = &one_value, .ret = .obj, .obj_type = "__ZyResponse", .arg_names = &.{"url"} }),
};

const response_attrs = [_]ObjAttr{
    .{ .name = "status_code", .symbol = "__zy_resp_status_code", .ret = .int },
    .{ .name = "text", .symbol = "__zy_resp_text", .ret = .str },
    .{ .name = "ok", .symbol = "__zy_resp_ok", .ret = .bool },
    .{ .name = "url", .symbol = "__zy_resp_url", .ret = .str },
    .{ .name = "reason", .symbol = "__zy_resp_reason", .ret = .str },
};

// `multiprocessing` con procesos reales (fork). `Pool.map` no está aquí: su
// primer argumento es una función, que no es un valor en Zython, así que el
// monomorfizador y el generador la resuelven como caso especial.
const multiprocessing_members = [_]Member{
    f("cpu_count", "__zy_multiprocessing_cpu_count", &no_args, .int),
    .{ .name = "Pool", .symbol = "__zy_multiprocessing_Pool", .args = &one_value, .ret = .obj, .obj_type = "__ZyPool", .raises = &.{"ValueError"}, .arg_names = &.{"processes"}, .defaults = &.{"null"} },
    // Sin implementación propia: `Process(target=f, args=(...))` se resuelve
    // como caso especial (el objetivo es una función, no un valor).
    o("Process", "__zy_multiprocessing_Process", &no_args, "__ZyProcess"),
    // Canales entre procesos por memoria compartida (codegen/rt_procesos.zig).
    .{ .name = "Queue", .symbol = "__zy_mp_Queue", .args = &one_int, .ret = .obj, .obj_type = "__ZyMpQueue", .arg_names = &.{"maxsize"}, .defaults = &.{"0"} },
    o("SimpleQueue", "__zy_mp_SimpleQueue", &no_args, "__ZyMpQueue"),
    .{ .name = "Pipe", .symbol = "__zy_mp_Pipe", .ret = .obj_pair, .obj_type = "__ZyMpConn" },
};

const mp_queue_methods = [_]ObjMethod{
    .{ .name = "put", .symbol = "__zy_mpq_put", .args = &three_value, .ret = .none, .raises = &.{ "queue.Full", "ValueError" }, .arg_names = &.{ "obj", "block", "timeout" }, .defaults = &.{ "", "true", "null" } },
    .{
        .name = "get",
        .symbol = "__zy_mpq_get",
        .args = &.{ .value, .value },
        .ret = .dynamic,
        .raises = &.{"queue.Empty"},
        .arg_names = &.{ "block", "timeout" },
        .defaults = &.{ "true", "null" },
    },
    .{ .name = "get_nowait", .symbol = "__zy_mpq_get_nowait", .ret = .dynamic, .raises = &.{"queue.Empty"} },
    .{ .name = "put_nowait", .symbol = "__zy_mpq_put_nowait", .args = &one_value, .ret = .none, .raises = &.{"queue.Full"}, .arg_names = &.{"obj"} },
    .{ .name = "qsize", .symbol = "__zy_mpq_qsize", .ret = .int },
    .{ .name = "empty", .symbol = "__zy_mpq_empty", .ret = .bool },
    .{ .name = "close", .symbol = "__zy_mpq_close", .ret = .none },
    .{ .name = "join_thread", .symbol = "__zy_mpq_close", .ret = .none },
};

const mp_conn_methods = [_]ObjMethod{
    .{ .name = "send", .symbol = "__zy_mpc_send", .args = &one_value, .ret = .none, .arg_names = &.{"obj"} },
    .{ .name = "recv", .symbol = "__zy_mpc_recv", .ret = .dynamic, .raises = &.{"EOFError"} },
    .{ .name = "poll", .symbol = "__zy_mpc_poll", .args = &one_value, .ret = .bool, .arg_names = &.{"timeout"}, .defaults = &.{"0.0"} },
    .{ .name = "close", .symbol = "__zy_mpc_close", .ret = .none },
};

const process_methods = [_]ObjMethod{
    .{ .name = "start", .symbol = "__zy_proc_start", .ret = .none },
    .{ .name = "join", .symbol = "__zy_proc_join_opt", .args = &one_value, .ret = .none, .arg_names = &.{"timeout"}, .defaults = &.{"null"} },
    .{ .name = "is_alive", .symbol = "__zy_proc_is_alive", .ret = .bool },
};

const process_attrs = [_]ObjAttr{
    .{ .name = "exitcode", .symbol = "__zy_proc_exitcode", .ret = .opt_int },
};

const pool_methods = [_]ObjMethod{
    .{ .name = "close", .symbol = "__zy_mp_close", .ret = .none },
    .{ .name = "join", .symbol = "__zy_mp_join", .ret = .none },
    .{ .name = "terminate", .symbol = "__zy_mp_terminate", .ret = .none },
};

const io_raises = [_][]const u8{"ValueError"};
const io_raises_type = [_][]const u8{ "ValueError", "TypeError", "UnicodeDecodeError", "LookupError" };
/// A text file's reads and writes: its codec's errors too.
const text_read_raises = [_][]const u8{ "ValueError", "UnicodeDecodeError", "LookupError" };
const text_write_raises = [_][]const u8{ "ValueError", "UnicodeEncodeError", "LookupError" };
const seek_raises = [_][]const u8{ "ValueError", "OSError" };
const size_names = [_][]const u8{"size"};
const size_default = [_][]const u8{"-1"};

const file_methods = [_]ObjMethod{
    .{ .name = "read", .symbol = "__zy_file_read_n", .args = &one_int, .ret = .str, .raises = &text_read_raises, .arg_names = &size_names, .defaults = &size_default, .pos_only = 1 },
    .{ .name = "readline", .symbol = "__zy_file_readline_n", .args = &one_value, .ret = .str, .raises = &io_raises_type, .arg_names = &size_names, .defaults = &size_default, .pos_only = 1 },
    .{ .name = "readlines", .symbol = "__zy_file_readlines_h", .args = &one_value, .ret = .str_list, .raises = &text_read_raises, .arg_names = &.{"hint"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "write", .symbol = "__zy_file_write", .args = &one_value, .ret = .int, .raises = &text_write_raises, .arg_names = &.{"text"}, .pos_only = 1 },
    .{ .name = "writelines", .symbol = "__zy_file_writelines", .args = &one_value, .ret = .none, .raises = &text_write_raises, .arg_names = &.{"lines"}, .pos_only = 1 },
    .{ .name = "close", .symbol = "__zy_file_close", .ret = .none },
    .{ .name = "flush", .symbol = "__zy_file_flush", .ret = .none },
    .{ .name = "fileno", .symbol = "__zy_file_fileno", .ret = .int },
    .{ .name = "isatty", .symbol = "__zy_file_isatty", .ret = .bool },
    .{ .name = "seek", .symbol = "__zy_file_seek", .args = &two_int, .ret = .int, .raises = &seek_raises, .arg_names = &.{ "cookie", "whence" }, .defaults = &.{ "", "0" }, .pos_only = 2 },
    .{ .name = "tell", .symbol = "__zy_file_tell", .ret = .int },
    .{ .name = "truncate", .symbol = "__zy_file_truncate", .args = &one_value, .ret = .int, .raises = &io_raises, .arg_names = &.{"pos"}, .defaults = &.{"null"}, .pos_only = 1 },
};

const fileb_methods = [_]ObjMethod{
    .{ .name = "read", .symbol = "__zy_fileb_read_n", .args = &one_int, .ret = .bytes, .raises = &io_raises, .arg_names = &size_names, .defaults = &size_default, .pos_only = 1 },
    .{ .name = "readline", .symbol = "__zy_fileb_readline_n", .args = &one_value, .ret = .bytes, .raises = &io_raises, .arg_names = &size_names, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "write", .symbol = "__zy_fileb_write", .args = &one_value, .ret = .int, .raises = &io_raises, .arg_names = &.{"buffer"}, .pos_only = 1 },
    .{ .name = "writelines", .symbol = "__zy_fileb_writelines", .args = &one_value, .ret = .none, .raises = &io_raises, .arg_names = &.{"lines"}, .pos_only = 1 },
    .{ .name = "close", .symbol = "__zy_fileb_close", .ret = .none },
    .{ .name = "flush", .symbol = "__zy_fileb_flush", .ret = .none },
    .{ .name = "seek", .symbol = "__zy_fileb_seek", .args = &two_int, .ret = .int, .raises = &seek_raises, .arg_names = &.{ "target", "whence" }, .defaults = &.{ "", "0" }, .pos_only = 2 },
    .{ .name = "tell", .symbol = "__zy_fileb_tell", .ret = .int },
    .{ .name = "truncate", .symbol = "__zy_fileb_truncate", .args = &one_value, .ret = .int, .raises = &io_raises, .arg_names = &.{"pos"}, .defaults = &.{"null"}, .pos_only = 1 },
    .{ .name = "fileno", .symbol = "__zy_fileb_fileno", .ret = .int },
    .{ .name = "isatty", .symbol = "__zy_fileb_isatty", .ret = .bool },
};

const file_attrs = [_]ObjAttr{
    .{ .name = "closed", .symbol = "__zy_file_closed", .ret = .bool },
    .{ .name = "name", .symbol = "__zy_file_name", .ret = .str },
    .{ .name = "mode", .symbol = "__zy_file_mode", .ret = .str },
    .{ .name = "encoding", .symbol = "__zy_file_encoding", .ret = .str },
    .{ .name = "errors", .symbol = "__zy_file_errors", .ret = .str },
    // The binary file under it (`sys.stdin.buffer`).
    .{ .name = "buffer", .symbol = "__zy_file_buffer", .ret = .obj, .obj_type = "__ZyFileB" },
};
const fileb_attrs = [_]ObjAttr{
    .{ .name = "closed", .symbol = "__zy_fileb_closed", .ret = .bool },
    .{ .name = "name", .symbol = "__zy_fileb_name", .ret = .str },
    .{ .name = "mode", .symbol = "__zy_fileb_mode", .ret = .str },
};

/// El lienzo de `_zyimage.canvas(w, h)` (codegen/rt_image.zig).
const canvas_methods = blk: {
    const F = ArgKind.float;
    const V = ArgKind.value;
    const I = ArgKind.int;
    break :blk [_]ObjMethod{
        .{ .name = "width", .symbol = "__ZyCanvas_width", .ret = .int },
        .{ .name = "height", .symbol = "__ZyCanvas_height", .ret = .int },
        .{ .name = "set_clip", .symbol = "__ZyCanvas_set_clip", .args = &.{ F, F, F, F }, .ret = .none },
        .{ .name = "reset_clip", .symbol = "__ZyCanvas_reset_clip", .ret = .none },
        .{ .name = "fill", .symbol = "__ZyCanvas_fill", .args = &.{ F, F, F, F }, .ret = .none },
        .{ .name = "fill_rect", .symbol = "__ZyCanvas_fill_rect", .args = &.{ F, F, F, F, F, F, F, F }, .ret = .none },
        .{ .name = "fill_poly", .symbol = "__ZyCanvas_fill_poly", .args = &.{ V, V, F, F, F, F }, .ret = .none },
        .{ .name = "circle", .symbol = "__ZyCanvas_circle", .args = &.{ F, F, F, F, F, F, F }, .ret = .none },
        .{ .name = "stroke", .symbol = "__ZyCanvas_stroke", .args = &.{ V, V, F, F, F, F, F, I, I, F, F }, .ret = .none },
        .{ .name = "image", .symbol = "__ZyCanvas_image", .args = &.{ V, I, I, F, F, F, F }, .ret = .none },
        .{ .name = "text", .symbol = "__ZyCanvas_text", .args = &.{ V, F, F, F, F, F, F, F, F, I, I }, .ret = .none },
        .{ .name = "text_width", .symbol = "__ZyCanvas_text_width", .args = &.{ V, F }, .ret = .float },
        .{ .name = "text_ascent", .symbol = "__ZyCanvas_text_ascent", .args = &.{F}, .ret = .float },
        .{ .name = "text_descent", .symbol = "__ZyCanvas_text_descent", .args = &.{F}, .ret = .float },
        .{ .name = "save_png", .symbol = "__ZyCanvas_save_png", .args = &.{V}, .ret = .none },
        .{ .name = "rgba", .symbol = "__ZyCanvas_rgba", .ret = .bytes },
    };
};

const ndctypes_attrs = [_]ObjAttr{
    .{ .name = "data", .symbol = "__zy_ndctypes_data", .ret = .int },
};

/// A property object (`C.p`, `property(fget, ...)`): its functions and doc.
const property_attrs = [_]ObjAttr{
    .{ .name = "fget", .symbol = "__zy_property_fget", .ret = .dynamic },
    .{ .name = "fset", .symbol = "__zy_property_fset", .ret = .dynamic },
    .{ .name = "fdel", .symbol = "__zy_property_fdel", .ret = .dynamic },
    .{ .name = "__doc__", .symbol = "__zy_property_doc", .ret = .dynamic },
};

pub const obj_types = [_]ObjType{
    .{ .name = "__ZyGenericAlias", .methods = &.{} },
    .{ .name = "__ZyProperty", .methods = &.{}, .attrs = &property_attrs },
    // `a.ctypes` of a `math` array: `.data`, the address of its elements.
    .{ .name = "__ZyNdCtypes", .methods = &.{}, .attrs = &ndctypes_attrs },
    .{ .name = "__ZyCanvas", .methods = &canvas_methods },
    .{ .name = "__ZyFile", .methods = &file_methods, .attrs = &file_attrs, .exit_symbol = "__zy_file_close" },
    .{ .name = "__ZyFileB", .methods = &fileb_methods, .attrs = &fileb_attrs, .exit_symbol = "__zy_fileb_close" },
    .{ .name = "__ZyPool", .methods = &pool_methods, .exit_symbol = "__zy_mp_terminate" },
    .{ .name = "__ZyProcess", .methods = &process_methods, .attrs = &process_attrs },
    .{ .name = "__ZyThread", .methods = &thread_methods, .attrs = &thread_attrs },
    .{ .name = "__ZyLock", .methods = &lock_methods, .enter_symbol = "__zy_lock_acquire", .exit_symbol = "__zy_lock_release" },
    .{ .name = "__ZySemaphore", .methods = &sem_methods, .enter_symbol = "__zy_sem_acquire", .exit_symbol = "__zy_sem_release" },
    .{ .name = "__ZyEvent", .methods = &event_methods },
    .{ .name = "__ZyBarrier", .methods = &barrier_methods },
    .{ .name = "__ZyQueue", .methods = &queue_methods, .attrs = &queue_attrs },
    .{ .name = "__ZyAioQueue", .methods = &aio_queue_methods },
    .{ .name = "__ZyAioEvent", .methods = &aio_event_methods },
    .{ .name = "__ZyTask", .methods = &task_methods },
    .{ .name = "__ZyAioSem", .methods = &aio_sem_methods, .enter_symbol = "__zy_aiosem_acquire", .exit_symbol = "__zy_aiosem_release" },
    .{ .name = "__ZyAioLock", .methods = &aio_lock_methods, .enter_symbol = "__zy_aiol_acquire", .exit_symbol = "__zy_aiol_release" },
    .{ .name = "__ZyAioReader", .methods = &aio_reader_methods },
    .{ .name = "__ZyAioWriter", .methods = &aio_writer_methods, .exit_symbol = "__zy_aiow_close" },
    .{ .name = "__ZyAioServer", .methods = &aio_server_methods, .exit_symbol = "__zy_aios_close" },
    .{ .name = "__ZyMpQueue", .methods = &mp_queue_methods },
    .{ .name = "__ZyMpConn", .methods = &mp_conn_methods, .exit_symbol = "__zy_mpc_close" },
    .{ .name = "__ZyResponse", .methods = &.{}, .attrs = &response_attrs },
    .{ .name = "__ZyCompletedT", .methods = &completed_methods, .attrs = &completed_t_attrs },
    .{ .name = "__ZyCompletedB", .methods = &completed_methods, .attrs = &completed_b_attrs },
    .{ .name = "__ZyPopenT", .methods = &popen_t_methods, .attrs = &popen_t_attrs, .exit_symbol = "__zy_spp_exit" },
    .{ .name = "__ZyPopenB", .methods = &popen_b_methods, .attrs = &popen_b_attrs, .exit_symbol = "__zy_spp_exit" },
    .{ .name = "__ZyHash", .methods = &hash_methods, .attrs = &hash_attrs },
    .{ .name = "__ZyDateTime", .methods = &datetime_methods, .attrs = &datetime_attrs },
    .{ .name = "__ZyExcVal", .methods = &excval_methods, .attrs = &excval_attrs },
    .{ .name = "__ZyPtr", .methods = &ptr_methods },
    .{ .name = "__ZyCap", .methods = &cap_methods },
    .{ .name = "__ZyStructTime", .methods = &.{}, .attrs = &struct_time_attrs },
    .{ .name = "__ZyStatResult", .methods = &.{}, .attrs = &stat_result_attrs },
    .{ .name = "__ZyExcClass", .methods = &.{}, .attrs = &excclass_attrs },
};

const excval_methods = [_]ObjMethod{
    .{ .name = "add_note", .symbol = "__zy_excval_add_note", .args = &.{.value}, .ret = .none, .raises = &.{"TypeError"}, .arg_names = &.{"note"}, .pos_only = 1 },
    .{ .name = "with_traceback", .symbol = "__zy_excval_with_traceback", .args = &.{.value}, .ret = .obj, .obj_type = "__ZyExcVal", .arg_names = &.{"tb"}, .pos_only = 1 },
};

/// `except ... as e` sin clase de usuario: `e.args`.
const excval_attrs = [_]ObjAttr{
    // `json.JSONDecodeError`: where the document went wrong.
    .{ .name = "msg", .symbol = "__zy_excval_json_msg", .ret = .dynamic },
    .{ .name = "pos", .symbol = "__zy_excval_json_pos", .ret = .dynamic },
    .{ .name = "lineno", .symbol = "__zy_excval_json_lineno", .ret = .dynamic },
    .{ .name = "colno", .symbol = "__zy_excval_json_colno", .ret = .dynamic },
    .{ .name = "args", .symbol = "__zy_excval_args", .ret = .dynamic },
    .{ .name = "code", .symbol = "__zy_excval_code", .ret = .dynamic },
    // `SyntaxError`: where the source went wrong.
    .{ .name = "offset", .symbol = "__zy_excval_offset", .ret = .dynamic },
    .{ .name = "text", .symbol = "__zy_excval_text", .ret = .dynamic },
    .{ .name = "end_lineno", .symbol = "__zy_excval_end_lineno", .ret = .dynamic },
    .{ .name = "end_offset", .symbol = "__zy_excval_end_offset", .ret = .dynamic },
    // `OSError`: `errno`, `strerror`, `filename`.
    .{ .name = "errno", .symbol = "__zy_excval_errno", .ret = .dynamic },
    .{ .name = "strerror", .symbol = "__zy_excval_strerror", .ret = .dynamic },
    .{ .name = "filename", .symbol = "__zy_excval_filename", .ret = .dynamic },
    .{ .name = "filename2", .symbol = "__zy_excval_filename2", .ret = .dynamic },
    .{ .name = "value", .symbol = "__zy_excval_value", .ret = .dynamic },
    .{ .name = "__cause__", .symbol = "__zy_excval_cause", .ret = .opt_excval },
    .{ .name = "__context__", .symbol = "__zy_excval_context", .ret = .opt_excval },
    .{ .name = "__suppress_context__", .symbol = "__zy_excval_suppress", .ret = .bool },
    .{ .name = "__traceback__", .symbol = "__zy_excval_traceback", .ret = .dynamic },
    // (Its frames as text, for the `traceback` module.)
    .{ .name = "_zy_tb", .symbol = "__zy_excval_tb_text", .ret = .str },
    .{ .name = "_zy_tb_fmt", .symbol = "__zy_excval_tb_fmt", .ret = .str },
    // En `__exit__(self, exc_type, ...)`, `exc_type.__name__`.
    .{ .name = "__name__", .symbol = "__zy_excval_name", .ret = .str },
};

/// El elemento de la lista de `asyncio.gather(a(), b())`: el tipo común de
/// los resultados, o dinámico si difieren.
pub fn gatherElem(store: *types.TypeStore, args: []const *types.Type) !*types.Type {
    if (args.len == 0) return store.mkUnknown();
    const first = gatherItem(args[0]);
    for (args[1..]) |a| {
        if (!gatherItem(a).eql(first)) return store.mkDynamic();
    }
    return first;
}
/// What an argument of `gather` gives: a task or a coroutine, its result.
fn gatherItem(t: *types.Type) *types.Type {
    if (t.kind == .instance and t.elem != null and (std.mem.eql(u8, t.class_name, "__ZyTask") or std.mem.eql(u8, t.class_name, "__ZyCoro"))) return t.elem.?;
    return t;
}

/// ¿`open(...)` con un modo literal binario (`"rb"`, `"wb"`, `mode="ab"`)?
/// Entonces el fichero es `__ZyFileB`: lee y escribe `bytes`.
/// `open(p, mode)` with a mode known only when it runs (not a literal): a
/// text or a binary file, as that mode says (`__zy_file_by_mode`).
pub fn openModeUnknown(call: @import("../ast.zig").Call) bool {
    var mode: ?*@import("../ast.zig").Node = if (call.args.len >= 2) call.args[1] else null;
    for (call.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "mode")) mode = kw.value;
    }
    const m = mode orelse return false;
    return m.kind != .string_literal;
}

pub fn binaryOpenMode(call: @import("../ast.zig").Call) bool {
    var mode: ?*@import("../ast.zig").Node = if (call.args.len >= 2) call.args[1] else null;
    for (call.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "mode")) mode = kw.value;
    }
    const m = mode orelse return false;
    return m.kind == .string_literal and std.mem.indexOfScalar(u8, m.data.string_literal.value, 'b') != null;
}

pub fn findObjType(name: []const u8) ?ObjType {
    const i = index().obj_types.get(name) orelse return null;
    return i.*;
}

pub fn findObjMethod(type_name: []const u8, method: []const u8) ?ObjMethod {
    const t = findObjType(type_name) orelse return null;
    for (t.methods) |m| {
        if (std.mem.eql(u8, m.name, method)) return m;
    }
    return null;
}

pub fn findObjAttr(type_name: []const u8, attr: []const u8) ?ObjAttr {
    const t = findObjType(type_name) orelse return null;
    for (t.attrs) |a| {
        if (std.mem.eql(u8, a.name, attr)) return a;
    }
    return null;
}

/// `float.fromhex(s)`: los métodos de clase del tipo `float`, sin `import`
/// (el enlazador ata `float.` a este prefijo en todos los módulos).
const float_members = [_]Member{
    .{ .name = "fromhex", .symbol = "__zy_float_fromhex", .args = &one_value, .ret = .float, .raises = &.{"ValueError"}, .arg_names = &.{"string"}, .pos_only = 1 },
};

const int_members = [_]Member{
    .{ .name = "from_bytes", .symbol = "__zy_int_from_bytes", .args = &.{ .value, .value, .value }, .ret = .zyint_ret, .raises = &.{"ValueError"}, .arg_names = &.{ "bytes", "byteorder", "signed" }, .defaults = &.{ "", "\"big\"", "false" }, .kw_only = 1 },
};

const str_members = [_]Member{
    // `list[int]` as a value (desugar `genericAliases`).
    .{ .name = "__zy_generic_alias", .symbol = "__zy_str_generic_alias", .args = &.{.value}, .ret = .obj, .obj_type = "__ZyGenericAlias" },
    .{ .name = "maketrans", .symbol = "__zy_str_maketrans", .args = &.{ .value, .value, .value }, .ret = .int_dyn_dict, .raises = &.{"ValueError"}, .arg_names = &.{ "x", "y", "z" }, .defaults = &.{ "", "\"\"", "\"\"" }, .pos_only = 3 },
};

const bytes_members = [_]Member{
    .{ .name = "fromhex", .symbol = "__zy_bytes_fromhex", .args = &one_value, .ret = .bytes, .raises = &.{"ValueError"}, .arg_names = &.{"string"}, .pos_only = 1 },
    .{ .name = "maketrans", .symbol = "__zy_bytes_maketrans", .args = &.{ .value, .value }, .ret = .bytes, .raises = &.{"ValueError"}, .arg_names = &.{ "frm", "to" }, .pos_only = 2 },
};

/// `asyncio` sobre fibras (codegen/rt_async.zig). `run` y `gather` los emite
/// el generador (reciben llamadas sin evaluar); `sleep` cede el turno.
const asyncio_members = [_]Member{
    .{ .name = "run", .symbol = "__zy_asyncio_run", .ret = .same_as_arg0 },
    .{ .name = "gather", .symbol = "__zy_asyncio_gather", .ret = .dynamic },
    .{ .name = "sleep", .symbol = "__zy_asyncio_sleep", .args = &.{ .float, .value }, .ret = .arg1_or_none, .arg_names = &.{ "delay", "result" }, .defaults = &.{ "", "{}" }, .raises = &cancelled, .coro = true },
    .{ .name = "create_task", .symbol = "__zy_asyncio_create_task", .ret = .dynamic },
    // `wait_for(corrutina, plazo)`: lo emite codegen/asyncio.zig.
    .{ .name = "wait_for", .symbol = "__zy_asyncio_wait_for", .ret = .same_as_arg0, .raises = &.{"TimeoutError"} },
    .{
        .name = "Queue",
        .symbol = "__zy_asyncio_Queue",
        .args = &one_int,
        .ret = .obj,
        .obj_type = "__ZyAioQueue",
        .arg_names = &.{"maxsize"},
        .defaults = &.{"0"},
    },
    .{ .name = "LifoQueue", .symbol = "__zy_asyncio_LifoQueue", .args = &one_int, .ret = .obj, .obj_type = "__ZyAioQueue", .arg_names = &.{"maxsize"}, .defaults = &.{"0"} },
    .{ .name = "PriorityQueue", .symbol = "__zy_asyncio_PriorityQueue", .args = &one_int, .ret = .obj, .obj_type = "__ZyAioQueue", .arg_names = &.{"maxsize"}, .defaults = &.{"0"} },
    .{ .name = "Semaphore", .symbol = "__zy_asyncio_Semaphore", .args = &one_int, .ret = .obj, .obj_type = "__ZyAioSem", .arg_names = &.{"value"}, .defaults = &.{"1"}, .raises = &.{"ValueError"} },
    .{ .name = "BoundedSemaphore", .symbol = "__zy_asyncio_BoundedSemaphore", .args = &one_int, .ret = .obj, .obj_type = "__ZyAioSem", .arg_names = &.{"value"}, .defaults = &.{"1"}, .raises = &.{"ValueError"} },
    o("Event", "__zy_asyncio_Event", &no_args, "__ZyAioEvent"),
    o("Lock", "__zy_asyncio_Lock", &no_args, "__ZyAioLock"),
    .{
        .name = "open_connection",
        .symbol = "__zy_asyncio_open_connection",
        .args = &.{ .value, .int },
        .ret = .aio_streams,
        .raises = &net_errs,
        .arg_names = &.{ "host", "port" },
        .defaults = &.{ "\"127.0.0.1\"", "0" },
    },
    // `start_server(manejador, host, puerto)`: lo emite codegen/asyncio.zig
    // (el manejador se especializa con `(reader, writer)`).
    .{ .name = "start_server", .symbol = "__zy_asyncio_start_server", .ret = .obj, .obj_type = "__ZyAioServer", .raises = &net_errs },
};

const aio_reader_methods = [_]ObjMethod{
    .{ .name = "read", .symbol = "__zy_aior_read", .args = &one_int, .ret = .bytes, .raises = &net_errs, .arg_names = &.{"n"}, .defaults = &.{"-1"} },
    .{ .name = "readline", .symbol = "__zy_aior_readline", .ret = .bytes, .raises = &net_errs },
    .{ .name = "readexactly", .symbol = "__zy_aior_readexactly", .args = &one_int, .ret = .bytes, .raises = &.{ "EOFError", "ConnectionError", "OSError" }, .arg_names = &.{"n"} },
    .{ .name = "at_eof", .symbol = "__zy_aior_at_eof", .ret = .bool },
};

const aio_writer_methods = [_]ObjMethod{
    .{ .name = "write", .symbol = "__zy_aiow_write", .args = &one_value, .ret = .none, .arg_names = &.{"data"} },
    .{ .name = "writelines", .symbol = "__zy_aiow_writelines", .args = &one_value, .ret = .none, .arg_names = &.{"data"} },
    .{ .name = "drain", .symbol = "__zy_aiow_drain", .ret = .none, .raises = &net_errs },
    .{ .name = "close", .symbol = "__zy_aiow_close", .ret = .none },
    .{ .name = "wait_closed", .symbol = "__zy_aiow_wait_closed", .ret = .none },
    .{ .name = "is_closing", .symbol = "__zy_aiow_is_closing", .ret = .bool },
    .{ .name = "can_write_eof", .symbol = "__zy_aiow_can_write_eof", .ret = .bool },
    .{ .name = "write_eof", .symbol = "__zy_aiow_write_eof", .ret = .none },
};

const aio_server_methods = [_]ObjMethod{
    .{ .name = "serve_forever", .symbol = "__zy_aios_serve_forever", .ret = .none },
    .{ .name = "close", .symbol = "__zy_aios_close", .ret = .none },
    .{ .name = "wait_closed", .symbol = "__zy_aios_wait_closed", .ret = .none },
    .{ .name = "is_serving", .symbol = "__zy_aios_is_serving", .ret = .bool },
};

/// `asyncio.Queue`: `put`/`get` ceden el turno si la cola está llena o vacía
/// (rt_async.zig).
/// What a wait raises when its task is cancelled meanwhile.
const cancelled = [_][]const u8{"asyncio.CancelledError"};

const aio_queue_methods = [_]ObjMethod{
    .{ .name = "put", .symbol = "__zy_aioq_put", .args = &one_value, .ret = .none, .raises = &cancelled, .coro = true, .arg_names = &.{"item"} },
    .{ .name = "put_nowait", .symbol = "__zy_aioq_put_nowait", .args = &one_value, .ret = .none, .raises = &.{"asyncio.QueueFull"}, .arg_names = &.{"item"} },
    .{ .name = "get", .symbol = "__zy_aioq_get", .ret = .dynamic, .raises = &cancelled, .coro = true },
    .{ .name = "get_nowait", .symbol = "__zy_aioq_get_nowait", .ret = .dynamic, .raises = &.{"asyncio.QueueEmpty"} },
    .{ .name = "qsize", .symbol = "__zy_aioq_qsize", .ret = .int },
    .{ .name = "empty", .symbol = "__zy_aioq_empty", .ret = .bool },
    .{ .name = "full", .symbol = "__zy_aioq_full", .ret = .bool },
    .{ .name = "task_done", .symbol = "__zy_aioq_task_done", .ret = .none },
    .{ .name = "join", .symbol = "__zy_aioq_join", .ret = .none, .raises = &cancelled, .coro = true },
};

const aio_event_methods = [_]ObjMethod{
    .{ .name = "set", .symbol = "__zy_aioe_set", .ret = .none },
    .{ .name = "clear", .symbol = "__zy_aioe_clear", .ret = .none },
    .{ .name = "is_set", .symbol = "__zy_aioe_is_set", .ret = .bool },
    .{ .name = "wait", .symbol = "__zy_aioe_wait", .ret = .bool, .raises = &cancelled, .coro = true },
};

/// `asyncio.Task` (what `create_task` gives).
const task_methods = [_]ObjMethod{
    .{ .name = "cancel", .symbol = "__zy_task_cancel", .args = &one_value, .ret = .bool, .arg_names = &.{"msg"}, .defaults = &.{"null"} },
    .{ .name = "cancelled", .symbol = "__zy_task_cancelled", .ret = .bool },
    .{ .name = "done", .symbol = "__zy_task_done", .ret = .bool },
    .{ .name = "result", .symbol = "__zy_task_result", .ret = .recv_elem, .raises = &.{ "Exception", "asyncio.CancelledError" } },
    .{ .name = "exception", .symbol = "__zy_task_exception", .ret = .opt_excval, .raises = &.{ "asyncio.CancelledError", "asyncio.InvalidStateError" } },
    .{ .name = "get_name", .symbol = "__zy_task_get_name", .ret = .str },
    .{ .name = "set_name", .symbol = "__zy_task_set_name", .args = &one_value, .ret = .none, .arg_names = &.{"value"}, .pos_only = 1 },
};

const aio_sem_methods = [_]ObjMethod{
    .{ .name = "acquire", .symbol = "__zy_aiosem_acquire", .ret = .bool, .raises = &cancelled, .coro = true },
    .{ .name = "release", .symbol = "__zy_aiosem_release", .ret = .none, .raises = &.{"ValueError"} },
    .{ .name = "locked", .symbol = "__zy_aiosem_locked", .ret = .bool },
};

const aio_lock_methods = [_]ObjMethod{
    .{ .name = "acquire", .symbol = "__zy_aiol_acquire", .ret = .bool, .raises = &cancelled, .coro = true },
    .{ .name = "release", .symbol = "__zy_aiol_release", .ret = .none, .raises = &.{"RuntimeError"} },
    .{ .name = "locked", .symbol = "__zy_aiol_locked", .ret = .bool },
};

pub const modules = [_]Module{
    .{ .name = "asyncio", .members = &asyncio_members },
    .{ .name = "float", .members = &float_members },
    .{ .name = "bytes", .members = &bytes_members },
    .{ .name = "str", .members = &str_members },
    .{ .name = "int", .members = &int_members },
    .{ .name = "math", .members = &math_members, .open = arrays.mathMember },
    .{ .name = "time", .members = &time_members },
    .{ .name = "random", .members = &random_members },
    .{ .name = "atexit", .members = &atexit_members },
    .{ .name = "sys", .members = &sys_members },
    .{ .name = "os", .members = &os_members },
    .{ .name = "posix", .members = &posix_members },
    .{ .name = "json", .members = &json_members },
    .{ .name = "threading", .members = &threading_members },
    .{ .name = "queue", .members = &queue_members },
    .{ .name = "copy", .members = &copy_members },
    .{ .name = "collections", .members = &collections_members },
    .{ .name = "secrets", .members = &secrets_members },
    // `logging` is a Python module (stdlib/logging.py).
    .{ .name = "subprocess", .members = &subprocess_members },
    .{ .name = "__zycapi", .members = &capi_members },
    .{ .name = "hashlib", .members = &hashlib_members },
    // `datetime` es un módulo de Python (stdlib/datetime.py) sobre `time`.
    .{ .name = "requests", .members = &requests_members },
    .{ .name = "multiprocessing", .members = &multiprocessing_members },
    .{ .name = "_zyimage", .members = &zyimage_members },
    .{ .name = "_zywindow", .members = &zywindow_members },
    .{ .name = "_zyunicode", .members = &zyunicode_members },
    .{ .name = "_zyzlib", .members = &zyzlib_members },
    .{ .name = "_zybz2", .members = &zybz2_members },
    .{ .name = "_zyframe", .members = &zyframe_members },
    .{ .name = "_zyselect", .members = &zyselect_members },
    .{ .name = "_zysocket", .members = &zysocket_members },
    .{ .name = "_zycodecs", .members = &zycodecs_members },
    .{ .name = "math.random", .members = &[_]Member{}, .open = arrays.randomMember },
    .{ .name = "math.linalg", .members = &[_]Member{}, .open = arrays.linalgMember },
    .{ .name = "math.polynomial", .members = &[_]Member{} },
    .{ .name = "math.polynomial.legendre", .members = &[_]Member{}, .open = arrays.legendreMember },
    // `par(...)` (desugar `parLoops`): los tramos de un bucle paralelo y la
    // identidad de cada reducción.
    .{ .name = "__zypar", .members = &par_members },
    // `zython.lowlevel`: typed pointers (runtime/32_lowlevel.zig). `Ptr[T](...)`
    // and `sizeof(T)` take a type and are rewritten by desugar `lowlevelCalls`.
    .{ .name = "zython", .members = &[_]Member{} },
    .{ .name = "zython.lowlevel", .members = &lowlevel_members },
    // Hand-written GPU kernels (desugar `gpuKernels`, codegen/gpu_kernel.zig).
    .{ .name = "gpu", .members = &gpu_members },
    // `bare` (codegen/rt_bare.zig): only for Zython Core
    // (`--target <arch>-freestanding`).
    .{ .name = "bare", .members = &[_]Member{} },
    .{ .name = "bare.mem", .members = &bare_mem_members },
    .{ .name = "bare.cpu", .members = &bare_cpu_members },
    .{ .name = "bare.atomic", .members = &bare_atomic_members },
    .{ .name = "bare.layout", .members = &bare_layout_members },
    .{ .name = "bare.irq", .members = &bare_irq_members },
    .{ .name = "bare.alloc", .members = &bare_alloc_members },
    .{ .name = "bare.boot", .members = &bare_boot_members },
    .{ .name = "bare.cap", .members = &bare_cap_members },
};

const bare_cap_members = [_]Member{
    o("mint", "__zy_bare_cap_mint", &two_value, "__ZyCap"),
    c("Cap", "__zy_bare_cap_Cap", .str, "\"Cap\""),
};
const cap_methods = [_]ObjMethod{
    .{ .name = "rights", .symbol = "__zy_cap_rights", .ret = .int },
    .{ .name = "has", .symbol = "__zy_cap_has", .args = &one_value, .ret = .bool },
    .{ .name = "derive", .symbol = "__zy_cap_derive", .args = &one_value, .ret = .obj, .obj_type = "__ZyCap" },
    .{ .name = "same", .symbol = "__zy_cap_same", .args = &one_value, .ret = .bool },
};

const bare_boot_members = [_]Member{
    f("uefi_print", "__zy_bare_boot_uefi_print", &one_value, .none),
    f("uefi_wait_key", "__zy_bare_boot_uefi_wait_key", &no_args, .int),
    f("boot_arg", "__zy_bare_boot_boot_arg", &no_args, .int),
    f("uefi_disable_watchdog", "__zy_bare_boot_uefi_disable_watchdog", &no_args, .none),
    f("uefi_alloc_pages", "__zy_bare_boot_uefi_alloc_pages", &one_value, .int),
    f("uefi_alloc_at", "__zy_bare_boot_uefi_alloc_at", &two_value, .int),
    f("uefi_free_pages", "__zy_bare_boot_uefi_free_pages", &two_value, .none),
    f("uefi_gop_mode_count", "__zy_bare_boot_uefi_gop_mode_count", &no_args, .int),
    f("uefi_gop_query_mode", "__zy_bare_boot_uefi_gop_query_mode", &two_value, .bool),
    f("uefi_gop_set_mode", "__zy_bare_boot_uefi_gop_set_mode", &one_value, .bool),
    f("uefi_gop_info", "__zy_bare_boot_uefi_gop_info", &one_value, .bool),
    f("uefi_config_table", "__zy_bare_boot_uefi_config_table", &two_value, .int),
    f("uefi_runtime_services", "__zy_bare_boot_uefi_runtime_services", &no_args, .int),
    f("uefi_load_file", "__zy_bare_boot_uefi_load_file", &two_value, .int),
    f("uefi_exit_boot_services", "__zy_bare_boot_uefi_exit_boot_services", &three_value, .bool),
    c("section", "__zy_bare_boot_section", .str, "\"section\""),
    .{ .name = "multiboot2", .symbol = "__zy_bare_boot_multiboot2", .args = &[_]ArgKind{ .int, .int, .int, .int }, .ret = .none, .arg_names = &.{ "arch", "width", "height", "depth" }, .defaults = &.{ "0", "0", "0", "0" } },
    .{ .name = "limine_base_revision", .symbol = "__zy_bare_boot_limine_base_revision", .args = &[_]ArgKind{.int}, .ret = .int, .arg_names = &.{"revision"}, .defaults = &.{"3"} },
    f("limine_framebuffer", "__zy_bare_boot_limine_framebuffer", &no_args, .int),
    f("limine_memmap", "__zy_bare_boot_limine_memmap", &no_args, .int),
    f("limine_hhdm", "__zy_bare_boot_limine_hhdm", &no_args, .int),
    f("limine_rsdp", "__zy_bare_boot_limine_rsdp", &no_args, .int),
    f("limine_kernel_address", "__zy_bare_boot_limine_kernel_address", &no_args, .int),
    f("limine_module", "__zy_bare_boot_limine_module", &no_args, .int),
    f("limine_mp", "__zy_bare_boot_limine_mp", &no_args, .int),
};

const bare_alloc_members = [_]Member{
    f("set_heap", "__zy_bare_alloc_set_heap", &two_value, .none),
    f("lock_heap", "__zy_bare_alloc_lock_heap", &no_args, .none),
    c("noalloc", "__zy_bare_alloc_noalloc", .str, "\"noalloc\""),
    c("nothrow", "__zy_bare_alloc_nothrow", .str, "\"nothrow\""),
    c("boot_init", "__zy_bare_alloc_boot_init", .str, "\"boot_init\""),
    f("heap_used", "__zy_bare_alloc_heap_used", &no_args, .int),
};

const bare_irq_members = [_]Member{
    c("handler", "__zy_bare_irq_handler", .str, "\"handler\""),
    c("address", "__zy_bare_irq_address", .str, "\"address\""),
    f("set_gate", "__zy_bare_irq_set_gate", &[_]ArgKind{ .value, .value, .value }, .none),
    f("set_gate_ex", "__zy_bare_irq_set_gate_ex", &[_]ArgKind{ .value, .value, .value, .value, .value }, .none),
    f("isr_stub_addr", "__zy_bare_irq_isr_stub_addr", &one_value, .int),
    f("install_isr_table", "__zy_bare_irq_install_isr_table", &two_value, .none),
    f("load_idt", "__zy_bare_irq_load_idt", &two_value, .none),
    f("enable", "__zy_bare_cpu_sti", &no_args, .none),
    f("disable", "__zy_bare_cpu_cli", &no_args, .none),
};

const bare_layout_members = [_]Member{
    c("packed", "__zy_bare_layout_packed", .str, "\"packed\""),
    c("c_layout", "__zy_bare_layout_c_layout", .str, "\"c_layout\""),
    c("c_union", "__zy_bare_layout_c_union", .str, "\"c_union\""),
    c("sizeof", "__zy_bare_layout_sizeof", .str, "\"sizeof\""),
    c("offsetof", "__zy_bare_layout_offsetof", .str, "\"offsetof\""),
    c("Aligned", "__zy_bare_layout_Aligned", .str, "\"Aligned\""),
};

const bare_mem_members = [_]Member{
    f("read8", "__zy_bare_mem_read8", &one_value, .int),
    f("read16", "__zy_bare_mem_read16", &one_value, .int),
    f("read32", "__zy_bare_mem_read32", &one_value, .int),
    f("read64", "__zy_bare_mem_read64", &one_value, .int),
    f("write8", "__zy_bare_mem_write8", &two_value, .none),
    f("write16", "__zy_bare_mem_write16", &two_value, .none),
    f("write32", "__zy_bare_mem_write32", &two_value, .none),
    f("write64", "__zy_bare_mem_write64", &two_value, .none),
    f("mmio_read8", "__zy_bare_mem_mmio_read8", &one_value, .int),
    f("mmio_read16", "__zy_bare_mem_mmio_read16", &one_value, .int),
    f("mmio_read32", "__zy_bare_mem_mmio_read32", &one_value, .int),
    f("mmio_read64", "__zy_bare_mem_mmio_read64", &one_value, .int),
    f("mmio_write8", "__zy_bare_mem_mmio_write8", &two_value, .none),
    f("mmio_write16", "__zy_bare_mem_mmio_write16", &two_value, .none),
    f("mmio_write32", "__zy_bare_mem_mmio_write32", &two_value, .none),
    f("mmio_write64", "__zy_bare_mem_mmio_write64", &two_value, .none),
    f("copy", "__zy_bare_mem_copy", &three_value, .none),
    f("fill", "__zy_bare_mem_fill", &three_value, .none),
    f("fill32", "__zy_bare_mem_fill32", &three_value, .none),
    f("copy32", "__zy_bare_mem_copy32", &three_value, .none),
    f("zero", "__zy_bare_mem_zero", &two_value, .none),
    f("cmp", "__zy_bare_mem_cmp", &three_value, .int),
    f("str_addr", "__zy_bare_mem_str_addr", &one_value, .int),
    f("str_len", "__zy_bare_mem_str_len", &one_value, .int),
    f("str_byte", "__zy_bare_mem_str_byte", &two_value, .int),
};
const bare_cpu_members = [_]Member{
    f("halt", "__zy_bare_cpu_halt", &no_args, .none),
    f("pause", "__zy_bare_cpu_pause", &no_args, .none),
    f("wait", "__zy_bare_cpu_wait", &no_args, .none),
    f("cli", "__zy_bare_cpu_cli", &no_args, .none),
    f("sti", "__zy_bare_cpu_sti", &no_args, .none),
    f("on_panic", "__zy_bare_cpu_on_panic", &one_value, .none),
    f("outb", "__zy_bare_cpu_outb", &two_value, .none),
    f("outw", "__zy_bare_cpu_outw", &two_value, .none),
    f("outl", "__zy_bare_cpu_outl", &two_value, .none),
    f("inb", "__zy_bare_cpu_inb", &one_value, .int),
    f("inw", "__zy_bare_cpu_inw", &one_value, .int),
    f("inl", "__zy_bare_cpu_inl", &one_value, .int),
    f("rdmsr", "__zy_bare_cpu_rdmsr", &one_value, .int),
    f("wrmsr", "__zy_bare_cpu_wrmsr", &two_value, .none),
    f("read_cr0", "__zy_bare_cpu_read_cr0", &no_args, .int),
    f("write_cr0", "__zy_bare_cpu_write_cr0", &one_value, .none),
    f("read_cr2", "__zy_bare_cpu_read_cr2", &no_args, .int),
    f("read_cr3", "__zy_bare_cpu_read_cr3", &no_args, .int),
    f("write_cr3", "__zy_bare_cpu_write_cr3", &one_value, .none),
    f("read_cr4", "__zy_bare_cpu_read_cr4", &no_args, .int),
    f("write_cr4", "__zy_bare_cpu_write_cr4", &one_value, .none),
    f("read_rflags", "__zy_bare_cpu_read_rflags", &no_args, .int),
    f("read_rsp", "__zy_bare_cpu_read_rsp", &no_args, .int),
    f("invlpg", "__zy_bare_cpu_invlpg", &one_value, .none),
    f("lgdt", "__zy_bare_cpu_lgdt", &two_value, .none),
    f("reload_segments", "__zy_bare_cpu_reload_segments", &two_value, .none),
    f("ltr", "__zy_bare_cpu_ltr", &one_value, .none),
    f("lldt", "__zy_bare_cpu_lldt", &one_value, .none),
    f("read_gs_base", "__zy_bare_cpu_read_gs_base", &no_args, .int),
    f("write_gs_base", "__zy_bare_cpu_write_gs_base", &one_value, .none),
    f("write_kernel_gs_base", "__zy_bare_cpu_write_kernel_gs_base", &one_value, .none),
    f("read_fs_base", "__zy_bare_cpu_read_fs_base", &no_args, .int),
    f("write_fs_base", "__zy_bare_cpu_write_fs_base", &one_value, .none),
    f("rdfsbase", "__zy_bare_cpu_rdfsbase", &no_args, .int),
    f("wrfsbase", "__zy_bare_cpu_wrfsbase", &one_value, .none),
    f("rdgsbase", "__zy_bare_cpu_rdgsbase", &no_args, .int),
    f("wrgsbase", "__zy_bare_cpu_wrgsbase", &one_value, .none),
    f("cpuid", "__zy_bare_cpu_cpuid", &three_value, .none),
    f("fxsave", "__zy_bare_cpu_fxsave", &one_value, .none),
    f("fxrstor", "__zy_bare_cpu_fxrstor", &one_value, .none),
    f("fninit", "__zy_bare_cpu_fninit", &no_args, .none),
    f("swapgs", "__zy_bare_cpu_swapgs", &no_args, .none),
    f("stac", "__zy_bare_cpu_stac", &no_args, .none),
    f("clac", "__zy_bare_cpu_clac", &no_args, .none),
    f("xgetbv", "__zy_bare_cpu_xgetbv", &one_value, .int),
    f("xsetbv", "__zy_bare_cpu_xsetbv", &two_value, .none),
    f("xsave", "__zy_bare_cpu_xsave", &two_value, .none),
    f("xsaveopt", "__zy_bare_cpu_xsaveopt", &two_value, .none),
    f("xsaves", "__zy_bare_cpu_xsaves", &two_value, .none),
    f("xrstor", "__zy_bare_cpu_xrstor", &two_value, .none),
    f("xrstors", "__zy_bare_cpu_xrstors", &two_value, .none),
    f("rdpkru", "__zy_bare_cpu_rdpkru", &no_args, .int),
    f("wrpkru", "__zy_bare_cpu_wrpkru", &one_value, .none),
    f("read_dr", "__zy_bare_cpu_read_dr", &one_value, .int),
    f("write_dr", "__zy_bare_cpu_write_dr", &two_value, .none),
    f("rdrand", "__zy_bare_cpu_rdrand", &no_args, .int),
    f("rdseed", "__zy_bare_cpu_rdseed", &no_args, .int),
    f("clflushopt", "__zy_bare_cpu_clflushopt", &one_value, .none),
    f("clwb", "__zy_bare_cpu_clwb", &one_value, .none),
    f("sysenter_init", "__zy_bare_cpu_sysenter_init", &three_value, .none),
    f("cstar_init", "__zy_bare_cpu_cstar_init", &one_value, .none),
    f("monitor", "__zy_bare_cpu_monitor", &three_value, .none),
    f("mwait", "__zy_bare_cpu_mwait", &two_value, .none),
    f("rdpmc", "__zy_bare_cpu_rdpmc", &one_value, .int),
    f("invpcid", "__zy_bare_cpu_invpcid", &two_value, .none),
    f("read_cr8", "__zy_bare_cpu_read_cr8", &no_args, .int),
    f("write_cr8", "__zy_bare_cpu_write_cr8", &one_value, .none),
    f("set_percpu_base", "__zy_bare_cpu_set_percpu_base", &one_value, .none),
    f("get_percpu_base", "__zy_bare_cpu_get_percpu_base", &no_args, .int),
    f("get_percpu_slot", "__zy_bare_cpu_get_percpu_slot", &one_value, .int),
    f("set_percpu_slot", "__zy_bare_cpu_set_percpu_slot", &two_value, .none),
    f("set_percpu_kstack", "__zy_bare_cpu_set_percpu_kstack", &one_value, .none),
    f("percpu_id", "__zy_bare_cpu_percpu_id", &no_args, .int),
    f("set_percpu_id", "__zy_bare_cpu_set_percpu_id", &one_value, .none),
    f("syscall_init", "__zy_bare_cpu_syscall_init", &four_value, .none),
    f("syscall_init_cpu", "__zy_bare_cpu_syscall_init_cpu", &[_]ArgKind{ .value, .value, .value, .value, .value }, .none),
    f("enter_trap_frame", "__zy_bare_cpu_enter_trap_frame", &one_value, .none),
    f("jump_kernel", "__zy_bare_cpu_jump_kernel", &three_value, .none),
    f("cycles", "__zy_bare_cpu_cycles", &no_args, .int),
    f("cache_flush", "__zy_bare_cpu_cache_flush", &one_value, .none),
    f("cache_flush_all", "__zy_bare_cpu_cache_flush_all", &no_args, .none),
    f("current_el", "__zy_bare_cpu_current_el", &no_args, .int),
    f("read_sctlr", "__zy_bare_cpu_read_sctlr", &no_args, .int),
    f("write_sctlr", "__zy_bare_cpu_write_sctlr", &one_value, .none),
    f("read_ttbr0", "__zy_bare_cpu_read_ttbr0", &no_args, .int),
    f("write_ttbr0", "__zy_bare_cpu_write_ttbr0", &one_value, .none),
    f("read_ttbr1", "__zy_bare_cpu_read_ttbr1", &no_args, .int),
    f("write_ttbr1", "__zy_bare_cpu_write_ttbr1", &one_value, .none),
    f("write_vbar", "__zy_bare_cpu_write_vbar", &one_value, .none),
    f("read_tpidr", "__zy_bare_cpu_read_tpidr", &no_args, .int),
    f("write_tpidr", "__zy_bare_cpu_write_tpidr", &one_value, .none),
    f("tlbi_all", "__zy_bare_cpu_tlbi_all", &no_args, .none),
    f("read_satp", "__zy_bare_cpu_read_satp", &no_args, .int),
    f("write_satp", "__zy_bare_cpu_write_satp", &one_value, .none),
};
const order_names = [_][]const u8{ "p", "order" };
const order_names_v = [_][]const u8{ "p", "value", "order" };
const order_default = [_][]const u8{ "", "\"seq_cst\"" };
const order_default_v = [_][]const u8{ "", "", "\"seq_cst\"" };
const bare_atomic_members = [_]Member{
    .{ .name = "load", .symbol = "__zy_bare_atomic_load", .args = &two_value, .ret = .int, .arg_names = &order_names, .defaults = &order_default },
    .{ .name = "store", .symbol = "__zy_bare_atomic_store", .args = &three_value, .ret = .none, .arg_names = &order_names_v, .defaults = &order_default_v },
    .{ .name = "fetch_add", .symbol = "__zy_bare_atomic_fetch_add", .args = &three_value, .ret = .int, .arg_names = &order_names_v, .defaults = &order_default_v },
    .{ .name = "fetch_sub", .symbol = "__zy_bare_atomic_fetch_sub", .args = &three_value, .ret = .int, .arg_names = &order_names_v, .defaults = &order_default_v },
    .{ .name = "fetch_or", .symbol = "__zy_bare_atomic_fetch_or", .args = &three_value, .ret = .int, .arg_names = &order_names_v, .defaults = &order_default_v },
    .{ .name = "fetch_and", .symbol = "__zy_bare_atomic_fetch_and", .args = &three_value, .ret = .int, .arg_names = &order_names_v, .defaults = &order_default_v },
    .{ .name = "exchange", .symbol = "__zy_bare_atomic_exchange", .args = &three_value, .ret = .int, .arg_names = &order_names_v, .defaults = &order_default_v },
    f("cas", "__zy_bare_atomic_cas", &three_value, .bool),
    f("fence", "__zy_bare_atomic_fence", &no_args, .none),
    f("spin_lock", "__zy_bare_atomic_spin_lock", &one_value, .none),
    f("spin_unlock", "__zy_bare_atomic_spin_unlock", &one_value, .none),
    f("seq_write_begin", "__zy_bare_atomic_seq_write_begin", &one_value, .none),
    f("seq_write_end", "__zy_bare_atomic_seq_write_end", &one_value, .none),
    f("seq_read_begin", "__zy_bare_atomic_seq_read_begin", &one_value, .int),
    f("seq_read_retry", "__zy_bare_atomic_seq_read_retry", &two_value, .bool),
};

const ptr_methods = [_]ObjMethod{
    .{ .name = "free", .symbol = "__zy_ptr_free", .ret = .none },
    .{ .name = "address", .symbol = "__zy_ptr_address", .ret = .int },
};

const lowlevel_members = lowlevel_named ++ lowlevel_widths;

/// `i1` ... `i255` and `u1` ... `u255`.
const lowlevel_widths = blk: {
    @setEvalBranchQuota(100000);
    var out: [2 * 255]Member = undefined;
    for (0..255) |k| {
        const n = std.fmt.comptimePrint("{d}", .{k + 1});
        out[2 * k] = c("i" ++ n, "__zy_zython_lowlevel_i" ++ n, .str, "\"i" ++ n ++ "\"");
        out[2 * k + 1] = c("u" ++ n, "__zy_zython_lowlevel_u" ++ n, .str, "\"u" ++ n ++ "\"");
    }
    break :blk out;
};

const lowlevel_named = [_]Member{
    c("Ptr", "__zy_zython_lowlevel_Ptr", .str, "\"Ptr\""),
    c("sizeof", "__zy_zython_lowlevel_sizeof", .str, "\"sizeof\""),
    f("prefetch", "__zy_zython_lowlevel_prefetch", &one_value, .none),
    f("free", "__zy_zython_lowlevel_free", &one_value, .none),
    c("addr", "__zy_zython_lowlevel_addr", .str, "\"addr\""),
    c("asm", "__zy_zython_lowlevel_asm", .str, "\"asm\""),
    c("Vec", "__zy_zython_lowlevel_Vec", .str, "\"Vec\""),
    c("wrap", "__zy_zython_lowlevel_wrap", .str, "\"wrap\""),
    c("Static", "__zy_zython_lowlevel_Static", .str, "\"Static\""),
    c("ThreadLocal", "__zy_zython_lowlevel_ThreadLocal", .str, "\"ThreadLocal\""),
    c("static_range", "__zy_zython_lowlevel_static_range", .str, "\"static_range\""),
    c("select", "__zy_zython_lowlevel_select", .str, "\"select\""),
    // `@noalias` and `@simd` / `simd(range(...))`: what the compiler reads
    // (desugar), C's `restrict` and `#pragma omp simd`.
    c("noalias", "__zy_zython_lowlevel_noalias", .str, "\"noalias\""),
    c("simd", "__zy_zython_lowlevel_simd", .str, "\"simd\""),
    c("checkfree", "__zy_zython_lowlevel_checkfree", .str, "\"checkfree\""),
    // The machine types by name (`Ptr[u8]`, `sizeof(i32)`): `Int[N]`/`UInt[N]`,
    // every width `iN`/`uN` the compiler accepts (1 to 255, see
    // types/names.zig `fixedWidth`) and the floats.
    c("Int", "__zy_zython_lowlevel_Int", .str, "\"Int\""),
    c("UInt", "__zy_zython_lowlevel_UInt", .str, "\"UInt\""),
    c("f32", "__zy_zython_lowlevel_f32", .str, "\"f32\""),
    c("f64", "__zy_zython_lowlevel_f64", .str, "\"f64\""),
};

const gpu_members = [_]Member{
    c("kernel", "__zy_gpu_kernel", .str, "\"kernel\""),
    c("thread", "__zy_gpu_thread", .str, "\"thread\""),
    c("block", "__zy_gpu_block", .str, "\"block\""),
    c("grid", "__zy_gpu_grid", .str, "\"grid\""),
    c("syncthreads", "__zy_gpu_syncthreads", .str, "\"syncthreads\""),
    c("shared", "__zy_gpu_shared", .str, "\"shared\""),
    c("atomic_add", "__zy_gpu_atomic_add", .str, "\"atomic_add\""),
    c("atomic_sub", "__zy_gpu_atomic_sub", .str, "\"atomic_sub\""),
    c("atomic_min", "__zy_gpu_atomic_min", .str, "\"atomic_min\""),
    c("atomic_max", "__zy_gpu_atomic_max", .str, "\"atomic_max\""),
    c("atomic_exchange", "__zy_gpu_atomic_exchange", .str, "\"atomic_exchange\""),
};

const par_members = [_]Member{
    .{ .name = "chunks", .symbol = "__zy_par_chunks", .args = &.{ .value, .value, .value, .value, .value, .value }, .ret = .par_chunks },
    .{ .name = "zero", .symbol = "__zy_par_zero", .args = &.{ .value, .value }, .ret = .same_as_arg0 },
};

pub fn findModule(name: []const u8) ?Module {
    const m = index().modules.get(name) orelse return null;
    return m.*;
}

/// The native module whose flat prefix is `prefix` (`__zy_os_path_` is
/// `os.path`), or null.
pub fn moduleOfPrefix(prefix: []const u8) ?Module {
    if (!std.mem.startsWith(u8, prefix, "__zy_") or !std.mem.endsWith(u8, prefix, "_")) return null;
    const mod = prefix[5 .. prefix.len - 1];
    for (modules) |m| {
        if (m.name.len != mod.len) continue;
        var same = true;
        for (m.name, mod) |x, y| if (x != (if (y == '_' and x == '.') @as(u8, '.') else y)) {
            same = false;
        };
        if (same) return m;
    }
    return null;
}

/// Does the native module `m` have the attribute `name`? Its table, the
/// names of an open module (`math.zeros`), its exceptions (`queue.Empty`)
/// and its submodules (`math.random`). (Its Python complement,
/// `stdlib/_ext/<module>.py`, is the linker's to ask.)
pub fn hasMember(m: Module, name: []const u8) bool {
    for (m.members) |mem| if (std.mem.eql(u8, mem.name, name)) return true;
    if (m.open) |open| if (open(name)) return true;
    for (@import("../excnames.zig").builtin_exc) |be| {
        if (be.name.len == m.name.len + 1 + name.len and std.mem.startsWith(u8, be.name, m.name) and
            be.name[m.name.len] == '.' and std.mem.endsWith(u8, be.name, name)) return true;
    }
    for (modules) |sm| {
        if (sm.name.len == m.name.len + 1 + name.len and std.mem.startsWith(u8, sm.name, m.name) and
            sm.name[m.name.len] == '.' and std.mem.endsWith(u8, sm.name, name)) return true;
    }
    return false;
}

/// `os.unlink` is `__zy_os_` + `unlink` once linked, but its runtime symbol
/// is `__zy_os_remove`: the symbol of the member `name` of the native module
/// whose flat prefix is `prefix`, when it differs from `prefix ++ name`.
pub fn memberSymbol(prefix: []const u8, name: []const u8) ?[]const u8 {
    const m = moduleOfPrefix(prefix) orelse return null;
    for (m.members) |mem| if (std.mem.eql(u8, mem.name, name)) {
        if (mem.attr or mem.value != null) return null;
        return mem.symbol;
    };
    return null;
}

/// The member a flat symbol (`__zy_math_sqrt`) belongs to.
pub fn findSymbol(symbol: []const u8) ?Member {
    const mem = index().symbols.get(symbol) orelse return null;
    return mem.*;
}

/// The native module whose table has `symbol`, and the member's name in it
/// (`__zy_queue_Queue` is `queue`'s `Queue`): its `__module__` and
/// `__name__`.
pub fn ownerOfSymbol(symbol: []const u8) ?struct { module: []const u8, name: []const u8 } {
    for (modules) |m| for (m.members) |mem| if (std.mem.eql(u8, mem.symbol, symbol)) return .{ .module = m.name, .name = mem.name };
    return null;
}

/// The tables above by name, made the first time one is asked (the first
/// of equal names, as a walk of the tables finds it): a compilation asks
/// them for every call and name it types.
const Index = struct {
    symbols: std.StringHashMapUnmanaged(*const Member) = .empty,
    modules: std.StringHashMapUnmanaged(*const Module) = .empty,
    obj_types: std.StringHashMapUnmanaged(*const ObjType) = .empty,
};

var index_built: std.atomic.Value(?*const Index) = .init(null);

fn index() *const Index {
    if (index_built.load(.acquire)) |ix| return ix;
    // (Made by whichever thread asks first; another one asking at the
    // same time makes its own, and one of them is kept.)
    const a = std.heap.page_allocator;
    const ix = a.create(Index) catch @panic("out of memory");
    ix.* = .{};
    for (&modules) |*m| {
        const gm = ix.modules.getOrPut(a, m.name) catch @panic("out of memory");
        if (!gm.found_existing) gm.value_ptr.* = m;
        for (m.members) |*mem| {
            const g = ix.symbols.getOrPut(a, mem.symbol) catch @panic("out of memory");
            if (!g.found_existing) g.value_ptr.* = mem;
        }
    }
    for (&obj_types) |*t| {
        const g = ix.obj_types.getOrPut(a, t.name) catch @panic("out of memory");
        if (!g.found_existing) g.value_ptr.* = t;
    }
    _ = index_built.cmpxchgStrong(null, ix, .acq_rel, .acquire);
    return index_built.load(.acquire).?;
}

pub fn isSymbol(symbol: []const u8) bool {
    return findSymbol(symbol) != null or std.mem.startsWith(u8, symbol, "__zy_math_");
}
