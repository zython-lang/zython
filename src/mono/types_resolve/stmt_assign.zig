//! Types of assignment statements: `x = v` (rebinding, widening to
//! optional or dynamic, empty literals that get their type later, fields
//! and class variables), `x += v`, tuple unpacking and `del`.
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
const powNonNegExpr = @import("expr_operators.zig").powNonNegExpr;
const exprUnsignedBits = @import("expr_operators.zig").exprUnsignedBits;
const numericDunder = @import("expr_operators.zig").numericDunder;
const comparisonDunder = @import("expr_operators.zig").comparisonDunder;
const reflectedDunder = @import("expr_operators.zig").reflectedDunder;
const classVarType = @import("expr_names_members.zig").classVarType;
const optPayload = @import("expr_names_members.zig").optPayload;
const unwrapOptNode = @import("expr_names_members.zig").unwrapOptNode;
const optArgMsg = @import("expr_names_members.zig").optArgMsg;
const binOpSymbol = @import("expr_operators.zig").binOpSymbol;
const pyTypeName = @import("expr_operators.zig").pyTypeName;
const classVarMap = @import("expr_names_members.zig").classVarMap;
const exposeToC = @import("expr_calls.zig").exposeToC;
const dynObjMethod = @import("expr_calls.zig").dynObjMethod;
const iterOver = @import("expr_containers.zig").iterOver;
const methodRetFor = @import("expr_calls.zig").methodRetFor;
const methodRet = @import("expr_calls.zig").methodRet;
const specializeTruthy = @import("expr_calls.zig").specializeTruthy;
const hasOptionalParams = @import("expr_calls.zig").hasOptionalParams;
const hasVariadicParams = @import("expr_calls.zig").hasVariadicParams;
const buildVariadicArgTypes = @import("expr_calls.zig").buildVariadicArgTypes;
const walkStmt = @import("../types_resolve.zig").walkStmt;
const walkReturnStmt = @import("stmt_control.zig").walkReturnStmt;
const walkIfStmt = @import("stmt_control.zig").walkIfStmt;
const walkWhileStmt = @import("stmt_control.zig").walkWhileStmt;
const walkForStmt = @import("stmt_control.zig").walkForStmt;
const walkNestedDefStmt = @import("stmt_control.zig").walkNestedDefStmt;
const walkTryStmt = @import("stmt_control.zig").walkTryStmt;
const walkMatchStmt = @import("stmt_control.zig").walkMatchStmt;
const walkWithStmt = @import("stmt_control.zig").walkWithStmt;
const methodArgTypes = @import("expr_calls.zig").methodArgTypes;
const ParamCtx = @import("expr_calls.zig").ParamCtx;
const ArrCtx = @import("expr_calls.zig").ArrCtx;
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
const walkCallExpr = @import("expr_calls.zig").walkCallExpr;
const walkYieldExpr = @import("expr_names_members.zig").walkYieldExpr;
const walkIfExpr = @import("expr_operators.zig").walkIfExpr;
const stringMethodReturn = @import("expr_calls.zig").stringMethodReturn;
const iterElemMono = @import("expr_containers.zig").iterElemMono;
const iterObjElem = @import("expr_containers.zig").iterObjElem;
const resolveClosureCall = @import("expr_calls.zig").resolveClosureCall;
const isSuperCall = @import("expr_calls.zig").isSuperCall;
const walkDictIterFor = @import("stmt_control.zig").walkDictIterFor;
const isUnresolvedNone = @import("empty_literals.zig").isUnresolvedNone;
const isEmptyCollLiteral = @import("empty_literals.zig").isEmptyCollLiteral;
const type_rules = @import("type_rules.zig");
const widensToOptional = @import("type_rules.zig").widensToOptional;
const fieldConflict = @import("type_rules.zig").fieldConflict;
const typeHasHole = @import("type_rules.zig").typeHasHole;
const specializeNamedKey = @import("expr_calls.zig").specializeNamedKey;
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
const markFnBoxedNode = @import("function_values.zig").markFnBoxedNode;
const markFnBoxedVar = @import("function_values.zig").markFnBoxedVar;
const holdsFunction = @import("function_values.zig").holdsFunction;
const callTakesFnValues = @import("function_values.zig").callTakesFnValues;
const collectIn = @import("function_values.zig").collectIn;
const collectFnValues = @import("function_values.zig").collectFnValues;
const fnArityOk = @import("function_values.zig").fnArityOk;
const fnFlowOf = @import("function_values.zig").fnFlowOf;
const recordFnFlow = @import("function_values.zig").recordFnFlow;
const callFuncValue = @import("function_values.zig").callFuncValue;
const callbackParamType = @import("function_values.zig").callbackParamType;
const specializeCallbacks = @import("function_values.zig").specializeCallbacks;

/// `.assign` in `walkStmt`.
/// A method of a built-in container used as a value (`d.setdefault`,
/// `xs.append`): rewritten in place as a lambda that calls it.
pub fn boundContainerMethod(self: *Monomorphizer, v: *Node, scope: *Scope) MonoError!void {
    if (v.kind != .member) return;
    const mname = v.data.member.name;
    const Ar = struct { name: []const u8, req: u8, opt: u8 };
    const table = [_]Ar{
        .{ .name = "setdefault", .req = 1, .opt = 1 }, .{ .name = "get", .req = 1, .opt = 1 },
        .{ .name = "append", .req = 1, .opt = 0 },     .{ .name = "add", .req = 1, .opt = 0 },
        .{ .name = "extend", .req = 1, .opt = 0 },     .{ .name = "update", .req = 1, .opt = 0 },
        .{ .name = "remove", .req = 1, .opt = 0 },     .{ .name = "discard", .req = 1, .opt = 0 },
        .{ .name = "index", .req = 1, .opt = 0 },      .{ .name = "count", .req = 1, .opt = 0 },
        .{ .name = "keys", .req = 0, .opt = 0 },       .{ .name = "values", .req = 0, .opt = 0 },
        .{ .name = "items", .req = 0, .opt = 0 },      .{ .name = "copy", .req = 0, .opt = 0 },
        .{ .name = "clear", .req = 0, .opt = 0 },
    };
    // A file's (`detect_encoding(f.readline)`).
    const file_table = [_]Ar{
        .{ .name = "readline", .req = 0, .opt = 1 }, .{ .name = "read", .req = 0, .opt = 1 },
        .{ .name = "readlines", .req = 0, .opt = 1 }, .{ .name = "write", .req = 1, .opt = 0 },
        .{ .name = "close", .req = 0, .opt = 0 },     .{ .name = "flush", .req = 0, .opt = 0 },
    };
    const rt = walkExpr(self, v.data.member.target, scope) catch return;
    const is_file = rt.kind == .instance and !rt.is_class_ref and (std.mem.eql(u8, rt.class_name, "__ZyFile") or std.mem.eql(u8, rt.class_name, "__ZyFileB"));
    var spec: ?Ar = null;
    for (if (is_file) file_table[0..] else table[0..]) |t| if (std.mem.eql(u8, t.name, mname)) {
        spec = t;
    };
    const sp = spec orelse return;
    if (rt.kind != .dict and rt.kind != .list and rt.kind != .set and !is_file) return;
    const n = sp.req + sp.opt;
    const ps = try self.arena.alloc(ast.Param, n);
    const args = try self.arena.alloc(*Node, n);
    const names = [_][]const u8{ "__zy_bm0", "__zy_bm1" };
    for (0..n) |i| {
        ps[i] = .{ .name = names[i] };
        if (i >= sp.req) {
            // (A file's `size` defaults to -1: a text file's takes no None.)
            const nn = try self.arena.create(Node);
            nn.* = if (is_file)
                .{ .kind = .int_literal, .line = v.line, .col = v.col, .file = v.file, .data = .{ .int_literal = .{ .text = "-1", .value = -1 } } }
            else
                .{ .kind = .none_literal, .line = v.line, .col = v.col, .file = v.file, .data = .{ .none_literal = {} } };
            ps[i].default = nn;
        }
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = v.line, .col = v.col, .file = v.file, .data = .{ .identifier = .{ .name = names[i] } } };
        args[i] = id;
    }
    const callee = try self.arena.create(Node);
    callee.* = v.*;
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = v.line, .col = v.col, .file = v.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    v.* = .{ .kind = .lambda_expr, .line = v.line, .col = v.col, .file = v.file, .data = .{ .lambda_expr = .{ .params = ps, .body = call } } };
}

pub fn walkAssignStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    node.rebinds = false;
    // `sys.stdout = obj`: printing calls `obj.write` by name.
    {
        const aa = node.data.assign;
        const tname: ?[]const u8 = if (aa.target_node) |tn| (if (tn.kind == .identifier) tn.data.identifier.name else null) else aa.target;
        if (tname) |tnm| if (std.mem.eql(u8, tnm, "__zy_sys_stdout") or std.mem.eql(u8, tnm, "__zy_sys_stderr")) {
            try self.bound_names.put(self.arena, "write", {});
            try self.bound_names.put(self.arena, "flush", {});
            self.stream_redirect = true;
            try self.noteEffectEscape();
        };
    }
    const a = &node.data.assign;
    // `obj.m = v` with `m` a method of the object's class and no field of that
    // name: Python keeps `v` in the object's own dict, where it hides the
    // method for that object (`file.writable = lambda: True`): a store by
    // name, and calls of `m` on such objects read it first (`methShadowed`).
    if (a.target_node) |tn| if (tn.kind == .member and a.extra_targets.len == 0) {
        const ot0 = try walkExpr(self, tn.data.member.target, scope);
        const ot = if (ot0.kind == .optional and ot0.elem != null) ot0.elem.? else ot0;
        const nm = tn.data.member.name;
        // (On a value of no fixed type, any object whose class has such a
        // method may be the one: its attribute is read first too, `*`.)
        if (ot.kind == .dynamic and !std.mem.startsWith(u8, nm, "__") and !self.shadowed_meths.contains(try std.fmt.allocPrint(self.arena, "*\x00{s}", .{nm}))) {
            var cit = self.classes.keyIterator();
            while (cit.next()) |cn| if (classes.classMethod(self, cn.*, nm) != null) {
                try self.shadowed_meths.put(self.arena, try std.fmt.allocPrint(self.arena, "*\x00{s}", .{nm}), {});
                try self.bound_names.put(self.arena, nm, {});
                break;
            };
        }
        if (ot.kind == .instance and !ot.is_class_ref and self.classes.contains(ot.class_name) and !std.mem.startsWith(u8, nm, "__") and
            classes.classMethod(self, ot.class_name, nm) != null and classes.fieldType(self, ot.class_name, nm) == null and
            classes.classMethod(self, ot.class_name, "__setattr__") == null and hasInstanceDict(self, ot.class_name))
        {
            try self.shadowed_meths.put(self.arena, try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ ot.class_name, nm }), {});
            // (Read by name where it is called, `__zy_attr_get`: the method
            // too, on the objects that do not hide it.)
            try self.bound_names.put(self.arena, nm, {});
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "setattr" } } };
            const lit = try self.arena.create(Node);
            lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = nm } } };
            const args = try self.arena.alloc(*Node, 3);
            args[0] = tn.data.member.target;
            args[1] = lit;
            args[2] = a.value;
            const call = try self.arena.create(Node);
            call.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
            node.* = .{ .kind = .expr_stmt, .line = node.line, .col = node.col, .file = node.file, .data = .{ .expr_stmt = .{ .expr = call } } };
            _ = try walkExpr(self, call, scope);
            return null;
        }
    };
    // `self.f = d.setdefault` (a method of a built-in container kept in an
    // attribute): `lambda k, v=None: d.setdefault(k, v)`.
    if (a.target_node) |tn| if (tn.kind == .member) if (a.value.kind == .member) {
        try boundContainerMethod(self, a.value, scope);
    };
    var vt = try walkExpr(self, a.value, scope);
    // A dict used as a record (`record_dicts`): what each key is given.
    {
        const rd = @import("../record_dicts.zig");
        if (a.target_node == null and rd.literalKeyed(a.value) and try rd.isRecord(self, a.target)) {
            for (a.value.data.dict.entries) |e| if (e.value.type_id != 0)
                try rd.storeKey(self, a.target, e.key.data.string_literal.value, self.store.types.items[e.value.type_id - 1]);
        } else if (a.target_node) |tn| if (tn.kind == .index and tn.data.index.target.kind == .identifier and tn.data.index.index.kind == .string_literal and
            try rd.isRecord(self, tn.data.index.target.data.identifier.name))
        {
            try rd.storeKey(self, tn.data.index.target.data.identifier.name, tn.data.index.index.data.string_literal.value, vt);
        };
    }
    // What a call that returns nothing gives is None (a variable of none).
    if (vt.kind == .void and a.target_node == null) vt = try self.store.mkNone();
    // A function value (or optional/container holding one) kept in an
    // attribute: it may be called through a dynamic value, by name.
    if (a.target_node != null and (vt.kind == .func or holdsFunction(self, a.value))) try markFnBoxedNode(self, a.value);
    // `p.handler = func`: a function kept in an attribute is called through
    // it by name (`__zy_fn_dyncall`), so it goes in the table.
    if (a.target_node) |tn| if (tn.kind == .member and fnNameOf(self, a.value) != null and scope.lookup(a.value.data.identifier.name) == null) {
        try markFnValue(self, a.value);
        try markFnBoxedNode(self, a.value);
    };
    // Chained assignment (`a = b = value`): bind each extra identifier
    // target to the value type, and resolve expression targets.
    for (a.extra_targets) |tgt| {
        if (tgt.kind == .identifier) {
            const nm = tgt.data.identifier.name;
            if (scope.vars.get(nm) == null) {
                try scope.vars.put(nm, .{ .ty = vt });
            }
            if ((self.module_scope != null and scope == self.module_scope.?) or declaredGlobal(self, self.cur_body, nm)) {
                try self.noteGlobalWrite(nm);
            }
            tgt.type_id = self.tid(vt);
        } else {
            _ = try walkExpr(self, tgt, scope);
        }
    }
    // Attribute/index assignment target (self.x = v, a[i] = v).
    if (a.target_node) |tn| {
        // Writing to a module global container (`G[k] = v` / `G[a:b] = v`) is
        // a write to `G`, not a read of `G` (suppress read recording on that
        // identifier node while keeping key/slice-bound reads intact).
        const saved_wit = self.write_index_target;
        if (tn.kind == .index and tn.data.index.target.kind == .identifier) {
            const gn = tn.data.index.target.data.identifier.name;
            if (self.module_names.contains(gn) and self.isModuleOwner(scope.owner(gn))) {
                try self.noteGlobalWrite(gn);
                self.write_index_target = tn.data.index.target;
            }
        } else if (tn.kind == .slice and tn.data.slice.target.kind == .identifier) {
            const gn = tn.data.slice.target.data.identifier.name;
            if (self.module_names.contains(gn) and self.isModuleOwner(scope.owner(gn))) {
                try self.noteGlobalWrite(gn);
                self.write_index_target = tn.data.slice.target;
            }
        }
        defer self.write_index_target = saved_wit;
        // `c[k] = v` on a list or a dict: the container's key and item
        // types are type variables until something goes in (`d = {}`), and
        // this store binds them; a value of another type than the items
        // widens them (as a literal with both would), for the variable or
        // the field that holds the container.
        // `d[k] = d` / `xs[i] = xs`: a container that holds itself has
        // items of no fixed type (its own would be endless), each the very
        // object.
        if (tn.kind == .index and tn.data.index.target.kind == .identifier and a.value.kind == .identifier and
            std.mem.eql(u8, tn.data.index.target.data.identifier.name, a.value.data.identifier.name))
        {
            const ct = try walkExpr(self, tn.data.index.target, scope);
            if (ct.kind == .dict or ct.kind == .list) {
                const dyn = try self.store.mkDynamic();
                if (ct.elem) |e| {
                    if (typeHasHole(e)) _ = @import("type_rules.zig").bindHoles(e, dyn) else if (e.kind != .dynamic) ct.elem = dyn;
                } else ct.elem = dyn;
            }
        }
        if (tn.kind == .index) try storeIntoContainer(self, tn, vt, scope);
        // @property setter: `obj.prop = value` where `prop` has a
        // `@prop.setter`. Specialize the setter (self + value) so
        // codegen can emit it (the one for this value, `Node.target` of the
        // store's target), instead of treating it as a plain field write.
        if (tn.kind == .member) {
            const recv_ty = try walkExpr(self, tn.data.member.target, scope);
            const recv_u = if (recv_ty.kind == .optional and recv_ty.elem != null) recv_ty.elem.? else recv_ty;
            if (recv_u.kind == .instance or recv_u.kind == .dynamic or recv_u.kind == .unknown) {
                try @import("function_values.zig").recordAttrFlow(self, if (recv_u.kind == .instance and self.classes.contains(recv_u.class_name)) recv_u.class_name else null, tn.data.member.name, a.value, vt);
            }
            if (recv_u.kind == .dynamic or (recv_u.kind == .instance and recv_u.is_class_ref)) {
                try self.noteEffectEscape();
            } else if (recv_u.kind == .instance) {
                const is_self_init = blk: {
                    if (tn.data.member.target.kind != .identifier) break :blk false;
                    const tname = tn.data.member.target.data.identifier.name;
                    const cd = self.cur_def orelse break :blk false;
                    if (cd.kind != .function_def) break :blk false;
                    const fnm = cd.data.function_def.name;
                    if (std.mem.eql(u8, fnm, "__init__")) {
                        break :blk cd.data.function_def.params.len > 0 and std.mem.eql(u8, tname, cd.data.function_def.params[0].name);
                    }
                    if (std.mem.eql(u8, fnm, "__new__") or std.mem.eql(u8, fnm, "zy__new") or std.mem.startsWith(u8, fnm, "zy__make_")) {
                        if (std.mem.eql(u8, tname, "self") or std.mem.eql(u8, tname, "__zy_o")) break :blk true;
                    }
                    break :blk false;
                };
                if (!is_self_init) try self.noteEffectEscape();
            }
            // `f.x = v` on a nested def, lambda, or closure union: made with its dict.
            try self.markClosureFattr(recv_ty);
            // On a dynamic value: the `__setattr__` of its class, when it has
            // one, called by name when it runs (`__zy_setattr_try`).
            if (recv_ty.kind == .dynamic and !a.raw_attr) try @import("expr_calls.zig").dynDunder(self, "__setattr__", 2, node.line, node.col);
            // On a dynamic value: whichever object it is, its field holds
            // the value too (`lane.busy = c`, `busy` first None).
            if (recv_ty.kind == .dynamic) {
                var names = std.ArrayList([]const u8).empty;
                var cit = self.class_fields.iterator();
                while (cit.next()) |e| if (e.value_ptr.*.get(tn.data.member.name) != null) try names.append(self.arena, e.key_ptr.*);
                for (names.items) |cn| try storeIntoFields(self, cn, tn.data.member.name, vt);
                // Or its class's property setter of that name, called by
                // name when it runs (`__zy_setattr`): the version of a value
                // of any type.
                var setters = std.ArrayList([]const u8).empty;
                var kit = self.classes.keyIterator();
                while (kit.next()) |cn| if (classes.propertySetter(self, cn.*, tn.data.member.name) != null) try setters.append(self.arena, cn.*);
                for (setters.items) |cn| {
                    const sm = classes.propertySetter(self, cn, tn.data.member.name).?;
                    _ = try classes.specializeMethodNamed(self, cn, sm, try self.store.mkInstance(cn), &[_]*Type{try self.store.mkDynamic()}, node.line, node.col);
                }
            }
            if (recv_ty.kind == .instance) {
                if (classes.propertySetter(self, recv_ty.class_name, tn.data.member.name)) |sm| {
                    tn.target = try classes.specializeMethodNamed(self, recv_ty.class_name, sm, recv_ty, &[_]*Type{vt}, node.line, node.col);
                    node.type_id = self.tid(vt);
                    return null;
                }
            }
            // On an object of a hierarchy: the setter of each class of it
            // that has one (codegen's `polyPropertyStore` calls the one of
            // the object's class).
            if (recv_ty.kind == .instance and recv_ty.is_polymorphic and !recv_ty.is_class_ref) {
                for (self.polySubclasses(recv_ty.class_name)) |sub| {
                    if (classes.propertySetter(self, sub, tn.data.member.name)) |sm| {
                        const st = try self.store.mkInstance(sub);
                        _ = try classes.specializeMethodNamed(self, sub, sm, st, &[_]*Type{vt}, node.line, node.col);
                    }
                }
            }
        }
        // `xs[a:b] = ['x']` on a list of ints: from here the list holds
        // values of both types (dynamic), like a mixed `append`.
        // (Also `xs[slice(a, b)] = [...]`, with a slice object.)
        const slice_obj = tn.kind == .index and tn.data.index.target.kind == .identifier and
            (try walkExpr(self, tn.data.index.index, scope)).kind == .slice;
        if (((tn.kind == .slice and tn.data.slice.target.kind == .identifier) or slice_obj) and vt.kind == .list and vt.elem != null) {
            const sl_target = if (slice_obj) tn.data.index.target else tn.data.slice.target;
            const nm = sl_target.data.identifier.name;
            if (scope.owner(nm)) |ow| if (ow.vars.getPtr(nm)) |vi| {
                if (vi.ty.kind == .list and vi.ty.elem != null and vi.ty.elem.?.kind != .dynamic and vi.ty.elem.?.kind != .unknown and
                    vt.elem.?.kind != .unknown and !vt.elem.?.eql(vi.ty.elem.?))
                {
                    const widened = try self.store.mkList(try self.store.mkDynamic());
                    vi.ty = widened;
                    sl_target.type_id = self.tid(widened);
                    try self.noteVarType(nm, widened);
                }
            };
        }
        // `obj[a:b] = v` on an object with `__setitem__`: the key is
        // `slice(a, b, step)`, as in Python.
        if (tn.kind == .slice) {
            const st = writeTarget(try walkExpr(self, tn.data.slice.target, scope));
            if (st.kind == .instance and !st.is_class_ref and classes.classMethod(self, st.class_name, "__setitem__") != null) try sliceAsKey(self, tn);
        }
        // Instance __setitem__ overload: `obj[key] = value` where the
        // target is a class instance defining __setitem__. Specialize
        // it (self + key + value) so codegen emits Class___setitem__.
        if (tn.kind == .index) {
            const recv_ty = writeTarget(try walkExpr(self, tn.data.index.target, scope));
            const key_ty = try walkExpr(self, tn.data.index.index, scope);
            if (recv_ty.kind == .dynamic) try @import("expr_calls.zig").dynDunder(self, "__setitem__", 2, node.line, node.col);
            if (recv_ty.kind == .instance) {
                if (classes.classMethod(self, recv_ty.class_name, "__setitem__")) |sm| {
                    tn.target = try classes.specializeOnReceiver(self, recv_ty.class_name, sm, recv_ty, &[_]*Type{ key_ty, vt }, node.line, node.col);
                    node.type_id = self.tid(vt);
                    return null;
                }
            }
        }
        // Record field type if it is `self.NAME = value`.
        if (tn.kind == .member and tn.data.member.target.kind == .identifier and
            std.mem.eql(u8, tn.data.member.target.data.identifier.name, "self"))
        {
            // Una anotación en el atributo manda sobre lo que diga el
            // valor: `self.chars: list[str] = []` existe precisamente
            // para cerrar un campo que se inicializa vacío y cuyo uso
            // está en otros métodos.
            var annotated_field = false;
            // A class stored in a field: the class object (a value; a
            // class of the compiled code is fixed, the field is not).
            if (vt.kind == .instance and vt.is_class_ref) vt = try self.store.mkDynamic();
            // (A machine type; a Python type is the value's type when it holds
            // it as it is, joined with what the field holds: `annotStorage`.)
            if (a.type_annot) |an| {
                if (try self.annotStorage(an, vt)) |annotated| {
                    if (!typeHasHole(annotated)) {
                        vt = annotated;
                        if (valueAdoptsAnnotation(a.value)) a.value.type_id = self.tid(annotated);
                        annotated_field = types.annotationIsMachine(an);
                    }
                }
            }
            if (scope.vars.get("self")) |sv| {
                if (sv.ty.kind == .instance) {
                    if (self.class_fields.get(sv.ty.class_name)) |fm| {
                        // Una anotación es una decisión, no una
                        // inferencia: manda aunque el campo ya tenga
                        // tipo. `self.x: f32 = x` con un parámetro
                        // `f64` existe justo para estrechar el campo.
                        if (annotated_field) {
                            try fm.put(tn.data.member.name, vt);
                        } else if (fm.get(tn.data.member.name)) |cur| {
                            try joinField(self, fm, tn.data.member.name, cur, vt);
                        } else {
                            try fm.put(tn.data.member.name, vt);
                        }
                    }
                    // También en la clase que define el método: un
                    // `__init__` heredado se ejecuta con `self` de la
                    // subclase, así que el campo se apuntaba solo allí
                    // y la clase base quedaba sin él aunque su propio
                    // código lo use.
                    if (self.cur_method_class) |owner| {
                        if (!std.mem.eql(u8, owner, sv.ty.class_name)) {
                            if (self.class_fields.get(owner)) |ofm| {
                                if (ofm.get(tn.data.member.name) == null) {
                                    try ofm.put(tn.data.member.name, vt);
                                }
                            }
                        }
                    }
                }
            }
        }
        // `obj.campo = valor` sobre un campo que se inicializó a
        // `None`: ensancharlo a `?T`. Es lo que hace falta para una
        // estructura recursiva (`self.sig = None` y después
        // `a.sig = b`, un árbol con `izq`/`der`): sin esto el campo se
        // queda en `?void` y la asignación no compila.
        if (tn.kind == .member) {
            const owner_raw = try walkExpr(self, tn.data.member.target, scope);
            // El dueño puede ser opcional: dentro de `insertar(raiz, v)`
            // el parámetro es `?*Nodo`, y `raiz.izq = ...` sigue siendo
            // una escritura en un campo de `Nodo`.
            const owner_ty = if (owner_raw.kind == .optional and owner_raw.elem != null)
                owner_raw.elem.?
            else
                owner_raw;
            // `obj.x = v` with `x` a class attribute (of its class or a base)
            // the object has no field for: Python stores it in the object's
            // own dict, where it shadows the class's for that object alone.
            // The object gets a field of that name, born unset
            // (`unset_fields`), read through to the class's while it is
            // (`__zy_fread_or`); the class's stays as it is.
            if (vt.kind != .unknown and ownsClassAttr(self, owner_ty, tn.data.member.name) and
                classes.fieldType(self, owner_ty.class_name, tn.data.member.name) == null)
            {
                if (self.class_fields.get(owner_ty.class_name)) |fm| {
                    try fm.put(tn.data.member.name, vt);
                    if (classVarType(self, owner_ty.class_name, tn.data.member.name)) |cvt| try joinField(self, fm, tn.data.member.name, vt, cvt);
                }
            }
            if (owner_ty.kind == .instance and !isUnresolvedNone(vt) and
                vt.kind != .unknown and vt.kind != .none)
            {
                // `C.last = obj` on a class variable that started as
                // `None`: it holds `Optional[obj's type]`.
                const own_field = !owner_ty.is_class_ref and if (self.class_fields.get(owner_ty.class_name)) |fm| fm.contains(tn.data.member.name) else false;
                // `Sub.x = v` with `x` a variable of a base, not of `Sub`:
                // Python gives `Sub` one of its own (its namespace, as any
                // name it does not declare), and the base's stays as it is.
                // (A read of `x` through the classes of the base's MRO is
                // typed by the base's variable: it holds that value too.)
                const to_ns = owner_ty.is_class_ref and self.classes.contains(owner_ty.class_name) and
                    !(if (self.class_vars.get(owner_ty.class_name)) |cvm| cvm.contains(tn.data.member.name) else false) and
                    classVarMap(self, owner_ty.class_name, tn.data.member.name) != null;
                if (to_ns) try self.class_ns_names.put(self.arena, tn.data.member.name, {});
                // Dynamic class mutation tracking (`C.m = fn/lambda/descriptor/val`):
                // track any method override, new class attr, subclass override, or
                // callable/descriptor replacement of a class var; keep value boxed so
                // functions/lambdas/closures get full `__zy_dyncall` and never prune.
                if (owner_ty.is_class_ref and self.classes.contains(owner_ty.class_name)) {
                    const mname = tn.data.member.name;
                    const own_cvar = if (self.class_vars.get(owner_ty.class_name)) |cvm| cvm.contains(mname) else false;
                    const is_meth = classes.classMethod(self, owner_ty.class_name, mname) != null;
                    const is_callable_or_dyn = vt.kind == .closure or vt.kind == .closure_union or vt.kind == .func or vt.kind == .dynamic or
                        (vt.kind == .instance and !vt.is_class_ref and (classes.classMethod(self, vt.class_name, "__get__") != null or classes.classMethod(self, vt.class_name, "__set__") != null or classes.classMethod(self, vt.class_name, "__delete__") != null));
                    if (is_meth or !own_cvar or is_callable_or_dyn) {
                        try self.noteClassAttrMutated(owner_ty.class_name, mname);
                        if (self.isDataDescrValue(a.value, vt, true) or classes.isProperty(self, owner_ty.class_name, mname)) {
                            try self.noteDataDescrMutated(owner_ty.class_name, mname);
                        }
                        try @import("function_values.zig").markFnBoxedNode(self, a.value);
                        try self.exposeDynamicValueClass(vt, node.line, node.col);
                    }
                }
                // Instance-level method shadowing (`a.f = lambda: ...` outside class):
                // track so method calls on `A` check instance `__ZyXattr` first.
                if (!owner_ty.is_class_ref and self.classes.contains(owner_ty.class_name)) {
                    const mname = tn.data.member.name;
                    if (classes.classMethod(self, owner_ty.class_name, mname) != null and !classes.isProperty(self, owner_ty.class_name, mname)) {
                        try self.noteInstAttrMutated(owner_ty.class_name, mname);
                        try @import("function_values.zig").markFnBoxedNode(self, a.value);
                        try self.exposeDynamicValueClass(vt, node.line, node.col);
                    }
                }
                if (!own_field) if (classVarMap(self, owner_ty.class_name, tn.data.member.name)) |cvm| {
                    if (cvm.get(tn.data.member.name)) |cur| if (isUnresolvedNone(cur)) {
                        const opt = if (vt.kind == .optional) vt else try self.store.mkOptional(vt);
                        try cvm.put(tn.data.member.name, opt);
                    } else {
                        // Any other value: the variable holds both, as a
                        // field does (a dynamic value makes it dynamic, so
                        // a container it holds is the same one).
                        try joinField(self, cvm, tn.data.member.name, cur, vt);
                    };
                };
                if (self.class_fields.get(owner_ty.class_name)) |fm| {
                    // `obj.new = v` on a class with its own `__setattr__`:
                    // what it stores (through `object.__setattr__`) is a
                    // field whose value that method decides.
                    if (!owner_ty.is_class_ref and fm.get(tn.data.member.name) == null and
                        classes.classMethod(self, owner_ty.class_name, "__setattr__") != null and
                        classes.fieldType(self, owner_ty.class_name, tn.data.member.name) == null)
                    {
                        try fm.put(tn.data.member.name, try self.store.mkDynamic());
                    }
                    if (fm.get(tn.data.member.name)) |cur| try joinField(self, fm, tn.data.member.name, cur, vt);
                    // A class attribute of that name behind the field: what
                    // an object reads while it has not stored it yet (codegen
                    // `__zy_fread_or`), so the field holds either.
                    if (!owner_ty.is_class_ref) if (fm.get(tn.data.member.name)) |cur| if (classVarType(self, owner_ty.class_name, tn.data.member.name)) |cvt|
                        if (!isUnresolvedNone(cvt) or cur.kind != .optional) try joinField(self, fm, tn.data.member.name, cur, cvt);
                }
            }
            // `obj.campo = None` (or a name that only holds None) on a field
            // of another type: the field holds either, `Optional[T]`.
            if (owner_ty.kind == .instance and !owner_ty.is_class_ref and isUnresolvedNone(vt)) {
                if (self.class_fields.get(owner_ty.class_name)) |fm| if (fm.get(tn.data.member.name)) |cur|
                    if (!isUnresolvedNone(cur)) try joinField(self, fm, tn.data.member.name, cur, vt);
            }
            // Also track `C.attr = None` (or `C.attr = <unknown>` on pass 1) on
            // methods / non-class-var attributes so mutation is recorded even
            // when the assigned value is None or unresolved on an early pass.
            if (owner_ty.kind == .instance and owner_ty.is_class_ref and self.classes.contains(owner_ty.class_name)) {
                const mname = tn.data.member.name;
                const own_cvar = if (self.class_vars.get(owner_ty.class_name)) |cvm| cvm.contains(mname) else false;
                if (!own_cvar or classes.classMethod(self, owner_ty.class_name, mname) != null) {
                    try self.noteClassAttrMutated(owner_ty.class_name, mname);
                    try @import("function_values.zig").markFnBoxedNode(self, a.value);
                }
            }
            if (owner_ty.kind == .instance and !owner_ty.is_class_ref and self.classes.contains(owner_ty.class_name)) {
                const mname = tn.data.member.name;
                if (classes.classMethod(self, owner_ty.class_name, mname) != null and !classes.isProperty(self, owner_ty.class_name, mname)) {
                    try self.noteInstAttrMutated(owner_ty.class_name, mname);
                    try @import("function_values.zig").markFnBoxedNode(self, a.value);
                }
            }
        }
        // `obj[k] = v` on an object whose class has no `__setitem__`, or on
        // a tuple, str, bytes, number, None, range or set: Python's
        // TypeError when it runs (the target is no read).
        if (tn.kind == .index) {
            const rt = try walkExpr(self, tn.data.index.target, scope);
            const no_setitem: ?[]const u8 = if (rt.kind == .instance and !rt.is_class_ref and self.classes.contains(rt.class_name) and
                classes.classMethod(self, rt.class_name, "__setitem__") == null)
                ast.displayName(rt.class_name)
            else if (rt.kind == .tuple or (rt.kind == .list and rt.var_tuple) or rt.kind == .string or rt.kind == .bytes or
                rt.kind == .int or rt.kind == .float or rt.kind == .bool or rt.kind == .none or rt.kind == .range or rt.kind == .set)
                @import("expr_operators.zig").pyTypeName(rt)
            else
                null;
            if (no_setitem) |tname| {
                _ = try walkExpr(self, tn.data.index.index, scope);
                if (self.unknown_dynamic) {
                    const call = try self.arena.create(Node);
                    call.* = node.*;
                    node.* = .{ .kind = .expr_stmt, .line = call.line, .col = call.col, .file = call.file, .data = .{ .expr_stmt = .{ .expr = call } } };
                    _ = try @import("expr_containers.zig").runtimeTypeError(self, call, scope, try std.fmt.allocPrint(self.arena, "'{s}' object does not support item assignment", .{tname}));
                }
                return null;
            }
        }
        const saved_store = self.store_target;
        self.store_target = tn;
        defer self.store_target = saved_store;
        _ = try walkExpr(self, tn, scope);
        node.type_id = self.tid(vt);
        return null;
    }
    // Una anotación explícita manda sobre lo que infiera el valor.
    // `verts: list[f32] = [...]` existe precisamente para fijar el
    // ancho de los elementos: un literal de floats se infiere
    // `f64`, y una lista que va a cruzar a C como `[*]f32` tiene
    // que estar construida con ese ancho desde el principio, no
    // convertida al pasarla (convertir sería copiar).
    // (A machine type; a Python type is the name's type while what it is
    // given is of that type: `annotStorage`.)
    if (a.type_annot) |an| {
        if (try self.annotStorage(an, vt)) |annotated0| {
            if (!typeHasHole(annotated0) and annotated0.kind != .unknown) {
                const machine = types.annotationIsMachine(an);
                // (Its own copy: a type with nothing inside is shared.)
                var annotated = try self.store.alloc(annotated0.*);
                annotated.fixed = machine;
                // A Python type holds too what later bindings and stores gave
                // the name in the previous pass (`x: int = 0`, then `x = True`).
                // (A module's name: also what functions store in it.)
                const at_module = self.module_scope != null and scope == self.module_scope.?;
                if (!machine) for ([_]?*Type{ self.varHint(a.target, node), if (at_module) self.moduleVarHint(a.target) else null }) |hint| {
                    if (hint) |h| if (!typeHasHole(h) and !h.eql(annotated)) {
                        annotated = (try instances.unifyAssign(self, annotated, h)) orelse try self.store.mkDynamic();
                    };
                };
                const ann_ub: u8 = if (annotated.kind == .int and !annotated.int.boxed and !annotated.int.signed) annotated.int.bits else exprUnsignedBits(self, a.value, scope);
                const ann_nn: bool = ann_ub > 0 or powNonNegExpr(a.value, scope);
                try scope.vars.put(a.target, .{ .ty = annotated, .non_neg = ann_nn, .unsigned_bits = ann_ub });
                node.type_id = self.tid(annotated);
                // (A machine type is the variable's storage wherever the
                // function binds the name, `noteVarType`'s `fixed`: its
                // declaration is of it, not of what other bindings give.)
                if (machine) try self.noteVarType(a.target, annotated);
                // `d: Any = {"a": 1}` / `f: Any = boom`: the literal keeps its own type, boxed.
                if (annotated.kind == .dynamic) {
                    if (vt.kind == .func or holdsFunction(self, a.value)) try markFnBoxedNode(self, a.value);
                    if (!adoptsDeclType(a.value)) _ = try walkExpr(self, a.value, scope);
                } else if (valueAdoptsAnnotation(a.value)) a.value.type_id = self.tid(annotated);
                try self.decl_nodes.put(a.target, node);
                return null;
            }
        }
    }
    // `global x` in this function: the assignment is the module's `x`.
    const owner_opt: ?*Scope = if (self.module_scope != null and scope.owner(a.target) == null and
        self.module_scope.?.vars.contains(a.target) and declaredGlobal(self, self.cur_body, a.target))
        self.module_scope.?
    else
        scope.owner(a.target);
    if (owner_opt) |owner_scope| {
        const existing = owner_scope.vars.get(a.target).?;
        // `x = None` seguido de `x = <algo>`: el opcional no llegó a
        // saber su tipo de carga (típico cuando el valor viene de una
        // función recursiva, que aún no estaba resuelta). Aquí ya se
        // conoce, así que se corrige la variable y su declaración.
        if (isUnresolvedNone(existing.ty) and !isUnresolvedNone(vt) and
            vt.kind != .unknown and vt.kind != .none)
        {
            const opt = if (vt.kind == .optional) vt else try self.store.mkOptional(vt);
            try owner_scope.vars.put(a.target, .{ .ty = opt });
            node.type_id = self.tid(opt);
            try self.noteVarType(a.target, opt);
            return null;
        }
        // Un literal vacío que se le reasigna a un nombre que ya tiene
        // un contenedor concreto adopta el tipo que había: `out = []`
        // dentro de un bucle vacía la lista, no la convierte en otra
        // cosa. Sin esto el tipo del elemento se quedaba sin resolver y
        // acababa como un agujero en la firma de la función.
        if (adoptsDeclType(a.value) and existing.ty.kind == vt.kind and
            !typeHasHole(existing.ty) and typeHasHole(vt))
        {
            node.type_id = self.tid(existing.ty);
            a.value.type_id = self.tid(existing.ty);
            return null;
        }
        // El camino contrario: el nombre se declaró con un literal
        // vacío (`prev = []`) y quien cierra el hueco no es un
        // `append` sino otra lista entera (`prev = cur`). Sin esto la
        // declaración se quedaba sin tipo de elemento y el parámetro
        // que la recibía acababa emitido como `anytype`.
        if (typeHasHole(existing.ty) and !typeHasHole(vt) and
            existing.ty.kind == vt.kind)
        {
            // The variable's type variables are bound by the value.
            _ = @import("type_rules.zig").bindHoles(existing.ty, vt);
            if (typeHasHole(existing.ty)) {
                try owner_scope.vars.put(a.target, .{ .ty = vt });
                try self.noteVarType(a.target, vt);
            }
            node.type_id = self.tid(owner_scope.vars.get(a.target).?.ty);
            return null;
        }
        // A name bound first to what has no type yet (an item of a dict that
        // is still empty, `res = cache[k]`) and now to a value of one
        // (`res = math.ones(3)`): that type (the dict learns it from what is
        // stored in it, and the read has it on the next pass).
        if (existing.ty.kind == .unknown and vt.kind != .unknown and vt.kind != .void) {
            try owner_scope.vars.put(a.target, .{ .ty = vt });
            node.type_id = self.tid(vt);
            try self.noteVarType(a.target, vt);
            return null;
        }
        // A variable declared with a machine type (`w: f32 = ...`) is of that
        // type: a number assigned to it later converts into it (`w = 1.0`),
        // as in C; the variable is not widened to the number's type.
        if (!existing.ty.eql(vt) and existing.ty.isNumeric() and vt.isNumeric() and machineDeclared(self, a.target)) {
            node.type_id = self.tid(existing.ty);
            return null;
        }
        if (!existing.ty.eql(vt) and vt.kind != .unknown and existing.ty.kind != .unknown) {
            // Unify across reassignments: numeric promotion and
            // None/optional widening (see typechecker.unifyAssign).
            if (try instances.unifyAssign(self, existing.ty, vt)) |unified| {
                if (unified.kind == .dynamic) {
                    if (existing.ty.kind == .func) {
                try markFnBoxedVar(self, a.target);
            } else if (@import("function_values.zig").typeHoldsFunc(existing.ty)) {
                if (!try @import("function_values.zig").markFnBoxedType(self, existing.ty)) try markFnBoxedVar(self, a.target);
            }
                    if (vt.kind == .func or holdsFunction(self, a.value)) try markFnBoxedNode(self, a.value);
                }
                try owner_scope.vars.put(a.target, .{ .ty = unified });
                node.type_id = self.tid(unified);
                if (!unified.eql(existing.ty)) try self.noteVarType(a.target, unified);
                return null;
            }
            // Reatar el nombre a otro tipo de colección: el generador
            // declara otra variable en vez de promover a dinámico,
            // porque `ZyAny` no sabe guardar contenedores (FASE J).
            // Debe decidirse igual que en el typechecker.
            // Only in the block that declared it: a rebinding inside an `if`
            // leaves the name with either type after it (dynamic, below).
            // (A module's name is one variable: its functions read it.)
            if (owner_scope != self.module_scope and ((typechecker.retypeNeedsRebind(existing.ty, vt) and isTopStmt(self, node)) or
                (isTopStmt(self, node) and typechecker.retypeRebindsScalar(existing.ty, vt, a.target, false))))
            {
                // Another variable from here on (the generator declares it as
                // one): its own declaration, and what the previous pass
                // widened it to.
                node.rebinds = true;
                try self.decl_nodes.put(a.target, node);
                const ty = self.varHint(a.target, node) orelse vt;
                try owner_scope.vars.put(a.target, .{ .ty = ty });
                node.type_id = self.tid(ty);
                return null;
            }
            // Fase 1 (tipado dinámico): en lugar de rechazar la
            // reasignación a un tipo incompatible, promover la
            // variable a `dynamic` (ZyAny). Esto preserva la
            // semántica de Python donde una variable puede cambiar
            // de tipo libremente en runtime.
            if (existing.ty.kind == .func) {
                try markFnBoxedVar(self, a.target);
            } else if (@import("function_values.zig").typeHoldsFunc(existing.ty)) {
                if (!try @import("function_values.zig").markFnBoxedType(self, existing.ty)) try markFnBoxedVar(self, a.target);
            }
            if (vt.kind == .func or holdsFunction(self, a.value)) try markFnBoxedNode(self, a.value);
            const dyn = try self.store.mkDynamic();
            try owner_scope.vars.put(a.target, .{ .ty = dyn });
            node.type_id = self.tid(dyn);
            try self.noteVarType(a.target, dyn);
            return null;
        }
        if (existing.ty.kind == .dynamic and (vt.kind == .func or holdsFunction(self, a.value))) {
            try markFnBoxedNode(self, a.value);
        }
        // Keep the (possibly optional) declared type on the node so
        // codegen knows to wrap a concrete value into the optional.
        const val_nn = powNonNegExpr(a.value, scope);
        const val_ub = exprUnsignedBits(self, a.value, scope);
        if (owner_scope != self.module_scope) {
            try owner_scope.vars.put(a.target, .{ .ty = existing.ty, .non_neg = val_nn, .unsigned_bits = val_ub });
        }
        node.type_id = self.tid(existing.ty);
        // What the name holds here, for the declaration codegen makes of it
        // (`declTypeOf`: a module's name, known to the module's scope before
        // its code binds it, bound first inside a loop and declared before
        // it): this binding is its declaration when it has none yet.
        if (!self.decl_nodes.contains(a.target)) try self.decl_nodes.put(a.target, node);
        try self.noteVarType(a.target, existing.ty);
        return null;
    } else {
        // First assignment. What later assignments and stores widened the
        // variable to in the previous pass (`x = None` then `x = 5`,
        // `d = {"a": 1}` then `d["b"] = "x"`): its type from here on.
        // The declaration takes it; what the name holds right after this
        // assignment is still the value's type (a narrower read converts).
        const at_module = self.module_scope != null and scope == self.module_scope.?;
        // (A module's name: also what functions store in it.)
        const own_hint = self.varHint(a.target, node);
        const mod_hint = if (at_module) self.moduleVarHint(a.target) else null;
        const hint: ?*Type = if (own_hint != null and mod_hint != null)
            ((try instances.unifyAssign(self, own_hint.?, mod_hint.?)) orelse try self.store.mkDynamic())
        else
            own_hint orelse mod_hint;
        const declared: ?*Type = if (hint) |h| blk: {
            _ = @import("type_rules.zig").bindHoles(vt, h);
            break :blk h;
        } else null;
        // A container written out (`outer = [[1], [2]]`) into a name that
        // holds one of items of any type: its items are such too, the
        // containers inside it as well (`dynifyNode`).
        if (declared) |d| if ((d.kind == .list or d.kind == .set or d.kind == .dict) and d.elem != null and d.elem.?.kind == .dynamic and
            (a.value.kind == .list or a.value.kind == .set or a.value.kind == .dict)) try @import("type_rules.zig").dynifyNode(self, a.value);
        if (declared) |d| if (d.kind == .dynamic and (vt.kind == .func or holdsFunction(self, a.value))) {
            try markFnBoxedNode(self, a.value);
        };
        const eff = vt;
        // What the name holds right after this assignment: the value's type
        // when it is the same storage as the declared one, read without a
        // copy (the payload of an optional, a scalar in a dynamic value);
        // otherwise the declared type (a list inside a dynamic value is the
        // dynamic value: converting it would copy it). A module global is
        // read from every function, where this flow means nothing.
        const flow: *Type = if (declared) |d| (if (!at_module and flowRefines(d, eff)) eff else d) else eff;
        const val_nn = !at_module and powNonNegExpr(a.value, scope);
        const val_ub: u8 = if (!at_module) exprUnsignedBits(self, a.value, scope) else 0;
        try scope.vars.put(a.target, .{ .ty = flow, .non_neg = val_nn, .unsigned_bits = val_ub });
        node.type_id = self.tid(declared orelse eff);
        if (declared == null) a.value.type_id = self.tid(eff);
        try self.decl_nodes.put(a.target, node);
        try self.noteVarType(a.target, eff);
        return null;
    }
    node.type_id = self.tid(vt);
    return null;
}


/// A new binding of `name` to a value of type `t`, declared by the node
/// `decl`: declared with what the name holds over the whole specialization
/// (`var_hints`, from the previous pass), and read as `t` right after when
/// that needs no conversion of its storage (`flowRefines`).
/// A field holds every value the program gives it: the same join as a
/// variable's bindings (`unifyAssign`).
/// Is `name`, through an object of type `ot`, a class attribute of its class
/// (a variable, not a method or property) that the object may hold a value
/// of its own for (it has a dict)?
fn ownsClassAttr(self: *Monomorphizer, ot: *Type, name: []const u8) bool {
    if (ot.kind != .instance or ot.is_class_ref or !self.classes.contains(ot.class_name)) return false;
    return classVarMap(self, ot.class_name, name) != null and classes.classMethod(self, ot.class_name, name) == null and
        hasInstanceDict(self, ot.class_name);
}

/// Do objects of `class` have a dict of their own: not every class of its
/// MRO declares `__slots__` without `__dict__` (codegen `__zy_no_dict`)?
fn hasInstanceDict(self: *Monomorphizer, class: []const u8) bool {
    for (classes.mro(self, class)) |cn| {
        const node = self.classes.get(cn) orelse return true;
        const sl = node.data.class_def.slots orelse return true;
        for (sl) |nm| if (std.mem.eql(u8, nm, "__dict__")) return true;
    }
    return false;
}

/// Can a store convert a value of type `vt` into a field of type `cur`
/// (codegen `__zy_conv_as`): the same type, a dynamic value or None (checked
/// when it runs), numbers into numbers, arrays into arrays, a container into
/// one of its kind. Objects, methods and functions of other types cannot be.
fn convertsInto(vt: *Type, cur: *Type) bool {
    // (A value of no fixed type is no closure nor bound method: those are
    // values of their own type, none made from a dynamic value.)
    if (vt.kind == .dynamic) {
        const w = if (cur.kind == .optional and cur.elem != null) cur.elem.? else cur;
        if (w.kind == .closure or w.kind == .closure_union or w.kind == .bound) return false;
    }
    if (vt.eql(cur) or vt.kind == .dynamic or cur.kind == .dynamic or vt.kind == .unknown) return true;
    const want = if (cur.kind == .optional and cur.elem != null) cur.elem.? else cur;
    if (vt.kind == .none or vt.eql(want)) return true;
    const got = if (vt.kind == .optional and vt.elem != null) vt.elem.? else vt;
    if (got.eql(want)) return true;
    // (A number into another kind of number; nothing but a bool is one.)
    if ((got.kind == .int or got.kind == .float or got.kind == .bool) and (want.kind == .int or want.kind == .float)) return true;
    // (Arrays of `math` of other dtypes or ranks: the store converts them,
    // `__arr_nd_conv`.)
    if (@import("../../stdlib/arrays.zig").ndOf(got) != null and @import("../../stdlib/arrays.zig").ndOf(want) != null) return true;
    return switch (got.kind) {
        .instance, .bound, .closure, .closure_union, .func, .generator => false,
        else => got.kind == want.kind,
    };
}

fn joinField(self: *Monomorphizer, fm: anytype, name: []const u8, cur: *Type, vt0: *Type) MonoError!void {
    // (A speculative specialization fills a field still of no type, but does
    // not widen one the program's own code typed: its store converts. A
    // value no conversion turns into the field's type, an object of another
    // class or another object's method, widens it all the same: that code
    // may run, through a call by name.)
    if (self.speculative and !typeHasHole(cur) and cur.kind != .unknown and cur.kind != .none and convertsInto(vt0, cur)) return;
    // (A class stored there is the class object.)
    const vt = if (vt0.kind == .instance and vt0.is_class_ref) try self.store.mkDynamic() else vt0;
    const joined = (try instances.unifyAssign(self, cur, vt)) orelse try self.store.mkDynamic();
    if (instances.trace_dyn and !joined.eql(cur)) {
        const ts = @import("../../types.zig").typeSuffix;
        mono.dbgPrint("zy: field {s}: {s} + {s} -> {s} (in {s}, file {d})\n", .{ name, ts(self.arena, cur) catch "?", ts(self.arena, vt) catch "?", ts(self.arena, joined) catch "?", self.cur_mangled, self.cur_file });
    }
    if (!joined.eql(cur) or (typeHasHole(cur) and !typeHasHole(joined))) try fm.put(name, joined);
}

/// A container stored where any value goes (a dynamic variable, field or
/// item): the variable or field it comes from holds a container of dynamic
/// items, because code that sees it only as a dynamic value may store items
/// of any type in it (`x.append("s")` on what was a `list[int]`). It is the
/// same object either way: a typed container is held by reference too
/// (runtime `__zy_view_vt`), but its typed storage could not take those.
pub fn shareIntoDynamic(self: *Monomorphizer, value: *Node, scope_opt: ?*Scope) MonoError!void {
    if (value.type_id == 0) return;
    // (Where it is walked from now on, as the generator's places are:
    // `found_seeds`.)
    if (types.holdsTyped(self.store.types.items[value.type_id - 1])) try self.seedWiden(value);
    if (value.kind == .tuple) return @import("type_rules.zig").dynifyNode(self, value);
    const vt = self.store.types.items[value.type_id - 1];
    const shared = (try sharedType(self, vt)) orelse return;
    switch (value.kind) {
        .identifier => try shareName(self, value.data.identifier.name, shared, scope_opt),
        // `(name := value)`: the name, and what it is given.
        .walrus_expr => {
            try shareName(self, value.data.walrus_expr.name, shared, scope_opt);
            try shareIntoDynamic(self, value.data.walrus_expr.value, scope_opt);
        },
        // `a if c else b`: either.
        .if_expr => {
            try shareIntoDynamic(self, value.data.if_expr.then_val, scope_opt);
            try shareIntoDynamic(self, value.data.if_expr.else_val, scope_opt);
        },
        .member => {
            const tt_id = value.data.member.target.type_id;
            if (tt_id == 0) return;
            const ot = self.store.types.items[tt_id - 1];
            const o = if (ot.kind == .optional and ot.elem != null) ot.elem.? else ot;
            if (o.kind != .instance) return;
            const fname = value.data.member.name;
            if (instances.trace_dyn) mono.dbgPrint("zy: field {s} shared into a dynamic value (file {d} line {d})\n", .{ fname, value.file, value.line });
            if (!o.is_class_ref) if (self.class_fields.get(o.class_name)) |fm| if (fm.get(fname)) |cur| {
                return joinField(self, fm, fname, cur, shared);
            };
            if (classVarMap(self, o.class_name, fname)) |cvm| if (cvm.get(fname)) |cur| try joinField(self, cvm, fname, cur, shared);
        },
        // One written out (`d = [inner]`): it, and the containers in it.
        .list, .set, .dict => try @import("type_rules.zig").dynifyNode(self, value),
        else => {},
    }
}

/// The variable `nm` holds `shared` (`shareIntoDynamic`).
fn shareName(self: *Monomorphizer, nm: []const u8, shared: *Type, scope_opt: ?*Scope) MonoError!void {
    const in_module = if (scope_opt) |sc| sc.owner(nm) == self.module_scope else (self.decl_nodes.get(nm) == null and self.module_names.contains(nm));
    if (self.decl_nodes.get(nm) != null) try self.noteVarType(nm, shared);
    if (in_module) try self.noteModuleVar(nm, shared);

    // A parameter is the caller's value: the caller's argument holds
    // items of any type too (`dyn_params`).
    if (self.decl_nodes.get(nm) == null and !in_module) if (self.cur_def) |d| for (self.cur_params) |p| {
        if (!std.mem.eql(u8, p.name, nm)) continue;
        try self.dyn_params.put(self.arena, try self.dynParamKey(d, nm), {});
        break;
    };
}

/// `p[k] = v`, `p.append(v)` on a parameter `p` of any type: the caller's
/// container takes what goes in, so it holds items of any type
/// (`dyn_params`, `escapedArgs`).
pub fn noteDynParamStore(self: *Monomorphizer, tgt: *Node, scope: *Scope) MonoError!void {
    if (tgt.kind != .identifier) return;
    const nm = tgt.data.identifier.name;
    const d = self.cur_def orelse return;
    if (self.decl_nodes.get(nm) != null or scope.owner(nm) == self.module_scope) return;
    for (self.cur_params) |p| if (std.mem.eql(u8, p.name, nm)) {
        if (p.ty.kind == .dynamic) try self.dyn_params.put(self.arena, try self.dynParamKey(d, nm), {});
        return;
    };
}

/// What a value of type `vt` that goes into a dynamic value is held as: a
/// container of items of any type, and a tuple with such containers in it
/// (null: it already is, or holds no container).
pub fn sharedType(self: *Monomorphizer, vt: *Type) MonoError!?*Type {
    const dyn = try self.store.mkDynamic();
    const isDyn = struct {
        fn f(t: ?*Type) bool {
            return t != null and t.?.kind == .dynamic;
        }
    }.f;
    switch (vt.kind) {
        // (A tuple of any length stays one: `args[1:]` of a tuple.)
        .list => return if (vt.fixed_len == null and !isDyn(vt.elem)) (if (vt.var_tuple) try self.store.mkVarTuple(dyn) else try self.store.mkList(dyn)) else null,
        .set => return if (!isDyn(vt.elem)) try self.store.mkSet(dyn) else null,
        .dict => return if (!isDyn(vt.key) or !isDyn(vt.elem)) try self.store.mkDict(dyn, dyn) else null,
        .tuple => {
            var elems: ?[]*Type = null;
            for (vt.tuple_elems, 0..) |e, i| if (try sharedType(self, e)) |se| {
                if (elems == null) elems = try self.arena.dupe(*Type, vt.tuple_elems);
                elems.?[i] = se;
            };
            return if (elems) |es| try self.store.mkTuple(es) else null;
        },
        else => return null,
    }
}

/// A field read as a dynamic value (`x.name` with `x` dynamic, `getattr(o,
/// name)`): a container that comes out may be changed as a dynamic value
/// (`c.traps[k] = False`), so the field holds items of any type
/// (`shareIntoDynamic`). `class`: of that class only (else of any class);
/// `name`: that field only (else any, the name known when it runs).
pub fn shareFieldIntoDynamic(self: *Monomorphizer, class: ?[]const u8, name: ?[]const u8) MonoError!void {
    return shareFieldIntoDynamicAs(self, class, name, false);
}
/// `item_only`: only an item of the field comes out (`x.f[k]` read), the
/// container itself stays where it is: nothing can store into it then, and
/// only items that are containers themselves are shared.
pub fn shareFieldIntoDynamicAs(self: *Monomorphizer, class: ?[]const u8, name: ?[]const u8, item_only: bool) MonoError!void {
    if (instances.trace_dyn) mono.dbgPrint("zy: shareFieldIntoDynamic class={s} name={s} (in {s}, settled {})\n", .{ class orelse "*", name orelse "*", self.cur_mangled, self.unknown_dynamic });
    const dyn = try self.store.mkDynamic();
    var it = self.class_fields.iterator();
    while (it.next()) |e| if (class == null or std.mem.eql(u8, class.?, e.key_ptr.*)) {
        const fm = e.value_ptr.*;
        if (name) |n| {
            if (fm.get(n)) |cur| if (!(item_only and !itemsHoldContainers(cur))) try shareField(self, fm, n, cur, dyn);
        } else {
            var names = std.ArrayList([]const u8).empty;
            var fit = fm.keyIterator();
            while (fit.next()) |k| try names.append(self.arena, k.*);
            for (names.items) |n| try shareField(self, fm, n, fm.get(n).?, dyn);
        }
    };
}
/// A value of type `vt` stored into the attribute `name` of an object of
/// `class` (any of its fields when the name is known only when it runs):
/// that field holds it too (`joinField`).
pub fn storeIntoFields(self: *Monomorphizer, class: []const u8, name: ?[]const u8, vt: *Type) MonoError!void {
    if (instances.trace_dyn) mono.dbgPrint("zy: storeIntoFields class={s} name={s} (in {s})\n", .{ class, name orelse "*", self.cur_mangled });
    if (vt.kind == .unknown or vt.kind == .void) return;
    const fm = self.class_fields.get(class) orelse return;
    if (name) |n| {
        if (fm.get(n)) |cur| try joinField(self, fm, n, cur, vt);
        return;
    }
    var names = std.ArrayList([]const u8).empty;
    var fit = fm.keyIterator();
    while (fit.next()) |k| try names.append(self.arena, k.*);
    for (names.items) |n| try joinField(self, fm, n, fm.get(n).?, vt);
}
/// A store into the class variable `name` that class `class` itself
/// declares (`setattr(C, "name", v)`): it holds that value too, as `C.name =
/// v` makes it.
pub fn storeIntoClassVars(self: *Monomorphizer, class: []const u8, name: []const u8, vt: *Type) MonoError!void {
    if (vt.kind == .unknown or vt.kind == .void) return;
    const cvm = self.class_vars.get(class) orelse return;
    const cur = cvm.get(name) orelse return;
    if (isUnresolvedNone(cur)) {
        if (vt.kind != .none and !isUnresolvedNone(vt)) try cvm.put(name, if (vt.kind == .optional) vt else try self.store.mkOptional(vt));
    } else try joinField(self, cvm, name, cur, vt);
}
/// Whether an item of the container `t` is itself a container a dynamic
/// value could store into (a list of lists, a dict of sets...).
fn itemsHoldContainers(t: *Type) bool {
    const c = if (t.kind == .optional and t.elem != null) t.elem.? else t;
    return switch (c.kind) {
        .list, .set, .dict => (c.elem != null and holdsContainer(c.elem.?)) or (c.key != null and holdsContainer(c.key.?)),
        else => true,
    };
}
fn holdsContainer(t: *Type) bool {
    return switch (t.kind) {
        .list, .set, .dict => true,
        .optional => t.elem != null and holdsContainer(t.elem.?),
        .tuple => for (t.tuple_elems) |e| {
            if (holdsContainer(e)) break true;
        } else false,
        else => false,
    };
}
fn shareField(self: *Monomorphizer, fm: anytype, name: []const u8, cur: *Type, dyn: *Type) MonoError!void {
    {
        const shared: *Type = switch (cur.kind) {
            .list => if (cur.fixed_len == null and !(cur.elem != null and cur.elem.?.kind == .dynamic)) try self.store.mkList(dyn) else return,
            .set => if (!(cur.elem != null and cur.elem.?.kind == .dynamic)) try self.store.mkSet(dyn) else return,
            .dict => if (!(cur.key != null and cur.key.?.kind == .dynamic) or !(cur.elem != null and cur.elem.?.kind == .dynamic)) try self.store.mkDict(dyn, dyn) else return,
            else => return,
        };
        try joinField(self, fm, name, cur, shared);
    }
}

/// After `target = value`: a container going into a slot of any type
/// (`shareIntoDynamic`).
pub fn shareAssigned(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!void {
    const a = node.data.assign;
    const slot: ?*Type = if (a.target_node) |tn| switch (tn.kind) {
        .member => if (tn.type_id != 0) self.store.types.items[tn.type_id - 1] else null,
        .index => blk: {
            const ct_id = tn.data.index.target.type_id;
            if (ct_id == 0) break :blk null;
            const ct = self.store.types.items[ct_id - 1];
            break :blk switch (ct.kind) {
                .dict, .list => ct.elem,
                .dynamic => ct,
                else => null,
            };
        },
        // `xs[a:b] = ys`: `ys`'s items go into `xs`.
        .slice => blk: {
            const ct_id = tn.data.slice.target.type_id;
            if (ct_id == 0) break :blk null;
            const ct = self.store.types.items[ct_id - 1];
            break :blk switch (ct.kind) {
                .list, .dynamic => ct,
                else => null,
            };
        },
        else => null,
    } else if (node.type_id != 0) self.store.types.items[node.type_id - 1] else null;
    const st = slot orelse return;
    const vt: ?*Type = if (a.value.type_id != 0) self.store.types.items[a.value.type_id - 1] else null;
    if (vt != null and types.wider(st, vt.?)) try self.seedWiden(a.value);
    if (st.kind == .dynamic or (vt != null and types.wider(st, vt.?))) try shareIntoDynamic(self, a.value, scope);
}

pub fn bindDeclared(self: *Monomorphizer, scope: *Scope, name: []const u8, t: *Type, decl: *Node) MonoError!void {
    const declared = self.varHint(name, decl);
    if (declared) |d| _ = @import("type_rules.zig").bindHoles(t, d);
    try scope.vars.put(name, .{ .ty = if (declared) |d| (if (flowRefines(d, t)) t else d) else t });
    decl.type_id = self.tid(declared orelse t);
    try self.decl_nodes.put(name, decl);
    try self.noteVarType(name, t);
}

/// Can a variable declared `declared` be read as `value` right after being
/// given it, without converting its storage? An optional read as its payload
/// (or None), a dynamic value as the scalar it holds.
/// Whether the variable `name` of the body being walked is declared with a
/// machine type (`w: f32 = ...`, a parameter `n: i64`): that is its type.
fn machineDeclared(self: *Monomorphizer, name: []const u8) bool {
    if (self.decl_nodes.get(name)) |dn| if (dn.kind == .assign) if (dn.data.assign.type_annot) |an| return types.annotationIsMachine(an);
    if (self.cur_def) |d| if (d.kind == .function_def) for (d.data.function_def.params) |p| if (std.mem.eql(u8, p.name, name)) {
        const an = p.type_annot orelse return false;
        return !p.is_vararg and !p.is_kwarg and types.annotationIsMachine(an);
    };
    return false;
}

pub fn flowRefines(declared: *Type, value: *Type) bool {
    if (declared.eql(value)) return true;
    return switch (declared.kind) {
        .optional => value.kind == .none or (declared.elem != null and declared.elem.?.eql(value)),
        .dynamic => switch (value.kind) {
            .int, .float, .bool, .string, .none => true,
            else => false,
        },
        else => false,
    };
}

/// `c[k] = v`: binds the type variables of the container `c` and widens its
/// key or item type when `k` or `v` does not fit (see `walkAssignStmt`).
fn storeIntoContainer(self: *Monomorphizer, tn: *Node, vt: *Type, scope: *Scope) MonoError!void {
    const tgt = tn.data.index.target;
    const ct_raw = try walkExpr(self, tgt, scope);
    const ct = if (ct_raw.kind == .optional and ct_raw.elem != null) ct_raw.elem.? else ct_raw;
    if (ct.kind == .dynamic) return noteDynParamStore(self, tgt, scope);
    if (ct.kind != .dict and !(ct.kind == .list and ct.fixed_len == null)) return;
    const kt0 = try walkExpr(self, tn.data.index.index, scope);
    if (ct.kind == .dict) {
        if (instances.takesAny(kt0) or (ct.key != null and instances.takesAny(ct.key.?))) {
            try self.noteDynDunder("__hash__");
            try self.noteDynDunder("__eq__");
        }
    }
    const tr = @import("type_rules.zig");
    // `xs[a:b] = ys`: the items of `ys` go in.
    const sliced = ct.kind == .list and kt0.kind == .slice;
    const kt = kt0;
    const vt_items = if (sliced) iterElemMono(self, vt) else vt;
    if (ct.kind == .dict) if (ct.key) |k| {
        tr.meet(k, kt);
    };
    if (ct.elem) |e| tr.meet(e, vt_items);
    // A key or an item of another type: the container's widens.
    const fits = struct {
        fn f(cur: ?*Type, new: *Type) bool {
            const c = cur orelse return true;
            if (c.kind == .dynamic) return true;
            if (new.kind == .unknown or new.kind == .void or new.kind == .slice) return true;
            // A container whose items are still open takes another of its
            // kind (its holes are bound by it), never a value of another
            // kind (`node["$"] = n` in a dict of dicts, a dynamic value in a
            // `?dict`: the same object held another way). Through an
            // optional too: None, or its payload's kind.
            if (typeHasHole(c)) {
                if (c.kind == .optional and new.kind == .none) return true;
                const p = if (c.kind == .optional) (c.elem orelse return true) else c;
                const n = if (new.kind == .optional) (new.elem orelse return true) else new;
                return switch (p.kind) {
                    .list, .set, .dict, .tuple => n.kind == p.kind,
                    else => true,
                };
            }
            return c.eql(new) or (c.kind == .optional and c.elem != null and c.elem.?.eql(new)) or
                (new.kind == .none and c.kind == .optional);
        }
    }.f;
    // A declared container keeps its types: what goes in converts.
    if (ct.fixed) return;
    const k_fits = ct.kind != .dict or fits(ct.key, kt);
    const v_fits = fits(ct.elem, vt_items);
    if (k_fits and v_fits) return;
    // The container's own type widens in place: every name, field and
    // expression that holds this same container sees it (a container's item
    // type is one for all its aliases).
    if (ct.kind == .dict and !k_fits) ct.key = try instances.unifyElem(self, ct.key.?, kt);
    if (!v_fits) ct.elem = try instances.unifyElem(self, ct.elem.?, vt_items);
    // And the variable that holds it, from its first assignment in the next
    // pass of the fixed point.
    if (tgt.kind == .identifier) try self.noteVarType(tgt.data.identifier.name, ct_raw);
}

/// `.aug_assign` in `walkStmt`.
pub fn walkAugAssignStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const eo = @import("expr_operators.zig");
    const a = &node.data.aug_assign;
    var vt = try walkExpr(self, a.value, scope);
    // Resolve the target's type (variable or member/index node).
    var tgt_ty: ?*Type = null;
    if (a.target_node) |tn| {
        tgt_ty = try walkExpr(self, tn, scope);
    } else if (scope.lookup(a.target)) |vi| {
        tgt_ty = vi.ty;
    } else if (self.module_scope) |ms| if (declaredGlobal(self, self.cur_body, a.target)) if (ms.vars.get(a.target)) |vi| {
        // `global x` in this function: the module's `x`.
        tgt_ty = vi.ty;
    };
    // `obj.p op= v` with `p` a property of `obj`'s class: Python's
    // `obj.p = obj.p op v`, its getter then its setter. (The object is a
    // name, read twice unobservably.)
    if (a.target_node) |tn| if (tn.kind == .member and tn.data.member.target.kind == .identifier and tn.data.member.target.type_id != 0) {
        const ot = self.store.types.items[tn.data.member.target.type_id - 1];
        if (ot.kind == .instance and !ot.is_class_ref and self.isProperty(ot.class_name, tn.data.member.name)) {
            const read = try self.arena.create(Node);
            read.* = tn.*;
            const bin = try self.arena.create(Node);
            bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = a.op, .left = read, .right = a.value, .inplace = true } } };
            node.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = "", .target_node = tn, .value = bin } } };
            return walkStmt(self, node, scope);
        }
    };
    // `n += v` with `v` an optional (`v = yield`): what it holds, or
    // Python's TypeError if it is None, as `n + v` does
    // (walkBinaryOpExpr). (`"%s" %= None` formats it.)
    switch (a.op) {
        .add, .sub, .mul, .div, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift, .matmul => if (optPayload(vt) != null and a.op != .mod) {
            const tn_name = if (tgt_ty) |t| eo.pyTypeName(optPayload(t) orelse t) else eo.pyTypeName(optPayload(vt).?);
            const msg = try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for {s}=: '{s}' and 'NoneType'", .{ eo.binOpSymbol(a.op), tn_name });
            vt = try unwrapOptNode(self, &a.value, vt, msg, false);
        },
        else => {},
    }
    // What goes into the target: on one of any type the operation is decided
    // when it runs (`xs += [""]` with `xs` dynamic); a list's `+=` takes the
    // items into it.
    if (tgt_ty) |t| if (t.kind == .dynamic or vt.kind == .dynamic) {
        if (numericDunder(a.op)) |dn| try self.noteDynDunder(dn);
        if (reflectedDunder(a.op)) |rn| try self.noteDynDunder(rn);
    };
    if (tgt_ty) |t| if (t.kind == .dynamic or (t.kind == .list and a.op == .add)) try instances.intoSlot(self, a.value, t);
    // Operands the operator does not take (`n += "a"` with `n` an int,
    // `xs += 5`): Python's TypeError when it runs, once the types settled.
    if (tgt_ty) |t| if (self.unknown_dynamic and eo.unsupportedInplace(a.op, t, vt)) {
        const msg = if (eo.notIterable(a.op, t, vt))
            try std.fmt.allocPrint(self.arena, "'{s}' object is not iterable", .{eo.pyTypeName(vt)})
        else
            try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for {s}=: '{s}' and '{s}'", .{ eo.binOpSymbol(a.op), eo.pyTypeName(t), eo.pyTypeName(vt) });
        const call = try self.arena.create(Node);
        call.* = node.*;
        node.* = .{ .kind = .expr_stmt, .line = call.line, .col = call.col, .file = call.file, .data = .{ .expr_stmt = .{ .expr = call } } };
        _ = try @import("expr_containers.zig").runtimeTypeError(self, call, scope, msg);
        return null;
    };
    // `self.n += k` with `n` an optional: `self.n = self.n + k` on what it
    // holds, or Python's TypeError if it is None (what `self.n + k` does,
    // walkBinaryOpExpr). The object is a name, read twice unobservably.
    if (tgt_ty) |t| if (optPayload(t) != null) {
        const tn: ?*Node = a.target_node;
        const simple = if (tn) |x| x.kind == .member and x.data.member.target.kind == .identifier else true;
        if (simple) {
            const read = try self.arena.create(Node);
            if (tn) |x| {
                read.* = x.*;
            } else read.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = a.target } } };
            read.type_id = self.tid(t);
            var slot = read;
            const msg = try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for {s}=: 'NoneType' and '{s}'", .{ @import("expr_operators.zig").binOpSymbol(a.op), @import("expr_operators.zig").pyTypeName(vt) });
            _ = try unwrapOptNode(self, &slot, t, msg, false);
            const bin = try self.arena.create(Node);
            bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = a.op, .left = slot, .right = a.value, .inplace = true } } };
            node.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = if (tn == null) a.target else "", .target_node = tn, .value = bin } } };
            return walkStmt(self, node, scope);
        }
    };
    // `C.x op= v` with `x` a class variable of a base of `C`, not of `C`:
    // Python's `C.x = C.x op v`, which gives `C` one of its own (its
    // namespace, the assignment below) and leaves the base's as it is. (The
    // class is a name, read twice unobservably.)
    if (a.target_node) |tn| if (tn.kind == .member and tn.data.member.target.kind == .identifier) {
        const ct = try walkExpr(self, tn.data.member.target, scope);
        if (ct.kind == .instance and ct.is_class_ref and self.classes.contains(ct.class_name) and
            !(if (self.class_vars.get(ct.class_name)) |cvm| cvm.contains(tn.data.member.name) else false) and
            @import("expr_names_members.zig").classVarMap(self, ct.class_name, tn.data.member.name) != null)
        {
            const read = try self.arena.create(Node);
            read.* = tn.*;
            const bin = try self.arena.create(Node);
            bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = a.op, .left = read, .right = a.value, .inplace = true } } };
            node.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = "", .target_node = tn, .value = bin } } };
            return walkStmt(self, node, scope);
        }
    };
    // `o.x op= v` with `o` of no fixed type (`type(self).count += 1`): any
    // class with a variable `x` may take it by its name when the program
    // runs (`__zy_classset`), and a subclass gets one of its own (its
    // namespace: `class_ns_names`).
    if (a.target_node) |tn| if (tn.kind == .member) if (tgt_ty != null) {
        const ot = try walkExpr(self, tn.data.member.target, scope);
        if (ot.kind == .dynamic) {
            var it = self.class_vars.iterator();
            var any = false;
            while (it.next()) |e| if (e.value_ptr.*.contains(tn.data.member.name)) {
                try self.class_setattr_vars.put(self.arena, e.key_ptr.*, {});
                any = true;
            };
            if (any) try self.class_ns_names.put(self.arena, tn.data.member.name, {});
        }
    };
    // `obj.x op= v` with `x` a class attribute the object may hold a value
    // of its own for: Python's `obj.x = obj.x op v` (the in-place operator),
    // which reads the class's while the object has none and stores into the
    // object (the assignment below). The object is a name, read twice
    // unobservably.
    if (a.target_node) |tn| if (tn.kind == .member and tn.data.member.target.kind == .identifier) {
        const ot0 = try walkExpr(self, tn.data.member.target, scope);
        const ot = optPayload(ot0) orelse ot0;
        if (ownsClassAttr(self, ot, tn.data.member.name)) {
            const read = try self.arena.create(Node);
            read.* = tn.*;
            const bin = try self.arena.create(Node);
            bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = a.op, .left = read, .right = a.value, .inplace = true } } };
            node.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = "", .target_node = tn, .value = bin } } };
            return walkStmt(self, node, scope);
        }
    };
    // `t += u` with `t` a tuple: `t = t + u`, a new tuple bound to the name
    // (of another length: a tuple of any length, `tupleOfAnyLength`).
    if (a.op == .add and a.target_node == null) if (tgt_ty) |t| if (t.kind == .tuple or (t.kind == .list and t.var_tuple)) {
        const read = try self.arena.create(Node);
        read.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = a.target } } };
        const bin = try self.arena.create(Node);
        bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = .add, .left = read, .right = a.value } } };
        node.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = a.target, .value = bin } } };
        return walkStmt(self, node, scope);
    };
    // `xs += it` with items of another type than those of `xs` (an
    // `extend`, of any iterable): its item type widens in place, as for
    // `xs.append(v)`.
    if (a.op == .add) if (tgt_ty) |t| if (t.kind == .list and t.fixed_len == null and !t.var_tuple and !(vt.kind == .list and vt.fixed_len != null)) {
        const ed = @import("empty_literals.zig");
        const annotated = a.target_node == null and ed.declAnnotated(self, a.target);
        const items: ?*Type = if (vt.kind == .list) vt.elem else @import("expr_containers.zig").iterElemMono(self, vt);
        if (t.elem) |cur| if (items) |ve| if (!annotated and ve.kind != .void and ve.kind != .unknown and
            !typeHasHole(ve) and !typeHasHole(cur) and !cur.eql(ve))
        {
            const unified = try instances.unifyElem(self, cur, ve);
            if (!unified.eql(cur)) t.elem = unified;
        };
    };
    // `d |= other` (dict merge in place, mapping or iterable of pairs): widen
    // key/value types in place, matching `d.update(other)`.
    if (a.op == .bit_or) if (tgt_ty) |t| if (t.kind == .dict and !t.fixed) {
        const ed = @import("empty_literals.zig");
        const annotated = a.target_node == null and ed.declAnnotated(self, a.target);
        if (!annotated) {
            const old_k = t.key;
            const old_v = t.elem;
            try ed.widenDictFromArg(self, a.target_node, t, vt, scope);
            if (a.target_node == null and (t.key != old_k or t.elem != old_v)) try self.noteVarType(a.target, t);
            if (instances.takesAny(t) or instances.takesAny(vt)) {
                try self.noteDynDunder("__hash__");
                try self.noteDynDunder("__eq__");
            }
        }
    };
    // `s |= other` / `s ^= other` (set update / symmetric_difference_update in
    // place): widen element type in place when `other` carries another type.
    if (a.op == .bit_or or a.op == .bit_xor) if (tgt_ty) |t| if (t.kind == .set and !t.fixed) {
        const ed = @import("empty_literals.zig");
        const annotated = a.target_node == null and ed.declAnnotated(self, a.target);
        if (!annotated) {
            const ve: *Type = if (vt.kind == .set and vt.elem != null) vt.elem.? else @import("expr_containers.zig").iterElemMono(self, vt);
            if (ve.kind != .void and ve.kind != .unknown) {
                if (t.elem) |cur| {
                    if (typeHasHole(cur)) {
                        _ = @import("type_rules.zig").bindHoles(cur, ve);
                    } else if (!typeHasHole(ve) and !cur.eql(ve)) {
                        const unified = try instances.unifyElem(self, cur, ve);
                        if (!unified.eql(cur)) {
                            t.elem = unified;
                            if (a.target_node == null) try self.noteVarType(a.target, t);
                        }
                    }
                } else {
                    t.elem = ve;
                    if (a.target_node == null) try self.noteVarType(a.target, t);
                }
            }
            if (instances.takesAny(t) or instances.takesAny(vt)) {
                try self.noteDynDunder("__hash__");
                try self.noteDynDunder("__eq__");
            }
        }
    };
    // Instance augmented assignment: specialize the in-place dunder
    // (e.g. __iadd__) if present, else the binary dunder (__add__)
    // since Python falls back to it. The statement's type is the
    // target instance type so codegen routes correctly.
    if (tgt_ty != null and tgt_ty.?.kind == .instance) {
        const idunder: ?[]const u8 = switch (a.op) {
            .add => "__iadd__",
            .sub => "__isub__",
            .mul => "__imul__",
            .div => "__itruediv__",
            .floordiv => "__ifloordiv__",
            .mod => "__imod__",
            .pow => "__ipow__",
            .bit_and => "__iand__",
            .bit_or => "__ior__",
            .bit_xor => "__ixor__",
            .bit_lshift => "__ilshift__",
            .bit_rshift => "__irshift__",
            .matmul => "__imatmul__",
            else => null,
        };
        const cls = tgt_ty.?.class_name;
        var handled = false;
        if (idunder) |idn| {
            if (classes.classMethod(self, cls, idn)) |m| {
                // (The specialization it runs is the statement's, one per
                // type of `v`: `ev += f` and `ev += lambda: ...`.)
                node.target = try classes.specializeMethodNamed(self, cls, m, tgt_ty.?, &[_]*Type{vt}, node.line, node.col);
                handled = true;
            }
        }
        // `x = x op v`: the binary dunder, or the reflected one of `v`;
        // the specialization it runs is the statement's (`Node.target`),
        // as for that binary operation.
        if (!handled) {
            if (numericDunder(a.op)) |dn| {
                if (classes.classMethod(self, cls, dn)) |m| {
                    node.target = try classes.specializeMethodNamed(self, cls, m, tgt_ty.?, &[_]*Type{vt}, node.line, node.col);
                } else if (vt.kind == .instance and !vt.is_class_ref) {
                    const rn = reflectedDunder(a.op).?;
                    if (classes.classMethod(self, vt.class_name, rn)) |m| {
                        node.target = try classes.specializeMethodNamed(self, vt.class_name, m, vt, &[_]*Type{tgt_ty.?}, node.line, node.col);
                    }
                }
            }
        }
        node.type_id = self.tid(tgt_ty.?);
        return null;
    }
    // `total = 0` y después `total += x` con `x` dinámico: el
    // resultado es dinámico, así que la variable también (como en una
    // asignación normal, ver unifyAssign), y su declaración con ella.
    if (a.target_node == null and vt.kind == .dynamic) {
        if (scope.owner(a.target)) |owner_scope| {
            const existing = owner_scope.vars.get(a.target).?;
            // (A list's `+=`, a bytearray's... change it in place: still
            // what it was.)
            const in_place = @import("expr_operators.zig").inplaceOp(existing.ty, vt, a.op) != null;
            if (existing.ty.kind != .dynamic and existing.ty.kind != .instance and !in_place) {
                const dyn = try self.store.mkDynamic();
                try owner_scope.vars.put(a.target, .{ .ty = dyn });
                try self.noteVarType(a.target, dyn);
            }
        }
    }
    // Augmented assignment on a local variable can change its sign / unsigned provenance.
    if (a.target_node == null) {
        if (scope.owner(a.target)) |owner_scope| {
            if (owner_scope.vars.getPtr(a.target)) |vp| {
                const keeps_nn = vp.non_neg and (a.op == .add or a.op == .mul or a.op == .div or a.op == .floordiv) and powNonNegExpr(a.value, scope);
                vp.non_neg = keeps_nn;
                vp.unsigned_bits = 0;
            }
        }
    }
    // `n += 0.0` (or `n /= 2`) with `n` an int: a float from here on, so
    // the variable holds both, as after `n = n + 0.0`.
    if (a.target_node == null) if (tgt_ty) |t| if (t.kind == .int and (vt.kind == .float or (a.op == .div and vt.isNumeric()))) {
        if (scope.owner(a.target)) |owner_scope| {
            const res = try self.store.mkFloat(64);
            const unified = (try instances.unifyAssign(self, t, res)) orelse try self.store.mkDynamic();
            try owner_scope.vars.put(a.target, .{ .ty = unified });
            try self.noteVarType(a.target, unified);
            node.type_id = self.tid(res);
            return null;
        }
    };
    // `self.x *= 1.5` (or `/= 2`, or `+= v` of no fixed type) on a field
    // holding ints: the field holds what results too, as after
    // `self.x = self.x * 1.5`.
    if (a.target_node) |tn| if (tn.kind == .member) if (tgt_ty) |t| {
        const in_place = @import("expr_operators.zig").inplaceOp(t, vt, a.op) != null;
        const res: ?*Type = if (vt.kind == .dynamic and t.kind != .dynamic and t.kind != .instance and !in_place)
            try self.store.mkDynamic()
        else if (t.kind == .int and (vt.kind == .float or (a.op == .div and vt.isNumeric())))
            try self.store.mkFloat(64)
        else
            null;
        if (res) |r| {
            const ot0 = try walkExpr(self, tn.data.member.target, scope);
            const ot = if (ot0.kind == .optional and ot0.elem != null) ot0.elem.? else ot0;
            if (ot.kind == .instance and !ot.is_class_ref) if (self.class_fields.get(ot.class_name)) |fm| if (fm.get(tn.data.member.name)) |cur|
                try joinField(self, fm, tn.data.member.name, cur, r);
        }
    };
    // `xs *= 2` on a list, `ba += b"x"` on a bytearray, `s |= t` on a set:
    // the object changes in place and is the result.
    if (tgt_ty) |t| if (@import("expr_operators.zig").inplaceOp(t, vt, a.op) != null) {
        node.type_id = self.tid(t);
        return null;
    };
    // `pos += 1` with `pos` dynamic: the result is dynamic too.
    if (tgt_ty) |t| if (t.kind == .dynamic) {
        node.type_id = self.tid(t);
        return null;
    };
    // `x *= 2` with `x` a float: a float, what `x * 2` gives.
    if (tgt_ty) |t| if (t.kind == .float and vt.isNumeric()) {
        node.type_id = self.tid(t);
        return null;
    };
    // `x |= b` with `x` a Python int and `b` a machine one: what `x | b` gives (walkBinaryOpExpr's rule: the exact
    // Python int of both; a shift, its left operand's).
    if (tgt_ty) |t| if (t.kind == .int and vt.kind == .int and !t.is_class_ref and !vt.is_class_ref and t.int.boxed and !vt.int.boxed) switch (a.op) {
        .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor => {
            node.type_id = self.tid(instances.widen(self, t, vt));
            return null;
        },
        .bit_lshift, .bit_rshift => {
            node.type_id = self.tid(t);
            return null;
        },
        else => {},
    };
    // `n += (a == b)` with `n` an int: an int (a bool is one), as `n + True`.
    if (tgt_ty) |t| if (t.kind == .int and vt.kind == .bool and !t.is_class_ref) {
        node.type_id = self.tid(t);
        return null;
    };
    node.type_id = self.tid(vt);
    return null;
}


/// `.tuple_unpack` in `walkStmt`.
pub fn walkTupleUnpackStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const tu = node.data.tuple_unpack;
    // (A tuple literal taken apart here keeps its classes: `A, B = X, Y`
    // names them.)
    const saved_fit = self.for_iter_tuple;
    self.for_iter_tuple = tu.value;
    // (What fails here fails the statement: a specialization that cannot
    // type it does not exist, as with any other statement.)
    var rhs: ?*Type = try walkExpr(self, tu.value, scope);
    self.for_iter_tuple = saved_fit;
    // `a, b = x` with `x` that may be None: what it holds, or the TypeError.
    if (rhs) |rt| if (optPayload(rt) != null) {
        rhs = try unwrapOptNode(self, &node.data.tuple_unpack.value, rt, "cannot unpack non-iterable NoneType object", false);
    };
    if (rhs) |rt| if (try @import("expr_containers.zig").structTimeTuple(self, &node.data.tuple_unpack.value, rt, scope)) |t| {
        rhs = t;
    };
    // `a, b = 5`: the value, then Python's TypeError.
    if (rhs) |rt| if (try @import("expr_containers.zig").notIterableError(self, node.data.tuple_unpack.value, rt, scope, "cannot unpack non-iterable {s} object")) |t| {
        rhs = t;
    };
    // `c, l = obj` with `obj` defining `__iter__`: unpack what it
    // yields (`[x for x in obj]`, which goes through `__iter__`).
    if (rhs) |rt| if (rt.kind == .instance and !rt.is_class_ref and classes.classMethod(self, rt.class_name, "__iter__") != null) {
        const arg = node.data.tuple_unpack.value;
        self.iter_comp_n += 1;
        const vn = try std.fmt.allocPrint(self.arena, "__zy_it{d}", .{self.iter_comp_n});
        const clauses = try self.arena.alloc(ast.CompClause, 1);
        clauses[0] = .{ .var_name = vn, .iter = arg };
        const el = try self.arena.create(Node);
        el.* = .{ .kind = .identifier, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .identifier = .{ .name = vn } } };
        const comp = try self.arena.create(Node);
        comp.* = .{ .kind = .list_comp, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .list_comp = .{ .element = el, .clauses = clauses } } };
        node.data.tuple_unpack.value = comp;
        rhs = try walkExpr(self, comp, scope);
    };
    // Cada destino toma el tipo de la posición que le toca. Sin esto
    // quedaban todos como desconocidos y lo que viniera de un
    // desempaquetado —`conn, addr = s.accept()`— perdía su tipo: el
    // generador no sabía ya ni qué métodos tenía.
    // A dynamic value: dynamic items (a starred target, a list of them).
    if (rhs) |rt| if (rt.kind == .dynamic) {
        const dyn = try self.store.mkDynamic();
        for (tu.targets) |tgt| {
            const owner = scope.owner(tgt) orelse scope;
            // A target already bound to a plain value keeps its type: the
            // generator converts the item to it (`d, j = scan(j)` with `j`
            // an int stays an int).
            if (owner.vars.get(tgt)) |vi| switch (vi.ty.kind) {
                .int, .float, .bool, .string => continue,
                else => {},
            };
            try owner.vars.put(tgt, .{ .ty = dyn });
            // (Its declaration too: `x = None` ... `url, x = s.split(...)`
            // holds the item, not None.)
            try self.noteVarType(tgt, dyn);
        }
        return null;
    };
    for (tu.targets, 0..) |tgt, i| {
        const ty = unpackedType(self, rhs, tu, i) catch null;
        if (ty) |t| {
            // A name bound before (`netloc = None` ... `netloc, url = f()`):
            // widened as an assignment would, declaration included.
            if (scope.owner(tgt)) |os| if (os.vars.get(tgt)) |ex| {
                if (ex.ty.kind != .unknown and t.kind != .unknown) {
                    // The same variable (its declaration stays the one in
                    // effect): what it holds now joins what it held.
                    if (ex.ty.eql(t)) {
                        try self.noteVarType(tgt, t);
                        continue;
                    }
                    // (Values that do not meet: the variable holds either,
                    // a dynamic value.)
                    const u = (try instances.unifyAssign(self, ex.ty, t)) orelse try self.store.mkDynamic();
                    try os.vars.put(tgt, .{ .ty = u });
                    if (!u.eql(ex.ty)) try self.noteVarType(tgt, u);
                    continue;
                }
            };
            // A new binding: declared with what the name holds over the
            // whole specialization (`var_hints`), read as the item here.
            const declared = self.varHint(tgt, node);
            if (declared) |d| _ = @import("type_rules.zig").bindHoles(t, d);
            try scope.vars.put(tgt, .{ .ty = if (declared) |d| (if (flowRefines(d, t)) t else d) else t });
            try self.decl_nodes.put(tgt, node);
            try self.noteVarType(tgt, t);
        } else if (scope.lookup(tgt) == null) {
            try scope.vars.put(tgt, .{ .ty = try self.store.mkUnknown() });
        }
    }
    return null;
}


/// `.del_stmt` in `walkStmt`.
/// `obj[a:b:c]` as a target of an object with `__setitem__`/`__delitem__`:
/// the key `slice(a, b, c)`, as in Python (the node becomes the index).
fn sliceAsKey(self: *Monomorphizer, tn: *Node) MonoError!void {
    const s = tn.data.slice;
    const sargs = try self.arena.alloc(*Node, 3);
    const bounds = [_]?*Node{ s.lower, s.upper, s.step };
    for (bounds, 0..) |b, i| {
        sargs[i] = b orelse blk: {
            const x = try self.arena.create(Node);
            x.* = .{ .kind = .none_literal, .line = tn.line, .col = tn.col, .file = tn.file, .data = .{ .none_literal = {} } };
            break :blk x;
        };
    }
    const scallee = try self.arena.create(Node);
    scallee.* = .{ .kind = .identifier, .line = tn.line, .col = tn.col, .file = tn.file, .data = .{ .identifier = .{ .name = "slice" } } };
    const sl = try self.arena.create(Node);
    sl.* = .{ .kind = .call, .line = tn.line, .col = tn.col, .file = tn.file, .data = .{ .call = .{ .callee = scallee, .args = sargs } } };
    const target = s.target;
    tn.kind = .index;
    tn.data = .{ .index = .{ .target = target, .index = sl } };
}

pub fn walkDelStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    // Resolve the target so its concrete type is annotated for codegen
    // (e.g. `del d[k]` needs the dict type on the index target).
    const tgt = node.data.del_stmt.target;
    // `del obj[a:b]` of an object with `__delitem__`: its key `slice(a, b)`.
    if (tgt.kind == .slice) {
        const st = walkExpr(self, tgt.data.slice.target, scope) catch null;
        if (st) |t| if (t.kind == .instance and !t.is_class_ref and classes.classMethod(self, t.class_name, "__delitem__") != null) try sliceAsKey(self, tgt);
    }
    // `del` does not read its target: its parts are what is typed (`m["a"]`
    // on an object with `__delitem__` and no `__getitem__` is no read).
    switch (tgt.kind) {
        .index => {
            _ = walkExpr(self, tgt.data.index.target, scope) catch {};
            _ = walkExpr(self, tgt.data.index.index, scope) catch {};
        },
        .member => if (walkExpr(self, tgt.data.member.target, scope) catch null) |rt| {
            // `del f.x` on a nested def, lambda, or closure union: made with its dict.
            try self.markClosureFattr(rt);
            // `del C.attr`: record dynamic class attribute deletion (tombstone).
            if (rt.kind == .instance and rt.is_class_ref and self.classes.contains(rt.class_name)) {
                try self.noteClassAttrMutated(rt.class_name, tgt.data.member.name);
                try self.noteDataDescrMutated(rt.class_name, tgt.data.member.name);
            } else if (rt.kind == .instance and !rt.is_class_ref and self.classes.contains(rt.class_name) and
                classes.classMethod(self, rt.class_name, tgt.data.member.name) != null and
                !classes.isProperty(self, rt.class_name, tgt.data.member.name))
            {
                try self.noteInstAttrMutated(rt.class_name, tgt.data.member.name);
            } else if (rt.kind == .dynamic) {
                try self.noteClassAttrMutated(null, tgt.data.member.name);
                try self.noteInstAttrMutated(null, tgt.data.member.name);
            }
        },
        // (Typed when bound: `del g` of a generator closes it; not a value read.)
        .identifier => if (scope.lookup(tgt.data.identifier.name) != null) {
            const saved_sup = self.suppress_global_read;
            self.suppress_global_read = true;
            defer self.suppress_global_read = saved_sup;
            _ = walkExpr(self, tgt, scope) catch {};
        },
        else => _ = walkExpr(self, tgt, scope) catch {},
    }
    // @property deleter: `del obj.prop` where `prop` has a
    // `@prop.deleter`. Specialize the deleter (self only) so codegen
    // can emit Class_prop_deleter.
    if (tgt.kind == .member) {
        const recv_ty = walkExpr(self, tgt.data.member.target, scope) catch null;
        if (recv_ty) |rt| {
            if (rt.kind == .instance) {
                if (classes.propertyDeleter(self, rt.class_name, tgt.data.member.name)) |dm| {
                    try classes.specializeMethod(self, rt.class_name, dm, rt, &[_]*Type{}, node.line, node.col);
                }
            }
        }
    }
    // Instance __delitem__ overload: `del obj[key]` where the target is
    // a class instance defining __delitem__: the method on its receiver, as
    // every dunder (`classes.specializeOnReceiver`; codegen `methodCallee`).
    if (tgt.kind == .index) {
        const recv_ty = walkExpr(self, tgt.data.index.target, scope) catch null;
        const key_ty = walkExpr(self, tgt.data.index.index, scope) catch null;
        if (recv_ty) |rt_raw| {
            const rt = writeTarget(rt_raw);
            if (rt.kind == .dynamic) try @import("expr_calls.zig").dynDunder(self, "__delitem__", 1, node.line, node.col);
            if (rt.kind == .instance) {
                if (classes.classMethod(self, rt.class_name, "__delitem__")) |dm| {
                    tgt.target = try classes.specializeOnReceiver(self, rt.class_name, dm, rt, &[_]*Type{key_ty orelse try self.store.mkUnknown()}, node.line, node.col);
                }
            }
        }
    }
    return null;
}


/// The container a write through a subscript reaches (`y[k] = v`,
/// `del y[k]`, `y[k] += v`): with `y` an optional, the one inside (None is
/// Python's TypeError, raised by the generated code). One rule for every
/// such write, as the generator's `openOptionalWrite`.
fn writeTarget(t: *Type) *Type {
    return if (t.kind == .optional and t.elem != null) t.elem.? else t;
}

/// `obj[k] += v` con `obj` un objeto con `__setitem__`: en Python es
/// `obj[k] = obj[k] + v` (con `__getitem__` y `__setitem__`). Also
/// `f.calls += 1` on a function value (its attribute, read and set).
pub fn objItemAugAssign(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!void {
    if (node.kind != .aug_assign) return;
    const aa = node.data.aug_assign;
    const tn = aa.target_node orelse return;
    if (tn.kind == .member) {
        const ft = try walkExpr(self, tn.data.member.target, scope);
        if (ft.kind != .closure and ft.kind != .func) return;
    } else {
        if (tn.kind != .index) return;
        const tt = writeTarget(try walkExpr(self, tn.data.index.target, scope));
        if (tt.kind != .instance) return;
        if (classes.classMethod(self, tt.class_name, "__setitem__") == null) return;
        if (classes.classMethod(self, tt.class_name, "__getitem__") == null) return;
    }
    const clone = @import("../../ast/clone.zig");
    const read = try clone.node(self.arena, tn);
    const bin = try self.arena.create(Node);
    bin.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = aa.op, .left = read, .right = aa.value, .inplace = true } } };
    node.kind = .assign;
    node.data = .{ .assign = .{ .target = "", .value = bin, .target_node = tn } };
}

/// Whether `name` is declared `global` in this function body.
pub fn declaredGlobal(self: *Monomorphizer, body: []const *Node, name: []const u8) bool {
    // (The names a body declares `global`: found in one walk of it, then
    // looked up.)
    const key = (@as(u128, @intFromPtr(body.ptr)) << 64) | body.len;
    const g = self.body_globals.getOrPut(self.arena, key) catch return false;
    if (!g.found_existing) {
        g.value_ptr.* = .empty;
        const G = struct {
            m: *Monomorphizer,
            set: *std.StringHashMapUnmanaged(void),
            fn go(c: *@This(), n: *Node) void {
                if (n.kind == .function_def or n.kind == .class_def) return;
                if (n.kind == .global_stmt) {
                    for (n.data.global_stmt.names) |x| c.set.put(c.m.arena, x, {}) catch {};
                    return;
                }
                ast.forEachChild(n, c, go);
            }
        };
        var c = G{ .m = self, .set = g.value_ptr };
        for (body) |b| c.go(b);
    }
    return g.value_ptr.contains(name);
}
