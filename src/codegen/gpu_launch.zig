//! A GPU kernel launch, `k(args..., grid=G, block=B)` (desugar `gpuKernels`
//! made it `__zy_gpu_launch("k", G, B, args...)`): the kernel's variant for
//! these argument types (gpu_kernel.zig), pasted once, and the call into the
//! runtime (rt_gpu_launch.zig).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const gk = @import("gpu_kernel.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;

pub const runtime_text = @embedFile("rt_gpu_launch.zig");

/// The variants already pasted in the program.
var emitted: usize = 0;

pub fn reset() void {
    emitted = 0;
    gk.reset();
}

fn fail(self: *Codegen, n: *ast.Node, msg: []const u8) CodegenError {
    self.err_msg = msg;
    self.err_node = n;
    return CodegenError.UnsupportedConstruct;
}

pub fn emitLaunch(self: *Codegen, c: ast.Call, scope: *Scope) CodegenError!void {
    const a = self.arena;
    const kname = c.args[0].data.string_literal.value;
    const def = @import("../desugar/gpu.zig").kernels.get(kname) orelse return CodegenError.UnsupportedConstruct;
    const args = c.args[3..];
    const kinds = try a.alloc(gk.ArgKind, args.len);
    for (args, 0..) |arg, i| {
        const t = self.typeOf(arg) orelse (if (arg.kind == .identifier) scope.lookup(arg.data.identifier.name) else null) orelse
            return fail(self, arg, "the type of this kernel argument is not known when compiling");
        kinds[i] = gk.argKind(t) orelse return fail(self, arg, "a kernel argument is a math array (1 to 3 dimensions) or a number");
    }
    gk.failure = null;
    const idx = gk.variant(a, def, kinds, &self.m.funcs) catch |e| switch (e) {
        error.OutOfMemory => return CodegenError.OutOfMemory,
        error.Kernel => {
            const f = gk.failure.?;
            return fail(self, f.node, try std.fmt.allocPrint(a, "in GPU kernel '{s}': {s}", .{ ast.displayName(def.data.function_def.name), f.msg }));
        },
    };
    if (emitted == 0 and gk.kernels.items.len > 0) try self.dflt_decls.appendSlice(a, runtime_text);
    while (emitted < gk.kernels.items.len) : (emitted += 1)
        try self.dflt_decls.appendSlice(a, gk.emitHost(a, &gk.kernels.items[emitted]) catch return CodegenError.OutOfMemory);
    const k = &gk.kernels.items[idx];
    try self.w("__zy_gpu_launch(__zyk_{s}, __zy_gpu_dim3(", .{k.name});
    try self.emitExpr(c.args[1], scope);
    try self.ws("), __zy_gpu_dim3(");
    try self.emitExpr(c.args[2], scope);
    try self.ws("), .{");
    for (args, 0..) |arg, i| {
        const p = k.params[i];
        try self.w(" .p{d} = ", .{i});
        if (p.ndim > 0) {
            try self.emitExpr(arg, scope);
        } else switch (p.ty) {
            .i64 => {
                try self.ws("__zy_i64(");
                try self.emitExpr(arg, scope);
                try self.ws(")");
            },
            .f32, .f64 => {
                try self.w("@as({s}, @floatCast(", .{p.ty.zig()});
                try self.emitExpr(arg, scope);
                try self.ws("))");
            },
            else => try self.emitExpr(arg, scope),
        }
        try self.ws(",");
    }
    try self.ws(" })");
}
