"""Which parts of CPython's standard library Zython knows.

For every module in `sys.stdlib_module_names` (and its public submodules)
and every public name it exports (`__all__`, else its public `dir()`),
generates one program per module that imports it and, for each name, prints
`MISSING name` when `hasattr(module, name)` is false, then compiles and runs
it once with `zy run`. (A bare `module.name` inside try/except does not work
as a probe: Zython rejects an unknown name when it compiles, it does not
raise AttributeError.) A module that does not compile is reported as such
with the first line of the error.

    python3 tools/stdlib_gap.py [--zy PATH] [--json out.json] [--calls] [--attrs] [module ...]

Prints one line per module (covered/total) and then every missing name.
The programs run with the `stdlib/` of this repository (`ZYTHON_STDLIB` if set).

--calls also calls each function or class that exists with plausible
arguments built from its CPython `inspect.signature` (required parameters
only, simple values by annotation), each in its own try block; a name is
"not callable" when Zython raises AttributeError, NameError or TypeError and
CPython running the same probe does not. --attrs does the same for the
public attributes of a few common objects (Logger, Path, socket, StringIO,
datetime, OrderedDict, compiled pattern, Thread): "missing attributes".
"""
import argparse
import importlib
import json
import os
import subprocess
import sys
import tempfile
import re
import resource
import types

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ZY = os.path.join(HERE, "..", "zig-out", "bin", "zy")

# Modules that only exist on another platform, are CPython internals or
# tooling for CPython itself (not something a program imports to do work).
SKIP = {
    "antigravity", "this", "idlelib", "turtledemo", "ensurepip", "venv",
    "lib2to3", "pydoc_data", "msvcrt", "winreg", "winsound", "nt", "_winapi",
    "nturl2path", "_osx_support", "_aix_support", "_android_support",
    "_ios_support", "_apple_support", "pyexpat", "sre_compile", "sre_parse",
    "sre_constants", "xxsubtype", "_pyrepl", "__phello__", "__hello__",
}

MISSING_MARKERS = ("no module named", "undefined variable", "has no attribute",
                   "has no member", "unknown module", "is not a member")


ANNOTATION_VALUES = {int: "0", str: '"a"', float: "0.0", bool: "False",
                     bytes: 'b""', list: "[]", dict: "{}", tuple: "()",
                     set: "set()", bytearray: "bytearray()"}

# (module, expression, label): objects whose public attributes are read.
OBJECTS = [
    ("logging", 'logging.getLogger("x")', "logging.Logger"),
    ("pathlib", 'pathlib.Path(".")', "pathlib.Path"),
    ("socket", "socket.socket()", "socket.socket"),
    ("io", "io.StringIO()", "io.StringIO"),
    ("datetime", "datetime.datetime.now()", "datetime.datetime"),
    ("collections", "collections.OrderedDict()", "collections.OrderedDict"),
    ("re", 're.compile("a")', "re.Pattern"),
    ("threading", "threading.Thread(target=print)", "threading.Thread"),
]


def public_names(mod):
    names = getattr(mod, "__all__", None)
    if names is None:
        names = [n for n in dir(mod) if not n.startswith("_")]
    out = []
    for n in names:
        v = getattr(mod, n, None)
        if isinstance(v, types.ModuleType):
            continue
        out.append(n)
    return sorted(set(out))


def modules_to_check(selected):
    if selected:
        return selected
    mods = []
    for name in sorted(sys.stdlib_module_names):
        if name.startswith("_") or name in SKIP:
            continue
        mods.append(name)
    # Public submodules programs import directly.
    mods += ["os.path", "collections.abc", "concurrent.futures", "urllib.parse",
             "urllib.request", "urllib.error", "http.client", "http.server",
             "http.cookies", "email.message", "email.utils", "email.mime.text",
             "xml.etree.ElementTree", "xml.dom.minidom", "xml.sax",
             "html.parser", "json.decoder", "logging.handlers",
             "logging.config", "importlib.util", "importlib.metadata",
             "unittest.mock", "multiprocessing.pool", "asyncio.subprocess",
             "dbm.dumb", "wsgiref.simple_server", "xmlrpc.client",
             "concurrent.futures.thread", "os"]
    return sorted(set(mods))


def zy_env():
    """The environment `zy` runs in: Debug builds, and the `stdlib/` of this
    repository unless the caller chose another one (without it `zy` reads the
    installed copy, which can be older)."""
    env = dict(os.environ, ZY_OPT="Debug")
    env.setdefault("ZYTHON_STDLIB", os.path.abspath(os.path.join(HERE, "..", "stdlib")))
    return env


def zy_check(zy, src, workdir):
    path = os.path.join(workdir, "probe.py")
    with open(path, "w") as f:
        f.write(src)
    r = subprocess.run([zy, "check", path], capture_output=True, text=True, timeout=60,
                       env=zy_env())
    return (r.stdout + r.stderr).lower()


def has_module(zy, modname, work):
    out = zy_check(zy, "import " + modname + "\n", work)
    return not any(m in out for m in MISSING_MARKERS)


# Calls with effects on the process or the machine are not probed.
NO_CALL = {"exit", "_exit", "abort", "kill", "killpg", "system", "fork", "forkpty",
           "input", "quit", "sleep", "pause", "wait", "waitpid", "wait3", "wait4",
           "rmtree", "remove", "unlink", "rmdir", "removedirs", "chdir", "chroot",
           "fchdir", "setuid", "setgid", "reboot", "shutdown", "execv", "execl",
           "execve", "execvp", "execlp", "spawnv", "spawnl", "popen", "main",
           "run", "call", "check_call", "check_output", "Popen", "interact",
           "mainloop", "serve_forever", "start", "run_forever", "read", "readline",
           "getpass", "settrace", "setprofile", "disable", "set_wakeup_fd"}


def call_source(modname, name, obj):
    """The call expression for a function or class, or None if `obj` is
    neither. Only required parameters are passed."""
    import inspect
    if name in NO_CALL or not (inspect.isroutine(obj) or inspect.isclass(obj)):
        return None
    try:
        params = inspect.signature(obj).parameters.values()
    except (TypeError, ValueError):
        return modname + "." + name + "()"
    args = []
    for p in params:
        if p.default is not p.empty or p.kind in (p.VAR_POSITIONAL, p.VAR_KEYWORD):
            continue
        val = ANNOTATION_VALUES.get(p.annotation, '"a"')
        args.append(val if p.kind != p.KEYWORD_ONLY else p.name + "=" + val)
    return modname + "." + name + "(" + ", ".join(args) + ")"


def name_lines(subject, names, tag):
    return ["if not hasattr(%s, %r):\n    print(%r, %r)\n" % (subject, n, tag, n) for n in names]


def call_lines(exprs):
    """One try block per call (name -> expression)."""
    out = []
    for n, expr in exprs.items():
        out.append("try:\n    %s\nexcept (AttributeError, NameError, TypeError) as e:\n"
                   "    print(\"NOTCALL\", %r, type(e).__name__)\n"
                   "except BaseException:\n    pass\n" % (expr, n))
    return out


def run_zy(zy, src, work, name):
    """(stdout lines, None) or (None, error output)."""
    d = os.path.join(work, name)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "probe.py"), "w") as f:
        f.write(src)

    def limits():
        resource.setrlimit(resource.RLIMIT_AS, (8000000 * 1024, 8000000 * 1024))

    env = zy_env()
    try:
        r = subprocess.run(["flock", "-o", "/tmp/zython-build.lock", zy, "run", "probe.py"],
                           cwd=d, env=env, capture_output=True, text=True, timeout=900,
                           stdin=subprocess.DEVNULL, preexec_fn=limits)
    except subprocess.TimeoutExpired:
        return None, "timed out"
    lines = r.stdout.splitlines()
    if r.returncode != 0 and not any(l.startswith(("MISSING", "NOTCALL")) for l in lines):
        err = "\n".join(l for l in (r.stderr + r.stdout).splitlines() if l.strip())
        return None, err or "exit code %d" % r.returncode
    return lines, None


def run_cpython(src, work, name):
    d = os.path.join(work, name + "_cpython")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "probe.py"), "w") as f:
        f.write(src)
    try:
        r = subprocess.run([sys.executable, "-I", "probe.py"], cwd=d, capture_output=True,
                           text=True, timeout=300, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return set()
    return {l.split()[1].strip("'\"") for l in r.stdout.splitlines() if l.startswith("NOTCALL")}


def first_line(err):
    return err.splitlines()[0]


def probe_names(zy, header, subject, names, work, tag):
    """(missing, error): one run; prints MISSING for each name hasattr rejects."""
    lines, err = run_zy(zy, header + "".join(name_lines(subject, names, "MISSING")), work, tag)
    if err:
        return [], first_line(err)
    return [l.split(None, 1)[1].strip("'\"") for l in lines if l.startswith("MISSING")], None


def probe_calls(zy, header, exprs, work, tag):
    """(not callable, error). A call that raises AttributeError, NameError or
    TypeError in Zython and not in CPython is not callable; so is one whose
    generated code does not compile (found by its line, dropped, and the
    program run again)."""
    bad = []
    exprs = dict(exprs)
    while exprs:
        src, where = header, {}
        for n, block in zip(exprs, call_lines(exprs)):
            where[src.count("\n") + 2] = n    # the call is the second line of its block
            src += block
        lines, err = run_zy(zy, src, work, tag)
        if err is None:
            found = [l.split()[1].strip("'\"") for l in lines if l.startswith("NOTCALL")]
            if found:
                found = [n for n in found if n not in run_cpython(src, work, tag)]
            return bad + found, None
        m = re.search(r"probe\.py:(\d+)", err)
        name = where.get(int(m.group(1))) if m else None
        if name is None:
            return bad, first_line(err)
        bad.append(name)
        del exprs[name]
    return bad, None


def probe_objects(zy, work, selected):
    """label -> (total, missing attributes, error)."""
    res = {}
    for modname, expr, label in OBJECTS:
        if selected and modname not in selected:
            continue
        try:
            obj = eval(expr, {modname: importlib.import_module(modname)})
        except Exception:
            continue
        attrs = [a for a in dir(obj) if not a.startswith("_")]
        close = getattr(obj, "close", None)
        if callable(close):
            try:
                close()
            except Exception:
                pass
        header = "import " + modname + "\no = " + expr + "\n"
        missing, err = probe_names(zy, header, "o", attrs, work, "obj_" + label.replace(".", "_"))
        res[label] = (len(attrs), missing, err)
    return res


def main():
    ap = argparse.ArgumentParser(description="Measure standard-library coverage")
    ap.add_argument("--zy", default=DEFAULT_ZY)
    ap.add_argument("--json")
    ap.add_argument("--calls", action="store_true", help="probe calls with plausible arguments")
    ap.add_argument("--attrs", action="store_true", help="probe attributes of common objects")
    ap.add_argument("modules", nargs="*")
    args = ap.parse_args()
    zy = os.path.abspath(args.zy)
    report = {}
    with tempfile.TemporaryDirectory() as work:
        for modname in modules_to_check(args.modules):
            try:
                mod = importlib.import_module(modname)
            except Exception:
                continue
            names = public_names(mod)
            if not has_module(zy, modname, work):
                report[modname] = {"module": False, "total": len(names), "missing": names}
                continue
            header = "import " + modname + "\n"
            tag = modname.replace(".", "_")
            missing, err = probe_names(zy, header, modname, names, work, tag)
            r = {"module": True, "total": len(names), "missing": missing}
            if err:
                r["error"] = "names: " + err
            elif args.calls:
                exprs = {}
                for n in names:
                    e = call_source(modname, n, getattr(mod, n, None))
                    if e and n not in missing:
                        exprs[n] = e
                r["not_callable"], err = probe_calls(zy, header, exprs, work, tag + "_calls")
                if err:
                    r["error"] = "calls: " + err
            report[modname] = r
        attr_report = probe_objects(zy, work, args.modules) if args.attrs else {}
    have = [m for m in report if report[m]["module"] and "error" not in report[m]]
    broken = [m for m in report if "error" in report[m]]
    absent = [m for m in report if not report[m]["module"]]
    print("Modules Zython has (%d):" % len(have))
    for m in have:
        r = report[m]
        print("  %-28s %4d/%-4d %s" % (m, r["total"] - len(r["missing"]), r["total"],
                                       "complete" if not r["missing"] else ""))
    print("\nModules that do not compile (%d):" % len(broken))
    for m in broken:
        print("  %s: %s" % (m, report[m]["error"]))
    print("\nModules Zython does not have (%d):" % len(absent))
    print("  " + " ".join(absent))
    print("\nMissing names in modules Zython has:")
    for m in have + broken:
        if report[m]["missing"]:
            print("  %s: %s" % (m, ", ".join(report[m]["missing"])))
    if args.calls:
        print("\nNot callable (exists, but the call with plausible arguments fails):")
        for m in have + broken:
            if report[m].get("not_callable"):
                print("  %s: %s" % (m, ", ".join(report[m]["not_callable"])))
    if args.attrs:
        print("\nMissing attributes of common objects:")
        for label, (total, miss, err) in sorted(attr_report.items()):
            if err:
                print("  %-22s does not compile: %s" % (label, err))
            else:
                print("  %-22s %3d/%-3d %s" % (label, total - len(miss), total, ", ".join(miss)))
        report["_attrs"] = {k: {"total": t, "missing": m, "error": e}
                            for k, (t, m, e) in attr_report.items()}
    if args.json:
        with open(args.json, "w") as f:
            json.dump(report, f, indent=1, sort_keys=True)


if __name__ == "__main__":
    main()
