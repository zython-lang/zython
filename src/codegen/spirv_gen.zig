//! Escribe los núcleos de medida de la GPU (bench32.spv, bench64.spv) con el
//! emisor propio (spirv.zig: `benchKernel`). Lo llama gpu/gen.sh.
const std = @import("std");
const spirv = @import("spirv.zig");

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    for ([_]bool{ false, true }) |f64_| {
        const w = try spirv.benchKernel(a, f64_);
        const name = if (f64_) "bench64.spv" else "bench32.spv";
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = name, .data = std.mem.sliceAsBytes(w) });
    }
}
