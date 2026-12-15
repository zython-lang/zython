// ---- GPU: núcleos de arrays en la GPU (rt_gpu.zig) ----
//
// Se pega en el programa generado. Los árboles de operaciones de arrays
// `float32` de `math` que el compilador sabe llevar a la GPU traen su
// SPIR-V (lo genera `codegen/spirv.zig` al compilar); aquí se despachan con
// Vulkan cuando el array es grande. Diseño y medidas: docs/DISENO_HARDWARE.md
// §4 (E14).
//
// - Sin dependencia al enlazar: `libvulkan` se abre en ejecución. Si no
//   está, o la GPU no tiene lo necesario, todo sigue en la CPU.
// - Sin copias: la memoria del array (páginas del montón propio) se importa
//   (`VK_EXT_external_memory_host`) una vez y se reutiliza; el recolector
//   avisa (`__zy_gpu_forget`) antes de soltar o devolver esas páginas.
// - Seguro: núcleos sin bucles, tramos de 4 M elementos por despacho, cola
//   solo de cálculo y espera con límite (si se pasa, la GPU se desactiva y
//   el trabajo se hace en la CPU).
// - `ZY_GPU=0` la desactiva; `ZY_GPU=1` la usa también con arrays pequeños
//   (pruebas).

const __ZyGpu = struct {
    const enabled = !__zy_is_wasm and @sizeOf(usize) == 8 and
        (@import("builtin").os.tag == .linux or @import("builtin").os.tag == .windows);
    const CHUNK: u32 = 4 << 20;
    const WAIT_NS: u64 = 2_000_000_000;
    /// Por debajo, el lanzamiento (28–93 µs) no compensa.
    var min_n: usize = 1 << 18;
    /// `ZY_GPU=2`: informa de cada despacho (o de por qué no).
    var verbose = false;
    fn note(comptime fmt: []const u8, args: anytype) void {
        if (!verbose) return;
        var buf: [256]u8 = undefined;
        __zy_write_stderr(std.fmt.bufPrint(&buf, "[gpu] " ++ fmt ++ "\n", args) catch return);
    }

    const H = ?*anyopaque;
    const Res = i32;
    const PFN = ?*const fn () callconv(.c) void;

    // ── Estructuras de Vulkan que se usan (las de vulkan_core.h) ─────
    const AppInfo = extern struct { sType: i32 = 0, pNext: ?*const anyopaque = null, pApplicationName: ?[*:0]const u8 = null, applicationVersion: u32 = 0, pEngineName: ?[*:0]const u8 = null, engineVersion: u32 = 0, apiVersion: u32 = 0 };
    const InstInfo = extern struct { sType: i32 = 1, pNext: ?*const anyopaque = null, flags: u32 = 0, pApplicationInfo: ?*const AppInfo = null, enabledLayerCount: u32 = 0, ppEnabledLayerNames: ?*const anyopaque = null, enabledExtensionCount: u32 = 0, ppEnabledExtensionNames: ?*const anyopaque = null };
    const QueueInfo = extern struct { sType: i32 = 2, pNext: ?*const anyopaque = null, flags: u32 = 0, queueFamilyIndex: u32 = 0, queueCount: u32 = 0, pQueuePriorities: ?*const f32 = null };
    const DevInfo = extern struct { sType: i32 = 3, pNext: ?*const anyopaque = null, flags: u32 = 0, queueCreateInfoCount: u32 = 0, pQueueCreateInfos: ?*const QueueInfo = null, enabledLayerCount: u32 = 0, ppEnabledLayerNames: ?*const anyopaque = null, enabledExtensionCount: u32 = 0, ppEnabledExtensionNames: ?*const [*:0]const u8 = null, pEnabledFeatures: ?*const anyopaque = null };
    const Features2 = extern struct { sType: i32 = 1000059000, pNext: ?*anyopaque = null, features: [55]u32 = @splat(0) };
    const BdaFeatures = extern struct { sType: i32 = 1000257000, pNext: ?*anyopaque = null, bufferDeviceAddress: u32 = 0, bufferDeviceAddressCaptureReplay: u32 = 0, bufferDeviceAddressMultiDevice: u32 = 0 };
    const QueueFamily = extern struct { queueFlags: u32 = 0, queueCount: u32 = 0, timestampValidBits: u32 = 0, w: u32 = 0, h: u32 = 0, d: u32 = 0 };
    const PoolInfo = extern struct { sType: i32 = 39, pNext: ?*const anyopaque = null, flags: u32 = 0, queueFamilyIndex: u32 = 0 };
    const CmdAllocInfo = extern struct { sType: i32 = 40, pNext: ?*const anyopaque = null, commandPool: H = null, level: i32 = 0, commandBufferCount: u32 = 0 };
    const FenceInfo = extern struct { sType: i32 = 8, pNext: ?*const anyopaque = null, flags: u32 = 0 };
    const BeginInfo = extern struct { sType: i32 = 42, pNext: ?*const anyopaque = null, flags: u32 = 0, pInheritanceInfo: ?*const anyopaque = null };
    const SubmitInfo = extern struct { sType: i32 = 4, pNext: ?*const anyopaque = null, waitSemaphoreCount: u32 = 0, pWaitSemaphores: ?*const anyopaque = null, pWaitDstStageMask: ?*const anyopaque = null, commandBufferCount: u32 = 0, pCommandBuffers: ?*const H = null, signalSemaphoreCount: u32 = 0, pSignalSemaphores: ?*const anyopaque = null };
    const PushRange = extern struct { stageFlags: u32 = 32, offset: u32 = 0, size: u32 = 0 };
    const LayoutInfo = extern struct { sType: i32 = 30, pNext: ?*const anyopaque = null, flags: u32 = 0, setLayoutCount: u32 = 0, pSetLayouts: ?*const anyopaque = null, pushConstantRangeCount: u32 = 0, pPushConstantRanges: ?*const PushRange = null };
    const ShaderInfo = extern struct { sType: i32 = 16, pNext: ?*const anyopaque = null, flags: u32 = 0, codeSize: usize = 0, pCode: ?[*]const u32 = null };
    const StageInfo = extern struct { sType: i32 = 18, pNext: ?*const anyopaque = null, flags: u32 = 0, stage: u32 = 32, module: H = null, pName: ?[*:0]const u8 = null, pSpecializationInfo: ?*const anyopaque = null };
    const PipeInfo = extern struct { sType: i32 = 29, pNext: ?*const anyopaque = null, flags: u32 = 0, stage: StageInfo = .{}, layout: H = null, basePipelineHandle: H = null, basePipelineIndex: i32 = 0 };
    const HostPtrProps = extern struct { sType: i32 = 1000178001, pNext: ?*anyopaque = null, memoryTypeBits: u32 = 0 };
    const ExtBufInfo = extern struct { sType: i32 = 1000072000, pNext: ?*const anyopaque = null, handleTypes: u32 = 0 };
    const BufInfo = extern struct { sType: i32 = 12, pNext: ?*const anyopaque = null, flags: u32 = 0, size: u64 = 0, usage: u32 = 0, sharingMode: i32 = 0, queueFamilyIndexCount: u32 = 0, pQueueFamilyIndices: ?*const u32 = null };
    const ImportHost = extern struct { sType: i32 = 1000178000, pNext: ?*const anyopaque = null, handleType: u32 = 0, pHostPointer: ?*anyopaque = null };
    const AllocFlags = extern struct { sType: i32 = 1000060000, pNext: ?*const anyopaque = null, flags: u32 = 0, deviceMask: u32 = 0 };
    const AllocInfo = extern struct { sType: i32 = 5, pNext: ?*const anyopaque = null, allocationSize: u64 = 0, memoryTypeIndex: u32 = 0 };
    const BdaInfo = extern struct { sType: i32 = 1000244001, pNext: ?*const anyopaque = null, buffer: H = null };

    const HOST_ALLOC: u32 = 128; // VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT
    const API_1_2: u32 = (1 << 22) | (2 << 12);

    // ── Funciones (cargadas en ejecución) ─────────────────────────
    const F = struct {
        var GetInstanceProcAddr: *const fn (H, [*:0]const u8) callconv(.c) PFN = undefined;
        var CreateInstance: *const fn (*const InstInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var EnumeratePhysicalDevices: *const fn (H, *u32, ?[*]H) callconv(.c) Res = undefined;
        var GetPhysicalDeviceQueueFamilyProperties: *const fn (H, *u32, ?[*]QueueFamily) callconv(.c) void = undefined;
        var CreateDevice: *const fn (H, *const DevInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var GetDeviceProcAddr: *const fn (H, [*:0]const u8) callconv(.c) PFN = undefined;
        var GetDeviceQueue: *const fn (H, u32, u32, *H) callconv(.c) void = undefined;
        var CreateCommandPool: *const fn (H, *const PoolInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var AllocateCommandBuffers: *const fn (H, *const CmdAllocInfo, *H) callconv(.c) Res = undefined;
        var CreateFence: *const fn (H, *const FenceInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var CreatePipelineLayout: *const fn (H, *const LayoutInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var CreateShaderModule: *const fn (H, *const ShaderInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var CreateComputePipelines: *const fn (H, H, u32, *const PipeInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var GetMemoryHostPointerPropertiesEXT: *const fn (H, u32, ?*const anyopaque, *HostPtrProps) callconv(.c) Res = undefined;
        var CreateBuffer: *const fn (H, *const BufInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var DestroyBuffer: *const fn (H, H, ?*const anyopaque) callconv(.c) void = undefined;
        var AllocateMemory: *const fn (H, *const AllocInfo, ?*const anyopaque, *H) callconv(.c) Res = undefined;
        var FreeMemory: *const fn (H, H, ?*const anyopaque) callconv(.c) void = undefined;
        var BindBufferMemory: *const fn (H, H, H, u64) callconv(.c) Res = undefined;
        var GetBufferDeviceAddress: *const fn (H, *const BdaInfo) callconv(.c) u64 = undefined;
        var ResetCommandBuffer: *const fn (H, u32) callconv(.c) Res = undefined;
        var BeginCommandBuffer: *const fn (H, *const BeginInfo) callconv(.c) Res = undefined;
        var CmdBindPipeline: *const fn (H, i32, H) callconv(.c) void = undefined;
        var CmdPushConstants: *const fn (H, H, u32, u32, u32, *const anyopaque) callconv(.c) void = undefined;
        var CmdDispatch: *const fn (H, u32, u32, u32) callconv(.c) void = undefined;
        var EndCommandBuffer: *const fn (H) callconv(.c) Res = undefined;
        var QueueSubmit: *const fn (H, u32, *const SubmitInfo, H) callconv(.c) Res = undefined;
        var WaitForFences: *const fn (H, u32, *const H, u32, u64) callconv(.c) Res = undefined;
        var ResetFences: *const fn (H, u32, *const H) callconv(.c) Res = undefined;
    };

    var state: enum { unknown, on, off } = .unknown;
    var inst: H = null;
    var phys: H = null;
    var dev: H = null;
    var queue: H = null;
    var cmd: H = null;
    var fence: H = null;

    /// Una memoria importada: el tramo del montón, su búfer y su dirección.
    const Imp = struct { lo: usize, len: usize, buf: H, mem: H, gpu: u64 };
    var imports: [64]Imp = undefined;
    var n_imports: usize = 0;
    /// Hay algo importado (el recolector solo mira si hay algo).
    var any_import = false;

    const Pipe = struct { key: usize, layout: H, pipe: H };
    var pipes: [64]Pipe = undefined;
    var n_pipes: usize = 0;

    fn sym(comptime T: type, lib: void, name: [:0]const u8) ?T {
        _ = lib;
        return @ptrCast(F.GetInstanceProcAddr(inst, name) orelse return null);
    }
    fn devSym(comptime T: type, name: [:0]const u8) ?T {
        return @ptrCast(F.GetDeviceProcAddr(dev, name) orelse return null);
    }

    /// Enciende la GPU la primera vez; false si no hay (y ya no se prueba más).
    /// ¿Hace esta GPU f64 lo bastante rápido? Se mide la primera vez que
    /// hace falta: el mismo núcleo de 64 multiplicaciones y sumas por
    /// elemento (sin bucles, ~1 M elementos: pocos ms) en f32 y en f64. Las
    /// GPU de cálculo hacen f64 a la mitad de f32; las de escritorio, a
    /// 1/16–1/64, y ahí la CPU con SIMD gana. `ZY_GPU=1` lo fuerza (pruebas).
    var f64_state: enum { unknown, on, off } = .unknown;
    fn f64Fast() bool {
        switch (f64_state) {
            .on => return true,
            .off => return false,
            .unknown => {},
        }
        f64_state = .off;
        // La decisión se guarda (`~/.cache/zython/gpu-f64`): la próxima vez
        // ni siquiera se arranca Vulkan si f64 no compensa.
        var pbuf: [512]u8 = undefined;
        const path = cachePath(&pbuf);
        if (std.c.getenv("ZY_GPU") == null) if (path) |pth| if (readCache(pth)) |c| {
            if (c == '0') return false;
            if (c == '1') {
                if (!ready()) return false;
                f64_state = .on;
                return true;
            }
        };
        if (!ready()) return false;
        if (min_n == 1) {
            f64_state = .on;
            return true;
        }
        const n: usize = 1 << 20;
        const t32 = benchOne(f32, &__zy_gpu_k_bench32, n) orelse return false;
        const t64 = benchOne(f64, &__zy_gpu_k_bench64, n) orelse return false;
        note("f64: {d} µs, f32: {d} µs", .{ t64 / 1000, t32 / 1000 });
        if (t64 * 2 <= t32 * 5) f64_state = .on;
        if (path) |pth| writeCache(pth, if (f64_state == .on) '1' else '0');
        return f64_state == .on;
    }
    fn cachePath(buf: *[512]u8) ?[:0]const u8 {
        const win = @import("builtin").os.tag == .windows;
        if (std.c.getenv(if (win) "LOCALAPPDATA" else "XDG_CACHE_HOME")) |d|
            return std.fmt.bufPrintZ(buf, "{s}/zython/gpu-f64", .{std.mem.span(d)}) catch null;
        if (win) return null;
        const h = std.c.getenv("HOME") orelse return null;
        return std.fmt.bufPrintZ(buf, "{s}/.cache/zython/gpu-f64", .{std.mem.span(h)}) catch null;
    }
    fn readCache(path: [:0]const u8) ?u8 {
        const f = std.c.fopen(path.ptr, "rb") orelse return null;
        defer _ = std.c.fclose(f);
        var c: [1]u8 = undefined;
        if (std.c.fread(&c, 1, 1, f) != 1) return null;
        return c[0];
    }
    fn writeCache(path: [:0]const u8, v: u8) void {
        // El directorio, si falta (dos niveles: `.cache` y `zython`).
        var dir: [512]u8 = undefined;
        const cut = std.mem.lastIndexOfScalar(u8, path, '/') orelse return;
        const d = std.fmt.bufPrintZ(&dir, "{s}", .{path[0..cut]}) catch return;
        if (std.mem.lastIndexOfScalar(u8, d, '/')) |c2| {
            var up: [512]u8 = undefined;
            const u = std.fmt.bufPrintZ(&up, "{s}", .{d[0..c2]}) catch return;
            _ = std.c.mkdir(u.ptr, 0o755);
        }
        _ = std.c.mkdir(d.ptr, 0o755);
        const f = std.c.fopen(path.ptr, "wb") orelse return;
        defer _ = std.c.fclose(f);
        _ = std.c.fwrite(&[1]u8{v}, 1, 1, f);
    }
    fn benchOne(comptime T: type, spv: []const u32, n: usize) ?u64 {
        // Del montón recogido, como los arrays (así se puede importar).
        const buf = (__zy_gc_atomic.alloc(T, n) catch return null).ptr;
        @memset(buf[0..n], 1);
        const ad = addr(@intFromPtr(buf)) orelse return null;
        const addrs = [2]u64{ ad, ad };
        var best: u64 = std.math.maxInt(u64);
        for (0..3) |_| {
            const t0 = __zy_now_ns(true);
            if (!run(spv, &addrs, &.{}, n)) return null;
            best = @min(best, @as(u64, @intCast(__zy_now_ns(true) - t0)));
        }
        return best;
    }

    /// `ZY_GPU`, leída una vez para todos los backends (Vulkan, CUDA): 0 la
    /// desactiva, 1 la usa también con arrays pequeños, 2 informa.
    var env_done = false;
    var disabled = false;
    var forced = false;
    fn envOnce() bool {
        if (env_done) return true;
        env_done = true;
        if (std.c.getenv("ZY_GPU")) |v| {
            if (v[0] == '0') disabled = true;
            if (v[0] == '1') {
                min_n = 1;
                forced = true;
            }
            if (v[0] == '2') verbose = true;
        }
        return true;
    }

    fn ready() bool {
        if (comptime !enabled) return false;
        switch (state) {
            .on => return true,
            .off => return false,
            .unknown => {},
        }
        state = .off;
        _ = envOnce();
        if (disabled) return false;
        // `ZY_GPU_BACKEND=cuda` (o `cpu`): Vulkan no.
        if (std.c.getenv("ZY_GPU_BACKEND")) |b| if (!std.mem.eql(u8, std.mem.span(b), "vulkan")) return false;
        if (!start()) {
            if (verbose) __zy_write_stderr("[gpu] not available\n");
            return false;
        }
        state = .on;
        return true;
    }

    const is_win = @import("builtin").os.tag == .windows;
    const Win = struct {
        extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetProcAddress(h: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    };
    /// `vkGetInstanceProcAddr` de la biblioteca de Vulkan del sistema.
    fn loadGipa() ?*anyopaque {
        if (comptime is_win) {
            const h = Win.LoadLibraryA("vulkan-1.dll") orelse return null;
            return Win.GetProcAddress(h, "vkGetInstanceProcAddr");
        }
        const h = std.c.dlopen("libvulkan.so.1", .{ .LAZY = true }) orelse return null;
        return std.c.dlsym(h, "vkGetInstanceProcAddr");
    }

    fn start() bool {
        const lib = {};
        F.GetInstanceProcAddr = @ptrCast(loadGipa() orelse return false);
        F.CreateInstance = sym(@TypeOf(F.CreateInstance), lib, "vkCreateInstance") orelse return false;
        const app = AppInfo{ .apiVersion = API_1_2 };
        const ici = InstInfo{ .pApplicationInfo = &app };
        if (F.CreateInstance(&ici, null, &inst) != 0) return false;
        F.EnumeratePhysicalDevices = sym(@TypeOf(F.EnumeratePhysicalDevices), lib, "vkEnumeratePhysicalDevices") orelse return false;
        F.GetPhysicalDeviceQueueFamilyProperties = sym(@TypeOf(F.GetPhysicalDeviceQueueFamilyProperties), lib, "vkGetPhysicalDeviceQueueFamilyProperties") orelse return false;
        F.CreateDevice = sym(@TypeOf(F.CreateDevice), lib, "vkCreateDevice") orelse return false;
        F.GetDeviceProcAddr = sym(@TypeOf(F.GetDeviceProcAddr), lib, "vkGetDeviceProcAddr") orelse return false;
        var nd: u32 = 8;
        var devs: [8]H = undefined;
        if (F.EnumeratePhysicalDevices(inst, &nd, &devs) < 0 or nd == 0) return false;
        // La GPU dedicada antes que la integrada; nunca una "GPU" que es la
        // CPU (llvmpipe/lavapipe): ahí el cálculo va mejor sin Vulkan.
        const GetProps = *const fn (H, *[1024]u8) callconv(.c) void;
        phys = null;
        if (sym(GetProps, lib, "vkGetPhysicalDeviceProperties")) |get_props| {
            var best: i32 = -1;
            for (devs[0..@min(nd, devs.len)]) |d| {
                var props: [1024]u8 align(8) = undefined;
                get_props(d, &props);
                // VkPhysicalDeviceProperties.deviceType, tras cuatro u32.
                const dtype = std.mem.readInt(i32, props[16..20], .little);
                const rank: i32 = switch (dtype) {
                    2 => 3, // DISCRETE_GPU
                    1 => 2, // INTEGRATED_GPU
                    3 => 1, // VIRTUAL_GPU
                    4 => -1, // CPU
                    else => 0,
                };
                if (rank > best) {
                    best = rank;
                    phys = d;
                }
            }
            if (best < 0) return false;
        } else phys = devs[0];
        // Una cola solo de cálculo si la hay: la de gráficos la comparte el
        // escritorio (E13).
        var qn: u32 = 16;
        var qf: [16]QueueFamily = undefined;
        F.GetPhysicalDeviceQueueFamilyProperties(phys, &qn, &qf);
        var qfam: ?u32 = null;
        for (qf[0..qn], 0..) |q, i| {
            if (q.queueFlags & 2 != 0 and q.queueFlags & 1 == 0) {
                qfam = @intCast(i);
                break;
            }
        }
        if (qfam == null) for (qf[0..qn], 0..) |q, i| {
            if (q.queueFlags & 2 != 0) {
                qfam = @intCast(i);
                break;
            }
        };
        const qi = qfam orelse return false;
        const prio: f32 = 1.0;
        const qci = QueueInfo{ .queueFamilyIndex = qi, .queueCount = 1, .pQueuePriorities = &prio };
        var bda = BdaFeatures{ .bufferDeviceAddress = 1 };
        var f2 = Features2{ .pNext = &bda };
        f2.features[40] = 1; // shaderInt64
        // shaderFloat64 when the GPU has it (kernels in float64 use it).
        if (sym(*const fn (H, *[55]u32) callconv(.c) void, lib, "vkGetPhysicalDeviceFeatures")) |get_feats| {
            var fs: [55]u32 = @splat(0);
            get_feats(phys, &fs);
            if (fs[39] != 0) f2.features[39] = 1;
        }
        const ext: [*:0]const u8 = "VK_EXT_external_memory_host";
        const dci = DevInfo{ .pNext = &f2, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci, .enabledExtensionCount = 1, .ppEnabledExtensionNames = &ext };
        if (F.CreateDevice(phys, &dci, null, &dev) != 0) return false;
        inline for (.{
            .{ "GetDeviceQueue", "vkGetDeviceQueue" },                         .{ "CreateCommandPool", "vkCreateCommandPool" },
            .{ "AllocateCommandBuffers", "vkAllocateCommandBuffers" },         .{ "CreateFence", "vkCreateFence" },
            .{ "CreatePipelineLayout", "vkCreatePipelineLayout" },             .{ "CreateShaderModule", "vkCreateShaderModule" },
            .{ "CreateComputePipelines", "vkCreateComputePipelines" },         .{ "GetMemoryHostPointerPropertiesEXT", "vkGetMemoryHostPointerPropertiesEXT" },
            .{ "CreateBuffer", "vkCreateBuffer" },                             .{ "DestroyBuffer", "vkDestroyBuffer" },
            .{ "AllocateMemory", "vkAllocateMemory" },                         .{ "FreeMemory", "vkFreeMemory" },
            .{ "BindBufferMemory", "vkBindBufferMemory" },                     .{ "GetBufferDeviceAddress", "vkGetBufferDeviceAddress" },
            .{ "ResetCommandBuffer", "vkResetCommandBuffer" },                 .{ "BeginCommandBuffer", "vkBeginCommandBuffer" },
            .{ "CmdBindPipeline", "vkCmdBindPipeline" },                       .{ "CmdPushConstants", "vkCmdPushConstants" },
            .{ "CmdDispatch", "vkCmdDispatch" },                               .{ "EndCommandBuffer", "vkEndCommandBuffer" },
            .{ "QueueSubmit", "vkQueueSubmit" },                               .{ "WaitForFences", "vkWaitForFences" },
            .{ "ResetFences", "vkResetFences" },
        }) |p| {
            @field(F, p[0]) = devSym(@TypeOf(@field(F, p[0])), p[1]) orelse return false;
        }
        F.GetDeviceQueue(dev, qi, 0, &queue);
        var pool: H = null;
        const pci = PoolInfo{ .flags = 2, .queueFamilyIndex = qi };
        if (F.CreateCommandPool(dev, &pci, null, &pool) != 0) return false;
        const cai = CmdAllocInfo{ .commandPool = pool, .commandBufferCount = 1 };
        if (F.AllocateCommandBuffers(dev, &cai, &cmd) != 0) return false;
        const fci = FenceInfo{};
        if (F.CreateFence(dev, &fci, null, &fence) != 0) return false;
        return true;
    }

    /// El pipeline de un núcleo (se crea la primera vez que se usa).
    fn pipeline(spv: []const u32, push_size: u32) ?*Pipe {
        const key = @intFromPtr(spv.ptr);
        for (pipes[0..n_pipes]) |*p| if (p.key == key) return p;
        if (n_pipes == pipes.len) return null;
        const pcr = PushRange{ .size = push_size };
        const lci = LayoutInfo{ .pushConstantRangeCount = 1, .pPushConstantRanges = &pcr };
        var layout: H = null;
        if (F.CreatePipelineLayout(dev, &lci, null, &layout) != 0) return null;
        const smi = ShaderInfo{ .codeSize = spv.len * 4, .pCode = spv.ptr };
        var sm: H = null;
        if (F.CreateShaderModule(dev, &smi, null, &sm) != 0) return null;
        const cpi = PipeInfo{ .stage = .{ .module = sm, .pName = "main" }, .layout = layout };
        var pipe: H = null;
        if (F.CreateComputePipelines(dev, null, 1, &cpi, null, &pipe) != 0) return null;
        pipes[n_pipes] = .{ .key = key, .layout = layout, .pipe = pipe };
        n_pipes += 1;
        return &pipes[n_pipes - 1];
    }

    // ── Hand-written kernels (rt_gpu_launch.zig, gpu_kernel_spirv.zig) ──
    const SpecEntry = extern struct { constantID: u32, offset: u32, size: usize };
    const SpecInfo = extern struct { mapEntryCount: u32 = 3, pMapEntries: *const [3]SpecEntry, dataSize: usize = 12, pData: *const [3]u32 };
    const KPipe = struct { key: usize, b: [3]u32, layout: H, pipe: H };
    var kpipes: [64]KPipe = undefined;
    var n_kpipes: usize = 0;
    /// The kernel's pipeline for this block shape (its specialization
    /// constants), made the first time.
    fn kPipeline(spv: []const u32, push_size: u32, b: [3]u32) ?*KPipe {
        const key = @intFromPtr(spv.ptr);
        for (kpipes[0..n_kpipes]) |*p| if (p.key == key and std.mem.eql(u32, &p.b, &b)) return p;
        if (n_kpipes == kpipes.len) return null;
        const pcr = PushRange{ .size = push_size };
        const lci = LayoutInfo{ .pushConstantRangeCount = if (push_size > 0) 1 else 0, .pPushConstantRanges = &pcr };
        var layout: H = null;
        if (F.CreatePipelineLayout(dev, &lci, null, &layout) != 0) return null;
        const smi = ShaderInfo{ .codeSize = spv.len * 4, .pCode = spv.ptr };
        var sm: H = null;
        if (F.CreateShaderModule(dev, &smi, null, &sm) != 0) return null;
        const entries = [3]SpecEntry{ .{ .constantID = 0, .offset = 0, .size = 4 }, .{ .constantID = 1, .offset = 4, .size = 4 }, .{ .constantID = 2, .offset = 8, .size = 4 } };
        const data = b;
        const si = SpecInfo{ .pMapEntries = &entries, .pData = &data };
        const cpi = PipeInfo{ .stage = .{ .module = sm, .pName = "main", .pSpecializationInfo = &si }, .layout = layout };
        var pipe: H = null;
        if (F.CreateComputePipelines(dev, null, 1, &cpi, null, &pipe) != 0) return null;
        kpipes[n_kpipes] = .{ .key = key, .b = b, .layout = layout, .pipe = pipe };
        n_kpipes += 1;
        return &kpipes[n_kpipes - 1];
    }
    // Staging buffers: an array that is not in a big reservation of the
    // heap (small ones) is copied into memory the GPU and the CPU both see.
    const MemReq = extern struct { size: u64 = 0, alignment: u64 = 0, memoryTypeBits: u32 = 0 };
    const MemType = extern struct { propertyFlags: u32, heapIndex: u32 };
    const MemHeap = extern struct { size: u64, flags: u32 };
    const MemProps = extern struct { memoryTypeCount: u32 = 0, memoryTypes: [32]MemType = undefined, memoryHeapCount: u32 = 0, memoryHeaps: [16]MemHeap = undefined };
    const Stage = struct { buf: H = null, mem: H = null, size: usize = 0, ptr: [*]u8 = undefined, gpu: u64 = 0 };
    var stages: [16]Stage = @splat(.{});
    var SF: struct {
        GetBufferMemoryRequirements: *const fn (H, H, *MemReq) callconv(.c) void = undefined,
        GetPhysicalDeviceMemoryProperties: *const fn (H, *MemProps) callconv(.c) void = undefined,
        MapMemory: *const fn (H, H, u64, u64, u32, *?*anyopaque) callconv(.c) Res = undefined,
        loaded: enum { no, yes, missing } = .no,
    } = .{};
    /// Staging slot `i` with room for `bytes`: its CPU pointer and GPU address.
    fn stage(i: usize, bytes: usize) ?*Stage {
        if (i >= stages.len) return null;
        if (SF.loaded == .missing) return null;
        if (SF.loaded == .no) {
            SF.loaded = .missing;
            SF.GetBufferMemoryRequirements = devSym(@TypeOf(SF.GetBufferMemoryRequirements), "vkGetBufferMemoryRequirements") orelse return null;
            SF.MapMemory = devSym(@TypeOf(SF.MapMemory), "vkMapMemory") orelse return null;
            SF.GetPhysicalDeviceMemoryProperties = sym(@TypeOf(SF.GetPhysicalDeviceMemoryProperties), {}, "vkGetPhysicalDeviceMemoryProperties") orelse return null;
            SF.loaded = .yes;
        }
        const st = &stages[i];
        if (st.buf != null and st.size >= bytes) return st;
        if (st.buf != null) {
            F.DestroyBuffer(dev, st.buf, null);
            F.FreeMemory(dev, st.mem, null);
            st.* = .{};
        }
        const size = @max(bytes, 256);
        const bci = BufInfo{ .size = size, .usage = 32 | 131072 }; // storage, device address
        var buf: H = null;
        if (F.CreateBuffer(dev, &bci, null, &buf) != 0) return null;
        var req = MemReq{};
        SF.GetBufferMemoryRequirements(dev, buf, &req);
        var props = MemProps{};
        SF.GetPhysicalDeviceMemoryProperties(phys, &props);
        // Host-visible and coherent (6).
        var mt: ?u32 = null;
        for (0..props.memoryTypeCount) |t| {
            if (req.memoryTypeBits & (@as(u32, 1) << @intCast(t)) != 0 and props.memoryTypes[t].propertyFlags & 6 == 6) {
                mt = @intCast(t);
                break;
            }
        }
        const fl = AllocFlags{ .flags = 2 }; // device address
        const mai = AllocInfo{ .pNext = &fl, .allocationSize = req.size, .memoryTypeIndex = mt orelse {
            F.DestroyBuffer(dev, buf, null);
            return null;
        } };
        var mem: H = null;
        if (F.AllocateMemory(dev, &mai, null, &mem) != 0) {
            F.DestroyBuffer(dev, buf, null);
            return null;
        }
        var mapped: ?*anyopaque = null;
        if (F.BindBufferMemory(dev, buf, mem, 0) != 0 or SF.MapMemory(dev, mem, 0, req.size, 0, &mapped) != 0) {
            F.DestroyBuffer(dev, buf, null);
            F.FreeMemory(dev, mem, null);
            return null;
        }
        const bdi = BdaInfo{ .buffer = buf };
        st.* = .{ .buf = buf, .mem = mem, .size = size, .ptr = @ptrCast(mapped.?), .gpu = F.GetBufferDeviceAddress(dev, &bdi) };
        return st;
    }

    /// One dispatch of `grid` blocks, and wait (bounded).
    fn kRun(spv: []const u32, push: []const u8, grid: [3]u32, block: [3]u32) bool {
        if (!ready()) return false;
        const p = kPipeline(spv, @intCast(push.len), block) orelse return false;
        if (F.ResetCommandBuffer(cmd, 0) != 0) return false;
        const bi = BeginInfo{ .flags = 1 };
        if (F.BeginCommandBuffer(cmd, &bi) != 0) return false;
        F.CmdBindPipeline(cmd, 1, p.pipe);
        if (push.len > 0) F.CmdPushConstants(cmd, p.layout, 32, 0, @intCast(push.len), push.ptr);
        F.CmdDispatch(cmd, grid[0], grid[1], grid[2]);
        if (F.EndCommandBuffer(cmd) != 0) return false;
        return submitAndWait();
    }

    /// La dirección de GPU de `ptr` (dentro de una reserva grande del
    /// montón), importando esa reserva si hace falta.
    fn addr(ptr: usize) ?u64 {
        const span = __ZyGc.largeSpan(ptr) orelse return null;
        for (imports[0..n_imports]) |im| {
            if (im.lo == span.lo and im.len == span.len) return im.gpu + (ptr - span.lo);
        }
        // Lo que se solape (una reserva que creció) se suelta antes.
        forget(span.lo, span.len);
        if (n_imports == imports.len) dropImport(0);
        var hp = HostPtrProps{};
        if (F.GetMemoryHostPointerPropertiesEXT(dev, HOST_ALLOC, @ptrFromInt(span.lo), &hp) != 0 or hp.memoryTypeBits == 0) return null;
        const mt: u32 = @ctz(hp.memoryTypeBits);
        const ebi = ExtBufInfo{ .handleTypes = HOST_ALLOC };
        const bci = BufInfo{ .pNext = &ebi, .size = span.len, .usage = 32 | 131072 };
        var buf: H = null;
        if (F.CreateBuffer(dev, &bci, null, &buf) != 0) return null;
        const imp = ImportHost{ .handleType = HOST_ALLOC, .pHostPointer = @ptrFromInt(span.lo) };
        const fl = AllocFlags{ .pNext = &imp, .flags = 2 };
        const mai = AllocInfo{ .pNext = &fl, .allocationSize = span.len, .memoryTypeIndex = mt };
        var mem: H = null;
        if (F.AllocateMemory(dev, &mai, null, &mem) != 0) {
            F.DestroyBuffer(dev, buf, null);
            return null;
        }
        if (F.BindBufferMemory(dev, buf, mem, 0) != 0) {
            F.DestroyBuffer(dev, buf, null);
            F.FreeMemory(dev, mem, null);
            return null;
        }
        const bdi = BdaInfo{ .buffer = buf };
        const g = F.GetBufferDeviceAddress(dev, &bdi);
        imports[n_imports] = .{ .lo = span.lo, .len = span.len, .buf = buf, .mem = mem, .gpu = g };
        n_imports += 1;
        any_import = true;
        return g + (ptr - span.lo);
    }

    fn dropImport(i: usize) void {
        const im = imports[i];
        F.DestroyBuffer(dev, im.buf, null);
        F.FreeMemory(dev, im.mem, null);
        n_imports -= 1;
        imports[i] = imports[n_imports];
        any_import = n_imports > 0;
    }

    /// El recolector va a soltar o devolver [lo, lo+len): lo importado que
    /// se solape deja de valer (la GPU vería páginas que ya no son las del
    /// programa).
    fn forget(lo: usize, len: usize) void {
        var i: usize = 0;
        while (i < n_imports) {
            const im = imports[i];
            if (im.lo < lo + len and lo < im.lo + im.len) {
                dropImport(i);
            } else i += 1;
        }
    }

    /// Un despacho de `gx`×`gy` grupos con estas constantes, y espera
    /// (acotada). false si algo falla.
    fn submit(p: *Pipe, push: *const anyopaque, push_size: u32, gx: u32, gy: u32) bool {
        if (F.ResetCommandBuffer(cmd, 0) != 0) return false;
        const bi = BeginInfo{ .flags = 1 };
        if (F.BeginCommandBuffer(cmd, &bi) != 0) return false;
        F.CmdBindPipeline(cmd, 1, p.pipe);
        F.CmdPushConstants(cmd, p.layout, 32, 0, push_size, push);
        F.CmdDispatch(cmd, gx, gy, 1);
        if (F.EndCommandBuffer(cmd) != 0) return false;
        return submitAndWait();
    }

    fn submitAndWait() bool {
        const si = SubmitInfo{ .commandBufferCount = 1, .pCommandBuffers = &cmd };
        if (F.QueueSubmit(queue, 1, &si, fence) != 0) return false;
        const r = F.WaitForFences(dev, 1, &fence, 1, WAIT_NS);
        if (r != 0) {
            // Sin respuesta (o la GPU se perdió): no se vuelve a usar.
            state = .off;
            __zy_write_stderr("warning: the GPU did not respond in time; the program continues on the CPU\n");
            return false;
        }
        _ = F.ResetFences(dev, 1, &fence);
        return true;
    }

    /// Despacha `spv` sobre [0, n). false si algo falla (el llamador lo hace
    /// en la CPU); si la GPU no responde a tiempo, se desactiva.
    fn run(spv: []const u32, addrs: []const u64, scalars: []const u8, n: usize) bool {
        if (n > std.math.maxInt(u32)) return false;
        const push_size: u32 = @intCast(8 * addrs.len + 8 + scalars.len);
        if (push_size > 128) return false;
        const p = pipeline(spv, push_size) orelse return false;
        var push: [128]u8 = undefined;
        var off: usize = 0;
        for (addrs) |ad| {
            @memcpy(push[off..][0..8], std.mem.asBytes(&ad));
            off += 8;
        }
        const n_off = off;
        off += 8;
        @memcpy(push[off..][0..scalars.len], scalars);
        off += scalars.len;
        const nn: u32 = @intCast(n);
        if (F.ResetCommandBuffer(cmd, 0) != 0) return false;
        const bi = BeginInfo{ .flags = 1 };
        if (F.BeginCommandBuffer(cmd, &bi) != 0) return false;
        F.CmdBindPipeline(cmd, 1, p.pipe);
        var base: u32 = 0;
        while (base < nn) : (base +|= CHUNK) {
            const cnt = @min(CHUNK, nn - base);
            @memcpy(push[n_off..][0..4], std.mem.asBytes(&nn));
            @memcpy(push[n_off + 4 ..][0..4], std.mem.asBytes(&base));
            F.CmdPushConstants(cmd, p.layout, 32, 0, push_size, &push);
            F.CmdDispatch(cmd, (cnt + 255) / 256, 1, 1);
        }
        if (F.EndCommandBuffer(cmd) != 0) return false;
        return submitAndWait();
    }
};

/// `C = A @ B` en float32 (matrices contiguas por filas) con el núcleo fijo
/// `gpu/matmul.comp`. Cada despacho hace un tramo de filas pensado para
/// durar pocos milisegundos. true si lo hizo.
fn __zy_gpu_matmul(a: [*]const f32, b: [*]const f32, c: [*]f32, m: usize, n: usize, k: usize) bool {
    if (comptime !__ZyGpu.enabled and !__ZyMetal.enabled) return false;
    _ = __ZyGpu.envOnce();
    if (m * n * k < __ZyGpu.min_n * 64 or m == 0 or n == 0 or k == 0) return false;
    // CUDA (cuBLAS), ROCm (rocBLAS) o Metal si están; si no, Vulkan.
    const t_nat = if (__ZyGpu.verbose) __zy_now_ns(true) else 0;
    const nat: ?[]const u8 = if (__ZyCuda.matmul(a, b, c, m, n, k)) "cuda" else if (__ZyHip.matmul(a, b, c, m, n, k)) "hip" else if (__ZyMetal.matmul(a, b, c, m, n, k)) "metal" else null;
    if (nat) |which| {
        __ZyGpu.note("matmul {d}x{d}x{d}: {s} in {d} µs", .{ m, k, n, which, @divTrunc(__zy_now_ns(true) - t_nat, 1000) });
        return true;
    }
    if (comptime !__ZyGpu.enabled) return false;
    if (m * k > std.math.maxInt(u32) or k * n > std.math.maxInt(u32) or m * n > std.math.maxInt(u32)) return false;
    if (!__ZyGpu.ready()) return false;
    const G = __ZyGpu;
    const aa = G.addr(@intFromPtr(a)) orelse return false;
    const ba = G.addr(@intFromPtr(b)) orelse return false;
    const ca = G.addr(@intFromPtr(c)) orelse return false;
    const push_size: u32 = 40;
    const p = G.pipeline(&__zy_gpu_k_matmul, push_size) orelse return false;
    // Filas por despacho: ~4 GFLOP (unos ms), múltiplo del bloque (128).
    const T: usize = 128;
    const flops_row = 2 * n * k;
    // Ni el tramo mínimo (un bloque de filas) puede pasar de ~40 GFLOP:
    // sería un despacho demasiado largo para una GPU que también pinta la
    // pantalla.
    if (T * flops_row > 40_000_000_000) return false;
    var rows = @max(T, (4_000_000_000 / @max(flops_row, 1)) / T * T);
    rows = @min(rows, T * 65535);
    const t0 = if (G.verbose) __zy_now_ns(true) else 0;
    var row0: usize = 0;
    while (row0 < m) : (row0 += rows) {
        var push: [40]u8 = undefined;
        @memcpy(push[0..8], std.mem.asBytes(&aa));
        @memcpy(push[8..16], std.mem.asBytes(&ba));
        @memcpy(push[16..24], std.mem.asBytes(&ca));
        const dims = [4]u32{ @intCast(m), @intCast(n), @intCast(k), @intCast(row0) };
        @memcpy(push[24..40], std.mem.sliceAsBytes(&dims));
        const gy: u32 = @intCast((@min(rows, m - row0) + T - 1) / T);
        const gx: u32 = @intCast((n + T - 1) / T);
        if (!G.submit(p, &push, push_size, gx, gy)) return false;
    }
    if (G.verbose) G.note("matmul {d}x{d}x{d}: GPU in {d} µs", .{ m, k, n, @divTrunc(__zy_now_ns(true) - t0, 1000) });
    return true;
}

/// El recolector suelta o devuelve estas páginas (runtime_gc.zig).
inline fn __zy_gpu_forget(lo: usize, len: usize) void {
    if (comptime !__ZyGpu.enabled) return;
    if (!__ZyGpu.any_import) return;
    __ZyGpu.forget(lo, len);
}
