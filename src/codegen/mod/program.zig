//! The whole program: `Codegen.emit` (prelude, runtime pieces, classes,
//! functions, module body, `main`), what the program uses (allocation,
//! threads, processes, `eval`), the `eval` table and traceback frames.
//!
//! Methods of `Codegen` (mod.zig), moved out of the struct; it re-exports them.

const std = @import("std");
const stdlib = @import("../../stdlib/mod.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const mono = @import("../../mono.zig");
const gen = @import("../generators.zig");
const lambda = @import("../lambda.zig");
const coll = @import("../collections.zig");
const unbox = @import("../unbox.zig");
const call = @import("../call.zig");
const expr = @import("../expr.zig");
const stmts = @import("../stmt.zig");
const inliner = @import("../inline.zig");
const valueclass = @import("../valueclass.zig");
const unused_consts = @import("../unused_consts.zig");
const owned_elems = @import("../owned_elems.zig");
const type_names = @import("../../types/names.zig");
const owned = @import("../owned.zig");
const classes = @import("../classes.zig");
const exceptions = @import("../exceptions.zig");
const closures = @import("../closures.zig");
const fastint = @import("../fastint.zig");
const fastu64 = @import("../fastu64.zig");
const fastba = @import("../fastba.zig");
const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;
const Monomorphizer = mono.Monomorphizer;
const runtime_prelude = @import("../runtime.zig").runtime_prelude;
const runtime_gc = @import("../runtime_gc.zig").text;
const arrgen = @import("../arrays.zig");
const runtime_image = @embedFile("../rt_image.zig");
const runtime_window = @embedFile("../rt_window.zig");
const runtime_directo = @embedFile("../rt_directo.zig");
const runtime_vistas = @embedFile("../rt_vistas.zig");
const runtime_fusion = @embedFile("../rt_fusion.zig");
const runtime_async = @embedFile("../rt_async.zig");
const runtime_eval = @embedFile("../rt_eval.zig");
const runtime_gpu = @embedFile("../rt_gpu.zig");
const runtime_cuda = @embedFile("../rt_cuda.zig");
const runtime_hip = @embedFile("../rt_hip.zig");
const runtime_metal = @embedFile("../rt_metal.zig");
const runtime_gpu_kernels = @embedFile("../rt_gpu_kernels.zig");
const runtime_procesos = @embedFile("../rt_procesos.zig");
const runtime_wasm_hilos = @embedFile("../rt_wasm_hilos.zig");
const runtime_subprocess = @embedFile("../rt_subprocess.zig");
const runtime_capi = @import("../rt_capi.zig").text;
const runtime_spmd = @embedFile("../rt_spmd.zig");
const zigBinOp = @import("../helpers.zig").zigBinOp;
const Scope = @import("../scope.zig").Scope;
const lexer = @import("../../lexer.zig");
const parser = @import("../../parser.zig");
const typechecker = @import("../../typechecker.zig");
const modules = @import("../../modules/mod.zig");
const desugar = @import("../../desugar.zig");
const testing = std.testing;
const Codegen = @import("../mod.zig").Codegen;
const ModuleBlock = @import("../mod.zig").ModuleBlock;
const __mod_vars = @import("../mod.zig");
const init = Codegen.init;
const w = Codegen.w;
const ws = Codegen.ws;
const writeIndent = Codegen.writeIndent;
const fieldIdent = Codegen.fieldIdent;
const sanitizeIdent = Codegen.sanitizeIdent;
const snapshotAliases = Codegen.snapshotAliases;
const restoreAliases = Codegen.restoreAliases;
const freshName = Codegen.freshName;
const typeOf = Codegen.typeOf;
const nodeIsBoxedInt = Codegen.nodeIsBoxedInt;
const typeIsBoxedInt = Codegen.typeIsBoxedInt;
const isXattr = Codegen.isXattr;
const classVarOwner = Codegen.classVarOwner;
const displayName = Codegen.displayName;
const classDefinesDunder = Codegen.classDefinesDunder;
const isKnownAttr = Codegen.isKnownAttr;
const binMixedFloat = Codegen.binMixedFloat;
const emitClassStruct = Codegen.emitClassStruct;
const emitMethod = Codegen.emitMethod;
const emitPolyBox = Codegen.emitPolyBox;
const emitPolyUnions = Codegen.emitPolyUnions;
const emitInstance = Codegen.emitInstance;
const emitFallOffGuard = Codegen.emitFallOffGuard;
const isinstanceTested = Codegen.isinstanceTested;
const paramRebound = Codegen.paramRebound;
const isI128Acc = Codegen.isI128Acc;
const isNativeIntList = Codegen.isNativeIntList;
const nodeIsNativeIntList = Codegen.nodeIsNativeIntList;
const isNativeIntSet = Codegen.isNativeIntSet;
const nodeIsNativeIntSet = Codegen.nodeIsNativeIntSet;
const emitNativeIntList = Codegen.emitNativeIntList;
const emitNativeIntSet = Codegen.emitNativeIntSet;
const exprIsNativeI128 = Codegen.exprIsNativeI128;
const collectI128Accumulators = Codegen.collectI128Accumulators;
const blockI128Safe = Codegen.blockI128Safe;
const stmtI128Safe = Codegen.stmtI128Safe;
const exprEscapesI128 = Codegen.exprEscapesI128;
const retTypeName = Codegen.retTypeName;
const paramTypeName = Codegen.paramTypeName;
const returnsSelfByValue = Codegen.returnsSelfByValue;
const declTypeName = Codegen.declTypeName;
const emitStmt = Codegen.emitStmt;
const emitBlock = Codegen.emitBlock;
const emitBlockWithGlobals = Codegen.emitBlockWithGlobals;
const collectGlobalNames = Codegen.collectGlobalNames;
const putDeclaredGlobals = Codegen.putDeclaredGlobals;
const collectionMutatedLater = Codegen.collectionMutatedLater;
const stmtMutatesCollection = Codegen.stmtMutatesCollection;
const exprMutatesCollection = Codegen.exprMutatesCollection;
const declaredEarlier = Codegen.declaredEarlier;
const bindingExtent = Codegen.bindingExtent;
const assignedLater = Codegen.assignedLater;
const loopVarEscapesBlock = Codegen.loopVarEscapesBlock;
const loopVarEscapesStmt = Codegen.loopVarEscapesStmt;
const fastCallable = Codegen.fastCallable;
const loopVarEscapesExpr = Codegen.loopVarEscapesExpr;
const native_iv_bits = Codegen.native_iv_bits;
const nativeBits = Codegen.nativeBits;
const subBitsOk = Codegen.subBitsOk;
const maxSubBits = Codegen.maxSubBits;
const nativeIvBitsOk = Codegen.nativeIvBitsOk;
const stmtBitsOk = Codegen.stmtBitsOk;
const nativeIvExprBitsOk = Codegen.nativeIvExprBitsOk;
const exprBitsOk = Codegen.exprBitsOk;
const blockUsesNameAfter = Codegen.blockUsesNameAfter;
const blockUsesName = Codegen.blockUsesName;
const stmtReadsName = Codegen.stmtReadsName;
const exprUsesName = Codegen.exprUsesName;
const exprReadsName = Codegen.exprReadsName;
const emitExpr = Codegen.emitExpr;
const noteErrNode = Codegen.noteErrNode;
const emitTruthy = Codegen.emitTruthy;
const emitIsInstance = Codegen.emitIsInstance;
const emitIsSubclass = Codegen.emitIsSubclass;
const isNarrowed = Codegen.isNarrowed;
const isCaptured = Codegen.isCaptured;
const captureIsPtr = Codegen.captureIsPtr;
const emitTypeOf = Codegen.emitTypeOf;
const emitStringLiteral = Codegen.emitStringLiteral;
const callIsVoid = Codegen.callIsVoid;
const isSuperCallNode = Codegen.isSuperCallNode;
const isSelfNode = Codegen.isSelfNode;
const emitReceiverPtr = Codegen.emitReceiverPtr;
const emitAsZyInt = Codegen.emitAsZyInt;
const emitBinary = Codegen.emitBinary;
const emitCoerced = Codegen.emitCoerced;
const emitAsF64 = Codegen.emitAsF64;
const emitAsI64 = Codegen.emitAsI64;
const emitAsI128 = Codegen.emitAsI128;
const CodegenError = @import("../mod.zig").CodegenError;
const isZigKeyword = @import("../mod.zig").isZigKeyword;
const isZigPrimitiveType = @import("../mod.zig").isZigPrimitiveType;
const exprCallsMain = @import("../mod.zig").exprCallsMain;
const callsMain = @import("../mod.zig").callsMain;
const compileToZig = @import("../mod.zig").compileToZig;
const runGeneratedZig = @import("../mod.zig").runGeneratedZig;
const assertZigCompiles = @import("../mod.zig").assertZigCompiles;
const literalExpr = @import("../mod.zig").literalExpr;
const needsRuntimeInit = @import("../mod.zig").needsRuntimeInit;
const externSymbol = @import("../mod.zig").externSymbol;
const cAbiTypeName = @import("../mod.zig").cAbiTypeName;
const exportAbiTypeName = @import("../mod.zig").exportAbiTypeName;
const emitExportWrapper = @import("../mod.zig").emitExportWrapper;
const isJsExtern = @import("../mod.zig").isJsExtern;
const isBoxedIntList = @import("../mod.zig").isBoxedIntList;
const jsAbiParam = @import("../mod.zig").jsAbiParam;
const emitExternFn = @import("../mod.zig").emitExternFn;
const emitJsExternWrapper = @import("../mod.zig").emitJsExternWrapper;
const stmtMentionsThreading = @import("../mod.zig").stmtMentionsThreading;
const nodeMentionsThreading = @import("../mod.zig").nodeMentionsThreading;

/// `bare.irq.handler` functions: for each, a C entry that hands the
/// interrupt frame to the Python function as a `Ptr`, and the naked stub the
/// interrupt table points to (it saves the registers a call may change,
/// aligns the stack, calls the entry, restores and returns with `iretq`).
fn emitIrqStubs(self: *Codegen, program: *Node) CodegenError!void {
    for (program.data.program.body) |st| {
        if (st.kind != .function_def or st.data.function_def.irq == 0) continue;
        const fd = st.data.function_def;
        const shown = ast.displayName(fd.name);
        var mangled: ?[]const u8 = null;
        var pt: ?*types.Type = null;
        for (self.m.instances.items) |inst| if (std.mem.eql(u8, inst.base_name, fd.name)) {
            mangled = inst.mangled_name;
            if (inst.params.len > 0) pt = inst.params[0].ty;
            break;
        };
        const mn = mangled orelse continue;
        if (fd.irq == 3) {
            // Raw trap/syscall dispatcher: takes [*]u64 TrapFrame, returns u64 new_rsp (0 = keep).
            try self.w("export fn __zy_irq_entry_{s}(frame: [*]u64) callconv(.c) u64 {{\n", .{shown});
            if (pt) |t| {
                try self.w("    return @bitCast(__zy_i64({s}({s}{{ .p = @ptrCast(@alignCast(frame)) }})));\n", .{ mn, try types.zigTypeName(self.arena, t) });
            } else {
                try self.ws("    _ = frame;\n");
                try self.w("    return @bitCast(__zy_i64({s}()));\n", .{mn});
            }
            try self.ws("}\n");
            try self.w("fn __zy_irq_addr_{s}() usize {{ return @intFromPtr(&__zy_irq_entry_{s}); }}\n", .{ shown, shown });
            continue;
        }
        try self.w("export fn __zy_irq_entry_{s}(frame: [*]u64) callconv(.c) void {{\n", .{shown});
        if (pt) |t| {
            try self.w("    _ = {s}({s}{{ .p = @ptrCast(@alignCast(frame)) }});\n", .{ mn, try types.zigTypeName(self.arena, t) });
        } else {
            try self.ws("    _ = frame;\n");
            try self.w("    _ = {s}();\n", .{mn});
        }
        try self.ws("}\n");
        // x86-64: the CPU pushed ss, rsp, rflags, cs, rip (and an error code
        // for some vectors). A dummy error code keeps one layout; nine
        // registers are saved; `frame` points at the saved rip.
        try self.w("fn __zy_irq_stub_{s}() callconv(.naked) noreturn {{\n", .{shown});
        try self.ws("    asm volatile (\n");
        if (fd.irq != 2) try self.ws("        \\\\ pushq $0\n");
        try self.ws("        \\\\ pushq %%rax\n        \\\\ pushq %%rcx\n        \\\\ pushq %%rdx\n        \\\\ pushq %%rsi\n        \\\\ pushq %%rdi\n        \\\\ pushq %%r8\n        \\\\ pushq %%r9\n        \\\\ pushq %%r10\n        \\\\ pushq %%r11\n");
        try self.ws("        \\\\ leaq 80(%%rsp), %%rdi\n        \\\\ subq $8, %%rsp\n        \\\\ cld\n");
        // (The handler an operand, not a name in the text: a use link-time
        // optimization sees.)
        try self.ws("        \\\\ call %[entry:c]\n");
        try self.ws("        \\\\ addq $8, %%rsp\n        \\\\ popq %%r11\n        \\\\ popq %%r10\n        \\\\ popq %%r9\n        \\\\ popq %%r8\n        \\\\ popq %%rdi\n        \\\\ popq %%rsi\n        \\\\ popq %%rdx\n        \\\\ popq %%rcx\n        \\\\ popq %%rax\n        \\\\ addq $8, %%rsp\n        \\\\ iretq\n");
        try self.w("        :\n        : [entry] \"i\" (&__zy_irq_entry_{s}),\n    );\n}}\n", .{shown});
        // aarch64: a vector table (VBAR_EL1) whose 16 entries all go to one
        // stub; it saves x0-x18, x29, x30 and elr/spsr, hands the handler
        // `frame` = [elr, spsr], restores and returns with `eret`.
        try self.ws("comptime {\n    if (@import(\"builtin\").cpu.arch == .x86_64) {\n");
        try self.w("        @export(&__zy_irq_stub_{s}, .{{ .name = \"__zy_irq_stub_{s}\" }});\n", .{ shown, shown });
        try self.ws("    } else if (@import(\"builtin\").cpu.arch == .aarch64) {\n        asm (\n");
        const lines = [_][]const u8{
            ".section .text,\"ax\"",            ".balign 2048",
            ".global __zy_irq_vectors_NAME",       "__zy_irq_vectors_NAME:",
            ".rept 16",                             ".balign 128",
            "b __zy_irq_common_NAME",               ".endr",
            "__zy_irq_common_NAME:",                "sub sp, sp, #192",
            "stp x0, x1, [sp, #0]",                 "stp x2, x3, [sp, #16]",
            "stp x4, x5, [sp, #32]",                "stp x6, x7, [sp, #48]",
            "stp x8, x9, [sp, #64]",                "stp x10, x11, [sp, #80]",
            "stp x12, x13, [sp, #96]",              "stp x14, x15, [sp, #112]",
            "stp x16, x17, [sp, #128]",             "stp x18, x29, [sp, #144]",
            "mrs x0, elr_el1",                      "mrs x1, spsr_el1",
            "stp x0, x1, [sp, #160]",               "str x30, [sp, #176]",
            "add x0, sp, #160",                     "bl __zy_irq_entry_NAME",
            "ldp x0, x1, [sp, #160]",               "msr elr_el1, x0",
            "msr spsr_el1, x1",                     "ldr x30, [sp, #176]",
            "ldp x18, x29, [sp, #144]",             "ldp x16, x17, [sp, #128]",
            "ldp x14, x15, [sp, #112]",             "ldp x12, x13, [sp, #96]",
            "ldp x10, x11, [sp, #80]",              "ldp x8, x9, [sp, #64]",
            "ldp x6, x7, [sp, #48]",                "ldp x4, x5, [sp, #32]",
            "ldp x2, x3, [sp, #16]",                "ldp x0, x1, [sp, #0]",
            "add sp, sp, #192",                     "eret",
        };
        for (lines) |l| {
            const t = try std.mem.replaceOwned(u8, self.arena, l, "NAME", shown);
            try self.w("            \\\\ {s}\n", .{t});
        }
        try self.ws("        );\n    } else if (@import(\"builtin\").cpu.arch == .riscv64) {\n        asm (\n");
        // riscv64 (S-mode): `stvec` in direct mode points at the stub; it
        // saves the caller-saved registers, hands `frame` = [sepc, scause,
        // stval], restores and returns with `sret`.
        const rv = [_][]const u8{
            ".section .text,\"ax\"",      ".balign 4",
            ".global __zy_irq_vectors_NAME", "__zy_irq_vectors_NAME:",
            "addi sp, sp, -160",            "sd ra, 0(sp)",
            "sd t0, 8(sp)",                 "sd t1, 16(sp)",
            "sd t2, 24(sp)",                "sd a0, 32(sp)",
            "sd a1, 40(sp)",                "sd a2, 48(sp)",
            "sd a3, 56(sp)",                "sd a4, 64(sp)",
            "sd a5, 72(sp)",                "sd a6, 80(sp)",
            "sd a7, 88(sp)",                "sd t3, 96(sp)",
            "sd t4, 104(sp)",               "sd t5, 112(sp)",
            "sd t6, 120(sp)",               "csrr t0, sepc",
            "sd t0, 128(sp)",               "csrr t0, scause",
            "sd t0, 136(sp)",               "csrr t0, stval",
            "sd t0, 144(sp)",               "addi a0, sp, 128",
            "call __zy_irq_entry_NAME",     "ld t0, 128(sp)",
            "csrw sepc, t0",                "ld ra, 0(sp)",
            "ld t0, 8(sp)",                 "ld t1, 16(sp)",
            "ld t2, 24(sp)",                "ld a0, 32(sp)",
            "ld a1, 40(sp)",                "ld a2, 48(sp)",
            "ld a3, 56(sp)",                "ld a4, 64(sp)",
            "ld a5, 72(sp)",                "ld a6, 80(sp)",
            "ld a7, 88(sp)",                "ld t3, 96(sp)",
            "ld t4, 104(sp)",               "ld t5, 112(sp)",
            "ld t6, 120(sp)",               "addi sp, sp, 160",
            "sret",
        };
        for (rv) |l| {
            const t = try std.mem.replaceOwned(u8, self.arena, l, "NAME", shown);
            try self.w("            \\\\ {s}\n", .{t});
        }
        try self.ws("        );\n    }\n}\n");
        // `address(handler)`: what the interrupt table holds for it.
        try self.w("fn __zy_irq_addr_{s}() usize {{\n", .{shown});
        try self.w("    if (comptime @import(\"builtin\").cpu.arch == .aarch64 or @import(\"builtin\").cpu.arch == .riscv64) return @intFromPtr(&@extern(*const u8, .{{ .name = \"__zy_irq_vectors_{s}\" }}).*);\n", .{shown});
        try self.w("    return @intFromPtr(&__zy_irq_stub_{s});\n}}\n", .{shown});
    }
}

/// Emit Multiboot2 header in `.multiboot2` whenever the program calls
/// `bare.boot.multiboot2(...)`. Scans the AST for literal `arch`/`width`/`height`/`depth`
/// arguments (defaults: arch=0 i386, no framebuffer tag unless width & height > 0).
fn emitBootHeaders(self: *Codegen, program: *Node) CodegenError!void {
    const Scan = struct {
        found: bool = false,
        arch: u32 = 0,
        width: u32 = 0,
        height: u32 = 0,
        depth: u32 = 32,
        fn intLit(n: *Node) ?u32 {
            return if (n.kind == .int_literal and n.data.int_literal.value >= 0) @intCast(n.data.int_literal.value) else null;
        }
        fn visit(s: *@This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_bare_boot_multiboot2"))
            {
                s.found = true;
                const args = n.data.call.args;
                if (args.len >= 1) if (intLit(args[0])) |v| { s.arch = v; };
                if (args.len >= 2) if (intLit(args[1])) |v| { s.width = v; };
                if (args.len >= 3) if (intLit(args[2])) |v| { s.height = v; };
                if (args.len >= 4) if (intLit(args[3])) |v| { s.depth = v; };
                for (n.data.call.kwargs) |kw| {
                    if (intLit(kw.value)) |v| {
                        if (std.mem.eql(u8, kw.name, "arch")) s.arch = v
                        else if (std.mem.eql(u8, kw.name, "width")) s.width = v
                        else if (std.mem.eql(u8, kw.name, "height")) s.height = v
                        else if (std.mem.eql(u8, kw.name, "depth")) s.depth = v;
                    }
                }
            }
            ast.forEachChild(n, s, visit);
        }
    };
    var scan = Scan{};
    for (program.data.program.body) |st| Scan.visit(&scan, st);
    if (!scan.found) return;
    const magic: u32 = 0xE85250D6;
    const has_fb = scan.width > 0 and scan.height > 0;
    // Header (16 bytes) + optional framebuffer tag (20 bytes + 4 pad = 24 bytes) + end tag (8 bytes).
    const hdr_len: u32 = if (has_fb) 48 else 24;
    const checksum: u32 = 0 -% (magic +% scan.arch +% hdr_len);
    if (has_fb) {
        try self.w(
            \\const __ZyMb2Header = extern struct {{
            \\    magic: u32 = 0x{x},
            \\    arch: u32 = {d},
            \\    header_length: u32 = {d},
            \\    checksum: u32 = 0x{x},
            \\    fb_type: u16 = 5,
            \\    fb_flags: u16 = 0,
            \\    fb_size: u32 = 20,
            \\    fb_width: u32 = {d},
            \\    fb_height: u32 = {d},
            \\    fb_depth: u32 = {d},
            \\    fb_pad: u32 = 0,
            \\    end_type: u16 = 0,
            \\    end_flags: u16 = 0,
            \\    end_size: u32 = 8,
            \\}};
            \\export const __zy_multiboot2_header: __ZyMb2Header align(8) linksection(".multiboot2") = .{{}};
            \\
        , .{ magic, scan.arch, hdr_len, checksum, scan.width, scan.height, scan.depth });
    } else {
        try self.w(
            \\const __ZyMb2Header = extern struct {{
            \\    magic: u32 = 0x{x},
            \\    arch: u32 = {d},
            \\    header_length: u32 = {d},
            \\    checksum: u32 = 0x{x},
            \\    end_type: u16 = 0,
            \\    end_flags: u16 = 0,
            \\    end_size: u32 = 8,
            \\}};
            \\export const __zy_multiboot2_header: __ZyMb2Header align(8) linksection(".multiboot2") = .{{}};
            \\
        , .{ magic, scan.arch, hdr_len, checksum });
    }
}

/// Emit a complete Zig module from the monomorphized program.
pub fn emit(self: *Codegen, program: *Node) CodegenError![]const u8 {
    @import("../stmt/raise_reach.zig").cg = self;
    // Los núcleos CUDA son de esta compilación (en una fusión en paralelo,
    // cada compartimento tiene su módulo PTX).
    arrgen.cuda_kernels = .empty;
    @import("../gpu_launch.zig").reset();
    // The C header of `--lib`, of this generation too (an earlier round's,
    // `compileSource`, is gone with its memory).
    __mod_vars.lib_header = .empty;
    try self.ws("const std = @import(\"std\");\n\n");
    // This module, for the runtime's own optional declarations
    // (`@hasDecl(__zy_mod, ...)`): in a compartment of `--parallel` the root
    // is the program that runs them all, not this module.
    try self.ws("const __zy_mod = @This();\n");
    // Zython Core: its own small runtime instead of the whole one (no
    // operating system, libc or collector), the typed-pointer layer and `bare`.
    const core = __mod_vars.core_mode;
    try self.w("const __zy_memcheck: u8 = {d};\n", .{__mod_vars.memcheck_mode});
    if (core) {
        // Zython Core provides a full 64-bit untagged machine-word `ZyInt` in
        // `rt_core.zig` (no 63-bit tag shift, no big-int heap bloat, lossless
        // 64-bit physical/virtual addresses, PTEs, and MSRs).
        try self.ws(@embedFile("../rt_core.zig"));
        try self.ws(@embedFile("../runtime/32_lowlevel.zig"));
        try self.ws(@embedFile("../rt_bare.zig"));
    } else try self.ws("const __zy_core_mode = false;\n");
    if (!core) {
    // El GIL y todo lo que cuelga de él solo existen en un programa que
    // importe `threading`: los demás no pagan ni una rama.
    // No se puede mirar los `import`: el enlazador ya los consumió y
    // reescribió cada miembro a su símbolo plano. Lo que queda, y es lo que
    // de verdad importa, son esos símbolos.
    self.uses_threading = self.programUsesThreading(program);
    self.uses_mp_threads = !self.uses_threading and self.programUsesMpProcess(program);
    // En WebAssembly sin hilos (`single_threaded`) cada `Thread.start()`
    // ejecuta su función en el acto, que da el mismo resultado para el
    // patrón lanzar-y-esperar.
    try self.w("const __zy_threads = {s} and (!@import(\"builtin\").single_threaded or __zy_wasm_mt);\n\n", .{if (self.uses_threading) "true" else if (self.uses_mp_threads) "__zy_is_windows" else "false"});
    const uses_eval = programUsesEval(program);
    const has_stream_redirect = self.m.stream_redirect or programMentionsPrefix(program, "__zy_sys_stdout") or programMentionsPrefix(program, "__zy_sys_stderr") or uses_eval;
    const has_atexit = programMentionsPrefix(program, "__zy_atexit") or uses_eval;
    try self.w("const __zy_has_stream_redirect: bool = {};\nconst __zy_has_atexit: bool = {};\n", .{ has_stream_redirect, has_atexit });
    self.uses_arrays = arrgen.programUsesArrays(self);
    const needs_async = programMentionsPrefix(program, "__zy_asyncio_") or programHasAsync(program) or uses_eval;
    const needs_gpu = self.uses_arrays or programMentionsPrefix(program, "__zy_gpu_") or @import("../gpu_kernel.zig").kernels.items.len > 0;
    const needs_subp = programMentionsPrefix(program, "__zy_subprocess_") or uses_eval;
    try self.ws(runtime_gc);
    try self.ws(runtime_prelude);
    try self.ws("\n");
    // La Ruta Directa de los sockets (rt_directo.zig): el runtime de
    // `socket` la nombra, y Zig solo compila lo que se usa.
    try self.ws(runtime_directo);
    // Las vistas de archivo con semántica de instantánea (rt_vistas.zig).
    try self.ws(runtime_vistas);
    // Los canales entre compartimentos de un ejecutable fusionado.
    try self.w("const __zy_fused = {};\n", .{__mod_vars.fused or __mod_vars.fused_parallel});
    try self.w("const __zy_fused_parallel = {};\nconst __zy_comp_index: usize = {d};\n", .{ __mod_vars.fused_parallel, __mod_vars.comp_index });
    try self.ws(runtime_fusion);
    // asyncio: tareas sobre las mismas fibras, solo si el programa usa async/asyncio.
    if (needs_async) try self.ws(runtime_async);
    // eval/exec: el intérprete y la tabla de funciones que puede llamar
    // (rt_eval.zig), solo si el programa los usa. El CLI escribe junto a
    // `main.zig` el lexer y el parser que importa (`zyeval/`).
    if (uses_eval) try self.ws(runtime_eval);
    // Calls through dynamic values (`__zy_dyn_call`) live there too: always
    // included (Zig only compiles what is used); without eval/getattr the
    // tables by name are empty.
    try self.ws(@embedFile("../rt_dynmeth.zig"));
    // Classes made when the program runs (`type(name, bases, ns)`).
    try self.ws(@embedFile("../rt_rtclass.zig"));
    // GPU: núcleos de arrays float32 en la GPU (solo si hay arrays o gpu).
    if (needs_gpu) {
        try self.ws(runtime_gpu);
        try self.ws(runtime_gpu_kernels);
        try self.ws(runtime_cuda);
        try self.ws(runtime_hip);
        try self.ws(runtime_metal);
    } else {
        try self.ws("inline fn __zy_gpu_forget(_: usize, _: usize) void {}\n");
    }
    // Valores y canales entre procesos de `multiprocessing`.
    try self.ws(runtime_procesos);
    // Hilos reales en WebAssembly (Workers con la misma memoria).
    try self.ws(runtime_wasm_hilos);
    // subprocess: hijos con tuberías (rt_subprocess.zig).
    if (needs_subp) try self.ws(runtime_subprocess);
    // `sys.modules`: the names of the imported modules.
    try self.ws("const __zy_module_names = [_][]const u8{");
    for (@import("../../modules/mod.zig").imported_modules.items, 0..) |mn, i| {
        try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else " ", mn });
    }
    try self.ws(" };\n");
    // A module taken from CPython's `Lib/` is under the PSF License, whose
    // notice goes with the program (kept in the binary, see `main`).
    if (@import("../../modules/mod.zig").uses_cpython_lib) {
        try self.ws("const __zy_psf_notice: []const u8 = \"Portions of this program are compiled from the Python standard library. Copyright (c) 2001 Python Software Foundation; All Rights Reserved. Licensed under the PSF License Agreement for Python (https://docs.python.org/3/license.html).\";\n");
    } else try self.ws("const __zy_psf_notice: []const u8 = \"\";\n");
    // La C-API de CPython, si el programa importa un módulo de extensión.
    if (@import("../../modules/mod.zig").cext_paths.items.len > 0) try self.ws(runtime_capi);
    // The attributes of the module `builtins` as a value, by name
    // (rt_dynmeth.zig `__ZyBuiltinsModule`): the built-in functions and
    // types (pybuiltins.zig).
    try self.ws("fn __zy_builtins_attr(name: []const u8) ?ZyAny {\n");
    for (@import("../../pybuiltins.zig").all) |b| switch (b.kind) {
        .function => try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return __zy_builtin_fn(\"{s}\");\n", .{ b.name, b.name }),
        .type => try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return __zy_builtin_type(\"{s}\");\n", .{ b.name, b.name }),
        .value => {},
    };
    try self.ws("    return null;\n}\n");
    if (self.uses_arrays) try self.ws(arrgen.runtime_text);
    self.runtime_end = self.out.items.len;
    // Las funciones usadas como valor: un enum con una variante por
    // función (ver mono/types_resolve.zig, collectFnValues).
    if (self.m.fn_values.items.len > 0) {
        try self.ws("const ZyFn = enum {\n");
        for (self.m.fn_values.items) |fname| try self.w("    @\"{s}\",\n", .{fname});
        // (A `__qualname__` the program set is what the repr shows.)
        // Its attributes and specials, by name (runtime `__zy_is_fn`): one
        // dict per function, whatever holds it.
        try self.ws("    pub fn __zy_fn_attrs(self: ZyFn) ?*__ZyFattrs {\n        return __zy_fattrs_global(@tagName(self));\n    }\n");
        try self.ws("    pub fn __zy_fn_specials(self: ZyFn) __ZyFnSpecials {\n        return .{ .name = self.__zy_fn_pyname(), .qualname = self.__zy_fn_qualname(), .doc = self.__zy_fn_doc(), .module = self.__zy_fn_module(), .code = self.__zy_fn_code() };\n    }\n");
        // Its `__code__`: parameters and locals by name, where it is written.
        try self.ws("    pub fn __zy_fn_code(self: ZyFn) ?*const __ZyCodeInfo {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| {
            try self.w("            .@\"{s}\" => ", .{fname});
            if (self.m.funcs.get(fname)) |fnode| try @import("../fattrs.zig").emitCodeInfo(self, fnode) else try self.ws("null");
            try self.ws(",\n");
        }
        try self.ws("        };\n    }\n");
        // Its `__module__`: the module of the file it is written in.
        try self.ws("    pub fn __zy_fn_module(self: ZyFn) []const u8 {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| try self.w("            .@\"{s}\" => \"{s}\",\n", .{ fname, fnModule(self, fname) });
        try self.ws("        };\n    }\n");
        // Its `__qualname__` (a decorator's wrapper: `log.<locals>.w`).
        try self.ws("    pub fn __zy_fn_qualname(self: ZyFn) []const u8 {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| try self.w("            .@\"{s}\" => \"{s}\",\n", .{ fname, try fnQualname(self, fname) });
        try self.ws("        };\n    }\n");
        try self.ws("    fn __zy_str_m(self: ZyFn) []const u8 {\n        if (__zy_fn_repr_set(__ZyFattrsGlobal.map.get(@tagName(self)), @intFromEnum(self))) |r| return r;\n        return switch (self) {\n");
        for (self.m.fn_values.items, 0..) |fname, i| {
            try self.w("            .@\"{s}\" => \"<function {s} at 0x7f5a{x:0>8}>\",\n", .{ fname, try fnQualname(self, fname), 0x1000 + i * 0x60 });
        }
        try self.ws("        };\n    }\n    fn __zy_repr_m(self: ZyFn) []const u8 {\n        return self.__zy_str_m();\n    }\n");
        // Its docstring (`f.__doc__` of a function value).
        try self.ws("    pub fn __zy_fn_doc(self: ZyFn) ?[]const u8 {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| {
            try self.w("            .@\"{s}\" => ", .{fname});
            const doc: ?[]const u8 = if (self.m.funcs.get(fname)) |fnode| @import("../../mono/types_resolve/expr_names_members.zig").closureDoc(fnode) else null;
            if (doc) |d| try self.emitStringLiteral(d) else try self.ws("null");
            try self.ws(",\n");
        }
        try self.ws("        };\n    }\n");
        // Called as a dynamic value: through the table of functions that take
        // dynamic arguments (`__zy_eval_fns`).
        try self.ws("    fn __zy_name(self: ZyFn) []const u8 {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| try self.w("            .@\"{s}\" => \"{s}\",\n", .{ fname, ast.displayName(fname) });
        try self.ws("        };\n    }\n");
        // `f.__name__` by `getattr`: a built-in taken as a value (`__bi_int`)
        // is named as the built-in.
        try self.ws("    pub fn __zy_fn_pyname(self: ZyFn) []const u8 {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| try self.w("            .@\"{s}\" => \"{s}\",\n", .{ fname, fnPyName(self, fname) });
        try self.ws("        };\n    }\n");
        // A built-in function (`isBuiltinFn`): a class holding it does not
        // bind it to its objects (`__zy_descr_get`).
        try self.ws("    pub fn __zy_fn_builtin(self: ZyFn) bool {\n        return switch (self) {\n");
        for (self.m.fn_values.items) |fname| try self.w("            .@\"{s}\" => {},\n", .{ fname, @import("../../desugar/classes.zig").isBuiltinFn(fname) });
        try self.ws("        };\n    }\n");
        // Called through a dynamic value: its own entry of the table (by its
        // tag: two `def g` share the Python name), keywords too.
        try self.ws("    fn __zy_dyncall(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {\n        const f: *ZyFn = @ptrCast(@alignCast(p));\n        return __zy_fn_dyncall_kw(@tagName(f.*), f.__zy_name(), args.iterSlice(), kw);\n    }\n    pub fn __zy_dyncall_fast(p: *anyopaque, av: []const ZyAny) __zy_RErr!ZyAny {\n        const f: *ZyFn = @ptrCast(@alignCast(p));\n        return __zy_fn_dyncall_kw(@tagName(f.*), f.__zy_name(), av, ZyAny.fromNone());\n    }\n};\n\n");
    }
    // El lienzo de dibujo (y su fuente), solo si alguien lo usa.
    var needs_image = programMentionsPrefix(program, "__zy__zyimage_default_font_bytes");
    if (!needs_image) {
        for (self.store.types.items) |t| {
            if (t.kind == .instance and std.mem.eql(u8, t.class_name, "__ZyCanvas")) {
                needs_image = true;
                break;
            }
        }
    }
    if (needs_image) try self.ws(runtime_image);
    // Native windowing, input, clipboard, GPU surface & audio hooks, only when used.
    if (programMentionsPrefix(program, "__zy__zywindow_")) try self.ws(runtime_window);

    }
    // Determine if any instance or top-level uses allocation (lists with gc/arena/manual).
    const uses_alloc = !core and self.programUsesAlloc(program);

    // Collect names declared `global` in any function body. These will be
    // emitted as Zig module-level variables so functions can mutate them.
    // Antes de cualquier análisis: las funciones de una sola expresión se
    // sustituyen en el sitio de la llamada (ver inline.zig), y todo lo que
    // viene después —rango de los bucles, escapes— ve el cuerpo final.
    self.top_body = program.data.program.body;
    inliner.inlineExprFunctions(self, program) catch return CodegenError.OutOfMemory;
    analyzeSpscQueues(self, program);
    // Difference-constraint bounds-check elimination (`bce.zig`) and
    // `@checkfree` compile-time verification.
    @import("../bce.zig").analyzeProgram(self, program);
    for (self.bce_report.items) |e| {
        if (e.check_free and !e.proven) {
            self.err_node = e.node;
            self.err_msg = try std.fmt.allocPrint(self.arena, "@checkfree function '{s}' retains unproven bounds check on '{s}[...]'", .{ e.fn_name, e.target });
            return CodegenError.UnsupportedConstruct;
        }
    }
    // Clases inmutables por valor: afecta al nombre de su tipo en todo el
    // programa, así que va antes de emitir nada.
    const value_classes = try self.arena.create(std.StringHashMap(void));
    value_classes.* = std.StringHashMap(void).init(self.arena);
    valueclass.compute(self, program, value_classes) catch return CodegenError.OutOfMemory;
    self.value_classes = value_classes;
    type_names.value_classes = value_classes;
    // Each imported module's code, between its markers: a function of its
    // own that its first import runs (`emitModuleInits`).
    var block_order = std.ArrayList(*ModuleBlock).empty;
    try collectModuleBlocks(self, program, &block_order);
    var global_names = std.StringHashMap(void).init(self.arena);
    for (program.data.program.body) |stmt| {
        if (stmt.kind == .function_def) {
            try self.collectGlobalNames(stmt.data.function_def.body, &global_names);
        }
        // `global x` dentro de un método también hace de `x` un global.
        if (stmt.kind == .class_def) for (stmt.data.class_def.methods) |m| {
            try self.collectGlobalNames(m.data.function_def.body, &global_names);
        };
    }
    // A module-level variable read inside a function is a Python global
    // (only *assigning* one needs a `global` declaration), so it must live
    // at module scope in the generated Zig too. A function that binds the
    // same name locally keeps its local.
    {
        var top_vars = std.StringHashMap(void).init(self.arena);
        const Top = struct {
            fn collect(a: std.mem.Allocator, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
                for (body) |stmt| switch (stmt.kind) {
                    .assign => if (stmt.data.assign.target_node == null and stmt.data.assign.target.len > 0) {
                        out.put(stmt.data.assign.target, {}) catch return CodegenError.OutOfMemory;
                    },
                    // `WHITE, BLACK = 0, 1`: each name.
                    .tuple_unpack => for (stmt.data.tuple_unpack.targets) |t| if (t.len > 0) {
                        out.put(t, {}) catch return CodegenError.OutOfMemory;
                    },
                    // A module name first assigned inside a block of module
                    // code (`if`, `try`/`except`/`else`).
                    .if_stmt => {
                        try collect(a, stmt.data.if_stmt.then_body, out);
                        if (stmt.data.if_stmt.else_body) |eb| try collect(a, eb, out);
                    },
                    // And inside module-level loops (a loop variable that
                    // module lambdas read, desugar `loopVarCells`), and the
                    // loop's target, a module variable too (`binascii._i`
                    // through the module object).
                    .for_stmt => {
                        // (Not a name of the compiler's own, `__zy_it_...`:
                        // the desugared loop copies it into the variable.)
                        const vn = stmt.data.for_stmt.var_name;
                        if (vn.len > 0 and !std.mem.startsWith(u8, vn, "__")) out.put(vn, {}) catch return CodegenError.OutOfMemory;
                        try collect(a, stmt.data.for_stmt.body, out);
                        if (stmt.data.for_stmt.orelse_body) |ob| try collect(a, ob, out);
                    },
                    .while_stmt => {
                        try collect(a, stmt.data.while_stmt.body, out);
                        if (stmt.data.while_stmt.orelse_body) |ob| try collect(a, ob, out);
                    },
                    .with_stmt => {
                        for (stmt.data.with_stmt.items) |it| if (it.var_name) |vn| {
                            if (vn.len > 0 and !std.mem.startsWith(u8, vn, "__")) out.put(vn, {}) catch return CodegenError.OutOfMemory;
                        };
                        try collect(a, stmt.data.with_stmt.body, out);
                    },
                    .match_stmt => {
                        for (stmt.data.match_stmt.cases) |cs| try collect(a, cs.body, out);
                    },
                    .try_stmt => {
                        const t = stmt.data.try_stmt;
                        try collect(a, t.body, out);
                        for (t.handlers) |h| try collect(a, h.body, out);
                        if (t.except_body) |eb| try collect(a, eb, out);
                        if (t.orelse_body) |ob| try collect(a, ob, out);
                        if (t.finally_body) |fb| try collect(a, fb, out);
                    },
                    else => {},
                };
            }
        };
        try Top.collect(self.arena, program.data.program.body, &top_vars);
        const default_names = unused_consts.collectDefaults(self.arena, program);
        // Which bodies mention each module variable, gathered once: a body
        // is asked about a name only when it mentions it. A body is known
        // by its place: the instances, then the methods, then the module's
        // statements (its `def`s).
        const name_usage = @import("name_usage.zig");
        const n_inst = self.m.instances.items.len;
        const n_meth = self.m.methods.items.len;
        const top = program.data.program.body;
        var mentioned_by = std.StringHashMap(std.ArrayList(usize)).init(self.arena);
        var mention_all = std.ArrayList(usize).empty;
        for (0..n_inst + n_meth + top.len) |id| {
            const body = if (id < n_inst)
                self.m.instances.items[id].body
            else if (id < n_inst + n_meth)
                self.m.methods.items[id - n_inst].body
            else if (top[id - n_inst - n_meth].kind == .function_def)
                top[id - n_inst - n_meth].data.function_def.body
            else
                continue;
            const ms = try name_usage.bodyMentions(self.arena, body);
            if (ms.all) {
                try mention_all.append(self.arena, id);
                continue;
            }
            var nit = ms.names.keyIterator();
            while (nit.next()) |nm| if (top_vars.contains(nm.*)) {
                const g = try mentioned_by.getOrPut(nm.*);
                if (!g.found_existing) g.value_ptr.* = .empty;
                try g.value_ptr.append(self.arena, id);
            };
        }
        // The functions the module's code makes (a lambda, a `def` in a
        // loop of it): they read the module's names when they run, as a
        // function of the module does (`lambda.isModuleGlobal`).
        var module_fns = std.ArrayList(*Node).empty;
        {
            const F = struct {
                a: std.mem.Allocator,
                out: *std.ArrayList(*Node),
                fn go(f: *@This(), n: *Node) void {
                    if (n.kind == .lambda_expr or n.kind == .function_def) f.out.append(f.a, n) catch {};
                    if (n.kind == .class_def) return;
                    ast.forEachChild(n, f, go);
                }
            };
            var f = F{ .a = self.arena, .out = &module_fns };
            for (top) |st| if (st.kind != .function_def and st.kind != .class_def) F.go(&f, st);
        }
        var it = top_vars.keyIterator();
        while (it.next()) |k| {
            if (global_names.contains(k.*)) continue;
            var used = false;
            var shadowed = false;
            for (module_fns.items) |fnode| {
                if (moduleFnReads(self, fnode, k.*)) used = true;
            }
            // Un valor por defecto (`def f(x, kind=U16)`) se emite en cada
            // llamada, en el cuerpo de quien llama: el nombre tiene que ser
            // global aunque ninguna función lo escriba.
            if (default_names.contains(k.*)) {
                try global_names.put(k.*, {});
                continue;
            }
            const ids = if (mentioned_by.get(k.*)) |l| l.items else &.{};
            for ([_][]const usize{ ids, mention_all.items }) |list| for (list) |id| {
                if (id >= n_inst + n_meth) continue;
                const body, const params = if (id < n_inst)
                    .{ self.m.instances.items[id].body, self.m.instances.items[id].params }
                else
                    .{ self.m.methods.items[id - n_inst].body, self.m.methods.items[id - n_inst].params };
                if (!self.blockUsesName(body, k.*)) continue;
                // A function that binds the name (without `global`) has a
                // local of its own: it does not read the module's.
                if (bindsLocally(self, body, k.*)) continue;
                used = true;
                if (paramRebound(body, k.*)) shadowed = true;
                for (params) |p| if (std.mem.eql(u8, p.name, k.*)) {
                    shadowed = true;
                };
            };
            // The functions emitted as written (an interrupt handler).
            if (!used) for ([_][]const usize{ ids, mention_all.items }) |list| for (list) |id| {
                if (id < n_inst + n_meth) continue;
                const fd = top[id - n_inst - n_meth].data.function_def;
                if (!self.blockUsesName(fd.body, k.*) or bindsLocally(self, fd.body, k.*)) continue;
                var is_param = false;
                for (fd.params) |p| if (std.mem.eql(u8, p.name, k.*)) {
                    is_param = true;
                };
                if (!is_param) used = true;
            };
            if (used and !shadowed) try global_names.put(k.*, {});
        }
        // A name a module's code binds and other code reads (the program's,
        // another module's): each runs in its own function, so it is a
        // global of Zig too.
        if (block_order.items.len > 0) try crossBlockGlobals(self, program, block_order.items, &global_names);
    }
    // `eval(code)` / `exec(code)` in a function, with the module's globals
    // (no dict given): what the code names may be any module variable, so
    // each is a global of Zig, there for `globals()` to see.
    {
        const E = struct {
            hit: bool = false,
            fn go(e: *@This(), n: *Node) void {
                if (e.hit) return;
                if (n.kind == .call and n.data.call.callee.kind == .identifier and n.data.call.args.len < 2) {
                    const cn = n.data.call.callee.data.identifier.name;
                    if (std.mem.eql(u8, cn, "eval") or std.mem.eql(u8, cn, "exec") or std.mem.eql(u8, cn, "globals")) {
                        e.hit = true;
                        return;
                    }
                }
                ast.forEachChild(n, e, go);
            }
        };
        var e = E{};
        for (program.data.program.body) |stmt| {
            if (stmt.kind == .function_def) for (stmt.data.function_def.body) |b| E.go(&e, b);
            if (stmt.kind == .class_def) for (stmt.data.class_def.methods) |m| if (m.kind == .function_def) for (m.data.function_def.body) |b| E.go(&e, b);
        }
        if (e.hit) for (program.data.program.body) |stmt| {
            if (stmt.kind == .assign and stmt.data.assign.target_node == null and !std.mem.startsWith(u8, stmt.data.assign.target, "__")) try global_names.put(stmt.data.assign.target, {});
        };
    }
    self.zig_globals = &global_names;

    // Exception support (Fase 1): register user-defined exception classes
    // and compute which functions/methods can raise (so their signatures
    // become `__zy_RErr!T` and calls to them are wrapped in `try`).
    var exc_ids = std.StringHashMap(u32).init(self.arena);
    self.exc_ids = &exc_ids;
    var raise_funcs = std.StringHashMap(void).init(self.arena);
    var raise_methods = std.StringHashMap(void).init(self.arena);
    self.raise_funcs = &raise_funcs;
    self.raise_methods = &raise_methods;
    var raise_gens = std.AutoHashMap(usize, void).init(self.arena);
    self.raise_gens = &raise_gens;
    var caught_exc = std.StringHashMap(void).init(self.arena);
    self.caught_exc = &caught_exc;
    try exceptions.collectCaught(self, &caught_exc);
    try exceptions.collectCaughtBody(self, program.data.program.body, &caught_exc);
    try exceptions.collectImplicitCatch(program.data.program.body, &caught_exc);
    var deleted_attrs = std.StringHashMap(void).init(self.arena);
    self.deleted_attrs = &deleted_attrs;
    @import("../stmt/unpack_and_del.zig").collectDeletedAttrs(program, &deleted_attrs);
    @import("../stmt/unpack_and_del.zig").collectRawNewFields(self, program, &deleted_attrs);
    // The fields each class's objects are born without (stored later): gone
    // until stored, like a deleted one.
    var born_unset = std.StringHashMap(std.StringHashMap(void)).init(self.arena);
    self.born_unset = &born_unset;
    try @import("../unset_fields.zig").collect(self, &born_unset, &deleted_attrs);
    // Un `for` sobre un objeto con `__next__` captura el StopIteration
    // que salga de él (también el de un `next()` de dentro).
    for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.method_name, "__next__")) {
        try caught_exc.put("StopIteration", {});
        break;
    };
    // A CPython extension hands every exception to Python.
    if (__mod_vars.pyext_name != null) {
        try caught_exc.put("Exception", {});
        try caught_exc.put("BaseException", {});
    }
    self.catches_zde = exceptions.programCatches(self, "ZeroDivisionError");
    self.catches_pow = self.catches_zde or exceptions.programCatches(self, "OverflowError");
    // (Which nested defs and lambdas are made with a dict of attributes.)
    try @import("../fattrs.zig").markBoxedClosures(self);
    var exc_live = std.StringHashMap(void).init(self.arena);
    try exceptions.computeExcLive(self, &exc_live);
    self.exc_live = &exc_live;
    try exceptions.markThrownGens(self, program);
    try exceptions.computeRaisers(self, &raise_funcs, &raise_methods);

    var param_escapes = std.StringHashMap([]bool).init(self.arena);
    self.param_escapes = &param_escapes;
    try stmts.computeParamEscapes(self, &param_escapes);

    var str_param_escapes = std.StringHashMap([]bool).init(self.arena);
    try stmts.computeStrParamEscapes(self, &str_param_escapes);

    var owned_fields = std.StringHashMap(void).init(self.arena);
    try owned.compute(self, program, &owned_fields);
    @import("../ownership_verify.zig").resetStats();
    @import("../ownership_verify.zig").verifyOwnedFields(self, program, &owned_fields);
    self.owned_fields = &owned_fields;
    // (`ZY_MEM_REPORT=1`: which objects can be in a reference cycle.)
    @import("../mem_graph.zig").report(self);
    // Listas de cadenas dueñas de sus elementos (ver owned_elems.zig).
    var owned_elem_fields = std.StringHashMap(void).init(self.arena);
    owned_elems.compute(self, program, &owned_elem_fields) catch return CodegenError.OutOfMemory;
    self.owned_elems = &owned_elem_fields;
    try exceptions.emitUserExcRegistry(self, &exc_ids);
    // La ruta del programa, para las trazas que imprime `__zy_panic`.
    try self.w("const __zy_src_path: []const u8 = \"{f}\";\n\n", .{std.zig.fmtString(self.src_file)});

    // Constants of the built-in modules (`math.pi`, `sys.platform`, ...).
    for (stdlib.modules) |sm| {
        for (sm.members) |mem| {
            if (mem.value) |v| {
                const tn: []const u8 = switch (mem.ret) {
                    .float => "f64",
                    .str => "[]const u8",
                    .int => "ZyInt",
                    .bool => "bool",
                    else => "f64",
                };
                try self.w("const {s}: {s} = {s};\n", .{ mem.symbol, tn, v });
            }
        }
    }
    try self.ws("\n");

    // Con `eval`/`exec`/`globals()` el código puede nombrar cualquiera.
    const keep_consts = programUsesEval(program) or programCallsNamed(program, "globals");
    var mod_int_consts = std.StringHashMap(i128).init(self.arena);
    if (!__mod_vars.debug_hooks) try fastu64.collectModuleIntConsts(self, program, keep_consts, &mod_int_consts);
    self.module_int_consts = &mod_int_consts;

    var fast_funcs = std.StringHashMap(void).init(self.arena);
    var fast_u64_funcs = std.StringHashMap(void).init(self.arena);
    var fast_ba_funcs = std.StringHashMap(void).init(self.arena);
    // (Not for the debugger, and not for Zython Core where `ZyInt` is already
    // a raw untagged 64-bit word and `__zf_*` TLS overflow flags do not exist.)
    if (!__mod_vars.debug_hooks and !core) {
        try fastint.computeEligible(self, &fast_funcs);
        self.fast_funcs = &fast_funcs;
        try fastu64.computeEligible(self, &fast_u64_funcs);
        self.fast_u64_funcs = &fast_u64_funcs;
        try fastba.computeEligible(self, &fast_ba_funcs);
        self.fast_ba_funcs = &fast_ba_funcs;
    } else {
        self.fast_funcs = &fast_funcs;
        self.fast_u64_funcs = &fast_u64_funcs;
        self.fast_ba_funcs = &fast_ba_funcs;
    }

    // Emit class structs (fields) in declaration order.
    for (self.m.class_order.items) |cn| {
        try self.emitClassStruct(cn);
    }
    // Emit class variables as module-level vars (shared by all instances).
    for (self.m.class_order.items) |cn| {
        try classes.emitClassVars(self, cn);
    }
    // Emit class methods as free functions taking `self`.
    // Por índice y releyendo la longitud: **emitir añade métodos**. Al
    // generar el cuerpo de un método se resuelven tipos que en la pasada
    // del monomorfizador todavía no se sabían —el caso claro es un método
    // recursivo, donde el tipo de lo que devuelve la llamada de dentro es
    // un marcador mientras se recorre—, y eso registra la especialización
    // buena. Con `for (…items)` se recorría la rebanada de antes: la
    // especialización nueva se nombraba en la llamada y no se emitía
    // nunca, y el Zig generado no compilaba.
    var mi_i: usize = 0;
    // (One function per name: a specialization recorded twice under one
    // name is emitted once.)
    var emitted_methods = std.StringHashMap(void).init(self.arena);
    while (mi_i < self.m.methods.items.len) : (mi_i += 1) {
        const mname = self.m.methods.items[mi_i].mangled_name;
        if (emitted_methods.contains(mname)) continue;
        try emitted_methods.put(mname, {});
        try self.emitMethod(self.m.methods.items[mi_i]);
        try self.ws("\n");
    }

    // Emit each specialized function instance into a temporary buffer.
    // Instances may reference named closure structs (`__ZyClosureN`) as
    // return/parameter types; those structs' capture metadata is only
    // populated as a side effect of emitting the instance bodies (nested
    // `def`s). So we buffer instance output, then emit the closure struct
    // definitions (now fully populated), then flush instances after them.
    const saved_out = self.out;
    self.out = std.ArrayList(u8).empty;
    // Por índice, por lo mismo que el bucle de métodos de arriba: emitir
    // un cuerpo puede registrar una especialización que todavía no estaba.
    var in_i: usize = 0;
    while (in_i < self.m.instances.items.len) : (in_i += 1) {
        try self.emitInstance(self.m.instances.items[in_i]);
        try self.ws("\n");
    }
    const instances_buf = self.out;
    self.out = saved_out;

    // Emit named closure struct definitions (depends on capture metadata
    // recorded during the buffered instance emission above).
    try closures.emitClosureStructs(self);

    // Flush the buffered instances after the closure structs.
    try self.out.appendSlice(self.arena, instances_buf.items);
    if (!core) try emitCtorTable(self);

    // Emit top-level statements inside a generated main wrapper if there is no user main,
    // otherwise emit a real `pub fn main`.
    const has_main = self.m.funcs.contains("main");

    // Emit global variables (referenced via `global` in functions) at module level.
    var global_scope = Scope.init(self.arena);
    self.module_scope = &global_scope;
    for (program.data.program.body) |stmt| {
        if (stmt.kind == .assign and stmt.data.assign.target_node == null) {
            const a = stmt.data.assign;
            // (Declared once: `x = 1` ... `x = 2` reassigns it.)
            if (global_names.contains(a.target) and !global_scope.has(a.target)) {
                // The variable's own type (the monomorphizer's, on the
                // statement), not the first value's (`_re = None`, set to a
                // pattern by a function later).
                // (What every binding gives it, a function's `global x; x =
                // other` too: `moduleVarHint`.)
                const vty = self.m.moduleVarHint(a.target) orelse self.typeOf(stmt) orelse self.typeOf(a.value) orelse try self.store.mkUnknown();
                try global_scope.put(a.target, vty);
                const tn = try self.declTypeName(vty, a.type_annot);
                // Un contenedor o un objeto se construyen en el montón, y
                // el inicializador de una variable global de Zig corre en
                // tiempo de compilación, donde el pool no existe. La
                // sentencia de nivel de módulo que lo asigna se emite
                // igualmente al principio de `main` —el cuerpo del módulo
                // corre al importar, como en Python—, así que aquí basta
                // con reservar el hueco.
                // Lo mismo si el valor depende de otros nombres del módulo
                // (`SOLAR_MASS = 4 * PI * PI`): esos pueden no ser globales
                // de Zig, y en Python se evalúan en orden al importar, que
                // es justo lo que hace `main`.
                // `x: ThreadLocal[T] = v` (zython.lowlevel): each thread
                // starts with its own copy of `v`, which is known when
                // compiling (a literal, a null Ptr), as C's `_Thread_local`.
                if (a.type_annot != null and types.isThreadLocal(a.type_annot.?)) {
                    try self.w("threadlocal var {s}: {s} = ", .{ a.target, tn });
                    try self.emitExpr(a.value, &global_scope);
                    try self.ws(";\n");
                } else if (needsRuntimeInit(vty) or !literalExpr(a.value)) {
                    try self.w("var {s}: {s} = undefined;\n", .{ a.target, tn });
                } else {
                    try self.w("var {s}: {s} = ", .{ a.target, tn });
                    try self.emitExpr(a.value, &global_scope);
                    try self.ws(";\n");
                }
            }
        }
    }
    // The module names first assigned inside a block of module code, or
    // taken apart from a value (`WHITE, BLACK = 0, 1`): a slot here, the
    // value when that statement runs.
    {
        const Nested = struct {
            fn collect(a: std.mem.Allocator, body: []*Node, out: *std.ArrayList(*Node), top: bool) CodegenError!void {
                for (body) |stmt| switch (stmt.kind) {
                    .assign => if (!top and stmt.data.assign.target_node == null and stmt.data.assign.target.len > 0) {
                        out.append(a, stmt) catch return CodegenError.OutOfMemory;
                    },
                    .tuple_unpack => out.append(a, stmt) catch return CodegenError.OutOfMemory,
                    .if_stmt => {
                        try collect(a, stmt.data.if_stmt.then_body, out, false);
                        if (stmt.data.if_stmt.else_body) |eb| try collect(a, eb, out, false);
                    },
                    // (Its target too: a module's variable, as in Python,
                    // holding the last item after the loop.)
                    .for_stmt => {
                        out.append(a, stmt) catch return CodegenError.OutOfMemory;
                        try collect(a, stmt.data.for_stmt.body, out, false);
                        if (stmt.data.for_stmt.orelse_body) |ob| try collect(a, ob, out, false);
                    },
                    .while_stmt => {
                        try collect(a, stmt.data.while_stmt.body, out, false);
                        if (stmt.data.while_stmt.orelse_body) |ob| try collect(a, ob, out, false);
                    },
                    .with_stmt => {
                        out.append(a, stmt) catch return CodegenError.OutOfMemory;
                        try collect(a, stmt.data.with_stmt.body, out, false);
                    },
                    .match_stmt => {
                        for (stmt.data.match_stmt.cases) |cs| try collect(a, cs.body, out, false);
                    },
                    .try_stmt => {
                        const t = stmt.data.try_stmt;
                        try collect(a, t.body, out, false);
                        for (t.handlers) |h| try collect(a, h.body, out, false);
                        if (t.except_body) |eb| try collect(a, eb, out, false);
                        if (t.orelse_body) |ob| try collect(a, ob, out, false);
                        if (t.finally_body) |fb| try collect(a, fb, out, false);
                    },
                    else => {},
                };
            }
        };
        var nested = std.ArrayList(*Node).empty;
        try Nested.collect(self.arena, program.data.program.body, &nested, true);
        for (nested.items) |stmt| {
            if (stmt.kind == .tuple_unpack) {
                for (stmt.data.tuple_unpack.targets) |t| {
                    if (t.len == 0 or !global_names.contains(t) or global_scope.has(t)) continue;
                    const vty0 = self.m.declTypeOf(stmt, t) orelse self.m.moduleVarHint(t) orelse try self.store.mkDynamic();
                    const vty = if (vty0.kind == .unknown) try self.store.mkDynamic() else vty0;
                    try global_scope.put(t, vty);
                    try self.w("var {s}: {s} = undefined;\n", .{ t, try self.declTypeName(vty, null) });
                }
                continue;
            }
            if (stmt.kind == .with_stmt) {
                for (stmt.data.with_stmt.items) |it| if (it.var_name) |t| {
                    if (t.len == 0 or std.mem.startsWith(u8, t, "__") or !global_names.contains(t) or global_scope.has(t)) continue;
                    const vty0 = self.m.moduleVarHint(t) orelse self.m.declTypeOf(stmt, t) orelse try self.store.mkDynamic();
                    const vty = if (vty0.kind == .unknown) try self.store.mkDynamic() else vty0;
                    try global_scope.put(t, vty);
                    try self.w("var {s}: {s} = undefined;\n", .{ t, try self.declTypeName(vty, null) });
                };
                continue;
            }
            if (stmt.kind == .for_stmt) {
                const t = stmt.data.for_stmt.var_name;
                if (t.len == 0 or std.mem.startsWith(u8, t, "__") or !global_names.contains(t) or global_scope.has(t)) continue;
                const vty0 = self.m.moduleVarHint(t) orelse self.m.declTypeOf(stmt, t) orelse try self.store.mkDynamic();
                const vty = if (vty0.kind == .unknown) try self.store.mkDynamic() else vty0;
                try global_scope.put(t, vty);
                try self.w("var {s}: {s} = undefined;\n", .{ t, try self.declTypeName(vty, null) });
                continue;
            }
            const a = stmt.data.assign;
            if (!global_names.contains(a.target) or global_scope.has(a.target)) continue;
            const vty = self.m.moduleVarHint(a.target) orelse self.typeOf(stmt) orelse self.typeOf(a.value) orelse continue;
            if (vty.kind == .unknown) continue;
            try global_scope.put(a.target, vty);
            try self.w("var {s}: {s} = undefined;\n", .{ a.target, try self.declTypeName(vty, a.type_annot) });
        }
    }
    // The module names only a function binds (`global x` then `x = ...`):
    // a slot here too, of what they hold.
    {
        var mit = self.m.module_names.iterator();
        while (mit.next()) |e| {
            const nm = e.key_ptr.*;
            if (!global_names.contains(nm) or global_scope.has(nm)) continue;
            const vty0 = self.m.moduleVarHint(nm) orelse self.typeOf(e.value_ptr.*) orelse try self.store.mkDynamic();
            const vty = if (vty0.kind == .unknown) try self.store.mkDynamic() else vty0;
            try global_scope.put(nm, vty);
            try self.w("var {s}: {s} = {s};\n", .{ nm, try self.declTypeName(vty, null), if (vty.kind == .optional or vty.kind == .none) "null" else "undefined" });
        }
    }
    if (global_names.count() > 0) try self.ws("\n");

    // Una excepción que sale del código de nivel de módulo sin capturar
    // termina con la traza de Python, no con el `error: ZyRaise` de Zig.
    // Un compartimento de la fusión en paralelo: la entrada la llama el
    // `main` del ejecutable (cli: `fusionParallel`) en su propio hilo.
    // (A library has no `main`: its code runs on the first exported call.)
    // Zython Core: `_start` (rt_core.zig) runs the module code.
    if (core) {
        try self.ws("fn __zy_main_body(__zy_init: ?void) !void {\n    _ = __zy_init;\n");
    } else {
    try self.ws(if (__mod_vars.fused_parallel) "pub fn __zy_comp_run(__zy_init: std.process.Init.Minimal) void {\n" else if (__mod_vars.lib_mode) "fn __zy_no_main(__zy_init: std.process.Init.Minimal) void {\n" else "pub fn main(__zy_init: std.process.Init.Minimal) void {\n");
    if (!__mod_vars.fused_parallel) try self.ws("    __zy_crash_install();\n");
    try self.ws("    __zy_main_body(__zy_init) catch |__zy_e| {\n");
    try self.ws("        if (__zy_e == error.ZyRaise) __zy_unhandled();\n");
    try self.ws("        __zy_write_stderr(\"error: \");\n");
    try self.ws("        __zy_write_stderr(@errorName(__zy_e));\n");
    try self.ws("        __zy_write_stderr(\"\\n\");\n");
    try self.ws("        __zy_exit_uncaught();\n");
    try self.ws("    };\n");
    // The program ended: `atexit`'s functions.
    try self.ws("    __zy_run_atexit();\n");
    // (`ZY_MEMSTATS=1`: what is still alive and who reserved it, for any
    // program, with a `main` or not.)
    try self.ws("    __zy_mem_report();\n");
    // Un compartimento que acabó con una excepción: estado 1.
    try self.ws("    if (comptime __zy_fused and @hasDecl(@This(), \"__ZyFiber\")) if (@This().__ZyFiber.failed) std.process.exit(1);\n");
    try self.ws("}\n\n");
    try self.ws("fn __zy_main_body(__zy_init: ?std.process.Init.Minimal) !void {\n");
    }
    // (Module code: no function parameters.)
    self.cur_params = &.{};
    // As in a function: the module's code can be long.
    try self.ws("    @setEvalBranchQuota(1000000);\n");
    // The PSF notice stays in the binary (an optimized build would drop an
    // unused constant).
    if (!core and @import("../../modules/mod.zig").uses_cpython_lib) try self.ws("    std.mem.doNotOptimizeAway(__zy_psf_notice.ptr);\n");
    self.indent = 1;
    if (!core) {
    try self.writeIndent();
    try self.ws("__zy_proc_args = if (__zy_init) |__zi| __zi.args else null;\n");
    try self.writeIndent();
    try self.ws("__zy_take_argv0();\n");
    // La base de la pila para el recolector: todo marco del programa está
    // por debajo de éste. The module body's own locals lie below its frame
    // address, whatever the frame's size (a large program's frame is much
    // more than a page, and a local above the base was never scanned).
    try self.writeIndent();
    try self.ws("var __zy_stack_mark: usize = 0;\n");
    try self.writeIndent();
    try self.ws("__ZyGc.stack_base = @max(@intFromPtr(&__zy_stack_mark) + 4096, @frameAddress() + 256);\n");
    // El perfilado de memoria se enciende aquí, antes de nada, mirando
    // `ZY_MEMSTATS`. Apagado no cuesta: el asignador es el de siempre.
    try self.writeIndent();
    try self.ws("__zy_mem_init();\n");
    }
    try classes.emitClassVarsStartup(self);
    // Todo código Zython corre con el GIL en la mano, y el hilo principal
    // no es una excepción: si no lo tomara, el primer punto de cesión lo
    // soltaría sin tenerlo y se lo quitaría a quien sí.
    if (self.uses_threading or self.uses_mp_threads) {
        try self.writeIndent();
        try self.ws("__zy_gil_lock();\n");
    }
    // Module-level frame, the outermost entry of a traceback.
    const saved_top_line = self.cur_line_var;
    try self.emitFramePush("<module>", null);
    defer self.cur_line_var = saved_top_line;
    const saved_top_frame = self.cur_has_frame;
    self.cur_has_frame = true;
    defer self.cur_has_frame = saved_top_frame;

    if (uses_alloc) {
        try self.writeIndent();
        try self.ws("var gpa = std.heap.DebugAllocator(.{}){};\n");
        try self.writeIndent();
        try self.ws("defer _ = gpa.deinit();\n");
        try self.writeIndent();
        try self.ws("const gpa_alloc = gpa.allocator();\n");
        try self.writeIndent();
        try self.ws("_ = gpa_alloc;\n");
    }

    // Top-level non-function statements. When a user `main` exists, the
    // wrapper auto-calls `mainImpl()` below, so a redundant top-level
    // `main()` call statement (the Python idiom `main()` at module scope)
    // is dropped to avoid running main twice.
    var main_call_line: usize = 0;
    var top_stmts = std.ArrayList(*Node).empty;
    // Las constantes literales que nadie usa no se emiten (un módulo de
    // `zy bindgen` trae miles): unused_consts.zig.
    const used_names = unused_consts.collect(self.arena, program);
    var in_module = false;
    for (program.data.program.body) |stmt| {
        if (stmt.kind == .function_def) continue;
        // (A module's code goes in its own function, `emitModuleInits`.)
        if (blockMarker(stmt, "\x00module:") != null) {
            in_module = true;
            continue;
        }
        if (blockMarker(stmt, "\x00endmodule:") != null) {
            in_module = false;
            continue;
        }
        if (in_module) continue;
        if (!keep_consts and unused_consts.droppable(stmt, &used_names)) continue;
        if (has_main and stmt.kind == .expr_stmt) {
            const e = stmt.data.expr_stmt.expr;
            if (e.kind == .call and e.data.call.callee.kind == .identifier and
                std.mem.eql(u8, e.data.call.callee.data.identifier.name, "main"))
            {
                // `main()` en el nivel del módulo: se llama ahí mismo (lo
                // que sigue en el módulo va después, como en Python).
                main_call_line = stmt.line;
                if (self.main_call_stmt == null) {
                    self.main_call_stmt = stmt;
                    try top_stmts.append(self.arena, stmt);
                }
                continue;
            }
        }
        try top_stmts.append(self.arena, stmt);
    }
    // Pass global_scope so global vars are known (already declared at module level).
    self.cur_exc_live = self.top_exc_live;
    // (The module's code is no function's: what the last function emitted
    // left in `cur_body`/`cur_params` is not its.)
    self.cur_body = top_stmts.items;
    self.cur_params = &.{};
    self.in_module_code = true;
    try self.emitBlockWithGlobals(top_stmts.items, &global_scope, &global_names);
    self.in_module_code = false;
    self.cur_exc_live = false;
    // Los generadores del módulo que quedan sin terminar: CPython los cierra
    // al salir, y sus `finally` corren entonces (los últimos primero).
    {
        var seen = std.StringHashMap(void).init(self.arena);
        var k = top_stmts.items.len;
        while (k > 0) {
            k -= 1;
            const st = top_stmts.items[k];
            if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
            const nm = st.data.assign.target;
            if (seen.contains(nm)) continue;
            try seen.put(nm, {});
            const gt = self.typeOf(st.data.assign.value) orelse continue;
            if (gt.kind != .generator) continue;
            try self.writeIndent();
            const gv = try self.sanitizeIdent(self.name_alias.get(nm) orelse nm);
            try self.w("if (comptime @hasDecl(@TypeOf({s}), \"close\")) @constCast(&{s}).close();\n", .{ gv, gv });
        }
    }

    // `if __name__ == "__main__": main()` ya llama a main dentro del cuerpo
    // emitido; el auto-llamado de abajo lo ejecutaría una segunda vez.
    const guarded_main_call = has_main and callsMain(top_stmts.items);
    // (A library's `main` is one more function: nothing runs it; so is one
    // that takes parameters, `def main(argv=None)`, run where the program
    // calls it.)
    const main_bare = if (self.m.funcs.get("main")) |mn| mn.data.function_def.params.len == 0 else false;
    // (A Python file's `main` runs only where the program calls it, as in
    // Python.)
    const py_file = std.mem.endsWith(u8, self.src_file, ".py");
    if (has_main and main_bare and !py_file and !guarded_main_call and self.main_call_stmt == null and !__mod_vars.lib_mode) {
        try self.emitMainInvoke(main_call_line);
    }

    self.indent = 0;
    try self.ws("}\n");

    try emitModuleInits(self, block_order.items, &global_scope, &global_names, &used_names, keep_consts);
    // (And those the module's code made: a `def` in a loop of it.)
    try closures.emitClosureStructs(self);

    if (__mod_vars.lib_mode) try emitLibExports(self, program);
    if (core) try emitIrqStubs(self, program);
    try emitBootHeaders(self, program);
    if (__mod_vars.pyext_name) |pn| try emitPyExt(self, program, pn);

    // Polymorphic tagged unions and their virtual dispatchers. Recorded
    // while emitting instance/method/main bodies above; emitted at module
    // scope (Zig resolves top-level declarations order-independently).
    try self.emitPolyUnions();
    // Los trampolines de los callbacks de C (registrados al emitir).
    try call.emitCallbackTrampolines(self);
    // CUDA: el módulo PTX de los núcleos de arrays (el CLI lo genera junto
    // a main.zig desde `arrays.cuda_kernels`; ver rt_cuda.zig).
    // Y el texto de los mismos núcleos en C++ de HIP (ROCm: lo compila
    // hiprtc en ejecución; ver rt_hip.zig).
    if (arrgen.cuda_kernels.items.len > 0 or @import("../gpu_kernel.zig").kernels.items.len > 0) {
        const base: []const u8 = if (__mod_vars.fused_parallel) try std.fmt.allocPrint(self.arena, "kernels_c{d}", .{__mod_vars.comp_index}) else "kernels";
        try self.w("const __zy_cuda_ptx: []const u8 = @embedFile(\"{s}.ptx\");\n", .{base});
        try self.w("const __zy_hip_src: []const u8 = @embedFile(\"{s}.hip\");\n", .{base});
        try self.w("const __zy_msl_src: []const u8 = @embedFile(\"{s}.metal\");\n", .{base});
    } else {
        try self.ws("const __zy_cuda_ptx: []const u8 = \"\";\n");
        try self.ws("const __zy_hip_src: []const u8 = \"\";\n");
        try self.ws("const __zy_msl_src: []const u8 = \"\";\n");
    }
    try self.out.appendSlice(self.arena, self.dflt_decls.items);
    // Closed-set tagged unions for mixed closures (`__ZyClosU<id>`), emitted
    // after both nested-def closure structs and lambda `dflt_decls`.
    try closures.emitClosureUnions(self);
    // La tabla de funciones de `eval`/`exec`, con las especializaciones ya
    // emitidas (y `top_body`, para ver qué nombres usan sus textos), al
    // final: lleva los métodos de los nombres que el código ya escrito
    // busca (`spoken`).
    if (needsEvalTables(self, program)) {
        self.dyn_meth_all = self.m.dyn_call_by_name;
        const saved_top = self.top_body;
        self.top_body = program.data.program.body;
        defer self.top_body = saved_top;
        try self.emitEvalTable();
    } else if (!core) {
        try self.ws("const __zy_eval_fns = [_]__ZeFn{};\nconst __zy_eval_meths = [_]__ZeFn{};\n");
    }
    if (!core) {
        const has_copy = std.mem.indexOf(u8, self.out.items[self.runtime_end..], "__zy_copy_") != null;
        try self.w("pub const __zy_has_rt_classes: bool = {};\n", .{makesClassesAtRunTime(self)});
        try self.w("pub const __zy_has_copy: bool = {};\n", .{has_copy});
        try emitDynMethLive(self);
    }
    // Bucles paralelos automáticos (spmd.zig / par_obj.zig): solo si alguna función generó código SPMD/par.
    if (!core and (std.mem.indexOf(u8, self.out.items, "__zy_spmd_") != null or
        std.mem.indexOf(u8, self.out.items, "__zy_par_") != null or
        std.mem.indexOf(u8, self.out.items, "__zy_sv_") != null))
    {
        try self.ws(runtime_spmd);
    }

    @import("../ownership_verify.zig").report();
    return self.out.items;
}

fn emitDynMethLive(self: *Codegen) CodegenError!void {
    const all_live = self.m.dyn_call_by_name or
        (if (self.m.by_name_last) |b| (b.eval_used or b.unknown_nodes.items.len > 0 or b.prefixes.items.len > 0) else false);
    if (all_live) {
        try self.ws("fn __zy_dyn_meth_live(comptime _: []const u8) bool { return true; }\n");
        return;
    }
    var live = try spokenNames(self);
    var bit = self.m.bound_names.keyIterator();
    while (bit.next()) |k| try live.put(self.arena, k.*, {});
    if (self.m.name_words) |nw| {
        var wit = nw.keyIterator();
        while (wit.next()) |k| try live.put(self.arena, k.*, {});
    }
    for (unary_dunders) |u| try live.put(self.arena, u, {});
    const proto = [_][]const u8{
        "__iter__", "__next__", "__len__", "__contains__", "__getitem__", "__setitem__", "__delitem__",
        "__repr__", "__str__", "__hash__", "__round__", "__int__", "__trunc__", "__index__",
        "__float__", "__bool__", "__neg__", "__pos__", "__invert__", "__abs__", "__floor__", "__ceil__",
        "keys", "update",
    };
    for (proto) |p| try live.put(self.arena, p, {});
    try self.ws("fn __zy_dyn_meth_live(comptime m: []const u8) bool {\n    @setEvalBranchQuota(100000);\n    inline for ([_][]const u8{");
    var it = live.keyIterator();
    var first = true;
    while (it.next()) |k| {
        const s = k.*;
        if (s.len == 0) continue;
        var ok = true;
        for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) {
            ok = false;
            break;
        };
        if (!ok) continue;
        if (!first) try self.ws(", ");
        first = false;
        try self.w("\"{s}\"", .{s});
    }
    try self.ws("}) |n| if (comptime (m.len == n.len and std.mem.eql(u8, m, n))) return true;\n    return false;\n}\n");
}

/// The names the emitted program code looks up dynamically by string literal
/// (`"close"` in `__zy_dyn_callmethod(o, "close", ...)`, `__zy_getattr_try(o, "m")`,
/// `__zy_bound_of(o, "m")`, `__zy_method_value_of(..., "C.m", ...)`): scans ONLY
/// program-generated Zig after `self.runtime_end` at actual dynamic-lookup call
/// sites, never stack-frame names (`__zy_push_f`) or vtable method lists, so
/// dead/internal stdlib methods are not pinned live in `__zy_eval_meths`.
fn spokenNames(self: *Codegen) CodegenError!std.StringHashMapUnmanaged(void) {
    var out: std.StringHashMapUnmanaged(void) = .empty;
    // Protocol hooks that runtime helpers look up dynamically by name.
    const rt_hooks = [_][]const u8{
        "__fspath__", "__deepcopy__", "__copy__", "__enter__", "__exit__",
        "__get__", "__set__", "__delete__", "__set_name__",
        "__ceil__", "__floor__", "__trunc__",
        "__reduce__", "__reduce_ex__", "__getstate__", "__setstate__",
        "__getnewargs__", "__getnewargs_ex__",
    };
    for (rt_hooks) |h| try out.put(self.arena, h, {});
    if (self.m.stream_redirect) {
        for ([_][]const u8{ "write", "flush", "isatty", "encoding" }) |h| try out.put(self.arena, h, {});
    }
    const t = self.out.items[self.runtime_end..];
    const needles = [_][]const u8{
        "__zy_dyn_callmethod",
        "__zy_getattr",
        "__zy_bound_of",
        "__zy_meth_call",
    };
    for (needles) |needle| {
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, t, pos, needle)) |at| {
            pos = at + needle.len;
            const lp = std.mem.indexOfScalarPos(u8, t, pos, '(') orelse break;
            // Scan the argument list of this call (stopping at its matching ')').
            var i = lp + 1;
            var depth: usize = 1;
            while (i < t.len and depth > 0) : (i += 1) {
                const ch = t[i];
                if (ch == '(') {
                    depth += 1;
                } else if (ch == ')') {
                    depth -= 1;
                } else if (ch == '"') {
                    const q0 = i + 1;
                    var j = q0;
                    while (j < t.len and t[j] != '"') {
                        if (t[j] == '\\' and j + 1 < t.len) j += 2 else j += 1;
                    }
                    if (j < t.len and j > q0) {
                        const lit = t[q0..j];
                        // Extract identifier or trailing `.method` from `"Cls.method"`.
                        const seg = if (std.mem.lastIndexOfScalar(u8, lit, '.')) |dot| lit[dot + 1 ..] else lit;
                        if (seg.len > 0 and !std.ascii.isDigit(seg[0])) {
                            var ident_ok = true;
                            for (seg) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) {
                                ident_ok = false;
                                break;
                            };
                            if (ident_ok) try out.put(self.arena, seg, {});
                        }
                    }
                    i = j;
                }
            }
            pos = i;
        }
    }
    return out;
}

/// The text of a module marker statement (modules/mod.zig `marker`)
/// starting with `kind`, after it.
pub fn blockMarker(st: *const Node, kind: []const u8) ?[]const u8 {
    if (st.kind != .expr_stmt) return null;
    const e = st.data.expr_stmt.expr;
    if (e.kind != .string_literal or !std.mem.startsWith(u8, e.data.string_literal.value, kind)) return null;
    return e.data.string_literal.value[kind.len..];
}

fn collectModuleBlocks(self: *Codegen, program: *Node, order: *std.ArrayList(*ModuleBlock)) CodegenError!void {
    var cur: ?*ModuleBlock = null;
    for (program.data.program.body) |st| {
        if (blockMarker(st, "\x00module:")) |rest| {
            const colon = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
            const b = try self.arena.create(ModuleBlock);
            b.* = .{ .prefix = rest[0..colon], .parent = if (colon < rest.len) rest[colon + 1 ..] else "" };
            try self.module_blocks.put(self.arena, b.prefix, b);
            try order.append(self.arena, b);
            cur = b;
            continue;
        }
        if (blockMarker(st, "\x00endmodule:") != null) {
            cur = null;
            continue;
        }
        if (cur) |b| if (st.kind != .function_def) try b.stmts.append(self.arena, st);
    }
}

/// The names each block of module code (or the program's) binds, read by
/// another block.
fn crossBlockGlobals(self: *Codegen, program: *Node, blocks: []const *ModuleBlock, global_names: *std.StringHashMap(void)) CodegenError!void {
    const Ids = struct {
        fn collect(n: *Node, out: *std.StringHashMap(void)) void {
            if (n.kind == .identifier) out.put(n.data.identifier.name, {}) catch {};
            ast.forEachChild(n, out, struct {
                fn go(o: *std.StringHashMap(void), c: *Node) void {
                    collect(c, o);
                }
            }.go);
        }
        fn binds(body: []*Node, out: *std.StringHashMap(void)) void {
            for (body) |st| switch (st.kind) {
                .assign => {
                    if (st.data.assign.target_node == null and st.data.assign.target.len > 0) out.put(st.data.assign.target, {}) catch {};
                    for (st.data.assign.extra_targets) |t| if (t.kind == .identifier) out.put(t.data.identifier.name, {}) catch {};
                },
                .aug_assign => if (st.data.aug_assign.target_node == null) out.put(st.data.aug_assign.target, {}) catch {},
                .tuple_unpack => for (st.data.tuple_unpack.targets) |t| {
                    if (t.len > 0) out.put(t, {}) catch {};
                },
                // (A loop's or a `with`'s variable has no global slot.)
                .for_stmt => binds(st.data.for_stmt.body, out),
                .with_stmt => binds(st.data.with_stmt.body, out),
                .if_stmt => {
                    binds(st.data.if_stmt.then_body, out);
                    if (st.data.if_stmt.else_body) |eb| binds(eb, out);
                },
                .while_stmt => binds(st.data.while_stmt.body, out),
                .try_stmt => {
                    const t = st.data.try_stmt;
                    binds(t.body, out);
                    for (t.handlers) |h| binds(h.body, out);
                    if (t.except_body) |eb| binds(eb, out);
                    if (t.orelse_body) |ob| binds(ob, out);
                    if (t.finally_body) |fb| binds(fb, out);
                },
                else => {},
            };
        }
    };
    // The names each block reads (the program's code is the last).
    const reads = try self.arena.alloc(std.StringHashMap(void), blocks.len + 1);
    for (reads) |*r| r.* = std.StringHashMap(void).init(self.arena);
    for (blocks, 0..) |b, i| for (b.stmts.items) |st| Ids.collect(st, &reads[i]);
    var main_stmts = std.ArrayList(*Node).empty;
    {
        var in_module = false;
        for (program.data.program.body) |st| {
            if (st.kind == .function_def) continue;
            if (blockMarker(st, "\x00module:") != null) in_module = true else if (blockMarker(st, "\x00endmodule:") != null) in_module = false else if (!in_module) {
                Ids.collect(st, &reads[blocks.len]);
                try main_stmts.append(self.arena, st);
            }
        }
    }
    // (The program's code too: the object of a module, `m = keyword`.)
    for (0..blocks.len + 1) |i| {
        var bound = std.StringHashMap(void).init(self.arena);
        Ids.binds(if (i < blocks.len) blocks[i].stmts.items else main_stmts.items, &bound);
        var it = bound.keyIterator();
        while (it.next()) |k| {
            if (global_names.contains(k.*)) continue;
            for (reads, 0..) |r, j| if (j != i and r.contains(k.*)) {
                try global_names.put(k.*, {});
                break;
            };
        }
    }
}

/// Each imported module's code as the function its first import runs
/// (`"\x00import:<prefix>"`, codegen/stmt.zig): as in CPython the module
/// counts as imported while its code runs (an import cycle sees it half
/// made), and one whose code raises is not (the next import runs it again).
fn emitModuleInits(self: *Codegen, blocks: []const *ModuleBlock, global_scope: *Scope, global_names: *std.StringHashMap(void), used_names: anytype, keep_consts: bool) CodegenError!void {
    for (blocks) |b| {
        try self.w("var {s}__zy_inited: bool = false;\n", .{b.prefix});
        try self.w("fn {s}__zy_init() __zy_RErr!void {{\n", .{b.prefix});
        self.indent = 1;
        try self.writeIndent();
        try self.ws("@setEvalBranchQuota(1000000);\n");
        try self.writeIndent();
        try self.w("if ({s}__zy_inited) return;\n", .{b.prefix});
        if (b.parent.len > 0) {
            // Its package's code first (which may import this module).
            try self.writeIndent();
            try self.w("if (!{s}__zy_inited) try {s}__zy_init();\n", .{ b.parent, b.parent });
            try self.writeIndent();
            try self.w("if ({s}__zy_inited) return;\n", .{b.prefix});
        }
        try self.writeIndent();
        try self.w("{s}__zy_inited = true;\n", .{b.prefix});
        try self.writeIndent();
        try self.w("errdefer {s}__zy_inited = false;\n", .{b.prefix});
        var body = std.ArrayList(*Node).empty;
        for (b.stmts.items) |st| {
            if (!keep_consts and unused_consts.droppable(st, used_names)) continue;
            try body.append(self.arena, st);
        }
        const mod_file: ?[]const u8 = if (body.items.len > 0) ast.fileOf(body.items[0]) else null;
        const saved_src = self.src_file;
        if (mod_file) |mf| self.src_file = mf;
        defer self.src_file = saved_src;
        const saved_mod_line = self.cur_line_var;
        try self.emitFramePush("<module>", mod_file);
        defer self.cur_line_var = saved_mod_line;
        try self.writeIndent();
        try self.ws("defer __zy_pop();\n");
        const saved_can_raise = self.cur_can_raise;
        const saved_frame = self.cur_has_frame;
        const saved_live = self.cur_exc_live;
        const saved_try = self.cur_try_label;
        self.cur_can_raise = true;
        self.cur_has_frame = true;
        self.cur_exc_live = self.top_exc_live;
        self.cur_try_label = null;
        self.cur_params = &.{};
        defer {
            self.cur_can_raise = saved_can_raise;
            self.cur_has_frame = saved_frame;
            self.cur_exc_live = saved_live;
            self.cur_try_label = saved_try;
        }
        var scope = Scope.initChild(self.arena, global_scope);
        self.cur_body = body.items;
        self.cur_params = &.{};
        self.in_module_code = true;
        try self.emitBlockWithGlobals(body.items, &scope, global_names);
        self.in_module_code = false;
        self.indent = 0;
        try self.ws("}\n\n");
    }
    // `importlib.reload(m)`: reset the module's init guard and re-execute its
    // top-level block so module state refreshes in place.
    try self.ws("fn __zy_sys___zy_reload_module_try(name: []const u8) __zy_RErr!void {\n    _ = &name;\n");
    const mod_mod = @import("../../modules/mod.zig");
    for (blocks) |b| {
        if (mod_mod.mod_dotted.get(b.prefix)) |dn| {
            try self.w("    if (std.mem.eql(u8, name, \"{s}\")) {{\n        {s}__zy_inited = false;\n        try {s}__zy_init();\n        return;\n    }}\n", .{ dn, b.prefix, b.prefix });
        }
    }
    try self.ws("}\nfn __zy_sys___zy_reload_module(name: []const u8) void {\n    __zy_sys___zy_reload_module_try(name) catch __zy_unhandled();\n}\n\n");
}

pub fn programUsesAlloc(self: *Codegen, program: *Node) bool {
    _ = program;
    for (self.m.instances.items) |inst| {
        if (self.bodyHasList(inst.body)) return true;
    }
    return false;
}

pub fn bodyHasList(self: *Codegen, body: []*Node) bool {
    for (body) |n| {
        if (self.nodeHasList(n)) return true;
    }
    return false;
}

pub fn nodeHasList(self: *Codegen, n: *Node) bool {
    switch (n.kind) {
        .list => return true,
        .assign => return self.nodeHasList(n.data.assign.value),
        .return_stmt => {
            if (n.data.return_stmt.value) |v| return self.nodeHasList(v);
            return false;
        },
        .if_stmt => {
            if (self.bodyHasList(n.data.if_stmt.then_body)) return true;
            if (n.data.if_stmt.else_body) |eb| return self.bodyHasList(eb);
            return false;
        },
        .while_stmt => return self.bodyHasList(n.data.while_stmt.body),
        .for_stmt => return self.bodyHasList(n.data.for_stmt.body),
        .binary_op => return self.nodeHasList(n.data.binary_op.left) or self.nodeHasList(n.data.binary_op.right),
        else => return false,
    }
}

/// Emit `type(obj)` as the runtime type's name string.
/// ¿Es este nombre, en el closure que se está emitiendo, una captura por
/// puntero?
/// ¿Es este nombre una captura del closure que se está emitiendo?
/// ¿Está demostrado aquí que este nombre no es `None`?
/// ¿Usa el programa `threading` o `queue`? Se mira por los símbolos del
/// runtime que el enlazador dejó, porque las sentencias `import` ya no
/// están en el AST cuando esto corre.
/// La tabla `__zy_eval_fns` (rt_eval.zig): las funciones compiladas que
/// el código de `eval`/`exec` puede llamar, cada una con un envoltorio
/// que pasa los argumentos dinámicos a los tipos de su especialización.
/// Solo las que se nombran en algún texto del programa (el código de un
/// `eval` es un texto): así no se fuerza a compilar lo que nadie usa.
/// The constructors of the classes used as values, by the class's Python
/// name (`__zy_class_call`): each one's factory specialized for dynamic
/// arguments.
/// `obj.attr` by name of an object of the runtime (a hash, a file) held in
/// a dynamic value: the attributes its table declares (`ObjAttr`), read by
/// the same functions a typed read calls (runtime/04's vtable `getattr`).
/// The test that `P` is the runtime type `name` (or a pointer to it); a
/// typed pointer (`Ptr[T]`, one Zig type per `T`) is any `ZyPtr(T)`.
fn rtTypeIs(self: *Codegen, name: []const u8) CodegenError![]const u8 {
    if (std.mem.eql(u8, name, "__ZyPtr")) return "if (comptime @typeInfo(P) == .@\"struct\") if (comptime @hasDecl(P, \"__zy_is_ptr\"))";
    return std.fmt.allocPrint(self.arena, "if (comptime @hasDecl(R, \"{s}\") and @TypeOf(R.{s}) == type) if (comptime __zy_rt_is(P, R.{s}))", .{ name, name, name });
}

fn emitRuntimeAttrTable(self: *Codegen) CodegenError!void {
    try self.ws("pub fn __zy_rt_getattr(comptime P: type, o: *P, name: []const u8) ?ZyAny {\n    const R = @This();\n    _ = &o;\n    _ = &name;\n");
    for (stdlib.obj_types) |ot| {
        if (ot.attrs.len == 0) continue;
        try self.w("    if (comptime @hasDecl(R, \"{s}\")) if (comptime P == R.{s}) {{\n", .{ ot.name, ot.name });
        // (`R.` so a symbol of a part of the runtime the program leaves out,
        // the arrays, is only looked up when its type is there.)
        for (ot.attrs) |at| try self.w("        if (std.mem.eql(u8, name, \"{s}\")) return ZyAny.from(R.{s}(o.*));\n", .{ at.name, at.symbol });
        try self.ws("    };\n");
    }
    try self.ws("    return null;\n}\n\n");
    // `obj.m(args)` by name of an object of the runtime held in a dynamic
    // value (a lock in a field of any type): the methods of its table,
    // called with their defaults for what is left out, as a typed call.
    try self.ws("pub fn __zy_rt_has_methods(comptime P: type) bool {\n    const R = @This();\n");
    for (stdlib.obj_types) |ot| {
        if (ot.methods.len == 0 and ot.enter_symbol == null) continue;
        try self.w("    {s} return true;\n", .{try rtTypeIs(self, ot.name)});
    }
    try self.ws("    return false;\n}\n");
    // Their names (`lock.acquire` read as a value: a bound method).
    try self.ws("pub fn __zy_rt_method_names(comptime P: type) []const []const u8 {\n    const R = @This();\n");
    for (stdlib.obj_types) |ot| {
        if (ot.methods.len == 0 and ot.enter_symbol == null) continue;
        try self.w("    {s} return &.{{", .{try rtTypeIs(self, ot.name)});
        for (ot.methods, 0..) |m, i| try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else " ", m.name });
        if (ot.enter_symbol != null) try self.ws(", \"__enter__\", \"__exit__\"");
        try self.ws(" };\n");
    }
    try self.ws("    return &.{};\n}\n");
    try self.ws("pub fn __zy_rt_callmethod(comptime P: type, o: *P, name: []const u8, args: []const ZyAny) __zy_RErr!?ZyAny {\n    const R = @This();\n    _ = &o;\n    _ = &name;\n    _ = &args;\n");
    for (stdlib.obj_types) |ot| {
        if (ot.methods.len == 0 and ot.enter_symbol == null) continue;
        try self.w("    {s} {{\n", .{try rtTypeIs(self, ot.name)});
        for (ot.methods) |m| {
            if (m.vararg or m.coro) continue;
            const n_pos = m.args.len - @min(m.args.len, m.kw_only);
            var required: usize = 0;
            for (0..n_pos) |i| {
                const d = if (i < m.defaults.len) m.defaults[i] else "";
                if (d.len == 0) required = i + 1;
            }
            try self.w("        if (std.mem.eql(u8, name, \"{s}\")) {{\n", .{m.name});
            try self.w("            const f = comptime if (@hasDecl(R, \"{s}_try\")) R.{s}_try else R.{s};\n", .{ m.symbol, m.symbol, m.symbol });
            var k: usize = required;
            while (k <= n_pos) : (k += 1) {
                try self.w("            if (args.len == {d}) return try __zy_rt_ret(f(__zy_rt_recv(@TypeOf(f), o)", .{k});
                for (0..m.args.len) |i| {
                    if (i < k) {
                        try self.w(", __zy_native_arg(@TypeOf(f), {d}, args[{d}])", .{ i + 1, i });
                    } else {
                        const d = if (i < m.defaults.len) m.defaults[i] else "null";
                        try self.w(", {s}", .{if (d.len == 0) "null" else d});
                    }
                }
                try self.ws("));\n");
            }
            try self.ws("        }\n");
        }
        // A context manager: `with` on it through a dynamic value.
        if (ot.enter_symbol) |es| try self.w("        if (std.mem.eql(u8, name, \"__enter__\")) {{ _ = try __zy_rt_ret(R.{s}(__zy_rt_recv(@TypeOf(R.{s}), o))); return ZyAny.from(o.*); }}\n", .{ es, es });
        if (ot.exit_symbol) |xs| try self.w("        if (std.mem.eql(u8, name, \"__exit__\")) {{ _ = try __zy_rt_ret(R.{s}(__zy_rt_recv(@TypeOf(R.{s}), o))); return ZyAny.from(false); }}\n", .{ xs, xs });
        try self.ws("    };\n");
    }
    try self.ws("    return null;\n}\n\n");
}

fn emitCtorTable(self: *Codegen) CodegenError!void {
    try emitRuntimeAttrTable(self);
    // The module of each class of a module (`__module__`), by its name.
    try self.ws("const __zy_class_modules = [_][2][]const u8{\n");
    for (self.m.class_order.items) |cn| {
        const c = self.m.classes.get(cn) orelse continue;
        if (std.mem.eql(u8, c.data.class_def.py_module, "__main__")) continue;
        try self.w("    .{{ \"{s}\", \"{s}\" }},\n", .{ Codegen.displayName(cn), c.data.class_def.py_module });
    }
    try self.ws("};\n");
    // Each class of the program and the classes it is built on, by name, in
    // the order the program defines them (`C.__subclasses__()` of a class
    // known only when it runs, `__zy_class_subclasses`).
    try self.ws("const __zy_class_bases = [_][2][]const u8{\n");
    for (self.m.class_order.items) |cn| {
        const c = self.m.classes.get(cn) orelse continue;
        for (c.data.class_def.bases) |b| try self.w("    .{{ \"{s}\", \"{s}\" }},\n", .{ Codegen.displayName(cn), Codegen.displayName(b) });
    }
    try self.ws("};\n");
    // The module of each file (`__zy_cur_module`: a frame names its file).
    try self.ws("const __zy_file_modules = [_][2][]const u8{\n");
    for (ast.files.items, 0..) |f, i| {
        if (i == 0 or i >= ast.modules.items.len or f.len == 0) continue;
        try self.ws("    .{ ");
        try self.emitStringLiteral(f);
        try self.ws(", ");
        try self.emitStringLiteral(ast.modules.items[i]);
        try self.ws(" },\n");
    }
    try self.ws("};\n");
    try self.ws("const __zy_main_module: []const u8 = ");
    try self.emitStringLiteral(if (ast.modules.items.len > 0) ast.modules.items[0] else "__main__");
    try self.ws(";\n");
    try self.ws("const __zy_ctor_table = [_]__ZeCtor{\n");
    for (self.m.instances.items) |inst| {
        if (!std.mem.startsWith(u8, inst.base_name, "__zy_ctor_")) continue;
        if (inst.params.len != 2 or inst.params[0].ty.kind != .dynamic or inst.params[1].ty.kind != .dynamic) continue;
        const cls = inst.base_name["__zy_ctor_".len..];
        // A type of `collections` (mono `collections.factoryDefs`): by its
        // name, the one its class object has.
        if (@import("../../mono/collections.zig").which(cls)) |coll_name| {
            // (No keywords: an empty dict, which the constructor reads.)
            try self.w("    .{{ .name = \"{s}\", .vt = null, .call = struct {{ fn c(a: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {{ return ZyAny.from(try __zy_eu({s}(a, if (kw == .none) ZyAny.from(ZyDict(ZyAny, ZyAny).init()) else kw))); }} }}.c }},\n", .{ coll_name, inst.mangled_name });
            continue;
        }
        if (!self.m.classes.contains(cls)) continue;
        const ct = try self.store.mkInstance(cls);
        const tn = try types.zigTypeName(self.arena, ct);
        const heap = tn.len > 0 and tn[0] == '*';
        const sn = if (heap) tn[1..] else tn;
        try self.w("    .{{ .name = {s}.__zy_pyname, .vt = __zy_obj_vt({s}), .call = struct {{ fn c(a: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {{ return ZyAny.from(try __zy_eu({s}(a, kw))); }} }}.c", .{ sn, sn, inst.mangled_name });
        // `object.__new__(cls)`: the object, as `__zy_rawnew` builds it.
        if (heap) try self.w(", .raw = struct {{ fn r() ZyAny {{ return ZyAny.from({s}); }} }}.r", .{try @import("../call/builtin_calls.zig").rawNewExpr(self, cls)});
        try self.ws(" },\n");
    }
    try self.ws("};\n\n");
    // Dynamic attribute lookup for real module objects in `sys.modules[name]`
    // (`__ZyModuleRT.__zy_getprop_try`): checks compiled `ZyFn`s and classes
    // first (preserving identity `is` for `pickle.whichmodule`), then delegates
    // to any linked `modobj` for module variables and native members.
    try self.ws("fn __zy_modrt_attr(mod: []const u8, name: []const u8) __zy_RErr!?ZyAny {\n    _ = &mod;\n    _ = &name;\n");
    if (self.m.fn_values.items.len > 0) {
        for (self.m.fn_values.items) |fname| {
            const fm = fnModule(self, fname);
            const fp = fnPyName(self, fname);
            if (std.mem.eql(u8, fp, "<lambda>")) continue;
            try self.w("    if (std.mem.eql(u8, mod, \"{s}\") and std.mem.eql(u8, name, \"{s}\")) return ZyAny.from(ZyFn.@\"{s}\");\n", .{ fm, fp, fname });
        }
    }
    for (self.m.class_order.items) |cn| {
        const cnode = self.m.classes.get(cn) orelse continue;
        const dn = Codegen.displayName(cn);
        const pm = cnode.data.class_def.py_module;
        if (std.mem.endsWith(u8, cn, "_ZyModule")) continue;
        try self.w("    if (std.mem.eql(u8, mod, \"{s}\") and std.mem.eql(u8, name, \"{s}\")) return .{{ .obj = __ZyObj.of(__zy_class_obj({s})) }};\n", .{ pm, dn, cn });
    }
    const mod_mod = @import("../../modules/mod.zig");
    for (mod_mod.mod_values.keys()) |pfx| {
        const dn = mod_mod.mod_dotted.get(pfx) orelse (if (stdlib.moduleOfPrefix(pfx)) |nm| nm.name else continue);
        const obj_name = try std.fmt.allocPrint(self.arena, "{s}zy_modobj", .{pfx});
        if (self.zig_globals != null and self.zig_globals.?.contains(obj_name)) {
            try self.w("    if (std.mem.eql(u8, mod, \"{s}\")) return __zy_getattr_opt(ZyAny.from({s}), name);\n", .{ dn, obj_name });
        }
    }
    // `sys` common runtime attributes.
    try self.ws("    if (std.mem.eql(u8, mod, \"sys\")) {\n");
    try self.ws("        if (std.mem.eql(u8, name, \"platform\")) return ZyAny.from(__zy_sys_platform);\n");
    try self.ws("        if (std.mem.eql(u8, name, \"version\")) return ZyAny.from(__zy_sys_version);\n");
    try self.ws("        if (std.mem.eql(u8, name, \"byteorder\")) return ZyAny.from(__zy_sys_byteorder);\n");
    try self.ws("        if (std.mem.eql(u8, name, \"modules\")) return ZyAny.from(__zy_sys_modules());\n");
    try self.ws("    }\n");
    try self.ws("    return null;\n}\n\n");
}

/// A specialized `__neg__` / `__invert__`: `-x` on a dynamic value finds
/// it by name (`ZyAny.neg`), in the methods' table.
/// Whether the program calls something by name or through a dynamic value,
/// so it needs the tables of functions and methods by name
/// (`__zy_eval_fns`, `__zy_eval_meths`; rt_dynmeth.zig). A function used as a
/// value may end in a dynamic value (a variable that holds other things
/// too): its `ZyFn` calls it through the table.
/// Whether any reached code in the program calls `eval`/`exec`/`__zy_compile`
/// or `getattr` (using the monomorphizer's reached `by_name_last`, never
/// scanning dead/unspecialized stdlib functions).
fn reachedUsesByName(self: *Codegen, program: *Node) bool {
    if (self.m.by_name_last) |b| {
        if (b.eval_used or b.rt or b.names.count() > 0 or
            b.unknown_nodes.items.len > 0 or b.inspect_nodes.items.len > 0 or
            b.prefixes.items.len > 0) return true;
    }
    // Also check reached code for `__zy_compile` (not tracked in `byName`).
    const Ctx = struct {
        hit: *bool,
        fn visit(c: @This(), x: *Node) void {
            if (c.hit.*) return;
            if (x.kind == .call and x.data.call.callee.kind == .identifier) {
                const nm = x.data.call.callee.data.identifier.name;
                if (std.mem.eql(u8, nm, "eval") or std.mem.eql(u8, nm, "exec") or std.mem.eql(u8, nm, "__zy_compile")) {
                    c.hit.* = true;
                    return;
                }
            }
            if (x.kind == .function_def or x.kind == .class_def) return;
            ast.forEachChild(x, c, visit);
        }
    };
    var hit = false;
    for (program.data.program.body) |s| Ctx.visit(.{ .hit = &hit }, s);
    for (self.m.instances.items) |inst| for (inst.body) |s| Ctx.visit(.{ .hit = &hit }, s);
    for (self.m.methods.items) |mi| for (mi.body) |s| Ctx.visit(.{ .hit = &hit }, s);
    for (self.m.closure_specs.values()) |cs| for (cs.body) |s| Ctx.visit(.{ .hit = &hit }, s);
    return hit;
}

fn needsEvalTables(self: *Codegen, program: *Node) bool {
    return reachedUsesByName(self, program) or makesClassesAtRunTime(self) or self.m.bound_names.count() > 0 or self.m.fn_boxed or
        self.m.fn_dyn_only or self.m.fn_values.items.len > 0 or self.m.stream_redirect or hasUnaryDunder(self);
}

/// Whether the code that runs makes classes (`type(name, bases, ns)`): as
/// the monomorphizer's calls by name found it (`str_sets.byName`), so a
/// function of an imported module that nothing calls is not one.
fn makesClassesAtRunTime(self: *Codegen) bool {
    if (if (self.m.by_name_last) |b| b.rt else false) return true;
    if (self.runtime_end == 0 or self.runtime_end > self.out.items.len) return false;
    return std.mem.indexOf(u8, self.out.items[self.runtime_end..], "__zy_type_new(") != null;
}

/// The methods an object held as a dynamic value is run by when an
/// operator applies to it (`-x`, `+x`, `~x`, `abs(x)`, `round(x[, n])`,
/// `format(x, spec)`: `ZyAny.neg` / `pos` / `invert` / `abs`, `__zy_round`,
/// `__zy_format` look them up by name), when it is called (`obj(...)`:
/// `__zy_call_p`), when an attribute is stored in it (`__zy_setattr_try`),
/// or read from it and it has none of that name (`__zy_getattr_full_try`).
const unary_dunders = [_][]const u8{ "__neg__", "__pos__", "__invert__", "__call__", "__abs__", "__round__", "__format__", "__setattr__", "__index__", "__getattr__", "__dir__", "__iter__", "__next__" };

fn hasUnaryDunder(self: *Codegen) bool {
    for (self.m.methods.items) |mi| {
        for (unary_dunders) |un| if (std.mem.eql(u8, mi.method_name, un)) return true;
    }
    return false;
}

pub fn emitEvalTable(self: *Codegen) CodegenError!void {
    // (The words of the texts a call by name can mention, as the
    // monomorphizer found them: `Monomorphizer.name_words`.)
    const words = self.m.name_words orelse std.StringHashMap(void).init(self.arena);
    // The entries with a signature (`__zy_bind_rt`): each a struct of its
    // own, written after the tables.
    var sig_decls = std.ArrayList(u8).empty;
    try self.ws("const __zy_eval_fns = [_]__ZeFn{\n");
    for (self.m.instances.items) |inst| {
        const py = ast.displayName(inst.base_name);
        if (std.mem.eql(u8, py, "main")) continue;
        var named = words.contains(py);
        var all_dyn = inst.params.len > 0;
        for (inst.params) |p| if (p.ty.kind != .dynamic) {
            all_dyn = false;
        };
        _ = &all_dyn;
        for (self.m.fn_values.items) |fv| if (std.mem.eql(u8, fv, inst.base_name) and self.m.isFnBoxed(fv)) {
            named = true;
        };
        if (!named) continue;
        if (!evalRetOk(inst.ret)) continue;
        // Trailing parameters with a literal default may be left out.
        const fparams = if (self.m.funcs.get(inst.base_name)) |fnode| fnode.data.function_def.params else &[_]ast.Param{};
        if (!evalParamsOk(inst.params, fparams)) continue;
        // Its real signature, for a call that brings keywords.
        if (fparams.len == inst.params.len) {
            try emitSigEntry(self, &sig_decls, py, py, "", inst.base_name, inst.mangled_name, inst.params, fparams, false, "");
            continue;
        }
        var min_arity: usize = inst.params.len;
        while (min_arity > 0 and fparams.len == inst.params.len and
            (if (fparams[min_arity - 1].default) |d| literalAny(self, d) != null else false))
            min_arity -= 1;
        try self.w("    .{{ .name = \"{s}\", .arity = {d}, .min_arity = {d}, .call = struct {{ fn c(a: []const ZyAny) __zy_RErr!?ZyAny {{ ", .{ py, inst.params.len, min_arity });
        if (inst.params.len == 0) try self.ws("_ = a; ");
        for (inst.params, 0..) |p, i| {
            if (i >= min_arity) {
                const dv = literalAny(self, fparams[i].default.?).?;
                try self.w("const a{d} = __ze_arg({s}, if (a.len > {d}) a[{d}] else {s}) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i, i, dv });
                continue;
            }
            try self.w("const a{d} = __ze_arg({s}, a[{d}]) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i });
        }
        try self.w("return __ze_ret({s}(", .{inst.mangled_name});
        for (inst.params, 0..) |_, i| try self.w("{s}a{d}", .{ if (i > 0) ", " else "", i });
        try self.ws(")); } }.c },\n");
    }
    // A class's functions of no receiver (a @staticmethod, a def with no
    // parameters) taken as values (`C.sm`, `__ZyMethodValue`): by their
    // qualified name, `C.sm`.
    for (self.m.methods.items) |mi| {
        if (!mi.is_static or mi.is_property or mi.is_setter or mi.is_deleter) continue;
        const reached = if (self.m.getattr_reach) |r| r.contains(mi.class_name) or r.contains(mi.def_class) else true;
        if (!((self.dyn_meth_all and reached) or self.m.bound_names.contains(mi.method_name)) or !evalRetOk(mi.ret)) continue;
        const mnode = self.m.classMethod(mi.class_name, mi.method_name) orelse continue;
        const fparams = mnode.data.function_def.params;
        if (fparams.len != mi.params.len or !evalParamsOk(mi.params, fparams)) continue;
        const qual = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(mi.def_class), mi.method_name });
        try emitSigEntry(self, &sig_decls, qual, qual, "", qual, mi.mangled_name, mi.params, fparams, false, "");
    }
    try self.ws("};\n\n");
    // Los métodos (el objeto es el primer argumento).
    var spoken = try spokenNames(self);
    // When a method has an all-dynamic signature specialization (accepting any
    // runtime argument types for every non-receiver parameter), skip redundant
    // typed specializations for the same (class, owner, method, receiver-kind)
    // in `__zy_eval_meths` so we don't emit duplicate `__ze_e*` wrappers.
    const isAllDynSig = struct {
        fn f(mi: mono.MethodInstance, fparams: []const ast.Param) bool {
            if (mi.is_class or fparams.len != mi.params.len or !evalParamsOk(mi.params, fparams) or !evalRetOk(mi.ret)) return false;
            if (mi.params.len == 0) return false;
            for (mi.params[1..], 1..) |p, i| {
                if (fparams[i].is_vararg) {
                    if (!(p.ty.kind == .dynamic or (p.ty.kind == .list and p.ty.elem != null and p.ty.elem.?.kind == .dynamic))) return false;
                } else if (fparams[i].is_kwarg) {
                    if (!(p.ty.kind == .dynamic or (p.ty.kind == .dict and p.ty.elem != null and p.ty.elem.?.kind == .dynamic))) return false;
                } else if (p.ty.kind != .dynamic) return false;
            }
            return true;
        }
    }.f;
    var all_dyn_meths = std.StringHashMap(void).init(self.arena);
    var emitted_all_dyn = std.StringHashMap(void).init(self.arena);
    for (self.m.methods.items) |mi| {
        if (mi.is_static or mi.is_property or mi.is_setter or mi.is_deleter or mi.is_class) continue;
        const mnode = self.m.classMethod(mi.class_name, mi.method_name);
        const fparams = if (mnode) |mn| mn.data.function_def.params else &[_]ast.Param{};
        if (!isAllDynSig(mi, fparams)) continue;
        const self_dyn = mi.params[0].ty.kind == .dynamic;
        const dkey = try std.fmt.allocPrint(self.arena, "{s}\x00{s}\x00{s}\x00{d}", .{ mi.class_name, mi.def_class, mi.method_name, @intFromBool(self_dyn) });
        try all_dyn_meths.put(dkey, {});
    }
    try self.ws("const __zy_eval_meths = [_]__ZeFn{\n");
    for (self.m.methods.items) |mi| {
        if (mi.is_static or mi.is_property or mi.is_setter or mi.is_deleter) continue;
        // Con `getattr` el nombre se calcula al ejecutar: todos los métodos.
        // (A name not known reaches the methods of the classes it can be
        // called on, `getattr_reach`, as the monomorphizer made them.)
        const reached = if (self.m.getattr_reach) |r| r.contains(mi.class_name) or r.contains(mi.def_class) else true;
        var named = (self.dyn_meth_all and reached) or self.m.bound_names.contains(mi.method_name) or spoken.contains(mi.method_name) or
            self.m.prefixNamed(mi.method_name);
        // (`unary_dunders`.)
        for (unary_dunders) |un| if (std.mem.eql(u8, mi.method_name, un)) {
            named = true;
        };
        if (words.contains(mi.method_name)) named = true;
        // A version for a receiver of any type (mono `dynReceiverMethods`):
        // an object of a class made at run time reaches it by name.
        if (mi.params.len > 0 and mi.params[0].ty.kind == .dynamic) named = true;
        // The class whose body it runs, and whether it is the method its
        // receiver's class has under that name (not a base's it overrides,
        // a `super()` version): a call by name on the object takes only
        // those; the class's function (`C.m`, `__ZyMethodValue`), those of
        // its class.
        const virtual = if (methodOwner(self, mi.class_name, mi.method_name)) |o| std.mem.eql(u8, o, mi.def_class) else true;
        const ownership = try std.fmt.allocPrint(self.arena, ", .owner = \"{s}\", .virtual = {}, .okey = \"{s}\"", .{ ast.displayName(mi.def_class), virtual, mi.def_class });
        // A method no call by name can run, that a name computed when the
        // program runs may still find (`getattr(o, k)` only looked into,
        // `hasattr`): there, with no way to call it.
        if (!named and self.m.dyn_getattr) {
            try self.w("    .{{ .name = \"{s}\", .arity = std.math.maxInt(usize), .call = __ze_never{s} }},\n", .{ mi.method_name, ownership });
            continue;
        }
        if (!named or !evalRetOk(mi.ret)) continue;
        if (!mi.is_class and mi.params.len > 0) {
            const self_dyn = mi.params[0].ty.kind == .dynamic;
            const dkey = try std.fmt.allocPrint(self.arena, "{s}\x00{s}\x00{s}\x00{d}", .{ mi.class_name, mi.def_class, mi.method_name, @intFromBool(self_dyn) });
            if (all_dyn_meths.contains(dkey)) {
                const mnode_chk = self.m.classMethod(mi.class_name, mi.method_name);
                const fparams_chk = if (mnode_chk) |mn| mn.data.function_def.params else &[_]ast.Param{};
                if (!isAllDynSig(mi, fparams_chk) or emitted_all_dyn.contains(dkey)) continue;
                try emitted_all_dyn.put(dkey, {});
            }
        }
        // A classmethod (`getattr(obj, "m")(x)`): its class is fixed in the
        // specialization; the object only has to be one of that class.
        const first: usize = if (mi.is_class) 1 else 0;
        var plain_ok = mi.params.len >= first;
        for (mi.params[@min(first, mi.params.len)..]) |p| if (!evalParamOk(p.ty)) {
            plain_ok = false;
        };
        // A classmethod whose `cls` is a value (a class made at run time
        // that inherits it): any class of it, passed on.
        if (mi.is_class and mi.params.len > 0 and mi.params[0].ty.kind == .dynamic) {
            if (!plain_ok) continue;
            try self.w("    .{{ .name = \"{s}\", .arity = {d}, .min_arity = {d}{s}, .call = struct {{ fn c(a: []const ZyAny) __zy_RErr!?ZyAny {{ if (!__ze_cls_isa(a[0], \"{s}\")) return null; ", .{ mi.method_name, mi.params.len, mi.params.len, ownership, ast.displayName(mi.class_name) });
            for (mi.params[1..], 1..) |p, i| try self.w("const a{d} = __ze_arg({s}, a[{d}]) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i });
            try self.w("return __ze_ret({s}(a[0]", .{mi.mangled_name});
            for (mi.params[1..], 1..) |_, i| try self.w(", a{d}", .{i});
            try self.ws(")); } }.c },\n");
            continue;
        }
        if (mi.is_class) {
            if (!plain_ok) continue;
            // (The receiver: an object of exactly its class, or the class.)
            try self.w("    .{{ .name = \"{s}\", .arity = {d}, .min_arity = {d}{s}, .call = struct {{ fn c(a: []const ZyAny) __zy_RErr!?ZyAny {{ if (!__ze_cls_is(a[0], \"{s}\")) return null; ", .{ mi.method_name, mi.params.len, mi.params.len, ownership, ast.displayName(mi.class_name) });
            for (mi.params[1..], 1..) |p, i| try self.w("const a{d} = __ze_arg({s}, a[{d}]) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i });
            try self.w("return {s}({s}(", .{ if (std.mem.eql(u8, mi.method_name, "__next__")) "__ze_ret_next" else "__ze_ret", mi.mangled_name });
            for (mi.params[1..], 1..) |_, i| {
                if (i > 1) try self.ws(", ");
                try self.w("a{d}", .{i});
            }
            try self.ws(")); } }.c },\n");
            continue;
        }
        // Trailing parameters with a literal default may be left out.
        const mnode = self.m.classMethod(mi.class_name, mi.method_name);
        const fparams = if (mnode) |mn| mn.data.function_def.params else &[_]ast.Param{};
        // Its real signature, for a call that brings keywords.
        if (fparams.len == mi.params.len and evalParamsOk(mi.params, fparams)) {
            try emitSigEntry(self, &sig_decls, mi.method_name, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(mi.class_name), mi.method_name }), ast.displayName(mi.class_name), "", mi.mangled_name, mi.params, fparams, true, ownership);
            continue;
        }
        if (!plain_ok) continue;
        var min_arity: usize = mi.params.len;
        while (min_arity > 0 and fparams.len == mi.params.len and
            (if (fparams[min_arity - 1].default) |d| literalAny(self, d) != null else false))
            min_arity -= 1;
        try self.w("    .{{ .name = \"{s}\", .arity = {d}, .min_arity = {d}{s}, .call = struct {{ fn c(a: []const ZyAny) __zy_RErr!?ZyAny {{ ", .{ mi.method_name, mi.params.len, min_arity, ownership });
        for (mi.params, 0..) |p, i| {
            if (i >= min_arity) {
                const dv = literalAny(self, fparams[i].default.?).?;
                try self.w("const a{d} = __ze_arg({s}, if (a.len > {d}) a[{d}] else {s}) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i, i, dv });
                continue;
            }
            if (i == 0) {
                try self.w("const a0 = __ze_arg(@typeInfo(@TypeOf({s})).@\"fn\".params[0].type.?, a[0]) orelse return null; ", .{mi.mangled_name});
                continue;
            }
            try self.w("const a{d} = __ze_arg({s}, a[{d}]) orelse return null; ", .{ i, try self.paramTypeName(p.ty), i });
        }
        try self.w("return {s}({s}(", .{ if (std.mem.eql(u8, mi.method_name, "__next__")) "__ze_ret_next" else "__ze_ret", mi.mangled_name });
        // The object goes by pointer (a class kept by value arrives as its value).
        for (mi.params, 0..) |_, i| {
            if (i == 0) {
                try self.w("__ze_self(@TypeOf({s}), @constCast(&a0))", .{mi.mangled_name});
            } else try self.w(", a{d}", .{i});
        }
        try self.ws(")); } }.c },\n");
    }
    try self.ws("};\n\n");
    try self.ws(sig_decls.items);
}

/// The class of `cls`'s MRO that defines method `name`.
fn methodOwner(self: *Codegen, cls: []const u8, name: []const u8) ?[]const u8 {
    const m = self.m.classMethod(cls, name) orelse return null;
    for (self.m.mro(cls)) |cn| {
        const cnode = self.m.classes.get(cn) orelse continue;
        for (cnode.data.class_def.methods) |om| if (om == m) return cn;
    }
    return null;
}

/// Whether every parameter of a specialization can come from a dynamic
/// value: `*args` a tuple and `**kw` a dict of such values.
pub fn evalParamsOk(params: []const mono.ParamBinding, fparams: []const ast.Param) bool {
    for (params, 0..) |p, i| {
        const star = i < fparams.len and fparams.len == params.len and (fparams[i].is_vararg or fparams[i].is_kwarg);
        if (star) {
            const ok = switch (p.ty.kind) {
                .list, .tuple, .dict => if (p.ty.elem) |e| evalParamOk(e) else false,
                .dynamic => true,
                else => false,
            };
            if (!ok) return false;
            continue;
        }
        if (!evalParamOk(p.ty)) return false;
    }
    return true;
}

/// A table entry with its signature (`__ZyRtSig`) and the call with the
/// arguments already bound to it (runtime/33_native_args.zig
/// `__zy_bind_rt`): a struct of its own in `decls`, its row here.
fn emitSigEntry(self: *Codegen, decls: *std.ArrayList(u8), name: []const u8, shown: []const u8, cls: []const u8, key: []const u8, mangled: []const u8, params: []const mono.ParamBinding, fparams: []const ast.Param, method: bool, extra: []const u8) CodegenError!void {
    const a = self.arena;
    const k = self.tmp_counter;
    self.tmp_counter += 1;
    var d = std.ArrayList(u8).empty;
    var min_arity: usize = 0;
    for (fparams, 0..) |p, i| {
        if (!p.is_vararg and !p.is_kwarg and !p.kw_only and (p.default == null or literalAny(self, p.default.?) == null)) min_arity = i + 1;
    }
    try d.print(a, "const __ze_e{d} = struct {{\n    const sig = {s}", .{ k, try rtSigLiteral(self, shown, fparams, null) });
    try d.appendSlice(a, ";\n    fn bound(s: []const ?ZyAny) __zy_RErr!?ZyAny {\n");
    if (params.len == 0) try d.appendSlice(a, "        _ = s;\n");
    for (params, 0..) |p, i| {
        // A method's object, as the function takes it (a method that rebinds
        // `self` has it of any type inside, not as its parameter).
        if (i == 0 and method) {
            try d.print(a, "        const a0 = __ze_arg(@typeInfo(@TypeOf({s})).@\"fn\".params[0].type.?, s[0].?) orelse return null;\n", .{mangled});
            continue;
        }
        const dv: ?[]const u8 = if (fparams[i].default) |df| literalAny(self, df) else null;
        if (dv) |v| {
            try d.print(a, "        const a{d} = __ze_arg({s}, s[{d}] orelse {s}) orelse return null;\n", .{ i, try self.paramTypeName(p.ty), i, v });
        } else try d.print(a, "        const a{d} = __ze_arg({s}, s[{d}].?) orelse return null;\n", .{ i, try self.paramTypeName(p.ty), i });
    }
    try d.print(a, "        return {s}({s}(", .{ if (method and std.mem.eql(u8, name, "__next__")) "__ze_ret_next" else "__ze_ret", mangled });
    for (params, 0..) |_, i| {
        if (i == 0 and method) {
            try d.print(a, "__ze_self(@TypeOf({s}), @constCast(&a0))", .{mangled});
        } else try d.print(a, "{s}a{d}", .{ if (i > 0) ", " else "", i });
    }
    try d.appendSlice(a, "));\n    }\n    fn call(a: []const ZyAny) __zy_RErr!?ZyAny {\n        return __ze_call_pos(&sig, bound, a);\n    }\n};\n");
    try decls.appendSlice(a, d.items);
    try self.w("    .{{ .name = \"{s}\", .arity = {d}, .min_arity = {d}, .cls = \"{s}\", .key = \"{s}\", .sig = &__ze_e{d}.sig, .bound = __ze_e{d}.bound, .call = __ze_e{d}.call{s} }},\n", .{ name, params.len, min_arity, cls, key, k, k, k, extra });
}

/// `__ZyRtSig{ ... }`: a function's parameters as runtime/33's
/// `__zy_bind_rt` takes them (a default that is no literal cannot be given
/// when it runs: required).
pub fn rtSigLiteral(self: *Codegen, shown: []const u8, fparams: []const ast.Param, keeps: ?*const Node) CodegenError![]const u8 {
    const a = self.arena;
    var d = std.ArrayList(u8).empty;
    var npos: usize = 0;
    var pos_only: usize = 0;
    var star: ?usize = null;
    var dstar: ?usize = null;
    for (fparams, 0..) |p, i| {
        if (p.is_vararg) star = i else if (p.is_kwarg) dstar = i else if (!p.kw_only) npos += 1;
        if (p.pos_only) pos_only = i + 1;
    }
    try d.print(a, "__ZyRtSig{{ .name = \"{s}\", .names = &.{{", .{shown});
    for (fparams, 0..) |p, i| try d.print(a, "{s}\"{s}\"", .{ if (i > 0) ", " else " ", p.name });
    try d.appendSlice(a, " }, .defaults = &.{");
    for (fparams, 0..) |p, i| {
        // (Or one a closure keeps, `lambda.keepsDefault`.)
        const has = p.default != null and (literalAny(self, p.default.?) != null or
            (if (keeps) |kn| @import("../lambda.zig").keepsDefault(kn, i) else false));
        try d.print(a, "{s}{s}", .{ if (i > 0) ", " else " ", if (has) "true" else "false" });
    }
    try d.print(a, " }}, .pos_only = {d}, .npos = {d}", .{ pos_only, npos });
    if (star) |x| try d.print(a, ", .star = {d}", .{x});
    if (dstar) |x| try d.print(a, ", .dstar = {d}", .{x});
    try d.appendSlice(a, " }");
    return d.items;
}

/// A literal default value as a `ZyAny` expression, or null.
pub fn literalAny(self: *Codegen, d: *Node) ?[]const u8 {
    const a = self.arena;
    return switch (d.kind) {
        // A function as the default (`fn=lower_eq`): its boxed value.
        .identifier => blk: {
            for (self.m.fn_values.items) |fv| if (std.mem.eql(u8, fv, d.data.identifier.name))
                break :blk std.fmt.allocPrint(a, "ZyAny.from(ZyFn.@\"{s}\")", .{fv}) catch null;
            // The default a function of the module keeps, evaluated when its
            // `def` ran (desugar `defaultsAtDef`: `__zy_dv<n>`,
            // `<prefix>_zy_dv<n>`).
            if (std.mem.indexOf(u8, d.data.identifier.name, "_zy_dv") != null)
                break :blk std.fmt.allocPrint(a, "ZyAny.from({s})", .{d.data.identifier.name}) catch null;
            // A name the module binds once (desugar `defaultsAtDef` leaves
            // it: the same object when the `def` runs and when the call
            // does): the module's variable (functools'
            // `initial=_initial_missing`).
            if (self.m.module_names.contains(d.data.identifier.name)) if (self.m.moduleVarHint(d.data.identifier.name)) |t| switch (t.kind) {
                .instance, .dynamic, .int, .float, .bool, .string, .bytes, .none, .optional, .tuple => if (!t.is_class_ref) {
                    const e = @import("../generators.zig").renderExpr(self, d) catch break :blk null;
                    break :blk std.fmt.allocPrint(a, "ZyAny.from({s})", .{e}) catch null;
                },
                else => {},
            };
            break :blk null;
        },
        .none_literal => "ZyAny.fromNone()",
        .float_literal => std.fmt.allocPrint(a, "ZyAny.from(@as(f64, {d}))", .{d.data.float_literal.value}) catch null,
        // `-1`, `-0.5`.
        .unary_op => blk: {
            const u = d.data.unary_op;
            if (u.op != .neg) break :blk null;
            if (u.operand.kind == .int_literal and u.operand.data.int_literal.value <= std.math.maxInt(i64))
                break :blk std.fmt.allocPrint(a, "ZyAny.from(ZyInt.fromI64(-{d}))", .{u.operand.data.int_literal.value}) catch null;
            if (u.operand.kind == .float_literal)
                break :blk std.fmt.allocPrint(a, "ZyAny.from(@as(f64, -{d}))", .{u.operand.data.float_literal.value}) catch null;
            break :blk null;
        },
        .bool_literal => if (d.data.bool_literal.value) "ZyAny.from(true)" else "ZyAny.from(false)",
        .int_literal => if (d.data.int_literal.value > std.math.maxInt(i64) or d.data.int_literal.value < std.math.minInt(i64))
            null
        else
            std.fmt.allocPrint(a, "ZyAny.from(ZyInt.fromI64({d}))", .{d.data.int_literal.value}) catch null,
        .string_literal => blk: {
            // The literal as it is emitted anywhere: its escapes (`"\\n"`)
            // decoded (`b"..."`: bytes, not a str).
            const lit = @import("../generators.zig").renderExpr(self, d) catch break :blk null;
            if (d.data.string_literal.is_bytes) break :blk std.fmt.allocPrint(a, "ZyAny.from({s})", .{lit}) catch null;
            break :blk std.fmt.allocPrint(a, "ZyAny.from(@as([]const u8, {s}))", .{lit}) catch null;
        },
        else => null,
    };
}

pub fn evalParamOk(t: *Type) bool {
    return switch (t.kind) {
        .int, .float, .bool, .string, .dynamic => true,
        // `endpos=None` never given another value: `?void`.
        .optional => if (t.elem) |e| (e.kind == .void or e.kind == .none or evalParamOk(e)) else true,
        .none => true,
        .instance => !t.is_class_ref and !t.is_polymorphic and !lowLevelValue(t),
        // A list, dict or set of items of any type: the one the dynamic
        // value holds (rt_dynmeth `__ze_arg`).
        .list, .set => if (t.elem) |e| e.kind == .dynamic else false,
        .dict => if (t.key != null and t.elem != null) t.key.?.kind == .dynamic and t.elem.?.kind == .dynamic else false,
        else => false,
    };
}

/// A value of the low level (a C pointer, `Ptr[T]`, `Vec[N, T]`): no
/// dynamic value holds one, so no call by name gives or takes it.
fn lowLevelValue(t: *Type) bool {
    if (t.kind != .instance) return false;
    for ([_][]const u8{ "__ZyCPtr", "__ZyPtr", "__ZyVec" }) |n| if (std.mem.eql(u8, t.class_name, n)) return true;
    return false;
}

pub fn evalRetOk(t: *Type) bool {
    if (lowLevelValue(t)) return false;
    if (t.kind == .optional) if (t.elem) |e| if (lowLevelValue(e)) return false;
    return switch (t.kind) {
        // (A generator goes as the object it is: a dynamic value iterates it;
        // a closure, as the function value it is, `__getattr__` giving one.)
        .func, .unknown => false,
        else => true,
    };
}

pub fn collectStrings(a: std.mem.Allocator, n: *Node, out: *std.ArrayList([]const u8)) void {
    if (n.kind == .string_literal) out.append(a, n.data.string_literal.value) catch {};
    if (n.kind == .function_def or n.kind == .class_def) return;
    const Ctx = struct { a: std.mem.Allocator, out: *std.ArrayList([]const u8) };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            collectStrings(c.a, x, c.out);
        }
    }.f;
    ast.forEachChild(n, Ctx{ .a = a, .out = out }, visit);
}

/// ¿Llama el programa a la función `name` (sin argumentos o con ellos)?
pub fn programCallsNamed(program: *Node, name: []const u8) bool {
    const Ctx = struct { hit: *bool, name: []const u8 };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            if (c.hit.*) return;
            if (x.kind == .call and x.data.call.callee.kind == .identifier and
                std.mem.eql(u8, x.data.call.callee.data.identifier.name, c.name))
            {
                c.hit.* = true;
                return;
            }
            ast.forEachChild(x, c, f);
        }
    }.f;
    var hit = false;
    for (program.data.program.body) |s| visit(.{ .hit = &hit, .name = name }, s);
    return hit;
}

/// ¿Llama el programa a `eval` o `exec`?
pub fn programUsesEval(program: *Node) bool {
    const Ctx = struct { hit: *bool };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            if (c.hit.*) return;
            if (x.kind == .call and x.data.call.callee.kind == .identifier) {
                const nm = x.data.call.callee.data.identifier.name;
                if (std.mem.eql(u8, nm, "eval") or std.mem.eql(u8, nm, "exec") or std.mem.eql(u8, nm, "__zy_compile")) {
                    c.hit.* = true;
                    return;
                }
            }
            ast.forEachChild(x, c, f);
        }
    }.f;
    var hit = false;
    for (program.data.program.body) |s| visit(.{ .hit = &hit }, s);
    return hit;
}

/// `multiprocessing.Process`: en Windows (sin `fork`) cada proceso es un
/// hilo del sistema, así que el programa necesita el GIL allí.
pub fn programUsesMpProcess(self: *Codegen, program: *Node) bool {
    __mod_vars.mention_mp = true;
    defer __mod_vars.mention_mp = false;
    return self.programUsesThreading(program);
}

pub fn programUsesThreading(self: *Codegen, program: *Node) bool {
    for (program.data.program.body) |st| {
        if (stmtMentionsThreading(st)) return true;
    }
    for (self.m.instances.items) |inst| {
        for (inst.body) |st| if (stmtMentionsThreading(st)) return true;
    }
    for (self.m.methods.items) |mi| {
        for (mi.body) |st| if (stmtMentionsThreading(st)) return true;
    }
    return false;
}

/// La llamada a `main` del programa (`mainImpl`): devuelve un valor si
/// el `main` del usuario lo devuelve y lanza si puede lanzar; una
/// excepción sin capturar es la traza de Python y la salida con error.
pub fn emitMainInvoke(self: *Codegen, line: usize) CodegenError!void {
    if (line > 0) try self.writeAt(line);
    try self.writeIndent();
    var main_returns_value = false;
    var main_can_raise = false;
    for (self.m.instances.items) |inst| {
        if (std.mem.eql(u8, inst.mangled_name, "main")) {
            main_returns_value = inst.ret.kind != .void and inst.ret.kind != .unknown;
            main_can_raise = exceptions.funcRaises(self, inst.mangled_name);
        }
    }
    if (main_returns_value) try self.ws("_ = ");
    try self.ws(if (main_can_raise) "mainImpl() catch __zy_unhandled();\n" else "mainImpl();\n");
}

/// Whether the body contains an arithmetic operation that raises on its own
/// (a division whose divisor may be zero, a `**` on floats).
/// Las funciones que llevan marco en la traza: las que pueden lanzar o
/// dividir, y las que llaman (directamente o no) a alguna de ellas. Sin
/// las últimas, la traza de un `ZeroDivisionError` saltaba de `<module>`
/// a la función que dividía. Una función que no llega a ninguna (el
/// `fib` recursivo) sigue sin coste. Se calcula una vez.
/// Puede fallar todo lo que hace fallar a una función por sí misma
/// (indexar, llamar a un método, `raise`, `assert`), y una llamada a algo
/// que no es una función del programa (una de las incorporadas, `pow`,
/// `int`) o a una clase cuyo `__init__` puede fallar: sin eso la traza de
/// `"a".split("")` dentro de `inner`, llamada desde `outer`, saltaba de
/// `<module>` a `inner`.
pub fn frameFuncs(self: *Codegen) !*std.StringHashMap(void) {
    if (self.frame_funcs) |s| return s;
    const set = try self.arena.create(std.StringHashMap(void));
    set.* = std.StringHashMap(void).init(self.arena);
    var funcs = std.StringHashMap(void).init(self.arena);
    for (self.m.instances.items) |inst| try funcs.put(inst.mangled_name, {});
    for (self.m.instances.items) |inst| {
        if (exceptions.funcRaises(self, inst.mangled_name) or self.bodyDivides(inst.body) or
            @import("../classes.zig").bodyMayFailWith(inst.body, false))
            try set.put(inst.mangled_name, {});
    }
    const Ctx = struct {
        set: *std.StringHashMap(void),
        funcs: *std.StringHashMap(void),
        m: *Monomorphizer,
        hit: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (c.hit) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                const name = n.data.call.callee.data.identifier.name;
                // Total builtins that never raise: `range(a)` / `range(a, b)`
                // (2-arg range has step=1, cannot raise ValueError), `len`,
                // `bool`, `id`, `isinstance`, `issubclass`, `callable`, `type`.
                const total_bi = (std.mem.eql(u8, name, "range") and n.data.call.args.len <= 2) or
                    std.mem.eql(u8, name, "len") or std.mem.eql(u8, name, "bool") or
                    std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "isinstance") or
                    std.mem.eql(u8, name, "issubclass") or std.mem.eql(u8, name, "callable") or
                    std.mem.eql(u8, name, "type") or std.mem.eql(u8, name, "__zy_math_fabs") or
                    std.mem.eql(u8, name, "__zy_math_sin") or std.mem.eql(u8, name, "__zy_math_cos") or
                    std.mem.eql(u8, name, "__zy_math_tan") or std.mem.eql(u8, name, "__zy_math_atan") or
                    std.mem.eql(u8, name, "__zy_math_atan2");
                if (!total_bi and (c.set.contains(name) or (!c.funcs.contains(name) and calleeMayFail(c.m, name)))) {
                    c.hit = true;
                    return;
                }
            }
            ast.forEachChild(n, c, visit);
        }
        /// Something that is not a function of the program: a builtin can
        /// fail; a class, when its `__init__` (its own or inherited) can.
        fn calleeMayFail(m: *Monomorphizer, name: []const u8) bool {
            const cls = m.classes.get(name) orelse return true;
            const cd = cls.data.class_def;
            for (cd.methods) |st| {
                if (std.mem.eql(u8, st.data.function_def.name, "__init__"))
                    return @import("../classes.zig").bodyMayFail(st.data.function_def.body);
            }
            for (cd.bases) |b| if (m.classes.contains(b) and calleeMayFail(m, b)) return true;
            return false;
        }
    };
    var changed = true;
    while (changed) {
        changed = false;
        for (self.m.instances.items) |inst| {
            if (set.contains(inst.mangled_name)) continue;
            var ctx = Ctx{ .set = set, .funcs = &funcs, .m = self.m };
            for (inst.body) |st| Ctx.visit(&ctx, st);
            if (ctx.hit) {
                try set.put(inst.mangled_name, {});
                changed = true;
            }
        }
    }
    self.frame_funcs = set;
    return set;
}

pub fn bodyDivides(self: *Codegen, body: []*Node) bool {
    for (body) |st| if (self.stmtDivides(st)) return true;
    return false;
}

pub fn stmtDivides(self: *Codegen, st: *Node) bool {
    return switch (st.kind) {
        .expr_stmt => self.exprDivides(st.data.expr_stmt.expr),
        .assign => self.exprDivides(st.data.assign.value),
        .aug_assign => switch (st.data.aug_assign.op) {
            .div, .floordiv, .mod => true,
            else => self.exprDivides(st.data.aug_assign.value),
        },
        .return_stmt => if (st.data.return_stmt.value) |v| self.exprDivides(v) else false,
        .if_stmt => self.exprDivides(st.data.if_stmt.cond) or self.bodyDivides(st.data.if_stmt.then_body) or
            (if (st.data.if_stmt.else_body) |eb| self.bodyDivides(eb) else false),
        .while_stmt => self.exprDivides(st.data.while_stmt.cond) or self.bodyDivides(st.data.while_stmt.body),
        .for_stmt => self.exprDivides(st.data.for_stmt.iter) or self.bodyDivides(st.data.for_stmt.body),
        else => false,
    };
}

pub fn exprDivides(self: *Codegen, e: *Node) bool {
    return switch (e.kind) {
        .binary_op => switch (e.data.binary_op.op) {
            .div, .floordiv, .mod => expr.divisorMayBeZero(e.data.binary_op.right),
            // `0.0 ** -1` es ZeroDivisionError y `1e200 ** 2` OverflowError.
            .pow => expr.isFloatPow(self, e.data.binary_op) or
                self.exprDivides(e.data.binary_op.left) or self.exprDivides(e.data.binary_op.right),
            else => self.exprDivides(e.data.binary_op.left) or self.exprDivides(e.data.binary_op.right),
        },
        .unary_op => self.exprDivides(e.data.unary_op.operand),
        .call => blk: {
            for (e.data.call.args) |a| if (self.exprDivides(a)) break :blk true;
            break :blk false;
        },
        .index => self.exprDivides(e.data.index.target) or self.exprDivides(e.data.index.index),
        .if_expr => self.exprDivides(e.data.if_expr.cond) or self.exprDivides(e.data.if_expr.then_val) or self.exprDivides(e.data.if_expr.else_val),
        else => false,
    };
}

/// `zy build --lib`: each `@export` function as a C function, and the C
/// header that declares them (`lib_header`). The module code runs once,
/// on the first call.
fn emitLibExports(self: *Codegen, program: *Node) CodegenError!void {
    const hdr = &__mod_vars.lib_header;
    const A = self.arena;
    try self.ws(
        \\var __zy_lib_ready: bool = false;
        \\var __zy_lib_depth: usize = 0;
        \\fn __zy_lib_enter() void {
        \\    if (__zy_lib_depth == 0) {
        \\        var __mark: usize = 0;
        \\        __ZyGc.stack_base = @max(@intFromPtr(&__mark) + 4096, @frameAddress() + 256);
        \\    }
        \\    __zy_lib_depth += 1;
        \\    if (__zy_lib_ready) return;
        \\    __zy_lib_ready = true;
        \\    __zy_main_body(null) catch |__zy_e| {
        \\        if (__zy_e == error.ZyRaise) __zy_unhandled();
        \\        __zy_exit_uncaught();
        \\    };
        \\}
        \\fn __zy_lib_leave() void {
        \\    __zy_lib_depth -= 1;
        \\}
        \\
    );
    var count: usize = 0;
    for (program.data.program.body) |st| {
        if (st.kind != .function_def or !st.data.function_def.is_export) continue;
        const fd = st.data.function_def;
        // The specialization for the annotated types.
        var want = try A.alloc(*Type, fd.params.len);
        for (fd.params, 0..) |p, i| want[i] = (try types.parseAnnotation(self.store, p.type_annot orelse "")) orelse try self.store.mkDynamic();
        var chosen: ?mono.Instance = null;
        for (self.m.instances.items) |inst| {
            if (!std.mem.eql(u8, inst.base_name, fd.name) or inst.params.len != want.len) continue;
            var ok = true;
            for (inst.params, want) |p, wt| if (!p.ty.eql(wt)) {
                ok = false;
            };
            if (ok) {
                chosen = inst;
                break;
            }
        }
        const inst = chosen orelse continue;
        const cname = ast.displayName(fd.name);
        const ret = try cTypeOf(self, inst.ret, true);
        // (Under an internal name, exported as the Python one: the runtime
        // has names of its own.)
        try self.w("comptime {{ @export(&__zy_cexp_{s}, .{{ .name = \"{s}\" }}); }}\nfn __zy_cexp_{s}(", .{ cname, cname, cname });
        try hdr.print(A, "{s} {s}(", .{ ret.c, cname });
        for (inst.params, 0..) |p, i| {
            const ct = try cTypeOf(self, p.ty, false);
            if (i > 0) {
                try self.ws(", ");
                try hdr.appendSlice(A, ", ");
            }
            try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), ct.zig });
            try hdr.print(A, "{s} {s}", .{ ct.c, p.name });
        }
        if (inst.params.len == 0) try hdr.appendSlice(A, "void");
        try hdr.appendSlice(A, ");\n");
        try self.w(") callconv(.c) {s} {{\n    __zy_lib_enter();\n    defer __zy_lib_leave();\n", .{ret.zig});
        if (ret.err) |e| try self.w("    @compileError(\"exported function '{s}': {s}\");\n", .{ cname, e });
        for (inst.params) |p| {
            const ct = try cTypeOf(self, p.ty, false);
            if (ct.err) |e| try self.w("    @compileError(\"exported function '{s}', parameter '{s}': {s}\");\n", .{ cname, p.name, e });
        }
        try self.w("    const __r = __zy_eu({s}(", .{inst.mangled_name});
        for (inst.params, 0..) |p, i| {
            if (i > 0) try self.ws(", ");
            const ct = try cTypeOf(self, p.ty, false);
            try self.w("{s}{s}{s}", .{ ct.in_pre, try self.sanitizeIdent(p.name), ct.in_post });
        }
        try self.ws(")) catch __zy_unhandled();\n");
        try self.w("    {s}\n}}\n\n", .{ret.out});
        count += 1;
    }
    if (count == 0) try self.ws("comptime { @compileError(\"a library needs at least one function marked @export\"); }\n");
}

const CType = struct { zig: []const u8, c: []const u8, in_pre: []const u8 = "", in_post: []const u8 = "", out: []const u8 = "return __r;", err: ?[]const u8 = null };

/// A Python type at the C boundary of a library.
fn cTypeOf(self: *Codegen, t: *Type, is_ret: bool) CodegenError!CType {
    const tn = try types.zigTypeName(self.arena, t);
    const fixed = [_][2][]const u8{
        .{ "i8", "int8_t" },   .{ "i16", "int16_t" },   .{ "i32", "int32_t" },   .{ "i64", "int64_t" },
        .{ "u8", "uint8_t" },  .{ "u16", "uint16_t" },  .{ "u32", "uint32_t" },  .{ "u64", "uint64_t" },
        .{ "f32", "float" },   .{ "f64", "double" },    .{ "bool", "bool" },
    };
    for (fixed) |f| if (std.mem.eql(u8, tn, f[0])) return .{ .zig = f[0], .c = f[1] };
    switch (t.kind) {
        .int => return .{ .zig = "i64", .c = "int64_t", .in_pre = "ZyInt.fromI64(", .in_post = ")", .out = "return __zy_i64(__r);" },
        .float => return .{ .zig = "f64", .c = "double" },
        .bool => return .{ .zig = "bool", .c = "bool" },
        .string => return .{ .zig = "[*:0]const u8", .c = "const char *", .in_pre = "std.mem.span(", .in_post = ")", .out = "return (__zy_str_alloc().dupeZ(u8, __r) catch @panic(\"MemoryError\")).ptr;" },
        .none, .void => if (is_ret) return .{ .zig = "void", .c = "void", .out = "_ = __r;" },
        else => {},
    }
    return .{ .zig = "void", .c = "void", .out = "_ = __r;", .err = "only int, float, bool, str (and fixed-width numbers) cross the C boundary" };
}

/// `zy build --pyext`: a CPython extension module (`PyInit_<name>`) whose
/// functions are the `@export` ones, through CPython's stable C API. Its
/// module code runs on import; a Zython exception becomes a Python one.
fn emitPyExt(self: *Codegen, program: *Node, mod_name: []const u8) CodegenError!void {
    const A = self.arena;
    try self.ws(
        \\extern fn PyLong_FromLongLong(v: c_longlong) ?*anyopaque;
        \\extern fn PyLong_AsLongLong(o: ?*anyopaque) c_longlong;
        \\extern fn PyFloat_FromDouble(v: f64) ?*anyopaque;
        \\extern fn PyFloat_AsDouble(o: ?*anyopaque) f64;
        \\extern fn PyUnicode_FromStringAndSize(s: [*]const u8, n: isize) ?*anyopaque;
        \\extern fn PyUnicode_AsUTF8AndSize(o: ?*anyopaque, n: *isize) ?[*]const u8;
        \\extern fn PyBool_FromLong(v: c_long) ?*anyopaque;
        \\extern fn PyObject_IsTrue(o: ?*anyopaque) c_int;
        \\extern fn PyErr_Occurred() ?*anyopaque;
        \\extern fn PyErr_SetString(t: ?*anyopaque, m: [*:0]const u8) void;
        \\extern fn PyModule_Create2(d: *__ZyPyModuleDef, v: c_int) ?*anyopaque;
        \\extern fn Py_IncRef(o: ?*anyopaque) void;
        \\extern var _Py_NoneStruct: u8;
        \\extern var PyExc_ValueError: ?*anyopaque;
        \\extern var PyExc_TypeError: ?*anyopaque;
        \\extern var PyExc_KeyError: ?*anyopaque;
        \\extern var PyExc_IndexError: ?*anyopaque;
        \\extern var PyExc_ZeroDivisionError: ?*anyopaque;
        \\extern var PyExc_OverflowError: ?*anyopaque;
        \\extern var PyExc_RuntimeError: ?*anyopaque;
        \\const __ZyPyMethodDef = extern struct { name: ?[*:0]const u8, meth: ?*const anyopaque, flags: c_int, doc: ?[*:0]const u8 };
        \\const __ZyPyModuleDef = extern struct {
        \\    ob_refcnt: isize = 0xFFFFFFFF,
        \\    ob_type: ?*anyopaque = null,
        \\    m_init: ?*const anyopaque = null,
        \\    m_index: isize = 0,
        \\    m_copy: ?*anyopaque = null,
        \\    name: [*:0]const u8,
        \\    doc: ?[*:0]const u8 = null,
        \\    size: isize = -1,
        \\    methods: [*]const __ZyPyMethodDef,
        \\    slots: ?*anyopaque = null,
        \\    traverse: ?*anyopaque = null,
        \\    clear: ?*anyopaque = null,
        \\    free: ?*anyopaque = null,
        \\};
        \\/// The Zython exception in flight, as a Python exception.
        \\fn __zy_py_raise() void {
        \\    const n = __zy_exc_short_name(__zy_exc.type_id);
        \\    const t = if (std.mem.eql(u8, n, "ValueError")) PyExc_ValueError else if (std.mem.eql(u8, n, "TypeError")) PyExc_TypeError else if (std.mem.eql(u8, n, "KeyError")) PyExc_KeyError else if (std.mem.eql(u8, n, "IndexError")) PyExc_IndexError else if (std.mem.eql(u8, n, "ZeroDivisionError")) PyExc_ZeroDivisionError else if (std.mem.eql(u8, n, "OverflowError")) PyExc_OverflowError else PyExc_RuntimeError;
        \\    const m = __zy_str_alloc().dupeZ(u8, __zy_exc.msg) catch "error";
        \\    PyErr_SetString(t, m.ptr);
        \\}
        \\fn __zy_py_none() ?*anyopaque {
        \\    Py_IncRef(@ptrCast(&_Py_NoneStruct));
        \\    return @ptrCast(&_Py_NoneStruct);
        \\}
        \\
    );
    var defs = std.ArrayList(u8).empty;
    for (program.data.program.body) |st| {
        if (st.kind != .function_def or !st.data.function_def.is_export) continue;
        const fd = st.data.function_def;
        var want = try A.alloc(*Type, fd.params.len);
        for (fd.params, 0..) |p, i| want[i] = (try types.parseAnnotation(self.store, p.type_annot orelse "")) orelse try self.store.mkDynamic();
        var chosen: ?mono.Instance = null;
        for (self.m.instances.items) |inst| {
            if (!std.mem.eql(u8, inst.base_name, fd.name) or inst.params.len != want.len) continue;
            var ok = true;
            for (inst.params, want) |p, wt| if (!p.ty.eql(wt)) {
                ok = false;
            };
            if (ok) {
                chosen = inst;
                break;
            }
        }
        const inst = chosen orelse continue;
        const pyname = ast.displayName(fd.name);
        try self.w("fn __zy_py_{s}(__self: ?*anyopaque, __args: [*]const ?*anyopaque, __nargs: isize) callconv(.c) ?*anyopaque {{\n    _ = __self;\n    _ = &__args;\n", .{pyname});
        try self.w("    if (__nargs != {d}) {{ PyErr_SetString(PyExc_TypeError, \"{s}() takes {d} positional arguments\"); return null; }}\n", .{ inst.params.len, pyname, inst.params.len });
        for (inst.params, 0..) |p, i| {
            const tn = try types.zigTypeName(A, p.ty);
            switch (p.ty.kind) {
                .float => try self.w("    const __a{d} = PyFloat_AsDouble(__args[{d}]); if (__a{d} == -1.0 and PyErr_Occurred() != null) return null;\n", .{ i, i, i }),
                .bool => try self.w("    const __a{d} = PyObject_IsTrue(__args[{d}]) == 1;\n", .{ i, i }),
                .string => try self.w("    var __n{d}: isize = 0; const __p{d} = PyUnicode_AsUTF8AndSize(__args[{d}], &__n{d}) orelse return null; const __a{d}: []const u8 = __p{d}[0..@intCast(__n{d})];\n", .{ i, i, i, i, i, i, i }),
                .int => if (std.mem.eql(u8, tn, "ZyInt"))
                    try self.w("    const __l{d} = PyLong_AsLongLong(__args[{d}]); if (__l{d} == -1 and PyErr_Occurred() != null) return null; const __a{d} = ZyInt.fromI64(__l{d});\n", .{ i, i, i, i, i })
                else
                    try self.w("    const __l{d} = PyLong_AsLongLong(__args[{d}]); if (__l{d} == -1 and PyErr_Occurred() != null) return null; const __a{d}: {s} = std.math.cast({s}, __l{d}) orelse {{ PyErr_SetString(PyExc_OverflowError, \"value out of range\"); return null; }};\n", .{ i, i, i, i, tn, tn, i }),
                else => try self.w("    @compileError(\"exported function '{s}', parameter '{s}': only int, float, bool and str cross into Python\");\n", .{ pyname, p.name }),
            }
        }
        try self.ws("    __zy_lib_enter();\n    defer __zy_lib_leave();\n");
        try self.w("    const __r = __zy_eu({s}(", .{inst.mangled_name});
        for (inst.params, 0..) |_, i| try self.w("{s}__a{d}", .{ if (i > 0) ", " else "", i });
        try self.ws(")) catch { __zy_py_raise(); return null; };\n");
        const rn = try types.zigTypeName(A, inst.ret);
        switch (inst.ret.kind) {
            .int => if (std.mem.eql(u8, rn, "ZyInt")) try self.ws("    return PyLong_FromLongLong(__zy_i64(__r));\n") else try self.ws("    return PyLong_FromLongLong(@intCast(__r));\n"),
            .float => try self.ws("    return PyFloat_FromDouble(@floatCast(__r));\n"),
            .bool => try self.ws("    return PyBool_FromLong(@intFromBool(__r));\n"),
            .string => try self.ws("    return PyUnicode_FromStringAndSize(__r.ptr, @intCast(__r.len));\n"),
            .none, .void => try self.ws("    _ = __r;\n    return __zy_py_none();\n"),
            else => try self.w("    _ = __r;\n    @compileError(\"exported function '{s}': only int, float, bool, str and None return to Python\");\n", .{pyname}),
        }
        try self.ws("}\n");
        // METH_FASTCALL
        try defs.print(A, "    .{{ .name = \"{s}\", .meth = @ptrCast(&__zy_py_{s}), .flags = 0x0080, .doc = null }},\n", .{ pyname, pyname });
    }
    try self.w("const __zy_py_methods = [_]__ZyPyMethodDef{{\n{s}    .{{ .name = null, .meth = null, .flags = 0, .doc = null }},\n}};\n", .{defs.items});
    try self.w("var __zy_py_module = __ZyPyModuleDef{{ .name = \"{s}\", .methods = &__zy_py_methods }};\n", .{mod_name});
    try self.w("comptime {{ @export(&__zy_py_init, .{{ .name = \"PyInit_{s}\" }}); }}\n", .{mod_name});
    try self.ws(
        \\fn __zy_py_init() callconv(.c) ?*anyopaque {
        \\    const m = PyModule_Create2(&__zy_py_module, 1013) orelse return null;
        \\    __zy_lib_enter();
        \\    __zy_lib_leave();
        \\    return m;
        \\}
        \\
    );
}

/// Whether a function body binds `name` as a local (an assignment, a loop
/// variable...) and does not declare it `global`.
/// Does the function `fnode` (a lambda or a `def` the module's code makes)
/// read the module's `name`?
fn moduleFnReads(self: *Codegen, fnode: *Node, name: []const u8) bool {
    const params = if (fnode.kind == .lambda_expr) fnode.data.lambda_expr.params else fnode.data.function_def.params;
    for (params) |p| if (std.mem.eql(u8, p.name, name)) return false;
    if (fnode.kind == .lambda_expr) return self.exprReadsName(fnode.data.lambda_expr.body, name);
    const body = fnode.data.function_def.body;
    return self.blockUsesName(body, name) and !bindsLocally(self, body, name);
}

fn bindsLocally(self: *Codegen, body: []*Node, name: []const u8) bool {
    var globals = std.StringHashMap(void).init(self.arena);
    self.collectGlobalNames(body, &globals) catch return false;
    if (globals.contains(name)) return false;
    return blockBinds(body, name);
}

/// Whether a statement of the block binds `name` (`ast.bindsName`; `global
/// x` binds nothing).
fn blockBinds(body: []*Node, name: []const u8) bool {
    return ast.bindsName(body, name);
}

/// The `__name__` of the function `fname` as a value: its def's (a lambda
/// desugar made a def of is `<lambda>`, a decorator's wrapper its own name,
/// `closureName`); a built-in taken as a value (`__bi_int`) the built-in's.
fn fnPyName(self: *Codegen, fname: []const u8) []const u8 {
    if (self.m.funcs.get(fname)) |fnode| if (fnode.kind == .function_def) return ast.displayName(@import("../../mono/types_resolve/expr_names_members.zig").closureName(fnode));
    const dn = ast.displayName(@import("../../decorators.zig").pyFnName(fname));
    if (std.mem.startsWith(u8, dn, "__bi_")) return dn["__bi_".len..];
    if (std.mem.startsWith(u8, dn, "__lambda")) return "<lambda>";
    return dn;
}

/// The `__qualname__` of the module-level function `fname` as a value: its
/// `__name__`, but a decorator's wrapper's (`log.<locals>.w`).
/// The module a function of the program is written in, as the linker names
/// it (`ast.modules`).
fn fnModule(self: *Codegen, fname: []const u8) []const u8 {
    const fnode = self.m.funcs.get(fname) orelse return "__main__";
    return if (fnode.file < ast.modules.items.len) ast.modules.items[fnode.file] else "__main__";
}

fn fnQualname(self: *Codegen, fname: []const u8) ![]const u8 {
    if (self.m.funcs.get(fname)) |fnode| if (fnode.kind == .function_def) if (fnode.data.function_def.py_qualname) |q| return q;
    return fnPyName(self, fname);
}

fn programMentionsPrefix(program: *Node, prefix: []const u8) bool {
    const W = struct {
        prefix: []const u8,
        found: bool = false,
        fn visit(s: *@This(), n: *Node) void {
            if (s.found) return;
            if (n.kind == .identifier and std.mem.startsWith(u8, n.data.identifier.name, s.prefix)) {
                s.found = true;
                return;
            }
            ast.forEachChild(n, s, visit);
        }
    };
    var scan = W{ .prefix = prefix };
    for (program.data.program.body) |st| W.visit(&scan, st);
    return scan.found;
}

fn programHasAsync(program: *Node) bool {
    const W = struct {
        found: bool = false,
        fn visit(s: *@This(), n: *Node) void {
            if (s.found) return;
            if (n.kind == .function_def and n.data.function_def.is_async) {
                s.found = true;
                return;
            }
            ast.forEachChild(n, s, visit);
        }
    };
    var scan = W{};
    for (program.data.program.body) |st| W.visit(&scan, st);
    return scan.found;
}

/// Prove which in-process `queue.Queue(maxsize)` variables have at most one
/// producer function/thread and at most one consumer function/thread (and never
/// escape). Proven sites use the lock-free `__ZySpscRing` fast path.
fn analyzeSpscQueues(self: *Codegen, program: *Node) void {
    const Cand = struct {
        name: []const u8,
        call: *Node,
        assign: *Node,
        escaped: bool = false,
        put_owner: ?[]const u8 = null,
        multi_put: bool = false,
        get_owner: ?[]const u8 = null,
        multi_get: bool = false,
    };
    var cands = std.ArrayListUnmanaged(Cand).empty;
    var spawn_counts = std.StringHashMap(usize).init(self.arena);
    // 1. Collect top-level `q = queue.Queue(...)` candidates and Thread spawns.
    const SpawnScan = struct {
        counts: *std.StringHashMap(usize),
        in_loop: bool = false,
        fn visit(s: *@This(), n: *Node) void {
            if (n.kind == .for_stmt or n.kind == .while_stmt) {
                const prev = s.in_loop;
                s.in_loop = true;
                ast.forEachChild(n, s, visit);
                s.in_loop = prev;
                return;
            }
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_threading_Thread"))
            {
                var target: ?[]const u8 = null;
                for (n.data.call.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "target") and kw.value.kind == .identifier) target = kw.value.data.identifier.name;
                }
                if (target == null and n.data.call.args.len >= 2 and n.data.call.args[1].kind == .identifier) {
                    target = n.data.call.args[1].data.identifier.name;
                }
                if (target) |tn| {
                    const inc: usize = if (s.in_loop) 2 else 1;
                    const g = s.counts.getOrPut(tn) catch return;
                    g.value_ptr.* = (if (g.found_existing) g.value_ptr.* else 0) + inc;
                }
            }
            ast.forEachChild(n, s, visit);
        }
    };
    var sp = SpawnScan{ .counts = &spawn_counts };
    for (program.data.program.body) |st| {
        SpawnScan.visit(&sp, st);
        if (st.kind == .assign and st.data.assign.target_node == null and st.data.assign.extra_targets.len == 0 and
            st.data.assign.target.len > 0 and st.data.assign.value.kind == .call and
            st.data.assign.value.data.call.callee.kind == .identifier and
            std.mem.eql(u8, st.data.assign.value.data.call.callee.data.identifier.name, "__zy_queue_Queue"))
        {
            cands.append(self.arena, .{
                .name = st.data.assign.target,
                .call = st.data.assign.value,
                .assign = st,
            }) catch {};
        }
    }
    if (cands.items.len == 0) return;

    // 2. Audit every reference to each candidate across all bodies.
    const Audit = struct {
        cand: *Cand,
        owner: []const u8,
        fn visit(s: *@This(), n: *Node) void {
            if (s.cand.escaped) return;
            if (n == s.cand.assign) return;
            if (n.kind == .assign and n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, s.cand.name)) {
                s.cand.escaped = true;
                return;
            }
            if (n.kind == .member and n.data.member.target.kind == .identifier and
                std.mem.eql(u8, n.data.member.target.data.identifier.name, s.cand.name))
            {
                const mn = n.data.member.name;
                if (std.mem.eql(u8, mn, "put") or std.mem.eql(u8, mn, "put_nowait")) {
                    if (s.cand.put_owner) |po| {
                        if (!std.mem.eql(u8, po, s.owner)) s.cand.multi_put = true;
                    } else s.cand.put_owner = s.owner;
                    return;
                }
                if (std.mem.eql(u8, mn, "get") or std.mem.eql(u8, mn, "get_nowait")) {
                    if (s.cand.get_owner) |go| {
                        if (!std.mem.eql(u8, go, s.owner)) s.cand.multi_get = true;
                    } else s.cand.get_owner = s.owner;
                    return;
                }
                if (std.mem.eql(u8, mn, "qsize") or std.mem.eql(u8, mn, "empty") or
                    std.mem.eql(u8, mn, "full") or std.mem.eql(u8, mn, "task_done") or
                    std.mem.eql(u8, mn, "join") or std.mem.eql(u8, mn, "maxsize"))
                {
                    return;
                }
                s.cand.escaped = true;
                return;
            }
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, s.cand.name)) {
                s.cand.escaped = true;
                return;
            }
            if (n.kind == .function_def) {
                const prev = s.owner;
                s.owner = n.data.function_def.name;
                for (n.data.function_def.body) |st| visit(s, st);
                s.owner = prev;
                return;
            }
            if (n.kind == .class_def) {
                for (n.data.class_def.methods) |m| visit(s, m);
                return;
            }
            ast.forEachChild(n, s, visit);
        }
    };
    for (cands.items) |*c| {
        var au = Audit{ .cand = c, .owner = "<module>" };
        for (program.data.program.body) |st| Audit.visit(&au, st);
        if (c.escaped or c.multi_put or c.multi_get) continue;
        if (c.put_owner) |po| if ((spawn_counts.get(po) orelse 0) > 1) continue;
        if (c.get_owner) |go| if ((spawn_counts.get(go) orelse 0) > 1) continue;
        self.spsc_queue_calls.put(self.arena, c.call, {}) catch {};
    }
}
