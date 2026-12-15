//! Zython native extension API.
//!
//! This module defines the contract a Zig library implements to be importable
//! from Zython code as `import <module>`. It is intentionally minimal for now:
//! it only declares the registration/description types and a registry. No
//! standard library is implemented here yet (see `stdlibs/`).
//!
//! Design goals:
//!  - Zero-overhead at the call boundary: native functions receive already
//!    lowered Zython runtime values (ZyInt, slices, ZyDict, ...), no boxing.
//!  - Statically describable: the compiler can resolve `module.func` calls and
//!    type-check them using the declared signatures.
//!  - Declarative: a library is a comptime-known `NativeModule` value.
//!
//! A native library file (in `stdlibs/<name>/<name>.zig`) exposes:
//!
//!     pub const zython_module = ext.NativeModule{
//!         .name = "math",
//!         .functions = &.{
//!             // Simple positional-only signature.
//!             .{ .name = "sqrt", .params = &.{ ext.TypeDesc.float },
//!               .returns = ext.TypeDesc.float, .impl = @ptrCast(&sqrtImpl) },
//!             // Full Python signature: positional-or-keyword params with
//!             // defaults plus a keyword-only param after `*`:
//!             //   def log(x, base=2.718281828, *, checked=True): ...
//!             .{ .name = "log", .returns = ext.TypeDesc.float, .impl = @ptrCast(&logImpl),
//!               .named_params = &.{
//!                 .{ .name = "x", .ty = ext.TypeDesc.float },
//!                 .{ .name = "base", .ty = ext.TypeDesc.float, .default = .{ .float = 2.718281828 } },
//!                 .{ .name = "checked", .ty = ext.TypeDesc.boolean, .default = .{ .boolean = true }, .keyword_only = true },
//!               } },
//!         },
//!         .constants = &.{
//!             .{ .name = "pi", .ty = ext.TypeDesc.float, .value = @ptrCast(&pi_value) },
//!         },
//!     };
//!
//! The compiler reads `zython_module` from the imported file and wires the
//! declared symbols into name resolution, type checking, and codegen. Call
//! sites are validated with `bindArgs`, which applies Python's
//! positional/keyword/defaults binding rules to the declared signature.

const std = @import("std");

/// The Zython-visible type of a value crossing the native boundary. This is a
/// compiler-facing type tag, deliberately decoupled from the internal
/// `types.Type` so library authors depend only on this stable surface.
pub const ValueKind = enum {
    int, // Python int  (runtime: ZyInt)
    float, // Python float (runtime: f64)
    bool, // Python bool  (runtime: bool)
    str, // Python str   (runtime: []const u8)
    bytes, // Python bytes (runtime: []const u8)
    list, // Python list  (runtime: ZyList(T))  -- element kind in `elem`
    dict, // Python dict  (runtime: ZyDict(K,V))
    set, // Python set   (runtime: ZySet(E))
    none, // Python None
    any, // dynamic / unspecified
};

/// A parameter (or element) type descriptor. `elem` is used for containers.
pub const TypeDesc = struct {
    kind: ValueKind,
    elem: ?*const TypeDesc = null,
    key: ?*const TypeDesc = null, // dict key type

    pub const int = TypeDesc{ .kind = .int };
    pub const float = TypeDesc{ .kind = .float };
    pub const boolean = TypeDesc{ .kind = .bool };
    pub const str = TypeDesc{ .kind = .str };
    pub const none = TypeDesc{ .kind = .none };
    pub const any = TypeDesc{ .kind = .any };
};

/// A comptime-known default value for a native function parameter. The variant
/// must match the parameter's `TypeDesc.kind`; `none` is the catch-all used for
/// `None` defaults and for `any`-typed parameters. This lets the compiler fill
/// omitted arguments at the call site exactly like Python evaluates defaults
/// once, at definition time.
pub const DefaultValue = union(enum) {
    int: i64,
    float: f64,
    boolean: bool,
    str: []const u8,
    none: void,
};

/// One named parameter in a native function's full (Python-style) signature.
/// This is the richer counterpart to the positional-only `NativeFn.params`
/// list: it carries a name (so callers may pass it by keyword), an optional
/// default (making it omittable), and a `keyword_only` flag (the parameter sits
/// after a bare `*` in Python and can only be passed by name).
pub const NativeParam = struct {
    /// Parameter name as written in the Python signature.
    name: []const u8,
    /// Declared type at the boundary.
    ty: TypeDesc = TypeDesc.any,
    /// Default value, or null when the parameter is required.
    default: ?DefaultValue = null,
    /// True for keyword-only parameters (those following `*` / `*args`).
    keyword_only: bool = false,

    pub fn isRequired(self: NativeParam) bool {
        return self.default == null;
    }
};

/// One native function exported by a module.
///
/// Two ways to describe the signature are supported:
///   * Simple/legacy: `params` (positional-only types) plus optional `*args`
///     via `has_varargs`/`vararg_kind`.
///   * Full Python mapping: `named_params` (positional-or-keyword and
///     keyword-only parameters with optional defaults), plus optional `*args`
///     (`has_varargs`) and `**kwargs` (`accepts_kwargs`/`kwargs_kind`).
/// When `named_params` is non-empty it takes precedence and fully describes the
/// argument-binding rules; `params` is then ignored.
pub const NativeFn = struct {
    /// Name as seen from Zython (`module.name(...)`).
    name: []const u8,
    /// Positional parameter types, in order (simple form).
    params: []const TypeDesc = &.{},
    /// Full Python-style parameter list (name/default/keyword-only). When
    /// non-empty, this is the authoritative signature.
    named_params: []const NativeParam = &.{},
    /// Whether the function accepts trailing *args of `vararg_kind`.
    has_varargs: bool = false,
    vararg_kind: TypeDesc = TypeDesc.any,
    /// Whether the function accepts trailing **kwargs of `kwargs_kind` (the
    /// value type; keys are always `str`).
    accepts_kwargs: bool = false,
    kwargs_kind: TypeDesc = TypeDesc.any,
    /// Return type.
    returns: TypeDesc = TypeDesc.none,
    /// Type-erased pointer to the implementation. The compiler emits a call
    /// that matches the declared signature; the pointer is cast back to the
    /// concrete `fn(...)` type at the call site during codegen.
    impl: *const anyopaque,
    /// Optional docstring surfaced by tooling.
    doc: []const u8 = "",

    /// Number of leading positional-or-keyword parameters (those that may be
    /// supplied positionally). Stops at the first keyword-only parameter.
    pub fn positionalArity(self: NativeFn) usize {
        if (self.named_params.len == 0) return self.params.len;
        var n: usize = 0;
        for (self.named_params) |p| {
            if (p.keyword_only) break;
            n += 1;
        }
        return n;
    }

    /// Number of required parameters (no default). Used to reject calls that
    /// omit a mandatory argument.
    pub fn requiredArity(self: NativeFn) usize {
        if (self.named_params.len == 0) return self.params.len;
        var n: usize = 0;
        for (self.named_params) |p| {
            if (p.isRequired()) n += 1;
        }
        return n;
    }

    /// Find a named parameter by name, returning its index in `named_params`.
    pub fn paramIndex(self: NativeFn, name: []const u8) ?usize {
        for (self.named_params, 0..) |p, i| {
            if (std.mem.eql(u8, p.name, name)) return i;
        }
        return null;
    }
};

/// A named constant exported by a module (resolved at import time).
pub const NativeConst = struct {
    name: []const u8,
    ty: TypeDesc,
    /// Type-erased pointer to a comptime/const value of the matching type.
    value: *const anyopaque,
    doc: []const u8 = "",
};

/// A named type/class exported by a module (reserved for future use:
/// e.g. exposing a Zig struct as a Python-visible class).
pub const NativeType = struct {
    name: []const u8,
    doc: []const u8 = "",
};

/// The descriptor a native library exposes as `pub const zython_module`.
pub const NativeModule = struct {
    name: []const u8,
    functions: []const NativeFn = &.{},
    constants: []const NativeConst = &.{},
    types: []const NativeType = &.{},
    doc: []const u8 = "",
};

/// Compile-time registry of native modules available to the compiler. The list
/// is populated from `stdlibs/` (and, later, user-declared dependencies in
/// build.zy). For now it is empty: no standard library is implemented yet.
pub const registry: []const NativeModule = &.{};

/// Look up a registered native module by its import name. Returns null when the
/// name is not a native module (so the compiler can fall back to user modules).
pub fn lookup(name: []const u8) ?NativeModule {
    for (registry) |m| {
        if (std.mem.eql(u8, m.name, name)) return m;
    }
    return null;
}

/// Look up an exported function in a module by name.
pub fn lookupFn(m: NativeModule, name: []const u8) ?NativeFn {
    for (m.functions) |f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

// ---------------------------------------------------------------------------
// Python-signature binding. Given a `NativeFn` and the shape of a call site
// (number of positional args + the keyword-argument names), `bindArgs` applies
// Python's argument-binding rules and reports the first error, or success.
// The compiler uses this to type-check `module.func(...)` calls and to know
// which omitted parameters must be filled from their declared defaults.
// ---------------------------------------------------------------------------

pub const BindError = enum {
    ok,
    too_many_positional, // more positional args than the function can take
    unknown_keyword, // keyword name not in the signature and no **kwargs
    duplicate_argument, // a parameter got both a positional and a keyword value
    missing_required, // a required parameter received no value
    positional_for_kwonly, // a positional arg landed on a keyword-only parameter
};

pub const BindResult = struct {
    err: BindError = .ok,
    /// On `unknown_keyword`/`missing_required`/`duplicate_argument`, the
    /// offending parameter/keyword name (empty otherwise).
    name: []const u8 = "",

    pub fn isOk(self: BindResult) bool {
        return self.err == .ok;
    }
};

/// Validate that a call with `n_positional` positional arguments and the keyword
/// names in `kw_names` can be bound to `f`'s parameters, following Python rules:
///   * positional args fill positional-or-keyword params left to right;
///   * surplus positionals are allowed only with `*args` (`has_varargs`);
///   * keyword-only params (after `*`) may not receive a positional value;
///   * each keyword must name a known parameter (unless `**kwargs`), must not
///     collide with a positional fill, and binds exactly once;
///   * every parameter without a default must end up bound.
pub fn bindArgs(f: NativeFn, n_positional: usize, kw_names: []const []const u8) BindResult {
    // Simple form (positional-only `params`, optional `*args`): all params are
    // required and positional; keywords are only accepted via **kwargs.
    if (f.named_params.len == 0) {
        if (n_positional > f.params.len and !f.has_varargs)
            return .{ .err = .too_many_positional };
        if (n_positional < f.params.len)
            return .{ .err = .missing_required };
        for (kw_names) |kw| {
            if (!f.accepts_kwargs) return .{ .err = .unknown_keyword, .name = kw };
        }
        return .{};
    }

    const pos_arity = f.positionalArity();
    // Surplus positional args require *args.
    if (n_positional > pos_arity and !f.has_varargs)
        return .{ .err = .too_many_positional };

    // Track which params are bound. Positional args fill [0, n_positional).
    // (A positional arg can never land on a keyword-only param: those come
    // after the positional ones, and pos_arity excludes them.)
    var bound = [_]bool{false} ** 64;
    const np = f.named_params.len;
    if (np > bound.len) return .{}; // defensive: oversized signatures are accepted as-is
    var i: usize = 0;
    const fill = @min(n_positional, pos_arity);
    while (i < fill) : (i += 1) bound[i] = true;

    // Bind keywords by name.
    for (kw_names) |kw| {
        if (f.paramIndex(kw)) |idx| {
            if (bound[idx]) return .{ .err = .duplicate_argument, .name = kw };
            bound[idx] = true;
        } else if (!f.accepts_kwargs) {
            return .{ .err = .unknown_keyword, .name = kw };
        }
    }

    // Every required (no-default) parameter must be bound.
    i = 0;
    while (i < np) : (i += 1) {
        if (!bound[i] and f.named_params[i].isRequired())
            return .{ .err = .missing_required, .name = f.named_params[i].name };
    }
    return .{};
}

test "empty registry lookup returns null" {
    try std.testing.expect(lookup("math") == null);
}

test "bindArgs simple positional-only signature" {
    const dummy: *const anyopaque = @ptrCast(&registry);
    const f = NativeFn{
        .name = "pow",
        .params = &.{ TypeDesc.float, TypeDesc.float },
        .returns = TypeDesc.float,
        .impl = dummy,
    };
    try std.testing.expect(bindArgs(f, 2, &.{}).isOk());
    try std.testing.expectEqual(BindError.missing_required, bindArgs(f, 1, &.{}).err);
    try std.testing.expectEqual(BindError.too_many_positional, bindArgs(f, 3, &.{}).err);
    try std.testing.expectEqual(BindError.unknown_keyword, bindArgs(f, 2, &.{"x"}).err);
}

test "bindArgs full signature with defaults and keyword-only" {
    const dummy: *const anyopaque = @ptrCast(&registry);
    // def connect(host, port=8080, *, timeout=30): ...
    const f = NativeFn{
        .name = "connect",
        .named_params = &.{
            .{ .name = "host", .ty = TypeDesc.str },
            .{ .name = "port", .ty = TypeDesc.int, .default = .{ .int = 8080 } },
            .{ .name = "timeout", .ty = TypeDesc.int, .default = .{ .int = 30 }, .keyword_only = true },
        },
        .returns = TypeDesc.none,
        .impl = dummy,
    };
    // host positional, port/timeout defaulted.
    try std.testing.expect(bindArgs(f, 1, &.{}).isOk());
    // host + port positional; timeout still defaulted.
    try std.testing.expect(bindArgs(f, 2, &.{}).isOk());
    // host positional, port + timeout by keyword.
    try std.testing.expect(bindArgs(f, 1, &.{ "port", "timeout" }).isOk());
    // missing required host.
    try std.testing.expectEqual(BindError.missing_required, bindArgs(f, 0, &.{}).err);
    // timeout is keyword-only: a 3rd positional cannot reach it.
    try std.testing.expectEqual(BindError.too_many_positional, bindArgs(f, 3, &.{}).err);
    // host given positionally AND by keyword -> duplicate.
    try std.testing.expectEqual(BindError.duplicate_argument, bindArgs(f, 1, &.{"host"}).err);
    // unknown keyword with no **kwargs.
    try std.testing.expectEqual(BindError.unknown_keyword, bindArgs(f, 1, &.{"proxy"}).err);
}

test "bindArgs accepts arbitrary keywords with **kwargs" {
    const dummy: *const anyopaque = @ptrCast(&registry);
    // def make(**opts): ...
    const f = NativeFn{
        .name = "make",
        .named_params = &.{},
        .accepts_kwargs = true,
        .impl = dummy,
    };
    try std.testing.expect(bindArgs(f, 0, &.{ "a", "b", "c" }).isOk());
    // No positional params declared and no *args -> a positional arg overflows.
    try std.testing.expectEqual(BindError.too_many_positional, bindArgs(f, 1, &.{}).err);
}
