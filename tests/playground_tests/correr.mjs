// Ejecuta un programa con zyplay.wasm en Node (lo mismo que hace el Worker
// del playground) e imprime su salida como la daría Python.
import { existsSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '..', '..');
const candidates = [
  process.env.ZYTHON_SITE_DIR,
  resolve(root, 'zython-site-dist'),
  resolve(root, '..', 'WebSite', 'zython-site-dist'),
  resolve(root, '..', '..', 'WebSite', 'zython-site-dist'),
].filter(Boolean);
const site = candidates.find((p) => existsSync(resolve(p, 'assets/js/zyplay-core.mjs')));
if (!site) {
  process.stderr.write('correr.mjs: website directory not found (set ZYTHON_SITE_DIR)\n');
  process.exit(2);
}

const { runSource } = await import(pathToFileURL(resolve(site, 'assets/js/zyplay-core.mjs')).href);
const wasm = readFileSync(resolve(site, 'assets/wasm/zyplay.wasm'));
const mod = await WebAssembly.compile(wasm);
const res = await runSource(mod, readFileSync(process.argv[2], 'utf8'));
if (res.stdout) process.stdout.write(res.stdout + '\n');
if (res.stderr) process.stderr.write(res.stderr + '\n');
if (process.env.ZYPLAY_TIMES) process.stderr.write(`compile ${res.compileMs?.toFixed(1)} ms, run ${res.ms?.toFixed(1)} ms\n`);
process.exit(res.exitCode);
