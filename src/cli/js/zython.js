// zython.js — ejecuta en el navegador un programa Zython compilado a WebAssembly.
// Generado por `zy build --target web`.
//
// El programa se compila contra WASI (wasi-libc da malloc, printf, etc.), así
// que aquí el navegador hace de sistema operativo con un subconjunto de WASI:
// salida estándar a #zy-console, `input()` con prompt(), reloj, bytes
// aleatorios y `exit`. Además implementa los imports `env` que declaran
// `web.py`, `webgl.py` y `audio.py` con `"js: nombre"`.
//
// Convenciones de la frontera:
//   - un `str` de Python llega como (puntero, longitud) a sus bytes UTF-8;
//   - un `str` devuelto a Python se escribe con cero final en `zy_scratch`;
//   - un `int` de Python cruza como número de 32 bits;
//   - `list[float]` es un puntero a f64, `list[int]` a ZyInt (i64 etiquetado),
//     `bytearray` a bytes; la longitud la pasa el llamador;
//   - los objetos de JS (contextos, imágenes, texturas, sonidos...) viven en
//     una tabla y Python los ve como `int`.
//
// JavaScript llama al programa por sus funciones `export:` (`web_frame`,
// `web_event`, `web_audio`) y `start(url, {imports})` añade o reemplaza
// imports: cualquier función `"js: nombre"` que declare el programa.

// ── Compartimentos en Workers (fusión con hilos) ─────────────────────
// Un ejecutable fusionado trae además `app.threads.wasm` (rt_fusion.zig,
// `__zy_wasm_threads`): cada compartimento corre en un Worker con la misma
// memoria compartida y el turno entre ellos lo pasa el propio módulo con
// atómicas, sin promesas. Necesita `crossOriginIsolated` (las cabeceras
// COOP/COEP del servidor); si no, se usa `app.wasm` con JSPI.
// Este mismo archivo es el script de cada Worker.
const ZY_STACK = 1 << 20;
if (typeof WorkerGlobalScope !== 'undefined' && self instanceof WorkerGlobalScope) {
  self.onmessage = async (e) => {
    const { mod, memory, i, sp } = e.data;
    const dv = () => new DataView(memory.buffer);
    const u8 = () => new Uint8Array(memory.buffer);
    class Died extends Error {}
    const wasi = new Proxy({
      fd_write(fd, iovs, n, nw) {
        let total = 0; const parts = [];
        for (let k = 0; k < n; k++) {
          const p = dv().getUint32(iovs + 8 * k, true), l = dv().getUint32(iovs + 8 * k + 4, true);
          parts.push(u8().slice(p, p + l)); total += l;
        }
        dv().setUint32(nw, total, true);
        self.postMessage({ out: fd, bytes: parts });
        return 0;
      },
      clock_time_get(id, prec, out) { dv().setBigUint64(out, BigInt(Math.round(performance.timeOrigin * 1e6 + performance.now() * 1e6)), true); return 0; },
      random_get(p, n) { const m = u8(); for (let o = 0; o < n; o += 65536) { const b = new Uint8Array(Math.min(65536, n - o)); crypto.getRandomValues(b); m.set(b, p + o); } return 0; },
      proc_exit(code) { self.postMessage({ exit: code }); throw new Died(); },
    }, { get: (t, k) => (k in t ? t[k] : () => 0) });
    const env = new Proxy({
      memory, zy_notify() {}, zy_notify_one() {},
      zy_wait() { throw new Error('zy_wait en modo con hilos'); },
      zy_comp_die() { throw new Died(); },
    }, { get: (t, k) => (k in t ? t[k] : () => { throw new Error(`zython.js: "${String(k)}" no está disponible dentro de un compartimento en un Worker`); }) });
    const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: wasi, env });
    inst.exports.zy_set_stack(sp);
    try { inst.exports.zy_comp_run(i); } catch (err) {
      if (!(err instanceof Died)) throw err;
      inst.exports.zy_comp_closed(i);
    }
    self.postMessage({ done: i });
  };
}

export async function start(url = 'app.wasm', opts = {}) {
  const out = opts.console ?? document.getElementById('zy-console');
  const enc = new TextEncoder();
  // (TextDecoder no acepta vistas de una memoria compartida: se copian.)
  const td = new TextDecoder();
  const dec = { decode: (v) => td.decode(typeof SharedArrayBuffer !== 'undefined' && v && v.buffer instanceof SharedArrayBuffer ? v.slice() : v) };
  let X = null;          // exports del módulo
  let mem = null;        // WebAssembly.Memory

  // Vistas de la memoria, recreadas cuando `memory.grow` desprende el búfer.
  let _u8 = new Uint8Array(0), _f64 = new Float64Array(0), _i32 = new Int32Array(0);
  let _dv = null;
  const fresh = () => {
    const b = mem.buffer;
    _u8 = new Uint8Array(b); _f64 = new Float64Array(b); _i32 = new Int32Array(b);
    _dv = new DataView(b);
  };
  // (Un DataView desprendido lanza al leer su tamaño; un typed array da 0.)
  const u8 = () => (_u8.byteLength ? _u8 : (fresh(), _u8));
  const f64 = () => (_f64.byteLength ? _f64 : (fresh(), _f64));
  const i32 = () => (_i32.byteLength ? _i32 : (fresh(), _i32));
  const dv = () => (_u8.byteLength ? _dv : (fresh(), _dv));

  // Texto de Python (ptr, len) → string de JS.
  const str = (p, n) => (n ? dec.decode(u8().subarray(p, p + n)) : '');
  // Texto con cero final (lo que escribe printf, por ejemplo).
  const cstr = (p) => { const m = u8(); let e = p; while (m[e] !== 0) e++; return dec.decode(m.subarray(p, e)); };
  // string de JS → puntero en `zy_scratch` (Python lo copia al volver).
  const ret = (s) => {
    const b = enc.encode(s == null ? '' : String(s));
    const p = X.zy_scratch(b.length + 1);
    const m = u8(); m.set(b, p); m[p + b.length] = 0;
    return p;
  };
  // list[float] → Float64Array (vista, sin copia).
  const floats = (p, n) => f64().subarray(p >> 3, (p >> 3) + n);
  // list[float] → Float32Array para WebGL: el mismo búfer de paso en cada
  // llamada (crece si hace falta), en vez de uno nuevo por llamada: con miles
  // de floats por fotograma eran decenas de KB de basura de JS por fotograma.
  // Se usa con la forma (datos, 0, n) de las funciones de WebGL.
  let f32scratch = new Float32Array(1024);
  const floats32 = (p, n) => {
    if (f32scratch.length < n) f32scratch = new Float32Array(Math.max(n, f32scratch.length * 2));
    const src = f64(), out = f32scratch;
    for (let i = 0, q = p >> 3; i < n; i++, q++) out[i] = src[q];
    return out;
  };
  // list[int] → Int32Array/Uint32Array/etc. decodificando ZyInt (valor << 1).
  const ints = (p, n, T = Int32Array) => {
    const w = i32(), r = new T(n); let q = p >> 2;
    for (let k = 0; k < n; k++, q += 2) r[k] = w[q + 1] * 0x80000000 + (w[q] >>> 1);
    return r;
  };
  const bytes = (p, n) => u8().subarray(p, p + n);

  // Tabla de objetos de JS vistos desde Python como enteros (0 = ninguno).
  const objs = [null]; const freeIds = [];
  const put = (o) => { if (o == null) return 0; const id = freeIds.length ? freeIds.pop() : objs.length; objs[id] = o; return id; };
  const get = (id) => objs[id];
  const drop = (id) => { if (id > 0 && objs[id] !== undefined) { objs[id] = undefined; freeIds.push(id); } };

  class Exit { constructor(code) { this.code = code; } }
  let pending = '';
  const emit = (fd, text) => {
    if (fd === 1 && out) { out.textContent += text; return; }
    pending += text;
    const lines = pending.split('\n'); pending = lines.pop();
    for (const line of lines) (fd === 2 ? console.error : console.log)(line);
  };
  let stdin = new Uint8Array(0);

  const wasi = {
    fd_write(fd, iovs, n, nwritten) {
      const d = dv(); let total = 0; let s = '';
      for (let i = 0; i < n; i++) {
        const p = d.getUint32(iovs + 8 * i, true), l = d.getUint32(iovs + 8 * i + 4, true);
        s += dec.decode(u8().subarray(p, p + l)); total += l;
      }
      d.setUint32(nwritten, total, true); emit(fd, s); return 0;
    },
    // `input()`: sin terminal, la línea se pide con prompt() (síncrono, como
    // la lectura de stdin). Cancelar es fin de archivo: EOFError en Python.
    fd_read(fd, iovs, n, nread) {
      if (fd !== 0) { dv().setUint32(nread, 0, true); return 0; }
      if (!stdin.length) {
        const line = (typeof prompt === 'function') ? prompt(out ? out.textContent.split('\n').pop() : '') : null;
        if (line != null) { stdin = enc.encode(line + '\n'); if (out) out.textContent += line + '\n'; }
      }
      let total = 0; const d = dv();
      for (let i = 0; i < n && stdin.length; i++) {
        const p = d.getUint32(iovs + 8 * i, true), l = d.getUint32(iovs + 8 * i + 4, true);
        const k = Math.min(l, stdin.length);
        u8().set(stdin.subarray(0, k), p); stdin = stdin.subarray(k); total += k;
      }
      dv().setUint32(nread, total, true); return 0;
    },
    fd_close() { return 0; },
    fd_seek() { return 70; },
    fd_fdstat_get(fd, st) {
      const d = dv(); d.setUint8(st, fd <= 2 ? 2 : 0); d.setUint16(st + 2, 0, true);
      d.setBigUint64(st + 8, 0n, true); d.setBigUint64(st + 16, 0n, true); return 0;
    },
    fd_fdstat_set_flags() { return 0; },
    fd_prestat_get() { return 8; },
    fd_prestat_dir_name() { return 8; },
    environ_sizes_get(c, s) { dv().setUint32(c, 0, true); dv().setUint32(s, 0, true); return 0; },
    environ_get() { return 0; },
    args_sizes_get(c, s) { dv().setUint32(c, 0, true); dv().setUint32(s, 0, true); return 0; },
    args_get() { return 0; },
    clock_time_get(id, prec, outp) {
      const ns = id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
      dv().setBigUint64(outp, ns, true); return 0;
    },
    clock_res_get(id, outp) { dv().setBigUint64(outp, 1000n, true); return 0; },
    random_get(p, n) { const m = u8(); for (let o = 0; o < n; o += 65536) { const b = new Uint8Array(Math.min(65536, n - o)); crypto.getRandomValues(b); m.set(b, p + o); } return 0; },
    proc_exit(code) { throw new Exit(code); },
    sched_yield() { return 0; },
    poll_oneoff() { return 52; },
  };
  // Cualquier otra llamada de WASI responde ENOSYS en vez de impedir cargar el módulo.
  const wasiImports = new Proxy(wasi, { get: (t, k) => (k in t ? t[k] : () => 52) });

  // Llama a una función `export:` del programa. Una excepción de Python no
  // capturada ya imprimió su traza y terminó con `exit`: se detiene todo.
  let dead = false;
  const call = (name, ...args) => {
    if (dead) return;
    const f = X[name];
    if (!f) return;
    try { return f(...args); } catch (e) {
      // Una excepción no capturada ya imprimió su traza y salió (Exit); un
      // trap de WebAssembly (desbordar la pila, por ejemplo) no: se informa.
      // En los dos casos el programa terminó, como terminaría el nativo.
      dead = true; stopAll();
      if (!(e instanceof Exit)) { console.error(`zython: el programa terminó: ${e}`); throw e; }
    }
  };

  // ── DOM ──
  const byId = (p, n) => {
    const id = str(p, n);
    if (id === 'window') return window;
    if (id === 'document') return document;
    if (id === 'body') return document.body;
    return document.getElementById(id);
  };
  let ev = null;             // el evento en curso (o el último)
  const listeners = [];
  const timers = new Set();
  let frameReq = 0;
  const stopAll = () => {
    for (const [t, type, f] of listeners) t.removeEventListener(type, f);
    listeners.length = 0;
    for (const t of timers) { clearTimeout(t); clearInterval(t); }
    timers.clear();
    if (frameReq) cancelAnimationFrame(frameReq);
    frameReq = 0;
  };
  const touchPos = (i, axis) => {
    const t = ev?.touches?.[i] ?? ev?.changedTouches?.[i];
    if (!t) return 0;
    const r = ev.target?.getBoundingClientRect?.();
    return axis ? t.clientY - (r ? r.top : 0) : t.clientX - (r ? r.left : 0);
  };
  const wheelScale = () => (ev?.deltaMode === 1 ? 16 : ev?.deltaMode === 2 ? window.innerHeight : 1);

  // ── canvas 2D ──
  const ctx = (h) => objs[h];
  const rgba = (r, g, b, a) => `rgba(${r},${g},${b},${a / 255})`;

  // ── fetch y WebSocket ──
  const requests = new Map();

  // ── audio ──
  let actx = null;
  const audio = () => {
    if (!actx) actx = new (window.AudioContext || window.webkitAudioContext)();
    if (actx.state === 'suspended') actx.resume();
    return actx;
  };
  let streamBuf = null;

  // ── WebGL2 ──
  let gl = null;
  const glo = (h) => objs[h] ?? null;

  const env = {
    // consola y tiempo
    web_log(p, n) { console.log(str(p, n)); },
    web_now() { return performance.now(); },
    web_time() { return Date.now() / 1000; },
    web_eval(p, n) { return ret(new Function(str(p, n))()); },

    // DOM
    web_has(p, n) { return byId(p, n) ? 1 : 0; },
    web_set_text(p, n, tp, tn) { const e = byId(p, n); if (e) e.textContent = str(tp, tn); },
    web_get_text(p, n) { return ret(byId(p, n)?.textContent ?? ''); },
    web_set_html(p, n, hp, hn) { const e = byId(p, n); if (e) e.innerHTML = str(hp, hn); },
    web_append_html(p, n, hp, hn) { const e = byId(p, n); if (e) e.insertAdjacentHTML('beforeend', str(hp, hn)); },
    web_set_attr(p, n, ap, an, vp, vn) { const e = byId(p, n); if (e) e.setAttribute(str(ap, an), str(vp, vn)); },
    web_get_attr(p, n, ap, an) { return ret(byId(p, n)?.getAttribute?.(str(ap, an)) ?? ''); },
    web_remove_attr(p, n, ap, an) { byId(p, n)?.removeAttribute?.(str(ap, an)); },
    web_set_style(p, n, ap, an, vp, vn) { const e = byId(p, n); if (e) e.style.setProperty(str(ap, an), str(vp, vn)); },
    web_add_class(p, n, cp, cn) { byId(p, n)?.classList.add(str(cp, cn)); },
    web_remove_class(p, n, cp, cn) { byId(p, n)?.classList.remove(str(cp, cn)); },
    web_toggle_class(p, n, cp, cn, on) { byId(p, n)?.classList.toggle(str(cp, cn), !!on); },
    web_has_class(p, n, cp, cn) { return byId(p, n)?.classList.contains(str(cp, cn)) ? 1 : 0; },
    web_get_value(p, n) { return ret(byId(p, n)?.value ?? ''); },
    web_set_value(p, n, vp, vn) { const e = byId(p, n); if (e) e.value = str(vp, vn); },
    web_input_number(p, n) { const e = byId(p, n); return e ? parseFloat(e.value) || 0 : 0; },
    web_get_checked(p, n) { return byId(p, n)?.checked ? 1 : 0; },
    web_set_checked(p, n, on) { const e = byId(p, n); if (e) e.checked = !!on; },
    web_create(pp, pn, tp, tn, ip, inn) {
      const parent = byId(pp, pn); if (!parent) return;
      const e = document.createElement(str(tp, tn)); const id = str(ip, inn);
      if (id) e.id = id; parent.appendChild(e);
    },
    web_remove(p, n) { byId(p, n)?.remove(); },
    web_focus(p, n) { byId(p, n)?.focus(); },
    web_blur(p, n) { byId(p, n)?.blur(); },
    web_rect(p, n, which) {
      const r = byId(p, n)?.getBoundingClientRect?.(); if (!r) return 0;
      return [r.left, r.top, r.width, r.height][which];
    },
    web_scroll_into_view(p, n) { byId(p, n)?.scrollIntoView({ block: 'nearest' }); },
    web_set_title(p, n) { document.title = str(p, n); },
    web_alert(p, n) { alert(str(p, n)); },
    web_confirm(p, n) { return confirm(str(p, n)) ? 1 : 0; },
    web_prompt(p, n, dp, dn) { return ret(prompt(str(p, n), str(dp, dn)) ?? ''); },
    web_open(p, n) { window.open(str(p, n), '_blank'); },
    web_location(which) { return ret([location.href, location.hash.slice(1), location.search.slice(1), location.pathname][which]); },
    web_set_hash(p, n) { location.hash = str(p, n); },
    web_window_size(which) { return which ? window.innerHeight : window.innerWidth; },
    web_pixel_ratio() { return window.devicePixelRatio || 1; },
    web_clipboard_write(p, n) { navigator.clipboard?.writeText(str(p, n)); },
    // Cualquier propiedad de un elemento (`el.scrollTop`, `el.volume`,
    // `el.disabled`...), como texto o como número.
    web_get_prop(p, n, kp, kn) { return ret(byId(p, n)?.[str(kp, kn)] ?? ''); },
    web_set_prop(p, n, kp, kn, vp, vn) { const e = byId(p, n); if (e) e[str(kp, kn)] = str(vp, vn); },
    web_get_prop_num(p, n, kp, kn) { return Number(byId(p, n)?.[str(kp, kn)] ?? 0) || 0; },
    web_set_prop_num(p, n, kp, kn, v) { const e = byId(p, n); if (e) e[str(kp, kn)] = v; },
    web_scroll(which) { return which ? window.scrollY : window.scrollX; },
    web_scroll_to(x, y) { window.scrollTo(x, y); },
    // Mandos (Gamepad API): se consultan en cada fotograma.
    web_gamepad_count() { return (navigator.getGamepads?.() ?? []).filter((g) => g).length; },
    web_gamepad_axis(i, a) { return navigator.getGamepads?.()[i]?.axes[a] ?? 0; },
    web_gamepad_button(i, b) { return navigator.getGamepads?.()[i]?.buttons[b]?.value ?? 0; },
    web_gamepad_id(i) { return ret(navigator.getGamepads?.()[i]?.id ?? ''); },
    web_fullscreen(p, n) { byId(p, n)?.requestFullscreen?.(); },
    web_pointer_lock(p, n) { byId(p, n)?.requestPointerLock?.(); },

    // eventos
    web_listen(p, n, tp, tn, code) {
      const t = byId(p, n); if (!t) return;
      const type = str(tp, tn);
      const f = (x) => { ev = x; call('web_event', code); };
      t.addEventListener(type, f, { passive: false }); listeners.push([t, type, f]);
    },
    web_event_type() { return ret(ev?.type ?? ''); },
    web_event_target() { return ret(ev?.target?.id ?? ''); },
    web_event_value() { return ret(ev?.target?.value ?? ''); },
    web_event_x() { return ev?.touches ? touchPos(0, 0) : ev?.offsetX ?? 0; },
    web_event_y() { return ev?.touches ? touchPos(0, 1) : ev?.offsetY ?? 0; },
    web_event_client(axis) { return axis ? ev?.clientY ?? 0 : ev?.clientX ?? 0; },
    web_event_movement(axis) { return axis ? ev?.movementY ?? 0 : ev?.movementX ?? 0; },
    web_event_button() { return ev?.button ?? 0; },
    web_event_buttons() { return ev?.buttons ?? 0; },
    web_event_wheel(axis) { return (axis ? ev?.deltaY ?? 0 : ev?.deltaX ?? 0) * wheelScale(); },
    web_event_key() { return ret(ev?.key ?? ''); },
    web_event_code() { return ret(ev?.code ?? ''); },
    web_event_key_code() { return ev?.keyCode ?? 0; },
    web_event_mods() { return (ev?.shiftKey ? 1 : 0) | (ev?.ctrlKey ? 2 : 0) | (ev?.altKey ? 4 : 0) | (ev?.metaKey ? 8 : 0); },
    web_event_repeat() { return ev?.repeat ? 1 : 0; },
    web_event_touches() { return ev?.touches?.length ?? 0; },
    web_event_touch(i, axis) { return touchPos(i, axis); },
    web_event_touch_id(i) { return (ev?.touches?.[i] ?? ev?.changedTouches?.[i])?.identifier ?? -1; },
    web_prevent_default() { ev?.preventDefault?.(); },
    web_stop_propagation() { ev?.stopPropagation?.(); },

    // tiempo: fotogramas y temporizadores
    web_request_frames() {
      if (frameReq) return;
      const tick = (t) => { frameReq = requestAnimationFrame(tick); call('web_frame', t); };
      frameReq = requestAnimationFrame(tick);
    },
    web_cancel_frames() { if (frameReq) cancelAnimationFrame(frameReq); frameReq = 0; },
    web_set_timeout(ms, code) { const t = setTimeout(() => { timers.delete(t); call('web_event', code); }, ms); timers.add(t); return t; },
    web_set_interval(ms, code) { const t = setInterval(() => call('web_event', code), ms); timers.add(t); return t; },
    web_clear_timer(t) { clearTimeout(t); clearInterval(t); timers.delete(t); },

    // almacenamiento local
    web_storage_get(p, n) { return ret(localStorage.getItem(str(p, n)) ?? ''); },
    web_storage_has(p, n) { return localStorage.getItem(str(p, n)) !== null ? 1 : 0; },
    web_storage_set(p, n, vp, vn) { localStorage.setItem(str(p, n), str(vp, vn)); },
    web_storage_remove(p, n) { localStorage.removeItem(str(p, n)); },
    web_storage_clear() { localStorage.clear(); },

    // red: fetch y WebSocket. Al terminar llaman a web_event(code).
    web_fetch(up, un, mp, mn, bp, bn, hp, hn, code) {
      const id = put({ status: 0, body: null, text: '' });
      const init = { method: str(mp, mn) || 'GET' };
      if (bn) init.body = bytes(bp, bn).slice();
      const hs = str(hp, hn);
      if (hs) { init.headers = {}; for (const l of hs.split('\n')) { const i = l.indexOf(':'); if (i > 0) init.headers[l.slice(0, i).trim()] = l.slice(i + 1).trim(); } }
      fetch(str(up, un), init).then(async (r) => {
        const o = get(id); if (!o) return;
        o.body = new Uint8Array(await r.arrayBuffer()); o.status = r.status;
      }).catch((e) => { const o = get(id); if (o) { o.status = -1; o.body = enc.encode(String(e)); } })
        .finally(() => { if (get(id)) call('web_event', code); });
      return id;
    },
    web_fetch_status(id) { return get(id)?.status ?? -1; },
    web_fetch_size(id) { return get(id)?.body?.length ?? 0; },
    web_fetch_text(id) { const b = get(id)?.body; return ret(b ? dec.decode(b) : ''); },
    web_fetch_bytes(id, p, n) { const b = get(id)?.body; if (b) u8().set(b.subarray(0, n), p); },
    web_ws_open(up, un, code) {
      const s = new WebSocket(str(up, un)); s.binaryType = 'arraybuffer';
      const o = { s, msgs: [], last: '' }; const id = put(o);
      s.onopen = () => call('web_event', code);
      s.onmessage = (m) => { o.msgs.push(typeof m.data === 'string' ? m.data : dec.decode(m.data)); call('web_event', code); };
      s.onclose = () => call('web_event', code);
      s.onerror = () => call('web_event', code);
      return id;
    },
    web_ws_state(id) { return get(id)?.s.readyState ?? 3; },
    web_ws_pending(id) { return get(id)?.msgs.length ?? 0; },
    web_ws_recv(id) { const o = get(id); return ret(o?.msgs.length ? o.msgs.shift() : ''); },
    web_ws_send(id, p, n) { get(id)?.s.send(str(p, n)); },
    web_ws_close(id) { get(id)?.s.close(); },
    web_free(id) { drop(id); },

    // canvas 2D
    web_canvas(p, n) {
      const c = byId(p, n); if (!c || !c.getContext) return 0;
      return put(c.getContext('2d'));
    },
    web_canvas_size(h, which) { const c = ctx(h)?.canvas; return c ? (which ? c.height : c.width) : 0; },
    web_set_canvas_size(h, w, hh) { const c = ctx(h).canvas; c.width = w; c.height = hh; },
    web_fill_style(h, r, g, b, a) { ctx(h).fillStyle = rgba(r, g, b, a); },
    web_stroke_style(h, r, g, b, a) { ctx(h).strokeStyle = rgba(r, g, b, a); },
    web_fill_css(h, p, n) { ctx(h).fillStyle = str(p, n); },
    web_stroke_css(h, p, n) { ctx(h).strokeStyle = str(p, n); },
    web_line_width(h, w) { ctx(h).lineWidth = w; },
    web_line_cap(h, p, n) { ctx(h).lineCap = str(p, n); },
    web_line_join(h, p, n) { ctx(h).lineJoin = str(p, n); },
    web_global_alpha(h, a) { ctx(h).globalAlpha = a; },
    web_composite(h, p, n) { ctx(h).globalCompositeOperation = str(p, n); },
    web_shadow(h, blur, r, g, b, a, dx, dy) { const c = ctx(h); c.shadowBlur = blur; c.shadowColor = rgba(r, g, b, a); c.shadowOffsetX = dx; c.shadowOffsetY = dy; },
    web_image_smoothing(h, on) { ctx(h).imageSmoothingEnabled = !!on; },
    web_fill_rect(h, x, y, w, hh) { ctx(h).fillRect(x, y, w, hh); },
    web_stroke_rect(h, x, y, w, hh) { ctx(h).strokeRect(x, y, w, hh); },
    web_clear_rect(h, x, y, w, hh) { ctx(h).clearRect(x, y, w, hh); },
    web_clear(h) { const c = ctx(h); c.save(); c.setTransform(1, 0, 0, 1, 0, 0); c.clearRect(0, 0, c.canvas.width, c.canvas.height); c.restore(); },
    web_fill_circle(h, x, y, r) { const c = ctx(h); c.beginPath(); c.arc(x, y, r, 0, 2 * Math.PI); c.fill(); },
    web_stroke_circle(h, x, y, r) { const c = ctx(h); c.beginPath(); c.arc(x, y, r, 0, 2 * Math.PI); c.stroke(); },
    web_line(h, x1, y1, x2, y2, w) { const c = ctx(h); c.lineWidth = w; c.beginPath(); c.moveTo(x1, y1); c.lineTo(x2, y2); c.stroke(); },
    web_begin_path(h) { ctx(h).beginPath(); },
    web_close_path(h) { ctx(h).closePath(); },
    web_move_to(h, x, y) { ctx(h).moveTo(x, y); },
    web_line_to(h, x, y) { ctx(h).lineTo(x, y); },
    web_arc(h, x, y, r, a0, a1, ccw) { ctx(h).arc(x, y, r, a0, a1, !!ccw); },
    web_ellipse(h, x, y, rx, ry, rot, a0, a1) { ctx(h).ellipse(x, y, rx, ry, rot, a0, a1); },
    web_quad_to(h, cx, cy, x, y) { ctx(h).quadraticCurveTo(cx, cy, x, y); },
    web_bezier_to(h, c1x, c1y, c2x, c2y, x, y) { ctx(h).bezierCurveTo(c1x, c1y, c2x, c2y, x, y); },
    web_path_rect(h, x, y, w, hh) { ctx(h).rect(x, y, w, hh); },
    web_round_rect(h, x, y, w, hh, r) { const c = ctx(h); c.beginPath(); c.roundRect(x, y, w, hh, r); },
    web_fill(h) { ctx(h).fill(); },
    web_stroke(h) { ctx(h).stroke(); },
    web_clip(h) { ctx(h).clip(); },
    web_save(h) { ctx(h).save(); },
    web_restore(h) { ctx(h).restore(); },
    web_translate(h, x, y) { ctx(h).translate(x, y); },
    web_rotate(h, a) { ctx(h).rotate(a); },
    web_scale(h, x, y) { ctx(h).scale(x, y); },
    web_set_transform(h, a, b, c, d, e, f) { ctx(h).setTransform(a, b, c, d, e, f); },
    web_font(h, p, n) { ctx(h).font = str(p, n); },
    web_text_align(h, p, n) { ctx(h).textAlign = str(p, n); },
    web_text_baseline(h, p, n) { ctx(h).textBaseline = str(p, n); },
    web_fill_text(h, p, n, x, y) { ctx(h).fillText(str(p, n), x, y); },
    web_stroke_text(h, p, n, x, y) { ctx(h).strokeText(str(p, n), x, y); },
    web_measure_text(h, p, n) { return ctx(h).measureText(str(p, n)).width; },
    // Por lotes: miles de figuras en una sola llamada. `data` es una
    // list[float] plana: x, y, w, h (rectángulos), x, y, r (círculos) o
    // x1, y1, x2, y2 (líneas).
    web_fill_rects(h, p, n) { const c = ctx(h), d = floats(p, n); for (let i = 0; i + 3 < n; i += 4) c.fillRect(d[i], d[i + 1], d[i + 2], d[i + 3]); },
    web_fill_circles(h, p, n) {
      const c = ctx(h), d = floats(p, n); c.beginPath();
      for (let i = 0; i + 2 < n; i += 3) { c.moveTo(d[i] + d[i + 2], d[i + 1]); c.arc(d[i], d[i + 1], d[i + 2], 0, 2 * Math.PI); }
      c.fill();
    },
    web_lines(h, p, n) {
      const c = ctx(h), d = floats(p, n); c.beginPath();
      for (let i = 0; i + 3 < n; i += 4) { c.moveTo(d[i], d[i + 1]); c.lineTo(d[i + 2], d[i + 3]); }
      c.stroke();
    },
    web_polyline(h, p, n, close, fill) {
      const c = ctx(h), d = floats(p, n); c.beginPath();
      for (let i = 0; i + 1 < n; i += 2) (i ? c.lineTo(d[i], d[i + 1]) : c.moveTo(d[i], d[i + 1]));
      if (close) c.closePath();
      fill ? c.fill() : c.stroke();
    },
    // Píxeles: un bytearray RGBA de w*h*4 bytes, sin copia intermedia.
    web_put_pixels(h, p, x, y, w, hh) {
      ctx(h).putImageData(new ImageData(new Uint8ClampedArray(mem.buffer, p, w * hh * 4), w, hh), x, y);
    },
    web_get_pixels(h, p, x, y, w, hh) { u8().set(ctx(h).getImageData(x, y, w, hh).data, p); },
    web_load_image(p, n) { const img = new Image(); img.crossOrigin = 'anonymous'; img.src = str(p, n); return put(img); },
    web_image_ready(h) { const i = get(h); return i && i.complete && i.naturalWidth > 0 ? 1 : 0; },
    web_image_size(h, which) { const i = get(h); return i ? (which ? i.naturalHeight || i.height : i.naturalWidth || i.width) : 0; },
    web_draw_image(h, img, x, y, w, hh) { const i = get(img); if (i) ctx(h).drawImage(i instanceof CanvasRenderingContext2D ? i.canvas : i, x, y, w, hh); },
    web_draw_image_part(h, img, sx, sy, sw, sh, x, y, w, hh) { const i = get(img); if (i) ctx(h).drawImage(i instanceof CanvasRenderingContext2D ? i.canvas : i, sx, sy, sw, sh, x, y, w, hh); },
    web_offscreen(w, hh) { const c = document.createElement('canvas'); c.width = w; c.height = hh; return put(c.getContext('2d')); },

    // audio (WebAudio)
    web_audio_time() { return actx ? actx.currentTime : 0; },
    web_audio_resume() { audio(); },
    web_audio_tone(freq, dur, vol, tp, tn) {
      const a = audio(), o = a.createOscillator(), g = a.createGain();
      o.type = str(tp, tn) || 'sine'; o.frequency.value = freq;
      g.gain.setValueAtTime(vol, a.currentTime); g.gain.exponentialRampToValueAtTime(0.0001, a.currentTime + dur);
      o.connect(g).connect(a.destination); o.start(); o.stop(a.currentTime + dur);
    },
    web_audio_samples(p, n, channels, rate) {
      const a = audio(), frames = Math.floor(n / channels), b = a.createBuffer(channels, frames, rate), d = floats(p, n);
      for (let c = 0; c < channels; c++) { const ch = b.getChannelData(c); for (let i = 0; i < frames; i++) ch[i] = d[i * channels + c]; }
      return put(b);
    },
    web_audio_load(p, n) {
      const o = { buf: null }; const id = put(o);
      fetch(str(p, n)).then((r) => r.arrayBuffer()).then((ab) => audio().decodeAudioData(ab)).then((b) => { o.buf = b; });
      return id;
    },
    web_audio_ready(h) { const o = get(h); return o && (o instanceof AudioBuffer || o.buf) ? 1 : 0; },
    web_audio_play(h, vol, loop, rate) {
      const a = audio(), o = get(h), buf = o instanceof AudioBuffer ? o : o?.buf; if (!buf) return 0;
      const s = a.createBufferSource(), g = a.createGain();
      s.buffer = buf; s.loop = !!loop; s.playbackRate.value = rate || 1; g.gain.value = vol;
      s.connect(g).connect(a.destination); s.start();
      const v = put({ s, g }); s.onended = () => drop(v); return v;
    },
    web_audio_stop(v) { const o = get(v); if (o?.s) { try { o.s.stop(); } catch (_) {} drop(v); } },
    web_audio_volume(v, vol) { const o = get(v); if (o?.g) o.g.gain.value = vol; },
    // Síntesis en tiempo real: el navegador pide `frames` muestras llamando al
    // export web_audio(frames, channels), y el programa responde con
    // audio_write(list[float]) (entrelazadas).
    web_audio_stream(rate, frames, channels) {
      const a = audio(); const node = a.createScriptProcessor(frames, 0, channels);
      node.onaudioprocess = (e) => {
        streamBuf = e.outputBuffer; call('web_audio', frames, channels); streamBuf = null;
      };
      node.connect(a.destination); return put(node);
    },
    web_audio_write(p, n) {
      if (!streamBuf) return;
      const ch = streamBuf.numberOfChannels, d = floats(p, n), frames = Math.min(streamBuf.length, Math.floor(n / ch));
      for (let c = 0; c < ch; c++) { const o = streamBuf.getChannelData(c); for (let i = 0; i < frames; i++) o[i] = d[i * ch + c]; }
    },

    // ── WebGL2 (webgl.py): los objetos de GL son enteros de la tabla ──
    gl_context(p, n, alpha, depth, stencil, aa) {
      const c = byId(p, n); if (!c) return 0;
      gl = c.getContext('webgl2', { alpha: !!alpha, depth: !!depth, stencil: !!stencil, antialias: !!aa, premultipliedAlpha: false });
      return gl ? 1 : 0;
    },
    gl_drawing_size(which) { return which ? gl.drawingBufferHeight : gl.drawingBufferWidth; },
    gl_get_error() { return gl.getError(); },
    gl_get_parameter_i(p) { const v = gl.getParameter(p); return typeof v === 'number' ? v : v ? 1 : 0; },
    gl_get_string(p) { return ret(gl.getParameter(p) ?? ''); },
    gl_viewport(x, y, w, h) { gl.viewport(x, y, w, h); },
    gl_scissor(x, y, w, h) { gl.scissor(x, y, w, h); },
    gl_clear_color(r, g, b, a) { gl.clearColor(r, g, b, a); },
    gl_clear_depth(d) { gl.clearDepth(d); },
    gl_clear_stencil(s) { gl.clearStencil(s); },
    gl_clear(mask) { gl.clear(mask); },
    gl_enable(cap) { gl.enable(cap); },
    gl_disable(cap) { gl.disable(cap); },
    gl_blend_func(s, d) { gl.blendFunc(s, d); },
    gl_blend_func_separate(sr, dr, sa, da) { gl.blendFuncSeparate(sr, dr, sa, da); },
    gl_blend_equation(m) { gl.blendEquation(m); },
    gl_blend_color(r, g, b, a) { gl.blendColor(r, g, b, a); },
    gl_depth_func(f) { gl.depthFunc(f); },
    gl_depth_mask(on) { gl.depthMask(!!on); },
    gl_depth_range(n, f) { gl.depthRange(n, f); },
    gl_color_mask(r, g, b, a) { gl.colorMask(!!r, !!g, !!b, !!a); },
    gl_stencil_func(f, ref, mask) { gl.stencilFunc(f, ref, mask); },
    gl_stencil_op(f, zf, zp) { gl.stencilOp(f, zf, zp); },
    gl_stencil_mask(m) { gl.stencilMask(m); },
    gl_cull_face(m) { gl.cullFace(m); },
    gl_front_face(m) { gl.frontFace(m); },
    gl_line_width(w) { gl.lineWidth(w); },
    gl_polygon_offset(f, u) { gl.polygonOffset(f, u); },
    gl_pixel_storei(p, v) { gl.pixelStorei(p, v); },
    gl_hint(t, m) { gl.hint(t, m); },
    gl_flush() { gl.flush(); },
    gl_finish() { gl.finish(); },

    gl_create_shader(t) { return put(gl.createShader(t)); },
    gl_shader_source(s, p, n) { gl.shaderSource(glo(s), str(p, n)); },
    gl_compile_shader(s) { gl.compileShader(glo(s)); },
    gl_shader_ok(s) { return gl.getShaderParameter(glo(s), gl.COMPILE_STATUS) ? 1 : 0; },
    gl_shader_log(s) { return ret(gl.getShaderInfoLog(glo(s)) ?? ''); },
    gl_delete_shader(s) { gl.deleteShader(glo(s)); drop(s); },
    gl_create_program() { return put(gl.createProgram()); },
    gl_attach_shader(pr, s) { gl.attachShader(glo(pr), glo(s)); },
    gl_detach_shader(pr, s) { gl.detachShader(glo(pr), glo(s)); },
    gl_link_program(pr) { gl.linkProgram(glo(pr)); },
    gl_program_ok(pr) { return gl.getProgramParameter(glo(pr), gl.LINK_STATUS) ? 1 : 0; },
    gl_program_log(pr) { return ret(gl.getProgramInfoLog(glo(pr)) ?? ''); },
    gl_use_program(pr) { gl.useProgram(glo(pr)); },
    gl_delete_program(pr) { gl.deleteProgram(glo(pr)); drop(pr); },
    gl_bind_attrib_location(pr, i, p, n) { gl.bindAttribLocation(glo(pr), i, str(p, n)); },
    gl_get_attrib_location(pr, p, n) { return gl.getAttribLocation(glo(pr), str(p, n)); },
    gl_get_uniform_location(pr, p, n) { return put(gl.getUniformLocation(glo(pr), str(p, n))); },
    gl_get_uniform_block_index(pr, p, n) { return gl.getUniformBlockIndex(glo(pr), str(p, n)); },
    gl_uniform_block_binding(pr, i, b) { gl.uniformBlockBinding(glo(pr), i, b); },
    gl_transform_feedback_varyings(pr, p, n, mode) { gl.transformFeedbackVaryings(glo(pr), str(p, n).split(','), mode); },

    gl_uniform1f(l, x) { gl.uniform1f(glo(l), x); },
    gl_uniform2f(l, x, y) { gl.uniform2f(glo(l), x, y); },
    gl_uniform3f(l, x, y, z) { gl.uniform3f(glo(l), x, y, z); },
    gl_uniform4f(l, x, y, z, w) { gl.uniform4f(glo(l), x, y, z, w); },
    gl_uniform1i(l, x) { gl.uniform1i(glo(l), x); },
    gl_uniform2i(l, x, y) { gl.uniform2i(glo(l), x, y); },
    gl_uniform3i(l, x, y, z) { gl.uniform3i(glo(l), x, y, z); },
    gl_uniform4i(l, x, y, z, w) { gl.uniform4i(glo(l), x, y, z, w); },
    gl_uniform1ui(l, x) { gl.uniform1ui(glo(l), x); },
    gl_uniform_fv(l, size, p, n) {
      const d = floats32(p, n);
      [null, gl.uniform1fv, gl.uniform2fv, gl.uniform3fv, gl.uniform4fv][size].call(gl, glo(l), d, 0, n);
    },
    gl_uniform_iv(l, size, p, n) {
      const d = ints(p, n);
      [null, gl.uniform1iv, gl.uniform2iv, gl.uniform3iv, gl.uniform4iv][size].call(gl, glo(l), d);
    },
    gl_uniform_matrix_fv(l, size, transpose, p, n) {
      const d = floats32(p, n);
      [null, null, gl.uniformMatrix2fv, gl.uniformMatrix3fv, gl.uniformMatrix4fv][size].call(gl, glo(l), !!transpose, d, 0, n);
    },

    gl_create_buffer() { return put(gl.createBuffer()); },
    gl_bind_buffer(t, b) { gl.bindBuffer(t, glo(b)); },
    gl_bind_buffer_base(t, i, b) { gl.bindBufferBase(t, i, glo(b)); },
    gl_delete_buffer(b) { gl.deleteBuffer(glo(b)); drop(b); },
    gl_buffer_size(t, size, usage) { gl.bufferData(t, size, usage); },
    // list[float] → f32 en la GPU; list[int] → u32/u16/i32; bytearray tal cual.
    gl_buffer_floats(t, p, n, usage) { gl.bufferData(t, floats32(p, n), usage, 0, n); },
    gl_buffer_ints(t, p, n, kind, usage) { gl.bufferData(t, ints(p, n, [Uint32Array, Uint16Array, Int32Array, Uint8Array][kind]), usage); },
    gl_buffer_bytes(t, p, n, usage) { gl.bufferData(t, bytes(p, n), usage); },
    gl_buffer_sub_floats(t, off, p, n) { gl.bufferSubData(t, off, floats32(p, n), 0, n); },
    gl_buffer_sub_ints(t, off, p, n, kind) { gl.bufferSubData(t, off, ints(p, n, [Uint32Array, Uint16Array, Int32Array, Uint8Array][kind])); },
    gl_buffer_sub_bytes(t, off, p, n) { gl.bufferSubData(t, off, bytes(p, n)); },

    gl_create_vertex_array() { return put(gl.createVertexArray()); },
    gl_bind_vertex_array(v) { gl.bindVertexArray(glo(v)); },
    gl_delete_vertex_array(v) { gl.deleteVertexArray(glo(v)); drop(v); },
    gl_enable_vertex_attrib_array(i) { gl.enableVertexAttribArray(i); },
    gl_disable_vertex_attrib_array(i) { gl.disableVertexAttribArray(i); },
    gl_vertex_attrib_pointer(i, size, type, norm, stride, off) { gl.vertexAttribPointer(i, size, type, !!norm, stride, off); },
    gl_vertex_attrib_ipointer(i, size, type, stride, off) { gl.vertexAttribIPointer(i, size, type, stride, off); },
    gl_vertex_attrib_divisor(i, d) { gl.vertexAttribDivisor(i, d); },
    gl_vertex_attrib4f(i, x, y, z, w) { gl.vertexAttrib4f(i, x, y, z, w); },

    gl_draw_arrays(m, first, count) { gl.drawArrays(m, first, count); },
    gl_draw_elements(m, count, type, off) { gl.drawElements(m, count, type, off); },
    gl_draw_arrays_instanced(m, first, count, inst) { gl.drawArraysInstanced(m, first, count, inst); },
    gl_draw_elements_instanced(m, count, type, off, inst) { gl.drawElementsInstanced(m, count, type, off, inst); },
    gl_draw_buffers(p, n) { gl.drawBuffers(Array.from(ints(p, n))); },
    gl_read_buffer(src) { gl.readBuffer(src); },

    gl_create_texture() { return put(gl.createTexture()); },
    gl_bind_texture(t, tex) { gl.bindTexture(t, glo(tex)); },
    gl_active_texture(u) { gl.activeTexture(u); },
    gl_delete_texture(t) { gl.deleteTexture(glo(t)); drop(t); },
    gl_tex_parameteri(t, p, v) { gl.texParameteri(t, p, v); },
    gl_tex_parameterf(t, p, v) { gl.texParameterf(t, p, v); },
    gl_generate_mipmap(t) { gl.generateMipmap(t); },
    gl_tex_storage_2d(t, levels, fmt, w, h) { gl.texStorage2D(t, levels, fmt, w, h); },
    gl_tex_storage_3d(t, levels, fmt, w, h, d) { gl.texStorage3D(t, levels, fmt, w, h, d); },
    gl_tex_image_2d(t, level, ifmt, w, h, fmt, type, p, n) { gl.texImage2D(t, level, ifmt, w, h, 0, fmt, type, n ? bytes(p, n) : null); },
    gl_tex_image_2d_floats(t, level, ifmt, w, h, fmt, p, n) { gl.texImage2D(t, level, ifmt, w, h, 0, fmt, gl.FLOAT, floats32(p, n).subarray(0, n)); },
    gl_tex_sub_image_2d(t, level, x, y, w, h, fmt, type, p, n) { gl.texSubImage2D(t, level, x, y, w, h, fmt, type, bytes(p, n)); },
    gl_tex_image_3d(t, level, ifmt, w, h, d, fmt, type, p, n) { gl.texImage3D(t, level, ifmt, w, h, d, 0, fmt, type, n ? bytes(p, n) : null); },
    gl_tex_sub_image_3d(t, level, x, y, z, w, h, d, fmt, type, p, n) { gl.texSubImage3D(t, level, x, y, z, w, h, d, fmt, type, bytes(p, n)); },
    gl_tex_image_source(t, level, ifmt, fmt, type, img) { const i = get(img); if (i) gl.texImage2D(t, level, ifmt, fmt, type, i instanceof CanvasRenderingContext2D ? i.canvas : i); },
    gl_copy_tex_sub_image_2d(t, level, xo, yo, x, y, w, h) { gl.copyTexSubImage2D(t, level, xo, yo, x, y, w, h); },

    gl_create_framebuffer() { return put(gl.createFramebuffer()); },
    gl_bind_framebuffer(t, f) { gl.bindFramebuffer(t, glo(f)); },
    gl_delete_framebuffer(f) { gl.deleteFramebuffer(glo(f)); drop(f); },
    gl_framebuffer_texture_2d(t, att, tt, tex, level) { gl.framebufferTexture2D(t, att, tt, glo(tex), level); },
    gl_framebuffer_texture_layer(t, att, tex, level, layer) { gl.framebufferTextureLayer(t, att, glo(tex), level, layer); },
    gl_check_framebuffer_status(t) { return gl.checkFramebufferStatus(t); },
    gl_create_renderbuffer() { return put(gl.createRenderbuffer()); },
    gl_bind_renderbuffer(t, r) { gl.bindRenderbuffer(t, glo(r)); },
    gl_delete_renderbuffer(r) { gl.deleteRenderbuffer(glo(r)); drop(r); },
    gl_renderbuffer_storage(t, fmt, w, h) { gl.renderbufferStorage(t, fmt, w, h); },
    gl_renderbuffer_storage_multisample(t, s, fmt, w, h) { gl.renderbufferStorageMultisample(t, s, fmt, w, h); },
    gl_framebuffer_renderbuffer(t, att, rt, r) { gl.framebufferRenderbuffer(t, att, rt, glo(r)); },
    gl_blit_framebuffer(sx0, sy0, sx1, sy1, dx0, dy0, dx1, dy1, mask, filter) { gl.blitFramebuffer(sx0, sy0, sx1, sy1, dx0, dy0, dx1, dy1, mask, filter); },
    gl_read_pixels(x, y, w, h, fmt, type, p, n) { gl.readPixels(x, y, w, h, fmt, type, bytes(p, n)); },

    gl_create_query() { return put(gl.createQuery()); },
    gl_begin_query(t, q) { gl.beginQuery(t, glo(q)); },
    gl_end_query(t) { gl.endQuery(t); },
    gl_query_result(q) { return gl.getQueryParameter(glo(q), gl.QUERY_RESULT); },
    gl_query_ready(q) { return gl.getQueryParameter(glo(q), gl.QUERY_RESULT_AVAILABLE) ? 1 : 0; },
    gl_delete_query(q) { gl.deleteQuery(glo(q)); drop(q); },
    gl_create_transform_feedback() { return put(gl.createTransformFeedback()); },
    gl_bind_transform_feedback(t, f) { gl.bindTransformFeedback(t, glo(f)); },
    gl_begin_transform_feedback(m) { gl.beginTransformFeedback(m); },
    gl_end_transform_feedback() { gl.endTransformFeedback(); },
    gl_create_sampler() { return put(gl.createSampler()); },
    gl_bind_sampler(u, s) { gl.bindSampler(u, glo(s)); },
    gl_sampler_parameteri(s, p, v) { gl.samplerParameteri(glo(s), p, v); },
    gl_get_extension(p, n) { return gl.getExtension(str(p, n)) ? 1 : 0; },
  };

  // Imports del usuario: `start(url, {imports: {mi_funcion(...) {...}}})`.
  // Reciben los argumentos con la misma convención y pueden usar `helpers`.
  const helpers = { str, cstr, ret, floats, ints, bytes, put, get, drop, u8, f64, call: (n, ...a) => call(n, ...a) };
  const user = typeof opts.imports === 'function' ? opts.imports(helpers) : (opts.imports ?? {});
  // Un ejecutable fusionado (`zy build --target web a.py b.py`): cada
  // compartimento corre en su propia pila suspendible (JSPI) y esperar es
  // suspender la pila hasta que otro compartimento envíe o cierre algo.
  // Los que esperan, por compartimento: un envío despierta solo al que
  // espera ese canal (`zy_notify_one`); una conexión o un cierre, a todos.
  let waiters = new Map();
  class CompDied extends Error {}
  const jspi = typeof WebAssembly.Suspending === 'function' && typeof WebAssembly.promising === 'function';
  if (jspi) env.zy_wait = new WebAssembly.Suspending((i) => new Promise((r) => waiters.set(i, r)));
  else env.zy_wait = () => { throw new Error('zython.js: este navegador no tiene JSPI (WebAssembly.Suspending), que necesitan los programas fusionados'); };
  env.zy_notify = () => { const w = waiters; waiters = new Map(); for (const r of w.values()) r(); };
  env.zy_notify_one = (i) => { const r = waiters.get(i); if (r) { waiters.delete(i); r(); } };
  env.zy_comp_die = () => { throw new CompDied(); };
  Object.assign(env, user);
  // Un import que nadie implementa no impide cargar: falla al llamarlo, con su nombre.
  const envImports = new Proxy(env, {
    get: (t, k) => (k in t ? t[k] : () => { throw new Error(`zython.js: el programa llama a "${String(k)}", que no está implementada (pásala en start(url, {imports}))`); }),
  });

  // La versión con hilos, si la hay y la página lo permite.
  if (typeof crossOriginIsolated !== 'undefined' && crossOriginIsolated && opts.threads !== false) {
    const turl = url.replace(/\.wasm$/, '.threads.wasm');
    const tres = await fetch(turl).catch(() => null);
    if (tres && tres.ok) {
      const mod = await WebAssembly.compile(await tres.arrayBuffer());
      const memory = new WebAssembly.Memory({ initial: 2048, maximum: 65536, shared: true });
      env.memory = memory;
      mem = memory;
      const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: wasiImports, env: envImports });
      X = inst.exports;
      try { X._start(); } catch (e) { if (e instanceof Exit) { if (e.code !== 0) { dead = true; stopAll(); } } else throw e; }
      const n = X.zy_comp_count ? X.zy_comp_count() : 0;
      if (n > 0 && !dead) {
        const base = memory.grow((n * ZY_STACK) / 65536) * 65536;
        X.zy_threads_init();
        await new Promise((resolve) => {
          let left = n;
          for (let i = 0; i < n; i++) {
            const w = new Worker(new URL(import.meta.url), { type: 'module' });
            w.onmessage = (ev) => {
              const m = ev.data;
              if (m.out !== undefined) for (const b of m.bytes) emit(m.out, td.decode(b));
              if (m.exit !== undefined && m.exit !== 0) { dead = true; stopAll(); }
              if (m.done !== undefined) { w.terminate(); if (--left === 0) resolve(); }
            };
            w.postMessage({ mod, memory, i, sp: base + (i + 1) * ZY_STACK - 16 });
          }
        });
      }
      return { instance: inst, exports: X, helpers };
    }
  }

  const src = await (await fetch(url)).arrayBuffer();
  const r = await WebAssembly.instantiate(src, { wasi_snapshot_preview1: wasiImports, env: envImports });
  X = r.instance.exports; mem = X.memory;
  try { X._start(); } catch (e) { if (e instanceof Exit) { if (e.code !== 0) { dead = true; stopAll(); } } else throw e; }
  if (X.zy_comp_count && !dead) {
    if (!jspi) env.zy_wait();
    const run = WebAssembly.promising(X.zy_comp_run);
    const all = [];
    for (let i = 0, n = X.zy_comp_count(); i < n; i++) {
      all.push(run(i).catch((e) => {
        // Una excepción sin capturar termina el compartimento: sus
        // conexiones se cierran, como las de un proceso que muere.
        if (!(e instanceof CompDied)) throw e;
        X.zy_comp_closed(i);
      }));
    }
    await Promise.all(all);
  }
  return { instance: r.instance, exports: X, helpers };
}
