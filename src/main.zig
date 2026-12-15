// Thin entry point. All CLI logic lives in `cli/mod.zig`.
const std = @import("std");
const cli = @import("cli/mod.zig");

pub fn main(init: std.process.Init) !void {
    // The compiler walks a program as deep as its calls go (a method
    // specialized while specializing another): a stack of its own, as large
    // as a large program needs (only what is used is taken).
    const T = struct {
        fn run(i: std.process.Init, out: *?anyerror) void {
            cli.run(i) catch |e| {
                out.* = e;
            };
        }
    };
    var failed: ?anyerror = null;
    const t = try std.Thread.spawn(.{ .stack_size = 512 << 20 }, T.run, .{ init, &failed });
    t.join();
    if (failed) |e| return e;
}
