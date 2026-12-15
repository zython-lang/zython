"""Ejecuta un programa Zython compilado con `--target web` en Firefox headless y
devuelve lo que imprimió, lo que registró con console.log y los errores de JS.

    python3 browser.py <dir web> [segundos]

La página de prueba carga `zython.js` con la salida estándar y la consola
redirigidas a este servidor (POST /__log). El programa termina la prueba
llamando al import `test_done()` (declarado en el propio programa con
`"js: test_done"`); si no, se corta a los [segundos].

Salida: una línea por evento, `out: ...`, `log: ...`, `err: ...`.
"""
import http.server
import json
import os
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import time

WEB = os.path.abspath(sys.argv[1])
LIMIT = float(sys.argv[2]) if len(sys.argv) > 2 else 15.0
# Con un tercer argumento, "pagina:<ms>", se usa el index.html del propio
# programa (un ejemplo) con la captura inyectada, y a los <ms> se informa del
# texto visible de la página y se termina.
PAGE_MODE = sys.argv[3] if len(sys.argv) > 3 else ""
# Un cuarto argumento opcional es JavaScript que se ejecuta un segundo después
# de cargar la página (simular teclas, clics...).
PAGE_SCRIPT = sys.argv[4] if len(sys.argv) > 4 else ""

CAPTURE = """<script>
(() => {
let seq = 100000;
const post = (k, v) => fetch('/__log', {method: 'POST', body: JSON.stringify([seq++, k, String(v)])});
const ol = console.log, oe = console.error;
console.log = (...a) => { post('log', a.join(' ')); ol(...a); };
console.error = (...a) => { post('err', a.join(' ')); oe(...a); };
window.addEventListener('error', (e) => post('err', e.message));
window.addEventListener('unhandledrejection', (e) => post('err', e.reason && (e.reason.stack || e.reason)));
setTimeout(() => {
  post('out', document.body.innerText);
  // Dentro de un fotograma, después del dibujo del programa: el búfer de
  // WebGL todavía tiene la imagen.
  requestAnimationFrame(() => {
    const c = document.querySelector('canvas');
    if (c) post('png', c.toDataURL('image/png'));
    setTimeout(() => post('done', ''), 300);
  });
}, %MS%);
})();
</script>"""

PAGE = """<!doctype html><html><head><meta charset="utf-8"></head><body>
<canvas id="c" width="64" height="48"></canvas>
<canvas id="g" width="32" height="32"></canvas>
<input id="inp" value="hola mundo"><input id="num" value="41.5">
<input id="chk" type="checkbox" checked>
<div id="d">texto <b>inicial</b></div><button id="b">boton</button>
<script type="module">
let seq = 0;
const post = (k, v) => fetch('/__log', {method: 'POST', body: JSON.stringify([seq++, k, String(v)])});
console.log = (...a) => post('log', a.join(' '));
console.error = (...a) => post('err', a.join(' '));
window.addEventListener('error', (e) => post('err', e.message));
window.addEventListener('unhandledrejection', (e) => post('err', e.reason && (e.reason.stack || e.reason)));
let text = '';
const cons = { get textContent() { return text; }, set textContent(v) { post('out', v.slice(text.length)); text = v; } };
window.__zy_click = (id) => document.getElementById(id).click();
try {
  const m = await import('./zython.js');
  const r = await m.start('app.wasm', { console: cons, imports: ({ ret, str, u8 }) => ({
    test_done() { setTimeout(() => post('done', ''), 50); },
    test_echo(p, n) { return ret('eco:' + str(p, n)); },
    test_mem_kb() { return u8().byteLength / 1024; },
  }) });
  // Un programa fusionado termina cuando terminan todos sus compartimentos,
  // que es cuando `start` resuelve.
  if (r.exports.zy_comp_count) setTimeout(() => post('done', ''), 50);
} catch (e) { post('err', e.stack || e); }
</script></body></html>"""

events = []
done = threading.Event()


class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=WEB, **k)

    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path.startswith("/__page"):
            if PAGE_MODE.startswith("pagina:"):
                ms = PAGE_MODE.split(":", 1)[1]
                html = open(os.path.join(WEB, "index.html"), encoding="utf-8").read()
                html = html.replace("<head>", "<head>" + CAPTURE.replace("%MS%", ms), 1)
                if PAGE_SCRIPT:
                    html = html.replace("</body>", "<script>setTimeout(async () => {" + PAGE_SCRIPT + "}, 1000);</script></body>", 1)
                b = html.encode()
            else:
                b = PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
            return
        if self.path.startswith("/__echo"):
            b = b"respuesta del servidor"
            self.send_response(200)
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
            return
        super().do_GET()

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n)
        if self.path.startswith("/__log"):
            seq, kind, text = json.loads(body)
            if kind == "png":
                import base64
                shot = os.path.join(os.path.dirname(WEB), "captura.png")
                with open(shot, "wb") as f:
                    f.write(base64.b64decode(text.split(",", 1)[1]))
                kind, text = "log", "captura: " + shot
            events.append((seq, kind, text))
            if kind == "done":
                done.set()
            b = b""
        else:
            b = b"POST:" + body
        self.send_response(200)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        # Aislamiento de origen cruzado: con él la página puede usar
        # memoria compartida y un programa fusionado corre con hilos
        # (`app.threads.wasm`). `ZY_COI=0` lo quita (y se usa JSPI).
        if os.environ.get("ZY_COI", "1") != "0":
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        super().end_headers()


class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


srv = S(("127.0.0.1", 0), H)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()

prof = tempfile.mkdtemp(prefix="zyff", dir=os.path.dirname(os.path.abspath(__file__)))
with open(os.path.join(prof, "user.js"), "w") as f:
    f.write('user_pref("browser.shell.checkDefaultBrowser", false);\n')
    f.write('user_pref("datareporting.policy.dataSubmissionEnabled", false);\n')
    f.write('user_pref("dom.disable_open_during_load", false);\n')
    f.write('user_pref("webgl.force-enabled", true);\n')
    f.write('user_pref("media.autoplay.default", 0);\n')
    f.write('user_pref("media.autoplay.blocking_policy", 0);\n')
ff = subprocess.Popen(["firefox", "--headless", "--no-remote", "--profile", prof,
                       f"http://127.0.0.1:{port}/__page"],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
t0 = time.time()
done.wait(LIMIT)
time.sleep(0.2)
ff.terminate()
try:
    ff.wait(5)
except subprocess.TimeoutExpired:
    ff.kill()
srv.shutdown()
shutil.rmtree(prof, ignore_errors=True)

out = ""
for seq, kind, text in sorted(events):
    if kind == "out":
        out += text
    elif kind == "done":
        pass
    else:
        print(f"{kind}: {text}")
for line in out.splitlines():
    print(f"out: {line}")
if not done.is_set():
    print("err: timeout")
