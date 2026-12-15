"""Which of Zython's own standard-library modules CPython's original replaces.

For every module of `stdlib/` that is plain Python in CPython (a `<m>.py` or a
package `<m>/` in its `Lib/`), this builds a copy of `stdlib/` in which the
module is CPython's original, and compiles with it (`ZYTHON_STDLIB=<copy>`):

  * a probe, `import <m>`;
  * a program that uses the module (`tools/stdlib_swap_usage/<m>.py`, if any);
  * every program of the test directories that imports the module.

Each run is compared with `python3 -I` and recorded as OK, a difference, or the
first compiler error with the number of distinct Zig errors. A module is
GREEN when the probe, the usage program and every program that imports it print
what CPython prints, or fail exactly as they already failed with the own module
(a failure that has nothing to do with the module).

    python3 tools/stdlib_swap.py [--zy PATH] [--md out.md] [--json out.json]
                                 [--apply] [module ...]
    python3 tools/stdlib_swap.py --report
    python3 tools/stdlib_swap.py --names

Every run merges its measurements into `tests/stdlib_swap/results.json`;
`--report` regenerates `tests/stdlib_swap/SWAP.md` from that file and from
what `stdlib/` holds now, without compiling anything. `--names` reads the
originals of the pending modules (and the modules they import that Zython does
not have) with `ast` and lists the names they use that Zython's modules do not
define, in `tests/stdlib_swap/NAMES.md`.

`--apply` makes the swap real for the GREEN modules, one commit each: the own
file is removed, the original is copied unchanged into `stdlib/cpython/` and
listed in `stdlib/cpython/CHANGES.md`.
"""
import argparse
import glob
import json
import os
import re
import resource
import shutil
import subprocess
import sys
import sysconfig
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
LIB = sysconfig.get_paths()["stdlib"]
RESULTS = os.path.join(ROOT, "tests", "stdlib_swap", "results.json")
REPORT = os.path.join(ROOT, "tests", "stdlib_swap", "SWAP.md")
NAMES = os.path.join(ROOT, "tests", "stdlib_swap", "NAMES.md")
TEST_DIRS = ["perf_tests", "fase_a_tests", "stdlib_bugs", "corpus", "features", "mem_tests"]
SKIP_OWN = {"cpython", "_ext", "math", "lumo", "pyexpat", "__pycache__"}


def own_modules():
    """Own modules (stdlib/*.py and packages) that CPython has as Python."""
    out = []
    for name in sorted(os.listdir(os.path.join(ROOT, "stdlib"))):
        if name in SKIP_OWN:
            continue
        path = os.path.join(ROOT, "stdlib", name)
        if os.path.isdir(path):
            mod = name
            if not os.path.exists(os.path.join(path, "__init__.py")) and mod != "collections":
                continue
        elif name.endswith(".py"):
            mod = name[:-3]
        else:
            continue
        if os.path.exists(os.path.join(LIB, mod + ".py")) or os.path.exists(os.path.join(LIB, mod, "__init__.py")):
            out.append(mod)
    return out


def importers(mod):
    pat = re.compile(r"^\s*import\s+[\w., ]*\b%s\b|^\s*from\s+%s(\.|\s)" % (re.escape(mod), re.escape(mod)), re.M)
    found = []
    for d in TEST_DIRS:
        for f in sorted(glob.glob(os.path.join(ROOT, "tests", d, "*"))):
            if f.endswith((".py", ".zy")) and os.path.isfile(f):
                try:
                    if pat.search(open(f, errors="replace").read()):
                        found.append(f)
                except OSError:
                    pass
    return found


def original_files(mod):
    """[(source path, path relative to stdlib/cpython)] of the original."""
    out = []
    # Its pure-Python companions (`_py_abc.py`, `_pydatetime.py`, ...).
    for comp in ("_py_%s.py" % mod, "_py%s.py" % mod, "_%s.py" % mod, "_%s_metadata.py" % mod):
        if os.path.exists(os.path.join(LIB, comp)):
            out.append((os.path.join(LIB, comp), comp))
    single = os.path.join(LIB, mod + ".py")
    if os.path.exists(single):
        return out + [(single, mod + ".py")]
    base = os.path.join(LIB, mod)
    for dp, dns, fns in os.walk(base):
        dns[:] = [d for d in dns if d not in ("__pycache__", "test", "tests", "idle_test")]
        for fn in fns:
            if fn.endswith(".py"):
                p = os.path.join(dp, fn)
                out.append((p, os.path.relpath(p, LIB)))
    return out


def make_stdlib(mod, dest):
    shutil.copytree(os.path.join(ROOT, "stdlib"), dest, ignore=shutil.ignore_patterns("__pycache__"))
    own_file = os.path.join(dest, mod + ".py")
    own_dir = os.path.join(dest, mod)
    if os.path.exists(own_file):
        os.remove(own_file)
    if os.path.isdir(own_dir):
        shutil.rmtree(own_dir)
    for src, rel in original_files(mod):
        target = os.path.join(dest, "cpython", rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copyfile(src, target)


def limits():
    kb = int(os.environ.get("ZY_SWAP_VMEM_KB", "8000000"))
    resource.setrlimit(resource.RLIMIT_AS, (kb * 1024, kb * 1024))


def run_cpython(path, work):
    d = tempfile.mkdtemp(dir=work)
    shutil.copyfile(path, os.path.join(d, "main.py"))
    try:
        r = subprocess.run([sys.executable, "-I", "main.py"], cwd=d, capture_output=True, text=True,
                           timeout=300, stdin=subprocess.DEVNULL)
        res = dict(rc=r.returncode, out=r.stdout, err=r.stderr)
    except subprocess.TimeoutExpired:
        res = dict(rc="timeout", out="", err="")
    shutil.rmtree(d, ignore_errors=True)
    return res


def run_zy(zy, path, work, stdlib=None):
    d = tempfile.mkdtemp(dir=work)
    shutil.copyfile(path, os.path.join(d, "main.py"))
    if os.path.isdir(os.path.join(os.path.dirname(path), "featpkg")):
        shutil.copytree(os.path.join(os.path.dirname(path), "featpkg"), os.path.join(d, "featpkg"))
    env = dict(os.environ, ZY_OPT="Debug", ZY_VERBOSE="1")
    if stdlib:
        env["ZYTHON_STDLIB"] = stdlib
    try:
        r = subprocess.run(["flock", "-o", "/tmp/zython-build.lock", "timeout", "900", zy, "run", "main.py"], cwd=d,
                           capture_output=True, text=True, timeout=1000, preexec_fn=limits, env=env,
                           stdin=subprocess.DEVNULL)
        res = dict(rc=r.returncode, out=r.stdout, err=r.stderr)
    except subprocess.TimeoutExpired:
        res = dict(rc="timeout", out="", err="timeout")
    shutil.rmtree(d, ignore_errors=True)
    return res


def classify(cp, zy):
    """('OK', None) | ('DIFF', first difference) | ('BUILD', (first error, distinct count))."""
    lines = [l for l in zy["err"].splitlines() if l.strip()]
    zig = []
    for l in lines:
        m = re.match(r"^(?:\S+\.zig:\d+:\d+: )?error: (.*)$", l)
        if m:
            zig.append(re.sub(r"\S+\.zig:\d+:\d+: ", "", m.group(0)))
    if cp["out"] == zy["out"] and cp["rc"] == zy["rc"]:
        return "OK", None
    if zy["rc"] != 0 and lines and (lines[0].startswith("error:") or lines[0].startswith("zig ended")
                                    or any(l.startswith("error:") for l in lines)) and "Traceback" not in zy["err"]:
        first = next((l for l in lines if l.startswith("error:") and "zig build failed" not in l), None)
        if first is None:
            first = next((l for l in lines if re.search(r"\.zig:\d+:\d+: error:", l)), lines[0])
        note = next((l for l in lines if l.startswith("note:")), "")
        # The compiler repeats a source line after its error: keep error and note.
        distinct = len({re.sub(r"\d+", "N", z) for z in zig if "zig build failed" not in z})
        return "BUILD", (first.replace(ROOT + "/", "") + (" | " + note if note else ""), distinct)
    a, b = cp["out"].splitlines(), zy["out"].splitlines()
    for i in range(max(len(a), len(b))):
        x = a[i] if i < len(a) else "<end of output>"
        y = b[i] if i < len(b) else "<end of output>"
        if x != y:
            return "DIFF", "line %d: expected %r, got %r%s" % (i + 1, x[:80], y[:80],
                                                                ("; " + " | ".join(lines[-1:])[:160]) if zy["rc"] != 0 else "")
    return "DIFF", "exit code %s (CPython %s): %s" % (zy["rc"], cp["rc"], " | ".join(lines[-1:])[:160])


def normal(info):
    """An error text without the places that differ between runs."""
    return re.sub(r"/\S*?/(?:stdlib_[\w.]+|stdlib)/", "STDLIB/", str(info))


def measure(mod, zy, work, baseline, cp_cache):
    res = dict(module=mod, files=[r for _, r in original_files(mod)], tests=[])
    tmp = os.path.join(work, "stdlib_" + mod.replace(".", "_"))
    make_stdlib(mod, tmp)
    probe = os.path.join(work, "probe_%s.py" % mod)
    with open(probe, "w") as f:
        f.write("import %s\nprint('ok')\n" % mod)
    cpr = run_cpython(probe, work)
    zr = run_zy(zy, probe, work, tmp)
    st, info = classify(cpr, zr)
    res["probe"] = dict(status=st, info=info)
    if st != "OK":
        res["state"] = "BLOCKED"
        return res
    regress = 0
    notok = 0
    related = 0
    programs = importers(mod)
    usage = os.path.join(HERE, "stdlib_swap_usage", mod + ".py")
    if os.path.exists(usage):
        programs = [usage] + programs
    for t in programs:
        if t not in cp_cache:
            cp_cache[t] = run_cpython(t, work)
        if t not in baseline:
            bst, binfo = classify(cp_cache[t], run_zy(zy, t, work))
            baseline[t] = [bst, binfo]
        zr = run_zy(zy, t, work, tmp)
        st, info = classify(cp_cache[t], zr)
        rel = os.path.relpath(t, ROOT)
        res["tests"].append(dict(test=rel, status=st, info=info, before=baseline[t][0]))
        if st != "OK":
            notok += 1
            same = baseline[t][0] == st and normal(baseline[t][1]) == normal(info)
            if baseline[t][0] == "OK":
                regress += 1
            elif not same:
                related += 1
    res["unrelated"] = notok - regress - related
    res["ran"] = len(programs)
    if not programs:
        res["state"] = "UNTESTED"
    elif regress:
        res["state"] = "REGRESSES"
    elif related:
        res["state"] = "TESTS-FAIL"
    else:
        res["state"] = "GREEN"
    shutil.rmtree(tmp, ignore_errors=True)
    return res


def write_md(results, path):
    L = ["# Own modules replaced by CPython's original", "",
         "Measured by `tools/stdlib_swap.py`: for each own module of `stdlib/` that is Python in CPython, the",
         "original replaces it in a copy of `stdlib/` (`ZYTHON_STDLIB`), and a probe (`import <m>`) and every",
         "program in `tests/` that imports it run with `zy run` (Debug) and are compared with `python3 -I`.", "",
         "- **GREEN**: probe, usage program and all its programs print what CPython prints, or fail as they",
         "  already failed with the own module.",
         "- **UNTESTED**: the probe is fine but no program uses the module.",
         "- **BLOCKED**: the probe does not build or differs.",
         "- **REGRESSES**: some program that was OK with the own module is not with the original.",
         "- **TESTS-FAIL**: the probe is fine; some programs fail with the original differently than before.", "",
         "| Module | State | First error or difference | Distinct Zig errors |", "|---|---|---|---|"]
    for r in results:
        p = r["probe"]
        first = ""
        n = ""
        if r["state"] == "BLOCKED":
            if p["status"] == "BUILD":
                first, n = p["info"][0], str(p["info"][1])
            else:
                first = str(p["info"])
        else:
            bad = [t for t in r["tests"] if t["status"] != "OK" and (t["before"] == "OK" or r["state"] != "GREEN")]
            if bad:
                t = bad[0]
                first = "%s: %s" % (t["test"], t["info"][0] if t["status"] == "BUILD" else t["info"])
                n = str(t["info"][1]) if t["status"] == "BUILD" else ""
            else:
                first = "%d programs equal (%d fail as before)" % (len(r["tests"]), r.get("unrelated", 0))
        L.append("| `%s` | %s | %s | %s |" % (r["module"], r["state"], first.replace("|", "\\|")[:260], n))
    L += ["", "## Programs per module", ""]
    for r in results:
        if r["tests"]:
            L.append("### `%s`" % r["module"])
            for t in r["tests"]:
                L.append("- `%s`: %s (own module: %s)" % (t["test"], t["status"], t["before"]))
            L.append("")
    with open(path, "w") as f:
        f.write("\n".join(L) + "\n")


def load_results(path=RESULTS):
    if os.path.exists(path):
        with open(path) as f:
            return {r["module"]: r for r in json.load(f)}
    return {}


def save_results(by_module, path=RESULTS):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump([by_module[m] for m in sorted(by_module)], f, indent=1, sort_keys=True)


def short(text):
    """An error text without the temporary directories of a run."""
    text = re.sub(r"/\S*?/stdlib_[\w.]+/(cpython/)?", "", str(text))
    text = text.replace(ROOT + "/", "")
    text = re.sub(r"Zython generated code that does not compile for this line \(a Zython bug; please report it\)",
                  "generated code does not compile", text)
    return text.replace("|", "/").strip()


def what_is_missing(r):
    """One line: what keeps the original from replacing the own module."""
    p = r.get("probe", {})
    if r.get("state") == "BLOCKED":
        info = p.get("info")
        if p.get("status") == "BUILD":
            return short(info[0])
        return short(info)
    for t in r.get("tests", []):
        if t["status"] != "OK" and (t["before"] == "OK" or r.get("state") != "GREEN"):
            info = t["info"]
            msg = info[0] if t["status"] == "BUILD" else info
            return "%s: %s" % (t["test"], short(msg))
    return ""


def first_doc_line(path):
    try:
        text = open(path).read()
    except OSError:
        return ""
    m = re.match(r'\s*"""(.*?)(?:\n|""")', text)
    return m.group(1).strip() if m else ""


def module_has_original(mod):
    base = os.path.join(ROOT, "stdlib", "cpython")
    return os.path.exists(os.path.join(base, mod + ".py")) or os.path.exists(os.path.join(base, mod, "__init__.py"))


def module_is_own(mod):
    base = os.path.join(ROOT, "stdlib")
    return os.path.exists(os.path.join(base, mod + ".py")) or os.path.exists(os.path.join(base, mod, "__init__.py"))


NOTES = {
    "random": "`_random` (own) is in place; the original `random.py` waits for the native `random` table to go.",
    "logging": "the original imports `traceback`, whose f-string with the same quote nested (PEP 701) the parser does not take yet.",
    "unittest": "the original imports `traceback` (see `logging`).",
    "weakref": "`_weakref` (own) is in place and `weakref` imports it; the original `weakref.py` has not been measured with it yet.",
}


def write_report(path=REPORT, results_path=RESULTS):
    by = load_results(results_path)
    pending = [m for m in own_modules() if module_is_own(m)]
    # The modules of stdlib/cpython/ by top-level name, from CHANGES.md.
    originals = set()
    changes = os.path.join(ROOT, "stdlib", "cpython", "CHANGES.md")
    if os.path.exists(changes):
        for line in open(changes):
            m = re.match(r"- `([^`]+)`", line)
            if m:
                top = m.group(1).split("/")[0]
                originals.add(top[:-3] if top.endswith(".py") else top)
    originals = sorted(originals)
    c_equiv = []
    for name in sorted(os.listdir(os.path.join(ROOT, "stdlib"))):
        if name.startswith("_") and name.endswith(".py") and name != "__init__.py":
            c_equiv.append((name[:-3], first_doc_line(os.path.join(ROOT, "stdlib", name))))
    L = ["# CPython's modules and Zython's own", "",
         "Zython's standard library takes CPython's Python modules unchanged where it can compile them, and",
         "carries its own code only where CPython has C (or where the original does not compile yet). This",
         "page is generated by `tools/stdlib_swap.py --report` from the last measurement",
         "(`tests/stdlib_swap/results.json`) and from what `stdlib/` holds.", "",
         "## Taken from CPython, unchanged", "",
         "These modules of `stdlib/cpython/` replaced an own copy (or never had one) and are listed in",
         "`stdlib/cpython/CHANGES.md`.", ""]
    L += ["- `%s`" % m for m in originals] or ["- (none yet)"]
    L += ["", "## Own modules standing in for CPython's C modules", "",
          "| Module | What it provides |", "|---|---|"]
    for m, doc in c_equiv:
        L.append("| `%s` | %s |" % (m, doc.replace("|", "/")))
    L += ["", "## Own modules that CPython writes in Python (original pending)", "",
          "State is `pending` until the original, in place of the own module, builds and gives CPython's output",
          "for the module's probe, its usage program (`tools/stdlib_swap_usage/`) and every test that imports it;",
          "`ready` means it did and the swap can be made.", "",
          "| Module | State | What is missing |", "|---|---|---|"]
    for m in pending:
        if m.startswith("_"):
            continue
        r = by.get(m)
        if r is None:
            L.append("| `%s` | pending | not measured yet |" % m)
            continue
        if r.get("state") == "GREEN":
            L.append("| `%s` | ready | the swap can be made (`--apply`) |" % m)
        else:
            L.append("| `%s` | pending | %s |" % (m, what_is_missing(r) or r.get("state", "")))
    notes = [(m, t) for m, t in sorted(NOTES.items())]
    if notes:
        L += ["", "## Notes", ""]
        L += ["- `%s`: %s" % (m, t) for m, t in notes]
    L.append("")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write("\n".join(L))


# ---- --names: what the originals use that Zython's modules do not define ----

MODULE_ALIASES = {"os.path": "posixpath", "_collections_abc": "collections.abc"}
# Names the compiler itself provides: `import builtins`, `from __future__ import ...`.
BY_THE_COMPILER = {"builtins", "__future__"}
# Names that are modules in CPython but not definitions in our module's file.
EXTRA_NAMES = {"os": {"path"}}


def native_names():
    """Module -> names, or None for a module that accepts any name, from the
    member tables of src/stdlib/mod.zig and the exceptions of src/excnames.zig."""
    src = open(os.path.join(ROOT, "src", "stdlib", "mod.zig")).read()
    blocks = {}
    for m in re.finditer(r"const (\w+) = \[_\]Member\{(.*?)\n\};", src, re.S):
        blocks[m.group(1)] = set(re.findall(r'(?:\b[foc]\(|\.name = )"([A-Za-z_]\w*)"', m.group(2)))
    out = {}
    for m in re.finditer(r'\.name = "([\w.]+)", \.members = &(\[_\]Member\{\}|\w+)(, \.open = true)?', src):
        mod, block, is_open = m.group(1), m.group(2), m.group(3)
        if is_open:
            out[mod] = None
            continue
        if mod in out and out[mod] is None:
            continue
        out.setdefault(mod, set()).update(blocks.get(block, set()))
    exc = open(os.path.join(ROOT, "src", "excnames.zig")).read()
    for mod, name in re.findall(r'\.name = "([\w.]+)\.(\w+)"', exc):
        if out.get(mod, set()) is not None:
            out.setdefault(mod, set()).add(name)
    return out


def our_source(mod):
    """The file that holds our module `mod` (own or CPython's), or None."""
    rel = mod.replace(".", "/")
    for base in ("stdlib", os.path.join("stdlib", "cpython"), os.path.join("stdlib", "_ext")):
        for cand in (os.path.join(ROOT, base, rel + ".py"), os.path.join(ROOT, base, rel, "__init__.py")):
            if os.path.exists(cand):
                return cand
    return None


def top_level_names(path, depth=0):
    """The names a Python file binds at module level (and what `import *` brings)."""
    import ast
    try:
        tree = ast.parse(open(path).read())
    except (OSError, SyntaxError):
        return set()
    names = set()

    def targets(t):
        if isinstance(t, ast.Name):
            names.add(t.id)
        elif isinstance(t, (ast.Tuple, ast.List)):
            for e in t.elts:
                targets(e)
        elif isinstance(t, ast.Starred):
            targets(t.value)

    def walk(body):
        for n in body:
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                names.add(n.name)
            elif isinstance(n, ast.Assign):
                for t in n.targets:
                    targets(t)
            elif isinstance(n, (ast.AnnAssign, ast.AugAssign)):
                targets(n.target)
            elif isinstance(n, ast.Import):
                for a in n.names:
                    names.add((a.asname or a.name).split(".")[0])
            elif isinstance(n, ast.ImportFrom):
                for a in n.names:
                    if a.name == "*":
                        if depth < 3 and n.module and not n.level:
                            src = our_source(n.module)
                            if src:
                                names.update(top_level_names(src, depth + 1))
                    else:
                        names.add(a.asname or a.name)
            elif isinstance(n, (ast.If, ast.Try, ast.With, ast.For, ast.While)):
                for f in ("body", "orelse", "finalbody"):
                    walk(getattr(n, f, []) or [])
                for h in getattr(n, "handlers", []) or []:
                    walk(h.body)
    walk(tree.body)
    return names


class Defined:
    def __init__(self):
        self.native = native_names()
        self._cache = {}

    def module_exists(self, mod):
        mod = MODULE_ALIASES.get(mod, mod)
        if mod in BY_THE_COMPILER or mod in self.native or our_source(mod):
            return True
        # A package's submodule that is a name of the package (os.path).
        return False

    def names(self, mod):
        """The set of names our module defines; None means any name."""
        mod = MODULE_ALIASES.get(mod, mod)
        if mod in BY_THE_COMPILER:
            return None
        if mod in self._cache:
            return self._cache[mod]
        out = set(EXTRA_NAMES.get(mod, set()))
        if mod in self.native:
            nat = self.native[mod]
            if nat is None:
                self._cache[mod] = None
                return None
            out |= nat
        src = our_source(mod)
        if src:
            out |= top_level_names(src)
        ext = os.path.join(ROOT, "stdlib", "_ext", mod.replace(".", "/") + ".py")
        if os.path.exists(ext):
            out |= top_level_names(ext)
        # Submodules are attributes of their package.
        pkg_dir = os.path.join(ROOT, "stdlib", mod.replace(".", "/"))
        for base in (os.path.join(ROOT, "stdlib"), os.path.join(ROOT, "stdlib", "cpython")):
            d = os.path.join(base, mod.replace(".", "/"))
            if os.path.isdir(d):
                for fn in os.listdir(d):
                    if fn.endswith(".py") and fn != "__init__.py":
                        out.add(fn[:-3])
                    elif os.path.isdir(os.path.join(d, fn)):
                        out.add(fn)
        self._cache[mod] = out
        return out


def lib_file(mod):
    p = os.path.join(LIB, mod.replace(".", "/"))
    if os.path.exists(p + ".py"):
        return p + ".py"
    if os.path.exists(os.path.join(p, "__init__.py")):
        return os.path.join(p, "__init__.py")
    return None


def uses_of(path, modname):
    """`(imports, names)` of a file: modules imported and (module, name, optional,
    lazy) for each `from m import x` and `alias.attr` of an `import m`.
    `optional` is True inside a try that catches ImportError; `lazy`, inside a
    function (it matters when the function runs, not when the module is
    imported). Imports inside functions are not followed."""
    import ast
    tree = ast.parse(open(path).read())
    pkg = modname if path.endswith("__init__.py") else modname.rpartition(".")[0]
    mods = []           # (module, optional)
    uses = []           # (module, name, optional, lazy)
    aliases = {}        # local name -> module

    def absolute(node):
        if node.level:
            base = pkg.split(".") if pkg else []
            if node.level > 1:
                base = base[:len(base) - (node.level - 1)]
            return ".".join(base + ([node.module] if node.module else []))
        return node.module

    def catches_import_error(handlers):
        for h in handlers:
            if h.type is None:
                return True
            names = []
            t = h.type
            for e in (t.elts if isinstance(t, ast.Tuple) else [t]):
                names.append(getattr(e, "id", getattr(e, "attr", "")))
            if any(n in ("ImportError", "ModuleNotFoundError", "Exception") for n in names):
                return True
        return False

    attr_nodes = []

    def visit(node, optional, lazy):
        if isinstance(node, ast.Try):
            opt = optional or catches_import_error(node.handlers)
            for x in node.body:
                visit(x, opt, lazy)
            for h in node.handlers:
                for x in h.body:
                    visit(x, optional, lazy)
            for x in node.orelse + node.finalbody:
                visit(x, optional, lazy)
            return
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            lazy = True
        if isinstance(node, ast.Import) and not lazy:
            for a in node.names:
                mods.append((a.name, optional))
                if "." not in a.name or a.asname:
                    aliases[a.asname or a.name] = a.name
        elif isinstance(node, ast.ImportFrom) and not lazy:
            m = absolute(node)
            if m:
                mods.append((m, optional))
                for a in node.names:
                    if a.name != "*":
                        uses.append((m, a.name, optional, False))
        elif isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            attr_nodes.append((node.value.id, node.attr, optional, lazy))
        for child in ast.iter_child_nodes(node):
            visit(child, optional, lazy)
    visit(tree, False, False)
    for alias, attr, optional, lazy in attr_nodes:
        if alias in aliases:
            uses.append((aliases[alias], attr, optional, lazy))
    return mods, uses


def collect_names():
    """-> (missing, missing_modules): {(module, name): {original, ...}}"""
    defined = Defined()
    pending = [m for m in own_modules() if os.path.exists(os.path.join(ROOT, "stdlib", m + ".py"))
               or os.path.isdir(os.path.join(ROOT, "stdlib", m))]
    missing = {}
    lazy_missing = {}
    missing_modules = {}
    for p in pending:
        seen = set()
        todo = [p]
        while todo:
            m = todo.pop()
            if m in seen:
                continue
            seen.add(m)
            if m == p:
                files = [(src, rel[:-3].replace("/", ".").replace(".__init__", "")) for src, rel in original_files(p)]
            else:
                f = lib_file(m)
                files = [(f, m)] if f else []
            for path, name in files:
                try:
                    mods, uses = uses_of(path, name)
                except SyntaxError:
                    continue
                for mod, opt in mods:
                    if opt:
                        continue
                    if not defined.module_exists(mod):
                        if lib_file(mod):
                            todo.append(mod)       # CPython's Python: to be added
                            missing_modules.setdefault(mod, set()).add(p)
                        else:
                            missing_modules.setdefault(mod, set()).add(p)   # C: needs a native or own module
                    elif mod not in seen and mod != p and lib_file(mod) and not our_source(mod) and mod not in defined.native:
                        todo.append(mod)
                for mod, nm, opt, lazy in uses:
                    if opt or mod == name or mod == p:
                        continue
                    if not defined.module_exists(mod):
                        continue
                    have = defined.names(mod)
                    if have is None or nm in have:
                        continue
                    slot = lazy_missing if lazy else missing
                    slot.setdefault((mod, nm), set()).add(p)
    # A name needed at import time is not repeated among the lazy ones.
    for k in list(lazy_missing):
        if k in missing:
            del lazy_missing[k]
    return missing, missing_modules, lazy_missing


def write_names(path=NAMES):
    missing, missing_modules, lazy_missing = collect_names()
    L = ["# Names the originals need that Zython does not define", "",
         "Generated by `tools/stdlib_swap.py --names`: for each own module whose CPython original is pending,",
         "the original and the modules it imports that Zython lacks are read with `ast`; every",
         "`import m`, `from m import x` and `m.attr` outside a `try` that catches `ImportError` is checked",
         "against `stdlib/` and the native tables of `src/stdlib/mod.zig`. Sorted by how many originals each",
         "name or module is needed by. Imports inside functions are not followed; a name used only inside a",
         "function is listed apart (it matters when that function runs).", "",
         "## Modules missing", "", "| Module | Kind | Needed by |", "|---|---|---|"]
    for mod, users in sorted(missing_modules.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        kind = "Python in CPython (copy it)" if lib_file(mod) else "C in CPython (own or native)"
        L.append("| `%s` | %s | %s |" % (mod, kind, ", ".join("`%s`" % u for u in sorted(users))))
    L += ["", "## Names missing, needed when the module is imported", "",
          "| Module | Name | Originals that use it |", "|---|---|---|"]
    for (mod, nm), users in sorted(missing.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        L.append("| `%s` | `%s` | %s |" % (mod, nm, ", ".join("`%s`" % u for u in sorted(users))))
    L += ["", "## Names missing, used inside functions", "",
          "| Module | Name | Originals that use it |", "|---|---|---|"]
    for (mod, nm), users in sorted(lazy_missing.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        L.append("| `%s` | `%s` | %s |" % (mod, nm, ", ".join("`%s`" % u for u in sorted(users))))
    L.append("")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write("\n".join(L))
    return missing, missing_modules, lazy_missing


def apply_green(results):
    for r in results:
        if r["state"] != "GREEN":
            continue
        mod = r["module"]
        own_file = os.path.join(ROOT, "stdlib", mod + ".py")
        own_dir = os.path.join(ROOT, "stdlib", mod)
        if os.path.exists(own_file):
            subprocess.run(["git", "rm", "-q", own_file], cwd=ROOT, check=True)
        elif os.path.isdir(own_dir):
            subprocess.run(["git", "rm", "-rq", own_dir], cwd=ROOT, check=True)
        added = []
        for src, rel in original_files(mod):
            target = os.path.join(ROOT, "stdlib", "cpython", rel)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.copyfile(src, target)
            if open(src, "rb").read() != open(target, "rb").read():
                raise SystemExit("copy of %s is not exact" % rel)
            added.append(rel)
        changes = os.path.join(ROOT, "stdlib", "cpython", "CHANGES.md")
        text = open(changes).read()
        i = text.index("## Files\n") + len("## Files\n")
        entries = [l for l in text[i:].split("\n") if l.startswith("- `")]
        entries += ["- `%s`" % a for a in added if "- `%s`" % a not in entries]
        entries.sort(key=lambda l: l[3:-1])
        with open(changes, "w") as f:
            f.write(text[:i] + "\n" + "\n".join(entries) + "\n")
        subprocess.run(["git", "add", "-A", "stdlib"], cwd=ROOT, check=True)
        subprocess.run(["git", "commit", "-q", "-m", "%s is CPython's original\n\nCo-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>" % mod],
                       cwd=ROOT, check=True)
        print("swapped", mod)


def main():
    ap = argparse.ArgumentParser(description="Which own modules CPython's original replaces")
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--md", default=os.path.join(ROOT, ".docs", "SWAP.md"))
    ap.add_argument("--json")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--names", action="store_true", help="list the names the originals need that are missing")
    ap.add_argument("--report", action="store_true", help="regenerate tests/stdlib_swap/SWAP.md from the last run")
    ap.add_argument("modules", nargs="*")
    args = ap.parse_args()
    if args.names:
        missing, mm, lazy = write_names()
        print("wrote", os.path.relpath(NAMES, ROOT),
              "(%d names, %d used in functions, %d modules)" % (len(missing), len(lazy), len(mm)))
        return
    if args.report:
        write_report()
        print("wrote", os.path.relpath(REPORT, ROOT))
        return
    mods = args.modules or own_modules()
    if args.list:
        print(" ".join(mods))
        return
    zy = os.path.abspath(args.zy)
    results = []
    baseline, cp_cache = {}, {}
    with tempfile.TemporaryDirectory() as work:
        for m in mods:
            print("measuring", m, flush=True)
            r = measure(m, zy, work, baseline, cp_cache)
            print("  ", r["state"], flush=True)
            results.append(r)
            merged = load_results()
            merged[m] = r
            save_results(merged)
            if args.json:
                with open(args.json, "w") as f:
                    json.dump(results, f, indent=1)
    os.makedirs(os.path.dirname(args.md), exist_ok=True)
    write_md(results, args.md)
    if args.apply:
        apply_green(results)


if __name__ == "__main__":
    main()
