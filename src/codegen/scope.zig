//! The generator's scope: the Zig type of each visible name.

const std = @import("std");
const types = @import("../types.zig");
const Type = types.Type;

pub const Scope = struct {
    vars: std.StringHashMap(*Type),
    parent: ?*Scope,

    pub fn init(a: std.mem.Allocator) Scope {
        return .{ .vars = std.StringHashMap(*Type).init(a), .parent = null };
    }
    pub fn initChild(a: std.mem.Allocator, parent: *Scope) Scope {
        return .{ .vars = std.StringHashMap(*Type).init(a), .parent = parent };
    }
    pub fn put(self: *Scope, name: []const u8, ty: *Type) !void {
        try self.vars.put(name, ty);
    }
    pub fn has(self: *Scope, name: []const u8) bool {
        var s: ?*Scope = self;
        while (s) |sc| {
            if (sc.vars.contains(name)) return true;
            s = sc.parent;
        }
        return false;
    }
    pub fn lookup(self: *Scope, name: []const u8) ?*Type {
        var s: ?*Scope = self;
        while (s) |sc| {
            if (sc.vars.get(name)) |t| return t;
            s = sc.parent;
        }
        return null;
    }
};
