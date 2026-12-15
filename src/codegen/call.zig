// Call emission. Extracted from codegen/mod.zig as part of the Fase 0 (0.2)
// reorganization. Free functions over `*Codegen`; `emitExpr` in mod.zig
// delegates to `call.emitCall`. Methods that remain on the struct are reached
// through `self.` (e.g. `self.emitExpr`, `self.emitAsI64`), and the moved
// helpers call one another as free functions (`emitConstructorCall(self, ...)`).
pub const std = @import("std");
pub const stdlib = @import("../stdlib/mod.zig");
pub const expr_mod = @import("expr.zig");
pub const owned_elems_mod = @import("owned_elems.zig");
pub const stmt_mod = @import("stmt.zig");
pub const ast = @import("../ast.zig");
pub const types = @import("../types.zig");
pub const arrmod = @import("../stdlib/arrays.zig");
pub const native_args = @import("call/native_args.zig");

pub const Node = ast.Node;
pub const Type = types.Type;
pub const codegen = @import("mod.zig");
pub const Codegen = codegen.Codegen;
pub const CodegenError = codegen.CodegenError;
pub const Scope = @import("scope.zig").Scope;
pub const coll = @import("collections.zig");
pub const exceptions = @import("exceptions.zig");
pub const asyncio_mod = @import("asyncio.zig");
pub const reflect = @import("reflect.zig");
pub const mono_instances = @import("../mono/instances.zig");
pub const nogil_mod = @import("nogil.zig");
pub const classes_mod = @import("classes.zig");
pub const mono = @import("../mono.zig");
pub const mono_classes = @import("../mono/classes.zig");

/// A keyword the called function does not have (and no `**kwargs`): the
/// function's Python name and the keyword, or null.
pub fn unexpectedKeyword(self: *Codegen, c: ast.Call) ?struct { fname: []const u8, kw: []const u8 } {
    if (c.callee.kind != .identifier or c.kwargs.len == 0) return null;
    const nm = c.callee.data.identifier.name;
    var fnode: ?*Node = self.m.funcs.get(nm);
    if (fnode == null) if (self.m.instanceNamed(nm)) |inst| {
        fnode = self.m.funcs.get(inst.base_name);
    };
    const fd = (fnode orelse return null).data.function_def;
    for (fd.params) |p| if (p.is_kwarg) return null;
    for (c.kwargs) |kw| {
        var found = false;
        for (fd.params) |p| if (!p.pos_only and std.mem.eql(u8, p.name, kw.name)) {
            found = true;
        };
        if (!found) return .{ .fname = ast.displayName(fd.name), .kw = kw.name };
    }
    return null;
}

/// Whether `callee` is `x.m` with `x` a list, dict, set or bytearray (a
/// handle to the object; `m` a plain name).
fn handleMethod(self: *Codegen, callee: *Node) bool {
    if (callee.kind != .member) return false;
    const t = self.typeOf(callee.data.member.target) orelse return false;
    const handle = (t.kind == .list and t.fixed_len == null) or t.kind == .dict or t.kind == .set or t.kind == .bytearray;
    return handle and std.zig.isValidId(callee.data.member.name);
}

pub fn emitCall(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    // `__zy_annotate_bind` that mono left as it is: nobody reads the
    // functions' annotations, nothing to do (desugar `annotateFunctions`).
    if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "__zy_annotate_bind")) return self.ws("@as(void, {})");
    // `f(nope=1)`: Python's TypeError when the call runs.
    if (unexpectedKeyword(self, c)) |u| {
        const msg = try std.fmt.allocPrint(self.arena, "{s}() got an unexpected keyword argument '{s}'", .{ u.fname, u.kw });
        if (self.cur_can_raise or self.cur_try_label != null) {
            const rw = try exceptions.raiseWrap(self);
            try self.w("{s}__zy_type_error_try(\"{s}\"){s}", .{ rw.prefix, msg, rw.suffix });
        } else try self.w("__zy_type_error(\"{s}\")", .{msg});
        return;
    }
    // asyncio (asyncio.zig): `await`, `asyncio.run` y `asyncio.gather`.
    if (c.callee.kind == .identifier) {
        const nm = c.callee.data.identifier.name;
        if (std.mem.eql(u8, nm, "__zy_await") and c.args.len == 1) return asyncio_mod.emitAwait(self, node, scope);
        if (std.mem.eql(u8, nm, "__zy_asyncio_run")) return asyncio_mod.emitRun(self, node, scope);
        if (std.mem.eql(u8, nm, "__zy_asyncio_gather")) return asyncio_mod.emitGather(self, node, scope);
        if (std.mem.eql(u8, nm, "__zy_asyncio_wait_for")) return asyncio_mod.emitWaitFor(self, node, scope);
        if (std.mem.eql(u8, nm, "__zy_asyncio_start_server")) return asyncio_mod.emitStartServer(self, node, scope);
    }
    // `__zy_unwrap(x, msg)` (mono/types_resolve.unwrapOptNode): el
    // contenido de un opcional, o el error de Python si es None.
    if (c.callee.kind == .identifier and c.args.len == 2 and
        (std.mem.eql(u8, c.callee.data.identifier.name, "__zy_unwrap") or std.mem.eql(u8, c.callee.data.identifier.name, "__zy_unwrap_attr")))
    {
        const attr = std.mem.eql(u8, c.callee.data.identifier.name, "__zy_unwrap_attr");
        const can_raise = self.cur_can_raise or self.cur_try_label != null;
        const wrap: exceptions.RaiseWrap = if (can_raise) try exceptions.raiseWrap(self) else .{};
        try self.ws("(");
        try self.ws(wrap.prefix);
        try self.ws(if (can_raise) "__zy_unwrap_try(" else "__zy_unwrap_fatal(");
        try self.emitExpr(c.args[0], scope);
        try self.w(", {s}, ", .{if (attr) "true" else "false"});
        try self.emitExpr(c.args[1], scope);
        try self.w(", \"{s}\", {d})", .{ self.src_file, node.line });
        try self.ws(wrap.suffix);
        try self.ws(")");
        return;
    }
    // La llamada a un `async def` sin `await`: una corrutina (un valor).
    if (asyncio_mod.isCoroCall(self, node)) return asyncio_mod.emitCoroValue(self, node, scope);
    // Methods of a SIMD vector (`zython.lowlevel.Vec`).
    if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |vt| if (vt.kind == .instance and vt.elem != null and std.mem.eql(u8, vt.class_name, "__ZyVec")) {
        const m = c.callee.data.member.name;
        const tgt = c.callee.data.member.target;
        const red: ?[]const u8 = if (std.mem.eql(u8, m, "sum")) ".Add" else if (std.mem.eql(u8, m, "min")) ".Min" else if (std.mem.eql(u8, m, "max")) ".Max" else if (std.mem.eql(u8, m, "any")) ".Or" else if (std.mem.eql(u8, m, "all")) ".And" else null;
        if (red) |r| {
            const py = !(std.mem.eql(u8, m, "any") or std.mem.eql(u8, m, "all"));
            if (py) try self.ws("__zy_ll_py(");
            try self.w("@reduce({s}, ", .{r});
            try self.emitExpr(tgt, scope);
            try self.ws(")");
            if (py) try self.ws(")");
            return;
        }
        const vn = try types.zigTypeName(self.arena, vt);
        if (std.mem.eql(u8, m, "tolist") or std.mem.eql(u8, m, "store")) {
            const suf: []const u8 = if (std.mem.eql(u8, m, "store") and c.args.len == 2) "_at" else "";
            try self.w("__zy_vec_{s}{s}(", .{ m, suf });
            try self.emitExpr(tgt, scope);
            for (c.args) |a| {
                try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws(")");
            return;
        }
        if (std.mem.eql(u8, m, "add_sat") or std.mem.eql(u8, m, "sub_sat")) {
            try self.ws("(");
            try self.emitExpr(tgt, scope);
            try self.w(" {s} __zy_vec_splat({s}, ", .{ if (std.mem.eql(u8, m, "add_sat")) "+|" else "-|", vn });
            try self.emitExpr(c.args[0], scope);
            try self.ws("))");
            return;
        }
        // `abs`, `sqrt`, `floor`, `ceil`: Zig's builtins, lane by lane.
        try self.w("@{s}(", .{m});
        try self.emitExpr(tgt, scope);
        try self.ws(")");
        return;
    };
    if (calleeIsFuncValue(self, c, scope)) return emitFuncValueCall(self, node, scope);
    // Llamar a un valor dinámico (un método ligado que dio `getattr`, un
    // objeto con `__call__`): por la tabla del objeto (rt_dynmeth.zig).
    // With keywords (`factory(policy=p)`): they go in a dict.
    if (c.callee.kind != .member and c.kwargs.len > 0 and c.star_args == null and c.star_kwargs == null) if (self.typeOf(c.callee)) |ct| if (ct.kind == .dynamic or (ct.kind == .optional and ct.elem != null and ct.elem.?.kind == .dynamic)) {
        try emitDynCallKw(self, c, scope);
        return;
    };
    // `f(a, *xs, k=v, **d)` with `f` of no fixed type: joined when it runs.
    if ((c.star_args != null or c.star_kwargs != null) and c.callee.kind != .member) {
        // (A callee the monomorphizer calls as a value of any type, an
        // object with no `__call__` too: dynamic, whatever its variable holds.)
        const node_ct = self.typeOf(c.callee);
        const ct0: ?*Type = if (c.callee.kind == .identifier and !(node_ct != null and node_ct.?.kind == .dynamic)) (scope.lookup(c.callee.data.identifier.name) orelse node_ct) else node_ct;
        if (ct0) |ct| if (ct.kind == .dynamic or (ct.kind == .optional and ct.elem != null and (ct.elem.?.kind == .dynamic or ct.elem.?.kind == .unknown))) {
            return emitDynCallStar(self, c, scope);
        };
    }
    // (A name whose variable is dynamic here, whatever the node says.)
    const callee_dyn_ty: ?*Type = if (c.callee.kind == .identifier) (if (scope.lookup(c.callee.data.identifier.name)) |st| (if (st.kind == .dynamic or st.is_class_ref or (st.kind == .optional and st.elem != null and (st.elem.?.kind == .dynamic or st.elem.?.kind == .unknown))) st else self.typeOf(c.callee)) else self.typeOf(c.callee)) else self.typeOf(c.callee);
    // (`obj.f(x)` with `f` an attribute the object holds when it runs,
    // `setattr(obj, name, f)`: the value read, called.)
    // (Its read is a dynamic value, whatever the node says.)
    const xattr_callee = c.callee.kind == .member and self.isXattr(c.callee.data.member.target, c.callee.data.member.name);
    if (xattr_callee and c.kwargs.len > 0 and c.star_args == null and c.star_kwargs == null) return emitDynCallKw(self, c, scope);
    if ((c.callee.kind != .member or xattr_callee) and c.kwargs.len == 0 and c.star_args == null) if (if (xattr_callee) self.store.mkDynamic() catch return CodegenError.OutOfMemory else callee_dyn_ty) |ct| if (ct.kind == .dynamic or (ct.kind == .optional and ct.elem != null and (ct.elem.?.kind == .dynamic or ct.elem.?.kind == .unknown))) {
        // Dentro de un `try` la excepción va a su manejador; fuera, termina
        // el programa con la traza (el análisis de excepciones no ve lo que
        // lanza un valor dinámico).
        // (In a function that can raise, what the call raises goes up.)
        const can = self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal);
        const wr: exceptions.RaiseWrap = if (can) try exceptions.raiseWrap(self) else .{};
        try self.w("{s}__zy_dyn_call{s}(", .{ wr.prefix, if (can) "_try" else "" });
        try self.emitExpr(c.callee, scope);
        try self.ws(", .{");
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.w("}}){s}", .{wr.suffix});
        return;
    };
    // `f(*args)` (no keywords) with `f` of no fixed type.
    if (c.star_args != null and c.args.len == 0 and c.kwargs.len == 0 and c.star_kwargs == null) if (callee_dyn_ty) |ct| if (ct.kind == .dynamic) {
        const can = self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal);
        const wr: exceptions.RaiseWrap = if (can) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_dyn_call_seq_try(", .{wr.prefix});
        try self.emitExpr(c.callee, scope);
        try self.ws(", ");
        try self.emitExpr(c.star_args.?, scope);
        try self.w("){s}", .{wr.suffix});
        return;
    };
    // `m.group(0)` con `m` un `Optional[Clase]` (lo que da `re.search`): se
    // desenvuelve —si es None, el AttributeError de Python— en un temporal
    // con el tipo de dentro, y se llama al método sobre él.
    if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |ot| {
        if (ot.kind == .optional and ot.elem != null and ot.elem.?.kind == .instance and
            self.m.classes.contains(ot.elem.?.class_name) and
            self.m.classMethod(ot.elem.?.class_name, c.callee.data.member.name) != null and
            !(c.callee.data.member.target.kind == .identifier and self.isNarrowed(c.callee.data.member.target.data.identifier.name)))
        {
            const payload = ot.elem.?;
            var tid: u32 = 0;
            for (self.store.types.items, 0..) |t, i| if (t == payload) {
                tid = @intCast(i + 1);
                break;
            };
            if (tid != 0) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                const tmp_name = try std.fmt.allocPrint(self.arena, "__zyopt{d}", .{n});
                try self.w("(__zyoptb{d}: {{ const {s} = __zy_notnone_fatal(", .{ n, tmp_name });
                try self.emitExpr(c.callee.data.member.target, scope);
                try self.w(", \"{s}\", \"{s}\", {d}); break :__zyoptb{d} ", .{ c.callee.data.member.name, self.src_file, node.line, n });
                const id_node = try self.arena.create(Node);
                id_node.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = tid, .data = .{ .identifier = .{ .name = tmp_name } } };
                const mem = try self.arena.create(Node);
                mem.* = c.callee.*;
                mem.data.member.target = id_node;
                var inner = node.*;
                inner.data.call.callee = mem;
                var sc = Scope.initChild(self.arena, scope);
                try sc.put(tmp_name, payload);
                try self.emitExpr(&inner, &sc);
                try self.ws("; })");
                return;
            }
        }
        if (ot.kind == .optional and ot.elem != null and (ot.elem.?.kind == .dynamic or ot.elem.?.kind == .unknown)) {
            const rtn = self.typeOf(node);
            const conv = rtn != null and rtn.?.kind != .dynamic and rtn.?.kind != .unknown and rtn.?.kind != .void and rtn.?.kind != .none;
            if (conv) try self.w("__zy_conv_as({s}, ", .{try self.declTypeName(rtn.?, null)});
            try emitDynCallStar(self, c, scope);
            if (conv) try self.ws(")");
            return;
        }
    };
    if (try emitCallWithTransientArgs(self, node, scope)) return;
    // `C.x(args)` / `obj.x(args)` with `x` a class variable decided when
    // it runs (`helper = staticmethod(...)`, `classAttrWhenRuns`): the value
    // the descriptor rule gives (its read, `__zy_descr_get`), called when it
    // runs.
    if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |mt| if (mt.kind == .instance) {
        if (@import("../mono/types_resolve/expr_names_members.zig").classAttrWhenRuns(self.m, mt.class_name, c.callee.data.member.name) != null) {
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
                try exceptions.raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.w("{s}__zy_dyn_call_star_try(", .{wr.prefix});
            try self.emitExpr(c.callee, scope);
            try self.ws(", .{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws("}, ");
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", __zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ \"{s}\", ", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(" }");
            }
            try self.ws("}), ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            try self.w("){s}", .{wr.suffix});
            return;
        }
    };
    // `obj.cb(args)` with `cb` a field that holds a closure, or `C.f(args)`
    // with `f` a function the class holds (`classFnAttr`; through an object
    // mono made it this, with the object first): as a closure called by
    // name, its arguments bound to its parameters (`*xs` and `**d` when it
    // runs).
    if (c.callee.kind == .member) if (self.typeOf(c.callee)) |ft| if (ft.kind == .closure or ft.kind == .closure_union) {
        const mt = self.typeOf(c.callee.data.member.target);
        if (mt != null and mt.?.kind == .instance and self.m.classMethod(mt.?.class_name, c.callee.data.member.name) == null and
            (!mt.?.is_class_ref or @import("../mono/types_resolve/expr_names_members.zig").classFnAttr(self.m, mt.?.class_name, c.callee.data.member.name) != null))
        {
            if (ft.kind == .closure_union) return @import("call/builtin_calls.zig").emitClosureUnionCall(self, node, ft, null, scope);
            if (try emitClosureStarCall(self, node, ft, null, scope)) return;
            return @import("call/builtin_calls.zig").emitClosureValueCall(self, node, ft, null, scope);
        }
    };
    if (c.callee.kind == .member and c.star_args == null and c.kwargs.len == 0 and c.star_kwargs == null) {
        const mt = self.typeOf(c.callee.data.member.target);
        // `self.handler(x)` with `handler` a field holding any callable (a
        // bound method, a function, None until set): a dynamic call.
        const fdt = @import("stmt/assign.zig").fieldTypeOf(self, c.callee);
        if (c.kwargs.len > 0 and mt != null and mt.?.kind == .instance and !mt.?.is_class_ref and fdt != null and
            (fdt.?.kind == .dynamic or (fdt.?.kind == .optional and fdt.?.elem != null and fdt.?.elem.?.kind == .dynamic)) and
            self.m.classMethod(mt.?.class_name, c.callee.data.member.name) == null)
        {
            try emitDynCallKw(self, c, scope);
            return;
        }
        if (mt != null and mt.?.kind == .instance and !mt.?.is_class_ref and fdt != null and
            (fdt.?.kind == .dynamic or (fdt.?.kind == .optional and fdt.?.elem != null and fdt.?.elem.?.kind == .dynamic)) and
            self.m.classMethod(mt.?.class_name, c.callee.data.member.name) == null)
        {
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
                try exceptions.raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.w("{s}__zy_dyn_call_try(", .{wr.prefix});
            try self.emitExpr(c.callee, scope);
            try self.ws(", .{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.w("}}){s}", .{wr.suffix});
            return;
        }
    }

    // Si el destino puede lanzar, la llamada devuelve `__zy_RErr!T` y hay que
    // sacar el error: fuera de un `try`, con el `try` de Zig; dentro de una
    // región protegida, capturándolo y saltando al manejador. Se decide aquí,
    // arriba, porque los métodos del usuario se emiten en ramas que salen antes
    // de llegar al final de esta función: sin esto, un método que lanza no se
    // envolvía en ningún sitio.
    const call_raises = exceptions.callTargetRaises(self, node);
    const wrap: exceptions.RaiseWrap = if (call_raises) try exceptions.raiseWrap(self) else .{};
    const raise_suffix = wrap.suffix;

    // Method of a built-in object (`h.hexdigest()`).
    if (c.callee.kind == .member) {
        var recv_ty = self.typeOf(c.callee.data.member.target);
        // Un opcional de un objeto del runtime: el método va sobre el valor de
        // dentro. Desenvolver aquí es lo que faltaba para que
        // `s = abrir(...)` / `s.close()` funcione con `s` opcional.
        var recv_opt = false;
        if (recv_ty != null and recv_ty.?.kind == .optional) {
            if (recv_ty.?.elem) |inner| {
                if (inner.kind == .instance and std.mem.startsWith(u8, inner.class_name, "__Zy")) {
                    recv_ty = inner;
                    recv_opt = true;
                }
            }
        }
        if (recv_ty != null and recv_ty.?.kind == .instance and std.mem.startsWith(u8, recv_ty.?.class_name, "__Zy")) {
            // `pool.map(f, xs)`: el monomorfizador ya dejó en args[0] el nombre
            // mangled de la especialización de `f`, que aquí se pasa como
            // función (no como valor) al ayudante que hace el fork.
            if (std.mem.eql(u8, recv_ty.?.class_name, "__ZyPool") and
                std.mem.eql(u8, c.callee.data.member.name, "map") and c.args.len == 2 and
                c.args[0].kind == .identifier)
            {
                try self.ws("__zy_mp_map(");
                try self.emitExpr(c.callee.data.member.target, scope);
                try self.w(", {s}, ", .{c.args[0].data.identifier.name});
                try self.emitExpr(c.args[1], scope);
                try self.ws(")");
                return;
            }
            if (stdlib.findObjMethod(recv_ty.?.class_name, c.callee.data.member.name)) |m| {
                return native_args.emitCall(self, native_args.Sig.ofMethod(m), .{ .node = .{ .n = c.callee.data.member.target, .unwrap = recv_opt } }, c, scope);
            }
        }
    }

    // `Process(target=f, args=(a, b))`: el monomorfizador dejó en `target` el
    // nombre mangled de la especialización; los argumentos se evalúan aquí y el
    // ayudante los copia al montón antes de que `start()` haga el fork.
    if (c.callee.kind == .identifier and
        (std.mem.eql(u8, c.callee.data.identifier.name, "__zy_multiprocessing_Process") or
            std.mem.eql(u8, c.callee.data.identifier.name, "__zy_threading_Thread")))
    {
        // `Thread` es igual que `Process`: el objetivo es una función, no un
        // valor, así que llega como parámetro comptime.
        const maker = if (std.mem.eql(u8, c.callee.data.identifier.name, "__zy_threading_Thread"))
            "__zy_thread_make"
        else
            "__zy_mp_make";
        if (try @import("../mono/types_resolve/function_values.zig").targetCall(self.m, c)) |tc| {
            const t = c.kwargs[tc.target].value;
            if (t.kind == .identifier) {
                // Una función de cálculo puro (o compilada con `free_threaded = true`)
                // corre sin el GIL (nogil.zig).
                const nogil = std.mem.eql(u8, maker, "__zy_thread_make") and
                    (codegen.free_threaded or nogil_mod.targetIsNogil(self, t.data.identifier.name));
                // El arranque de un compartimento de un ejecutable fusionado
                // (lo genera `zy build a.py b.py`): una fibra.
                const comp = codegen.fused and std.mem.eql(u8, maker, "__zy_thread_make") and
                    std.mem.indexOf(u8, t.data.identifier.name, "__zy_arranque") != null;
                const suffix = if (comp) "_comp" else if (nogil) "_nogil" else "";
                const is_thread = std.mem.eql(u8, maker, "__zy_thread_make");
                // `name=`, `daemon=`: set on the thread object.
                var opt_name: ?*Node = null;
                var opt_daemon: ?*Node = null;
                if (is_thread) for (c.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "name")) opt_name = kw.value;
                    if (std.mem.eql(u8, kw.name, "daemon")) opt_daemon = kw.value;
                };
                const opts = opt_name != null or opt_daemon != null;
                if (opts) try self.ws("__zy_thread_opts(");
                if (is_thread) try self.ws("__zy_thread_named(");
                try self.w("{s}{s}({s}, .{{", .{ maker, suffix, t.data.identifier.name });
                // The arguments of the call `target(*args, **kwargs)`, as a
                // direct call to it gets them: `*args` packed, the defaults
                // it leaves out filled in.
                const tcall = tc.call.data.call;
                var inst_params: []const mono.ParamBinding = &.{};
                for (self.m.instances.items) |inst| if (std.mem.eql(u8, inst.mangled_name, t.data.identifier.name)) {
                    inst_params = inst.params;
                };
                const fparams: []const ast.Param = if (self.m.funcs.get(self.m.identBase(t))) |fnode| fnode.data.function_def.params else &.{};
                if (@import("call/arguments.zig").hasVariadicParams(fparams)) {
                    try @import("call/arguments.zig").emitBoundArgs(self, tcall, fparams, inst_params, scope, null);
                } else for (inst_params, 0..) |ip, i| {
                    if (i > 0) try self.ws(", ");
                    if (i < tcall.args.len) {
                        try self.emitCoerced(tcall.args[i], ip.ty, scope);
                        continue;
                    }
                    var named: ?*Node = null;
                    for (tcall.kwargs) |kw| if (i < fparams.len and std.mem.eql(u8, kw.name, fparams[i].name)) {
                        named = kw.value;
                    };
                    if (named) |v| {
                        try self.emitCoerced(v, ip.ty, scope);
                    } else if (i < fparams.len and fparams[i].default != null) {
                        try @import("call/arguments.zig").emitParamDefault(self, fparams[i], ip.ty, scope);
                    } else return CodegenError.UnsupportedConstruct;
                }
                try self.ws("})");
                if (is_thread) {
                    const base = self.m.identBase(t);
                    try self.w(", \"{s}\")", .{ast.displayName(base)});
                }
                if (opts) {
                    try self.ws(", ");
                    if (opt_name) |v| try self.emitExpr(v, scope) else try self.ws("null");
                    try self.ws(", ");
                    if (opt_daemon) |v| try self.emitExpr(v, scope) else try self.ws("null");
                    try self.ws(")");
                }
                return;
            }
        }
        // Dynamic / positional / zero-arg `threading.Thread(...)` fallback.
        if (std.mem.eql(u8, maker, "__zy_thread_make")) {
            try self.ws("__zy_thread_make_dyn(");
            if (c.star_args) |sa| {
                try self.ws("ZyAny.from(");
                try self.emitExpr(sa, scope);
                try self.ws(")");
            } else if (c.args.len > 0) {
                try self.ws("ZyAny.from(__zy_arg_list(.{");
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.ws("ZyAny.from(");
                    try self.emitExpr(a, scope);
                    try self.ws(")");
                }
                try self.ws("}))");
            } else {
                try self.ws("ZyAny.fromNone()");
            }
            try self.ws(", ");
            if (c.star_kwargs) |sk| {
                try self.ws("ZyAny.from(");
                try self.emitExpr(sk, scope);
                try self.ws(")");
            } else if (c.kwargs.len > 0) {
                try self.ws("__zy_kwdict(.{");
                for (c.kwargs, 0..) |kw, i| {
                    if (i > 0) try self.ws(", ");
                    try self.w(".{{ \"{s}\", ZyAny.from(", .{kw.name});
                    try self.emitExpr(kw.value, scope);
                    try self.ws(") }}");
                }
                try self.ws("})");
            } else {
                try self.ws("ZyAny.fromNone()");
            }
            try self.ws(")");
            return;
        }
        return CodegenError.UnsupportedConstruct;
    }

    // `collections`: deque, Counter, defaultdict, OrderedDict.
    if (try @import("pycollections.zig").emitCtor(self, node, scope)) return;
    // A built-in module member (`math.sqrt(x)`), already rewritten by the
    // module linker to its flat runtime symbol.
    if (c.callee.kind == .identifier) {
        if (stdlib.findSymbol(c.callee.data.identifier.name)) |mem| {
            var m2 = mem;
            if (std.mem.eql(u8, mem.symbol, "__zy_queue_Queue") and self.spsc_queue_calls.contains(node)) {
                m2.symbol = "__zy_queue_Queue_spsc";
            }
            if (m2.args) |kinds| return emitStdlibCall(self, c, m2, kinds, scope);
        }
    }

    // Un objeto invocable (`F()(5)`, `objs[0](x)`, el que guarda un
    // atributo, `self.header_factory(n, v)`, o una variable,
    // `_q_byte_subber(b)`): su `__call__`, como el monomorfizador lo
    // resolvió.
    const callee_value = (c.callee.kind == .member or c.callee.kind == .identifier) and node.target != null and if (self.typeOf(c.callee)) |ct|
        (ct.kind == .instance and !ct.is_class_ref and self.m.classMethod(ct.class_name, "__call__") != null)
    else
        false;
    // (Any expression giving what is called: `(p * p)(1)`, `(f if c else g)(x)`.)
    if ((c.callee.kind != .identifier and c.callee.kind != .member) or callee_value) {
        // A lambda or closure taken from a collection (`stack[-1]()`), or
        // a lambda called where it is written: its `call` method.
        // A nested `def` with `*args`/`**kwargs`: the arguments shared out.
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .closure and ct.lambda_node != null) {
            const ln: *Node = @ptrCast(@alignCast(ct.lambda_node.?));
            if (ln.kind == .function_def) {
                const fps = ln.data.function_def.params;
                var variadic = false;
                for (fps) |p| if (p.is_vararg or p.is_kwarg) {
                    variadic = true;
                };
                if (variadic and c.star_args == null) {
                    const binds = try self.arena.alloc(mono.ParamBinding, fps.len);
                    const cps: []*Type = self.m.closure_call_params.get(node) orelse ct.params;
                    for (fps, 0..) |p, i| binds[i] = .{ .name = p.name, .ty = if (i < cps.len) cps[i] else try self.store.mkUnknown() };
                    const argsmod = @import("call/arguments.zig");
                    const bind = try argsmod.beginBind(self, c, fps, false, ast.displayName(ln.data.function_def.name), ln.data.function_def.name, scope);
                    // (What it raises under a `try`: its `call_try`.)
                    const use_try = (self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal)) and exceptions.lambdaHasTry(self, ct);
                    const wr: exceptions.RaiseWrap = if (use_try) try exceptions.raiseWrap(self) else .{};
                    try self.ws(wr.prefix);
                    // (Named, for the defaults the closure keeps.)
                    const named = @import("lambda.zig").keepsAnyDefault(ct);
                    const k = self.tmp_counter;
                    self.tmp_counter += 1;
                    const rn = try std.fmt.allocPrint(self.arena, "__zcr{d}", .{k});
                    if (named) try self.w("__zcb{d}: {{ const {s} = ", .{ k, rn });
                    try self.ws("@constCast(&(");
                    try self.emitExpr(c.callee, scope);
                    try self.ws("))");
                    if (named) try self.w("; break :__zcb{d} {s}", .{ k, rn });
                    try self.ws(if (use_try) ".call_try(" else ".call(");
                    const saved_dr = self.dflt_recv;
                    defer self.dflt_recv = saved_dr;
                    if (named) self.dflt_recv = .{ .node = ln, .recv = rn };
                    try argsmod.emitBoundArgs(self, c, fps, binds, scope, bind);
                    try self.ws(")");
                    if (named) try self.ws("; }");
                    try self.ws(wr.suffix);
                    try argsmod.endBind(self, bind);
                    return;
                }
            }
        };
        // A function that may be None (`key=None`, then a function).
        if (self.typeOf(c.callee)) |ot| if (ot.kind == .optional and ot.elem != null and ot.elem.?.kind == .closure and c.kwargs.len == 0 and c.star_args == null) {
            try emitOptionalClosureCall(self, c.callee, ot.elem.?, c.args, scope);
            return;
        };
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .closure_union) {
            return @import("call/builtin_calls.zig").emitClosureUnionCall(self, node, ct, null, scope);
        };
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .closure and c.kwargs.len == 0 and c.star_args == null) {
            const use_try = (self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal)) and exceptions.lambdaHasTry(self, ct);
            const wr: exceptions.RaiseWrap = if (use_try) try exceptions.raiseWrap(self) else .{};
            try self.ws(wr.prefix);
            // (Named, when the call reads the defaults the closure keeps.)
            const named = try @import("lambda.zig").callReadsDefaults(self, ct, c.args);
            const k = self.tmp_counter;
            self.tmp_counter += 1;
            const rn = try std.fmt.allocPrint(self.arena, "__zcr{d}", .{k});
            if (named) try self.w("__zcb{d}: {{ const {s} = ", .{ k, rn });
            try self.ws("@constCast(&(");
            try self.emitExpr(c.callee, scope);
            try self.ws("))");
            if (named) try self.w("; break :__zcb{d} {s}", .{ k, rn });
            try @import("lambda.zig").emitClosureCallTail(self, ct, c.args, use_try, scope, if (named) rn else null);
            if (named) try self.ws("; }");
            try self.ws(wr.suffix);
            return;
        };
        // A closure called with `*args` or `**kw` (`env["*"](*args)`):
        // bound when it runs by its `__zy_dyncall`, as a function value is.
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .closure and (c.star_args != null or c.star_kwargs != null)) {
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            const rt = self.typeOf(node);
            const conv = rt != null and rt.?.kind != .dynamic and rt.?.kind != .unknown and rt.?.kind != .void;
            if (conv) try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, rt.?)});
            try self.w("{s}__zy_dyn_call_star_try(ZyAny.from(", .{wr.prefix});
            try self.emitExpr(c.callee, scope);
            try self.ws("), .{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws("}, ");
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", __zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ \"{s}\", ", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(" }");
            }
            try self.ws("}), ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            try self.w("){s}", .{wr.suffix});
            if (conv) try self.ws(")");
            return;
        };
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .instance and !ct.is_class_ref and
            self.m.classes.contains(ct.class_name) and self.m.isClassAttrMutated(ct.class_name, "__call__"))
        {
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
                try exceptions.raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.w("{s}__zy_dyn_call_star_try(", .{wr.prefix});
            try self.emitExpr(c.callee, scope);
            try self.ws(", .{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws("}, ");
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", __zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(") }");
            }
            try self.ws("}), ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            try self.w("){s}", .{wr.suffix});
            return;
        };
        if (self.typeOf(c.callee)) |ct| if (ct.kind == .instance and !ct.is_class_ref and
            self.m.classMethod(ct.class_name, "__call__") != null)
        {
            const cm = try self.targetOf(node);
            const cbind = try beginCallDunderBind(self, c, ct.class_name, scope);
            try self.w("{s}{s}(", .{ wrap.prefix, cm });
            try self.emitReceiverPtr(c.callee, scope);
            try emitCallDunderArgs(self, c, ct.class_name, cm, scope, cbind);
            try self.w("){s}", .{raise_suffix});
            try @import("call/arguments.zig").endBind(self, cbind);
            return;
        };
    }
    // super().method(args): dispatch to the next class in the instance MRO
    // after the defining class, passing the current `self` by pointer.
    if (c.callee.kind == .member and Codegen.isSuperCallNode(c.callee.data.member.target)) {
        const mname = c.callee.data.member.name;
        // In a method's version for a receiver of any type: the next class
        // of the receiver's MRO after this one that has `m`, when it runs.
        // (`Base.m(obj, args)` with `obj` of no fixed class, or in that
        // version: the function of `Base` run on it,
        // `__zy_class_fn_call_try`.)
        const sargs0 = c.callee.data.member.target.data.call.args;
        const from_lit: ?[]const u8 = if (sargs0.len >= 1 and sargs0[0].kind == .string_literal) sargs0[0].data.string_literal.value else null;
        // (Or of a built-in type, `C.m(5, 1)`, as the monomorphizer
        // routes it.)
        const on_dyn: ?*Node = if (from_lit != null and sargs0.len == 2 and (if (self.typeOf(sargs0[1])) |t| @import("../mono/types_resolve/expr_calls.zig").classFnTakesAny(t) else false)) sargs0[1] else null;
        if (from_lit != null and self.m.classes.contains(from_lit.?) and (on_dyn != null or (self.cur_dyn_recv and sargs0.len == 1))) {
            const rw = try exceptions.raiseWrap(self);
            const starred = c.star_args != null or c.star_kwargs != null;
            try self.w("{s}{s}({s}, ", .{ rw.prefix, if (starred) "__zy_class_fn_call_star_try" else "__zy_class_fn_call_try", try self.sanitizeIdent(from_lit.?) });
            if (on_dyn) |o| {
                try self.ws("ZyAny.from(");
                try self.emitExpr(o, scope);
                try self.ws(")");
            } else try self.ws("self");
            try self.w(", \"{s}\", .{{", .{mname});
            for (c.args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                try self.ws("ZyAny.from(");
                try self.emitExpr(arg, scope);
                try self.ws(")");
            }
            try self.ws("}, ");
            if (starred) {
                if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                try self.ws(", ");
            }
            try self.ws("__zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(") }");
            }
            try self.ws("})");
            if (starred) {
                try self.ws(", ");
                if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            }
            try self.w("){s}", .{rw.suffix});
            return;
        }
        // (`super(B, obj)` with `obj` of no fixed class, as in that version
        // `super(B, self)`: the next class after `B` of obj's MRO.)
        // (The class `B` names: by its name, or a variable holding it, as a
        // class a module block defines, `B = B__zy_d8`.)
        const two_cls: ?[]const u8 = if (sargs0.len == 2) blk: {
            if (sargs0[0].kind == .identifier and self.m.classes.contains(sargs0[0].data.identifier.name)) break :blk sargs0[0].data.identifier.name;
            if (self.typeOf(sargs0[0])) |t| if (t.kind == .instance and t.is_class_ref and self.m.classes.contains(t.class_name)) break :blk t.class_name;
            break :blk null;
        } else null;
        const two_dyn: ?*Node = if (two_cls != null and
            (if (self.typeOf(sargs0[1])) |t| t.kind == .dynamic else false)) sargs0[1] else null;
        // (In that version, `super(B, self)` of its own receiver: the same,
        // after `B` when it is known, else this method's class, as the
        // version for a typed receiver takes it.)
        const recv_self = self.cur_dyn_recv and sargs0.len == 2 and sargs0[1].kind == .identifier and std.mem.eql(u8, sargs0[1].data.identifier.name, "self");
        if ((self.cur_dyn_recv and sargs0.len == 0) or two_dyn != null or recv_self) {
            const rw = try exceptions.raiseWrap(self);
            // (What it gives as the call's type: none for a method that
            // returns nothing, as `__init__`.)
            const nt = self.typeOf(node);
            const as_void = nt != null and (nt.?.kind == .void or nt.?.kind == .none);
            const as_typed = nt != null and !as_void and nt.?.kind != .dynamic and nt.?.kind != .unknown;
            const k = self.tmp_counter;
            self.tmp_counter += 1;
            if (as_void) try self.w("(__zsv{d}: {{ _ = ", .{k});
            if (as_typed) try self.w("__zy_dyn_as({s}, ", .{try types.zigTypeName(self.arena, nt.?)});
            defer {
                if (as_void) self.w("; break :__zsv{d} {{}}; }})", .{k}) catch {};
                if (as_typed) self.ws(")") catch {};
            }
            const starred = c.star_args != null or c.star_kwargs != null;
            try self.ws(rw.prefix);
            try self.ws(if (starred) "__zy_super_call_star_try(" else "__zy_super_call_try(");
            if (two_dyn) |o| {
                try self.ws("ZyAny.from(");
                try self.emitExpr(o, scope);
                try self.ws(")");
            } else try self.ws("self");
            try self.w(", \"{s}\", \"{s}\", .{{", .{ ast.displayName(two_cls orelse self.cur_method_class.?), mname });
            for (c.args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                try self.ws("ZyAny.from(");
                try self.emitExpr(arg, scope);
                try self.ws(")");
            }
            try self.ws("}, ");
            if (starred) {
                if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                try self.ws(", ");
            }
            try self.ws("__zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(") }");
            }
            try self.ws("})");
            if (starred) {
                try self.ws(", ");
                if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            }
            try self.w("){s}", .{rw.suffix});
            return;
        }
        // `super(B, obj).m()` outside a method: obj's class, obj as `self`.
        const sc = c.callee.data.member.target.data.call;
        var two_arg_from: ?[]const u8 = null;
        var two_arg_class: ?[]const u8 = null;
        if (sc.args.len == 2 and sc.args[0].kind == .identifier and self.m.classes.contains(sc.args[0].data.identifier.name)) {
            if (self.typeOf(sc.args[1])) |ot| if (ot.kind == .instance and self.m.classes.contains(ot.class_name)) {
                two_arg_from = sc.args[0].data.identifier.name;
                two_arg_class = ot.class_name;
            };
        }
        // `super("Base", obj)`: from `Base` itself, on `obj`.
        var incl_from: ?[]const u8 = null;
        if (sc.args.len == 2 and sc.args[0].kind == .string_literal) {
            if (self.typeOf(sc.args[1])) |ot| if (ot.kind == .instance and !ot.is_class_ref) {
                incl_from = sc.args[0].data.string_literal.value;
                two_arg_from = incl_from;
                two_arg_class = ot.class_name;
            };
        }
        // Dynamic super / unbound class method call (`Base.m(obj, ...)` or
        // `super().m(...)`) when the target class or MRO has mutated `mname`:
        {
            const dyn_cls = two_arg_class orelse self.cur_self_class;
            const dyn_after = two_arg_from orelse mono_classes.superFrom(c.callee.data.member.target) orelse self.cur_method_class orelse dyn_cls;
            const is_incl = incl_from != null or mono_classes.superFrom(c.callee.data.member.target) != null;
            const mutated_sup = (dyn_cls != null and self.m.classes.contains(dyn_cls.?) and self.m.isClassAttrMutated(dyn_cls.?, mname)) or
                (dyn_after != null and self.m.classes.contains(dyn_after.?) and self.m.isClassAttrMutated(dyn_after.?, mname));
            if (mutated_sup and dyn_cls != null and dyn_after != null) {
                const dyn_raises = self.cur_can_raise or self.cur_try_label != null;
                const dwr: exceptions.RaiseWrap = if (dyn_raises) try exceptions.raiseWrap(self) else .{};
                const try_sfx: []const u8 = if (dyn_raises) "_try" else "";
                if (is_incl and self.m.classes.contains(dyn_after.?)) {
                    // `Base.m(obj, args)` -> look up `m` on `Base`'s MRO (`__zy_cls_call_method_dyn`)
                    // passing `obj` as the first positional argument.
                    try self.w("{s}__zy_cls_call_method_dyn{s}({s}, \"{s}\", .{{", .{ dwr.prefix, try_sfx, try self.sanitizeIdent(dyn_after.?), mname });
                    if (sc.args.len == 2) try self.emitExpr(sc.args[1], scope) else try self.ws("self");
                    for (c.args) |arg| {
                        try self.ws(", ");
                        try self.emitExpr(arg, scope);
                    }
                    try self.ws("}, ");
                    if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                    try self.ws(", __zy_kwdict(.{");
                    for (c.kwargs, 0..) |kw, i| {
                        if (i > 0) try self.ws(", ");
                        try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                        try self.emitExpr(kw.value, scope);
                        try self.ws(") }");
                    }
                    try self.ws("}), ");
                    if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
                    try self.w("){s}", .{dwr.suffix});
                    return;
                }
                // `super().m(args)` / `super(Sub, obj).m(args)` strictly after `dyn_after`.
                try self.w("{s}__zy_prog_super_call_dyn{s}(", .{ dwr.prefix, try_sfx });
                if (sc.args.len == 2) try self.emitExpr(sc.args[1], scope) else try self.ws("self");
                try self.w(", \"{s}\", false, \"{s}\", .{{", .{ dyn_after.?, mname });
                for (c.args, 0..) |arg, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(arg, scope);
                }
                try self.ws("}, ");
                if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                try self.ws(", __zy_kwdict(.{");
                for (c.kwargs, 0..) |kw, i| {
                    if (i > 0) try self.ws(", ");
                    try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                    try self.emitExpr(kw.value, scope);
                    try self.ws(") }");
                }
                try self.ws("}), ");
                if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
                try self.w("){s}", .{dwr.suffix});
                return;
            }
        }
        // `super("Base", obj).m(args)` with `obj` of the class or any of its
        // subclasses (a value of a hierarchy, its variable's type where it
        // is read): Base's method on the class it is, by its tag.
        if (sc.args.len == 2 and sc.args[0].kind == .string_literal and c.star_args == null and c.star_kwargs == null and c.kwargs.len == 0) poly: {
            const on = sc.args[1];
            const ot0: ?*Type = (if (on.kind == .identifier) scope.lookup(on.data.identifier.name) else null) orelse self.typeOf(on);
            const ot = @import("classes.zig").polyOf(ot0) orelse break :poly;
            if (ot0.?.kind == .optional) break :poly;
            const from = sc.args[0].data.string_literal.value;
            const subs = self.m.polySubclasses(ot.class_name);
            for (subs) |sb| {
                const f = mono_classes.classMethodFrom(self.m, sb, from, mname) orelse break :poly;
                const fd = f.node.data.function_def;
                if (mono_classes.isStaticDef(fd) or mono_classes.hasDecorator(fd.decorators, "classmethod")) break :poly;
                if (fd.params.len != c.args.len + 1) break :poly;
                for (fd.params) |p| if (p.is_vararg or p.is_kwarg) break :poly;
                if (self.m.methodNamed(try std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ sb, f.owner, mname })) == null) break :poly;
            }
            const rt_node = self.typeOf(node);
            const rtn: ?[]const u8 = if (rt_node) |t| (if (t.kind != .unknown and t.kind != .void) try self.declTypeName(t, null) else null) else null;
            try self.ws("(switch (");
            try self.emitExpr(on, scope);
            try self.ws(") { ");
            for (subs) |sb| {
                const f = mono_classes.classMethodFrom(self.m, sb, from, mname).?;
                const spec_name = try std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ sb, f.owner, mname });
                const spec = self.m.methodNamed(spec_name).?;
                const sraise = self.cur_can_raise or self.cur_try_label != null;
                const swr: exceptions.RaiseWrap = if (sraise) try exceptions.raiseWrap(self) else .{};
                const unwrap_next = std.mem.eql(u8, mname, "__next__");
                const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
                try self.w(".{s} => |__up| ", .{sb});
                if (rtn) |t| try self.w("__zy_conv_as({s}, ", .{t});
                if (unwrap_next) {
                    if (nwrap) |nw| try self.ws(nw.prefix);
                    try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
                }
                try self.ws(if (sraise) swr.prefix else "");
                try self.ws(if (sraise) "__zy_eu(" else "__zy_noerr(");
                try self.w("{s}(__up", .{spec_name});
                for (c.args, 0..) |arg, ai| {
                    try self.ws(", ");
                    const pt: ?*Type = if (ai + 1 < spec.params.len) spec.params[ai + 1].ty else null;
                    try self.emitCoerced(arg, pt, scope);
                }
                try self.ws("))");
                if (sraise) try self.ws(swr.suffix);
                if (unwrap_next) {
                    try self.ws(")");
                    if (nwrap) |nw| try self.ws(nw.suffix);
                }
                if (rtn != null) try self.ws(")");
                try self.ws(", ");
            }
            try self.ws("})");
            return;
        }
        const inst_class = two_arg_class orelse self.cur_self_class orelse return CodegenError.UnsupportedConstruct;
        const after = self.cur_method_class orelse inst_class;
        const found_opt = if (incl_from) |from|
            mono_classes.classMethodFrom(self.m, inst_class, from, mname)
        else if (two_arg_from) |from|
            self.m.classMethodAfter(inst_class, from, mname)
        else if (mono_classes.superFrom(c.callee.data.member.target)) |from|
            mono_classes.classMethodFrom(self.m, inst_class, from, mname)
        else
            self.m.classMethodAfter(inst_class, after, mname);
        const found = found_opt orelse {
            // A metaclass's (`class M(type)`): `type.__init__(cls, name,
            // bases, ns, **kw)` does nothing; its arguments are evaluated.
            if (std.mem.eql(u8, mname, "__init__") and derivesFromType(self, inst_class)) {
                try self.ws("blk_sup: { ");
                for (c.args) |arg| {
                    try self.ws("_ = ");
                    try self.emitExpr(arg, scope);
                    try self.ws("; ");
                }
                try self.ws("break :blk_sup {}; }");
                return;
            }
            // `class E(Exception): ... super().__init__(msg)`: la base es una
            // excepción integrada, que no tiene método de usuario al que
            // llamar. Los argumentos se evalúan igual (pueden tener efectos) y
            // no se emite llamada. Ojo: el mensaje de la excepción lo fija el
            // `raise`, no esto (ver la limitación anotada en el TODO).
            // (Of a class that is no exception, past the last `__init__` of
            // its MRO: `object.__init__`, which does nothing with them.)
            if (std.mem.eql(u8, mname, "__init__") and !exceptions.isExceptionClass(self, inst_class)) {
                try self.ws("blk_sup: { ");
                for (c.args) |arg| {
                    try self.ws("_ = ");
                    try self.emitExpr(arg, scope);
                    try self.ws("; ");
                }
                try self.ws("break :blk_sup {}; }");
                return;
            }
            if (std.mem.eql(u8, mname, "__init__")) {
                // `super().__init__(msg)` en una excepción propia: la base es
                // integrada y no hay método de usuario al que llamar, pero el
                // mensaje sí importa. Se guarda en el objeto para que el
                // `raise` lo use; si no, se perdería y la excepción llevaría el
                // primer argumento del constructor en su lugar.
                try self.ws("blk_sup: { ");
                // Several arguments, or `*args`: they are the exception's
                // `args`, and its message is their tuple (one: that one).
                if (c.star_args != null or c.args.len > 1) {
                    try self.ws("const __sa = __zy_args_build(.{");
                    for (c.args, 0..) |arg, ai| {
                        if (ai > 0) try self.ws(", ");
                        try self.emitExpr(arg, scope);
                    }
                    try self.ws("}, ");
                    if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                    try self.ws("); self.__zy_args = __sa; self.__zy_msg = __zy_args_text(__sa); ");
                    if (exceptions.excDerives(self, inst_class, "OSError")) try self.ws("self.__zy_msg = __zy_oserr_text(__sa, self.__zy_msg); ");
                    try self.ws("break :blk_sup {}; }");
                    return;
                }
                // One argument: `args` is `(msg,)` and the message its
                // text; none: `()` and `''` (BaseException.__init__ sets
                // them, whatever the constructor was given).
                if (c.args.len >= 1) {
                    try self.ws("const __s0 = ");
                    try self.emitExpr(c.args[0], scope);
                    try self.ws("; self.__zy_args = __zy_args_build(.{__s0}, null); self.__zy_msg = ");
                    const aty = self.typeOf(c.args[0]);
                    if (aty != null and aty.?.kind == .string) try self.ws("__s0") else try self.ws("__zy_str(__s0)");
                    try self.ws("; ");
                } else try self.ws("self.__zy_args = __zy_args_build(.{}, null); self.__zy_msg = \"\"; ");
                try self.ws("break :blk_sup {}; }");
                return;
            }
            // `object.__init_subclass__`: nothing, and no keywords (a
            // TypeError, raised where it is caught: exceptions.zig).
            if (std.mem.eql(u8, mname, "__init_subclass__") and c.args.len == 0 and c.star_args == null) {
                const qual = try std.fmt.allocPrint(self.arena, "{s}.__init_subclass__", .{ast.displayName(inst_class)});
                if (c.kwargs.len == 0 and c.star_kwargs == null) {
                    try self.w("__zy_noerr(__zy_object_init_subclass(\"{s}\", 0))", .{qual});
                    return;
                }
                const rw = try exceptions.raiseWrap(self);
                if (c.star_kwargs) |sk| if (c.kwargs.len == 0) {
                    try self.w("{s}__zy_object_init_subclass(\"{s}\", ", .{ rw.prefix, qual });
                    try self.emitExpr(sk, scope);
                    try self.w("){s}", .{rw.suffix});
                    return;
                };
                try self.w("{s}__zy_object_init_subclass(\"{s}\", 1){s}", .{ rw.prefix, qual, rw.suffix });
                return;
            }
            // No base has it (a mixin whose base is chosen at run time):
            // Python's AttributeError when it runs.
            try self.w("__zy_super_missing(\"{s}\")", .{mname});
            return;
        };
        // Call the derived-bound specialization emitted for this super target
        // (self is already *InstanceClass, matching the generated signature).
        // What the base method raises goes on (or ends the program where
        // nothing can catch it); `__zy_eu`/`__zy_noerr` fit either way.
        // (Bound when it runs: `beginBind`.)
        const fps = found.node.data.function_def.params;
        // A classmethod's specialization runs for the class and a
        // staticmethod's has no receiver: neither takes one (mono
        // `specializeSuperMethod`).
        const target_static = mono_classes.isStaticDef(found.node.data.function_def);
        const target_cm = !target_static and mono_classes.hasDecorator(found.node.data.function_def.decorators, "classmethod");
        const skip: usize = if (target_static) 0 else 1;
        const with_recv = !target_static and !target_cm;
        const super_bind = try @import("call/arguments.zig").beginBind(self, c, fps, !target_static, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(found.owner), mname }), found.owner, scope);
        const sraise = self.cur_can_raise or self.cur_try_label != null;
        const swr: exceptions.RaiseWrap = if (sraise) try exceptions.raiseWrap(self) else .{};
        const unwrap_next = std.mem.eql(u8, mname, "__next__");
        const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
        if (unwrap_next) {
            if (nwrap) |nw| try self.ws(nw.prefix);
            try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
        }
        try self.ws(if (sraise) swr.prefix else "");
        try self.ws(if (sraise) "__zy_eu(" else "__zy_noerr(");
        try self.w("{s}__super_{s}_{s}(", .{ inst_class, found.owner, mname });
        if (with_recv) {
            if (two_arg_from != null) try self.emitExpr(sc.args[1], scope) else try self.ws("self");
        }
        const super_spec = self.m.methodNamed(try std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ inst_class, found.owner, mname }));
        const ps = found.node.data.function_def.params;
        var plain = true;
        for (ps) |p| if (p.is_vararg or p.is_kwarg) {
            plain = false;
        };
        // `*args` / `**kwargs` on either side (`super().__init__(*args)`,
        // `Base.m(self, *a, **k)`): bound as in any call.
        if (!plain or @import("call/arguments.zig").needsBind(c, ps[@min(skip, ps.len)..])) {
            if (ps.len > skip) {
                if (with_recv) try self.ws(", ");
                const sp_params: []const mono.ParamBinding = if (super_spec) |sp| (if (sp.params.len >= skip) sp.params[skip..] else sp.params) else &.{};
                try @import("call/arguments.zig").emitBoundArgs(self, c, ps[skip..], sp_params, scope, super_bind);
            }
        } else {
            // Each argument as its parameter's type.
            var sep = with_recv;
            for (c.args, 0..) |arg, ai| {
                if (sep) try self.ws(", ");
                sep = true;
                const pt: ?*Type = if (super_spec) |sp| (if (ai + skip < sp.params.len) sp.params[ai + skip].ty else null) else null;
                try self.emitCoerced(arg, pt, scope);
            }
            // Keyword arguments and defaults the call leaves out
            // (`Base.__init__(self)` with `level=NOTSET`), as the
            // specialization this call runs takes them.
            const saved_tc = self.tail_chosen;
            if (super_spec) |sp| self.tail_chosen = sp.mangled_name;
            defer self.tail_chosen = saved_tc;
            if (sep)
                try @import("call/method_calls.zig").emitMethodTailArgs(self, found.owner, mname, c, skip, scope)
            else
                try @import("call/method_calls.zig").emitMethodTailArgsFirst(self, found.owner, mname, c, skip, scope);
        }
        try self.ws("))");
        if (sraise) try self.ws(swr.suffix);
        if (unwrap_next) {
            try self.ws(")");
            if (nwrap) |nw| try self.ws(nw.suffix);
        }
        try @import("call/arguments.zig").endBind(self, super_bind);
        return;
    }

    // Method call: receiver.method(args) -> Class_method(&receiver, args).
    if (c.callee.kind == .member) {
        if (try emitMethodCall(self, node, scope, wrap)) return;
    }

    // Un integrado que recorre su argumento (`sum(a)`, `sorted(a)`,
    // `enumerate(a)`...) con un ndarray: el argumento se emite como el slice
    // de sus elementos (o de sus filas).
    const saved_arr_wrap = self.arr_wrap;
    defer self.arr_wrap = saved_arr_wrap;
    if (self.uses_arrays and c.callee.kind == .identifier and scope.lookup(c.callee.data.identifier.name) == null) {
        const iterating = [_][]const u8{ "sum", "min", "max", "sorted", "list", "reversed", "set", "frozenset", "enumerate", "zip", "map", "filter", "any", "all", "iter", "tuple" };
        for (iterating) |b| if (std.mem.eql(u8, c.callee.data.identifier.name, b)) {
            self.arr_wrap = c.args;
        };
    }

    // `sum(g)`, `max(g)`, `sorted(g)`... con `g` un generador: se recorre
    // como la lista de lo que produce, por el camino de las listas.
    const saved_gen_wrap = self.gen_wrap;
    defer self.gen_wrap = saved_gen_wrap;
    if (c.callee.kind == .identifier and c.args.len >= 1 and scope.lookup(c.callee.data.identifier.name) == null) {
        const reducing = [_][]const u8{ "sum", "min", "max", "sorted", "reversed", "any", "all", "set", "frozenset", "enumerate", "zip", "map", "filter" };
        for (reducing) |b| if (std.mem.eql(u8, c.callee.data.identifier.name, b)) {
            const a0 = if (std.mem.eql(u8, b, "map") or std.mem.eql(u8, b, "filter")) (if (c.args.len >= 2) c.args[1] else c.args[0]) else c.args[0];
            // (An `iter()` iterator is gone through in place: what is taken
            // from it is used up, and only that.)
            // (`zip` takes from a generator item by item, as many as it
            // uses: it may be endless, or zipped with itself; one whose body
            // raises is gone through here, its exception catchable.)
            // (An `enumerate` stepped with its generator, mono's for a
            // `for`: the generator as it is, `__zy_enumerate_lazy`.)
            const lazy_enum = std.mem.eql(u8, b, "enumerate") and (if (self.typeOf(node)) |nt| nt.kind == .generator else false);
            const streams_gen = std.mem.eql(u8, b, "zip") or std.mem.eql(u8, b, "sum") or
                std.mem.eql(u8, b, "any") or std.mem.eql(u8, b, "all") or
                std.mem.eql(u8, b, "set") or std.mem.eql(u8, b, "frozenset") or
                ((std.mem.eql(u8, b, "min") or std.mem.eql(u8, b, "max")) and c.args.len == 1);
            if (self.typeOf(a0)) |t| if (!lazy_enum and t.kind == .generator and t.elem != null and t.gen_id != types.TypeStore.iter_gen_id and
                (!streams_gen or @import("exceptions.zig").genRaises(self, t)))
            {
                self.gen_wrap = a0;
            };
        };
    }

    if (c.callee.kind == .identifier) {
        const ident_name = c.callee.data.identifier.name;
        // list(x) / sorted(x) / reversed(x): produce a fresh mutable list.
        if (std.mem.eql(u8, ident_name, "list") or std.mem.eql(u8, ident_name, "sorted") or
            std.mem.eql(u8, ident_name, "reversed"))
        {
            if (!self.m.classes.contains(ident_name) and scope.lookup(ident_name) == null) {
                try emitListBuiltin(self, ident_name, c, node, scope);
                return;
            }
        }
        // set(x) / frozenset(x): produce a fresh ZySet (frozenset is the same
        // representation; immutability is enforced by not emitting mutators).
        if (std.mem.eql(u8, ident_name, "set") or std.mem.eql(u8, ident_name, "frozenset")) {
            if (!self.m.classes.contains(ident_name) and scope.lookup(ident_name) == null) {
                try emitSetBuiltin(self, c.args, node, scope, std.mem.eql(u8, ident_name, "frozenset"));
                return;
            }
        }
        // Functional builtins (Fase 0): enumerate / zip / map / filter / any /
        // all / iter / next. They are not user-shadowed when no local/class
        // binding exists with the same name.
        if ((std.mem.eql(u8, ident_name, "enumerate") or std.mem.eql(u8, ident_name, "zip") or
            std.mem.eql(u8, ident_name, "map") or std.mem.eql(u8, ident_name, "filter") or
            std.mem.eql(u8, ident_name, "any") or std.mem.eql(u8, ident_name, "all") or
            std.mem.eql(u8, ident_name, "iter") or std.mem.eql(u8, ident_name, "next")) and
            !self.m.classes.contains(ident_name) and scope.lookup(ident_name) == null)
        {
            if (try emitFunctionalBuiltin(self, ident_name, c, node, scope)) return;
        }
    }

    if (c.callee.kind == .identifier) {
        if (try emitNamedCall(self, node, scope)) return;
    }
    // Una función de enteros con clon nativo, con todos los argumentos
    // nativos (contadores de `range`, literales): directo al clon, sin
    // encajar ni desencajar; si desborda, la versión exacta.
    if (self.fastCallable(c) and wrap.prefix.len == 0) {
        var all_native = true;
        for (c.args) |a| {
            if (!expr_mod.isNativeIntExpr(a, scope)) all_native = false;
        }
        if (all_native and stmt_mod.boundedCallOk(self, node, scope)) {
            // Sin desbordamiento posible: el clon acotado, sin comprobar nada.
            const nm = c.callee.data.identifier.name;
            try self.w("ZyInt.fromI64({s}__zb(", .{nm});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try expr_mod.emitNativeInt(self, a, scope);
            }
            try self.ws("))");
            return;
        }
        if (all_native) {
            const nm = c.callee.data.identifier.name;
            try self.w("__zy_fastcall({s}__zf, {s}__zs, .{{", .{ nm, nm });
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try expr_mod.emitNativeInt(self, a, scope);
            }
            try self.ws("})");
            return;
        }
    }
    if (@import("fastu64.zig").u64CallReady(self, c, scope) and wrap.prefix.len == 0) {
        try self.ws("ZyInt.fromWord(");
        try @import("fastu64.zig").emitU64Call(self, c, scope);
        try self.ws(")");
        return;
    }
    // Resolve the function definition for parameter-order matching (kwargs / star_kwargs).
    // Note: the monomorphizer mutates c.callee's identifier name to the mangled name,
    // so we must look up the original function by searching instances for the base name.
    const fn_node: ?*Node = blk: {
        if (c.callee.kind != .identifier) break :blk null;
        const mangled = c.callee.data.identifier.name;
        // Find the instance with this mangled name to get the base name.
        for (self.m.instances.items) |inst| {
            if (std.mem.eql(u8, inst.mangled_name, mangled)) {
                break :blk self.m.funcs.get(inst.base_name);
            }
        }
        // Fallback: try the name directly (may be unmangled).
        break :blk self.m.funcs.get(mangled);
    };
    // `*args` / `**kwargs` on either side, or arguments that do not fit (bound
    // when it runs): the arguments shared out as Python binds them.
    const argsmod = @import("call/arguments.zig");
    const shared = if (fn_node) |fd| hasVariadicParams(fd.data.function_def.params) or argsmod.needsBind(c, fd.data.function_def.params) else false;
    const bind = if (shared) try argsmod.beginBind(self, c, fn_node.?.data.function_def.params, false, ast.displayName(fn_node.?.data.function_def.name), fn_node.?.data.function_def.name, scope) else null;
    try self.ws(wrap.prefix);

    var chosen_callee: ?[]const u8 = null;

    // The user's `def main():` is emitted as `mainImpl` (see mod.zig) so the
    // top-level wrapper `pub fn main` can call it without recursing into itself.
    // Rewrite the call site accordingly.
    if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "main") and
        self.m.funcs.contains("main"))
    {
        try self.ws("mainImpl");
    } else if (c.callee.kind == .identifier) {
        // The specialization the monomorphizer chose for this call.
        chosen_callee = c.callee.data.identifier.name;
        try self.ws(chosen_callee.?);
    } else if (handleMethod(self, c.callee)) {
        // A method of a list, dict, set or bytearray (`s.update(t)`,
        // `dq.appendleft(v)`): on the handle, which a parameter or a
        // constant holds too; what it changes is the shared object.
        try self.ws("@constCast(&");
        try self.emitExpr(c.callee.data.member.target, scope);
        try self.w(").{s}", .{c.callee.data.member.name});
    } else {
        try self.emitExpr(c.callee, scope);
    }
    try self.ws("(");

    // Variadic functions (`*args` / `**kwargs`) collect their extra arguments
    // into runtime collections (a ZyList / ZyDict) passed as single arguments.
    if (shared) {
        try emitVariadicArgs(self, c, fn_node.?, scope, bind);
        try self.ws(")");
        if (raise_suffix.len > 0) try self.ws(raise_suffix);
        try argsmod.endBind(self, bind);
        return;
    }

    var emitted: usize = 0;

    // 1. Emit explicit positional args, coaccionados al tipo del parámetro de
    // la especialización. Importa cuando la firma lleva una anotación de ancho
    // fijo (`def f(a: i32)`): ahí el parámetro es un entero nativo de Zig y lo
    // que llega es el entero de Python.
    const callee_params: ?[]const mono.ParamBinding = blk: {
        if (c.callee.kind != .identifier) break :blk null;
        const nm = chosen_callee orelse c.callee.data.identifier.name;
        if (self.m.instanceNamed(nm)) |inst| break :blk inst.params;
        break :blk null;
    };
    for (c.args, 0..) |arg, ai| {
        if (emitted > 0) try self.ws(", ");
        var pty: ?*Type = if (callee_params) |ps| (if (ai < ps.len) ps[ai].ty else null) else null;
        // A parameter annotated `Any` is a dynamic value in every
        // specialization (whatever the argument types it was named after).
        if (c.callee.kind == .identifier) if (anyAnnotated(self, chosen_callee orelse c.callee.data.identifier.name, ai)) {
            pty = try self.store.mkDynamic();
        };
        // Un callback de C: la dirección del trampolín de la función.
        if (pty != null and pty.?.kind == .func and pty.?.ret != null and arg.kind == .identifier and
            self.m.funcs.contains(arg.data.identifier.name))
        {
            try self.w("&{s}", .{try callbackTrampoline(self, arg.data.identifier.name, pty.?)});
            emitted += 1;
            continue;
        }
        try self.emitCoerced(arg, pty, scope);
        emitted += 1;
    }

    // 2. El resto de parámetros, en su orden, como lo reparte Python: los
    // posicionales de `*args` (una tupla o lista literal se conoce al
    // compilar; una variable, al ejecutar), luego los argumentos por nombre,
    // el `**dict` (literal o de ejecución), el valor por defecto y, si falta,
    // el `TypeError` de Python.
    const needs_rest = c.star_args != null or c.kwargs.len > 0 or c.star_kwargs != null or blk: {
        if (fn_node) |fd| {
            var positional: usize = 0;
            for (fd.data.function_def.params) |p| {
                if (!p.is_vararg and !p.is_kwarg) positional += 1;
            }
            break :blk emitted < positional;
        }
        break :blk false;
    };
    if (needs_rest) {
        if (fn_node) |fd| {
            const params = fd.data.function_def.params;
            const fname = ast.displayName(fd.data.function_def.name);
            // Lo que da `*args`: elementos conocidos (literal) o una variable.
            var star_elems: ?[]*Node = null;
            var star_var: ?*Node = null;
            var star_tuple_len: ?usize = null;
            if (c.star_args) |sa| {
                if (sa.kind == .list) {
                    star_elems = sa.data.list.elements;
                } else if (sa.kind == .tuple) {
                    star_elems = sa.data.tuple.elements;
                } else {
                    star_var = sa;
                    if (self.typeOf(sa)) |st| if (st.kind == .tuple) {
                        star_tuple_len = st.tuple_elems.len;
                    };
                }
            }
            const rt_dict: ?*Node = if (c.star_kwargs) |sk| (if (sk.kind != .dict) sk else null) else null;
            var pi: usize = c.args.len;
            while (pi < params.len) : (pi += 1) {
                const p = params[pi];
                if (p.is_vararg or p.is_kwarg) continue;
                const si = pi - c.args.len; // posición dentro de `*args`
                if (emitted > 0) try self.ws(", ");
                emitted += 1;
                // Un literal: su elemento, si llega.
                if (star_elems) |els| if (si < els.len) {
                    try self.emitExpr(els[si], scope);
                    continue;
                };
                // Una tupla: su campo, si llega.
                if (star_tuple_len) |tl| if (si < tl) {
                    try self.emitExpr(star_var.?, scope);
                    try self.w("[{d}]", .{si});
                    continue;
                };
                // Por nombre.
                var val: ?*Node = null;
                for (c.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, p.name)) val = kw.value;
                }
                if (val == null) if (c.star_kwargs) |sk| if (sk.kind == .dict) {
                    for (sk.data.dict.entries) |entry| {
                        if (entry.key.kind == .string_literal and std.mem.eql(u8, entry.key.data.string_literal.value, p.name)) {
                            val = entry.value;
                        }
                    }
                };
                // Una lista de ejecución: su elemento si es lo bastante larga.
                const list_var = star_var != null and star_tuple_len == null;
                // A parameter that can get its value from several places of
                // different types (the list, `**kwargs`, the default) is
                // dynamic: each source is wrapped.
                const pty_dyn = if (callee_params) |ps| (pi < ps.len and ps[pi].ty.kind == .dynamic) else false;
                if (list_var) {
                    try self.ws("(if (");
                    try self.emitExpr(star_var.?, scope);
                    try self.w(".items.items.len > {d}) ", .{si});
                    const native = self.nodeIsNativeIntList(star_var.?);
                    if (pty_dyn) try self.ws("ZyAny.from(");
                    if (native) try self.ws("__zy_zint(");
                    try self.emitExpr(star_var.?, scope);
                    try self.w(".items.items[{d}]", .{si});
                    if (native) try self.ws(")");
                    if (pty_dyn) try self.ws(")");
                    try self.ws(" else ");
                }
                if (val) |v| {
                    // As the parameter's type, like a positional argument.
                    const vpty: ?*Type = if (callee_params) |ps| (if (pi < ps.len) ps[pi].ty else null) else null;
                    try self.emitCoerced(v, vpty, scope);
                } else {
                    // A runtime `**kwargs` whose values cannot be this
                    // parameter (another type): it never fills it.
                    const dict_fits = if (rt_dict) |d| blk: {
                        if (pty_dyn) break :blk true;
                        const dt = self.typeOf(d) orelse break :blk true;
                        const want_t = if (callee_params) |ps| (if (pi < ps.len) ps[pi].ty else null) else null;
                        if (dt.kind != .dict or dt.elem == null or want_t == null) break :blk true;
                        break :blk dt.elem.?.eql(want_t.?) or (want_t.?.kind == .optional and want_t.?.elem != null and want_t.?.elem.?.eql(dt.elem.?));
                    } else true;
                    // Dynamic `**kwargs` values into a typed parameter: converted.
                    // A `**kwargs` that is itself a dynamic value (a dict
                    // of any keys): its keys are dynamic values too.
                    const dict_any = if (rt_dict) |d| (if (self.typeOf(d)) |dt| dt.kind == .dynamic else false) else false;
                    const dict_dyn_into: ?*Type = if (rt_dict) |d| blk: {
                        if (pty_dyn) break :blk null;
                        const dt = self.typeOf(d) orelse break :blk null;
                        const want_t = if (callee_params) |ps| (if (pi < ps.len) ps[pi].ty else null) else null;
                        if (((dt.kind == .dict and dt.elem != null and dt.elem.?.kind == .dynamic) or dt.kind == .dynamic) and want_t != null) break :blk want_t;
                        break :blk null;
                    } else null;
                    if (dict_dyn_into) |wt| {
                        try self.ws("(if (@constCast(&");
                        try self.emitExpr(rt_dict.?, scope);
                        try self.ws(").get(");
                        if (dict_any) try self.ws("ZyAny.from(");
                        try self.emitStringLiteral(p.name);
                        if (dict_any) try self.ws(")");
                        try self.w(")) |__kv| __zy_dyn_as({s}, __kv) else ", .{try types.zigTypeName(self.arena, wt)});
                    } else if (rt_dict) |d| if (dict_fits) {
                        if (pty_dyn) {
                            try self.ws("(if (@constCast(&");
                            try self.emitExpr(d, scope);
                            try self.ws(").get(");
                            if (dict_any) try self.ws("ZyAny.from(");
                            try self.emitStringLiteral(p.name);
                            if (dict_any) try self.ws(")");
                            try self.ws(")) |__kv| ZyAny.from(__kv) else ");
                        } else {
                            try self.ws("(@constCast(&");
                            try self.emitExpr(d, scope);
                            try self.ws(").get(");
                            try self.emitStringLiteral(p.name);
                            try self.ws(") orelse ");
                        }
                    };
                    if (p.default != null) {
                        const dty: ?*Type = if (callee_params) |ps| (if (pi < ps.len) ps[pi].ty else null) else null;
                        try emitParamDefault(self, p, dty, scope);
                    } else {
                        try self.w("__zy_missing_arg(\"{s}\", \"{s}\")", .{ fname, p.name });
                    }
                    if (dict_dyn_into != null or (rt_dict != null and dict_fits)) try self.ws(")");
                }
                if (list_var) try self.ws(")");
            }
        } else {
            for (c.kwargs) |kw| {
                if (emitted > 0) try self.ws(", ");
                try self.emitExpr(kw.value, scope);
                emitted += 1;
            }
        }
    }

    try self.ws(")");
    if (raise_suffix.len > 0) try self.ws(raise_suffix);
}

// ── Re-exported from the parts in `call/` ──
// string_methods.zig
pub const emitStringMethod = @import("call/string_methods.zig").emitStringMethod;
pub const kwargOf = @import("call/string_methods.zig").kwargOf;
// collection_methods.zig
pub const emitCollectionsMethod = @import("call/collection_methods.zig").emitCollectionsMethod;
pub const emitCollectionMethod = @import("call/collection_methods.zig").emitCollectionMethod;
// bytes_methods.zig
pub const emitBytesMethod = @import("call/bytes_methods.zig").emitBytesMethod;
// iterable_builtins.zig
pub const emitIterArg = @import("call/iterable_builtins.zig").emitIterArg;
pub const emitIterObjAsList = @import("call/iterable_builtins.zig").emitIterObjAsList;
pub const emitListBuiltin = @import("call/iterable_builtins.zig").emitListBuiltin;
pub const iterElemTypeName = @import("call/iterable_builtins.zig").iterElemTypeName;
pub const emitFunctionalBuiltin = @import("call/iterable_builtins.zig").emitFunctionalBuiltin;
pub const emitCallableArg = @import("call/iterable_builtins.zig").emitCallableArg;
pub const kwarg = @import("call/iterable_builtins.zig").kwarg;
pub const emitSetBuiltin = @import("call/iterable_builtins.zig").emitSetBuiltin;
// stdlib_calls.zig
pub const emitStdlibCall = @import("call/stdlib_calls.zig").emitStdlibCall;
pub const emitCallWithTransientArgs = @import("call/stdlib_calls.zig").emitCallWithTransientArgs;
// builtin_calls.zig
pub const emitNamedCall = @import("call/builtin_calls.zig").emitNamedCall;
// method_calls.zig
pub const emitMethodCall = @import("call/method_calls.zig").emitMethodCall;
pub const emitMethodTailArgsFirst = @import("call/method_calls.zig").emitMethodTailArgsFirst;
pub const emitMethodTailArgs = @import("call/method_calls.zig").emitMethodTailArgs;
// arguments.zig
pub const hasVariadicParams = @import("call/arguments.zig").hasVariadicParams;
pub const emitVariadicArgs = @import("call/arguments.zig").emitVariadicArgs;
pub const sharedDefault = @import("call/arguments.zig").sharedDefault;
pub const emitParamDefault = @import("call/arguments.zig").emitParamDefault;
pub const isNoneLike = @import("call/arguments.zig").isNoneLike;
// constructors.zig
// print.zig
pub const emitPrint = @import("call/print.zig").emitPrint;
// type_queries.zig
pub const classIsSubclassOf = @import("call/type_queries.zig").classIsSubclassOf;
pub const builtinTypeName = @import("call/type_queries.zig").builtinTypeName;
pub const emitIsInstance = @import("call/type_queries.zig").emitIsInstance;
pub const isInstanceResult = @import("call/type_queries.zig").isInstanceResult;
pub const emitIsSubclass = @import("call/type_queries.zig").emitIsSubclass;
pub const isSubclassResult = @import("call/type_queries.zig").isSubclassResult;
pub const emitTypeOf = @import("call/type_queries.zig").emitTypeOf;
pub const emitTypeName = @import("call/type_queries.zig").emitTypeName;
pub const emitTypeConst = @import("call/type_queries.zig").emitTypeConst;
pub const builtinTypeRepr = @import("call/type_queries.zig").builtinTypeRepr;
// dynamic_calls.zig
pub const emitDynContainerCall = @import("call/dynamic_calls.zig").emitDynContainerCall;
pub const dynContainerName = @import("call/dynamic_calls.zig").dynContainerName;
pub const emitDynObjCall = @import("call/dynamic_calls.zig").emitDynObjCall;
pub const dynObjCandidates = @import("call/dynamic_calls.zig").dynObjCandidates;
// function_values.zig
pub const calleeIsFuncValue = @import("call/function_values.zig").calleeIsFuncValue;
pub const fnArityOk = @import("call/function_values.zig").fnArityOk;
pub const emitFuncValueCall = @import("call/function_values.zig").emitFuncValueCall;
pub const callbackTrampoline = @import("call/function_values.zig").callbackTrampoline;
pub const emitCallbackTrampolines = @import("call/function_values.zig").emitCallbackTrampolines;


/// Whether `obj(args)`'s arguments go to the class's `__call__` as in any
/// variadic call (`*args` / `**kw` on either side, or bound when it runs).
fn callDunderShared(self: *Codegen, c: ast.Call, cls: []const u8) bool {
    const m = self.m.classMethod(cls, "__call__") orelse return false;
    const fps = m.data.function_def.params;
    const am = @import("call/arguments.zig");
    return fps.len > 0 and (am.hasVariadicParams(fps[1..]) or am.needsBind(c, fps[1..]));
}

/// `obj(args)` to the class's `__call__`, bound when it runs
/// (`beginBind`): its binding, before the call.
pub fn beginCallDunderBind(self: *Codegen, c: ast.Call, cls: []const u8, scope: *Scope) CodegenError!?u32 {
    if (!callDunderShared(self, c, cls)) return null;
    const fps = self.m.classMethod(cls, "__call__").?.data.function_def.params;
    return @import("call/arguments.zig").beginBind(self, c, fps, true, try std.fmt.allocPrint(self.arena, "{s}.__call__", .{ast.displayName(cls)}), cls, scope);
}

/// The arguments of `obj(args)` to the class's `__call__` (specialization
/// `cm`), after the object: as any method's, `*args` and `**kw` collected
/// when it takes them.
pub fn emitCallDunderArgs(self: *Codegen, c: ast.Call, cls: []const u8, cm: []const u8, scope: *Scope, bind: ?u32) CodegenError!void {
    if (self.m.classMethod(cls, "__call__")) |m| {
        const fps = m.data.function_def.params;
        if (callDunderShared(self, c, cls)) if (self.m.methodNamed(cm)) |mi| if (mi.params.len == fps.len) {
            try self.ws(", ");
            try @import("call/arguments.zig").emitBoundArgs(self, c, fps[1..], mi.params[1..], scope, bind);
            return;
        };
    }
    // (In the types of the parameters of the version called: a literal
    // where it takes a value of any type.)
    const spec = self.m.methodNamed(cm);
    for (c.args, 0..) |arg, i| {
        try self.ws(", ");
        const pt: ?*Type = if (spec) |sp| (if (i + 1 < sp.params.len) sp.params[i + 1].ty else null) else null;
        try self.emitCoerced(arg, pt, scope);
    }
    // The parameters after them: by keyword, else their defaults (as any
    // method's: `obj(5)` with `def __call__(self, x, *, add=0)`).
    const saved_tc = self.tail_chosen;
    self.tail_chosen = cm;
    defer self.tail_chosen = saved_tc;
    try @import("call/method_calls.zig").emitMethodTailArgs(self, cls, "__call__", c, 1, scope);
}

/// `f(*xs, **d)` with `f` a closure of fixed parameters (a name, `name`,
/// or a field that holds one, `self.func`): how the arguments fall on them
/// is known only when it runs, so the call is bound then by its
/// `__zy_dyncall` (the rule of `__zy_bind_rt`), its result in the call's
/// type. (A tuple of known length with no `**d` falls on them now: false,
/// the plain call.)
pub fn emitClosureStarCall(self: *Codegen, node: *Node, vt: *Type, name: ?[]const u8, scope: *Scope) CodegenError!bool {
    const c = node.data.call;
    const lps: []ast.Param = if (vt.lambda_node) |ln| switch (@as(*Node, @ptrCast(@alignCast(ln))).kind) {
        .lambda_expr => @as(*Node, @ptrCast(@alignCast(ln))).data.lambda_expr.params,
        .function_def => @as(*Node, @ptrCast(@alignCast(ln))).data.function_def.params,
        else => &.{},
    } else &.{};
    if (@import("call/arguments.zig").hasVariadicParams(lps)) return false;
    const tuple_star = if (c.star_args) |sa| (if (self.typeOf(sa)) |st| st.kind == .tuple else false) else false;
    if (!((c.star_args != null and !tuple_star) or c.star_kwargs != null)) return false;
    const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
        try exceptions.raiseWrap(self)
    else
        .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    const rt = self.typeOf(node);
    const conv = rt != null and rt.?.kind != .dynamic and rt.?.kind != .unknown and rt.?.kind != .void and rt.?.kind != .none;
    // A call that gives nothing: the value the dynamic call returns (None)
    // is dropped, as a statement of that type expects.
    const drop = rt != null and rt.?.kind == .void;
    const dk = self.tmp_counter;
    if (drop) {
        self.tmp_counter += 1;
        try self.w("__zcd{d}: {{ _ = ", .{dk});
    }
    if (conv) try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, rt.?)});
    try self.w("{s}__zy_dyn_call_star_try(ZyAny.from(", .{wr.prefix});
    if (name) |nm| {
        if (self.cur_captures != null and self.cur_captures.?.contains(nm)) {
            try self.w("__zy_unopt_ptr(&{s}.{s}).*", .{ self.capture_recv, try self.sanitizeIdent(nm) });
        } else try self.w("__zy_unopt_ptr(&{s}).*", .{try self.sanitizeIdent(nm)});
    } else {
        try self.ws("__zy_unopt_ptr(&(");
        try self.emitExpr(c.callee, scope);
        try self.ws(")).*");
    }
    try self.ws("), .{");
    for (c.args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(a, scope);
    }
    try self.ws("}, ");
    if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
    try self.ws(", __zy_kwdict(.{");
    for (c.kwargs, 0..) |kw, i| {
        if (i > 0) try self.ws(", ");
        try self.w(".{{ \"{s}\", ", .{kw.name});
        try self.emitExpr(kw.value, scope);
        try self.ws(" }");
    }
    try self.ws("}), ");
    if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
    try self.w("){s}", .{wr.suffix});
    if (conv) try self.ws(")");
    if (drop) try self.w("; break :__zcd{d} {{}}; }}", .{dk});
    return true;
}

/// `f(args)` with `f` a function that may be None (`key=None`, then a
/// function; `ct` the function's type): the function, or Python's
/// TypeError on None.
pub fn emitOptionalClosureCall(self: *Codegen, callee: *Node, ct: *Type, args: []*Node, scope: *Scope) CodegenError!void {
    const use_try = (self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal)) and exceptions.lambdaHasTry(self, ct);
    const wr: exceptions.RaiseWrap = if (use_try) try exceptions.raiseWrap(self) else .{};
    const nw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.ws(wr.prefix);
    // (Named, when the call reads the defaults the closure keeps.)
    const named = try @import("lambda.zig").callReadsDefaults(self, ct, args);
    const k = self.tmp_counter;
    self.tmp_counter += 1;
    const rn = try std.fmt.allocPrint(self.arena, "__zcr{d}", .{k});
    if (named) try self.w("__zcb{d}: {{ const {s} = ", .{ k, rn });
    try self.w("{s}__zy_call_notnone_try(&(", .{nw.prefix});
    const saved_nau = self.no_auto_unwrap;
    self.no_auto_unwrap = true;
    try self.emitExpr(callee, scope);
    self.no_auto_unwrap = saved_nau;
    try self.w(")){s}", .{nw.suffix});
    if (named) try self.w("; break :__zcb{d} {s}", .{ k, rn });
    try @import("lambda.zig").emitClosureCallTail(self, ct, args, use_try, scope, if (named) rn else null);
    if (named) try self.ws("; }");
    try self.ws(wr.suffix);
}

/// A call of a value of no fixed type with keyword arguments: positional
/// ones in a tuple, the keywords in a dict (`__zy_dyn_call_kw_try`).
pub fn emitDynCallStar(self: *Codegen, c: ast.Call, scope: *Scope) CodegenError!void {
    const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
        try exceptions.raiseWrap(self)
    else
        .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.w("{s}__zy_dyn_call_star_try(", .{wr.prefix});
    try self.emitExpr(c.callee, scope);
    try self.ws(", .{");
    for (c.args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(a, scope);
    }
    try self.ws("}, ");
    if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
    try self.ws(", __zy_kwdict(.{");
    for (c.kwargs, 0..) |kw, i| {
        if (i > 0) try self.ws(", ");
        try self.w(".{{ \"{s}\", ", .{kw.name});
        try self.emitExpr(kw.value, scope);
        try self.ws(" }");
    }
    try self.ws("}), ");
    if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
    try self.w("){s}", .{wr.suffix});
}

fn emitDynCallKw(self: *Codegen, c: ast.Call, scope: *Scope) CodegenError!void {
    const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
        try exceptions.raiseWrap(self)
    else
        .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.w("{s}__zy_dyn_call_kw_try(", .{wr.prefix});
    try self.emitExpr(c.callee, scope);
    try self.ws(", .{");
    for (c.args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(a, scope);
    }
    try self.ws("}, __zy_kwdict(.{");
    for (c.kwargs, 0..) |kw, i| {
        if (i > 0) try self.ws(", ");
        try self.w(".{{ \"{s}\", ", .{kw.name});
        try self.emitExpr(kw.value, scope);
        try self.ws(" }");
    }
    try self.w("}})){s}", .{wr.suffix});
}

/// Is parameter `i` of the function behind `mangled` annotated `Any`?
fn anyAnnotated(self: *Codegen, mangled: []const u8, i: usize) bool {
    const base: []const u8 = if (self.m.instanceNamed(mangled)) |inst| inst.base_name else mangled;
    const fnode = self.m.funcs.get(base) orelse return false;
    const ps = fnode.data.function_def.params;
    if (i >= ps.len or ps[i].is_vararg or ps[i].is_kwarg) return false;
    const an = ps[i].type_annot orelse return false;
    return std.mem.eql(u8, an, "Any") or std.mem.endsWith(u8, an, ".Any") or std.mem.endsWith(u8, an, "__Any");
}

/// Whether a class of the program is a metaclass: `type` is among its
/// ancestors.
fn derivesFromType(self: *Codegen, name: []const u8) bool {
    var queue = std.ArrayList([]const u8).empty;
    queue.append(self.arena, name) catch return false;
    var i: usize = 0;
    while (i < queue.items.len and i < 256) : (i += 1) {
        const cn = queue.items[i];
        if (std.mem.eql(u8, cn, "type")) return true;
        const cnode = self.m.classes.get(cn) orelse continue;
        queue.appendSlice(self.arena, cnode.data.class_def.bases) catch return false;
    }
    return false;
}
