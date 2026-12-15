//! CPU SPIR-V 1.5 compute shader interpreter (MIT, inspired by spirv-interpreter).
//!
//! Executes SPIR-V compute modules emitted by `src/codegen/spirv.zig` and
//! `src/codegen/gpu_kernel_spirv.zig` directly on the CPU with full workgroup
//! shared-memory (`StorageClass.Workgroup`) and cooperative barrier
//! (`OpControlBarrier`) semantics, enabling GPU kernel verification without
//! physical GPU hardware (`zig build gpu-emu`, `tests/gpu_emu`).

const std = @import("std");

const magic_number: u32 = 0x07230203;

const Op = struct {
    const ExtInstImport = 11;
    const ExtInst = 12;
    const EntryPoint = 15;
    const ExecutionMode = 16;
    const TypeVoid = 19;
    const TypeBool = 20;
    const TypeInt = 21;
    const TypeFloat = 22;
    const TypeVector = 23;
    const TypeArray = 28;
    const TypeStruct = 30;
    const TypePointer = 32;
    const TypeFunction = 33;
    const ConstantTrue = 41;
    const ConstantFalse = 42;
    const Constant = 43;
    const SpecConstant = 50;
    const SpecConstantComposite = 51;
    const Function = 54;
    const FunctionEnd = 56;
    const Variable = 59;
    const Load = 61;
    const Store = 62;
    const AccessChain = 65;
    const PtrAccessChain = 67;
    const Decorate = 71;
    const MemberDecorate = 72;
    const CompositeExtract = 81;
    const ConvertFToS = 110;
    const ConvertSToF = 111;
    const SConvert = 114;
    const FConvert = 115;
    const ConvertUToPtr = 120;
    const Bitcast = 124;
    const SNegate = 126;
    const FNegate = 127;
    const IAdd = 128;
    const FAdd = 129;
    const ISub = 130;
    const FSub = 131;
    const IMul = 132;
    const FMul = 133;
    const UDiv = 134;
    const SDiv = 135;
    const FDiv = 136;
    const SRem = 138;
    const FMod = 141;
    const IsNan = 156;
    const LogicalNotEqual = 165;
    const LogicalOr = 166;
    const LogicalAnd = 167;
    const LogicalNot = 168;
    const Select = 169;
    const IEqual = 170;
    const INotEqual = 171;
    const UGreaterThan = 172;
    const SGreaterThan = 173;
    const SGreaterThanEqual = 175;
    const ULessThan = 176;
    const SLessThan = 177;
    const SLessThanEqual = 179;
    const FOrdEqual = 180;
    const FUnordNotEqual = 183;
    const FOrdLessThan = 184;
    const FOrdGreaterThan = 186;
    const FOrdLessThanEqual = 188;
    const FOrdGreaterThanEqual = 190;
    const ShiftRightArithmetic = 195;
    const ShiftLeftLogical = 196;
    const BitwiseOr = 197;
    const BitwiseXor = 198;
    const BitwiseAnd = 199;
    const Not = 200;
    const ControlBarrier = 224;
    const AtomicExchange = 229;
    const AtomicCompareExchange = 230;
    const AtomicIAdd = 234;
    const AtomicISub = 235;
    const AtomicSMin = 236;
    const AtomicSMax = 238;
    const Phi = 245;
    const LoopMerge = 246;
    const SelectionMerge = 247;
    const Label = 248;
    const Branch = 249;
    const BranchConditional = 250;
    const Return = 253;
    const Unreachable = 255;
};

const Glsl = struct {
    const Trunc = 3;
    const FAbs = 4;
    const SAbs = 5;
    const Floor = 8;
    const Ceil = 9;
    const Sin = 13;
    const Cos = 14;
    const Tan = 15;
    const Asin = 16;
    const Acos = 17;
    const Atan = 18;
    const Sinh = 19;
    const Cosh = 20;
    const Tanh = 21;
    const Atan2 = 25;
    const Pow = 26;
    const Exp = 27;
    const Log = 28;
    const Exp2 = 29;
    const Log2 = 30;
    const Sqrt = 31;
    const FMin = 37;
    const SMin = 39;
    const FMax = 40;
    const SMax = 42;
    const Fma = 50;
};

const TypeInfo = union(enum) {
    none,
    void_t,
    bool_t,
    int_t: struct { bits: u32, signed: bool },
    float_t: struct { bits: u32 },
    vec_t: struct { elem: u32, count: u32 },
    arr_t: struct { elem: u32, len: u32 },
    struct_t: []const u32,
    ptr_t: struct { storage: u32, pointee: u32 },
    fn_t,
};

const Space = enum {
    physical,
    push_const,
    workgroup,
    input_builtin,
    func_local,
};

const PtrVal = struct {
    space: Space,
    /// Physical address (for `.physical`), builtin id (for `.input_builtin`),
    /// or byte offset inside buffer (for `.push_const`, `.workgroup`, `.func_local`).
    addr: usize,
    pointee: u32,
    stride: u32 = 0,
};

const Val = union(enum) {
    empty,
    bits: u64,
    vec3: [3]u32,
    ptr: PtrVal,
};

const Inst = struct {
    op: u16,
    ops: []const u32,
};

pub const Module = struct {
    a: std.mem.Allocator,
    bound: u32,
    local_size: [3]u32 = .{ 1, 1, 1 },
    entry_fn: u32 = 0,
    glsl_ext_id: u32 = 0,
    types: []TypeInfo,
    consts: []Val,
    /// Decorate: BuiltIn id per variable id (0 = none).
    builtins: []u32,
    /// Decorate: ArrayStride per type id (0 = derive from element size).
    strides: []u32,
    /// MemberDecorate: (struct_ty << 32 | member_idx) -> byte offset.
    member_offsets: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// Workgroup variables: id -> byte offset into workgroup memory.
    wg_offsets: std.AutoHashMapUnmanaged(u32, usize) = .empty,
    wg_total_bytes: usize = 0,
    /// Global variables (id -> storage class).
    global_vars: std.AutoHashMapUnmanaged(u32, struct { storage: u32, pointee: u32 }) = .empty,
    /// Flattened instructions of the entry function.
    code: std.ArrayListUnmanaged(Inst) = .empty,
    /// Label id -> instruction index in `code`.
    labels: std.AutoHashMapUnmanaged(u32, usize) = .empty,

    pub fn parse(a: std.mem.Allocator, words: []const u32) !Module {
        if (words.len < 5 or words[0] != magic_number) return error.InvalidSpirv;
        const bound = words[3];
        const types = try a.alloc(TypeInfo, bound);
        @memset(types, .none);
        const consts = try a.alloc(Val, bound);
        @memset(consts, .empty);
        const builtins = try a.alloc(u32, bound);
        @memset(builtins, 0);
        const strides = try a.alloc(u32, bound);
        @memset(strides, 0);

        var m = Module{
            .a = a,
            .bound = bound,
            .types = types,
            .consts = consts,
            .builtins = builtins,
            .strides = strides,
        };

        var in_fn = false;
        var cur_fn: u32 = 0;
        var idx: usize = 5;
        while (idx < words.len) {
            const w = words[idx];
            const wc: usize = w >> 16;
            const op: u16 = @truncate(w & 0xFFFF);
            if (wc == 0 or idx + wc > words.len) return error.InvalidSpirv;
            const ops = words[idx + 1 .. idx + wc];
            idx += wc;

            switch (op) {
                Op.ExtInstImport => if (ops.len >= 2) {
                    m.glsl_ext_id = ops[0];
                },
                Op.EntryPoint => if (ops.len >= 2) {
                    m.entry_fn = ops[1];
                },
                Op.ExecutionMode => if (ops.len >= 5 and ops[1] == 17) {
                    m.local_size = .{ ops[2], ops[3], ops[4] };
                },
                Op.Decorate => if (ops.len >= 3) {
                    const target = ops[0];
                    if (target < bound) {
                        if (ops[1] == 11) m.builtins[target] = ops[2]; // BuiltIn
                        if (ops[1] == 6) m.strides[target] = ops[2]; // ArrayStride
                    }
                },
                Op.MemberDecorate => if (ops.len >= 4 and ops[2] == 35) {
                    const key = (@as(u64, ops[0]) << 32) | ops[1];
                    try m.member_offsets.put(a, key, ops[3]);
                },
                Op.TypeVoid => if (ops.len >= 1) {
                    m.types[ops[0]] = .void_t;
                },
                Op.TypeBool => if (ops.len >= 1) {
                    m.types[ops[0]] = .bool_t;
                },
                Op.TypeInt => if (ops.len >= 3) {
                    m.types[ops[0]] = .{ .int_t = .{ .bits = ops[1], .signed = ops[2] != 0 } };
                },
                Op.TypeFloat => if (ops.len >= 2) {
                    m.types[ops[0]] = .{ .float_t = .{ .bits = ops[1] } };
                },
                Op.TypeVector => if (ops.len >= 3) {
                    m.types[ops[0]] = .{ .vec_t = .{ .elem = ops[1], .count = ops[2] } };
                },
                Op.TypeArray => if (ops.len >= 3) {
                    const len_v = m.consts[ops[2]];
                    const n: u32 = if (len_v == .bits) @truncate(len_v.bits) else 0;
                    m.types[ops[0]] = .{ .arr_t = .{ .elem = ops[1], .len = n } };
                },
                Op.TypeStruct => if (ops.len >= 1) {
                    m.types[ops[0]] = .{ .struct_t = ops[1..] };
                },
                Op.TypePointer => if (ops.len >= 3) {
                    m.types[ops[0]] = .{ .ptr_t = .{ .storage = ops[1], .pointee = ops[2] } };
                },
                Op.TypeFunction => if (ops.len >= 1) {
                    m.types[ops[0]] = .fn_t;
                },
                Op.ConstantTrue => if (ops.len >= 2) {
                    m.consts[ops[1]] = .{ .bits = 1 };
                },
                Op.ConstantFalse => if (ops.len >= 2) {
                    m.consts[ops[1]] = .{ .bits = 0 };
                },
                Op.Constant, Op.SpecConstant => if (ops.len >= 3) {
                    const lo: u64 = ops[2];
                    const hi: u64 = if (ops.len >= 4) ops[3] else 0;
                    m.consts[ops[1]] = .{ .bits = lo | (hi << 32) };
                },
                Op.SpecConstantComposite => if (ops.len >= 5) {
                    const c0: u32 = if (m.consts[ops[2]] == .bits) @truncate(m.consts[ops[2]].bits) else 1;
                    const c1: u32 = if (m.consts[ops[3]] == .bits) @truncate(m.consts[ops[3]].bits) else 1;
                    const c2: u32 = if (m.consts[ops[4]] == .bits) @truncate(m.consts[ops[4]].bits) else 1;
                    m.consts[ops[1]] = .{ .vec3 = .{ c0, c1, c2 } };
                },
                Op.Variable => if (!in_fn and ops.len >= 3) {
                    const ptr_ty = m.types[ops[0]];
                    const pointee: u32 = if (ptr_ty == .ptr_t) ptr_ty.ptr_t.pointee else 0;
                    const sc = ops[2];
                    try m.global_vars.put(a, ops[1], .{ .storage = sc, .pointee = pointee });
                    if (sc == 4) { // Workgroup
                        const sz = m.typeSize(pointee);
                        const aligned = (m.wg_total_bytes + 7) & ~@as(usize, 7);
                        try m.wg_offsets.put(a, ops[1], aligned);
                        m.wg_total_bytes = aligned + sz;
                    }
                } else if (in_fn and cur_fn == m.entry_fn) {
                    try m.code.append(a, .{ .op = op, .ops = ops });
                },
                Op.Function => if (ops.len >= 2) {
                    in_fn = true;
                    cur_fn = ops[1];
                },
                Op.FunctionEnd => {
                    in_fn = false;
                    cur_fn = 0;
                },
                else => if (in_fn and cur_fn == m.entry_fn) {
                    if (op == Op.Label and ops.len >= 1) {
                        try m.labels.put(a, ops[0], m.code.items.len);
                    }
                    try m.code.append(a, .{ .op = op, .ops = ops });
                },
            }
        }
        return m;
    }

    pub fn typeSize(self: *const Module, ty_id: u32) usize {
        if (ty_id >= self.bound) return 4;
        return switch (self.types[ty_id]) {
            .bool_t => 4,
            .int_t => |x| @max(1, x.bits / 8),
            .float_t => |x| @max(1, x.bits / 8),
            .vec_t => |v| self.typeSize(v.elem) * v.count,
            .arr_t => |ar| self.typeSize(ar.elem) * ar.len,
            .struct_t => |ms| blk: {
                var tot: usize = 0;
                for (ms, 0..) |mt, mi| {
                    const key = (@as(u64, ty_id) << 32) | @as(u32, @intCast(mi));
                    const off: usize = self.member_offsets.get(key) orelse tot;
                    tot = @max(tot, off + self.typeSize(mt));
                }
                break :blk tot;
            },
            .ptr_t => 8,
            else => 4,
        };
    }

    /// Execute `groups[0] x groups[1] x groups[2]` compute workgroups on the CPU.
    pub fn dispatch(self: *const Module, groups: [3]u32, push_bytes: []const u8) !void {
        const lx = self.local_size[0];
        const ly = self.local_size[1];
        const lz = self.local_size[2];
        const n_threads: usize = @as(usize, lx) * @as(usize, ly) * @as(usize, lz);
        const wg_mem = try self.a.alloc(u8, @max(16, self.wg_total_bytes));
        defer self.a.free(wg_mem);

        const ThreadState = struct {
            pc: usize = 0,
            cur_block: u32 = 0,
            prev_block: u32 = 0,
            done: bool = false,
            lid: [3]u32 = .{ 0, 0, 0 },
            gid: [3]u32 = .{ 0, 0, 0 },
            regs: []Val,
            locals: std.ArrayListUnmanaged(u8) = .empty,
            local_off: std.AutoHashMapUnmanaged(u32, usize) = .empty,
        };

        const threads = try self.a.alloc(ThreadState, n_threads);
        defer {
            for (threads) |*th| {
                self.a.free(th.regs);
                th.locals.deinit(self.a);
                th.local_off.deinit(self.a);
            }
            self.a.free(threads);
        }
        for (threads) |*th| {
            th.* = .{ .regs = try self.a.alloc(Val, self.bound) };
        }

        var wz: u32 = 0;
        while (wz < groups[2]) : (wz += 1) {
            var wy: u32 = 0;
            while (wy < groups[1]) : (wy += 1) {
                var wx: u32 = 0;
                while (wx < groups[0]) : (wx += 1) {
                    @memset(wg_mem, 0);
                    // Initialize thread states for this workgroup.
                    var ti: usize = 0;
                    var tz: u32 = 0;
                    while (tz < lz) : (tz += 1) {
                        var ty: u32 = 0;
                        while (ty < ly) : (ty += 1) {
                            var tx: u32 = 0;
                            while (tx < lx) : (tx += 1) {
                                var th = &threads[ti];
                                th.pc = 0;
                                th.cur_block = 0;
                                th.prev_block = 0;
                                th.done = false;
                                th.lid = .{ tx, ty, tz };
                                th.gid = .{ wx * lx + tx, wy * ly + ty, wz * lz + tz };
                                @memcpy(th.regs, self.consts);
                                th.locals.clearRetainingCapacity();
                                th.local_off.clearRetainingCapacity();
                                var git = self.global_vars.iterator();
                                while (git.next()) |e| {
                                    const vid = e.key_ptr.*;
                                    const gv = e.value_ptr.*;
                                    th.regs[vid] = switch (gv.storage) {
                                        1 => .{ .ptr = .{ .space = .input_builtin, .addr = self.builtins[vid], .pointee = gv.pointee } },
                                        4 => .{ .ptr = .{ .space = .workgroup, .addr = self.wg_offsets.get(vid) orelse 0, .pointee = gv.pointee } },
                                        9 => .{ .ptr = .{ .space = .push_const, .addr = 0, .pointee = gv.pointee } },
                                        else => .empty,
                                    };
                                }
                                ti += 1;
                            }
                        }
                    }

                    // Lockstep barrier loop across all invocations in the workgroup.
                    while (true) {
                        var any_active = false;
                        for (threads) |*th| {
                            if (th.done) continue;
                            any_active = true;
                            try self.stepUntilBarrier(th, .{ wx, wy, wz }, groups, push_bytes, wg_mem);
                        }
                        if (!any_active) break;
                    }
                }
            }
        }
    }

    fn readMem(self: *const Module, p: PtrVal, res_ty: u32, lid: [3]u32, gid: [3]u32, wid: [3]u32, groups: [3]u32, push_bytes: []const u8, wg_mem: []const u8, locals: []const u8) Val {
        if (p.space == .input_builtin) {
            return switch (p.addr) {
                26 => .{ .vec3 = wid }, // WorkgroupId
                27 => .{ .vec3 = lid }, // LocalInvocationId
                28 => .{ .vec3 = gid }, // GlobalInvocationId
                24 => .{ .vec3 = groups }, // NumWorkgroups
                25 => .{ .vec3 = self.local_size }, // WorkgroupSize
                else => .{ .vec3 = .{ 0, 0, 0 } },
            };
        }
        const sz = self.typeSize(res_ty);
        const src: [*]const u8 = switch (p.space) {
            .physical => @ptrFromInt(p.addr),
            .push_const => push_bytes.ptr + p.addr,
            .workgroup => wg_mem.ptr + p.addr,
            .func_local => locals.ptr + p.addr,
            .input_builtin => unreachable,
        };
        if (sz == 8) return .{ .bits = std.mem.readInt(u64, src[0..8], .little) };
        if (sz == 4) return .{ .bits = std.mem.readInt(u32, src[0..4], .little) };
        if (sz == 2) return .{ .bits = std.mem.readInt(u16, src[0..2], .little) };
        return .{ .bits = src[0] };
    }

    fn writeMem(self: *const Module, p: PtrVal, v: Val, val_ty: u32, wg_mem: []u8, locals: []u8) void {
        const bits: u64 = if (v == .bits) v.bits else 0;
        const sz = self.typeSize(val_ty);
        const dst: [*]u8 = switch (p.space) {
            .physical => @ptrFromInt(p.addr),
            .workgroup => wg_mem.ptr + p.addr,
            .func_local => locals.ptr + p.addr,
            else => return,
        };
        if (sz == 8) std.mem.writeInt(u64, dst[0..8], bits, .little)
        else if (sz == 4) std.mem.writeInt(u32, dst[0..4], @truncate(bits), .little)
        else if (sz == 2) std.mem.writeInt(u16, dst[0..2], @truncate(bits), .little)
        else dst[0] = @truncate(bits);
    }

    fn stepUntilBarrier(self: *const Module, th: anytype, wid: [3]u32, groups: [3]u32, push_bytes: []const u8, wg_mem: []u8) !void {
        const code = self.code.items;
        while (th.pc < code.len) {
            const inst = code[th.pc];
            th.pc += 1;
            const ops = inst.ops;
            switch (inst.op) {
                Op.Label => {
                    th.cur_block = ops[0];
                },
                Op.SelectionMerge, Op.LoopMerge => {},
                Op.ControlBarrier => return,
                Op.Return, Op.Unreachable => {
                    th.done = true;
                    return;
                },
                Op.Branch => {
                    th.prev_block = th.cur_block;
                    th.pc = self.labels.get(ops[0]) orelse return error.InvalidSpirv;
                },
                Op.BranchConditional => {
                    const cond = th.regs[ops[0]].bits != 0;
                    th.prev_block = th.cur_block;
                    const target = if (cond) ops[1] else ops[2];
                    th.pc = self.labels.get(target) orelse return error.InvalidSpirv;
                },
                Op.Phi => {
                    var k: usize = 2;
                    while (k + 1 < ops.len) : (k += 2) {
                        if (ops[k + 1] == th.prev_block) {
                            th.regs[ops[1]] = th.regs[ops[k]];
                            break;
                        }
                    }
                },
                Op.Variable => {
                    const pt = self.types[ops[0]];
                    const pointee = if (pt == .ptr_t) pt.ptr_t.pointee else 0;
                    const sz = self.typeSize(pointee);
                    const off = th.locals.items.len;
                    try th.locals.appendNTimes(self.a, 0, @max(8, sz));
                    try th.local_off.put(self.a, ops[1], off);
                    th.regs[ops[1]] = .{ .ptr = .{ .space = .func_local, .addr = off, .pointee = pointee } };
                },
                Op.Load => {
                    const ptr = th.regs[ops[2]].ptr;
                    th.regs[ops[1]] = self.readMem(ptr, ops[0], th.lid, th.gid, wid, groups, push_bytes, wg_mem, th.locals.items);
                },
                Op.Store => {
                    const ptr = th.regs[ops[0]].ptr;
                    self.writeMem(ptr, th.regs[ops[1]], ptr.pointee, wg_mem, th.locals.items);
                },
                Op.ConvertUToPtr => {
                    const pt = self.types[ops[0]];
                    const pointee = if (pt == .ptr_t) pt.ptr_t.pointee else 0;
                    const stride = if (self.strides[ops[0]] != 0) self.strides[ops[0]] else @as(u32, @intCast(self.typeSize(pointee)));
                    th.regs[ops[1]] = .{ .ptr = .{ .space = .physical, .addr = @intCast(th.regs[ops[2]].bits), .pointee = pointee, .stride = stride } };
                },
                Op.AccessChain => {
                    var p = th.regs[ops[2]].ptr;
                    for (ops[3..]) |idx_id| {
                        const idx_v: u64 = th.regs[idx_id].bits;
                        switch (self.types[p.pointee]) {
                            .struct_t => |ms| {
                                const mi: usize = @intCast(idx_v);
                                const key = (@as(u64, p.pointee) << 32) | @as(u32, @intCast(mi));
                                const off = self.member_offsets.get(key) orelse 0;
                                p.addr += off;
                                p.pointee = ms[mi];
                            },
                            .arr_t => |ar| {
                                const esz = self.typeSize(ar.elem);
                                p.addr += @as(usize, @intCast(idx_v)) * esz;
                                p.pointee = ar.elem;
                            },
                            else => {},
                        }
                    }
                    th.regs[ops[1]] = .{ .ptr = p };
                },
                Op.PtrAccessChain => {
                    var p = th.regs[ops[2]].ptr;
                    const elem_idx: i64 = @bitCast(th.regs[ops[3]].bits);
                    const stride: i64 = if (p.stride != 0) p.stride else @intCast(self.typeSize(p.pointee));
                    const delta = elem_idx * stride;
                    p.addr = @intCast(@as(i64, @intCast(p.addr)) + delta);
                    th.regs[ops[1]] = .{ .ptr = p };
                },
                Op.CompositeExtract => {
                    const comp = th.regs[ops[2]];
                    const ci = ops[3];
                    th.regs[ops[1]] = .{ .bits = if (comp == .vec3 and ci < 3) comp.vec3[ci] else 0 };
                },
                Op.Bitcast => th.regs[ops[1]] = th.regs[ops[2]],
                Op.SConvert => {
                    const dst = self.types[ops[0]].int_t;
                    const raw = th.regs[ops[2]].bits;
                    if (dst.bits == 64) {
                        const s32: i32 = @bitCast(@as(u32, @truncate(raw)));
                        th.regs[ops[1]] = .{ .bits = @bitCast(@as(i64, s32)) };
                    } else {
                        th.regs[ops[1]] = .{ .bits = raw & 0xFFFFFFFF };
                    }
                },
                Op.FConvert => {
                    const dst = self.types[ops[0]].float_t;
                    const raw = th.regs[ops[2]].bits;
                    if (dst.bits == 64) {
                        const f: f32 = @bitCast(@as(u32, @truncate(raw)));
                        th.regs[ops[1]] = .{ .bits = @bitCast(@as(f64, f)) };
                    } else {
                        const d: f64 = @bitCast(raw);
                        th.regs[ops[1]] = .{ .bits = @as(u32, @bitCast(@as(f32, @floatCast(d)))) };
                    }
                },
                Op.ConvertFToS => {
                    const raw = th.regs[ops[2]].bits;
                    const dst = self.types[ops[0]].int_t;
                    const d: f64 = if (raw > 0xFFFFFFFF) @bitCast(raw) else @floatCast(@as(f32, @bitCast(@as(u32, @truncate(raw)))));
                    if (dst.bits == 64) {
                        th.regs[ops[1]] = .{ .bits = @bitCast(@as(i64, @intFromFloat(d))) };
                    } else {
                        th.regs[ops[1]] = .{ .bits = @as(u32, @bitCast(@as(i32, @intFromFloat(d)))) };
                    }
                },
                Op.ConvertSToF => {
                    const raw = th.regs[ops[2]].bits;
                    const dst = self.types[ops[0]].float_t;
                    const s: i64 = @bitCast(raw);
                    if (dst.bits == 64) {
                        th.regs[ops[1]] = .{ .bits = @bitCast(@as(f64, @floatFromInt(s))) };
                    } else {
                        th.regs[ops[1]] = .{ .bits = @as(u32, @bitCast(@as(f32, @floatFromInt(s)))) };
                    }
                },
                Op.SNegate => {
                    const ty = self.types[ops[0]].int_t;
                    const a = th.regs[ops[2]].bits;
                    if (ty.bits == 64) {
                        th.regs[ops[1]] = .{ .bits = 0 -% a };
                    } else {
                        const x: u32 = @truncate(a);
                        th.regs[ops[1]] = .{ .bits = 0 -% x };
                    }
                },
                Op.FNegate => {
                    const ty = self.types[ops[0]].float_t;
                    if (ty.bits == 64) {
                        const x: f64 = @bitCast(th.regs[ops[2]].bits);
                        th.regs[ops[1]] = .{ .bits = @bitCast(-x) };
                    } else {
                        const x: f32 = @bitCast(@as(u32, @truncate(th.regs[ops[2]].bits)));
                        th.regs[ops[1]] = .{ .bits = @as(u32, @bitCast(-x)) };
                    }
                },
                Op.IAdd, Op.ISub, Op.IMul, Op.UDiv, Op.SDiv, Op.SRem, Op.BitwiseAnd, Op.BitwiseOr, Op.BitwiseXor, Op.ShiftLeftLogical, Op.ShiftRightArithmetic => {
                    const ty = self.types[ops[0]].int_t;
                    const a = th.regs[ops[2]].bits;
                    const b = th.regs[ops[3]].bits;
                    if (ty.bits == 64) {
                        const sa: i64 = @bitCast(a);
                        const sb: i64 = @bitCast(b);
                        const r: u64 = switch (inst.op) {
                            Op.IAdd => a +% b,
                            Op.ISub => a -% b,
                            Op.IMul => a *% b,
                            Op.UDiv => a / b,
                            Op.SDiv => @bitCast(@divTrunc(sa, sb)),
                            Op.SRem => @bitCast(@rem(sa, sb)),
                            Op.BitwiseAnd => a & b,
                            Op.BitwiseOr => a | b,
                            Op.BitwiseXor => a ^ b,
                            Op.ShiftLeftLogical => a << @truncate(b & 63),
                            Op.ShiftRightArithmetic => @bitCast(sa >> @truncate(b & 63)),
                            else => 0,
                        };
                        th.regs[ops[1]] = .{ .bits = r };
                    } else {
                        const ua: u32 = @truncate(a);
                        const ub: u32 = @truncate(b);
                        const sa: i32 = @bitCast(ua);
                        const sb: i32 = @bitCast(ub);
                        const r: u32 = switch (inst.op) {
                            Op.IAdd => ua +% ub,
                            Op.ISub => ua -% ub,
                            Op.IMul => ua *% ub,
                            Op.UDiv => ua / ub,
                            Op.SDiv => @bitCast(@divTrunc(sa, sb)),
                            Op.SRem => @bitCast(@rem(sa, sb)),
                            Op.BitwiseAnd => ua & ub,
                            Op.BitwiseOr => ua | ub,
                            Op.BitwiseXor => ua ^ ub,
                            Op.ShiftLeftLogical => ua << @truncate(ub & 31),
                            Op.ShiftRightArithmetic => @bitCast(sa >> @truncate(ub & 31)),
                            else => 0,
                        };
                        th.regs[ops[1]] = .{ .bits = r };
                    }
                },
                Op.Not => {
                    const ty = self.types[ops[0]].int_t;
                    const a = th.regs[ops[2]].bits;
                    th.regs[ops[1]] = .{ .bits = if (ty.bits == 64) ~a else @as(u32, ~@as(u32, @truncate(a))) };
                },
                Op.FAdd, Op.FSub, Op.FMul, Op.FDiv, Op.FMod => {
                    const ty = self.types[ops[0]].float_t;
                    if (ty.bits == 64) {
                        const a: f64 = @bitCast(th.regs[ops[2]].bits);
                        const b: f64 = @bitCast(th.regs[ops[3]].bits);
                        const r: f64 = switch (inst.op) {
                            Op.FAdd => a + b,
                            Op.FSub => a - b,
                            Op.FMul => a * b,
                            Op.FDiv => a / b,
                            Op.FMod => a - b * @floor(a / b),
                            else => 0,
                        };
                        th.regs[ops[1]] = .{ .bits = @bitCast(r) };
                    } else {
                        const a: f32 = @bitCast(@as(u32, @truncate(th.regs[ops[2]].bits)));
                        const b: f32 = @bitCast(@as(u32, @truncate(th.regs[ops[3]].bits)));
                        const r: f32 = switch (inst.op) {
                            Op.FAdd => a + b,
                            Op.FSub => a - b,
                            Op.FMul => a * b,
                            Op.FDiv => a / b,
                            Op.FMod => a - b * @floor(a / b),
                            else => 0,
                        };
                        th.regs[ops[1]] = .{ .bits = @as(u32, @bitCast(r)) };
                    }
                },
                Op.IsNan => {
                    const bits = th.regs[ops[2]].bits;
                    const is_nan = std.math.isNan(@as(f32, @bitCast(@as(u32, @truncate(bits)))));
                    th.regs[ops[1]] = .{ .bits = @intFromBool(is_nan) };
                },
                Op.LogicalOr => th.regs[ops[1]] = .{ .bits = @intFromBool(th.regs[ops[2]].bits != 0 or th.regs[ops[3]].bits != 0) },
                Op.LogicalAnd => th.regs[ops[1]] = .{ .bits = @intFromBool(th.regs[ops[2]].bits != 0 and th.regs[ops[3]].bits != 0) },
                Op.LogicalNot => th.regs[ops[1]] = .{ .bits = @intFromBool(th.regs[ops[2]].bits == 0) },
                Op.LogicalNotEqual => th.regs[ops[1]] = .{ .bits = @intFromBool((th.regs[ops[2]].bits != 0) != (th.regs[ops[3]].bits != 0)) },
                Op.Select => th.regs[ops[1]] = if (th.regs[ops[2]].bits != 0) th.regs[ops[3]] else th.regs[ops[4]],
                Op.IEqual, Op.INotEqual, Op.ULessThan, Op.UGreaterThan, Op.SLessThan, Op.SLessThanEqual, Op.SGreaterThan, Op.SGreaterThanEqual => {
                    const a = th.regs[ops[2]].bits;
                    const b = th.regs[ops[3]].bits;
                    const is64 = a > 0xFFFFFFFF or b > 0xFFFFFFFF;
                    const sa: i64 = if (is64) @bitCast(a) else @as(i64, @as(i32, @bitCast(@as(u32, @truncate(a)))));
                    const sb: i64 = if (is64) @bitCast(b) else @as(i64, @as(i32, @bitCast(@as(u32, @truncate(b)))));
                    const res: bool = switch (inst.op) {
                        Op.IEqual => a == b,
                        Op.INotEqual => a != b,
                        Op.ULessThan => a < b,
                        Op.UGreaterThan => a > b,
                        Op.SLessThan => sa < sb,
                        Op.SLessThanEqual => sa <= sb,
                        Op.SGreaterThan => sa > sb,
                        Op.SGreaterThanEqual => sa >= sb,
                        else => false,
                    };
                    th.regs[ops[1]] = .{ .bits = @intFromBool(res) };
                },
                Op.FOrdEqual, Op.FUnordNotEqual, Op.FOrdLessThan, Op.FOrdLessThanEqual, Op.FOrdGreaterThan, Op.FOrdGreaterThanEqual => {
                    // Determine width from operand storage (f64 values occupy >32 bits unless exact 0.0/-0.0, check module types if needed).
                    const is64 = self.valIsF64(ops[2]);
                    const a: f64 = if (is64) @bitCast(th.regs[ops[2]].bits) else @as(f32, @bitCast(@as(u32, @truncate(th.regs[ops[2]].bits))));
                    const b: f64 = if (is64) @bitCast(th.regs[ops[3]].bits) else @as(f32, @bitCast(@as(u32, @truncate(th.regs[ops[3]].bits))));
                    const res: bool = switch (inst.op) {
                        Op.FOrdEqual => a == b,
                        Op.FUnordNotEqual => a != b,
                        Op.FOrdLessThan => a < b,
                        Op.FOrdLessThanEqual => a <= b,
                        Op.FOrdGreaterThan => a > b,
                        Op.FOrdGreaterThanEqual => a >= b,
                        else => false,
                    };
                    th.regs[ops[1]] = .{ .bits = @intFromBool(res) };
                },
                Op.AtomicIAdd, Op.AtomicISub, Op.AtomicSMin, Op.AtomicSMax, Op.AtomicExchange => {
                    const ptr = th.regs[ops[2]].ptr;
                    const old = self.readMem(ptr, ops[0], th.lid, th.gid, wid, groups, push_bytes, wg_mem, th.locals.items);
                    const v: i32 = @bitCast(@as(u32, @truncate(th.regs[ops[5]].bits)));
                    const ov: i32 = @bitCast(@as(u32, @truncate(old.bits)));
                    const nv: i32 = switch (inst.op) {
                        Op.AtomicIAdd => ov +% v,
                        Op.AtomicISub => ov -% v,
                        Op.AtomicSMin => @min(ov, v),
                        Op.AtomicSMax => @max(ov, v),
                        Op.AtomicExchange => v,
                        else => ov,
                    };
                    self.writeMem(ptr, .{ .bits = @as(u32, @bitCast(nv)) }, ops[0], wg_mem, th.locals.items);
                    th.regs[ops[1]] = old;
                },
                Op.AtomicCompareExchange => {
                    const ptr = th.regs[ops[2]].ptr;
                    const old = self.readMem(ptr, ops[0], th.lid, th.gid, wid, groups, push_bytes, wg_mem, th.locals.items);
                    const val = th.regs[ops[6]].bits;
                    const cmp = th.regs[ops[7]].bits;
                    if (@as(u32, @truncate(old.bits)) == @as(u32, @truncate(cmp))) {
                        self.writeMem(ptr, .{ .bits = val }, ops[0], wg_mem, th.locals.items);
                    }
                    th.regs[ops[1]] = old;
                },
                Op.ExtInst => {
                    const res_ty = ops[0];
                    const res_id = ops[1];
                    const ext_op = ops[3];
                    switch (self.types[res_ty]) {
                        .int_t => {
                            const x: i32 = @bitCast(@as(u32, @truncate(th.regs[ops[4]].bits)));
                            const r: i32 = switch (ext_op) {
                                Glsl.SAbs => if (x == std.math.minInt(i32)) x else @intCast(@abs(x)),
                                Glsl.SMin => @min(x, @as(i32, @bitCast(@as(u32, @truncate(th.regs[ops[5]].bits))))),
                                Glsl.SMax => @max(x, @as(i32, @bitCast(@as(u32, @truncate(th.regs[ops[5]].bits))))),
                                else => 0,
                            };
                            th.regs[res_id] = .{ .bits = @as(u32, @bitCast(r)) };
                        },
                        .float_t => |ft| if (ft.bits == 64) {
                            const x: f64 = @bitCast(th.regs[ops[4]].bits);
                            const y: f64 = if (ops.len > 5) @bitCast(th.regs[ops[5]].bits) else 0;
                            const z: f64 = if (ops.len > 6) @bitCast(th.regs[ops[6]].bits) else 0;
                            const r: f64 = switch (ext_op) {
                                Glsl.Trunc => @trunc(x),
                                Glsl.FAbs => @abs(x),
                                Glsl.Floor => @floor(x),
                                Glsl.Ceil => @ceil(x),
                                Glsl.Sqrt => @sqrt(x),
                                Glsl.FMin => @min(x, y),
                                Glsl.FMax => @max(x, y),
                                Glsl.Fma => @mulAdd(f64, x, y, z),
                                else => 0,
                            };
                            th.regs[res_id] = .{ .bits = @bitCast(r) };
                        } else {
                            const x: f32 = @bitCast(@as(u32, @truncate(th.regs[ops[4]].bits)));
                            const y: f32 = if (ops.len > 5) @bitCast(@as(u32, @truncate(th.regs[ops[5]].bits))) else 0;
                            const z: f32 = if (ops.len > 6) @bitCast(@as(u32, @truncate(th.regs[ops[6]].bits))) else 0;
                            const r: f32 = switch (ext_op) {
                                Glsl.Trunc => @trunc(x),
                                Glsl.FAbs => @abs(x),
                                Glsl.Floor => @floor(x),
                                Glsl.Ceil => @ceil(x),
                                Glsl.Sin => @sin(x),
                                Glsl.Cos => @cos(x),
                                Glsl.Tan => @tan(x),
                                Glsl.Asin => std.math.asin(x),
                                Glsl.Acos => std.math.acos(x),
                                Glsl.Atan => std.math.atan(x),
                                Glsl.Sinh => std.math.sinh(x),
                                Glsl.Cosh => std.math.cosh(x),
                                Glsl.Tanh => std.math.tanh(x),
                                Glsl.Atan2 => std.math.atan2(x, y),
                                Glsl.Pow => std.math.pow(f32, x, y),
                                Glsl.Exp => @exp(x),
                                Glsl.Exp2 => @exp2(x),
                                Glsl.Log => @log(x),
                                Glsl.Log2 => @log2(x),
                                Glsl.Sqrt => @sqrt(x),
                                Glsl.FMin => @min(x, y),
                                Glsl.FMax => @max(x, y),
                                Glsl.Fma => @mulAdd(f32, x, y, z),
                                else => 0,
                            };
                            th.regs[res_id] = .{ .bits = @as(u32, @bitCast(r)) };
                        },
                        else => {},
                    }
                },
                else => return error.UnsupportedSpirvOp,
            }
        }
        th.done = true;
    }

    fn valIsF64(self: *const Module, id: u32) bool {
        // Check if any float64 type exists in the module (kernels use uniform element precision).
        _ = id;
        for (self.types) |t| {
            if (t == .float_t and t.float_t.bits == 64) return true;
        }
        return false;
    }
};
