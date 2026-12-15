//! Unicode character names (`\N{NAME}` escapes), from the table that
//! tools/gen_unicode_names.py writes.
const std = @import("std");

const table = @embedFile("data/unicode_names.txt");

/// Names that end in the code point itself (`CJK UNIFIED IDEOGRAPH-4E00`).
const hex_suffixed = [_][]const u8{
    "CJK UNIFIED IDEOGRAPH-",         "CJK COMPATIBILITY IDEOGRAPH-",
    "TANGUT IDEOGRAPH-",              "KHITAN SMALL SCRIPT CHARACTER-",
    "NUSHU CHARACTER-",               "EGYPTIAN HIEROGLYPH-",
};

/// The code point named `name` (any case), or null.
pub fn lookup(name: []const u8) ?u21 {
    var buf: [128]u8 = undefined;
    if (name.len == 0 or name.len > buf.len) return null;
    const up = std.ascii.upperString(&buf, name);
    for (hex_suffixed) |p| {
        if (std.mem.startsWith(u8, up, p)) {
            const cp = std.fmt.parseInt(u21, up[p.len..], 16) catch return null;
            return cp;
        }
    }
    var it = std.mem.splitScalar(u8, table, '\n');
    while (it.next()) |line| {
        const semi = std.mem.lastIndexOfScalar(u8, line, ';') orelse continue;
        const nm = if (line.len > 0 and line[0] == '=') line[1..semi] else line[0..semi];
        if (std.mem.eql(u8, nm, up)) return std.fmt.parseInt(u21, line[semi + 1 ..], 16) catch null;
    }
    return null;
}
