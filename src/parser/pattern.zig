// Target / unpacking parsing for the recursive-descent parser: tuple-unpack
// target detection and parsing (`a, b = ...`, `a, *rest = ...`), and the
// discovery of instance fields from `self.NAME = ...` assignments inside method
// bodies. Extracted from parser/mod.zig as part of the Fase 0 (0.4)
// reorganization. These are free functions over `*Parser`; the struct in
// mod.zig keeps thin delegating methods. Token-stream primitives live on the
// struct and are `pub`.
const std = @import("std");
const ast = @import("../ast.zig");

const Node = ast.Node;
const parser = @import("mod.zig");
const Parser = parser.Parser;
const ParseError = parser.ParseError;

/// Detect `ident, ...` or `*ident, ...` followed eventually by `=` (tuple unpack).
pub fn isTupleUnpackTarget(self: *Parser) bool {
    // Must start with identifier or star+identifier.
    var i: usize = 0;
    if (self.peekAt(i).kind == .star) i += 1;
    if (self.peekAt(i).kind != .identifier) return false;
    i += 1;
    if (self.peekAt(i).kind != .comma) return false;
    // Scan forward past `ident,` pairs to find `=`.
    while (true) {
        i += 1; // skip comma
        if (self.peekAt(i).kind == .star) i += 1;
        if (self.peekAt(i).kind != .identifier) return false;
        i += 1;
        if (self.peekAt(i).kind == .assign) return true;
        if (self.peekAt(i).kind != .comma) return false;
    }
}

pub fn parseTupleUnpack(self: *Parser) ParseError!*Node {
    const first_tok = self.peek();
    var targets = std.ArrayList([]const u8).empty;
    var star_index: ?usize = null;
    while (true) {
        if (self.match(.star)) {
            star_index = targets.items.len;
        }
        const name_tok = try self.expect(.identifier, "expected name in tuple unpack");
        try targets.append(self.allocator, name_tok.lexeme);
        if (!self.match(.comma)) break;
        // Allow trailing comma before `=`.
        if (self.check(.assign)) break;
    }
    _ = try self.expect(.assign, "expected '=' in tuple unpack");
    // El lado derecho puede ser una tupla sin paréntesis: `a, b = 1, 2`.
    const value = try chainedUnpackValue(self, try self.parseExprList());
    return self.newNode(.tuple_unpack, .{ .tuple_unpack = .{
        .targets = try targets.toOwnedSlice(self.allocator),
        .value = value,
        .star_index = star_index,
    } }, first_tok.line, first_tok.col);
}

/// Walk a method body collecting `self.X = ...` attribute names (deduplicated).
pub fn collectSelfFields(self: *Parser, body: []*Node, fields: *std.ArrayList([]const u8)) ParseError!void {
    for (body) |stmt| {
        switch (stmt.kind) {
            .assign => {
                if (stmt.data.assign.target_node) |tn| {
                    try maybeAddSelfField(self, tn, fields);
                }
            },
            // `self.a, self.b = ...`
            .tuple_unpack => for (stmt.data.tuple_unpack.target_nodes) |maybe| {
                if (maybe) |tn| try maybeAddSelfField(self, tn, fields);
            },
            .if_stmt => {
                try collectSelfFields(self, stmt.data.if_stmt.then_body, fields);
                if (stmt.data.if_stmt.else_body) |eb| try collectSelfFields(self, eb, fields);
            },
            .while_stmt => try collectSelfFields(self, stmt.data.while_stmt.body, fields),
            .for_stmt => try collectSelfFields(self, stmt.data.for_stmt.body, fields),
            else => {},
        }
    }
}

fn maybeAddSelfField(self: *Parser, tn: *Node, fields: *std.ArrayList([]const u8)) ParseError!void {
    if (tn.kind == .member and tn.data.member.target.kind == .identifier and
        std.mem.eql(u8, tn.data.member.target.data.identifier.name, "self"))
    {
        const fname = tn.data.member.name;
        for (fields.items) |f| {
            if (std.mem.eql(u8, f, fname)) return;
        }
        try fields.append(self.allocator, fname);
    }
}

/// `a, b = t = expr`: what follows the first `=` was a further target. Each
/// name target becomes a walrus around the value (`a, b = (t := expr)`), so
/// every target gets the same value, evaluated once.
pub fn chainedUnpackValue(self: *Parser, first: *Node) ParseError!*Node {
    if (!self.check(.assign)) return first;
    var targets = std.ArrayList(*Node).empty;
    var cur = first;
    while (self.match(.assign)) {
        try targets.append(self.allocator, cur);
        cur = try self.parseExprList();
    }
    var value = cur;
    var i = targets.items.len;
    while (i > 0) {
        i -= 1;
        const t = targets.items[i];
        if (t.kind != .identifier) return self.fail("cannot assign to this expression in a chained unpack", ParseError.InvalidAssignTarget);
        value = try self.newNode(.walrus_expr, .{ .walrus_expr = .{ .name = t.data.identifier.name, .value = value } }, t.line, t.col);
    }
    return value;
}

