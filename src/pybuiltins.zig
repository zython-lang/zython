//! The names of Python's `builtins` module: the single list every phase uses
//! to tell a builtin from a name of the program.
//!
//! A builtin function is also an ordinary value (`map(iter, xs)`,
//! `f = len`): `wrapper` is the Python function the program uses in its place
//! when it takes the builtin as a value, with the builtin's own parameters.

const std = @import("std");

pub const Kind = enum {
    /// `len`, `iter`: a function.
    function,
    /// `int`, `map`, `range`: a class (a type, also callable).
    type,
    /// `NotImplemented`, `Ellipsis`, `exit`: another object.
    value,
};

pub const Builtin = struct {
    name: []const u8,
    kind: Kind,
    /// The parameters and body of the function that stands for the builtin
    /// as a value (`def zy___bi_<name>(<wrapper>`); null for one argument.
    wrapper: ?[]const u8 = null,
};

fn f(name: []const u8) Builtin {
    return .{ .name = name, .kind = .function };
}
fn fw(name: []const u8, wrapper: []const u8) Builtin {
    return .{ .name = name, .kind = .function, .wrapper = wrapper };
}
fn t(name: []const u8) Builtin {
    return .{ .name = name, .kind = .type };
}
fn v(name: []const u8) Builtin {
    return .{ .name = name, .kind = .value };
}

pub const all = [_]Builtin{
    f("abs"),
    f("all"),
    f("any"),
    f("ascii"),
    f("bin"),
    f("callable"),
    f("chr"),
    fw("compile", "source, filename, mode):\n    return compile(source, filename, mode)\n"),
    fw("delattr", "o, name):\n    delattr(o, name)\n"),
    fw("dir", "o):\n    return dir(o)\n"),
    fw("divmod", "x, y):\n    return divmod(x, y)\n"),
    f("eval"),
    f("exec"),
    fw("format", "value, format_spec=\"\"):\n    return format(value, format_spec)\n"),
    fw("getattr", "o, name, *default):\n    if default:\n        return getattr(o, name, default[0])\n    return getattr(o, name)\n"),
    fw("globals", "):\n    return globals()\n"),
    fw("hasattr", "o, name):\n    return hasattr(o, name)\n"),
    f("hash"),
    fw("__import__", "name, globals=None, locals=None, fromlist=(), level=0):\n    return __import__(name)\n"),
    f("hex"),
    f("id"),
    fw("input", "prompt=\"\"):\n    return input(prompt)\n"),
    fw("isinstance", "o, cls):\n    return isinstance(o, cls)\n"),
    fw("issubclass", "c, cls):\n    return issubclass(c, cls)\n"),
    f("iter"),
    f("len"),
    fw("locals", "):\n    return locals()\n"),
    fw("max", "*args, key=None, **kw):\n    if len(args) == 1:\n        if key is None:\n            if \"default\" in kw:\n                return max(args[0], default=kw[\"default\"])\n            return max(args[0])\n        if \"default\" in kw:\n            return max(args[0], key=key, default=kw[\"default\"])\n        return max(args[0], key=key)\n    if key is None:\n        return max(args)\n    return max(args, key=key)\n"),
    fw("min", "*args, key=None, **kw):\n    if len(args) == 1:\n        if key is None:\n            if \"default\" in kw:\n                return min(args[0], default=kw[\"default\"])\n            return min(args[0])\n        if \"default\" in kw:\n            return min(args[0], key=key, default=kw[\"default\"])\n        return min(args[0], key=key)\n    if key is None:\n        return min(args)\n    return min(args, key=key)\n"),
    fw("next", "iterator, *default):\n    if default:\n        return next(iterator, default[0])\n    return next(iterator)\n"),
    f("oct"),
    f("open"),
    f("ord"),
    fw("pow", "base, exp, mod=None):\n    if mod is None:\n        return pow(base, exp)\n    return pow(base, exp, mod)\n"),
    fw("print", "*args, sep=\" \", end=\"\\n\", file=None, flush=False):\n    if file is None:\n        print(*args, sep=sep, end=end, flush=flush)\n    else:\n        print(*args, sep=sep, end=end, file=file, flush=flush)\n"),
    f("repr"),
    fw("round", "number, ndigits=None):\n    if ndigits is None:\n        return round(number)\n    return round(number, ndigits)\n"),
    fw("setattr", "o, name, value):\n    setattr(o, name, value)\n"),
    fw("sorted", "iterable, key=None, reverse=False):\n    if key is None:\n        return sorted(iterable, reverse=reverse)\n    return sorted(iterable, key=key, reverse=reverse)\n"),
    fw("sum", "iterable, start=0):\n    return sum(iterable, start)\n"),
    f("vars"),
    t("bool"),
    t("bytearray"),
    t("bytes"),
    t("classmethod"),
    t("complex"),
    t("dict"),
    t("enumerate"),
    t("filter"),
    t("float"),
    t("frozenset"),
    t("int"),
    t("list"),
    t("map"),
    t("memoryview"),
    t("object"),
    t("property"),
    t("range"),
    t("reversed"),
    t("set"),
    t("slice"),
    t("staticmethod"),
    t("str"),
    t("super"),
    t("tuple"),
    t("type"),
    t("zip"),
    v("NotImplemented"),
    v("Ellipsis"),
    v("exit"),
    v("quit"),
};

pub fn find(name: []const u8) ?Builtin {
    for (all) |b| if (std.mem.eql(u8, b.name, name)) return b;
    return null;
}

/// Whether `name` is a name of the `builtins` module.
pub fn has(name: []const u8) bool {
    return find(name) != null;
}

/// Whether `name` is a builtin function (not a class or another object).
pub fn isFunction(name: []const u8) bool {
    const b = find(name) orelse return false;
    return b.kind == .function;
}

/// Whether `name` is a builtin class.
pub fn isType(name: []const u8) bool {
    const b = find(name) orelse return false;
    return b.kind == .type;
}

/// The methods of the builtin types, by type name (`str`, `list`...): what
/// `x.m(...)` can call on a value of that type. A `deque` is a `list` here,
/// and `Counter`/`defaultdict`/`OrderedDict` are `dict`s, so their methods
/// are listed with them.
const str_methods = [_][]const u8{ "capitalize", "casefold", "center", "count", "encode", "endswith", "expandtabs", "find", "format", "format_map", "index", "isalnum", "isalpha", "isascii", "isdecimal", "isdigit", "isidentifier", "islower", "isnumeric", "isprintable", "isspace", "istitle", "isupper", "join", "ljust", "lower", "lstrip", "maketrans", "partition", "removeprefix", "removesuffix", "replace", "rfind", "rindex", "rjust", "rpartition", "rsplit", "rstrip", "split", "splitlines", "startswith", "strip", "swapcase", "title", "translate", "upper", "zfill" };
const bytes_methods = [_][]const u8{ "capitalize", "center", "count", "decode", "endswith", "expandtabs", "find", "fromhex", "hex", "index", "isalnum", "isalpha", "isascii", "isdigit", "islower", "isspace", "istitle", "isupper", "join", "ljust", "lower", "lstrip", "maketrans", "partition", "removeprefix", "removesuffix", "replace", "rfind", "rindex", "rjust", "rpartition", "rsplit", "rstrip", "split", "splitlines", "startswith", "strip", "swapcase", "title", "translate", "upper", "zfill" };
const bytearray_extra = [_][]const u8{ "append", "clear", "copy", "extend", "insert", "pop", "remove", "reverse", "resize" };
const list_methods = [_][]const u8{ "append", "clear", "copy", "count", "extend", "index", "insert", "pop", "remove", "reverse", "sort", "appendleft", "extendleft", "popleft", "rotate", "maxlen" };
const tuple_methods = [_][]const u8{ "count", "index" };
const dict_methods = [_][]const u8{ "clear", "copy", "fromkeys", "get", "items", "keys", "pop", "popitem", "setdefault", "update", "values", "most_common", "elements", "subtract", "total", "move_to_end", "default_factory" };
const set_methods = [_][]const u8{ "add", "clear", "copy", "difference", "difference_update", "discard", "intersection", "intersection_update", "isdisjoint", "issubset", "issuperset", "pop", "remove", "symmetric_difference", "symmetric_difference_update", "union", "update" };
const int_methods = [_][]const u8{ "as_integer_ratio", "bit_count", "bit_length", "conjugate", "denominator", "from_bytes", "imag", "is_integer", "numerator", "real", "to_bytes" };
const float_methods = [_][]const u8{ "as_integer_ratio", "conjugate", "fromhex", "hex", "imag", "is_integer", "real" };

/// Whether a value of the builtin type `type_name` has the method `m`
/// (every dunder is taken as there: they are its operators).
pub fn hasMethod(type_name: []const u8, m: []const u8) bool {
    // A dunder: those `dir(type)` lists (`str` has no `__index__`).
    if (std.mem.startsWith(u8, m, "__") and std.mem.endsWith(u8, m, "__")) {
        const ns = @import("codegen/builtin_dir.zig").names(type_name) orelse return true;
        for (ns) |n| if (std.mem.eql(u8, n, m)) return true;
        return false;
    }
    const eq = std.mem.eql;
    const in = struct {
        fn f(list: []const []const u8, x: []const u8) bool {
            for (list) |e| if (std.mem.eql(u8, e, x)) return true;
            return false;
        }
    }.f;
    if (eq(u8, type_name, "str")) return in(&str_methods, m);
    if (eq(u8, type_name, "bytes")) return in(&bytes_methods, m);
    if (eq(u8, type_name, "bytearray")) return in(&bytes_methods, m) or in(&bytearray_extra, m);
    if (eq(u8, type_name, "list")) return in(&list_methods, m);
    if (eq(u8, type_name, "tuple")) return in(&tuple_methods, m);
    if (eq(u8, type_name, "dict")) return in(&dict_methods, m);
    if (eq(u8, type_name, "set")) return in(&set_methods, m);
    if (eq(u8, type_name, "int") or eq(u8, type_name, "bool")) return in(&int_methods, m);
    if (eq(u8, type_name, "float")) return in(&float_methods, m);
    return true;
}

/// The builtins called with spread arguments (`str(*xs)`): a tuple of fixed
/// length gives its elements (mono); any other sequence, the builtin applied
/// to it when it runs (codegen, the runtime's `__zy_builtin_star`).
pub fn takesSpread(name: []const u8) bool {
    const names = [_][]const u8{ "str", "repr", "int", "float", "bool", "len", "abs", "hash", "list", "tuple", "sorted", "set", "frozenset", "dict", "sum" };
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}
