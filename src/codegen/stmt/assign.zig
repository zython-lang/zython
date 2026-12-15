//! Assignment statements: `x = v`, chained targets, attribute/index/slice
//! targets (setters, `__setitem__`, slots), and the helpers they use.
//!
//! Part of `stmt.zig` (split from it; the index re-exports every name).

const std = @import("std");
const desugar = @import("../../desugar.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const stdlib = @import("../../stdlib/mod.zig");
const arrmod = @import("../../stdlib/arrays.zig");
const static_none = @import("../../static_none.zig");
const mono = @import("../../mono.zig");
const Node = ast.Node;
const Type = types.Type;
const codegen = @import("../mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("../scope.zig").Scope;
const exceptions = @import("../exceptions.zig");
const call_mod = @import("../call.zig");
const spmd = @import("../spmd.zig");
const par_obj = @import("../par_obj.zig");
const lambda = @import("../lambda.zig");
const coll = @import("../collections.zig");
const expr_mod = @import("../expr.zig");
const owned_elems_mod = @import("../owned_elems.zig");
const shortCircuit = @import("none_narrowing.zig").shortCircuit;
const decideNone = @import("none_narrowing.zig").decideNone;
const fieldNoneTest = @import("none_narrowing.zig").fieldNoneTest;
const NoneCtx = @import("none_narrowing.zig").NoneCtx;
const emitLoopElseWrapper = @import("control_flow.zig").emitLoopElseWrapper;
const emitStmt = @import("../stmt.zig").emitStmt;
const singleRaiseLine = @import("../stmt.zig").singleRaiseLine;
const emitStmtImpl = @import("../stmt.zig").emitStmtImpl;
const emitAugAssignStmt = @import("aug_assign.zig").emitAugAssignStmt;
const emitAssertStmt = @import("control_flow.zig").emitAssertStmt;
const emitReturnStmt = @import("control_flow.zig").emitReturnStmt;
const emitIfStmt = @import("control_flow.zig").emitIfStmt;
const emitWhileStmt = @import("control_flow.zig").emitWhileStmt;
const emitForStmt = @import("for_loops.zig").emitForStmt;
const emitTupleUnpackStmt = @import("unpack_and_del.zig").emitTupleUnpackStmt;
const emitDelStmt = @import("unpack_and_del.zig").emitDelStmt;
const emitExprStmt = @import("control_flow.zig").emitExprStmt;
const exitExtraParamCount = @import("with_stmt.zig").exitExtraParamCount;
const emitWith = @import("with_stmt.zig").emitWith;
const emitWalrusDecls = @import("blocks_and_hoisting.zig").emitWalrusDecls;
const collectGlobalNames = @import("blocks_and_hoisting.zig").collectGlobalNames;
const isForTarget = @import("blocks_and_hoisting.zig").isForTarget;
const readsBeforeRebind = @import("blocks_and_hoisting.zig").readsBeforeRebind;
const hoistBranchVars = @import("blocks_and_hoisting.zig").hoistBranchVars;
const HoistName = @import("blocks_and_hoisting.zig").HoistName;
const unpackedElemType = @import("blocks_and_hoisting.zig").unpackedElemType;
const collectBranchFirstAssigns = @import("blocks_and_hoisting.zig").collectBranchFirstAssigns;
const emitBlockWithGlobals = @import("blocks_and_hoisting.zig").emitBlockWithGlobals;
const emitBlock = @import("blocks_and_hoisting.zig").emitBlock;
const emitDictSlotIdiom = @import("dict_slot_idiom.zig").emitDictSlotIdiom;
const simpleKey = @import("dict_slot_idiom.zig").simpleKey;
const sameKey = @import("dict_slot_idiom.zig").sameKey;
const slotExprOk = @import("dict_slot_idiom.zig").slotExprOk;
const stmtCanReachRaise = @import("raise_reach.zig").stmtCanReachRaise;
const exprCanReachRaise = @import("raise_reach.zig").exprCanReachRaise;
const pureExpr = @import("raise_reach.zig").pureExpr;
const emitRangeFor = @import("range_loops.zig").emitRangeFor;
const emitNativeListReduction = @import("range_loops.zig").emitNativeListReduction;
const emitCountedWhile = @import("range_loops.zig").emitCountedWhile;
const pureCountExpr = @import("loop_analysis.zig").pureCountExpr;
const newNode = @import("loop_analysis.zig").newNode;
const invariantIn = @import("loop_analysis.zig").invariantIn;
const loopLevelContinue = @import("loop_analysis.zig").loopLevelContinue;
const collectIdentRefs = @import("loop_analysis.zig").collectIdentRefs;
const LoopOpt = @import("loop_analysis.zig").LoopOpt;
const math_pure = @import("loop_analysis.zig").math_pure;
const blockCallFreeMath = @import("loop_analysis.zig").blockCallFreeMath;
const hoistListSlices = @import("loop_analysis.zig").hoistListSlices;
const collectIndexedLists = @import("loop_analysis.zig").collectIndexedLists;
const blockCallFree = @import("loop_analysis.zig").blockCallFree;
const stmtCallFree = @import("loop_analysis.zig").stmtCallFree;
const exprCallFree = @import("loop_analysis.zig").exprCallFree;
const specSafe = @import("loop_analysis.zig").specSafe;
const SpecCtx = @import("loop_analysis.zig").SpecCtx;
const blockWritesSlot = @import("loop_analysis.zig").blockWritesSlot;
const collectLoopOpt = @import("loop_analysis.zig").collectLoopOpt;
const OptCtx = @import("loop_analysis.zig").OptCtx;
const emitAccGuard = @import("loop_accumulators.zig").emitAccGuard;
const emitAccLoads = @import("loop_accumulators.zig").emitAccLoads;
const emitAccStores = @import("loop_accumulators.zig").emitAccStores;
const acc_term_bits = @import("loop_accumulators.zig").acc_term_bits;
const acc_max_updates = @import("loop_accumulators.zig").acc_max_updates;
const uncheckedAccs = @import("loop_accumulators.zig").uncheckedAccs;
const uncheckedAccsT = @import("loop_accumulators.zig").uncheckedAccsT;
const collectAccUpdates = @import("loop_accumulators.zig").collectAccUpdates;
const accUsesOk = @import("loop_accumulators.zig").accUsesOk;
const callRetBits = @import("range_bounds.zig").callRetBits;
const rangeBody = @import("range_bounds.zig").rangeBody;
const boundedCallOk = @import("range_bounds.zig").boundedCallOk;
const rangeExpr = @import("range_bounds.zig").rangeExpr;
const rangeExpr0 = @import("range_bounds.zig").rangeExpr0;
const termBits = @import("range_bounds.zig").termBits;
const ivOnlyIndexes = @import("range_bounds.zig").ivOnlyIndexes;
const ivOnlyIndexesStmt = @import("range_bounds.zig").ivOnlyIndexesStmt;
const ivOnlyIndexesExpr = @import("range_bounds.zig").ivOnlyIndexesExpr;
const bceWritten = @import("range_bounds.zig").bceWritten;
const emitRangeNative = @import("range_native.zig").emitRangeNative;
const openSpecCommit = @import("range_native.zig").openSpecCommit;
const closeSpecCommit = @import("range_native.zig").closeSpecCommit;
const emitRangeExact = @import("range_native.zig").emitRangeExact;
const openMoveFlags = @import("memory_moves.zig").openMoveFlags;
const moveOnlyEscapes = @import("memory_moves.zig").moveOnlyEscapes;
const collectMoveStores = @import("memory_moves.zig").collectMoveStores;
const emitBlockLocalFrees = @import("memory_moves.zig").emitBlockLocalFrees;
const emitLoopLocalFrees = @import("memory_moves.zig").emitLoopLocalFrees;
const openOwnedElemStore = @import("memory_moves.zig").openOwnedElemStore;
const closeOwnedElemStore = @import("memory_moves.zig").closeOwnedElemStore;
const isOwnedFieldStore = @import("memory_moves.zig").isOwnedFieldStore;
const pureRecv = @import("freshness.zig").pureRecv;
const freshContainerPub = @import("freshness.zig").freshContainerPub;
const freshInstancePub = @import("freshness.zig").freshInstancePub;
const freshStringPub = @import("freshness.zig").freshStringPub;
const bornFreshStrPub = @import("freshness.zig").bornFreshStrPub;
const strEscapesBlockPub = @import("freshness.zig").strEscapesBlockPub;
const freshContainer = @import("freshness.zig").freshContainer;
const callReturnsFresh = @import("freshness.zig").callReturnsFresh;
const calleeDef = @import("freshness.zig").calleeDef;
const returnsFreshIn = @import("freshness.zig").returnsFreshIn;
const contEscapesExceptReturn = @import("freshness.zig").contEscapesExceptReturn;
const freshInstance = @import("freshness.zig").freshInstance;
const initKeepsSelf = @import("freshness.zig").initKeepsSelf;
const callReturnsFreshInst = @import("freshness.zig").callReturnsFreshInst;
const returnsFreshInstIn = @import("freshness.zig").returnsFreshInstIn;
const instEscapesBlock = @import("freshness.zig").instEscapesBlock;
const receiverRetainedStmt = @import("freshness.zig").receiverRetainedStmt;
const walkCalls = @import("freshness.zig").walkCalls;
const freshString = @import("freshness.zig").freshString;
const callReturnsFreshStr = @import("freshness.zig").callReturnsFreshStr;
const returnsFreshStrIn = @import("freshness.zig").returnsFreshStrIn;
const bornFreshStr = @import("freshness.zig").bornFreshStr;
const bornFreshStrIn = @import("freshness.zig").bornFreshStrIn;
const strEscapesExceptReturn = @import("freshness.zig").strEscapesExceptReturn;
const noAliasUses = @import("freshness.zig").noAliasUses;
const isContainerKind = @import("freshness.zig").isContainerKind;
const fieldContainerType = @import("freshness.zig").fieldContainerType;
const strConsumingBuiltin = @import("escapes.zig").strConsumingBuiltin;
const strEscapesBlock = @import("escapes.zig").strEscapesBlock;
const strEscapesStmt = @import("escapes.zig").strEscapesStmt;
const strEscapesExpr = @import("escapes.zig").strEscapesExpr;
const callRetainsStr = @import("escapes.zig").callRetainsStr;
const computeStrParamEscapes = @import("escapes.zig").computeStrParamEscapes;
const nonRetainingBuiltin = @import("escapes.zig").nonRetainingBuiltin;
const nonRetainingMethod = @import("escapes.zig").nonRetainingMethod;
const contEscapesBlock = @import("escapes.zig").contEscapesBlock;
const contEscapesBlockOpt = @import("escapes.zig").contEscapesBlockOpt;
const contEscapesStmt = @import("escapes.zig").contEscapesStmt;
const contEscapesExpr = @import("escapes.zig").contEscapesExpr;
const isNamed = @import("escapes.zig").isNamed;
const blockMayAlias = @import("escapes.zig").blockMayAlias;
const stmtMayAlias = @import("escapes.zig").stmtMayAlias;
const exprMayAlias = @import("escapes.zig").exprMayAlias;
const operandMayAlias = @import("escapes.zig").operandMayAlias;
const tryEmitDictIterFor = @import("for_loops.zig").tryEmitDictIterFor;
const emitNestedDef = @import("nested_defs.zig").emitNestedDef;
const collectFreeVarsStmt = @import("nested_defs.zig").collectFreeVarsStmt;
const strParamEscapesPub = @import("function_local_frees.zig").strParamEscapesPub;
const paramEscapes = @import("function_local_frees.zig").paramEscapes;
const computeParamEscapes = @import("function_local_frees.zig").computeParamEscapes;
const calleeMangled = @import("function_local_frees.zig").calleeMangled;
const callRetainsArg = @import("function_local_frees.zig").callRetainsArg;
const emitFnLocalFree = @import("function_local_frees.zig").emitFnLocalFree;
const emitFnLocalFreeAt = @import("function_local_frees.zig").emitFnLocalFreeAt;
const branchFreshNames = @import("function_local_frees.zig").branchFreshNames;
const branchAssignsFresh = @import("function_local_frees.zig").branchAssignsFresh;
const countAssigns = @import("function_local_frees.zig").countAssigns;
const ownedLocalOk = @import("function_local_frees.zig").ownedLocalOk;
const mentionsLocals = @import("function_local_frees.zig").mentionsLocals;
const classes_valueclass = @import("function_local_frees.zig").classes_valueclass;
const allAssignsFresh = @import("function_local_frees.zig").allAssignsFresh;
const collectFnLocalFrees = @import("function_local_frees.zig").collectFnLocalFrees;
const capturedByRef = @import("nested_defs.zig").capturedByRef;
const markLateBound = @import("nested_defs.zig").markLateBound;
const assignedInLoop = @import("nested_defs.zig").assignedInLoop;
const countBinds = @import("nested_defs.zig").countBinds;
const collectNonlocalNames = @import("nested_defs.zig").collectNonlocalNames;
const markNonlocalTargets = @import("nested_defs.zig").markNonlocalTargets;
const noneTest = @import("none_narrowing.zig").noneTest;
const blockAlwaysExits = @import("none_narrowing.zig").blockAlwaysExits;
const listForAsRange = @import("for_loops.zig").listForAsRange;
const dynNarrowType = @import("none_narrowing.zig").dynNarrowType;
const narrowNonNone = @import("none_narrowing.zig").narrowNonNone;
const unnarrow = @import("none_narrowing.zig").unnarrow;
const emitGilTick = @import("control_flow.zig").emitGilTick;

/// `.assign` in `emitStmtImpl`.
pub fn emitAssignStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    try emitAssignStmtInner(self, node, scope);
    // `self.args = (code, msg)` in an exception of the program: what its
    // `str()` and `repr()` show (`__zy_args`, `__zy_msg`) follows, as
    // CPython's `BaseException.args` is what they read.
    const tn = node.data.assign.target_node orelse return;
    if (tn.kind != .member or !std.mem.eql(u8, tn.data.member.name, "args")) return;
    const ot = self.typeOf(tn.data.member.target) orelse return;
    if (ot.kind != .instance or ot.is_class_ref or !exceptions.isExceptionClass(self, ot.class_name)) return;
    // (Of an OSError's subclass too, `smtplib.SMTPResponseException`: one
    // with its own `__init__` has no `errno` from its arguments, so its text
    // is that of its `args`, as CPython's `OSError.__new__` leaves it.)
    try self.writeIndent();
    try self.ws("__zy_exc_args_sync(");
    try self.emitReceiverPtr(tn.data.member.target, scope);
    try self.ws(", false);\n");
}

fn emitAssignStmtInner(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const a = node.data.assign;
    // A name declared as the one class it holds (`const_class_vars`):
    // binding it again to that class changes nothing.
    if (a.target_node == null and a.extra_targets.len == 0 and self.const_class_vars.contains(a.target)) if (self.typeOf(a.value)) |vt| {
        if (vt.kind == .instance and vt.is_class_ref and scope.lookup(a.target) != null and scope.lookup(a.target).?.eql(vt)) return;
    };
    // A min/max reduction of a `@simd` loop (desugar `markSimd`): through
    // `__zy_rmin`/`__zy_rmax`, which the optimizer may regroup into SIMD
    // lanes (a float one; integers regroup exactly as written).
    if (a.reduce != 0 and a.target_node == null and !self.captureIsPtr(a.target)) if (scope.lookup(a.target)) |vt| if (vt.kind == .float) {
        const c = a.value.data.call;
        const acc_first = c.args[0].kind == .identifier and std.mem.eql(u8, c.args[0].data.identifier.name, a.target);
        const nm = try self.sanitizeIdent(a.target);
        try self.writeIndent();
        try self.w("{s} = {s}({s}, ", .{ nm, if (a.reduce == 'n') "__zy_rmin" else "__zy_rmax", nm });
        try self.emitCoerced(if (acc_first) c.args[1] else c.args[0], vt, scope);
        try self.ws(");\n");
        return;
    };
    // `buf = Ptr[T].stack(N)` (`zython.lowlevel`): N elements in this block's
    // frame, zeroed; the pointer is valid while the block runs.
    if (a.value.kind == .call and a.value.data.call.callee.kind == .identifier and
        std.mem.eql(u8, a.value.data.call.callee.data.identifier.name, "__zy_ll_stack"))
    {
        const c = a.value.data.call;
        if (c.args.len == 2 and c.args[0].kind == .string_literal and c.args[1].kind == .int_literal) {
            const pt = (try types.parseAnnotation(self.store, try std.fmt.allocPrint(self.arena, "Ptr[{s}]", .{c.args[0].data.string_literal.value}))) orelse return CodegenError.UnresolvedType;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.writeIndent();
            // `zero=False`: the memory as it is, as a C array without an
            // initializer (the program writes before it reads).
            var zero = true;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "zero") and kw.value.kind == .bool_literal) {
                zero = kw.value.data.bool_literal.value;
            };
            const tz = try types.zigTypeName(self.arena, pt.elem.?);
            // (Aligned to 32 bytes when it holds a vector's worth or more, as
            // C compilers place a stack array: the SIMD loads of its loops do
            // not straddle cache lines.)
            const al: []const u8 = if (c.args[1].data.int_literal.value >= 8) " align(32)" else "";
            if (zero) {
                try self.w("var __zy_stk{d}: [{d}]{s}{s} = std.mem.zeroes([{d}]{s});\n", .{ n, c.args[1].data.int_literal.value, tz, al, c.args[1].data.int_literal.value, tz });
            } else try self.w("var __zy_stk{d}: [{d}]{s}{s} = undefined;\n", .{ n, c.args[1].data.int_literal.value, tz, al });
            self.ll_stack_buf = try std.fmt.allocPrint(self.arena, "__zy_stk{d}", .{n});
        }
    }
    // `sys.last_exc = v`: an attribute a built-in module does not have (a
    // name bound nowhere in the program, read as `__zy_undefined("...")`):
    // kept by its name, which those reads then find.
    if (a.target_node) |tn| if (tn.kind == .call and tn.data.call.callee.kind == .identifier and
        std.mem.eql(u8, tn.data.call.callee.data.identifier.name, "__zy_sys___zy_undefined") and tn.data.call.args.len == 1)
    {
        try self.writeIndent();
        try self.ws("__zy_sys___zy_undefined_set(");
        try self.emitExpr(tn.data.call.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(a.value, scope);
        try self.ws(");\n");
        return;
    };
    // `sys.stdout = obj` / `sys.stderr = obj` (what `redirect_stdout` does):
    // printing goes to `obj.write` until the real stream is put back.
    {
        const tname: ?[]const u8 = if (a.target_node) |tn| (if (tn.kind == .identifier) tn.data.identifier.name else null) else a.target;
        if (tname) |tnm| if (std.mem.eql(u8, tnm, "__zy_sys_stdout") or std.mem.eql(u8, tnm, "__zy_sys_stderr")) {
            try self.writeIndent();
            try self.w("__zy_sys_set_stream({d}, ZyAny.from(", .{@as(u8, if (std.mem.eql(u8, tnm, "__zy_sys_stdout")) 1 else 2)});
            try self.emitExpr(a.value, scope);
            try self.ws("));\n");
            return;
        };
    }
    // `_ = valor` (también el que sale de `for _, v in ...`): en Python
    // `_` es la variable de lo que se descarta; en Zig no puede ser un
    // nombre. Se evalúa y se descarta. Zig no deja descartar un local por
    // su nombre (`_ = x`: "pointless discard"); se descarta su dirección.
    if (a.target_node == null and a.extra_targets.len == 0 and std.mem.eql(u8, a.target, "_")) {
        try self.writeIndent();
        try self.ws(if (a.value.kind == .identifier) "_ = &" else "_ = ");
        try self.emitExpr(a.value, scope);
        try self.ws(";\n");
        return;
    }
    try emitWalrusDecls(self, a.value, scope);
    // Chained assignment (`a = b = c = value`): assign the RHS to the
    // primary target once, then copy the primary target's value into
    // each extra target left-to-right. RHS is evaluated a single time.
    if (a.extra_targets.len > 0) {
        // 1. Primary assignment (same node, but with no extra targets).
        var primary = node.*;
        primary.data.assign.extra_targets = &.{};
        try emitStmt(self, &primary, scope);
        // 2. A reference expression to the primary target to copy from.
        const src_ref: *Node = if (a.target_node) |tn| tn else blk: {
            const id = try self.arena.create(ast.Node);
            id.* = .{
                .kind = .identifier,
                .line = node.line,
                .col = node.col,
                .data = .{ .identifier = .{ .name = a.target } },
            };
            break :blk id;
        };
        // 3. Each extra target = <primary target value>.
        for (a.extra_targets) |tgt| {
            var copy = ast.Node{
                .kind = .assign,
                .line = node.line,
                .col = node.col,
                .data = .{ .assign = .{
                    .target = if (tgt.kind == .identifier) tgt.data.identifier.name else "",
                    .value = src_ref,
                    .target_node = if (tgt.kind == .identifier) null else tgt,
                } },
            };
            // The extra name rebound later (`width = max_width = n` then
            // `max_width -= k`): a `var` of the value's type.
            if (tgt.kind == .identifier and rebindsElsewhere(self.cur_body, tgt.data.identifier.name)) {
                copy.mut_decl = true;
                copy.type_id = a.value.type_id;
                if (a.target_node == null) src_ref.type_id = a.value.type_id;
            }
            try emitStmt(self, &copy, scope);
        }
        return;
    }
    // Storing into a container that may be None (`y[k] = v`, `y[a:b] = v`):
    // into the container inside.
    if (a.target_node) |tn| if (tn.kind == .index or tn.kind == .slice) {
        const recv = if (tn.kind == .index) tn.data.index.target else tn.data.slice.target;
        if (try openOptionalWrite(self, recv, scope, node.line, "does not support item assignment")) |ow_| {
            var ow = ow_;
            const t2 = try self.arena.create(Node);
            t2.* = tn.*;
            if (tn.kind == .index) t2.data.index.target = ow.recv else t2.data.slice.target = ow.recv;
            var n2 = node.*;
            n2.data.assign.target_node = t2;
            try emitAssignStmt(self, &n2, &ow.scope);
            try closeOptionalWrite(self, ow);
            return;
        }
    };
    // Indexed/attribute assignment target: emit `target[i] = value;`.
    if (a.target_node) |tn| {
        // `a[i, j] = v`, `a[1:3] = v`, `a[mascara] = v` sobre un ndarray.
        if (self.uses_arrays) {
            try self.writeIndent();
            if (try codegen.arrgen.emitSetTarget(self, tn, a.value, scope)) return;
            self.out.items.len -= self.indent * 4;
        }
        // `x.campo = v` con `x` dinámico: en ejecución, por su tabla
        // (un objeto de una extensión de C, una instancia en un `ZyAny`).
        if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |dt0| dynset: {
            const mt = tn.data.member.target;
            const st = if (mt.kind == .identifier) scope.lookup(mt.data.identifier.name) else null;
            const dt = st orelse dt0;
            const opt_dyn = dt.kind == .optional and dt.elem != null and dt.elem.?.kind == .dynamic;
            if (dt.kind != .dynamic and !opt_dyn) break :dynset;
            const wrap = try exceptions.wrapForSetattr(self, dt, a.raw_attr, true);
            try self.writeIndent();
            if (wrap) |wr| try self.ws(wr.prefix);
            try self.w("__zy_{s}setattr{s}(", .{ if (a.raw_attr) "raw" else "", if (wrap != null) "_try" else "" });
            if (opt_dyn) {
                const saved_nau = self.no_auto_unwrap;
                self.no_auto_unwrap = true;
                try self.ws("ZyAny.from(");
                try self.emitExpr(mt, scope);
                try self.ws(")");
                self.no_auto_unwrap = saved_nau;
            } else try self.emitExpr(mt, scope);
            try self.w(", \"{s}\", ", .{tn.data.member.name});
            try @import("../widen.zig").emitAsAny(self, a.value, scope);
            try self.ws(")");
            if (wrap) |wr| try self.ws(wr.suffix);
            try self.ws(";\n");
            return;
        };
        // `p[i].f = v`: a field of a structure seen through a pointer.
        if (tn.kind == .member and tn.data.member.target.kind == .index) if (self.typeOf(tn.data.member.target.data.index.target)) |pt| if (pt.kind == .instance and pt.elem != null and std.mem.eql(u8, pt.class_name, "__ZyPtr")) {
            const ix = tn.data.member.target.data.index;
            try self.writeIndent();
            try self.ws("__zy_ll_field_set(&(");
            try self.emitExpr(ix.target, scope);
            try self.ws(").ref(");
            try @import("../expr.zig").emitPtrIndex(self, ix.index, scope);
            try self.w(").{s}, ", .{try self.sanitizeIdent(tn.data.member.name)});
            try self.emitExpr(a.value, scope);
            try self.ws(");\n");
            return;
        };
        // `p[i] = v` on a typed pointer (`zython.lowlevel`).
        if (tn.kind == .index) if (self.typeOf(tn.data.index.target)) |pt| if (pt.kind == .instance and pt.elem != null and std.mem.eql(u8, pt.class_name, "__ZyPtr")) {
            try self.writeIndent();
            try self.ws("(");
            try self.emitExpr(tn.data.index.target, scope);
            try self.ws(").set(");
            try @import("../expr.zig").emitPtrIndex(self, tn.data.index.index, scope);
            try self.ws(", ");
            // A number written as a literal: the element's own constant (no
            // Python int converted at each store; `p[i] = 0` in a loop is
            // then a memset).
            if (try ptrLiteral(self.arena, pt.elem.?, a.value)) |lit| {
                try self.w("@as({s}, {s})", .{ try types.zigTypeName(self.arena, pt.elem.?), lit });
            } else try self.emitExpr(a.value, scope);
            try self.ws(");\n");
            return;
        };
        // `f.x = v` on a function value: its dict.
        if (try @import("../fattrs.zig").emitWrite(self, tn, a.value, scope)) return;
        // `e.__context__ = v`, `e.__cause__ = v`, `e.__suppress_context__ = v`
        // on an exception value (one that may be None too): its chain.
        if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |et0| {
            const et = if (et0.kind == .optional and et0.elem != null) et0.elem.? else et0;
            const mn = tn.data.member.name;
            const which: ?u8 = if (std.mem.eql(u8, mn, "__context__")) 'x' else if (std.mem.eql(u8, mn, "__cause__")) 'c' else if (std.mem.eql(u8, mn, "__suppress_context__")) 's' else null;
            if (which) |wc| if (et.kind == .instance and std.mem.eql(u8, et.class_name, "__ZyExcVal")) {
                try self.writeIndent();
                try self.ws("__zy_excval_set_chain(");
                try self.emitObjTarget(tn.data.member.target, mn, node.line, scope);
                try self.w(", '{c}', ", .{wc});
                try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            };
        };
        // `e.extra = v` on a built-in exception value: kept with it.
        if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |et| if (et.kind == .instance and std.mem.eql(u8, et.class_name, "__ZyExcVal")) {
            try self.writeIndent();
            try self.ws("__zy_excval_setattr(@constCast(&");
            try self.emitExpr(tn.data.member.target, scope);
            try self.w("), \"{s}\", ZyAny.from(", .{tn.data.member.name});
            try self.emitExpr(a.value, scope);
            try self.ws("));\n");
            return;
        };
        // `t.daemon = v` on an object of the runtime: its setter
        // (stdlib `ObjAttr.set_symbol`).
        if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |ot| if (ot.kind == .instance and std.mem.startsWith(u8, ot.class_name, "__Zy")) {
            if (@import("../../stdlib/mod.zig").findObjAttr(ot.class_name, tn.data.member.name)) |at| if (at.set_symbol) |setter| {
                try self.writeIndent();
                try self.w("{s}(", .{setter});
                try self.emitExpr(tn.data.member.target, scope);
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            };
        };
        // `x.prop = v` on an object of a hierarchy where a class has that
        // property with a setter: by the class of the object, its setter,
        // or the field (`polyPropertyStore`).
        if (tn.kind == .member) if (try polyPropertyStore(self, tn, a.value, scope)) return;
        // Dynamic attribute store on an instance when `C.attr` may have been
        // replaced by (or deleted from) a data descriptor (`property`, `__set__`)
        // at runtime: check MRO data descriptor first, else store on instance.
        if (tn.kind == .member and !a.raw_attr) if (self.typeOf(tn.data.member.target)) |rty0| {
            const rty = if (rty0.kind == .optional and rty0.elem != null) rty0.elem.? else rty0;
            const in_sa = self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__setattr__");
            if (rty.kind == .instance and !rty.is_class_ref and self.m.classes.contains(rty.class_name) and
                !in_sa and !self.classDefinesDunder(rty.class_name, "__setattr__") and
                self.m.isDataDescrMutated(rty.class_name, tn.data.member.name))
            {
                const raises = self.cur_can_raise or self.cur_try_label != null;
                const wr: exceptions.RaiseWrap = if (raises) try exceptions.raiseWrap(self) else .{};
                try self.writeIndent();
                try self.w("{s}__zy_obj_setattr_dyn{s}(", .{ wr.prefix, if (raises) "_try" else "" });
                try self.emitObjTarget(tn.data.member.target, tn.data.member.name, node.line, scope);
                try self.w(", \"{s}\", ZyAny.from(", .{tn.data.member.name});
                try self.emitExpr(a.value, scope);
                try self.w(")){s};\n", .{wr.suffix});
                return;
            }
        };
        // @property setter: obj.prop = val -> Class_prop_setter(&obj, val)
        if (tn.kind == .member) {
            const recv_ty = self.typeOf(tn.data.member.target);
            // A class with its own `__setattr__` gets every store, a
            // property's too: it decides (its `object.__setattr__` goes
            // through the property), below.
            const via_setattr = recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and !a.raw_attr and
                !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__setattr__")) and
                self.classDefinesDunder(recv_ty.?.class_name, "__setattr__");
            if (!via_setattr and recv_ty != null and recv_ty.?.kind == .instance and
                self.m.hasSetter(recv_ty.?.class_name, tn.data.member.name))
            {
                // The setter's specialization the monomorphizer chose for
                // this value; one that can raise: the raise path, as any call.
                const sname = try self.targetOf(tn);
                const wrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, sname)) try exceptions.raiseWrap(self) else .{};
                try self.writeIndent();
                try self.w("{s}{s}(", .{ wrap.prefix, sname });
                try self.emitReceiverPtr(tn.data.member.target, scope);
                try self.ws(", ");
                // In the type of the setter's parameter (an `IntEnum` member
                // where it takes an int).
                var spt: ?*Type = null;
                if (self.m.methodNamed(sname)) |mi| if (mi.params.len == 2) {
                    spt = mi.params[1].ty;
                };
                const vt0 = self.typeOf(a.value);
                if (spt != null and vt0 != null and vt0.?.kind == .instance and spt.?.kind == .int) {
                    try self.w("__zy_conv_as({s}, ", .{try self.paramTypeName(spt.?)});
                    try self.emitExpr(a.value, scope);
                    try self.ws(")");
                } else try self.emitCoerced(a.value, spt, scope);
                try self.w("){s};\n", .{wrap.suffix});
                return;
            }
            // A property with no setter: AttributeError, as in Python.
            if (!via_setattr and recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and
                self.m.isProperty(recv_ty.?.class_name, tn.data.member.name) and
                !self.m.hasSetter(recv_ty.?.class_name, tn.data.member.name))
            {
                const msg = try std.fmt.allocPrint(self.arena, "property '{s}' of '{s}' object has no setter", .{ tn.data.member.name, ast.displayName(recv_ty.?.class_name) });
                const wrap = try exceptions.wrapFor(self, "AttributeError");
                try self.writeIndent();
                if (wrap) |wr| {
                    try self.w("{s}@as(__zy_RErr!void, __zy_raise(__ZY_ATTRIBUTE_ERROR, \"{s}\")){s};\n", .{ wr.prefix, msg, wr.suffix });
                } else try self.w("{{ __zy_raise(__ZY_ATTRIBUTE_ERROR, \"{s}\") catch {{}}; __zy_unhandled(); }}\n", .{msg});
                return;
            }
        }
        // `C.attr = v` on a class of the program: route all method overrides,
        // dynamically mutated attributes, and runtime namespace attributes
        // through `__zy_class_setattr` (updates `vt.ns` + `mut_ver`, or typed
        // class var when appropriate). Never fall through to an invalid LHS.
        if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt| if (tt.kind == .instance and tt.is_class_ref and
            self.m.classes.contains(tt.class_name) and
            (self.m.isClassAttrMutated(tt.class_name, tn.data.member.name) or
                self.m.classMethod(tt.class_name, tn.data.member.name) != null or
                (!(if (self.m.class_vars.get(tt.class_name)) |cvm| cvm.contains(tn.data.member.name) else false) and
                    self.classNsName(tt.class_name, tn.data.member.name))))
        {
            try self.writeIndent();
            try self.ws("_ = __zy_class_setattr(__zy_class_obj(");
            try self.emitExpr(tn.data.member.target, scope);
            try self.w("), \"{s}\", ZyAny.from(", .{tn.data.member.name});
            try self.emitExpr(a.value, scope);
            try self.ws("));\n");
            return;
        };
        // Class variable assignment: `Class.attr = v` / `obj.attr = v`
        // where `attr` is a class variable (not an instance field) sets
        // the shared module-level var `Owner_attr`. The value is coerced
        // to the var's resolved type so literals box correctly.
        if (tn.kind == .member) {
            if (self.classVarOwner(tn.data.member.target, tn.data.member.name)) |owner| {
                try self.writeIndent();
                try self.w("{s}_{s} = ", .{ owner, tn.data.member.name });
                const vt: ?*Type = if (self.m.class_vars.get(owner)) |cvm|
                    cvm.get(tn.data.member.name)
                else
                    null;
                try self.emitCoerced(a.value, vt, scope);
                try self.ws(";\n");
                return;
            }
        }
        // Instance __setitem__: obj[key] = val -> Class___setitem__(&obj, key, val)
        if (tn.kind == .index) {
            const tgt_ty = self.typeOf(tn.data.index.target);
            if (tgt_ty != null and tgt_ty.?.kind == .instance and
                self.m.classMethod(tgt_ty.?.class_name, "__setitem__") != null)
            {
                // The specialization the monomorphizer chose, and the raise
                // path when it can raise.
                const callee = try @import("../classes.zig").methodCallee(self, tn.data.index.target, "__setitem__", try self.targetOf(tn));
                const wrap: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                try self.writeIndent();
                // (What `__setitem__` returns is dropped, as in Python.)
                try self.w("_ = {s}{s}(", .{ wrap.prefix, callee.name });
                try self.emitReceiverPtr(tn.data.index.target, scope);
                try self.ws(", ");
                // The key and the value as the specialization's parameters
                // take them (a parameter the body rebinds to other types is
                // a value of any type: `value: ZyAny` given a function).
                const ps = callee.params;
                try self.emitCoerced(tn.data.index.index, if (ps.len > 1) ps[1].ty else null, scope);
                try self.ws(", ");
                try self.emitCoerced(a.value, if (ps.len > 2) ps[2].ty else null, scope);
                try self.w("){s};\n", .{wrap.suffix});
                return;
            }
        }
        // `xs[s] = v` with `s` a slice object (`slice(a, b)`, a `__setitem__`
        // that got a slice): the slice assignment.
        if (tn.kind == .index) {
            const lt_ = self.typeOf(tn.data.index.target);
            const it_ = self.typeOf(tn.data.index.index);
            if (lt_ != null and lt_.?.kind == .list and it_ != null and it_.?.kind == .slice) {
                try self.writeIndent();
                try self.ws("__zy_list_setslice_obj(@constCast(&");
                try self.emitExpr(tn.data.index.target, scope);
                try self.ws("), ");
                try self.emitExpr(tn.data.index.index, scope);
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            }
        }
        // Asignar por índice en un valor dinámico: qué es —lista o
        // dict— lo decide el propio valor en ejecución.
        if (tn.kind == .index) {
            const dyn_ty = self.typeOf(tn.data.index.target);
            if (dyn_ty != null and dyn_ty.?.kind == .dynamic) {
                // (What it raises goes to the handler, or out.)
                const raises = self.cur_can_raise or self.cur_try_label != null;
                const rw: @import("../exceptions.zig").RaiseWrap = if (raises) try @import("../exceptions.zig").raiseWrap(self) else .{};
                try self.writeIndent();
                try self.ws(rw.prefix);
                try self.emitExpr(tn.data.index.target, scope);
                try self.w(".setIndex{s}(ZyAny.from(", .{if (raises) "Try" else ""});
                try self.emitExpr(tn.data.index.index, scope);
                try self.ws("), ");
                try @import("../widen.zig").emitAsAny(self, a.value, scope);
                try self.w("){s};\n", .{rw.suffix});
                return;
            }
        }
        // Dict index assignment: d[k] = v -> d.put(k, v).
        if (tn.kind == .index) {
            const tgt_ty = self.typeOf(tn.data.index.target);
            if (tgt_ty != null and tgt_ty.?.kind == .dict) {
                if (try emitDictSlotIdiom(self, tn, a.value, tgt_ty.?, scope)) return;
                try self.writeIndent();
                try self.ws("__zy_deopt_ptr(@constCast(&");
                try self.emitExpr(tn.data.index.target, scope);
                try self.ws(")).put(");
                // A boxed-int key from a native counter (`for c in range(n)`).
                const kty = self.typeOf(tn.data.index.index);
                if (!coll.isDynamicKey(tgt_ty) and Codegen.typeIsBoxedInt(tgt_ty.?.key) and expr_mod.isNativeIntExpr(tn.data.index.index, scope))
                    try self.emitAsZyInt(tn.data.index.index, scope)
                else if (kty != null and kty.?.kind == .tuple and !coll.isDynamicKey(tgt_ty)) {
                    // A tuple key: in the dict's key type (checking hashability).
                    const hk = try coll.hashedOpen(self, kty);
                    try self.ws("__zy_key_for(@TypeOf(");
                    try self.emitExpr(tn.data.index.target, scope);
                    try self.ws("), ");
                    try self.emitExpr(tn.data.index.index, scope);
                    try self.ws(")");
                    try coll.hashedClose(self, hk, "dict key");
                } else {
                    const hk = try coll.hashedOpen(self, kty orelse tgt_ty.?.key);
                    try coll.emitElemTyped(self, tn.data.index.index, coll.isDynamicKey(tgt_ty), tgt_ty.?.key, scope);
                    try coll.hashedClose(self, hk, "dict key");
                }
                try self.ws(", ");
                try coll.emitElem(self, a.value, coll.isDynamicElem(tgt_ty), scope);
                try self.ws(");\n");
                return;
            }
            // `ba[i] = v` en un bytearray: tiene su propio `set`, que
            // acota el byte. Sin esto la asignación caía en el camino
            // de lista y no compilaba.
            if (tgt_ty != null and tgt_ty.?.kind == .bytearray) {
                const wrap = try exceptions.wrapFor(self, "IndexError|ValueError");
                if (wrap == null and self.bce_proven_nodes.contains(tn)) {
                    try self.writeIndent();
                    if (tn.data.index.target.kind == .identifier) {
                        if (self.hoist_slices) |hm| if (hm.get(tn.data.index.target.data.identifier.name)) |sv| {
                            try self.w("{s}[@intCast(", .{sv});
                            try self.emitAsI64(tn.data.index.index, scope);
                            try self.ws(")] = ZyBytearray.byteOf(");
                            try self.emitExpr(a.value, scope);
                            try self.ws(");\n");
                            return;
                        };
                    }
                    try self.ws("(@constCast(&");
                    try self.emitExpr(tn.data.index.target, scope);
                    try self.ws(")).items.items[@intCast(");
                    try self.emitAsI64(tn.data.index.index, scope);
                    try self.ws(")] = ZyBytearray.byteOf(");
                    try self.emitExpr(a.value, scope);
                    try self.ws(");\n");
                    return;
                }
                if (wrap == null and tn.data.index.target.kind == .identifier) {
                    if (self.hoist_slices) |hm| if (hm.get(tn.data.index.target.data.identifier.name)) |sv| {
                        try self.writeIndent();
                        try self.w("__zy_sl_set({s}, ", .{sv});
                        try self.emitAsI64(tn.data.index.index, scope);
                        try self.ws(", ZyBytearray.byteOf(");
                        try self.emitExpr(a.value, scope);
                        try self.ws("));\n");
                        return;
                    };
                }
                try self.writeIndent();
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.ws("@constCast(&");
                try self.emitExpr(tn.data.index.target, scope);
                try self.ws(if (wrap != null) ").setTry(" else ").set(");
                try self.emitAsI64(tn.data.index.index, scope);
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(")");
                if (wrap) |wr| try self.ws(wr.suffix);
                try self.ws(";\n");
                return;
            }
            // Una lista dueña de sus cadenas (owned_elems.zig): el
            // elemento que se pisa se suelta después de guardar el nuevo.
            const own_elem: ?u32 = if (tgt_ty != null and tgt_ty.?.kind == .list)
                try openOwnedElemStore(self, tn, scope)
            else
                null;
            // List index assignment: a[i] = v -> a.set(i, v).
            if (tgt_ty != null and tgt_ty.?.kind == .list and expr_mod.bceProven(self, tn.data.index.target, tn.data.index.index)) {
                try self.writeIndent();
                try expr_mod.emitBceElem(self, tn.data.index.target, tn.data.index.index, scope);
                try self.ws(" = ");
                if (self.nodeIsNativeIntList(tn.data.index.target)) {
                    try self.emitAsI64(a.value, scope);
                } else {
                    // Coaccionado al tipo del elemento: `xs[i] = v` sobre
                    // una lista de enteros de Python acepta lo que
                    // devuelve una función de C, que es un entero
                    // nativo, igual que lo acepta `append`.
                    try coll.emitElemTyped(self, a.value, coll.isDynamicElem(tgt_ty), tgt_ty.?.elem, scope);
                }
                try self.ws(";\n");
                try closeOwnedElemStore(self, own_elem, a.value);
                return;
            }
            if (tgt_ty != null and tgt_ty.?.kind == .list and self.bce_proven_nodes.contains(tn)) {
                try self.writeIndent();
                var emitted_hoist = false;
                if (tn.data.index.target.kind == .identifier) {
                    if (self.hoist_slices) |hm| if (hm.get(tn.data.index.target.data.identifier.name)) |sv| {
                        try self.w("{s}[@intCast(", .{sv});
                        try self.emitAsI64(tn.data.index.index, scope);
                        try self.ws(")]");
                        emitted_hoist = true;
                    };
                }
                if (!emitted_hoist) {
                    try self.ws("(@constCast(&");
                    try self.emitExpr(tn.data.index.target, scope);
                    try self.ws(")).items.items[@intCast(");
                    try self.emitAsI64(tn.data.index.index, scope);
                    try self.ws(")]");
                }
                try self.ws(" = ");
                if (self.nodeIsNativeIntList(tn.data.index.target)) {
                    try self.emitAsI64(a.value, scope);
                } else {
                    try coll.emitElemTyped(self, a.value, coll.isDynamicElem(tgt_ty), tgt_ty.?.elem, scope);
                }
                try self.ws(";\n");
                try closeOwnedElemStore(self, own_elem, a.value);
                return;
            }
            if (tgt_ty != null and tgt_ty.?.kind == .list and own_elem == null and tn.data.index.target.kind == .identifier) {
                if (self.hoist_slices) |hm| if (hm.get(tn.data.index.target.data.identifier.name)) |sv| {
                    if ((try exceptions.wrapFor(self, "IndexError")) == null) {
                        try self.writeIndent();
                        try self.w("__zy_sl_set({s}, ", .{sv});
                        try self.emitAsI64(tn.data.index.index, scope);
                        try self.ws(", ");
                        if (self.nodeIsNativeIntList(tn.data.index.target)) {
                            try self.emitAsI64(a.value, scope);
                        } else {
                            try coll.emitElemTyped(self, a.value, coll.isDynamicElem(tgt_ty), tgt_ty.?.elem, scope);
                        }
                        try self.ws(");\n");
                        return;
                    }
                };
            }
            if (tgt_ty != null and tgt_ty.?.kind == .list) {
                const wrap = try exceptions.wrapFor(self, "IndexError");
                try self.writeIndent();
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.ws("@constCast(&");
                try self.emitExpr(tn.data.index.target, scope);
                try self.ws(if (wrap != null) ").setTry(" else ").set(");
                try self.emitAsI64(tn.data.index.index, scope);
                try self.ws(", ");
                if (self.nodeIsNativeIntList(tn.data.index.target)) {
                    try self.emitAsI64(a.value, scope);
                } else {
                    // Coaccionado al tipo del elemento: `xs[i] = v` sobre
                    // una lista de enteros de Python acepta lo que
                    // devuelve una función de C, que es un entero
                    // nativo, igual que lo acepta `append`.
                    try coll.emitElemTyped(self, a.value, coll.isDynamicElem(tgt_ty), tgt_ty.?.elem, scope);
                }
                try self.ws(")");
                if (wrap) |wr| try self.ws(wr.suffix);
                try self.ws(";\n");
                try closeOwnedElemStore(self, own_elem, a.value);
                return;
            }
        }
        // List slice assignment: a[lo:hi] = repl -> rebuild a's buffer.
        if (tn.kind == .slice) {
            const sl = tn.data.slice;
            const stgt_ty = self.typeOf(sl.target);
            // Con paso (`xs[a::k] = ...`): casilla a casilla.
            const stepped = if (sl.step) |st| !(st.kind == .int_literal and st.data.int_literal.value == 1) else false;
            if (stgt_ty != null and (stgt_ty.?.kind == .list or stgt_ty.?.kind == .bytearray) and stepped) {
                const is_ba = stgt_ty.?.kind == .bytearray;
                const swrap = try exceptions.wrapFor(self, "ValueError");
                try self.writeIndent();
                if (swrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_{s}_setslice_step{s}({s}", .{ if (is_ba) "bytearray" else "list", if (swrap != null) "_try" else "", if (is_ba) "" else "@constCast(&" });
                try self.emitExpr(sl.target, scope);
                try self.ws(if (is_ba) ", " else "), ");
                for ([_]?*Node{ sl.lower, sl.upper }) |b| {
                    if (b) |x| {
                        try self.ws("@as(?i64, ");
                        try self.emitAsI64(x, scope);
                        try self.ws("), ");
                    } else try self.ws("null, ");
                }
                try self.emitAsI64(sl.step.?, scope);
                try self.ws(", ");
                // `[v] * n`: sin construir la lista (la criba lo hace
                // en cada primo).
                if (if (is_ba) null else repeatOfOne(a.value)) |rp| {
                    const et = stgt_ty.?.elem;
                    const vt = self.typeOf(rp.elem);
                    if (et != null and vt != null and et.?.eql(vt.?)) {
                        try self.w("__zy_repeat_of(@as({s}, ", .{try coll.elemTypeName(self, et.?)});
                        try self.emitExpr(rp.elem, scope);
                        try self.ws("), ");
                        try self.emitAsI64(rp.count, scope);
                        try self.ws(")");
                    } else try self.emitExpr(a.value, scope);
                } else try self.emitExpr(a.value, scope);
                try self.ws(")");
                if (swrap) |wr| try self.ws(wr.suffix);
                try self.ws(";\n");
                return;
            }
            if (stgt_ty != null and stgt_ty.?.kind == .bytearray and !stepped) {
                try self.writeIndent();
                try self.ws("__zy_bytearray_setslice(");
                try self.emitExpr(sl.target, scope);
                try self.ws(", ");
                if (sl.lower) |l| try self.emitAsI64(l, scope) else try self.ws("0");
                try self.ws(", ");
                if (sl.upper) |u| try self.emitAsI64(u, scope) else try self.ws("std.math.maxInt(i64)");
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            }
            // On a dynamic value: what it holds decides (a list or bytearray).
            if (stgt_ty != null and stgt_ty.?.kind == .dynamic and stepped) {
                const swrap = try exceptions.wrapFor(self, "ValueError");
                try self.writeIndent();
                if (swrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_any_setslice_step{s}(", .{if (swrap != null) "_try" else ""});
                try self.emitExpr(sl.target, scope);
                try self.ws(", ");
                for ([_]?*Node{ sl.lower, sl.upper }) |b| {
                    if (b) |x| {
                        try self.ws("@as(?i64, ");
                        try self.emitAsI64(x, scope);
                        try self.ws("), ");
                    } else try self.ws("null, ");
                }
                try self.emitAsI64(sl.step.?, scope);
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(")");
                if (swrap) |wr| try self.ws(wr.suffix);
                try self.ws(";\n");
                return;
            }
            if (stgt_ty != null and stgt_ty.?.kind == .dynamic and !stepped) {
                try self.writeIndent();
                try self.ws("__zy_any_setslice(");
                try self.emitExpr(sl.target, scope);
                try self.ws(", ");
                if (sl.lower) |l| try self.emitAsI64(l, scope) else try self.ws("0");
                try self.ws(", ");
                if (sl.upper) |u| try self.emitAsI64(u, scope) else try self.ws("std.math.maxInt(i64)");
                try self.ws(", ");
                try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            }
            if (stgt_ty != null and stgt_ty.?.kind == .list) {
                try self.writeIndent();
                try self.ws("__zy_list_setslice(@constCast(&");
                try self.emitExpr(sl.target, scope);
                try self.ws("), ");
                if (sl.lower) |l| try self.emitAsI64(l, scope) else try self.ws("0");
                try self.ws(", ");
                if (sl.upper) |u| try self.emitAsI64(u, scope) else try self.ws("std.math.maxInt(i64)");
                try self.ws(", ");
                // The new items as the list's own (a list of them).
                const vty = self.typeOf(a.value);
                if (vty != null and vty.?.kind == .list) try self.emitCoerced(a.value, stgt_ty, scope) else try self.emitExpr(a.value, scope);
                try self.ws(");\n");
                return;
            }
        }
        // `obj.nuevo = v` con un nombre que la clase no declara, o `obj.m = v`
        // sombreando un método no-property de la clase: atributo propio de ese
        // objeto (`__ZyXattr`), como en Python.
        if (tn.kind == .member and (self.isXattr(tn.data.member.target, tn.data.member.name) or blk_sh: {
            const r0 = self.typeOf(tn.data.member.target) orelse break :blk_sh false;
            const r = if (r0.kind == .optional and r0.elem != null) r0.elem.? else r0;
            break :blk_sh r.kind == .instance and !r.is_class_ref and !r.is_polymorphic and
                self.m.classes.contains(r.class_name) and
                self.m.classMethod(r.class_name, tn.data.member.name) != null and
                !self.m.isProperty(r.class_name, tn.data.member.name) and
                self.m.fieldType(r.class_name, tn.data.member.name) == null;
        }) and
            (a.raw_attr or !self.classDefinesDunder(self.objClassName(tn.data.member.target), "__setattr__")))
        {
            // A class with `__slots__` all the way up has no
            // `__dict__`: a new attribute is an AttributeError.
            const cn = self.objClassName(tn.data.member.target);
            if (allSlotted(self, cn) and !inSlots(self, cn, tn.data.member.name)) {
                const msg = try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}' and no __dict__ for setting new attributes", .{ Codegen.displayName(cn), tn.data.member.name });
                const lit = try self.arena.create(Node);
                lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = msg } } };
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "AttributeError" } } };
                const args = try self.arena.alloc(*Node, 1);
                args[0] = lit;
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                const r = try self.arena.create(Node);
                r.* = .{ .kind = .raise_stmt, .line = node.line, .col = node.col, .file = node.file, .data = .{ .raise_stmt = .{ .value = call } } };
                // The value is still evaluated first, as in Python. (A name
                // reads nothing: Zig takes discarding a variable used
                // elsewhere for an error.)
                if (a.value.kind != .identifier) {
                    try self.writeIndent();
                    try self.ws("_ = ");
                    try self.emitExpr(a.value, scope);
                    try self.ws(";\n");
                }
                try exceptions.emitRaise(self, r, scope);
                return;
            }
            try self.writeIndent();
            try self.ws("__zy_xattr_set(");
            try self.emitObjTarget(tn.data.member.target, tn.data.member.name, node.line, scope);
            try self.w(", \"{s}\", ", .{tn.data.member.name});
            try self.emitExpr(a.value, scope);
            try self.ws(");\n");
            return;
        }
        // Dynamic attribute write: `obj.attr = v` where the class
        // defines `__setattr__`. In Python `__setattr__` intercepts
        // *every* attribute assignment, so route the write through it
        // (a property's too; class-variable writes were handled and
        // returned above). Emits `Class___setattr__(&obj, "attr", v)`.
        if (tn.kind == .member) {
            const sa_ty = self.typeOf(tn.data.member.target);
            const in_setattr = self.cur_method_name != null and
                std.mem.eql(u8, self.cur_method_name.?, "__setattr__");
            if (sa_ty != null and sa_ty.?.kind == .instance and
                !sa_ty.?.is_class_ref and !in_setattr and !a.raw_attr and
                self.classDefinesDunder(sa_ty.?.class_name, "__setattr__"))
            {
                // A `__setattr__` that raises (`Context` of decimal refuses
                // unknown names): the error goes on like any other.
                const mangled = try std.fmt.allocPrint(self.arena, "{s}___setattr__", .{sa_ty.?.class_name});
                const raises = exceptions.methodRaises(self, mangled);
                const wr: exceptions.RaiseWrap = if (raises) (if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" }) else .{};
                try self.writeIndent();
                try self.w("_ = {s}{s}(", .{ wr.prefix, mangled });
                try self.emitReceiverPtr(tn.data.member.target, scope);
                try self.w(", \"{s}\", ", .{tn.data.member.name});
                // The value as the method's parameter takes it.
                const vparam: ?*Type = if (self.m.methodNamed(mangled)) |mi| (if (mi.params.len >= 3) mi.params[2].ty else null) else null;
                const vtn: ?[]const u8 = if (vparam) |vp| (if (vp.kind == .unknown) null else try types.zigTypeName(self.arena, vp)) else null;
                if (vtn != null and std.mem.eql(u8, vtn.?, "anytype")) {
                    try self.emitExpr(a.value, scope);
                } else if (vtn) |t| {
                    try self.w("__zy_conv_as({s}, ", .{t});
                    try self.emitExpr(a.value, scope);
                    try self.ws(")");
                } else try self.emitExpr(a.value, scope);
                try self.w("){s};\n", .{wr.suffix});
                return;
            }
        }
        // Un campo del que su objeto es el dueño único: lo que había
        // dentro queda inalcanzable en cuanto se pisa, así que se
        // suelta. Es la liberación que ni la local de función ni la de
        // bucle pueden hacer —para ellas el valor "escapó" al guardarse
        // en el campo—, y es justo el patrón que pierde toda la memoria
        // de un bucle de fotogramas. Ver `owned.zig`.
        //
        // El orden importa: primero el valor nuevo, luego soltar el
        // viejo, luego guardar. `self.buf = [x for x in self.buf if x]`
        // lee el valor viejo para construir el nuevo; soltarlo antes
        // sería recorrer memoria ya devuelta. Y como el nuevo es por
        // construcción una reserva recién hecha, no puede ser el viejo.
        // A field some `del` may have removed (or the object was born
        // without): storing it brings it back, once the value is made (the
        // value may read whether it is there, `getattr(self, "x", [])`).
        const undel = tn.kind == .member and @import("unpack_and_del.zig").attrDeleted(self, tn.data.member.name) and
            (if (self.typeOf(tn.data.member.target)) |ot| ot.kind == .instance and !ot.is_class_ref else false);
        const owned_store = tn.kind == .member and isOwnedFieldStore(self, tn);
        var own_id: u32 = 0;
        if (owned_store) {
            own_id = self.tmp_counter;
            self.tmp_counter += 1;
            try self.writeIndent();
            try self.w("const __own{d} = ", .{own_id});
        } else {
            try self.writeIndent();
            self.store_target = tn.kind == .member;
            try self.emitExpr(tn, scope);
            self.store_target = false;
            try self.ws(" = ");
        }
        // `self.mov = []` con el campo ya resuelto como `list[f64]`: el
        // literal vacío por su cuenta cae en el tipo por defecto. Se
        // emite con el tipo del campo, que es su destino.
        if (a.value.kind == .none_literal and tn.kind == .member) {
            // `self.x = None`: None in whatever the field holds (an
            // optional's null, a dynamic value's None).
            try self.ws("__zy_conv_as(@TypeOf(");
            try self.emitExpr(tn, scope);
            try self.ws("), null)");
        } else if (tn.kind == .member and isEmptyContainer(a.value)) {
            // The empty literal takes the type of the field as emitted
            // (a method copied into a subclass may see another one).
            try self.ws("__zy_empty_as(@TypeOf(");
            try self.emitExpr(tn, scope);
            try self.ws("), ");
            try self.emitExpr(a.value, scope);
            try self.ws(")");
        } else {
            // Coaccionar al tipo del campo: en Python `p.x = 24` sobre
            // un campo float es lo mismo que `24.0`, y aquí hay que
            // convertirlo.
            try self.emitCoerced(a.value, fieldTypeOf(self, tn), scope);
        }
        try self.ws(";\n");
        if (owned_store) {
            try self.writeIndent();
            try self.ws("__zy_free_value(");
            try self.emitExpr(tn, scope);
            try self.ws(");\n");
            try self.writeIndent();
            self.store_target = tn.kind == .member;
            try self.emitExpr(tn, scope);
            self.store_target = false;
            try self.w(" = __own{d};\n", .{own_id});
        }
        if (undel) {
            try self.writeIndent();
            try self.ws("__zy_field_undel(");
            try self.emitExpr(tn.data.member.target, scope);
            try self.w(", \"{s}\");\n", .{tn.data.member.name});
        }
        return;
    }
    // Promoted i128 accumulator: declare as a native register int and
    // initialize from the integer value directly (no ZyInt boxing).
    if (!scope.has(a.target) and self.isI128Acc(a.target)) {
        try self.writeIndent();
        try scope.put(a.target, try self.store.mkNativeInt(128, true));
        try self.w("var {s}: i128 = ", .{try self.sanitizeIdent(a.target)});
        try self.emitAsI128(a.value, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        return;
    }
    // Reassignment of a promoted i128 accumulator (`r = r * n`): keep
    // the value in the native register by evaluating the RHS entirely
    // in i128, instead of routing through ZyInt (which would mismatch
    // the variable's i128 type). This is the assignment counterpart of
    // the `aug_assign` i128 path below.
    if (scope.has(a.target) and self.isI128Acc(a.target)) {
        try self.writeIndent();
        try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
        try self.emitAsI128(a.value, scope);
        try self.ws(";\n");
        return;
    }
    if (!scope.has(a.target) and self.isU64Var(a.target)) {
        try self.writeIndent();
        try scope.put(a.target, try self.store.mkInt(64, true));
        try self.w("var {s}: u64 = ", .{try self.sanitizeIdent(a.target)});
        try @import("../fastu64.zig").emitAsU64(self, a.value, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        return;
    }
    if (scope.has(a.target) and self.isU64Var(a.target)) {
        try self.writeIndent();
        try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
        try @import("../fastu64.zig").emitAsU64(self, a.value, scope);
        try self.ws(";\n");
        return;
    }

    // Una local dueña de su valor (`ownedLocalOk`): al reasignarla se
    // suelta el anterior, en el mismo orden que un campo propio: el
    // valor nuevo (que puede leer el viejo), soltar el viejo, guardar.
    if (scope.has(a.target) and self.owned_locals.contains(a.target) and !self.captureIsPtr(a.target)) {
        if (scope.lookup(a.target)) |old_ty| {
            if (self.typeOf(a.value)) |vt| {
                // (Two Python ints are the one representation, whatever
                // else their types say.)
                const native_list_lit = self.isNativeIntList(a.target) and a.value.kind == .list;
                const native_set_lit = self.isNativeIntSet(a.target) and a.value.kind == .set;
                if (old_ty.eql(vt) or native_list_lit or native_set_lit or (Codegen.typeIsBoxedInt(old_ty) and Codegen.typeIsBoxedInt(vt))) {
                    const oid = self.tmp_counter;
                    self.tmp_counter += 1;
                    const nm = try self.sanitizeIdent(a.target);
                    try self.writeIndent();
                    try self.w("const __own{d} = ", .{oid});
                    if (native_list_lit) {
                        try self.emitNativeIntList(a.value, scope);
                    } else if (native_set_lit) {
                        try self.emitNativeIntSet(a.value, scope);
                    } else {
                        try self.emitCoerced(a.value, old_ty, scope);
                    }
                    try self.ws(";\n");
                    try self.writeIndent();
                    // (A Python int: unless the new value is the same box.)
                    if (Codegen.typeIsBoxedInt(old_ty)) try self.w("__zy_int_drop({s}, __own{d});\n", .{ nm, oid }) else try self.w("__zy_free_value({s});\n", .{nm});
                    try self.writeIndent();
                    try self.w("{s} = __own{d};\n", .{ nm, oid });
                    return;
                }
            }
        }
    }
    try self.writeIndent();
    // Un nombre capturado por puntero ya existe fuera: nunca se
    // declara aquí, se asigna a través del puntero.
    var declared = scope.has(a.target) or self.captureIsPtr(a.target);
    // Reasignación con otro tipo: en Python la variable anterior deja
    // de ser alcanzable, así que aquí se declara otra al lado y el
    // nombre pasa a referirse a ella (ver `versionName`). Zig no deja
    // reatar un identificador, pero sí tener dos.
    var fresh_name: ?[]const u8 = null;
    // A rebinding to another type (the monomorphizer marks it): from here
    // on the name is another Zig variable.
    if (declared and node.rebinds) {
        fresh_name = try self.freshName(a.target);
        declared = false;
    }
    var target_ty: ?*Type = null;
    var own_ty: ?[]const u8 = null;
    var any_decl = false;
    // A variable bound again to None (`__zy_clear_optional`).
    var cleared: ?[]const u8 = null;
    // Native-int list local: declare/assign as `ZyList(i64)` and emit
    // the literal with native i64 elements (no per-element boxing).
    if (self.isNativeIntList(a.target) and a.value.kind == .list) {
        if (!declared) {
            const vty = self.typeOf(a.value) orelse try self.store.mkUnknown();
            try scope.put(a.target, vty);
            try self.w("var {s}: ZyList(i64) = ", .{try self.sanitizeIdent(a.target)});
        } else {
            try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
        }
        try self.emitNativeIntList(a.value, scope);
        try self.ws(";\n");
        try emitFnLocalFreeAt(self, node, a.target, declared);
        if (node.unused_decl) {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        } else {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        }
        return;
    }
    // Native-int set local: declare/assign as `ZySet(i64)` and emit the
    // literal with native i64 elements (no per-element boxing).
    if (self.isNativeIntSet(a.target) and a.value.kind == .set) {
        if (!declared) {
            const vty = self.typeOf(a.value) orelse try self.store.mkUnknown();
            try scope.put(a.target, vty);
            try self.w("var {s}: ZySet(i64) = ", .{try self.sanitizeIdent(a.target)});
        } else {
            try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
        }
        try self.emitNativeIntSet(a.value, scope);
        try self.ws(";\n");
        try emitFnLocalFreeAt(self, node, a.target, declared);
        if (node.unused_decl) {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        } else {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
        }
        return;
    }
    if (!declared) {
        // El tipo con el que se declara es el de **la variable**, que
        // el monomorfizador anota en la propia sentencia: puede ser más
        // ancho que el del valor (`r = 2*3` y más abajo `r = 0.5` la
        // hacen float). El del valor solo sirve de respaldo.
        const vty = self.typeOf(node) orelse self.typeOf(a.value) orelse try self.store.mkUnknown();
        // A new binding of the name: the value still reads the old one.
        if (fresh_name == null) try scope.put(a.target, vty);
        target_ty = vty;
        // Con nombre nuevo se escribe tal cual: el alias se registra
        // *después* de emitir el valor, porque el valor todavía puede
        // leer la variable anterior (`g = [g]`).
        const decl_name = fresh_name orelse try self.sanitizeIdent(a.target);
        if (self.addr_taken.contains(a.target)) {
            // Celda: la variable vive en el montón porque una función
            // anidada la asigna y puede sobrevivir a esta.
            try self.w("const {s} = __zy_cell(@as({s}, ", .{ decl_name, try self.declTypeName(vty, a.type_annot) });
            try self.emitCoerced(a.value, vty, scope);
            try self.ws("));\n");
            // Another variable from here on (`xs = tuple(xs)` over a list
            // a closure shares): the name refers to the new cell, as below.
            if (fresh_name) |fresh| {
                try scope.put(a.target, vty);
                if (self.block_depth > 1) try self.block_aliases.append(self.arena, .{ .name = a.target, .prev = self.name_alias.get(a.target), .depth = self.block_depth });
                try self.name_alias.put(a.target, fresh);
            }
            try emitFnLocalFreeAt(self, node, a.target, declared);
            return;
        }
        if (node.mut_decl and vty.kind == .generator and a.type_annot == null) {
            // Un iterador (`it = iter(xs)`, un generador) que `next`
            // avanza: `var`, con el tipo que dé el valor.
            try self.w("var {s} = ", .{decl_name});
        } else if (node.mut_decl or (fresh_name != null and vty.kind != .unknown)) {
            // A new binding of a name may be assigned again after it.
            // Mutable variables need an explicit, fixed-size type so that
            // comptime_int/comptime_float literals become runtime values.
            const tn = try self.declTypeName(vty, a.type_annot);
            try self.w("var {s}: {s} = ", .{ decl_name, tn });
            // (A value of any type: whatever the expression gives goes in,
            // also when its node's type says dynamic and the emission gives
            // a typed value, `line = input.readline()`.)
            if (std.mem.eql(u8, tn, "ZyAny") and own_ty == null) any_decl = true;
        } else if (vty.kind == .optional and vty.elem != null and vty.elem.?.kind != .unknown and a.value.kind == .none_literal) {
            // `x: int | None = None`: the optional, not the bare null.
            try self.w("const {s}: {s} = ", .{ decl_name, try self.declTypeName(vty, a.type_annot) });
        } else {
            try self.w("const {s} = ", .{decl_name});
        }
    } else if (self.addr_taken.contains(a.target) and !self.isCaptured(a.target)) {
        target_ty = scope.lookup(a.target);
        try self.w("{s}.* = ", .{try self.sanitizeIdent(a.target)});
    } else if (self.captureIsPtr(a.target)) {
        // Un `nonlocal`: la asignación va al puntero capturado, que es
        // la variable de la función de fuera.
        target_ty = scope.lookup(a.target);
        try self.w("{s}.{s}.* = ", .{ self.capture_recv, try self.sanitizeIdent(a.target) });
    } else {
        // Reassignment (or a hoisted var): coerce the value to the
        // variable's declared type (e.g. int -> f64, T -> ?T).
        target_ty = scope.lookup(a.target);
        const nm = try self.sanitizeIdent(a.target);
        try self.w("{s} = ", .{nm});
        // Of no known type here: the Zig variable's own.
        if (target_ty == null or target_ty.?.kind == .unknown) own_ty = nm;
        if (a.value.kind == .none_literal) cleared = nm;
    }
    if (own_ty) |nm| {
        try self.w("__zy_conv_as(@TypeOf({s}), ", .{nm});
        try self.emitExpr(a.value, scope);
        try self.ws(")");
    } else if (any_decl) {
        try self.ws("__zy_conv_as(ZyAny, ");
        try self.emitCoerced(a.value, target_ty, scope);
        try self.ws(")");
    } else try self.emitCoerced(a.value, target_ty, scope);
    try self.ws(";\n");
    // Bound again to None: what it held goes from its storage too (Zig
    // leaves an optional's old payload in place, and the collector, which
    // scans memory, would keep it alive).
    if (cleared) |nm| {
        try self.writeIndent();
        try self.w("__zy_clear_optional(&{s});\n", .{nm});
    }
    // Another text: not a buffer this variable grew (strbuild.zig).
    if (@import("../strbuild.zig").grows(self, a.target)) {
        try self.writeIndent();
        try self.w("__zcap_{s} = 0;\n", .{a.target});
    }
    if (fresh_name != null) if (target_ty) |tt| try scope.put(a.target, tt);
    // Reasignar deshace la prueba: lo que se acaba de guardar puede ser
    // None otra vez (`n = n.sig` es justo eso).
    // A value that is never None (`field = str(n) + field`) keeps it.
    const never_none = if (self.typeOf(a.value)) |vt| vt.kind != .optional and vt.kind != .none and vt.kind != .dynamic and vt.kind != .unknown and vt.kind != .void else false;
    if (a.target.len > 0 and !(never_none and self.narrowed.contains(a.target))) _ = self.narrowed.remove(a.target);
    if (fresh_name) |fresh| {
        if (self.block_depth > 1) try self.block_aliases.append(self.arena, .{ .name = a.target, .prev = self.name_alias.get(a.target), .depth = self.block_depth });
        try self.name_alias.put(a.target, fresh);
    }
    // Nivel 0 de función: lo que se crea aquí y no sale de aquí se
    // libera al salir, con un `defer` que cubre todos los `return` y
    // corre en orden inverso al de creación, como el pool necesita.
    try emitFnLocalFreeAt(self, node, a.target, declared);
    if (node.unused_decl) {
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
    } else if (node.addr_decl or !declared) {
        // Mutated in place but never rebound: take its address so
        // Zig does not flag the `var` as "never mutated". A constant
        // too: its only uses may sit in a branch this specialization
        // drops (`if p is None:` with `p` known to be None). A `var` too:
        // its only rebinding may sit in an `except` that can never run.
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{fresh_name orelse try self.sanitizeIdent(a.target)});
    }
}


/// A write through a container that may be None (`y[k] = v`, `y[k] += v`,
/// `del y[k]` with `y` an optional): one rule for every such write.
pub const OptionalWrite = struct { recv: *Node, scope: Scope, name: []const u8 };

/// Opens a block whose `__zywN` points at the container inside the optional
/// `recv` (`emitUnwrapOrRaise`). The statement is then emitted again with
/// `recv` replaced by the returned stand-in (a cell typed as what the
/// optional holds) in the returned scope, and `closeOptionalWrite` closes
/// the block. Null when `recv` is not an optional.
pub fn openOptionalWrite(self: *Codegen, recv: *Node, scope: *Scope, line: usize, what: []const u8) CodegenError!?OptionalWrite {
    const ot = self.typeOf(recv) orelse return null;
    if (ot.kind != .optional) return null;
    const payload = ot.elem orelse return null;
    var tid: u32 = 0;
    for (self.store.types.items, 0..) |t, i| if (t == payload) {
        tid = @intCast(i + 1);
        break;
    };
    if (tid == 0) return null;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const name = try std.fmt.allocPrint(self.arena, "__zyw{d}", .{n});
    try self.writeIndent();
    try self.w("{{ const {s} = ", .{name});
    try expr_mod.emitUnwrapOrRaise(self, recv, scope, line, what, true);
    try self.ws(";\n");
    self.indent += 1;
    // A cell: the name reads as `__zywN.*`.
    try self.addr_taken.put(name, {});
    const id = try self.arena.create(Node);
    id.* = .{ .kind = .identifier, .line = recv.line, .col = recv.col, .type_id = tid, .data = .{ .identifier = .{ .name = name } } };
    var sc = Scope.initChild(self.arena, scope);
    try sc.put(name, payload);
    return .{ .recv = id, .scope = sc, .name = name };
}

pub fn closeOptionalWrite(self: *Codegen, ow: OptionalWrite) CodegenError!void {
    _ = self.addr_taken.remove(ow.name);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// Emit a fresh `ZyList` holding `elems` (used for the starred target of a
/// tuple-literal unpack, where every position is known at compile time).
pub fn emitElemsAsList(self: *Codegen, elems: []*Node, snap: []const []const u8, scope: *Scope) CodegenError!void {
    const et: []const u8 = if (elems.len > 0) blk: {
        const t = self.typeOf(elems[0]) orelse break :blk "ZyInt";
        break :blk types.zigTypeName(self.arena, t) catch "ZyInt";
    } else "ZyInt";
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__stblk{d}: {{ var __st{d} = ZyList({s}).init(); ", .{ n, n, et });
    for (elems, 0..) |e, i| {
        try self.w("__st{d}.append(", .{n});
        if (snap.len > i) {
            try self.ws(snap[i]);
        } else {
            try self.emitExpr(e, scope);
        }
        try self.ws("); ");
    }
    try self.w("break :__stblk{d} __st{d}; }}", .{ n, n });
}


/// `[v] * n` (o `n * [v]`): el elemento y la cuenta.
pub fn repeatOfOne(n: *Node) ?struct { elem: *Node, count: *Node } {
    if (n.kind != .binary_op or n.data.binary_op.op != .mul) return null;
    const b = n.data.binary_op;
    if (b.left.kind == .list and b.left.data.list.elements.len == 1 and b.left.data.list.elements[0].kind != .star_expr) return .{ .elem = b.left.data.list.elements[0], .count = b.right };
    if (b.right.kind == .list and b.right.data.list.elements.len == 1 and b.right.data.list.elements[0].kind != .star_expr) return .{ .elem = b.right.data.list.elements[0], .count = b.left };
    return null;
}


/// Whether every class in the chain of `class_name` declares `__slots__`
/// (instances then have no `__dict__` for new attributes).
pub fn allSlotted(self: *Codegen, class_name: []const u8) bool {
    var cur: ?[]const u8 = class_name;
    var guard: usize = 0;
    var any = false;
    while (cur) |cn| : (guard += 1) {
        if (guard > 64) return false;
        const cnode = self.m.classes.get(cn) orelse return false;
        const cd = cnode.data.class_def;
        if (cd.slots == null) return false;
        // `"__dict__"` among the slots: the objects have one.
        for (cd.slots.?) |sl| if (std.mem.eql(u8, sl, "__dict__")) return false;
        any = true;
        cur = cd.base;
    }
    return any;
}

/// Whether `name` is listed in the `__slots__` of `class_name` or a base.
fn inSlots(self: *Codegen, class_name: []const u8, name: []const u8) bool {
    var cur: ?[]const u8 = class_name;
    var guard: usize = 0;
    while (cur) |cn| : (guard += 1) {
        if (guard > 64) return false;
        const cnode = self.m.classes.get(cn) orelse return false;
        const cd = cnode.data.class_def;
        if (cd.slots) |sl| for (sl) |s| if (std.mem.eql(u8, s, name)) return true;
        cur = cd.base;
    }
    return false;
}

/// El tipo declarado del campo al que apunta `obj.campo`, o null si no se sabe.
pub fn fieldTypeOf(self: *Codegen, tn: *Node) ?*Type {
    if (tn.kind != .member) return null;
    const ot = self.typeOf(tn.data.member.target) orelse return null;
    const inst = if (ot.kind == .optional) (ot.elem orelse return null) else ot;
    if (inst.kind != .instance) return null;
    const fm = self.m.class_fields.get(inst.class_name) orelse return null;
    return fm.get(tn.data.member.name);
}

fn isEmptyContainer(v: *Node) bool {
    return switch (v.kind) {
        .list => v.data.list.elements.len == 0,
        .dict => v.data.dict.entries.len == 0,
        .set => v.data.set.elements.len == 0,
        else => false,
    };
}

/// Is `name` assigned (plainly or with `op=`) somewhere in `body`, other
/// than as an extra target of a chained assignment?
fn rebindsElsewhere(body: []const *Node, name: []const u8) bool {
    const C = struct {
        name: []const u8,
        found: bool = false,
        fn f(c: *@This(), n: *Node) void {
            if (c.found) return;
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, c.name)) {
                    c.found = true;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, c.name)) {
                    c.found = true;
                },
                else => {},
            }
            ast.forEachChild(n, c, f);
        }
    };
    var c = C{ .name = name };
    for (body) |st| C.f(&c, st);
    return c.found;
}


/// The text of a number literal (`0`, `-1`, `0.5`) that a `Ptr` element of
/// type `e` holds exactly as Python's store gives it: an integer within its
/// range, an integer a float element holds exactly, or a float (rounded to
/// a narrower float through f64, as the store converts it). Null:
/// converted as any value is.
fn ptrLiteral(arena: std.mem.Allocator, e: *types.Type, v: *Node) !?[]const u8 {
    var n = v;
    var neg = false;
    if (n.kind == .unary_op and n.data.unary_op.op == .neg) {
        neg = true;
        n = n.data.unary_op.operand;
    }
    if (n.kind == .int_literal) {
        const x: i128 = if (neg) -n.data.int_literal.value else n.data.int_literal.value;
        if (e.kind == .float) {
            // (An integer a float of that width holds exactly.)
            const mant: u7 = if (e.float.bits <= 32) 24 else 53;
            if (@abs(x) > (@as(u128, 1) << mant)) return null;
            return try std.fmt.allocPrint(arena, "{d}.0", .{x});
        }
        if (e.kind != .int or e.int.boxed or e.int.bits > 64) return null;
        const bits = e.int.bits;
        const lo: i128 = if (e.int.signed) -(@as(i128, 1) << @intCast(bits - 1)) else 0;
        const hi: i128 = if (e.int.signed) (@as(i128, 1) << @intCast(bits - 1)) - 1 else (@as(i128, 1) << @intCast(bits)) - 1;
        if (x < lo or x > hi) return null;
        return try std.fmt.allocPrint(arena, "{d}", .{x});
    }
    if (n.kind == .float_literal and e.kind == .float) {
        const f = if (neg) -n.data.float_literal.value else n.data.float_literal.value;
        if (!std.math.isFinite(f)) return null;
        if (e.float.bits == 64) return try std.fmt.allocPrint(arena, "{e}", .{f});
        return try std.fmt.allocPrint(arena, "@as(f{d}, @floatCast(@as(f64, {e})))", .{ e.float.bits, f });
    }
    return null;
}


/// `x.name = v` with `x` an object of a hierarchy (`__ZyPoly_*`) where some
/// class has a property `name` with a setter: each class of the union does
/// what Python does for it, its setter, or its field. True when emitted.
fn polyPropertyStore(self: *Codegen, tn: *Node, value: *Node, scope: *Scope) CodegenError!bool {
    const rt = self.typeOf(tn.data.member.target) orelse return false;
    if (rt.kind != .instance or !rt.is_polymorphic or rt.is_class_ref) return false;
    const name = tn.data.member.name;
    const subs = self.m.polySubclasses(rt.class_name);
    // (A setter in some class, or a field some class lacks: Python gives
    // that object an attribute of its own.)
    var any = false;
    for (subs) |sub| if (self.m.hasSetter(sub, name) or self.m.fieldType(sub, name) == null) {
        any = true;
    };
    if (!any) return false;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.writeIndent();
    try self.w("{{ const __psv{d} = ", .{n});
    try self.emitExpr(value, scope);
    try self.ws("; switch (");
    try self.emitExpr(tn.data.member.target, scope);
    try self.ws(") {\n");
    for (subs) |sub| {
        try self.writeIndent();
        try self.w("    .{s} => |__pv| ", .{sub});
        if (self.m.hasSetter(sub, name)) {
            var setter: ?[]const u8 = null;
            for (self.m.methods.items) |mi| if (mi.is_setter and std.mem.eql(u8, mi.class_name, sub) and std.mem.eql(u8, mi.method_name, name)) {
                setter = mi.mangled_name;
                break;
            };
            if (setter) |sn| {
                const wrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, sn)) try exceptions.raiseWrap(self) else .{};
                var spt: ?*Type = null;
                if (self.m.methodNamed(sn)) |mi| if (mi.params.len == 2) {
                    spt = mi.params[1].ty;
                };
                const ptn = if (spt) |t| try self.paramTypeName(t) else "anytype";
                if (std.mem.eql(u8, ptn, "anytype")) {
                    try self.w("{s}{s}(__pv, __psv{d}){s},\n", .{ wrap.prefix, sn, n, wrap.suffix });
                } else try self.w("{s}{s}(__pv, __zy_conv_as({s}, __psv{d})){s},\n", .{ wrap.prefix, sn, ptn, n, wrap.suffix });
                continue;
            }
        }
        if (self.m.fieldType(sub, name) != null) {
            try self.w("__pv.{s} = __zy_conv_as(@TypeOf(__pv.{s}), __psv{d}),\n", .{ try self.fieldIdent(name), try self.fieldIdent(name), n });
        } else {
            // (A class with neither: Python gives the object an attribute of
            // its own; here, its dynamic attributes.)
            try self.w("__zy_setattr(__pv, \"{s}\", __psv{d}),\n", .{ name, n });
        }
    }
    try self.writeIndent();
    try self.ws("} }\n");
    return true;
}
