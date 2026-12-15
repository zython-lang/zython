// El lado de JavaScript de un programa Zython compilado a WebAssembly.
//
// `zy build --target web` deja en `zy-out/web/` el `app.wasm`, `zython.js`
// (el anfitrión: WASI mínimo + las funciones `"js: nombre"` de `web.py`,
// `webgl.py` y `audio.py`) y un `index.html` si el programa no trae el suyo.
// El JavaScript vive en `js/zython.js` como archivo propio para poder leerlo y
// probarlo como lo que es.

pub const runtime_js = @embedFile("js/zython.js");

pub const index_html =
    \\<!doctype html>
    \\<html lang="es">
    \\<head>
    \\  <meta charset="utf-8">
    \\  <meta name="viewport" content="width=device-width, initial-scale=1">
    \\  <title>Zython</title>
    \\  <style>
    \\    body { font-family: system-ui, sans-serif; margin: 24px; background: #111318; color: #e6e6ea; }
    \\    #zy-console { white-space: pre-wrap; font-family: ui-monospace, monospace; }
    \\  </style>
    \\</head>
    \\<body>
    \\  <pre id="zy-console"></pre>
    \\  <script type="module">
    \\    import { start } from './zython.js';
    \\    start('app.wasm');
    \\  </script>
    \\</body>
    \\</html>
    \\
;

/// `zy run --target wasi`: ejecuta el `.wasm` con el WASI de Node. El programa
/// ve el directorio actual (rutas relativas y absolutas bajo él), sus
/// argumentos y el entorno, igual que el ejecutable nativo.
pub const node_wasi_runner =
    \\import { readFile } from 'node:fs/promises';
    \\import { existsSync, readFileSync, writeSync } from 'node:fs';
    \\import { WASI } from 'node:wasi';
    \\import { Worker, isMainThread, workerData, parentPort } from 'node:worker_threads';
    \\import { argv, env, cwd } from 'node:process';
    \\// Un ejecutable fusionado con su versión con hilos (`program.threads.wasm`,
    \\// rt_fusion.zig `__zy_wasm_threads`): un Worker por compartimento, todos
    \\// con la misma memoria; el turno entre ellos lo pasa el propio módulo con
    \\// atómicas, sin promesas.
    \\const STACK = 1 << 20;
    \\class CompDied extends Error {}
    \\const wasmEnv = (memory, mod) => ({
    \\  memory,
    \\  zy_wait() { throw new Error('zy_wait en modo con hilos'); },
    \\  zy_notify() {},
    \\  zy_notify_one() {},
    \\  zy_comp_die() { throw new CompDied(); },
    \\  // `threading.Thread` (rt_wasm_hilos.zig): un Worker con una pila nueva
    \\  // al final de la memoria; devuelve su tope.
    \\  zy_thread_spawn(ctx) {
    \\    const top = (memory.grow(STACK / 65536) * 65536) + STACK;
    \\    const w = new Worker(new URL(import.meta.url), { workerData: { mod, memory, thread: ctx, sp: top - 16 } });
    \\    w.on('message', (m) => { if (m.exit !== undefined) process.exit(m.exit); });
    \\    return top;
    \\  },
    \\});
    \\// Lo que un compartimento usa de WASI dentro de su Worker: salida, reloj,
    \\// azar y salir (el proceso entero, como en nativo).
    \\const sleeper = new Int32Array(new SharedArrayBuffer(4));
    \\function workerWasi(memory) {
    \\  const dv = () => new DataView(memory.buffer);
    \\  const u8 = () => new Uint8Array(memory.buffer);
    \\  const t = {
    \\    fd_write(fd, iovs, n, nw) {
    \\      let total = 0;
    \\      for (let i = 0; i < n; i++) {
    \\        const p = dv().getUint32(iovs + i * 8, true), len = dv().getUint32(iovs + i * 8 + 4, true);
    \\        if (len) writeSync(fd === 2 ? 2 : 1, u8().slice(p, p + len));
    \\        total += len;
    \\      }
    \\      dv().setUint32(nw, total, true);
    \\      return 0;
    \\    },
    \\    clock_time_get(id, prec, out) { dv().setBigUint64(out, id === 0 ? BigInt(Date.now()) * 1000000n : process.hrtime.bigint(), true); return 0; },
    \\    random_get(p, n) { const m = u8(); for (let o = 0; o < n; o += 65536) { const b = new Uint8Array(Math.min(65536, n - o)); crypto.getRandomValues(b); m.set(b, p + o); } return 0; },
    \\    // `time.sleep` en un hilo: dormir el Worker de verdad (una sola
    \\    // suscripción de reloj; el tiempo, relativo, en nanosegundos).
    \\    poll_oneoff(inp, out, n, nev) {
    \\      const ns = dv().getBigUint64(inp + 24, true);
    \\      Atomics.wait(sleeper, 0, 0, Number(ns) / 1e6);
    \\      dv().setUint32(nev, 0, true);
    \\      return 0;
    \\    },
    \\    proc_exit(code) { parentPort.postMessage({ exit: code }); throw new CompDied(); },
    \\    environ_sizes_get(a, b) { dv().setUint32(a, 0, true); dv().setUint32(b, 0, true); return 0; },
    \\    args_sizes_get(a, b) { dv().setUint32(a, 0, true); dv().setUint32(b, 0, true); return 0; },
    \\  };
    \\  return new Proxy(t, { get: (o, k) => (k in o ? o[k] : () => 0) });
    \\}
    \\if (!isMainThread) {
    \\  const { mod, memory, i, sp, thread } = workerData;
    \\  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: workerWasi(memory), env: wasmEnv(memory, mod) });
    \\  const X = inst.exports;
    \\  X.zy_set_stack(sp);
    \\  if (thread !== undefined) {
    \\    try { X.zy_thread_entry(thread); } catch (e) { if (!(e instanceof CompDied)) throw e; }
    \\  } else try { X.zy_comp_run(i); } catch (e) {
    \\    if (!(e instanceof CompDied)) throw e;
    \\    parentPort.postMessage({ died: i });
    \\    X.zy_comp_closed(i);
    \\  }
    \\} else {
    \\const threadsFile = argv[2].replace(/\.wasm$/, '.threads.wasm');
    \\if (existsSync(threadsFile) && env.ZY_WASM_THREADS !== '0') {
    \\  const mod = await WebAssembly.compile(readFileSync(threadsFile));
    \\  const memory = new WebAssembly.Memory({ initial: 2048, maximum: 65536, shared: true });
    \\  const wasi = new WASI({ version: 'preview1', args: argv.slice(2), env: { ...env, ZY_WASI_CWD: cwd() }, returnOnExit: true, preopens: { '/': '/' } });
    \\  const imports = wasi.getImportObject();
    \\  imports.env = wasmEnv(memory, mod);
    \\  const inst = await WebAssembly.instantiate(mod, imports);
    \\  process.exitCode = wasi.start(inst);
    \\  const X = inst.exports;
    \\  const n = X.zy_comp_count ? X.zy_comp_count() : 0;
    \\  if (process.exitCode === 0 && n > 0) {
    \\    // Una pila por compartimento, al final de la memoria.
    \\    const base = memory.grow((n * STACK) / 65536) * 65536;
    \\    X.zy_threads_init();
    \\    const ends = [];
    \\    for (let i = 0; i < n; i++) {
    \\      const w = new Worker(new URL(import.meta.url), { workerData: { mod, memory, i, sp: base + (i + 1) * STACK - 16 } });
    \\      w.on('message', (m) => {
    \\        if (m.exit !== undefined) process.exit(m.exit);
    \\        if (m.died !== undefined) process.exitCode = 1;
    \\      });
    \\      ends.push(new Promise((r) => w.on('exit', r)));
    \\    }
    \\    await Promise.all(ends);
    \\  }
    \\} else {
    \\// Todo el sistema de archivos, y el directorio actual por ZY_WASI_CWD: el
    \\// runtime hace chdir ahí al arrancar, así que las rutas relativas y las
    \\// absolutas significan lo mismo que en el ejecutable nativo.
    \\const wasi = new WASI({
    \\  version: 'preview1', args: argv.slice(2), env: { ...env, ZY_WASI_CWD: cwd() }, returnOnExit: true,
    \\  preopens: { '/': '/' },
    \\});
    \\const mod = await WebAssembly.compile(await readFile(argv[2]));
    \\const imports = wasi.getImportObject();
    \\// Un ejecutable fusionado (`zy build a.py b.py`): cada compartimento
    \\// corre en su propia pila suspendible (JSPI). Esperar es suspender la
    \\// pila hasta que otro compartimento envíe o cierre algo.
    \\const fused = WebAssembly.Module.imports(mod).some(i => i.module === 'env' && i.name === 'zy_wait');
    \\// Los que esperan, por compartimento: un envío despierta solo al que
    \\// espera ese canal (`zy_notify_one`); una conexión o un cierre, a todos.
    \\let waiters = new Map();
    \\class CompDied extends Error {}
    \\if (fused) {
    \\  imports.env = {
    \\    zy_wait: new WebAssembly.Suspending(i => new Promise(r => waiters.set(i, r))),
    \\    zy_notify: () => { const w = waiters; waiters = new Map(); for (const r of w.values()) r(); },
    \\    zy_notify_one: i => { const r = waiters.get(i); if (r) { waiters.delete(i); r(); } },
    \\    zy_comp_die: () => { throw new CompDied(); },
    \\  };
    \\}
    \\const inst = await WebAssembly.instantiate(mod, imports);
    \\process.exitCode = wasi.start(inst);
    \\if (fused && inst.exports.zy_comp_count) {
    \\  const X = inst.exports;
    \\  const run = WebAssembly.promising(X.zy_comp_run);
    \\  const n = X.zy_comp_count();
    \\  let active = n, failed = false;
    \\  const all = [];
    \\  for (let i = 0; i < n; i++) {
    \\    all.push(run(i).catch(e => {
    \\      if (!(e instanceof CompDied)) throw e;
    \\      // Una excepción sin capturar terminó el compartimento: sus
    \\      // conexiones se cierran, como las de un proceso que muere.
    \\      failed = true;
    \\      X.zy_comp_closed(i);
    \\    }).finally(() => { active--; }));
    \\  }
    \\  // Todos esperan y nadie puede despertarlos: bloqueo mutuo.
    \\  const watch = setInterval(() => {
    \\    if (active > 0 && waiters.size === active) {
    \\      console.error('fusion: todos los compartimentos esperan y nadie puede despertarlos (bloqueo mutuo)');
    \\      process.exit(1);
    \\    }
    \\  }, 200);
    \\  await Promise.all(all);
    \\  clearInterval(watch);
    \\  if (failed) process.exitCode = 1;
    \\}
    \\}
    \\}
    \\
;
