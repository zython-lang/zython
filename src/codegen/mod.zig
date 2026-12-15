//! The code generator (`Codegen`): its state, small helpers and the methods
//! that stay here; the big ones live in `mod/`, statements in `stmt/`, calls
//! in `call/`, the runtime text in `runtime/` and `rt_capi/`.

const std = @import("std");

/// `ZY_ALL_FRAMES`: la pone el CLI al arrancar (ver `cli.run`).
pub var all_frames: bool = false;
/// `--target web`: las funciones marcadas `"js: nombre"` son imports del
/// anfitrión JavaScript. En cualquier otro destino se compila su cuerpo Python.
pub var target_web: bool = false;
/// El ejecutable fusiona varios programas en compartimentos
/// (`zy build a.py b.py`, rt_fusion.zig).
pub var fused: bool = false;
/// `zy build --lib`: a library (`.so`/`.a` and its `.h`) whose `@export`
/// functions are C functions; the module code runs on the first call.
pub var lib_mode: bool = false;
/// Zython Core (`--target <arch>-freestanding`): no operating system, no
/// libc, no collector; the program starts at `_start` (codegen/rt_core.zig).
pub var core_mode: bool = false;
/// `free_threaded = true` in build.zy: run `threading.Thread` as true 1:1 OS
/// threads without holding the GIL (GC allocator still synchronizes safely).
pub var free_threaded: bool = false;
/// `zy build --safe=a,b` (or `--safe` for all): the modules (file stems)
/// whose functions keep Zig's runtime checks (bounds, overflow, null) in an
/// optimized build.
pub var safe_modules: []const []const u8 = &.{};
pub var safe_all: bool = false;

/// Whether the code from file `fid` keeps the runtime checks.
pub fn safeFile(fid: u16) bool {
    if (safe_all) return true;
    if (safe_modules.len == 0) return false;
    const files = @import("../ast.zig").files.items;
    if (fid >= files.len) return false;
    const stem = std.fs.path.stem(files[fid]);
    for (safe_modules) |m| if (std.mem.eql(u8, m, stem)) return true;
    return false;
}
/// `zy dap`: every statement reports its line (and the function's
/// parameters) to the debugger hook `__zy_dbg_line`.
pub var debug_hooks: bool = false;
/// `zy build --pyext`: the CPython extension module's name.
pub var pyext_name: ?[]const u8 = null;
/// The C declarations of the exported functions (written as the `.h`).
pub var lib_header: std.ArrayListUnmanaged(u8) = .empty;
/// Fusión en paralelo (`zy build --parallel a.py b.py`): este programa es un
/// compartimento con su propio runtime (montón y GIL) en su hilo, dentro de
/// un ejecutable que los junta (cli: `fusionParallel`). `comp_index` es su
/// número; el 0 aloja las tablas de canales que comparten todos.
pub var fused_parallel: bool = false;
pub var comp_index: usize = 0;
/// `zy run --memcheck`: 0 = the program as always; 1 = the explicit frees of
/// the runtime do nothing; 2 = a freed block is filled with 0xAA and never
/// reused. The two outputs are compared (cli).
pub var memcheck_mode: u8 = 0;
/// `ZY_SPMD=0`: no transformar bucles en paralelos (spmd.zig), para comparar.
pub var spmd_off: bool = false;
const stdlib = @import("../stdlib/mod.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
// Generator state-machine emission lives in a sibling file; `Codegen`
// delegates to `gen.emitGenerator`. See codegen/generators.zig.
const gen = @import("generators.zig");
// Lambda / closure emission lives in a sibling file; `emitExpr` delegates to
// `lambda.emitLambda`. See codegen/lambda.zig.
const lambda = @import("lambda.zig");
// Collections (list/dict/set literals + comprehensions) live in a sibling
// file; `emitExpr`/`emitCoerced` delegate here. See codegen/collections.zig.
const coll = @import("collections.zig");
// Integer-unboxing analysis: proves which `list` locals can store native i64
// elements. See codegen/unbox.zig.
const unbox = @import("unbox.zig");
// Call emission (method/builtin/constructor calls, args/kwargs/star unpacking)
// lives in a sibling file; `emitExpr` delegates to `call.emitCall`. See
// codegen/call.zig.
const call = @import("call.zig");
// Expression emission (emitExpr, literals, unary/binary ops, slicing,
// f-strings, and numeric coercions) lives in a sibling file; the struct keeps
// thin delegating methods. See codegen/expr.zig.
const expr = @import("expr.zig");
// Statement emission and control flow (emitStmt, emitBlock, emitWith, walrus
// decls, branch-var hoisting, loop-local frees, dict-iteration for-loops) lives
// in a sibling file; the struct keeps thin delegating methods for its entry
// points. See codegen/stmt.zig.
const stmts = @import("stmt.zig");
const inliner = @import("inline.zig");
const valueclass = @import("valueclass.zig");
const unused_consts = @import("unused_consts.zig");
const owned_elems = @import("owned_elems.zig");
const type_names = @import("../types/names.zig");
const owned = @import("owned.zig");
// Class-definition emission (class structs/fields and methods as free
// functions) lives in a sibling file; the struct keeps thin delegating methods
// for its entry points. See codegen/classes.zig.
const classes = @import("classes.zig");
// Exception support (Fase 1): raise/try/except/else/finally, match/case,
// for/while-else, user exceptions, chaining. See codegen/exceptions.zig.
const exceptions = @import("exceptions.zig");
// Named closure struct emission for nested `def`s (Fase 2). See
// codegen/closures.zig.
const closures = @import("closures.zig");
// Speculative native-int clones of pure integer functions (i64 fast path with
// an exact arbitrary-precision fallback). See codegen/fastint.zig.
const fastint = @import("fastint.zig");
const fastu64 = @import("fastu64.zig");
const fastba = @import("fastba.zig");

const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;
const Monomorphizer = mono.Monomorphizer;

pub const CodegenError = error{
    UnresolvedType,
    UnsupportedConstruct,
    OutOfMemory,
};

/// Zig reserved keywords. A Python identifier matching one of these must be
/// escaped as `@"name"` when emitted as a Zig identifier (variable, parameter,
/// field, or struct member).
pub fn isZigKeyword(name: []const u8) bool {
    const kws = [_][]const u8{
        "addrspace", "align",       "allowzero",      "and",      "anyframe",
        "anytype",   "asm",         "async",          "await",    "break",
        "callconv",  "catch",       "comptime",       "const",    "continue",
        "defer",     "else",        "enum",           "errdefer", "error",
        "export",    "extern",      "fn",             "for",      "if",
        "inline",    "linksection", "noalias",        "noinline", "nosuspend",
        "opaque",    "or",          "orelse",         "packed",   "pub",
        "resume",    "return",      "struct",         "suspend",  "switch",
        "test",      "threadlocal", "try",            "type",     "undefined",
        "union",     "unreachable", "usingnamespace", "var",      "volatile",
        "while",
        // En Python `_` es un nombre como cualquier otro (`for _ in range(n)`);
        // en Zig es el descarte y como identificador exige `@"_"`.
        "_",
    };
    for (kws) |kw| {
        if (std.mem.eql(u8, name, kw)) return true;
    }
    return isZigPrimitiveType(name);
}

/// Los nombres de tipo primitivo de Zig (`i0`, `u32`, `f64`, `bool`, ...) no
/// son palabras reservadas, pero declarar una variable con uno de ellos también
/// es un error. En Python `i0` es un nombre corriente —un índice—, así que hay
/// que escaparlo igual.
pub fn isZigPrimitiveType(name: []const u8) bool {
    const fixed = [_][]const u8{
        "bool",         "void",  "noreturn", "anyopaque", "anyerror",
        "comptime_int", "comptime_float",    "isize",     "usize",
        "f16",          "f32",   "f64",      "f80",       "f128",
        "c_char",       "c_short", "c_ushort", "c_int",   "c_uint",
        "c_long",       "c_ulong", "c_longlong", "c_ulonglong", "c_longdouble",
    };
    for (fixed) |k| {
        if (std.mem.eql(u8, name, k)) return true;
    }
    // `i<dígitos>` / `u<dígitos>`: cualquier ancho de entero es un tipo.
    if (name.len < 2) return false;
    if (name[0] != 'i' and name[0] != 'u') return false;
    for (name[1..]) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}

/// A name rebound inside an inner block, and the alias it had before.
pub const BlockAlias = struct { name: []const u8, prev: ?[]const u8, depth: u32 };

/// An imported module's code (modules/mod.zig `marker`): its statements,
/// and the prefix of the package whose code runs first ("" for none).
pub const ModuleBlock = struct {
    prefix: []const u8,
    parent: []const u8,
    stmts: std.ArrayList(*Node) = .empty,
    /// Whether its code can raise (memo of `exceptions.nodeCanRaise`).
    raises: ?bool = null,
};

pub const Codegen = struct {
    arena: std.mem.Allocator,
    store: *TypeStore,
    m: *Monomorphizer,
    out: std.ArrayList(u8),
    /// Los valores por defecto mutables (`memo={}`), uno por parámetro y tipo:
    /// Python los evalúa una vez, al definir la función, y todas las llamadas
    /// comparten el mismo objeto. Se declaran al final del programa.
    dflt_decls: std.ArrayList(u8) = .empty,
    /// The fused array kernels by their text (`arrays.zig` `Fuser.lambda`):
    /// the same kernel is one type, so its runner is compiled once.
    kernel_names: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The dispatch functions of method calls on dynamic values, by their
    /// body (`call/dynamic_calls.zig`, `emitDynObjCall`): one per shape.
    dm_fns: std.StringHashMapUnmanaged([]const u8) = .empty,
    dflt_seen: std.StringHashMapUnmanaged(void) = .empty,
    /// The number of each shared default (its node) in its global's name,
    /// in the order they are first emitted (the same from one build to the
    /// next, as a node's address is not).
    dflt_ids: std.AutoHashMapUnmanaged(*const Node, usize) = .empty,
    /// A call of a closure whose arguments are being emitted: the closure
    /// (its node) and how it is named there, for the defaults it keeps
    /// (`lambda.keepsDefault`, read by `emitParamDefault`).
    dflt_recv: ?struct { node: *const Node, recv: []const u8 } = null,
    /// El struct de cada lambda ya declarada, por su nombre (`__ZyClosureN`).
    lambda_decls: std.StringHashMapUnmanaged([]const u8) = .empty,
    indent: usize = 0,
    needs_alloc: bool = false,
    // Context for emitting `super()` calls: the instance class bound to `self`
    // and the class lexically defining the method currently being emitted.
    cur_self_class: ?[]const u8 = null,
    /// The method being emitted is the version for a receiver of any type
    /// (mono `dynReceiverMethods`): `self` is a `ZyAny`.
    cur_dyn_recv: bool = false,
    cur_method_class: ?[]const u8 = null,
    // Name of the method currently being emitted (unmangled, e.g. "__setattr__").
    // Used to suppress dynamic-attribute hooks inside `__setattr__`/`__getattr__`
    // themselves so that direct field writes/reads do not recurse infinitely.
    cur_method_name: ?[]const u8 = null,
    // Return type of the method/function currently being emitted. Used to decide
    // whether `return self` must dereference the `*Self` receiver to a value.
    cur_ret_type: ?*Type = null,
    /// The `finally` blocks (that cannot be a `defer`) a `return` inside
    /// their `try` runs first, innermost last.
    pending_finally: std.ArrayListUnmanaged([]*Node) = .empty,
    // When emitting a lambda body, the set of captured variable names. Reads of
    // these are rewritten to `self.<name>` so they resolve to struct fields.
    cur_captures: ?*std.StringHashMap(void) = null,
    // El nombre del receptor del struct de un cierre, por el que se leen las
    // capturas: `self` en una función anidada, `__zl` en una lambda (una
    // lambda dentro de un método no puede llamar `self` a su receptor).
    capture_recv: []const u8 = "self",
    // Nombre de Python -> identificador realmente emitido. Vacío casi siempre;
    // se llena cuando un nombre se reasigna con un tipo distinto, que en Zig
    // exige una variable nueva. Vive por función.
    name_alias: std.StringHashMap([]const u8) = undefined,
    /// `for a, b in xs`: how many names each `__unpack_for` item unpacks into.
    unpack_counts: std.StringHashMapUnmanaged(usize) = .empty,
    /// Names rebound with another type inside an inner block (`v = str(v)`
    /// in a loop body): their alias ends with that block.
    block_aliases: std.ArrayListUnmanaged(BlockAlias) = .empty,
    /// The specialization a method call was resolved to, for the keyword
    /// arguments and defaults `emitMethodTailArgs` adds.
    tail_chosen: ?[]const u8 = null,
    /// The parameters the tail arguments go to, when they are not those of
    /// a specialization (a hierarchy's dispatcher, `__ZyPoly_<base>__<m>`).
    tail_params: ?[]const mono.ParamBinding = null,
    // Profundidad de bloque emitido. 1 es el cuerpo de la función; más adentro
    // hay ramas, y ahí no se versiona: las dos asignaciones pueden coexistir en
    // ejecución y harían falta dos declaraciones vivas a la vez.
    block_depth: u32 = 0,
    // Closure types for nested `def`s that were materialized during instance
    // emission, in emission order. Each carries populated capture metadata and
    // drives a named `__ZyClosureN` struct definition (codegen/closures.zig).
    nested_closures: std.ArrayList(*Type) = std.ArrayList(*Type).empty,
    emitted_closure_ids: std.AutoHashMapUnmanaged(usize, void) = .empty,
    // While emitting a generator state machine: the set of local/param names
    // that live as struct fields (read AND written as `self.<name>`), a counter
    // for allocating fresh state numbers, and the state index to resume at when
    // the current loop finishes (for lowering `break`/loop exit).
    cur_gen_fields: ?*std.StringHashMap(void) = null,
    /// The names the generator being emitted declares `global`.
    cur_gen_globals: ?*std.StringHashMap(void) = null,
    /// Los tipos de esos campos (para emitir con la ruta general una sentencia
    /// del generador que no tiene tratamiento propio).
    cur_gen_types: ?*std.StringHashMap(*Type) = null,
    gen_state_counter: u32 = 0,
    // Terminal state index for the generator currently being emitted; `return`
    // and loop completion transition here to yield null forever.
    gen_done_state: u32 = 0,
    /// Inside the body of an `except` of the generator being emitted: what
    /// it handles is its saved `__eval` (a bare `raise` re-raises that).
    gen_handler_depth: u32 = 0,
    // The list of states being built for the current generator, and the id of
    // the state currently being written into (via self.out redirection).
    gen_states: ?*std.ArrayList(gen.GenStateBuf) = null,
    gen_cur: u32 = 0,
    // break/continue targets for the innermost loop in a generator state machine.
    gen_break_state: ?u32 = null,
    gen_continue_state: ?u32 = null,
    // Monotonic counter for generating unique temporary labels/identifiers in
    // emitted Zig (e.g. list-literal backing arrays), to avoid label shadowing
    // when expressions nest.
    tmp_counter: u32 = 0,
    /// Byte offset in `self.out` right after emitting the embedded runtime
    /// prelude (`spokenNames` scans only program-emitted code after this).
    runtime_end: usize = 0,
    /// Profundidad de `callReturnsFreshStr`, que se llama a sí misma a través
    /// de `freshString`: una recursión mutua en el programa no debe colgarla.
    fresh_str_depth: u8 = 0,
    /// Mientras `strEscapesExceptReturn` analiza un nombre, sus `return` no
    /// cuentan como escape: salir por ahí es justo lo que se quiere.
    str_ret_ok: ?[]const u8 = null,
    // While emitting a `__next__` method for the iterator protocol, its return
    // type is lowered to an optional `?T`: `return None` becomes `return null`
    // (signals StopIteration) and value returns coerce to the optional.
    cur_next_optional: bool = false,
    // Counter for naming `yield from` sub-iterator fields (`__yfrom_N`).
    // Reset to 0 at the start of each generator; incremented by collectGenFields
    // and emitGenYieldFrom in lockstep so names always match.
    yfrom_counter: u32 = 0,
    // Names of local variables in the function currently being emitted that have
    // been promoted from boxed `ZyInt` to a native `i128` register accumulator.
    // A variable qualifies only when escape analysis proves it is used solely as
    // a hot integer accumulator (`+=`/`-=`/`*=`, comparisons, return) and never
    // flows into a context needing arbitrary precision. Promoted accumulators do
    // native i128 arithmetic in registers with an overflow guard, eliminating the
    // per-iteration big-int allocation that dominated reduction loops. Repopulated
    // per function in `emitInstance`.
    i128_accs: ?*std.StringHashMap(void) = null,
    /// Names of local boxed-int variables in the current function/method
    /// promoted to raw `u64` registers (codegen/fastu64.zig).
    u64_vars: ?*std.StringHashMap(void) = null,
    // Names of `list` locals whose elements are provably native-safe i64 values
    // (built only from native-safe integers, never crossing a ZyInt boundary).
    // Such lists are emitted as `ZyList(i64)` with native storage/append/reads,
    // eliminating per-element ZyInt boxing (the list_ops hot path). Repopulated
    // per function in `emitInstance` by the unbox analysis.
    native_int_lists: ?*std.StringHashMap(void) = null,
    // Names of `set` locals whose elements are provably native-safe i64 values.
    // Emitted as `ZySet(i64)` with native add/contains/len, eliminating
    // per-element ZyInt boxing. Repopulated per function in `emitInstance`.
    native_int_sets: ?*std.StringHashMap(void) = null,
    // Exception support (Fase 1). `raise_funcs`/`raise_methods` hold the
    // (mangled) names of functions/methods that can raise an exception
    // (transitively), so their Zig signature becomes `__zy_RErr!T` and calls to
    // them are wrapped in `try`. `exc_ids` maps user exception class names to
    // their runtime type id. `cur_can_raise` is true while emitting a body that
    // is itself error-returning. `cur_handler_capture` names the bound exception
    // variable of the innermost active `except ... as e` handler (or null).
    raise_funcs: ?*std.StringHashMap(void) = null,
    /// Los generadores (por `gen_id`) cuyo cuerpo puede lanzar: crearlos no
    /// lanza, recorrerlos sí (`next`, `for`, `list(g)`).
    raise_gens: ?*std.AutoHashMap(usize, void) = null,
    /// La tabla de métodos por nombre incluye todos los métodos (el programa
    /// usa `getattr`): rt_dynmeth.zig.
    dyn_meth_all: bool = false,
    /// Emitting a `@classmethod` (its `cls` is not a variable of the code).
    cur_is_classmethod: bool = false,
    /// The variable of the `for` being emitted already exists outside it.
    loop_capture_shadows: bool = false,
    /// The scope of the block whose branch variables are being hoisted.
    hoist_scope: ?*Scope = null,
    /// Emitiendo el cuerpo de una lambda: ver exceptions.raiseWrap.
    raise_fatal: bool = false,
    /// Emitiendo un nombre estrechado que ya lleva su `.?` (narrowedPayload).
    no_auto_unwrap: bool = false,
    /// The member being emitted is the target of a store (`o.x = v`): not
    /// read, so not checked for being unset (unset_fields.zig `tracked`).
    store_target: bool = false,
    /// Where a container of fixed item types goes into a slot of any type,
    /// by its node (`Node.uid`; the value: its place in the source, to show)
    /// (widen.zig): the monomorphizer gives it items of any type in the next
    /// round.
    widen: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// La sentencia `main()` del nivel del módulo (se emite como la llamada
    /// a `mainImpl` en su sitio: `emitMainInvoke`).
    main_call_stmt: ?*Node = null,
    raise_methods: ?*std.StringHashMap(void) = null,
    /// Por función y método monomorfizado, qué parámetros **se quedan** en
    /// algún sitio que sobrevive a la llamada. Sin esto, pasar un contenedor a
    /// una función cualquiera había que darlo por retenido, que es lo que
    /// impedía liberar `fila` en `for ...: fila = [...]; total += suma(fila)`.
    param_escapes: ?*std.StringHashMap([]bool) = null,
    /// Clases que se emiten como `struct` por valor (ver valueclass.zig).
    value_classes: ?*std.StringHashMap(void) = null,
    /// The instance class names seen in the type store so far, and up to
    /// which item (scanned incrementally: `emitDynObjCall` asks per call).
    store_classes: std.StringHashMapUnmanaged(void) = .empty,
    store_classes_upto: usize = 0,
    /// Qué parámetros de texto se queda cada función, con las reglas de
    /// cadenas (ver `computeStrParamEscapes`).
    str_param_escapes: ?*std.StringHashMap([]bool) = null,
    /// Campos de los que su objeto es el dueño único: al pisarlos se puede
    /// soltar lo que tenían. Ver `owned.zig`.
    owned_fields: ?*std.StringHashMap(void) = null,
    /// Campos `list[str]` dueños de sus elementos (ver owned_elems.zig).
    owned_elems: ?*std.StringHashMap(void) = null,
    /// Locales que se pueden mover a una lista dueña, con el nombre de su
    /// indicador de "movida" (ver `stmt.openMoveFlags`).
    move_flags: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// `if` del primer nivel de la función que se emite, con las variables que
    /// todas sus ramas asignan con una cadena fresca y que se sueltan al salir
    /// de la función (ver `stmt.branchFreshNames`).
    fn_branch_frees: std.AutoHashMapUnmanaged(*Node, [][]const u8) = .empty,
    /// Las variables de módulo que viven como globales de Zig, con su tipo.
    module_scope: ?*Scope = null,
    /// The module variables that are globals of Zig (read by functions, or
    /// every one when a function runs `eval`/`exec` over the globals).
    zig_globals: ?*std.StringHashMap(void) = null,
    /// Las sentencias de nivel de módulo del programa que se emite.
    top_body: ?[]*Node = null,
    /// The code of each imported module (between its markers, modules/mod.zig
    /// `marker`), by prefix: the function that runs it on its first import
    /// (`program.emitModuleInits`).
    module_blocks: std.StringHashMapUnmanaged(*ModuleBlock) = .empty,
    /// Locales de la función que se emite que son dueñas de su valor: todas
    /// sus asignaciones fabrican uno nuevo y no escapa (ver `stmt.ownedLocalOk`).
    owned_locals: std.StringHashMapUnmanaged(void) = .empty,
    /// Values bound to a Python-int local that owns what it holds
    /// (`freshness.ownsBigIntCopying`) that are not newly made (a parameter,
    /// another name, a call whose result may be kept elsewhere): emitted as
    /// a copy of their own (`ZyInt.own`), so freeing the local's old value
    /// never frees someone else's.
    int_clone_values: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    int_clone_skip: ?*Node = null,
    /// Python-int locals of the function being emitted that own their value
    /// and that some `return` gives back: a flag says whether it left that
    /// way (`__mv_<name>`), and if not, leaving the function frees it.
    int_moved_flags: std.StringHashMapUnmanaged(bool) = .empty,
    /// Assignments that declare a local living only in the block they are in
    /// (a `try`'s, a `with`'s, a branch's, at the function's first level),
    /// newly made and kept nowhere: freed when the block is left
    /// (`function_local_frees.collectBlockLocalFrees`).
    block_free_nodes: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Locals of the function being emitted that own a newly built object
    /// and give it away only by `return` (or into the object they are bound
    /// to next, `x = Bin(op, x, y)`): if an exception leaves the function,
    /// what they hold is freed (`errdefer`).
    err_free_names: std.StringHashMapUnmanaged(void) = .empty,
    /// `freshness.intCallee`: the one method of a class by its name
    /// ("class\x00method" → its index among the methods; -1: none usable).
    int_method_idx: std.StringHashMapUnmanaged(i64) = .empty,
    int_method_idx_len: usize = 0,
    /// The call `emitExpr` is emitting with its new-int arguments freed after
    /// it (`expr.emitCallFreeingIntArgs`).
    int_args_skip: ?*Node = null,
    /// `freshness.intCallFresh` / `paramReadsInt` answers, by function (and
    /// parameter); `int_fresh_added`: the ones given while one was still
    /// being worked out.
    int_fresh_cache: std.StringHashMapUnmanaged(bool) = .empty,
    int_fresh_added: std.ArrayListUnmanaged([]const u8) = .empty,
    int_reads_cache: std.StringHashMapUnmanaged(bool) = .empty,
    /// Names declared before the block that binds them whose type is one
    /// class (`blocks_and_hoisting`): a `const` of it, so binding them emits
    /// nothing (their one value is fixed).
    const_class_vars: std.StringHashMapUnmanaged(void) = .empty,
    /// Los locales de la función que se está emitiendo que se liberan al salir
    /// de ella (FASE E, nivel 0).
    fn_free_names: ?*std.StringHashMap(bool) = null,
    /// The text variables of the function being emitted that `+=` grows in
    /// place (strbuild.zig).
    str_caps: ?*std.StringHashMap(void) = null,
    /// Los nombres que el closure que se está emitiendo capturó **por
    /// puntero** (los `nonlocal`). Sus lecturas y escrituras van por `.*`.
    cur_ptr_captures: ?*std.StringHashMap(void) = null,
    /// Nombres de los que una función anidada toma la dirección (`nonlocal`):
    /// su declaración tiene que ser `var`, no `const`.
    addr_taken: std.StringHashMap(void) = undefined,
    /// Variables whose address `addr(x)` takes (`zython.lowlevel`): declared
    /// `var` so the pointer can write them.
    ll_addr: std.StringHashMap(void) = undefined,
    /// The frame buffer the next `Ptr[T].stack(N)` points to (set by the
    /// assignment that holds it).
    ll_stack_buf: ?[]const u8 = null,
    /// Nombres opcionales de los que, en el punto que se está emitiendo, ya
    /// está **demostrado** que no son `None`. Ver `narrowNonNone`.
    narrowed: std.StringHashMap(void) = undefined,
    /// ¿Importa el programa `threading`? Decide si se emite el GIL y los puntos
    /// de cesión en los bucles.
    uses_threading: bool = false,
    /// Solo `multiprocessing.Process` (hilos en Windows): ver `programUsesMpProcess`.
    uses_mp_threads: bool = false,
    /// El programa usa arrays: se emite su runtime y se mira cada expresión.
    uses_arrays: bool = false,
    /// Los parámetros y el cuerpo de la función que se emite (para decidir
    /// `if y is None:` por el tipo, como hizo el monomorfizador).
    cur_params: []const mono.ParamBinding = &.{},
    cur_body: []const *Node = &.{},
    /// Emitting a module's own code (the program's, or a module's init), not
    /// a function's: its names are the module's variables.
    in_module_code: bool = false,
    /// El cuerpo de la función que se está emitiendo (null a nivel de
    /// módulo), para los bucles paralelos automáticos (spmd.zig).
    spmd_fn_body: ?[]const *Node = null,
    /// Bucles ya transformados: al emitir su versión original (la vuelta
    /// atrás) no se vuelven a transformar.
    spmd_done: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Un `if` decidido por el tipo cuya rama viva sale siempre: lo que sigue
    /// en el bloque no se emite (ver `emitBlock`).
    dead_after: bool = false,
    /// The last block emitted stopped at dead code (see `dead_after`).
    last_block_dead: bool = false,
    /// Los trampolines de C que hay que emitir: por cada función pasada como
    /// callback, su especialización y el tipo `Callable` que espera C.
    c_callbacks: std.ArrayListUnmanaged(struct { name: []const u8, spec: []const u8, ty: *Type }) = .empty,
    /// Los argumentos de la llamada a un integrado que los recorre: un
    /// ndarray entre ellos se emite como el slice de sus elementos.
    arr_wrap: []const *Node = &.{},
    /// El argumento de un integrado que recorre (`sum(g)`, `sorted(g)`) que
    /// es un generador: se emite como la lista de lo que produce.
    gen_wrap: ?*Node = null,
    /// The operands of a chained comparison held in temporaries while one
    /// of its links that mono made something else (a dunder call, a raise)
    /// is emitted: each operand node is its temporary.
    chain_temps: std.AutoHashMapUnmanaged(*Node, []const u8) = .empty,
    /// The `in` operation being emitted inside its bridge check
    /// (`expr.emitInBridged`): emitted plainly there.
    bridge_skip: ?*Node = null,
    /// The arguments a call bound when it runs evaluated first, into temps
    /// (`beginBind` with a `**d`: Python's order), by the binding's number;
    /// `endBind` forgets them.
    bind_arg_temps: std.AutoHashMapUnmanaged(u32, []*Node) = .empty,
    exc_ids: ?*std.StringHashMap(u32) = null,
    cur_can_raise: bool = false,
    /// Ver `frameFuncs`.
    frame_funcs: ?*std.StringHashMap(void) = null,
    /// Ver `noteErrNode`.
    err_node: ?*Node = null,
    /// The message for `err_node`, when there is a precise one (a GPU
    /// kernel that cannot run on a GPU says why).
    err_msg: ?[]const u8 = null,
    /// The class whose struct is being emitted (for its fields' options).
    cur_struct_class: ?[]const u8 = null,
    /// Nodes copied by inlining a function (inline.zig): the frames a
    /// traceback shows if they raise.
    inline_chains: std.AutoHashMapUnmanaged(*Node, @import("inline.zig").InlChain) = .empty,
    /// La línea de traza ya fijada antes del bucle que se emite (stmt.zig
    /// `emitStmt`): dentro, las sentencias de esa línea no la repiten.
    at_hoisted: ?usize = null,
    cur_handler_capture: ?[]const u8 = null,
    // Active `try` protected-region context. When non-null, a `raise` or a
    // propagating call inside the protected body sets the flag/id locals and
    // breaks to the body label instead of returning `error.ZyRaise` from the
    // whole function, so the enclosing handler can run.
    cur_try_flag: ?[]const u8 = null,
    cur_try_id: ?[]const u8 = null,
    cur_try_label: ?[]const u8 = null,
    // Name of the boolean local tracking whether the innermost loop was exited
    // via `break` (used to implement Python's `for/while ... else`). Null when
    // the current loop has no `else` clause. Set only while emitting the body of
    // the loop that owns the flag; nested loops clear it for their own bodies.
    cur_loop_broke: ?[]const u8 = null,
    // One-shot handoff: the loop-else wrapper sets this so the very next loop
    // lowering adopts the flag as its own `cur_loop_broke` for its body.
    pending_loop_broke: ?[]const u8 = null,
    // Mangled names of pure integer functions that get a native i64 clone plus
    // an exact fallback (codegen/fastint.zig). Computed once in `emit`.
    fast_funcs: ?*std.StringHashMap(void) = null,
    /// Read-only module-level integer constants (`M = 0xFFFFFFFFFFFFFFFF`, ...).
    module_int_consts: ?*std.StringHashMap(i128) = null,
    /// Mangled names of functions with a native `u64` clone (`<name>__zu`).
    fast_u64_funcs: ?*std.StringHashMap(void) = null,
    /// `queue.Queue(maxsize)` call nodes proven single-producer single-consumer
    /// in-process (lowered to lock-free `__zy_queue_Queue_spsc`).
    spsc_queue_calls: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Mangled names of functions with a native `[]u8` stencil clone (`<name>__zba`).
    fast_ba_funcs: ?*std.StringHashMap(void) = null,
    // Set while emitting the exact (boxed-counter) fallback copy of a
    // `for ... in range()` loop: nested range loops then emit only their exact
    // form, so versioning grows code linearly with nesting depth.
    no_native_iv: bool = false,
    /// `emitRangeNative`: the bounds `__rlo/__rhi/__rst<id>` are already
    /// machine integers (no `.small()`).
    range_machine: bool = false,
    /// `emitAsI64`: the integer is a `Ptr` index (`emitPtrIndex`), whose
    /// i128 arithmetic is checked only in a safe build.
    ptr_index: bool = false,
    // Whether any `except` in the program can catch ZeroDivisionError (it, an
    // ancestor, or a bare `except`). When false, a zero divisor reports the
    // uncaught exception directly and division never makes a function
    // error-returning (see exceptions.nodeCanRaise).
    catches_zde: bool = false,
    /// Funciones donde una excepción de una operación integrada puede llegar
    /// a un `except` (ver `exceptions.computeExcLive`), y si lo que se emite o
    /// analiza ahora es una de ellas.
    exc_live: ?*std.StringHashMap(void) = null,
    cur_exc_live: bool = false,
    analysis_exc_live: bool = false,
    top_exc_live: bool = false,
    /// Igual para `**` con floats, que lanza ZeroDivisionError (`0.0 ** -1`) u
    /// OverflowError (`1e200 ** 2`).
    catches_pow: bool = false,
    /// Bucle especulativo en curso (ver `stmt.specSafe`): nombre de la variable
    /// donde las operaciones que lanzan marcan el fallo en vez de lanzar. El
    /// bucle rápido corre sin comprobar y, si la marca quedó puesta, se repite
    /// entero con el bucle exacto, que lanza en la iteración que toca.
    spec_flag: ?[]const u8 = null,
    /// Un `for` pide que la copia nativa que va a emitir sea especulativa.
    spec_pending: ?u32 = null,
    /// Los nombres de excepción que el programa captura en algún `except`.
    /// Sirve para no propagar lo que nadie puede recoger.
    caught_exc: ?*std.StringHashMap(void) = null,
    /// Attribute names some `del obj.name` deletes (their fields can be gone).
    deleted_attrs: ?*std.StringHashMap(void) = null,
    /// Per class, the fields its objects are born without (unset_fields.zig).
    born_unset: ?*std.StringHashMap(std.StringHashMap(void)) = null,
    // i128 accumulators that the enclosing native range loop version proves
    // cannot overflow, so `+=`/`-=` on them skip the overflow check.
    unchecked_accs: ?*std.StringHashMap(void) = null,
    // Loop variables bound from native-list elements, mapped to the raw i64
    // element they box (read directly in i128 accumulator terms).
    raw_i64_alias: ?*std.StringHashMap([]const u8) = null,
    // Inside the native version of a range loop: lists whose accesses
    // `list[iv]` the loop guard proved in bounds (list name -> counter name).
    // Such accesses skip Python's negative-index/bounds handling.
    bce_lists: ?*std.StringHashMap([]const u8) = null,
    // For those lists, the local holding their backing slice, hoisted out of
    // the loop (the loop cannot resize them).
    bce_slices: ?*std.StringHashMap([]const u8) = null,
    /// Listas de las que un bucle sin llamadas sacó su almacenamiento
    /// (stmt.hoistListSlices): nombre → el slice.
    hoist_slices: ?*std.StringHashMap([]const u8) = null,
    /// Index expressions proven `0 <= idx < len(target)` by difference-constraint
    /// BCE (`codegen/bce.zig`).
    bce_proven_nodes: std.AutoHashMapUnmanaged(*const Node, void) = .empty,
    /// Per-index BCE report entries for `zy check --bce` and `@checkfree`.
    bce_report: std.ArrayListUnmanaged(@import("bce.zig").ReportEntry) = .empty,
    // When the loop iterates the elements themselves (`for (a, b) |x, y|`),
    // the capture that stands for `list[iv]`. A written list's capture is a
    // pointer, so the element is `name.*`.
    bce_captures: ?*std.StringHashMap([]const u8) = null,
    // A `while v < e: ...; v += s` loop lowered to a range loop: the Python
    // variable the loop counter's final value is written back to. Consumed
    // (and cleared) by the next emitRangeFor.
    range_writeback: ?[]const u8 = null,
    // Set while emitting the generic form of a counted while loop.
    no_counted_while: bool = false,
    // Write-back variable of the range loop currently being emitted.
    cur_writeback: ?[]const u8 = null,
    /// Source file name, used for the traceback of an uncaught exception.
    src_file: []const u8 = "",
    /// True while emitting a function that keeps a traceback frame.
    cur_has_frame: bool = false,
    /// The constant holding where the current function's frame keeps its
    /// line (`__zy_push` gives it): each line is one store through it.
    /// Null where none is in scope (`__zy_at`).
    cur_line_var: ?[]const u8 = null,
    line_var_n: u32 = 0,

    pub fn init(arena: std.mem.Allocator, store: *TypeStore, m: *Monomorphizer) Codegen {
        return .{
            .arena = arena,
            .store = store,
            .m = m,
            .out = std.ArrayList(u8).empty,
            .name_alias = std.StringHashMap([]const u8).init(arena),
            .addr_taken = std.StringHashMap(void).init(arena),
            .ll_addr = std.StringHashMap(void).init(arena),
            .narrowed = std.StringHashMap(void).init(arena),
        };
    }

    pub fn w(self: *Codegen, comptime fmt: []const u8, args: anytype) !void {
        const s = try std.fmt.allocPrint(self.arena, fmt, args);
        try self.out.appendSlice(self.arena, s);
    }

    pub fn ws(self: *Codegen, s: []const u8) !void {
        try self.out.appendSlice(self.arena, s);
    }

    pub fn writeIndent(self: *Codegen) !void {
        var i: usize = 0;
        while (i < self.indent) : (i += 1) {
            try self.ws("    ");
        }
    }

    /// Pushes the traceback frame of the function being written (`file`:
    /// an imported module's) and keeps where its line goes in a constant
    /// of its own (`cur_line_var`; the caller restores the one before).
    pub fn emitFramePush(self: *Codegen, name: []const u8, file: ?[]const u8) !void {
        if (core_mode) {
            self.cur_line_var = null;
            return;
        }
        self.line_var_n += 1;
        const v = try std.fmt.allocPrint(self.arena, "__zy_ln{d}", .{self.line_var_n});
        try self.writeIndent();
        if (file) |f| {
            try self.w("const {s} = __zy_push_f(\"{s}\", \"{f}\");\n", .{ v, name, std.zig.fmtString(f) });
        } else try self.w("const {s} = __zy_push(\"{s}\");\n", .{ v, name });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{v});
        self.cur_line_var = v;
    }

    /// The traceback line of the current frame set to `line`, as an
    /// expression: one store where the frame's line is (`cur_line_var`),
    /// `__zy_at` where that is not in scope.
    pub fn writeAtExpr(self: *Codegen, line: usize) !void {
        if (core_mode) {
            try self.ws("__zy_at(0)");
            return;
        }
        if (self.cur_line_var) |v| try self.w("{s}.* = {d}", .{ v, line }) else try self.w("__zy_at({d})", .{line});
    }
    /// The same as a statement, on its own line.
    pub fn writeAt(self: *Codegen, line: usize) !void {
        if (core_mode) return;
        try self.writeIndent();
        try self.writeAtExpr(line);
        try self.ws(";\n");
    }

    /// Map a Python identifier to a valid Zig identifier. Names that collide
    /// with Zig keywords (e.g. `fn`, `var`, `error`, `type`) are escaped using
    /// Zig's `@"..."` syntax so they can be used as variable, parameter, field,
    /// and struct-member names in the generated code.
    ///
    /// Es además el único punto por el que sale un nombre al código generado, y
    /// por eso resuelve antes el alias (ver `name_alias`): un nombre de Python
    /// se puede reatar a un valor de otro tipo, y un identificador de Zig no.
    /// El nombre de un **campo** en el Zig generado. No pasa por los alias
    /// —un campo no se reata como una variable— pero sí tiene que escapar las
    /// palabras reservadas de Zig: un `self.align` o un `self.error` son
    /// nombres perfectamente normales en Python.
    pub fn fieldIdent(self: *Codegen, name: []const u8) ![]const u8 {
        if (!isZigKeyword(name)) return name;
        return std.fmt.allocPrint(self.arena, "@\"{s}\"", .{name});
    }

    pub fn sanitizeIdent(self: *Codegen, name: []const u8) ![]const u8 {
        const real = if (self.name_alias.get(name)) |a| a else name;
        // A declaration of the generated program itself (`pub fn main`, the
        // root `panic`, `std`, two of the runtime's): a local of that name
        // would shadow it, which Zig rejects even as `@"main"`.
        for ([_][]const u8{ "main", "panic", "std", "isStringType", "_ZySeqIter" }) |d| if (std.mem.eql(u8, real, d))
            return std.fmt.allocPrint(self.arena, "{s}__zy", .{real});
        if (!isZigKeyword(real)) return real;
        return std.fmt.allocPrint(self.arena, "@\"{s}\"", .{real});
    }

    /// Copia del mapa de alias, para restaurarlo al salir de un ámbito que
    /// introduce nombres propios (el cuerpo de una comprehension).
    pub fn snapshotAliases(self: *Codegen) !std.StringHashMap([]const u8) {
        return self.name_alias.clone();
    }

    pub fn restoreAliases(self: *Codegen, saved: std.StringHashMap([]const u8)) void {
        self.name_alias.deinit();
        self.name_alias = saved;
    }

    /// Reata `name` a un identificador nuevo a partir de aquí. Lo usa la
    /// reasignación con otro tipo: en Python la variable anterior deja de ser
    /// alcanzable, así que en Zig basta con declarar otra al lado.
    pub fn freshName(self: *Codegen, name: []const u8) ![]const u8 {
        const base = try self.sanitizeIdent(name);
        _ = base;
        const v = try std.fmt.allocPrint(self.arena, "{s}__v{d}", .{ name, self.tmp_counter });
        self.tmp_counter += 1;
        return v;
    }

    pub fn typeOf(self: *Codegen, node: *Node) ?*Type {
        if (node.type_id == 0) return null;
        if (node.type_id - 1 >= self.store.types.items.len) return null;
        return self.store.types.items[node.type_id - 1];
    }

    /// The user method specialization a node runs, as the monomorphizer
    /// chose it (`Node.target`). A node it never resolved is a compiler bug,
    /// reported at the node instead of guessed here.
    pub fn targetOf(self: *Codegen, node: *const Node) CodegenError![]const u8 {
        if (node.target) |t| return t;
        self.err_msg = "internal: no method specialization recorded for this call";
        self.noteErrNode(@constCast(node));
        return CodegenError.UnsupportedConstruct;
    }

    /// Whether a node has a boxed (arbitrary-precision ZyInt) integer type.
    pub fn nodeIsBoxedInt(self: *Codegen, node: *Node) bool {
        const t = self.typeOf(node) orelse return false;
        return t.kind == .int and t.int.boxed;
    }

    pub fn typeIsBoxedInt(t: ?*Type) bool {
        if (t) |ty| return ty.kind == .int and ty.int.boxed;
        return false;
    }

    /// If accessing `target.name` resolves to a class variable, return the
    /// class that owns it (walking base classes); otherwise null. A class
    /// variable is reached either through a class reference (`Class.attr`) or
    /// through an instance (`self.attr` / `obj.attr`) when `name` is not an
    /// instance field shadowing it. The owning class's emitted global is
    /// `Owner_name`.
    /// ¿Es `target.name` un atributo que la clase no declara (ni campo, ni
    /// variable de clase, ni método)? Entonces es propio del objeto y vive en
    /// la tabla del runtime (`__ZyXattr`): `obj.nuevo = v`, como en Python.
    pub fn isXattr(self: *Codegen, target: *Node, name: []const u8) bool {
        const t0 = self.typeOf(target) orelse return false;
        // An object that may be None (`result = None`, then an object): its
        // class's (the None raises when the attribute is used).
        const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
        if (t.kind != .instance or t.is_class_ref or t.is_polymorphic) return false;
        if (!self.m.classes.contains(t.class_name)) return false;
        if (self.m.fieldType(t.class_name, name) != null) return false;
        if (self.m.classMethod(t.class_name, name) != null) return false;
        if (self.classVarOwner(target, name) != null) return false;
        if (std.mem.eql(u8, name, "__dict__") or std.mem.eql(u8, name, "__class__")) return false;
        // An exception has the attributes `BaseException` declares; any
        // other is the object's own, as for every class (`err.code = v`).
        if (@import("exceptions.zig").isExceptionClass(self, t.class_name)) {
            const base_exc_attrs = [_][]const u8{ "args", "__cause__", "__context__", "__suppress_context__", "__traceback__", "__notes__", "add_note", "with_traceback" };
            for (base_exc_attrs) |b| if (std.mem.eql(u8, name, b)) return false;
        }
        return true;
    }

    /// The class of the object `target` names (through an optional).
    pub fn objClassName(self: *Codegen, target: *Node) []const u8 {
        const t0 = self.typeOf(target) orelse return "";
        const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
        return t.class_name;
    }

    /// The object `target` names, for its attribute `name`: through an
    /// optional, its value, or Python's AttributeError on None (`notnone`).
    pub fn emitObjTarget(self: *Codegen, target: *Node, name: []const u8, line: usize, scope: *Scope) CodegenError!void {
        const t = self.typeOf(target);
        if (t == null or t.?.kind != .optional) return self.emitExpr(target, scope);
        const can_raise = self.cur_can_raise or self.cur_try_label != null;
        const wrap: @import("exceptions.zig").RaiseWrap = if (can_raise) try @import("exceptions.zig").raiseWrap(self) else .{};
        try self.ws("(");
        try self.ws(wrap.prefix);
        try self.ws(if (can_raise) "__zy_notnone(" else "__zy_notnone_fatal(");
        try self.emitExpr(target, scope);
        try self.w(", \"{s}\", \"{s}\", {d})", .{ name, self.src_file, line });
        try self.ws(wrap.suffix);
        try self.ws(")");
    }

    pub fn classVarOwner(self: *Codegen, target: *Node, name: []const u8) ?[]const u8 {
        const tt0 = self.typeOf(target) orelse return null;
        // An optional object: the class variable of its class.
        const tt = if (tt0.kind == .optional and tt0.elem != null) tt0.elem.? else tt0;
        if (tt.kind != .instance) return null;
        // Through an instance: an instance field of the same name shadows the
        // class variable (Python semantics), so defer to normal field access.
        if (!tt.is_class_ref) {
            if (self.m.class_fields.get(tt.class_name)) |fm| {
                if (fm.contains(name)) return null;
            }
        }
        // Walk the class and all its bases (in order) for the class variable.
        return self.classVarIn(tt.class_name, name);
    }

    /// Is `target.name`, with `target` a class of the program, a class
    /// attribute that lives in a namespace when the program runs (mono
    /// `class_ns_names`): read along the MRO then (`__zy_class_getattr_try`)
    /// rather than as a variable. So is a name no class of its MRO declares
    /// (its AttributeError comes from there).
    pub fn classAttrAtRuntime(self: *Codegen, target: *Node, name: []const u8) bool {
        const tt = self.typeOf(target) orelse return false;
        if (tt.kind != .instance or !tt.is_class_ref or !self.m.classes.contains(tt.class_name)) return false;
        if (self.m.isClassAttrMutated(tt.class_name, name)) return true;
        if (self.m.classMethod(tt.class_name, name) != null) return false;
        const ns = self.classNsName(tt.class_name, name);
        if (self.classVarOwner(target, name)) |owner| return ns and !std.mem.eql(u8, owner, tt.class_name);
        const dunder = std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__");
        return ns or !dunder;
    }

    /// Is `obj.name`, with `obj` an object of a class of the program and
    /// `name` a class variable/method/property that may be dynamically mutated
    /// on its class or shadowed on the instance: read along the MRO then
    /// (`__zy_obj_class_getattr_try`) with full Python descriptor precedence.
    pub fn objClassAttrAtRuntime(self: *Codegen, target: *Node, name: []const u8) bool {
        const t0 = self.typeOf(target) orelse return false;
        const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
        if (t.kind != .instance or t.is_class_ref or !self.m.classes.contains(t.class_name)) return false;
        if (self.m.isClassAttrMutated(t.class_name, "__getattribute__")) return true;
        // For a known instance struct field (`self.x`), ONLY a dynamically
        // installed data descriptor (`property`, `__set__`/`__delete__`) can
        // beat the instance's own field in Python's data model.
        if (self.m.fieldType(t.class_name, name) != null) {
            return self.m.isDataDescrMutated(t.class_name, name);
        }
        if (self.m.isMethodMutated(t.class_name, name, false, t.is_polymorphic)) return true;
        if (self.m.isClassAttrMutated(t.class_name, "__getattr__")) return true;
        if (!self.classNsName(t.class_name, name)) return false;
        const owner = self.classVarOwner(target, name) orelse return false;
        return !std.mem.eql(u8, owner, t.class_name);
    }

    /// May class `cn` find `name` in a namespace along its MRO when the
    /// program runs: a name the program gives a class then (mono
    /// `class_ns_names`), or any name, when a class of its MRO gets a store
    /// by a name known only then (`class_setattr_any`)?
    pub fn classNsName(self: *Codegen, cn: []const u8, name: []const u8) bool {
        if (self.m.isClassAttrMutated(cn, name)) return true;
        if (self.m.class_ns_names.contains(name)) return true;
        if (self.m.class_setattr_any.count() == 0) return false;
        for (self.m.mro(cn)) |c| if (self.m.class_setattr_any.contains(c)) return true;
        return false;
    }

    /// May an object of class `cn` hold a value of its own for the class
    /// variable `name` (mono `own_class_vars`)? Then reading it through the
    /// object looks at the object first, as Python's lookup does.
    pub fn objMayOwnClassVar(self: *Codegen, cn: []const u8, name: []const u8) bool {
        const ocv = &self.m.own_class_vars;
        if (ocv.contains("*")) return true;
        for (self.m.mro(cn)) |c| {
            if (ocv.contains(c)) return true;
            const key = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ c, name }) catch return true;
            if (ocv.contains(key)) return true;
        }
        return false;
    }

    /// The class of `cn`'s MRO that declares the class variable (as the
    /// monomorphizer's `classVarMap`).
    pub fn classVarIn(self: *Codegen, cn: []const u8, name: []const u8) ?[]const u8 {
        for (self.m.mro(cn)) |c| if (self.m.class_vars.get(c)) |cvm| {
            if (cvm.contains(name)) return c;
        };
        return null;
    }

    /// The Python-visible name of a user symbol. Top-level names are emitted
    /// with a `zy_` prefix (and a module prefix for imported modules) so they
    /// cannot collide with the generated runtime; error messages, `repr` and
    /// `type(x)` must show the original name.
    pub fn displayName(name: []const u8) []const u8 {
        return ast.displayName(name);
    }

    /// True when the class (or any ancestor in its MRO) defines the named
    /// dunder method (e.g. `__getattr__` / `__setattr__`). Used to decide
    /// whether attribute access must route through a dynamic-attribute hook.
    pub fn classDefinesDunder(self: *Codegen, class_name: []const u8, dunder: []const u8) bool {
        return self.m.classMethod(class_name, dunder) != null;
    }

    /// True when `name` is a statically known attribute of an instance of
    /// `class_name`: an instance field, a class variable, a @property, or a
    /// method, searching the class and its base chain. Names that are NOT
    /// known are the ones eligible for a `__getattr__` fallback (mirroring
    /// Python, where `__getattr__` runs only when normal lookup fails).
    pub fn isKnownAttr(self: *Codegen, class_name: []const u8, name: []const u8) bool {
        var cur: ?[]const u8 = class_name;
        var guard: usize = 0;
        while (cur) |cn| {
            if (guard > 64) break;
            guard += 1;
            if (self.m.class_fields.get(cn)) |fm| {
                if (fm.contains(name)) return true;
            }
            if (self.m.class_vars.get(cn)) |cvm| {
                if (cvm.contains(name)) return true;
            }
            if (self.m.classes.get(cn)) |cnode| {
                for (cnode.data.class_def.methods) |m| {
                    if (std.mem.eql(u8, m.data.function_def.name, name)) return true;
                }
                cur = cnode.data.class_def.base;
            } else cur = null;
        }
        return false;
    }

    /// True when a binary arithmetic op mixes a float operand with a
    /// non-float numeric one (int/bool), so both sides must be promoted to f64.
    pub fn binMixedFloat(lt: ?*Type, rt: ?*Type) bool {
        const lf = lt != null and lt.?.kind == .float;
        const rf = rt != null and rt.?.kind == .float;
        if (!lf and !rf) return false;
        const lnum = lt != null and (lt.?.kind == .float or lt.?.kind == .int or lt.?.kind == .bool);
        const rnum = rt != null and (rt.?.kind == .float or rt.?.kind == .int or rt.?.kind == .bool);
        return lnum and rnum;
    }

    // Class-definition emission (emitClassStruct/emitClassFields/emitOneField/
    // fieldTypeName/emitMethod) moved to codegen/classes.zig (Fase 0 0.2). The
    // struct keeps thin delegating methods for the entry points called by `emit`.
    pub fn emitClassStruct(self: *Codegen, class_name: []const u8) CodegenError!void {
        return classes.emitClassStruct(self, class_name);
    }

    pub fn emitMethod(self: *Codegen, mi: mono.MethodInstance) CodegenError!void {
        return classes.emitMethod(self, mi);
    }

    pub fn emitPolyBox(self: *Codegen, base: []const u8, e: *Node, scope: *Scope) CodegenError!void {
        return classes.emitPolyBox(self, base, e, scope);
    }

    pub fn emitPolyUnions(self: *Codegen) CodegenError!void {
        return classes.emitPolyUnions(self);
    }

    // ====================================================================
    // Generator lowering: a generator function becomes a resumable
    // state-machine struct with a `next()` method, plus an init function that
    // constructs it with the call arguments. Locals and params live as struct
    // fields so they survive across `yield` suspensions. Control flow (loops,
    // ifs) that contains a `yield` is lowered to numbered states connected with
    // Zig's labeled `switch`/`continue :sm <state>`; the value of each `yield`
    // is returned from `next()`, and execution resumes at the following state.
    // ====================================================================

    // Statement emission (emitStmt + emitWith/emitWalrusDecls/emitBlock/
    // emitBlockWithGlobals/hoistBranchVars/collectBranchFirstAssigns/
    // collectGlobalNames/emitLoopLocalFrees/tryEmitDictIterFor) moved to
    // codegen/stmt.zig (Fase 0 0.2). The struct keeps thin delegating methods so
    // existing call sites keep working.
    pub fn emitStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return stmts.emitStmt(self, node, scope);
    }

    pub fn emitBlock(self: *Codegen, body: []*Node, scope: *Scope) CodegenError!void {
        return stmts.emitBlock(self, body, scope);
    }

    pub fn emitBlockWithGlobals(self: *Codegen, body: []*Node, scope: *Scope, global_names: *std.StringHashMap(void)) CodegenError!void {
        return stmts.emitBlockWithGlobals(self, body, scope, global_names);
    }

    pub fn collectGlobalNames(self: *Codegen, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
        return stmts.collectGlobalNames(self, body, out);
    }

    /// Magnitude bound, in bits, of a native `range` counter: the native loop
    /// version only runs when every range() argument satisfies |v| < 2^29.
    /// 29 y no 31: con dos contadores, `(i + j) * (i + j + 1) // 2 + i + 1`
    /// —el índice de una matriz triangular, el caso típico— tiene que caber en
    /// 63 bits según la cota de `nativeBits`, y con 31 el bucle entero caía a
    /// `ZyInt`. Un rango de más de 2^29 (536 millones) sigue siendo correcto
    /// por el camino exacto. Pendiente: evaluar en i128 lo que no quepa en i64
    /// en vez de rendirse, y este límite podría volver a 31.
    pub const native_iv_bits: u32 = 29;
    /// La cota que `nativeBits` da a un contador. Solo la sube, mientras
    /// analiza y emite su bucle, una reducción cuya guarda comprueba esa cota
    /// (`sum` sobre `range`, collections.emitCompRangeSplit); subirla nunca
    /// es inseguro para los otros contadores, que ya cumplen la menor.
    pub var iv_bits: u32 = native_iv_bits;

    // Expression emission (emitExpr + literals/unary/binary/slice/f-strings and
    // the numeric coercions emitAsF64/emitAsI64/emitAsI128/emitAsZyInt/
    // emitCoerced) moved to codegen/expr.zig (Fase 0 0.2). The struct keeps thin
    // delegating methods so existing `self.emitExpr(...)` call sites keep working.
    pub fn emitExpr(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitExpr(self, node, scope) catch |e| {
            self.noteErrNode(node);
            return e;
        };
    }

    /// El nodo más interno donde falló la generación, para que el error diga
    /// qué construcción y dónde (antes: "code generation failed:
    /// UnsupportedConstruct", sin línea).
    pub fn noteErrNode(self: *Codegen, node: *Node) void {
        if (self.err_node != null or node.line == 0) return;
        self.err_node = node;
    }

    /// Emit a condition expression lowered to a Zig `bool` (Python truthiness).
    pub fn emitTruthy(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitTruthy(self, node, scope);
    }

    /// Emit `isinstance(obj, Cls)` resolved statically to a bool literal.
    pub fn emitIsInstance(self: *Codegen, obj: *Node, cls_node: *Node, scope: *Scope) CodegenError!void {
        return call.emitIsInstance(self, obj, cls_node, scope);
    }

    /// Emit `issubclass(A, B)` resolved statically to a bool literal.
    pub fn emitIsSubclass(self: *Codegen, a_node: *Node, b_node: *Node, scope: *Scope) CodegenError!void {
        return call.emitIsSubclass(self, a_node, b_node, scope);
    }

    pub fn isNarrowed(self: *Codegen, name: []const u8) bool {
        return self.narrowed.contains(name);
    }

    pub fn isCaptured(self: *Codegen, name: []const u8) bool {
        const caps = self.cur_captures orelse return false;
        return caps.contains(name);
    }

    pub fn captureIsPtr(self: *Codegen, name: []const u8) bool {
        const caps = self.cur_ptr_captures orelse return false;
        return caps.contains(name);
    }

    pub fn emitTypeOf(self: *Codegen, obj: *Node, scope: *Scope) CodegenError!void {
        return call.emitTypeOf(self, obj, scope);
    }

    pub fn emitStringLiteral(self: *Codegen, value: []const u8) CodegenError!void {
        return expr.emitStringLiteral(self, value);
    }

    /// Whether a call expression has void result (builtin like print, or a
    /// user function specialized to void).
    pub fn callIsVoid(self: *Codegen, e: *Node) bool {
        if (e.kind != .call) return false;
        // `g.send(v)` / `g.throw(E)` of a generator that yields None: still
        // the optional the generator hands back.
        if (e.data.call.callee.kind == .member) {
            const mn = e.data.call.callee.data.member.name;
            if (std.mem.eql(u8, mn, "send") or std.mem.eql(u8, mn, "throw")) if (self.typeOf(e.data.call.callee.data.member.target)) |rt| if (rt.kind == .generator) return false;
        }
        const t = self.typeOf(e);
        if (t) |ty| {
            return ty.kind == .void;
        }
        return false;
    }

    // Lambda / closure emission moved to codegen/lambda.zig (Fase 0).

    /// True when an expression is a `super(...)` call.
    pub fn isSuperCallNode(node: *Node) bool {
        return node.kind == .call and node.data.call.callee.kind == .identifier and
            std.mem.eql(u8, node.data.call.callee.data.identifier.name, "super");
    }

    /// True when an expression is the bare `self` receiver, which inside a
    /// method body is already a `*Class` pointer.
    pub fn isSelfNode(node: *Node) bool {
        return node.kind == .identifier and std.mem.eql(u8, node.data.identifier.name, "self");
    }

    /// Emit a receiver as a `*Class` pointer for a method/property/dunder call.
    /// When the receiver is already a pointer (the `self` parameter), it is
    /// emitted as-is; otherwise its address is taken via `@constCast(&recv)`
    /// so const locals can still call mutating methods. Pair with
    /// `emitReceiverPtrClose` to balance the parentheses.
    /// El receptor de un método. Una instancia ya es un puntero al objeto, así
    /// que se pasa tal cual: tomar su dirección daría un puntero al puntero. Un
    /// valor polimórfico sí es un valor (el union), y el despachador lo recibe
    /// por puntero.
    pub fn emitReceiverPtr(self: *Codegen, recv: *Node, scope: *Scope) CodegenError!void {
        const ty = self.typeOf(recv);
        if (classes.polyOf(ty) != null) {
            try self.ws("@constCast(&");
            // (One that may be None: what it holds.)
            const opt = ty.?.kind == .optional;
            if (opt) try self.ws("(");
            try self.emitExpr(recv, scope);
            if (opt) try self.ws(").?");
            try self.ws(")");
            return;
        }
        // A name proven not None here (`narrowNonNone`): what it holds.
        if (ty != null and ty.?.kind == .optional and recv.kind == .identifier and self.isNarrowed(recv.data.identifier.name)) {
            try self.emitExpr(recv, scope);
            try self.ws(".?");
            return;
        }
        // En el `__init__` de una clase por valor `self` es un puntero, y sus
        // otros métodos reciben el valor.
        if (recv.kind == .identifier and std.mem.eql(u8, recv.data.identifier.name, "self") and
            ty != null and ty.?.kind == .instance and classes.isValueClass(self, ty.?.class_name) and
            self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__init__"))
        {
            try self.ws("self.*");
            return;
        }
        try self.emitExpr(recv, scope);
    }

    // Call emission (emitCall / emitCollectionMethod / emitListBuiltin /
    // emitConstructor / emitPrint) moved to codegen/call.zig (Fase 0 0.2).

    /// Emit an operand coerced to a ZyInt value (boxing native ints/literals).
    pub fn emitAsZyInt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitAsZyInt(self, node, scope);
    }

    /// Emit a binary operation. Several Python operators have no direct Zig
    /// equivalent and are emitted as calls into the generated runtime (`__zy`).
    pub fn emitBinary(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitBinary(self, node, scope);
    }

    /// Emit `node`'s value coerced to a target variable type. Handles the
    /// promotions allowed by the type checker's `unifyAssign`:
    ///   - assigning a boxed int where an f64 (or ?f64) is expected -> toF64
    /// For optionals, assigning a concrete `T` to a `?T` is left to Zig's
    /// implicit wrapping; only the payload's numeric coercion needs handling.
    pub fn emitCoerced(self: *Codegen, node: *Node, target: ?*Type, scope: *Scope) CodegenError!void {
        return expr.emitCoerced(self, node, target, scope);
    }

    /// Emit an operand coerced to f64 (for true division / float ops).
    pub fn emitAsF64(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitAsF64(self, node, scope);
    }

    /// Emit an operand coerced to a native i64 (for range bounds / indices).
    pub fn emitAsI64(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitAsI64(self, node, scope);
    }

    /// Emit an expression evaluated entirely in native i128, used for promoted
    /// accumulator arithmetic. See codegen/expr.zig.
    pub fn emitAsI128(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
        return expr.emitAsI128(self, node, scope);
    }

    // List/dict/set literals and comprehensions moved to codegen/collections.zig (Fase 0).

    // ── Methods that live in `mod/` ──
    // program.zig
    pub const emit = @import("mod/program.zig").emit;
    pub const programUsesAlloc = @import("mod/program.zig").programUsesAlloc;
    pub const bodyHasList = @import("mod/program.zig").bodyHasList;
    pub const nodeHasList = @import("mod/program.zig").nodeHasList;
    pub const emitEvalTable = @import("mod/program.zig").emitEvalTable;
    pub const evalParamOk = @import("mod/program.zig").evalParamOk;
    pub const evalRetOk = @import("mod/program.zig").evalRetOk;
    pub const collectStrings = @import("mod/program.zig").collectStrings;
    pub const programCallsNamed = @import("mod/program.zig").programCallsNamed;
    pub const programUsesEval = @import("mod/program.zig").programUsesEval;
    pub const programUsesMpProcess = @import("mod/program.zig").programUsesMpProcess;
    pub const programUsesThreading = @import("mod/program.zig").programUsesThreading;
    pub const emitMainInvoke = @import("mod/program.zig").emitMainInvoke;
    pub const frameFuncs = @import("mod/program.zig").frameFuncs;
    pub const bodyDivides = @import("mod/program.zig").bodyDivides;
    pub const stmtDivides = @import("mod/program.zig").stmtDivides;
    pub const exprDivides = @import("mod/program.zig").exprDivides;
    // functions.zig
    pub const emitInstance = @import("mod/functions.zig").emitInstance;
    pub const emitFallOffGuard = @import("mod/functions.zig").emitFallOffGuard;
    pub const isinstanceTested = @import("mod/functions.zig").isinstanceTested;
    pub const paramRebound = @import("mod/functions.zig").paramRebound;
    pub const retTypeName = @import("mod/functions.zig").retTypeName;
    pub const paramTypeName = @import("mod/functions.zig").paramTypeName;
    pub const returnsSelfByValue = @import("mod/functions.zig").returnsSelfByValue;
    pub const declTypeName = @import("mod/functions.zig").declTypeName;
    // native_ints.zig
    pub const isI128Acc = @import("mod/native_ints.zig").isI128Acc;
    pub fn isU64Var(self: *Codegen, name: []const u8) bool {
        return if (self.u64_vars) |u| u.contains(name) else false;
    }
    pub const isNativeIntList = @import("mod/native_ints.zig").isNativeIntList;
    pub const nodeIsNativeIntList = @import("mod/native_ints.zig").nodeIsNativeIntList;
    pub const isNativeIntSet = @import("mod/native_ints.zig").isNativeIntSet;
    pub const nodeIsNativeIntSet = @import("mod/native_ints.zig").nodeIsNativeIntSet;
    pub const emitNativeIntList = @import("mod/native_ints.zig").emitNativeIntList;
    pub const emitNativeIntSet = @import("mod/native_ints.zig").emitNativeIntSet;
    pub const exprIsNativeI128 = @import("mod/native_ints.zig").exprIsNativeI128;
    pub const collectI128Accumulators = @import("mod/native_ints.zig").collectI128Accumulators;
    pub const blockI128Safe = @import("mod/native_ints.zig").blockI128Safe;
    pub const stmtI128Safe = @import("mod/native_ints.zig").stmtI128Safe;
    pub const exprEscapesI128 = @import("mod/native_ints.zig").exprEscapesI128;
    pub const fastCallable = @import("mod/native_ints.zig").fastCallable;
    pub const nativeBits = @import("mod/native_ints.zig").nativeBits;
    pub const subBitsOk = @import("mod/native_ints.zig").subBitsOk;
    pub const maxSubBits = @import("mod/native_ints.zig").maxSubBits;
    pub const nativeIvBitsOk = @import("mod/native_ints.zig").nativeIvBitsOk;
    pub const stmtBitsOk = @import("mod/native_ints.zig").stmtBitsOk;
    pub const nativeIvExprBitsOk = @import("mod/native_ints.zig").nativeIvExprBitsOk;
    pub const exprBitsOk = @import("mod/native_ints.zig").exprBitsOk;
    // name_usage.zig
    pub const putDeclaredGlobals = @import("mod/name_usage.zig").putDeclaredGlobals;
    pub const collectionMutatedLater = @import("mod/name_usage.zig").collectionMutatedLater;
    pub const stmtMutatesCollection = @import("mod/name_usage.zig").stmtMutatesCollection;
    pub const exprMutatesCollection = @import("mod/name_usage.zig").exprMutatesCollection;
    pub const declaredEarlier = @import("mod/name_usage.zig").declaredEarlier;
    pub const bindingExtent = @import("mod/name_usage.zig").bindingExtent;
    pub const assignedLater = @import("mod/name_usage.zig").assignedLater;
    pub const loopVarEscapesBlock = @import("mod/name_usage.zig").loopVarEscapesBlock;
    pub const loopVarEscapesStmt = @import("mod/name_usage.zig").loopVarEscapesStmt;
    pub const loopVarEscapesExpr = @import("mod/name_usage.zig").loopVarEscapesExpr;
    pub const blockUsesNameAfter = @import("mod/name_usage.zig").blockUsesNameAfter;
    pub const blockUsesName = @import("mod/name_usage.zig").blockUsesName;
    pub const stmtReadsName = @import("mod/name_usage.zig").stmtReadsName;
    pub const exprUsesName = @import("mod/name_usage.zig").exprUsesName;
    pub const exprReadsName = @import("mod/name_usage.zig").exprReadsName;
};
const runtime_prelude = @import("runtime.zig").runtime_prelude;
const runtime_gc = @import("runtime_gc.zig").text;
pub const arrgen = @import("arrays.zig");
const runtime_image = @embedFile("rt_image.zig");
const runtime_directo = @embedFile("rt_directo.zig");
const runtime_vistas = @embedFile("rt_vistas.zig");
const runtime_fusion = @embedFile("rt_fusion.zig");
const runtime_async = @embedFile("rt_async.zig");
const runtime_eval = @embedFile("rt_eval.zig");
const runtime_gpu = @embedFile("rt_gpu.zig");
const runtime_cuda = @embedFile("rt_cuda.zig");
const runtime_hip = @embedFile("rt_hip.zig");
const runtime_metal = @embedFile("rt_metal.zig");
const runtime_gpu_kernels = @embedFile("rt_gpu_kernels.zig");
const runtime_procesos = @embedFile("rt_procesos.zig");
const runtime_wasm_hilos = @embedFile("rt_wasm_hilos.zig");
const runtime_subprocess = @embedFile("rt_subprocess.zig");
const runtime_capi = @import("rt_capi.zig").text;
const runtime_spmd = @embedFile("rt_spmd.zig");

/// ¿Alguna sentencia de nivel de módulo llama ya a `main()`? El idioma
/// `if __name__ == "__main__": main()` lo hace dentro de un `if`, así que se
/// busca también en sus ramas.
pub fn exprCallsMain(e: *const Node) bool {
    if (e.kind != .call) return false;
    const c = e.data.call;
    if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "main")) return true;
    for (c.args) |a| if (exprCallsMain(a)) return true;
    return false;
}

/// Whether the module's code names `main` (`main()`, `asyncio.run(main())`,
/// `sys.exit(main())`, `Thread(target=main)`), at any depth (in a `try`, a
/// loop, a `with`...) but not inside a `def` or a `class`: the program runs
/// it itself, where and when it says.
pub fn callsMain(body: []const *Node) bool {
    const W = struct {
        found: bool = false,
        fn go(w: *@This(), n: *Node) void {
            if (w.found) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, "main")) {
                w.found = true;
                return;
            }
            if (n.kind == .function_def or n.kind == .class_def) return;
            ast.forEachChild(n, w, go);
        }
    };
    var w = W{};
    for (body) |s| W.go(&w, @constCast(s));
    return w.found;
}

const zigBinOp = @import("helpers.zig").zigBinOp;
const Scope = @import("scope.zig").Scope;

// ====================== TESTS ======================

const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const typechecker = @import("../typechecker.zig");
const modules = @import("../modules/mod.zig");
const desugar = @import("../desugar.zig");
const testing = std.testing;

/// Compila como lo hace el CLI, **enlazador incluido**.
///
/// Durante mucho tiempo estos tests saltaban `src/modules`, que es quien
/// renombra los símbolos de nivel superior. Por eso `super()` pudo estar roto en
/// todos los programas reales con la suite unitaria en verde: los tests
/// ejercitaban una tubería que no era la de producción.
pub fn compileToZig(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();

    var threaded = std.Io.Threaded.init(a, .{});
    defer threaded.deinit();
    var linker = modules.Linker.init(a, threaded.io());
    try linker.linkProgram(prog, "test.zy");
    try desugar.run(a, prog);

    const store = try a.create(TypeStore);
    store.* = TypeStore.init(a);

    var tc = typechecker.TypeChecker.init(a, store);
    try tc.check(prog);

    const m = try a.create(Monomorphizer);
    m.* = Monomorphizer.init(a, store);
    try m.run(prog);

    var cg = Codegen.init(a, store, m);
    return cg.emit(prog);
}

/// Compile and *run* generated Zig source, returning the program's stdout.
/// Used by behavioral regression tests that need to assert on actual computed
/// results (not just that the output parses/compiles).
pub fn runGeneratedZig(a: std.mem.Allocator, zig_src: []const u8) ![]const u8 {
    const io = std.testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "gen.zig", .data = zig_src });
    inline for (.{
        .{ "zy_unicode.zig", @embedFile("rt_unicode.zig") },
        .{ "zy_unicode_norm.zig", @embedFile("rt_unicode_norm.zig") },
        .{ "zy_unicode_names.txt", @embedFile("../data/unicode_names.txt") },
        .{ "zy_builtin_dir.zig", @embedFile("builtin_dir.zig") },
    }) |uf| {
        try tmp.dir.writeFile(io, .{ .sub_path = uf[0], .data = uf[1] });
    }

    // `-lc` igual que en producción (ver `cli.runBuild`): el preludio llama a
    // la biblioteca matemática del sistema —son las funciones a las que llama
    // Python, y las de Zig no dan el mismo último bit—, y eso solo enlaza con
    // libc. Sin la bandera los tests compilaban un programa distinto del que
    // compila `zy`, que es justo lo que no se quiere de un test.
    const result = try std.process.run(a, io, .{
        .argv = &.{ "zig", "run", "-lc", "gen.zig" },
        .cwd = .{ .dir = tmp.dir },
    });

    const ok = switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        std.debug.print("\n--- generated zig ---\n{s}\n--- zig errors ---\n{s}\n", .{ zig_src, result.stderr });
        return error.GeneratedZigRunFailed;
    }
    return result.stdout;
}

/// Compile generated Zig source and assert it builds with `zig ast-check`.
pub fn assertZigCompiles(a: std.mem.Allocator, zig_src: []const u8) !void {
    const io = std.testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "gen.zig", .data = zig_src });
    inline for (.{
        .{ "zy_unicode.zig", @embedFile("rt_unicode.zig") },
        .{ "zy_unicode_norm.zig", @embedFile("rt_unicode_norm.zig") },
        .{ "zy_unicode_names.txt", @embedFile("../data/unicode_names.txt") },
        .{ "zy_builtin_dir.zig", @embedFile("builtin_dir.zig") },
    }) |uf| {
        try tmp.dir.writeFile(io, .{ .sub_path = uf[0], .data = uf[1] });
    }

    const result = try std.process.run(a, io, .{
        .argv = &.{ "zig", "ast-check", "gen.zig" },
        .cwd = .{ .dir = tmp.dir },
    });

    const ok = switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        std.debug.print("\n--- generated zig ---\n{s}\n--- zig errors ---\n{s}\n", .{ zig_src, result.stderr });
        return error.GeneratedZigInvalid;
    }
}

test "codegen 10 programs produce valid zig" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const programs = [_][]const u8{
        // 1: simple arithmetic top-level
        "x = 10\ny = 20\nz = x + y",
        // 2: function and call
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    r = add(2, 3)
        \\    return
        ,
        // 3: float arithmetic
        "a = 1.5\nb = 2.5\nc = a + b",
        // 4: bool and comparisons
        "x = 5\nbig = x > 3",
        // 5: if/else
        \\def classify(n):
        \\    if n > 0:
        \\        return 1
        \\    else:
        \\        return 0
        \\def main():
        \\    r = classify(5)
        \\    return
        ,
        // 6: while loop
        \\def countdown(n):
        \\    while n > 0:
        \\        n = n - 1
        \\    return n
        \\def main():
        \\    r = countdown(10)
        \\    return
        ,
        // 7: list and for loop
        \\def sumlist():
        \\    total = 0
        \\    for x in [1, 2, 3, 4]:
        \\        total = total + x
        \\    return total
        \\def main():
        \\    r = sumlist()
        \\    return
        ,
        // 8: recursion fib
        \\def fib(n):
        \\    if n < 2:
        \\        return n
        \\    return fib(n - 1) + fib(n - 2)
        \\def main():
        \\    r = fib(10)
        \\    return
        ,
        // 9: two type specializations
        \\def dbl(x):
        \\    return x + x
        \\def main():
        \\    i = dbl(5)
        \\    f = dbl(2.5)
        \\    return
        ,
        // 10: string and bool
        "name = \"zython\"\nactive = True",
    };

    inline for (programs, 0..) |prog_src, i| {
        const zig_src = compileToZig(a, prog_src) catch |e| {
            std.debug.print("program {d} failed to compile: {any}\n", .{ i + 1, e });
            return e;
        };
        assertZigCompiles(a, zig_src) catch |e| {
            std.debug.print("program {d} generated invalid zig\n", .{i + 1});
            return e;
        };
    }
}

test "codegen gc allocator emission" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def build():
        \\    xs = [1, 2, 3]
        \\    return xs
        \\def main():
        \\    r = build()
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    try testing.expect(std.mem.indexOf(u8, zig_src, "DebugAllocator") != null);
}

test "codegen produces sized integer type" {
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
    const zig_src = try compileToZig(a, src);
    // Python integers are boxed (arbitrary precision) -> add_int_int
    try testing.expect(std.mem.indexOf(u8, zig_src, "add_int_int") != null);
}

test "codegen class with methods produces valid zig" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Point:
        \\    def __init__(self, x, y):
        \\        self.x = x
        \\        self.y = y
        \\    def dist(self):
        \\        return self.x + self.y
        \\def main():
        \\    p = Point(3, 4)
        \\    r = p.dist()
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    try testing.expect(std.mem.indexOf(u8, zig_src, "const zy_Point = struct") != null);
    try testing.expect(std.mem.indexOf(u8, zig_src, "fn zy_Point___init__") != null);
    try testing.expect(std.mem.indexOf(u8, zig_src, "fn zy_Point_dist") != null);
    try assertZigCompiles(a, zig_src);
}

test "codegen class inheritance produces valid zig" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Animal:
        \\    def __init__(self, name):
        \\        self.legs = name
        \\    def legcount(self):
        \\        return self.legs
        \\class Dog(Animal):
        \\    def extra(self):
        \\        return self.legs + 1
        \\def main():
        \\    d = Dog(4)
        \\    a = d.legcount()
        \\    b = d.extra()
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    try testing.expect(std.mem.indexOf(u8, zig_src, "fn zy_Dog_extra") != null);
    try assertZigCompiles(a, zig_src);
}

test "codegen try finally produces valid zig" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    x = 5
        \\    try:
        \\        y = x + 1
        \\    finally:
        \\        z = 0
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    try assertZigCompiles(a, zig_src);
}

// Public regression guarantee: arbitrary-precision integer arithmetic must
// produce *correct* results, not just compilable code. Each case below forces
// promotion past the i64 fast path (max ~9.2e18) and is checked against the
// exact value Python's bignum int would produce. If the ZyInt runtime or the
// codegen routing ever regresses to truncated/wrong results, these fail.
test "codegen arbitrary-precision integers compute correct results" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const Case = struct {
        src: []const u8,
        want: []const u8,
        note: []const u8,
    };

    const cases = [_]Case{
        .{
            // 10^27 overflows i64; multiplication must promote to big.
            .src = "a = 1000000000 * 1000000000 * 1000000000\nprint(a)",
            .want = "1000000000000000000000000000\n",
            .note = "multiplication overflow promotes to big",
        },
        .{
            // Exponentiation builds a value far beyond i64.
            .src = "p = 2 ** 70\nprint(p)",
            .want = "1180591620717411303424\n",
            .note = "pow overflow promotes to big",
        },
        .{
            // Negation of a big value stays exact and signed.
            .src = "q = 0 - 1000000000 * 1000000000 * 1000000000\nprint(q)",
            .want = "-1000000000000000000000000000\n",
            .note = "negative big value",
        },
        .{
            // mod of a big dividend by a small divisor (big path -> small result).
            .src = "m = (1000000000 * 1000000000 * 1000000000) % 7\nprint(m)",
            .want = "6\n",
            .note = "big modulo collapses back to small",
        },
        .{
            // Repeated multiplication (25!) crosses i64 mid-loop and must remain exact.
            .src =
            \\def fact():
            \\    r = 1
            \\    for n in [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25]:
            \\        r = r * n
            \\    return r
            \\def main():
            \\    print(fact())
            \\    return
            ,
            .want = "15511210043330985984000000\n",
            .note = "factorial 25! exact across overflow boundary",
        },
        .{
            // Subtracting a small from a big keeps full precision.
            .src = "d = 1000000000 * 1000000000 * 1000000000 - 1\nprint(d)",
            .want = "999999999999999999999999999\n",
            .note = "big minus small stays exact",
        },
    };

    inline for (cases, 0..) |c, i| {
        const zig_src = compileToZig(a, c.src) catch |e| {
            std.debug.print("bigint case {d} ({s}) failed to compile: {any}\n", .{ i + 1, c.note, e });
            return e;
        };
        const out = runGeneratedZig(a, zig_src) catch |e| {
            std.debug.print("bigint case {d} ({s}) failed to run\n", .{ i + 1, c.note });
            return e;
        };
        testing.expectEqualStrings(c.want, out) catch |e| {
            std.debug.print("bigint case {d} ({s}): wrong result\n", .{ i + 1, c.note });
            return e;
        };
    }
}

// Public regression guarantee: single-inheritance `super()` dispatches to the
// base method and constructor, with inherited fields flattened correctly.
test "codegen super() single inheritance runs correctly" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Animal:
        \\    def __init__(self, legs):
        \\        self.legs = legs
        \\    def describe(self):
        \\        return self.legs
        \\class Dog(Animal):
        \\    def __init__(self, legs, name):
        \\        super().__init__(legs)
        \\        self.name = name
        \\    def describe(self):
        \\        return super().describe() + 1
        \\def main():
        \\    d = Dog(4, 7)
        \\    print(d.describe())
        \\    print(d.legs)
        \\    print(d.name)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("5\n4\n7\n", out);
}

// Public regression guarantee: multiple inheritance resolves methods and super()
// via the C3 linearization (Python MRO). For `class D(B, C)` where B and C both
// derive from A, `D().who()` must pick B's method and `super().who()` from D must
// also reach B, exactly as Python's MRO [D, B, C, A] dictates.
test "codegen multiple inheritance MRO matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class A:
        \\    def __init__(self):
        \\        self.v = 1
        \\    def who(self):
        \\        return 1
        \\class B(A):
        \\    def who(self):
        \\        return 2
        \\class C(A):
        \\    def who(self):
        \\        return 3
        \\class D(B, C):
        \\    def __init__(self):
        \\        super().__init__()
        \\    def call_b(self):
        \\        return super().who()
        \\def main():
        \\    d = D()
        \\    print(d.who())
        \\    print(d.call_b())
        \\    print(d.v)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python prints: 2 (D->B.who), 2 (super from D -> B.who), 1 (A.__init__ ran).
    try testing.expectEqualStrings("2\n2\n1\n", out);
}

// Fase 1: real exceptions with `raise`, `except` by type (subclass-aware),
// `else`, `finally`, multiple handler types, and `raise ... from`. Outputs
// verified against Python 3.
test "codegen exceptions raise/except/else/finally match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def may_fail(x):
        \\    if x < 0:
        \\        raise ValueError("neg")
        \\    return x * 2
        \\def main():
        \\    try:
        \\        r = may_fail(-1)
        \\    except ValueError as e:
        \\        print(e)
        \\    try:
        \\        r = may_fail(3)
        \\    except ValueError as e:
        \\        print("no")
        \\    else:
        \\        print(r)
        \\    try:
        \\        raise KeyError("k")
        \\    except (ValueError, LookupError) as e:
        \\        print("multi")
        \\    finally:
        \\        print("fin")
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("neg\n6\nmulti\nfin\n", out);
}

// Fase 1: user-defined exception classes that inherit from Exception are caught
// by their own type and by a base class (subclass dispatch).
test "codegen user-defined exception caught by base and type" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class MyError(Exception):
        \\    def __init__(self, msg):
        \\        self.m = msg
        \\def boom():
        \\    raise MyError("bang")
        \\def main():
        \\    try:
        \\        boom()
        \\    except MyError as e:
        \\        print(e)
        \\    try:
        \\        boom()
        \\    except Exception as e:
        \\        print("base")
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("bang\nbase\n", out);
}

// Fase 1: `for/while ... else` runs the else only when the loop completes
// without `break`.
test "codegen for/while else match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    for i in range(3):
        \\        print(i)
        \\    else:
        \\        print("for-else")
        \\    n = 0
        \\    while n < 5:
        \\        if n == 2:
        \\            break
        \\        n = n + 1
        \\    else:
        \\        print("never")
        \\    print(n)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("0\n1\n2\nfor-else\n2\n", out);
}

// Fase 1: `match`/`case` with literal, wildcard, and guard patterns.
test "codegen match/case match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def grade(score):
        \\    match score:
        \\        case n if n >= 90:
        \\            return "A"
        \\        case n if n >= 80:
        \\            return "B"
        \\        case _:
        \\            return "F"
        \\def main():
        \\    x = 2
        \\    match x:
        \\        case 1:
        \\            print("one")
        \\        case 2:
        \\            print("two")
        \\        case _:
        \\            print("other")
        \\    print(grade(95))
        \\    print(grade(85))
        \\    print(grade(50))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("two\nA\nB\nF\n", out);
}

// Fase 1: an uncaught exception propagating across calls aborts with a
// Python-style message line and a non-zero exit (here, caught at top to
// assert the message rather than exit).
test "codegen exception propagation across calls" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def inner():
        \\    raise RuntimeError("boom")
        \\def outer():
        \\    return inner()
        \\def main():
        \\    try:
        \\        outer()
        \\    except RuntimeError as e:
        \\        print(e)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("boom\n", out);
}

// Public regression guarantee: dict and set runtime collections behave like
// Python (insertion/dedup, membership, lookup) and produce exact results. The
// expected outputs below were verified against Python 3.
test "codegen dict and set runtime match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    d = {1: 10, 2: 20, 3: 30}
        \\    print(d.get(2))
        \\    print(5 in d)
        \\    print(len(d))
        \\    s = {1, 2, 2, 3, 3, 3}
        \\    print(len(s))
        \\    print(2 in s)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: d.get(2)=20, 5 not in d=False, len(d)=3, len(set)=3, 2 in set=True.
    try testing.expectEqualStrings("20\nFalse\n3\n3\nTrue\n", out);
}

// Fase 0 unboxing: a `set` local whose elements are provably native-safe ints
// and is only used via add/contains/len lowers to `ZySet(i64)` (native machine
// ints, no per-element ZyInt boxing) while staying behaviorally identical to
// Python. A set whose element does not fit in i64 keeps the boxed `ZySet(ZyInt)`
// representation. Both the emitted type and the runtime output are checked.
test "codegen native-int set unboxing matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    s = {1, 2, 3}
        \\    s.add(4)
        \\    print(2 in s)
        \\    print(9 in s)
        \\    print(len(s))
        \\    big = {1, 2, 99999999999999999999999999}
        \\    print(2 in big)
        \\    print(len(big))
        \\    seen = {0}
        \\    n = 0
        \\    for i in range(5):
        \\        if i not in seen:
        \\            seen.add(i)
        \\            n += 1
        \\    print(n)
        \\    print(len(seen))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    // `s` and `seen` are unboxed to native i64; `big` (oversized literal) stays boxed.
    try testing.expect(std.mem.indexOf(u8, zig_src, "ZySet(i64)") != null);
    // `big` holds an oversized literal, so it keeps the boxed representation.
    try testing.expect(std.mem.indexOf(u8, zig_src, "ZySet(ZyInt).init()") != null);
    const out = try runGeneratedZig(a, zig_src);
    // Python: 2 in s=True, 9 in s=False, len(s)=4, 2 in big=True, len(big)=3,
    // loop adds 1..4 (0 already present) -> n=4, len(seen)=5.
    try testing.expectEqualStrings("True\nFalse\n4\nTrue\n3\n4\n5\n", out);
}

test "codegen native-int unboxing soundness on edge cases" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def rebind_list():
        \\    xs = [1, 2, 3]
        \\    xs = [4, 5, 6]
        \\    return xs[0] + len(xs)
        \\def rebind_big():
        \\    xs = [1, 2, 3]
        \\    xs = [10**30]
        \\    return xs[0]
        \\def big_range():
        \\    xs = []
        \\    for i in range(10**30, 10**30 + 2):
        \\        xs.append(i)
        \\    return xs[0]
        \\def rebind_loop_var():
        \\    xs = []
        \\    for i in range(2):
        \\        i = 10**30 + i
        \\        xs.append(i)
        \\    return xs[0]
        \\def comp_and_pop():
        \\    xs = [1, 2, 3]
        \\    ys = [x * 2 for x in xs]
        \\    return ys[2] + xs.pop() + 10**30
        \\def param_shadow(xs):
        \\    xs = [1, 2, 3]
        \\    return xs[0]
        \\def main():
        \\    print(rebind_list())
        \\    print(rebind_big())
        \\    print(big_range())
        \\    print(rebind_loop_var())
        \\    print(comp_and_pop())
        \\    print(param_shadow([9]))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("7\n1000000000000000000000000000000\n1000000000000000000000000000000\n1000000000000000000000000000000\n1000000000000000000000000000009\n1\n", out);
}

test "codegen calling non-callable values raises catchable TypeError" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Plain:
        \\    def __init__(self, log):
        \\        log.append("init")
        \\def main():
        \\    log = []
        \\    for tag in ["none", "int", "str", "list", "plain_expr", "plain_var"]:
        \\        try:
        \\            if tag == "none":
        \\                None()
        \\            elif tag == "int":
        \\                (123)()
        \\            elif tag == "str":
        \\                "abc"()
        \\            elif tag == "list":
        \\                [1]()
        \\            elif tag == "plain_expr":
        \\                Plain(log)()
        \\            else:
        \\                p = Plain(log)
        \\                p()
        \\        except TypeError as e:
        \\            print(tag, str(e))
        \\    print(len(log))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings(
        "none 'NoneType' object is not callable\n" ++
            "int 'int' object is not callable\n" ++
            "str 'str' object is not callable\n" ++
            "list 'list' object is not callable\n" ++
            "plain_expr 'Plain' object is not callable\n" ++
            "plain_var 'Plain' object is not callable\n" ++
            "2\n",
        out,
    );
}

// Public regression guarantee: list, set and dict comprehensions (with and
// without filter clauses) lower to correct runtime loops. Outputs verified
// against Python 3.
test "codegen comprehensions match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    print([x * x for x in [1, 2, 3, 4]])
        \\    print([x for x in [1, 2, 3, 4, 5, 6] if x % 2 == 0])
        \\    print(len({x * x for x in [1, 2, 2, 3]}))
        \\    print({x: x * x for x in [1, 2, 3]}.get(3))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: [1,4,9,16]; [2,4,6]; set has 3 unique squares; dict[3]=9.
    try testing.expectEqualStrings("[1, 4, 9, 16]\n[2, 4, 6]\n3\n9\n", out);
}

// Public regression guarantee: lambdas capture enclosing variables by value
// (real closures) and are callable. A lambda lowers to an anonymous capturing
// struct with a `call` method, so captured reads resolve to struct fields.
// Outputs verified against Python 3.
test "codegen closures capture environment and match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    base = 100
        \\    add_base = lambda x: x + base
        \\    print(add_base(5))
        \\    factor = 3
        \\    scale = lambda y: y * factor + base
        \\    print(scale(10))
        \\    combine = lambda x, y: x + y + base
        \\    print(combine(1, 2))
        \\    g = lambda x: x * x
        \\    print(g(7))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: 5+100=105; 10*3+100=130; 1+2+100=103; 7*7=49.
    try testing.expectEqualStrings("105\n130\n103\n49\n", out);
}

// Public regression guarantee: `with` runs __enter__ on entry (binding the `as`
// name) and guarantees __exit__ on scope exit via Zig `defer`. Also guards the
// `return self` by-value fix (the receiver is a pointer, the return is a value).
// Outputs verified against Python 3.
test "codegen with statement runs enter and exit and matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Ctx:
        \\    def __init__(self, name):
        \\        self.name = name
        \\    def __enter__(self):
        \\        print(1)
        \\        return self
        \\    def __exit__(self):
        \\        print(3)
        \\        return self
        \\    def work(self):
        \\        print(2)
        \\        return self
        \\def main():
        \\    with Ctx(7) as c:
        \\        c.work()
        \\    print(9)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: enter prints 1, body prints 2, exit prints 3 on scope end, then 9.
    try testing.expectEqualStrings("1\n2\n3\n9\n", out);
}

// Public regression guarantee: multiple context managers in one `with` enter in
// order and exit in reverse order (nested `defer`), and `with` without `as`
// still runs enter/exit. Outputs verified against Python 3.
test "codegen with multiple items exits in reverse and matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Res:
        \\    def __init__(self, id):
        \\        self.id = id
        \\    def __enter__(self):
        \\        print(self.id)
        \\        return self
        \\    def __exit__(self, exc_type, exc, tb):
        \\        print(self.id)
        \\        return False
        \\def main():
        \\    with Res(1) as a, Res(2) as b:
        \\        print(5)
        \\    with Res(8):
        \\        print(7)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: enter 1,2; body 5; exit reverse 2,1; then enter 8, body 7, exit 8.
    try testing.expectEqualStrings("1\n2\n5\n2\n1\n8\n7\n8\n", out);
}

// Public regression guarantee: a generator function lowers to a resumable
// state-machine struct. Bare sequential yields suspend and resume correctly,
// and a `for` over the generator consumes it via `next()`. Verified vs Python.
test "codegen generator sequential yields match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def gen():
        \\    yield 1
        \\    yield 2
        \\    yield 3
        \\def main():
        \\    for x in gen():
        \\        print(x)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("1\n2\n3\n", out);
}

// Public regression guarantee: yields inside a `range` loop and inside an `if`
// suspend and resume at the right point, threading the loop counter through the
// state machine as a struct field. Verified vs Python.
test "codegen generator with loop and conditional match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def squares(n):
        \\    for k in range(n):
        \\        yield k * k
        \\    return
        \\def evens(n):
        \\    for k in range(n):
        \\        if k % 2 == 0:
        \\            yield k
        \\    return
        \\def main():
        \\    for x in squares(5):
        \\        print(x)
        \\    print(100)
        \\    for y in evens(8):
        \\        print(y)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: squares -> 0,1,4,9,16; 100; evens(8) -> 0,2,4,6.
    try testing.expectEqualStrings("0\n1\n4\n9\n16\n100\n0\n2\n4\n6\n", out);
}

// Public regression guarantee: local variables and mutated parameters persist
// across yield suspensions (they live as struct fields). Covers a yielding
// `while` with parameter mutation and a local accumulator. Verified vs Python.
test "codegen generator persistent state across yields match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def countdown(n):
        \\    while n > 0:
        \\        yield n
        \\        n = n - 1
        \\    yield 0
        \\    return
        \\def accumulate(n):
        \\    total = 0
        \\    for k in range(n):
        \\        total = total + k
        \\        yield total
        \\    return
        \\def main():
        \\    for x in countdown(3):
        \\        print(x)
        \\    print(100)
        \\    for y in accumulate(5):
        \\        print(y)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: countdown(3) -> 3,2,1,0; 100; accumulate(5) -> 0,1,3,6,10.
    try testing.expectEqualStrings("3\n2\n1\n0\n100\n0\n1\n3\n6\n10\n", out);
}

// Public regression guarantee: `yield from` delegates to a sub-generator,
// forwarding every element it produces, then resumes the outer generator.
// Verified vs Python.
test "codegen yield from delegates to subgenerator and matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def inner():
        \\    yield 1
        \\    yield 2
        \\def outer():
        \\    yield from inner()
        \\    yield 3
        \\def main():
        \\    for v in outer():
        \\        print(v)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: outer() -> 1, 2 (from inner), then 3.
    try testing.expectEqualStrings("1\n2\n3\n", out);
}

// Public regression guarantee: `*args` unpacking in a call expands a list into
// positional arguments, both from a list literal and from a variable. Verified
// vs Python.
test "codegen star args unpacking in call matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y, z):
        \\    return x + y + z
        \\def main():
        \\    args = [1, 2, 3]
        \\    print(add(*args))
        \\    print(add(*[10, 20, 30]))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python: add(1,2,3)=6; add(10,20,30)=60.
    try testing.expectEqualStrings("6\n60\n", out);
}

// Public regression guarantee: `**kwargs` unpacking from a dict literal expands
// to keyword arguments matched to parameter names. Verified vs Python.
test "codegen double star kwargs unpacking from dict literal matches python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def greet(name, greeting):
        \\    return greeting + " " + name
        \\def main():
        \\    print(greet(**{"name": "World", "greeting": "Hello"}))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("Hello World\n", out);
}

// Public regression guarantee: `yield` used as an expression (`x = yield v`)
// suspends, yielding v, then resumes with the local declared. Since `.send()`
// is not implemented, the assigned value is None/undefined. Verified vs Python
// for the yielded sequence (the sent value is never read here).
test "codegen yield as expression assignment compiles and yields values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def gen():
        \\    x = yield 10
        \\    yield 20
        \\def main():
        \\    for v in gen():
        \\        print(v)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    // Python yields 10 then 20 (x is None since nothing is sent).
    try testing.expectEqualStrings("10\n20\n", out);
}

// Fase 1 (tipado dinámico): a heterogeneous list holds mixed element types via
// the dynamic ZyAny value, printing each element with Python repr semantics
// (strings quoted, None/True rendered Python-style). Verified vs Python.
test "codegen heterogeneous list prints like python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    mixed = [1, "two", 3.5, True, None]
        \\    print(mixed)
        \\    print(mixed[1])
        \\    print(len(mixed))
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("[1, 'two', 3.5, True, None]\ntwo\n5\n", out);
}

// Fase 1: a dict with heterogeneous values keeps each value's dynamic type and
// looks them up by key. Verified vs Python.
test "codegen heterogeneous dict values match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    d = {"a": 1, "b": "text", "c": 2.0}
        \\    print(d["a"])
        \\    print(d["b"])
        \\    print(d["c"])
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("1\ntext\n2.0\n", out);
}

// Fase 1: iterating a heterogeneous list yields dynamic values; membership and
// equality across numeric kinds follow Python (1 == 1.0). Verified vs Python.
test "codegen heterogeneous list iteration and membership match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    items = [1, "x", 2.0]
        \\    for it in items:
        \\        print(it)
        \\    print("x" in items)
        \\    print(5 in items)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("1\nx\n2.0\nTrue\nFalse\n", out);
}

test "codegen bit shift negative and huge counts match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    for fn_id in range(4):
        \\        try:
        \\            if fn_id == 0:
        \\                _ = 1 << -1
        \\            elif fn_id == 1:
        \\                _ = 1 >> -1
        \\            elif fn_id == 2:
        \\                _ = 0 << -1
        \\            else:
        \\                _ = 1 << (10**30)
        \\            print("no")
        \\        except ValueError:
        \\            print("VE")
        \\        except OverflowError:
        \\            print("OE")
        \\    x = 16
        \\    try:
        \\        x <<= -1
        \\    except ValueError:
        \\        print(x)
        \\    print(0 << (10**30), 1 >> (10**30), (-1) >> (10**30))
        \\    print((-(1 << 70) - 1) >> 1)
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("VE\nVE\nVE\nOE\n16\n0 0 -1\n-590295810358705651713\n", out);
}

test "codegen custom iterator direct next and StopIteration match python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class Count:
        \\    def __init__(self, n):
        \\        self.i = 0
        \\        self.n = n
        \\    def __iter__(self):
        \\        return self
        \\    def __next__(self):
        \\        if self.i >= self.n:
        \\            raise StopIteration
        \\        v = self.i
        \\        self.i += 1
        \\        return v
        \\class DoubleCount(Count):
        \\    def __next__(self):
        \\        return super().__next__() * 2
        \\def main():
        \\    c = Count(2)
        \\    print(next(c), c.__next__(), next(c, 99))
        \\    try:
        \\        print(next(c))
        \\    except StopIteration:
        \\        print("stop")
        \\    for it in [Count(2), DoubleCount(3)]:
        \\        out = []
        \\        while True:
        \\            try:
        \\                out.append(next(it))
        \\            except StopIteration:
        \\                break
        \\        print(out)
        \\    dyn = [Count(2), "x"]
        \\    itd = dyn[0]
        \\    print(next(itd), next(itd))
        \\    try:
        \\        next(itd)
        \\    except StopIteration:
        \\        print("dstop")
        \\    return
    ;
    const zig_src = try compileToZig(a, src);
    const out = try runGeneratedZig(a, zig_src);
    try testing.expectEqualStrings("0 1 99\nstop\n[0, 1]\n[0, 2, 4]\n0 1\ndstop\n", out);
}

/// ¿Está hecho solo de literales (`365.24`, `-1`, `2 ** 10`)? Solo eso puede ir
/// en el inicializador de una variable global de Zig sin depender de nada.
fn mentionsKind(e: *Node, k: ast.NodeKind) bool {
    if (e.kind == k) return true;
    return switch (e.kind) {
        .unary_op => mentionsKind(e.data.unary_op.operand, k),
        .binary_op => mentionsKind(e.data.binary_op.left, k) or mentionsKind(e.data.binary_op.right, k),
        else => false,
    };
}

pub fn literalExpr(e: *Node) bool {
    return switch (e.kind) {
        .float_literal, .bool_literal, .string_literal, .none_literal => true,
        // (An int that does not fit the inline form of `ZyInt`, 63 bits
        // tagged, lives on the heap: `_MAXSIZE = 9223372036854775807`.)
        .int_literal => !e.data.int_literal.big and e.data.int_literal.value >= -(@as(i128, 1) << 62) and e.data.int_literal.value < (@as(i128, 1) << 62),
        .unary_op => literalExpr(e.data.unary_op.operand),
        // Con un texto (`b"x" * 64`, `"a" + "b"`, `"%d" % 3`) la operación
        // reserva memoria al ejecutarse: no vale como inicializador global.
        // Lo mismo con enteros: el resultado puede ser un entero grande
        // (`1 << 130`), que vive en el montón.
        .binary_op => literalExpr(e.data.binary_op.left) and literalExpr(e.data.binary_op.right) and
            !mentionsKind(e, .string_literal) and !mentionsKind(e, .int_literal),
        else => false,
    };
}

/// ¿Se construye este valor en tiempo de ejecución? Un contenedor o un objeto
/// viven en el montón, y el inicializador de una variable global de Zig se
/// evalúa en tiempo de compilación.
pub fn needsRuntimeInit(t: *const types.Type) bool {
    return switch (t.kind) {
        .list, .dict, .set, .instance, .generator, .closure, .bytearray => true,
        // A value of any type (`_wm = None`, a module later): what it holds
        // is made when the module's statement runs.
        .dynamic => true,
        .tuple => blk: {
            for (t.tuple_elems) |e| if (needsRuntimeInit(e)) break :blk true;
            break :blk false;
        },
        .optional => if (t.elem) |e| needsRuntimeInit(e) else false,
        else => false,
    };
}

/// El símbolo C que declara una función, o null si no declara ninguno.
///
/// Se marca con el docstring `"extern: nombre"` y el cuerpo Python queda como
/// el equivalente que ejecuta Python:
///
///     def c_strlen(s: str) -> u64:
///         "extern: strlen"
///         return len(s)
///
/// Esa forma es la única que no rompe el invariante del proyecto: el `.zy`
/// sigue siendo un programa Python válido que da el mismo resultado. Un
/// decorador o una sintaxis nueva obligarían a definir un nombre que en Python
/// no existe, y entonces el archivo dejaría de correr.
pub fn externSymbol(fd: ast.FunctionDef) ?[]const u8 {
    // El marcador va entre las cadenas sueltas del principio del cuerpo, que es
    // donde se escribe la documentación. Buscarlo solo en la primera sentencia
    // hacía que una función con docstring **y** marcador se compilara como una
    // función normal —con su cuerpo de respaldo para Python— sin decir nada:
    // el programa enlazaba, corría y devolvía siempre el valor neutro.
    for (fd.body) |st| {
        if (st.kind != .expr_stmt) break;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .string_literal) break;
        const text = e.data.string_literal.value;
        // `"js: nombre"`: una función del anfitrión JavaScript (`zython.js`).
        // Solo existe en el navegador; en otro destino vale su cuerpo Python.
        const prefix: []const u8 = if (std.mem.startsWith(u8, text, "extern:"))
            "extern:"
        else if (target_web and std.mem.startsWith(u8, text, "js:"))
            "js:"
        else
            continue;
        const name = std.mem.trim(u8, text[prefix.len..], " \t");
        if (name.len == 0) return null;
        return name;
    }
    return null;
}

/// El tipo Zig de un parámetro o retorno en la frontera con C. Solo se admite
/// lo que tiene una representación de ABI sin ambigüedad; cualquier otra cosa
/// es un error de compilación, que es mejor que una llamada que parece
/// funcionar y pasa basura.
pub fn cAbiTypeName(self: *Codegen, t: *const types.Type) CodegenError![]const u8 {
    return switch (t.kind) {
        .int => if (t.int.boxed)
            CodegenError.UnsupportedConstruct
        else
            types.zigTypeName(self.arena, t),
        .float => types.zigTypeName(self.arena, t),
        .bool => self.arena.dupe(u8, "bool"),
        .void, .none => self.arena.dupe(u8, "void"),
        // Un string de Python es un slice; en C es un puntero terminado en
        // cero, así que se copia con el cero al pasarlo.
        .string => self.arena.dupe(u8, "[*:0]const u8"),
        .bytes => self.arena.dupe(u8, "[*]const u8"),
        // Un `bytearray` es el buffer mutable que C rellena (un `SDL_Event`,
        // por ejemplo); una lista de un tipo de ancho fijo es un array
        // contiguo, que es lo que la ABI de C espera de un vector de datos.
        .bytearray => self.arena.dupe(u8, "[*]u8"),
        // Un callback (`Callable[[A], R]`): puntero a función de C.
        .func => if (t.ret != null) types.zigTypeName(self.arena, t) else CodegenError.UnsupportedConstruct,
        .list => blk: {
            const et = t.elem orelse return CodegenError.UnsupportedConstruct;
            switch (et.kind) {
                .float => {},
                .int => if (et.int.boxed) return CodegenError.UnsupportedConstruct,
                else => return CodegenError.UnsupportedConstruct,
            }
            break :blk std.fmt.allocPrint(self.arena, "[*]{s}", .{try types.zigTypeName(self.arena, et)});
        },
        // `ptr` (un puntero opaco): el handle que devuelve una biblioteca.
        .instance => if (std.mem.eql(u8, t.class_name, "__ZyCPtr"))
            self.arena.dupe(u8, "?*anyopaque")
        else
            CodegenError.UnsupportedConstruct,
        else => CodegenError.UnsupportedConstruct,
    };
}

/// Emite la declaración de un símbolo C y la función que lo llama.
///
/// El puente con C es mecánico salvo en los strings: Python guarda un slice con
/// su longitud y C espera un puntero terminado en cero, así que hay que copiar.
/// Copiar es lo correcto y no una pereza: el slice puede venir de una porción
/// de otro string, sin cero detrás.
/// El tipo con que un valor cruza hacia/desde el anfitrión en un `export:`. Un
/// entero de Python va como `i32`: en JavaScript es un número (un `i64` sería
/// un `BigInt`), y lo que pasa por ahí son códigos, índices y tamaños.
pub fn exportAbiTypeName(self: *Codegen, t: *const types.Type) CodegenError![]const u8 {
    if (t.kind == .int and t.int.boxed) return "i32";
    return cAbiTypeName(self, t);
}

/// `export fn <símbolo>(...)`: la puerta por la que el anfitrión (JavaScript,
/// en WebAssembly) llama a una función del programa. Convierte los enteros de
/// Python y, si la función puede lanzar, informa la excepción no capturada
/// igual que el resto del programa.
pub fn emitExportWrapper(self: *Codegen, inst: mono.Instance, sym: []const u8) CodegenError!void {
    const ret_boxed = inst.ret.kind == .int and inst.ret.int.boxed;
    const ret_tn = try exportAbiTypeName(self, inst.ret);
    try self.w("export fn {s}(", .{sym});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.w("__x{d}: {s}", .{ i, try exportAbiTypeName(self, p.ty) });
    }
    try self.w(") {s} {{\n", .{ret_tn});
    try self.w("    const __r = {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        if (p.ty.kind == .int and p.ty.int.boxed) {
            try self.w("ZyInt.fromI64(__x{d})", .{i});
        } else {
            try self.w("__x{d}", .{i});
        }
    }
    try self.ws(")");
    if (exceptions.funcRaises(self, inst.mangled_name)) try self.ws(" catch __zy_unhandled()");
    try self.ws(";\n");
    // De vuelta a JavaScript no queda nada del programa en la pila: es el
    // momento en que WebAssembly puede recoger.
    try self.ws("    __zy_gc_boundary();\n");
    if (ret_boxed) {
        try self.ws("    return @intCast(__r.toI64());\n");
    } else {
        try self.ws("    return __r;\n");
    }
    try self.ws("}\n");
}

/// ¿Es `inst` una función del anfitrión JavaScript (`"js: nombre"`)?
pub fn isJsExtern(self: *Codegen, inst: mono.Instance) bool {
    const fnode = self.m.funcs.get(inst.base_name) orelse return false;
    if (fnode.kind != .function_def) return false;
    for (fnode.data.function_def.body) |st| {
        if (st.kind != .expr_stmt) break;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .string_literal) break;
        if (std.mem.startsWith(u8, e.data.string_literal.value, "js:")) return true;
    }
    return false;
}

pub fn isBoxedIntList(t: *const types.Type) bool {
    if (t.kind != .list) return false;
    const et = t.elem orelse return false;
    return et.kind == .int and et.int.boxed;
}

/// La frontera con JavaScript es más ancha que la de C, porque del otro lado
/// está `zython.js`, que conoce la representación de Zython:
///
/// - un `str` va como (puntero, longitud) al texto del propio programa, sin la
///   copia con cero que necesita C;
/// - un `int` de Python va como `i32` (en JavaScript es un número);
/// - una `list[int]` va como el puntero a sus `ZyInt` y la decodifica JS.
pub fn jsAbiParam(self: *Codegen, t: *const types.Type) CodegenError![]const u8 {
    if (t.kind == .string) return "[*]const u8, usize";
    if (t.kind == .int and t.int.boxed) return "i32";
    if (isBoxedIntList(t)) return "[*]const i64";
    return cAbiTypeName(self, t);
}

pub fn emitExternFn(self: *Codegen, inst: mono.Instance, sym: []const u8) CodegenError!void {
    const js = isJsExtern(self, inst);
    // Un `str` devuelto es un `const char *` prestado (`getenv`,
    // `SDL_GetError`, o el búfer `zy_scratch` que rellena JavaScript en
    // WebAssembly): se copia al montón de Zython en el acto, y NULL es "".
    const ret_str = inst.ret.kind == .string;
    const ret_int = js and inst.ret.kind == .int and inst.ret.int.boxed;
    const ret_tn = if (ret_str) "?[*:0]const u8" else if (ret_int) "i32" else try cAbiTypeName(self, inst.ret);

    // La declaración del símbolo, con su firma de C. Va nombrada por la
    // especialización y no por el símbolo: la misma función de C puede
    // llamarse desde dos sitios con tipos distintos (`memcpy` sobre un
    // `bytearray` y sobre una lista), y son dos firmas, no una repetida.
    try self.w("const __zy_ext_{s} = @extern(*const fn (", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.ws(if (js) try jsAbiParam(self, p.ty) else try cAbiTypeName(self, p.ty));
    }
    try self.w(") callconv(.c) {s}, .{{ .name = \"{s}\" }});\n", .{ ret_tn, sym });
    if (js) return emitJsExternWrapper(self, inst, ret_str, ret_int);

    // La función que la envuelve, con los nombres que usa el programa.
    try self.w("fn {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const pn = try self.sanitizeIdent(p.name);
        // El string llega como slice y se pasa como puntero con cero; una
        // lista o un bytearray llegan como el contenedor y se pasa su buffer.
        if (p.ty.kind == .string) {
            try self.w("{s}: []const u8", .{pn});
        } else if (p.ty.kind == .list or p.ty.kind == .bytearray) {
            try self.w("{s}: {s}", .{ pn, try types.zigTypeName(self.arena, p.ty) });
        } else {
            try self.w("{s}: {s}", .{ pn, try cAbiTypeName(self, p.ty) });
        }
    }
    try self.w(") {s} {{\n", .{if (ret_str) "[]const u8" else ret_tn});
    // La copia con cero de cada string se libera al volver de la llamada.
    //
    // Un parámetro `str` es de solo lectura por contrato: C lo lee mientras
    // dura la llamada y no se lo queda —quien necesita quedárselo declara el
    // parámetro como `ptr`—, así que la copia está muerta en cuanto la función
    // retorna. Sin este `defer`, **cada llamada a C con un texto perdía sus
    // bytes para siempre**: una app que pone un estilo por elemento y
    // fotograma fugaba decenas de kilobytes por segundo sin escribir una sola
    // línea sospechosa.
    for (inst.params, 0..) |p, i| {
        if (p.ty.kind != .string) continue;
        const pn = try self.sanitizeIdent(p.name);
        try self.w("    const __cs{d} = __zy_cstr_dup({s});\n", .{ i, pn });
        try self.w("    defer __zy_str_alloc().free(__cs{d});\n", .{i});
    }
    try self.w("    {s}__zy_ext_{s}(", .{ if (ret_str) "const __rp = " else "return ", inst.mangled_name });
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const pn = try self.sanitizeIdent(p.name);
        if (p.ty.kind == .string) {
            try self.w("__cs{d}.ptr", .{i});
        } else if (p.ty.kind == .list or p.ty.kind == .bytearray) {
            try self.w("@constCast({s}.items.items.ptr)", .{pn});
        } else {
            try self.ws(pn);
        }
    }
    try self.ws(");\n");
    if (ret_str) try self.ws("    return if (__rp) |__p| __zy_str_dupe(std.mem.span(__p)) else \"\";\n");
    try self.ws("}\n\n");
}

pub fn emitJsExternWrapper(self: *Codegen, inst: mono.Instance, ret_str: bool, ret_int: bool) CodegenError!void {
    try self.w("inline fn {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const pn = try self.sanitizeIdent(p.name);
        if (p.ty.kind == .string) {
            try self.w("{s}: []const u8", .{pn});
        } else if (p.ty.kind == .list or p.ty.kind == .bytearray) {
            try self.w("{s}: {s}", .{ pn, try types.zigTypeName(self.arena, p.ty) });
        } else if (p.ty.kind == .int and p.ty.int.boxed) {
            try self.w("{s}: ZyInt", .{pn});
        } else {
            try self.w("{s}: {s}", .{ pn, try cAbiTypeName(self, p.ty) });
        }
    }
    const ret_tn = if (ret_str) "[]const u8" else if (ret_int) "ZyInt" else try cAbiTypeName(self, inst.ret);
    try self.w(") {s} {{\n", .{ret_tn});
    try self.w("    const __r = __zy_ext_{s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const pn = try self.sanitizeIdent(p.name);
        if (p.ty.kind == .string) {
            try self.w("{s}.ptr, {s}.len", .{ pn, pn });
        } else if (isBoxedIntList(p.ty)) {
            try self.w("@ptrCast({s}.items.items.ptr)", .{pn});
        } else if (p.ty.kind == .list or p.ty.kind == .bytearray) {
            try self.w("@constCast({s}.items.items.ptr)", .{pn});
        } else if (p.ty.kind == .int and p.ty.int.boxed) {
            try self.w("@truncate({s}.toI64())", .{pn});
        } else {
            try self.ws(pn);
        }
    }
    try self.ws(");\n");
    if (ret_str) {
        try self.ws("    return if (__r) |__p| __zy_str_dupe(std.mem.span(__p)) else \"\";\n");
    } else if (ret_int) {
        try self.ws("    return ZyInt.fromI64(__r);\n");
    } else {
        try self.ws("    return __r;\n");
    }
    try self.ws("}\n\n");
}

/// ¿Nombra esta sentencia algún símbolo de `threading` o `queue`?
pub fn stmtMentionsThreading(st: *Node) bool {
    return nodeMentionsThreading(st, 0);
}

/// Con esto a true, `nodeMentionsThreading` busca `multiprocessing.Process`
/// (`programUsesMpProcess`).
pub var mention_mp = false;

pub fn nodeMentionsThreading(n: *Node, depth: u32) bool {
    if (depth > 64) return true; // ante la duda, sí: el coste es un mutex de más
    switch (n.kind) {
        .identifier => {
            const nm = n.data.identifier.name;
            if (mention_mp) return std.mem.eql(u8, nm, "__zy_multiprocessing_Process");
            return std.mem.startsWith(u8, nm, "__zy_threading_") or
                std.mem.startsWith(u8, nm, "__zy_queue_");
        },
        .call => {
            const c = n.data.call;
            if (nodeMentionsThreading(c.callee, depth + 1)) return true;
            for (c.args) |a| if (nodeMentionsThreading(a, depth + 1)) return true;
            for (c.kwargs) |kw| if (nodeMentionsThreading(kw.value, depth + 1)) return true;
            return false;
        },
        .member => return nodeMentionsThreading(n.data.member.target, depth + 1),
        .index => return nodeMentionsThreading(n.data.index.target, depth + 1) or
            nodeMentionsThreading(n.data.index.index, depth + 1),
        .binary_op => return nodeMentionsThreading(n.data.binary_op.left, depth + 1) or
            nodeMentionsThreading(n.data.binary_op.right, depth + 1),
        .unary_op => return nodeMentionsThreading(n.data.unary_op.operand, depth + 1),
        .assign => {
            const a = n.data.assign;
            if (a.target_node) |tn| if (nodeMentionsThreading(tn, depth + 1)) return true;
            return nodeMentionsThreading(a.value, depth + 1);
        },
        .aug_assign => return nodeMentionsThreading(n.data.aug_assign.value, depth + 1),
        .tuple_unpack => return nodeMentionsThreading(n.data.tuple_unpack.value, depth + 1),
        .expr_stmt => return nodeMentionsThreading(n.data.expr_stmt.expr, depth + 1),
        .return_stmt => {
            if (n.data.return_stmt.value) |v| return nodeMentionsThreading(v, depth + 1);
            return false;
        },
        .list => {
            for (n.data.list.elements) |e| if (nodeMentionsThreading(e, depth + 1)) return true;
            return false;
        },
        .tuple => {
            for (n.data.tuple.elements) |e| if (nodeMentionsThreading(e, depth + 1)) return true;
            return false;
        },
        .if_stmt => {
            if (nodeMentionsThreading(n.data.if_stmt.cond, depth + 1)) return true;
            for (n.data.if_stmt.then_body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            if (n.data.if_stmt.else_body) |eb| for (eb) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .while_stmt => {
            if (nodeMentionsThreading(n.data.while_stmt.cond, depth + 1)) return true;
            for (n.data.while_stmt.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .for_stmt => {
            if (nodeMentionsThreading(n.data.for_stmt.iter, depth + 1)) return true;
            for (n.data.for_stmt.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .with_stmt => {
            for (n.data.with_stmt.items) |it| if (nodeMentionsThreading(it.expr, depth + 1)) return true;
            for (n.data.with_stmt.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .try_stmt => {
            const t = n.data.try_stmt;
            for (t.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            for (t.handlers) |h| for (h.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            if (t.orelse_body) |ob| for (ob) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            if (t.finally_body) |fb| for (fb) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .function_def => {
            for (n.data.function_def.body) |b| if (nodeMentionsThreading(b, depth + 1)) return true;
            return false;
        },
        .class_def => {
            for (n.data.class_def.methods) |m| if (nodeMentionsThreading(m, depth + 1)) return true;
            return false;
        },
        // Lo demás (comprensiones, `with`, subíndices...): sus hijos. Sin
        // esto, `[threading.Thread(...) for ...]` corría los hilos en el acto.
        else => {
            const C = struct {
                hit: bool = false,
                depth: u32,
                fn visit(c: *@This(), ch: *Node) void {
                    if (!c.hit and nodeMentionsThreading(ch, c.depth + 1)) c.hit = true;
                }
            };
            var c = C{ .depth = depth };
            ast.forEachChild(n, &c, C.visit);
            return c.hit;
        },
    }
}
