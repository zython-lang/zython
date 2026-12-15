//! `@gpu.kernel`: hand-written GPU kernels.
//!
//! A kernel is not compiled as a function of the program: it leaves the
//! program body for `kernels`, and each launch `k(args, grid=G, block=B)`
//! becomes `__zy_gpu_launch("k", G, B, args...)`. Codegen builds the kernel
//! for those argument types (codegen/gpu_kernel.zig): for the CPU and for
//! every GPU backend.
//!
//! Part of `desugar.zig` (the index re-exports every name).

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const __vars_desugar = @import("../desugar.zig");

/// The kernels of the program by name: their definitions.
pub var kernels: std.StringHashMapUnmanaged(*Node) = .empty;

fn isKernelDecorator(d: *Node) bool {
    return d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "__zy_gpu_kernel");
}

pub fn gpuKernels(a: std.mem.Allocator, program: *Node) !void {
    kernels = .empty;
    var keep = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) {
            const fd = &st.data.function_def;
            var is_kernel = false;
            for (fd.decorators) |d| {
                if (isKernelDecorator(d)) is_kernel = true;
            }
            if (is_kernel) {
                if (fd.decorators.len != 1) return fail(st, "@gpu.kernel: a kernel takes no other decorators");
                try kernels.put(a, fd.name, st);
                continue;
            }
        }
        try keep.append(a, st);
    }
    if (kernels.count() == 0) return;
    program.data.program.body = keep.items;
    const V = struct {
        a: std.mem.Allocator,
        err: ?*Node = null,
        msg: []const u8 = "",
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.callee.kind != .identifier) return;
            const name = c.callee.data.identifier.name;
            if (!kernels.contains(name)) return;
            var grid: ?*Node = null;
            var block: ?*Node = null;
            for (c.kwargs) |kw| {
                if (std.mem.eql(u8, kw.name, "grid")) {
                    grid = kw.value;
                } else if (std.mem.eql(u8, kw.name, "block")) {
                    block = kw.value;
                } else {
                    v.err = n;
                    v.msg = "a kernel launch takes its arguments by position, plus grid= and block=";
                    return;
                }
            }
            if (grid == null or block == null or c.star_args != null or c.star_kwargs != null) {
                v.err = n;
                v.msg = "a kernel is launched as k(args..., grid=blocks, block=threads)";
                return;
            }
            const args = v.a.alloc(*Node, c.args.len + 3) catch return;
            const s = v.a.create(Node) catch return;
            s.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = name } } };
            args[0] = s;
            args[1] = grid.?;
            args[2] = block.?;
            @memcpy(args[3..], c.args);
            const id = v.a.create(Node) catch return;
            id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_gpu_launch" } } };
            c.callee = id;
            c.args = args;
            c.kwargs = &.{};
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.visit(&v, st);
    if (v.err) |n| return fail(n, v.msg);
}

fn fail(at: *Node, msg: []const u8) error{InvalidKernel} {
    __vars_desugar.diag = .{ .msg = msg, .line = at.line, .col = at.col, .file = at.file };
    return error.InvalidKernel;
}
