//! Native integers: i128 accumulators, native-int lists and sets, the
//! native (i64) clone of integer functions and the bit-width analysis
//! that proves a value fits.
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
const retTypeName = Codegen.retTypeName;
const paramTypeName = Codegen.paramTypeName;
const returnsSelfByValue = Codegen.returnsSelfByValue;
const declTypeName = Codegen.declTypeName;
const emitStmt = Codegen.emitStmt;
const emitBlock = Codegen.emitBlock;
const emitBlockWithGlobals = Codegen.emitBlockWithGlobals;
const collectGlobalNames = Codegen.collectGlobalNames;
const putDeclaredGlobals = Codegen.putDeclaredGlobals;
const collectionMutatedLater = Codegen.collectionMutatedLater;
const stmtMutatesCollection = Codegen.stmtMutatesCollection;
const exprMutatesCollection = Codegen.exprMutatesCollection;
const declaredEarlier = Codegen.declaredEarlier;
const bindingExtent = Codegen.bindingExtent;
const assignedLater = Codegen.assignedLater;
const loopVarEscapesBlock = Codegen.loopVarEscapesBlock;
const loopVarEscapesStmt = Codegen.loopVarEscapesStmt;
const loopVarEscapesExpr = Codegen.loopVarEscapesExpr;
const native_iv_bits = Codegen.native_iv_bits;
const blockUsesNameAfter = Codegen.blockUsesNameAfter;
const blockUsesName = Codegen.blockUsesName;
const stmtReadsName = Codegen.stmtReadsName;
const exprUsesName = Codegen.exprUsesName;
const exprReadsName = Codegen.exprReadsName;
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

/// Returns true if `name` is currently a promoted native-i128 accumulator.
pub fn isI128Acc(self: *Codegen, name: []const u8) bool {
    const set = self.i128_accs orelse return false;
    return set.contains(name);
}

/// True if the named `list` local is unboxed (stores native `i64` elements).
pub fn isNativeIntList(self: *Codegen, name: []const u8) bool {
    const set = self.native_int_lists orelse return false;
    return set.contains(name);
}

/// True if `node` is a direct identifier read of an unboxed native-int list.
pub fn nodeIsNativeIntList(self: *Codegen, node: *Node) bool {
    return node.kind == .identifier and self.isNativeIntList(node.data.identifier.name);
}

/// True if the named `set` local is unboxed (stores native `i64` elements).
pub fn isNativeIntSet(self: *Codegen, name: []const u8) bool {
    const set = self.native_int_sets orelse return false;
    return set.contains(name);
}

/// True if `node` is a direct identifier read of an unboxed native-int set.
pub fn nodeIsNativeIntSet(self: *Codegen, node: *Node) bool {
    return node.kind == .identifier and self.isNativeIntSet(node.data.identifier.name);
}

/// Emit a list literal as a growable `ZyList(i64)` with native i64 elements
/// (the unboxed counterpart of `coll.emitList`). Used for native-int lists.
pub fn emitNativeIntList(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const list = node.data.list;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__lblk{d}: {{ var __lst{d} = ZyList(i64).init(); ", .{ n, n });
    for (list.elements) |e| {
        try self.w("__lst{d}.append(", .{n});
        try self.emitAsI64(e, scope);
        try self.ws("); ");
    }
    try self.w("_ = &__lst{d}; break :__lblk{d} __lst{d}; }}", .{ n, n, n });
}

/// Emit a set literal as a `ZySet(i64)` with native i64 elements (the
/// unboxed counterpart of `coll.emitSetLiteral`). Used for native-int sets.
pub fn emitNativeIntSet(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const set = node.data.set;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__sblk{d}: {{ var __set{d} = ZySet(i64).init(); ", .{ n, n });
    for (set.elements) |e| {
        try self.w("__set{d}.add(", .{n});
        try self.emitAsI64(e, scope);
        try self.ws("); ");
    }
    try self.w("_ = &__set{d}; break :__sblk{d} __set{d}; }}", .{ n, n, n });
}

/// True if `e` is emitted as a native i128 value, i.e. it reads a promoted
/// i128 accumulator directly or through integer arithmetic. Such values must
/// be boxed (`__zy_zint`) when crossing into a ZyInt context (e.g. `return`).
pub fn exprIsNativeI128(self: *Codegen, e: *Node) bool {
    switch (e.kind) {
        .identifier => return self.isI128Acc(e.data.identifier.name),
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod => return self.exprIsNativeI128(b.left) or self.exprIsNativeI128(b.right),
                else => return false,
            }
        },
        .unary_op => return e.data.unary_op.op == .neg and self.exprIsNativeI128(e.data.unary_op.operand),
        .if_expr => return self.exprIsNativeI128(e.data.if_expr.then_val) or self.exprIsNativeI128(e.data.if_expr.else_val),
        else => return false,
    }
}

/// Populate `out` with the names of boxed-int local variables in `body` that
/// are safe to lower to a native `i128` register accumulator. A candidate
/// must (1) be a plain variable first assigned an integer-typed value at the
/// top level of `body`, and (2) appear everywhere else only in i128-safe
/// positions: as the target of `+=`/`-=`/`*=`, in comparisons/conditions, or
/// as a direct `return` value. Any other use (call argument, collection
/// element, index, attribute, lambda/comprehension capture, plain
/// reassignment, `**`, etc.) disqualifies it, keeping arbitrary-precision
/// semantics everywhere the optimization cannot prove they are unneeded.
pub fn collectI128Accumulators(self: *Codegen, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
    for (body) |stmt| {
        if (stmt.kind != .assign) continue;
        const a = stmt.data.assign;
        if (a.target_node != null or a.target.len == 0) continue;
        const vt = self.typeOf(a.value);
        if (!typeIsBoxedInt(vt)) continue;
        // The initializer must itself be i128-safe (no escape via the value).
        if (self.exprEscapesI128(a.value, a.target)) continue;
        // Every other statement in the body must use `name` safely.
        if (self.blockI128Safe(body, a.target)) {
            try out.put(a.target, {});
        }
    }
}

pub fn blockI128Safe(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |s| {
        if (!self.stmtI128Safe(s, name)) return false;
    }
    return true;
}

pub fn stmtI128Safe(self: *Codegen, s: *Node, name: []const u8) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            // A plain re-assignment `name = expr` is allowed only if the
            // value is i128-safe; assigning to an indexed/attr target that
            // reads `name` is treated through the value/target check.
            if (a.target_node) |tn| {
                if (self.exprReadsName(tn, name)) return false;
                return !self.exprEscapesI128(a.value, name);
            }
            if (std.mem.eql(u8, a.target, name)) {
                return !self.exprEscapesI128(a.value, name);
            }
            return !self.exprEscapesI128(a.value, name);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            // `name <op>= v`: ops that stay within integer arithmetic are
            // safe; the rhs must not let `name` escape.
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                switch (a.op) {
                    .add, .sub, .mul => {},
                    else => return false,
                }
                return !self.exprEscapesI128(a.value, name);
            }
            // `name` used inside another variable's aug-assign target/value.
            if (a.target_node) |tn| {
                if (self.exprReadsName(tn, name)) return false;
            }
            return !self.exprEscapesI128(a.value, name);
        },
        .return_stmt => {
            // Returning the accumulator directly is fine (it is converted
            // back to a ZyInt at the boundary). Reading it inside a larger
            // expression is also i128-safe per exprEscapesI128.
            if (s.data.return_stmt.value) |v| return !self.exprEscapesI128(v, name);
            return true;
        },
        .expr_stmt => return !self.exprEscapesI128(s.data.expr_stmt.expr, name),
        .assert_stmt => {
            const as = s.data.assert_stmt;
            if (self.exprEscapesI128(as.cond, name)) return false;
            if (as.msg) |m| if (self.exprReadsName(m, name)) return false;
            return true;
        },
        .if_stmt => {
            const f = s.data.if_stmt;
            if (self.exprEscapesI128(f.cond, name)) return false;
            if (!self.blockI128Safe(f.then_body, name)) return false;
            if (f.else_body) |eb| if (!self.blockI128Safe(eb, name)) return false;
            return true;
        },
        .while_stmt => {
            const wl = s.data.while_stmt;
            if (self.exprEscapesI128(wl.cond, name)) return false;
            return self.blockI128Safe(wl.body, name);
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (self.exprEscapesI128(f.iter, name)) return false;
            return self.blockI128Safe(f.body, name);
        },
        else => return !self.stmtReadsName(s, name),
    }
}

/// True if a read of `name` anywhere in `e` would require a boxed ZyInt
/// (i.e. the value escapes the native-i128 domain). Comparisons, integer
/// arithmetic (+,-,*), parenthesized/conditional sub-expressions and integer
/// index positions keep it native; anything else escapes.
pub fn exprEscapesI128(self: *Codegen, e: *Node, name: []const u8) bool {
    switch (e.kind) {
        .identifier => return false, // a bare read is fine; callers gate escapes
        .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return false,
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .eq, .neq, .lt, .gt, .le, .ge => {
                    return self.exprEscapesI128(b.left, name) or self.exprEscapesI128(b.right, name);
                },
                // floordiv/mod are integer ops but Python floor semantics on
                // i128 match @divFloor/@mod, so they stay native too.
                .floordiv, .mod => {
                    return self.exprEscapesI128(b.left, name) or self.exprEscapesI128(b.right, name);
                },
                // pow, div (float), bit ops, in/is: route through ZyInt.
                else => return self.exprReadsName(b.left, name) or self.exprReadsName(b.right, name),
            }
        },
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op == .neg) return self.exprEscapesI128(u.operand, name);
            return self.exprReadsName(u.operand, name);
        },
        .if_expr => {
            const ie = e.data.if_expr;
            if (self.exprEscapesI128(ie.cond, name)) return true;
            return self.exprEscapesI128(ie.then_val, name) or self.exprEscapesI128(ie.else_val, name);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |op| {
                if (self.exprEscapesI128(op, name)) return true;
            }
            return false;
        },
        .index => {
            // `a[name]` consumes name as a native index; `name[..]` (name as
            // the indexed container) is impossible for an int, so any read of
            // name in the target escapes.
            if (self.exprReadsName(e.data.index.target, name)) return true;
            return false; // index position is native-safe
        },
        // Any other expression form that reads the name needs a ZyInt.
        else => return self.exprReadsName(e, name),
    }
}

/// Walk an expression. `boxed_pos` is true when the *result* of this
/// expression position is consumed in a context that needs a ZyInt. A read
/// of `name` in such a position is an escape.
/// ¿Es `c` una llamada a una función de enteros con clon nativo `__zf`
/// (fastint.zig), que devuelve un entero y recibe solo enteros?
pub fn fastCallable(self: *Codegen, c: ast.Call) bool {
    const ff = self.fast_funcs orelse return false;
    if (c.callee.kind != .identifier or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
    const nm = c.callee.data.identifier.name;
    if (!ff.contains(nm)) return false;
    for (self.m.instances.items) |inst| {
        if (!std.mem.eql(u8, inst.mangled_name, nm)) continue;
        if (!(inst.ret.kind == .int and inst.ret.int.boxed)) return false;
        if (inst.params.len != c.args.len) return false;
        for (c.args) |a| {
            const t = self.typeOf(a) orelse return false;
            if (t.kind != .int) return false;
        }
        return true;
    }
    return false;
}

/// Upper bound on log2|v| for a native-capable expression, given every
/// native counter satisfies |v| < 2^Codegen.iv_bits.
pub fn nativeBits(e: *Node) u32 {
    switch (e.kind) {
        .identifier => return Codegen.iv_bits,
        .int_literal => {
            const v = e.data.int_literal.value;
            const mag: u128 = @intCast(if (v < 0) -v else v);
            return 128 - @as(u32, @clz(mag));
        },
        .binary_op => {
            const b = e.data.binary_op;
            const l = nativeBits(b.left);
            const r = nativeBits(b.right);
            return switch (b.op) {
                .add, .sub => @max(l, r) + 1,
                .mul => l + r,
                // |a // b| <= |a| and |a % b| < |b| for nonzero integer b.
                // Entre un literal k >= 2, |a // k| < 2^(l - log2 k).
                // (un bit de margen: `-1 // 2` es -1).
                .floordiv => if (b.right.kind == .int_literal and b.right.data.int_literal.value >= 2)
                    @min(l, (l -| (r - 1)) + 1)
                else
                    l,
                .mod => r,
                // (Two's complement: no wider than the wider operand.)
                .bit_and, .bit_or, .bit_xor => @max(l, r),
                else => 128,
            };
        },
        .unary_op => return nativeBits(e.data.unary_op.operand),
        else => return 128,
    }
}

/// Cada subexpresión cabe en i128.
pub fn subBitsOk(e: *Node) bool {
    if (nativeBits(e) > 127) return false;
    return switch (e.kind) {
        .binary_op => subBitsOk(e.data.binary_op.left) and subBitsOk(e.data.binary_op.right),
        .unary_op => subBitsOk(e.data.unary_op.operand),
        else => true,
    };
}

/// La mayor cota de las subexpresiones de `e` (para decidir si se evalúa
/// en i128).
pub fn maxSubBits(e: *Node) u32 {
    const own = nativeBits(e);
    return switch (e.kind) {
        .binary_op => @max(own, @max(maxSubBits(e.data.binary_op.left), maxSubBits(e.data.binary_op.right))),
        .unary_op => @max(own, maxSubBits(e.data.unary_op.operand)),
        else => own,
    };
}

/// True when every expression in `body` that `scope` makes native (see
/// `expr.isNativeIntExpr`) provably fits in an i64, so the native loop
/// version can use plain Zig arithmetic without overflow checks. Any
/// sub-expression is checked, not just maximal ones, since `%`/`//` can
/// shrink a value whose operand already overflowed.
pub fn nativeIvBitsOk(self: *Codegen, body: []*Node, scope: *Scope, iv: []const u8) bool {
    for (body) |st| if (!self.stmtBitsOk(st, scope, iv)) return false;
    return true;
}

pub fn stmtBitsOk(self: *Codegen, st: *Node, scope: *Scope, iv: []const u8) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node) |tn| if (!self.exprBitsOk(tn, scope, iv)) return false;
            return self.exprBitsOk(a.value, scope, iv);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| if (!self.exprBitsOk(tn, scope, iv)) return false;
            return self.exprBitsOk(a.value, scope, iv);
        },
        .expr_stmt => return self.exprBitsOk(st.data.expr_stmt.expr, scope, iv),
        .return_stmt => return if (st.data.return_stmt.value) |v| self.exprBitsOk(v, scope, iv) else true,
        .assert_stmt => return self.exprBitsOk(st.data.assert_stmt.cond, scope, iv),
        .if_stmt => {
            const f = st.data.if_stmt;
            if (!self.exprBitsOk(f.cond, scope, iv)) return false;
            if (!self.nativeIvBitsOk(f.then_body, scope, iv)) return false;
            if (f.else_body) |eb| if (!self.nativeIvBitsOk(eb, scope, iv)) return false;
            return true;
        },
        .while_stmt => {
            const wl = st.data.while_stmt;
            return self.exprBitsOk(wl.cond, scope, iv) and self.nativeIvBitsOk(wl.body, scope, iv);
        },
        .for_stmt => {
            const f = st.data.for_stmt;
            return self.exprBitsOk(f.iter, scope, iv) and self.nativeIvBitsOk(f.body, scope, iv);
        },
        .pass_stmt, .break_stmt, .continue_stmt => return true,
        // Other statements that read the counter are not analysed.
        else => return !self.stmtReadsName(st, iv),
    }
}

/// `nativeIvBitsOk` for a single expression (comprehension clauses).
pub fn nativeIvExprBitsOk(self: *Codegen, e: *Node, scope: *Scope, iv: []const u8) bool {
    return self.exprBitsOk(e, scope, iv);
}

pub fn exprBitsOk(self: *Codegen, e: *Node, scope: *Scope, iv: []const u8) bool {
    // Una expresión nativa tiene que caber en 63 bits; lo de dentro puede
    // pasar (hasta 127): `(i * i * i) % m` se evalúa en i128 y vuelve
    // exacta (expr.zig, `emitNativeInt`).
    if (expr.isNativeIntExpr(e, scope)) return nativeBits(e) <= 63 and subBitsOk(e);
    switch (e.kind) {
        .identifier, .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return true,
        .binary_op => return self.exprBitsOk(e.data.binary_op.left, scope, iv) and self.exprBitsOk(e.data.binary_op.right, scope, iv),
        .unary_op => return self.exprBitsOk(e.data.unary_op.operand, scope, iv),
        .index => return self.exprBitsOk(e.data.index.target, scope, iv) and self.exprBitsOk(e.data.index.index, scope, iv),
        .member => return self.exprBitsOk(e.data.member.target, scope, iv),
        .if_expr => {
            const ie = e.data.if_expr;
            return self.exprBitsOk(ie.cond, scope, iv) and self.exprBitsOk(ie.then_val, scope, iv) and self.exprBitsOk(ie.else_val, scope, iv);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| if (!self.exprBitsOk(o, scope, iv)) return false;
            return true;
        },
        .call => {
            const c = e.data.call;
            if (!self.exprBitsOk(c.callee, scope, iv)) return false;
            for (c.args) |a| if (!self.exprBitsOk(a, scope, iv)) return false;
            for (c.kwargs) |kw| if (!self.exprBitsOk(kw.value, scope, iv)) return false;
            if (c.star_args) |sa| if (!self.exprBitsOk(sa, scope, iv)) return false;
            if (c.star_kwargs) |sk| if (!self.exprBitsOk(sk, scope, iv)) return false;
            return true;
        },
        .list => {
            for (e.data.list.elements) |x| if (!self.exprBitsOk(x, scope, iv)) return false;
            return true;
        },
        .tuple => {
            for (e.data.tuple.elements) |x| if (!self.exprBitsOk(x, scope, iv)) return false;
            return true;
        },
        .set => {
            for (e.data.set.elements) |x| if (!self.exprBitsOk(x, scope, iv)) return false;
            return true;
        },
        .dict => {
            for (e.data.dict.entries) |en| {
                if (!self.exprBitsOk(en.key, scope, iv) or !self.exprBitsOk(en.value, scope, iv)) return false;
            }
            return true;
        },
        .list_comp, .set_comp, .dict_comp => {
            const cls = switch (e.kind) {
                .list_comp => e.data.list_comp.clauses,
                .set_comp => e.data.set_comp.clauses,
                else => e.data.dict_comp.clauses,
            };
            for (cls) |cl| {
                if (!self.exprBitsOk(cl.iter, scope, iv)) return false;
                if (cl.cond) |cnd| if (!self.exprBitsOk(cnd, scope, iv)) return false;
            }
            return switch (e.kind) {
                .list_comp => self.exprBitsOk(e.data.list_comp.element, scope, iv),
                .set_comp => self.exprBitsOk(e.data.set_comp.element, scope, iv),
                else => self.exprBitsOk(e.data.dict_comp.key, scope, iv) and self.exprBitsOk(e.data.dict_comp.value, scope, iv),
            };
        },
        // Anything else that mentions the counter is not analysed: keep
        // the exact version.
        else => return !self.exprReadsName(e, iv),
    }
}
