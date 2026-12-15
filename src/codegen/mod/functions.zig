//! One function specialization: signature, parameters (copied when
//! rebound), body, the fall-off guard, and the Zig names of parameter,
//! return and declared types.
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
const emitMainInvoke = Codegen.emitMainInvoke;
const typeOf = Codegen.typeOf;
const nodeIsBoxedInt = Codegen.nodeIsBoxedInt;
const typeIsBoxedInt = Codegen.typeIsBoxedInt;
const isXattr = Codegen.isXattr;
const classVarOwner = Codegen.classVarOwner;
const frameFuncs = Codegen.frameFuncs;
const bodyDivides = Codegen.bodyDivides;
const stmtDivides = Codegen.stmtDivides;
const exprDivides = Codegen.exprDivides;
const displayName = Codegen.displayName;
const classDefinesDunder = Codegen.classDefinesDunder;
const isKnownAttr = Codegen.isKnownAttr;
const binMixedFloat = Codegen.binMixedFloat;
const emit = Codegen.emit;
const programUsesAlloc = Codegen.programUsesAlloc;
const bodyHasList = Codegen.bodyHasList;
const nodeHasList = Codegen.nodeHasList;
const emitClassStruct = Codegen.emitClassStruct;
const emitMethod = Codegen.emitMethod;
const emitPolyBox = Codegen.emitPolyBox;
const emitPolyUnions = Codegen.emitPolyUnions;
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
const emitEvalTable = Codegen.emitEvalTable;
const evalParamOk = Codegen.evalParamOk;
const evalRetOk = Codegen.evalRetOk;
const collectStrings = Codegen.collectStrings;
const programCallsNamed = Codegen.programCallsNamed;
const programUsesEval = Codegen.programUsesEval;
const programUsesMpProcess = Codegen.programUsesMpProcess;
const programUsesThreading = Codegen.programUsesThreading;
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

pub fn emitInstance(self: *Codegen, inst: mono.Instance) CodegenError!void {
    if (std.mem.eql(u8, inst.mangled_name, "__zy_dead")) return;
    // Los alias de nombre son por función: Python tiene ámbito de función,
    // no de bloque.
    self.name_alias.clearRetainingCapacity();
    // Las celdas son por función: lo que una capture por referencia no
    // dice nada de la siguiente.
    self.addr_taken.clearRetainingCapacity();
    self.narrowed.clearRetainingCapacity();
    self.cur_params = inst.params;
    self.cur_body = inst.body;
    // Generator functions lower to a resumable state-machine struct plus an
    // init function, instead of an ordinary function.
    // (Only a function with `yield`: one that returns an iterator it got
    // elsewhere, `return iter(xs)`, is an ordinary function.)
    // (`return other_gen(...)`, with no `yield` of its own, returns that
    // generator: an ordinary function.)
    if (isGeneratorFn(self, inst)) {
        return gen.emitGenerator(self, inst);
    }
    const saved_spmd = self.spmd_fn_body;
    self.spmd_fn_body = inst.body;
    defer self.spmd_fn_body = saved_spmd;
    // Una función que declara un símbolo C se emite como la llamada a ese
    // símbolo, no como su cuerpo Python: el cuerpo es lo que ejecuta
    // Python, aquí sobra.
    if (self.m.funcs.get(inst.base_name)) |fnode| {
        if (fnode.kind == .function_def) {
            if (externSymbol(fnode.data.function_def)) |sym| {
                return emitExternFn(self, inst, sym);
            }
            if (mono.Monomorphizer.exportSymbol(fnode.data.function_def)) |sym| {
                try emitExportWrapper(self, inst, sym);
            }
        }
    }
    // (Only the specialization named `main`: Zig's own entry has that name;
    // another one, `main(argv)` with a list, keeps its own.)
    var name = if (std.mem.eql(u8, inst.mangled_name, "main")) "mainImpl" else inst.mangled_name;
    if (self.fast_funcs != null and self.fast_funcs.?.contains(inst.mangled_name)) {
        try fastint.emitCloneAndWrapper(self, inst);
        // Y el clon sin comprobaciones, para las llamadas que el análisis
        // de rango demuestra que no desbordan (stmt.zig `boundedCallOk`).
        if (fastint.boundedCandidate(inst)) try fastint.emitBounded(self, inst);
        name = try std.fmt.allocPrint(self.arena, "{s}" ++ fastint.slow_suffix, .{inst.mangled_name});
    } else if (self.fast_u64_funcs != null and self.fast_u64_funcs.?.contains(inst.mangled_name)) {
        const need_slow = try fastu64.emitCloneAndWrapper(self, inst);
        if (!need_slow) return;
        name = try std.fmt.allocPrint(self.arena, "{s}" ++ fastu64.slow_suffix, .{inst.mangled_name});
    } else if (self.fast_ba_funcs != null and self.fast_ba_funcs.?.contains(inst.mangled_name)) {
        try fastba.emitCloneAndWrapper(self, inst);
        name = try std.fmt.allocPrint(self.arena, "{s}" ++ fastba.slow_suffix, .{inst.mangled_name});
    }
    // `@noalias` (C's `restrict`): the function under its own name is a
    // wrapper with the same parameters that passes each promised `Ptr` as
    // its address to `__na_<name>`, whose parameters are `noalias`.
    const na_body = noaliasFn(self, inst);
    if (na_body) {
        try emitNoaliasWrapper(self, inst, name);
        name = try std.fmt.allocPrint(self.arena, "__na_{s}", .{name});
    }
    try self.w("fn {s}(", .{name});
    // Python parameters are ordinary locals and may be rebound (`n -= 1`),
    // but Zig parameters are immutable: a rebound parameter is received
    // as `<name>__arg` and copied into a mutable local of the Python name.
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const tn = try self.paramTypeName(p.ty);
        // A class passed as a value (`make(B, 2)`): the specialization is
        // already per class, so the parameter is the struct type itself.
        if (p.ty.kind == .instance and p.ty.is_class_ref) {
            try self.w("comptime {s}: type", .{try self.sanitizeIdent(p.name)});
            continue;
        }
        // `n: Static[int]` (`zython.lowlevel`): known when compiling; each
        // value gets its own instance of the function.
        if (isStaticParam(fparamsOf(self, inst.base_name), p.name)) {
            try self.w("comptime {s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
            continue;
        }
        if (paramRebound(inst.body, p.name) or noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) != null) {
            try self.w("{s}__arg: {s}", .{ p.name, tn });
        } else if (na_body) if (noaliasPtr(self, inst, p)) |elem| {
            // `@noalias`: the address itself, as a `noalias` parameter
            // (LLVM then knows no other one reaches that memory); the `Ptr`
            // is made from it first thing in the body.
            try self.w("noalias __na_{s}: ?[*]{s}", .{ p.name, elem });
        } else {
            try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
        } else {
            try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
        }
    }
    const ret_name = try self.retTypeName(inst.ret);
    // Exception-returning functions get a `__zy_RErr!T` return type.
    const can_raise = exceptions.funcRaises(self, inst.mangled_name);
    const saved_can_raise = self.cur_can_raise;
    self.cur_can_raise = can_raise;
    defer self.cur_can_raise = saved_can_raise;
    const saved_live = self.cur_exc_live;
    self.cur_exc_live = exceptions.isExcLive(self, inst.mangled_name);
    defer self.cur_exc_live = saved_live;
    // `@section(".x")` (`bare.boot`): the function goes in that section.
    const lsec: []const u8 = if (self.m.funcs.get(inst.base_name)) |fnode| (if (fnode.data.function_def.link_section) |ls| try std.fmt.allocPrint(self.arena, " linksection(\"{s}\")", .{ls}) else "") else "";
    if (can_raise) {
        try self.w("){s} __zy_RErr!{s} {{\n", .{ lsec, ret_name });
    } else {
        try self.w("){s} {s} {{\n", .{ lsec, ret_name });
    }


    const saved_ret_ty = self.cur_ret_type;
    self.cur_ret_type = inst.ret;
    defer self.cur_ret_type = saved_ret_ty;

    self.indent = 1;
    // El presupuesto de ramas de tiempo de compilación de Zig: el generado
    // se apoya mucho en `comptime` (los tipos de los contenedores, las
    // conversiones), y una función larga agota el límite por defecto de mil.
    // Subirlo no cambia nada en ejecución; solo deja que el compilador
    // termine de mirar.
    try self.writeIndent();
    try self.ws("@setEvalBranchQuota(1000000);\n");
    if (na_body) for (inst.params) |p| if (!paramRebound(inst.body, p.name) and noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) == null) if (noaliasPtr(self, inst, p) != null) {
        try self.writeIndent();
        try self.w("const {s} = {s}{{ .p = __na_{s} }};\n", .{ try self.sanitizeIdent(p.name), try self.paramTypeName(p.ty), p.name });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
    };
    // `--safe`: Zig's runtime checks in this function, whatever the mode.
    if (self.m.funcs.get(inst.base_name)) |fnode| if (@import("../mod.zig").safeFile(fnode.file)) {
        try self.writeIndent();
        try self.ws("@setRuntimeSafety(true);\n");
    };
    // Traceback frame: only functions that can raise (an exception has to
    // travel through them) keep one.
    // Functions that divide can raise ZeroDivisionError even when they are
    // not error-returning, so they carry a frame too.
    // `ZY_ALL_FRAMES=1` se la pone a todas. El perfilador de memoria
    // atribuye cada reserva al marco que la pidió, así que sin marco las
    // reservas de una función suben a la primera que sí lo tenga y se
    // mezclan. Cuesta un push/pop por llamada, así que solo se activa a
    // mano para medir.
    // The wrapper of a built-in taken as a value keeps none: CPython shows
    // no frame for a C function. Nor do the functions that import a module
    // named when it runs (modules/mod.zig `importTable`): CPython leaves
    // importlib's frames out.
    const has_frame = __mod_vars.all_frames or (!@import("../../desugar/classes.zig").isBuiltinWrapper(inst.base_name) and
        !std.mem.startsWith(u8, inst.base_name, "__zy_import_") and
        (can_raise or self.bodyDivides(inst.body) or @import("../classes.zig").bodyMayFailWith(inst.body, false) or
        (try self.frameFuncs()).contains(inst.mangled_name)));
    const saved_frame = self.cur_has_frame;
    self.cur_has_frame = has_frame;
    defer self.cur_has_frame = saved_frame;
    // Una función de un módulo importado: sus excepciones y su marco
    // llevan el fichero del módulo, no el del programa.
    const mod_file: ?[]const u8 = if (inst.body.len > 0) ast.fileOf(inst.body[0]) else null;
    const saved_src = self.src_file;
    if (mod_file) |mf| self.src_file = mf;
    defer self.src_file = saved_src;
    const saved_line_var = self.cur_line_var;
    self.cur_line_var = null;
    defer self.cur_line_var = saved_line_var;
    if (has_frame) {
        try self.emitFramePush(ast.displayName(inst.base_name), mod_file);
        try self.writeIndent();
        try self.ws("defer __zy_pop();\n");
        if (exceptions.recursionChecked(self, inst.base_name, inst.mangled_name, inst.body)) {
            try self.writeIndent();
            try self.ws("if (@as(i64, @intCast(__zy_depth)) > __zy_rec_limit) return __zy_raise(__ZY_RECURSION_ERROR, \"maximum recursion depth exceeded\");\n");
        }
    }
    for (inst.params) |p| {
        if (!paramRebound(inst.body, p.name) and noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) == null) continue;
        // Bound again with another type: the variable's (mono's
        // paramVarType), the argument converted to it.
        if (paramRebound(inst.body, p.name)) if (self.m.paramVarType(inst.body, p.name, p.ty)) |vt| {
            const vtn = try self.declTypeName(vt, null);
            if (try paramCell(self, inst.body, p.name, vtn, p.name)) continue;
            try self.writeIndent();
            try self.w("var {s}: {s} = __zy_conv_as({s}, {s}__arg);\n", .{ try self.sanitizeIdent(p.name), vtn, vtn, p.name });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
            continue;
        };
        const tn = try self.paramTypeName(p.ty);
        // A boxed int is mutated in place by `+=`/`-=`, so take our own
        // copy of a big value rather than aliasing the caller's buffer.
        const own = if (typeIsBoxedInt(p.ty)) ".own()" else "";
        if (try paramCell(self, inst.body, p.name, tn, p.name)) continue;
        try self.writeIndent();
        if (std.mem.eql(u8, tn, "anytype")) {
            try self.w("var {s} = {s}__arg{s};\n", .{ try self.sanitizeIdent(p.name), p.name, own });
        } else try self.w("var {s}: {s} = {s}__arg{s};\n", .{ try self.sanitizeIdent(p.name), tn, p.name, own });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        try ownedIntParamFree(self, inst.body, p.name, own.len != 0);
    }
    var scope = Scope.init(self.arena);
    for (inst.params) |p| {
        const vt = if (paramRebound(inst.body, p.name)) self.m.paramVarType(inst.body, p.name, p.ty) orelse p.ty else p.ty;
        try scope.put(p.name, vt);
    }
    try self.putDeclaredGlobals(inst.body, &scope);
    try emitNoneDefaults(self, fparamsOf(self, inst.base_name), inst.params, inst.body, &scope);
    // Discard unused parameters to avoid Zig "unused parameter" errors.
    for (inst.params) |p| {
        if (!self.blockUsesName(inst.body, p.name)) {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        } else if (!paramRebound(inst.body, p.name) and noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) == null) {
            // Un parámetro puede usarse solo en código que el tipo descarta
            // al compilar (`if y is None` con `y` un int, `isinstance(x,
            // list) or ...` con `x` un str): `_ = &p` vale se use o no.
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        }
    }

    // Function-wide i128 accumulator promotion is disabled: it cannot
    // prove the absence of overflow (`r = r * b % m` silently wrapped, and
    // a long `+=` loop panicked where Python grows the int). Accumulators
    // stay exact ZyInts (updated in place by `iadd`/`isub`) and are only
    // held in an i128 register inside a native range-loop version whose
    // guard proves the updates cannot overflow (stmt.zig uncheckedAccs).
    var accs = std.StringHashMap(void).init(self.arena);
    const saved_accs = self.i128_accs;
    self.i128_accs = &accs;
    defer self.i128_accs = saved_accs;

    var u64v = std.StringHashMap(void).init(self.arena);
    if (!__mod_vars.debug_hooks) try fastu64.collectU64Locals(self, inst.body, &scope, &u64v);
    const saved_u64v = self.u64_vars;
    self.u64_vars = &u64v;
    defer self.u64_vars = saved_u64v;

    // Exclude parameters, declared globals, module globals, and closure-captured
    // variables from local list/set unboxing; also skip inside generators and
    // debug builds where locals live in typed state structs / inspector views.
    var unbox_excl = std.StringHashMap(void).init(self.arena);
    {
        var sit = scope.vars.keyIterator();
        while (sit.next()) |k| try unbox_excl.put(k.*, {});
        if (self.zig_globals) |zg| {
            var git = zg.keyIterator();
            while (git.next()) |k| try unbox_excl.put(k.*, {});
        }
        var ait = self.addr_taken.keyIterator();
        while (ait.next()) |k| try unbox_excl.put(k.*, {});
    }

    // Detect `list` locals that can store native i64 elements (unboxing).
    var nlists = std.StringHashMap(void).init(self.arena);
    if (self.cur_gen_fields == null and !__mod_vars.debug_hooks) {
        unbox.collectNativeIntLists(self.arena, self.store, inst.body, &unbox_excl, &nlists);
    }
    const saved_nlists = self.native_int_lists;
    self.native_int_lists = &nlists;
    defer self.native_int_lists = saved_nlists;

    // Detect `set` locals that can store native i64 elements (unboxing).
    var nsets = std.StringHashMap(void).init(self.arena);
    if (self.cur_gen_fields == null and !__mod_vars.debug_hooks) {
        unbox.collectNativeIntSets(self.arena, self.store, inst.body, &unbox_excl, &nsets);
    }
    const saved_nsets = self.native_int_sets;
    self.native_int_sets = &nsets;
    defer self.native_int_sets = saved_nsets;

    var fn_frees = std.StringHashMap(bool).init(self.arena);
    // (This function's own: one emitted meanwhile never touches them.)
    const saved_mv = self.int_moved_flags;
    self.int_moved_flags = .empty;
    defer self.int_moved_flags = saved_mv;
    const saved_bf = self.block_free_nodes;
    self.block_free_nodes = .empty;
    defer self.block_free_nodes = saved_bf;
    const saved_ef = self.err_free_names;
    self.err_free_names = .empty;
    defer self.err_free_names = saved_ef;
    try stmts.collectFnLocalFrees(self, inst.body, &fn_frees);
    const saved_fn_frees = self.fn_free_names;
    self.fn_free_names = &fn_frees;
    defer self.fn_free_names = saved_fn_frees;

    var str_caps = std.StringHashMap(void).init(self.arena);
    try @import("../strbuild.zig").collect(self, inst.body, &str_caps);
    try @import("../strbuild.zig").emitDecls(self, &str_caps);
    const saved_str_caps = self.str_caps;
    self.str_caps = &str_caps;
    defer self.str_caps = saved_str_caps;

    try stmts.markLateBound(self, inst.body);
    // (A function's body, wherever it is written: its names are its own.)
    const saved_in_module = self.in_module_code;
    self.in_module_code = false;
    defer self.in_module_code = saved_in_module;
    try self.emitBlock(inst.body, &scope);
    try self.emitFallOffGuard(inst.body, inst.ret);
    self.indent = 0;
    try self.ws("}\n");
}

/// A value-returning body ending in `try`/`except` whose branches all
/// return is lowered to runtime-flag control flow that Zig cannot prove
/// always returns ("function implicitly returns"). Close it with a panic
/// that is unreachable when the Python function always returns.
pub fn emitFallOffGuard(self: *Codegen, body: []*Node, ret: *Type) CodegenError!void {
    if (ret.kind == .void or ret.kind == .unknown or ret.kind == .none) return;
    // Caer por el final es `return None` (mono: `fallOffRet`).
    if ((ret.kind == .optional or ret.kind == .dynamic) and !@import("../../mono/instances.zig").blockAlwaysExits(body)) {
        try self.writeIndent();
        try self.ws(if (ret.kind == .optional) "return null;\n" else "return .none;\n");
        return;
    }
    if (!endsInFlagged(body)) return;
    try self.writeIndent();
    try self.ws("@panic(\"internal error: function fell off the end\");\n");
}

/// The body ends (on some branch of a final `if`/`else`) in a `try` or a
/// `with`, whose exits Zig cannot follow.
fn endsInFlagged(body: []*Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .try_stmt, .with_stmt => true,
        .if_stmt => endsInFlagged(last.data.if_stmt.then_body) or
            (if (last.data.if_stmt.else_body) |eb| endsInFlagged(eb) else false),
        else => false,
    };
}

/// True when the body rebinds `name` (plain, augmented, chained or tuple
/// assignment, a `for` target, or a walrus), searching nested blocks.
/// Nested `def`/`lambda` bodies are separate scopes and are not searched.
/// ¿Hay un `if isinstance(name, ...)` en el cuerpo? La especialización
/// decide la condición (static_none) y puede dejar `name` sin usar.
pub fn isinstanceTested(body: []*Node, name: []const u8) bool {
    for (body) |s| {
        if (s.kind != .if_stmt) continue;
        const i = s.data.if_stmt;
        const c = i.cond;
        if (c.kind == .call and c.data.call.callee.kind == .identifier and
            std.mem.eql(u8, c.data.call.callee.data.identifier.name, "isinstance") and
            c.data.call.args.len == 2 and c.data.call.args[0].kind == .identifier and
            std.mem.eql(u8, c.data.call.args[0].data.identifier.name, name)) return true;
        if (isinstanceTested(i.then_body, name)) return true;
        if (i.else_body) |eb| if (isinstanceTested(eb, name)) return true;
    }
    return false;
}

/// A parameter whose default came from an `if p is None: p = <expr>` guard
/// (desugar mutableDefault) that may still hold None at run time (a dynamic
/// argument): the default it takes then. Null otherwise.
pub fn noneDefaultOf(fparams: []const ast.Param, name: []const u8, ty: *const types.Type, body: []*Node, self: anytype) ?*Node {
    if (ty.kind != .dynamic) return null;
    for (fparams) |fp| if (std.mem.eql(u8, fp.name, name)) {
        if (!fp.none_default) return null;
        if (!self.blockUsesName(body, name)) return null;
        return fp.default;
    };
    return null;
}

/// After the prologue: a dynamic `None` argument takes the parameter's default.
pub fn emitNoneDefaults(self: anytype, fparams: []const ast.Param, params: anytype, body: []*Node, scope: anytype) !void {
    for (params) |p| {
        const d = noneDefaultOf(fparams, p.name, p.ty, body, self) orelse continue;
        try self.writeIndent();
        try self.w("if ({s} == .none) {s} = ZyAny.from(", .{ try self.sanitizeIdent(p.name), try self.sanitizeIdent(p.name) });
        try self.emitExpr(d, scope);
        try self.ws(");\n");
    }
}

/// Whether the function binds parameter `name` again: anything its body
/// binds (`ast.bindsName`), or a nested def that declares it `nonlocal`.
pub fn paramRebound(body: []*Node, name: []const u8) bool {
    return ast.bindsName(body, name) or NonlocalScan.nested(body, name);
}

/// `paramRebound` for every name at once: what `body` binds again
/// (`ast.bindsName`) and what a nested def declares `nonlocal`, into `out`.
pub fn reboundNames(body: []*Node, out: *std.StringHashMap(void)) !void {
    const B = struct {
        fn put(o: *std.StringHashMap(void), v: []const u8) void {
            o.put(v, {}) catch {};
        }
    };
    for (body) |st| ast.forEachBound(st, out, B.put);
    try NonlocalScan.collectNested(body, out);
}

/// A nested def of `body` (in any of its blocks) declares `name`
/// `nonlocal`: it binds the variable again, from the closure, so the
/// variable lives in a cell the closure shares.
pub fn nestedNonlocal(body: []*Node, name: []const u8) bool {
    return NonlocalScan.nested(body, name);
}

/// The walk of `nestedNonlocal`: `declares` in a nested def's own body,
/// `nested` over the blocks of the function around it.
const NonlocalScan = struct {
    fn declares(b: []*Node, n: []const u8) bool {
        for (b) |st| switch (st.kind) {
            .nonlocal_stmt => for (st.data.nonlocal_stmt.names) |x| {
                if (std.mem.eql(u8, x, n)) return true;
            },
            .function_def, .class_def => {},
            else => if (inBlocks(st, n, declares)) return true,
        };
        return false;
    }
    fn nested(b: []*Node, n: []const u8) bool {
        for (b) |st| switch (st.kind) {
            .function_def => if (declares(st.data.function_def.body, n)) return true,
            .class_def => {},
            else => if (inBlocks(st, n, nested)) return true,
        };
        return false;
    }
    /// `declares`/`nested` for every name: the names into `out`.
    fn collectDeclares(b: []*Node, out: *std.StringHashMap(void)) std.mem.Allocator.Error!void {
        for (b) |st| switch (st.kind) {
            .nonlocal_stmt => for (st.data.nonlocal_stmt.names) |x| try out.put(x, {}),
            .function_def, .class_def => {},
            else => try eachBlock(st, out, collectDeclares),
        };
    }
    fn collectNested(b: []*Node, out: *std.StringHashMap(void)) std.mem.Allocator.Error!void {
        for (b) |st| switch (st.kind) {
            .function_def => try collectDeclares(st.data.function_def.body, out),
            .class_def => {},
            else => try eachBlock(st, out, collectNested),
        };
    }
    /// The blocks of statement `st` (those `inBlocks` looks in), each to `f`.
    fn eachBlock(st: *Node, out: *std.StringHashMap(void), comptime f: fn ([]*Node, *std.StringHashMap(void)) std.mem.Allocator.Error!void) std.mem.Allocator.Error!void {
        switch (st.kind) {
            .if_stmt => {
                try f(st.data.if_stmt.then_body, out);
                if (st.data.if_stmt.else_body) |eb| try f(eb, out);
            },
            .while_stmt => {
                try f(st.data.while_stmt.body, out);
                if (st.data.while_stmt.orelse_body) |ob| try f(ob, out);
            },
            .for_stmt => {
                try f(st.data.for_stmt.body, out);
                if (st.data.for_stmt.orelse_body) |ob| try f(ob, out);
            },
            .with_stmt => try f(st.data.with_stmt.body, out),
            .try_stmt => {
                const t = st.data.try_stmt;
                try f(t.body, out);
                for (t.handlers) |h| try f(h.body, out);
                if (t.except_body) |eb| try f(eb, out);
                if (t.orelse_body) |ob| try f(ob, out);
                if (t.finally_body) |fb| try f(fb, out);
            },
            .match_stmt => for (st.data.match_stmt.cases) |c| try f(c.body, out),
            else => {},
        }
    }
    fn inBlocks(st: *Node, n: []const u8, comptime f: fn ([]*Node, []const u8) bool) bool {
        switch (st.kind) {
            .if_stmt => {
                if (f(st.data.if_stmt.then_body, n)) return true;
                if (st.data.if_stmt.else_body) |eb| return f(eb, n);
            },
            .while_stmt => {
                if (f(st.data.while_stmt.body, n)) return true;
                if (st.data.while_stmt.orelse_body) |ob| return f(ob, n);
            },
            .for_stmt => {
                if (f(st.data.for_stmt.body, n)) return true;
                if (st.data.for_stmt.orelse_body) |ob| return f(ob, n);
            },
            .with_stmt => return f(st.data.with_stmt.body, n),
            .try_stmt => {
                const t = st.data.try_stmt;
                if (f(t.body, n)) return true;
                for (t.handlers) |h| if (f(h.body, n)) return true;
                if (t.except_body) |eb| if (f(eb, n)) return true;
                if (t.orelse_body) |ob| if (f(ob, n)) return true;
                if (t.finally_body) |fb| return f(fb, n);
            },
            .match_stmt => for (st.data.match_stmt.cases) |c| if (f(c.body, n)) return true,
            else => {},
        }
        return false;
    }
};

/// A Python-int parameter the function starts with its own copy of and
/// only reads (`freshness.ownsBigInt`): its last value is freed on the way
/// out, unless it is given back (`return x`).
pub fn ownedIntParamFree(self: *Codegen, body: []*Node, name: []const u8, copied: bool) CodegenError!void {
    if (!copied or !paramRebound(body, name)) return;
    const fr = @import("../stmt/freshness.zig");
    if (fr.leavesAsIs(body, name) or !fr.ownsBigInt(self, name)) return;
    try self.writeIndent();
    try self.w("defer __zy_free_value({s});\n", .{try self.sanitizeIdent(name)});
}

/// A parameter a nested def declares `nonlocal` (`nestedNonlocal`), or one
/// that is late bound (`markLateBound`): its variable is a cell made from
/// the argument, which the closure captures by reference and every read of
/// it goes through (`addr_taken`). True when it emitted it.
pub fn paramCell(self: *Codegen, body: []*Node, name: []const u8, tn: []const u8, arg: []const u8) CodegenError!bool {
    if (!nestedNonlocal(body, name)) {
        // Or one a closure reads and the body binds again (late binding).
        var late = std.StringHashMap(void).init(self.arena);
        try @import("../stmt/nested_defs.zig").lateBoundNames(self, body, &late);
        if (!late.contains(name)) return false;
    }
    try self.writeIndent();
    if (std.mem.eql(u8, tn, "anytype")) {
        try self.w("const {s} = __zy_cell({s}__arg);\n", .{ try self.sanitizeIdent(name), arg });
    } else try self.w("const {s} = __zy_cell(@as({s}, __zy_conv_as({s}, {s}__arg)));\n", .{ try self.sanitizeIdent(name), tn, tn, arg });
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{try self.sanitizeIdent(name)});
    try self.addr_taken.put(name, {});
    return true;
}

pub fn retTypeName(self: *Codegen, ret: *Type) ![]const u8 {
    if (ret.kind == .void or ret.kind == .unknown) return "void";
    return noInnerAnytype(self, try types.zigTypeName(self.arena, ret));
}

/// A type with an unresolved part inside (`struct { anytype, anytype }`,
/// from a specialization nothing calls) is not valid Zig syntax even if
/// Zig never analyzes the function: the part becomes `ZyAny`.
fn noInnerAnytype(self: *Codegen, tn: []const u8) ![]const u8 {
    if (std.mem.eql(u8, tn, "anytype") or std.mem.indexOf(u8, tn, "anytype") == null) return tn;
    return std.mem.replaceOwned(u8, self.arena, tn, "anytype", "ZyAny");
}

/// Parameter type name. List parameters are received by value as `ZyList(T)`
/// (a small header over a shared heap buffer), so reads and element mutation
/// observe the same backing storage as the caller.
pub fn paramTypeName(self: *Codegen, ty: *Type) ![]const u8 {
    // A class passed as a value: the struct type itself (`comptime x: type`).
    if (ty.kind == .instance and ty.is_class_ref) return "type";
    // Una lambda se emite en línea como un struct anónimo con `.call`, sin
    // nombre de tipo que poner aquí: el parámetro que la recibe es
    // genérico, y Zig lo especializa para esa lambda.
    if (ty.kind == .closure) {
        if (ty.lambda_node) |ln| {
            const node: *Node = @ptrCast(@alignCast(ln));
            if (node.kind == .lambda_expr) return "anytype";
        }
    }
    return noInnerAnytype(self, try types.zigTypeName(self.arena, ty));
}

/// True when `v` is the bare `self` identifier inside a method whose return
/// type is the class instance by value. Such a return must dereference the
/// `*Self` receiver (`self.*`) to match the value return type.
/// `return self` ya no necesita desreferenciar: una instancia es un puntero
/// y el tipo de retorno también lo es. Sigue haciendo falta para los objetos
/// integrados del runtime, que son valores.
pub fn returnsSelfByValue(self: *Codegen, v: *Node) bool {
    if (self.cur_self_class == null) return false;
    if (v.kind != .identifier) return false;
    if (!std.mem.eql(u8, v.data.identifier.name, "self")) return false;
    const rt = self.cur_ret_type orelse return false;
    if (rt.kind != .instance) return false;
    return std.mem.startsWith(u8, rt.class_name, "__Zy");
}

/// Type name for a mutable declaration. Prefers an explicit annotation,
/// then the inferred type, falling back to a wide default.
pub fn declTypeName(self: *Codegen, vty: *Type, annot: ?[]const u8) ![]const u8 {
    // The type the monomorphizer declared the name with (what the program
    // stores in it, whatever the annotation says); the annotation only
    // where that says nothing.
    const decided = vty.kind != .unknown and !@import("../../mono/types_resolve.zig").typeHasHole(vty);
    if (!decided) if (annot) |an| {
        if (try types.parseAnnotation(self.store, an)) |t| {
            return types.zigTypeName(self.arena, t);
        }
    };
    // A lambda: the struct its emission names (`lambda.zig`, `__ZyClosureN`).
    // A parameter takes any lambda (`paramTypeName`); a variable holds that one.
    if (vty.kind == .closure) return types.zigTypeName(self.arena, vty);
    // The one naming of types (as in signatures); a type nothing ever fixed
    // (code the types rule out) holds any value.
    const tn = try self.paramTypeName(vty);
    return if (std.mem.eql(u8, tn, "anytype")) "ZyAny" else tn;
}

pub fn isStaticParam(params: []const ast.Param, name: []const u8) bool {
    for (params) |p| if (std.mem.eql(u8, p.name, name)) {
        const t = p.type_annot orelse return false;
        return std.mem.startsWith(u8, t, "Static[") or std.mem.indexOf(u8, t, ".Static[") != null or std.mem.indexOf(u8, t, "_lowlevel_Static[") != null;
    };
    return false;
}

fn fparamsOf(self: anytype, base: []const u8) []const ast.Param {
    const f = self.m.funcs.get(base) orelse return &.{};
    return f.data.function_def.params;
}

/// Whether a function specialization is a generator function (its body has
/// a `yield`, and runs as it is gone through): one that returns an iterator
/// it got elsewhere (`return iter(xs)`, `return other_gen()`) is an ordinary
/// function.
pub fn isGeneratorFn(self: *Codegen, inst: anytype) bool {
    if (inst.ret.kind != .generator) return false;
    const fnode = self.m.funcs.get(inst.base_name) orelse return true;
    if (fnode.kind != .function_def) return true;
    return fnode.data.function_def.is_generator or gen.blockHasYield(self, fnode.data.function_def.body);
}


/// A `Ptr[T]` parameter of a `@noalias` function that the promise covers
/// (all of them, or the ones it names): the Zig type of its elements.
fn noaliasPtr(self: *Codegen, inst: mono.Instance, p: anytype) ?[]const u8 {
    const fnode = self.m.funcs.get(inst.base_name) orelse return null;
    if (fnode.kind != .function_def) return null;
    const names = fnode.data.function_def.no_alias orelse return null;
    if (p.ty.kind != .instance or p.ty.elem == null or !std.mem.eql(u8, p.ty.class_name, "__ZyPtr")) return null;
    if (names.len > 0) {
        var hit = false;
        for (names) |nm| if (std.mem.eql(u8, nm, p.name)) {
            hit = true;
        };
        if (!hit) return null;
    }
    if (isStaticParam(fparamsOf(self, inst.base_name), p.name)) return null;
    // (Zig takes `noalias` on the first 32 parameters only: past them the
    // promise is not passed on, which is always correct.)
    for (inst.params, 0..) |q, i| if (std.mem.eql(u8, q.name, p.name)) {
        if (i >= 32) return null;
        break;
    };
    return types.zigTypeName(self.arena, p.ty.elem.?) catch null;
}

/// Whether the function takes its `Ptr` parameters as `noalias` (it is
/// `@noalias` and has one such parameter; not a function of comptime
/// parameters or of the fast-int clones, which keep their usual form).
fn noaliasFn(self: *Codegen, inst: mono.Instance) bool {
    if (self.fast_funcs) |ff| if (ff.contains(inst.mangled_name)) return false;
    var any = false;
    for (inst.params) |p| {
        if (p.ty.kind == .instance and p.ty.is_class_ref) return false;
        if (isStaticParam(fparamsOf(self, inst.base_name), p.name)) return false;
        if (!paramRebound(inst.body, p.name) and noaliasPtr(self, inst, p) != null) any = true;
    }
    return any;
}

/// `fn name(<params>) R { return __na_name(<args>); }`: the `@noalias`
/// function under its own name, for its callers.
fn emitNoaliasWrapper(self: *Codegen, inst: mono.Instance, name: []const u8) CodegenError!void {
    try self.w("inline fn {s}(", .{name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const tn = try self.paramTypeName(p.ty);
        if (paramRebound(inst.body, p.name) or noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) != null) {
            try self.w("{s}__arg: {s}", .{ p.name, tn });
        } else try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    const ret_name = try self.retTypeName(inst.ret);
    if (exceptions.funcRaises(self, inst.mangled_name)) {
        try self.w(") __zy_RErr!{s} {{\n    return __na_{s}(", .{ ret_name, name });
    } else try self.w(") {s} {{\n    return __na_{s}(", .{ ret_name, name });
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        if (paramRebound(inst.body, p.name) or noneDefaultOf(fparamsOf(self, inst.base_name), p.name, p.ty, inst.body, self) != null) {
            try self.w("{s}__arg", .{p.name});
        } else if (noaliasPtr(self, inst, p) != null) {
            try self.w("{s}.p", .{try self.sanitizeIdent(p.name)});
        } else try self.ws(try self.sanitizeIdent(p.name));
    }
    try self.ws(");\n}\n");
}
