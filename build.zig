const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    // `-Dframe_pointers=true`: the compiler keeps its frame pointers, for
    // `ZY_CPU_PROFILE` (src/cli/cpu_profile.zig) to read its call stacks.
    const keep_fp = b.option(bool, "frame_pointers", "Keep frame pointers (for ZY_CPU_PROFILE)") orelse false;
    if (keep_fp) root_mod.omit_frame_pointer = false;
    const strip_opt = b.option(bool, "strip", "Strip debug symbols from the zy binary") orelse (optimize != .Debug and !keep_fp);
    if (strip_opt) root_mod.strip = true;
    const exe = b.addExecutable(.{
        .name = "zy",
        .root_module = root_mod,
    });
    b.installArtifact(exe);

    // Zig keeps every build's `zy` in the local cache (~236 MB each, debug
    // info included): after installing, only the newest few stay. Inline POSIX
    // sh (no external `tools/zig_cache_prune.sh` dependency, so source archives
    // without `tools/` still build cleanly).
    if (@import("builtin").os.tag != .windows) {
        const prune = b.addSystemCommand(&.{
            "sh",
            "-c",
            "cache=\"$1\"; keep=\"$2\"; [ -d \"$cache/o\" ] || exit 0; ls -t \"$cache\"/o/*/zy 2>/dev/null | tail -n +\"$((keep + 1))\" | while IFS= read -r f; do d=$(dirname -- \"$f\"); case \"$d\" in \"$cache\"/o/?*) rm -rf -- \"$d\" ;; esac; done; exit 0",
            "--",
            b.cache_root.path orelse ".zig-cache",
            "3",
        });
        prune.has_side_effects = true;
        prune.step.dependOn(&b.addInstallArtifact(exe, .{}).step);
        b.getInstallStep().dependOn(&prune.step);
    }

    // `zig build run -- <args>` runs the compiled CLI.
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the Zython CLI (zy)");
    run_step.dependOn(&run_cmd.step);

    // `zig build playground`: el compilador del playground del sitio
    // (`zyplay.wasm`: frontend de Zython + backend wasm propio).
    // Por omisión se instala en `zig-out/assets/wasm/zyplay.wasm`; con
    // `--prefix <ruta/zython-site-dist>` se escribe directo en el sitio.
    const play = b.addExecutable(.{
        .name = "zyplay",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/zyplay.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = .ReleaseSmall,
        }),
    });
    play.entry = .disabled;
    play.rdynamic = true;
    const play_install = b.addInstallFileWithDir(play.getEmittedBin(), .{ .custom = "assets/wasm" }, "zyplay.wasm");
    const play_step = b.step("playground", "Build the in-browser compiler (zyplay.wasm) for the site");
    play_step.dependOn(&play_install.step);

    // `zig build gpu-emu`: los núcleos de CUDA sin GPU de NVIDIA (PTX con
    // `zig cc`, y el mismo núcleo emulado en la CPU contra el resultado
    // esperado). Ver src/gpu_emu_main.zig.
    const emu = b.addExecutable(.{
        .name = "gpu-emu",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gpu_emu_main.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    const emu_run = b.addRunArtifact(emu);
    const emu_step = b.step("gpu-emu", "Check the CUDA kernels without an NVIDIA GPU (emulated on the CPU)");
    emu_step.dependOn(&emu_run.step);

    // `zig build test` runs unit tests across all modules through a single
    // aggregate root (`src/tests.zig`). Using one root in `src/` keeps the
    // module path at `src/`, so modules in subdirectories that import siblings
    // via `../` resolve correctly.
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    const t = b.addTest(.{ .root_module = test_mod });
    const run_t = b.addRunArtifact(t);
    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&run_t.step);

    // Python parity suites: each program is valid Python *and* Zython, and its
    // output (and exit status) must match Python. They compile every program
    // with Zig, so they are a separate step from the fast unit tests.
    const suites = [_][]const u8{
        "./tests/fase_a_tests/run.sh",
        "./tests/perf_tests/run.sh",
        "./tests/module_tests/run.sh",
        "./tests/mem_tests/run.sh",
        // Arrays de `math` y gráficos de `math.plot`.
        "./tests/array_tests/run.sh",
        "./tests/plot_tests/run.sh",
        // `zy bindgen`: declaraciones generadas de una cabecera de C.
        "./tests/bindgen_tests/run.sh",
        // Fusión de programas en compartimentos (sin puertos del sistema).
        "./tests/fusion_tests/run.sh",
        // subprocess, con hijos Zython dentro del ejecutable.
        "./tests/subprocess_tests/run.sh",
        // `threading` en WebAssembly: un Worker por hilo (WASI en Node).
        "./tests/wasm_hilos_tests/run.sh",
        // Extensiones de CPython en C cargadas por la C-API de Zython.
        "./tests/capi_tests/run.sh",
        // El compilador del playground (zyplay.wasm) en Node y en Firefox.
        "./tests/playground_tests/run.sh",
        // CUDA sin GPU de NVIDIA: núcleos emulados y driver simulado.
        "./tests/gpu_emu/run.sh",
        // lumo es parte de la biblioteca estándar, así que su suite de
        // paridad entra aquí como una más: cada `t_*.py` es un programa
        // Python válido que usa la librería, y su salida con `zy` tiene que
        // ser la misma que con Python.
        "./stdlib/lumo/tests/run.sh",
        // Programas compilados con `--target web` y ejecutados en Firefox
        // headless: DOM, eventos, red, canvas, WebGL2, audio, errores.
        "./tests/web_tests/run.sh",
    };
    const parity_step = b.step("test-parity", "Run the Python parity suites");
    // Una detrás de otra: cada suite compila decenas de programas con Zig, y
    // en paralelo agotan la memoria de una máquina normal.
    // También después de los tests unitarios, que compilan con Zig igual.
    var prev: *std.Build.Step = &run_t.step;
    run_t.step.dependOn(b.getInstallStep());
    for (suites) |script| {
        const cmd = b.addSystemCommand(&.{script});
        cmd.step.dependOn(prev);
        prev = &cmd.step;
    }
    parity_step.dependOn(prev);

    const all_step = b.step("test-all", "Unit tests plus the parity suites");
    all_step.dependOn(test_step);
    all_step.dependOn(parity_step);
}
