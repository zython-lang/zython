//! Los métodos de los números (`n.bit_length()`, `x.is_integer()`,
//! `x.hex()`, `x.as_integer_ratio()`): una tabla que comparten el
//! typechecker, el monomorfizador y el generador. Cada uno es una función del
//! runtime que recibe el número.

const std = @import("std");

pub const Recv = enum { int, float };
pub const Ret = enum { int, float, bool, str, int_pair, bytes };

pub const Method = struct {
    recv: Recv,
    name: []const u8,
    symbol: []const u8,
    ret: Ret,
};

pub const table = [_]Method{
    .{ .recv = .int, .name = "bit_length", .symbol = "__zy_int_bit_length", .ret = .int },
    .{ .recv = .int, .name = "bit_count", .symbol = "__zy_int_bit_count", .ret = .int },
    .{ .recv = .int, .name = "is_integer", .symbol = "__zy_int_is_integer", .ret = .bool },
    .{ .recv = .int, .name = "conjugate", .symbol = "__zy_num_self", .ret = .int },
    .{ .recv = .int, .name = "as_integer_ratio", .symbol = "__zy_int_ratio", .ret = .int_pair },
    .{ .recv = .int, .name = "to_bytes", .symbol = "__zy_int_to_bytes", .ret = .bytes },
    // `n.__index__()` (what `operator.index` calls): the int itself.
    .{ .recv = .int, .name = "__index__", .symbol = "__zy_int_index", .ret = .int },
    .{ .recv = .float, .name = "is_integer", .symbol = "__zy_float_is_integer", .ret = .bool },
    .{ .recv = .float, .name = "hex", .symbol = "__zy_float_hex", .ret = .str },
    .{ .recv = .float, .name = "conjugate", .symbol = "__zy_num_self", .ret = .float },
    .{ .recv = .float, .name = "as_integer_ratio", .symbol = "__zy_float_ratio", .ret = .int_pair },
};

pub fn find(recv: Recv, name: []const u8) ?Method {
    for (table) |m| {
        if (m.recv == recv and std.mem.eql(u8, m.name, name)) return m;
    }
    return null;
}
