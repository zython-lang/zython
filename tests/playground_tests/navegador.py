"""El playground en Firefox headless: compila y ejecuta programas con
zyplay.wasm dentro del navegador (directamente y por el Web Worker del sitio)
y compara con CPython.

    python3 navegador.py prog1.py prog2.py ...

Sale con 0 si todos coinciden.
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

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SITE = os.environ.get("ZYTHON_SITE_DIR") or next(
    (p for p in [
        os.path.join(ROOT, "zython-site-dist"),
        os.path.join(ROOT, "..", "WebSite", "zython-site-dist"),
        os.path.join(ROOT, "..", "..", "WebSite", "zython-site-dist"),
    ] if os.path.isdir(os.path.join(p, "assets", "js"))),
    os.path.join(ROOT, "zython-site-dist"),
)
PROGS = sys.argv[1:]
SOURCES = [open(p).read() for p in PROGS]

PAGE = """<!doctype html><meta charset=utf-8><script type=module>
import { runSource } from '/assets/js/zyplay-core.mjs';
const post = (k, v) => fetch('/__r', {method: 'POST', body: JSON.stringify([k, v])});
try {
  const mod = await WebAssembly.compileStreaming(fetch('/assets/wasm/zyplay.wasm'));
  const srcs = %s;
  for (let i = 0; i < srcs.length; i++) await post('direct' + i, await runSource(mod, srcs[i]));
  // El camino del sitio: un Worker de módulo por ejecución.
  const w = new Worker('/assets/js/zyplay-worker.mjs', {type: 'module'});
  const res = await new Promise((ok) => { w.onmessage = (e) => ok(e.data); w.onerror = (e) => ok({stderr: 'worker: ' + e.message, exitCode: 99}); w.postMessage({source: srcs[0]}); });
  await post('worker0', res);
} catch (e) { await post('error', String(e)); }
await post('done', null);
</script>""" % json.dumps(SOURCES)

results = {}
done = threading.Event()


class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=SITE, **k)

    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path == "/__test":
            body = PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def guess_type(self, path):
        if path.endswith(".mjs"):
            return "text/javascript"
        return super().guess_type(path)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        k, v = json.loads(self.rfile.read(n))
        results[k] = v
        self.send_response(204)
        self.end_headers()
        if k == "done":
            done.set()


class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


srv = S(("127.0.0.1", 0), H)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
prof = tempfile.mkdtemp(prefix="zyplayff", dir=HERE)
with open(os.path.join(prof, "user.js"), "w") as f:
    f.write('user_pref("browser.shell.checkDefaultBrowser", false);\n')
    f.write('user_pref("datareporting.policy.dataSubmissionEnabled", false);\n')
ff = subprocess.Popen(["firefox", "--headless", "--no-remote", "--profile", prof, f"http://127.0.0.1:{port}/__test"],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
done.wait(300)
ff.terminate()
try:
    ff.wait(5)
except subprocess.TimeoutExpired:
    ff.kill()
srv.shutdown()
shutil.rmtree(prof, ignore_errors=True)

fail = 0
if "error" in results:
    print("### FAIL página:", results["error"])
    fail += 1
for i, p in enumerate(PROGS):
    py = subprocess.run(["python3", p], capture_output=True, text=True)
    want = py.stdout.rstrip("\n")
    for k in ("direct%d" % i,) + (("worker0",) if i == 0 else ()):
        r = results.get(k)
        if r is None:
            print("### FAIL %s (%s): sin resultado" % (os.path.basename(p), k))
            fail += 1
            continue
        if r["stdout"] != want or (r["exitCode"] != 0) != (py.returncode != 0):
            print("### FAIL %s (%s)" % (os.path.basename(p), k))
            print("  esperado:", want[:200])
            print("  obtenido:", r["stdout"][:200], r.get("stderr", "")[:200])
            fail += 1
        else:
            ms = r.get("ms")
            print("ok %s (%s)%s" % (os.path.basename(p), k, "" if ms is None else " %.0f ms" % ms))
print("navegador: %d mal" % fail)
sys.exit(1 if fail else 0)
