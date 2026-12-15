// Module linking (FASE B).
//
// Zython compiles a whole program to one Zig file, so `import` is resolved at
// compile time: each imported `.zy` file is parsed, its top-level names are
// given a per-module prefix (`utils.helper` -> `utils__helper`), references to
// them are rewritten, and its definitions and module-level statements are
// spliced into the program. Module-level code therefore runs once, before the
// importing module's own statements, in import order — as Python does on first
// import. A module is loaded once (cached by path), and an import cycle is a
// compile error rather than a partially initialized module.
//
// Name resolution follows Python's scoping: a module-level name is rewritten
// only where nothing shadows it (a parameter, a local assignment, a
// comprehension variable, ...), and `global x` opts back into the module name.
const std = @import("std");
const pybuiltins = @import("../pybuiltins.zig");
const excnames = @import("../excnames.zig");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const stdlib = @import("../stdlib/mod.zig");
const clone = @import("../ast/clone.zig");

const Node = ast.Node;

/// `bare` can be imported (Zython Core, `--target <arch>-freestanding`).
pub var allow_bare: bool = false;
/// `unsafe:` of build.zy: the only modules (file stems) that may import
/// `bare` and `zython.lowlevel`; empty, any module may.
pub var unsafe_modules: []const []const u8 = &.{};

fn unsafeAllowed(file: []const u8) bool {
    if (unsafe_modules.len == 0) return true;
    // The standard library's own modules (`bare.alloc` is written in Zython).
    if (std.mem.indexOf(u8, file, "/stdlib/") != null) return true;
    const base = std.fs.path.stem(file);
    for (unsafe_modules) |m| {
        if (std.mem.indexOfScalar(u8, m, '/') != null) {
            if (std.mem.endsWith(u8, m, "*")) {
                const pre = m[0 .. m.len - 1];
                if (std.mem.startsWith(u8, file, pre) or std.mem.indexOf(u8, file, pre) != null) return true;
            } else if (std.mem.eql(u8, file, m) or std.mem.endsWith(u8, file, m)) return true;
        } else if (std.mem.endsWith(u8, m, "*")) {
            if (std.mem.startsWith(u8, base, m[0 .. m.len - 1])) return true;
        } else if (std.mem.eql(u8, base, m)) return true;
    }
    return false;
}
pub const LinkError = error{
    ModuleNotFound,
    CircularImport,
    ModuleParseError,
    UnsafeImport,
    OutOfMemory,
};

pub const Diagnostic = struct {
    msg: []const u8,
    line: usize = 0,
    col: usize = 0,
    file: []const u8 = "",
};

/// What an imported module contributes to the importer's namespace.
const Module = struct {
    dotted: []const u8,
    prefix: []const u8,
    /// Python name -> flattened program name.
    exports: std.StringHashMap([]const u8),
    /// The names it binds to a module (`import os`, `from pkg import sub`):
    /// name (or dotted path) -> that module's prefix.
    chains: std.StringHashMap([]const u8),
    /// `__all__`, when the module defines it: the names it lists.
    all: ?std.ArrayList([]const u8) = null,
    /// `__all__` also grows from a value only known when the module runs
    /// (`__all__.extend(tok_name.values())`).
    all_dynamic: bool = false,
    /// The function that runs the module's code, once, on its first import
    /// (the code generator makes it from the module's markers, `marker`);
    /// null for a compartment (its code runs in its thread).
    init: ?[]const u8 = null,
    /// Its variables (flat names): the attributes its object reads.
    vars: []const []const u8 = &.{},
    /// Its code (or that of a module it imports) has an import that fails
    /// when it runs: importing it can raise ImportError.
    can_fail: bool = false,
    /// The names only its functions bind (`global X` inside them), never
    /// its module code: with a module `__getattr__`, importing one asks it
    /// (PEP 562), as the module does not have it yet.
    fn_only: std.StringHashMap(void) = undefined,
    has_fn_only: bool = false,

    /// `from m import *`: the names it brings, Python name -> program name,
    /// into `names`, and the module ones into `chains`. Those `__all__`
    /// lists, or without `__all__` every name not starting with `_`. A name
    /// of `__all__` the module does not bind at module level is one of its
    /// submodules (`load` brings it) or, when `__all__` depends on how the
    /// module runs (a name added in a branch the linked code has not, or
    /// from a value of the run), not one of its names here; with a dynamic
    /// part, the module's public names are the names that part can list.
    fn starNames(m: *Module, linker: *Linker, dir: []const u8, at: *Node, names: *std.StringHashMap([]const u8), chains: *std.StringHashMap([]const u8)) LinkError!void {
        const listed = m.all orelse {
            try publicNames(m, names, chains);
            return;
        };
        if (m.all_dynamic) try publicNames(m, names, chains);
        for (listed.items) |n| {
            if (m.exports.get(n)) |v| {
                try names.put(n, v);
            } else if (m.chains.get(n)) |v| {
                try chains.put(n, v);
            } else {
                const sub = try std.fmt.allocPrint(linker.arena, "{s}.{s}", .{ m.dotted, n });
                if ((try linker.resolve(sub, dir)) == null) continue;
                const sm = try linker.loadModule(sub, dir, at);
                try chains.put(n, sm.prefix);
            }
        }
    }

    fn publicNames(m: *Module, names: *std.StringHashMap([]const u8), chains: *std.StringHashMap([]const u8)) !void {
        var it = m.exports.iterator();
        while (it.next()) |e| if (!std.mem.startsWith(u8, e.key_ptr.*, "_")) try names.put(e.key_ptr.*, e.value_ptr.*);
        var cit = m.chains.iterator();
        while (cit.next()) |e| if (!std.mem.startsWith(u8, e.key_ptr.*, "_")) try chains.put(e.key_ptr.*, e.value_ptr.*);
    }
};

/// How a name in the importing module is rewritten.
/// Las extensiones de CPython importadas, por el índice de su prefijo
/// (`__zycext<N>__`): su ruta absoluta (desugar.zig las usa).
pub var cext_paths: std.ArrayListUnmanaged([]const u8) = .empty;
/// Every module the program imports, dotted (`sys.modules`).
pub var imported_modules: std.ArrayListUnmanaged([]const u8) = .empty;
/// Whether the program uses a module taken from CPython's `Lib/`
/// (stdlib/cpython/, PSF License): its binary then carries the PSF notice.
pub var uses_cpython_lib: bool = false;
/// `zy build --lib`: the main file is a library module, so its `__name__`
/// is this (its file name), not `"__main__"`.
pub var lib_module_name: ?[]const u8 = null;

const ImportSite = struct { node: *Node, pairs: []const [2][]const u8 };

const Bindings = struct {
    /// Plain names: `from m import x` / the module's own top-level names.
    names: std.StringHashMap([]const u8),
    /// Dotted module paths (`m`, `pkg.sub`, an alias) -> that module's prefix.
    chains: std.StringHashMap([]const u8),

    fn init(a: std.mem.Allocator) Bindings {
        var b: Bindings = .{
            .names = std.StringHashMap([]const u8).init(a),
            .chains = std.StringHashMap([]const u8).init(a),
        };
        // Los métodos de clase de los tipos integrados (`float.fromhex`)
        // están siempre, como en Python.
        for (builtin_chains) |bc| b.chains.put(bc[0], bc[1]) catch @panic("OOM");
        return b;
    }

    const builtin_chains = [_][2][]const u8{
        .{ "float", "__zy_float_" }, .{ "bytes", "__zy_bytes_" },
        .{ "str", "__zy_str_" },     .{ "int", "__zy_int_" },
    };

    /// One of the chains every module has (`float.fromhex`), not one of
    /// its own.
    fn builtinChain(name: []const u8, prefix: []const u8) bool {
        for (builtin_chains) |bc| if (std.mem.eql(u8, bc[0], name) and std.mem.eql(u8, bc[1], prefix)) return true;
        return false;
    }
};

pub const Linker = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    /// Directory of the entry file: modules resolve against the importing
    /// file's directory first and this root second (Python's sys.path[0]).
    root_dir: []const u8 = "",
    /// La biblioteca estándar escrita en Zython (`stdlib/`), el último sitio
    /// donde se busca. Es lo que hace que `import lumo` funcione desde
    /// cualquier directorio sin copiar nada al lado del programa.
    stdlib_dir: []const u8 = "",
    /// Directorios de los paquetes de la biblioteca estándar que el programa
    /// ha acabado importando. Cada uno puede traer su propio `build.zy` con las
    /// bibliotecas del sistema contra las que hay que enlazar, y quien escribe
    /// el programa no tiene por qué saberlas.
    used_packages: std.ArrayList([]const u8),
    cur_file: []const u8 = "",
    /// El texto del programa (para mostrar la línea de un error).
    main_src: []const u8 = "",
    cache: std.StringHashMap(*Module),
    loading: std.StringHashMap(void),
    /// Definitions (functions/classes) of every imported module.
    defs: std.ArrayList(*Node),
    /// The module code ahead of the program's: each module's, between its
    /// markers (the code generator makes it the function its first import
    /// runs), and the imports of the modules that provide builtins
    /// (`complex`), which run when the program starts.
    inits: std.ArrayList(*Node),
    /// The function whose body `hoistNested` is in (its imports are its own).
    cur_fn: ?*Node = null,
    /// `def f` of a name the module binds again: its own function names.
    rebound_defs: usize = 0,
    /// The imports of the module being linked: where each one is and the
    /// names it binds (local name, linked name).
    import_sites: std.ArrayList(ImportSite) = .empty,
    /// `from m import x` of a name `m` gives through its `__getattr__`
    /// (PEP 562): the local name, the function, the name asked.
    lazy_names: std.ArrayList([3][]const u8) = .empty,
    /// The modules being loaded, innermost last.
    load_stack: std.ArrayList([]const u8) = .empty,
    /// The import statement being linked (`importAt`): the prefixes of the
    /// modules it loads itself, in order, and how deep it is.
    site_mods: ?*std.ArrayList([]const u8) = null,
    site_depth: usize = 0,
    /// Every module by its dotted name (a package's parents run first).
    by_dotted: std.StringHashMapUnmanaged(*Module) = .empty,
    /// The program imports a module named when it runs (`dynamicImports`):
    /// the modules the names can be (by dotted name), or any (`dyn_all`).
    dyn_imports: bool = false,
    /// `import __main__`: the program's own module is a value (`main_obj`).
    main_imported: bool = false,
    /// The program's module has its object (`__main__`, prefix `zy_`):
    /// `import __main__`, `sys.modules["__main__"]`, `__import__("__main__")`
    /// (pickle finds a class by its module and name).
    main_obj: bool = false,
    dyn_names: std.StringArrayHashMapUnmanaged(void) = .empty,
    dyn_all: bool = false,
    /// The texts the names of `__import__("pkg." + x)` calls start with:
    /// each such call has its table of those modules alone
    /// (`__zy_import_dyn_<k>`, `importTable`).
    dyn_prefixes: std.ArrayList([]const u8) = .empty,
    /// Each module's opening marker (`marker`): its package goes in it.
    init_fns: std.ArrayList(struct { node: *Node, mod: *Module }) = .empty,
    diag: ?Diagnostic = null,
    /// Imports that can fail when they run (`importFailure`, or of a
    /// module whose code can), in all and at module level: whether a `try`
    /// around imports keeps its `except ImportError`.
    import_fails: usize = 0,
    module_level_fails: usize = 0,
    /// Depth of enclosing `try ... except ImportError:` blocks: inside one,
    /// optional system CPython accelerator `.so`s (e.g. `_pickle`, `_decimal`)
    /// are not pulled from host `lib-dynload` so the module compiles its pure-Python
    /// fallback natively.
    in_import_try: usize = 0,
    /// Los módulos que se están cargando, con sus nombres ya conocidos.
    partial: std.StringHashMapUnmanaged(*Module) = .empty,
    /// El módulo que se está enlazando (`a.b`) y si es un paquete (su
    /// `__init__`): de ahí parten los imports relativos.
    cur_dotted: []const u8 = "",
    cur_is_pkg: bool = false,
    /// Los módulos que son **compartimentos** de un ejecutable fusionado
    /// (`zy build a.py b.py`): su código de nivel de módulo no se ejecuta al
    /// importarlos sino en `__zy_arranque()`, que corre en su propio hilo, y
    /// para ellos `__name__` es "__main__" (ver docs/INVESTIGACION_BYPASS.md,
    /// sección 9).
    compartments: std.StringHashMapUnmanaged(void) = .empty,
    /// A module name whose last binding is a class statement of its own
    /// (`Enum = None` and then `class Enum`, see `rebindDef`): that class.
    class_bindings: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn init(arena: std.mem.Allocator, io: std.Io) Linker {
        return .{
            .arena = arena,
            .io = io,
            .cache = std.StringHashMap(*Module).init(arena),
            .loading = std.StringHashMap(void).init(arena),
            .defs = .empty,
            .inits = .empty,
            .used_packages = .empty,
        };
    }

    /// File currently being linked, for diagnostics.
    fn fail(self: *Linker, msg: []const u8, node: *Node, e: LinkError) LinkError {
        self.diag = .{ .msg = msg, .line = node.line, .col = node.col, .file = self.cur_file };
        return e;
    }

    /// `@dataclass` done when the program compiles (desugar/dataclasses.zig);
    /// what it cannot run, the linker's error at that place.
    fn dataclasses(self: *Linker, body: []*Node) LinkError![]*Node {
        const desugar = @import("../desugar.zig");
        return @import("../desugar/dataclasses.zig").dataclassClasses(self.arena, body) catch |e| {
            if (e == error.OutOfMemory) return LinkError.OutOfMemory;
            if (desugar.diag) |d| self.diag = .{ .msg = d.msg, .line = d.line, .col = d.col, .file = if (d.file < ast.files.items.len) ast.files.items[d.file] else self.cur_file } else self.diag = .{ .msg = @errorName(e) };
            return LinkError.ModuleParseError;
        };
    }

    /// The point where module code ran `class C`: an expression statement
    /// holding the text `"\x00class:C"` (codegen `emitExprStmt` runs the
    /// class variables that read other names there).
    pub fn classMarker(a: std.mem.Allocator, cls: *Node) LinkError!*Node {
        const txt = try std.fmt.allocPrint(a, "\x00class:{s}", .{cls.data.class_def.name});
        const lit = try a.create(Node);
        lit.* = .{ .kind = .string_literal, .line = cls.line, .col = cls.col, .file = cls.file, .data = .{ .string_literal = .{ .value = txt } } };
        const st = try a.create(Node);
        st.* = .{ .kind = .expr_stmt, .line = cls.line, .col = cls.col, .file = cls.file, .data = .{ .expr_stmt = .{ .expr = lit } } };
        return st;
    }

    /// The point where module code ran a decorated `def f`: the text
    /// `"\x00def:f"` (decorators.zig puts what its decorators run there, in
    /// the module's code, not where the linked program declares `f`).
    pub fn defMarker(a: std.mem.Allocator, def: *Node) LinkError!*Node {
        const txt = try std.fmt.allocPrint(a, "\x00def:{s}", .{def.data.function_def.name});
        const lit = try a.create(Node);
        lit.* = .{ .kind = .string_literal, .line = def.line, .col = def.col, .file = def.file, .data = .{ .string_literal = .{ .value = txt } } };
        const st = try a.create(Node);
        st.* = .{ .kind = .expr_stmt, .line = def.line, .col = def.col, .file = def.file, .data = .{ .expr_stmt = .{ .expr = lit } } };
        return st;
    }

    /// A `def` or `class` whose name its module binds more than once (`def
    /// f` and `f = deco(f)`, two `def f`, `class C` and then `C = C()` or
    /// `from _c import *`): in Python the statement is an assignment of the
    /// name, and each read sees what the variable holds then (the last
    /// binding wins). So it becomes, in place, `name = <its own name>`; the
    /// function or class of its own (returned) is the caller's to place.
    /// The one rule for every module, the program's too. `in_order`: the
    /// body keeps its order when linked (the program's, not a module's,
    /// whose code runs lazily apart from its definitions); there a name
    /// bound only by `def`s and `class`es (`def f` twice) needs no
    /// variable: each statement after one names that one, decided when it
    /// builds (desugar `redefinitions`).
    fn rebindDef(self: *Linker, st: *Node, counts: *const std.StringHashMap(usize), in_order: bool) LinkError!?*Node {
        const name: []const u8 = switch (st.kind) {
            .function_def => st.data.function_def.name,
            .class_def => st.data.class_def.name,
            else => return null,
        };
        if ((counts.get(name) orelse 0) <= 1 or std.mem.eql(u8, name, "main")) return null;
        if (in_order and (counts.get(try std.fmt.allocPrint(self.arena, "\x00def:{s}", .{name})) orelse 0) == counts.get(name).?) return null;
        self.rebound_defs += 1;
        const fresh = try std.fmt.allocPrint(self.arena, "{s}__zy_l{d}", .{ name, self.rebound_defs });
        const def = try self.arena.create(Node);
        def.* = st.*;
        if (st.kind == .function_def) {
            def.data.function_def.name = fresh;
        } else {
            def.data.class_def.name = fresh;
            for (def.data.class_def.methods) |m| {
                if (m.kind == .function_def) m.data.function_def.class_name = fresh;
            }
        }
        const ref = try self.arena.create(Node);
        ref.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = fresh } } };
        st.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = name, .value = ref } } };
        return def;
    }

    /// A class statement reads its bases (and metaclass) when it runs: a
    /// name whose binding then is a class statement of its own (the module
    /// binds it more than once, `rebindDef`) names that class, not the
    /// variable. `latest`: the module's names bound so far that way; a name
    /// of another module, its last binding there (`class_bindings`).
    fn classBases(self: *Linker, cls: *Node, latest: *const std.StringHashMap([]const u8)) LinkError!void {
        const cd = &cls.data.class_def;
        const nb = try self.arena.dupe([]const u8, cd.bases);
        for (nb) |*b| b.* = latest.get(b.*) orelse self.class_bindings.get(b.*) orelse b.*;
        cd.bases = nb;
        if (cd.base) |b| cd.base = latest.get(b) orelse self.class_bindings.get(b) orelse b;
        if (cd.metaclass) |m| cd.metaclass = latest.get(m) orelse self.class_bindings.get(m) orelse m;
    }

    /// After `st` (already through `rebindDef`, which gave `def`): the names
    /// it binds, for `classBases`.
    fn noteBindings(self: *Linker, st: *Node, def: ?*Node, latest: *std.StringHashMap([]const u8)) LinkError!void {
        if (def) |d| {
            if (d.kind == .class_def) try latest.put(st.data.assign.target, d.data.class_def.name) else _ = latest.remove(st.data.assign.target);
            return;
        }
        if (st.kind == .class_def or st.kind == .function_def) return;
        var bound = std.StringHashMap(usize).init(self.arena);
        var one = [_]*Node{st};
        try countBindings(&one, &bound);
        var it = bound.keyIterator();
        while (it.next()) |k| _ = latest.remove(k.*);
    }

    /// Link `prog` (the entry file's program node) in place: imports are
    /// resolved and the imported code is spliced in ahead of the main body.
    pub fn linkProgram(self: *Linker, prog: *Node, main_path: []const u8) LinkError!void {
        @import("../desugar/dataclasses.zig").reset();
        cext_paths = .empty;
        reexports = .empty;
        for (@import("../stdlib/arrays.zig").scalar_type_aliases) |ta| try reexports.put(self.arena, ta[0], ta[1]);
        mod_values = .empty;
        all_flat = .empty;
        mod_exports = .empty;
        local_imports = .empty;
        deferred_attrs = .empty;
        const dir = dirOf(main_path);
        self.root_dir = dir;
        self.cur_file = main_path;
        // Una compilación nueva: el fichero 0 es el programa.
        ast.files.* = .empty;
        ast.sources.* = .empty;
        ast.modules.* = .empty;
        ast.module_prefixes.* = .empty;
        try ast.files.append(self.arena, main_path);
        try ast.sources.append(self.arena, self.main_src);
        try ast.modules.append(self.arena, lib_module_name orelse "__main__");
        var body = std.ArrayList(*Node).empty;
        var bindings = Bindings.init(self.arena);
        for (prog.data.program.body) |st| {
            if (st.kind == .import_stmt) {
                // In its place, what runs the modules it imports.
                const ph = try self.arena.create(Node);
                ph.* = .{ .kind = .pass_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .pass_stmt = {} } };
                self.importAt(st, ph, dir, &bindings) catch |e| {
                    // The program stops there (`importFailure`).
                    if (e != LinkError.ModuleNotFound) return e;
                    self.cur_file = main_path;
                    try self.importFailure(ph);
                    try body.append(self.arena, ph);
                    break;
                };
                try body.append(self.arena, ph);
                continue;
            }
            try body.append(self.arena, st);
        }
        try self.hoistNested(body.items, dir, &bindings);
        try self.autoImports(body.items, dir, &bindings);
        try self.dynamicImports(body.items, dir);
        try self.enumConverts(&body, &bindings, "zy_");
        // The entry file's own top-level names are prefixed too, so a user
        // function or class can never collide with an identifier of the
        // generated runtime (`f`, `A`, `out`, ...). `main` keeps its name: the
        // code generator looks for it to build the program entry point.
        var own = std.StringHashMap([]const u8).init(self.arena);
        try collectTopLevel(self.arena, body.items, "zy_", &own);
        var oit = own.iterator();
        while (oit.next()) |e| {
            if (std.mem.eql(u8, e.key_ptr.*, "main")) continue;
            try bindings.names.put(e.key_ptr.*, e.value_ptr.*);
        }
        try self.importsAsAssignments(body.items, &own);
        try renameBody(self.arena, body.items, &bindings, lib_module_name orelse "__main__");
        // The program's module as a value (`main_obj`): its names, read
        // when used, by its object's attributes.
        if ((self.main_imported or self.dyn_imports) and lib_module_name == null) {
            self.main_obj = true;
            const mm = try self.arena.create(Module);
            var vars = std.ArrayList([]const u8).empty;
            var ex = std.StringHashMap([]const u8).init(self.arena);
            var oit2 = own.iterator();
            while (oit2.next()) |e| {
                try vars.append(self.arena, e.value_ptr.*);
                try ex.put(e.key_ptr.*, e.value_ptr.*);
            }
            mm.* = .{ .dotted = "__main__", .prefix = "zy_", .exports = ex, .chains = std.StringHashMap([]const u8).init(self.arena), .vars = vars.items };
            try mod_exports.put(self.arena, "zy_", mm);
            try mod_values.put(std.heap.page_allocator, "zy_", {});
            try mod_dotted.put(std.heap.page_allocator, "zy_", "__main__");
            try mod_paths.put(std.heap.page_allocator, "zy_", main_path);
        }
        // `@dataclass` (CPython's own) done where its class statement runs,
        // then a default that may change evaluated where its `def` runs.
        body = std.ArrayList(*Node).fromOwnedSlice(try self.dataclasses(body.items));
        body = std.ArrayList(*Node).fromOwnedSlice(try @import("../desugar/default_args.zig").defaultsAtDef(self.arena, body.items, ""));
        try resolveDeferredAttrs(self.arena);
        try self.parentInits();
        if (self.dyn_imports) try self.importTable();
        // The program binds a name more than once: the same rule as in any
        // module (`rebindDef`).
        {
            var counts = std.StringHashMap(usize).init(self.arena);
            try countBindings(body.items, &counts);
            var nb = std.ArrayList(*Node).empty;
            var latest = std.StringHashMap([]const u8).init(self.arena);
            for (body.items) |st| {
                if (st.kind == .class_def) try self.classBases(st, &latest);
                const rebound = try self.rebindDef(st, &counts, true);
                if (rebound) |def| {
                    if (def.kind == .class_def) try self.classBases(def, &latest);
                    try self.defs.append(self.arena, def);
                    if (def.kind == .class_def) try nb.append(self.arena, try classMarker(self.arena, def));
                    // (A decorated `def`: its decorators run here, `defMarker`.)
                    if (def.kind == .function_def and def.data.function_def.decorators.len > 0) try nb.append(self.arena, try defMarker(self.arena, def));
                }
                try self.noteBindings(st, rebound, &latest);
                try nb.append(self.arena, st);
            }
            body = nb;
        }

        var out = std.ArrayList(*Node).empty;
        try out.appendSlice(self.arena, self.defs.items);
        try self.moduleObjects(&out);
        // (`sys.modules["__main__"]`: that object.)
        if (self.main_obj) {
            const call = try self.arena.create(Node);
            const cargs = try self.arena.alloc(*Node, 1);
            cargs[0] = try mkIdentAt(self.arena, 1, 0, "zy_zy_modobj");
            call.* = .{ .kind = .call, .line = 1, .col = 1, .data = .{ .call = .{ .callee = try mkIdentAt(self.arena, 1, 0, "__zy_sys___zy_set_main_module"), .args = cargs } } };
            const es = try self.arena.create(Node);
            es.* = .{ .kind = .expr_stmt, .line = 1, .col = 1, .data = .{ .expr_stmt = .{ .expr = call } } };
            try out.append(self.arena, es);
        }
        try out.appendSlice(self.arena, self.inits.items);
        for (body.items) |st| {
            try out.append(self.arena, st);
            if (st.kind == .class_def) try out.append(self.arena, try classMarker(self.arena, st));
        }
        prog.data.program.body = try out.toOwnedSlice(self.arena);
        if (debug_link) {
            for (prog.data.program.body) |st| {
                if (st.kind == .function_def or st.kind == .class_def) continue;
                const f = if (st.file < ast.files.items.len) ast.files.items[st.file] else "?";
                const tn = if (st.kind == .assign) st.data.assign.target else @tagName(st.kind);
                std.debug.print("init {s}:{d} {s}\n", .{ f, st.line, tn });
            }
        }
    }

    /// The receiver of the methods of a module's object: a name of
    /// Zython's own (`__zy_`), which no Python program uses.
    const module_self = "__zy_modself";

    /// A method of the class `cname` that returns the text `value` (a
    /// property when `prop`): `def name(self): return "value"`.
    fn textMethod(a: std.mem.Allocator, where: *Node, cname: []const u8, name: []const u8, value: []const u8, prop: bool) LinkError!*Node {
        const lit = try a.create(Node);
        lit.* = .{ .kind = .string_literal, .line = where.line, .col = where.col, .file = where.file, .data = .{ .string_literal = .{ .value = value } } };
        const ret = try a.create(Node);
        ret.* = .{ .kind = .return_stmt, .line = where.line, .col = where.col, .file = where.file, .data = .{ .return_stmt = .{ .value = lit } } };
        const body = try a.alloc(*Node, 1);
        body[0] = ret;
        const ps = try a.alloc(ast.Param, 1);
        ps[0] = .{ .name = module_self };
        var decs: []*Node = &.{};
        if (prop) {
            decs = try a.alloc(*Node, 1);
            decs[0] = try mkIdent(a, where, "property");
        }
        const m = try a.create(Node);
        m.* = .{ .kind = .function_def, .line = where.line, .col = where.col, .file = where.file, .data = .{ .function_def = .{ .name = name, .params = ps, .body = body, .class_name = cname, .decorators = decs } } };
        return m;
    }

    /// For each module used as a value, `class <prefix>__ZyModule` with one
    /// method per function of the module (forwarding its arguments) and the
    /// object `<prefix>zy_modobj` that stands for the module.
    fn moduleObjects(self: *Linker, out: *std.ArrayList(*Node)) LinkError!void {
        for (mod_values.keys()) |prefix| {
            const cname = try std.fmt.allocPrint(self.arena, "{s}_ZyModule", .{prefix});
            var methods = std.ArrayList(*Node).empty;
            var at: ?*Node = null;
            for (self.defs.items) |d| {
                if (d.kind != .function_def) continue;
                const fname = d.data.function_def.name;
                if (!std.mem.startsWith(u8, fname, prefix) or fname.len == prefix.len) continue;
                const short = fname[prefix.len..];
                if (std.mem.indexOf(u8, short, "__") != null) continue;
                // (The program's module: its names, functions too, are its
                // object's attributes, `main_obj`.)
                if (std.mem.eql(u8, prefix, "zy_")) continue;
                at = at orelse d;
                const fd = d.data.function_def;
                const ps = try self.arena.alloc(ast.Param, fd.params.len + 1);
                // The receiver: a name no parameter of the function can have
                // (one may well be `self`, `_convert_for_comparison(self, ...)`).
                ps[0] = .{ .name = module_self };
                var args = std.ArrayList(*Node).empty;
                var kwargs = std.ArrayList(ast.KwArg).empty;
                var star: ?*Node = null;
                var dstar: ?*Node = null;
                for (fd.params, 0..) |p, k| {
                    ps[k + 1] = p;
                    ps[k + 1].type_annot = null;
                    if (p.default) |dv| ps[k + 1].default = try clone.node(self.arena, dv);
                    const id = try mkIdent(self.arena, d, p.name);
                    if (p.is_vararg) star = id else if (p.is_kwarg) dstar = id else if (p.kw_only) try kwargs.append(self.arena, .{ .name = p.name, .value = id }) else try args.append(self.arena, id);
                }
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = d.line, .col = d.col, .file = d.file, .data = .{ .call = .{ .callee = try mkIdent(self.arena, d, fname), .args = args.items, .kwargs = kwargs.items, .star_args = star, .star_kwargs = dstar } } };
                const ret = try self.arena.create(Node);
                ret.* = .{ .kind = .return_stmt, .line = d.line, .col = d.col, .file = d.file, .data = .{ .return_stmt = .{ .value = call } } };
                const body = try self.arena.alloc(*Node, 1);
                body[0] = ret;
                const m = try self.arena.create(Node);
                m.* = .{ .kind = .function_def, .line = d.line, .col = d.col, .file = d.file, .data = .{ .function_def = .{ .name = short, .params = ps, .body = body, .class_name = cname } } };
                try methods.append(self.arena, m);
            }
            // Its variables: attributes of the object that read the module's
            // variables when used, as a module's attributes are (a write
            // `mod.x = v` is linked as one to the variable).
            var seen = std.StringHashMap(void).init(self.arena);
            const vars: []const []const u8 = if (mod_exports.get(prefix)) |m| m.vars else &.{};
            // (Where the object is made, for a module without functions.)
            const here = try self.arena.create(Node);
            here.* = .{ .kind = .pass_stmt, .line = 1, .col = 1, .data = .{ .pass_stmt = {} } };
            for (vars) |tn| {
                if (!std.mem.startsWith(u8, tn, prefix) or tn.len == prefix.len) continue;
                const short = tn[prefix.len..];
                // (A module's dunder variable, `__all__`, `__version__`, is
                // an attribute too; a name with `__` inside is something
                // else's flat name.)
                const dunder = short.len > 4 and std.mem.startsWith(u8, short, "__") and std.mem.endsWith(u8, short, "__") and
                    std.mem.indexOf(u8, short[2 .. short.len - 2], "__") == null;
                if ((!dunder and std.mem.indexOf(u8, short, "__") != null) or seen.contains(short)) continue;
                if (std.mem.eql(u8, short, "__name__") or std.mem.eql(u8, short, "__file__")) continue;
                try seen.put(short, {});
                const st = at orelse here;
                at = st;
                // `@property def x(self): return <prefix>x`
                const gret = try self.arena.create(Node);
                gret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = try mkIdent(self.arena, st, tn) } } };
                const gbody = try self.arena.alloc(*Node, 1);
                gbody[0] = gret;
                const gps = try self.arena.alloc(ast.Param, 1);
                gps[0] = .{ .name = module_self };
                const gdec = try self.arena.alloc(*Node, 1);
                gdec[0] = try mkIdent(self.arena, st, "property");
                const getter = try self.arena.create(Node);
                getter.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = short, .params = gps, .body = gbody, .class_name = cname, .decorators = gdec } } };
                try methods.append(self.arena, getter);
            }
            // Its classes, its own or ones it gives from another module
            // (`decimal` is `_pydecimal`'s, `sys.modules` swapped): the
            // class.
            if (mod_exports.get(prefix)) |m| {
                var eit = m.exports.iterator();
                while (eit.next()) |e| {
                    const short = e.key_ptr.*;
                    const flat = e.value_ptr.*;
                    if (std.mem.indexOf(u8, short, "__") != null or seen.contains(short)) continue;
                    const is_class = for (self.defs.items) |d| {
                        if (d.kind == .class_def and std.mem.eql(u8, d.data.class_def.name, flat)) break true;
                    } else false;
                    if (!is_class) continue;
                    try seen.put(short, {});
                    const st = at orelse here;
                    at = st;
                    const gret = try self.arena.create(Node);
                    gret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = try mkIdent(self.arena, st, flat) } } };
                    const gbody = try self.arena.alloc(*Node, 1);
                    gbody[0] = gret;
                    const gps = try self.arena.alloc(ast.Param, 1);
                    gps[0] = .{ .name = module_self };
                    const gdec = try self.arena.alloc(*Node, 1);
                    gdec[0] = try mkIdent(self.arena, st, "property");
                    const getter = try self.arena.create(Node);
                    getter.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = short, .params = gps, .body = gbody, .class_name = cname, .decorators = gdec } } };
                    try methods.append(self.arena, getter);
                }
            }
            // Re-exports into this module (notably `stdlib/_ext/<mod>.py`
            // complements of native modules like `json.dumps` / `os.uname`, and
            // `from x import *` re-exports): functions as forwarding methods,
            // classes/vars as properties.
            {
                var rit = reexports.iterator();
                while (rit.next()) |re| {
                    const rk = re.key_ptr.*;
                    const target = re.value_ptr.*;
                    if (!std.mem.startsWith(u8, rk, prefix) or rk.len <= prefix.len) continue;
                    const short = rk[prefix.len..];
                    const dunder = short.len > 4 and std.mem.startsWith(u8, short, "__") and std.mem.endsWith(u8, short, "__") and
                        std.mem.indexOf(u8, short[2 .. short.len - 2], "__") == null;
                    if ((!dunder and std.mem.indexOf(u8, short, "__") != null) or seen.contains(short)) continue;
                    if (std.mem.eql(u8, short, "__name__") or std.mem.eql(u8, short, "__file__")) continue;
                    try seen.put(short, {});
                    const fn_def: ?*Node = for (self.defs.items) |d| {
                        if (d.kind == .function_def and std.mem.eql(u8, d.data.function_def.name, target)) break d;
                    } else null;
                    if (fn_def) |d| {
                        at = at orelse d;
                        const fd = d.data.function_def;
                        const ps = try self.arena.alloc(ast.Param, fd.params.len + 1);
                        ps[0] = .{ .name = module_self };
                        var args = std.ArrayList(*Node).empty;
                        var kwargs = std.ArrayList(ast.KwArg).empty;
                        var star: ?*Node = null;
                        var dstar: ?*Node = null;
                        for (fd.params, 0..) |p, k| {
                            ps[k + 1] = p;
                            ps[k + 1].type_annot = null;
                            if (p.default) |dv| ps[k + 1].default = try clone.node(self.arena, dv);
                            const id = try mkIdent(self.arena, d, p.name);
                            if (p.is_vararg) star = id else if (p.is_kwarg) dstar = id else if (p.kw_only) try kwargs.append(self.arena, .{ .name = p.name, .value = id }) else try args.append(self.arena, id);
                        }
                        const call = try self.arena.create(Node);
                        call.* = .{ .kind = .call, .line = d.line, .col = d.col, .file = d.file, .data = .{ .call = .{ .callee = try mkIdent(self.arena, d, target), .args = args.items, .kwargs = kwargs.items, .star_args = star, .star_kwargs = dstar } } };
                        const ret = try self.arena.create(Node);
                        ret.* = .{ .kind = .return_stmt, .line = d.line, .col = d.col, .file = d.file, .data = .{ .return_stmt = .{ .value = call } } };
                        const body = try self.arena.alloc(*Node, 1);
                        body[0] = ret;
                        const m = try self.arena.create(Node);
                        m.* = .{ .kind = .function_def, .line = d.line, .col = d.col, .file = d.file, .data = .{ .function_def = .{ .name = short, .params = ps, .body = body, .class_name = cname } } };
                        try methods.append(self.arena, m);
                    } else {
                        const st = at orelse here;
                        at = st;
                        const gret = try self.arena.create(Node);
                        gret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = try mkIdent(self.arena, st, target) } } };
                        const gbody = try self.arena.alloc(*Node, 1);
                        gbody[0] = gret;
                        const gps = try self.arena.alloc(ast.Param, 1);
                        gps[0] = .{ .name = module_self };
                        const gdec = try self.arena.alloc(*Node, 1);
                        gdec[0] = try mkIdent(self.arena, st, "property");
                        const getter = try self.arena.create(Node);
                        getter.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = short, .params = gps, .body = gbody, .class_name = cname, .decorators = gdec } } };
                        try methods.append(self.arena, getter);
                    }
                }
            }
            // A native module's members (`json.dumps`, `math.pi`): attributes
            // that read them as `mod.name` does, a function as a value.
            if (stdlib.moduleOfPrefix(prefix)) |nm| {
                for (nm.members) |mem| {
                    if (std.mem.indexOf(u8, mem.name, "__") != null or seen.contains(mem.name)) continue;
                    // `threading.Thread` and `multiprocessing.Process` require a static `target=`
                    // kwarg at call sites and cannot be forwarded through `*args, **kwargs`.
                    if (std.mem.eql(u8, mem.symbol, "__zy_threading_Thread") or std.mem.eql(u8, mem.symbol, "__zy_multiprocessing_Process")) continue;
                    try seen.put(mem.name, {});
                    const st = at orelse here;
                    at = st;
                    const sym = try mkIdent(self.arena, st, try std.fmt.allocPrint(self.arena, "{s}{s}", .{ prefix, mem.name }));
                    // A function: a method that calls it with what it takes
                    // (`m.dumps(x)` on a module of no fixed type, as a Python
                    // module's function).
                    if (mem.args != null and !mem.attr) {
                        const fps = try self.arena.alloc(ast.Param, 3);
                        fps[0] = .{ .name = module_self };
                        fps[1] = .{ .name = "args", .is_vararg = true };
                        fps[2] = .{ .name = "kwargs", .is_kwarg = true };
                        const fcall = try self.arena.create(Node);
                        fcall.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = sym, .args = &.{}, .star_args = try mkIdent(self.arena, st, "args"), .star_kwargs = try mkIdent(self.arena, st, "kwargs") } } };
                        const fret = try self.arena.create(Node);
                        fret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = fcall } } };
                        const fbody = try self.arena.alloc(*Node, 1);
                        fbody[0] = fret;
                        const fdef = try self.arena.create(Node);
                        fdef.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = mem.name, .params = fps, .body = fbody, .class_name = cname } } };
                        try methods.append(self.arena, fdef);
                        continue;
                    }
                    const gret = try self.arena.create(Node);
                    gret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = sym } } };
                    const gbody = try self.arena.alloc(*Node, 1);
                    gbody[0] = gret;
                    const gps = try self.arena.alloc(ast.Param, 1);
                    gps[0] = .{ .name = module_self };
                    const gdec = try self.arena.alloc(*Node, 1);
                    gdec[0] = try mkIdent(self.arena, st, "property");
                    const getter = try self.arena.create(Node);
                    getter.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = mem.name, .params = gps, .body = gbody, .class_name = cname, .decorators = gdec } } };
                    try methods.append(self.arena, getter);
                }
                if (!mod_dotted.contains(prefix)) {
                    const where0 = at orelse here;
                    try methods.append(self.arena, try textMethod(self.arena, where0, cname, "__name__", nm.name, true));
                    try methods.append(self.arena, try textMethod(self.arena, where0, cname, "__repr__", try std.fmt.allocPrint(self.arena, "<module '{s}' (built-in)>", .{nm.name}), false));
                }
            }
            // (A module with no functions nor variables has its object too.)
            const where = at orelse here;
            // `m.__name__`: the module's dotted name; `m.__file__`, its
            // source; `repr(m)`, CPython's `<module 'm' from 'path'>`.
            if (mod_dotted.get(prefix)) |dn| {
                try methods.append(self.arena, try textMethod(self.arena, where, cname, "__name__", dn, true));
                if (mod_paths.get(prefix)) |path| {
                    try methods.append(self.arena, try textMethod(self.arena, where, cname, "__file__", path, true));
                    try methods.append(self.arena, try textMethod(self.arena, where, cname, "__repr__", try std.fmt.allocPrint(self.arena, "<module '{s}' from '{s}'>", .{ dn, path }), false));
                }
            }
            // `dir(m)`: the module's `__dir__` (PEP 562) when it has one,
            // else its names (ModuleType's, its `__dict__`'s keys).
            {
                const own_dir = try std.fmt.allocPrint(self.arena, "{s}__dir__", .{prefix});
                const has_own = for (self.defs.items) |d| {
                    if (d.kind == .function_def and std.mem.eql(u8, d.data.function_def.name, own_dir)) break true;
                } else false;
                var value: *Node = undefined;
                if (has_own) {
                    value = try self.arena.create(Node);
                    value.* = .{ .kind = .call, .line = where.line, .col = where.col, .file = where.file, .data = .{ .call = .{ .callee = try mkIdent(self.arena, where, own_dir), .args = &.{} } } };
                } else {
                    var dn: std.StringArrayHashMapUnmanaged(void) = .empty;
                    for ([_][]const u8{ "__builtins__", "__cached__", "__doc__", "__file__", "__loader__", "__name__", "__package__", "__spec__" }) |n| try dn.put(self.arena, n, {});
                    if (mod_exports.get(prefix)) |m| {
                        var eit = m.exports.keyIterator();
                        while (eit.next()) |k| if (std.mem.indexOf(u8, k.*, "__zy") == null and std.mem.indexOf(u8, k.*, ".") == null) try dn.put(self.arena, k.*, {});
                        // (Its modules, `import math` there.)
                        var cit = m.chains.keyIterator();
                        while (cit.next()) |k| if (std.mem.indexOf(u8, k.*, "__zy") == null and std.mem.indexOf(u8, k.*, ".") == null) try dn.put(self.arena, k.*, {});
                    }
                    {
                        var rit = reexports.keyIterator();
                        while (rit.next()) |rk| if (std.mem.startsWith(u8, rk.*, prefix) and rk.*.len > prefix.len) {
                            const short = rk.*[prefix.len..];
                            if (std.mem.indexOf(u8, short, "__zy") == null and std.mem.indexOf(u8, short, ".") == null) try dn.put(self.arena, short, {});
                        };
                    }
                    if (stdlib.moduleOfPrefix(prefix)) |nm| {
                        for (nm.members) |mem| if (!std.mem.startsWith(u8, mem.name, "_zy_") and !std.mem.startsWith(u8, mem.name, "__zy")) try dn.put(self.arena, mem.name, {});
                    }
                    const elems = try self.arena.alloc(*Node, dn.count());
                    for (dn.keys(), 0..) |nm, i| {
                        const lit = try self.arena.create(Node);
                        lit.* = .{ .kind = .string_literal, .line = where.line, .col = where.col, .file = where.file, .data = .{ .string_literal = .{ .value = nm } } };
                        elems[i] = lit;
                    }
                    value = try self.arena.create(Node);
                    value.* = .{ .kind = .list, .line = where.line, .col = where.col, .file = where.file, .data = .{ .list = .{ .elements = elems } } };
                }
                const ret = try self.arena.create(Node);
                ret.* = .{ .kind = .return_stmt, .line = where.line, .col = where.col, .file = where.file, .data = .{ .return_stmt = .{ .value = value } } };
                const body = try self.arena.alloc(*Node, 1);
                body[0] = ret;
                const ps = try self.arena.alloc(ast.Param, 1);
                ps[0] = .{ .name = module_self };
                const m = try self.arena.create(Node);
                m.* = .{ .kind = .function_def, .line = where.line, .col = where.col, .file = where.file, .data = .{ .function_def = .{ .name = "__dir__", .params = ps, .body = body, .class_name = cname } } };
                try methods.append(self.arena, m);
            }
            const cls = try self.arena.create(Node);
            cls.* = .{ .kind = .class_def, .line = where.line, .col = where.col, .file = where.file, .data = .{ .class_def = .{ .name = cname, .methods = methods.items, .fields = &.{}, .py_module = "builtins" } } };
            try out.append(self.arena, cls);
            const ctor = try self.arena.create(Node);
            ctor.* = .{ .kind = .call, .line = where.line, .col = where.col, .file = where.file, .data = .{ .call = .{ .callee = try mkIdent(self.arena, where, cname), .args = &.{} } } };
            const asn = try self.arena.create(Node);
            asn.* = .{ .kind = .assign, .line = where.line, .col = where.col, .file = where.file, .data = .{ .assign = .{ .target = try std.fmt.allocPrint(self.arena, "{s}zy_modobj", .{prefix}), .value = ctor } } };
            // Made before any module's code runs: its attributes are read
            // when used.
            try out.append(self.arena, asn);
        }
    }

    /// Los tipos integrados escritos en Zython: `complex` vive en `cmath` y
    /// se importa solo si el código lo nombra (o usa un literal `4j`).
    fn autoImports(self: *Linker, body: []*Node, dir: []const u8, out: *Bindings) LinkError!void {
        const builtins = [_][2][]const u8{ .{ "complex", "cmath" }, .{ "ExceptionGroup", "_exceptiongroup" }, .{ "BaseExceptionGroup", "_exceptiongroup" }, .{ "memoryview", "_memoryview" } };
        for (builtins) |bm| {
            const name = bm[0];
            if (out.names.contains(name)) continue;
            var defined = false;
            for (body) |st| switch (st.kind) {
                .class_def => if (std.mem.eql(u8, st.data.class_def.name, name)) {
                    defined = true;
                },
                .function_def => if (std.mem.eql(u8, st.data.function_def.name, name)) {
                    defined = true;
                },
                .assign => if (st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, name)) {
                    defined = true;
                },
                else => {},
            };
            if (defined) continue;
            const U = struct {
                name: []const u8,
                found: bool = false,
                fn go(u: *@This(), n: *Node) void {
                    if (u.found) return;
                    if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, u.name)) {
                        u.found = true;
                        return;
                    }
                    // `(-8) ** (1/3)` / `a ** b` with non-integer exponent may
                    // produce a `complex` in Python 3.
                    if (n.kind == .binary_op and n.data.binary_op.op == .pow and std.mem.eql(u8, u.name, "complex")) {
                        const b = n.data.binary_op;
                        const int_exp = b.right.kind == .int_literal or
                            (b.right.kind == .unary_op and (b.right.data.unary_op.op == .neg or b.right.data.unary_op.op == .pos) and b.right.data.unary_op.operand.kind == .int_literal) or
                            (b.right.kind == .float_literal and @trunc(b.right.data.float_literal.value) == b.right.data.float_literal.value);
                        const nonneg_base = (b.left.kind == .int_literal and b.left.data.int_literal.value >= 0) or
                            (b.left.kind == .float_literal and b.left.data.float_literal.value >= 0.0);
                        if (!int_exp and !nonneg_base) {
                            u.found = true;
                            return;
                        }
                    }
                    // `except*` and `except ExceptionGroup` need the class.
                    if (n.kind == .try_stmt and std.mem.eql(u8, u.name, "ExceptionGroup")) {
                        for (n.data.try_stmt.handlers) |h| {
                            if (h.star) u.found = true;
                            for (h.types) |t| if (std.mem.eql(u8, t, "ExceptionGroup")) {
                                u.found = true;
                            };
                        }
                    }
                    ast.forEachChild(n, u, go);
                }
            };
            var u = U{ .name = name };
            for (body) |st| U.go(&u, st);
            if (!u.found) continue;
            const names = try self.arena.alloc(ast.ImportName, 1);
            names[0] = .{ .name = name };
            const imp = try self.arena.create(Node);
            imp.* = .{ .kind = .import_stmt, .data = .{ .import_stmt = .{ .module = bm[1], .names = names, .is_from = true } }, .line = 1, .col = 1 };
            // A builtin of Python's: its module runs when the program starts.
            const ph = try self.arena.create(Node);
            ph.* = .{ .kind = .pass_stmt, .line = 1, .col = 1, .data = .{ .pass_stmt = {} } };
            try self.importAt(imp, ph, dir, out);
            try self.inits.append(self.arena, ph);
        }
    }

    /// Un `import` dentro de un bloque (`if __name__ == "__main__": import
    /// sys`, un `try`, una función) se ata como uno de nivel de módulo, y en
    /// su lugar queda un `pass`. En Python ata el nombre en ese bloque; aquí
    /// el nombre se ve en todo el módulo, que solo se nota si otro nombre
    /// igual lo tapaba.
    /// El mensaje de Python: `No module named 'x'` (el del enlazador va en
    /// minúscula).
    fn pyMsg(a: std.mem.Allocator, msg: []const u8) ![]const u8 {
        if (std.mem.startsWith(u8, msg, "no module named ")) return std.fmt.allocPrint(a, "No module named {s}", .{msg["no module named ".len..]});
        return msg;
    }

    /// The handler of a `try` around imports that takes an ImportError
    /// (`ModuleNotFoundError`, `Exception`, `BaseException` or bare), if the
    /// `try`'s body imports something.
    fn importHandler(t: ast.Try) ?ast.ExceptHandler {
        var imports = false;
        for (t.body) |b| if (b.kind == .import_stmt) {
            imports = true;
        };
        if (!imports) return null;
        for (t.handlers) |h| {
            if (h.types.len == 0) return h;
            for (h.types) |tn| {
                const names = [_][]const u8{ "ImportError", "ModuleNotFoundError", "Exception", "BaseException" };
                for (names) |n| if (std.mem.eql(u8, tn, n)) return h;
            }
        }
        return null;
    }

    /// An import that cannot be resolved (the module or the name is not
    /// there): in its place, the ImportError (ModuleNotFoundError) it raises
    /// when it runs, as CPython does; a `try` around it catches it.
    fn importFailure(self: *Linker, st: *Node) LinkError!void {
        const msg = if (self.diag) |d| d.msg else "no module";
        self.diag = null;
        const missing_name = std.mem.startsWith(u8, msg, "cannot import name");
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = if (missing_name) "ImportError" else "ModuleNotFoundError" } } };
        const lit = try self.arena.create(Node);
        lit.* = .{ .kind = .string_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .string_literal = .{ .value = try pyMsg(self.arena, msg) } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = lit;
        const call = try self.arena.create(Node);
        call.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        st.* = .{ .kind = .raise_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .raise_stmt = .{ .value = call } } };
        self.import_fails += 1;
        if (self.cur_fn == null) self.module_level_fails += 1;
    }

    fn hoistNested(self: *Linker, body: []*Node, dir: []const u8, out: *Bindings) LinkError!void {
        for (body, 0..) |st, si| switch (st.kind) {
            .import_stmt => {
                const saved_file = self.cur_file;
                // Inside a function, the names an import binds are the
                // function's (and its nested functions'), not the module's.
                var before: ?std.StringHashMap([]const u8) = if (self.cur_fn != null) try out.names.clone() else null;
                defer if (before) |*b| b.deinit();
                const n_sites = self.import_sites.items.len;
                self.importAt(st, st, dir, out) catch |e| {
                    // A module or a name that is not there: the import raises
                    // when it runs, and what follows it in its block is never
                    // reached.
                    if (e != LinkError.ModuleNotFound) return e;
                    self.cur_file = saved_file;
                    try self.importFailure(st);
                    for (body[si + 1 ..]) |rest| {
                        rest.kind = .pass_stmt;
                        rest.data = .{ .pass_stmt = {} };
                    }
                    return;
                };
                if (self.cur_fn) |f| if (self.import_sites.items.len > n_sites) {
                    const site = self.import_sites.pop().?;
                    const g = try local_imports.getOrPut(self.arena, f);
                    if (!g.found_existing) g.value_ptr.* = .empty;
                    for (site.pairs) |pr| {
                        try g.value_ptr.append(self.arena, pr);
                        if (before.?.get(pr[0])) |old| try out.names.put(pr[0], old) else _ = out.names.remove(pr[0]);
                    }
                };
                // (`importAt` left in its place what runs the modules.)
            },
            .function_def => {
                const saved_fn = self.cur_fn;
                self.cur_fn = st;
                defer self.cur_fn = saved_fn;
                try self.hoistNested(st.data.function_def.body, dir, out);
            },
            .class_def => try self.hoistNested(st.data.class_def.methods, dir, out),
            .for_stmt => {
                try self.hoistNested(st.data.for_stmt.body, dir, out);
                if (st.data.for_stmt.orelse_body) |ob| try self.hoistNested(ob, dir, out);
            },
            .if_stmt => {
                try self.hoistNested(st.data.if_stmt.then_body, dir, out);
                if (st.data.if_stmt.else_body) |eb| try self.hoistNested(eb, dir, out);
            },
            .while_stmt => {
                try self.hoistNested(st.data.while_stmt.body, dir, out);
                if (st.data.while_stmt.orelse_body) |ob| try self.hoistNested(ob, dir, out);
            },
            .with_stmt => try self.hoistNested(st.data.with_stmt.body, dir, out),
            .try_stmt => {
                const t = st.data.try_stmt;
                const fails_before = self.import_fails;
                const mfails_before = self.module_level_fails;
                const cext_before = cext_paths.items.len;
                // (Before the imports are replaced by what runs their modules.)
                const handler = importHandler(t);
                const pre_imports = try self.arena.alloc(bool, t.body.len);
                for (t.body, 0..) |b, bi| pre_imports[bi] = (b.kind == .import_stmt);
                if (handler != null) self.in_import_try += 1;
                self.hoistNested(t.body, dir, out) catch |e| {
                    if (handler != null) self.in_import_try -= 1;
                    return e;
                };
                if (handler != null) self.in_import_try -= 1;
                // Every import resolved, none can fail when it runs, and the
                // handler only takes an `ImportError`: it never runs (`try:
                // from collections import namedtuple / except ImportError: X
                // = lambda *a: a`). Keep the `try` if any C-API extension was
                // imported, because `dlopen` can still raise `ImportError` at runtime.
                if (handler != null and self.import_fails == fails_before and cext_paths.items.len == cext_before and onlyImportErrors(t) and
                    t.orelse_body == null and t.finally_body == null)
                {
                    const cond = try self.arena.create(Node);
                    cond.* = .{ .kind = .bool_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .bool_literal = .{ .value = true } } };
                    st.kind = .if_stmt;
                    st.data = .{ .if_stmt = .{ .cond = cond, .then_body = t.body, .else_body = null } };
                    continue;
                }
                // A direct import in `t.body` failed at link time and became an
                // unconditional `raise`: `t.body` can never finish normally, so
                // `orelse` is unreachable (e.g. `try: import ssl / except
                // ImportError: pass / else: class HTTPSConnection: ...`). Drop
                // `orelse` so dead classes are not exported or seen by `hasattr`.
                if (handler != null and self.import_fails > fails_before and t.orelse_body != null) {
                    for (t.body, 0..) |b, bi| {
                        if (pre_imports[bi] and b.kind == .raise_stmt) {
                            st.data.try_stmt.orelse_body = null;
                            break;
                        }
                    }
                }
                // A handler that takes the ImportError catches what fails in
                // the body: the code around it does not fail by it (a module
                // with `try: import _x / except ImportError: ...` imports).
                if (handler != null) {
                    self.import_fails = fails_before;
                    self.module_level_fails = mfails_before;
                }
                for (t.handlers) |h| try self.hoistNested(h.body, dir, out);
                if (t.except_body) |eb| try self.hoistNested(eb, dir, out);
                if (st.data.try_stmt.orelse_body) |ob| try self.hoistNested(ob, dir, out);
                if (t.finally_body) |fb| try self.hoistNested(fb, dir, out);
            },
            .match_stmt => for (st.data.match_stmt.cases) |cs| try self.hoistNested(cs.body, dir, out),
            else => {},
        };
    }

    /// `handleImport`, noting the names the import binds at `site` (the
    /// statement that stays in its place).
    fn importAt(self: *Linker, st: *Node, site: *Node, dir: []const u8, out: *Bindings) LinkError!void {
        var before = std.StringHashMap([]const u8).init(self.arena);
        var bit = out.names.iterator();
        while (bit.next()) |e| try before.put(e.key_ptr.*, e.value_ptr.*);
        var mods = std.ArrayList([]const u8).empty;
        const saved_mods = self.site_mods;
        const saved_depth = self.site_depth;
        self.site_mods = &mods;
        self.site_depth = self.load_stack.items.len;
        defer {
            self.site_mods = saved_mods;
            self.site_depth = saved_depth;
        }
        const line = st.line;
        const col = st.col;
        const file = st.file;
        const n_lazy = self.lazy_names.items.len;
        try self.handleImport(st, dir, out);
        const at_node = try self.initCalls(site, mods.items, line, col, file);
        // PEP 562: `x = m.__getattr__("x")` there, after the module's code.
        if (self.lazy_names.items.len > n_lazy) {
            var stmts = std.ArrayList(*Node).empty;
            if (site.kind == .if_stmt) {
                for (site.data.if_stmt.then_body) |b| try stmts.append(self.arena, b);
            } else {
                const p = try self.arena.create(Node);
                p.* = .{ .kind = .pass_stmt, .line = line, .col = col, .file = file, .data = .{ .pass_stmt = {} } };
                try stmts.append(self.arena, p);
            }
            for (self.lazy_names.items[n_lazy..]) |ln| {
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = line, .col = col, .file = file, .data = .{ .identifier = .{ .name = ln[1] } } };
                const arg = try self.arena.create(Node);
                arg.* = .{ .kind = .string_literal, .line = line, .col = col, .file = file, .data = .{ .string_literal = .{ .value = ln[2] } } };
                const args = try self.arena.alloc(*Node, 1);
                args[0] = arg;
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = line, .col = col, .file = file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                const asg = try self.arena.create(Node);
                asg.* = .{ .kind = .assign, .line = line, .col = col, .file = file, .data = .{ .assign = .{ .target = ln[0], .value = call } } };
                try stmts.append(self.arena, asg);
            }
            self.lazy_names.shrinkRetainingCapacity(n_lazy);
            const cond = try self.arena.create(Node);
            cond.* = .{ .kind = .bool_literal, .line = line, .col = col, .file = file, .data = .{ .bool_literal = .{ .value = true } } };
            site.* = .{ .kind = .if_stmt, .line = line, .col = col, .file = file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = stmts.items, .else_body = null } } };
        }
        // A module whose code can raise ImportError: this import can.
        for (mods.items) |p| if (mod_exports.get(p)) |m| if (m.can_fail) {
            self.import_fails += 1;
            if (self.cur_fn == null) self.module_level_fails += 1;
            break;
        };
        var pairs = std.ArrayList([2][]const u8).empty;
        var ait = out.names.iterator();
        while (ait.next()) |e| {
            const old = before.get(e.key_ptr.*);
            if (old == null or !std.mem.eql(u8, old.?, e.value_ptr.*)) try pairs.append(self.arena, .{ e.key_ptr.*, e.value_ptr.* });
        }
        if (pairs.items.len > 0) try self.import_sites.append(self.arena, .{ .node = at_node, .pairs = pairs.items });
    }

    /// Load (once) the module an import statement names and record how the
    /// importing module's names map onto it.
    fn handleImport(self: *Linker, st: *Node, dir: []const u8, out: *Bindings) LinkError!void {
        var imp = st.data.import_stmt;
        // `from .x import y` / `from .. import z`: el nombre absoluto, desde
        // el paquete del módulo que importa.
        if (imp.module.len > 0 and imp.module[0] == '.') {
            var level: usize = 0;
            while (level < imp.module.len and imp.module[level] == '.') level += 1;
            const rest = imp.module[level..];
            var base: []const u8 = if (self.cur_is_pkg) self.cur_dotted else (if (std.mem.lastIndexOfScalar(u8, self.cur_dotted, '.')) |i| self.cur_dotted[0..i] else "");
            var up = level - 1;
            while (up > 0) : (up -= 1) {
                base = if (std.mem.lastIndexOfScalar(u8, base, '.')) |i| base[0..i] else "";
            }
            if (base.len == 0) return self.fail("attempted relative import with no known parent package", st, LinkError.ModuleNotFound);
            imp.module = if (rest.len == 0) base else try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ base, rest });
            st.data.import_stmt.module = imp.module;
        }
        // A module that is another one under a second name (`os.path` is
        // `posixpath`): `import os.path` binds `os` (whose `path` is that
        // module); any other form names the module itself.
        if (moduleAlias(imp.module)) |target| {
            if (!imp.is_from and imp.alias == null) {
                if (std.mem.lastIndexOfScalar(u8, imp.module, '.')) |dot| {
                    imp.module = imp.module[0..dot];
                } else {
                    // `import m` binds `m` to the module it is.
                    imp.alias = imp.module;
                    st.data.import_stmt.alias = imp.alias;
                    imp.module = target;
                }
            } else imp.module = target;
            st.data.import_stmt.module = imp.module;
        }
        // `typing` y `__future__` solo aportan nombres para las anotaciones
        // (`Callable[[A], R]`, `list[int]`), que el compilador lee como texto:
        // no hay nada que atar, y renombrarlos rompería la anotación.
        // `sys.modules` lists what the program imports (and the packages
        // that contain it).
        {
            var end: usize = imp.module.len;
            while (true) {
                const name = imp.module[0..end];
                var seen = false;
                for (imported_modules.items) |m| if (std.mem.eql(u8, m, name)) {
                    seen = true;
                };
                if (!seen and !std.mem.startsWith(u8, name, "_ext")) try imported_modules.append(std.heap.page_allocator, name);
                end = std.mem.lastIndexOfScalar(u8, name, '.') orelse break;
            }
        }
        // (`from __future__ import x` tells the compiler; `import __future__`
        // is CPython's module, its features as values.)
        if (std.mem.eql(u8, imp.module, "__future__") and imp.is_from) return;
        // `builtins`: sus nombres son los integrados de siempre
        // (`builtins.open`, `from builtins import print`).
        // `import __main__`: the program's own module (its object,
        // `main_obj`); `__main__.x` is its `x`.
        if (std.mem.eql(u8, imp.module, "__main__") and !imp.is_from) {
            self.main_imported = true;
            try out.chains.put(imp.alias orelse imp.module, "zy_");
            return;
        }
        if (std.mem.eql(u8, imp.module, "builtins")) {
            if (imp.is_from) {
                for (imp.names) |n| if (n.alias) |al| try out.names.put(al, n.name);
            } else try out.chains.put(imp.alias orelse imp.module, "");
            return;
        }
        // De `typing` sí se atan los nombres que se usan **en ejecución**
        // (`T = TypeVar("T")`, `cast(int, x)`, `@overload`): están en
        // stdlib/typing.py. `import typing` ata el módulo entero.
        if (std.mem.eql(u8, imp.module, "typing") and imp.is_from) {
            const runtime = [_][]const u8{ "TypeVar", "NewType", "cast", "overload", "final", "override", "no_type_check", "runtime_checkable", "get_type_hints", "get_origin", "get_args", "assert_never", "reveal_type", "TYPE_CHECKING", "Optional", "Union", "List", "Dict", "Set", "FrozenSet", "Tuple", "Type" };
            var keep = std.ArrayList(ast.ImportName).empty;
            for (imp.names) |nm| {
                for (runtime) |r| if (std.mem.eql(u8, nm.name, r)) {
                    try keep.append(self.arena, nm);
                    break;
                };
            }
            if (keep.items.len == 0 or imp.star) return;
            imp.names = try keep.toOwnedSlice(self.arena);
        }
        // A built-in module (math, time, ...) has no file: its members map to
        // runtime symbols (see src/stdlib/mod.zig).
        // Unsafe code only where build.zy's `unsafe:` allows it.
        if (std.mem.eql(u8, imp.module, "zython.lowlevel") or std.mem.eql(u8, imp.module, "bare") or
            (std.mem.startsWith(u8, imp.module, "bare.") and !std.mem.eql(u8, imp.module, "bare.layout")))
        {
            const f = if (st.file < ast.files.items.len) ast.files.items[st.file] else "";
            if (!unsafeAllowed(f))
                return self.fail(try std.fmt.allocPrint(self.arena, "'{s}' is unsafe code, and this module is not listed under `unsafe:` in build.zy", .{imp.module}), st, LinkError.UnsafeImport);
        }
        if (stdlib.findModule(imp.module)) |bm| {
            // `bare` touches the machine directly: only without an operating
            // system (Zython Core).
            if (!allow_bare and !std.mem.eql(u8, imp.module, "bare.layout") and (std.mem.eql(u8, imp.module, "bare") or std.mem.startsWith(u8, imp.module, "bare.")))
                return self.fail("`bare` is for programs without an operating system: build with `zy build --target <arch>-freestanding`", st, LinkError.ModuleNotFound);
            if (imp.is_from) {
                for (imp.names) |n| {
                    var found = false;
                    // Un submódulo con el mismo nombre que un miembro —
                    // `datetime.datetime` es a la vez el constructor y el
                    // espacio de nombres— se registra de las **dos** formas:
                    // la cadena para `dt.now()` y el nombre para `dt(...)`.
                    const sub = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ imp.module, n.name });
                    if (moduleAlias(sub)) |target| {
                        const am = try self.loadModule(target, dir, st);
                        try out.chains.put(n.alias orelse n.name, am.prefix);
                        found = true;
                    }
                    if (stdlib.findModule(sub) != null) {
                        try out.chains.put(n.alias orelse n.name, try std.fmt.allocPrint(self.arena, "__zy_{s}_", .{flatDots(self.arena, sub) catch sub}));
                        found = true;
                    }
                    for (bm.members) |mem| {
                        if (std.mem.eql(u8, mem.name, n.name)) {
                            try out.names.put(n.alias orelse n.name, mem.symbol);
                            found = true;
                        }
                    }
                    // Una excepción del módulo (`from queue import Empty`):
                    // el nombre con punto que usan `except` y `raise`.
                    if (!found) for (excnames.builtin_exc) |be| {
                        if (std.mem.startsWith(u8, be.name, imp.module) and be.name.len == imp.module.len + 1 + n.name.len and
                            be.name[imp.module.len] == '.' and std.mem.eql(u8, be.name[imp.module.len + 1 ..], n.name))
                        {
                            try out.names.put(n.alias orelse n.name, be.name);
                            found = true;
                            break;
                        }
                    };
                    if (!found and bm.open != null and bm.open.?(n.name)) {
                        try out.names.put(n.alias orelse n.name, try std.fmt.allocPrint(self.arena, "__zy_{s}_{s}", .{ flatDots(self.arena, imp.module) catch imp.module, n.name }));
                        found = true;
                    }
                    // Lo que el módulo nativo no tiene puede estar escrito en
                    // Python en su complemento (`stdlib/_ext/<módulo>.py`).
                    if (!found) {
                        const ext = try std.fmt.allocPrint(self.arena, "_ext.{s}", .{imp.module});
                        if (try self.resolve(ext, dir) != null) {
                            const em = try self.loadModule(ext, dir, st);
                            if (em.exports.get(n.name)) |target| {
                                try out.names.put(n.alias orelse n.name, target);
                                found = true;
                            }
                        }
                    }
                    if (!found) return self.fail(
                        try std.fmt.allocPrint(self.arena, "cannot import name '{s}' from '{s}' (unknown location)", .{ n.name, imp.module }),
                        st,
                        LinkError.ModuleNotFound,
                    );
                }
                // `from _codecs import *`: its names not starting with `_`.
                if (imp.star) {
                    for (bm.members) |mem| if (!std.mem.startsWith(u8, mem.name, "_")) try out.names.put(mem.name, mem.symbol);
                }
                return;
            }
            const key = imp.alias orelse imp.module;
            try out.chains.put(key, try std.fmt.allocPrint(self.arena, "__zy_{s}_", .{flatDots(self.arena, imp.module) catch imp.module}));
            // The names of its Python complement (`stdlib/_ext/<module>.py`)
            // are reachable as `module.name` too.
            {
                const ext = try std.fmt.allocPrint(self.arena, "_ext.{s}", .{imp.module});
                if (try self.resolve(ext, dir) != null) {
                    const em = try self.loadModule(ext, dir, st);
                    var eit = em.exports.iterator();
                    while (eit.next()) |e| {
                        const flat = try std.fmt.allocPrint(self.arena, "__zy_{s}_{s}", .{ flatDots(self.arena, imp.module) catch imp.module, e.key_ptr.* });
                        if (!reexports.contains(flat)) try reexports.put(self.arena, flat, e.value_ptr.*);
                    }
                }
            }
            // The Python modules its package binds as attributes
            // (`collections.abc`, `abc = _collections_abc` in CPython's
            // `collections/__init__.py`).
            for (native_package_modules) |pm| if (std.mem.eql(u8, pm[0], imp.module)) {
                const sub = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ pm[0], pm[1] });
                const sm2 = try self.loadModule(sub, dir, st);
                try out.chains.put(try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ key, pm[1] }), sm2.prefix);
            };
            // And the modules it holds under another name (`os.path`).
            for (module_aliases) |ma| {
                if (ma[0].len > imp.module.len + 1 and std.mem.startsWith(u8, ma[0], imp.module) and ma[0][imp.module.len] == '.') {
                    const am = try self.loadModule(ma[1], dir, st);
                    try out.chains.put(try std.fmt.allocPrint(self.arena, "{s}{s}", .{ key, ma[0][imp.module.len..] }), am.prefix);
                }
            }
            // `import m` (o `import m as k`) también expone los submódulos de
            // `m`: `m.random.default_rng` es `math.random.default_rng`.
            for (stdlib.modules) |sm| {
                if (sm.name.len > imp.module.len + 1 and
                    std.mem.startsWith(u8, sm.name, imp.module) and sm.name[imp.module.len] == '.')
                {
                    const chain = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ key, sm.name[imp.module.len..] });
                    try out.chains.put(chain, try std.fmt.allocPrint(self.arena, "__zy_{s}_", .{flatDots(self.arena, sm.name) catch sm.name}));
                }
            }
            return;
        }
        // A CPython C-API extension module (`ext*.so`, `pkg/_cext*.so`, or in
        // `zy_packages/`): attributes are resolved at runtime through Zython's
        // C-API (`codegen/rt_capi.zig`, rewritten by `desugar.capiRewrite`).
        if (!imp.is_from) {
            const dotted = std.mem.indexOfScalar(u8, imp.module, '.') != null;
            const so_found = (try self.findExtension(imp.module, dir)) orelse
                if (self.in_import_try == 0 and !dotted and (try self.resolve(imp.module, dir)) == null) try self.findSystemExtension(imp.module) else null;
            if (so_found) |so| {
                const idx = cext_paths.items.len;
                try cext_paths.append(self.arena, so);
                if (imp.alias == null and dotted) {
                    var k: usize = 0;
                    while (std.mem.indexOfScalarPos(u8, imp.module, k, '.')) |dot| : (k = dot + 1) {
                        const parent = imp.module[0..dot];
                        if (out.chains.contains(parent)) continue;
                        if ((try self.resolve(parent, dir)) == null) continue;
                        const pm = try self.loadModule(parent, dir, st);
                        try out.chains.put(parent, pm.prefix);
                    }
                }
                try out.chains.put(imp.alias orelse imp.module, try std.fmt.allocPrint(self.arena, "__zycext{d}__", .{idx}));
                return;
            }
        } else if ((try self.resolve(imp.module, dir)) == null) {
            // `from pkg._cext import f, g as h` or `from _cext import f`.
            const dotted = std.mem.indexOfScalar(u8, imp.module, '.') != null;
            const so_found = (try self.findExtension(imp.module, dir)) orelse
                if (self.in_import_try == 0 and !dotted) try self.findSystemExtension(imp.module) else null;
            if (so_found) |so| {
                const idx = cext_paths.items.len;
                try cext_paths.append(self.arena, so);
                for (imp.names) |n| {
                    try out.names.put(n.alias orelse n.name, try std.fmt.allocPrint(self.arena, "__zycext{d}__{s}", .{ idx, n.name }));
                }
                return;
            }
        }
        const mod = try self.loadModule(imp.module, dir, st);
        if (imp.is_from) {
            if (imp.star) {
                try mod.starNames(self, dir, st, &out.names, &out.chains);
                return;
            }
            for (imp.names) |n| {
                // A name the module gives through its `__getattr__` (PEP
                // 562): one it does not bind itself, or only its functions do.
                if (mod.exports.get("__getattr__")) |ga| if (!std.mem.eql(u8, n.name, "__getattr__")) {
                    const lazy = if (mod.exports.get(n.name) == null)
                        (try self.resolve(try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ imp.module, n.name }), dir)) == null
                    else
                        mod.has_fn_only and mod.fn_only.contains(n.name);
                    if (lazy) {
                        try self.lazy_names.append(self.arena, .{ n.alias orelse n.name, ga, n.name });
                        continue;
                    }
                };
                const target = mod.exports.get(n.name) orelse {
                    // Importing a submodule: `from pkg import sub` (or a C-API
                    // extension submodule `pkg/_cext*.so`).
                    const sub = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ imp.module, n.name });
                    if ((try self.resolve(sub, dir)) == null) {
                        if (try self.findExtension(sub, dir)) |so| {
                            const idx = cext_paths.items.len;
                            try cext_paths.append(self.arena, so);
                            try out.chains.put(n.alias orelse n.name, try std.fmt.allocPrint(self.arena, "__zycext{d}__", .{idx}));
                            continue;
                        }
                    }
                    // Si el submódulo existe, su error es el que cuenta (uno de
                    // sintaxis, un import que falta dentro): no se tapa.
                    const sub_exists = (try self.resolve(sub, dir)) != null;
                    const subm = self.loadModule(sub, dir, st) catch |e| {
                        if (sub_exists) return e;
                        // (CPython names the module's file.)
                        var where: []const u8 = "unknown location";
                        var cit = self.cache.iterator();
                        while (cit.next()) |ce| if (ce.value_ptr.* == mod) {
                            where = ce.key_ptr.*;
                        };
                        var pit = self.partial.iterator();
                        while (pit.next()) |pe| if (pe.value_ptr.* == mod) {
                            where = pe.key_ptr.*;
                        };
                        return self.fail(
                            try std.fmt.allocPrint(self.arena, "cannot import name '{s}' from '{s}' ({s})", .{ n.name, imp.module, where }),
                            st,
                            LinkError.ModuleNotFound,
                        );
                    };
                    try out.chains.put(n.alias orelse n.name, subm.prefix);
                    continue;
                };
                try out.names.put(n.alias orelse n.name, target);
            }
            return;
        }
        if (imp.alias) |al| {
            try out.chains.put(al, mod.prefix);
            return;
        }
        // `import a.b.c` también importa y ata `a` y `a.b` (los paquetes).
        {
            var k: usize = 0;
            while (std.mem.indexOfScalarPos(u8, imp.module, k, '.')) |dot| : (k = dot + 1) {
                const parent = imp.module[0..dot];
                if (out.chains.contains(parent)) continue;
                if ((try self.resolve(parent, dir)) == null) continue;
                const pm = try self.loadModule(parent, dir, st);
                try out.chains.put(parent, pm.prefix);
            }
        }
        // `import a.b` binds the path itself; `import a` binds `a`.
        try out.chains.put(imp.module, mod.prefix);
    }

    /// Parse and flatten a module, returning its export table. Cached by path.
    fn loadModule(self: *Linker, dotted: []const u8, dir: []const u8, at: *Node) LinkError!*Module {
        const found = try self.resolve(dotted, dir) orelse {
            return self.fail(
                try std.fmt.allocPrint(self.arena, "no module named '{s}'", .{dotted}),
                at,
                LinkError.ModuleNotFound,
            );
        };
        const path = found.path;
        const src = found.src;
        // The import statement being linked brings this module: it runs it.
        const direct = self.site_mods != null and self.load_stack.items.len == self.site_depth;
        if (self.cache.get(path)) |m| {
            if (direct) try self.site_mods.?.append(self.arena, m.prefix);
            return m;
        }
        // Un import circular (`pkg` importa `pkg.parser`, que importa
        // `pkg`): como en Python, el módulo a medio cargar, con los nombres
        // que define en su nivel superior ya conocidos.
        if (self.loading.contains(path)) {
            if (self.partial.get(path)) |pm| {
                if (debug_link) std.debug.print("partial {s}\n", .{path});
                if (direct) try self.site_mods.?.append(self.arena, pm.prefix);
                return pm;
            }
            return self.fail(
                try std.fmt.allocPrint(self.arena, "circular import of '{s}'", .{dotted}),
                at,
                LinkError.CircularImport,
            );
        }
        try self.loading.put(path, {});
        try self.load_stack.append(self.arena, path);
        defer _ = self.load_stack.pop();
        // (What fails in this module's code is its own.)
        const saved_fails = self.module_level_fails;
        self.module_level_fails = 0;
        defer self.module_level_fails = saved_fails;
        if (debug_link) std.debug.print("load {s}\n", .{path});
        if (direct) try self.site_mods.?.append(self.arena, try flatten(self.arena, dotted));

        var lex = lexer.Lexer.init(self.arena, src);
        const toks = lex.tokenize() catch {
            self.diag = .{ .msg = lex.err_msg orelse "lexical error", .line = lex.err_line, .col = lex.err_col, .file = path };
            return LinkError.ModuleParseError;
        };
        var p = parser.Parser.init(self.arena, toks);
        const prog = p.parseProgram() catch {
            self.diag = .{ .msg = p.err_msg orelse "parse error", .line = p.err_line, .col = p.err_col, .file = path };
            return LinkError.ModuleParseError;
        };

        // Los nodos del módulo saben de qué fichero son (errores y trazas).
        if (ast.files.items.len == 0) {
            try ast.files.append(self.arena, "");
            try ast.sources.append(self.arena, "");
            try ast.modules.append(self.arena, "__main__");
        }
        if (ast.files.items.len < std.math.maxInt(u16)) {
            const fid: u16 = @intCast(ast.files.items.len);
            try ast.files.append(self.arena, path);
            try ast.sources.append(self.arena, src);
            // (A compartment's `__name__` is "__main__": `renameBody`.)
            try ast.modules.append(self.arena, if (self.compartments.contains(dotted)) "__main__" else pyModuleName(dotted));
            ast.setFile(prog, fid);
        }

        // `@global_enum class Day(IntEnum)`: its members are names of the
        // module, visible to whoever imports it.
        try @import("../decorators.zig").functionalEnums(self.arena, prog);
        try self.foreignMembersUpdate(prog, std.fs.path.dirname(path) orelse "");
        try @import("../decorators.zig").globalEnumNames(self.arena, prog);

        const prefix = try flatten(self.arena, dotted);
        try ast.module_prefixes.append(self.arena, prefix);
        const mod = try self.arena.create(Module);
        mod.* = .{ .dotted = dotted, .prefix = prefix, .exports = std.StringHashMap([]const u8).init(self.arena), .chains = std.StringHashMap([]const u8).init(self.arena) };
        if (!self.compartments.contains(dotted)) mod.init = try std.fmt.allocPrint(self.arena, "{s}__zy_init", .{prefix});
        try self.by_dotted.put(self.arena, dotted, mod);
        try moduleAll(self.arena, prog.data.program.body, mod);
        try mod_dotted.put(std.heap.page_allocator, prefix, dotted);
        try mod_paths.put(std.heap.page_allocator, prefix, path);
        // Sus nombres de nivel superior, antes de enlazar sus imports (por si
        // uno de ellos vuelve a este módulo).
        {
            var pre = std.ArrayList(*Node).empty;
            for (prog.data.program.body) |st| if (st.kind != .import_stmt) try pre.append(self.arena, st);
            try collectTopLevel(self.arena, pre.items, prefix, &mod.exports);
            // (Every module has its `__doc__`, bound below.)
            try mod.exports.put("__doc__", try std.fmt.allocPrint(self.arena, "{s}__doc__", .{prefix}));
            try self.partial.put(self.arena, path, mod);
        }

        // The module's own imports first (they may define names it uses).
        const mdir = dirOf(path);
        const saved_file = self.cur_file;
        self.cur_file = path;
        defer self.cur_file = saved_file;
        // A module loaded by an import inside a function: its own imports are
        // the module's, not that function's.
        const saved_fn = self.cur_fn;
        self.cur_fn = null;
        defer self.cur_fn = saved_fn;
        const saved_dotted = self.cur_dotted;
        const saved_pkg = self.cur_is_pkg;
        self.cur_dotted = dotted;
        self.cur_is_pkg = std.mem.endsWith(u8, path, "__init__.py") or std.mem.endsWith(u8, path, "__init__.zy");
        defer {
            self.cur_dotted = saved_dotted;
            self.cur_is_pkg = saved_pkg;
        }
        var bindings = Bindings.init(self.arena);
        var body = std.ArrayList(*Node).empty;
        const saved_sites = self.import_sites;
        self.import_sites = .empty;
        defer self.import_sites = saved_sites;
        var truncated = false;
        for (prog.data.program.body) |st| {
            if (st.kind == .import_stmt) {
                // (Its place stays: a name it binds may become an assignment.)
                const ph = try self.arena.create(Node);
                ph.* = .{ .kind = .pass_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .pass_stmt = {} } };
                self.importAt(st, ph, mdir, &bindings) catch |e| {
                    // It raises when the module's code reaches it, which
                    // goes no further (`importFailure`).
                    if (e != LinkError.ModuleNotFound) return e;
                    self.cur_file = path;
                    try self.importFailure(ph);
                    try body.append(self.arena, ph);
                    truncated = true;
                    break;
                };
                try body.append(self.arena, ph);
                continue;
            }
            try body.append(self.arena, st);
        }
        // The names of the code that runs, then.
        if (truncated) {
            mod.exports.clearRetainingCapacity();
            try collectTopLevel(self.arena, body.items, prefix, &mod.exports);
        }
        try self.hoistNested(body.items, mdir, &bindings);
        try self.autoImports(body.items, mdir, &bindings);
        try self.dynamicImports(body.items, mdir);
        // `try: from posix import f` / `except ImportError: def f(...)` left
        // an `if True:` with the fallback: its names are the module's.
        {
            var flat = std.ArrayList(*Node).empty;
            try flattenTrueIfs(self.arena, body.items, &flat);
            body = flat;
        }
        try self.enumConverts(&body, &bindings, prefix);

        // `__doc__` is a variable of the module (`_pydecimal.__doc__ = ...`):
        // its docstring, or None.
        {
            const items = body.items;
            const first: ?*Node = if (items.len > 0 and items[0].kind == .expr_stmt and items[0].data.expr_stmt.expr.kind == .string_literal) items[0] else null;
            const line: usize = if (items.len > 0) items[0].line else 1;
            const file: u16 = if (items.len > 0) items[0].file else 0;
            const v = try self.arena.create(Node);
            v.* = if (first) |f|
                .{ .kind = .string_literal, .line = line, .col = 1, .file = file, .data = .{ .string_literal = .{ .value = f.data.expr_stmt.expr.data.string_literal.value } } }
            else
                .{ .kind = .none_literal, .line = line, .col = 1, .file = file, .data = .{ .none_literal = {} } };
            const asg = try self.arena.create(Node);
            asg.* = .{ .kind = .assign, .line = line, .col = 1, .file = file, .data = .{ .assign = .{ .target = "__doc__", .value = v } } };
            try body.insert(self.arena, if (first != null) 1 else 0, asg);
        }
        // Its top-level names become `<prefix><name>` in the linked program:
        // those of its code as linked. (The guess made before linking its
        // imports, for one that comes back to it, counted both branches of a
        // `try: import ... / except ImportError: ... / else: x = ...`; once
        // the linker has settled the branch, a name that only the other
        // branch bound is no variable of the module: `x` is the import's.)
        mod.exports.clearRetainingCapacity();
        try collectTopLevel(self.arena, body.items, prefix, &mod.exports);
        {
            // (The names only its functions bind: PEP 562's lazy names.)
            var top = std.StringHashMap([]const u8).init(self.arena);
            collect_fn_globals = false;
            defer collect_fn_globals = true;
            try collectTopLevel(self.arena, body.items, prefix, &top);
            mod.fn_only = std.StringHashMap(void).init(self.arena);
            mod.has_fn_only = true;
            var eit0 = mod.exports.keyIterator();
            while (eit0.next()) |k| if (!top.contains(k.*)) try mod.fn_only.put(k.*, {});
        }
        try self.importsAsAssignments(body.items, &mod.exports);
        try moduleDirs(self.arena, body.items, self.import_sites.items);
        // `sys.modules[__name__] = other` (`decimal` is `_pydecimal` when
        // there is no C version): importing this module gives that one, so
        // its names are this module's, and its `__all__` and modules.
        var swapped: ?*Module = null;
        // (Also in a block of module code: `try: from _decimal import *` /
        // `except ImportError: ... sys.modules[__name__] = _pydecimal`.)
        var module_stmts = std.ArrayList(*Node).empty;
        try moduleLevelStmts(self.arena, body.items, &module_stmts);
        for (module_stmts.items) |st| {
            if (st.kind != .assign) continue;
            const tn = st.data.assign.target_node orelse continue;
            if (tn.kind != .index or st.data.assign.value.kind != .identifier) continue;
            const ix = tn.data.index;
            if (ix.index.kind != .identifier or !std.mem.eql(u8, ix.index.data.identifier.name, "__name__")) continue;
            if (ix.target.kind != .member or !std.mem.eql(u8, ix.target.data.member.name, "modules")) continue;
            const other_prefix = bindings.chains.get(st.data.assign.value.data.identifier.name) orelse continue;
            var cit = self.cache.valueIterator();
            while (cit.next()) |om| if (std.mem.eql(u8, om.*.prefix, other_prefix)) {
                swapped = om.*;
                mod.all = om.*.all;
                mod.all_dynamic = om.*.all_dynamic;
                var oit = om.*.exports.iterator();
                while (oit.next()) |e| if (!mod.exports.contains(e.key_ptr.*)) try mod.exports.put(e.key_ptr.*, e.value_ptr.*);
            };
        }
        {
            var eit = mod.exports.valueIterator();
            while (eit.next()) |v| try all_flat.put(self.arena, v.*, {});
        }
        // Lo que el módulo importa también es un atributo suyo: `import rp`
        // y luego `rp.f`, con `from ._impl import f` en `rp/__init__.py`.
        {
            var bit = bindings.names.iterator();
            while (bit.next()) |e| if (!mod.exports.contains(e.key_ptr.*)) {
                try mod.exports.put(e.key_ptr.*, e.value_ptr.*);
                // `rp.f` se escribe `zy_rp__f`: es el nombre importado.
                try reexports.put(self.arena, try std.fmt.allocPrint(self.arena, "{s}{s}", .{ prefix, e.key_ptr.* }), e.value_ptr.*);
            };
        }
        // The modules it binds are names of it too (`from pkg import sub`
        // in `pkg/__init__.py`, then `from pkg import *`).
        if (swapped) |om| {
            var cit = om.chains.iterator();
            while (cit.next()) |e| try mod.chains.put(e.key_ptr.*, e.value_ptr.*);
        } else {
            var cit = bindings.chains.iterator();
            while (cit.next()) |e| if (!Bindings.builtinChain(e.key_ptr.*, e.value_ptr.*)) try mod.chains.put(e.key_ptr.*, e.value_ptr.*);
        }
        try mod_exports.put(self.arena, prefix, mod);
        const compartment = self.compartments.contains(dotted);
        if (compartment) try mod.exports.put("__zy_arranque", try std.fmt.allocPrint(self.arena, "{s}__zy_arranque", .{prefix}));
        var it = mod.exports.iterator();
        while (it.next()) |e| try bindings.names.put(e.key_ptr.*, e.value_ptr.*);
        // Para un compartimento, `__name__` es "__main__": es el programa
        // principal de su compartimento.
        try renameBody(self.arena, body.items, &bindings, if (compartment) "__main__" else pyModuleName(dotted));

        var run = std.ArrayList(*Node).empty;
        // `if __name__ == "__main__":` became a comparison of two literals:
        // decided here, so the branch that never runs is not compiled (in a
        // library it is usually a demo that needs things the program lacks).
        var decided = std.ArrayList(*Node).empty;
        for (body.items) |st| {
            if (constStringIf(st)) |taken| {
                for (taken) |t| try decided.append(self.arena, t);
            } else try decided.append(self.arena, st);
        }
        // `@dataclass` (CPython's own) done where its class statement runs,
        // then a default that may change evaluated where its `def` runs.
        decided = std.ArrayList(*Node).fromOwnedSlice(try self.dataclasses(decided.items));
        decided = std.ArrayList(*Node).fromOwnedSlice(try @import("../desugar/default_args.zig").defaultsAtDef(self.arena, decided.items, prefix));
        // A name the module binds more than once (`def f` and `f = ...`, two
        // `def f`, `class C` and then `from _c import *`): there a `def` or a
        // `class` is the assignment it is in Python, of a function or class
        // of its own, where the module's code has it, so each read of the
        // name sees what the variable holds then (the last binding wins).
        var counts = std.StringHashMap(usize).init(self.arena);
        try countBindings(decided.items, &counts);
        var latest = std.StringHashMap([]const u8).init(self.arena);
        for (decided.items) |st| {
            if (st.kind == .class_def) try self.classBases(st, &latest);
            const rebound = try self.rebindDef(st, &counts, false);
            if (rebound) |def| {
                if (def.kind == .class_def) try self.classBases(def, &latest);
                try self.defs.append(self.arena, def);
                // Where the class statement ran: its class variables that
                // read other names are computed there (codegen).
                if (def.kind == .class_def and !compartment) try run.append(self.arena, try classMarker(self.arena, def));
                // A decorated `def` bound so: its decorators run there,
                // before the name takes what they give.
                if (def.kind == .function_def and def.data.function_def.decorators.len > 0 and !compartment) try run.append(self.arena, try defMarker(self.arena, def));
            }
            try self.noteBindings(st, rebound, &latest);
            switch (st.kind) {
                .function_def => {
                    try self.defs.append(self.arena, st);
                    if (!compartment and st.data.function_def.decorators.len > 0) try run.append(self.arena, try defMarker(self.arena, st));
                },
                .class_def => {
                    try self.defs.append(self.arena, st);
                    if (!compartment) try run.append(self.arena, try classMarker(self.arena, st));
                },
                else => try run.append(self.arena, st),
            }
        }
        {
            var lit = latest.iterator();
            while (lit.next()) |kv| try self.class_bindings.put(self.arena, kv.key_ptr.*, kv.value_ptr.*);
        }
        if (debug_link) std.debug.print("done {s}\n", .{path});
        var defs_set = std.StringHashMap(void).init(self.arena);
        for (body.items) |st| switch (st.kind) {
            .function_def => try defs_set.put(st.data.function_def.name, {}),
            .class_def => try defs_set.put(st.data.class_def.name, {}),
            else => {},
        };
        // A special method's name given to another of its names (`__le__ =
        // le` in operator, `le` its own or imported): CPython's module holds
        // it as an attribute of its own; on its object's class
        // (`moduleObjects`) it would be the module's operator. Not one of
        // its variables. (A data dunder, `__all__`, has a value of its own.)
        var fn_dunders = std.StringHashMap(void).init(self.arena);
        for (body.items) |st| if (st.kind == .assign and st.data.assign.target_node == null and st.data.assign.value.kind == .identifier) {
            // (Its own name or the flat one, `<prefix>__le__`.)
            const t = st.data.assign.target;
            const short = if (std.mem.startsWith(u8, t, prefix)) t[prefix.len..] else t;
            if (short.len > 4 and std.mem.startsWith(u8, short, "__") and std.mem.endsWith(u8, short, "__"))
                try fn_dunders.put(try std.mem.concat(self.arena, u8, &.{ prefix, short }), {});
        };
        // Its variables: the names its code assigns (a loop's variable is
        // not one of the module's slots).
        var vars = std.ArrayList([]const u8).empty;
        {
            var eit = counts.keyIterator();
            while (eit.next()) |v| {
                const flat = v.*;
                if (!std.mem.startsWith(u8, flat, prefix) or flat.len == prefix.len or defs_set.contains(flat) or fn_dunders.contains(flat)) continue;
                if (std.mem.indexOf(u8, flat[prefix.len..], "__zy_") != null) continue;
                try vars.append(self.arena, flat);
            }
        }
        mod.vars = vars.items;
        mod.can_fail = self.module_level_fails > 0;
        if (compartment) {
            try self.defs.append(self.arena, try compartmentEntry(self.arena, vars.items, mod.exports.get("__zy_arranque").?, run.items));
        } else {
            // The module's code stays module code for every pass; between
            // its markers, the code generator makes of it the function that
            // runs it on its first import (codegen/mod/program.zig,
            // `emitModuleInits`).
            const line: usize = if (run.items.len > 0) run.items[0].line else 1;
            const file: u16 = if (run.items.len > 0) run.items[0].file else 0;
            const begin = try marker(self.arena, line, file, try std.fmt.allocPrint(self.arena, "\x00module:{s}:", .{prefix}));
            try self.inits.append(self.arena, begin);
            try self.inits.appendSlice(self.arena, run.items);
            try self.inits.append(self.arena, try marker(self.arena, line, file, try std.fmt.allocPrint(self.arena, "\x00endmodule:{s}", .{prefix})));
            try self.init_fns.append(self.arena, .{ .node = begin, .mod = mod });
        }
        _ = self.loading.remove(path);
        try self.cache.put(path, mod);
        return mod;
    }

    /// In the place of an import statement, what runs the code of the
    /// modules it brings, the first time (`marker`): Python runs a
    /// module when an import of it runs. Gives the statement the import's
    /// names may be bound after (`import_sites`).
    fn initCalls(self: *Linker, site: *Node, prefixes: []const []const u8, line: usize, col: usize, file: u16) LinkError!*Node {
        var calls = std.ArrayList(*Node).empty;
        var seen = std.StringHashMap(void).init(self.arena);
        for (prefixes) |p| {
            const m = mod_exports.get(p) orelse self.partialByPrefix(p) orelse continue;
            if (m.init == null or seen.contains(m.prefix)) continue;
            try seen.put(m.prefix, {});
            try calls.append(self.arena, try marker(self.arena, line, file, try std.fmt.allocPrint(self.arena, "\x00import:{s}", .{m.prefix})));
        }
        if (calls.items.len == 0) {
            site.* = .{ .kind = .pass_stmt, .line = line, .col = col, .file = file, .data = .{ .pass_stmt = {} } };
            return site;
        }
        // After a `pass`: a marker is a string statement, and first in a
        // body it would be taken for the docstring.
        const p = try self.arena.create(Node);
        p.* = .{ .kind = .pass_stmt, .line = line, .col = col, .file = file, .data = .{ .pass_stmt = {} } };
        try calls.insert(self.arena, 0, p);
        const cond = try self.arena.create(Node);
        cond.* = .{ .kind = .bool_literal, .line = line, .col = col, .file = file, .data = .{ .bool_literal = .{ .value = true } } };
        site.* = .{ .kind = .if_stmt, .line = line, .col = col, .file = file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = calls.items, .else_body = null } } };
        // (At module level the block is flattened: its last call stays.)
        return calls.items[calls.items.len - 1];
    }

    /// The imports of a module named when they run: `__import__(name,
    /// globals, locals, fromlist, level)` becomes `__zy_import_dyn(name,
    /// fromlist)` (`importTable`), which stdlib/importlib's `import_module`
    /// calls too. What the name's text says is linked: the module (`"a.b"`)
    /// or every module of a package (`"encodings." + x`).
    fn dynamicImports(self: *Linker, body: []*Node, dir: []const u8) LinkError!void {
        const C = struct {
            calls: std.ArrayList(*Node) = .empty,
            a: std.mem.Allocator,
            fn go(c: *@This(), n: *Node) void {
                if (n.kind == .call) {
                    const ce = n.data.call.callee;
                    const nm: []const u8 = if (ce.kind == .identifier) ce.data.identifier.name else if (ce.kind == .member) ce.data.member.name else "";
                    if (std.mem.eql(u8, nm, "__import__") or std.mem.eql(u8, nm, "import_module") or std.mem.eql(u8, nm, "__zy_import_dyn"))
                        c.calls.append(c.a, n) catch {};
                }
                ast.forEachChild(n, c, go);
            }
        };
        var c = C{ .a = self.arena };
        for (body) |st| C.go(&c, st);
        for (c.calls.items) |n| {
            const call = &n.data.call;
            var name: ?*Node = if (call.args.len > 0) call.args[0] else null;
            var fromlist: ?*Node = if (call.args.len > 3) call.args[3] else null;
            for (call.kwargs) |kw| {
                if (std.mem.eql(u8, kw.name, "name")) name = kw.value;
                if (std.mem.eql(u8, kw.name, "fromlist")) fromlist = kw.value;
            }
            const nm = name orelse continue;
            // (stdlib/importlib's own: its callers' names say which.)
            if (call.callee.kind == .identifier and std.mem.eql(u8, call.callee.data.identifier.name, "__zy_import_dyn")) {
                self.dyn_imports = true;
                continue;
            }
            if (call.callee.kind == .identifier and std.mem.eql(u8, call.callee.data.identifier.name, "__import__")) {
                const none = try self.arena.create(Node);
                none.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                const args = try self.arena.alloc(*Node, 2);
                args[0] = nm;
                args[1] = fromlist orelse none;
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_import_dyn" } } };
                n.data.call = .{ .callee = callee, .args = args };
            }
            self.dyn_imports = true;
            // The text the name starts with.
            const text: ?[]const u8 = switch (nm.kind) {
                .string_literal => nm.data.string_literal.value,
                .binary_op => if (nm.data.binary_op.op == .add and nm.data.binary_op.left.kind == .string_literal) nm.data.binary_op.left.data.string_literal.value else null,
                .fstring => if (nm.data.fstring.parts.len > 0 and nm.data.fstring.parts[0].kind == .string_literal) nm.data.fstring.parts[0].data.string_literal.value else null,
                else => null,
            };
            const t = text orelse {
                // Any module of the program.
                self.dyn_all = true;
                continue;
            };
            const whole = nm.kind == .string_literal or (nm.kind == .fstring and nm.data.fstring.parts.len == 1);
            if (whole) {
                try self.loadDynamic(t, dir, n);
                continue;
            }
            // `"pkg." + x`: the modules of the package (`"pkg.ab" + x`: those
            // whose names start so).
            const dot = std.mem.lastIndexOfScalar(u8, t, '.') orelse {
                self.dyn_all = true;
                continue;
            };
            const pkg = t[0..dot];
            const start = t[dot + 1 ..];
            // (Its own table: only those modules, not every one a name of
            // another call may say.)
            if (n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_import_dyn")) {
                var k: usize = self.dyn_prefixes.items.len;
                for (self.dyn_prefixes.items, 0..) |dp, i| if (std.mem.eql(u8, dp, t)) {
                    k = i;
                };
                if (k == self.dyn_prefixes.items.len) try self.dyn_prefixes.append(self.arena, t);
                n.data.call.callee.data.identifier.name = try std.fmt.allocPrint(self.arena, "__zy_import_dyn_{d}", .{k});
            }
            try self.loadDynamic(pkg, dir, n);
            const found = try self.resolve(pkg, dir) orelse continue;
            if (!std.mem.endsWith(u8, found.path, "/__init__.py")) continue;
            const pdir = std.fs.path.dirname(found.path) orelse continue;
            var d = std.Io.Dir.cwd().openDir(self.io, pdir, .{ .iterate = true }) catch continue;
            defer d.close(self.io);
            var names = std.ArrayList([]const u8).empty;
            var it = d.iterate();
            while (it.next(self.io) catch null) |e| {
                const stem: []const u8 = if (e.kind == .file and std.mem.endsWith(u8, e.name, ".py"))
                    e.name[0 .. e.name.len - 3]
                else if (e.kind == .directory) e.name else continue;
                if (std.mem.eql(u8, stem, "__init__") or !std.mem.startsWith(u8, stem, start) or std.mem.indexOfScalar(u8, stem, '.') != null) continue;
                try names.append(self.arena, try self.arena.dupe(u8, stem));
            }
            std.mem.sort([]const u8, names.items, {}, struct {
                fn lt(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.lessThan(u8, x, y);
                }
            }.lt);
            for (names.items) |stem| try self.loadDynamic(try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ pkg, stem }), dir, n);
        }
    }

    /// A module a name of `dynamicImports` may name, and its packages:
    /// linked (one that is not there is the ModuleNotFoundError of the
    /// import that names it, when it runs).
    fn loadDynamic(self: *Linker, dotted: []const u8, dir: []const u8, at: *Node) LinkError!void {
        var k: usize = 0;
        while (true) {
            const end = std.mem.indexOfScalarPos(u8, dotted, k, '.') orelse dotted.len;
            const saved_file = self.cur_file;
            const part = dotted[0..end];
            try self.dyn_names.put(self.arena, part, {});
            // (A module another name stands for, `os.path`: that one; a
            // native one has no file, its object is the table's.)
            _ = self.loadModule(moduleAlias(part) orelse part, dir, at) catch |e| {
                if (e != LinkError.ModuleNotFound) return e;
                self.diag = null;
                self.cur_file = saved_file;
                if (stdlib.findModule(part) == null) return;
            };
            if (end == dotted.len) return;
            k = end + 1;
        }
    }

    /// `__zy_import_dyn(name, fromlist)` (`dynamicImports`): the module
    /// `name` (with a `fromlist`) or its top package, from a table of the
    /// modules the names can be (all of the program's, for a name of which
    /// nothing is known), each run on its first import (`marker`):
    ///
    ///     def __zy_import_one(name):
    ///         if name == "a.b": <run a.b>; return <a.b's object>
    ///         ...
    ///         raise ModuleNotFoundError("No module named '" + name + "'")
    fn importTable(self: *Linker) LinkError!void {
        const a = self.arena;
        var mods = std.ArrayList(*Module).empty;
        var it = self.cache.valueIterator();
        while (it.next()) |m| if (m.*.init != null and (self.dyn_all or self.dyn_names.contains(m.*.dotted))) try mods.append(a, m.*);
        std.mem.sort(*Module, mods.items, {}, struct {
            fn lt(_: void, x: *Module, y: *Module) bool {
                return std.mem.lessThan(u8, x.dotted, y.dotted);
            }
        }.lt);
        const nameId = struct {
            fn f(al: std.mem.Allocator) !*Node {
                return mkIdentAt(al, 1, 0, "name");
            }
        }.f;
        // Each module by its name, and by the other name it has (`os.path`
        // is `posixpath`, `module_aliases`).
        const Entry = struct { name: []const u8, m: *Module };
        var entries = std.ArrayList(Entry).empty;
        for (mods.items) |m| try entries.append(a, .{ .name = m.dotted, .m = m });
        for (module_aliases) |al| {
            if (!(self.dyn_all or self.dyn_names.contains(al[0]))) continue;
            const m = self.by_dotted.get(al[1]) orelse continue;
            if (m.init == null) continue;
            try entries.append(a, .{ .name = al[0], .m = m });
        }
        // A native module a name says (`import_module("json")`): its object
        // (`moduleObjects`), as `m = json` gives it; it runs nothing.
        const Native = struct { name: []const u8, prefix: []const u8, ext_prefix: ?[]const u8 };
        var natives = std.ArrayList(Native).empty;
        for (self.dyn_names.keys()) |dn| {
            if (stdlib.findModule(dn) == null) continue;
            var python = false;
            for (entries.items) |e| python = python or std.mem.eql(u8, e.name, dn);
            if (!python) {
                const flat = try flatDots(a, dn);
                const pfx = try std.fmt.allocPrint(a, "__zy_{s}_", .{flat});
                var ext_pfx: ?[]const u8 = null;
                const ext = try std.fmt.allocPrint(a, "_ext.{s}", .{dn});
                if (try self.resolve(ext, self.root_dir) != null) {
                    const dummy = try mkIdentAt(a, 1, 0, dn);
                    const em = try self.loadModule(ext, self.root_dir, dummy);
                    ext_pfx = em.prefix;
                    var eit = em.exports.iterator();
                    while (eit.next()) |e| {
                        const fl = try std.fmt.allocPrint(a, "__zy_{s}_{s}", .{ flat, e.key_ptr.* });
                        if (!reexports.contains(fl)) try reexports.put(a, fl, e.value_ptr.*);
                    }
                }
                try natives.append(a, .{ .name = dn, .prefix = pfx, .ext_prefix = ext_pfx });
            }
        }
        // The table of every module a name may say, then one per text the
        // names of a call start with (`dyn_prefixes`).
        var ti: usize = 0;
        while (ti <= self.dyn_prefixes.items.len) : (ti += 1) {
        const filter: ?[]const u8 = if (ti == 0) null else self.dyn_prefixes.items[ti - 1];
        const Fit = struct {
            /// `name` is a module the text can start the name of, or one
            /// of its packages.
            fn f(flt: ?[]const u8, name: []const u8) bool {
                const t = flt orelse return true;
                if (std.mem.startsWith(u8, name, t)) return true;
                return t.len > name.len and std.mem.startsWith(u8, t, name) and t[name.len] == '.';
            }
        };
        var stmts = std.ArrayList(*Node).empty;
        for (natives.items) |nv| {
            if (!Fit.f(filter, nv.name)) continue;
            try mod_values.put(std.heap.page_allocator, nv.prefix, {});
            const lit = try a.create(Node);
            lit.* = .{ .kind = .string_literal, .line = 1, .col = 1, .data = .{ .string_literal = .{ .value = nv.name } } };
            const cond = try a.create(Node);
            cond.* = .{ .kind = .binary_op, .line = 1, .col = 1, .data = .{ .binary_op = .{ .op = .eq, .left = try nameId(a), .right = lit } } };
            const ret = try a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = 1, .col = 1, .data = .{ .return_stmt = .{ .value = try mkIdentAt(a, 1, 0, try std.fmt.allocPrint(a, "{s}zy_modobj", .{nv.prefix})) } } };
            const then = if (nv.ext_prefix) |ep| blk: {
                const t = try a.alloc(*Node, 2);
                t[0] = try marker(a, 1, 0, try std.fmt.allocPrint(a, "\x00import:{s}", .{ep}));
                t[1] = ret;
                break :blk t;
            } else blk: {
                const t = try a.alloc(*Node, 1);
                t[0] = ret;
                break :blk t;
            };
            const ifs = try a.create(Node);
            ifs.* = .{ .kind = .if_stmt, .line = 1, .col = 1, .data = .{ .if_stmt = .{ .cond = cond, .then_body = then, .else_body = null } } };
            try stmts.append(a, ifs);
        }
        // `__import__("__main__")`: the program's module (`main_obj`).
        if (self.main_obj and Fit.f(filter, "__main__")) {
            const lit = try a.create(Node);
            lit.* = .{ .kind = .string_literal, .line = 1, .col = 1, .data = .{ .string_literal = .{ .value = "__main__" } } };
            const cond = try a.create(Node);
            cond.* = .{ .kind = .binary_op, .line = 1, .col = 1, .data = .{ .binary_op = .{ .op = .eq, .left = try nameId(a), .right = lit } } };
            const ret = try a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = 1, .col = 1, .data = .{ .return_stmt = .{ .value = try mkIdentAt(a, 1, 0, "zy_zy_modobj") } } };
            const then = try a.alloc(*Node, 1);
            then[0] = ret;
            const ifs = try a.create(Node);
            ifs.* = .{ .kind = .if_stmt, .line = 1, .col = 1, .data = .{ .if_stmt = .{ .cond = cond, .then_body = then, .else_body = null } } };
            try stmts.append(a, ifs);
        }
        for (entries.items) |e| {
            if (!Fit.f(filter, e.name)) continue;
            const m = e.m;
            try mod_values.put(std.heap.page_allocator, m.prefix, {});
            const lit = try a.create(Node);
            lit.* = .{ .kind = .string_literal, .line = 1, .col = 1, .data = .{ .string_literal = .{ .value = e.name } } };
            const cond = try a.create(Node);
            cond.* = .{ .kind = .binary_op, .line = 1, .col = 1, .data = .{ .binary_op = .{ .op = .eq, .left = try nameId(a), .right = lit } } };
            const ret = try a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = 1, .col = 1, .data = .{ .return_stmt = .{ .value = try mkIdentAt(a, 1, 0, try std.fmt.allocPrint(a, "{s}zy_modobj", .{m.prefix})) } } };
            const then = try a.alloc(*Node, 2);
            const active_only = filter == null and !self.dyn_names.contains(e.name);
            then[0] = try marker(a, 1, 0, try std.fmt.allocPrint(a, "{s}{s}", .{ if (active_only) "\x00import_active:" else "\x00import:", m.prefix }));
            then[1] = ret;
            const ifs = try a.create(Node);
            ifs.* = .{ .kind = .if_stmt, .line = 1, .col = 1, .data = .{ .if_stmt = .{ .cond = cond, .then_body = then, .else_body = null } } };
            try stmts.append(a, ifs);
        }
        {
            const l1 = try a.create(Node);
            l1.* = .{ .kind = .string_literal, .line = 1, .col = 1, .data = .{ .string_literal = .{ .value = "No module named '" } } };
            const l2 = try a.create(Node);
            l2.* = .{ .kind = .string_literal, .line = 1, .col = 1, .data = .{ .string_literal = .{ .value = "'" } } };
            const s1 = try a.create(Node);
            s1.* = .{ .kind = .binary_op, .line = 1, .col = 1, .data = .{ .binary_op = .{ .op = .add, .left = l1, .right = try nameId(a) } } };
            const s2 = try a.create(Node);
            s2.* = .{ .kind = .binary_op, .line = 1, .col = 1, .data = .{ .binary_op = .{ .op = .add, .left = s1, .right = l2 } } };
            const args = try a.alloc(*Node, 1);
            args[0] = s2;
            const call = try a.create(Node);
            call.* = .{ .kind = .call, .line = 1, .col = 1, .data = .{ .call = .{ .callee = try mkIdentAt(a, 1, 0, "ModuleNotFoundError"), .args = args } } };
            const r = try a.create(Node);
            r.* = .{ .kind = .raise_stmt, .line = 1, .col = 1, .data = .{ .raise_stmt = .{ .value = call } } };
            try stmts.append(a, r);
        }
        const sfx: []const u8 = if (ti == 0) "" else try std.fmt.allocPrint(a, "_{d}", .{ti - 1});
        const ps = try a.alloc(ast.Param, 1);
        ps[0] = .{ .name = "name" };
        const one = try a.create(Node);
        one.* = .{ .kind = .function_def, .line = 1, .col = 1, .data = .{ .function_def = .{ .name = try std.fmt.allocPrint(a, "__zy_import_one{s}", .{sfx}), .params = ps, .body = stmts.items } } };
        try self.defs.append(a, one);
        const src = try std.fmt.allocPrint(a,
            \\def __zy_import_dyn{s}(name, fromlist=None):
            \\    if name == "builtins":
            \\        return __zy_sys___zy_builtins_module()
            \\    m = __zy_import_one{s}(name)
            \\    if fromlist:
            \\        return m
            \\    return __zy_import_one{s}(name.partition(".")[0])
            \\
        , .{ sfx, sfx, sfx });
        var lex = lexer.Lexer.init(a, src);
        const toks = lex.tokenize() catch return LinkError.ModuleParseError;
        var p = parser.Parser.init(a, toks);
        const prog = p.parseProgram() catch return LinkError.ModuleParseError;
        try self.defs.appendSlice(a, prog.data.program.body);
        }
    }

    /// `IntEnum._convert_('AddressFamily', __name__, lambda C: ...,
    /// source=None)` at module level (socket, signal, ssl): the enumeration
    /// of the module's names (or `source`'s) the filter takes, made when
    /// linking, as CPython makes it when the module runs:
    ///
    ///     class AddressFamily(IntEnum):
    ///         AF_INET = <AF_INET's value> ...
    ///     AF_INET = AddressFamily.AF_INET ...
    ///
    /// Each name is then the member (`module_globals.update(__members__)`).
    /// The members go by name: equal values keep the first name, as
    /// CPython's sort by (value, name) does.
    fn enumConverts(self: *Linker, body: *std.ArrayList(*Node), b: *Bindings, prefix: []const u8) LinkError!void {
        var i: usize = 0;
        while (i < body.items.len) : (i += 1) {
            const st = body.items[i];
            const call: *Node = switch (st.kind) {
                .expr_stmt => st.data.expr_stmt.expr,
                .assign => st.data.assign.value,
                else => continue,
            };
            if (call.kind != .call) continue;
            const c = call.data.call;
            if (c.callee.kind != .member or !std.mem.eql(u8, c.callee.data.member.name, "_convert_")) continue;
            if (c.args.len < 3 or c.args[0].kind != .string_literal or c.args[2].kind != .lambda_expr) continue;
            const lam = c.args[2].data.lambda_expr;
            if (lam.params.len != 1) continue;
            const base = dottedText(self.arena, c.callee.data.member.target) orelse continue;
            const cname = c.args[0].data.string_literal.value;
            var source: ?*Node = if (c.args.len > 3) c.args[3] else null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "source")) {
                source = kw.value;
            };
            // The names the filter looks at, with what each holds.
            var cands = std.StringHashMap([]const u8).init(self.arena);
            if (source) |src| {
                const sp = if (src.kind == .identifier) b.chains.get(src.data.identifier.name) else null;
                const m = mod_exports.get(sp orelse continue) orelse continue;
                var it = m.exports.iterator();
                while (it.next()) |e| try cands.put(e.key_ptr.*, e.value_ptr.*);
            } else {
                var it = b.names.iterator();
                while (it.next()) |e| try cands.put(e.key_ptr.*, e.value_ptr.*);
                var own = std.StringHashMap([]const u8).init(self.arena);
                try collectTopLevel(self.arena, body.items[0..i], prefix, &own);
                var oit = own.iterator();
                while (oit.next()) |e| try cands.put(e.key_ptr.*, e.value_ptr.*);
            }
            var picked = std.ArrayList([]const u8).empty;
            var cit = cands.keyIterator();
            while (cit.next()) |k| {
                const v = evalFilter(self.arena, lam.body, lam.params[0].name, k.*) orelse
                    return self.fail(try std.fmt.allocPrint(self.arena, "the filter of {s}._convert_ is not a test of the name's text the linker can work out", .{base}), st, LinkError.ModuleParseError);
                if (filterTruthy(v)) try picked.append(self.arena, k.*);
            }
            std.mem.sort([]const u8, picked.items, {}, struct {
                fn lt(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.order(u8, x, y) == .lt;
                }
            }.lt);
            var src = std.ArrayList(u8).empty;
            try src.print(self.arena, "class {s}({s}):\n", .{ cname, base });
            if (picked.items.len == 0) try src.appendSlice(self.arena, "    pass\n");
            for (picked.items) |n| try src.print(self.arena, "    {s} = {s}\n", .{ n, cands.get(n).? });
            for (picked.items) |n| try src.print(self.arena, "{s} = {s}.{s}\n", .{ n, cname, n });
            if (st.kind == .assign) try src.print(self.arena, "{s} = {s}\n", .{ st.data.assign.target, cname });
            var lex = lexer.Lexer.init(self.arena, src.items);
            const toks = lex.tokenize() catch return LinkError.ModuleParseError;
            var p = parser.Parser.init(self.arena, toks);
            const prog = p.parseProgram() catch return LinkError.ModuleParseError;
            const P = struct {
                at: *Node,
                fn visit(pp: *@This(), m: *Node) void {
                    m.line = pp.at.line;
                    m.col = pp.at.col;
                    m.file = pp.at.file;
                    ast.forEachChild(m, pp, visit);
                }
            };
            var pp = P{ .at = st };
            for (prog.data.program.body) |n| pp.visit(n);
            if (prog.data.program.body.len > 0 and prog.data.program.body[0].kind == .class_def) {
                for (prog.data.program.body[0].data.class_def.class_attrs) |ca| pp.visit(ca);
            }
            try body.replaceRange(self.arena, i, 1, prog.data.program.body);
            i += prog.data.program.body.len - 1;
        }
    }

    /// A name an import binds that the code binds otherwise too (`try:
    /// from binascii import b2a_qp` / `except ImportError: b2a_qp = None`,
    /// `from _locale import *` then `def localeconv()`): one variable of the
    /// module (or program), and the import is the assignment of what it
    /// imports, where it is, as in Python.
    fn importsAsAssignments(self: *Linker, body: []*Node, own: *const std.StringHashMap([]const u8)) LinkError!void {
        var counts = std.StringHashMap(usize).init(self.arena);
        try countBindings(body, &counts);
        for (self.import_sites.items) |site| {
            var asgs = std.ArrayList(*Node).empty;
            for (site.pairs) |pr| {
                if (!counts.contains(pr[0]) or !own.contains(pr[0])) continue;
                const st = site.node;
                const v = try self.arena.create(Node);
                v.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = pr[1] } } };
                const asg = try self.arena.create(Node);
                asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = pr[0], .value = v } } };
                try asgs.append(self.arena, asg);
            }
            if (asgs.items.len == 0) continue;
            const st = site.node;
            // After what runs the module (`initCalls`).
            if (st.kind != .pass_stmt) {
                const first = try self.arena.create(Node);
                first.* = st.*;
                try asgs.insert(self.arena, 0, first);
            }
            const cond = try self.arena.create(Node);
            cond.* = .{ .kind = .bool_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .bool_literal = .{ .value = true } } };
            st.* = .{ .kind = .if_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = asgs.items, .else_body = null } } };
        }
    }

    /// A module still loading (an import cycle), by its prefix.
    fn partialByPrefix(self: *Linker, prefix: []const u8) ?*Module {
        var it = self.partial.valueIterator();
        while (it.next()) |m| if (std.mem.eql(u8, m.*.prefix, prefix)) return m.*;
        return null;
    }

    /// Each module's code runs after that of the package it is in (`import
    /// a.b.c` runs `a`, then `a.b`, then `a.b.c`), whoever starts it: the
    /// package's run first, from the module's own (its opening `marker`).
    fn parentInits(self: *Linker) LinkError!void {
        for (self.init_fns.items) |x| {
            const dot = std.mem.lastIndexOfScalar(u8, x.mod.dotted, '.') orelse continue;
            const parent = self.by_dotted.get(x.mod.dotted[0..dot]) orelse continue;
            if (parent.init == null) continue;
            // `"\x00module:<prefix>:<package's prefix>"`.
            x.node.data.expr_stmt.expr.data.string_literal.value = try std.fmt.allocPrint(self.arena, "\x00module:{s}:{s}", .{ x.mod.prefix, parent.prefix });
        }
    }
    const Found = struct { path: []const u8, src: []const u8 };

    /// `globals().update(mod.Cls.__members__)` with `Cls` an enumeration of
    /// another module (`http.client` and `http.HTTPStatus`): one module name
    /// per member, `NAME = mod.Cls.NAME`, read from that module's source.
    fn foreignMembersUpdate(self: *Linker, prog: *Node, dir: []const u8) LinkError!void {
        var out = std.ArrayList(*Node).empty;
        var any = false;
        for (prog.data.program.body) |st| {
            const hit = blk: {
                if (st.kind != .expr_stmt) break :blk null;
                const e = st.data.expr_stmt.expr;
                if (e.kind != .call or e.data.call.args.len != 1 or e.data.call.callee.kind != .member) break :blk null;
                const cal = e.data.call.callee.data.member;
                if (!std.mem.eql(u8, cal.name, "update") or cal.target.kind != .call) break :blk null;
                const g = cal.target.data.call;
                if (g.callee.kind != .identifier or !std.mem.eql(u8, g.callee.data.identifier.name, "globals")) break :blk null;
                const arg = e.data.call.args[0];
                if (arg.kind != .member or !std.mem.eql(u8, arg.data.member.name, "__members__")) break :blk null;
                const cls = arg.data.member.target;
                if (cls.kind != .member or cls.data.member.target.kind != .identifier) break :blk null;
                break :blk cls;
            };
            const cls = hit orelse {
                try out.append(self.arena, st);
                continue;
            };
            const modname = cls.data.member.target.data.identifier.name;
            const cname = cls.data.member.name;
            const found = (self.resolve(modname, dir) catch null) orelse {
                try out.append(self.arena, st);
                continue;
            };
            var lex = lexer.Lexer.init(self.arena, found.src);
            const toks = lex.tokenize() catch {
                try out.append(self.arena, st);
                continue;
            };
            var p = parser.Parser.init(self.arena, toks);
            const other = p.parseProgram() catch {
                try out.append(self.arena, st);
                continue;
            };
            var names = std.ArrayList([]const u8).empty;
            for (other.data.program.body) |os| if (os.kind == .class_def and std.mem.eql(u8, os.data.class_def.name, cname)) {
                for (os.data.class_def.class_attrs) |ca| {
                    if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
                    const nm = ca.data.assign.target;
                    if (nm.len == 0 or nm[0] == '_') continue;
                    try names.append(self.arena, nm);
                }
            };
            if (names.items.len == 0) {
                try out.append(self.arena, st);
                continue;
            }
            any = true;
            for (names.items) |nm| {
                const tgt_mod = try self.arena.create(Node);
                tgt_mod.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = modname } } };
                const tgt_cls = try self.arena.create(Node);
                tgt_cls.* = .{ .kind = .member, .line = st.line, .col = st.col, .file = st.file, .data = .{ .member = .{ .target = tgt_mod, .name = cname } } };
                const val = try self.arena.create(Node);
                val.* = .{ .kind = .member, .line = st.line, .col = st.col, .file = st.file, .data = .{ .member = .{ .target = tgt_cls, .name = nm } } };
                const asg = try self.arena.create(Node);
                asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = nm, .value = val } } };
                try out.append(self.arena, asg);
            }
        }
        if (any) prog.data.program.body = try out.toOwnedSlice(self.arena);
    }

    /// Apunta el paquete de la biblioteca estándar del que salió un módulo, la
    /// primera vez que se usa. Lo que interesa de él es su `build.zy`: las
    /// bibliotecas del sistema contra las que hay que enlazar viajan con la
    /// librería, no con el programa que la usa.
    fn notePackage(self: *Linker, path: []const u8) LinkError!void {
        if (self.stdlib_dir.len == 0) return;
        if (!std.mem.startsWith(u8, path, self.stdlib_dir)) return;
        const rest = path[self.stdlib_dir.len..];
        const start: usize = if (rest.len > 0 and rest[0] == '/') 1 else 0;
        const slash = std.mem.indexOfScalarPos(u8, rest, start, '/') orelse return;
        const dir = path[0 .. self.stdlib_dir.len + slash];
        for (self.used_packages.items) |d| {
            if (std.mem.eql(u8, d, dir)) return;
        }
        try self.used_packages.append(self.arena, try self.arena.dupe(u8, dir));
    }

    /// File for a dotted module path: `a.b` is `a/b.zy`, or the package file
    /// `a/b/__init__.zy`. Relative to the importing file's directory.
    /// `name.so`, `name.<etiqueta>.so` (`name.cpython-314-x86_64-linux-gnu.so`)
    /// o `.pyd`, en el directorio del programa o el actual, si no hay un
    /// módulo de Python con ese nombre. Su ruta absoluta.
    /// Find a CPython C-API extension module (`name.so`, `name.<tag>.so`,
    /// `.pyd`, or `.dylib`) for a plain or dotted module name (e.g. `pkg._cext`),
    /// searching the importing dir, program root dir, and `zy_packages/`.
    fn findExtension(self: *Linker, name: []const u8, dir: []const u8) LinkError!?[]const u8 {
        const last_dot = std.mem.lastIndexOfScalar(u8, name, '.');
        const leaf = if (last_dot) |d| name[d + 1 ..] else name;
        var sub_dir = std.ArrayList(u8).empty;
        if (last_dot) |d| {
            for (name[0..d]) |c| try sub_dir.append(self.arena, if (c == '.') '/' else c);
        }
        const root = if (self.root_dir.len > 0) self.root_dir else ".";
        const pkg_root = try std.fmt.allocPrint(self.arena, "{s}/zy_packages", .{root});
        const bases = [_][]const u8{ if (dir.len > 0) dir else ".", root, pkg_root, "zy_packages" };
        for (bases) |base| {
            const d = if (sub_dir.items.len > 0)
                try std.fmt.allocPrint(self.arena, "{s}/{s}", .{ base, sub_dir.items })
            else
                base;
            // A `.py` module with the same name takes precedence over `.so`.
            const py = try std.fmt.allocPrint(self.arena, "{s}/{s}.py", .{ d, leaf });
            if (std.Io.Dir.cwd().statFile(self.io, py, .{})) |_| return null else |_| {}
            var od = std.Io.Dir.cwd().openDir(self.io, d, .{ .iterate = true }) catch continue;
            defer od.close(self.io);
            var it = od.iterate();
            while (it.next(self.io) catch null) |e| {
                const n = e.name;
                if (!std.mem.startsWith(u8, n, leaf) or n.len <= leaf.len or n[leaf.len] != '.') continue;
                if (!std.mem.endsWith(u8, n, ".so") and !std.mem.endsWith(u8, n, ".pyd") and !std.mem.endsWith(u8, n, ".dylib")) continue;
                const rel = try std.fmt.allocPrint(self.arena, "{s}/{s}", .{ d, n });
                const abs = std.Io.Dir.cwd().realPathFileAlloc(self.io, rel, self.arena) catch rel;
                return abs;
            }
        }
        return null;
    }

    /// A module no source of the program or of the standard library gives:
    /// an extension of the installed CPython 3.14, the version whose C-API
    /// Zython provides (`_tkinter` for the standard tkinter), built for it
    /// (`.cpython-314-...so`) or for the stable ABI (`.abi3.so`).
    /// `ZYTHON_PYEXT_PATH` (`:`-separated) adds directories.
    fn findSystemExtension(self: *Linker, name: []const u8) LinkError!?[]const u8 {
        var dirs = std.ArrayList([]const u8).empty;
        if (pyext_path) |ev| {
            var pit = std.mem.splitScalar(u8, ev, ':');
            while (pit.next()) |d| if (d.len > 0) try dirs.append(self.arena, d);
        }
        for ([_][]const u8{ "/usr/lib/python3.14/lib-dynload", "/usr/lib64/python3.14/lib-dynload", "/usr/local/lib/python3.14/lib-dynload", "/opt/homebrew/lib/python3.14/lib-dynload", "/usr/lib/python3.14/site-packages", "/usr/local/lib/python3.14/site-packages" }) |d| try dirs.append(self.arena, d);
        for (dirs.items) |d| {
            var od = std.Io.Dir.cwd().openDir(self.io, d, .{ .iterate = true }) catch continue;
            defer od.close(self.io);
            var it = od.iterate();
            while (it.next(self.io) catch null) |e| {
                const n = e.name;
                if (!std.mem.startsWith(u8, n, name) or n.len <= name.len or n[name.len] != '.') continue;
                if (!std.mem.endsWith(u8, n, ".so")) continue;
                if (std.mem.indexOf(u8, n, ".cpython-314") == null and std.mem.indexOf(u8, n, ".abi3.") == null) continue;
                return try std.fmt.allocPrint(self.arena, "{s}/{s}", .{ d, n });
            }
        }
        return null;
    }

    fn resolve(self: *Linker, dotted: []const u8, dir: []const u8) LinkError!?Found {
        var rel = std.ArrayList(u8).empty;
        try rel.appendSlice(self.arena, dir);
        if (dir.len > 0) try rel.append(self.arena, '/');
        for (dotted) |c| try rel.append(self.arena, if (c == '.') '/' else c);
        const base = rel.items;
        var root_rel = std.ArrayList(u8).empty;
        try root_rel.appendSlice(self.arena, self.root_dir);
        if (self.root_dir.len > 0) try root_rel.append(self.arena, '/');
        for (dotted) |c| try root_rel.append(self.arena, if (c == '.') '/' else c);
        // The packages `zy add` installed (`zy_packages/` next to the
        // program).
        var pkg_rel = std.ArrayList(u8).empty;
        try pkg_rel.appendSlice(self.arena, if (self.root_dir.len > 0) self.root_dir else ".");
        try pkg_rel.appendSlice(self.arena, "/zy_packages/");
        for (dotted) |c| try pkg_rel.append(self.arena, if (c == '.') '/' else c);
        // Y por último la biblioteca estándar, que es lo que resuelve
        // `import lumo` esté donde esté el programa.
        var std_rel = std.ArrayList(u8).empty;
        if (self.stdlib_dir.len > 0) {
            try std_rel.appendSlice(self.arena, self.stdlib_dir);
            try std_rel.append(self.arena, '/');
            for (dotted) |c| try std_rel.append(self.arena, if (c == '.') '/' else c);
        }
        // Then the modules taken from CPython's `Lib/` (stdlib/cpython/, PSF
        // License): after Zython's own, which are faster and win.
        var cpy_rel = std.ArrayList(u8).empty;
        if (self.stdlib_dir.len > 0) {
            try cpy_rel.appendSlice(self.arena, self.stdlib_dir);
            try cpy_rel.appendSlice(self.arena, "/cpython/");
            for (dotted) |c| try cpy_rel.append(self.arena, if (c == '.') '/' else c);
        }
        // A module of the standard library importing another (`import
        // locale` from calendar, `import bz2` from compression/bz2.py): by
        // the absolute name, as Python's imports are; its own directory is
        // no place to look (Zython's own wins, and a package's module is not
        // the top-level one of the same name).
        const in_std = self.stdlib_dir.len > 0 and std.mem.startsWith(u8, dir, self.stdlib_dir) and
            (dir.len == self.stdlib_dir.len or dir[self.stdlib_dir.len] == '/');
        const bases = [_][]const u8{ if (in_std) "" else base, root_rel.items, pkg_rel.items, std_rel.items, cpy_rel.items };
        for (bases) |bs| {
            if (bs.len == 0) continue;
            // También `.py`: el invariante del proyecto es que el mismo
            // programa corra con `zy` y con `python3`, y un programa de varios
            // módulos solo puede hacerlo si sus imports resuelven en los dos.
            // Python no importa un `.zy`, así que un proyecto multi-módulo se
            // escribe en `.py` y lo entienden ambos.
            const cands = [_][]const u8{
                try std.fmt.allocPrint(self.arena, "{s}.zy", .{bs}),
                try std.fmt.allocPrint(self.arena, "{s}.py", .{bs}),
                try std.fmt.allocPrint(self.arena, "{s}/__init__.zy", .{bs}),
                try std.fmt.allocPrint(self.arena, "{s}/__init__.py", .{bs}),
            };
            for (cands) |c| {
                if (std.Io.Dir.cwd().readFileAlloc(self.io, c, self.arena, .limited(64 << 20))) |src| {
                    try self.notePackage(c);
                    if (bs.ptr == cpy_rel.items.ptr) uses_cpython_lib = true;
                    return .{ .path = c, .src = src };
                } else |_| {}
            }
        }
        return null;
    }
};

/// Every handler of the `try` takes only `ImportError` / `ModuleNotFoundError`.
fn onlyImportErrors(t: ast.Try) bool {
    if (t.handlers.len == 0) return false;
    for (t.handlers) |h| {
        if (h.types.len == 0) return false;
        for (h.types) |tn| if (!std.mem.eql(u8, tn, "ImportError") and !std.mem.eql(u8, tn, "ModuleNotFoundError")) return false;
    }
    return true;
}


fn mkIdent(a: std.mem.Allocator, at: *const Node, name: []const u8) !*Node {
    const n = try a.create(Node);
    n.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
    return n;
}

/// A value of the filter of `Enum._convert_` (`lambda C: C.isupper() and
/// C.startswith('AF_')`) evaluated for one name, when linking.
const FilterVal = union(enum) { b: bool, s: []const u8, strs: []const []const u8 };

fn filterTruthy(v: FilterVal) bool {
    return switch (v) {
        .b => |x| x,
        .s => |x| x.len > 0,
        .strs => |x| x.len > 0,
    };
}

/// The filter's expression `n` for the name `cand` bound to its parameter
/// `pname`, or null when it is not one the linker can work out (a pure test
/// of the name's text).
fn evalFilter(a: std.mem.Allocator, n: *Node, pname: []const u8, cand: []const u8) ?FilterVal {
    switch (n.kind) {
        .identifier => return if (std.mem.eql(u8, n.data.identifier.name, pname)) .{ .s = cand } else null,
        .string_literal => return .{ .s = n.data.string_literal.value },
        .bool_literal => return .{ .b = n.data.bool_literal.value },
        .tuple, .list => {
            const els = if (n.kind == .tuple) n.data.tuple.elements else n.data.list.elements;
            const out = a.alloc([]const u8, els.len) catch return null;
            for (els, 0..) |e, i| {
                if (e.kind != .string_literal) return null;
                out[i] = e.data.string_literal.value;
            }
            return .{ .strs = out };
        },
        .unary_op => {
            if (n.data.unary_op.op != .not) return null;
            const v = evalFilter(a, n.data.unary_op.operand, pname, cand) orelse return null;
            return .{ .b = !filterTruthy(v) };
        },
        .binary_op => {
            const bo = n.data.binary_op;
            const l = evalFilter(a, bo.left, pname, cand) orelse return null;
            switch (bo.op) {
                .logic_and => return if (!filterTruthy(l)) l else evalFilter(a, bo.right, pname, cand),
                .logic_or => return if (filterTruthy(l)) l else evalFilter(a, bo.right, pname, cand),
                else => {},
            }
            const r = evalFilter(a, bo.right, pname, cand) orelse return null;
            switch (bo.op) {
                .eq, .neq => {
                    if (l != .s or r != .s) return null;
                    const same = std.mem.eql(u8, l.s, r.s);
                    return .{ .b = if (bo.op == .eq) same else !same };
                },
                .in, .not_in => {
                    if (l != .s) return null;
                    const found = switch (r) {
                        .s => |x| std.mem.indexOf(u8, x, l.s) != null,
                        .strs => |xs| for (xs) |x| {
                            if (std.mem.eql(u8, x, l.s)) break true;
                        } else false,
                        .b => return null,
                    };
                    return .{ .b = if (bo.op == .in) found else !found };
                },
                else => return null,
            }
        },
        .index => {
            const t = evalFilter(a, n.data.index.target, pname, cand) orelse return null;
            if (t != .s or n.data.index.index.kind != .int_literal) return null;
            const k = std.fmt.parseInt(i64, n.data.index.index.data.int_literal.text, 10) catch return null;
            const len: i64 = @intCast(t.s.len);
            const at = if (k < 0) k + len else k;
            if (at < 0 or at >= len) return null;
            const i: usize = @intCast(at);
            return .{ .s = t.s[i .. i + 1] };
        },
        .call => {
            const c = n.data.call;
            if (c.callee.kind != .member or c.kwargs.len != 0) return null;
            const t = evalFilter(a, c.callee.data.member.target, pname, cand) orelse return null;
            if (t != .s) return null;
            const m = c.callee.data.member.name;
            const str = t.s;
            if (c.args.len == 0) {
                var cased = false;
                var upper = true;
                var lower = true;
                for (str) |ch| {
                    if (std.ascii.isUpper(ch)) {
                        cased = true;
                        lower = false;
                    } else if (std.ascii.isLower(ch)) {
                        cased = true;
                        upper = false;
                    }
                }
                if (std.mem.eql(u8, m, "isupper")) return .{ .b = cased and upper };
                if (std.mem.eql(u8, m, "islower")) return .{ .b = cased and lower };
                if (std.mem.eql(u8, m, "isidentifier")) return .{ .b = str.len > 0 and !std.ascii.isDigit(str[0]) };
                return null;
            }
            if (c.args.len != 1) return null;
            const arg = evalFilter(a, c.args[0], pname, cand) orelse return null;
            const starts = std.mem.eql(u8, m, "startswith");
            if (!starts and !std.mem.eql(u8, m, "endswith")) return null;
            const one = struct {
                fn f(x: []const u8, p: []const u8, st: bool) bool {
                    return if (st) std.mem.startsWith(u8, x, p) else std.mem.endsWith(u8, x, p);
                }
            }.f;
            return switch (arg) {
                .s => |p| .{ .b = one(str, p, starts) },
                .strs => |ps| .{ .b = for (ps) |p| {
                    if (one(str, p, starts)) break true;
                } else false },
                .b => null,
            };
        },
        else => return null,
    }
}

/// The text of a class named by a name or a dotted chain (`IntEnum`,
/// `enum.IntFlag`).
fn dottedText(a: std.mem.Allocator, n: *Node) ?[]const u8 {
    if (n.kind == .identifier) return n.data.identifier.name;
    if (n.kind != .member) return null;
    const t = dottedText(a, n.data.member.target) orelse return null;
    return std.fmt.allocPrint(a, "{s}.{s}", .{ t, n.data.member.name }) catch null;
}

fn flattenTrueIfs(a: std.mem.Allocator, body: []*Node, out: *std.ArrayList(*Node)) !void {
    for (body) |st| {
        if (st.kind == .if_stmt and st.data.if_stmt.else_body == null and st.data.if_stmt.cond.kind == .bool_literal and
            st.data.if_stmt.cond.data.bool_literal.value)
        {
            try flattenTrueIfs(a, st.data.if_stmt.then_body, out);
            continue;
        }
        try out.append(a, st);
    }
}

/// The statements of module code, those in its blocks (`if`, `try`) too.
fn moduleLevelStmts(a: std.mem.Allocator, body: []*Node, out: *std.ArrayList(*Node)) !void {
    for (body) |st| {
        try out.append(a, st);
        switch (st.kind) {
            .if_stmt => {
                try moduleLevelStmts(a, st.data.if_stmt.then_body, out);
                if (st.data.if_stmt.else_body) |eb| try moduleLevelStmts(a, eb, out);
            },
            .try_stmt => {
                const t = st.data.try_stmt;
                try moduleLevelStmts(a, t.body, out);
                for (t.handlers) |h| try moduleLevelStmts(a, h.body, out);
                if (t.orelse_body) |ob| try moduleLevelStmts(a, ob, out);
                if (t.finally_body) |fb| try moduleLevelStmts(a, fb, out);
            },
            else => {},
        }
    }
}

/// "os.path" -> "os_path", for the flat symbol prefix of a builtin module.
fn flatDots(a: std.mem.Allocator, dotted: []const u8) ![]const u8 {
    var buf = std.ArrayList(u8).empty;
    for (dotted) |ch| try buf.append(a, if (ch == '.') '_' else ch);
    return buf.toOwnedSlice(a);
}

fn dirOf(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| return path[0..i];
    return "";
}

fn flatten(a: std.mem.Allocator, dotted: []const u8) ![]const u8 {
    var buf = std.ArrayList(u8).empty;
    for (dotted) |c| try buf.append(a, if (c == '.') '_' else c);
    try buf.appendSlice(a, "__");
    var pre = std.ArrayList(u8).empty;
    try pre.appendSlice(a, "zy_");
    try pre.appendSlice(a, buf.items);
    return pre.toOwnedSlice(a);
}

/// The module's `__all__`, from its module-level code (and its blocks):
/// `__all__ = [...]` / `(...)`, `+= [...]`, `.extend([...])`,
/// `.append("x")`, `.remove("x")`, with string literals. Anything else
/// that makes it (`__all__.extend(tok_name.values())`) marks it dynamic.
fn moduleAll(a: std.mem.Allocator, body: []*Node, mod: *Module) std.mem.Allocator.Error!void {
    for (body) |st| {
        switch (st.kind) {
            .assign => {
                const asg = st.data.assign;
                if (asg.target_node != null or !std.mem.eql(u8, asg.target, "__all__")) continue;
                mod.all = .empty;
                try allAdd(a, asg.value, mod);
            },
            .aug_assign => {
                const asg = st.data.aug_assign;
                if (asg.target_node != null or !std.mem.eql(u8, asg.target, "__all__")) continue;
                if (mod.all == null) mod.all = .empty;
                try allAdd(a, asg.value, mod);
            },
            .expr_stmt => {
                const e = st.data.expr_stmt.expr;
                if (e.kind != .call or e.data.call.callee.kind != .member) continue;
                const cm = e.data.call.callee.data.member;
                if (cm.target.kind != .identifier or !std.mem.eql(u8, cm.target.data.identifier.name, "__all__")) continue;
                if (mod.all == null) mod.all = .empty;
                const args = e.data.call.args;
                if (std.mem.eql(u8, cm.name, "extend") and args.len == 1) {
                    try allAdd(a, args[0], mod);
                } else if (std.mem.eql(u8, cm.name, "append") and args.len == 1 and args[0].kind == .string_literal) {
                    try mod.all.?.append(a, args[0].data.string_literal.value);
                } else if (std.mem.eql(u8, cm.name, "remove") and args.len == 1 and args[0].kind == .string_literal) {
                    const items = mod.all.?.items;
                    for (items, 0..) |n, i| if (std.mem.eql(u8, n, args[0].data.string_literal.value)) {
                        _ = mod.all.?.orderedRemove(i);
                        break;
                    };
                } else mod.all_dynamic = true;
            },
            .if_stmt => {
                try moduleAll(a, st.data.if_stmt.then_body, mod);
                if (st.data.if_stmt.else_body) |eb| try moduleAll(a, eb, mod);
            },
            .try_stmt => {
                const t = st.data.try_stmt;
                try moduleAll(a, t.body, mod);
                for (t.handlers) |h| try moduleAll(a, h.body, mod);
                if (t.handlers.len == 0) if (t.except_body) |eb| try moduleAll(a, eb, mod);
                if (t.orelse_body) |ob| try moduleAll(a, ob, mod);
                if (t.finally_body) |fb| try moduleAll(a, fb, mod);
            },
            .with_stmt => try moduleAll(a, st.data.with_stmt.body, mod),
            else => {},
        }
    }
}

/// The string literals of a value added to `__all__` (a list, a tuple, or
/// their sum); anything else marks `__all__` dynamic.
fn allAdd(a: std.mem.Allocator, v: *Node, mod: *Module) std.mem.Allocator.Error!void {
    switch (v.kind) {
        .list, .tuple => {
            const elems = if (v.kind == .list) v.data.list.elements else v.data.tuple.elements;
            for (elems) |e| {
                if (e.kind == .string_literal) try mod.all.?.append(a, e.data.string_literal.value) else mod.all_dynamic = true;
            }
        },
        .binary_op => {
            if (v.data.binary_op.op != .add) {
                mod.all_dynamic = true;
                return;
            }
            try allAdd(a, v.data.binary_op.left, mod);
            try allAdd(a, v.data.binary_op.right, mod);
        },
        else => mod.all_dynamic = true,
    }
}

/// Public top-level names of a module body (functions, classes, variables).
/// A leading underscore marks a private name, which `import *` skips; it is
/// still exported for explicit `from m import _x`.
fn collectTopLevel(a: std.mem.Allocator, body: []*Node, prefix: []const u8, out: *std.StringHashMap([]const u8)) std.mem.Allocator.Error!void {
    for (body) |st| {
        const name: ?[]const u8 = switch (st.kind) {
            .function_def => st.data.function_def.name,
            .class_def => st.data.class_def.name,
            .assign => if (st.data.assign.target_node == null and st.data.assign.target.len > 0) st.data.assign.target else null,
            .for_stmt => st.data.for_stmt.var_name,
            else => null,
        };
        if (name) |n| try out.put(n, try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, n }));
        // The other ways to bind a name: `a = b = v`, unpacking, `with ... as`.
        if (st.kind == .assign) for (st.data.assign.extra_targets) |t| if (t.kind == .identifier) {
            const n = t.data.identifier.name;
            if (!out.contains(n)) try out.put(n, try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, n }));
        };
        if (st.kind == .tuple_unpack) for (st.data.tuple_unpack.targets) |n| {
            if (n.len > 0 and !out.contains(n)) try out.put(n, try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, n }));
        };
        if (st.kind == .with_stmt) for (st.data.with_stmt.items) |item| if (item.var_name) |n| {
            if (!out.contains(n)) try out.put(n, try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, n }));
        };
        // `def init(): global _table; _table = ...`: a name of the module
        // that only a function creates.
        if (st.kind == .function_def and collect_fn_globals) try collectGlobals(a, st.data.function_def.body, prefix, out);
        // A name first assigned inside a block of module code (`if`,
        // `try`/`except`/`else`, a loop, `with`) is a module name too.
        switch (st.kind) {
            .if_stmt => {
                try collectNestedTop(a, st.data.if_stmt.then_body, prefix, out);
                if (st.data.if_stmt.else_body) |eb| try collectNestedTop(a, eb, prefix, out);
            },
            .try_stmt => {
                const t = st.data.try_stmt;
                // `try: from m import x / except ImportError: x = None`: the
                // name is the import's (the linker settles which branch).
                var imports = false;
                for (t.body) |b| if (b.kind == .import_stmt) {
                    imports = true;
                };
                try collectNestedTop(a, t.body, prefix, out);
                if (!imports) for (t.handlers) |h| try collectNestedTop(a, h.body, prefix, out);
                if (!imports) if (t.except_body) |eb| try collectNestedTop(a, eb, prefix, out);
                if (t.orelse_body) |ob| try collectNestedTop(a, ob, prefix, out);
                if (t.finally_body) |fb| try collectNestedTop(a, fb, prefix, out);
            },
            .while_stmt => try collectNestedTop(a, st.data.while_stmt.body, prefix, out),
            .for_stmt => try collectNestedTop(a, st.data.for_stmt.body, prefix, out),
            .with_stmt => try collectNestedTop(a, st.data.with_stmt.body, prefix, out),
            else => {},
        }
    }
}

/// `dir()` in the module's code: the names the module has bound by then
/// (its imports, definitions and variables, and its own `__name__`...),
/// sorted, as Python lists them.
fn moduleDirs(a: std.mem.Allocator, body: []*Node, sites: []const ImportSite) !void {
    var names = std.StringHashMap(void).init(a);
    for ([_][]const u8{ "__builtins__", "__cached__", "__doc__", "__file__", "__loader__", "__name__", "__package__", "__spec__" }) |n| try names.put(n, {});
    const R = struct {
        a: std.mem.Allocator,
        names: *std.StringHashMap(void),
        fn visit(r: @This(), n: *Node) void {
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                else => {},
            }
            ast.forEachChild(n, r, visit);
            if (n.kind != .call or n.data.call.args.len != 0 or n.data.call.kwargs.len != 0) return;
            const c = n.data.call.callee;
            if (c.kind != .identifier or !std.mem.eql(u8, c.data.identifier.name, "dir")) return;
            var list = std.ArrayList([]const u8).empty;
            var it = r.names.keyIterator();
            while (it.next()) |k| list.append(r.a, k.*) catch return;
            std.mem.sort([]const u8, list.items, {}, struct {
                fn lt(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.order(u8, x, y) == .lt;
                }
            }.lt);
            const elems = r.a.alloc(*Node, list.items.len) catch return;
            for (list.items, 0..) |nm, i| {
                const lit = r.a.create(Node) catch return;
                lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = nm } } };
                elems[i] = lit;
            }
            n.* = .{ .kind = .list, .line = n.line, .col = n.col, .file = n.file, .data = .{ .list = .{ .elements = elems } } };
        }
    };
    const Has = struct {
        target: *Node,
        found: *bool,
        fn visit(h: @This(), n: *Node) void {
            if (n == h.target) h.found.* = true;
            if (!h.found.*) ast.forEachChild(n, h, visit);
        }
    };
    for (body) |st| {
        R.visit(.{ .a = a, .names = &names }, st);
        var counts = std.StringHashMap(usize).init(a);
        var one = [_]*Node{st};
        try countBindings(&one, &counts);
        var it = counts.keyIterator();
        // (Not `countBindings`' own `"\x00def:<name>"` counts.)
        while (it.next()) |k| if (!std.mem.startsWith(u8, k.*, "\x00")) try names.put(k.*, {});
        for (sites) |site| {
            var found = false;
            Has.visit(.{ .target = site.node, .found = &found }, st);
            if (found) for (site.pairs) |pr| try names.put(pr[0], {});
        }
    }
}

/// How many times the module's code binds each name (in its blocks too).
/// (`"\x00def:<name>"`: how many of those are `def`s and `class`es.)
fn countBindings(b: []*Node, out: *std.StringHashMap(usize)) std.mem.Allocator.Error!void {
    for (b) |st| switch (st.kind) {
        .function_def => {
            try bumpBinding(out, st.data.function_def.name);
            try bumpBinding(out, try std.fmt.allocPrint(out.allocator, "\x00def:{s}", .{st.data.function_def.name}));
        },
        .class_def => {
            try bumpBinding(out, st.data.class_def.name);
            try bumpBinding(out, try std.fmt.allocPrint(out.allocator, "\x00def:{s}", .{st.data.class_def.name}));
        },
        .assign => {
            if (st.data.assign.target_node == null) try bumpBinding(out, st.data.assign.target);
            for (st.data.assign.extra_targets) |t| if (t.kind == .identifier) try bumpBinding(out, t.data.identifier.name);
        },
        .tuple_unpack => for (st.data.tuple_unpack.targets) |t| try bumpBinding(out, t),
        // `del f`: the name is unbound, another change to what it holds (a
        // `def` it deletes is the assignment it is, `rebindDef`).
        .del_stmt => {
            const t = st.data.del_stmt.target;
            if (t.kind == .identifier) try bumpBinding(out, t.data.identifier.name);
            if (t.kind == .tuple) for (t.data.tuple.elements) |e| if (e.kind == .identifier) try bumpBinding(out, e.data.identifier.name);
        },
        .if_stmt => {
            try countBindings(st.data.if_stmt.then_body, out);
            if (st.data.if_stmt.else_body) |eb| try countBindings(eb, out);
        },
        .while_stmt => try countBindings(st.data.while_stmt.body, out),
        .for_stmt => {
            // (Its variables bind the names too: `for f in fs:`.)
            var it = std.mem.splitScalar(u8, st.data.for_stmt.var_name, ',');
            while (it.next()) |v| {
                const n = std.mem.trim(u8, v, " ");
                if (n.len > 0 and n[0] != '*') try bumpBinding(out, n);
            }
            try countBindings(st.data.for_stmt.body, out);
        },
        .with_stmt => try countBindings(st.data.with_stmt.body, out),
        .try_stmt => {
            const t = st.data.try_stmt;
            try countBindings(t.body, out);
            // (`except E as g` binds `g`, and unbinds it after.)
            for (t.handlers) |h| {
                if (h.name) |n| try bumpBinding(out, n);
                try countBindings(h.body, out);
            }
            if (t.except_body) |eb| try countBindings(eb, out);
            if (t.orelse_body) |ob| try countBindings(ob, out);
            if (t.finally_body) |fb| try countBindings(fb, out);
        },
        else => {},
    };
}
fn bumpBinding(out: *std.StringHashMap(usize), n: []const u8) !void {
    const g = try out.getOrPut(n);
    g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 1 else 1;
}

/// `collectTopLevel` for a nested block: names already known keep theirs.
/// Whether `collectTopLevel` counts the names functions declare `global`.
var collect_fn_globals: bool = true;

fn collectNestedTop(a: std.mem.Allocator, body: []*Node, prefix: []const u8, out: *std.StringHashMap([]const u8)) std.mem.Allocator.Error!void {
    var tmp = std.StringHashMap([]const u8).init(a);
    try collectTopLevel(a, body, prefix, &tmp);
    var it = tmp.iterator();
    while (it.next()) |e| if (!out.contains(e.key_ptr.*)) try out.put(e.key_ptr.*, e.value_ptr.*);
}

fn collectGlobals(a: std.mem.Allocator, body: []*Node, prefix: []const u8, out: *std.StringHashMap([]const u8)) std.mem.Allocator.Error!void {
    for (body) |st| switch (st.kind) {
        .global_stmt => for (st.data.global_stmt.names) |n| {
            if (!out.contains(n)) try out.put(n, try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, n }));
        },
        .if_stmt => {
            try collectGlobals(a, st.data.if_stmt.then_body, prefix, out);
            if (st.data.if_stmt.else_body) |eb| try collectGlobals(a, eb, prefix, out);
        },
        .try_stmt => try collectGlobals(a, st.data.try_stmt.body, prefix, out),
        else => {},
    };
}

/// A compartment's code (`zy build a.py b.py`) as `__zy_arranque()`, the
/// function its thread runs: `global` for its variables, then its code.
fn compartmentEntry(a: std.mem.Allocator, vars: []const []const u8, name: []const u8, run: []*Node) LinkError!*Node {
    const line: usize = if (run.len > 0) run[0].line else 1;
    var stmts = std.ArrayList(*Node).empty;
    if (vars.len > 0) {
        const g = try a.create(Node);
        g.* = .{ .kind = .global_stmt, .line = line, .col = 1, .data = .{ .global_stmt = .{ .names = try a.dupe([]const u8, vars) } } };
        try stmts.append(a, g);
    }
    try stmts.appendSlice(a, run);
    if (stmts.items.len == 0) {
        const p = try a.create(Node);
        p.* = .{ .kind = .pass_stmt, .line = line, .col = 1, .data = .{ .pass_stmt = {} } };
        try stmts.append(a, p);
    }
    const f = try a.create(Node);
    f.* = .{ .kind = .function_def, .line = line, .col = 1, .data = .{ .function_def = .{
        .name = name,
        .params = &.{},
        .body = try stmts.toOwnedSlice(a),
    } } };
    return f;
}

fn mkIdentAt(a: std.mem.Allocator, line: usize, file: u16, name: []const u8) !*Node {
    const n = try a.create(Node);
    n.* = .{ .kind = .identifier, .line = line, .col = 1, .file = file, .data = .{ .identifier = .{ .name = name } } };
    return n;
}

/// A statement holding only a text the code generator reads (like
/// `classMarker`): `"\x00module:<prefix>:<package>"` and
/// `"\x00endmodule:<prefix>"` around a module's code, and
/// `"\x00import:<prefix>"` where an import runs the module.
fn marker(a: std.mem.Allocator, line: usize, file: u16, text: []const u8) !*Node {
    const lit = try a.create(Node);
    lit.* = .{ .kind = .string_literal, .line = line, .col = 1, .file = file, .data = .{ .string_literal = .{ .value = text } } };
    const st = try a.create(Node);
    st.* = .{ .kind = .expr_stmt, .line = line, .col = 1, .file = file, .data = .{ .expr_stmt = .{ .expr = lit } } };
    return st;
}

/// `mod.name` read in a module linked while `mod` was still loading (an
/// import cycle, `codecs` -> `encodings` -> `codecs`): its names are not all
/// known yet (those it imports come later), and CPython reads the attribute
/// when the code runs, with the module complete. The identifier written in
/// its place, resolved once every module is linked.
const DeferredAttr = struct { node: *Node, prefix: []const u8, name: []const u8 };
var deferred_attrs: std.ArrayListUnmanaged(DeferredAttr) = .empty;

fn resolveDeferredAttrs(a: std.mem.Allocator) LinkError!void {
    var b = Bindings.init(a);
    var c = Ctx{ .a = a, .b = &b, .module_name = "" };
    for (deferred_attrs.items) |d| {
        const at = (try c.moduleAttr(d.prefix, d.name)) orelse {
            try c.attrError(d.node, d.prefix, d.name, false);
            continue;
        };
        switch (at) {
            .flat, .unknown => |f| d.node.data.identifier.name = f,
            .module => |p| {
                try mod_values.put(std.heap.page_allocator, p, {});
                d.node.data.identifier.name = try std.fmt.allocPrint(a, "{s}zy_modobj", .{p});
            },
        }
    }
}

/// Rewrite every reference in `body` according to `b`, respecting shadowing,
/// and replace `__name__` with this module's name.
/// A module's `__name__`: its dotted name; a native module's complement
/// written in Python (`stdlib/_ext/<m>.py`, `_ext.<m>`) is that module's,
/// whose names it gives (`collections.namedtuple`).
fn pyModuleName(dotted: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, dotted, "_ext.")) dotted["_ext.".len..] else dotted;
}

fn renameBody(a: std.mem.Allocator, body: []*Node, b: *Bindings, module_name: []const u8) LinkError!void {
    // The module's docstring (`__doc__`): its first statement, if a string.
    const doc: ?[]const u8 = if (body.len > 0 and body[0].kind == .expr_stmt and body[0].data.expr_stmt.expr.kind == .string_literal)
        body[0].data.expr_stmt.expr.data.string_literal.value
    else
        null;
    var ctx = Ctx{ .a = a, .b = b, .module_name = module_name, .module_doc = doc };
    var bound = std.StringHashMap(void).init(a);
    // What the module's code has bound so far: `TimeoutError = TimeoutError`
    // as the first binding of a built-in's name reads the built-in (the
    // global is not there yet), as Python looks names up when it runs.
    var seen = std.StringHashMap(void).init(a);
    for (body) |st| {
        if (st.kind == .assign and st.data.assign.target_node == null) {
            const t = st.data.assign.target;
            const builtin = @import("../pybuiltins.zig").find(t) != null or @import("../excnames.zig").macroOf(t) != null;
            if (builtin and !seen.contains(t)) ctx.builtin_read = t;
        }
        try ctx.stmt(st, &bound);
        ctx.builtin_read = null;
        try collectBound(a, @as([*]*Node, @ptrCast(@constCast(&st)))[0..1], &seen);
    }
}

/// Los nombres que un módulo importa y que se leen como atributos suyos
/// (`rp.f` con `from ._impl import f` en `rp`): nombre plano → el real.
var reexports: std.StringHashMapUnmanaged([]const u8) = .empty;
/// The dotted name of each module of the program, by flat prefix
/// (`pkg.__name__`).
pub var mod_dotted: std.StringHashMapUnmanaged([]const u8) = .empty;
/// The source file of each module of the program, by flat prefix
/// (`mod.__file__`, `repr(mod)`).
var mod_paths: std.StringHashMapUnmanaged([]const u8) = .empty;
/// Python modules used as values (`return email.base64mime`, `m = keyword`):
/// their flat prefixes. Each becomes an object whose methods are the module's
/// functions (`moduleObjects`).
pub var mod_values: std.StringArrayHashMapUnmanaged(void) = .empty;
/// `ZY_DEBUG_LINK`: print the order of the module-level statements.
pub var debug_link = false;
/// `ZYTHON_PYEXT_PATH` (set by the CLI): more directories of CPython
/// extensions (`findSystemExtension`).
pub var pyext_path: ?[]const u8 = null;
/// Todos los nombres planos que exportan los módulos enlazados.
var all_flat: std.StringHashMapUnmanaged(void) = .empty;
/// The names each function's own imports bind (`def f(): from m import x`),
/// by its node: names of that function, not of its module.
var local_imports: std.AutoHashMapUnmanaged(*Node, std.ArrayListUnmanaged([2][]const u8)) = .empty;
/// Each Python module of the program, by flat prefix, once its names are
/// all known (until then, while a cycle of imports is linked, it is not
/// here).
var mod_exports: std.StringHashMapUnmanaged(*Module) = .empty;

/// A native module's attributes that are Python modules of its package,
/// bound when it is imported (CPython's package imports them itself).
const native_package_modules = [_][2][]const u8{
    .{ "collections", "abc" },
};

/// Modules that are another module under a second name, as in CPython
/// (`os.path` is `posixpath`).
const module_aliases = [_][2][]const u8{
    .{ "os.path", "posixpath" },
    // (Until `_collections_abc` compiles: it reflects on the interpreter's
    // own types, `type((lambda: (yield))())`.)
    .{ "_collections_abc", "collections.abc" },
};

/// `int`, `str`, `float`, `bytes`: types whose class methods the linker
/// spells as names of the runtime (`float.fromhex`).
fn isBuiltinTypeChain(n: []const u8) bool {
    for ([_][]const u8{ "int", "str", "float", "bytes" }) |t| if (std.mem.eql(u8, t, n)) return true;
    return false;
}

fn moduleAlias(name: []const u8) ?[]const u8 {
    for (module_aliases) |ma| if (std.mem.eql(u8, ma[0], name)) return ma[1];
    return null;
}

fn isPyBuiltinName(n: []const u8) bool {
    if (pybuiltins.has(n)) return true;
    for (@import("../excnames.zig").builtin_exc) |b| if (std.mem.eql(u8, b.name, n)) return true;
    return false;
}

/// What `mod.name` is (`Ctx.moduleAttr`).
const ModAttr = union(enum) {
    /// A name of the linked program: its flat symbol.
    flat: []const u8,
    /// A submodule: its flat prefix.
    module: []const u8,
    /// A module whose names are known only when it runs (a C extension, a
    /// module still being linked in a cycle of imports), or a method of a
    /// built-in type (`str.join`): its flat name, as written.
    unknown: []const u8,
};

const Ctx = struct {
    a: std.mem.Allocator,
    b: *Bindings,
    /// Linking a statement of a class body: the scope around the class. A
    /// comprehension or a lambda there sees that one, not the class's
    /// names (only a comprehension's first iterable runs in the class).
    class_outer: ?*std.StringHashMap(void) = null,
    /// A built-in's name the statement being linked binds for the first
    /// time: its value reads the built-in (`renameBody`).
    builtin_read: ?[]const u8 = null,
    module_name: []const u8,
    module_doc: ?[]const u8 = null,
    /// Linking the target of an assignment: `mod.x = v` may create `x`.
    storing: bool = false,
    /// The last `mod.attr` that became the AttributeError it raises.
    missing: ?*Node = null,

    /// `unittest.TestCase` (una base de clase con puntos): el nombre del
    /// miembro en el programa enlazado.
    fn renameDotted(c: *Ctx, name: []const u8) LinkError!?[]const u8 {
        const k = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
        const prefix = c.b.chains.get(name[0..k]) orelse return null;
        const flat = try std.fmt.allocPrint(c.a, "{s}{s}", .{ prefix, name[k + 1 ..] });
        return reexports.get(flat) orelse flat;
    }

    fn rename(c: *Ctx, name: []const u8, bound: *std.StringHashMap(void)) ?[]const u8 {
        if (bound.contains(name)) return null;
        if (c.builtin_read) |b| if (std.mem.eql(u8, b, name)) return null;
        return c.b.names.get(name);
    }

    /// Reescribe los nombres de clase dentro de una anotación de tipo. La
    /// anotación es texto, no nodos, así que se parte por lo que no puede
    /// formar parte de un identificador y se renombra pieza a pieza.
    fn renameInAnnotation(c: *Ctx, text: []const u8, bound: *std.StringHashMap(void)) LinkError![]const u8 {
        var out = std.ArrayList(u8).empty;
        var i: usize = 0;
        while (i < text.len) {
            const ch = text[i];
            if (!(std.ascii.isAlphabetic(ch) or ch == '_')) {
                try out.append(c.a, ch);
                i += 1;
                continue;
            }
            var j = i;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_')) j += 1;
            const word = text[i..j];
            if (c.rename(word, bound)) |flat| {
                try out.appendSlice(c.a, flat);
            } else {
                try out.appendSlice(c.a, word);
            }
            i = j;
        }
        return out.toOwnedSlice(c.a);
    }

    /// Un patrón de `case`: la clase de `C(...)` y los nombres con punto son
    /// referencias (se renombran como cualquier otra); un nombre suelto es
    /// una captura, que ata como una asignación.
    fn pattern(c: *Ctx, p: *Node, bound: *std.StringHashMap(void)) LinkError!void {
        switch (p.kind) {
            .identifier => {
                const nm = p.data.identifier.name;
                if (std.mem.eql(u8, nm, "_")) return;
                if (c.rename(nm, bound)) |flat| p.data.identifier.name = flat;
            },
            .star_expr => try c.pattern(p.data.star_expr.value, bound),
            .walrus_expr => {
                try c.pattern(p.data.walrus_expr.value, bound);
                if (c.rename(p.data.walrus_expr.name, bound)) |flat| p.data.walrus_expr.name = flat;
            },
            .call => {
                try c.expr(p.data.call.callee, bound);
                for (p.data.call.args) |x| try c.pattern(x, bound);
                for (p.data.call.kwargs) |k| try c.pattern(k.value, bound);
            },
            .list => for (p.data.list.elements) |x| try c.pattern(x, bound),
            .tuple => for (p.data.tuple.elements) |x| try c.pattern(x, bound),
            .dict => for (p.data.dict.entries) |e| {
                if (e.key.kind == .star_expr) try c.pattern(e.key, bound) else try c.expr(e.key, bound);
                try c.pattern(e.value, bound);
            },
            .binary_op => {
                try c.pattern(p.data.binary_op.left, bound);
                try c.pattern(p.data.binary_op.right, bound);
            },
            else => try c.expr(p, bound),
        }
    }

    fn stmt(c: *Ctx, st: *Node, bound: *std.StringHashMap(void)) LinkError!void {
        switch (st.kind) {
            .function_def => {
                const f = st.data.function_def;
                // Un `def` anidado con el nombre de un global del módulo es una
                // local de la función que lo contiene: no se renombra (sus usos
                // tampoco, porque el nombre está atado en ese ámbito).
                if (c.rename(f.name, bound)) |flat| st.data.function_def.name = flat;
                for (f.decorators) |d| try c.expr(d, bound);
                // Las anotaciones nombran clases del módulo (`o: Vec3`,
                // `-> Vec3`): se evalúan en el ámbito que rodea a la función.
                for (st.data.function_def.params) |*p| {
                    if (p.type_annot) |an| p.type_annot = try c.renameInAnnotation(an, bound);
                }
                if (f.return_annot) |an| st.data.function_def.return_annot = try c.renameInAnnotation(an, bound);
                var inner = try c.scopeOf(f.body, bound);
                for (f.params) |p| try inner.put(p.name, {});
                for (f.params) |p| if (p.default) |d| try c.expr(d, bound);
                // What the function imports names, in it (and the functions
                // nested in it), what it imports.
                const saved_names = c.b.names;
                defer c.b.names = saved_names;
                if (local_imports.get(st)) |pairs| {
                    var names = try saved_names.clone();
                    for (pairs.items) |pr| try names.put(pr[0], pr[1]);
                    c.b.names = names;
                }
                for (f.body) |s| try c.stmt(s, &inner);
            },
            .class_def => {
                const cd = st.data.class_def;
                st.data.class_def.py_module = c.module_name;
                // (`__module__ = "operator"` in its body: the module it
                // says, as CPython's `type.__new__` keeps it.)
                for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and
                    std.mem.eql(u8, ca.data.assign.target, "__module__") and ca.data.assign.value.kind == .string_literal)
                {
                    st.data.class_def.py_module = ca.data.assign.value.data.string_literal.value;
                };
                if (c.rename(cd.name, bound)) |flat| st.data.class_def.name = flat;
                // Los decoradores de la clase son expresiones del módulo
                // (`@register`, `@enum.unique`).
                for (cd.decorators) |d| try c.expr(d, bound);
                if (cd.base) |bn| {
                    if (c.rename(bn, bound)) |flat| {
                        st.data.class_def.base = flat;
                    } else if (try c.renameDotted(bn)) |flat| {
                        // `class Node(xml.dom.Node)`: the base of another module.
                        st.data.class_def.base = flat;
                    }
                }
                // Base classes are names in the module scope too.
                if (cd.bases.len > 0) {
                    const nb = try c.a.alloc([]const u8, cd.bases.len);
                    for (cd.bases, 0..) |bn2, bi| nb[bi] = c.rename(bn2, bound) orelse (try c.renameDotted(bn2)) orelse bn2;
                    st.data.class_def.bases = nb;
                }
                // So are `metaclass=M` and the other keywords (`boundary=STRICT`).
                if (cd.metaclass) |mn| st.data.class_def.metaclass = c.rename(mn, bound) orelse (try c.renameDotted(mn)) orelse mn;
                for (cd.class_kwargs) |kw| try c.expr(kw.value, bound);
                // `x = 1` en el cuerpo de la clase es un nombre de la clase, no
                // del módulo: no se renombra aunque el módulo tenga otra `x`.
                // And inside the class body, its methods and attributes hide
                // the module's names (`property(getx, setx)` with a module
                // function `setx`), each from its `def` on: the body runs in
                // order, before it the name is the module's (`_select =
                // select.select` then `def select`).
                var cbound = try c.scopeOf(&.{}, bound);
                for (cd.class_attrs) |ca| {
                    for (cd.methods) |m| if (m.kind == .function_def and (m.file != ca.file or m.line <= ca.line))
                        try cbound.put(m.data.function_def.name, {});
                    const saved_outer = c.class_outer;
                    c.class_outer = bound;
                    defer c.class_outer = saved_outer;
                    if (ca.kind == .assign and ca.data.assign.target_node == null) {
                        const target = ca.data.assign.target;
                        try c.stmt(ca, &cbound);
                        ca.data.assign.target = target;
                        try cbound.put(target, {});
                    } else try c.stmt(ca, &cbound);
                }
                // Cada método recuerda la clase que lo define, y `super()` lo
                // usa para saber por dónde seguir el MRO. Si la clase se
                // renombra y el método sigue apuntando al nombre viejo, la
                // búsqueda no encuentra nada y `super()` deja de compilar.
                for (cd.methods) |m| {
                    if (m.kind == .function_def and m.data.function_def.class_name != null) {
                        m.data.function_def.class_name = st.data.class_def.name;
                    }
                    // El nombre de un método es de la clase, no del módulo: un
                    // `def add(self, ...)` no se renombra aunque el módulo tenga
                    // una función `add` (entonces `obj.add()` no lo encontraba).
                    const own_name = if (m.kind == .function_def) m.data.function_def.name else "";
                    try c.stmt(m, bound);
                    if (m.kind == .function_def) m.data.function_def.name = own_name;
                }
            },
            .assign => {
                const asg = st.data.assign;
                // `__name__ = 'decimal'` (`_pydecimal`): the module's name
                // from here on (what its classes' `__module__` say).
                if (asg.target_node == null and std.mem.eql(u8, asg.target, "__name__") and asg.value.kind == .string_literal)
                    c.module_name = asg.value.data.string_literal.value;
                try c.expr(asg.value, bound);
                // (Only the value reads the built-in: `renameBody`.)
                c.builtin_read = null;
                if (asg.target_node) |tn| {
                    c.storing = true;
                    try c.expr(tn, bound);
                    c.storing = false;
                    // `mod.x = v` linked as the variable of a Python module:
                    // an assignment to that name. (A native one, `sys.stdout`,
                    // stays a store the generator handles.)
                    if (tn.kind == .identifier and !std.mem.startsWith(u8, tn.data.identifier.name, "__zy_")) {
                        st.data.assign.target = tn.data.identifier.name;
                        st.data.assign.target_node = null;
                    }
                } else if (c.rename(asg.target, bound)) |flat| {
                    st.data.assign.target = flat;
                }
                for (asg.extra_targets) |t| try c.expr(t, bound);
                // Una anotación puede nombrar una clase del módulo
                // (`list[Snapshot]`), y la clase se renombra al aplanar: si la
                // anotación no se renombra con ella, apunta a un nombre que ya
                // no existe.
                if (asg.type_annot) |an| {
                    st.data.assign.type_annot = try c.renameInAnnotation(an, bound);
                }
            },
            .aug_assign => {
                const au = st.data.aug_assign;
                try c.expr(au.value, bound);
                if (au.target_node) |tn| {
                    c.storing = true;
                    try c.expr(tn, bound);
                    c.storing = false;
                    if (tn.kind == .identifier and !std.mem.startsWith(u8, tn.data.identifier.name, "__zy_")) {
                        st.data.aug_assign.target = tn.data.identifier.name;
                        st.data.aug_assign.target_node = null;
                    }
                } else if (c.rename(au.target, bound)) |flat| {
                    st.data.aug_assign.target = flat;
                }
            },
            .expr_stmt => try c.expr(st.data.expr_stmt.expr, bound),
            .return_stmt => if (st.data.return_stmt.value) |v| try c.expr(v, bound),
            .if_stmt => {
                try c.cond(st.data.if_stmt.cond, bound);
                for (st.data.if_stmt.then_body) |s| try c.stmt(s, bound);
                if (st.data.if_stmt.else_body) |eb| for (eb) |s| try c.stmt(s, bound);
            },
            .while_stmt => {
                try c.cond(st.data.while_stmt.cond, bound);
                for (st.data.while_stmt.body) |s| try c.stmt(s, bound);
                if (st.data.while_stmt.orelse_body) |ob| for (ob) |s| try c.stmt(s, bound);
            },
            .for_stmt => {
                try c.expr(st.data.for_stmt.iter, bound);
                // At module level the loop variable is a module name.
                if (c.rename(st.data.for_stmt.var_name, bound)) |flat| st.data.for_stmt.var_name = flat else try bound.put(st.data.for_stmt.var_name, {});
                for (st.data.for_stmt.body) |s| try c.stmt(s, bound);
                if (st.data.for_stmt.orelse_body) |ob| for (ob) |s| try c.stmt(s, bound);
            },
            .try_stmt => {
                const t = st.data.try_stmt;
                for (t.body) |s| try c.stmt(s, bound);
                for (t.handlers, 0..) |h, hi| {
                    // `except MyError` names a class, which may have been
                    // renamed.
                    if (h.types.len > 0) {
                        const nt = try c.a.alloc([]const u8, h.types.len);
                        for (h.types, 0..) |tn, ti| nt[ti] = c.rename(tn, bound) orelse dotted: {
                            // `except pkg.Error`: a class of a module of the
                            // program (a native module's names stay as they are).
                            const flat = (try c.renameDotted(tn)) orelse break :dotted tn;
                            break :dotted if (all_flat.contains(flat)) flat else tn;
                        };
                        st.data.try_stmt.handlers[hi].types = nt;
                    }
                    // `except ftperrors():`, `except errs[0]:`: an expression
                    // of the names around it, renamed as any other.
                    for (h.type_nodes) |tno| if (tno) |tn| if (tn.kind != .identifier and tn.kind != .member) try c.expr(tn, bound);
                    // (At module level the name is a module name, as a loop
                    // variable is: `except E as e` and then `e = ...`.)
                    if (h.name) |hn| {
                        if (c.rename(hn, bound)) |flat| st.data.try_stmt.handlers[hi].name = flat else try bound.put(hn, {});
                    }
                    for (h.body) |s| try c.stmt(s, bound);
                }
                if (t.except_body) |eb| for (eb) |s| try c.stmt(s, bound);
                if (t.orelse_body) |ob| for (ob) |s| try c.stmt(s, bound);
                if (t.finally_body) |fb| for (fb) |s| try c.stmt(s, bound);
            },
            .raise_stmt => {
                if (st.data.raise_stmt.value) |v| try c.expr(v, bound);
                if (st.data.raise_stmt.cause) |v| try c.expr(v, bound);
            },
            .assert_stmt => {
                try c.cond(st.data.assert_stmt.cond, bound);
                if (st.data.assert_stmt.msg) |m| try c.expr(m, bound);
            },
            .with_stmt => {
                for (st.data.with_stmt.items) |*item| {
                    try c.expr(item.expr, bound);
                    if (item.var_name) |vn| {
                        if (c.rename(vn, bound)) |flat| item.var_name = flat else try bound.put(vn, {});
                    }
                }
                for (st.data.with_stmt.body) |s| try c.stmt(s, bound);
            },
            .match_stmt => {
                try c.expr(st.data.match_stmt.subject, bound);
                for (st.data.match_stmt.cases) |*cs| {
                    try c.pattern(cs.pattern, bound);
                    if (cs.capture_name != null and cs.pattern.kind == .identifier) cs.capture_name = cs.pattern.data.identifier.name;
                    if (cs.guard) |g| try c.expr(g, bound);
                    for (cs.body) |s| try c.stmt(s, bound);
                }
            },
            .tuple_unpack => {
                try c.expr(st.data.tuple_unpack.value, bound);
                for (st.data.tuple_unpack.targets) |*t| {
                    if (c.rename(t.*, bound)) |flat| t.* = flat else try bound.put(t.*, {});
                }
                // A target that is not a name (`a, obj.x = ...`, `d[k]`):
                // what it reads (`obj`, `d`, `k`) is linked like any read.
                for (st.data.tuple_unpack.target_nodes) |tn| if (tn) |t| try c.expr(t, bound);
            },
            .del_stmt => {
                // `del contextvars` (a module, "don't contaminate the
                // namespace"): nothing to do in a linked program.
                const tg = st.data.del_stmt.target;
                if (tg.kind == .identifier and !bound.contains(tg.data.identifier.name) and c.b.chains.contains(tg.data.identifier.name) and
                    c.b.names.get(tg.data.identifier.name) == null)
                {
                    st.kind = .pass_stmt;
                    st.data = .{ .pass_stmt = {} };
                    return;
                }
                try c.expr(tg, bound);
            },
            .global_stmt => {
                // `global x` refers to the module-level name, so drop any local
                // shadowing for it in this scope. Y el nombre se renombra como
                // la variable de módulo (`x` -> `zy_x`): si no, el `global` no
                // casaba con nada y la asignación declaraba una local.
                for (st.data.global_stmt.names) |n| _ = bound.remove(n);
                const renamed = try c.a.alloc([]const u8, st.data.global_stmt.names.len);
                for (st.data.global_stmt.names, 0..) |n, i| renamed[i] = c.rename(n, bound) orelse n;
                st.data.global_stmt.names = renamed;
            },
            else => {},
        }
    }

    /// A new scope: names the body binds locally shadow module-level names.
    fn scopeOf(c: *Ctx, body: []*Node, outer: *std.StringHashMap(void)) LinkError!std.StringHashMap(void) {
        var inner = std.StringHashMap(void).init(c.a);
        var it = outer.keyIterator();
        while (it.next()) |k| try inner.put(k.*, {});
        try collectBound(c.a, body, &inner);
        return inner;
    }

    fn expr(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!void {
        switch (e.kind) {
            .identifier => {
                const n = e.data.identifier.name;
                if (std.mem.eql(u8, n, "__name__")) {
                    e.* = .{ .kind = .string_literal, .line = e.line, .col = e.col, .format_spec = e.format_spec, .format_spec_node = e.format_spec_node, .data = .{ .string_literal = .{ .value = c.module_name } } };
                    return;
                }
                // `__file__`: the path of the module's source file.
                if (std.mem.eql(u8, n, "__file__") and !bound.contains(n) and e.file < ast.files.items.len) {
                    e.* = .{ .kind = .string_literal, .line = e.line, .col = e.col, .file = e.file, .format_spec = e.format_spec, .format_spec_node = e.format_spec_node, .data = .{ .string_literal = .{ .value = ast.files.items[e.file] } } };
                    return;
                }
                if (c.rename(n, bound)) |flat| {
                    e.data.identifier.name = flat;
                    return;
                }
                // `__doc__`: the module's docstring, or None.
                if (std.mem.eql(u8, n, "__doc__") and !bound.contains(n)) {
                    e.* = if (c.module_doc) |d|
                        .{ .kind = .string_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .string_literal = .{ .value = d } } }
                    else
                        .{ .kind = .none_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .none_literal = {} } };
                    return;
                }
                // A module name used as a value (`m = keyword`).
                if (!bound.contains(n) and c.b.chains.contains(n)) _ = try c.rewriteModuleChain(e, bound);
            },
            .member => {
                // `mod.attr` / `pkg.sub.attr` on an imported module becomes the
                // flattened name.
                if (try c.rewriteModuleChain(e, bound)) return;
                try c.expr(e.data.member.target, bound);
            },
            .call => {
                // `hasattr(os, "getuid")` con un módulo: se sabe al enlazar.
                const ca = e.data.call;
                if (ca.callee.kind == .identifier and std.mem.eql(u8, ca.callee.data.identifier.name, "hasattr") and
                    ca.args.len == 2 and ca.args[1].kind == .string_literal)
                {
                    if (try c.modulePrefixOf(ca.args[0], bound)) |prefix| {
                        const at = try c.moduleAttr(prefix, ca.args[1].data.string_literal.value);
                        if (at == null or at.? != .unknown) {
                            e.* = .{ .kind = .bool_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .bool_literal = .{ .value = at != null } } };
                            return;
                        }
                    }
                }
                // `getattr(os, "O_DIRECTORY", 0)` with a module and a name
                // known when linking: the attribute, or the default.
                if (ca.callee.kind == .identifier and std.mem.eql(u8, ca.callee.data.identifier.name, "getattr") and
                    (ca.args.len == 2 or ca.args.len == 3) and ca.args[1].kind == .string_literal)
                {
                    if (try c.modulePrefixOf(ca.args[0], bound)) |prefix| {
                        const an = ca.args[1].data.string_literal.value;
                        // Present, or absent with no default: the attribute
                        // read (which raises AttributeError if absent).
                        const has = try c.moduleAttr(prefix, an) != null;
                        if (has or ca.args.len == 2) {
                            const mem = ca.args[0];
                            e.* = .{ .kind = .member, .line = e.line, .col = e.col, .file = e.file, .data = .{ .member = .{ .target = mem, .name = an } } };
                            return c.expr(e, bound);
                        }
                        if (ca.args.len == 3) {
                            e.* = ca.args[2].*;
                            return c.expr(e, bound);
                        }
                    }
                }
                try c.expr(e.data.call.callee, bound);
                // `math.nope(x)`: the lookup raises before the arguments run.
                // (A module's attribute the program may have stored there,
                // `__zy_attr_missing`, is called when it is there.)
                if (c.missing == e.data.call.callee) {
                    const cal = e.data.call.callee;
                    const stored = cal.kind == .call and cal.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, cal.data.call.callee.data.identifier.name, "__zy_sys___zy_attr_missing");
                    if (!stored) {
                        e.* = e.data.call.callee.*;
                        c.missing = e;
                        return;
                    }
                    c.missing = null;
                }
                for (e.data.call.args) |x| try c.expr(x, bound);
                for (e.data.call.kwargs) |kw| try c.expr(kw.value, bound);
                if (e.data.call.star_args) |x| try c.expr(x, bound);
                if (e.data.call.star_kwargs) |x| try c.expr(x, bound);
            },
            .binary_op => {
                // `os.path is posixpath`: two module references, compared
                // when linking.
                const bo = e.data.binary_op;
                if (bo.op == .is or bo.op == .is_not or bo.op == .eq or bo.op == .neq) {
                    if (try c.moduleCanon(bo.left, bound)) |l| if (try c.moduleCanon(bo.right, bound)) |r| {
                        const same = std.mem.eql(u8, l, r);
                        const v = if (bo.op == .is or bo.op == .eq) same else !same;
                        e.* = .{ .kind = .bool_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .bool_literal = .{ .value = v } } };
                        return;
                    };
                }
                // `mod is not None` (a module imported where an
                // `except ImportError` would leave None): a module is never
                // None.
                if (bo.op == .is or bo.op == .is_not) {
                    const lm = try c.moduleCanon(bo.left, bound);
                    const rm = try c.moduleCanon(bo.right, bound);
                    if ((lm != null and bo.right.kind == .none_literal) or (rm != null and bo.left.kind == .none_literal)) {
                        e.* = .{ .kind = .bool_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .bool_literal = .{ .value = bo.op == .is_not } } };
                        return;
                    }
                }
                try c.expr(e.data.binary_op.left, bound);
                try c.expr(e.data.binary_op.right, bound);
            },
            .unary_op => if (e.data.unary_op.op == .not) try c.cond(e.data.unary_op.operand, bound) else try c.expr(e.data.unary_op.operand, bound),
            .index => {
                try c.expr(e.data.index.target, bound);
                try c.expr(e.data.index.index, bound);
            },
            .slice => {
                try c.expr(e.data.slice.target, bound);
                if (e.data.slice.lower) |x| try c.expr(x, bound);
                if (e.data.slice.upper) |x| try c.expr(x, bound);
                if (e.data.slice.step) |x| try c.expr(x, bound);
            },
            .if_expr => {
                try c.cond(e.data.if_expr.cond, bound);
                try c.expr(e.data.if_expr.then_val, bound);
                try c.expr(e.data.if_expr.else_val, bound);
            },
            .chained_cmp => for (e.data.chained_cmp.operands) |o| try c.expr(o, bound),
            .list => for (e.data.list.elements) |x| try c.expr(x, bound),
            .tuple => for (e.data.tuple.elements) |x| try c.expr(x, bound),
            .set => for (e.data.set.elements) |x| try c.expr(x, bound),
            .dict => for (e.data.dict.entries) |en| {
                try c.expr(en.key, bound);
                try c.expr(en.value, bound);
            },
            .list_comp, .set_comp => {
                const comp = if (e.kind == .list_comp) e.data.list_comp else e.data.set_comp;
                // (In a class body: its first iterable in the class, the
                // rest in the scope around the class.)
                const outer = c.class_outer;
                c.class_outer = null;
                defer c.class_outer = outer;
                var inner = std.StringHashMap(void).init(c.a);
                var it = (outer orelse bound).keyIterator();
                while (it.next()) |k| try inner.put(k.*, {});
                for (comp.clauses, 0..) |cl, ci| {
                    try c.expr(cl.iter, if (ci == 0 and outer != null) bound else &inner);
                    try inner.put(cl.var_name, {});
                    if (cl.cond) |cd| try c.expr(cd, &inner);
                }
                try c.expr(comp.element, &inner);
            },
            .dict_comp => {
                const comp = e.data.dict_comp;
                const outer = c.class_outer;
                c.class_outer = null;
                defer c.class_outer = outer;
                var inner = std.StringHashMap(void).init(c.a);
                var it = (outer orelse bound).keyIterator();
                while (it.next()) |k| try inner.put(k.*, {});
                for (comp.clauses, 0..) |cl, ci| {
                    try c.expr(cl.iter, if (ci == 0 and outer != null) bound else &inner);
                    try inner.put(cl.var_name, {});
                    if (cl.cond) |cd| try c.expr(cd, &inner);
                }
                try c.expr(comp.key, &inner);
                try c.expr(comp.value, &inner);
            },
            .lambda_expr => {
                // Its defaults are evaluated where the lambda is made, in the
                // scope around it (as a `def`'s).
                for (e.data.lambda_expr.params) |p| if (p.default) |d| try c.expr(d, bound);
                // (In a class body, its body sees the scope around the class.)
                const outer = c.class_outer;
                c.class_outer = null;
                defer c.class_outer = outer;
                var inner = std.StringHashMap(void).init(c.a);
                var it = (outer orelse bound).keyIterator();
                while (it.next()) |k| try inner.put(k.*, {});
                for (e.data.lambda_expr.params) |p| try inner.put(p.name, {});
                try c.expr(e.data.lambda_expr.body, &inner);
            },
            .walrus_expr => {
                try c.expr(e.data.walrus_expr.value, bound);
                try bound.put(e.data.walrus_expr.name, {});
            },
            .yield_expr => if (e.data.yield_expr.value) |v| try c.expr(v, bound),
            .star_expr => try c.expr(e.data.star_expr.value, bound),
            .fstring => for (e.data.fstring.parts) |part| {
                try c.expr(part, bound);
                if (part.format_spec_node) |sn| try c.expr(sn, bound);
            },
            else => {},
        }
    }

    /// `a.b.c` where a dotted prefix names an imported module: replace that
    /// part with the module's flattened symbol.
    /// The module an expression names (`os.path`, `posixpath`), as a
    /// canonical name, or null if it is not a module reference. `os.path`
    /// is `posixpath`, the module CPython uses for it on POSIX systems.
    /// `e` taken for its truth (`if gzip:`, `A if gzip else B`, `not m`):
    /// a module is always true (one imported where an `except ImportError`
    /// would leave None), known when linking.
    fn cond(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!void {
        if (e.kind == .binary_op and (e.data.binary_op.op == .logic_and or e.data.binary_op.op == .logic_or)) {
            try c.cond(e.data.binary_op.left, bound);
            try c.cond(e.data.binary_op.right, bound);
            return;
        }
        if (try c.moduleCanon(e, bound) != null) {
            e.* = .{ .kind = .bool_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .bool_literal = .{ .value = true } } };
            return;
        }
        try c.expr(e, bound);
    }

    fn moduleCanon(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!?[]const u8 {
        var parts = std.ArrayList([]const u8).empty;
        var cur = e;
        while (cur.kind == .member) {
            try parts.insert(c.a, 0, cur.data.member.name);
            cur = cur.data.member.target;
        }
        if (cur.kind != .identifier or bound.contains(cur.data.identifier.name)) return null;
        try parts.insert(c.a, 0, cur.data.identifier.name);
        const dotted = try std.mem.join(c.a, ".", parts.items);
        const prefix = c.b.chains.get(dotted) orelse return null;
        if (prefix.len == 0) return null;
        var n = prefix;
        if (std.mem.startsWith(u8, n, "__zy_")) n = n[5..] else if (std.mem.startsWith(u8, n, "zy_")) n = n[3..];
        while (n.len > 0 and n[n.len - 1] == '_') n = n[0 .. n.len - 1];
        if (std.mem.eql(u8, n, "os_path")) return "posixpath";
        return n;
    }

    /// The flat prefix of the module `e` names (`os.path`, `pkg.sub`), or
    /// null.
    fn modulePrefixOf(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!?[]const u8 {
        if (e.kind == .identifier) {
            if (bound.contains(e.data.identifier.name)) return null;
            return c.b.chains.get(e.data.identifier.name);
        }
        if (e.kind != .member) return null;
        // A chain the imports bound (`os.path`).
        if (try c.dottedOf(e, bound)) |dotted| if (c.b.chains.get(dotted)) |p| return p;
        const parent = (try c.modulePrefixOf(e.data.member.target, bound)) orelse return null;
        const at = (try c.moduleAttr(parent, e.data.member.name)) orelse return null;
        return if (at == .module) at.module else null;
    }

    /// `a.b.c` as the dotted name it spells, or null if it is not a chain of
    /// names rooted at an unbound one.
    fn dottedOf(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!?[]const u8 {
        var parts = std.ArrayList([]const u8).empty;
        var cur = e;
        while (cur.kind == .member) {
            try parts.insert(c.a, 0, cur.data.member.name);
            cur = cur.data.member.target;
        }
        if (cur.kind != .identifier or bound.contains(cur.data.identifier.name)) return null;
        try parts.insert(c.a, 0, cur.data.identifier.name);
        return try std.mem.join(c.a, ".", parts.items);
    }

    /// What the attribute `name` of the module with flat prefix `prefix` is,
    /// or null if the module has no such attribute. The one resolution of
    /// `mod.name`, `hasattr(mod, "name")` and `getattr(mod, "name")`.
    fn moduleAttr(c: *Ctx, prefix: []const u8, name: []const u8) LinkError!?ModAttr {
        const flat0 = try std.fmt.allocPrint(c.a, "{s}{s}", .{ prefix, name });
        // A name the module imports (`from genericpath import *` in
        // `posixpath`), or one of the Python complement of a native module.
        if (reexports.get(flat0)) |f| return .{ .flat = f };
        // `builtins`.
        if (prefix.len == 0) {
            if (std.mem.eql(u8, name, "__name__")) return .{ .flat = "__zy_sys___zy_builtins_name" };
            if (std.mem.eql(u8, name, "__package__")) return .{ .flat = "__zy_sys___zy_builtins_package" };
            if (std.mem.eql(u8, name, "__doc__")) return .{ .flat = "__zy_sys___zy_builtins_doc" };
            if (std.mem.eql(u8, name, "__spec__") or std.mem.eql(u8, name, "__loader__")) return .{ .flat = "__zy_sys___zy_builtins_none" };
            return if (isPyBuiltinName(name)) .{ .flat = name } else null;
        }
        // `int`, `str`, `float`, `bytes`: the attributes of the type.
        for ([_][]const u8{ "int", "str", "float", "bytes" }) |t| {
            if (prefix.len != t.len + 6 or !std.mem.startsWith(u8, prefix, "__zy_") or !std.mem.eql(u8, prefix[5 .. 5 + t.len], t)) continue;
            if (stdlib.memberSymbol(prefix, name)) |sym| return .{ .flat = sym };
            if (stdlib.findSymbol(flat0) != null) return .{ .flat = flat0 };
            if (@import("../codegen/builtin_dir.zig").names(t)) |ns| for (ns) |n| if (std.mem.eql(u8, n, name)) return .{ .unknown = flat0 };
            return null;
        }
        // A native module: its table.
        if (stdlib.moduleOfPrefix(prefix)) |m| {
            if (std.mem.eql(u8, name, "__name__")) return .{ .flat = flat0 };
            if (!stdlib.hasMember(m, name)) return null;
            // An exception of the module (`asyncio.CancelledError`): the
            // dotted name `raise` and `except` know, as `from m import E`
            // binds it.
            {
                const dotted = try std.fmt.allocPrint(c.a, "{s}.{s}", .{ m.name, name });
                if (excnames.macroOf(dotted) != null) {
                    var in_table = false;
                    for (m.members) |mem| if (std.mem.eql(u8, mem.name, name)) {
                        in_table = true;
                    };
                    if (!in_table) return .{ .flat = dotted };
                }
            }
            if (stdlib.findModule(try std.fmt.allocPrint(c.a, "{s}.{s}", .{ m.name, name })) != null and stdlib.memberSymbol(prefix, name) == null and
                stdlib.findSymbol(flat0) == null)
                return .{ .module = try std.fmt.allocPrint(c.a, "{s}{s}_", .{ prefix, name }) };
            return .{ .flat = stdlib.memberSymbol(prefix, name) orelse flat0 };
        }
        // A Python module: the names it binds, and its submodules loaded.
        if (mod_exports.get(prefix)) |m| {
            if (m.exports.get(name)) |f| return .{ .flat = f };
            if (all_flat.contains(flat0)) return .{ .flat = flat0 };
            if (mod_dotted.get(prefix)) |pd| {
                const want = try std.fmt.allocPrint(c.a, "{s}.{s}", .{ pd, name });
                var it = mod_dotted.iterator();
                while (it.next()) |kv| if (std.mem.eql(u8, kv.value_ptr.*, want)) return .{ .module = kv.key_ptr.* };
            }
            return null;
        }
        return .{ .unknown = flat0 };
    }

    /// The name CPython gives the module with flat prefix `prefix` in an
    /// AttributeError (`os.path` is `posixpath`).
    fn moduleDisplay(prefix: []const u8) []const u8 {
        if (prefix.len == 0) return "builtins";
        if (mod_dotted.get(prefix)) |d| return d;
        if (stdlib.moduleOfPrefix(prefix)) |m| return m.name;
        return prefix;
    }

    /// The AttributeError `mod.name` raises when it runs, as a node.
    fn attrError(c: *Ctx, at: *Node, prefix: []const u8, name: []const u8, is_type: bool) LinkError!void {
        const msg = if (is_type)
            try std.fmt.allocPrint(c.a, "type object '{s}' has no attribute '{s}'", .{ moduleDisplay(prefix), name })
        else
            try std.fmt.allocPrint(c.a, "module '{s}' has no attribute '{s}'", .{ moduleDisplay(prefix), name });
        const callee = try c.a.create(Node);
        // (A module's: unless the program stored it there when it runs,
        // `sys.last_exc = v`, kept by the name the store gives it.)
        callee.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = if (is_type) "__zy_sys___zy_attr_error" else "__zy_sys___zy_attr_missing" } } };
        const lit = try c.a.create(Node);
        lit.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = msg } } };
        const args = try c.a.alloc(*Node, if (is_type) 1 else 2);
        args[0] = lit;
        if (!is_type) {
            const key = try c.a.create(Node);
            key.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = ast.displayName(try std.fmt.allocPrint(c.a, "{s}{s}", .{ prefix, name })) } } };
            args[1] = key;
        }
        at.* = .{ .kind = .call, .line = at.line, .col = at.col, .file = at.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        c.missing = at;
    }

    fn rewriteModuleChain(c: *Ctx, e: *Node, bound: *std.StringHashMap(void)) LinkError!bool {
        // Collect the chain roots: identifier, then the member names.
        var parts = std.ArrayList([]const u8).empty;
        var cur = e;
        while (cur.kind == .member) {
            try parts.insert(c.a, 0, cur.data.member.name);
            cur = cur.data.member.target;
        }
        if (cur.kind != .identifier) return false;
        const root = cur.data.identifier.name;
        if (bound.contains(root)) return false;
        try parts.insert(c.a, 0, root);

        // Longest dotted prefix that names a module.
        var whole: ?[]const u8 = null;
        var i: usize = parts.items.len;
        while (i > 0) : (i -= 1) {
            const dotted = try std.mem.join(c.a, ".", parts.items[0..i]);
            if (c.b.chains.get(dotted)) |prefix0| {
                // El nombre completo es el del módulo, no un atributo suyo:
                // `datetime.date(...)` es el **constructor**, no el espacio de
                // nombres `datetime.date`. Se sigue probando con un prefijo más
                // corto, donde `date` sí es un miembro de `datetime`.
                if (i >= parts.items.len) {
                    whole = prefix0;
                    // A Python module (`email.base64mime`) is the module
                    // itself, not an attribute of its package.
                    if (std.mem.startsWith(u8, prefix0, "zy_")) break;
                    continue;
                }
                var prefix = prefix0;
                // `pkg.sub.__name__`: the module's dotted name; `__file__`,
                // its source file (also with more after it:
                // `m.__file__.endswith(...)`).
                if (i < parts.items.len) {
                    const text: ?[]const u8 = if (std.mem.eql(u8, parts.items[i], "__name__"))
                        (mod_dotted.get(prefix) orelse if (stdlib.moduleOfPrefix(prefix)) |nm| nm.name else null)
                    else if (std.mem.eql(u8, parts.items[i], "__file__"))
                        mod_paths.get(prefix)
                    else
                        null;
                    if (text) |t| {
                        var node = e;
                        for (0..parts.items.len - i - 1) |_| node = node.data.member.target;
                        node.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .format_spec = node.format_spec, .format_spec_node = node.format_spec_node, .data = .{ .string_literal = .{ .value = t } } };
                        if (node != e) try c.expr(e, bound);
                        return true;
                    }
                }
                // `int.__new__`, `dict.__repr__`: an attribute of the type
                // object (one the runtime has no function for).
                const an = parts.items[i];
                const type_chain = i == 1 and isBuiltinTypeChain(parts.items[0]);
                if (type_chain and std.mem.startsWith(u8, an, "__") and std.mem.endsWith(u8, an, "__") and
                    !std.mem.eql(u8, an, "__name__") and stdlib.findSymbol(try std.fmt.allocPrint(c.a, "{s}{s}", .{ prefix, an })) == null) return false;
                // The attribute, through submodules (`pkg.sub.f` with only
                // `import pkg` here).
                var k = i;
                var node = try c.a.create(Node);
                const first = node;
                var deferred: ?DeferredAttr = null;
                while (true) {
                    const name = parts.items[k];
                    // A name the module gives through its `__getattr__` (PEP
                    // 562): one it does not bind itself, or only its
                    // functions do (`global X` there): `m.__getattr__("X")`.
                    if (!(c.storing and k + 1 == parts.items.len)) if (mod_exports.get(prefix)) |m| if (m.exports.get("__getattr__")) |ga| if (!std.mem.eql(u8, name, "__getattr__")) {
                        const lazy = if (m.exports.get(name) == null)
                            (try c.moduleAttr(prefix, name)) == null
                        else
                            m.has_fn_only and m.fn_only.contains(name);
                        if (lazy) {
                            const callee = try c.a.create(Node);
                            callee.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .file = e.file, .data = .{ .identifier = .{ .name = ga } } };
                            const args = try c.a.alloc(*Node, 1);
                            args[0] = try c.a.create(Node);
                            args[0].* = .{ .kind = .string_literal, .line = e.line, .col = e.col, .file = e.file, .data = .{ .string_literal = .{ .value = name } } };
                            node.* = .{ .kind = .call, .line = e.line, .col = e.col, .file = e.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                            k += 1;
                            break;
                        }
                    };
                    const at = (try c.moduleAttr(prefix, name)) orelse {
                        // Assigned (`mod.x = v`): the store creates it.
                        if (c.storing and k + 1 == parts.items.len) {
                            node.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(c.a, "{s}{s}", .{ prefix, name }) } } };
                            k += 1;
                            break;
                        }
                        // Not there: the AttributeError it raises when it
                        // runs (what follows is never reached).
                        try c.attrError(e, prefix, name, type_chain);
                        return true;
                    };
                    switch (at) {
                        .flat, .unknown => |f| {
                            node.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .data = .{ .identifier = .{ .name = f } } };
                            // A Python module still loading (see `DeferredAttr`).
                            if (at == .unknown and std.mem.startsWith(u8, prefix, "zy_") and !mod_exports.contains(prefix))
                                deferred = .{ .node = node, .prefix = prefix, .name = name };
                            k += 1;
                            break;
                        },
                        .module => |p| {
                            k += 1;
                            if (k == parts.items.len) {
                                try mod_values.put(std.heap.page_allocator, p, {});
                                node.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(c.a, "{s}zy_modobj", .{p}) } } };
                                break;
                            }
                            prefix = p;
                        },
                    }
                }
                // Rebuild: identifier(flat) then the remaining attributes.
                while (k < parts.items.len) : (k += 1) {
                    const outer = try c.a.create(Node);
                    outer.* = .{ .kind = .member, .line = e.line, .col = e.col, .data = .{ .member = .{ .target = node, .name = parts.items[k] } } };
                    node = outer;
                }
                // El formato de una f-string (`{math.pi:.3f}`) va en el nodo
                // que se reemplaza: se conserva.
                const spec = e.format_spec;
                const spec_node = e.format_spec_node;
                e.* = node.*;
                e.format_spec = spec;
                e.format_spec_node = spec_node;
                // The identifier now lives in `e` when nothing wraps it.
                if (deferred) |d| try deferred_attrs.append(std.heap.page_allocator, .{ .node = if (node == first) e else d.node, .prefix = d.prefix, .name = d.name });
                return true;
            }
        }
        // The whole expression names a module (`return email.base64mime`,
        // `m = keyword`, `mods = [json, math]`): the object that stands for
        // it (`moduleObjects`), a native module's too.
        // (Not a built-in type's namespace, `str` of `str.join`: the type.)
        if (whole) |prefix| if (std.mem.startsWith(u8, prefix, "zy_") or (stdlib.moduleOfPrefix(prefix) != null and
            !Bindings.builtinChain(try std.mem.join(c.a, ".", parts.items), prefix)))
        {
            try mod_values.put(std.heap.page_allocator, prefix, {});
            const name = try std.fmt.allocPrint(c.a, "{s}zy_modobj", .{prefix});
            e.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .file = e.file, .data = .{ .identifier = .{ .name = name } } };
            return true;
        };
        return false;
    }
};


/// Los nombres que ata un patrón de `case` (sus capturas).
fn patternNames(p: *Node, out: *std.StringHashMap(void)) error{OutOfMemory}!void {
    switch (p.kind) {
        .identifier => if (!std.mem.eql(u8, p.data.identifier.name, "_")) try out.put(p.data.identifier.name, {}),
        .star_expr => try patternNames(p.data.star_expr.value, out),
        .walrus_expr => {
            try out.put(p.data.walrus_expr.name, {});
            try patternNames(p.data.walrus_expr.value, out);
        },
        .call => {
            for (p.data.call.args) |x| try patternNames(x, out);
            for (p.data.call.kwargs) |k| try patternNames(k.value, out);
        },
        .list => for (p.data.list.elements) |x| try patternNames(x, out),
        .tuple => for (p.data.tuple.elements) |x| try patternNames(x, out),
        .dict => for (p.data.dict.entries) |e| {
            if (e.key.kind == .star_expr) try patternNames(e.key, out);
            try patternNames(e.value, out);
        },
        .binary_op => {
            try patternNames(p.data.binary_op.left, out);
            try patternNames(p.data.binary_op.right, out);
        },
        else => {},
    }
}

/// Names a body binds locally (so they shadow module-level names), minus those
/// declared `global`.
fn collectBound(a: std.mem.Allocator, body: []*Node, out: *std.StringHashMap(void)) LinkError!void {
    _ = a;
    try scopeBindings(body, out, true);
}

/// The names a scope binds, as CPython's symbol table finds them: what it
/// assigns (also augmented, nested and starred targets, `:=`), loops over,
/// opens `with ... as`, catches `as`, imports, captures in `case`, deletes,
/// declares `nonlocal`; with `defs`, the names of its `def`s and `class`es.
/// Not what it declares `global`, nor what nested functions, lambdas and
/// classes bind (their own scopes); a comprehension's `:=` binds here, its
/// loop variables do not. The one table for the linker (`scopeOf`) and the
/// monomorphizer (function values).
pub fn scopeBindings(body: []*Node, out: *std.StringHashMap(void), defs: bool) error{OutOfMemory}!void {
    const V = struct {
        out: *std.StringHashMap(void),
        globals: std.StringHashMap(void),
        defs: bool,
        err: ?error{OutOfMemory} = null,
        fn put(v: *@This(), name: []const u8) void {
            if (name.len > 0) v.out.put(name, {}) catch |e| {
                v.err = e;
            };
        }
        fn targets(v: *@This(), t: *Node) void {
            switch (t.kind) {
                .identifier => v.put(t.data.identifier.name),
                .tuple => for (t.data.tuple.elements) |x| v.targets(x),
                .list => for (t.data.list.elements) |x| v.targets(x),
                .star_expr => v.targets(t.data.star_expr.value),
                else => {},
            }
        }
        fn visit(v: *@This(), n: *Node) void {
            switch (n.kind) {
                // Their own scopes: only their names are bound here (their
                // decorators and defaults are read here, not bound).
                .function_def => {
                    if (v.defs) v.put(n.data.function_def.name);
                    return;
                },
                .class_def => {
                    if (v.defs) v.put(n.data.class_def.name);
                    return;
                },
                .lambda_expr => return,
                .assign => {
                    const asg = n.data.assign;
                    if (asg.target_node) |tn| v.targets(tn) else v.put(asg.target);
                    for (asg.extra_targets) |t| v.targets(t);
                },
                .aug_assign => if (n.data.aug_assign.target_node == null) v.put(n.data.aug_assign.target),
                .tuple_unpack => {
                    for (n.data.tuple_unpack.targets) |t| v.put(t);
                    for (n.data.tuple_unpack.target_nodes) |tn| if (tn) |t| v.targets(t);
                },
                .for_stmt => v.put(n.data.for_stmt.var_name),
                .with_stmt => for (n.data.with_stmt.items) |item| if (item.var_name) |vn| v.put(vn),
                .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |hn| v.put(hn),
                .match_stmt => for (n.data.match_stmt.cases) |cs| patternNames(cs.pattern, v.out) catch |e| {
                    v.err = e;
                },
                .import_stmt => {
                    const imp = n.data.import_stmt;
                    if (imp.is_from) {
                        for (imp.names) |nm| v.put(nm.alias orelse nm.name);
                    } else v.put(imp.alias orelse imp.module);
                },
                .walrus_expr => v.put(n.data.walrus_expr.name),
                .del_stmt => v.targets(n.data.del_stmt.target),
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |nm| v.put(nm),
                .global_stmt => for (n.data.global_stmt.names) |nm| v.globals.put(nm, {}) catch |e| {
                    v.err = e;
                },
                else => {},
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .out = out, .globals = std.StringHashMap(void).init(out.allocator), .defs = defs };
    for (body) |st| v.visit(st);
    if (v.err) |e| return e;
    // `global x` re-exposes the module-level name.
    var it = v.globals.keyIterator();
    while (it.next()) |g| _ = out.remove(g.*);
}

/// An `if` whose condition compares two string literals (`"shlex" ==
/// "__main__"` once `__name__` is replaced): the statements of the branch
/// that runs. Null for any other statement.
fn constStringIf(st: *Node) ?[]*Node {
    if (st.kind != .if_stmt) return null;
    const c = st.data.if_stmt.cond;
    if (c.kind != .binary_op) return null;
    const b = c.data.binary_op;
    if (b.op != .eq and b.op != .neq) return null;
    if (b.left.kind != .string_literal or b.right.kind != .string_literal) return null;
    const same = std.mem.eql(u8, b.left.data.string_literal.value, b.right.data.string_literal.value);
    const taken = if (b.op == .eq) same else !same;
    if (taken) return st.data.if_stmt.then_body;
    return st.data.if_stmt.else_body orelse &.{};
}


