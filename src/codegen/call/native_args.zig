//! A call to a native function or method of the standard library (a
//! `Member` or `ObjMethod` of stdlib/mod.zig) bound to its parameters by
//! CPython's rule: positional arguments first, then by name, then the
//! defaults; an argument left over, one given twice, an unknown keyword or a
//! required parameter left out is a TypeError when the call runs. The one
//! rule every call to them goes through: a module function (`math.gcd(a,
//! b, c)`), a method of a typed runtime object (`h.hexdigest()`) and the
//! same method of one held in a dynamic value.

const std = @import("std");
const stdlib = @import("../../stdlib/mod.zig");
const ast = @import("../../ast.zig");
const Node = ast.Node;
const codegen = @import("../mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("../scope.zig").Scope;
const exceptions = @import("../exceptions.zig");

/// The parameters of a native function, as its table declares them.
pub const Sig = struct {
    /// The Python name, for the TypeError messages.
    name: []const u8,
    symbol: []const u8,
    args: []const stdlib.ArgKind,
    /// The name of each parameter (by-name arguments go to theirs).
    names: []const []const u8,
    /// The Zig expression of each default; empty (or past the end) is a
    /// required parameter.
    defaults: []const []const u8,
    /// How many of the first parameters are positional-only.
    pos_only: usize = 0,
    /// How many of the last parameters are keyword-only.
    kw_only: usize = 0,
    /// The last positional parameter is `*args`: it takes the positional
    /// arguments past the others, as a slice.
    vararg: bool = false,
    raises: []const []const u8 = &.{},

    pub fn ofMember(m: stdlib.Member) Sig {
        return .{ .name = m.name, .symbol = m.symbol, .args = m.args orelse &.{}, .names = m.arg_names, .defaults = m.defaults, .pos_only = m.pos_only, .kw_only = m.kw_only, .vararg = m.vararg, .raises = m.raises };
    }

    pub fn ofMethod(m: stdlib.ObjMethod) Sig {
        return .{ .name = m.name, .symbol = m.symbol, .args = m.args, .names = m.arg_names, .defaults = m.defaults, .pos_only = m.pos_only, .kw_only = m.kw_only, .vararg = m.vararg, .raises = m.raises };
    }

    /// How many parameters take positional arguments (`*args` included).
    fn positional(s: Sig) usize {
        return s.args.len - s.kw_only;
    }

    fn default(s: Sig, i: usize) ?[]const u8 {
        if (i < s.defaults.len and s.defaults[i].len > 0) return s.defaults[i];
        return null;
    }

    fn paramName(s: Sig, i: usize) []const u8 {
        return if (i < s.names.len) s.names[i] else "?";
    }
};

/// Where each parameter's value comes from.
pub const Slot = union(enum) {
    /// An argument of the call (positional or by name).
    arg: *Node,
    /// The `*args` parameter: the positional arguments past the others.
    rest: []const *Node,
    /// Left out: the Zig expression of its default.
    default: []const u8,
    /// Left out, with a `**d` in the call: what `d` holds for it, else its
    /// default (null: required).
    from_kw: ?[]const u8,
};

pub const Bound = union(enum) {
    ok: []Slot,
    /// The TypeError's message (CPython's).
    err: []const u8,
};

/// The call `c` bound to the parameters of `s`.
pub fn bind(arena: std.mem.Allocator, s: Sig, c: ast.Call) !Bound {
    const slots = try arena.alloc(?Slot, s.args.len);
    @memset(slots, null);
    const npos = s.positional();
    const fixed = if (s.vararg) npos - 1 else npos;
    if (c.args.len > fixed and !s.vararg) return .{ .err = try tooMany(arena, s, c.args.len) };
    for (c.args[0..@min(c.args.len, fixed)], 0..) |a, i| slots[i] = .{ .arg = a };
    if (s.vararg) slots[npos - 1] = .{ .rest = if (c.args.len > fixed) c.args[fixed..] else &.{} };
    for (c.kwargs) |kw| {
        const j = for (s.names, 0..) |n, k| {
            if (k < s.args.len and !(s.vararg and k == npos - 1) and std.mem.eql(u8, n, kw.name)) break k;
        } else return .{ .err = try std.fmt.allocPrint(arena, "{s}() got an unexpected keyword argument '{s}'", .{ s.name, kw.name }) };
        if (j < s.pos_only) return .{ .err = try std.fmt.allocPrint(arena, "{s}() got some positional-only arguments passed as keyword arguments: '{s}'", .{ s.name, kw.name }) };
        if (slots[j] != null) return .{ .err = try std.fmt.allocPrint(arena, "{s}() got multiple values for argument '{s}'", .{ s.name, kw.name }) };
        slots[j] = .{ .arg = kw.value };
    }
    // Required ones left out: the positional ones are named first, as
    // CPython does.
    var missing: std.ArrayListUnmanaged([]const u8) = .empty;
    var missing_kw: std.ArrayListUnmanaged([]const u8) = .empty;
    for (slots, 0..) |*sl, i| {
        if (sl.* != null) continue;
        if (c.star_kwargs != null) {
            sl.* = .{ .from_kw = s.default(i) };
        } else if (s.default(i)) |d| {
            sl.* = .{ .default = d };
        } else {
            try (if (i < npos) &missing else &missing_kw).append(arena, s.paramName(i));
        }
    }
    if (missing.items.len > 0) return .{ .err = try missingMsg(arena, s.name, missing.items, false) };
    if (missing_kw.items.len > 0) return .{ .err = try missingMsg(arena, s.name, missing_kw.items, true) };
    const out = try arena.alloc(Slot, slots.len);
    for (slots, 0..) |sl, i| out[i] = sl.?;
    return .{ .ok = out };
}

/// Whether the call `c` binds to `s` (no TypeError).
pub fn fits(arena: std.mem.Allocator, s: Sig, c: ast.Call) !bool {
    if (c.star_args != null) return false;
    return (try bind(arena, s, c)) == .ok;
}

/// `f() takes 2 positional arguments but 3 were given` (or "from 1 to 2").
fn tooMany(arena: std.mem.Allocator, s: Sig, given: usize) ![]const u8 {
    const npos = s.positional();
    var min: usize = 0;
    for (0..npos) |i| {
        if (s.default(i) == null) min = i + 1;
    }
    const were: []const u8 = if (given == 1) "was" else "were";
    if (min == npos) return std.fmt.allocPrint(arena, "{s}() takes {d} positional argument{s} but {d} {s} given", .{ s.name, npos, if (npos == 1) "" else "s", given, were });
    return std.fmt.allocPrint(arena, "{s}() takes from {d} to {d} positional arguments but {d} {s} given", .{ s.name, min, npos, given, were });
}

/// `f() missing 2 required positional arguments: 'a' and 'b'`.
fn missingMsg(arena: std.mem.Allocator, name: []const u8, names: []const []const u8, kw: bool) ![]const u8 {
    var list: std.ArrayListUnmanaged(u8) = .empty;
    for (names, 0..) |n, i| {
        if (i > 0) try list.appendSlice(arena, if (i + 1 == names.len) (if (names.len > 2) ", and " else " and ") else ", ");
        try list.appendSlice(arena, try std.fmt.allocPrint(arena, "'{s}'", .{n}));
    }
    return std.fmt.allocPrint(arena, "{s}() missing {d} required {s} argument{s}: {s}", .{ name, names.len, if (kw) "keyword-only" else "positional", if (names.len == 1) "" else "s", list.items });
}

/// The receiver of a method call, written before the arguments.
pub const Recv = union(enum) {
    none,
    /// An expression (`.?` after it: an optional that holds the object).
    node: struct { n: *Node, unwrap: bool = false },
    /// Zig text already at hand (`__v3`).
    text: []const u8,
};

/// Whether a call to `s` uses its raising form (`<symbol>_try`): when the
/// program can catch what it raises (a TypeError of a call that does not
/// fit included).
fn usesTry(self: *Codegen, s: Sig, bound: Bound) bool {
    if (bound == .err) return exceptions.anyCaught(self, &.{"TypeError"});
    return exceptions.anyCaught(self, s.raises);
}

/// Whether a call with a `**d` may give CPython's TypeError of a key that
/// does not fit (checked when it runs) to a handler of the program.
fn kwCaught(self: *Codegen, c: ast.Call) bool {
    return c.star_kwargs != null and exceptions.anyCaught(self, &.{"TypeError"});
}

/// Whether the call `c` to `s` may raise something the program catches
/// (for the analysis of what a `try` body raises).
pub fn raises(self: *Codegen, s: Sig, c: ast.Call) bool {
    if (c.star_args != null) return exceptions.anyCaught(self, s.raises) or exceptions.anyCaught(self, &.{"TypeError"});
    const bound = bind(self.arena, s, c) catch return true;
    return usesTry(self, s, bound) or kwCaught(self, c);
}

/// The call: `<symbol>(<recv>, <args>...)`, each argument in the type of its
/// parameter, wrapped so what it raises reaches the handler; or, when the
/// call does not fit, the TypeError (as the type the call would give).
pub fn emitCall(self: *Codegen, s: Sig, recv: Recv, c: ast.Call, scope: *Scope) CodegenError!void {
    // `f(*xs)`: how many arguments it gives is known only when it runs.
    if (c.star_args != null) return emitStarCall(self, s, recv, c, scope);
    const bound = try bind(self.arena, s, c);
    const use_try = usesTry(self, s, bound);
    const kw_try = bound == .ok and kwCaught(self, c);
    const wrap: exceptions.RaiseWrap = if (use_try or kw_try) try exceptions.raiseWrap(self) else .{};
    try self.ws(wrap.prefix);
    // `f(a, **d)`: what `d` holds is known only when it runs, so the call is
    // checked then, by the same rule (`__zy_native_check`: runtime/33's
    // `__zy_bind_rt`), before it is made; `d` is evaluated once.
    var kd: ?[]const u8 = null;
    if (c.star_kwargs != null and bound == .ok) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        kd = try std.fmt.allocPrint(self.arena, "__zy_kd{d}", .{n});
        try self.w("(__zy_kb{d}: {{ const {s} = ", .{ n, kd.? });
        try self.emitExpr(c.star_kwargs.?, scope);
        try self.w("; break :__zy_kb{d} if (__zy_native_check(", .{n});
        try emitRtSig(self, s);
        try self.w(", {d}, ", .{c.args.len});
        try emitKwNames(self, c);
        try self.w(", {s})) |__zy_m| __zy_native_type_error{s}(@TypeOf({s}{s}), __zy_m) else ", .{ kd.?, if (kw_try) "_try" else "", s.symbol, if (use_try) "_try" else "" });
    }
    switch (bound) {
        .err => |msg| {
            try self.w("__zy_native_type_error{s}(@TypeOf({s}), ", .{ if (use_try) "_try" else "", s.symbol });
            try emitStringLit(self, msg);
            try self.ws(")");
        },
        .ok => |slots| {
            const sym = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ s.symbol, if (use_try) "_try" else "" });
            try self.w("{s}(", .{sym});
            const off: usize = if (recv == .none) 0 else 1;
            switch (recv) {
                .none => {},
                .node => |r| {
                    try self.emitExpr(r.n, scope);
                    if (r.unwrap) try self.ws(".?");
                },
                .text => |t| try self.ws(t),
            }
            for (slots, 0..) |sl, i| {
                if (i + off > 0) try self.ws(", ");
                try emitSlot(self, s, sym, sl, i, i + off, kd, scope);
            }
            try self.ws(")");
        },
    }
    if (kd != null) try self.ws("; })");
    try self.ws(wrap.suffix);
}

/// `f(a, *xs, k=v, **d)`: the positional arguments `xs` adds are known only
/// when it runs, so the call is bound then, by the same rule
/// (`__zy_native_check` in runtime/33_native_args.zig): each parameter
/// past the call's own positional arguments takes the next item of `xs`,
/// else its keyword, else its default. What can be told now (an unknown
/// keyword, one given twice by position and name) is told now.
fn emitStarCall(self: *Codegen, s: Sig, recv: Recv, c: ast.Call, scope: *Scope) CodegenError!void {
    const npos = s.positional();
    const fixed = if (s.vararg) npos - 1 else npos;
    const nargs = c.args.len;
    const static_err: ?[]const u8 = blk: {
        if (!s.vararg and nargs > fixed) break :blk try tooMany(self.arena, s, nargs);
        for (c.kwargs) |kw| {
            const j = kwIndex(s, kw.name) orelse break :blk try std.fmt.allocPrint(self.arena, "{s}() got an unexpected keyword argument '{s}'", .{ s.name, kw.name });
            if (j < s.pos_only) break :blk try std.fmt.allocPrint(self.arena, "{s}() got some positional-only arguments passed as keyword arguments: '{s}'", .{ s.name, kw.name });
            if (j < @min(nargs, fixed)) break :blk try std.fmt.allocPrint(self.arena, "{s}() got multiple values for argument '{s}'", .{ s.name, kw.name });
        }
        // A required keyword-only one nothing can give.
        if (c.star_kwargs == null) for (fixed..s.args.len) |i| {
            if (s.vararg and i == npos - 1) continue;
            if (i >= npos and s.default(i) == null and explicitKw(s, c, i) == null)
                break :blk try missingMsg(self.arena, s.name, &.{s.paramName(i)}, true);
        };
        break :blk null;
    };
    const ty_try = exceptions.anyCaught(self, &.{"TypeError"});
    const use_try = static_err == null and exceptions.anyCaught(self, s.raises);
    const wrap: exceptions.RaiseWrap = if (use_try or ty_try) try exceptions.raiseWrap(self) else .{};
    try self.ws(wrap.prefix);
    defer self.ws(wrap.suffix) catch {};
    if (static_err) |msg| {
        try self.w("__zy_native_type_error{s}(@TypeOf({s}), ", .{ if (ty_try) "_try" else "", s.symbol });
        try emitStringLit(self, msg);
        try self.ws(")");
        return;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const sa = try std.fmt.allocPrint(self.arena, "__zy_sa{d}", .{n});
    const kd: ?[]const u8 = if (c.star_kwargs != null) try std.fmt.allocPrint(self.arena, "__zy_kd{d}", .{n}) else null;
    try self.w("(__zy_kb{d}: {{ const {s} = __zy_native_star(", .{ n, sa });
    try self.emitExpr(c.star_args.?, scope);
    try self.ws("); ");
    if (kd) |k| {
        try self.w("const {s} = ", .{k});
        try self.emitExpr(c.star_kwargs.?, scope);
        try self.ws("; ");
    }
    // The check, by the same rule (`__zy_native_check`): how many positional
    // arguments, the keywords given, what `d` holds.
    try self.w("break :__zy_kb{d} if (__zy_native_check(", .{n});
    try emitRtSig(self, s);
    try self.w(", {d} + {s}.len, ", .{ nargs, sa });
    try emitKwNames(self, c);
    try self.w(", {s})) |__zy_m| __zy_native_type_error{s}(@TypeOf({s}{s}), __zy_m) else ", .{ kd orelse "null", if (ty_try) "_try" else "", s.symbol, if (use_try) "_try" else "" });
    const sym = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ s.symbol, if (use_try) "_try" else "" });
    try self.w("{s}(", .{sym});
    const off: usize = if (recv == .none) 0 else 1;
    switch (recv) {
        .none => {},
        .node => |r| {
            try self.emitExpr(r.n, scope);
            if (r.unwrap) try self.ws(".?");
        },
        .text => |t| try self.ws(t),
    }
    for (0..s.args.len) |i| {
        if (i + off > 0) try self.ws(", ");
        const param = i + off;
        if (s.vararg and i == npos - 1) {
            // The rest: the call's own positional arguments past the fixed
            // ones, then those of `xs` past them.
            const et: []const u8 = switch (s.args[i]) {
                .float => "f64",
                .int => "i64",
                .zyint => "ZyInt",
                .value => "ZyAny",
            };
            try self.w("__zy_native_rest({s}, .{{", .{et});
            if (nargs > fixed) for (c.args[fixed..], 0..) |x, k| {
                if (k > 0) try self.ws(", ");
                try self.emitExpr(x, scope);
            };
            try self.w("}}, {s}, {d})", .{ sa, if (nargs >= fixed) 0 else fixed - nargs });
            continue;
        }
        if (i < fixed and i < nargs) {
            try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ sym, param });
            try emitArgValue(self, s, i, c.args[i], scope);
            try self.ws(")");
            continue;
        }
        const ex = explicitKw(s, c, i);
        if (i >= fixed) {
            // Keyword-only: by name, from `d`, or its default.
            if (ex) |v| {
                try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ sym, param });
                try self.emitExpr(v, scope);
                try self.ws(")");
            } else if (kd) |k| {
                try emitKwFallback(self, s, sym, i, param, k);
            } else try self.ws(s.default(i).?);
            continue;
        }
        // A positional one past the call's own: the next of `xs`, else by
        // name, from `d` or its default (`__zy_native_check` saw that
        // one of them is there).
        try self.w("__zy_native_arg(@TypeOf({s}), {d}, if ({d} < {s}.len) {s}[{d}] else ", .{ sym, param, i - nargs, sa, sa, i - nargs });
        if (ex) |v| {
            try self.ws("ZyAny.from(");
            try self.emitExpr(v, scope);
            try self.ws(")");
        } else if (kd) |k| {
            if (s.default(i)) |d| {
                try self.w("__zy_native_kw({s}, \"{s}\", {s})", .{ k, s.paramName(i), anyDefault(d) });
            } else try self.w("__zy_native_kw_req({s}, \"{s}\")", .{ k, s.paramName(i) });
        } else if (s.default(i)) |d| {
            try self.w("ZyAny.from({s})", .{anyDefault(d)});
        } else try self.ws("unreachable");
        try self.ws(")");
    }
    try self.ws("); })");
}

/// An argument of a native function: a value of no fixed type given where
/// the parameter is a path (`os.rename(p, q)`, `open(p)`), through
/// `os.fspath` (a path-like object it holds, its `__fspath__()`).
fn emitArgValue(self: *Codegen, s: Sig, i: usize, a: *Node, scope: *Scope) CodegenError!void {
    const dyn = if (self.typeOf(a)) |t| t.kind == .dynamic else false;
    const pathish = dyn and ((for ([_][]const u8{ "path", "src", "dst", "file", "filename", "pathname", "top", "dir", "start", "root_dir", "base_dir" }) |k| {
        if (std.mem.eql(u8, s.paramName(i), k)) break true;
    } else false) or (std.mem.eql(u8, s.symbol, "__zy_os_makedirs") and std.mem.eql(u8, s.paramName(i), "name")));
    if (pathish) try self.ws("__zy_os_fspath(");
    try self.emitExpr(a, scope);
    if (pathish) try self.ws(")");
}

/// A default as a value a dynamic value can hold (`{}`, "no value", is
/// None).
fn anyDefault(d: []const u8) []const u8 {
    return if (std.mem.eql(u8, d, "{}")) "null" else d;
}

fn emitKwFallback(self: *Codegen, s: Sig, sym: []const u8, i: usize, param: usize, kd: []const u8) CodegenError!void {
    try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ sym, param });
    if (s.default(i)) |d| {
        try self.w("__zy_native_kw({s}, \"{s}\", {s}))", .{ kd, s.paramName(i), anyDefault(d) });
    } else try self.w("__zy_native_kw_req({s}, \"{s}\"))", .{ kd, s.paramName(i) });
}

/// The parameter a keyword names (not `*args`), or null.
fn kwIndex(s: Sig, name: []const u8) ?usize {
    const npos = s.positional();
    for (s.names, 0..) |nm, k| {
        if (k < s.args.len and !(s.vararg and k == npos - 1) and std.mem.eql(u8, nm, name)) return k;
    }
    return null;
}

/// The value the call gives parameter `i` by name, or null.
fn explicitKw(s: Sig, c: ast.Call, i: usize) ?*Node {
    for (c.kwargs) |kw| if (kwIndex(s, kw.name) == i) return kw.value;
    return null;
}

/// `&__ZyRtSig{...}`: the signature as runtime/33's `__zy_bind_rt` takes
/// it, for a call checked when it runs.
fn emitRtSig(self: *Codegen, s: Sig) CodegenError!void {
    const npos = s.positional();
    try self.w("&__ZyRtSig{{ .name = \"{s}\", .names = &.{{", .{s.name});
    for (0..s.args.len) |i| try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else " ", s.paramName(i) });
    try self.ws(" }, .defaults = &.{");
    for (0..s.args.len) |i| try self.w("{s}{s}", .{ if (i > 0) ", " else " ", if (s.default(i) != null) "true" else "false" });
    try self.w(" }}, .pos_only = {d}, .npos = {d}", .{ s.pos_only, if (s.vararg) npos - 1 else npos });
    if (s.vararg) try self.w(", .star = {d}", .{npos - 1});
    try self.ws(" }");
}

/// `&.{ "k", ... }`: the names of the call's keywords.
fn emitKwNames(self: *Codegen, c: ast.Call) CodegenError!void {
    try self.ws("&[_][]const u8{");
    for (c.kwargs, 0..) |kw, i| try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else " ", kw.name });
    try self.ws(" }");
}

/// `.{ @TypeOf(a), ... }`: the types of the arguments a bound call passes
/// (for `__zy_native_fits`), or null when the call does not fit.
pub fn emitArgTypes(self: *Codegen, s: Sig, c: ast.Call, scope: *Scope) CodegenError!bool {
    if (c.star_args != null) return CodegenError.UnsupportedConstruct;
    const bound = try bind(self.arena, s, c);
    if (bound == .err) return false;
    try self.ws(".{");
    for (bound.ok, 0..) |sl, i| {
        if (i > 0) try self.ws(", ");
        switch (sl) {
            .arg => |a| {
                try self.ws("@TypeOf(");
                try self.emitExpr(a, scope);
                try self.ws(")");
            },
            .default => |d| try self.w("@TypeOf({s})", .{d}),
            .rest, .from_kw => try self.ws("ZyAny"),
        }
    }
    try self.ws("}");
    return true;
}

fn emitSlot(self: *Codegen, s: Sig, sym: []const u8, sl: Slot, i: usize, param: usize, kd: ?[]const u8, scope: *Scope) CodegenError!void {
    switch (sl) {
        .arg => |a| {
            // In the type of the native function's parameter.
            try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ sym, param });
            try emitArgValue(self, s, i, a, scope);
            try self.ws(")");
        },
        .default => |d| try self.ws(d),
        .rest => |xs| {
            const et: []const u8 = switch (s.args[i]) {
                .float => "f64",
                .int => "i64",
                .zyint => "ZyInt",
                .value => "ZyAny",
            };
            try self.w("@as([]const {s}, &.{{", .{et});
            for (xs, 0..) |x, k| {
                if (k > 0) try self.ws(", ");
                try self.w("__zy_conv_as({s}, ", .{et});
                try self.emitExpr(x, scope);
                try self.ws(")");
            }
            try self.ws("})");
        },
        .from_kw => |d| {
            // In the type of the parameter too.
            try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ sym, param });
            // (A required one is in `d`: `__zy_native_check` saw it.)
            if (d) |def| {
                try self.w("__zy_native_kw({s}, \"{s}\", {s}))", .{ kd.?, s.paramName(i), def });
            } else {
                try self.w("__zy_native_kw_req({s}, \"{s}\"))", .{ kd.?, s.paramName(i) });
            }
        },
    }
}

fn emitStringLit(self: *Codegen, text: []const u8) CodegenError!void {
    try self.ws("\"");
    for (text) |ch| switch (ch) {
        '"' => try self.ws("\\\""),
        '\\' => try self.ws("\\\\"),
        '\n' => try self.ws("\\n"),
        else => try self.w("{c}", .{ch}),
    };
    try self.ws("\"");
}
