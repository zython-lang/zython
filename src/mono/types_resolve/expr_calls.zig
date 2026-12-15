//! Types of calls: functions, methods, constructors, `super()`, closures,
//! builtins and their specialization with the argument types.
//!
//! Part of `types_resolve.zig` (split from it; the index re-exports every name).

const std = @import("std");
const excbind = @import("../../excbind.zig");
const stdlib = @import("../../stdlib/mod.zig");
const arrmod = @import("../../stdlib/arrays.zig");
const static_none = @import("../../static_none.zig");
const nummethods = @import("../../nummethods.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const typechecker = @import("../../typechecker.zig");
const Node = ast.Node;
const Type = types.Type;
const mono = @import("../mod.zig");
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const Scope = mono.Scope;
const VarInfo = mono.VarInfo;
const isSetterDecorated = mono.isSetterDecorated;
const classes = @import("../classes.zig");
const instances = @import("../instances.zig");
const dcmod = @import("../dataclasses.zig");
const collmod = @import("../collections.zig");
const anyScalar = @import("expr_operators.zig").anyScalar;
const constIntOf = @import("expr_operators.zig").constIntOf;
const numericDunder = @import("expr_operators.zig").numericDunder;
const comparisonDunder = @import("expr_operators.zig").comparisonDunder;
const reflectedDunder = @import("expr_operators.zig").reflectedDunder;
const classVarType = @import("expr_names_members.zig").classVarType;
const classFnAttr = @import("expr_names_members.zig").classFnAttr;
const classAttr = @import("expr_names_members.zig").classAttr;
const classAttrWhenRuns = @import("expr_names_members.zig").classAttrWhenRuns;
const optPayload = @import("expr_names_members.zig").optPayload;
const unwrapOptNode = @import("expr_names_members.zig").unwrapOptNode;
const optArgMsg = @import("expr_names_members.zig").optArgMsg;
const binOpSymbol = @import("expr_operators.zig").binOpSymbol;
const pyTypeName = @import("expr_operators.zig").pyTypeName;
const classVarMap = @import("expr_names_members.zig").classVarMap;
const iterOver = @import("expr_containers.zig").iterOver;
const walkStmt = @import("../types_resolve.zig").walkStmt;
const walkAssignStmt = @import("stmt_assign.zig").walkAssignStmt;
const walkReturnStmt = @import("stmt_control.zig").walkReturnStmt;
const walkIfStmt = @import("stmt_control.zig").walkIfStmt;
const walkWhileStmt = @import("stmt_control.zig").walkWhileStmt;
const walkForStmt = @import("stmt_control.zig").walkForStmt;
const walkAugAssignStmt = @import("stmt_assign.zig").walkAugAssignStmt;
const walkDelStmt = @import("stmt_assign.zig").walkDelStmt;
const walkTupleUnpackStmt = @import("stmt_assign.zig").walkTupleUnpackStmt;
const walkNestedDefStmt = @import("stmt_control.zig").walkNestedDefStmt;
const walkTryStmt = @import("stmt_control.zig").walkTryStmt;
const walkMatchStmt = @import("stmt_control.zig").walkMatchStmt;
const walkWithStmt = @import("stmt_control.zig").walkWithStmt;
const walkExpr = @import("../types_resolve.zig").walkExpr;
const walkExprInner = @import("../types_resolve.zig").walkExprInner;
const walkIdentifierExpr = @import("expr_names_members.zig").walkIdentifierExpr;
const walkBinaryOpExpr = @import("expr_operators.zig").walkBinaryOpExpr;
const walkUnaryOpExpr = @import("expr_operators.zig").walkUnaryOpExpr;
const walkListExpr = @import("expr_containers.zig").walkListExpr;
const walkIndexExpr = @import("expr_containers.zig").walkIndexExpr;
const walkSliceExpr = @import("expr_containers.zig").walkSliceExpr;
const walkDictExpr = @import("expr_containers.zig").walkDictExpr;
const walkSetExpr = @import("expr_containers.zig").walkSetExpr;
const walkListCompExpr = @import("expr_containers.zig").walkListCompExpr;
const walkDictCompExpr = @import("expr_containers.zig").walkDictCompExpr;
const walkMemberExpr = @import("expr_names_members.zig").walkMemberExpr;
const walkLambdaExpr = @import("expr_names_members.zig").walkLambdaExpr;
const walkYieldExpr = @import("expr_names_members.zig").walkYieldExpr;
const walkIfExpr = @import("expr_operators.zig").walkIfExpr;
const iterElemMono = @import("expr_containers.zig").iterElemMono;
const iterObjElem = @import("expr_containers.zig").iterObjElem;
const walkDictIterFor = @import("stmt_control.zig").walkDictIterFor;
const empty_literals = @import("empty_literals.zig");
const objItemAugAssign = @import("stmt_assign.zig").objItemAugAssign;
const isUnresolvedNone = @import("empty_literals.zig").isUnresolvedNone;
const isEmptyCollLiteral = @import("empty_literals.zig").isEmptyCollLiteral;
const widensToOptional = @import("type_rules.zig").widensToOptional;
const fieldConflict = @import("type_rules.zig").fieldConflict;
const typeHasHole = @import("type_rules.zig").typeHasHole;
const declAnnotated = @import("empty_literals.zig").declAnnotated;
const widenElemFromAppend = @import("empty_literals.zig").widenElemFromAppend;
const quietType = @import("type_rules.zig").quietType;
const priorType = @import("type_rules.zig").priorType;
const unpackedType = @import("type_rules.zig").unpackedType;
const dynifyType = @import("type_rules.zig").dynifyType;
const dynifyNode = @import("type_rules.zig").dynifyNode;
const dynifyElements = @import("type_rules.zig").dynifyElements;
const mergeRet = @import("stmt_control.zig").mergeRet;
const dynNarrowType = @import("narrowing.zig").dynNarrowType;
const isTopStmt = @import("type_rules.zig").isTopStmt;
const OptSaved = @import("narrowing.zig").OptSaved;
const narrowOptIn = @import("narrowing.zig").narrowOptIn;
const restoreOpt = @import("narrowing.zig").restoreOpt;
const narrowNoneAfterIf = @import("narrowing.zig").narrowNoneAfterIf;
const monoNoneTest = @import("narrowing.zig").monoNoneTest;
const blockExits = @import("narrowing.zig").blockExits;
const valueAdoptsAnnotation = @import("empty_literals.zig").valueAdoptsAnnotation;
const adoptsDeclType = @import("empty_literals.zig").adoptsDeclType;
const FnCollect = @import("function_values.zig").FnCollect;
const fnNameOf = @import("function_values.zig").fnNameOf;
const markFnValue = @import("function_values.zig").markFnValue;
const callTakesFnValues = @import("function_values.zig").callTakesFnValues;
const collectIn = @import("function_values.zig").collectIn;
const collectFnValues = @import("function_values.zig").collectFnValues;
const fnArityOk = @import("function_values.zig").fnArityOk;
const fnFlowOf = @import("function_values.zig").fnFlowOf;
const recordFnFlow = @import("function_values.zig").recordFnFlow;
const callFuncValue = @import("function_values.zig").callFuncValue;
const callbackParamType = @import("function_values.zig").callbackParamType;
const specializeCallbacks = @import("function_values.zig").specializeCallbacks;

/// Whether a value of type `t` may be an object of a class of the program.
fn mayHoldProgramObj(self: *Monomorphizer, t: *Type) bool {
    return switch (t.kind) {
        .instance => !t.is_class_ref and self.classes.contains(t.class_name),
        .dynamic, .unknown => true,
        .optional => if (t.elem) |e| mayHoldProgramObj(self, e) else false,
        else => false,
    };
}

/// `.call` in `walkExprInner`.
pub fn walkCallExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    // `zip(g, ...)` / `enumerate(g)` with a generator among what it takes:
    // a generator that steps them (desugar `lazyIterHelpers`), not a list of
    // all their items.
    if (node.data.call.callee.kind == .identifier and node.data.call.kwargs.len == 0 and node.data.call.star_args == null and
        node.data.call.star_kwargs == null)
    {
        const cn = node.data.call.callee.data.identifier.name;
        const nargs = node.data.call.args.len;
        const helper: ?[]const u8 = if (std.mem.eql(u8, cn, "zip") and nargs == 2) "__zy_zipgen2" else if (std.mem.eql(u8, cn, "zip") and nargs == 3)
            "__zy_zipgen3"
        else if (std.mem.eql(u8, cn, "enumerate") and (nargs == 1 or nargs == 2)) "__zy_enumgen" else null;
        if (helper) |h| if (self.funcs.contains(h) and scope.lookup(cn) == null and !self.funcs.contains(cn)) {
            var gen = false;
            for (node.data.call.args[0..@min(nargs, if (std.mem.eql(u8, cn, "enumerate")) 1 else nargs)]) |x| {
                if ((try walkExpr(self, x, scope)).kind == .generator) gen = true;
            }
            if (gen) {
                node.data.call.callee.data.identifier.name = h;
                return walkCallExpr(self, node, scope);
            }
        };
    }
    // A call through an alias of classes of no fixed class (`attrgetter`
    // bound to two): the class is called as a value, by its constructor.
    if (node.data.call.callee.kind == .identifier) {
        const cn = node.data.call.callee.data.identifier.name;
        if (!self.classes.contains(cn)) if (@import("../../desugar/classes.zig").class_aliases.get(cn)) |cs| {
            const vt: ?*Type = if (scope.lookup(cn)) |vi| vi.ty else if (self.module_scope) |ms| (if (ms.lookup(cn)) |vi| vi.ty else null) else null;
            if (vt == null or !(vt.?.kind == .instance and vt.?.is_class_ref)) try @import("expr_names_members.zig").classAliasValues(self, cs.items);
        };
    }
    // `reversed(x)` made lazy (genexps.zig `wrapIter`: a generator that only
    // passes on what it iterates) with `x` an object whose class has its own
    // `__reversed__`: what that gives, as Python's `reversed` returns it.
    if (node.data.call.callee.kind == .identifier and std.mem.startsWith(u8, node.data.call.callee.data.identifier.name, "__zy_genexp") and
        node.data.call.args.len == 1 and node.data.call.args[0].kind == .call)
    {
        const inner = node.data.call.args[0].data.call;
        if (inner.callee.kind == .identifier and std.mem.eql(u8, inner.callee.data.identifier.name, "reversed") and inner.args.len == 1 and
            scope.lookup("reversed") == null and identityGenexp(self, node.data.call.callee.data.identifier.name))
        {
            const xt = try walkExpr(self, inner.args[0], scope);
            if (xt.kind == .instance and !xt.is_class_ref and self.classes.contains(xt.class_name) and
                classes.classMethod(self, xt.class_name, "__reversed__") != null)
            {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = inner.args[0], .name = "__reversed__" } } };
                node.data.call = .{ .callee = mem, .args = &.{} };
                return walkExpr(self, node, scope);
            }
        }
    }
    // A call made the bound method's (`callBound`) whose value called is
    // not that bound method any more (its type widened in a later step):
    // back to calling the value.
    if (self.bound_undo.get(node)) |orig| {
        const t = try walkExpr(self, orig, scope);
        const held = optPayload(t) orelse t;
        // (The method called may be read by name now, `methShadowed`: the
        // callee is that read, no member.)
        const same = held.kind == .bound and (node.data.call.callee.kind != .member or
            std.mem.eql(u8, held.class_name, node.data.call.callee.data.member.name));
        if (!same) {
            node.data.call.callee = orig;
            _ = self.bound_undo.remove(node);
        }
    }
    // A method of a file or a builtin container given as a value
    // (`detect_encoding(f.readline)`, `map(d.get, keys)`): a lambda that
    // calls it (stmt_assign.zig `boundContainerMethod`).
    for (node.data.call.args) |a| if (a.kind == .member) try @import("stmt_assign.zig").boundContainerMethod(self, a, scope);
    // `math.outer(*ws)`: a function of `math` of a fixed number of
    // positional arguments given them by `*`: `f(ws[0], ws[1])`, each read
    // where `len(ws)` is exactly that (Python's TypeError otherwise,
    // `__zy_star_item`).
    if (node.data.call.callee.kind == .identifier and node.data.call.star_args != null and node.data.call.args.len == 0 and
        node.data.call.kwargs.len == 0 and node.data.call.star_kwargs == null)
    {
        const cname = node.data.call.callee.data.identifier.name;
        if (scope.lookup(cname) == null) if (arrmod.symName(cname)) |sn| if (arrmod.fixedArity(sn)) |n| {
            const xs = node.data.call.star_args.?;
            const args = try self.arena.alloc(*Node, n);
            for (args, 0..) |*a, i| {
                const mk = struct {
                    fn lit(al: std.mem.Allocator, at: *Node, v: i64) !*Node {
                        const l = try al.create(Node);
                        l.* = .{ .kind = .int_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .int_literal = .{ .value = v, .text = try std.fmt.allocPrint(al, "{d}", .{v}) } } };
                        return l;
                    }
                };
                const cargs = try self.arena.alloc(*Node, 3);
                cargs[0] = xs;
                cargs[1] = try mk.lit(self.arena, node, @intCast(i));
                cargs[2] = try mk.lit(self.arena, node, @intCast(n));
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_star_item" } } };
                a.* = try self.arena.create(Node);
                a.*.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = cargs } } };
            }
            node.data.call.args = args;
            node.data.call.star_args = null;
        };
    }
    // `math.left_shift(x, k)`, `math.bitwise_or(a, b)`...: the operator it
    // is (`x << k`), when an operand is of no fixed type and none is an
    // array known here: the operation when it runs, of the dtype the values
    // give (`ndOp`).
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len == 2 and node.data.call.kwargs.len == 0) {
        const cname = node.data.call.callee.data.identifier.name;
        if (scope.lookup(cname) == null) if (arrmod.symName(cname)) |sn| if (arrmod.ufuncBinOp(sn)) |op| {
            const t0 = try walkExpr(self, node.data.call.args[0], scope);
            const t1 = try walkExpr(self, node.data.call.args[1], scope);
            if ((t0.kind == .dynamic or t1.kind == .dynamic) and arrmod.ndOf(t0) == null and arrmod.ndOf(t1) == null) {
                const l = node.data.call.args[0];
                const r = node.data.call.args[1];
                node.kind = .binary_op;
                node.data = .{ .binary_op = .{ .op = op, .left = l, .right = r } };
                return walkExpr(self, node, scope);
            }
        };
    }
    // `math.maximum.reduce(xs, axis=k)`: the reduction it is, along axis 0
    // when none is given, as the library's ufuncs reduce (`ufuncReduce`).
    if (node.data.call.callee.kind == .member and std.mem.eql(u8, node.data.call.callee.data.member.name, "reduce") and
        node.data.call.callee.data.member.target.kind == .identifier)
    {
        const uname = node.data.call.callee.data.member.target.data.identifier.name;
        if (scope.lookup(uname) == null) if (arrmod.ufuncReduce(uname)) |rn| {
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(self.arena, arrmod.sym_prefix ++ "{s}", .{rn}) } } };
            node.data.call.callee = callee;
            var has_axis = node.data.call.args.len >= 2;
            for (node.data.call.kwargs) |kw| if (std.mem.eql(u8, kw.name, "axis")) {
                has_axis = true;
            };
            if (!has_axis) {
                const zero = try self.arena.create(Node);
                zero.* = .{ .kind = .int_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .int_literal = .{ .value = 0, .text = "0" } } };
                const kws = try self.arena.alloc(ast.KwArg, node.data.call.kwargs.len + 1);
                @memcpy(kws[0..node.data.call.kwargs.len], node.data.call.kwargs);
                kws[node.data.call.kwargs.len] = .{ .name = "axis", .value = zero };
                node.data.call.kwargs = kws;
            }
        };
    }
    // A list or tuple of arrays or numbers where a function of `math` takes
    // an array (`math.sum([a, b], axis=0)`): `math.asarray(...)` of it, as
    // the library takes any array-like (`arrayLikeArgs`).
    if (node.data.call.callee.kind == .identifier) {
        const cname = node.data.call.callee.data.identifier.name;
        if (scope.lookup(cname) == null) if (arrmod.symName(cname)) |sn| {
            const k = @min(arrmod.arrayLikeArgs(sn), node.data.call.args.len);
            // (A function Python's `math` also has, of an iterable
            // (`math.prod(xs)`): Python's, with its `*` (ints exact, of any
            // size), unless what it is given is the library's: a list of
            // arrays or of lists, or a keyword only the library's takes.)
            const py_iter: ?stdlib.Member = if (stdlib.findSymbol(cname)) |m| (if (m.arg_names.len >= 1 and std.mem.eql(u8, m.arg_names[0], "iterable")) m else null) else null;
            const py_kw = if (py_iter) |m| blk: {
                for (node.data.call.kwargs) |kw| {
                    var known = false;
                    for (m.arg_names) |an| if (std.mem.eql(u8, an, kw.name)) {
                        known = true;
                    };
                    if (!known) break :blk false;
                }
                break :blk true;
            } else false;
            for (node.data.call.args[0..k]) |*a| {
                const at = try walkExpr(self, a.*, scope);
                if (!arrmod.isArrayLikeList(at)) continue;
                if (py_kw) {
                    const scalar = struct {
                        fn f(e: *const Type) bool {
                            return e.kind == .dynamic or e.kind == .unknown or e.kind == .int or e.kind == .float or e.kind == .bool;
                        }
                    }.f;
                    if (at.kind == .list) if (at.elem) |e| if (scalar(e)) continue;
                    if (at.kind == .tuple) {
                        var all = true;
                        for (at.tuple_elems) |e| if (!scalar(e)) {
                            all = false;
                        };
                        if (all) continue;
                    }
                }
                // (Items not known yet: a later pass knows them, unless the
                // types have settled.)
                if (at.kind == .list and at.elem != null and at.elem.?.kind == .unknown and !self.unknown_dynamic) continue;
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = a.*.line, .col = a.*.col, .file = a.*.file, .data = .{ .identifier = .{ .name = arrmod.sym_prefix ++ "asarray" } } };
                const cargs = try self.arena.alloc(*Node, 1);
                cargs[0] = a.*;
                const w = try self.arena.create(Node);
                w.* = .{ .kind = .call, .line = a.*.line, .col = a.*.col, .file = a.*.file, .data = .{ .call = .{ .callee = callee, .args = cargs } } };
                a.* = w;
            }
        };
    }
    // `Thread(target=<a value>, ...)`: through `__zy_thread_call`
    // (`threadCallThrough`).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, self.identBase(node.data.call.callee), "__zy_threading_Thread"))
        try threadCallThrough(self, node);
    // `print(..., file=obj)` with an object of the program, or a value that
    // may hold one (of no fixed type, None by default, or a `file` in its
    // `**d`): its `write` is called by name (`__zy_print_items_obj`).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, node.data.call.callee.data.identifier.name, "print") and
        !self.funcs.contains("print"))
    {
        var by_name = node.data.call.star_kwargs != null;
        for (node.data.call.kwargs) |kw| if (std.mem.eql(u8, kw.name, "file")) {
            if (mayHoldProgramObj(self, try walkExpr(self, kw.value, scope))) by_name = true;
        };
        if (by_name) {
            try self.bound_names.put(self.arena, "write", {});
            self.stream_redirect = true;
        }
    }
    // `zython.lowlevel` (desugar `lowlevelCalls`): the type comes as text.
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len >= 1 and node.data.call.args[0].kind == .string_literal) {
        const cn = node.data.call.callee.data.identifier.name;
        const is_new = std.mem.eql(u8, cn, "__zy_ll_new");
        const is_at = std.mem.eql(u8, cn, "__zy_ll_at") or std.mem.eql(u8, cn, "__zy_ll_stack") or std.mem.eql(u8, cn, "__zy_ll_static");
        const is_size = std.mem.eql(u8, cn, "__zy_ll_sizeof") or std.mem.eql(u8, cn, "__zy_ll_offsetof");
        if (std.mem.eql(u8, cn, "__zy_ll_wrap")) {
            for (node.data.call.args[1..]) |a| _ = try walkExpr(self, a, scope);
            const t = (try types.parseAnnotation(self.store, node.data.call.args[0].data.string_literal.value)) orelse return self.store.mkUnknown();
            return if (t.kind == .int and t.int.boxed) self.store.mkNativeInt(64, true) else t;
        }
        if (std.mem.eql(u8, cn, "__zy_ll_vec") or std.mem.eql(u8, cn, "__zy_ll_vecload")) {
            for (node.data.call.args[1..]) |a| _ = try walkExpr(self, a, scope);
            const text = try std.fmt.allocPrint(self.arena, "Vec[{s}]", .{node.data.call.args[0].data.string_literal.value});
            return (try types.parseAnnotation(self.store, text)) orelse self.fail("Vec[T, N]: N has to be a number and T a machine type", node.line, node.col, MonoError.TypeMismatch);
        }
        // A GPU kernel launch (desugar `gpuKernels`): its arguments' types
        // are the kernel's (codegen/gpu_kernel.zig).
        if (std.mem.eql(u8, cn, "__zy_gpu_launch")) {
            for (node.data.call.args[1..]) |a| _ = try walkExpr(self, a, scope);
            return self.store.mkVoid();
        }
        if (std.mem.eql(u8, cn, "__zy_ll_asm")) {
            for (node.data.call.args[1..]) |a| _ = try walkExpr(self, a, scope);
            for (node.data.call.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            const tt = node.data.call.args[0].data.string_literal.value;
            if (std.mem.eql(u8, tt, "None")) return self.store.mkVoid();
            const t = (try types.parseAnnotation(self.store, tt)) orelse return self.store.mkUnknown();
            // The result as Python sees it.
            if (t.kind == .int) return self.store.mkInt(64, true);
            if (t.kind == .float) return self.store.mkFloat(64);
            return t;
        }
        if (is_new or is_at or is_size) {
            for (node.data.call.args[1..]) |a| _ = try walkExpr(self, a, scope);
            if (is_size) return self.store.mkInt(64, true);
            const text = try std.fmt.allocPrint(self.arena, "Ptr[{s}]", .{node.data.call.args[0].data.string_literal.value});
            return (try types.parseAnnotation(self.store, text)) orelse self.store.mkUnknown();
        }
    }
    // `bare.irq.address(handler)`: the entry for the interrupt table.
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len == 1 and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_bare_irq_address"))
        return self.store.mkInt(64, true);
    // `static_range(n)`: a range, unrolled by codegen.
    if (node.data.call.callee.kind == .identifier and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_static_range"))
    {
        for (node.data.call.args) |a| _ = try walkExpr(self, a, scope);
        return self.store.mkRange();
    }
    // `select(mask, a, b)` of SIMD vectors: the type of `a`.
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len == 3 and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_select"))
    {
        _ = try walkExpr(self, node.data.call.args[0], scope);
        const t = try walkExpr(self, node.data.call.args[1], scope);
        _ = try walkExpr(self, node.data.call.args[2], scope);
        return t;
    }
    // Methods of a SIMD vector.
    if (node.data.call.callee.kind == .member) vecm: {
        const vt = try walkExpr(self, node.data.call.callee.data.member.target, scope);
        if (!(vt.kind == .instance and vt.elem != null and std.mem.eql(u8, vt.class_name, "__ZyVec"))) break :vecm;
        for (node.data.call.args) |a| _ = try walkExpr(self, a, scope);
        const m = node.data.call.callee.data.member.name;
        const e = vt.elem.?;
        const py: *Type = if (e.kind == .int) try self.store.mkInt(64, true) else if (e.kind == .float) try self.store.mkFloat(64) else e;
        if (std.mem.eql(u8, m, "sum") or std.mem.eql(u8, m, "min") or std.mem.eql(u8, m, "max")) return py;
        if (std.mem.eql(u8, m, "any") or std.mem.eql(u8, m, "all")) return self.store.mkBool();
        if (std.mem.eql(u8, m, "tolist")) return self.store.mkList(py);
        if (std.mem.eql(u8, m, "store")) return self.store.mkVoid();
        if (std.mem.eql(u8, m, "add_sat") or std.mem.eql(u8, m, "sub_sat") or std.mem.eql(u8, m, "abs") or
            std.mem.eql(u8, m, "sqrt") or std.mem.eql(u8, m, "floor") or std.mem.eql(u8, m, "ceil")) return vt;
        return self.fail(try std.fmt.allocPrint(self.arena, "Vec has no method '{s}'", .{m}), node.line, node.col, MonoError.TypeMismatch);
    }
    // `addr(x)`: a pointer to the variable (or field) `x`.
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len == 1 and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_addr"))
    {
        const t = try walkExpr(self, node.data.call.args[0], scope);
        // A Python `int` is no machine word: the pointer needs one.
        if (t.kind == .int and t.int.boxed)
            return self.fail("addr() needs a variable with a machine type: declare it as `x: i64 = ...` (Python's int has no fixed size)", node.line, node.col, MonoError.TypeMismatch);
        return self.store.mkAioValue("__ZyPtr", t);
    }
    // The compile-time test of stdlib/re.py (`static_none.decide`).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_static_bytes")) {
        for (node.data.call.args) |a| _ = try walkExpr(self, a, scope);
        return self.store.mkBool();
    }
    // `__zy_unwrap(x, msg)`: el contenido de un opcional (ver
    // `unwrapOptNode`).
    if (node.data.call.callee.kind == .identifier and
        (std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_unwrap") or
            std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_unwrap_attr")))
    {
        const t = try walkExpr(self, node.data.call.args[0], scope);
        return optPayload(t) orelse t;
    }
    // `dict(q)`, `list(l)`, `sorted(l)`... with `q` an instance of a class
    // derived from a built-in container (kept in its `data`): the same call
    // on that container.
    if (node.data.call.callee.kind == .identifier and node.data.call.args.len == 1 and
        node.data.call.kwargs.len == 0 and !self.funcs.contains(node.data.call.callee.data.identifier.name) and
        !self.classes.contains(node.data.call.callee.data.identifier.name))
    {
        const cname = node.data.call.callee.data.identifier.name;
        const conv = [_][]const u8{ "dict", "list", "tuple", "set", "frozenset", "sorted" };
        var is_conv = false;
        for (conv) |cv| if (std.mem.eql(u8, cv, cname)) {
            is_conv = true;
        };
        if (is_conv) {
            const at = try walkExpr(self, node.data.call.args[0], scope);
            if (at.kind == .instance and !at.is_class_ref) {
                var derived = false;
                for (self.mro(at.class_name)) |anc| if (self.classes.get(anc)) |cn| if (cn.data.class_def.builtin_base != null) {
                    derived = true;
                };
                if (derived) {
                    const arg = node.data.call.args[0];
                    const mem = try self.arena.create(Node);
                    mem.* = .{ .kind = .member, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .member = .{ .target = arg, .name = "data" } } };
                    node.data.call.args[0] = mem;
                }
            }
        }
    }
    // `int(x)`, `len(x)`... con `x` opcional: su contenido.
    if (node.data.call.callee.kind == .identifier and !self.funcs.contains(node.data.call.callee.data.identifier.name)) {
        if (optArgMsg(node.data.call.callee.data.identifier.name)) |msg| {
            for (node.data.call.args) |*arg| {
                const at = try walkExpr(self, arg.*, scope);
                if (optPayload(at)) |_| _ = try unwrapOptNode(self, arg, at, msg, false);
            }
        }
    }
    // `iter(obj)`, `list(obj)`, `sorted(obj)`... over an object whose
    // `__iter__` gives a generator or a list: over `obj.__iter__()`.
    if (node.data.call.callee.kind == .identifier and !self.funcs.contains(node.data.call.callee.data.identifier.name)) {
        const bn = node.data.call.callee.data.identifier.name;
        const one = [_][]const u8{ "iter", "list", "tuple", "set", "frozenset", "sorted", "enumerate", "sum", "any", "all" };
        var n_iter: usize = 0;
        for (one) |x| if (std.mem.eql(u8, x, bn)) {
            n_iter = 1;
        };
        if ((std.mem.eql(u8, bn, "min") or std.mem.eql(u8, bn, "max")) and node.data.call.args.len == 1) n_iter = 1;
        if (std.mem.eql(u8, bn, "zip")) n_iter = node.data.call.args.len;
        for (node.data.call.args[0..@min(n_iter, node.data.call.args.len)]) |*arg| {
            const at = try walkExpr(self, arg.*, scope);
            if (at.kind == .instance and !at.is_class_ref) _ = try @import("expr_containers.zig").iterOver(self, arg, at, scope);
        }
    }
    // Una pasada anterior del punto fijo pudo reescribir
    // `math.fn(v)` como `v.fn()`: se parte de la llamada original.
    if (self.math_rewriting != node) if (self.math_calls.get(node)) |orig| {
        node.data.call = orig;
    };
    if (try dcmod.rewriteNtCall(self, node, scope)) return walkExpr(self, node, scope);
    // `deque(5)`, `Counter(None)`: the TypeError of what does not iterate.
    if (node.data.call.callee.kind == .identifier and collmod.which(node.data.call.callee.data.identifier.name) != null) {
        if (iterSlots(node.data.call.callee.data.identifier.name, node.data.call.args.len)) |slots| if (slots.first < node.data.call.args.len) {
            const a = node.data.call.args[slots.first];
            const at = try walkExpr(self, a, scope);
            if (try @import("expr_containers.zig").notIterableError(self, a, at, scope, "'{s}' object is not iterable")) |_|
                return walkExpr(self, node, scope);
        };
    }
    if (try collmod.callType(self, node, scope)) |ct| return ct;
    // `__zy_annotate_bind(f, a)` (desugar `annotateFunctions`): when code the
    // program runs reads functions' annotations, `setattr(f, "__annotate__",
    // a)`; else nothing (`a` is not even made).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, node.data.call.callee.data.identifier.name, "__zy_annotate_bind") and node.data.call.args.len == 2) {
        if (!self.annotationsObserved()) return self.store.mkVoid();
        const args = try self.arena.alloc(*Node, 3);
        args[0] = node.data.call.args[0];
        args[1] = try self.arena.create(Node);
        args[1].* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = "__annotate__" } } };
        args[2] = node.data.call.args[1];
        node.data.call.args = args;
        node.data.call.callee.data.identifier.name = "setattr";
        return walkExpr(self, node, scope);
    }
    // `iter(obj)` of an object of a class of the program: `obj.__iter__()`
    // (the iterator it gives, stepped as it goes), or with `__getitem__` and
    // no `__iter__`, the sequence iterator (`_ZySeqIter(obj)`).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, node.data.call.callee.data.identifier.name, "iter") and
        !self.funcs.contains("iter") and scope.lookup("iter") == null and node.data.call.kwargs.len == 0 and
        node.data.call.star_args == null and node.data.call.star_kwargs == null and node.data.call.args.len == 1)
    {
        const it = node.data.call.args[0];
        const at = try walkExpr(self, it, scope);
        if (at.kind == .instance and !at.is_class_ref and self.classes.contains(at.class_name)) {
            if (classes.classMethod(self, at.class_name, "__iter__") != null) {
                const m = try self.arena.create(Node);
                m.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = it, .name = "__iter__" } } };
                node.data.call.callee = m;
                node.data.call.args = &.{};
                return walkExpr(self, node, scope);
            }
            if (classes.classMethod(self, at.class_name, "__getitem__") != null and self.classes.contains("_ZySeqIter")) {
                node.data.call.callee.data.identifier.name = "_ZySeqIter";
                return walkExpr(self, node, scope);
            }
        }
    }
    // `next(obj)` of an object of a class of the program: its `__next__`
    // (`obj.__next__()`); `next(obj, d)`, the helper that gives `d` on
    // StopIteration (desugar `nextDefaultHelper`).
    if (node.data.call.callee.kind == .identifier and std.mem.eql(u8, node.data.call.callee.data.identifier.name, "next") and
        !self.funcs.contains("next") and scope.lookup("next") == null and node.data.call.kwargs.len == 0 and
        node.data.call.star_args == null and node.data.call.star_kwargs == null and
        (node.data.call.args.len == 1 or node.data.call.args.len == 2))
    {
        const it = node.data.call.args[0];
        const at = try walkExpr(self, it, scope);
        if (at.kind == .instance and !at.is_class_ref and classes.classMethod(self, at.class_name, "__next__") != null) {
            if (node.data.call.args.len == 1) {
                const m = try self.arena.create(Node);
                m.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = it, .name = "__next__" } } };
                node.data.call.callee = m;
                node.data.call.args = &.{};
                return walkExpr(self, node, scope);
            }
            if (self.funcs.contains("__zy_next_or")) {
                const f = try self.arena.create(Node);
                f.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_next_or" } } };
                node.data.call.callee = f;
                return walkExpr(self, node, scope);
            }
        }
    }
    const c = node.data.call;
    if (c.callee.kind == .identifier and c.args.len == 4 and std.mem.eql(u8, c.callee.data.identifier.name, "__zy___zycapi_call")) {
        if (c.args[2].kind == .tuple) for (c.args[2].data.tuple.elements) |a| try exposeToC(self, try walkExpr(self, a, scope), node);
        if (c.args[3].kind == .dict) for (c.args[3].data.dict.entries) |e| try exposeToC(self, try walkExpr(self, e.value, scope), node);
    }
    // Build arg_types in parameter order, merging positional args, *args, kwargs, **kwargs.
    var arg_types: []*Type = undefined;
    // Helper: resolve the function definition for this call (if known).
    // Con el nombre original: una pasada anterior pudo reescribirlo al
    // de la especialización, y entonces no se encontraría la función ni
    // se rellenarían sus parámetros por defecto.
    const fn_name_opt: ?[]const u8 = if (c.callee.kind == .identifier) self.identBase(c.callee) else null;
    const fd_node_opt: ?*Node = if (fn_name_opt) |fn_name| self.funcs.get(fn_name) else null;

    const has_star = c.star_args != null or c.star_kwargs != null;
    if (fd_node_opt != null and hasVariadicParams(fd_node_opt.?.data.function_def.params)) {
        // Function declares `*args` / `**kwargs`: collapse the call's
        // positional/keyword arguments into runtime collections.
        arg_types = try buildVariadicArgTypes(self, c, fd_node_opt.?.data.function_def.params, scope);
    } else if (has_star and fd_node_opt != null) {
        // Expand *args / **kwargs statically using the function's param list.
        const fd = fd_node_opt.?.data.function_def;
        const slots = try self.arena.alloc(?*Type, fd.params.len);
        @memset(slots, null);
        // Slots filled from a list of unknown length: at run time the list
        // may be shorter, and a parameter with a default then gets its
        // default or a value from `**kwargs`.
        const maybe_short = try self.arena.alloc(bool, fd.params.len);
        @memset(maybe_short, false);
        var filled: usize = 0;
        // 1. Positional args.
        for (c.args) |arg| {
            if (filled < fd.params.len) {
                slots[filled] = try walkExpr(self, arg, scope);
                filled += 1;
            }
        }
        // 2. *args expansion.
        if (c.star_args) |sa| {
            if (sa.kind == .list or sa.kind == .tuple) {
                const elems = if (sa.kind == .list) sa.data.list.elements else sa.data.tuple.elements;
                for (elems) |el| {
                    if (filled < fd.params.len) {
                        slots[filled] = try walkExpr(self, el, scope);
                        filled += 1;
                    }
                }
            } else {
                // Una tupla da un tipo por posición; una lista, su
                // elemento para todas.
                const sa_ty = try walkExpr(self, sa, scope);
                var k: usize = 0;
                while (filled < fd.params.len) : (filled += 1) {
                    if (fd.params[filled].is_vararg or fd.params[filled].is_kwarg) break;
                    if (sa_ty.kind == .tuple) {
                        if (k >= sa_ty.tuple_elems.len) break;
                        slots[filled] = sa_ty.tuple_elems[k];
                        k += 1;
                    } else {
                        // A list's items, a value of no fixed type, any
                        // other iterable's items (as for a method's call).
                        const e: ?*Type = if (sa_ty.kind == .list) sa_ty.elem else if (sa_ty.kind == .dynamic) sa_ty else iterElemMono(self, sa_ty);
                        slots[filled] = if (e) |et| (if (et.kind == .unknown) try self.store.mkDynamic() else et) else try self.store.mkDynamic();
                        maybe_short[filled] = true;
                    }
                }
            }
        }
        // 3. Explicit kwargs.
        for (c.kwargs) |kw| {
            for (fd.params, 0..) |p, pi| {
                if (std.mem.eql(u8, p.name, kw.name)) {
                    slots[pi] = try walkExpr(self, kw.value, scope);
                    break;
                }
            }
        }
        // 4. **kwargs: un literal da cada clave; uno de ejecución, el
        // tipo de sus valores para lo que falte.
        var dict_val: ?*Type = null;
        if (c.star_kwargs) |sk| {
            if (sk.kind == .dict) {
                for (sk.data.dict.entries) |entry| {
                    if (entry.key.kind == .string_literal) {
                        const kname = entry.key.data.string_literal.value;
                        for (fd.params, 0..) |p, pi| {
                            if (std.mem.eql(u8, p.name, kname)) {
                                slots[pi] = try walkExpr(self, entry.value, scope);
                                break;
                            }
                        }
                    }
                }
            } else {
                const dt = try walkExpr(self, sk, scope);
                if (dt.kind == .dict) dict_val = dt.elem;
            }
        }
        // El resto: del dict de ejecución, del valor por defecto, o
        // sin resolver.
        var types_list = try self.arena.alloc(*Type, fd.params.len);
        for (fd.params, 0..) |p, pi| {
            // A `**kwargs` of dynamic values (one passed on, maybe empty)
            // fills a parameter with a non-None default as that default's
            // type: the value is converted when it is there.
            // One of values of a type, a parameter with a default: either,
            // as the dict may not have it.
            const dv_eff: ?*Type = if (dict_val) |dv| blk: {
                if (p.default) |def| {
                    if (dv.kind == .dynamic) {
                        if (def.kind != .none_literal) break :blk try walkExpr(self, def, scope);
                        break :blk dv;
                    }
                    break :blk try instances.unifyElem(self, try walkExpr(self, def, scope), dv);
                }
                break :blk dv;
            } else null;
            types_list[pi] = slots[pi] orelse
                (dv_eff orelse if (p.default) |def| try walkExpr(self, def, scope) else try self.store.mkUnknown());
            if (maybe_short[pi] and p.default != null) {
                var t = types_list[pi];
                if (dict_val) |dv| t = try instances.unifyElem(self, t, dv);
                // (Neither may give it: its default then.)
                if (p.default) |dflt| t = try instances.unifyElem(self, t, try walkExpr(self, dflt, scope));
                types_list[pi] = t;
            }
        }
        arg_types = types_list;
    } else if (c.kwargs.len > 0 and c.callee.kind == .identifier) {
        const fn_name = self.identBase(c.callee);
        if (self.funcs.get(fn_name)) |fd_node| {
            const params = fd_node.data.function_def.params;
            var types_list = try self.arena.alloc(*Type, params.len);
            // Fill positional args first.
            for (c.args, 0..) |arg, i| {
                types_list[i] = try walkExpr(self, arg, scope);
            }
            // Fill kwargs by matching param names.
            for (params[@min(c.args.len, params.len)..], @min(c.args.len, params.len)..) |p, i| {
                var found = false;
                for (c.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, p.name)) {
                        types_list[i] = try walkExpr(self, kw.value, scope);
                        found = true;
                        break;
                    }
                }
                if (!found) {
                    // Use default value type if available.
                    if (p.default) |def| {
                        types_list[i] = try walkExpr(self, def, scope);
                    } else {
                        types_list[i] = try self.store.mkUnknown();
                    }
                }
            }
            arg_types = types_list;
        } else {
            var types_list = try self.arena.alloc(*Type, c.args.len + c.kwargs.len);
            for (c.args, 0..) |arg, i| types_list[i] = try walkExpr(self, arg, scope);
            for (c.kwargs, c.args.len..) |kw, i| types_list[i] = try walkExpr(self, kw.value, scope);
            arg_types = types_list;
        }
    } else if (fd_node_opt != null and c.kwargs.len == 0 and
        hasOptionalParams(fd_node_opt.?.data.function_def.params) and
        c.args.len < fd_node_opt.?.data.function_def.params.len)
    {
        // Plain positional call that omits trailing defaulted params:
        // build the full argument list in parameter order, filling the
        // missing tail from each param's default expression.
        const params = fd_node_opt.?.data.function_def.params;
        var types_list = try self.arena.alloc(*Type, params.len);
        for (params, 0..) |p, i| {
            if (i < c.args.len) {
                types_list[i] = try walkExpr(self, c.args[i], scope);
            } else if (p.default) |def| {
                types_list[i] = try walkExpr(self, def, scope);
            } else {
                types_list[i] = try self.store.mkUnknown();
            }
        }
        arg_types = types_list;
    } else {
        var types_list = try self.arena.alloc(*Type, c.args.len);
        for (c.args, 0..) |arg, i| types_list[i] = try walkExpr(self, arg, scope);
        arg_types = types_list;
    }
    // The `*xs` / `**d` of a call to a function of the program: typed like
    // any argument (codegen binds them when it runs, `beginBind`), whatever
    // path types the call.
    if (fd_node_opt != null) {
        if (c.star_args) |sa| if (sa.type_id == 0) {
            _ = try walkExpr(self, sa, scope);
        };
        if (c.star_kwargs) |sk| if (sk.type_id == 0) {
            _ = try walkExpr(self, sk, scope);
        };
    }
    // The `*xs` / `**d` of a call to a built-in (`range(*idx.indices(n))`,
    // `print(x, **opts)`): typed like any other argument (a function, class
    // or value called has its own path).
    if (c.callee.kind == .identifier and fd_node_opt == null and
        !self.classes.contains(self.identBase(c.callee)) and scope.lookup(c.callee.data.identifier.name) == null)
    {
        if (c.star_args) |sa| if (sa.type_id == 0) {
            _ = try walkExpr(self, sa, scope);
        };
        if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
    }
    // super().method(args): resolve to the next definition in the
    // current instance's MRO after the defining class, bound to self.
    if (c.callee.kind == .member and isSuperCall(c.callee.data.member.target)) {
        const mname = c.callee.data.member.name;
        // `super().m()` in a method's version for a receiver of any type (an
        // object of a class made at run time, `dynReceiverMethods`): looked
        // up in its class's MRO when it runs (`__zy_super_call_try`).
        // (`Base.m(self, args)` there, `super("Base").m(args)`: the same,
        // from `Base`.)
        const sargs0 = c.callee.data.member.target.data.call.args;
        if ((sargs0.len == 0 or (sargs0.len == 1 and sargs0[0].kind == .string_literal)) and self.cur_method_class != null and
            self.cur_params.len > 0 and self.cur_params[0].ty.kind == .dynamic)
        {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            // (What it reaches is called by name: in the tables.)
            try self.bound_names.put(self.arena, mname, {});
            return self.store.mkDynamic();
        }
        // `super(B, obj).m()` outside a method: the MRO of obj's class (or
        // of the class itself, `super(B, cls)`).
        const sc = c.callee.data.member.target.data.call;
        var two_arg_from: ?[]const u8 = null;
        var two_arg_class: ?[]const u8 = null;
        if (sc.args.len == 2 and sc.args[0].kind == .identifier and self.classes.contains(sc.args[0].data.identifier.name)) {
            const ot = try walkExpr(self, sc.args[1], scope);
            if (ot.kind == .instance and self.classes.contains(ot.class_name)) {
                two_arg_from = sc.args[0].data.identifier.name;
                two_arg_class = ot.class_name;
            }
            // (`obj` of no fixed class, as `self` in that version: the same,
            // after `B` of obj's MRO when it runs.)
            if (ot.kind == .dynamic) {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                try self.bound_names.put(self.arena, mname, {});
                return self.store.mkDynamic();
            }
        }
        // `super("Base", obj)` (`Base.m(obj, args)`): from `Base` itself, on
        // `obj`; an object of no fixed class calls its `m` by name.
        if (sc.args.len == 2 and sc.args[0].kind == .string_literal) {
            const ot = try walkExpr(self, sc.args[1], scope);
            // An object of no fixed class, or any other value (`C.m(5, 1)`:
            // Python's function takes it as `self`): the function of `Base`
            // (or of the class it inherits it from) run on it when it runs
            // (`__zy_class_fn_call_try`), not its own `m`.
            if (classFnTakesAny(ot) and self.classes.contains(sc.args[0].data.string_literal.value)) {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                // Its version for a receiver and arguments of any type,
                // which the runtime calls by name.
                const from = sc.args[0].data.string_literal.value;
                if (classes.classMethodFrom(self, from, from, mname)) |found| if (!classes.isStaticDef(found.node.data.function_def) and found.node.data.function_def.params.len > 0) {
                    try self.bound_names.put(self.arena, mname, {});
                    const dyn = try self.store.mkDynamic();
                    const dargs = try self.arena.alloc(*Type, found.node.data.function_def.params.len - 1);
                    for (dargs) |*a| a.* = dyn;
                    try classes.specializeMethod(self, found.owner, found.node, dyn, dargs, node.line, node.col);
                };
                return self.store.mkDynamic();
            }
            if (!(ot.kind == .instance and !ot.is_class_ref and self.classes.contains(ot.class_name))) {
                node.data.call.callee.data.member.target = sc.args[1];
                return walkExpr(self, node, scope);
            }
            if (classes.classMethodFrom(self, ot.class_name, sc.args[0].data.string_literal.value, mname)) |found| {
                const ret = try classes.specializeSuperMethod(self, ot.class_name, found.owner, found.node, try methodArgTypesSuper(self, found.node, c, arg_types, scope), node.line, node.col);
                if (self.isClassAttrMutated(sc.args[0].data.string_literal.value, mname) or self.isClassAttrMutated(ot.class_name, mname)) {
                    try self.bound_names.put(self.arena, mname, {});
                    return self.store.mkDynamic();
                }
                return ret;
            }
            if (self.isClassAttrMutated(sc.args[0].data.string_literal.value, mname) or self.isClassAttrMutated(ot.class_name, mname)) {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                try self.bound_names.put(self.arena, mname, {});
                return self.store.mkDynamic();
            }
            return self.store.mkUnknown();
        }
        const inst_class = two_arg_class orelse self.cur_self_class orelse return self.store.mkUnknown();
        const after = self.cur_method_class orelse inst_class;
        const found_opt = if (two_arg_from) |from|
            classes.classMethodAfter(self, inst_class, from, mname)
        else if (classes.superFrom(c.callee.data.member.target)) |from|
            classes.classMethodFrom(self, inst_class, from, mname)
        else
            classes.classMethodAfter(self, inst_class, after, mname);
        if (found_opt) |found| {
            // The parameters the call leaves to keywords or defaults
            // (`super().__init__()` over `*, convert=True`): their types.
            arg_types = try methodArgTypesSuper(self, found.node, c, arg_types, scope);
            const ret = try classes.specializeSuperMethod(self, inst_class, found.owner, found.node, arg_types, node.line, node.col);
            if (self.methodNamed(try classes.superSpecName(self, inst_class, found.owner, found.node.data.function_def.name))) |mi|
                try argsIntoParams(self, c, found.node, if (mi.is_static) 0 else 1, mi.params);
            if (self.isClassAttrMutated(inst_class, mname) or self.isClassAttrMutated(found.owner, mname)) {
                try self.bound_names.put(self.arena, mname, {});
                return self.store.mkDynamic();
            }
            return ret;
        }
        if (self.isClassAttrMutated(inst_class, mname)) {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            try self.bound_names.put(self.arena, mname, {});
            return self.store.mkDynamic();
        }
        return self.store.mkUnknown();
    }
    // Una función sacada de una colección (`handlers[i](x)`,
    // `acciones["a"](x)`), o una lambda llamada donde se escribe
    // (`(lambda mw, nxt: ...)(mw, h)`).
    // (Or any other expression giving what is called: `(p * p)(1)`,
    // `(f if c else g)(x)`.)
    if (c.callee.kind != .identifier and c.callee.kind != .member) {
        const ct = try walkExpr(self, c.callee, scope);
        if (try callValue(self, node, ct, arg_types, scope)) |r| return r;
    }
    // Method call: instance.method(args).
    // `dict.update(obj, x)`, `list.append(xs, v)`, `str.upper(s)`: a builtin
    // type's method called on its first argument (an object of that type,
    // or of a class of the program derived from it that does not redefine
    // the method).
    // `x.__new__(...)` of a value of a built-in type: its type's
    // (`type(x).__new__(...)`, a static method), as Python looks it up.
    if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "__new__") and c.callee.data.member.target.kind != .call) {
        const tgt = c.callee.data.member.target;
        const rt = try walkExpr(self, tgt, scope);
        switch (rt.kind) {
            .list, .tuple, .dict, .set, .string, .int, .float, .bool, .bytes => {
                const ty_id = try self.arena.create(Node);
                ty_id.* = .{ .kind = .identifier, .line = tgt.line, .col = tgt.col, .file = tgt.file, .data = .{ .identifier = .{ .name = "type" } } };
                const targs = try self.arena.alloc(*Node, 1);
                targs[0] = tgt;
                const tcall = try self.arena.create(Node);
                tcall.* = .{ .kind = .call, .line = tgt.line, .col = tgt.col, .file = tgt.file, .data = .{ .call = .{ .callee = ty_id, .args = targs } } };
                c.callee.data.member.target = tcall;
            },
            else => {},
        }
    }
    if (c.callee.kind == .member and c.args.len >= 1 and c.star_args == null) if (builtinTypeNamed(c.callee.data.member.target)) |tn| {
        const mname = c.callee.data.member.name;
        const builtin_types = [_][]const u8{ "dict", "list", "set", "frozenset", "str", "bytes", "bytearray", "tuple" };
        var is_bt = false;
        for (builtin_types) |b| if (std.mem.eql(u8, b, tn)) {
            is_bt = true;
        };
        // (Not `__new__`: its first argument is the class to make an object
        // of, `tuple.__new__(cls, xs)`, not a value of the type.)
        if (is_bt and !std.mem.eql(u8, mname, "__new__") and !self.classes.contains(tn) and !self.funcs.contains(tn) and (c.callee.data.member.target.kind != .identifier or scope.lookup(tn) == null) and
            (@import("../../pybuiltins.zig").hasMethod(tn, mname) or builtinDunder(mname)))
        {
            const at = try walkExpr(self, c.args[0], scope);
            // An object of a class derived from the builtin type: the
            // container it keeps (`self.data`), the base's own method even
            // where the class redefines it. A value of the type: itself.
            var recv: ?*Node = null;
            if (at.kind == .instance and !at.is_class_ref) {
                if (builtinBaseOf(self, at.class_name, tn)) {
                    const d = try self.arena.create(Node);
                    d.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = "data" } } };
                    recv = d;
                }
            } else if (at.kind != .instance and at.kind != .unknown) recv = c.args[0];
            if (recv) |r| {
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = r, .name = mname } } };
                node.data.call.callee = callee;
                node.data.call.args = c.args[1..];
                return walkExpr(self, node, scope);
            }
        }
    };
    if (c.callee.kind == .member) {
        // (What `x.m` is comes from this walk: the paths that take it as a
        // value walk it; one that does not leaves it of no type, not the
        // type an earlier pass gave it, which the body copy keeps: a field
        // that held a function then values of any type is not called as a
        // function.)
        c.callee.type_id = 0;
        const recv_raw = try walkExpr(self, c.callee.data.member.target, scope);
        // `f.__wrapped__(x)`: an attribute of a function value (of any type,
        // runtime `__zy_fattr_get_try`) called when it runs.
        if (recv_raw.kind == .closure or recv_raw.kind == .closure_union or recv_raw.kind == .func) {
            _ = try walkExpr(self, c.callee, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
            return self.store.mkDynamic();
        }
        // `m.group(0)` con `m` un `Optional[Clase]`: el método de la
        // clase (el generador desenvuelve el receptor).
        var recv_ty = if (recv_raw.kind == .optional and recv_raw.elem != null and recv_raw.elem.?.kind == .instance and
            self.classes.contains(recv_raw.elem.?.class_name) and
            classes.classMethod(self, recv_raw.elem.?.class_name, c.callee.data.member.name) != null)
            recv_raw.elem.?
        else
            recv_raw;
        // `m.group(1).upper()`: el método del texto (o de la lista...)
        // que hay dentro del opcional; si es None, el AttributeError.
        if (optPayload(recv_ty)) |pl| switch (pl.kind) {
            .string, .list, .dict, .set, .bytes, .bytearray, .tuple, .int, .float => {
                recv_ty = try unwrapOptNode(self, &node.data.call.callee.data.member.target, recv_ty, c.callee.data.member.name, true);
            },
            // An array of `math` (a field set to None first, `self.rank`).
            .instance => if (arrmod.ndOf(pl) != null) {
                recv_ty = try unwrapOptNode(self, &node.data.call.callee.data.member.target, recv_ty, c.callee.data.member.name, true);
            },
            else => {},
        };
        // `obj.m(...)` from outside the class, on an object whose `__init__`
        // may hide `m` by an attribute of its own (desugar `shadowedMethods`:
        // the field `__zy_sh_m`): `obj.m(...) if obj.__zy_sh_m is None else
        // obj.__zy_sh_m(...)`, as the class's own methods call it. (`obj` a
        // name or a name's attribute, read twice unobservably.)
        {
            const ro = if (recv_ty.kind == .optional and recv_ty.elem != null) recv_ty.elem.? else recv_ty;
            const tgt = c.callee.data.member.target;
            const simple = tgt.kind == .identifier or (tgt.kind == .member and tgt.data.member.target.kind == .identifier);
            const mname = c.callee.data.member.name;
            if (simple and !self.sh_calls.contains(node) and ro.kind == .instance and !ro.is_class_ref and !std.mem.startsWith(u8, mname, "__zy_sh_") and
                !(tgt.kind == .identifier and std.mem.eql(u8, tgt.data.identifier.name, "self")))
            {
                const sh = try std.fmt.allocPrint(self.arena, "__zy_sh_{s}", .{mname});
                if (classes.fieldType(self, ro.class_name, sh) != null) {
                    const field = struct {
                        fn f(a: std.mem.Allocator, t: *Node, n: []const u8, at: *Node) !*Node {
                            const m = try a.create(Node);
                            m.* = .{ .kind = .member, .line = at.line, .col = at.col, .file = at.file, .data = .{ .member = .{ .target = t, .name = n } } };
                            return m;
                        }
                    }.f;
                    const method_call = try self.arena.create(Node);
                    method_call.* = node.*;
                    try self.sh_calls.put(self.arena, method_call, {});
                    const attr_call = try self.arena.create(Node);
                    attr_call.* = node.*;
                    attr_call.data.call.callee = try field(self.arena, tgt, sh, node);
                    const none = try self.arena.create(Node);
                    none.* = .{ .kind = .none_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .none_literal = {} } };
                    const cond = try self.arena.create(Node);
                    cond.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = .is, .left = try field(self.arena, tgt, sh, node), .right = none } } };
                    node.* = .{ .kind = .if_expr, .line = node.line, .col = node.col, .file = node.file, .data = .{ .if_expr = .{ .cond = cond, .then_val = method_call, .else_val = attr_call } } };
                    return walkExpr(self, node, scope);
                }
            }
        }
        // `obj.m(...)` with `m` hidden in such objects by an attribute of
        // their own (`file.writable = lambda: True`, `methShadowed`): what
        // the object holds by that name, called (`__zy_attr_get`: its own
        // attribute first, else the method bound to it).
        if (self.unknown_dynamic) {
            const ro = if (recv_ty.kind == .optional and recv_ty.elem != null) recv_ty.elem.? else recv_ty;
            if (ro.kind == .instance and !ro.is_class_ref and self.methShadowed(ro.class_name, c.callee.data.member.name)) {
                const getter = try self.arena.create(Node);
                getter.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_attr_get" } } };
                const lit = try self.arena.create(Node);
                lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = c.callee.data.member.name } } };
                const gargs = try self.arena.alloc(*Node, 2);
                gargs[0] = c.callee.data.member.target;
                gargs[1] = lit;
                const read = try self.arena.create(Node);
                read.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = getter, .args = gargs } } };
                node.data.call.callee = read;
                return walkExpr(self, node, scope);
            }
        }
        // `x.__len__()`, `x.__contains__(v)`... on a builtin value: the
        // operation it implements (`len(x)`, `v in x`).
        if (try dunderAsOperation(self, node, recv_ty, scope)) |t| return t;
        // `x.m(...)` with `x` always None here: the AttributeError.
        if (recv_ty.kind == .none or (recv_ty.kind == .optional and (recv_ty.elem == null or recv_ty.elem.?.kind == .void or recv_ty.elem.?.kind == .none))) {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "'NoneType' object has no attribute '{s}'", .{c.callee.data.member.name}));
        }
        // A method the builtin type has not (`s.items()` with `s` a str, in a
        // branch that never runs for it): Python's AttributeError when it runs.
        // (Also what an optional holds: `vars.items()` with `vars` None or a
        // bool here, under `if vars:`.)
        const bt = if (recv_ty.kind == .optional and recv_ty.elem != null) recv_ty.elem.? else recv_ty;
        switch (bt.kind) {
            .string, .bytes, .bytearray, .list, .tuple, .dict, .set, .int, .float, .bool => {
                const pn = @import("expr_operators.zig").pyTypeName(bt);
                const mname = c.callee.data.member.name;
                if (!@import("../../pybuiltins.zig").hasMethod(pn, mname)) {
                    for (c.args) |a| _ = try walkExpr(self, a, scope);
                    return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}'", .{ pn, mname }));
                }
            },
            else => {},
        }
        // `xs.extend(5)`, `s.update(None)`, `",".join(3)`: a method that
        // iterates its argument given what does not iterate.
        if (methodIterates(recv_ty.kind, c.callee.data.member.name)) |all_args| {
            const ec = @import("expr_containers.zig");
            const join = std.mem.eql(u8, c.callee.data.member.name, "join");
            for (c.args, 0..) |a, i| {
                if (i > 0 and !all_args) break;
                const at = try walkExpr(self, a, scope);
                const t = (if (join)
                    try ec.notIterableError(self, a, at, scope, "can only join an iterable")
                else
                    try ec.notIterableError(self, a, at, scope, "'{s}' object is not iterable")) orelse continue;
                _ = t;
                return walkExpr(self, node, scope);
            }
        }
        // `cls.__new__(cls, args)` of a class with a `__new__` (its own or
        // inherited: desugar `newMethods` made it `zy__new`, of this class):
        // that method.
        if (recv_ty.kind == .instance and recv_ty.is_class_ref and self.classes.contains(recv_ty.class_name) and
            std.mem.eql(u8, c.callee.data.member.name, "__new__") and c.args.len >= 1 and arg_types.len >= 1 and
            arg_types[0].kind == .instance and arg_types[0].is_class_ref and std.mem.eql(u8, arg_types[0].class_name, recv_ty.class_name) and
            classes.classMethod(self, recv_ty.class_name, "zy__new") != null)
        {
            node.data.call.callee.data.member.name = "zy__new";
            node.data.call.args = c.args[1..];
            return walkExpr(self, node, scope);
        }
        // `C.__new__(cls)` of a class with no `__new__` of its own: the
        // object's (`object.__new__`), a new bare instance of `cls`.
        if (recv_ty.kind == .instance and recv_ty.is_class_ref and self.classes.contains(recv_ty.class_name) and
            std.mem.eql(u8, c.callee.data.member.name, "__new__") and c.args.len >= 1 and
            classes.classMethod(self, recv_ty.class_name, "__new__") == null)
        {
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_rawnew" } } };
            node.data.call = .{ .callee = callee, .args = c.args[0..1] };
            return walkExpr(self, node, scope);
        }
        // `C.__zy_meta_call(args)` of a class whose metaclass has no
        // `__call__` (another class that name holds in another
        // specialization): the class called, `C(args)`.
        if (recv_ty.kind == .instance and recv_ty.is_class_ref and self.classes.contains(recv_ty.class_name) and
            std.mem.eql(u8, c.callee.data.member.name, "__zy_meta_call") and classes.classMethod(self, recv_ty.class_name, "__zy_meta_call") == null)
        {
            if (try ctorCallError(self, recv_ty.class_name, c)) |msg| return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
            var cargs = arg_types;
            if (classes.classMethod(self, recv_ty.class_name, "__init__")) |im| {
                try escapedArgs(self, im, 1, c, cargs);
                cargs = try methodArgTypes(self, im, c, cargs[0..@min(cargs.len, c.args.len)], scope);
            } else {
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            }
            return try classes.specializeClass(self, recv_ty.class_name, cargs, node.line, node.col, node);
        }
        // `C.m(obj, args)` with `C` a class held by a name (`_ss.close(self)`,
        // `_ss` a parameter whose default is the class): C's method on `obj`,
        // as `Base.m(obj, args)` written with the class's name is (desugar
        // `unboundMethodCalls`).
        if (recv_ty.kind == .instance and recv_ty.is_class_ref and !recv_ty.is_polymorphic and self.classes.contains(recv_ty.class_name) and
            c.args.len >= 1 and arg_types.len >= 1 and c.star_args == null and c.star_kwargs == null and
            arg_types[0].kind == .instance and !arg_types[0].is_class_ref and !arg_types[0].is_polymorphic and self.classes.contains(arg_types[0].class_name))
            if (classes.classMethodFrom(self, arg_types[0].class_name, recv_ty.class_name, c.callee.data.member.name)) |found|
            {
                const fd = found.node.data.function_def;
                if (!classes.isStaticDef(fd) and !classes.hasDecorator(fd.decorators, "classmethod")) {
                    var rest = c;
                    rest.args = c.args[1..];
                    return try classes.specializeSuperMethod(self, arg_types[0].class_name, found.owner, found.node, try methodArgTypesSuper(self, found.node, rest, arg_types[1..], scope), node.line, node.col);
                }
            };
        // The same with `obj` of the class or any of its subclasses (a
        // polymorphic value: `S.area(x)` for each `x` of a list of them): C's
        // method on each class it may be (codegen's dispatcher).
        if (recv_ty.kind == .instance and recv_ty.is_class_ref and !recv_ty.is_polymorphic and self.classes.contains(recv_ty.class_name) and
            c.args.len >= 1 and arg_types.len >= 1 and c.star_args == null and c.star_kwargs == null and
            arg_types[0].kind == .instance and !arg_types[0].is_class_ref and arg_types[0].is_polymorphic)
        {
            var ret: ?*Type = null;
            var all = true;
            for (self.polySubclasses(arg_types[0].class_name)) |sc| {
                const found = classes.classMethodFrom(self, sc, recv_ty.class_name, c.callee.data.member.name) orelse {
                    all = false;
                    break;
                };
                const fd = found.node.data.function_def;
                if (classes.isStaticDef(fd) or classes.hasDecorator(fd.decorators, "classmethod")) {
                    all = false;
                    break;
                }
                var rest = c;
                rest.args = c.args[1..];
                const r = try classes.specializeSuperMethod(self, sc, found.owner, found.node, try methodArgTypesSuper(self, found.node, rest, arg_types[1..], scope), node.line, node.col);
                ret = if (ret) |prev| try instances.unifyElem(self, prev, r) else r;
            }
            if (all) if (ret) |r| return r;
        }
        // `self.__class__(args)`: a new object of the object's own class.
        if (recv_ty.kind == .instance and !recv_ty.is_class_ref and self.classes.contains(recv_ty.class_name) and
            std.mem.eql(u8, c.callee.data.member.name, "__class__"))
        {
            const cn = recv_ty.class_name;
            var at = arg_types[0..@min(arg_types.len, c.args.len)];
            if (classes.classMethod(self, cn, "__init__")) |im| at = try methodArgTypes(self, im, c, at, scope);
            return try classes.specializeClass(self, cn, at, node.line, node.col, node);
        }
        // Un campo que guarda una función (`self.al_pulsar(x)`), también
        // a través de un opcional (`a.type(x)` con `a: ?Action`).
        const fld_recv = if (optPayload(recv_ty)) |pl| (if (pl.kind == .instance) pl else recv_ty) else recv_ty;
        if (fld_recv.kind == .instance and !fld_recv.is_class_ref and
            classes.classMethod(self, fld_recv.class_name, c.callee.data.member.name) == null)
        {
            if (self.class_fields.get(fld_recv.class_name)) |fm| if (fm.get(c.callee.data.member.name)) |ft| {
                if (ft.kind == .func) {
                    _ = try walkExpr(self, c.callee, scope);
                    return try callFuncValue(self, node, arg_types[0..@min(arg_types.len, c.args.len)], scope, node.line, node.col);
                }
                // A method of another object kept in a field (`self.cb = o.m`).
                if (ft.kind == .bound) return try callBound(self, node, ft, scope);
                // Una lambda guardada en el objeto (`self.cb = lambda v: ...`).
                if (ft.kind == .closure) {
                    _ = try walkExpr(self, c.callee, scope);
                    return try resolveClosureCall(self, ft, try closureArgTypes(self, ft, c, arg_types, scope), scope, node.line, node.col, node);
                }
                if (ft.kind == .closure_union) {
                    _ = try walkExpr(self, c.callee, scope);
                    return try resolveClosureUnionCall(self, ft, c, arg_types, scope, node.line, node.col);
                }
                // A field of another type (a value of any type: called as
                // one): what is called is that field's value.
                _ = try walkExpr(self, c.callee, scope);
            };
        }
        // `x.m(args)` con `x` dinámico que puede ser un objeto: el
        // método se especializa en cada clase instanciada que lo
        // tiene (con el mismo número de argumentos); el generador
        // despacha por la vtable del objeto (call.zig). (Also one that may
        // be None, `?ZyAny`: a value of any type all the same.)
        if (recv_ty.kind == .dynamic or (recv_ty.kind == .optional and recv_ty.elem != null and recv_ty.elem.?.kind == .dynamic)) {
            // (Specializations are keyed by their types, and a recursive
            // one already in progress is not walked again, so this ends.)
            const mn = c.callee.data.member.name;
            // A call by name when it runs (the method of whatever object it
            // is, `__zy_dyn_callmethod`): in the table of methods by name.
            try self.bound_names.put(self.arena, mn, {});
            // An object of a class with `__getattr__` and no such method
            // gives the attribute through it, then calls it: its
            // `__getattr__(name)` by name too.
            {
                var git = self.classes.keyIterator();
                while (git.next()) |gcn| {
                    if (self.inactive_classes.contains(gcn.*) or !self.constructed.contains(gcn.*) or classes.classMethod(self, gcn.*, mn) != null) continue;
                    const ga = classes.classMethod(self, gcn.*, "__getattr__") orelse continue;
                    try self.bound_names.put(self.arena, "__getattr__", {});
                    _ = try classes.specializeOnReceiver(self, gcn.*, ga, try self.store.mkInstance(gcn.*), &.{try self.store.mkString()}, node.line, node.col);
                }
            }
            // Its arguments go in as values of any type (the classes'
            // specializations for them, or a built-in's method decided when
            // it runs): a container that goes in is one of items of any type
            // (`dynifyNode`), as codegen/widen.zig would find.
            const any_t = try self.store.mkDynamic();
            for (c.args) |a| try instances.intoSlot(self, a, any_t);
            for (c.kwargs) |kw| try instances.intoSlot(self, kw.value, any_t);
            // A container given to a method of any class of that name that
            // stores into it holds items of any type (`escapedArgs`); and
            // this body storing into its own parameter, its caller's
            // (`noteDynParamStore`).
            {
                if (self.dyn_params.count() != 0 and c.args.len + c.kwargs.len > 0) for (classes.withMethod(self, mn)) |wcn| {
                    const mnode = classes.classMethod(self, wcn, mn) orelse continue;
                    try escapedArgs(self, mnode, if (classes.isStaticDef(mnode.data.function_def)) 0 else 1, c, arg_types);
                };
                const stores = [_][]const u8{ "append", "appendleft", "add", "insert", "extend", "update", "setdefault", "__setitem__" };
                for (stores) |sn| if (std.mem.eql(u8, mn, sn)) try @import("stmt_assign.zig").noteDynParamStore(self, c.callee.data.member.target, scope);
            }
            // Each class's specialization for this call: the generator
            // dispatches on the object's class to exactly these. (The same
            // for every call of this shape: once per pass and set of classes,
            // `dyn_done`.)
            var dkey = std.ArrayList(u8).empty;
            try dkey.print(self.arena, "m:{s}/{d}/{}/{}", .{ mn, c.args.len, c.star_args != null, c.star_kwargs != null });
            for (c.kwargs) |kw| try dkey.print(self.arena, "/{s}", .{kw.name});
            var targets = std.ArrayListUnmanaged(Node.FnTarget).empty;
            const memo = self.dyn_done.get(dkey.items);
            if (memo != null and memo.?.classes == self.constructed.count()) {
                try targets.appendSlice(self.arena, memo.?.targets);
            } else {
            for (classes.withMethod(self, mn)) |cn| {
                // (Only a class the program builds objects of: a dynamic
                // value can be one; an abstract class has none.)
                if (self.inactive_classes.contains(cn) or !self.constructed.contains(cn) or !self.objectsReachable(cn)) continue;
                if (classes.isAbstract(self, cn)) continue;
                const mnode = classes.classMethod(self, cn, mn) orelse continue;
                // A property of that name (a module object's class, `m.K(3)`):
                // read, then what it gives called (`__zy_dyn_callmethod`
                // reads it by name), so its getter is needed.
                if (self.isProperty(cn, mn)) {
                    try self.dyn_attr_names.put(self.arena, mn, {});
                    _ = try classes.specializeOnReceiver(self, cn, mnode, try self.store.mkInstance(cn), &.{}, node.line, node.col);
                    continue;
                }
                if (!methodCallFits(mnode, c.args.len, c.kwargs, c.star_args != null or c.star_kwargs != null)) continue;
                // Its specialization for values of any type, one per class
                // and method that every such call shares: a call on a
                // dynamic value costs the classes, not the calls times the
                // classes (a receiver of a known class keeps its exact one).
                const full = try methodArgTypes(self, mnode, c, arg_types[0..c.args.len], scope);
                {
                    const fps = mnode.data.function_def.params;
                    const base: usize = if (fps.len > 0 and !classes.hasDecorator(mnode.data.function_def.decorators, "staticmethod")) 1 else 0;
                    for (full, 0..) |*ft, i| {
                        if (base + i >= fps.len) break;
                        const p = fps[base + i];
                        // (`*args` a tuple, `**kw` a dict, of values of any type.)
                        ft.* = if (p.is_vararg)
                            try self.store.mkVarTuple(try self.store.mkDynamic())
                        else if (p.is_kwarg)
                            try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic())
                        else
                            try self.store.mkDynamic();
                    }
                }
                // (A classmethod gets the class: `specializeMethodNamed`.)
                const spec = try classes.specializeMethodNamed(self, cn, mnode, try self.store.mkInstance(cn), full, node.line, node.col);
                try targets.append(self.arena, .{ .func = cn, .spec = spec });
            }
            try self.dyn_done.put(self.arena, dkey.items, .{ .classes = self.constructed.count(), .targets = targets.items });
            }
            node.fn_targets = targets.items;
            // Lo que da un método de un valor dinámico también lo es
            // (el generador envuelve en `ZyAny` lo que no lo sea).
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            const mn2 = c.callee.data.member.name;
            // (`ZyAny`'s own method, codegen `emitDynContainerCall`: without
            // keywords; with them it is called by name, a dynamic value.)
            if ((std.mem.eql(u8, mn2, "append") or std.mem.eql(u8, mn2, "add") or std.mem.eql(u8, mn2, "insert") or
                std.mem.eql(u8, mn2, "clear") or std.mem.eql(u8, mn2, "remove") or std.mem.eql(u8, mn2, "extend") or
                std.mem.eql(u8, mn2, "update")) and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null) return self.store.mkVoid();
            // También cuando alguna clase del programa tiene el método: el
            // valor puede ser otro objeto (un `StringIO`), y el generador
            // envuelve en `ZyAny` lo que dé cada rama (None si no da nada).
            return self.store.mkDynamic();
        }
        // Generator protocol methods: g.send(v)/g.throw(...)/g.close().
        // send/throw resume the generator and return its element type;
        // close terminates it and returns None.
        if (recv_ty.kind == .generator) {
            const gmn = c.callee.data.member.name;
            if (std.mem.eql(u8, gmn, "send") and c.args.len == 1 and recv_ty.elem != null) {
                const ge = recv_ty.elem.?;
                const at = arg_types[0];
                if (ge.kind != .void and ge.kind != .none and ge.kind != .unknown and ge.kind != .dynamic and
                    at.kind != .none and at.kind != .void and at.kind != .unknown and !at.eql(ge) and
                    !(at.isNumeric() and ge.isNumeric())) self.send_dyn = true;
            }
            if (std.mem.eql(u8, gmn, "send") or std.mem.eql(u8, gmn, "throw") or
                (std.mem.eql(u8, gmn, "__next__") and c.args.len == 0))
                return recv_ty.elem orelse try self.store.mkUnknown();
            if (std.mem.eql(u8, gmn, "close")) return try self.store.mkVoid();
            if (std.mem.eql(u8, gmn, "__zy_gi_running") or std.mem.eql(u8, gmn, "__zy_gi_suspended")) return try self.store.mkBool();
            if (std.mem.eql(u8, gmn, "__zy_gi_frame")) return try self.store.mkDynamic();
        }
        // `pool.map(f, xs)`: `f` no es un valor, es el nombre de una
        // función. Se especializa aquí para el tipo de elemento de `xs`
        // y se reescribe el argumento al nombre mangled, de modo que el
        // generador emita una llamada directa a esa especialización.
        if (recv_ty.kind == .instance and std.mem.eql(u8, recv_ty.class_name, "__ZyPool") and
            std.mem.eql(u8, c.callee.data.member.name, "map") and c.args.len == 2 and
            c.args[0].kind == .identifier)
        {
            const fname = self.identBase(c.args[0]);
            if (self.funcs.contains(fname)) {
                const elem = arg_types[1].elem orelse try self.store.mkUnknown();
                const spec = try instances.specializeNamed(self, fname, &[_]*Type{elem}, node.line, node.col);
                try self.setIdent(c.args[0], spec.name);
                return self.store.mkList(spec.ret);
            }
        }
        // Un método de un array o del generador de math.random.
        if (recv_ty.kind == .instance and (arrmod.ndOf(recv_ty) != null or std.mem.eql(u8, recv_ty.class_name, arrmod.rng_class))) {
            const kw = try arrmod.readCallKw(c, c.callee.data.member.name, ArrCtx{ .m = self, .scope = scope }, ArrCtx.tyOf);
            if (try arrmod.methodType(self.store, recv_ty, c.callee.data.member.name, arg_types[0..c.args.len], kw)) |t| return t;
            const m = try std.fmt.allocPrint(self.arena, "'{s}' has no method '{s}'", .{ arrmod.pyName(recv_ty.class_name), c.callee.data.member.name });
            return self.fail(m, node.line, node.col, MonoError.InvalidOperation);
        }
        // Method of a built-in object (`h.hexdigest()`).
        if (recv_ty.kind == .instance and std.mem.startsWith(u8, recv_ty.class_name, "__Zy")) {
            if (stdlib.findObjMethod(recv_ty.class_name, c.callee.data.member.name)) |m| {
                const rt = if (m.ret == .recv_elem) recv_ty.elem orelse try self.store.mkUnknown() else try instances.stdlibObjMethodType(self, m, arg_types);
                // A coroutine method not awaited here (`create_task(q.get())`):
                // a coroutine object.
                if (m.coro and !c.direct) return self.store.mkAioValue("__ZyCoro", rt);
                return rt;
            }
            // A method its table has not (`object()` has none, but its
            // dunders): AttributeError when it runs.
            if (!std.mem.startsWith(u8, c.callee.data.member.name, "__")) {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                const tn = if (std.mem.eql(u8, recv_ty.class_name, "__ZyObject")) "object" else recv_ty.class_name["__Zy".len..];
                return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}'", .{ tn, c.callee.data.member.name }));
            }
            return self.store.mkUnknown();
        }
        if (recv_ty.kind == .instance) {
            const mname = c.callee.data.member.name;
            // `obj.prop(args)`: the property's value, then a call of it
            // (a descriptor attribute, functools.partialmethod, is one).
            if (!recv_ty.is_class_ref and classes.isProperty(self, recv_ty.class_name, mname)) {
                _ = try walkExpr(self, c.callee, scope);
                return try self.store.mkDynamic();
            }
            if (classes.classMethod(self, recv_ty.class_name, mname)) |m| {
                try escapedArgs(self, m, if (classes.isStaticDef(m.data.function_def)) 0 else 1, c, arg_types);
                const full = try methodArgTypes(self, m, c, arg_types[0..@min(arg_types.len, c.args.len)], scope);
                const saved_mc = self.pending_method_call;
                self.pending_method_call = c;
                defer self.pending_method_call = saved_mc;
                node.target = try classes.specializeOnReceiver(self, recv_ty.class_name, m, recv_ty, full, node.line, node.col);
                if (self.methodNamed(node.target.?)) |mi| try argsIntoParams(self, c, m, if (mi.is_static) 0 else 1, mi.params);
                if (self.isMethodMutated(recv_ty.class_name, mname, recv_ty.is_class_ref, recv_ty.is_polymorphic)) {
                    try self.bound_names.put(self.arena, mname, {});
                    return self.store.mkDynamic();
                }
                return try methodCallRet(self, recv_ty, mname, node.target.?) orelse self.store.mkUnknown();
            }
            // Dynamically added method (`C.new_m = fn` / `setattr(C, name, fn)`):
            // not statically declared on `C`, resolved via `C`'s runtime namespace.
            if (self.classes.contains(recv_ty.class_name) and
                self.isMethodMutated(recv_ty.class_name, mname, recv_ty.is_class_ref, recv_ty.is_polymorphic))
            {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
                return self.store.mkDynamic();
            }
            // A method only some classes of the hierarchy have, on a value of
            // any of them (`shapes[2].is_convex()`): the dispatcher, which
            // runs theirs and raises AttributeError for the others.
            if (recv_ty.is_polymorphic and !recv_ty.is_class_ref) {
                const has = for (self.class_order.items) |cn| {
                    if (self.isSubclassOf(cn, recv_ty.class_name) and classes.classMethod(self, cn, mname) != null) break true;
                } else false;
                if (has) {
                    try instances.dispatchPoly(self, recv_ty.class_name, mname);
                    node.target = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ recv_ty.class_name, mname });
                    return (try polyMethodRet(self, recv_ty.class_name, mname)) orelse self.store.mkUnknown();
                }
            }
            // A class variable read by the descriptor rule when it runs
            // (`helper = staticmethod(...)`, `classAttrWhenRuns`): called
            // when it runs.
            if (classAttrWhenRuns(self, recv_ty.class_name, mname)) |_| {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
                return self.store.mkDynamic();
            }
            // A function the class holds as a class variable: through the
            // class, called as it is; through an object, with the object
            // first (the descriptor rule, `classFnAttr`): `C.f(obj, ...)`. (A
            // built-in, which does not bind, through an object: called as any
            // value it holds, below.)
            const held_fn: bool = if (classAttr(self, recv_ty.class_name, mname)) |ht| ht.kind == .func or ht.kind == .closure or ht.kind == .closure_union else false;
            if (held_fn and (recv_ty.is_class_ref or classFnAttr(self, recv_ty.class_name, mname) != null)) {
                if (!recv_ty.is_class_ref) {
                    const cls_id = try self.arena.create(Node);
                    cls_id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = recv_ty.class_name } } };
                    const args = try self.arena.alloc(*Node, c.args.len + 1);
                    args[0] = c.callee.data.member.target;
                    @memcpy(args[1..], c.args);
                    node.data.call.callee.data.member.target = cls_id;
                    node.data.call.args = args;
                    return walkExpr(self, node, scope);
                }
                const ct = try walkExpr(self, c.callee, scope);
                if (try callValue(self, node, ct, arg_types, scope)) |r| return r;
            }
            // A field or class variable that holds something callable (a
            // function, a bound method, an object with `__call__`): called
            // like any value.
            // (Through the class too, for a bound method it holds: one that
            // binds no further, `C._counter()` of `_counter = it.__next__`.)
            if (self.classes.contains(recv_ty.class_name) and (!recv_ty.is_class_ref or
                (if (classVarType(self, recv_ty.class_name, mname)) |cv| cv.kind == .bound else false)))
            {
                const held0 = (if (recv_ty.is_class_ref) null else classes.fieldType(self, recv_ty.class_name, mname)) orelse classVarType(self, recv_ty.class_name, mname);
                const held: ?*Type = if (held0) |h0| (optPayload(h0) orelse h0) else null;
                if (held) |h| if (h.kind == .func or h.kind == .bound or h.kind == .closure or h.kind == .closure_union or (h.kind == .instance and !h.is_class_ref)) {
                    const ct = try walkExpr(self, c.callee, scope);
                    if (try callValue(self, node, ct, arg_types, scope)) |r| return r;
                };
            }
            // A field that holds something callable (`self._dict()` with
            // `_dict = dict_type`): called when it runs, a value of any type.
            if (self.classes.contains(recv_ty.class_name) and !recv_ty.is_class_ref) if (classes.fieldType(self, recv_ty.class_name, mname)) |ft| {
                const dynish = ft.kind == .dynamic or (ft.kind == .unknown and self.unknown_dynamic) or
                    (ft.kind == .optional and ft.elem != null and ft.elem.?.kind == .dynamic);
                if (dynish) {
                    // (The value called is the field's: its type here.)
                    _ = try walkExpr(self, c.callee, scope);
                    for (c.args) |a| _ = try walkExpr(self, a, scope);
                    for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                    if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                    if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                    try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
                    return self.store.mkDynamic();
                }
            };
            // A method the class has not, nor a field or class variable of
            // that name, on a class with `__getattr__` (or
            // `__getattribute__`): what that hook gives for the name (a
            // proxy's `getattr(self._target, name)`), called when it runs.
            if (self.classes.contains(recv_ty.class_name) and !recv_ty.is_class_ref and c.kwargs.len == 0 and c.star_args == null and
                classes.fieldType(self, recv_ty.class_name, mname) == null and !classVarInMro(self, recv_ty.class_name, mname))
            {
                const hook = classes.classMethod(self, recv_ty.class_name, "__getattribute__") orelse classes.classMethod(self, recv_ty.class_name, "__getattr__");
                if (hook) |hm| {
                    try classes.specializeMethod(self, recv_ty.class_name, hm, recv_ty, &[_]*Type{try self.store.mkString()}, node.line, node.col);
                    try dynDunder(self, "__call__", c.args.len, node.line, node.col);
                    return self.store.mkDynamic();
                }
            }
            // A method of the built-in type the class is built on (`class
            // S(str)`, kept in `self.data`) that neither the class nor a base
            // of it defines (`s.encode()`): the type's, on its value, as
            // CPython's (`str.encode(s)`, which gives a `bytes`).
            if (self.classes.contains(recv_ty.class_name) and !recv_ty.is_class_ref and
                !std.mem.startsWith(u8, mname, "__") and
                classes.classMethod(self, recv_ty.class_name, mname) == null and
                classes.fieldType(self, recv_ty.class_name, mname) == null and !classVarInMro(self, recv_ty.class_name, mname) and
                classes.classMethod(self, recv_ty.class_name, "__getattr__") == null and
                classes.classMethod(self, recv_ty.class_name, "__getattribute__") == null) bb: {
                const base_t = for (classes.mro(self, recv_ty.class_name)) |cn| {
                    if (self.classes.get(cn)) |cnode| if (cnode.data.class_def.builtin_base) |b| break b;
                } else break :bb;
                const ns = @import("../../codegen/builtin_dir.zig").names(base_t) orelse break :bb;
                for (ns) |n| if (std.mem.eql(u8, n, mname)) {
                    const data = try self.arena.create(Node);
                    data.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.callee.data.member.target, .name = "data" } } };
                    node.data.call.callee.data.member.target = data;
                    return walkExpr(self, node, scope);
                };
            }
            // A method every class inherits from `object` (`o.__eq__(p)`,
            // `Plain.__repr__(o)`), which neither the class nor a base of it
            // defines: `object`'s own (`object.__eq__(o, p)`).
            if (self.classes.contains(recv_ty.class_name) and !recv_ty.is_polymorphic and
                classes.builtinBaseOf(self, recv_ty.class_name) == null and objectMethod(mname) and
                c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null and
                classes.classMethod(self, recv_ty.class_name, mname) == null and
                classes.fieldType(self, recv_ty.class_name, mname) == null and !classVarInMro(self, recv_ty.class_name, mname) and
                classes.classMethod(self, recv_ty.class_name, "__getattr__") == null and
                classes.classMethod(self, recv_ty.class_name, "__getattribute__") == null)
            {
                const obj_id = try self.arena.create(Node);
                obj_id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "object" } } };
                if (!recv_ty.is_class_ref) {
                    const args = try self.arena.alloc(*Node, c.args.len + 1);
                    args[0] = c.callee.data.member.target;
                    @memcpy(args[1..], c.args);
                    node.data.call.args = args;
                }
                node.data.call.callee.data.member.target = obj_id;
                return walkExpr(self, node, scope);
            }
            // A method the class has not, nor a field or class variable of
            // that name (`other.keys()` in a branch that never runs for it,
            // `self.getint(...)` after `setattr(self, "get" + c, f)`): what
            // the object holds by that name when it runs, called, else
            // Python's AttributeError (`__zy_attr_get`).
            if (self.classes.contains(recv_ty.class_name) and !recv_ty.is_class_ref and !recv_ty.is_polymorphic and
                classes.fieldType(self, recv_ty.class_name, mname) == null and
                !classVarInMro(self, recv_ty.class_name, mname) and
                classes.classMethod(self, recv_ty.class_name, "__getattr__") == null and
                classes.classMethod(self, recv_ty.class_name, "__getattribute__") == null)
            {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                // (Only once the types settled: until then a field may appear.)
                if (!self.unknown_dynamic) return self.store.mkDynamic();
                const getter = try self.arena.create(Node);
                getter.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_attr_get" } } };
                const lit = try self.arena.create(Node);
                lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = mname } } };
                const gargs = try self.arena.alloc(*Node, 2);
                gargs[0] = c.callee.data.member.target;
                gargs[1] = lit;
                const read = try self.arena.create(Node);
                read.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = getter, .args = gargs } } };
                node.data.call.callee = read;
                return walkExpr(self, node, scope);
            }
            // The same on the class itself (`cls.m()` in a classmethod of a
            // base whose subclass's mixin has `m`, run for the base): its
            // AttributeError when it runs.
            if (self.classes.contains(recv_ty.class_name) and recv_ty.is_class_ref and
                !classVarInMro(self, recv_ty.class_name, mname) and classes.classMethod(self, recv_ty.class_name, mname) == null)
            {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                // One `object` gives every class (`cls.__subclasshook__(C)`):
                // the class's, read and called when it runs.
                if (objectHas(mname)) {
                    const getter = try self.arena.create(Node);
                    getter.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_attr_get" } } };
                    const lit = try self.arena.create(Node);
                    lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = mname } } };
                    const gargs = try self.arena.alloc(*Node, 2);
                    gargs[0] = c.callee.data.member.target;
                    gargs[1] = lit;
                    const read = try self.arena.create(Node);
                    read.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = getter, .args = gargs } } };
                    node.data.call.callee = read;
                    return walkExpr(self, node, scope);
                }
                // `type`'s own: the classes built on it, when it runs
                // (one made then is among them: `type(name, (C,), ns)`).
                if (std.mem.eql(u8, mname, "__subclasses__") and c.args.len == 0) {
                    for (self.class_order.items) |sub| if (!self.inactive_classes.contains(sub) and self.isSubclassOf(sub, recv_ty.class_name)) {
                        try self.class_values.put(self.arena, sub, {});
                        try self.noteClassValSite(sub);
                    };
                    const callee = try self.arena.create(Node);
                    callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_subclasses" } } };
                    const sargs = try self.arena.alloc(*Node, 1);
                    sargs[0] = c.callee.data.member.target;
                    node.data.call = .{ .callee = callee, .args = sargs };
                    return walkExpr(self, node, scope);
                }
                return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "type object '{s}' has no attribute '{s}'", .{ ast.displayName(recv_ty.class_name), mname }));
            }
        }
        // `xs = []` seguido de `xs.append(v)`: aquí ya se conoce el
        // tipo de `v` (incluso si viene de una función del usuario,
        // que el typechecker no podía resolver), así que se corrige el
        // tipo del contenedor y el de su declaración.
        if (recv_ty.kind == .list or recv_ty.kind == .set) {
            // También cuando el tipo de elemento existe pero lleva un
            // hueco dentro (`tuple(int, unknown)`, una lista de listas
            // sin resolver): el `append` sí sabe el tipo completo.
            // The item type is a type variable (`xs = []`): what goes in
            // binds it, for every place that holds the same list.
            if (instances.trace_dyn) mono.dbgPrint("zy: {s} on list elem {s} with {s} (line {d})\n", .{ c.callee.data.member.name, if (recv_ty.elem) |e| @tagName(e.kind) else "null", if (arg_types.len > 0) @tagName(arg_types[0].kind) else "-", node.line });
            // `xs.append(xs)`: a list that holds itself has items of no
            // fixed type (its own would be endless), each the very object.
            const self_add = c.args.len > 0 and c.callee.data.member.target.kind == .identifier and
                (std.mem.eql(u8, c.callee.data.member.name, "append") or std.mem.eql(u8, c.callee.data.member.name, "add")) and
                c.args[0].kind == .identifier and std.mem.eql(u8, c.args[0].data.identifier.name, c.callee.data.member.target.data.identifier.name);
            if (self_add) {
                const dyn = try self.store.mkDynamic();
                if (recv_ty.elem) |re| {
                    if (typeHasHole(re)) _ = @import("type_rules.zig").bindHoles(re, dyn) else if (re.kind != .dynamic) recv_ty.elem = dyn;
                } else recv_ty.elem = dyn;
            } else if (typeHasHole(recv_ty.elem)) {
                const mname_add = c.callee.data.member.name;
                const add_idx: ?usize = if (std.mem.eql(u8, mname_add, "append") or std.mem.eql(u8, mname_add, "add") or std.mem.eql(u8, mname_add, "appendleft")) 0 else if (std.mem.eql(u8, mname_add, "insert")) 1 else null;
                if (add_idx) |ai| if (recv_ty.elem) |re| if (ai < arg_types.len) {
                    _ = @import("type_rules.zig").bindHoles(re, arg_types[ai]);
                };
            } else {
                // El tipo de elemento ya está cerrado, pero este
                // `append` mete algo que no encaja: en Python la lista
                // simplemente admite las dos cosas, así que se
                // **ensancha** al tipo que las une en vez de fallar.
                try widenElemFromAppend(self, c, recv_ty, arg_types, scope);
            }
            // Into a list or set of any items: a container that goes in
            // is the same object there.
            if (recv_ty.elem) |item_t| {
                const mn_add = c.callee.data.member.name;
                if (c.args.len > 0 and (std.mem.eql(u8, mn_add, "append") or std.mem.eql(u8, mn_add, "add") or std.mem.eql(u8, mn_add, "appendleft") or std.mem.eql(u8, mn_add, "insert"))) {
                    // (The item: `insert`'s last argument.)
                    const item = c.args[c.args.len - 1];
                    if (item_t.kind == .dynamic)
                        try @import("stmt_assign.zig").shareIntoDynamic(self, item, scope)
                    else
                        // Items with containers of items of any type
                        // (`(f, args, kwargs)` into a list of such tuples).
                        try instances.intoSlot(self, item, item_t);
                }
            }
        }
        // `d.setdefault(k, v)`: `v` goes into the dict's values.
        if (recv_ty.kind == .dict and c.args.len == 2 and std.mem.eql(u8, c.callee.data.member.name, "setdefault")) if (recv_ty.elem) |e| try instances.intoSlot(self, c.args[1], e);
        // `xs.sort(key=f)`: mismo caso que `sorted(xs, key=f)`.
        if (recv_ty.kind == .list and std.mem.eql(u8, c.callee.data.member.name, "sort")) {
            if (try sortArgsError(self, c, "sort")) |msg| return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
            for (c.kwargs) |kw| {
                if (!std.mem.eql(u8, kw.name, "key")) continue;
                const kty = try walkExpr(self, kw.value, scope);
                const elem = recv_ty.elem orelse try self.store.mkUnknown();
                if (closureOf(kty)) |clo| {
                    var one = [_]*Type{elem};
                    _ = try resolveClosureCall(self, clo, one[0..], scope, node.line, node.col, null);
                } else {
                    try specializeNamedKey(self, kw.value, elem, node);
                }
            }
        }
        // `d.setdefault(k, v)` with `d = {}` (a variable or a field): its key
        // and value type variables are bound by what goes in.
        if (recv_ty.kind == .dict and std.mem.eql(u8, c.callee.data.member.name, "setdefault") and arg_types.len >= 2) {
            const tr = @import("type_rules.zig");
            if (recv_ty.key) |k| tr.meet(k, arg_types[0]);
            if (recv_ty.elem) |v| tr.meet(v, arg_types[1]);
        }
        if (recv_ty.kind == .set) {
            const smn = c.callee.data.member.name;
            if ((std.mem.eql(u8, smn, "update") or std.mem.eql(u8, smn, "symmetric_difference_update")) and arg_types.len >= 1) {
                for (arg_types) |at| {
                    const ae = iterElemMono(self, at);
                    if (ae.kind == .unknown or ae.kind == .void) continue;
                    if (recv_ty.elem) |cur| {
                        if (typeHasHole(cur)) {
                            _ = @import("type_rules.zig").bindHoles(cur, ae);
                        } else if (!cur.eql(ae)) {
                            recv_ty.elem = try instances.unifyElem(self, cur, ae);
                        }
                    } else recv_ty.elem = ae;
                }
            }
        }
        // `d.setdefault(k, other)` / `d.update(k=other)`: the values widen.
        if (recv_ty.kind == .dict) {
            const mn = c.callee.data.member.name;
            if (std.mem.eql(u8, mn, "setdefault") and arg_types.len >= 1) {
                try empty_literals.widenDictKey(self, recv_ty, arg_types[0]);
                const dv_ty = if (arg_types.len >= 2) arg_types[1] else try self.store.mkNone();
                try empty_literals.widenDictValue(self, c.callee.data.member.target, recv_ty, dv_ty, scope);
            } else if (std.mem.eql(u8, mn, "update") and c.kwargs.len > 0) {
                try empty_literals.widenDictKey(self, recv_ty, try self.store.mkString());
                for (c.kwargs) |kw| {
                    const kt = try walkExpr(self, kw.value, scope);
                    try empty_literals.widenDictValue(self, c.callee.data.member.target, recv_ty, kt, scope);
                }
            }
            // `d.update(other)`: other's keys and values go in (a dict of
            // values of another type, a dynamic value, or an iterable of pairs).
            if (std.mem.eql(u8, mn, "update") and c.args.len == 1 and arg_types.len >= 1) {
                try empty_literals.widenDictFromArg(self, c.callee.data.member.target, recv_ty, arg_types[0], scope);
            }
        }
        // Builtin collection methods: resolve their result types so
        // surrounding expressions (e.g. `d.get(k, 0) + 1`) type-check.
        if (recv_ty.kind == .list or recv_ty.kind == .tuple or recv_ty.kind == .dict or recv_ty.kind == .set) {
            const mn = c.callee.data.member.name;
            const elem_dyn = instances.takesAny(recv_ty);
            const arg_dyn = arg_types.len > 0 and instances.takesAny(arg_types[0]);
            if (std.mem.eql(u8, mn, "sort") and elem_dyn) {
                try self.noteDynDunder("__lt__");
                try self.noteDynDunder("__gt__");
                try self.noteDynDunder("__eq__");
            } else if ((std.mem.eql(u8, mn, "index") or std.mem.eql(u8, mn, "count") or std.mem.eql(u8, mn, "remove")) and (elem_dyn or arg_dyn)) {
                try self.noteDynDunder("__eq__");
                try self.noteDynDunder("__ne__");
                if (recv_ty.kind == .set) try self.noteDynDunder("__hash__");
            } else if ((recv_ty.kind == .dict or recv_ty.kind == .set) and (elem_dyn or arg_dyn)) {
                if (std.mem.eql(u8, mn, "get") or std.mem.eql(u8, mn, "pop") or std.mem.eql(u8, mn, "setdefault") or std.mem.eql(u8, mn, "add") or std.mem.eql(u8, mn, "discard") or std.mem.eql(u8, mn, "update") or std.mem.eql(u8, mn, "symmetric_difference_update")) {
                    try self.noteDynDunder("__hash__");
                    try self.noteDynDunder("__eq__");
                }
            }
        }
        if (try instances.collectionMethodReturn(self, recv_ty, c.callee.data.member.name, arg_types)) |rt| {
            return rt;
        }
        // Builtin string methods (Fase 0).
        if (recv_ty.kind == .string) {
            // `tmpl.format(*xs, **d)`: the expanded values are typed too.
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            const smn = c.callee.data.member.name;
            if (std.mem.eql(u8, smn, "format") or std.mem.eql(u8, smn, "format_map")) {
                for (arg_types) |at| try needFormat(self, at, node.line, node.col);
                for (c.kwargs) |kw| {
                    const kt = if (kw.value.type_id != 0) self.store.types.items[kw.value.type_id - 1] else try walkExpr(self, kw.value, scope);
                    try needFormat(self, kt, kw.value.line, kw.value.col);
                }
                if (c.star_args != null or c.star_kwargs != null or std.mem.eql(u8, smn, "format_map")) {
                    try self.noteDynDunder("__format__");
                }
            }
            if (try stringMethodReturn(self, smn)) |rt| return rt;
        }
        // `s.indices(n)` of a slice object: `(start, stop, step)`.
        if (recv_ty.kind == .slice and std.mem.eql(u8, c.callee.data.member.name, "indices"))
                {
                const es = try self.arena.alloc(*Type, 3);
                for (es) |*e| e.* = try self.store.mkInt(64, true);
                return try self.store.mkTuple(es);
            }
        // Métodos de los números (`n.bit_length()`, `x.hex()`). Un bool es
        // un int (los de int sobre él dan int: `True.__index__()` es 1).
        if (recv_ty.kind == .int or recv_ty.kind == .bool or recv_ty.kind == .float) {
            if (nummethods.find(if (recv_ty.kind == .float) .float else .int, c.callee.data.member.name)) |nm| {
                return switch (nm.ret) {
                    .int => try self.store.mkInt(64, true),
                    .float => try self.store.mkFloat(64),
                    .bool => try self.store.mkBool(),
                    .str => try self.store.mkString(),
                    .bytes => try self.store.mkBytes(),
                    .int_pair => blk: {
                        const es = try self.arena.alloc(*Type, 2);
                        es[0] = try self.store.mkInt(64, true);
                        es[1] = try self.store.mkInt(64, true);
                        break :blk try self.store.mkTuple(es);
                    },
                };
            }
        }
        return self.store.mkUnknown();
    }
    if (c.callee.kind == .identifier) {
        // El nombre con el que se escribió la llamada: una pasada
        // anterior puede haberlo reescrito al de la especialización.
        const name = self.identBase(c.callee);
        // `Process(target=f, args=(...))`: como en `Pool.map`, el
        // objetivo es el nombre de una función. Se especializa para los
        // tipos de la tupla y se reescribe al nombre mangled.
        if (std.mem.eql(u8, name, "__zy_multiprocessing_Process") or
            std.mem.eql(u8, name, "__zy_threading_Thread"))
        {
            try self.noteEffectEscape();
            const is_thread = std.mem.eql(u8, name, "__zy_threading_Thread");
            // The target runs as the call `target(*args, **kwargs)`: typed as
            // that call is (its `*args`, its defaults), and the generator
            // passes the arguments as it does for that call.
            if (try @import("function_values.zig").targetCall(self, c)) |tc| {
                const t = c.kwargs[tc.target].value;
                if (t.kind == .identifier and self.funcs.contains(self.identBase(t))) {
                    const callee = try self.arena.create(Node);
                    callee.* = t.*;
                    callee.data.identifier.name = self.identBase(t);
                    tc.call.data.call.callee = callee;
                    _ = try walkExpr(self, tc.call, scope);
                    try self.setIdent(t, callee.data.identifier.name);
                    // `name=`, `daemon=` of the thread.
                    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "name") or std.mem.eql(u8, kw.name, "daemon")) {
                        _ = try walkExpr(self, kw.value, scope);
                    };
                    return self.store.mkInstance(if (is_thread) "__ZyThread" else "__ZyProcess");
                }
            }
            return self.store.mkUnknown();
        }
        // Calling a closure-typed variable: bind the lambda's params
        // to the argument types, infer its body, and resolve the
        // closure's concrete param/return types for codegen.
        // (A module's name, as an identifier reads it: `walkIdentifierExpr`.)
        const held_by_module: ?VarInfo = if (@import("expr_names_members.zig").moduleNameInFunction(self, name, scope)) |h| .{ .ty = h } else null;
        if (held_by_module orelse scope.lookup(name) orelse (if (self.module_scope) |ms| ms.lookup(name) else null)) |vi| {
            const is_mod_global = held_by_module != null or blk_mg: {
                const ow = scope.owner(name);
                if (ow != null and self.isModuleOwner(ow) and (self.module_names.contains(name) or (self.module_scope != null and self.module_scope.?.vars.contains(name)))) break :blk_mg true;
                if (ow == null and self.module_scope != null and self.module_scope.?.lookup(name) != null) break :blk_mg true;
                break :blk_mg false;
            };
            if (is_mod_global) {
                try self.noteGlobalRead(name);
                if (Monomorphizer.isMutableGlobalType(vi.ty)) try self.noteGlobalWrite(name);
            }
            // A value that is not callable (`obj(...)` with `obj` a str):
            // Python's TypeError when it runs.
            switch (vi.ty.kind) {
                .string, .int, .float, .bool, .list, .tuple, .dict, .set, .bytes, .bytearray, .none, .range => {
                    for (c.args) |a| _ = try walkExpr(self, a, scope);
                    return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object is not callable", .{@import("expr_operators.zig").pyTypeName(vi.ty)}));
                },
                // One of those or None: the TypeError of what it holds.
                .optional => if (vi.ty.elem) |pl| switch (pl.kind) {
                    .string, .int, .float, .bool, .list, .tuple, .dict, .set, .bytes, .bytearray, .range => {
                        for (c.args) |a| _ = try walkExpr(self, a, scope);
                        return notCallableOfValue(self, node, scope);
                    },
                    // A bound method or None (`sub = _cache` with `_cache =
                    // None` at first): the method, or Python's TypeError.
                    .bound => {
                        const pt = try unwrapOptNode(self, &node.data.call.callee, vi.ty, "'NoneType' object is not callable", false);
                        return try callBound(self, node, pt, scope);
                    },
                    // A function made here or None (`key=None`, given a
                    // lambda): what the function gives.
                    .closure, .closure_union => if (c.star_args == null and c.star_kwargs == null) {
                        if (try callValue(self, node, vi.ty, arg_types, scope)) |rt| return rt;
                    },
                    else => {},
                },
                else => {},
            }
            if (vi.ty.kind == .closure_union) {
                c.callee.type_id = self.tid(vi.ty);
                return try resolveClosureUnionCall(self, vi.ty, c, arg_types, scope, node.line, node.col);
            }
            if (vi.ty.kind == .closure) {
                // The callee carries the closure type (codegen calls `.call`
                // even where its own scope lost track, e.g. after unpacking).
                c.callee.type_id = self.tid(vi.ty);
                // `f(*t)` con `t` una tupla fija: sus posiciones son
                // los argumentos.
                var cargs = if (c.star_args == null) try closureArgTypes(self, vi.ty, c, arg_types, scope) else arg_types;
                if (c.star_args) |sa| {
                    const st = try walkExpr(self, sa, scope);
                    if (st.kind == .tuple) {
                        cargs = try std.mem.concat(self.arena, *Type, &.{ arg_types[0..@min(arg_types.len, c.args.len)], st.tuple_elems });
                    } else if ((st.kind == .list or st.kind == .set) and st.elem != null) {
                        // `f(*xs)` with a list: its items fill the rest of the
                        // closure's parameters.
                        const n_params = vi.ty.params.len;
                        const fixed = @min(arg_types.len, c.args.len);
                        if (n_params > fixed) {
                            const full = try self.arena.alloc(*Type, n_params);
                            for (0..n_params) |i| full[i] = if (i < fixed) arg_types[i] else st.elem.?;
                            cargs = full;
                        }
                    }
                }
                const ret = try resolveClosureCall(self, vi.ty, cargs, scope, node.line, node.col, node);
                // Un `async def` anidado llamado sin `await`: una corrutina.
                if (!c.direct) if (vi.ty.lambda_node) |ln| {
                    const dn: *Node = @ptrCast(@alignCast(ln));
                    if (dn.kind == .function_def and dn.data.function_def.is_async and !dn.data.function_def.is_generator)
                        return try self.store.mkAioValue("__ZyCoro", ret);
                };
                return ret;
            }
            // Una variable que guarda una función (`h = f; h(x)`).
            // A variable holding a bound method (`nx = it.__next__; nx()`).
            if (vi.ty.kind == .bound) return try callBound(self, node, vi.ty, scope);
            // `cat("x")` with `cat` an exception class value: the exception.
            if (vi.ty.kind == .instance and std.mem.eql(u8, vi.ty.class_name, "__ZyExcClass"))
                return self.store.mkInstance("__ZyExcVal");
            if (vi.ty.kind == .optional) if (vi.ty.elem) |e| if (e.kind == .instance and std.mem.eql(u8, e.class_name, "__ZyExcClass"))
                return self.store.mkInstance("__ZyExcVal");
            // A function or None (`try: from m import f` / `except
            // ImportError: f = None`): the function, where it is called.
            if (optPayload(vi.ty)) |pl| if (pl.kind == .func) if (try callValue(self, node, vi.ty, arg_types, scope)) |t| return t;
            if (vi.ty.kind == .func) return try callFuncValue(self, node, arg_types[0..@min(arg_types.len, c.args.len)], scope, node.line, node.col);
            // Un valor dinámico (un método ligado de `getattr`, un objeto con
            // `__call__`): lo que dé es dinámico (codegen `__zy_dyn_call`).
            // (Of no type once types settle: of any type, `f = d.get(t)` from
            // a dict nothing fills, narrowed by `if f is not None`.)
            // An object whose type has no `__call__` (an open file passed to
            // `operator.call`) too: Python's TypeError when it runs, which
            // the runtime gives naming its type.
            const not_callable = vi.ty.kind == .instance and !vi.ty.is_class_ref and !std.mem.eql(u8, vi.ty.class_name, "__ZyExcClass") and
                classes.classMethod(self, vi.ty.class_name, "__call__") == null;
            if (vi.ty.kind == .dynamic or (vi.ty.kind == .unknown and self.unknown_dynamic) or not_callable or
                (vi.ty.kind == .optional and vi.ty.elem != null and (vi.ty.elem.?.kind == .dynamic or vi.ty.elem.?.kind == .unknown)))
            {
                try self.noteEffectEscape();
                c.callee.type_id = self.tid(if (vi.ty.kind == .unknown or not_callable) try self.store.mkDynamic() else vi.ty);
                try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
                for (c.args) |a| {
                    const at = try walkExpr(self, a, scope);
                    // A function passed along (`check('ABC', low)`): a
                    // function value the callee receives boxed.
                    if (fnNameOf(self, a) != null and scope.lookup(a.data.identifier.name) == null) {
                        try markFnValue(self, a);
                        try @import("function_values.zig").markFnBoxedNode(self, a);
                    } else if (at.kind == .func or @import("function_values.zig").holdsFunction(self, a)) {
                        try @import("function_values.zig").markFnBoxedNode(self, a);
                    }
                }
                // (`t(*[f(x) for x in xs])`: what is unpacked is typed too.)
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                for (c.kwargs) |kw| {
                    const kt = try walkExpr(self, kw.value, scope);
                    if (fnNameOf(self, kw.value) != null and scope.lookup(kw.value.data.identifier.name) == null) {
                        try markFnValue(self, kw.value);
                        try @import("function_values.zig").markFnBoxedNode(self, kw.value);
                    } else if (kt.kind == .func or @import("function_values.zig").holdsFunction(self, kw.value)) {
                        try @import("function_values.zig").markFnBoxedNode(self, kw.value);
                    }
                }
                return self.store.mkDynamic();
            }
            // `cls(...)` inside a @classmethod: a class-ref-typed local
            // invoked like a constructor builds an instance of the class.
            if (vi.ty.kind == .instance and vi.ty.is_class_ref) {
                // A class whose metaclass has `__call__` (an enumeration:
                // `klass(value)` looks the member up): through it, as the
                // class called by its name is (desugar `MetaUses`). On any
                // other class, `C.__zy_meta_call(args)` is `C(args)`.
                if (!c.direct and classes.classMethod(self, vi.ty.class_name, "__zy_meta_call") != null) {
                    const mem = try self.arena.create(Node);
                    mem.* = .{ .kind = .member, .line = c.callee.line, .col = c.callee.col, .file = c.callee.file, .data = .{ .member = .{ .target = c.callee, .name = "__zy_meta_call" } } };
                    node.data.call.callee = mem;
                    return walkExpr(self, node, scope);
                }
                if (try ctorCallError(self, vi.ty.class_name, c)) |msg| return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
                // (Its arguments as its `__init__` takes them, `*xs`/`**kw`
                // walked: `cls(*_mean_stdev(data))`, as a call by its name.)
                var cargs = arg_types;
                if (classes.classMethod(self, vi.ty.class_name, "__init__")) |im| {
                    try escapedArgs(self, im, 1, c, cargs);
                    cargs = try methodArgTypes(self, im, c, cargs[0..@min(cargs.len, c.args.len)], scope);
                } else {
                    if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                    if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                }
                const saved_mc = self.pending_method_call;
                self.pending_method_call = c;
                defer self.pending_method_call = saved_mc;
                return try classes.specializeClass(self, vi.ty.class_name, cargs, node.line, node.col, node);
            }
            // Callable or non-callable instance: `v(args)` where `v` is an
            // instance of a class. `callValue` specializes `__call__` if
            // present, or emits Python's `TypeError` when the class has none.
            if (vi.ty.kind == .instance and !vi.ty.is_class_ref) {
                // (The callee's type, which the generator reads: a variable
                // of the module read here has none of its own.)
                c.callee.type_id = self.tid(vi.ty);
                if (try callValue(self, node, vi.ty, arg_types, scope)) |r| return r;
            }
        }
        // `math.sin(v)` con `v` una instancia cuya clase tiene el
        // método `sin` (la `Var` de math.autograd): es `v.sin()`. El
        // nodo se reescribe como esa llamada y se vuelve a recorrer.
        if (std.mem.startsWith(u8, name, "__zy_math_") and c.args.len == 1 and arg_types.len >= 1 and
            arg_types[0].kind == .instance and !arg_types[0].is_class_ref and !arg_types[0].is_polymorphic)
        {
            const fname = name["__zy_math_".len..];
            if (classes.classMethod(self, arg_types[0].class_name, fname) != null) {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = fname } } };
                try self.math_calls.put(node, c);
                node.data.call.callee = mem;
                node.data.call.args = &.{};
                const saved_rw = self.math_rewriting;
                self.math_rewriting = node;
                defer self.math_rewriting = saved_rw;
                return walkExpr(self, node, scope);
            }
        }
        // `divmod(v, n)`, `pow(v, e[, m])`, `abs(v)`, `round(v[, n])`,
        // `math.floor/ceil/trunc(v)` with `v` an object whose class defines
        // the special method: `v.__divmod__(n)`... (rewritten and walked
        // again, as above).
        if (c.args.len >= 1 and arg_types.len >= 1 and arg_types[0].kind == .instance and !arg_types[0].is_class_ref and
            !arg_types[0].is_polymorphic and self.math_rewriting != node)
        {
            const Pair = struct { f: []const u8, d: []const u8 };
            const pairs = [_]Pair{
                .{ .f = "divmod", .d = "__divmod__" }, .{ .f = "pow", .d = "__pow__" },     .{ .f = "abs", .d = "__abs__" },
                .{ .f = "round", .d = "__round__" },   .{ .f = "__zy_math_floor", .d = "__floor__" }, .{ .f = "__zy_math_ceil", .d = "__ceil__" },
                .{ .f = "__zy_math_trunc", .d = "__trunc__" },
            };
            for (pairs) |pr| if (std.mem.eql(u8, name, pr.f) and classes.classMethod(self, arg_types[0].class_name, pr.d) != null) {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = pr.d } } };
                try self.math_calls.put(node, c);
                node.data.call.callee = mem;
                node.data.call.args = c.args[1..];
                const saved_rw = self.math_rewriting;
                self.math_rewriting = node;
                defer self.math_rewriting = saved_rw;
                return walkExpr(self, node, scope);
            };
        }
        // `divmod(7, f)`, `pow(2, f)` with `f` an object whose class defines
        // the reflected method and the first a value of a built-in type (it
        // has none for an object of the program, NotImplemented): that
        // method, `f.__rdivmod__(7)`, as Python's protocol goes on to.
        if (c.args.len == 2 and c.kwargs.len == 0 and arg_types.len >= 2 and arg_types[0].kind != .instance and arg_types[0].kind != .dynamic and
            arg_types[1].kind == .instance and !arg_types[1].is_class_ref and !arg_types[1].is_polymorphic and self.math_rewriting != node)
        {
            const rpairs = [_][2][]const u8{ .{ "divmod", "__rdivmod__" }, .{ "pow", "__rpow__" } };
            for (rpairs) |pr| if (std.mem.eql(u8, name, pr[0]) and classes.classMethod(self, arg_types[1].class_name, pr[1]) != null) {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[1], .name = pr[1] } } };
                try self.math_calls.put(node, c);
                const rargs = try self.arena.alloc(*Node, 1);
                rargs[0] = c.args[0];
                node.data.call.callee = mem;
                node.data.call.args = rargs;
                const saved_rw = self.math_rewriting;
                self.math_rewriting = node;
                defer self.math_rewriting = saved_rw;
                return walkExpr(self, node, scope);
            };
        }
        // `sum(objects)`: added with their `+` (desugar's `__zy_sum_objs`).
        if (std.mem.eql(u8, name, "sum") and c.args.len == 1 and c.kwargs.len == 0 and arg_types.len >= 1 and self.funcs.contains("__zy_sum_objs")) {
            const at = arg_types[0];
            const elem: ?*Type = if (at.kind == .list or at.kind == .set) at.elem else if (at.kind == .tuple and at.tuple_elems.len > 0) at.tuple_elems[0] else null;
            if (elem) |e| if (e.kind == .instance and !e.is_class_ref) {
                const id = try self.arena.create(Node);
                id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sum_objs" } } };
                node.data.call.callee = id;
                return walkExpr(self, node, scope);
            };
        }
        // Class constructor.
        if (self.classes.contains(name)) {
            // Arguments its `__init__` does not take: Python's TypeError
            // when it runs.
            if (try ctorCallError(self, name, c)) |msg| return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
            // Los argumentos de `__init__` en el orden de sus parámetros
            // (los por nombre en su sitio; `*args`/`**kwargs` reunidos).
            if (classes.classMethod(self, name, "__init__")) |im| {
                try escapedArgs(self, im, 1, c, arg_types);
                arg_types = try methodArgTypes(self, im, c, arg_types[0..@min(arg_types.len, c.args.len)], scope);
            }
            const saved_mc = self.pending_method_call;
            self.pending_method_call = c;
            defer self.pending_method_call = saved_mc;
            const inst = try classes.specializeClass(self, name, arg_types, node.line, node.col, node);
            // The arguments and the parameters of the `__init__` it runs
            // are the same types (`P(7, [])` on a `list[str]` field).
            if (node.target) |t| if (self.methodNamed(t)) |mi| {
                instances.bindArgs(arg_types, if (mi.is_static) mi.params else mi.params[@min(1, mi.params.len)..]);
                if (classes.classMethod(self, name, "__init__")) |im| try argsIntoParams(self, c, im, if (mi.is_static) 0 else 1, mi.params);
            };
            return inst;
        }
        if (self.funcs.contains(name)) {
            try escapedArgs(self, self.funcs.get(name).?, 0, c, arg_types);
            const eff_args0 = try instances.settleArgs(self, self.funcs.get(name).?, 0, arg_types);
            // (Of a megamorphic function: its version for values of any type.)
            const eff_args = try instances.megamorphicArgs(self, name, self.funcs.get(name).?.data.function_def, eff_args0);
            const mangled = try instances.mangle(self, name, eff_args);
            try recordFnFlow(self, name, mangled, c, eff_args);
            const ret = try instances.specialize(self, name, eff_args, node.line, node.col);
            try self.setIdent(c.callee, mangled);
            instances.bindArgsOf(self, mangled, eff_args);
            if (self.seen.get(mangled)) |idx| try argsIntoParams(self, c, self.funcs.get(name).?, 0, self.instances.items[idx].params);
            try specializeCallbacks(self, name, c, node.line, node.col);
            // Un `async def` llamado sin `await`: una corrutina.
            if (!c.direct) if (self.funcs.get(name)) |fnode| {
                if (fnode.kind == .function_def and fnode.data.function_def.is_async and !fnode.data.function_def.is_generator)
                    return try self.store.mkAioValue("__ZyCoro", ret);
            };
            return ret;
        }
        // `str(*t)`: with `t` a tuple (fixed length), the built-in takes its
        // elements as the arguments, `str(t[0], t[1])`; with another
        // sequence, it is applied to it when it runs (a dynamic value).
        if (c.star_args) |sa| if (c.star_kwargs == null and c.kwargs.len == 0 and scope.lookup(name) == null and
            @import("../../pybuiltins.zig").takesSpread(name))
        {
            const st = try walkExpr(self, sa, scope);
            if (st.kind != .tuple or (sa.kind != .identifier and sa.kind != .tuple)) {
                for (c.args) |x| _ = try walkExpr(self, x, scope);
                return self.store.mkDynamic();
            }
            {
                const extra = try self.arena.alloc(*Node, st.tuple_elems.len);
                for (extra, 0..) |*x, i| {
                    const idx = try self.arena.create(Node);
                    idx.* = .{ .kind = .int_literal, .line = sa.line, .col = sa.col, .file = sa.file, .data = .{ .int_literal = .{ .text = try std.fmt.allocPrint(self.arena, "{d}", .{i}), .value = @intCast(i) } } };
                    x.* = try self.arena.create(Node);
                    x.*.* = .{ .kind = .index, .line = sa.line, .col = sa.col, .file = sa.file, .data = .{ .index = .{ .target = sa, .index = idx } } };
                }
                node.data.call.args = try std.mem.concat(self.arena, *Node, &.{ c.args, extra });
                node.data.call.star_args = null;
                return walkExpr(self, node, scope);
            }
        };
        // `dict(m)` of a mapping object of the program.
        if (std.mem.eql(u8, name, "dict") and arg_types.len == 1 and c.kwargs.len == 0 and arg_types[0].kind == .instance and
            !arg_types[0].is_class_ref and self.funcs.contains("__zy_dict_of") and
            classes.classMethod(self, arg_types[0].class_name, "keys") != null and
            classes.classMethod(self, arg_types[0].class_name, "__getitem__") != null)
        {
            const id = try self.arena.create(Node);
            id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_dict_of" } } };
            node.data.call.callee = id;
            return walkExpr(self, node, scope);
        }
        // A builtin that iterates given what does not iterate (`list(5)`,
        // `Counter(None)`, `zip(xs, 3)`): Python's TypeError when it runs.
        // `tuple(t)`, `list(t)`, `len(t)` of a struct_time: of its tuple.
        if (!self.funcs.contains(name) and !self.classes.contains(name) and c.args.len == 1 and arg_types.len >= 1 and
            (iterSlots(name, 1) != null or std.mem.eql(u8, name, "len")))
        {
            if (try @import("expr_containers.zig").structTimeTuple(self, &node.data.call.args[0], arg_types[0], scope)) |_| return walkExpr(self, node, scope);
        }
        if (!self.funcs.contains(name) and !self.classes.contains(name)) if (iterSlots(name, c.args.len)) |slots| {
            for (c.args, 0..) |_, i| {
                if (i >= arg_types.len or i < slots.first or (slots.only_first and i > slots.first)) continue;
                const ec = @import("expr_containers.zig");
                const t = (if (std.mem.eql(u8, name, "reversed"))
                    try ec.notIterableError(self, c.args[i], arg_types[i], scope, "'{s}' object is not reversible")
                else
                    try ec.notIterableError(self, c.args[i], arg_types[i], scope, "'{s}' object is not iterable")) orelse continue;
                _ = t;
                return walkExpr(self, node, scope);
            }
        };
        // A builtin that iterates (`list(obj)`, `sorted(obj)`,
        // `sum(obj)`...) over an object with `__iter__`: the argument
        // becomes `[x for x in obj]`, which runs the protocol.
        {
            const iterating = [_][]const u8{ "list", "tuple", "set", "frozenset", "sorted", "sum", "min", "max", "any", "all", "enumerate", "zip", "dict", "reversed" };
            var is_it = false;
            for (iterating) |nm| if (std.mem.eql(u8, nm, name)) {
                is_it = true;
            };
            // `max(a, b)` compares its arguments; only `max(xs)` iterates.
            if ((std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) and c.args.len != 1) is_it = false;
            if (is_it and !self.funcs.contains(name) and !self.classes.contains(name)) {
                var changed = false;
                for (c.args, 0..) |arg, i| {
                    if (i >= arg_types.len) break;
                    if (i > 0 and !std.mem.eql(u8, name, "zip")) break;
                    const at = arg_types[i];
                    if (at.kind != .instance or at.is_class_ref) continue;
                    if (classes.classMethod(self, at.class_name, "__iter__") == null) continue;
                    // `reversed(obj)` with `__reversed__` is the method.
                    if (std.mem.eql(u8, name, "reversed") and classes.classMethod(self, at.class_name, "__reversed__") != null) continue;
                    self.iter_comp_n += 1;
                    const vn = try std.fmt.allocPrint(self.arena, "__zy_it{d}", .{self.iter_comp_n});
                    const clauses = try self.arena.alloc(ast.CompClause, 1);
                    clauses[0] = .{ .var_name = vn, .iter = arg };
                    const el = try self.arena.create(Node);
                    el.* = .{ .kind = .identifier, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .identifier = .{ .name = vn } } };
                    const comp = try self.arena.create(Node);
                    comp.* = .{ .kind = .list_comp, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .list_comp = .{ .element = el, .clauses = clauses } } };
                    node.data.call.args[i] = comp;
                    changed = true;
                }
                if (changed) return walkExpr(self, node, scope);
            }
        }
        // Builtins that dispatch to a dunder method on an instance
        // (len -> __len__, str -> __str__, repr -> __repr__, hash ->
        // __hash__) must specialize that method so codegen can emit it.
        // `abs(x)`, `float(x)`, `int(x)`, `round(x[, n])` sobre una
        // instancia con el método especial: es la llamada al método.
        if (arg_types.len >= 1 and arg_types[0].kind == .instance and !arg_types[0].is_class_ref and c.kwargs.len == 0 and c.star_args == null) {
            const pairs = [_][2][]const u8{ .{ "abs", "__abs__" }, .{ "float", "__float__" }, .{ "int", "__int__" }, .{ "round", "__round__" }, .{ "complex", "__complex__" }, .{ "reversed", "__reversed__" }, .{ "bytes", "__bytes__" } };
            for (pairs) |pr| if (std.mem.eql(u8, name, pr[0]) and !self.funcs.contains(name) and
                (c.args.len == 1 or (c.args.len == 2 and std.mem.eql(u8, pr[0], "round"))))
            {
                if (classes.classMethod(self, arg_types[0].class_name, pr[1]) == null) break;
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = pr[1] } } };
                node.data.call.callee = mem;
                node.data.call.args = c.args[1..];
                return walkExpr(self, node, scope);
            };
        }
        // `len(x)`, `abs(x)`, `bytes(x)` of a dynamic value that may be an
        // object: its `__len__`, `__abs__`, `__bytes__`.
        if (arg_types.len == 1 and arg_types[0].kind == .dynamic and !self.funcs.contains(name)) {
            const ds = [_][2][]const u8{ .{ "len", "__len__" }, .{ "abs", "__abs__" }, .{ "bytes", "__bytes__" } };
            for (ds) |d| if (std.mem.eql(u8, name, d[0])) try dynDunder(self, d[1], 0, node.line, node.col);
        }
        // Demand-driven dynamic dunders for builtins on dynamic values / dynamic containers.
        if (!self.funcs.contains(name)) {
            if (std.mem.eql(u8, name, "format") and arg_types.len >= 1) {
                try needFormat(self, arg_types[0], node.line, node.col);
            } else if (std.mem.eql(u8, name, "dir")) {
                if (arg_types.len >= 1 and arg_types[0].kind == .instance and !arg_types[0].is_class_ref) {
                    if (classes.classMethod(self, arg_types[0].class_name, "__dir__")) |dm| {
                        const saved_d = self.diag;
                        classes.specializeMethod(self, arg_types[0].class_name, dm, arg_types[0], &.{}, node.line, node.col) catch {
                            self.diag = saved_d;
                        };
                    }
                } else if (arg_types.len >= 1 and (arg_types[0].kind == .dynamic or arg_types[0].kind == .unknown)) {
                    try self.noteDynDunder("__dir__");
                }
            } else if (std.mem.eql(u8, name, "int") and arg_types.len >= 1 and arg_types[0].kind == .dynamic) {
                try self.noteDynDunder("__int__");
                try self.noteDynDunder("__index__");
                try self.noteDynDunder("__trunc__");
            } else if (std.mem.eql(u8, name, "hash") and arg_types.len >= 1 and arg_types[0].kind == .dynamic) {
                try self.noteDynDunder("__hash__");
            } else if (std.mem.eql(u8, name, "iter") and arg_types.len >= 1 and arg_types[0].kind == .dynamic) {
                try self.noteDynDunder("__iter__");
            } else if (std.mem.eql(u8, name, "pow") and arg_types.len >= 2 and (arg_types[0].kind == .dynamic or arg_types[1].kind == .dynamic)) {
                try self.noteDynDunder("__pow__");
                try self.noteDynDunder("__rpow__");
            } else if (std.mem.eql(u8, name, "divmod") and arg_types.len >= 2 and (arg_types[0].kind == .dynamic or arg_types[1].kind == .dynamic)) {
                try self.noteDynDunder("__divmod__");
                try self.noteDynDunder("__rdivmod__");
                try self.noteDynDunder("__floordiv__");
                try self.noteDynDunder("__rfloordiv__");
                try self.noteDynDunder("__mod__");
                try self.noteDynDunder("__rmod__");
            } else if (std.mem.eql(u8, name, "sum") and arg_types.len >= 1) {
                const ie = iterElemMono(self, arg_types[0]);
                if (ie.kind == .dynamic or ie.kind == .unknown or (arg_types.len >= 2 and arg_types[1].kind == .dynamic)) {
                    try self.noteDynDunder("__add__");
                    try self.noteDynDunder("__radd__");
                }
            } else if ((std.mem.eql(u8, name, "any") or std.mem.eql(u8, name, "all") or std.mem.eql(u8, name, "filter")) and arg_types.len >= 1) {
                const it_arg = if (std.mem.eql(u8, name, "filter") and arg_types.len >= 2) arg_types[1] else arg_types[0];
                const ie = iterElemMono(self, it_arg);
                if (ie.kind == .dynamic or ie.kind == .unknown) {
                    try self.noteDynDunder("__bool__");
                    try self.noteDynDunder("__len__");
                }
            } else if (std.mem.eql(u8, name, "sorted") or std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
                var any_dyn = false;
                for (arg_types) |at| {
                    if (at.kind == .dynamic or at.kind == .unknown) any_dyn = true;
                    const ie = iterElemMono(self, at);
                    if (ie.kind == .dynamic or ie.kind == .unknown) any_dyn = true;
                }
                if (any_dyn) {
                    try self.noteDynDunder("__lt__");
                    try self.noteDynDunder("__gt__");
                    try self.noteDynDunder("__eq__");
                }
            } else if (std.mem.eql(u8, name, "bin") or std.mem.eql(u8, name, "hex") or std.mem.eql(u8, name, "oct") or std.mem.eql(u8, name, "chr") or std.mem.eql(u8, name, "range")) {
                for (arg_types) |at| if (at.kind == .dynamic) {
                    try self.noteDynDunder("__index__");
                    break;
                };
            } else if (std.mem.eql(u8, name, "set") or std.mem.eql(u8, name, "frozenset") or std.mem.eql(u8, name, "dict")) {
                if (arg_types.len >= 1) {
                    const ie = iterElemMono(self, arg_types[0]);
                    if (arg_types[0].kind == .dynamic or ie.kind == .dynamic) {
                        try self.noteDynDunder("__hash__");
                        try self.noteDynDunder("__eq__");
                    }
                }
            }
        }
        // `math.floor/ceil/trunc(x)` likewise: its `__floor__`...
        if (arg_types.len == 1 and arg_types[0].kind == .dynamic) {
            const fs = [_][2][]const u8{ .{ "__zy_math_floor", "__floor__" }, .{ "__zy_math_ceil", "__ceil__" }, .{ "__zy_math_trunc", "__trunc__" } };
            for (fs) |fd| if (std.mem.eql(u8, name, fd[0])) try dynDunder(self, fd[1], 0, node.line, node.col);
        }
        // `round(x[, n])` likewise: its `__round__`.
        if (arg_types.len >= 1 and arg_types.len <= 2 and arg_types[0].kind == .dynamic and std.mem.eql(u8, name, "round") and !self.funcs.contains(name))
            try dynDunder(self, "__round__", arg_types.len - 1, node.line, node.col);
        // `float(s)` / `int(s)` of an object of a class built on a built-in
        // type (`class S(str)`, kept in `s.data`) with no conversion of its
        // own: of its value, as CPython's (`float(S("1.5"))`).
        if ((std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "int")) and c.args.len >= 1 and arg_types.len >= 1 and
            scope.lookup(name) == null and !self.funcs.contains(name) and
            arg_types[0].kind == .instance and !arg_types[0].is_class_ref and self.classes.contains(arg_types[0].class_name))
        {
            const cn = arg_types[0].class_name;
            const based = for (classes.mro(self, cn)) |anc| {
                if (self.classes.get(anc)) |cnode| if (cnode.data.class_def.builtin_base != null) break true;
            } else false;
            const own = for ([_][]const u8{ "__float__", "__int__", "__index__", "__trunc__" }) |d| {
                if (classes.classMethod(self, cn, d) != null) break true;
            } else false;
            if (based and !own) {
                const data = try self.arena.create(Node);
                data.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = "data" } } };
                const args = try self.arena.dupe(*Node, c.args);
                args[0] = data;
                node.data.call.args = args;
                return walkExpr(self, node, scope);
            }
        }
        // A builtin given a value of a type it never takes (in a branch that
        // never runs for it): Python's TypeError when it runs.
        if (arg_types.len >= 1 and scope.lookup(name) == null) if (try instances.badBuiltinArg(self, name, arg_types[0])) |msg| {
            return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
        };
        // `isinstance(x, 4)` / `issubclass(5, int)`: an argument that is no
        // class where one goes; Python's TypeError when it runs.
        if ((std.mem.eql(u8, name, "isinstance") or std.mem.eql(u8, name, "issubclass")) and scope.lookup(name) == null and
            !self.funcs.contains(name) and arg_types.len == 2)
        {
            const not_cls = struct {
                fn f(t: *Type) bool {
                    return switch (t.kind) {
                        .int, .float, .bool, .string, .bytes, .list, .dict, .set, .none => true,
                        .instance => !t.is_class_ref,
                        else => false,
                    };
                }
            }.f;
            const isi = std.mem.eql(u8, name, "isinstance");
            // (An instance of the program may be a class held by value: only
            // literals and builtin values are surely no class.)
            const is_math_dtype = c.args[1].kind == .identifier and
                std.mem.startsWith(u8, c.args[1].data.identifier.name, "__zy_math_") and
                (arrmod.dtypeOfName(c.args[1].data.identifier.name) != null or std.mem.eql(u8, c.args[1].data.identifier.name, "__zy_math_floating"));
            const second = !is_math_dtype and arg_types[1].kind != .instance and not_cls(arg_types[1]) and arg_types[1].kind != .none;
            if (second) return @import("expr_containers.zig").runtimeTypeError(self, node, scope, if (isi) "isinstance() arg 2 must be a type, a tuple of types, or a union" else "issubclass() arg 2 must be a class, a tuple of classes, or a union");
            if (!isi and arg_types[0].kind != .instance and not_cls(arg_types[0])) return @import("expr_containers.zig").runtimeTypeError(self, node, scope, "issubclass() arg 1 must be a class");
        }
        // `int(x, base)` with a base that is no integer, or more arguments
        // (`int(*args)` of a tuple of three, in a branch that never runs):
        // Python's TypeError when it runs.
        if (std.mem.eql(u8, name, "int") and scope.lookup(name) == null and !self.funcs.contains(name) and arg_types.len >= 2) {
            if (arg_types.len > 2) return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "int() takes at most 2 arguments ({d} given)", .{arg_types.len}));
            switch (arg_types[1].kind) {
                .string, .float, .list, .tuple, .dict, .set, .bytes, .none => return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object cannot be interpreted as an integer", .{@import("expr_operators.zig").pyTypeName(arg_types[1])})),
                else => {},
            }
        }
        // (Of the class itself, `repr(C)`: the type's, not its method.)
        if (arg_types.len == 1 and arg_types[0].kind == .instance and !arg_types[0].is_class_ref) {
            const dunder: ?[]const u8 =
                if (std.mem.eql(u8, name, "len")) "__len__" else if (std.mem.eql(u8, name, "str")) "__str__" else if (std.mem.eql(u8, name, "repr")) "__repr__" else if (std.mem.eql(u8, name, "hash")) "__hash__" else null;
            if (dunder) |dname| {
                if (classes.classMethod(self, arg_types[0].class_name, dname)) |m| {
                    try classes.specializeMethod(self, arg_types[0].class_name, m, arg_types[0], &[_]*Type{}, node.line, node.col);
                    // `len` takes what `__len__` gives as an integer: an
                    // object's `__index__`, called by name when it runs
                    // (runtime `__zy_len_result_try`).
                    if (std.mem.eql(u8, dname, "__len__")) if (methodRet(self, arg_types[0].class_name, dname)) |r| {
                        if (r.kind != .int and r.kind != .bool) try dynDunder(self, "__index__", 0, node.line, node.col);
                    };
                    // `str(x)`/`repr(x)` whose method gives no text: Python's
                    // TypeError (once the types settled).
                    if (self.unknown_dynamic and (std.mem.eql(u8, dname, "__str__") or std.mem.eql(u8, dname, "__repr__"))) if (methodRet(self, arg_types[0].class_name, dname)) |r| {
                        switch (r.kind) {
                            .int, .float, .bool, .none, .list, .dict, .set, .tuple, .bytes => {
                                const msg = try std.fmt.allocPrint(self.arena, "{s} returned non-string (type {s})", .{ dname, @import("expr_operators.zig").pyTypeName(r) });
                                return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
                            },
                            else => {},
                        }
                    };
                }
            }
        }
        // Functional builtins taking a callable over an iterable's
        // elements: specialize the lambda/closure argument with the
        // element type so its body is typed concretely (e.g. `x * 2`
        // over ZyInt emits boxed arithmetic) and `map`'s result element
        // type resolves to the closure's return type.
        if (std.mem.eql(u8, name, "map") or std.mem.eql(u8, name, "filter")) {
            if (arg_types.len == 2 and closureOf(arg_types[0]) != null) {
                var one = [_]*Type{iterElemMono(self, arg_types[1])};
                const cret = try resolveClosureCall(self, closureOf(arg_types[0]).?, one[0..], scope, node.line, node.col, null);
                if (std.mem.eql(u8, name, "map")) {
                    return try self.store.mkList(cret);
                }
                return try self.store.mkList(one[0]);
            }
        }
        if (std.mem.eql(u8, name, "sorted") and !self.funcs.contains(name)) if (try sortArgsError(self, c, "sorted")) |msg|
            return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
        if ((std.mem.eql(u8, name, "sorted") or std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max"))) {
            // Specialize a `key=` callable over the iterable's elements.
            for (c.kwargs) |kw| {
                if (std.mem.eql(u8, kw.name, "key")) {
                    const kty = try walkExpr(self, kw.value, scope);
                    if (closureOf(kty) != null and arg_types.len >= 1) {
                        var one = [_]*Type{iterElemMono(self, arg_types[0])};
                        _ = try resolveClosureCall(self, closureOf(kty).?, one[0..], scope, node.line, node.col, null);
                    } else if (arg_types.len >= 1) {
                        try specializeNamedKey(self, kw.value, iterElemMono(self, arg_types[0]), node);
                    }
                }
            }
            // `min(xs, default=d)`: an item, or `d` when `xs` is empty.
            if (!std.mem.eql(u8, name, "sorted") and c.args.len == 1) for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "default")) {
                const item = (try instances.builtinReturnType(self, name, arg_types[0..1])) orelse iterElemMono(self, arg_types[0]);
                return instances.unifyElem(self, item, try walkExpr(self, kw.value, scope));
            };
        }
        // An array that may be None (a field set to None first): the array;
        // a None there is Python's error when the call runs.
        if (arrmod.symName(name) != null) for (c.args, 0..) |*a, i| {
            if (i >= arg_types.len) break;
            if (optPayload(arg_types[i])) |pl| if (arrmod.ndOf(pl) != null) {
                arg_types[i] = try unwrapOptNode(self, a, arg_types[i], "'NoneType' object is not an array", false);
            };
        };
        if (if (arrmod.useArrayPath(name, arg_types[0..@min(arg_types.len, c.args.len)], self.programHasArrays())) arrmod.symName(name) else null) |npn| {
            self.array_path = true;
            const kw = try arrmod.readCallKw(c, name, ArrCtx{ .m = self, .scope = scope }, ArrCtx.tyOf);
            if (try arrmod.symCallType(self.store, name, arg_types[0..c.args.len], kw)) |t| return t;
            // An argument whose type a later pass learns (`r` of a loop over
            // a list not typed yet): not known yet either, not an error and
            // not a dynamic value that would stick to what it is stored in.
            // (Or a list or tuple of items not known yet: `stack([self._walk(...)
            // for ...])` in `_walk` itself, known once its other returns are.)
            for (arg_types[0..c.args.len]) |at| {
                if (at.kind == .unknown) return self.store.mkUnknown();
                if ((at.kind == .list or at.kind == .set) and at.elem != null and at.elem.?.kind == .unknown and !self.unknown_dynamic) return self.store.mkUnknown();
                if (at.kind == .tuple) for (at.tuple_elems) |te| if (te.kind == .unknown and !self.unknown_dynamic) return self.store.mkUnknown();
            }
            // None where an array goes (a field only None so far, `self.eq =
            // None`, read under `is not None`): not known yet before the
            // types settle (a later store gives it its array); after, the
            // TypeError of the call when it runs.
            for (arg_types[0..c.args.len]) |at| if (at.kind == .none) {
                if (!self.unknown_dynamic) return self.store.mkUnknown();
                return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "math.{s}() argument must be an array, not None", .{npn}));
            };
            // An array held as a dynamic value (`v = getattr(obj, n)`):
            // the function goes by what it holds when it runs, as in Python
            // (codegen/arrays.zig `__zy_math_dyn`).
            if (arg_types.len > 0 and (arg_types[0].kind == .dynamic or (arrmod.dynDispatched(npn) and arrmod.anyDynamicNoArray(arg_types[0..c.args.len])))) {
                // (Only once the types settle: before, a later pass may give
                // it its array, and a dynamic result would stick.)
                if (!self.unknown_dynamic) return self.store.mkUnknown();
                // (A speculative specialization for a dynamic argument, in a
                // program with no arrays, is not kept for this: the error
                // below; with arrays, the dynamic value may be one.)
                if (!self.speculative or self.programHasArrays()) {
                    // (The arrays' runtime then goes in the program.)
                    _ = try arrmod.ndType(self.store, .{ .dtype = .f64, .ndim = arrmod.DYN });
                    // An object that is no array takes it by its own method
                    // of that name (`math.tanh(t)` is `t.tanh()`): the call
                    // `v.<name>(...)` on the dynamic value, walked, gives the
                    // classes that have it their specialization for it.
                    if (arrmod.dynDispatched(npn) and arg_types[0].kind == .dynamic) {
                        const mem = try self.arena.create(Node);
                        mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = npn } } };
                        const mc = try self.arena.create(Node);
                        mc.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = mem, .args = c.args[1..], .kwargs = c.kwargs } } };
                        _ = try walkExpr(self, mc, scope);
                        // (Called by its name when it runs: in the table of
                        // methods by name, codegen `__zy_eval_meths`.)
                        try self.bound_names.put(self.arena, npn, {});
                    }
                    return self.store.mkDynamic();
                }
            }
            // `concatenate((x, a))` with `x` a number (an array of zero
            // dimensions): the library's ValueError when it runs.
            if (std.mem.eql(u8, npn, "concatenate") and c.args.len >= 1) {
                const t0 = arg_types[0];
                const elems: []const *Type = if (t0.kind == .tuple) t0.tuple_elems else &.{};
                for (elems) |e| if (e.kind == .int or e.kind == .float or e.kind == .bool) {
                    return @import("expr_containers.zig").runtimeValueError(self, node, scope, "zero-dimensional arrays cannot be concatenated");
                };
            }
            // (Only once the types settle: an argument may still be of a
            // type a later pass widens, `v[0]` of what is a vector only for
            // now.)
            if (!self.unknown_dynamic) return self.store.mkUnknown();
            // (With the types the call got: what to change is then clear.)
            var tys = std.ArrayList(u8).empty;
            for (arg_types[0..c.args.len], 0..) |at, i| {
                if (i > 0) try tys.appendSlice(self.arena, ", ");
                try tys.appendSlice(self.arena, @import("../../types.zig").typeSuffix(self.arena, at) catch "?");
            }
            const m = try std.fmt.allocPrint(self.arena, "math.{s}() is not supported with these arguments ({s})", .{ npn, tys.items });
            return self.fail(m, node.line, node.col, MonoError.InvalidOperation);
        }
        // `asyncio.gather(*corrutinas)`: la lista de sus resultados; con
        // `return_exceptions=True`, resultados o excepciones (dinámicos).
        if (std.mem.eql(u8, name, "__zy_asyncio_gather")) {
            var ret_exc = false;
            for (c.kwargs) |kw| {
                _ = try walkExpr(self, kw.value, scope);
                if (std.mem.eql(u8, kw.name, "return_exceptions") and !(kw.value.kind == .bool_literal and !kw.value.data.bool_literal.value)) ret_exc = true;
            }
            if (ret_exc) {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                return self.store.mkList(try self.store.mkDynamic());
            }
            if (c.star_args) |sa| {
                const st = try walkExpr(self, sa, scope);
                if (st.kind == .list) if (st.elem) |e| if (e.elem) |r| return self.store.mkList(r);
                return self.store.mkList(try self.store.mkDynamic());
            }
        }
        // `asyncio.start_server(manejador, host, puerto)`: el
        // manejador se especializa con `(reader, writer)` y el nombre
        // del argumento pasa a ser el de esa especialización.
        if (std.mem.eql(u8, name, "__zy_asyncio_start_server") and c.args.len >= 1 and c.args[0].kind == .identifier) {
            const hb = self.identBase(c.args[0]);
            if (self.funcs.contains(hb)) {
                const rw = try self.arena.alloc(*Type, 2);
                rw[0] = try self.store.mkInstance("__ZyAioReader");
                rw[1] = try self.store.mkInstance("__ZyAioWriter");
                try self.setIdent(c.args[0], (try instances.specializeNamed(self, hb, rw, node.line, node.col)).name);
            }
            return self.store.mkInstance("__ZyAioServer");
        }
        // `exec(código, ns)` con `ns = {}`: el espacio de nombres es
        // `dict[str, dinámico]` (codegen/rt_eval.zig lo usa tal cual).
        if ((std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "exec")) and c.args.len >= 2) {
            for (c.args[1..]) |d| {
                if (d.kind != .identifier) continue;
                const dn = d.data.identifier.name;
                const vi = scope.lookup(dn) orelse continue;
                if (vi.ty.kind != .dict) continue;
                const tr = @import("type_rules.zig");
                if (vi.ty.key) |k| _ = tr.bindHoles(k, try self.store.mkString());
                if (vi.ty.elem) |v| _ = tr.bindHoles(v, try self.store.mkDynamic());
            }
        }
        // `open(p, "rb")`: un fichero binario (lee y escribe `bytes`).
        if (std.mem.eql(u8, name, "open") and stdlib.binaryOpenMode(c)) {
            try self.noteEffectEscape();
            return self.store.mkInstance("__ZyFileB");
        }
        // (A mode known when it runs: either, held as a value of any type.)
        if (std.mem.eql(u8, name, "open") and stdlib.openModeUnknown(c)) {
            try self.noteEffectEscape();
            return self.store.mkDynamic();
        }
        // `bool(obj)`: su `__bool__` / `__len__`, como un `if`.
        if (std.mem.eql(u8, name, "bool") and arg_types.len >= 1) try specializeTruthy(self, arg_types[0], node.line, node.col);
        // `zip(*filas)`: una lista de tuplas del elemento de las filas.
        if (std.mem.eql(u8, name, "zip") and c.star_args != null and c.args.len == 0) {
            const rt = try walkExpr(self, c.star_args.?, scope);
            const row = iterElemMono(self, rt);
            return self.store.mkList(try self.store.mkList(iterElemMono(self, row)));
        }
        // `zip(a, b, strict=True)`: el tipo sale solo de los posicionales.
        // (Also `min(d, key=f)`: its `key` is no item to choose from.)
        const bt_args = if (std.mem.eql(u8, name, "zip") or std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) arg_types[0..@min(arg_types.len, c.args.len)] else arg_types;
        // `setattr(o, name, v)` on an object whose class has its own
        // `__setattr__`: that method, as Python's `setattr` calls it
        // (`object.__setattr__` is the raw store, `__zy_rawsetattr`).
        if (std.mem.eql(u8, name, "setattr") and c.args.len == 3 and c.kwargs.len == 0 and arg_types.len >= 1 and
            arg_types[0].kind == .instance and !arg_types[0].is_class_ref and classes.classMethod(self, arg_types[0].class_name, "__setattr__") != null)
        {
            const mem = try self.arena.create(Node);
            mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = c.args[0], .name = "__setattr__" } } };
            node.data.call.callee = mem;
            node.data.call.args = c.args[1..];
            return walkExpr(self, node, scope);
        }
        // A store into an object's attribute named when it runs (or by a
        // text): the field it names, any field when the name is not known,
        // holds that value too (`joinField`).
        if ((std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr")) and c.args.len == 3 and arg_types.len >= 3) {
            // (An object that may be None: what it holds.)
            const ot = if (arg_types[0].kind == .optional and arg_types[0].elem != null) arg_types[0].elem.? else arg_types[0];
            if (ot.kind == .instance or ot.kind == .dynamic or ot.kind == .unknown) {
                try @import("function_values.zig").recordAttrFlow(
                    self,
                    if (ot.kind == .instance and self.classes.contains(ot.class_name)) ot.class_name else null,
                    if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null,
                    c.args[2],
                    arg_types[2],
                );
            }
            // On a value of no fixed type: the field of that name of any class
            // of the program holds the value too; a name known only when it
            // runs, any field that so far held only None.
            if (ot.kind == .dynamic and arg_types[2].kind != .unknown and arg_types[2].kind != .void) {
                const lit: ?[]const u8 = if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null;
                var cit = self.classes.keyIterator();
                while (cit.next()) |cn| {
                    if (self.inactive_classes.contains(cn.*)) continue;
                    if (lit != null) {
                        try @import("stmt_assign.zig").storeIntoFields(self, cn.*, lit, arg_types[2]);
                    } else if (self.class_fields.get(cn.*)) |fm| {
                        var names = std.ArrayList([]const u8).empty;
                        var fit = fm.iterator();
                        while (fit.next()) |e| if (@import("empty_literals.zig").isUnresolvedNone(e.value_ptr.*)) try names.append(self.arena, e.key_ptr.*);
                        for (names.items) |fname| try @import("stmt_assign.zig").storeIntoFields(self, cn.*, fname, arg_types[2]);
                    }
                }
            }
            // On a dynamic value: its class's `__setattr__` (`__zy_setattr_try`).
            if (ot.kind == .dynamic and std.mem.eql(u8, name, "setattr")) try dynDunder(self, "__setattr__", 2, node.line, node.col);
            // On a nested def, lambda, or closure union: made with its dict.
            try self.markClosureFattr(ot);
            // Any function/lambda/closure/descriptor/callable object passed to `setattr` escapes dynamically.
            try @import("function_values.zig").markFnBoxedNode(self, c.args[2]);
            try self.exposeDynamicValueClass(arg_types[2], node.line, node.col);
            // On a class of the program: into the variable it declares under
            // that name, which holds the value too; else into its namespace
            // (`class_ns_names`; `class_setattr_vars`). A name known only
            // when it runs may be any of both (`class_setattr_any`; the call
            // in `class_setattrs`).
            if (ot.kind == .instance and ot.is_class_ref and self.classes.contains(ot.class_name)) {
                if (c.args[1].kind == .string_literal) {
                    try setattrClassName(self, ot.class_name, c.args[1].data.string_literal.value, arg_types[2]);
                    if (self.isDataDescrValue(c.args[2], arg_types[2], true) or classes.isProperty(self, ot.class_name, c.args[1].data.string_literal.value)) {
                        try self.noteDataDescrMutated(ot.class_name, c.args[1].data.string_literal.value);
                    }
                } else {
                    // (Where it stores is what the texts the name can be
                    // say: `classSetattrsByName`.)
                    const entry = mono.ClassSetattr{ .uid = node.uid, .class = ot.class_name, .vt = arg_types[2] };
                    for (self.class_setattrs.items) |*x| {
                        if (x.uid == node.uid and node.uid != 0 and std.mem.eql(u8, x.class, ot.class_name)) {
                            x.vt = arg_types[2];
                            break;
                        }
                    } else try self.class_setattrs.append(self.arena, entry);
                    if (self.isDataDescrValue(c.args[2], arg_types[2], true)) {
                        try self.noteDataDescrMutated(ot.class_name, null);
                    }
                    // Also eagerly note dynamic class mutation if str_sets hasn't
                    // narrowed it yet (resolved precisely in `classSetattrsByName`).
                    try self.noteEffectEscape();
                }
            }
            if (ot.kind == .instance and !ot.is_class_ref) {
                const lit: ?[]const u8 = if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null;
                // A store by its name into `self` (`object.__setattr__(self,
                // "x", v)` in a frozen class's `__init__` or in `__new__`):
                // the field `self.x = v` declares.
                if (lit) |l| if (c.args[0].kind == .identifier and std.mem.eql(u8, c.args[0].data.identifier.name, "self")) {
                    if (self.class_fields.get(ot.class_name)) |fm| if (fm.get(l) == null and arg_types[2].kind != .unknown) try fm.put(l, arg_types[2]);
                };
                try @import("stmt_assign.zig").storeIntoFields(self, ot.class_name, lit, arg_types[2]);
                // Track instance-level shadowing of methods (`setattr(a, name, fn)`).
                if (self.classes.contains(ot.class_name)) {
                    if (lit) |l| {
                        if (classes.classMethod(self, ot.class_name, l) != null and !classes.isProperty(self, ot.class_name, l)) try self.noteInstAttrMutated(ot.class_name, l);
                    } else if (std.mem.eql(u8, name, "setattr")) {
                        try self.noteInstAttrMutated(ot.class_name, null);
                    }
                }
                // A property of its class by that name (a descriptor's,
                // desugar `descriptors`): its setter takes it (not the
                // store into the object's own dict, `__zy_dictsetattr`).
                if (!std.mem.eql(u8, name, "__zy_dictsetattr")) try propAccessorsByName(self, ot, lit, true, node.line, node.col);
                // The object's own value for a class variable's name, too.
                const key = if (lit) |l| try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ot.class_name, l }) else ot.class_name;
                try self.own_class_vars.put(self.arena, key, {});
            } else if (ot.kind == .dynamic) {
                try self.own_class_vars.put(self.arena, "*", {});
                const lit: ?[]const u8 = if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null;
                // Only `setattr(dyn_target, ...)` can target a class; `object.__setattr__`
                // (`__zy_rawsetattr`) and `obj.__dict__[k] = v` (`__zy_dictsetattr`) only
                // write to instances and must never poison class mutation tracking.
                if (std.mem.eql(u8, name, "setattr")) {
                    const vt2 = arg_types[2];
                    const may_be_callable_or_descr = vt2.kind == .closure or vt2.kind == .closure_union or vt2.kind == .func or vt2.kind == .dynamic or self.isDataDescrValue(c.args[2], vt2, false);
                    if (lit != null or may_be_callable_or_descr) {
                        try self.noteClassAttrMutated(null, lit);
                        try self.noteInstAttrMutated(null, lit);
                    }
                    if (self.isDataDescrValue(c.args[2], vt2, false)) {
                        try self.noteDataDescrMutated(null, lit);
                    }
                }
            }
        }
        // `delattr(o, name)`: a property's deleter by that name, or dynamic
        // class/instance attribute deletion.
        if (std.mem.eql(u8, name, "delattr") and c.args.len == 2 and arg_types.len >= 1) {
            const ot = arg_types[0];
            const lit: ?[]const u8 = if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null;
            if (ot.kind == .instance and !ot.is_class_ref) {
                try propAccessorsByName(self, ot, lit, false, node.line, node.col);
                if (self.classes.contains(ot.class_name)) {
                    if (lit) |l| {
                        if (classes.classMethod(self, ot.class_name, l) != null and !classes.isProperty(self, ot.class_name, l)) try self.noteInstAttrMutated(ot.class_name, l);
                    } else try self.noteInstAttrMutated(ot.class_name, null);
                }
            } else if (ot.kind == .instance and ot.is_class_ref and self.classes.contains(ot.class_name)) {
                try self.noteClassAttrMutated(ot.class_name, lit);
                try self.noteDataDescrMutated(ot.class_name, lit);
            } else if (ot.kind == .dynamic) {
                try self.noteClassAttrMutated(null, lit);
                try self.noteInstAttrMutated(null, lit);
            }
        }
        // `getattr(o, name)`: a field of `o` comes out as a dynamic value
        // (any, with a name known only when it runs).
        if (std.mem.eql(u8, name, "getattr") and c.args.len >= 2 and arg_types.len >= 1) {
            const ot = arg_types[0];
            const cls: ?[]const u8 = if (ot.kind == .instance and !ot.is_class_ref) ot.class_name else null;
            // (Once settled, as a read of `x.name` on a dynamic value. An
            // object of no known class read by a name known only when it
            // runs, `operator.attrgetter`'s, widens nothing: that would be
            // every field of every class, untyping the whole program.)
            if (self.unknown_dynamic and (cls != null or ot.kind == .dynamic)) {
                const lit: ?[]const u8 = if (c.args[1].kind == .string_literal) c.args[1].data.string_literal.value else null;
                // (A name the program fixes, `for n in ("a", "b")`: the
                // texts it can be, `str_sets.zig`, as literals.)
                const known: ?[]const []const u8 = if (lit == null and node.uid != 0) (if (self.by_name_last) |bn| bn.getattrs.calls.get(node.uid) else null) else null;
                if (known) |set| {
                    for (set) |t| try @import("stmt_assign.zig").shareFieldIntoDynamic(self, cls, t);
                } else if (cls != null or lit != null) try @import("stmt_assign.zig").shareFieldIntoDynamic(self, cls, lit);
            }
        }
        // `type(x)` used as a value: x's class can be built from it.
        if (node.class_value and std.mem.eql(u8, name, "type") and arg_types.len == 1) try self.noteClassValue(arg_types[0]);
        // A class's (or None's) special attribute read when it runs
        // (`walkMemberExpr`).
        if (std.mem.eql(u8, name, "__zy_class_getattr")) {
            // (A property of the class: its object, made over its getter
            // and setter for any receiver.)
            if (arg_types.len == 2 and arg_types[0].kind == .instance and arg_types[0].is_class_ref and c.args[1].kind == .string_literal)
                try @import("expr_names_members.zig").specializePropertyObject(self, arg_types[0].class_name, c.args[1].data.string_literal.value, node.line, node.col);
            return self.store.mkDynamic();
        }
        // `type(name, bases, ns)`: a class made when it runs (codegen
        // `__zy_type_new`).
        if (std.mem.eql(u8, name, "type") and c.args.len == 3) return self.store.mkDynamic();
        // Dead-global closure liveness: `globals()` / 0-arg `vars()` can read
        // module globals of the calling module dynamically; `setattr` on
        // non-closures or native runtime calls taking callable/dynamic
        // arguments can escape closures.
        if (std.mem.eql(u8, name, "globals") or (std.mem.eql(u8, name, "vars") and c.args.len == 0)) {
            try self.noteGlobalsRead();
        }
        if ((std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_dictsetattr")) and arg_types.len >= 1) {
            if (arg_types[0].kind != .closure and arg_types[0].kind != .closure_union) try self.noteEffectEscape();
        }
        if (std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "open") or std.mem.eql(u8, name, "input") or
            std.mem.eql(u8, name, "exit") or std.mem.eql(u8, name, "quit") or std.mem.eql(u8, name, "breakpoint") or
            std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "exec"))
        {
            try self.noteEffectEscape();
        }
        if (stdlib.findSymbol(name) != null) {
            for (c.args, 0..) |a, i| {
                if (i >= arg_types.len) break;
                const at = arg_types[i];
                if (at.kind == .func or @import("function_values.zig").holdsFunction(self, a)) {
                    try @import("function_values.zig").markFnBoxedNode(self, a);
                }
                if (at.kind == .closure or at.kind == .closure_union or at.kind == .func or at.kind == .dynamic) {
                    try self.noteEffectEscape();
                }
            }
        }
        // A path-like object (`Path`) given to a function of the runtime
        // (`os.stat(p)`, `shutil.copy(a, b)`, `open(p)`): its `__fspath__()`,
        // as CPython's functions take it (`os.fspath`).
        if (stdlib.findSymbol(name) != null or std.mem.eql(u8, name, "open")) {
            var changed = false;
            for (c.args, 0..) |a, i| {
                if (i >= arg_types.len) break;
                const at = arg_types[i];
                // (Of a value of any type: its `__fspath__` when it runs.)
                if (at.kind == .dynamic) try dynDunder(self, "__fspath__", 0, node.line, node.col);
                if (at.kind != .instance or at.is_class_ref) continue;
                if (classes.classMethod(self, at.class_name, "__fspath__") == null) continue;
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = a.line, .col = a.col, .file = a.file, .data = .{ .member = .{ .target = a, .name = "__fspath__" } } };
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = a.line, .col = a.col, .file = a.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
                node.data.call.args[i] = call;
                changed = true;
            }
            if (changed) return walkExpr(self, node, scope);
        }
        // The built-ins that take integers (`bin(x)`, `range(n)`): an object
        // there is its `__index__()`, as CPython's take it.
        if (c.kwargs.len == 0) for ([_][]const u8{ "bin", "hex", "oct", "chr", "range" }) |ib| {
            if (!std.mem.eql(u8, name, ib)) continue;
            var changed = false;
            for (node.data.call.args, 0..) |*a, i| {
                if (i >= arg_types.len) break;
                const at = arg_types[i];
                if (at.kind != .instance or at.is_class_ref or classes.classMethod(self, at.class_name, "__index__") == null) continue;
                _ = try @import("expr_containers.zig").asIndex(self, a, at, scope);
                changed = true;
            }
            if (changed) return walkExpr(self, node, scope);
            // A built-in value that is no integer (`range("3")`, a float):
            // Python's TypeError when it runs.
            if (!self.funcs.contains(name)) for (arg_types) |at| switch (at.kind) {
                .string, .float, .list, .dict, .set, .tuple, .bytes, .bytearray, .none => {
                    const what = if (at.kind == .float and std.mem.eql(u8, name, "range"))
                        "'float' object cannot be interpreted as an integer"
                    else
                        try std.fmt.allocPrint(self.arena, "'{s}' object cannot be interpreted as an integer", .{@import("expr_operators.zig").pyTypeName(at)});
                    for (c.args) |a| _ = try walkExpr(self, a, scope);
                    return @import("expr_containers.zig").runtimeTypeError(self, node, scope, what);
                },
                else => {},
            };
        };
        // `dict(*args, **kwargs)`: what it holds is known when it runs.
        if (std.mem.eql(u8, name, "dict") and (c.star_args != null or c.star_kwargs != null) and c.args.len == 0 and c.kwargs.len == 0 and !self.funcs.contains("dict") and scope.lookup("dict") == null) {
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            const dt = try self.store.mkDict(try self.store.mkDynamic(), try self.store.mkDynamic());
            node.type_id = self.tid(dt);
            return dt;
        }
        if (try instances.builtinReturnType(self, name, bt_args)) |bt| {
            // `sum(parts, [])` of items of no fixed type: the start goes
            // into the sum decided when it runs.
            if (std.mem.eql(u8, name, "sum") and bt.kind == .dynamic and c.args.len >= 2) try instances.intoSlot(self, c.args[1], bt);
            // A coroutine function of the runtime not awaited here
            // (`c = asyncio.sleep(0)`): a coroutine object.
            if (!c.direct) if (stdlib.findSymbol(name)) |mem| if (mem.coro) return self.store.mkAioValue("__ZyCoro", bt);
            // For collection constructors that could not pin an element
            // type from the argument (e.g. `set()` / `list()` / `dict()`
            // with no/unknown args), fall back to the usage-inferred
            // type the type checker annotated on this call node.
            if (instances.collectionHasUnknown(self, bt)) {
                if (priorType(self, node)) |pt| {
                    if (!instances.collectionHasUnknown(self, pt)) return pt;
                }
            }
            return bt;
        }
        // A variable whose value has no type yet (`meta(...)` with `meta`
        // from a dict nothing filled so far): what it gives is not known
        // yet either; a later pass, or the settled one, types it.
        if (scope.lookup(name) != null or (if (self.module_scope) |ms| ms.lookup(name) != null else false)) return self.store.mkUnknown();
        // A name bound nowhere (`_getfullpathname` from a module that is not
        // there, read in a branch that never runs here): reading it is
        // Python's NameError when it runs (`walkIdentifierExpr` makes the
        // callee that call), and calling what it gives, a dynamic call.
        // (Python's builtins the generator writes itself are bound: `help`,
        // `breakpoint`, `globals`...)
        const cg_builtins = [_][]const u8{ "help", "breakpoint", "globals", "locals", "vars", "dir", "eval", "exec", "compile", "input", "open", "print", "id", "hash", "iter", "next", "aiter", "anext", "callable", "format", "repr", "ascii", "exit", "quit", "copyright", "credits", "license" };
        const is_cg_builtin = for (cg_builtins) |b| {
            if (std.mem.eql(u8, b, name)) break true;
        } else false;
        if (self.unknown_dynamic and !is_cg_builtin and !typechecker.isBuiltin(name) and @import("../../pybuiltins.zig").find(name) == null and
            stdlib.findSymbol(name) == null and !self.module_names.contains(name))
        {
            _ = try walkExpr(self, node.data.call.callee, scope);
            if (node.data.call.callee.kind == .call) return self.store.mkDynamic();
        }
        // unknown builtin -> void
        return self.store.mkVoid();
    }
    return self.store.mkUnknown();
}


/// Los tipos de los argumentos de una llamada a un método en el orden de sus
/// parámetros (sin `self`): los posicionales, los que llegan por nombre y, en
/// los huecos, el tipo del valor por omisión. Sin esto `ax.plot(x, y,
/// color=c)` se especializaba sin mirar `color` y reutilizaba la versión en la
/// que era `None`.
/// The argument types of `super(...).m(args)`: the ones the call leaves to
/// keywords or defaults filled in (`__init__(self)` over `*, convert=True`).
fn methodArgTypesSuper(self: *Monomorphizer, m: *Node, c: ast.Call, arg_types_in: []*Type, scope: *Scope) MonoError![]*Type {
    var arg_types = arg_types_in;
    const sps = m.data.function_def.params;
    var plain = true;
    for (sps) |p| if (p.is_vararg or p.is_kwarg) {
        plain = false;
    };
    // `*args` / `**kwargs` on either side: bound as in any method call.
    if (!plain or c.star_args != null or c.star_kwargs != null) return methodArgTypes(self, m, c, arg_types_in, scope);
    // (A staticmethod has no receiver parameter.)
    const recv: usize = if (classes.isStaticDef(m.data.function_def)) 0 else 1;
    if (plain and sps.len > arg_types.len + recv) {
        const ext = try self.arena.alloc(*Type, sps.len - recv);
        for (ext, 0..) |*t, i| {
            if (i < arg_types.len) {
                t.* = arg_types[i];
                continue;
            }
            const p = sps[i + recv];
            var kwv: ?*Node = null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                kwv = kw.value;
            };
            t.* = if (kwv) |v| try walkExpr(self, v, scope) else if (p.default) |d| try walkExpr(self, d, scope) else try self.store.mkUnknown();
        }
        arg_types = ext;
    }
    return arg_types;
}

/// The type of the parameter `p`'s entry of the call's `**d` (a dict that
/// may hold its name), or null.
fn starKwType(self: *Monomorphizer, c: ast.Call, p: ast.Param, scope: *Scope) MonoError!?*Type {
    const sk = c.star_kwargs orelse return null;
    if (p.pos_only or p.is_vararg or p.is_kwarg or !kwMayHold(self, sk, p.name)) return null;
    const t = try walkExpr(self, sk, scope);
    if (t.kind == .dynamic) return t;
    if (t.kind != .dict or t.elem == null or t.elem.?.kind == .unknown) return null;
    return t.elem.?;
}

/// A parameter's type from one source or the call's `**d` (`skt`).
fn orStarKw(self: *Monomorphizer, t: *Type, skt: ?*Type) MonoError!*Type {
    const k = skt orelse return t;
    if (t.eql(k)) return t;
    return instances.unifyElem(self, t, k);
}

/// Whether the class or one of its bases has the class variable `name`.
fn classVarInMro(self: *Monomorphizer, class_name: []const u8, name: []const u8) bool {
    for (classes.mro(self, class_name)) |cn| {
        if (self.class_vars.get(cn)) |cv| if (cv.contains(name)) return true;
    }
    return false;
}

pub fn methodArgTypes(self: *Monomorphizer, m: *Node, c: ast.Call, positional: []*Type, scope: *Scope) MonoError![]*Type {
    const fd = m.data.function_def;
    const base: usize = if (fd.params.len > 0 and !classes.hasDecorator(fd.decorators, "staticmethod")) 1 else 0;
    // Con `*args`/`**kwargs`: los extra en una lista y los por nombre en un
    // dict, como en una función.
    if (hasVariadicParams(fd.params[base..])) return buildVariadicArgTypes(self, c, fd.params[base..], scope);
    // `o.m(*rv, obj=x)`: what `*rv` fills, by position (a tuple) or its
    // items' type (a list, a dynamic value); a keyword names its own.
    if (c.star_args) |sa| {
        const params = fd.params[base..];
        const sa_ty = try walkExpr(self, sa, scope);
        var out = std.ArrayListUnmanaged(*Type).empty;
        try out.appendSlice(self.arena, positional);
        var k: usize = 0;
        var i: usize = positional.len;
        while (i < params.len) : (i += 1) {
            var kwt: ?*Type = null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, params[i].name)) {
                kwt = try walkExpr(self, kw.value, scope);
            };
            if (kwt) |t| {
                try out.append(self.arena, t);
                continue;
            }
            // (Or from the call's `**d`, when it may hold the name.)
            const skt = try starKwType(self, c, params[i], scope);
            if (sa_ty.kind == .tuple) {
                if (k < sa_ty.tuple_elems.len) {
                    try out.append(self.arena, try orStarKw(self, sa_ty.tuple_elems[k], skt));
                    k += 1;
                    continue;
                }
                if (params[i].default) |d| {
                    try out.append(self.arena, try orStarKw(self, try walkExpr(self, d, scope), skt));
                    continue;
                }
                if (skt) |t| {
                    try out.append(self.arena, t);
                    continue;
                }
                break;
            }
            const e: ?*Type = if (sa_ty.kind == .list) sa_ty.elem else if (sa_ty.kind == .dynamic) sa_ty else iterElemMono(self, sa_ty);
            var t = try orStarKw(self, if (e) |et| (if (et.kind == .unknown) try self.store.mkDynamic() else et) else try self.store.mkDynamic(), skt);
            // (The list may be shorter: its default then.)
            if (params[i].default) |d| t = try instances.unifyElem(self, t, try walkExpr(self, d, scope));
            try out.append(self.arena, t);
        }
        return out.items;
    }
    const params = fd.params[base..];
    // `o.m(**d)`: each parameter no argument gives, from `d` when it may
    // hold its name, or its default.
    if (c.star_kwargs != null) {
        var out = std.ArrayListUnmanaged(*Type).empty;
        try out.appendSlice(self.arena, positional);
        var i: usize = positional.len;
        while (i < params.len) : (i += 1) {
            if (params[i].is_vararg or params[i].is_kwarg) break;
            var t: ?*Type = null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, params[i].name)) {
                t = try walkExpr(self, kw.value, scope);
            };
            if (t == null) {
                const skt = try starKwType(self, c, params[i], scope);
                const dt: ?*Type = if (params[i].default) |d| try walkExpr(self, d, scope) else null;
                t = if (dt) |x| try orStarKw(self, x, skt) else skt;
            }
            try out.append(self.arena, t orelse try self.store.mkUnknown());
        }
        return out.items;
    }
    // Todos los parámetros: los que la llamada no da, con el tipo de su valor
    // por omisión (es parte de la especialización: `m.get()` y
    // `m.get("-")` son dos).
    var last: usize = positional.len;
    for (params, 0..) |p, i| if (i >= positional.len and p.default != null) {
        last = @max(last, i + 1);
    };
    for (c.kwargs) |kw| {
        for (params, 0..) |p, i| if (std.mem.eql(u8, p.name, kw.name)) {
            last = @max(last, i + 1);
        };
    }
    if (last <= positional.len) return positional;
    const out = try self.arena.alloc(*Type, last);
    for (0..last) |i| {
        if (i < positional.len) {
            out[i] = positional[i];
            continue;
        }
        var t: ?*Type = null;
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, params[i].name)) {
            t = try walkExpr(self, kw.value, scope);
        };
        if (t == null) {
            if (params[i].default) |d| t = try walkExpr(self, d, scope);
        }
        out[i] = t orelse try self.store.mkUnknown();
    }
    return out;
}


/// The return type of the specialization of `class.method` for these
/// argument types (a method can have several: `v[1]` and `v[1:3]`), or of the
/// first one when none matches exactly.
/// The return type of `method` over a class and its subclasses: the one they
/// share, dynamic if they differ, ignoring overrides that return nothing
/// (an abstract `...` body) when others return a value.
/// `setattr(C, l, v)` on a class of the program, with the name `l`: into the
/// variable it declares under that name, which holds `v` too; else into its
/// namespace when the program runs (`class_ns_names`).
fn setattrClassName(self: *Monomorphizer, class: []const u8, l: []const u8, vt: *Type) MonoError!void {
    const own = if (self.class_vars.get(class)) |cvm| cvm.contains(l) else false;
    if (own) {
        try self.class_setattr_vars.put(self.arena, class, {});
        try @import("stmt_assign.zig").storeIntoClassVars(self, class, l, vt);
        if (vt.kind == .closure or vt.kind == .closure_union or vt.kind == .func or vt.kind == .dynamic) {
            try self.noteClassAttrMutated(class, l);
        }
    } else {
        try self.noteClassAttrMutated(class, l);
    }
}

/// Where each `setattr(C, name, v)` with a computed name stores, once the
/// code that runs is known (`str_sets.byName`): each text the call's name
/// can be, as a literal one (`setattrClassName`); a name known only when it
/// runs, any of the class's (`class_setattr_any`: its namespace, or by its
/// name into the variable, codegen `__zy_classset`).
pub fn classSetattrsByName(self: *Monomorphizer, bn: *const @import("../str_sets.zig").ByName) MonoError!void {
    self.class_setattr_any.clearRetainingCapacity();
    for (self.class_setattrs.items) |e| {
        if (if (e.uid != 0) bn.setattrs.calls.get(e.uid) else null) |names| {
            for (names) |l| try setattrClassName(self, e.class, l, e.vt);
        } else {
            try self.class_setattr_any.put(self.arena, e.class, {});
            try self.class_setattr_vars.put(self.arena, e.class, {});
            try self.noteClassAttrMutated(e.class, null);
        }
    }
}

/// What a call of the method `mname` gives on a receiver of type `recv_ty`
/// (a method call, an operator's dunder, `obj[k]`), whose specialization is
/// `target`: for a value of a class or of any of its subclasses, what any
/// override gives (the `None` of an abstract `...` body aside); else what
/// that specialization gives.
pub fn methodCallRet(self: *Monomorphizer, recv_ty: *Type, mname: []const u8, target: []const u8) MonoError!?*Type {
    if (recv_ty.kind == .instance and recv_ty.is_polymorphic) if (try polyMethodRet(self, recv_ty.class_name, mname)) |pr| return pr;
    return methodRetNamed(self, target);
}

pub fn polyMethodRet(self: *Monomorphizer, base: []const u8, method: []const u8) MonoError!?*Type {
    var found: ?*Type = null;
    var mixed = false;
    // (One that gives nothing, an abstract base's `...`, gives None: with
    // the others' values, a dynamic value, as codegen's dispatcher.)
    var none = false;
    for (self.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.method_name, method)) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        if (!self.isSubclassOf(mi.class_name, base)) continue;
        const r = mi.ret;
        if (r.kind == .void or r.kind == .none) {
            none = true;
            continue;
        }
        if (r.kind == .unknown) continue;
        if (found) |f| {
            if (!f.eql(r)) mixed = true;
        } else found = r;
    }
    if (mixed or (found != null and none)) return try self.store.mkDynamic();
    return found;
}

/// Before a call of `def` is specialized: an argument whose parameter the
/// body gives as a dynamic value (`dyn_params`, from the previous pass) is
/// one of items of any type (`dynifyNode`), and `arg_types` sees its new type.
fn escapedArgs(self: *Monomorphizer, def: *const Node, skip: usize, c: ast.Call, arg_types: []*Type) MonoError!void {
    if (self.dyn_params.count() == 0) return;
    const V = struct {
        fn takesAny(_: @This(), m: *Monomorphizer, d: *const Node, pi: usize) MonoError!bool {
            return m.dyn_params.contains(try m.dynParamKey(d, d.data.function_def.params[pi].name));
        }
    };
    try eachArgParam(self, def, skip, c, V{}, arg_types);
}

/// The arguments of the call `c` go into the parameters of the
/// specialization it runs (`params`, those of `def` from `skip` on): each as
/// `instances.intoSlot` takes it, as the generator converts it.
fn argsIntoParams(self: *Monomorphizer, c: ast.Call, def: *const Node, skip: usize, params: []const @import("../mod.zig").ParamBinding) MonoError!void {
    if (def.kind != .function_def) return;
    const fps = def.data.function_def.params;
    for (c.args, 0..) |a, i| {
        const pi = skip + i;
        if (pi >= fps.len or pi >= params.len or fps[pi].is_kwarg) break;
        // (`*args`: each of the rest is an item of it.)
        if (fps[pi].is_vararg) {
            const vt = params[pi].ty;
            const item = if ((vt.kind == .list or vt.kind == .tuple) and vt.elem != null) vt.elem.? else if (vt.kind == .dynamic) vt else break;
            for (c.args[i..]) |rest| try instances.intoSlot(self, rest, item);
            break;
        }
        try instances.intoSlot(self, a, params[pi].ty);
    }
    for (c.kwargs) |kw| for (fps, 0..) |p, pi| {
        if (pi < skip or pi >= params.len or p.is_vararg or p.is_kwarg or !std.mem.eql(u8, p.name, kw.name)) continue;
        try instances.intoSlot(self, kw.value, params[pi].ty);
        break;
    };
}

/// For each argument of a call of `def` that goes into a parameter for which
/// `v.takesAny`: `dynifyNode` (and in `arg_types`, its new type).
fn eachArgParam(self: *Monomorphizer, def: *const Node, skip: usize, c: ast.Call, v: anytype, arg_types: ?[]*Type) MonoError!void {
    if (def.kind != .function_def) return;
    const fps = def.data.function_def.params;
    var vararg: ?usize = null;
    var kwarg: ?usize = null;
    for (fps, 0..) |p, i| {
        if (p.is_vararg and vararg == null) vararg = i;
        if (p.is_kwarg) kwarg = i;
    }
    for (c.args, 0..) |a, i| {
        const pi = if (skip + i < fps.len and !fps[skip + i].is_vararg and !fps[skip + i].is_kwarg) skip + i else vararg orelse continue;
        if (try v.takesAny(self, def, pi)) try dynifyArg(self, a, arg_types);
    }
    for (c.kwargs) |kw| {
        var pi: ?usize = kwarg;
        for (fps, 0..) |p, i| if (!p.is_vararg and !p.is_kwarg and std.mem.eql(u8, p.name, kw.name)) {
            pi = i;
            break;
        };
        const j = pi orelse continue;
        if (try v.takesAny(self, def, j)) try dynifyArg(self, kw.value, arg_types);
    }
}
fn dynifyArg(self: *Monomorphizer, a: *Node, arg_types: ?[]*Type) MonoError!void {
    const before: ?*Type = if (a.type_id != 0) self.store.types.items[a.type_id - 1] else null;
    try @import("type_rules.zig").dynifyNode(self, a);
    const ats = arg_types orelse return;
    const old = before orelse return;
    if (a.type_id == 0) return;
    const now = self.store.types.items[a.type_id - 1];
    if (now != old) for (ats) |*t| if (t.* == old) {
        t.* = now;
    };
}

/// `f(...)` with `f` a value that is not callable, of one type or another
/// (an int or None): Python's TypeError, named by the type of what it holds
/// when it runs (`"'" + type(f).__name__ + "' object is not callable"`).
fn notCallableOfValue(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    // (As `runtimeError`: once the types settled.)
    if (!self.unknown_dynamic) return self.store.mkDynamic();
    const at = node;
    const mk = struct {
        fn n(m: *Monomorphizer, a: *Node, kind: ast.NodeKind, data: Node.Data) MonoError!*Node {
            const x = try m.arena.create(Node);
            x.* = .{ .kind = kind, .line = a.line, .col = a.col, .file = a.file, .data = data };
            return x;
        }
    };
    const targs = try self.arena.alloc(*Node, 1);
    targs[0] = node.data.call.callee;
    const tcall = try mk.n(self, at, .call, .{ .call = .{ .callee = try mk.n(self, at, .identifier, .{ .identifier = .{ .name = "type" } }), .args = targs } });
    const tname = try mk.n(self, at, .member, .{ .member = .{ .target = tcall, .name = "__name__" } });
    const left = try mk.n(self, at, .binary_op, .{ .binary_op = .{ .op = .add, .left = try mk.n(self, at, .string_literal, .{ .string_literal = .{ .value = "'" } }), .right = tname } });
    const msg = try mk.n(self, at, .binary_op, .{ .binary_op = .{ .op = .add, .left = left, .right = try mk.n(self, at, .string_literal, .{ .string_literal = .{ .value = "' object is not callable" } }) } });
    const args = try self.arena.alloc(*Node, 1);
    args[0] = msg;
    node.data = .{ .call = .{ .callee = try mk.n(self, at, .identifier, .{ .identifier = .{ .name = "__zy_sys___zy_type_error" } }), .args = args } };
    return walkExpr(self, node, scope);
}

/// The return type of the method specialization named `mangled` (see
/// `Node.target`).
/// A call of a value of type `ct` (taken from a collection, returned by a
/// call, held in a field): a function value, a bound method, a closure,
/// something of any type (called when it runs), or an object with
/// `__call__`. Null for anything else.
fn callValue(self: *Monomorphizer, node: *Node, ct: *Type, arg_types: []*Type, scope: *Scope) MonoError!?*Type {
    const c = node.data.call;
    // A callable that may be None (`self.handler = None`, set later): what
    // it holds is called; None is Python's TypeError when it runs.
    if (optPayload(ct)) |pl| {
        if (pl.kind == .func or pl.kind == .bound or pl.kind == .closure or pl.kind == .closure_union or (pl.kind == .instance and !pl.is_class_ref)) {
            _ = try unwrapOptNode(self, &node.data.call.callee, ct, "'NoneType' object is not callable", false);
            return callValue(self, node, pl, arg_types, scope);
        }
        switch (pl.kind) {
            .string, .int, .float, .bool, .list, .tuple, .dict, .set, .bytes, .bytearray, .range => {
                for (c.args) |a| _ = try walkExpr(self, a, scope);
                for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
                if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
                if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
                return try notCallableOfValue(self, node, scope);
            },
            else => {},
        }
    }
    if (ct.kind == .optional and (ct.elem == null or ct.elem.?.kind == .void)) {
        for (c.args) |a| _ = try walkExpr(self, a, scope);
        for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
        if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
        if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
        return try @import("expr_containers.zig").runtimeTypeError(self, node, scope, "'NoneType' object is not callable");
    }
    if (ct.kind == .func) return try callFuncValue(self, node, arg_types[0..@min(arg_types.len, c.args.len)], scope, node.line, node.col);
    if (ct.kind == .bound) return try callBound(self, node, ct, scope);
    if (ct.kind == .closure_union) {
        return try resolveClosureUnionCall(self, ct, c, arg_types, scope, node.line, node.col);
    }
    if (ct.kind == .closure) {
        const r = try resolveClosureCall(self, ct, try closureArgTypes(self, ct, c, arg_types, scope), scope, node.line, node.col, node);
        // With `*args` or `**kw` it is bound when it runs (codegen
        // `__zy_dyn_call_star_try`): what it gives, a value of any type.
        if (c.star_args != null or c.star_kwargs != null) {
            if (r.kind == .unknown) return r;
            try instances.noteBoxed(self, ct);
            // (Its specialization for arguments of any type, the one the
            // dynamic call binds: `*a` a tuple, `**k` a dict of them.)
            if (ct.lambda_node) |lnp| {
                const ln: *Node = @ptrCast(@alignCast(lnp));
                const ps: []const ast.Param = if (ln.kind == .function_def) ln.data.function_def.params else if (ln.kind == .lambda_expr) ln.data.lambda_expr.params else &.{};
                // (As a call's arguments: one of any type for each
                // parameter, `*a` gathering one.)
                const dyn = try self.store.mkDynamic();
                var dargs = std.ArrayList(*Type).empty;
                for (ps) |p| if (!p.is_kwarg) try dargs.append(self.arena, dyn);
                _ = try resolveClosureCall(self, ct, dargs.items, scope, node.line, node.col, null);
            }
            return self.store.mkDynamic();
        }
        return r;
    }
    if (ct.kind == .dynamic) {
        for (c.args) |a| _ = try walkExpr(self, a, scope);
        for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
        // (`type(x)(*[f(v) for v in x])`: what is unpacked is typed too.)
        if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
        if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
        try dynDunderShape(self, "__call__", callShape(c), node.line, node.col);
        return try self.store.mkDynamic();
    }
    if (ct.kind == .instance and !ct.is_class_ref) {
        if (classes.classMethod(self, ct.class_name, "__call__")) |m| {
            // (Its arguments bound to its parameters as any method's: `*args`
            // and `**kw` collected.)
            const margs = try methodArgTypes(self, m, c, arg_types[0..@min(arg_types.len, c.args.len)], scope);
            const saved_mc = self.pending_method_call;
            self.pending_method_call = c;
            defer self.pending_method_call = saved_mc;
            node.target = try classes.specializeMethodNamed(self, ct.class_name, m, ct, margs, node.line, node.col);
            if (self.isClassAttrMutated(ct.class_name, "__call__")) return try self.store.mkDynamic();
            return methodRetNamed(self, node.target.?) orelse try self.store.mkUnknown();
        }
        if (self.classes.contains(ct.class_name) and self.isClassAttrMutated(ct.class_name, "__call__")) {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            return try self.store.mkDynamic();
        }
        if (!ct.is_polymorphic and self.classes.contains(ct.class_name)) {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            return try notCallableExprError(self, node, ct, scope);
        }
    }
    switch (ct.kind) {
        .string, .int, .float, .bool, .list, .tuple, .dict, .set, .bytes, .bytearray, .none, .range => {
            for (c.args) |a| _ = try walkExpr(self, a, scope);
            for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
            if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
            if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
            return try notCallableExprError(self, node, ct, scope);
        },
        else => {},
    }
    return null;
}

/// Rewrite a call to a provably non-callable value (`None()`, `(123)()`,
/// `Plain()()`, `get_int()()`) into Python's catchable TypeError, preserving
/// callee evaluation side effects when the callee is a non-literal expression.
fn notCallableExprError(self: *Monomorphizer, node: *Node, ct: *Type, scope: *Scope) MonoError!*Type {
    if (!self.unknown_dynamic) return self.store.mkDynamic();
    const msg = try std.fmt.allocPrint(self.arena, "'{s}' object is not callable", .{@import("expr_operators.zig").pyTypeName(ct)});
    const callee_expr = node.data.call.callee;
    const pure_lit = switch (callee_expr.kind) {
        .none_literal, .int_literal, .float_literal, .bool_literal, .string_literal, .identifier => true,
        else => ct.kind == .none and callee_expr.kind != .call,
    };
    if (pure_lit) {
        return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
    }
    const orig = try self.arena.create(Node);
    orig.* = callee_expr.*;
    const raiser = try self.arena.create(Node);
    raiser.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_type_error_after" } } };
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = msg } } };
    const args = try self.arena.alloc(*Node, 2);
    args[0] = orig;
    args[1] = lit;
    node.kind = .call;
    node.data = .{ .call = .{ .callee = raiser, .args = args } };
    return walkExpr(self, node, scope);
}

pub fn methodRetNamed(self: *Monomorphizer, mangled: []const u8) ?*Type {
    if (self.method_hint_keys.get(mangled)) |k| self.noteDep('r', k) catch {};
    // (A method that returns nothing gives None where its value is used.)
    if (self.methodNamed(mangled)) |mi| return if (mi.ret.kind == .void) (self.store.mkNone() catch mi.ret) else mi.ret;
    // Still being specialized (a recursive call): what the previous pass of
    // the fixed point found for it.
    const key = self.method_hint_keys.get(mangled) orelse return null;
    return self.ret_hints.get(key);
}

pub fn methodRetFor(self: *Monomorphizer, class_name: []const u8, method: []const u8, args: []const *Type) ?*Type {
    var first: ?*Type = null;
    for (self.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, method)) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        if (first == null) first = mi.ret;
        const base: usize = if (mi.is_static) 0 else 1;
        if (mi.params.len != base + args.len) continue;
        var ok = true;
        for (args, 0..) |a, i| if (!a.eql(mi.params[base + i].ty)) {
            ok = false;
            break;
        };
        if (ok) {
            if (self.method_hint_keys.get(mi.mangled_name)) |k| self.noteDep('r', k) catch {};
            return mi.ret;
        }
    }
    return first;
}


/// Look up the resolved return type of a previously specialized method by its
/// mangled name `{class}_{method}`, or null if not found.
pub fn methodRet(self: *Monomorphizer, class_name: []const u8, method: []const u8) ?*Type {
    const mangled = std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, method }) catch return null;
    if (self.method_hint_keys.get(mangled)) |k| self.noteDep('r', k) catch {};
    if (self.methodNamed(mangled)) |mi| return mi.ret;
    return null;
}


/// Resolve the return type of a builtin string method (Fase 0), or null if
/// `mname` is not one. Mirrors the typechecker's table so codegen sees the
/// concrete result type (str / bool / int / list[str]).
pub fn stringMethodReturn(self: *Monomorphizer, mname: []const u8) MonoError!?*Type {
    const str_methods = [_][]const u8{
        "upper",  "lower",      "title",  "capitalize", "swapcase",
        "strip",  "lstrip",     "rstrip", "replace",    "zfill",
        "ljust",  "rjust",      "center", "join",
        "format", "format_map", "casefold", "expandtabs",
        "removeprefix", "removesuffix", "translate",
    };
    if (std.mem.eql(u8, mname, "encode")) return try self.store.mkBytes();
    if (std.mem.eql(u8, mname, "maketrans")) return try self.store.mkDict(try self.store.mkInt(64, true), try self.store.mkDynamic());
    for (str_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkString();
    }
    const bool_methods = [_][]const u8{
        "isdigit",   "isalpha",   "isalnum",    "isspace",
        "islower",   "isupper",   "startswith", "endswith",
        "isdecimal", "isnumeric", "isascii",    "istitle",
        "isprintable", "isidentifier",
    };
    for (bool_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkBool();
    }
    const int_methods = [_][]const u8{ "find", "rfind", "index", "rindex", "count" };
    for (int_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkInt(64, true);
    }
    // `partition`/`rpartition` devuelven tres trozos: antes, separador y
    // después. Es una tupla, no una lista: su tamaño es siempre tres.
    if (std.mem.eql(u8, mname, "partition") or std.mem.eql(u8, mname, "rpartition")) {
        const st = try self.store.mkString();
        const trio = try self.store.arena.alloc(*Type, 3);
        trio[0] = st;
        trio[1] = st;
        trio[2] = st;
        return try self.store.mkTuple(trio);
    }
    const list_methods = [_][]const u8{ "split", "rsplit", "splitlines" };
    for (list_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkList(try self.store.mkString());
    }
    return null;
}


/// The argument types of a call to a closure in the order of its
/// parameters: the positional ones, then each later parameter from its
/// keyword argument (`write(s, lineEnd=b"")`) or its default.
fn closureArgTypes(self: *Monomorphizer, clos: *Type, c: ast.Call, arg_types: []*Type, scope: *Scope) MonoError![]*Type {
    const npos = @min(arg_types.len, c.args.len);
    // `f(*xs, **d)` (not a tuple of known length): bound when it runs, by
    // its `__zy_dyncall`, with dynamic values (codegen
    // `emitClosureStarCall`): that specialization, every parameter dynamic.
    if (c.star_args != null or c.star_kwargs != null) {
        const sa_t: ?*Type = if (c.star_args) |sa| try walkExpr(self, sa, scope) else null;
        if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
        for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
        const tuple_star = c.star_kwargs == null and sa_t != null and sa_t.?.kind == .tuple;
        if (!tuple_star) if (clos.lambda_node) |lnp| {
            const ln: *Node = @ptrCast(@alignCast(lnp));
            const ps: []ast.Param = switch (ln.kind) {
                .lambda_expr => ln.data.lambda_expr.params,
                .function_def => ln.data.function_def.params,
                else => &.{},
            };
            if (!hasVariadicParams(ps)) {
                const out = try self.arena.alloc(*Type, ps.len);
                for (out) |*t| t.* = try self.store.mkDynamic();
                return out;
            }
        };
    }
    if (c.kwargs.len == 0 or clos.lambda_node == null) return arg_types[0..npos];
    const ln: *Node = @ptrCast(@alignCast(clos.lambda_node.?));
    const ps: []ast.Param = switch (ln.kind) {
        .lambda_expr => ln.data.lambda_expr.params,
        .function_def => ln.data.function_def.params,
        else => return arg_types[0..npos],
    };
    var out = std.ArrayList(*Type).empty;
    try out.appendSlice(self.arena, arg_types[0..npos]);
    var i = npos;
    while (i < ps.len) : (i += 1) {
        const p = ps[i];
        if (p.is_vararg or p.is_kwarg) break;
        var t: ?*Type = null;
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
            t = try walkExpr(self, kw.value, scope);
        };
        if (t == null) if (p.default) |d| {
            t = if (d.type_id != 0) self.store.types.items[d.type_id - 1] else try walkExpr(self, d, scope);
        };
        try out.append(self.arena, t orelse try self.store.mkUnknown());
    }
    return out.items;
}

/// A closure no call typed (it escapes into a dynamic value: a list of
/// callbacks, a dict of handlers): once types settle, it is called with
/// dynamic arguments, so it gets that specialization.
pub fn settleClosure(self: *Monomorphizer, clos: *Type, scope: *Scope) MonoError!void {
    const node: *Node = @ptrCast(@alignCast(clos.lambda_node.?));
    const cparams: []ast.Param = switch (node.kind) {
        .lambda_expr => node.data.lambda_expr.params,
        .function_def => node.data.function_def.params,
        else => return,
    };
    var args = std.ArrayListUnmanaged(*Type).empty;
    for (cparams) |p| {
        // `*args`: one more argument of any type, so what it collects is
        // of any type too (not the default of an empty list).
        if (p.is_vararg) {
            try args.append(self.arena, try self.store.mkDynamic());
            break;
        }
        if (p.is_kwarg or p.default != null) break;
        try args.append(self.arena, try self.store.mkDynamic());
    }
    _ = try resolveClosureCall(self, clos, args.items, scope, node.line, node.col, null);
}

fn closureUnionHasVariadic(ut: *const Type) bool {
    for (ut.union_members) |m| {
        const ln = m.lambda_node orelse continue;
        const node: *Node = @ptrCast(@alignCast(ln));
        const ps: []const ast.Param = switch (node.kind) {
            .lambda_expr => node.data.lambda_expr.params,
            .function_def => node.data.function_def.params,
            else => continue,
        };
        for (ps) |p| if (p.is_vararg or p.is_kwarg or p.kw_only) return true;
    }
    return false;
}

pub fn resolveClosureUnionArgs(self: *Monomorphizer, ut: *Type, arg_types: []*Type, scope: *Scope, line: usize, col: usize) MonoError!*Type {
    var ret: ?*Type = null;
    for (ut.union_members) |m| {
        const ln = m.lambda_node orelse continue;
        const node: *Node = @ptrCast(@alignCast(ln));
        const ps: []const ast.Param = switch (node.kind) {
            .lambda_expr => node.data.lambda_expr.params,
            .function_def => node.data.function_def.params,
            else => continue,
        };
        if (hasVariadicParams(ps)) {
            const r = try resolveClosureCall(self, m, arg_types, scope, line, col, null);
            if (r.kind != .unknown) {
                ret = if (ret) |prev| try instances.unifyElem(self, prev, r) else r;
            }
            continue;
        }
        var min_req: usize = 0;
        for (ps, 0..) |p, i| if (p.default == null) {
            min_req = i + 1;
        };
        if (arg_types.len < min_req or arg_types.len > ps.len) continue;
        var full_args = arg_types;
        if (arg_types.len < ps.len) {
            const buf = try self.arena.alloc(*Type, ps.len);
            @memcpy(buf[0..arg_types.len], arg_types);
            var i = arg_types.len;
            while (i < ps.len) : (i += 1) {
                if (ps[i].default) |d| {
                    buf[i] = if (d.type_id != 0) self.store.types.items[d.type_id - 1] else try walkExpr(self, d, scope);
                } else buf[i] = try self.store.mkUnknown();
            }
            full_args = buf;
        }
        const r = try resolveClosureCall(self, m, full_args, scope, line, col, null);
        if (r.kind != .unknown) {
            ret = if (ret) |prev| try instances.unifyElem(self, prev, r) else r;
        }
    }
    return ret orelse try self.store.mkUnknown();
}

pub fn resolveClosureUnionCall(self: *Monomorphizer, ut: *Type, c: ast.Call, arg_types: []*Type, scope: *Scope, line: usize, col: usize) MonoError!*Type {
    if (c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null or closureUnionHasVariadic(ut)) {
        for (c.args) |a| _ = try walkExpr(self, a, scope);
        for (c.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
        if (c.star_args) |sa| _ = try walkExpr(self, sa, scope);
        if (c.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
        for (ut.union_members) |m| {
            try instances.noteBoxed(self, m);
            try settleClosure(self, m, scope);
        }
        return self.store.mkDynamic();
    }
    return try resolveClosureUnionArgs(self, ut, arg_types[0..@min(arg_types.len, c.args.len)], scope, line, col);
}

pub fn resolveClosureCall(self: *Monomorphizer, clos: *Type, arg_types: []*Type, scope: *Scope, line: usize, col: usize, call: ?*const Node) MonoError!*Type {
    _ = line;
    _ = col;
    const node: *Node = @ptrCast(@alignCast(clos.lambda_node.?));

    // A closure wraps either a `lambda` (single-expression body) or a nested
    // `def` (multi-statement body). Resolve the parameter list and infer the
    // return type accordingly. In both cases the body sees its parameters plus
    // the enclosing scope (for captured free variables).
    const cparams: []ast.Param = switch (node.kind) {
        .lambda_expr => node.data.lambda_expr.params,
        .function_def => node.data.function_def.params,
        else => return self.store.mkUnknown(),
    };

    // Prefer the closure's lexical definition scope (for captured free
    // variables) over the call-site scope. Lambdas without a recorded def
    // scope fall back to the call-site scope.
    var parent_scope: ?*Scope = if (clos.def_scope) |ds|
        @ptrCast(@alignCast(ds))
    else
        scope;
    // Una lambda llamada en la función que la definió: lo que se ve al
    // llamarla (con los tipos ya afinados) y, si no está ahí, lo que veía
    // al definirse. Llamada en otra (pasada como `key=`): solo lo suyo, que
    // los nombres de quien la llama no son los que captura.
    const def_in: ?[]const u8 = if (clos.def_scope) |ds| @as(*Scope, @ptrCast(@alignCast(ds))).def_in else null;
    if (clos.def_scope != null and node.kind == .lambda_expr and (def_in == null or std.mem.eql(u8, def_in.?, self.cur_mangled))) {
        const merged = try self.arena.create(Scope);
        merged.* = .{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = parent_scope };
        var s: ?*Scope = scope;
        while (s) |sc| {
            if ((self.module_scope != null and sc == self.module_scope.?) or sc.is_mod_snap) merged.is_mod_snap = true;
            var vit = sc.vars.iterator();
            while (vit.next()) |e| {
                if (!merged.vars.contains(e.key_ptr.*)) try merged.vars.put(e.key_ptr.*, e.value_ptr.*);
            }
            s = sc.parent;
        }
        parent_scope = merged;
    }
    var def_snap: ?*Scope = null;
    var def_snap_parent: ?*Scope = null;
    if (clos.def_scope != null and node.kind == .function_def) {
        // A nested `def`: what it saw when defined and, for a name its
        // function binds only later (`best = lru_cache(None)(best)`, a
        // sibling `def` below), what that name holds when it is called.
        const later = try self.arena.create(Scope);
        later.* = .{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
        var s: ?*Scope = scope;
        while (s) |sc| {
            if ((self.module_scope != null and sc == self.module_scope.?) or sc.is_mod_snap) later.is_mod_snap = true;
            var vit = sc.vars.iterator();
            while (vit.next()) |e| {
                if (!later.vars.contains(e.key_ptr.*)) try later.vars.put(e.key_ptr.*, e.value_ptr.*);
            }
            s = sc.parent;
        }
        // (The snapshot is the def's own: what the body learns about its
        // names stays there.)
        def_snap = @ptrCast(@alignCast(clos.def_scope.?));
        def_snap_parent = def_snap.?.parent;
        def_snap.?.parent = later;
    }
    defer if (def_snap) |ds| {
        ds.parent = def_snap_parent;
    };
    // Its `nonlocal` names are the function's around it: an assignment
    // here widens that variable (its declaration's var hint).
    const Restore = struct { name: []const u8, prev: ?*Node };
    var restore = std.ArrayList(Restore).empty;
    if (node.kind == .function_def) if (self.closure_decls.get(node)) |outer| {
        for (node.data.function_def.body) |st| if (st.kind == .nonlocal_stmt) for (st.data.nonlocal_stmt.names) |nm| {
            // (A parameter of the function around: its stand-in.)
            const d = outer.get(nm) orelse (if (self.closure_outer_body.get(node)) |ob| try self.paramDeclFor(ob, nm) else continue);
            try restore.append(self.arena, .{ .name = nm, .prev = self.decl_nodes.get(nm) });
            try self.decl_nodes.put(nm, d);
        };
        // A variable of the function around that a `def` there rebinds
        // (`nonlocal`, this one's or another's: a cell) is read as it is
        // declared (its hint: what every binding of it can leave in it), not
        // as the def's snapshot saw it; and a wider hint walks the body
        // again (`root = []` that `root = oldroot[NEXT]` widens, read by
        // `cache_clear`'s `root[:] = ...`).
        if (def_snap) |ds| if (self.closure_cells.get(node)) |cells| for (cells) |nm| {
            const vi = ds.vars.getPtr(nm) orelse continue;
            const d = outer.get(nm) orelse (if (self.closure_outer_body.get(node)) |ob| try self.paramDeclFor(ob, nm) else continue);
            if (self.varHint(nm, d)) |h| vi.ty = h;
        };
        // One its function binds only after it (the class made at run time
        // that its methods name): as declared too.
        if (def_snap) |ds| if (self.closure_late.get(node)) |late| for (late) |ln| {
            if (self.varHint(ln.name, ln.decl)) |h| try ds.vars.put(ln.name, .{ .ty = h });
        };
    };
    defer for (restore.items) |r| {
        if (r.prev) |pv| self.decl_nodes.put(r.name, pv) catch {} else _ = self.decl_nodes.remove(r.name);
    };
    var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = parent_scope };
    // What the body learns about a variable of the caller (`res = []` filled
    // by `add = res.append; add(x)`) also reaches the caller's own scope.
    const saved_call_scope = self.closure_call_scope;
    self.closure_call_scope = scope;
    defer self.closure_call_scope = saved_call_scope;
    // For variadic closures, the `*args` parameter binds to a `list[E]` of the
    // unified extra argument types (none: values of any type), and `**kw` to
    // a dict of the extra keyword arguments' (none known: of any type).
    var var_elem: *Type = try self.store.mkDynamic();
    var kw_elem: ?*Type = null;
    if (call) |cn| if (cn.kind == .call) for (cn.data.call.kwargs) |kw| {
        var named = false;
        for (cparams) |p| if (!p.is_vararg and !p.is_kwarg and std.mem.eql(u8, p.name, kw.name)) {
            named = true;
        };
        if (named) continue;
        const kt = if (kw.value.type_id != 0) self.store.types.items[kw.value.type_id - 1] else try walkExpr(self, kw.value, scope);
        kw_elem = if (kw_elem) |e| try instances.unifyElem(self, e, kt) else kt;
    };
    if (hasVariadicParams(cparams)) {
        var fixed: usize = 0;
        for (cparams) |p| {
            if (p.is_vararg or p.is_kwarg) break;
            fixed += 1;
        }
        // (The items of all the extra arguments.)
        if (fixed < arg_types.len) {
            var_elem = arg_types[fixed];
            for (arg_types[fixed + 1 ..]) |at| var_elem = try instances.unifyElem(self, var_elem, at);
        }
    }
    // The parameters' types for this call.
    const params = try self.arena.alloc(*Type, cparams.len);
    for (cparams, 0..) |p, i| {
        var ty: *Type = undefined;
        if (p.is_vararg) {
            ty = try self.store.mkVarTuple(var_elem);
        } else if (p.is_kwarg) {
            ty = try self.store.mkDict(try self.store.mkString(), kw_elem orelse try self.store.mkDynamic());
        } else {
            // El valor por defecto se evaluó al crear la lambda (en su
            // ámbito, p. ej. `lambda i=i: i` dentro de una comprensión): su
            // tipo quedó en el nodo.
            ty = if (i < arg_types.len) arg_types[i] else if (p.default) |d| (if (d.type_id != 0) self.store.types.items[d.type_id - 1] else try walkExpr(self, d, &inner)) else try self.store.mkUnknown();
        }
        // Honor an explicit annotation on the parameter when present.
        if (p.type_annot) |an| {
            if (try types.parseAnnotation(self.store, an)) |annotated| ty = annotated;
        }
        params[i] = ty;
    }
    // One specialization per closure and parameter types, with its own copy
    // of the body, like a function's.
    const pmangle = try instances.mangle(self, "", params);
    const key = try std.fmt.allocPrint(self.arena, "clo{d}{s}", .{ clos.closure_id, pmangle });
    if (call) |cn| {
        try self.closure_call_params.put(self.arena, cn, params);
        if (cn.kind == .call) try @import("function_values.zig").recordParamsFnFlow(self, key, cparams, cn.data.call, arg_types);
    }
    // Its return type across the passes of the fixed point (`ret_hints`):
    // keyed by the definition, whose node every pass shares (a closure's
    // id is new in each).
    const hint_key = try std.fmt.allocPrint(self.arena, "clo@{x}{s}", .{ @intFromPtr(node), pmangle });
    const eff_key = try self.keyPrint("C:{s}", .{key});
    if (self.closure_specs.get(key)) |cs| {
        clos.params = cs.params;
        try self.replaySpecEffect(eff_key);
        if (cs.done) {
            clos.ret = cs.ret;
            return cs.ret;
        }
        // Still being specialized (a recursive call): what the previous
        // pass found for it.
        try self.noteDep('r', hint_key);
        return self.ret_hints.get(hint_key) orelse self.store.mkUnknown();
    }
    try self.enterSpecEffect(eff_key);
    var eff_ok = false;
    defer if (eff_ok) self.exitSpecEffect(eff_key) catch {} else {
        if (self.effect_stack.items.len > 0) _ = self.effect_stack.pop();
    };
    // (Past the last one's: a spec forgotten and walked again
    // (`invalidateSpec`) leaves the others' indices as they are.)
    var index: usize = 0;
    for (self.closure_specs.values()) |cs| if (cs.closure_id == clos.closure_id) {
        index = @max(index, cs.index + 1);
    };
    const unk = try self.store.mkUnknown();
    try self.closure_owner.put(self.arena, key, self.cur_spec);
    const owned = try self.owned_closures.getOrPut(self.arena, self.cur_spec);
    if (!owned.found_existing) owned.value_ptr.* = .empty;
    try owned.value_ptr.append(self.arena, key);
    try self.closure_specs.put(self.arena, key, .{ .closure_id = clos.closure_id, .index = index, .params = params, .ret = unk, .body = &.{}, .def = node });
    const body: []*Node = switch (node.kind) {
        .lambda_expr => try self.ownBody(key, @as([*]*Node, @ptrCast(&node.data.lambda_expr.body))[0..1]),
        .function_def => try self.ownBody(key, node.data.function_def.body),
        else => unreachable,
    };
    // (The variable may hold more than the argument: see paramVarType.)
    for (cparams, 0..) |p, i| try inner.vars.put(p.name, .{ .ty = self.paramVarType(body, p.name, params[i]) orelse params[i] });

    const saved_cdef = self.cur_closure_def;
    const saved_ckey = self.cur_closure_key;
    self.cur_closure_def = node;
    self.cur_closure_key = key;
    defer {
        self.cur_closure_def = saved_cdef;
        self.cur_closure_key = saved_ckey;
    }
    var ret: *Type = undefined;
    switch (node.kind) {
        .lambda_expr => {
            ret = try walkExpr(self, body[0], &inner);
        },
        .function_def => {
            // Walk the body, unifying its `return` types as a function's
            // (`return None` and `return line`: an optional).
            // (Its statements are the body being walked.)
            const saved_body = self.cur_body;
            self.cur_body = body;
            defer self.cur_body = saved_body;
            ret = try self.store.mkVoid();
            for (body) |stmt| {
                if (self.takeDead()) break;
                if (try walkStmt(self, stmt, &inner)) |rt| ret = try instances.unifyReturn(self, ret, rt);
            }
            _ = self.takeDead();
        },
        else => unreachable,
    }
    ret = try instances.retAsValue(self, ret);
    switch (node.kind) {
        // (A lambda gives its expression.)
        .lambda_expr => try instances.intoSlot(self, body[0], ret),
        else => try instances.retIntoDynamic(self, node.data.function_def.is_generator, ret, body),
    }
    if (self.closure_specs.getPtr(key)) |cs| {
        cs.ret = ret;
        cs.body = body;
        cs.done = true;
    }
    if (ret.kind != .unknown and ret.kind != .void) try self.ret_hints.put(hint_key, ret);
    clos.params = params;
    clos.ret = ret;
    eff_ok = true;
    return ret;
}


/// True when an expression is a `super(...)` call (the receiver of a
/// `super().method(...)` chain).
pub fn isSuperCall(node: *Node) bool {
    return node.kind == .call and node.data.call.callee.kind == .identifier and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "super");
}


/// True if any parameter is optional in arity terms: it has a default value or
/// is a `*args` / `**kwargs` collector (which may receive zero arguments).
pub fn hasOptionalParams(params: []const ast.Param) bool {
    for (params) |p| {
        if (p.default != null or p.is_vararg or p.is_kwarg) return true;
    }
    return false;
}


/// The keyword names a call sends into the `**kwargs` collector `p`.
fn recordKwKeys(self: *Monomorphizer, p: ast.Param, c: anytype, params: []const ast.Param) !void {
    const e = try self.kw_keys.getOrPut(self.arena, @intFromPtr(p.name.ptr));
    if (!e.found_existing) e.value_ptr.* = .{};
    const kk = e.value_ptr;
    for (c.kwargs) |kw| {
        var named = false;
        for (params) |q| if (!q.is_vararg and !q.is_kwarg and std.mem.eql(u8, q.name, kw.name)) {
            named = true;
        };
        if (!named and !kk.has(kw.name)) try kk.names.append(self.arena, kw.name);
    }
    if (c.star_kwargs) |sk| {
        if (sk.kind == .dict) {
            for (sk.data.dict.entries) |en| {
                if (en.key.kind != .string_literal) {
                    kk.any = true;
                    continue;
                }
                const n = en.key.data.string_literal.value;
                if (!kk.has(n)) try kk.names.append(self.arena, n);
            }
        } else if (forwardedKw(self, sk)) |src| {
            if (src.any) kk.any = true;
            for (src.names.items) |n| if (!kk.has(n)) try kk.names.append(self.arena, n);
        } else kk.any = true;
    }
}

/// `**kwargs` passed on: the keys the current function's own collector of
/// that name receives, if known.
fn forwardedKw(self: *Monomorphizer, sk: *Node) ?KwKeysT {
    if (sk.kind != .identifier) return null;
    for (self.cur_params) |b| if (std.mem.eql(u8, b.name, sk.data.identifier.name)) {
        return self.kw_keys.get(@intFromPtr(b.name.ptr));
    };
    return null;
}
const KwKeysT = @import("../mod.zig").KwKeys;

/// Can the `**d` of this call hold the key `name`?
pub fn kwMayHold(self: *Monomorphizer, sk: *Node, name: []const u8) bool {
    const k = forwardedKw(self, sk) orelse return true;
    return k.any or k.has(name);
}

/// True if the parameter list declares a `*args` and/or `**kwargs` collector.
pub fn hasVariadicParams(params: []const ast.Param) bool {
    for (params) |p| {
        if (p.is_vararg or p.is_kwarg) return true;
    }
    return false;
}


/// Build the `arg_types` slice (aligned to `params`) for a call to a function
/// that declares `*args` and/or `**kwargs`. Fixed leading positional params get
/// their argument types; the `*args` slot gets a `list[E]` of the unified extra
/// positional types; the `**kwargs` slot gets a `dict[str, V]` of the keyword
/// value types. This lets the monomorphizer treat the variadic parameters as
/// ordinary runtime collections (a ZyList / ZyDict).
pub fn buildVariadicArgTypes(self: *Monomorphizer, c: anytype, params: []const ast.Param, scope: *Scope) MonoError![]*Type {
    var out = try self.arena.alloc(*Type, params.len);

    // Count fixed (non-variadic) positional parameters before any collector.
    var fixed: usize = 0;
    for (params) |p| {
        if (p.is_vararg or p.is_kwarg) break;
        fixed += 1;
    }

    // 1. Fixed params, shared out as the generator passes them
    //    (`emitBoundArgs`): the positional argument, else the keyword
    //    argument that names it, else its default.
    var ai: usize = 0;
    slot: while (ai < fixed) : (ai += 1) {
        if (ai < c.args.len) {
            out[ai] = try walkExpr(self, c.args[ai], scope);
            continue;
        }
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, params[ai].name)) {
            out[ai] = try walkExpr(self, kw.value, scope);
            continue :slot;
        };
        // `f(*xs)`: the parameter's item of the sequence, or its default
        // when the sequence is shorter.
        if (c.star_args) |sa| if (sa.kind != .list and sa.kind != .tuple) {
            const st = try walkExpr(self, sa, scope);
            const k = ai - c.args.len;
            const item: ?*Type = if (st.kind == .tuple and k < st.tuple_elems.len)
                st.tuple_elems[k]
            else if (st.kind == .list and st.elem != null)
                st.elem.?
            else
                iterElemMono(self, st);
            if (item) |it| if (it.kind != .unknown) {
                var t = it;
                if (params[ai].default) |def| {
                    const dt = try walkExpr(self, def, scope);
                    if (!dt.eql(t)) t = try instances.unifyElem(self, t, dt);
                }
                out[ai] = t;
                continue :slot;
            };
        };
        if (params[ai].default) |def| {
            out[ai] = try walkExpr(self, def, scope);
        } else {
            out[ai] = try self.store.mkUnknown();
        }
    }

    // 2. Element type for *args: unify the extra positional args (those beyond
    //    the fixed params), plus any *args unpacking the caller supplied.
    var elem_ty: *Type = try self.store.mkUnknown();
    var have_elem = false;
    var extra = fixed;
    while (extra < c.args.len) : (extra += 1) {
        const t = try walkExpr(self, c.args[extra], scope);
        if (!have_elem) {
            elem_ty = t;
            have_elem = true;
        } else if (!elem_ty.eql(t)) {
            // `f(1, "a")` or mixed closures in `*args`: unify via `unifyElemClasses`
            // so related classes get `__ZyPoly_` and closed closure sets get
            // `__ZyClosU<id>`, and record only the actual `.func` args boxed.
            elem_ty = try instances.unifyElemClasses(self, elem_ty, t);
        }
    }
    if (c.star_args) |sa| {
        const sa_ty = try walkExpr(self, sa, scope);
        // `f(*xs)` with any iterable (list, tuple, set, dict keys, str,
        // range...): its elements.
        const it_elem: ?*Type = if ((sa_ty.kind == .list or sa_ty.kind == .tuple) and sa_ty.elem != null)
            sa_ty.elem.?
        else
            iterElemMono(self, sa_ty);
        if (it_elem) |e| if (e.kind != .unknown) {
            if (!have_elem) {
                elem_ty = e;
                have_elem = true;
            } else if (!elem_ty.eql(e)) {
                elem_ty = try instances.unifyElemClasses(self, elem_ty, e);
            }
        };
    }
    if (elem_ty.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        var xi = fixed;
        while (xi < c.args.len) : (xi += 1) {
            const at: ?*Type = if (c.args[xi].type_id != 0) self.store.types.items[c.args[xi].type_id - 1] else null;
            if ((at != null and at.?.kind == .func) or fv_mod.holdsFunction(self, c.args[xi])) try fv_mod.markFnBoxedNode(self, c.args[xi]);
        }
        if (c.star_args) |sa| if (fv_mod.holdsFunction(self, sa)) try fv_mod.markFnBoxedNode(self, sa);
    }

    // 3. Value type for **kwargs: unify keyword arg values and **dict values.
    var val_ty: *Type = try self.store.mkUnknown();
    var have_val = false;
    for (c.kwargs) |kw| {
        const t = try walkExpr(self, kw.value, scope);
        // A keyword that names a parameter is not part of `**kwargs`.
        var named = false;
        for (params) |q| if (!q.is_vararg and !q.is_kwarg and std.mem.eql(u8, q.name, kw.name)) {
            named = true;
        };
        if (named) continue;
        if (!have_val) {
            val_ty = t;
            have_val = true;
        } else if (!val_ty.eql(t)) {
            // `f(a=1, b="x")`: values of different types (dynamic), or a
            // common one (`int` and `float`, `T` and `None`).
            val_ty = try instances.unifyElemClasses(self, val_ty, t);
        }
    }
    if (c.star_kwargs) |sk| {
        const sk_ty = try walkExpr(self, sk, scope);
        if (sk_ty.kind == .dict and sk_ty.elem != null) {
            if (!have_val) {
                val_ty = sk_ty.elem.?;
                have_val = true;
            } else if (!val_ty.eql(sk_ty.elem.?)) {
                val_ty = try instances.unifyElemClasses(self, val_ty, sk_ty.elem.?);
            }
        }
    }
    if (val_ty.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        for (c.kwargs) |kw| {
            var named = false;
            for (params) |q| if (!q.is_vararg and !q.is_kwarg and std.mem.eql(u8, q.name, kw.name)) {
                named = true;
            };
            if (named) continue;
            const kt: ?*Type = if (kw.value.type_id != 0) self.store.types.items[kw.value.type_id - 1] else null;
            if ((kt != null and kt.?.kind == .func) or fv_mod.holdsFunction(self, kw.value)) try fv_mod.markFnBoxedNode(self, kw.value);
        }
        if (c.star_kwargs) |sk| if (fv_mod.holdsFunction(self, sk)) try fv_mod.markFnBoxedNode(self, sk);
    }

    // An empty `*args` may be passed on to any parameters (`Parser(*args,
    // **kws)`, whose defaults are None and an object): its items are dynamic,
    // as an empty `**kwargs`'s values.
    if (!have_elem or elem_ty.kind == .unknown) elem_ty = try self.store.mkDynamic();
    // An empty `**kwargs` may be passed on to any parameters (`TextWrapper(
    // width=w, **kwargs)`): its values are dynamic.
    if (!have_val or val_ty.kind == .unknown) val_ty = try self.store.mkDynamic();

    // 4. Assign the collector slots, and everything que quede sin asignar.
    for (params, 0..) |p, pi| {
        if (p.is_vararg) {
            out[pi] = try self.store.mkVarTuple(elem_ty);
        } else if (p.is_kwarg) {
            try recordKwKeys(self, p, c, params);
            out[pi] = try self.store.mkDict(try self.store.mkString(), val_ty);
        } else if (pi >= fixed) {
            // Parámetro solo-por-nombre (los que van detrás de `*args`): no es
            // fijo ni colector, así que su hueco se quedaba **sin inicializar**
            // y el compilador reventaba al leer ese puntero. Toma el tipo del
            // argumento por nombre, o el de su valor por defecto.
            var t: ?*Type = null;
            for (c.kwargs) |kw| {
                if (std.mem.eql(u8, kw.name, p.name)) {
                    t = try walkExpr(self, kw.value, scope);
                    break;
                }
            }
            if (t == null) {
                if (p.default) |def| t = try walkExpr(self, def, scope);
                // `f(*a, **kw)` with `kw` a dict: the value comes from it
                // when it has that key.
                if (c.star_kwargs) |sk| if (sk.kind != .dict and kwMayHold(self, sk, p.name)) {
                    const st = try walkExpr(self, sk, scope);
                    if (st.kind == .dict) if (st.elem) |v| {
                        t = if (t) |dt| (if (dt.eql(v)) dt else try instances.unifyElem(self, dt, v)) else v;
                    };
                };
            }
            out[pi] = t orelse try self.store.mkUnknown();
        }
    }

    return out;
}


/// When a class instance is used in a boolean context (`if obj:`, `while obj:`),
/// Python first tries `__bool__`, then falls back to `__len__` (non-zero is
/// truthy). Specialize whichever the class defines so codegen can emit the call.
pub fn specializeTruthy(self: *Monomorphizer, ct_in: *Type, line: usize, col: usize) MonoError!void {
    // Un objeto opcional: su veracidad, si no es None, es la del objeto.
    const ct = if (ct_in.kind == .optional and ct_in.elem != null) ct_in.elem.? else ct_in;
    if (ct.kind == .dynamic or ct.kind == .unknown) {
        try self.noteDynDunder("__bool__");
        try self.noteDynDunder("__len__");
        return;
    }
    if (ct.kind != .instance) return;
    if (classes.classMethod(self, ct.class_name, "__bool__")) |m| {
        try classes.specializeMethod(self, ct.class_name, m, ct, &[_]*Type{}, line, col);
    } else if (classes.classMethod(self, ct.class_name, "__len__")) |m| {
        try classes.specializeMethod(self, ct.class_name, m, ct, &[_]*Type{}, line, col);
    }
}

/// Demand-driven `__format__(self, spec)` specialization for `format(x, spec)`,
/// `f"{x:...}"`, and `"...".format(...)`.
pub fn needFormat(self: *Monomorphizer, t_in: *Type, line: usize, col: usize) MonoError!void {
    const t = if (t_in.kind == .optional and t_in.elem != null) t_in.elem.? else t_in;
    if (t.kind == .dynamic or t.kind == .unknown) {
        try self.noteDynDunder("__format__");
        return;
    }
    if (t.kind != .instance or t.is_class_ref) return;
    const str_ty = try self.store.mkString();
    if (t.is_polymorphic) {
        for (self.polySubclasses(t.class_name)) |sub| {
            if (!self.constructed.contains(sub)) continue;
            if (classes.classMethod(self, sub, "__format__")) |m| {
                const saved = self.diag;
                classes.specializeMethod(self, sub, m, try self.store.mkInstance(sub), &[_]*Type{str_ty}, line, col) catch {
                    self.diag = saved;
                };
            }
        }
        return;
    }
    if (classes.classMethod(self, t.class_name, "__format__")) |m| {
        const saved = self.diag;
        classes.specializeMethod(self, t.class_name, m, t, &[_]*Type{str_ty}, line, col) catch {
            self.diag = saved;
        };
    }
}


/// Una instancia que se pasa a una extensión de C: cada método de su clase
/// (y de sus bases) se especializa con argumentos dinámicos, que es como C
/// lo llamará (`PyObject_CallMethod(obj, "write", ...)`).
pub fn exposeToC(self: *Monomorphizer, t: *Type, at: *Node) MonoError!void {
    if (t.kind != .instance or !self.classes.contains(t.class_name)) return;
    const cn = t.class_name;
    // En cada pasada: el monomorfizador rehace la lista de métodos.
    try self.cext_classes.put(self.arena, cn, {});
    var done = std.StringHashMap(void).init(self.arena);
    for (classes.mro(self, cn)) |k| {
        const cnode = self.classes.get(k) orelse continue;
        for (cnode.data.class_def.methods) |m| {
            const fd = m.data.function_def;
            if (done.contains(fd.name) or std.mem.eql(u8, fd.name, "__init__")) continue;
            try done.put(fd.name, {});
            if (fd.params.len == 0 or fd.decorators.len != 0) continue;
            var variadic = false;
            for (fd.params) |pa| if (pa.is_vararg or pa.is_kwarg or pa.kw_only) {
                variadic = true;
            };
            if (variadic) continue;
            const args = try self.arena.alloc(*Type, fd.params.len - 1);
            for (args) |*a| a.* = try self.store.mkDynamic();
            try classes.specializeMethod(self, cn, m, try self.store.mkInstance(cn), args, at.line, at.col);
        }
    }
}


/// A container dunder (`__getitem__`, `__setitem__`, `__len__`...) used on
/// a dynamic value that may be an object of the program: each class that
/// has it gets a specialization for dynamic arguments, which the class's
/// bridge (codegen/classes.zig `emitItemBridge`) calls from the runtime.
pub fn dynDunder(self: *Monomorphizer, name: []const u8, nargs: usize, line: usize, col: usize) MonoError!void {
    return dynDunderShape(self, name, .{ .nargs = nargs }, line, col);
}
/// How a dynamic value is called: how many positional arguments, and
/// whether keywords, `*xs` or `**d` leave its binding to when it runs.
pub const CallShape = struct { nargs: usize, open: bool = false };
pub fn callShape(c: ast.Call) CallShape {
    return .{ .nargs = c.args.len, .open = c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null };
}
/// The specialization of the dunder `name` of each class that a dynamic
/// value called with this shape may need: of `nargs` dynamic arguments; for
/// an open shape, of every positional parameter (dynamic), bound when it
/// runs by the method table (`__zy_bind_rt` fills the defaults).
pub fn dynDunderShape(self: *Monomorphizer, name: []const u8, shape: CallShape, line: usize, col: usize) MonoError!void {
    // (Once per pass and set of classes: `dyn_done`.)
    // (Called by name when it runs: in the table of methods by name.)
    try self.noteDynDunder(name);
    try self.bound_names.put(self.arena, name, {});
    const key = try std.fmt.allocPrint(self.arena, "d:{s}/{d}/{}", .{ name, shape.nargs, shape.open });
    if (self.dyn_done.get(key)) |d| if (d.classes == self.constructed.count()) return;
    try self.dyn_done.put(self.arena, key, .{ .classes = self.constructed.count() });
    // (The classes built when it starts: what it specializes may build more.)
    var names = std.ArrayList([]const u8).empty;
    for (classes.withMethod(self, name)) |cn| if (!self.inactive_classes.contains(cn) and self.constructed.contains(cn) and self.objectsReachable(cn)) try names.append(self.arena, cn);
    for (names.items) |cn| {
        // (An abstract class has no objects.)
        if (classes.isAbstract(self, cn)) continue;
        const m = classes.classMethod(self, cn, name) orelse continue;
        // A method with `*args`/`**kw`: its version for any call, bound when
        // it runs (codegen's tables, `__zy_bind_rt`): the parameters of any
        // type, `*args` a list and `**kw` a dict of such values, as an open
        // call gives them (`buildVariadicArgTypes`).
        const mps = m.data.function_def.params[@min(1, m.data.function_def.params.len)..];
        if (hasVariadicParams(mps)) {
            const vargs = try self.arena.alloc(*Type, mps.len);
            for (mps, vargs) |p, *a| a.* = if (p.is_vararg)
                try self.store.mkVarTuple(try self.store.mkDynamic())
            else if (p.is_kwarg)
                try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic())
            else
                try self.store.mkDynamic();
            const saved = self.diag;
            classes.specializeMethod(self, cn, m, try self.store.mkInstance(cn), vargs, line, col) catch {
                self.diag = saved;
            };
            continue;
        }
        var nargs = shape.nargs;
        if (shape.open) {
            nargs = 0;
            for (m.data.function_def.params[@min(1, m.data.function_def.params.len)..]) |p| {
                if (!p.is_vararg and !p.is_kwarg and !p.kw_only) nargs += 1;
            }
        } else if (!methodArityFits(m, nargs)) continue;
        const args = try self.arena.alloc(*Type, nargs);
        for (args) |*a| a.* = try self.store.mkDynamic();
        const saved_diag = self.diag;
        classes.specializeMethod(self, cn, m, try self.store.mkInstance(cn), args, line, col) catch {
            self.diag = saved_diag;
        };
    }
}

/// ¿Tiene alguna clase instanciada un método `name` con `nargs` argumentos?
/// (Entonces un dinámico puede ser ese objeto y el tipo es el del método.)
pub fn dynObjMethod(self: *Monomorphizer, name: []const u8, nargs: usize) bool {
    for (classes.withMethod(self, name)) |cn| {
        if (self.inactive_classes.contains(cn) or !self.class_fields.contains(cn)) continue;
        const m = classes.classMethod(self, cn, name) orelse continue;
        if (methodArityFits(m, nargs)) return true;
    }
    return false;
}

/// ¿Admite el método `m` (con `self`) una llamada con `nargs` argumentos
/// posicionales? Los parámetros con valor por omisión pueden faltar.
/// Like `methodArityFits`, for any call shape: `*args`, `**kwargs`,
/// keyword-only parameters and keyword arguments.
/// `star`: the call also has `*xs`/`**d`, whose arguments are only known
/// when it runs (a parameter the written ones leave out may come from them).
pub fn methodCallFits(m: ?*Node, nargs: usize, kwargs: []const ast.KwArg, star: bool) bool {
    const node = m orelse return false;
    const params = node.data.function_def.params;
    if (params.len == 0) return false;
    var has_var = false;
    var has_kw = false;
    for (params[1..]) |p| {
        if (p.is_vararg) has_var = true;
        if (p.is_kwarg) has_kw = true;
    }
    var slot: usize = 0;
    var after_star = false;
    for (params[1..]) |p| {
        if (p.is_vararg) {
            after_star = true;
            continue;
        }
        if (p.is_kwarg) continue;
        var by_kw = false;
        for (kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
            by_kw = true;
        };
        if (!after_star and slot < nargs) {
            if (by_kw) return false;
            slot += 1;
            continue;
        }
        if (!after_star) slot += 1;
        if (!by_kw and p.default == null and !star) return false;
    }
    var positional: usize = 0;
    for (params[1..]) |p| {
        if (p.is_vararg) break;
        if (!p.is_kwarg) positional += 1;
    }
    if (nargs > positional and !has_var) return false;
    if (!has_kw) for (kwargs) |kw| {
        var known = false;
        for (params[1..]) |p| if (!p.is_vararg and !p.is_kwarg and std.mem.eql(u8, p.name, kw.name)) {
            known = true;
        };
        if (!known) return false;
    };
    return true;
}

/// The TypeError of building an object of `class_name` with the call `c`
/// when the arguments do not bind to its `__init__`, or null (they do, or
/// `*xs`/`**d` leave it to when it runs, or there is no `__init__` of the
/// program's).
fn ctorCallError(self: *Monomorphizer, class_name: []const u8, c: ast.Call) MonoError!?[]const u8 {
    if (c.star_args != null or c.star_kwargs != null) return null;
    const m = classes.classMethod(self, class_name, "__init__") orelse return null;
    const fd = m.data.function_def;
    const owner = ast.displayName(fd.class_name orelse class_name);
    return try methodCallError(self.arena, try std.fmt.allocPrint(self.arena, "{s}.__init__", .{owner}), fd, c.args.len, c.kwargs);
}

/// CPython's TypeError for a call of the method `fd` (its first parameter
/// the object) with `nargs` positional arguments and `kwargs`, in the order
/// CPython checks: too many positional ones, an unknown keyword, a
/// positional-only one by name, one given twice, the required positional
/// ones left out, the keyword-only ones. Null when the call binds. (The
/// counts include the object, as CPython's do.)
pub fn methodCallError(arena: std.mem.Allocator, name: []const u8, fd: ast.FunctionDef, nargs: usize, kwargs: []const ast.KwArg) MonoError!?[]const u8 {
    const ps = fd.params;
    if (ps.len == 0) return null;
    var npos: usize = 1; // the object
    var min: usize = 1;
    var has_var = false;
    var has_kw = false;
    for (ps[1..]) |p| {
        if (p.is_vararg) has_var = true;
        if (p.is_kwarg) has_kw = true;
        if (p.is_vararg or p.is_kwarg or p.kw_only) continue;
        npos += 1;
        if (p.default == null) min = npos;
    }
    const given = nargs + 1;
    if (!has_var and given > npos) {
        // ("... but 4 positional arguments (and 1 keyword-only argument)
        // were given" when keyword-only ones came too.)
        var nkwo: usize = 0;
        for (kwargs) |kw| for (ps[1..]) |p| if (p.kw_only and std.mem.eql(u8, p.name, kw.name)) {
            nkwo += 1;
        };
        const takes = if (min == npos)
            try std.fmt.allocPrint(arena, "{s}() takes {d} positional argument{s}", .{ name, npos, if (npos == 1) "" else "s" })
        else
            try std.fmt.allocPrint(arena, "{s}() takes from {d} to {d} positional arguments", .{ name, min, npos });
        if (nkwo > 0) return try std.fmt.allocPrint(arena, "{s} but {d} positional argument{s} (and {d} keyword-only argument{s}) were given", .{ takes, given, if (given == 1) "" else "s", nkwo, if (nkwo == 1) "" else "s" });
        return try std.fmt.allocPrint(arena, "{s} but {d} {s} given", .{ takes, given, if (given == 1) "was" else "were" });
    }
    for (kwargs) |kw| {
        var idx: ?usize = null;
        for (ps[1..], 1..) |p, i| if (!p.is_vararg and !p.is_kwarg and std.mem.eql(u8, p.name, kw.name)) {
            idx = i;
        };
        const i = idx orelse {
            if (has_kw) continue;
            return try std.fmt.allocPrint(arena, "{s}() got an unexpected keyword argument '{s}'", .{ name, kw.name });
        };
        if (ps[i].pos_only) {
            if (has_kw) continue;
            return try std.fmt.allocPrint(arena, "{s}() got some positional-only arguments passed as keyword arguments: '{s}'", .{ name, kw.name });
        }
        if (!ps[i].kw_only and i < given) return try std.fmt.allocPrint(arena, "{s}() got multiple values for argument '{s}'", .{ name, kw.name });
    }
    var missing: std.ArrayListUnmanaged([]const u8) = .empty;
    var missing_kw: std.ArrayListUnmanaged([]const u8) = .empty;
    var pos_i: usize = 1;
    for (ps[1..]) |p| {
        if (p.is_vararg or p.is_kwarg) continue;
        const positional = !p.kw_only;
        if (positional) pos_i += 1;
        if (positional and pos_i <= given) continue;
        var by_kw = false;
        for (kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
            by_kw = true;
        };
        if (by_kw or p.default != null) continue;
        try (if (positional) &missing else &missing_kw).append(arena, p.name);
    }
    const list = if (missing.items.len > 0) missing.items else missing_kw.items;
    if (list.len == 0) return null;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (list, 0..) |n, i| {
        if (i > 0) try out.appendSlice(arena, if (i + 1 == list.len) (if (list.len > 2) ", and " else " and ") else ", ");
        try out.appendSlice(arena, try std.fmt.allocPrint(arena, "'{s}'", .{n}));
    }
    return try std.fmt.allocPrint(arena, "{s}() missing {d} required {s} argument{s}: {s}", .{ name, list.len, if (missing.items.len > 0) "positional" else "keyword-only", if (list.len == 1) "" else "s", out.items });
}

pub fn methodArityFits(m: ?*Node, nargs: usize) bool {
    const node = m orelse return false;
    const params = node.data.function_def.params;
    if (params.len == 0) return false;
    var required: usize = 0;
    var positional: usize = 0;
    for (params[1..]) |p| {
        // Con `*args` o `**kwargs` el reparto no es el de una llamada simple.
        if (p.is_vararg or p.is_kwarg) return false;
        positional += 1;
        if (p.default == null) required += 1;
    }
    return nargs >= required and nargs <= positional;
}


/// `key=f` con `f` una función del usuario: no es un valor, así que se
/// especializa aquí para el tipo de elemento y se reescribe el nombre al de su
/// especialización, igual que con `Pool.map`.
pub fn specializeNamedKey(self: *Monomorphizer, arg: *Node, elem: *Type, node: *Node) MonoError!void {
    if (arg.kind != .identifier) return;
    const fname = self.identBase(arg);
    if (!self.funcs.contains(fname)) return;
    var one = [_]*Type{elem};
    try self.setIdent(arg, (try instances.specializeNamed(self, fname, one[0..], node.line, node.col)).name);
}


/// El tipo de un parámetro de la función en curso (para static_none).
pub const ParamCtx = struct {
    m: *Monomorphizer,
    scope: *Scope,
    /// The types are the variables' at this point of the flow: a later
    /// assignment does not change what a test here sees.
    pub const flow_typed = true;
    pub fn ty(ctx: ParamCtx, name: []const u8) ?*const types.Type {
        return if (ctx.scope.lookup(name)) |vi| vi.ty else null;
    }
    /// ¿`sub` es `sup` o hereda de ella? null si `sup` no es una clase del
    /// programa (static_none.zig).
    pub fn subclassOf(ctx: ParamCtx, sub: []const u8, sup: []const u8) ?bool {
        if (!ctx.m.classes.contains(sup)) return null;
        return ctx.m.isSubclassOf(sub, sup);
    }
    /// Does a class of the program derive from the program's class `cls`?
    pub fn hasSubclasses(ctx: ParamCtx, cls: []const u8) ?bool {
        return ctx.m.hasSubclasses(cls);
    }
    /// ¿La clase `cls` del programa (o una de su MRO) define `name`?
    pub fn hasMethod(ctx: ParamCtx, cls: []const u8, name: []const u8) ?bool {
        if (!ctx.m.classes.contains(cls)) return null;
        return ctx.m.classMethod(cls, name) != null;
    }
    /// Is an object of the class `cls` of the program (or of a subclass) an
    /// object of the built-in type `tname` (`class L(list)`, a named tuple
    /// is a `tuple`)? Null if a subclass is and the class itself is not.
    pub fn builtinBased(ctx: ParamCtx, cls: []const u8, tname: []const u8) ?bool {
        if (!ctx.m.classes.contains(cls)) return null;
        if (classes.builtinBased(ctx.m, cls, tname)) return true;
        var it = ctx.m.classes.keyIterator();
        while (it.next()) |k| if (ctx.m.isSubclassOf(k.*, cls) and classes.builtinBased(ctx.m, k.*, tname)) return null;
        return false;
    }
    /// ¿Las instancias de la clase `cls` del programa tienen hash?
    pub fn hashable(ctx: ParamCtx, cls: []const u8) ?bool {
        if (!ctx.m.classes.contains(cls)) return null;
        return classes.classHashable(ctx.m, cls);
    }
    /// True when `name` is the current function's `**kwargs` collector and no
    /// reached call site ever passes extra keyword arguments or `**d` into it.
    pub fn emptyKwarg(ctx: ParamCtx, name: []const u8) bool {
        const fd_node = ctx.m.cur_def orelse return false;
        if (fd_node.kind != .function_def) return false;
        for (fd_node.data.function_def.params) |p| {
            if (p.is_kwarg and std.mem.eql(u8, p.name, name)) {
                const kk = ctx.m.kw_keys.get(@intFromPtr(p.name.ptr)) orelse return false;
                return !kk.any and kk.names.items.len == 0;
            }
        }
        return false;
    }
    /// Type of a guaranteed-present, side-effect-free attribute `attr` on an
    /// instance of a concrete program class (backed by a class variable on its
    /// MRO and not overridden by dynamic `setattr` or `__getattribute__`).
    pub fn memberType(ctx: ParamCtx, target: *const types.Type, attr: []const u8) ?*const types.Type {
        if (target.kind != .instance or target.is_class_ref or target.is_polymorphic) return null;
        if (!ctx.m.classes.contains(target.class_name)) return null;
        if (classes.classMethod(ctx.m, target.class_name, "__getattribute__") != null) return null;
        if (classes.isProperty(ctx.m, target.class_name, attr)) return null;
        for (ctx.m.mro(target.class_name)) |anc| {
            if (ctx.m.class_setattr_any.contains(anc)) return null;
        }
        const cv = @import("expr_names_members.zig").classVarType(ctx.m, target.class_name, attr) orelse return null;
        if (classes.fieldType(ctx.m, target.class_name, attr)) |ft| {
            const ft_none = ft.kind == .none or (ft.kind == .optional and (ft.elem == null or ft.elem.?.kind == .void or ft.elem.?.kind == .none));
            if (!ft_none) return ft;
        }
        return cv;
    }
};


/// Lo que `arrmod.readKw` necesita para tipar un argumento por nombre.
pub const ArrCtx = struct {
    m: *Monomorphizer,
    scope: *Scope,
    pub fn tyOf(ctx: ArrCtx, n: *Node) MonoError!*Type {
        return walkExpr(ctx.m, n, ctx.scope);
    }
    /// The dtype a variable of the function holds (every assignment of it
    /// names one: their common one), or null.
    pub fn dtypeOfVar(ctx: ArrCtx, name: []const u8) ?arrmod.Dtype {
        const V = struct {
            name: []const u8,
            d: ?arrmod.Dtype = null,
            bad: bool = false,
            any: bool = false,
            fn visit(v: *@This(), n: *Node) void {
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                if (n.kind == .assign and n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, v.name)) {
                    v.any = true;
                    if (arrmod.dtypeOfNode(n.data.assign.value)) |x| {
                        v.d = if (v.d) |y| arrmod.Dtype.promote(x, y) else x;
                    } else v.bad = true;
                }
                ast.forEachChild(n, v, visit);
            }
        };
        var v = V{ .name = name };
        for (ctx.m.cur_body) |st| V.visit(&v, @constCast(st));
        if (v.bad or !v.any) return null;
        return v.d;
    }
};

/// `f(args)` with `f` a bound method: the method called on its receiver,
/// `f.__self__.m(args)`, like any other method call.
fn callBound(self: *Monomorphizer, node: *Node, bound: *Type, scope: *Scope) MonoError!*Type {
    const callee = node.data.call.callee;
    // `m(*t)` with `t` a tuple of known length (`action(*argument)` with
    // `action = out.append`): its items, the method's positional arguments.
    if (node.data.call.star_args) |sa| {
        const st = try walkExpr(self, sa, scope);
        if (st.kind == .tuple and st.elem == null and st.tuple_elems.len <= 16) {
            const args = try self.arena.alloc(*Node, node.data.call.args.len + st.tuple_elems.len);
            @memcpy(args[0..node.data.call.args.len], node.data.call.args);
            for (0..st.tuple_elems.len) |i| {
                const lit = try self.arena.create(Node);
                lit.* = .{ .kind = .int_literal, .line = sa.line, .col = sa.col, .file = sa.file, .data = .{ .int_literal = .{ .text = "0", .value = @intCast(i) } } };
                const ix = try self.arena.create(Node);
                ix.* = .{ .kind = .index, .line = sa.line, .col = sa.col, .file = sa.file, .data = .{ .index = .{ .target = sa, .index = lit } } };
                args[node.data.call.args.len + i] = ix;
            }
            node.data.call.args = args;
            node.data.call.star_args = null;
        }
    }
    try self.bound_undo.put(self.arena, node, callee);
    const recv = try self.arena.create(Node);
    recv.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = callee, .name = "__self__" } } };
    const meth = try self.arena.create(Node);
    meth.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = recv, .name = bound.class_name } } };
    node.data.call.callee = meth;
    return walkExpr(self, node, scope);
}

/// The function a builtin receives as its callable argument (`key=`, `map`,
/// `filter`): a lambda, or one that may be None (`key=None` is the identity).
fn closureOf(t: *Type) ?*Type {
    if (t.kind == .closure) return t;
    if (t.kind == .optional) if (t.elem) |e| if (e.kind == .closure) return e;
    return null;
}

/// A builtin type's special method called by name (`xs.__len__()`,
/// `s.__contains__(v)`, `it.__next__()`, `d.__getitem__(k)`): the operation
/// it implements, which is what calling it does.
fn dunderAsOperation(self: *Monomorphizer, node: *Node, recv_ty: *Type, scope: *Scope) MonoError!?*Type {
    switch (recv_ty.kind) {
        .instance, .dynamic, .unknown, .optional, .none => return null,
        else => {},
    }
    const c = node.data.call;
    if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return null;
    const m = c.callee.data.member;
    const builtin_of = [_][2][]const u8{
        .{ "__len__", "len" },   .{ "__iter__", "iter" }, .{ "__hash__", "hash" },
        .{ "__repr__", "repr" }, .{ "__str__", "str" },   .{ "__bool__", "bool" }, .{ "__abs__", "abs" },
        .{ "__int__", "int" },   .{ "__float__", "float" }, .{ "__round__", "round" }, .{ "__index__", "int" },
        .{ "__trunc__", "int" },
    };
    // (`x.__round__(n)`: `round(x, n)`.)
    if (c.args.len == 1 and std.mem.eql(u8, m.name, "__round__") and scope.lookup("round") == null and !self.funcs.contains("round")) {
        const f = try self.arena.create(Node);
        f.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "round" } } };
        const args = try self.arena.alloc(*Node, 2);
        args[0] = m.target;
        args[1] = c.args[0];
        node.data.call = .{ .callee = f, .args = args };
        return try walkExpr(self, node, scope);
    }
    // `x.__neg__()`, `x.__add__(y)`...: the operator.
    const unary = [_]struct { []const u8, ast.UnOp }{ .{ "__neg__", .neg }, .{ "__pos__", .pos }, .{ "__invert__", .bit_not } };
    if (c.args.len == 0) for (unary) |u| if (std.mem.eql(u8, m.name, u[0])) {
        node.kind = .unary_op;
        node.data = .{ .unary_op = .{ .op = u[1], .operand = m.target } };
        return try walkExpr(self, node, scope);
    };
    const binary = [_]struct { []const u8, ast.BinOp }{
        .{ "__add__", .add },  .{ "__sub__", .sub },  .{ "__mul__", .mul },           .{ "__truediv__", .div },
        .{ "__floordiv__", .floordiv }, .{ "__mod__", .mod }, .{ "__pow__", .pow },  .{ "__lt__", .lt },
        .{ "__le__", .le },    .{ "__gt__", .gt },    .{ "__ge__", .ge },             .{ "__and__", .bit_and },
        .{ "__or__", .bit_or }, .{ "__xor__", .bit_xor }, .{ "__lshift__", .bit_lshift }, .{ "__rshift__", .bit_rshift },
    };
    if (c.args.len == 1) for (binary) |b| if (std.mem.eql(u8, m.name, b[0])) {
        node.kind = .binary_op;
        node.data = .{ .binary_op = .{ .op = b[1], .left = m.target, .right = c.args[0] } };
        return try walkExpr(self, node, scope);
    };
    if (c.args.len == 0) for (builtin_of) |p| if (std.mem.eql(u8, m.name, p[0])) {
        // (Only while the name is the builtin's.)
        if (scope.lookup(p[1]) != null or self.funcs.contains(p[1])) return null;
        if (self.module_scope) |ms| if (ms.lookup(p[1]) != null) return null;
        const f = try self.arena.create(Node);
        f.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = p[1] } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = m.target;
        node.data.call = .{ .callee = f, .args = args };
        return try walkExpr(self, node, scope);
    };
    if (c.args.len == 1 and std.mem.eql(u8, m.name, "__contains__")) {
        node.kind = .binary_op;
        node.data = .{ .binary_op = .{ .op = .in, .left = c.args[0], .right = m.target } };
        return try walkExpr(self, node, scope);
    }
    // `x.__eq__(y)` / `x.__ne__(y)` of a builtin value (`dict.__eq__(self,
    // other)` in a class derived from dict): the comparison.
    if (c.args.len == 1 and (std.mem.eql(u8, m.name, "__eq__") or std.mem.eql(u8, m.name, "__ne__"))) {
        node.kind = .binary_op;
        node.data = .{ .binary_op = .{ .op = if (m.name[2] == 'e') .eq else .neq, .left = m.target, .right = c.args[0] } };
        return try walkExpr(self, node, scope);
    }
    // `s.__format__(spec)` of a builtin value (`str.__format__(self, spec)`
    // in enum): `format(s, spec)`.
    if (c.args.len == 1 and std.mem.eql(u8, m.name, "__format__")) {
        if (scope.lookup("format") == null and !self.funcs.contains("format")) {
            const f = try self.arena.create(Node);
            f.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "format" } } };
            const args = try self.arena.alloc(*Node, 2);
            args[0] = m.target;
            args[1] = c.args[0];
            node.data.call = .{ .callee = f, .args = args };
            return try walkExpr(self, node, scope);
        }
    }
    if (c.args.len == 1 and std.mem.eql(u8, m.name, "__getitem__")) {
        node.kind = .index;
        node.data = .{ .index = .{ .target = m.target, .index = c.args[0] } };
        return try walkExpr(self, node, scope);
    }
    return null;
}

/// `Base.m(x, args)` (`super("Base", x)`) with `x` a value of no fixed class
/// or of a built-in type (`C.m(5, 1)`): the function of `Base` run on it
/// when it runs, as Python takes any first argument. (Not a type still
/// unresolved, which a later pass fixes.)
pub fn classFnTakesAny(t: *const Type) bool {
    return switch (t.kind) {
        .dynamic, .int, .float, .bool, .string, .list, .dict, .set, .tuple, .bytes, .bytearray, .range, .slice, .none, .ellipsis, .notimplemented => true,
        else => false,
    };
}

/// `setattr(obj, name, v)` / `delattr(obj, name)` on an object of a class of
/// the program: the setter (for a value of any type) or the deleter of each
/// property of the class the name may be (`lit`, or any when it is known
/// only when the program runs), which the store by name calls (codegen
/// `__zy_setprop_try` / `__zy_delprop_try`).
fn propAccessorsByName(self: *Monomorphizer, ot: *Type, lit: ?[]const u8, setter: bool, line: usize, col: usize) MonoError!void {
    if (!self.classes.contains(ot.class_name)) return;
    var seen = std.StringHashMap(void).init(self.arena);
    for (classes.mro(self, ot.class_name)) |cn| {
        const cnode = self.classes.get(cn) orelse continue;
        for (cnode.data.class_def.methods) |m| {
            const f = m.data.function_def;
            if (lit) |l| if (!std.mem.eql(u8, f.name, l)) continue;
            if (seen.contains(f.name)) continue;
            const acc = if (setter) classes.propertySetter(self, ot.class_name, f.name) else classes.propertyDeleter(self, ot.class_name, f.name);
            const am = acc orelse continue;
            try seen.put(f.name, {});
            if (setter) {
                _ = try classes.specializeMethodNamed(self, ot.class_name, am, ot, &[_]*Type{try self.store.mkDynamic()}, line, col);
            } else _ = try classes.specializeMethodNamed(self, ot.class_name, am, ot, &[_]*Type{}, line, col);
        }
    }
}

/// `Thread(target=t, args=a, kwargs=k)` whose target is not a function of
/// the program, or whose `args`/`kwargs` are not written out: the call
/// becomes `Thread(target=__zy_thread_call, args=(t, a, k))` (the function
/// `Monomorphizer.addThreadCall` adds), so the thread calls `t(*a, **k)` as
/// any call of a value.
fn threadCallThrough(self: *Monomorphizer, node: *Node) std.mem.Allocator.Error!void {
    const c = node.data.call;
    var ti: ?usize = null;
    var args: ?*Node = null;
    var kwargs: ?*Node = null;
    for (c.kwargs, 0..) |kw, i| {
        if (std.mem.eql(u8, kw.name, "target")) ti = i;
        if (std.mem.eql(u8, kw.name, "args")) args = kw.value;
        if (std.mem.eql(u8, kw.name, "kwargs")) kwargs = kw.value;
    }
    // (Positional: `Thread(group, target, name, args, kwargs)`.)
    if (c.args.len > 0) return;
    const t_idx = ti orelse return;
    const t = c.kwargs[t_idx].value;
    const static_target = t.kind == .identifier and self.funcs.contains(self.identBase(t));
    const static_args = args == null or args.?.kind == .tuple;
    var static_kwargs = kwargs == null or kwargs.?.kind == .dict;
    if (kwargs) |k| if (k.kind == .dict) for (k.data.dict.entries) |e| {
        if (e.key.kind != .string_literal) static_kwargs = false;
    };
    if (static_target and static_args and static_kwargs) return;
    const helper = "__zy_thread_call";
    if (!self.funcs.contains(helper)) return;
    const mk = struct {
        fn make(m: *Monomorphizer, like: *Node, data: Node.Data, kind: ast.NodeKind) std.mem.Allocator.Error!*Node {
            const n = try m.arena.create(Node);
            n.* = .{ .kind = kind, .line = like.line, .col = like.col, .file = like.file, .data = data };
            return n;
        }
    };
    const a_node = args orelse try mk.make(self, t, .{ .tuple = .{ .elements = &.{} } }, .tuple);
    const k_node = kwargs orelse try mk.make(self, t, .{ .dict = .{ .entries = &.{} } }, .dict);
    const elems = try self.arena.alloc(*Node, 3);
    elems[0] = t;
    elems[1] = a_node;
    elems[2] = k_node;
    const tup = try mk.make(self, t, .{ .tuple = .{ .elements = elems } }, .tuple);
    const hid = try mk.make(self, t, .{ .identifier = .{ .name = helper } }, .identifier);
    var kws = std.ArrayListUnmanaged(ast.KwArg).empty;
    try kws.append(self.arena, .{ .name = "target", .value = hid });
    try kws.append(self.arena, .{ .name = "args", .value = tup });
    for (c.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "target") or std.mem.eql(u8, kw.name, "args") or std.mem.eql(u8, kw.name, "kwargs")) continue;
        try kws.append(self.arena, kw);
    }
    node.data.call.kwargs = kws.items;
}

/// The arguments a builtin iterates: from `first` on (all of them for
/// `zip`, `map`'s after its function), or only `first`. Null: it iterates
/// none (`max(a, b)` compares its arguments).
fn iterSlots(name: []const u8, nargs: usize) ?struct { first: usize, only_first: bool } {
    const one = [_][]const u8{ "list", "tuple", "set", "frozenset", "sorted", "sum", "any", "all", "enumerate", "iter", "reversed", "dict" };
    for (one) |nm| if (std.mem.eql(u8, nm, name)) return .{ .first = 0, .only_first = true };
    if ((std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) and nargs == 1) return .{ .first = 0, .only_first = true };
    if (std.mem.eql(u8, name, "zip")) return .{ .first = 0, .only_first = false };
    if (std.mem.eql(u8, name, "map")) return .{ .first = 1, .only_first = false };
    if (std.mem.eql(u8, name, "filter")) return .{ .first = 1, .only_first = true };
    if (@import("../collections.zig").which(name)) |w| {
        if (std.mem.eql(u8, w, "defaultdict")) return .{ .first = 1, .only_first = true };
        return .{ .first = 0, .only_first = true };
    }
    return null;
}

/// The Python type name of a value that does not iterate, known when
/// compiling (a number, None, a function, `object()`, an object of a class
/// with neither `__iter__` nor `__getitem__`), or null (codegen asks the
/// same of a `for`: stmt/for_loops.zig `notIterableName`).
pub fn notIterableTypeName(self: *Monomorphizer, t: *Type) ?[]const u8 {
    const no = switch (t.kind) {
        .none, .int, .float, .bool, .func, .closure, .closure_union, .bound => true,
        .instance => !t.is_class_ref and (std.mem.eql(u8, t.class_name, "__ZyObject") or
            (self.classes.contains(t.class_name) and classes.classMethod(self, t.class_name, "__iter__") == null and
                classes.classMethod(self, t.class_name, "__getitem__") == null)),
        else => false,
    };
    if (!no) return null;
    if (t.kind == .instance and !std.mem.eql(u8, t.class_name, "__ZyObject")) return ast.displayName(t.class_name);
    return @import("expr_operators.zig").pyTypeName(t);
}

/// Whether `recv.m(...)` on a builtin value iterates its argument: null
/// not; false only its first, true all of them (`s.union(a, b)`).
fn methodIterates(kind: types.TypeKind, m: []const u8) ?bool {
    const eq = std.mem.eql;
    return switch (kind) {
        .list => if (eq(u8, m, "extend")) false else null,
        .dict => if (eq(u8, m, "update")) false else null,
        .string, .bytes => if (eq(u8, m, "join")) false else null,
        .set => blk: {
            const all = [_][]const u8{ "update", "union", "intersection", "difference", "symmetric_difference", "intersection_update", "difference_update", "symmetric_difference_update", "issubset", "issuperset", "isdisjoint" };
            for (all) |x| if (eq(u8, x, m)) break :blk true;
            break :blk null;
        },
        else => null,
    };
}

/// The special methods a builtin type's value answers by name
/// (`dict.__setitem__(self, k, v)` in a class derived from dict).
fn builtinDunder(m: []const u8) bool {
    const ds = [_][]const u8{ "__setitem__", "__getitem__", "__delitem__", "__len__", "__contains__", "__iter__", "__repr__", "__str__", "__eq__", "__ne__", "__lt__", "__le__", "__gt__", "__ge__", "__hash__", "__add__", "__mul__", "__or__", "__and__" };
    for (ds) |d| if (std.mem.eql(u8, d, m)) return true;
    return false;
}

/// The builtin type a node names: `dict` written as itself or as desugar
/// leaves it (`__zy_builtin_type("dict")`).
fn builtinTypeNamed(n: *Node) ?[]const u8 {
    if (n.kind == .identifier) return n.data.identifier.name;
    if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_builtin_type") and
        n.data.call.args.len == 1 and n.data.call.args[0].kind == .string_literal) return n.data.call.args[0].data.string_literal.value;
    return null;
}

/// Whether the class of the program (or one of its bases) derives from the
/// builtin type `tn` (`class M(dict)`), keeping it in `self.data`.
fn builtinBaseOf(self: *Monomorphizer, class_name: []const u8, tn: []const u8) bool {
    for (classes.mro(self, class_name)) |cn| if (self.classes.get(cn)) |cnode| {
        if (cnode.data.class_def.builtin_base) |bb| if (std.mem.eql(u8, bb, tn)) return true;
    };
    return false;
}

/// The methods of `object` that every class inherits (rt_dynmeth.zig
/// `__zy_object_method`).
fn objectMethod(name: []const u8) bool {
    for ([_][]const u8{ "__eq__", "__ne__", "__lt__", "__le__", "__gt__", "__ge__", "__repr__", "__str__", "__hash__", "__format__", "__init__", "__getattribute__", "__setattr__", "__delattr__", "__getstate__" }) |m| {
        if (std.mem.eql(u8, m, name)) return true;
    }
    return false;
}

/// The TypeError text of `xs.sort(...)` / `sorted(...)` (`who`) called with
/// arguments they do not take (CPython's: positionals, then keywords other
/// than `key` and `reverse`), or null.
fn sortArgsError(self: *Monomorphizer, c: ast.Call, who: []const u8) MonoError!?[]const u8 {
    if (c.star_args != null or c.star_kwargs != null) return null;
    const sorted = std.mem.eql(u8, who, "sorted");
    if (sorted and c.args.len != 1) return try std.fmt.allocPrint(self.arena, "sorted expected 1 argument, got {d}", .{c.args.len});
    if (!sorted and c.args.len != 0) return "sort() takes no positional arguments";
    for (c.kwargs) |kw| if (!std.mem.eql(u8, kw.name, "key") and !std.mem.eql(u8, kw.name, "reverse"))
        return try std.fmt.allocPrint(self.arena, "sort() got an unexpected keyword argument '{s}'", .{kw.name});
    return null;
}

/// Whether `object` has the attribute `name` (`dir(object)`).
fn objectHas(name: []const u8) bool {
    const ns = @import("../../codegen/builtin_dir.zig").names("object") orelse return false;
    for (ns) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Whether the generator function `name` (a generator expression made a
/// function, genexps.zig) only passes on what it iterates: `for v in it:
/// yield v`.
fn identityGenexp(self: *Monomorphizer, name: []const u8) bool {
    const f = self.funcs.get(name) orelse return false;
    const fd = f.data.function_def;
    if (fd.params.len != 1 or fd.body.len != 1 or fd.body[0].kind != .for_stmt) return false;
    const fs = fd.body[0].data.for_stmt;
    if (fs.iter.kind != .identifier or !std.mem.eql(u8, fs.iter.data.identifier.name, fd.params[0].name)) return false;
    if (fs.body.len != 1 or fs.body[0].kind != .expr_stmt) return false;
    const y = fs.body[0].data.expr_stmt.expr;
    if (y.kind != .yield_expr or y.data.yield_expr.is_from) return false;
    const v = y.data.yield_expr.value orelse return false;
    return v.kind == .identifier and std.mem.eql(u8, v.data.identifier.name, fs.var_name);
}
