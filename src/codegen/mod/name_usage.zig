//! Where a name is read, written or mutated: used later in a block,
//! reassigned, a loop variable escaping its loop, globals declared,
//! collections mutated.
//!
//! Methods of `Codegen` (mod.zig), moved out of the struct; it re-exports them.

const std = @import("std");
const stdlib = @import("../../stdlib/mod.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const mono = @import("../../mono.zig");
const gen = @import("../generators.zig");
const lambda = @import("../lambda.zig");
const coll = @import("../collections.zig");
const unbox = @import("../unbox.zig");
const call = @import("../call.zig");
const expr = @import("../expr.zig");
const stmts = @import("../stmt.zig");
const inliner = @import("../inline.zig");
const valueclass = @import("../valueclass.zig");
const unused_consts = @import("../unused_consts.zig");
const owned_elems = @import("../owned_elems.zig");
const type_names = @import("../../types/names.zig");
const owned = @import("../owned.zig");
const classes = @import("../classes.zig");
const exceptions = @import("../exceptions.zig");
const closures = @import("../closures.zig");
const fastint = @import("../fastint.zig");
const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;
const Monomorphizer = mono.Monomorphizer;
const runtime_prelude = @import("../runtime.zig").runtime_prelude;
const runtime_gc = @import("../runtime_gc.zig").text;
const arrgen = @import("../arrays.zig");
const runtime_image = @embedFile("../rt_image.zig");
const runtime_directo = @embedFile("../rt_directo.zig");
const runtime_vistas = @embedFile("../rt_vistas.zig");
const runtime_fusion = @embedFile("../rt_fusion.zig");
const runtime_async = @embedFile("../rt_async.zig");
const runtime_eval = @embedFile("../rt_eval.zig");
const runtime_gpu = @embedFile("../rt_gpu.zig");
const runtime_cuda = @embedFile("../rt_cuda.zig");
const runtime_hip = @embedFile("../rt_hip.zig");
const runtime_metal = @embedFile("../rt_metal.zig");
const runtime_gpu_kernels = @embedFile("../rt_gpu_kernels.zig");
const runtime_procesos = @embedFile("../rt_procesos.zig");
const runtime_wasm_hilos = @embedFile("../rt_wasm_hilos.zig");
const runtime_subprocess = @embedFile("../rt_subprocess.zig");
const runtime_capi = @import("../rt_capi.zig").text;
const runtime_spmd = @embedFile("../rt_spmd.zig");
const zigBinOp = @import("../helpers.zig").zigBinOp;
const Scope = @import("../scope.zig").Scope;
const lexer = @import("../../lexer.zig");
const parser = @import("../../parser.zig");
const typechecker = @import("../../typechecker.zig");
const modules = @import("../../modules/mod.zig");
const desugar = @import("../../desugar.zig");
const testing = std.testing;
const Codegen = @import("../mod.zig").Codegen;
const init = Codegen.init;
const w = Codegen.w;
const ws = Codegen.ws;
const writeIndent = Codegen.writeIndent;
const fieldIdent = Codegen.fieldIdent;
const sanitizeIdent = Codegen.sanitizeIdent;
const snapshotAliases = Codegen.snapshotAliases;
const restoreAliases = Codegen.restoreAliases;
const freshName = Codegen.freshName;
const emitMainInvoke = Codegen.emitMainInvoke;
const typeOf = Codegen.typeOf;
const nodeIsBoxedInt = Codegen.nodeIsBoxedInt;
const typeIsBoxedInt = Codegen.typeIsBoxedInt;
const isXattr = Codegen.isXattr;
const classVarOwner = Codegen.classVarOwner;
const frameFuncs = Codegen.frameFuncs;
const bodyDivides = Codegen.bodyDivides;
const stmtDivides = Codegen.stmtDivides;
const exprDivides = Codegen.exprDivides;
const displayName = Codegen.displayName;
const classDefinesDunder = Codegen.classDefinesDunder;
const isKnownAttr = Codegen.isKnownAttr;
const binMixedFloat = Codegen.binMixedFloat;
const emit = Codegen.emit;
const programUsesAlloc = Codegen.programUsesAlloc;
const bodyHasList = Codegen.bodyHasList;
const nodeHasList = Codegen.nodeHasList;
const emitClassStruct = Codegen.emitClassStruct;
const emitMethod = Codegen.emitMethod;
const emitPolyBox = Codegen.emitPolyBox;
const emitPolyUnions = Codegen.emitPolyUnions;
const emitInstance = Codegen.emitInstance;
const emitFallOffGuard = Codegen.emitFallOffGuard;
const isinstanceTested = Codegen.isinstanceTested;
const paramRebound = Codegen.paramRebound;
const isI128Acc = Codegen.isI128Acc;
const isNativeIntList = Codegen.isNativeIntList;
const nodeIsNativeIntList = Codegen.nodeIsNativeIntList;
const isNativeIntSet = Codegen.isNativeIntSet;
const nodeIsNativeIntSet = Codegen.nodeIsNativeIntSet;
const emitNativeIntList = Codegen.emitNativeIntList;
const emitNativeIntSet = Codegen.emitNativeIntSet;
const exprIsNativeI128 = Codegen.exprIsNativeI128;
const collectI128Accumulators = Codegen.collectI128Accumulators;
const blockI128Safe = Codegen.blockI128Safe;
const stmtI128Safe = Codegen.stmtI128Safe;
const exprEscapesI128 = Codegen.exprEscapesI128;
const retTypeName = Codegen.retTypeName;
const paramTypeName = Codegen.paramTypeName;
const returnsSelfByValue = Codegen.returnsSelfByValue;
const declTypeName = Codegen.declTypeName;
const emitStmt = Codegen.emitStmt;
const emitBlock = Codegen.emitBlock;
const emitBlockWithGlobals = Codegen.emitBlockWithGlobals;
const collectGlobalNames = Codegen.collectGlobalNames;
const fastCallable = Codegen.fastCallable;
const native_iv_bits = Codegen.native_iv_bits;
const nativeBits = Codegen.nativeBits;
const subBitsOk = Codegen.subBitsOk;
const maxSubBits = Codegen.maxSubBits;
const nativeIvBitsOk = Codegen.nativeIvBitsOk;
const stmtBitsOk = Codegen.stmtBitsOk;
const nativeIvExprBitsOk = Codegen.nativeIvExprBitsOk;
const exprBitsOk = Codegen.exprBitsOk;
const emitExpr = Codegen.emitExpr;
const noteErrNode = Codegen.noteErrNode;
const emitTruthy = Codegen.emitTruthy;
const emitIsInstance = Codegen.emitIsInstance;
const emitIsSubclass = Codegen.emitIsSubclass;
const emitEvalTable = Codegen.emitEvalTable;
const evalParamOk = Codegen.evalParamOk;
const evalRetOk = Codegen.evalRetOk;
const collectStrings = Codegen.collectStrings;
const programCallsNamed = Codegen.programCallsNamed;
const programUsesEval = Codegen.programUsesEval;
const programUsesMpProcess = Codegen.programUsesMpProcess;
const programUsesThreading = Codegen.programUsesThreading;
const isNarrowed = Codegen.isNarrowed;
const isCaptured = Codegen.isCaptured;
const captureIsPtr = Codegen.captureIsPtr;
const emitTypeOf = Codegen.emitTypeOf;
const emitStringLiteral = Codegen.emitStringLiteral;
const callIsVoid = Codegen.callIsVoid;
const isSuperCallNode = Codegen.isSuperCallNode;
const isSelfNode = Codegen.isSelfNode;
const emitReceiverPtr = Codegen.emitReceiverPtr;
const emitAsZyInt = Codegen.emitAsZyInt;
const emitBinary = Codegen.emitBinary;
const emitCoerced = Codegen.emitCoerced;
const emitAsF64 = Codegen.emitAsF64;
const emitAsI64 = Codegen.emitAsI64;
const emitAsI128 = Codegen.emitAsI128;
const CodegenError = @import("../mod.zig").CodegenError;
const isZigKeyword = @import("../mod.zig").isZigKeyword;
const isZigPrimitiveType = @import("../mod.zig").isZigPrimitiveType;
const exprCallsMain = @import("../mod.zig").exprCallsMain;
const callsMain = @import("../mod.zig").callsMain;
const compileToZig = @import("../mod.zig").compileToZig;
const runGeneratedZig = @import("../mod.zig").runGeneratedZig;
const assertZigCompiles = @import("../mod.zig").assertZigCompiles;
const literalExpr = @import("../mod.zig").literalExpr;
const needsRuntimeInit = @import("../mod.zig").needsRuntimeInit;
const externSymbol = @import("../mod.zig").externSymbol;
const cAbiTypeName = @import("../mod.zig").cAbiTypeName;
const exportAbiTypeName = @import("../mod.zig").exportAbiTypeName;
const emitExportWrapper = @import("../mod.zig").emitExportWrapper;
const isJsExtern = @import("../mod.zig").isJsExtern;
const isBoxedIntList = @import("../mod.zig").isBoxedIntList;
const jsAbiParam = @import("../mod.zig").jsAbiParam;
const emitExternFn = @import("../mod.zig").emitExternFn;
const emitJsExternWrapper = @import("../mod.zig").emitJsExternWrapper;
const stmtMentionsThreading = @import("../mod.zig").stmtMentionsThreading;
const nodeMentionsThreading = @import("../mod.zig").nodeMentionsThreading;

/// `global x` en una función: `x` ya existe (es la global de Zig), así que
/// asignarla es asignar, no declarar una local que la tape. Se mete en el
/// ámbito de la función con el tipo que tiene a nivel de módulo.
pub fn putDeclaredGlobals(self: *Codegen, body: []*Node, scope: *Scope) CodegenError!void {
    const top = self.top_body orelse return;
    var names = std.StringHashMap(void).init(self.arena);
    try stmts.collectGlobalNames(self, body, &names);
    var it = names.keyIterator();
    while (it.next()) |k| {
        // The global's own type: the one the monomorphizer gives its
        // module-level assignment (functions are emitted before the global
        // declarations).
        var found = false;
        for (top) |st| {
            if (st.kind != .assign or st.data.assign.target_node != null) continue;
            if (!std.mem.eql(u8, st.data.assign.target, k.*)) continue;
            if (self.typeOf(st) orelse self.typeOf(st.data.assign.value)) |t| {
                try scope.put(k.*, t);
                found = true;
            }
            break;
        }
        // Bound only by functions: the type it holds over the module.
        if (!found) if (self.m.module_names.get(k.*)) |d| {
            const t0 = self.m.moduleVarHint(k.*) orelse self.typeOf(d) orelse try self.store.mkDynamic();
            try scope.put(k.*, if (t0.kind == .unknown) try self.store.mkDynamic() else t0);
        };
    }
}

/// Whether a collection variable `name` is mutated later in `body` through
/// indexed assignment (`name[k] = v`), or a mutating method call such as
/// `name.append/insert/sort/reverse/add/put/pop`. Such a variable must be
/// declared `var` (its struct/slice contents change in place). Recurses into
/// nested compound-statement bodies.
pub fn collectionMutatedLater(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |stmt| {
        if (self.stmtMutatesCollection(stmt, name)) return true;
    }
    // `next(it)` en cualquier expresión avanza el iterador: `it` cambia.
    const N = struct {
        name: []const u8,
        hit: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (n.kind == .call) {
                const c = n.data.call;
                if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "next") and
                    c.args.len >= 1 and c.args[0].kind == .identifier and
                    std.mem.eql(u8, c.args[0].data.identifier.name, v.name)) v.hit = true;
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = N{ .name = name };
    for (body) |stmt| N.go(&v, stmt);
    return v.hit;
}

pub fn stmtMutatesCollection(self: *Codegen, stmt: *Node, name: []const u8) bool {
    switch (stmt.kind) {
        .assign => {
            const a = stmt.data.assign;
            if (a.target_node) |tn| {
                if (tn.kind == .index and tn.data.index.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.index.target.data.identifier.name, name)) return true;
                // Slice assignment `name[lo:hi] = ...` mutates `name`.
                if (tn.kind == .slice and tn.data.slice.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.slice.target.data.identifier.name, name)) return true;
                // Attribute assignment `name.attr = ...` mutates `name`
                // (instance fields live inline in the struct).
                if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.member.target.data.identifier.name, name)) return true;
            }
            return self.exprMutatesCollection(a.value, name);
        },
        .aug_assign => {
            const a = stmt.data.aug_assign;
            if (a.target_node) |tn| {
                if (tn.kind == .index and tn.data.index.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.index.target.data.identifier.name, name)) return true;
                // `name.attr op= ...` mutates `name` in place.
                if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.member.target.data.identifier.name, name)) return true;
            }
            return false;
        },
        .expr_stmt => return self.exprMutatesCollection(stmt.data.expr_stmt.expr, name),
        .if_stmt => {
            for (stmt.data.if_stmt.then_body) |s| if (self.stmtMutatesCollection(s, name)) return true;
            if (stmt.data.if_stmt.else_body) |eb| for (eb) |s| if (self.stmtMutatesCollection(s, name)) return true;
            return false;
        },
        .while_stmt => {
            for (stmt.data.while_stmt.body) |s| if (self.stmtMutatesCollection(s, name)) return true;
            return false;
        },
        .for_stmt => {
            for (stmt.data.for_stmt.body) |s| if (self.stmtMutatesCollection(s, name)) return true;
            return false;
        },
        else => return false,
    }
}

pub fn exprMutatesCollection(self: *Codegen, e: *Node, name: []const u8) bool {
    _ = self;
    if (e.kind != .call) return false;
    const c = e.data.call;
    if (c.callee.kind != .member) return false;
    if (c.callee.data.member.target.kind != .identifier) return false;
    if (!std.mem.eql(u8, c.callee.data.member.target.data.identifier.name, name)) return false;
    const m = c.callee.data.member.name;
    const mutators = [_][]const u8{ "append", "insert", "sort", "reverse", "add", "put", "pop", "remove", "clear", "extend", "update" };
    for (mutators) |mm| {
        if (std.mem.eql(u8, m, mm)) return true;
    }
    return false;
}

pub fn declaredEarlier(self: *Codegen, prev: []*Node, name: []const u8) bool {
    _ = self;
    for (prev) |s| {
        if (s.kind == .assign and s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) return true;
    }
    return false;
}

/// How far this declaration of `name` reaches: up to the next assignment
/// that rebinds the name to another type (`Node.rebinds`, set by the
/// monomorphizer), where the name becomes another variable. The number of
/// statements of `rest` that still belong to this declaration.
pub fn bindingExtent(self: *Codegen, rest: []*Node, name: []const u8) usize {
    _ = self;
    for (rest, 0..) |s, i| {
        if (s.kind != .assign or s.data.assign.target_node != null) continue;
        if (std.mem.eql(u8, s.data.assign.target, name) and s.rebinds) return i;
    }
    return rest.len;
}

/// Whether a walrus anywhere in `n` (not in a nested function) binds `name`
/// (`[total := total + v for v in xs]` rebinds `total`).
fn walrusBinds(n: *Node, name: []const u8) bool {
    const W = struct {
        name: []const u8,
        found: bool = false,
        fn visit(wv: *@This(), m: *Node) void {
            if (wv.found or m.kind == .function_def or m.kind == .lambda_expr or m.kind == .class_def) return;
            if (m.kind == .walrus_expr and std.mem.eql(u8, m.data.walrus_expr.name, wv.name)) {
                wv.found = true;
                return;
            }
            ast.forEachChild(m, wv, visit);
        }
    };
    var wv = W{ .name = name };
    wv.visit(n);
    return wv.found;
}

pub fn assignedLater(self: *Codegen, rest: []*Node, name: []const u8) bool {
    for (rest) |s| {
        if (walrusBinds(s, name)) return true;
        if (s.kind == .assign and s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) return true;
        if (s.kind == .aug_assign and s.data.aug_assign.target_node == null and std.mem.eql(u8, s.data.aug_assign.target, name)) return true;
        // `v, ok = f(...)` también reata cada nombre de la izquierda.
        if (s.kind == .tuple_unpack) {
            for (s.data.tuple_unpack.targets) |t| {
                if (std.mem.eql(u8, t, name)) return true;
            }
        }
        // assignments inside nested control flow also count as mutation
        switch (s.kind) {
            .if_stmt => {
                if (self.assignedLater(s.data.if_stmt.then_body, name)) return true;
                if (s.data.if_stmt.else_body) |eb| {
                    if (self.assignedLater(eb, name)) return true;
                }
            },
            .while_stmt => if (self.assignedLater(s.data.while_stmt.body, name)) return true,
            .for_stmt => {
                // La variable de un `for` es una asignación en Python: tras
                // el bucle conserva el último valor, así que el nombre no
                // puede declararse `const`.
                if (std.mem.eql(u8, s.data.for_stmt.var_name, name)) return true;
                if (self.assignedLater(s.data.for_stmt.body, name)) return true;
            },
            .try_stmt => {
                const t = s.data.try_stmt;
                if (self.assignedLater(t.body, name)) return true;
                if (t.handlers.len == 0) if (t.except_body) |eb| if (self.assignedLater(eb, name)) return true;
                for (t.handlers) |h| if (self.assignedLater(h.body, name)) return true;
                if (t.orelse_body) |ob| if (self.assignedLater(ob, name)) return true;
                if (t.finally_body) |fb| if (self.assignedLater(fb, name)) return true;
            },
            .with_stmt => {
                // `with ... as name` también asigna el nombre.
                for (s.data.with_stmt.items) |item| {
                    if (item.var_name) |vn| if (std.mem.eql(u8, vn, name)) return true;
                }
                if (self.assignedLater(s.data.with_stmt.body, name)) return true;
            },
            else => {},
        }
    }
    return false;
}

/// Escape analysis for the induction variable of a `for v in range(...)`
/// loop. Returns true when `name` appears in any position that requires the
/// boxed arbitrary-precision `ZyInt` representation, meaning it is NOT safe
/// to expose the loop variable as a native i64 counter. When this returns
/// false the variable is used only in positions a native i64 can represent
/// (arithmetic +,-,*,//,%, comparisons, and integer index expressions), so
/// the codegen can bind it directly to the native counter and skip the
/// per-iteration `ZyInt.fromI64`, producing native-speed loop bodies while
/// preserving Python semantics for every other case.
///
/// Conservative by construction: any position whose Zig lowering consumes a
/// `ZyInt` (call arguments, `return`, collection elements, `**`, captures in
/// lambdas/comprehensions, assignment to another variable) is treated as an
/// escape, so a `false` result is always sound.
pub fn loopVarEscapesBlock(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |s| {
        if (self.loopVarEscapesStmt(s, name)) return true;
    }
    return false;
}

pub fn loopVarEscapesStmt(self: *Codegen, s: *Node, name: []const u8) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            // Writing the value into an indexed/attribute target lowers the
            // value through a boxed setter, so a read there escapes.
            if (a.target_node) |tn| {
                // The index expression itself is a native-safe read; only the
                // value side can escape.
                if (tn.kind == .index) {
                    // The container may itself be an indexing chain
                    // (`c[i][j] = v`): its reads are index positions too.
                    if (self.loopVarEscapesExpr(tn.data.index.target, name, true)) return true;
                    if (self.loopVarEscapesExpr(tn.data.index.index, name, false)) return true;
                } else if (self.exprReadsName(tn, name)) return true;
                return self.loopVarEscapesExpr(a.value, name, true);
            }
            // Plain `x = <expr>`: the value flows into another variable. If
            // the expr reads our loop var it would need to materialize a
            // ZyInt for the assignment target, so treat a read as escape —
            // unless the target is a promoted native-i128 accumulator, which
            // consumes its value natively (`__zy_as_i128`).
            // A machine integer of 64 bits (`fold_a: i64`) takes a native
            // counter as it is, too.
            const machine_target = if (self.typeOf(s)) |t| t.kind == .int and !t.int.boxed and t.int.bits == 64 else false;
            const native_target = self.isI128Acc(a.target) or machine_target;
            return self.loopVarEscapesExpr(a.value, name, !native_target);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target_node) |tn| {
                if (tn.kind == .index) {
                    if (self.loopVarEscapesExpr(tn.data.index.target, name, true)) return true;
                    if (self.loopVarEscapesExpr(tn.data.index.index, name, false)) return true;
                } else if (self.exprReadsName(tn, name)) return true;
            }
            // `acc += <expr>` where `acc` is a promoted native-i128
            // accumulator consumes the rhs as a native i128 (`__zy_as_i128`),
            // not as a ZyInt, so a read of the loop var there does not escape.
            const native_target = a.target_node == null and self.isI128Acc(a.target);
            // `x += e` / `x -= e` / `x *= e` on a boxed-int local lowers to
            // `ZyInt.iadd(&x, <e as ZyInt>)` (or a boxed binary op), which
            // boxes a native operand at the boundary (`emitAsZyInt`).
            const boxed_target = a.target_node == null and
                (a.op == .add or a.op == .sub or a.op == .mul) and
                typeIsBoxedInt(self.typeOf(s));
            return self.loopVarEscapesExpr(a.value, name, !(native_target or boxed_target));
        },
        .return_stmt => {
            // As a value stored (`x = <expr>`): arithmetic on the counter
            // consumes it natively; the counter itself returned as a Python
            // int is boxed, as a machine integer of 64 bits it is not.
            if (s.data.return_stmt.value) |v| {
                const machine_ret = if (self.cur_ret_type) |t| t.kind == .int and !t.int.boxed and t.int.bits == 64 else false;
                return self.loopVarEscapesExpr(v, name, !machine_ret);
            }
            return false;
        },
        .expr_stmt => return self.loopVarEscapesExpr(s.data.expr_stmt.expr, name, false),
        .assert_stmt => {
            if (self.loopVarEscapesExpr(s.data.assert_stmt.cond, name, false)) return true;
            if (s.data.assert_stmt.msg) |m| return self.exprReadsName(m, name);
            return false;
        },
        .if_stmt => {
            if (self.loopVarEscapesExpr(s.data.if_stmt.cond, name, false)) return true;
            if (self.loopVarEscapesBlock(s.data.if_stmt.then_body, name)) return true;
            if (s.data.if_stmt.else_body) |eb| {
                if (self.loopVarEscapesBlock(eb, name)) return true;
            }
            return false;
        },
        .while_stmt => {
            if (self.loopVarEscapesExpr(s.data.while_stmt.cond, name, false)) return true;
            return self.loopVarEscapesBlock(s.data.while_stmt.body, name);
        },
        .for_stmt => {
            // A read in the iterable (e.g. `range(i)`) is a native-safe read.
            if (self.loopVarEscapesExpr(s.data.for_stmt.iter, name, false)) return true;
            return self.loopVarEscapesBlock(s.data.for_stmt.body, name);
        },
        // Any other statement kind that can read the name is treated as an
        // escape to stay sound (e.g. raise, yield, with, tuple unpack).
        else => return self.stmtReadsName(s, name),
    }
}

pub fn loopVarEscapesExpr(self: *Codegen, e: *Node, name: []const u8, boxed_pos: bool) bool {
    switch (e.kind) {
        .identifier => return boxed_pos and std.mem.eql(u8, e.data.identifier.name, name),
        .binary_op => {
            const b = e.data.binary_op;
            // `**` con floats consume los dos operandos como f64
            // (`emitAsF64` convierte un entero nativo directamente).
            if (expr.isFloatPow(self, b)) {
                return self.loopVarEscapesExpr(b.left, name, false) or
                    self.loopVarEscapesExpr(b.right, name, false);
            }
            // `**` lowers to ZyInt.powi which needs boxed operands.
            if (b.op == .pow) {
                return self.exprReadsName(b.left, name) or self.exprReadsName(b.right, name);
            }
            // Comparisons yield bool; their operands are consumed natively.
            const cmp = switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge => true,
                else => false,
            };
            // Arithmetic propagates the surrounding boxed-ness; comparisons
            // consume operands natively (native i64 compare is fine). True
            // division, and `+ - *` with a float operand, consume their
            // operands as f64 (`emitAsF64` converts native ints directly).
            const lf = if (self.typeOf(b.left)) |t| t.kind == .float else false;
            const rf = if (self.typeOf(b.right)) |t| t.kind == .float else false;
            const as_float = b.op == .div or ((b.op == .add or b.op == .sub or b.op == .mul) and (lf or rf));
            // Integer `+ - * // %` consumes its operands either natively
            // (and boxes a native result, see expr.emitBinary) or through
            // `emitAsZyInt`, which boxes a native operand.
            const li = if (self.typeOf(b.left)) |t| t.kind == .int else false;
            const ri = if (self.typeOf(b.right)) |t| t.kind == .int else false;
            // (So do `& | ^` and a shift: its count is read as a number.)
            const int_arith = li and ri and switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => true,
                else => false,
            };
            const child_boxed = if (cmp or as_float or int_arith) false else boxed_pos;
            // `in`/`not in` need a boxed element unless testing a native-int set.
            if (b.op == .in or b.op == .not_in) {
                if (self.nodeIsNativeIntSet(b.right) and !self.exprReadsName(b.right, name)) {
                    return self.loopVarEscapesExpr(b.left, name, false);
                }
                return self.exprReadsName(b.left, name) or self.exprReadsName(b.right, name);
            }
            return self.loopVarEscapesExpr(b.left, name, child_boxed) or
                self.loopVarEscapesExpr(b.right, name, child_boxed);
        },
        .unary_op => {
            const u = e.data.unary_op;
            // Negation/bit-not of a native int stays native.
            return self.loopVarEscapesExpr(u.operand, name, boxed_pos);
        },
        .index => {
            // `a[i]`: the index is consumed as a native i64 (emitAsI64).
            // The container is a value position, but may itself be an
            // indexing chain (`a[i][k]`) whose indices are native too.
            if (self.loopVarEscapesExpr(e.data.index.target, name, true)) return true;
            return self.loopVarEscapesExpr(e.data.index.index, name, false);
        },
        .chained_cmp => {
            // Chained comparisons compare natively.
            for (e.data.chained_cmp.operands) |op| {
                if (self.loopVarEscapesExpr(op, name, false)) return true;
            }
            return false;
        },
        .if_expr => {
            const ie = e.data.if_expr;
            if (self.loopVarEscapesExpr(ie.cond, name, false)) return true;
            return self.loopVarEscapesExpr(ie.then_val, name, boxed_pos) or
                self.loopVarEscapesExpr(ie.else_val, name, boxed_pos);
        },
        .walrus_expr => {
            // Binding into a named variable: the bound value escapes.
            return self.exprReadsName(e.data.walrus_expr.value, name);
        },
        .list_comp, .set_comp, .dict_comp => {
            // A comprehension's parts are ordinary expression positions;
            // its own loop variables shadow ours (then a read is not ours
            // to lower, so stay conservative).
            const cls = switch (e.kind) {
                .list_comp => e.data.list_comp.clauses,
                .set_comp => e.data.set_comp.clauses,
                else => e.data.dict_comp.clauses,
            };
            for (cls) |cl| {
                if (std.mem.eql(u8, cl.var_name, name)) return self.exprReadsName(e, name);
                if (self.loopVarEscapesExpr(cl.iter, name, false)) return true;
                if (cl.cond) |cnd| if (self.loopVarEscapesExpr(cnd, name, false)) return true;
            }
            switch (e.kind) {
                .list_comp => return self.loopVarEscapesExpr(e.data.list_comp.element, name, true),
                .set_comp => return self.loopVarEscapesExpr(e.data.set_comp.element, name, true),
                else => return self.loopVarEscapesExpr(e.data.dict_comp.key, name, true) or
                    self.loopVarEscapesExpr(e.data.dict_comp.value, name, true),
            }
        },
        .call => {
            // `xs.append(e)` on a native int list consumes `e` as an i64
            // (`emitAsI64`), which lowers native expressions directly.
            const c = e.data.call;
            if (c.callee.kind == .member and self.nodeIsNativeIntList(c.callee.data.member.target) and
                std.mem.eql(u8, c.callee.data.member.name, "append") and c.args.len == 1 and
                c.kwargs.len == 0 and c.star_args == null)
            {
                return self.loopVarEscapesExpr(c.args[0], name, false);
            }
            if (c.callee.kind == .member and self.nodeIsNativeIntSet(c.callee.data.member.target) and
                (std.mem.eql(u8, c.callee.data.member.name, "add") or
                    std.mem.eql(u8, c.callee.data.member.name, "discard") or
                    std.mem.eql(u8, c.callee.data.member.name, "remove")) and
                c.args.len == 1 and c.kwargs.len == 0 and c.star_args == null)
            {
                return self.loopVarEscapesExpr(c.args[0], name, false);
            }
            if (c.star_args != null or c.star_kwargs != null) return self.exprReadsName(e, name);
            // Una función de enteros con clon nativo (fastint.zig): sus
            // argumentos enteros entran nativos (`__zy_fastcall`) o, si
            // alguno no lo es, en caja (`emitAsZyInt` encaja un nativo).
            if (self.fastCallable(c)) {
                for (c.args) |a| if (self.loopVarEscapesExpr(a, name, false)) return true;
                return false;
            }
            // `float(x)` converts any integer (`__zy_float` is generic).
            // (And `wrap(T, v)`: the low bits of any integer.)
            const float_call = c.callee.kind == .identifier and
                ((std.mem.eql(u8, c.callee.data.identifier.name, "float") and c.args.len == 1) or
                    std.mem.eql(u8, c.callee.data.identifier.name, "__zy_ll_wrap"));
            // Arguments and a method receiver are value positions: a bare
            // counter there needs a ZyInt, while arithmetic over it is boxed
            // by emitBinary and indexing reads it natively.
            switch (c.callee.kind) {
                .identifier => {},
                .member => if (self.loopVarEscapesExpr(c.callee.data.member.target, name, true)) return true,
                else => if (self.exprReadsName(c.callee, name)) return true,
            }
            for (c.args) |a| if (self.loopVarEscapesExpr(a, name, !float_call)) return true;
            for (c.kwargs) |kw| if (self.loopVarEscapesExpr(kw.value, name, true)) return true;
            return false;
        },
        // Everything else (call, member, collections, fstring, lambda,
        // comprehensions, slice, etc.) is treated as an escape if it reads
        // the name, because those positions consume a ZyInt.
        else => return self.exprReadsName(e, name),
    }
}

pub fn blockUsesNameAfter(self: *Codegen, rest: []*Node, name: []const u8) bool {
    for (rest) |s| {
        if (self.stmtReadsName(s, name)) return true;
    }
    return false;
}

/// Every name a body mentions anywhere (or `all`: it reads every variable,
/// `locals()`, `eval`): more than `blockUsesName` finds in it, never less.
/// A name not among them is not used there, without walking the body for
/// that name.
pub const Mentions = struct {
    names: std.StringHashMapUnmanaged(void) = .empty,
    all: bool = false,
};

pub fn bodyMentions(a: std.mem.Allocator, body: []*Node) std.mem.Allocator.Error!Mentions {
    const V = struct {
        a: std.mem.Allocator,
        m: Mentions = .{},
        err: ?std.mem.Allocator.Error = null,
        fn add(v: *@This(), name: []const u8) void {
            v.m.names.put(v.a, name, {}) catch |e| {
                v.err = e;
            };
        }
        fn visit(v: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => v.add(n.data.identifier.name),
                .aug_assign => v.add(n.data.aug_assign.target),
                // (`except name:` names it in a text.)
                .try_stmt => for (n.data.try_stmt.handlers) |h| for (h.types) |tn| v.add(tn),
                .call => {
                    const c = n.data.call;
                    // (`super().m()` reads `self`; see `exprReadsName`.)
                    if (c.callee.kind == .member and isSuperCallNode(c.callee.data.member.target)) v.add("self");
                    if (c.callee.kind == .identifier) {
                        const f = c.callee.data.identifier.name;
                        if ((c.args.len == 0 and (std.mem.eql(u8, f, "locals") or std.mem.eql(u8, f, "globals"))) or
                            std.mem.eql(u8, f, "eval") or std.mem.eql(u8, f, "exec")) v.m.all = true;
                    }
                },
                else => {},
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .a = a };
    for (body) |st| V.visit(&v, st);
    if (v.err) |e| return e;
    return v.m;
}

pub fn blockUsesName(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |s| {
        if (self.stmtReadsName(s, name)) return true;
    }
    return false;
}

pub fn stmtReadsName(self: *Codegen, s: *Node, name: []const u8) bool {
    switch (s.kind) {
        .assign => {
            if (s.data.assign.target_node) |tn| {
                if (self.exprReadsName(tn, name)) return true;
            }
            return self.exprReadsName(s.data.assign.value, name);
        },
        .aug_assign => {
            // `x += v` reads x as well as v.
            const a = s.data.aug_assign;
            if (a.target_node) |tn| {
                if (self.exprReadsName(tn, name)) return true;
            } else if (std.mem.eql(u8, a.target, name)) {
                return true;
            }
            return self.exprReadsName(a.value, name);
        },
        .assert_stmt => {
            if (self.exprReadsName(s.data.assert_stmt.cond, name)) return true;
            if (s.data.assert_stmt.msg) |m| return self.exprReadsName(m, name);
            return false;
        },
        .return_stmt => {
            if (s.data.return_stmt.value) |v| return self.exprReadsName(v, name);
            return false;
        },
        .expr_stmt => return self.exprReadsName(s.data.expr_stmt.expr, name),
        .if_stmt => {
            if (self.exprReadsName(s.data.if_stmt.cond, name)) return true;
            if (self.blockUsesName(s.data.if_stmt.then_body, name)) return true;
            if (s.data.if_stmt.else_body) |eb| {
                if (self.blockUsesName(eb, name)) return true;
            }
            return false;
        },
        .while_stmt => {
            if (self.exprReadsName(s.data.while_stmt.cond, name)) return true;
            return self.blockUsesName(s.data.while_stmt.body, name);
        },
        .for_stmt => {
            if (self.exprReadsName(s.data.for_stmt.iter, name)) return true;
            return self.blockUsesName(s.data.for_stmt.body, name);
        },
        .try_stmt => {
            const t = s.data.try_stmt;
            if (self.blockUsesName(t.body, name)) return true;
            // `except name:` reads it (an alias or a variable holding the
            // classes, matched by value: exceptions.zig).
            for (t.handlers) |h| for (h.types) |tn| if (std.mem.eql(u8, tn, name)) return true;
            for (t.handlers) |h| if (self.blockUsesName(h.body, name)) return true;
            if (t.orelse_body) |ob| if (self.blockUsesName(ob, name)) return true;
            if (t.finally_body) |fb| if (self.blockUsesName(fb, name)) return true;
            return false;
        },
        .raise_stmt => {
            if (s.data.raise_stmt.value) |v| if (self.exprReadsName(v, name)) return true;
            if (s.data.raise_stmt.cause) |c| return self.exprReadsName(c, name);
            return false;
        },
        .tuple_unpack => return self.exprReadsName(s.data.tuple_unpack.value, name),
        .del_stmt => return self.exprReadsName(s.data.del_stmt.target, name),
        .with_stmt => {
            for (s.data.with_stmt.items) |item| {
                if (self.exprReadsName(item.expr, name)) return true;
            }
            return self.blockUsesName(s.data.with_stmt.body, name);
        },
        .match_stmt => {
            const mt = s.data.match_stmt;
            if (self.exprReadsName(mt.subject, name)) return true;
            for (mt.cases) |c| {
                if (c.guard) |g| if (self.exprReadsName(g, name)) return true;
                if (self.blockUsesName(c.body, name)) return true;
            }
            return false;
        },
        .function_def => {
            // A nested `def` captures enclosing variables. The name counts
            // as used if the nested body reads it and the nested def does
            // not shadow it with one of its own parameters.
            const fd = s.data.function_def;
            // Its defaults are read out here (`def write(s, output=output)`).
            for (fd.params) |p| if (p.default) |d| {
                if (self.exprReadsName(d, name)) return true;
            };
            for (fd.params) |p| {
                if (std.mem.eql(u8, p.name, name)) return false;
            }
            return self.blockUsesName(fd.body, name);
        },
        else => return false,
    }
}

pub fn exprUsesName(self: *Codegen, e: *Node, name: []const u8) bool {
    return self.exprReadsName(e, name);
}

pub fn exprReadsName(self: *Codegen, e: *Node, name: []const u8) bool {
    switch (e.kind) {
        .identifier => return std.mem.eql(u8, e.data.identifier.name, name),
        .binary_op => return self.exprReadsName(e.data.binary_op.left, name) or self.exprReadsName(e.data.binary_op.right, name),
        .unary_op => return self.exprReadsName(e.data.unary_op.operand, name),
        .call => {
            // A `super().m(...)` call is lowered to a call that passes `self`,
            // so treat it as reading `self` even though the AST has no explicit
            // `self` reference.
            if (std.mem.eql(u8, name, "self") and e.data.call.callee.kind == .member and
                isSuperCallNode(e.data.call.callee.data.member.target)) return true;
            // `locals()` / `globals()` leen todas las variables (reflect.zig).
            if (e.data.call.callee.kind == .identifier and
                ((e.data.call.args.len == 0 and
                    (std.mem.eql(u8, e.data.call.callee.data.identifier.name, "locals") or
                        std.mem.eql(u8, e.data.call.callee.data.identifier.name, "globals"))) or
                    std.mem.eql(u8, e.data.call.callee.data.identifier.name, "eval") or
                    std.mem.eql(u8, e.data.call.callee.data.identifier.name, "exec"))) return true;
            if (self.exprReadsName(e.data.call.callee, name)) return true;
            for (e.data.call.args) |arg| {
                if (self.exprReadsName(arg, name)) return true;
            }
            // Also check *args and **kwargs unpacking expressions.
            if (e.data.call.star_args) |sa| {
                if (self.exprReadsName(sa, name)) return true;
            }
            if (e.data.call.star_kwargs) |sk| {
                if (self.exprReadsName(sk, name)) return true;
            }
            for (e.data.call.kwargs) |kw| {
                if (self.exprReadsName(kw.value, name)) return true;
            }
            return false;
        },
        .index => return self.exprReadsName(e.data.index.target, name) or self.exprReadsName(e.data.index.index, name),
        .slice => {
            const s = e.data.slice;
            if (self.exprReadsName(s.target, name)) return true;
            if (s.lower) |l| if (self.exprReadsName(l, name)) return true;
            if (s.upper) |u| if (self.exprReadsName(u, name)) return true;
            if (s.step) |st| if (self.exprReadsName(st, name)) return true;
            return false;
        },
        .member => return self.exprReadsName(e.data.member.target, name),
        .star_expr => return self.exprReadsName(e.data.star_expr.value, name),
        .list => {
            for (e.data.list.elements) |el| {
                if (self.exprReadsName(el, name)) return true;
            }
            return false;
        },
        .tuple => {
            for (e.data.tuple.elements) |el| {
                if (self.exprReadsName(el, name)) return true;
            }
            return false;
        },
        .dict => {
            for (e.data.dict.entries) |en| {
                if (self.exprReadsName(en.key, name)) return true;
                if (self.exprReadsName(en.value, name)) return true;
            }
            return false;
        },
        .set => {
            for (e.data.set.elements) |el| {
                if (self.exprReadsName(el, name)) return true;
            }
            return false;
        },
        .lambda_expr => {
            // Its defaults are read where it is made (`lambda x=i: x`).
            for (e.data.lambda_expr.params) |p| if (p.default) |d| {
                if (self.exprReadsName(d, name)) return true;
            };
            // A name read inside a lambda body counts as a use unless the
            // lambda shadows it with one of its own parameters.
            for (e.data.lambda_expr.params) |p| {
                if (std.mem.eql(u8, p.name, name)) return false;
            }
            return self.exprReadsName(e.data.lambda_expr.body, name);
        },
        .if_expr => {
            const ie = e.data.if_expr;
            return self.exprReadsName(ie.cond, name) or
                self.exprReadsName(ie.then_val, name) or
                self.exprReadsName(ie.else_val, name);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |op| {
                if (self.exprReadsName(op, name)) return true;
            }
            return false;
        },
        .walrus_expr => return self.exprReadsName(e.data.walrus_expr.value, name),
        .list_comp, .set_comp => {
            const comp = if (e.kind == .list_comp) e.data.list_comp else e.data.set_comp;
            for (comp.clauses) |cl| {
                if (self.exprReadsName(cl.iter, name)) return true;
                if (cl.cond) |cnd| if (self.exprReadsName(cnd, name)) return true;
            }
            return self.exprReadsName(comp.element, name);
        },
        .dict_comp => {
            const comp = e.data.dict_comp;
            for (comp.clauses) |cl| {
                if (self.exprReadsName(cl.iter, name)) return true;
                if (cl.cond) |cnd| if (self.exprReadsName(cnd, name)) return true;
            }
            return self.exprReadsName(comp.key, name) or self.exprReadsName(comp.value, name);
        },
        .fstring => {
            for (e.data.fstring.parts) |part| {
                if (self.exprReadsName(part, name)) return true;
                if (part.format_spec_node) |sn| if (self.exprReadsName(sn, name)) return true;
            }
            return false;
        },
        // (What a generator gives: `yield NeedMoreData` reads the name.)
        .yield_expr => return if (e.data.yield_expr.value) |v| self.exprReadsName(v, name) else false,
        else => return false,
    }
}
