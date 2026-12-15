#!/usr/bin/env python3
"""Audit the signatures of the native stdlib tables against CPython.

    python3 tools/native_sigs.py [--all] [MODULE_OR_TYPE ...]

`src/stdlib/mod.zig` declares, for every native module function (`Member`)
and every method of a runtime object (`ObjMethod`), its parameters: how
many (`args`), their names (`arg_names`) and the Zig expression of each
default (`defaults`; an empty string is a required parameter). A call is
bound to them by one rule (codegen/call/native_args.zig), the one CPython
follows: positional, then by name, then the default; anything left over or
missing is a TypeError. So a table that differs from CPython's signature
changes what a program does. This script reads the tables and compares each
entry with `inspect.signature` of the real object (its `__text_signature__`,
or the first line of its doc), and lists per entry:

  missing    CPython parameters the table does not have
  extra      table parameters CPython does not have
  required   a parameter CPython makes optional but the table requires
  optional   a parameter CPython requires but the table gives a default
  kw-only    a keyword-only parameter of CPython
  name       a parameter whose name differs from CPython's
  variadic   CPython takes *args / **kwargs
  nosig      CPython gives no signature for it
  absent     CPython has no such member

Deliberate differences go in ACCEPTED (with the reason). The exit status is
1 while any other difference is left, so running it keeps the tables in
step with CPython. `--all` also prints the accepted ones.
"""
import importlib
import inspect
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MOD_ZIG = os.path.join(ROOT, "src", "stdlib", "mod.zig")

# Modules of the table that are Zython's own (no CPython counterpart).
OWN_MODULES = ("__zycapi", "__zypar", "zython", "gpu", "bare", "math.random", "math.linalg")

# The CPython class whose methods each runtime object type stands for. A
# list: the object stands for several (a hash is a HASH or, for shake, a
# HASHXOF); an entry matches when it matches any of them.
OBJ_CLASSES = {
    "__ZyFile": ["io.TextIOWrapper"],
    "__ZyFileB": ["io.BufferedRandom", "io.BufferedReader", "io.BufferedWriter"],
    "__ZyPool": ["multiprocessing.pool.Pool"],
    "__ZyProcess": ["multiprocessing.Process"],
    "__ZyThread": ["threading.Thread"],
    "__ZyLock": ["type(threading.Lock())", "type(threading.RLock())"],
    "__ZySemaphore": ["threading.Semaphore"],
    "__ZyEvent": ["threading.Event"],
    "__ZyBarrier": ["threading.Barrier"],
    "__ZyQueue": ["queue.Queue"],
    "__ZyAioQueue": ["asyncio.Queue"],
    "__ZyAioEvent": ["asyncio.Event"],
    "__ZyTask": ["asyncio.Task"],
    "__ZyAioSem": ["asyncio.Semaphore"],
    "__ZyAioLock": ["asyncio.Lock"],
    "__ZyAioReader": ["asyncio.StreamReader"],
    "__ZyAioWriter": ["asyncio.StreamWriter"],
    "__ZyAioServer": ["asyncio.base_events.Server"],
    "__ZyMpQueue": ["multiprocessing.queues.Queue"],
    "__ZyMpConn": ["multiprocessing.connection.Connection"],
    "__ZySocket": ["socket.socket"],
    "__ZyCompletedT": ["subprocess.CompletedProcess"],
    "__ZyCompletedB": ["subprocess.CompletedProcess"],
    "__ZyPopenT": ["subprocess.Popen"],
    "__ZyPopenB": ["subprocess.Popen"],
    "__ZyHash": ["type(hashlib.sha256())", "type(hashlib.shake_128())"],
    "__ZyDateTime": ["datetime.datetime"],
    "__ZyExcVal": ["BaseException"],
}

# Deliberate differences: "<module or type>.<name>": reason. A parameter
# CPython has and the table has not is never taken and dropped: a call that
# passes it is CPython's TypeError for an unknown keyword (or for too many
# positional arguments), so "not implemented" below is a visible gap, not a
# silent one.
_SPECIAL = "the call never reaches this entry: "
_OWN = "Zython's own helper, no CPython counterpart"
ACCEPTED = {
    # Calls resolved before the table (desugar, parser, codegen).
    "threading.Thread": _SPECIAL + "codegen/call.zig emits Thread(target=..., args=...) itself",
    "multiprocessing.Process": _SPECIAL + "codegen/call.zig emits Process(target=..., args=...) itself",
    "dataclasses.dataclass": _SPECIAL + "src/decorators.zig and the parser (parser/dataclass.zig) apply @dataclass",
    "dataclasses.field": _SPECIAL + "parser/dataclass.zig reads field(...) in a class body",
    "dataclasses.replace": "pending: the dataclasses API task (replace(obj, /, **changes))",
    "dataclasses.asdict": "pending: the dataclasses API task (dict_factory)",
    "dataclasses.astuple": "pending: the dataclasses API task (tuple_factory)",
    "dataclasses.__field_info": _OWN + " (what parser/dataclass.zig turns field(...) into)",
    "collections.deque": _SPECIAL + "codegen/pycollections.zig builds the collections",
    "collections.Counter": _SPECIAL + "codegen/pycollections.zig builds the collections",
    "collections.defaultdict": _SPECIAL + "codegen/pycollections.zig builds the collections",
    "collections.OrderedDict": _SPECIAL + "codegen/pycollections.zig builds the collections",
    "collections.namedtuple": _SPECIAL + "desugar turns namedtuple(...) into a class",
    "threading.RLock": "CPython's RLock(*args, **kwargs) passes them to _thread.RLock, which takes none",
    # Zython's own entries.
    "time._mktime6": _OWN + " (datetime.timestamp)",
    "os._term_size": _OWN + " (shutil.get_terminal_size)",
    "subprocess.run_t": _OWN + " (subprocess.run with text=True)",
    "subprocess.check_output_t": _OWN + " (check_output with text=True)",
    "subprocess.Popen_t": _OWN + " (Popen with text=True)",
    # One runtime object for two CPython classes.
    "__ZyHash.hexdigest": "one object stands for HASH and HASHXOF: `length` is shake's; the runtime gives CPython's TypeError for the others",
    "__ZyHash.digest": "one object stands for HASH and HASHXOF: `length` is shake's; the runtime gives CPython's TypeError for the others",
    # CPython's **kwargs that are another callable's parameters.
    "subprocess.run": "CPython's **kwargs are Popen's: the table names the ones implemented, by name (the rest: not implemented)",
    "subprocess.call": "CPython's **kwargs are Popen's: the table names the ones implemented, by name (the rest: not implemented)",
    "subprocess.check_call": "CPython's **kwargs are Popen's: the table names the ones implemented, by name (the rest: not implemented)",
    "subprocess.check_output": "CPython's **kwargs are Popen's: the table names the ones implemented, by name (the rest: not implemented)",
    "subprocess.Popen": "the Popen parameters implemented, keyword-only (bufsize, executable, preexec_fn, close_fds, ... and the encoding ones: not implemented)",
    "requests.get": "requests' **kwargs (headers, timeout, ...) and params: not implemented",
    "requests.post": "requests' **kwargs (headers, timeout, ...) and json: not implemented",
    "requests.put": "requests' **kwargs (headers, timeout, ...): not implemented",
    "requests.delete": "requests' **kwargs (headers, timeout, ...): not implemented",
    "requests.head": "requests' **kwargs (headers, timeout, ...): not implemented",
    # Not implemented yet (a call with them is CPython's TypeError).
    "hashlib.blake2b": "tree hashing (fanout ... last_node): not implemented",
    "hashlib.blake2s": "tree hashing (fanout ... last_node): not implemented",
    "json.loads": "the hooks (cls, object_hook, parse_float, parse_int, parse_constant, object_pairs_hook): not implemented",
    "json.load": "the hooks (cls, object_hook, parse_float, parse_int, parse_constant, object_pairs_hook): not implemented",
    "json.dumps": "skipkeys, check_circular, cls, default: not implemented",
    "copy.deepcopy": "memo: not implemented",
    "asyncio.open_connection": "limit and the loop's **kwds: not implemented",
    "socket.create_connection": "all_errors: not implemented",
    "os.fdopen": "CPython's *args/**kwargs are open()'s: the table names them (errors, newline, closefd, opener)",
    "subprocess.getoutput": "encoding, errors: not implemented (the output is UTF-8)",
    "multiprocessing.Pool": "initializer, initargs, maxtasksperchild: not implemented",
    "os.walk": "onerror: not implemented, so followlinks is keyword-only here (a 3rd positional argument is a TypeError, never onerror taken as followlinks)",
    "threading.Barrier": "action and timeout: not implemented (they need threading.BrokenBarrierError)",
    "__ZyBarrier.wait": "timeout: not implemented (it needs threading.BrokenBarrierError)",
    "__ZySocket.makefile": "buffering, encoding, errors, newline: not implemented; the file is always binary (mode is not looked at yet)",
    "__ZyDateTime.isoformat": "unreachable: the datetime module is stdlib/datetime.py; datetime_mod_members is linked to no module",
    "__ZyDateTime.strftime": "unreachable: the datetime module is stdlib/datetime.py; datetime_mod_members is linked to no module",
}

# TODO (low priority): the text of a call's TypeError. Its type is
# CPython's in every case (native_args.zig), but its text is always that of
# a Python function (`f() takes 2 positional arguments but 3 were given`),
# while CPython's depends on how each function is implemented:
#   - Python functions: `Random.seed() takes from 1 to 3 positional
#     arguments but 4 were given` (the qualified name).
#   - METH_O / METH_NOARGS: `math.sqrt() takes exactly one argument (0
#     given)`, `HASH.hexdigest() takes no arguments (1 given)`.
#   - Argument Clinic, positional-only (`_PyArg_CheckPositional`): `atan2
#     expected 2 arguments, got 1`, `log expected at most 2 arguments, got
#     3` (no parentheses).
#   - Argument Clinic with keywords (`_PyArg_UnpackKeywords`): `isclose()
#     missing required argument 'b' (pos 2)`, `prod() takes exactly 1
#     positional argument (2 given)`, `argument for isclose() given by name
#     ('a') and position (1)`.
#   - No keywords at all: `math.gcd() takes no keyword arguments`.
#   - The C name, not the Python one: `openssl_sha256() takes at most 1
#     positional argument (2 given)`.
# To match them, each table entry would carry its style and the name
# CPython shows, which this script can read by calling CPython with wrong
# arguments, and check.


# ---------------------------------------------------------------- parsing


def strip_comments(src):
    """The source without `//` comments (strings kept)."""
    out = []
    i, n = 0, len(src)
    while i < n:
        ch = src[i]
        if ch == '"':
            j = i + 1
            while j < n and src[j] != '"':
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1])
            i = j + 1
        elif ch == "'" and i + 2 < n and (src[i + 2] == "'" or src[i + 1] == "\\"):
            j = src.index("'", i + 2 if src[i + 1] != "\\" else i + 3)
            out.append(src[i:j + 1])
            i = j + 1
        elif src.startswith("//", i):
            while i < n and src[i] != "\n":
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def matching(src, i):
    """The index just past the bracket that closes the one at `i`."""
    pairs = {"{": "}", "(": ")", "[": "]"}
    stack = [pairs[src[i]]]
    j = i + 1
    while stack:
        ch = src[j]
        if ch == '"':
            j += 1
            while src[j] != '"':
                j += 2 if src[j] == "\\" else 1
        elif ch in pairs:
            stack.append(pairs[ch])
        elif ch == stack[-1]:
            stack.pop()
        j += 1
    return j


def split_top(body, sep=","):
    """`body` split at the separators outside brackets and strings."""
    parts, depth, cur, i = [], 0, [], 0
    while i < len(body):
        ch = body[i]
        if ch == '"':
            j = i + 1
            while body[j] != '"':
                j += 2 if body[j] == "\\" else 1
            cur.append(body[i:j + 1])
            i = j + 1
            continue
        if ch in "{([":
            depth += 1
        elif ch in "})]":
            depth -= 1
        if ch == sep and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
        i += 1
    if "".join(cur).strip():
        parts.append("".join(cur).strip())
    return parts


def zig_string(s):
    s = s.strip()
    assert s.startswith('"') and s.endswith('"'), s
    return bytes(s[1:-1], "utf-8").decode("unicode_escape")


class Tables:
    def __init__(self, src):
        self.src = strip_comments(src)
        self.arrays = {}  # const NAME = [_]T{ ... } -> list of item texts
        for m in re.finditer(r"const (\w+) = \[_\][^{=;]*\{", self.src):
            end = matching(self.src, m.end() - 1)
            self.arrays[m.group(1)] = split_top(self.src[m.end():end - 1])
        self.tables = {}  # name -> (kind, [entries])
        for m in re.finditer(r"\[_\](Member|ObjMethod)\{", self.src):
            names = re.findall(r"const (\w+) = ", self.src[:m.start()])
            end = matching(self.src, m.end() - 1)
            items = split_top(self.src[m.end():end - 1])
            if names:
                self.tables.setdefault(names[-1], (m.group(1), items))

    def items_of(self, ref):
        """The items of `&name`, `&.{ a, b }` or `&[_]T{ a, b }`."""
        ref = ref.strip()
        if ref.startswith("&"):
            ref = ref[1:].strip()
        m = re.match(r"(?:\.|\[_\][^{]*)\{", ref)
        if m:
            return split_top(ref[m.end():matching(ref, m.end() - 1) - 1])
        return self.arrays[ref]

    def fields(self, lit):
        """The fields of a struct literal `.{ .a = x, ... }`."""
        out = {}
        for p in split_top(lit[2:-1]):
            k, v = p.split("=", 1)
            out[k.strip().lstrip(".")] = v.strip()
        return out

    def entry(self, text, method=False):
        """One table item as a dict: name, nargs (None: not callable),
        names, defaults, pos_only, kw_only, vararg."""
        text = text.strip()
        call = re.match(r"(\w+)\(", text)
        if call:
            fn = call.group(1)
            args = split_top(text[call.end():matching(text, call.end() - 1) - 1])
            if fn in ("r", "rm"):
                return self.entry(args[0], method)
            if fn == "c":
                return {"name": zig_string(args[0]), "nargs": None}
            if fn in ("f", "o"):
                return {"name": zig_string(args[0]), "nargs": len(self.items_of(args[2])), "names": [], "defaults": [], "pos_only": 0, "kw_only": 0, "vararg": False}
            if fn == "spm":
                names = [zig_string(x) for x in self.items_of(args[3])]
                defs = [zig_string(x) for x in self.items_of(args[4])]
                return {"name": zig_string(args[0]), "nargs": int(args[2]), "names": names, "defaults": defs, "pos_only": 0, "kw_only": len(names) - 1, "vararg": False}
            raise ValueError("unknown table helper: " + fn)
        f = self.fields(text)
        e = {"name": zig_string(f["name"])}
        if f.get("attr") == "true" or ("args" not in f and not method):
            # A constant or an attribute (a method without `args` takes
            # none).
            e["nargs"] = None
            return e
        e["nargs"] = len(self.items_of(f["args"])) if "args" in f else 0
        e["names"] = [zig_string(x) for x in self.items_of(f["arg_names"])] if "arg_names" in f else []
        e["defaults"] = [zig_string(x) for x in self.items_of(f["defaults"])] if "defaults" in f else []
        e["pos_only"] = int(f.get("pos_only", "0"))
        e["kw_only"] = int(f.get("kw_only", "0"))
        e["vararg"] = f.get("vararg") == "true"
        return e

    def table(self, ref, method):
        ref = ref.strip().lstrip("&")
        if ref.startswith("[_]") or ref.startswith(".{"):
            return []
        kind, items = self.tables[ref]
        return [self.entry(it, method) for it in items]

    def modules(self):
        m = re.search(r"pub const modules = \[_\]Module\{", self.src)
        end = matching(self.src, m.end() - 1)
        for it in split_top(self.src[m.end():end - 1]):
            f = self.fields(it)
            name = zig_string(f["name"])
            if not name.startswith(OWN_MODULES) and not name.startswith("_zy"):
                yield name, self.table(f["members"], False)

    def obj_types(self):
        m = re.search(r"pub const obj_types = \[_\]ObjType\{", self.src)
        end = matching(self.src, m.end() - 1)
        for it in split_top(self.src[m.end():end - 1]):
            f = self.fields(it)
            name = zig_string(f["name"])
            if name in OBJ_CLASSES:
                yield name, self.table(f["methods"], True)


# ---------------------------------------------------------------- CPython


def doc_signature(obj, name):
    """A signature from the first line of a doc (`acquire(blocking=True,
    timeout=-1) -> bool`, `wait([timeout])`)."""
    doc = inspect.getdoc(obj) or ""
    m = re.match(r"\s*" + re.escape(name) + r"\((.*?)\)", doc)
    if not m:
        return None
    return text_signature(m.group(1))


def text_signature(params):
    """A signature from its text. Old style `[, x[, y]]` brackets are
    optional parameters; a default only the text can name (`base=math.e`)
    is any default; with no `/` or `*`, a C function's parameters are
    positional-only."""
    while "[" in params:
        params = re.sub(r"\[,?\s*([^\[\]]*)\]", lambda g: ", " + ", ".join(p.strip() + ("" if "=" in p else "=None") for p in g.group(1).split(",") if p.strip()), params)
    params = re.sub(r"=\s*[^,=/*]+", "=None", params)
    parts = [p.strip() for p in params.split(",") if p.strip()]
    if parts and "/" not in parts and not any(p.startswith("*") for p in parts):
        parts.append("/")
    try:
        f = eval("lambda " + ", ".join(parts) + ": None", {})
    except SyntaxError:
        return None
    return inspect.signature(f)


# CPython members with no signature to read (no `__text_signature__` and no
# doc line): theirs, from the documentation.
MANUAL = {
    # Its doc line says `ctime(seconds)`, but the argument is optional.
    "time.ctime": "seconds=None, /",
    "str.maketrans": "x, y=None, z=None, /",
    "bytes.maketrans": "frm, to, /",
    "os.chmod": "path, mode, *, dir_fd=None, follow_symlinks=True",
    "__ZyDateTime.isoformat": "sep='T', timespec='auto'",
    "__ZyDateTime.strftime": "format, /",
}


def cpython_sig(obj, name, method):
    try:
        s = inspect.signature(obj)
    except (TypeError, ValueError):
        s = doc_signature(obj, name)
        if s is None:
            return None
        method = False  # a doc line has no `self`
    ps = list(s.parameters.values())
    if method and ps and ps[0].kind in (ps[0].POSITIONAL_ONLY, ps[0].POSITIONAL_OR_KEYWORD):
        ps = ps[1:]
    return ps


def resolve(expr):
    """The class an OBJ_CLASSES text names (`type(threading.Lock())`)."""
    env = {}
    for dotted in re.findall(r"[A-Za-z_]\w*(?:\.\w+)+", expr):
        parts = dotted.split(".")
        for k in range(len(parts) - 1, 0, -1):
            try:
                importlib.import_module(".".join(parts[:k]))
                break
            except ImportError:
                continue
        env[parts[0]] = importlib.import_module(parts[0])
    return eval(expr, env)


def compare(entry, ps):
    """The differences between a table entry and CPython's parameters."""
    out = []
    n = entry["nargs"]
    names, defs = entry["names"], entry["defaults"]
    if n and not names:
        out.append(("nonames", ""))
    npos = n - entry["kw_only"]
    star = next((p for p in ps if p.kind == p.VAR_POSITIONAL), None)
    if any(p.kind == p.VAR_KEYWORD for p in ps):
        out.append(("variadic", "**" + next(p.name for p in ps if p.kind == p.VAR_KEYWORD)))
    if star is not None and not entry["vararg"]:
        out.append(("variadic", "*" + star.name))
    if entry["vararg"] and star is None:
        out.append(("variadic", "table *args, CPython none"))
    pos = [p for p in ps if p.kind in (p.POSITIONAL_ONLY, p.POSITIONAL_OR_KEYWORD)]
    kwo = [p for p in ps if p.kind == p.KEYWORD_ONLY]
    named = {p.name: p for p in pos + kwo}
    covered = set()
    for i in range(n):
        if entry["vararg"] and i == npos - 1:
            if star is not None:
                covered.add(star.name)
            continue
        tname = names[i] if i < len(names) else None
        tdef = i < len(defs) and defs[i] != ""
        if tname is not None and tname in named:
            p = named[tname]
        elif tname is None and i < len(pos):
            p = pos[i]
        else:
            out.append(("extra", tname or f"#{i}"))
            continue
        covered.add(p.name)
        t_kwo = i >= npos
        if (p in kwo) != t_kwo:
            out.append(("kw-only", f"{p.name} (CPython {'keyword-only' if p in kwo else 'positional'})"))
        elif p in pos and pos.index(p) != i:
            out.append(("name", f"#{i} {p.name} is CPython's #{pos.index(p)}"))
        if (p.kind == p.POSITIONAL_ONLY) != (i < entry["pos_only"]):
            out.append(("pos-only", f"{p.name} (CPython {'positional-only' if p.kind == p.POSITIONAL_ONLY else 'by name too'})"))
        cdef = p.default is not p.empty
        if cdef and not tdef:
            out.append(("required", p.name))
        if tdef and not cdef:
            out.append(("optional", p.name))
    for p in pos + kwo:
        if p.name not in covered:
            out.append(("missing", p.name + ("=" + repr(p.default) if p.default is not p.empty else "") + (" (kw-only)" if p in kwo else "")))
    return out


def audit(only):
    tables = Tables(open(MOD_ZIG, encoding="utf-8").read())
    results = []  # (where, name, [(kind, detail)])
    for mod, members in tables.modules():
        if only and mod not in only:
            continue
        try:
            pymod = __builtins__.__dict__[mod] if mod in ("float", "int", "str", "bytes") else importlib.import_module(mod)
        except ImportError:
            results.append((mod, "*", [("absent", "module not importable")]))
            continue
        for e in members:
            if e["nargs"] is None or e["name"].startswith("__zy"):
                continue
            obj = getattr(pymod, e["name"], None)
            if obj is None:
                results.append((mod, e["name"], [("absent", "")]))
                continue
            key = f"{mod}.{e['name']}"
            ps = list(text_signature(MANUAL[key]).parameters.values()) if key in MANUAL else cpython_sig(obj, e["name"], False)
            if ps is None:
                results.append((mod, e["name"], [("nosig", "")]))
                continue
            results.append((mod, e["name"], compare(e, ps)))
    for tname, methods in tables.obj_types():
        if only and tname not in only:
            continue
        classes = [resolve(x) for x in OBJ_CLASSES[tname]]
        for e in methods:
            key = f"{tname}.{e['name']}"
            if key in MANUAL:
                results.append((tname, e["name"], compare(e, list(text_signature(MANUAL[key]).parameters.values()))))
                continue
            best = None
            for cls in classes:
                obj = getattr(cls, e["name"], None)
                if obj is None:
                    diff = [("absent", cls.__name__)]
                else:
                    ps = cpython_sig(obj, e["name"], True)
                    diff = [("nosig", cls.__name__)] if ps is None else compare(e, ps)
                if best is None or len(diff) < len(best):
                    best = diff
            results.append((tname, e["name"], best))
    return results


def main():
    show_all = "--all" in sys.argv
    only = [a for a in sys.argv[1:] if not a.startswith("--")]
    left = 0
    for where, name, diff in audit(only):
        if not diff:
            continue
        key = f"{where}.{name}"
        accepted = key in ACCEPTED
        if accepted and not show_all:
            continue
        left += not accepted
        note = f"   [accepted: {ACCEPTED[key]}]" if accepted else ""
        print(f"{key}: " + "; ".join(k + (" " + d if d else "") for k, d in diff) + note)
    print(f"-- {left} entries differ from CPython", file=sys.stderr)
    return 1 if left else 0


if __name__ == "__main__":
    sys.exit(main())
