// ---- eval / exec (rt_eval.zig) ----
//
// Se pega en el programa generado solo si usa `eval` o `exec` (ver
// codegen/mod.zig). El código llega como texto en ejecución: lo leen el lexer
// y el parser del propio Zython, que el compilador escribe junto al programa
// (`zy-out/zyeval/`), y lo ejecuta un intérprete de árboles sobre valores
// dinámicos (`ZyAny`).
//
// Los nombres se buscan en los locales, luego en los globales (los
// diccionarios de `locals()`/`globals()` o los que se pasen), luego en los
// integrados y por último en las funciones compiladas del programa
// (`__zy_eval_fns`, que emite el generador). Las asignaciones de `exec` van
// al diccionario de locales (el de globales si no hay otro), como en Python.

const __ze_lexer = @import("zyeval/lexer.zig");
const __ze_parser = @import("zyeval/parser.zig");
const __ze_ast = @import("zyeval/ast.zig");

const __ZeDict = ZyDict([]const u8, ZyAny);


const __ZeFlow = enum { normal, brk, cont, ret };

/// Las funciones definidas con `def` dentro de un `exec`: su árbol (el
/// arena de ese `exec` no se libera) y los globales con que se definieron.
/// (`defaults`: the values of its parameters' defaults, computed once
/// where the `def` runs, in that scope, as Python does.)
const __ZeDef = struct { node: *const __ze_ast.Node, g: *__ZeDict, defaults: []const ?ZyAny = &.{} };
var __ze_defs: std.StringHashMapUnmanaged(__ZeDef) = .empty;

/// A function defined by a `def` in an `exec`, as a value.
const __ZeDefFn = struct {
    pub const __zy_pyname = "function";
    pub const __zy_dyncall = __ze_deffn_call;
    def: __ZeDef,
};
fn __ze_deffn_call(p: *anyopaque, _: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
    const f: *__ZeDefFn = @ptrCast(@alignCast(p));
    return __Ze.callDef(f.def, args.iterSlice());
}

const __Ze = struct {
    g: *__ZeDict,
    l: *__ZeDict,
    /// Lo que devuelve un `return` (con `.ret`).
    ret_val: ZyAny = .{ .none = {} },
    /// Un `def` quedó registrado: su árbol tiene que seguir vivo.
    keep: bool = false,
    /// La línea del último `return` (para el error fuera de una función).
    ret_line: usize = 1,

    fn raise(id: u32, comptime fmt: []const u8, args: anytype) __zy_RErr {
        const m = std.fmt.allocPrint(__zy_str_alloc(), fmt, args) catch "";
        return __zy_raise(id, m);
    }

    fn lookup(z: *__Ze, name: []const u8) __zy_RErr!ZyAny {
        if (z.l.get(name)) |v| return v;
        if (z.g.get(name)) |v| return v;
        if (std.mem.eql(u8, name, "None")) return ZyAny.fromNone();
        if (std.mem.eql(u8, name, "True")) return .{ .boolean = true };
        if (std.mem.eql(u8, name, "False")) return .{ .boolean = false };
        // A built-in as a value (`isinstance(n, int)`, `key=len`).
        if (__zy_builtins_attr(name)) |v| return v;
        return raise(__ZY_NAME_ERROR, "name '{s}' is not defined", .{name});
    }

    fn store(z: *__Ze, name: []const u8, v: ZyAny) void {
        z.l.put(__zy_str_alloc().dupe(u8, name) catch @panic("MemoryError"), v);
    }

    fn list(xs: []const ZyAny) ZyAny {
        var out = ZyList(ZyAny).init();
        for (xs) |x| out.append(x);
        return .{ .list = __zy_box_handle(out) };
    }

    /// El texto de un literal, con sus escapes resueltos.
    fn unescape(raw: []const u8) []const u8 {
        if (std.mem.indexOfScalar(u8, raw, '\\') == null) return __zy_str_alloc().dupe(u8, raw) catch @panic("MemoryError");
        var out = std.ArrayList(u8).empty;
        var i: usize = 0;
        while (i < raw.len) : (i += 1) {
            const c = raw[i];
            if (c != '\\' or i + 1 >= raw.len) {
                out.append(__zy_str_alloc(), c) catch @panic("MemoryError");
                continue;
            }
            i += 1;
            const e: u8 = switch (raw[i]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '0' => 0,
                else => raw[i],
            };
            out.append(__zy_str_alloc(), e) catch @panic("MemoryError");
        }
        return out.items;
    }

    fn text(v: ZyAny, repr_: bool) []const u8 {
        if (v == .str and !repr_) return v.str;
        var w = __ZyBuf{};
        if (repr_) v.repr(&w) else v.print(&w);
        return __zy_str_alloc().dupe(u8, w.bytes()) catch @panic("MemoryError");
    }

    // ── Expresiones ──────────────────────────────────────────────────

    fn eval(z: *__Ze, n: *const __ze_ast.Node) __zy_RErr!ZyAny {
        switch (n.data) {
            .int_literal => |x| {
                if (x.value >= std.math.minInt(i64) and x.value <= std.math.maxInt(i64)) return .{ .int = ZyInt.fromI64(@intCast(x.value)) };
                return .{ .float = @floatFromInt(x.value) };
            },
            .float_literal => |x| return .{ .float = x.value },
            .string_literal => |x| return .{ .str = unescape(x.value) },
            .bool_literal => |x| return .{ .boolean = x.value },
            .none_literal => return ZyAny.fromNone(),
            .identifier => |x| return z.lookup(x.name),
            .list => |x| return z.seqOf(x.elements, .list),
            .tuple => |x| return z.seqOf(x.elements, .tuple),
            .set => |x| {
                var s = ZySet(ZyAny).init();
                for (x.elements) |e| s.add(try z.eval(e));
                return .{ .set = __zy_box_handle(s) };
            },
            .dict => |x| {
                var d = ZyDict(ZyAny, ZyAny).init();
                for (x.entries) |en| d.put(try z.eval(en.key), try z.eval(en.value));
                return .{ .dict = __zy_box_handle(d) };
            },
            .unary_op => |u| {
                const v = try z.eval(u.operand);
                return switch (u.op) {
                    .neg => v.neg(),
                    .not => .{ .boolean = !v.truthy() },
                    .bit_not => .{ .int = ZyInt.sub(ZyInt.fromI64(-1), v.asZyInt()) },
                    .pos => v.pos(),
                };
            },
            .binary_op => |b| {
                if (b.op == .logic_and) {
                    const l = try z.eval(b.left);
                    return if (!l.truthy()) l else z.eval(b.right);
                }
                if (b.op == .logic_or) {
                    const l = try z.eval(b.left);
                    return if (l.truthy()) l else z.eval(b.right);
                }
                return binop(b.op, try z.eval(b.left), try z.eval(b.right));
            },
            .chained_cmp => |c| {
                var left = try z.eval(c.operands[0]);
                for (c.ops, 0..) |op, i| {
                    const right = try z.eval(c.operands[i + 1]);
                    const r = try binop(op, left, right);
                    if (!r.truthy()) return .{ .boolean = false };
                    left = right;
                }
                return .{ .boolean = true };
            },
            .if_expr => |x| return if ((try z.eval(x.cond)).truthy()) z.eval(x.then_val) else z.eval(x.else_val),
            .index => |x| {
                const t = try z.eval(x.target);
                const k = try z.eval(x.index);
                if (t == .dict and t.get(k) == null) return raise(__ZY_KEY_ERROR, "{s}", .{text(k, true)});
                if ((t == .list or t == .tuple or t == .str) and k == .int) {
                    const len = t.len();
                    const i = k.asI64();
                    if (i >= len or i < -len) return raise(__ZY_INDEX_ERROR, "index out of range", .{});
                }
                return t.index(k);
            },
            .member => |x| {
                const t = try z.eval(x.target);
                if (__zy_getattr_opt(t, x.name)) |v| return v;
                __zy_no_attr_set(t, x.name);
                return error.ZyRaise;
            },
            .call => |c| return z.call(c),
            // `lambda a: a + x`: a function value, as a `def` of one `return`.
            .lambda_expr => |lm| {
                const al = std.heap.c_allocator;
                const ret = al.create(__ze_ast.Node) catch @panic("MemoryError");
                ret.* = .{ .kind = .return_stmt, .line = n.line, .col = n.col, .data = .{ .return_stmt = .{ .value = lm.body } } };
                const body = al.alloc(*__ze_ast.Node, 1) catch @panic("MemoryError");
                body[0] = ret;
                const fnode = al.create(__ze_ast.Node) catch @panic("MemoryError");
                fnode.* = .{ .kind = .function_def, .line = n.line, .col = n.col, .data = .{ .function_def = .{ .name = "<lambda>", .params = lm.params, .body = body } } };
                z.keep = true;
                const fp = __zy_pool_create(__ZeDefFn);
                fp.* = .{ .def = .{ .node = fnode, .g = z.g, .defaults = try z.defaultsOf(lm.params) } };
                return .{ .obj = __ZyObj.of(fp) };
            },
            .list_comp => |c| {
                var out = ZyList(ZyAny).init();
                try z.comp(c.clauses, 0, c.element, &out);
                return .{ .list = __zy_box_handle(out) };
            },
            else => return raise(__ZY_SYNTAX_ERROR, "eval/exec: this construct is not supported", .{}),
        }
    }

    fn seqOf(z: *__Ze, elems: []const *__ze_ast.Node, comptime kind: enum { list, tuple }) __zy_RErr!ZyAny {
        var out = ZyList(ZyAny).init();
        for (elems) |e| out.append(try z.eval(e));
        return if (kind == .list) .{ .list = __zy_box_handle(out) } else .{ .tuple = __zy_box_handle(out) };
    }

    fn comp(z: *__Ze, clauses: []const __ze_ast.CompClause, i: usize, elem: *const __ze_ast.Node, out: *ZyList(ZyAny)) __zy_RErr!void {
        if (i == clauses.len) {
            out.append(try z.eval(elem));
            return;
        }
        const cl = clauses[i];
        const it = try z.eval(cl.iter);
        for (try iterate(it)) |x| {
            z.store(cl.var_name, x);
            if (cl.cond) |c| if (!(try z.eval(c)).truthy()) continue;
            try z.comp(clauses, i + 1, elem, out);
        }
    }

    /// Los elementos de un iterable (una lista, una tupla, un texto, las
    /// claves de un dict o un set).
    fn iterate(v: ZyAny) __zy_RErr![]const ZyAny {
        switch (v) {
            .list, .tuple, .dict, .set, .str => return v.iterSlice(),
            // An object that iterates (a generator, an iterator).
            .obj => |o| if (o.vt.iter) |f| return f(o.ptr),
            else => {},
        }
        return raise(__ZY_TYPE_ERROR, "'{s}' object is not iterable", .{__zy_type_repr_name(__zy_dyn_typename(v))});
    }

    fn binop(op: __ze_ast.BinOp, a: ZyAny, b: ZyAny) __zy_RErr!ZyAny {
        return switch (op) {
            .add => try ZyAny.arithTry(a, b, '+'),
            .sub => try ZyAny.arithTry(a, b, '-'),
            .mul => try ZyAny.arithTry(a, b, '*'),
            .div => try ZyAny.arithTry(a, b, '/'),
            .floordiv => try ZyAny.arithTry(a, b, 'f'),
            .mod => try ZyAny.arithTry(a, b, 'm'),
            .pow => try ZyAny.arithTry(a, b, 'p'),
            .eq => .{ .boolean = ZyAny.eql(a, b) },
            .neq => .{ .boolean = !ZyAny.eql(a, b) },
            .lt => .{ .boolean = ZyAny.order(a, b) < 0 },
            .le => .{ .boolean = ZyAny.order(a, b) <= 0 },
            .gt => .{ .boolean = ZyAny.order(a, b) > 0 },
            .ge => .{ .boolean = ZyAny.order(a, b) >= 0 },
            .in => .{ .boolean = b.contains(a) },
            .not_in => .{ .boolean = !b.contains(a) },
            .is => .{ .boolean = (a == .none and b == .none) or ZyAny.eql(a, b) },
            .is_not => .{ .boolean = !((a == .none and b == .none) or ZyAny.eql(a, b)) },
            else => raise(__ZY_TYPE_ERROR, "eval/exec: unsupported operator", .{}),
        };
    }

    /// `ZyAny.arith` con la operación elegida en ejecución.
    fn arithRt(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!ZyAny {
        return switch (op) {
            '+' => try ZyAny.arithTry(a, b, '+'),
            '-' => try ZyAny.arithTry(a, b, '-'),
            '*' => try ZyAny.arithTry(a, b, '*'),
            '/' => try ZyAny.arithTry(a, b, '/'),
            'f' => try ZyAny.arithTry(a, b, 'f'),
            'm' => try ZyAny.arithTry(a, b, 'm'),
            else => try ZyAny.arithTry(a, b, 'p'),
        };
    }

    // ── Llamadas ─────────────────────────────────────────────────────

    fn call(z: *__Ze, c: __ze_ast.Call) __zy_RErr!ZyAny {
        var args = std.ArrayList(ZyAny).empty;
        for (c.args) |a| args.append(__zy_coll_alloc(), try z.eval(a)) catch @panic("MemoryError");
        const av = args.items;
        if (c.callee.kind == .member) {
            const recv = try z.eval(c.callee.data.member.target);
            return method(recv, c.callee.data.member.name, av);
        }
        if (c.callee.kind != .identifier) return raise(__ZY_TYPE_ERROR, "eval/exec: object is not callable", .{});
        const name = c.callee.data.identifier.name;
        // Un nombre del código o de los diccionarios tapa a los integrados.
        if (z.l.get(name) orelse z.g.get(name)) |v| {
            // A function value (one of a `def`, a compiled one, a class).
            if (v == .obj) if (v.obj.vt.call) |cf| return cf(v.obj.ptr, "__call__", list(av), ZyAny.fromNone());
            return raise(__ZY_TYPE_ERROR, "'{s}' object is not callable", .{name});
        }
        if (__ze_defs.get(name)) |d| return callDef(d, av);
        if (try builtin(name, av)) |v| return v;
        var arity_seen = false;
        for (__zy_eval_fns) |f| {
            if (!std.mem.eql(u8, f.name, name)) continue;
            arity_seen = true;
            if (f.arity != av.len) continue;
            if (try f.call(av)) |v| return v;
        }
        if (arity_seen) return raise(__ZY_TYPE_ERROR, "{s}() got arguments it cannot take", .{name});
        return raise(__ZY_NAME_ERROR, "name '{s}' is not defined", .{name});
    }

    /// The defaults of `params`, computed here (a parameter without one:
    /// null).
    fn defaultsOf(z: *__Ze, params: []const __ze_ast.Param) __zy_RErr![]const ?ZyAny {
        const out = __zy_coll_alloc().alloc(?ZyAny, params.len) catch @panic("MemoryError");
        for (params, 0..) |p, i| out[i] = if (p.default) |dv| try z.eval(dv) else null;
        return out;
    }
    /// Una función de un `exec`: sus parámetros en un diccionario de locales
    /// nuevo (con los valores por omisión que falten) y su cuerpo.
    fn callDef(d: __ZeDef, a: []const ZyAny) __zy_RErr!ZyAny {
        const fd = d.node.data.function_def;
        const l = __zy_pool_create(__ZeDict);
        l.* = __ZeDict.init();
        var z = __Ze{ .g = d.g, .l = l };
        if (a.len > fd.params.len) return raise(__ZY_TYPE_ERROR, "{s}() takes {d} positional arguments but {d} were given", .{ fd.name, fd.params.len, a.len });
        for (fd.params, 0..) |p, i| {
            if (i < a.len) {
                z.store(p.name, a[i]);
            } else if (i < d.defaults.len and d.defaults[i] != null) {
                z.store(p.name, d.defaults[i].?);
            } else return raise(__ZY_TYPE_ERROR, "{s}() missing required argument: '{s}'", .{ fd.name, p.name });
        }
        const f = try z.exec(fd.body);
        return if (f == .ret) z.ret_val else ZyAny.fromNone();
    }

    fn builtin(name: []const u8, a: []const ZyAny) __zy_RErr!?ZyAny {
        const eq = std.mem.eql;
        if (eq(u8, name, "len") and a.len == 1) return .{ .int = ZyInt.fromI64(a[0].len()) };
        if (eq(u8, name, "isinstance") and a.len == 2) return .{ .boolean = __zy_isinstance_rt(a[0], a[1]) };
        if (eq(u8, name, "str") and a.len == 1) return .{ .str = text(a[0], false) };
        if (eq(u8, name, "repr") and a.len == 1) return .{ .str = text(a[0], true) };
        if (eq(u8, name, "bool") and a.len == 1) return .{ .boolean = a[0].truthy() };
        if (eq(u8, name, "abs") and a.len == 1) return if (ZyAny.order(a[0], .{ .int = ZyInt.fromI64(0) }) < 0) a[0].neg() else a[0];
        if (eq(u8, name, "float") and a.len == 1) {
            if (a[0] == .str) {
                const s = std.mem.trim(u8, a[0].str, " \t\n");
                return .{ .float = std.fmt.parseFloat(f64, s) catch return raise(__ZY_VALUE_ERROR, "could not convert string to float: '{s}'", .{a[0].str}) };
            }
            return .{ .float = a[0].asF64() };
        }
        if (eq(u8, name, "int") and a.len == 1) {
            if (a[0] == .str) {
                const s = std.mem.trim(u8, a[0].str, " \t\n");
                return .{ .int = ZyInt.fromI64(std.fmt.parseInt(i64, s, 10) catch return raise(__ZY_VALUE_ERROR, "invalid literal for int() with base 10: '{s}'", .{a[0].str})) };
            }
            if (a[0] == .float) return .{ .int = ZyInt.fromI64(@intFromFloat(@trunc(a[0].float))) };
            return .{ .int = a[0].asZyInt() };
        }
        if ((eq(u8, name, "min") or eq(u8, name, "max")) and a.len >= 1) {
            const xs = if (a.len == 1) try iterate(a[0]) else a;
            if (xs.len == 0) return raise(__ZY_VALUE_ERROR, "{s}() iterable argument is empty", .{name});
            var best = xs[0];
            for (xs[1..]) |x| {
                const o = ZyAny.order(x, best);
                if ((eq(u8, name, "min") and o < 0) or (eq(u8, name, "max") and o > 0)) best = x;
            }
            return best;
        }
        if (eq(u8, name, "sum") and a.len >= 1) {
            var t: ZyAny = if (a.len == 2) a[1] else .{ .int = ZyInt.fromI64(0) };
            for (try iterate(a[0])) |x| t = ZyAny.arith(t, x, '+');
            return t;
        }
        if (eq(u8, name, "range") and a.len >= 1 and a.len <= 3) {
            const lo: i64 = if (a.len == 1) 0 else a[0].asI64();
            const hi: i64 = if (a.len == 1) a[0].asI64() else a[1].asI64();
            const st: i64 = if (a.len == 3) a[2].asI64() else 1;
            if (st == 0) return raise(__ZY_VALUE_ERROR, "range() arg 3 must not be zero", .{});
            var out = ZyList(ZyAny).init();
            var i = lo;
            while ((st > 0 and i < hi) or (st < 0 and i > hi)) : (i += st) out.append(ZyAny{ .int = ZyInt.fromI64(i) });
            return .{ .list = __zy_box_handle(out) };
        }
        if ((eq(u8, name, "list") or eq(u8, name, "tuple")) and a.len <= 1) {
            const xs = if (a.len == 0) &[_]ZyAny{} else try iterate(a[0]);
            const l = list(xs);
            return if (eq(u8, name, "list")) l else .{ .tuple = l.list };
        }
        if (eq(u8, name, "sorted") and a.len == 1) {
            const l = list(try iterate(a[0]));
            const items = l.asList().items.items;
            std.mem.sort(ZyAny, items, {}, struct {
                fn lt(_: void, x: ZyAny, y: ZyAny) bool {
                    return ZyAny.order(x, y) < 0;
                }
            }.lt);
            return l;
        }
        // (The program's own `round` and `divmod`: half to even, the
        // ZeroDivisionError.)
        if (eq(u8, name, "round") and a.len >= 1 and a.len <= 2) {
            if (a.len == 2 and a[1] != .none) return __zy_round(a[0], a[1]);
            return __zy_round(a[0], null);
        }
        if (eq(u8, name, "divmod") and a.len == 2) {
            const qm = try __zy_divmod_try(a[0], a[1]);
            return .{ .tuple = list(&.{ qm[0], qm[1] }).list };
        }
        if (eq(u8, name, "print")) {
            var w = __ZyBuf{};
            for (a, 0..) |x, i| {
                if (i > 0) w.writeAll(" ");
                x.print(&w);
            }
            w.writeAll("\n");
            w.flush();
            return ZyAny.fromNone();
        }
        return null;
    }

    /// Los métodos de los valores (`xs.append(v)`, `s.upper()`, `d.get(k)`).
    fn method(r: ZyAny, name: []const u8, a: []const ZyAny) __zy_RErr!ZyAny {
        const eq = std.mem.eql;
        if (r == .str) {
            const s = r.str;
            if (eq(u8, name, "upper") or eq(u8, name, "lower")) {
                const out = __zy_str_alloc().alloc(u8, s.len) catch @panic("MemoryError");
                for (s, 0..) |ch, i| out[i] = if (eq(u8, name, "upper")) std.ascii.toUpper(ch) else std.ascii.toLower(ch);
                return .{ .str = out };
            }
            if (eq(u8, name, "strip") and a.len == 0) return .{ .str = std.mem.trim(u8, s, " \t\n\r") };
            if (eq(u8, name, "startswith") and a.len == 1) return .{ .boolean = std.mem.startsWith(u8, s, a[0].str) };
            if (eq(u8, name, "endswith") and a.len == 1) return .{ .boolean = std.mem.endsWith(u8, s, a[0].str) };
            if (eq(u8, name, "replace") and a.len == 2) return .{ .str = std.mem.replaceOwned(u8, __zy_str_alloc(), s, a[0].str, a[1].str) catch @panic("MemoryError") };
            if (eq(u8, name, "split")) {
                var out = ZyList(ZyAny).init();
                if (a.len == 0) {
                    var it = std.mem.tokenizeAny(u8, s, " \t\n\r");
                    while (it.next()) |p| out.append(ZyAny{ .str = p });
                } else {
                    var it = std.mem.splitSequence(u8, s, a[0].str);
                    while (it.next()) |p| out.append(ZyAny{ .str = p });
                }
                return .{ .list = __zy_box_handle(out) };
            }
            if (eq(u8, name, "join") and a.len == 1) {
                var out = std.ArrayList(u8).empty;
                for (try iterate(a[0]), 0..) |x, i| {
                    if (i > 0) out.appendSlice(__zy_str_alloc(), s) catch @panic("MemoryError");
                    out.appendSlice(__zy_str_alloc(), text(x, false)) catch @panic("MemoryError");
                }
                return .{ .str = out.items };
            }
        }
        if (r == .list) {
            if (eq(u8, name, "append") and a.len == 1) {
                r.append(a[0]);
                return ZyAny.fromNone();
            }
            if (eq(u8, name, "pop")) return if (a.len == 0) r.pop() else r.popAt(a[0]);
        }
        if (r == .dict) {
            if (eq(u8, name, "get")) return r.get(a[0]) orelse (if (a.len > 1) a[1] else ZyAny.fromNone());
            if (eq(u8, name, "keys")) return list(r.keys().items.items);
        }
        if (r == .set and eq(u8, name, "add") and a.len == 1) {
            r.add(a[0]);
            return ZyAny.fromNone();
        }
        // Un método de una clase del programa (`__zy_eval_meths`): el objeto
        // va como primer argumento; la entrada de otra clase no lo acepta.
        if (r == .obj) {
            var all = std.ArrayList(ZyAny).empty;
            all.append(__zy_coll_alloc(), r) catch @panic("MemoryError");
            all.appendSlice(__zy_coll_alloc(), a) catch @panic("MemoryError");
            for (__zy_eval_meths) |m| {
                // (A method of its class or of one it inherits.)
                if (!eq(u8, m.name, name) or m.arity != all.items.len or !r.obj.vt.isa(m.owner)) continue;
                if (try m.call(all.items)) |v| return v;
            }
        }
        __zy_no_attr_set(r, name);
        return error.ZyRaise;
    }

    // ── Sentencias (exec) ────────────────────────────────────────────

    fn exec(z: *__Ze, body: []const *__ze_ast.Node) __zy_RErr!__ZeFlow {
        for (body) |s| {
            const f = try z.stmt(s);
            if (f != .normal) return f;
        }
        return .normal;
    }

    fn assignTo(z: *__Ze, target: *const __ze_ast.Node, v: ZyAny) __zy_RErr!void {
        switch (target.data) {
            .identifier => |x| z.store(x.name, v),
            .index => |x| (try z.eval(x.target)).setIndex(try z.eval(x.index), v),
            .member => |x| {
                const t = try z.eval(x.target);
                if (!__zy_setattr_ok(t, x.name, v)) {
                    __zy_no_attr_set(t, x.name);
                    return error.ZyRaise;
                }
            },
            .tuple => |x| try z.unpack(x.elements, v),
            else => return raise(__ZY_SYNTAX_ERROR, "cannot assign to this expression", .{}),
        }
    }

    fn unpack(z: *__Ze, targets: []const *__ze_ast.Node, v: ZyAny) __zy_RErr!void {
        const xs = try iterate(v);
        if (xs.len != targets.len) return raise(__ZY_VALUE_ERROR, "not enough values to unpack (expected {d}, got {d})", .{ targets.len, xs.len });
        for (targets, xs) |t, x| try z.assignTo(t, x);
    }

    fn stmt(z: *__Ze, s: *const __ze_ast.Node) __zy_RErr!__ZeFlow {
        switch (s.data) {
            .expr_stmt => |x| _ = try z.eval(x.expr),
            .pass_stmt => {},
            .break_stmt => return .brk,
            .continue_stmt => return .cont,
            .assign => |a| {
                const v = try z.eval(a.value);
                if (a.target_node) |t| try z.assignTo(t, v) else z.store(a.target, v);
                for (a.extra_targets) |t| try z.assignTo(t, v);
            },
            .aug_assign => |a| {
                const op: u8 = switch (a.op) {
                    .add => '+',
                    .sub => '-',
                    .mul => '*',
                    .div => '/',
                    .floordiv => 'f',
                    .mod => 'm',
                    .pow => 'p',
                    else => return raise(__ZY_SYNTAX_ERROR, "eval/exec: unsupported operator", .{}),
                };
                if (a.target_node) |t| {
                    try z.assignTo(t, try arithRt(try z.eval(t), try z.eval(a.value), op));
                } else {
                    z.store(a.target, try arithRt(try z.lookup(a.target), try z.eval(a.value), op));
                }
            },
            .tuple_unpack => |t| {
                const xs = try iterate(try z.eval(t.value));
                if (xs.len != t.targets.len) return raise(__ZY_VALUE_ERROR, "not enough values to unpack (expected {d}, got {d})", .{ t.targets.len, xs.len });
                for (t.targets, xs) |nm, x| z.store(nm, x);
            },
            .if_stmt => |i| {
                if ((try z.eval(i.cond)).truthy()) return z.exec(i.then_body);
                if (i.else_body) |eb| return z.exec(eb);
            },
            .while_stmt => |w| {
                while ((try z.eval(w.cond)).truthy()) {
                    const f = try z.exec(w.body);
                    if (f == .brk) break;
                    if (f == .ret) return .ret;
                }
            },
            .return_stmt => |r| {
                z.ret_val = if (r.value) |v| try z.eval(v) else ZyAny.fromNone();
                z.ret_line = s.line;
                return .ret;
            },
            .function_def => |fd| {
                const d = __ZeDef{ .node = s, .g = z.g, .defaults = try z.defaultsOf(fd.params) };
                __ze_defs.put(__zy_heap, __zy_str_alloc().dupe(u8, fd.name) catch @panic("MemoryError"), d) catch @panic("MemoryError");
                z.keep = true;
                // The name holds the function (`ns["f"](21)` after the exec).
                const fp = __zy_pool_create(__ZeDefFn);
                fp.* = .{ .def = d };
                z.store(fd.name, .{ .obj = __ZyObj.of(fp) });
            },
            .for_stmt => |f| {
                const it = try z.eval(f.iter);
                // Una copia: el cuerpo puede cambiar la lista.
                const xs = try iterate(it);
                const copy = __zy_coll_alloc().dupe(ZyAny, xs) catch @panic("MemoryError");
                for (copy) |x| {
                    z.store(f.var_name, x);
                    const fl = try z.exec(f.body);
                    if (fl == .brk) break;
                    if (fl == .ret) return .ret;
                }
            },
            // `import m`, `from m import f, *`: a module the program has. Its
            // functions are the program's own, which the code run here calls
            // by name (`__zy_eval_fns`); `import m` binds the module.
            .import_stmt => |im| {
                const mods = __zy_sys_modules();
                const top = im.module[0 .. std.mem.indexOfScalar(u8, im.module, '.') orelse im.module.len];
                const m = @constCast(&mods).get(im.module) orelse return raise(__ZY_MODULE_NOT_FOUND_ERROR, "No module named '{s}'", .{im.module});
                if (!im.is_from) {
                    if (im.alias) |a| z.store(a, m) else z.store(top, @constCast(&mods).get(top) orelse m);
                } else if (!im.star) for (im.names) |n| {
                    var known = false;
                    for (__zy_eval_fns) |f| if (std.mem.eql(u8, f.name, n.name)) {
                        known = true;
                    };
                    if (!known) return raise(__ZY_IMPORT_ERROR, "cannot import name '{s}' from '{s}'", .{ n.name, im.module });
                };
            },
            else => return raise(__ZY_SYNTAX_ERROR, "exec: this statement is not supported", .{}),
        }
        return .normal;
    }
};

/// Lee `src` con el parser de Zython. El árbol vive en `arena`.
fn __ze_parse(arena: std.mem.Allocator, src: []const u8) __zy_RErr![]*__ze_ast.Node {
    const text = std.mem.concat(arena, u8, &.{ src, "\n" }) catch @panic("MemoryError");
    var lx = __ze_lexer.Lexer.init(arena, text);
    const toks = lx.tokenize() catch return __Ze.raise(__ZY_SYNTAX_ERROR, "invalid syntax (<string>, line 1)", .{});
    var p = __ze_parser.Parser.init(arena, toks);
    const prog = p.parseProgram() catch return __Ze.raise(__ZY_SYNTAX_ERROR, "invalid syntax (<string>, line 1)", .{});
    return prog.data.program.body;
}

/// `compile(source, filename, mode)`: the source itself (what `eval`/`exec`
/// run), once it reads; SyntaxError with its location when it does not.
fn __zy_compile_try(src: []const u8, filename: []const u8, flags: i64) __zy_RErr![]const u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = std.mem.concat(a, u8, &.{ src, "\n" }) catch @panic("MemoryError");
    var lx = __ze_lexer.Lexer.init(a, text);
    var line: usize = 1;
    var col: usize = 1;
    var ok = false;
    // Whether the source ended before the statement did (an open block, a
    // bracket or a string still open at its end).
    var at_end = false;
    if (lx.tokenize()) |toks| {
        var p = __ze_parser.Parser.init(a, toks);
        if (p.parseProgram()) |_| {
            ok = true;
        } else |_| {
            line = if (p.err_line > 0) p.err_line else 1;
            col = if (p.err_col > 0) p.err_col else 1;
            const tail = std.mem.trimEnd(u8, src, " \t\n");
            var last_line: usize = 1;
            for (tail) |ch| last_line += @intFromBool(ch == '\n');
            const last_start = if (std.mem.lastIndexOfScalar(u8, tail, '\n')) |k| k + 1 else 0;
            at_end = line > last_line or (line == last_line and col > tail.len - last_start);
        }
    } else |_| {
        // (The tokens did not end: a bracket or a triple-quoted string.)
        at_end = true;
    }
    if (ok) return src;
    // `PyCF_ALLOW_INCOMPLETE_INPUT` (codeop): input that ends too soon.
    if (flags & 0x4000 != 0 and at_end) return __zy_raise(__ZY_INCOMPLETE_INPUT_ERROR, "incomplete input");
    // The line as written, within the source.
    var it = std.mem.splitScalar(u8, src, '\n');
    var n: usize = 1;
    var last: []const u8 = "";
    var found: ?[]const u8 = null;
    while (it.next()) |l| : (n += 1) {
        if (l.len > 0) last = l;
        if (n == line) found = l;
    }
    var lt = found orelse last;
    if (lt.len == 0) lt = last;
    if (found == null) {
        line = n - 1;
        if (line == 0) line = 1;
    }
    if (col > lt.len + 1) col = lt.len + 1;
    var xs = ZyList(ZyAny).init();
    xs.append(ZyAny{ .str = __zy_str_dupe(filename) });
    xs.append(ZyAny.from(ZyInt.fromI64(@intCast(line))));
    xs.append(ZyAny.from(ZyInt.fromI64(@intCast(col))));
    xs.append(ZyAny{ .str = std.mem.concat(__zy_str_alloc(), u8, &.{ lt, "\n" }) catch @panic("MemoryError") });
    var args = ZyList(ZyAny).init();
    args.append(ZyAny{ .str = "invalid syntax" });
    args.append(ZyAny{ .tuple = __zy_box_handle(xs) });
    const err = __zy_raise(__ZY_SYNTAX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "invalid syntax ({s}, line {d})", .{ filename, line }) catch "invalid syntax");
    __zy_exc.args = .{ .tuple = __zy_box_handle(args) };
    return err;
}
fn __zy_compile(src: []const u8, filename: []const u8, flags: i64) []const u8 {
    return __zy_compile_try(src, filename, flags) catch __zy_unhandled();
}

/// `eval(código, globales, locales)`: el valor de la expresión.
fn __zy_eval_try(src0: []const u8, g: *__ZeDict, l: *__ZeDict) __zy_RErr!ZyAny {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    // (`eval` takes an expression with spaces and tabs before it, as CPython
    // strips them.)
    const src = std.mem.trimStart(u8, src0, " \t");
    const body = try __ze_parse(arena.allocator(), src);
    if (body.len != 1 or body[0].kind != .expr_stmt) return __Ze.raise(__ZY_SYNTAX_ERROR, "invalid syntax", .{});
    var z = __Ze{ .g = g, .l = l };
    return z.eval(body[0].data.expr_stmt.expr);
}
fn __zy_eval(src: []const u8, g: *__ZeDict, l: *__ZeDict) ZyAny {
    return __zy_eval_try(src, g, l) catch __zy_unhandled();
}

/// `exec(código, globales, locales)`: ejecuta las sentencias.
fn __zy_exec_try(src: []const u8, g: *__ZeDict, l: *__ZeDict) __zy_RErr!void {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    var z = __Ze{ .g = g, .l = l };
    // Si el código definió funciones, su árbol sigue en uso.
    defer if (!z.keep) arena.deinit();
    const body = try __ze_parse(arena.allocator(), src);
    const f = try z.exec(body);
    if (f == .ret) return __Ze.raise(__ZY_SYNTAX_ERROR, "'return' outside function (<string>, line {d})", .{z.ret_line});
}
fn __zy_exec(src: []const u8, g: *__ZeDict, l: *__ZeDict) void {
    __zy_exec_try(src, g, l) catch __zy_unhandled();
}

/// Un diccionario del programa como el de `eval`: el mismo si ya es
/// `dict[str, dinámico]` (así `exec` lo cambia de verdad), si no, una copia.
fn __ze_dict(d: anytype) *__ZeDict {
    const T = @TypeOf(d);
    const p = __zy_pool_create(__ZeDict);
    if (comptime T == __ZeDict) {
        p.* = d;
        return p;
    }
    p.* = __ZeDict.init();
    // A dynamic value holding a dict: its entries.
    if (comptime T == ZyAny) {
        if (d == .dict) for (d.asDict().items.items) |e| if (e.used) {
            if (e.key == .str) p.put(e.key.str, e.value);
        };
        return p;
    }
    for (d.items.items) |e| if (e.used) p.put(e.key, ZyAny.from(e.value));
    return p;
}

/// Tras `exec(código, d)` con un `d` de tipo concreto (se trabajó sobre una
/// copia dinámica): lo que cambió vuelve a `d`, si cabe en su tipo.
fn __ze_back(d: anytype, copy: *__ZeDict) void {
    const T = @TypeOf(d);
    if (comptime T == __ZeDict) return; // era el mismo
    if (comptime T == ZyAny) {
        if (d == .dict) for (copy.items.items) |e| if (e.used) d.asDict().put(ZyAny.from(e.key), e.value);
        return;
    }
    const V = @FieldType(T.__ZEntry, "value");
    var dd = d;
    for (copy.items.items) |e| if (e.used) {
        if (__ze_arg(V, e.value)) |v| dd.put(e.key, v);
    };
}

