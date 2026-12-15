//! The type checker: scopes, function signatures, diagnostics; the first typing
//! pass before monomorphization.

const std = @import("std");
const pybuiltins = @import("../pybuiltins.zig");
const stdlib = @import("../stdlib/mod.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;

// Sibling implementation files (Fase 0, 0.5 reorganization). See the
// delegating wrappers inside `TypeChecker` for the mapping of each method.
const stmt = @import("stmt.zig");
const inferMod = @import("infer.zig");
const coll = @import("collections.zig");

pub const TypeError = error{
    TypeMismatch,
    VariableTypeChange,
    UndefinedVariable,
    UndefinedFunction,
    CannotInferType,
    InvalidOperation,
    NonHomogeneousList,
    NotIterable,
    OutOfMemory,
};

pub const Diagnostic = struct {
    msg: []const u8,
    line: usize,
    col: usize,
    /// El fichero (ver `ast.Node.file`): 0 es el programa.
    file: u16 = 0,
};

// `pub` so the sibling files (typechecker/infer.zig, typechecker/stmt.zig,
// typechecker/collections.zig) can build scopes and read variable info as free
// functions over `*TypeChecker`. See the 0.5 reorganization note in mod.zig.
pub const VarInfo = struct {
    ty: *Type,
    declared_line: usize,
};

pub const Scope = struct {
    vars: std.StringHashMap(VarInfo),
    parent: ?*Scope,
    /// A comprehension's own scope: a walrus in it binds in the enclosing one.
    comp: bool = false,

    pub fn lookup(self: *Scope, name: []const u8) ?VarInfo {
        var s: ?*Scope = self;
        while (s) |sc| {
            if (sc.vars.get(name)) |vi| return vi;
            s = sc.parent;
        }
        return null;
    }
};

pub const FuncSig = struct {
    name: []const u8,
    node: *Node,
    params: []*Type,
    ret: *Type,
};

/// External type hints from build.zy: variable name -> type
pub const TypeHints = std.StringHashMap(*Type);

pub const TypeChecker = struct {
    arena: std.mem.Allocator,
    store: *TypeStore,
    funcs: std.StringHashMap(*Node),
    classes: std.StringHashMap(*Node), // class name -> class_def node
    hints: ?*TypeHints,
    diag: ?Diagnostic = null,
    cur_file: u16 = 0,
    current_ret: ?*Type = null,
    in_generic: bool = false,
    // While checking a body, the statements that follow the one currently being
    // checked. Used to infer the element/key/value types of an empty collection
    // literal (`x = []`, `x = {}`) from how `x` is used later in the same block.
    pending_rest: []*Node = &.{},
    // All statements of the block currently being checked. Used to resolve the
    // element/key/value types of an empty-collection variable from its full
    // usage (including statements *before* the current one) when a scanner needs
    // the receiver's concrete type (e.g. `for k, v in d.items()` where `d = {}`
    // was filled in earlier in the block).
    cur_block: []*Node = &.{},
    // Auxiliary scope holding pre-scanned simple-assignment types for the
    // current block. Consulted only during empty-collection usage inference so
    // it doesn't interfere with the main `is_first`/declaration logic.
    prescan: ?*Scope = null,
    /// Module-level names (top-level assignments). Python functions can read
    /// them without a `global` declaration, so identifier lookup falls back
    /// here when a function's own scope has nothing.
    module_scope: ?*Scope = null,
    // Re-entrancy guard for `resolveDictByName` to avoid infinite recursion when
    // a dict is iterated within its own usage scan (e.g. `for k,v in d.items()`).
    resolving_dict: bool = false,
    // Nesting depth inside if/while/for bodies. A plain sequential reassignment
    // at the same block level may not change a variable's numeric kind (int vs
    // float) — that is a `VariableTypeChange`. But assignments first introduced
    // across mutually-exclusive branches (e.g. `median` set to float in one arm
    // and int in another) legitimately unify to the widened type, so inside a
    // branch we allow int/float promotion. See `unifyAssign`.
    branch_depth: u32 = 0,

    pub fn init(arena: std.mem.Allocator, store: *TypeStore) TypeChecker {
        return .{
            .arena = arena,
            .store = store,
            .funcs = std.StringHashMap(*Node).init(arena),
            .classes = std.StringHashMap(*Node).init(arena),
            .hints = null,
        };
    }

    /// Look up a method node within a class (following its single base class).
    pub fn classMethod(self: *TypeChecker, class_name: []const u8, method: []const u8) ?*Node {
        return self.classMethodDepth(class_name, method, 0);
    }

    /// Depth-first over all the bases (`class Addr(V4, Base)` finds
    /// `Base.__add__`); the first base's chain comes first, as in the MRO
    /// of the usual cases.
    fn classMethodDepth(self: *TypeChecker, class_name: []const u8, method: []const u8, depth: usize) ?*Node {
        if (depth > 32) return null;
        const cnode = self.classes.get(class_name) orelse return null;
        const cd = cnode.data.class_def;
        for (cd.methods) |m| {
            if (std.mem.eql(u8, m.data.function_def.name, method)) return m;
        }
        if (cd.bases.len == 0) {
            if (cd.base) |b| return self.classMethodDepth(b, method, depth + 1);
            return null;
        }
        for (cd.bases) |b| if (self.classMethodDepth(b, method, depth + 1)) |m| return m;
        return null;
    }

    /// The primary (single-inheritance) base of a class, or null.
    pub fn parentOf(self: *TypeChecker, class_name: []const u8) ?[]const u8 {
        if (self.classes.get(class_name)) |cnode| {
            return cnode.data.class_def.base;
        }
        return null;
    }

    pub fn setHints(self: *TypeChecker, h: *TypeHints) void {
        self.hints = h;
    }

    /// `infer` where failing is an answer (a guess ahead of the real check):
    /// null, and no diagnostic left behind.
    pub fn tryInfer(self: *TypeChecker, node: *Node, scope: anytype) ?*Type {
        const saved = self.diag;
        return self.infer(node, scope) catch {
            self.diag = saved;
            return null;
        };
    }

    pub fn fail(self: *TypeChecker, msg: []const u8, line: usize, col: usize, comptime e: TypeError) TypeError {
        self.diag = .{ .msg = msg, .line = line, .col = col, .file = self.cur_file };
        return e;
    }

    // ---- primitives kept on the struct ----

    pub fn lookupHint(self: *TypeChecker, name: []const u8) ?*Type {
        if (self.hints) |h| {
            return h.get(name);
        }
        return null;
    }

    pub fn tid(self: *TypeChecker, t: *Type) usize {
        return self.store.indexOf(t);
    }

    // ---- delegating wrappers ----
    // The implementation is split across sibling files (Fase 0, 0.5):
    //   - stmt.zig        — `check` driver, body/block checking, the checkStmt
    //                       switch, generic class/function checks, global/nonlocal
    //                       injection, simple-assign prepopulation, dict-iter for.
    //   - infer.zig       — expression inference (infer/inferBinary/inferCall),
    //                       builtin return table, numeric/assign unifiers.
    //   - collections.zig — empty-collection usage inference, None-payload
    //                       resolution, and the read-only inferQuiet lookup.
    // Those are free functions over `*TypeChecker`; the struct keeps these thin
    // delegating methods so internal/cross-file `self.xxx(...)` call sites keep
    // working. Primitives (classMethod/fail/lookupHint/tid) stay on the struct.

    // stmt.zig
    pub fn check(self: *TypeChecker, program: *Node) TypeError!void {
        return stmt.check(self, program);
    }
    pub fn checkBody(self: *TypeChecker, body: []*Node, scope: *Scope) TypeError!void {
        return stmt.checkBody(self, body, scope);
    }
    pub fn checkBlock(self: *TypeChecker, body: []*Node, parent: *Scope) TypeError!void {
        return stmt.checkBlock(self, body, parent);
    }
    pub fn checkStmt(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!void {
        return stmt.checkStmt(self, node, scope);
    }
    pub fn checkClassGeneric(self: *TypeChecker, cls: *Node) TypeError!void {
        return stmt.checkClassGeneric(self, cls);
    }
    pub fn checkFunctionGeneric(self: *TypeChecker, fd: *Node) TypeError!void {
        return stmt.checkFunctionGeneric(self, fd);
    }

    // infer.zig
    pub fn infer(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!*Type {
        return inferMod.infer(self, node, scope);
    }
    pub fn builtinReturnType(self: *TypeChecker, name: []const u8, args: []const *Type) TypeError!?*Type {
        return inferMod.builtinReturnType(self, name, args);
    }
    pub fn unifyNumeric(self: *TypeChecker, a: *Type, b: *Type) ?*Type {
        return inferMod.unifyNumeric(self, a, b);
    }
    pub fn unifyAssign(self: *TypeChecker, existing: *Type, value: *Type) ?*Type {
        return inferMod.unifyAssign(self, existing, value);
    }

    // collections.zig
    pub fn collectionHasUnknown(self: *TypeChecker, t: *Type) bool {
        return coll.collectionHasUnknown(self, t);
    }
    pub fn resolveNonePayload(self: *TypeChecker, name: []const u8, scope: *Scope) ?*Type {
        return coll.resolveNonePayload(self, name, scope);
    }
    pub fn resolveEmptyCollection(self: *TypeChecker, name: []const u8, ty: *Type, scope: *Scope) TypeError!?*Type {
        return coll.resolveEmptyCollection(self, name, ty, scope);
    }
    pub fn inferQuiet(self: *TypeChecker, node: *Node, scope: *Scope) ?*Type {
        return coll.inferQuiet(self, node, scope);
    }
    pub fn resolveDictByName(self: *TypeChecker, name: []const u8, scope: *Scope) ?*Type {
        return coll.resolveDictByName(self, name, scope);
    }
    pub fn scopeWithForVar(self: *TypeChecker, for_node: *Node, parent: *Scope) TypeError!Scope {
        return coll.scopeWithForVar(self, for_node, parent);
    }
};

/// Names recognized as builtin functions/values across phases.
pub const retypeNeedsRebind = stmt.retypeNeedsRebind;
pub const retypeRebindsScalar = stmt.retypeRebindsScalar;

pub fn isBuiltin(name: []const u8) bool {
    // Members of built-in modules (`math.sqrt` -> `__zy_math_sqrt`).
    if (stdlib.isSymbol(name)) return true;
    if (pybuiltins.has(name)) return true;
    // Zython's own entry points that the desugaring writes as calls.
    const own = [_][]const u8{ "__zy_static_bytes", "__zy_rawnew", "__zy_objhash", "__zy_rawsetattr", "__zy_dictsetattr", "__zy_wenter", "__zy_wexit" };
    for (own) |b| {
        if (std.mem.eql(u8, name, b)) return true;
    }
    // Las clases de excepción del lenguaje (`isinstance(e, KeyError)`).
    for (@import("../excnames.zig").builtin_exc) |b| {
        if (std.mem.eql(u8, name, b.name)) return true;
    }
    return false;
}

// ====================== TESTS ======================

const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const testing = std.testing;

fn checkSrc(a: std.mem.Allocator, src: []const u8) !struct { tc: *TypeChecker, prog: *Node } {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();
    const store = try a.create(TypeStore);
    store.* = TypeStore.init(a);
    const tc = try a.create(TypeChecker);
    tc.* = TypeChecker.init(a, store);
    try tc.check(prog);
    return .{ .tc = tc, .prog = prog };
}

test "infer int defaults to i64" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 5");
    const assign = r.prog.data.program.body[0];
    const ty = r.tc.store.types.items[assign.data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.int, ty.kind);
    try testing.expectEqual(@as(u8, 64), ty.int.bits);
    try testing.expectEqual(true, ty.int.signed);
}

test "infer larger int stays i64" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 70000");
    const assign = r.prog.data.program.body[0];
    const ty = r.tc.store.types.items[assign.data.assign.value.type_id - 1];
    try testing.expectEqual(@as(u8, 64), ty.int.bits);
}

test "infer float" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 3.14");
    const assign = r.prog.data.program.body[0];
    const ty = r.tc.store.types.items[assign.data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.float, ty.kind);
}

test "infer bool and string" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "a = True\nb = \"hi\"");
    const ty_a = r.tc.store.types.items[r.prog.data.program.body[0].data.assign.value.type_id - 1];
    const ty_b = r.tc.store.types.items[r.prog.data.program.body[1].data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.bool, ty_a.kind);
    try testing.expectEqual(types.TypeKind.string, ty_b.kind);
}

test "variable type change promotes to dynamic (Fase 1)" {
    // Fase 1 (tipado dinámico): variables that are reassigned to an incompatible
    // type are promoted to `dynamic` (ZyAny) instead of being rejected.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 5\nx = 3.14");
    // The variable `x` should now be typed as `dynamic` (ZyAny).
    const assign = r.prog.data.program.body[1];
    const ty = r.tc.store.types.items[assign.type_id - 1];
    try testing.expectEqual(types.TypeKind.dynamic, ty.kind);
}

test "same type reassignment allowed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 5\nx = 10");
    _ = r;
}

test "homogeneous list" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "nums = [1, 2, 3]");
    const ty = r.tc.store.types.items[r.prog.data.program.body[0].data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.list, ty.kind);
    try testing.expectEqual(types.TypeKind.int, ty.elem.?.kind);
}

test "heterogeneous list unifies to dynamic (Any)" {
    // Fase 1 (tipado dinámico): mixed element types no longer error; the list's
    // element type becomes the dynamic value type (ZyAny), preserving Python's
    // dynamic-typing semantics.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "mixed = [1, \"a\"]");
    const ty = r.tc.store.types.items[r.prog.data.program.body[0].data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.list, ty.kind);
    try testing.expectEqual(types.TypeKind.dynamic, ty.elem.?.kind);
}

test "undefined variable" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Unbound names resolve to dynamic in the typechecker so Python runtime
    // NameError (including catchable `try: ... except NameError:`) is emitted
    // by monomorphization.
    const r = try checkSrc(a, "y = x + 1");
    const rhs = r.prog.data.program.body[0].data.assign.value;
    const x_ty = r.tc.store.types.items[rhs.data.binary_op.left.type_id - 1];
    try testing.expectEqual(types.TypeKind.dynamic, x_ty.kind);
}

test "arithmetic widening" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 200\ny = 300\nz = x + y");
    const zty = r.tc.store.types.items[r.prog.data.program.body[2].data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.int, zty.kind);
}

test "build.zy hint resolves ambiguous" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lex = lexer.Lexer.init(a, "edad = leer()");
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();
    const store = try a.create(TypeStore);
    store.* = TypeStore.init(a);
    var tc = TypeChecker.init(a, store);
    var hints = TypeHints.init(a);
    try hints.put("edad", try store.mkInt(8, false));
    tc.setHints(&hints);
    try tc.check(prog);
}

test "comparison yields bool" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try checkSrc(a, "x = 5\nb = x > 3");
    const bty = r.tc.store.types.items[r.prog.data.program.body[1].data.assign.value.type_id - 1];
    try testing.expectEqual(types.TypeKind.bool, bty.kind);
}

test "tuple_unpack registers targets in scope" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `a, b = 1, 2` followed by `print(a)` must typecheck without error.
    _ = try checkSrc(a, "a, b = 1, 2\nprint(a)");
}

test "tuple_unpack from list registers targets in scope" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "a, b = [1, 2]\nprint(a)");
}

test "global stmt allows aug-assign in function" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\counter = 0
        \\def increment():
        \\    global counter
        \\    counter += 1
        \\increment()
    ;
    _ = try checkSrc(a, src);
}

test "walrus operator in if condition" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "z = 10\nif (n := z + 1) > 5:\n    print(n)");
}

test "chained comparison parses and typechecks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "val = 3\nresult = 1 < val < 10\nprint(result)");
}

test "fstring typechecks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "name = \"mundo\"\nmsg = f\"hola {name}\"\nprint(msg)");
}

test "multiline string typechecks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "s = \"\"\"linea uno\nlinea dos\"\"\"\nprint(s)");
}

test "bitwise operators typecheck" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkSrc(a, "x = 5 & 3\ny = 5 | 3\nz = 5 ^ 3\nw = ~5\nl = 1 << 2\nr = 8 >> 1");
}

test "keyword arguments typecheck" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def greet(name, greeting):
        \\    print(greeting)
        \\greet(name="Alice", greeting="Hi")
    ;
    _ = try checkSrc(a, src);
}
