#!/usr/bin/env python3
"""Aliasing and mutation: the same small programs under `python3 -I` and `zy run`, compared.

A list, dict, set, bytearray or deque is changed in place by `+=`, `*=`, `|=`, `-=`, `&=`, `^=` and by
methods; every other name, attribute, element or closure cell that refers to it must see the change,
and a copy must not. Each program holds the scenarios of one container and operator, so a difference
points at the scenario (the labels printed in front of each result).

    python3 tools/aliasing_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list]

Programs are written to --out (default: a temporary directory that is kept), run with a 60 second
limit, and the stdout of both is compared; the exit status is compared too. Output: one line per
program (`same`, `DIFF`, `BUILD`) and, for a DIFF, the differing lines.
"""
import argparse
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# type -> (setup expression, [(operator, operand expression)], mutating methods [(call text on x)])
TYPES = {
    "list": ("[1, 2]", [("+=", "[3]"), ("*=", "2")],
             ["x.append(9)", "x.extend([7, 8])", "x.insert(0, 5)", "x.sort(reverse=True)", "x.reverse()",
              "x.pop()", "x.remove(1)", "x.clear()", "x[0] = 42", "x[:] = [4, 5, 6]", "del x[0]", "x[1:] = []"]),
    "dict": ("{'a': 1}", [("|=", "{'b': 2}")],
             ["x.update({'z': 26})", "x.setdefault('s', 5)", "x.pop('a')", "x.clear()", "x['k'] = 'v'", "del x['a']",
              "x.popitem()", "x.update(q=1)"]),
    "set": ("{1, 2}", [("|=", "{2, 3}"), ("-=", "{1}"), ("&=", "{2, 5}"), ("^=", "{2, 9}")],
            ["x.add(9)", "x.discard(1)", "x.remove(2)", "x.update({7, 8})", "x.clear()", "x.pop()",
             "x.difference_update({1})", "x.intersection_update({1})", "x.symmetric_difference_update({1, 4})"]),
    "bytearray": ("bytearray(b'ab')", [("+=", "b'c'"), ("*=", "2")],
                  ["x.append(99)", "x.extend(b'xy')", "x.insert(0, 65)", "x.reverse()", "x.pop()", "x.clear()",
                   "x[0] = 90", "x[:] = b'qq'", "del x[0]", "x.remove(97)"]),
    "deque": ("deque([1, 2])", [("+=", "[3]"), ("*=", "2")],
              ["x.append(9)", "x.appendleft(8)", "x.extend([7])", "x.extendleft([6])", "x.pop()", "x.popleft()",
               "x.rotate(1)", "x.clear()", "x.reverse()", "x.remove(1)", "x.insert(0, 4)"]),
}
IMPORTS = "import copy\nfrom collections import deque\n"


def scenarios(tname, setup, op, operand):
    """[(label, code)]: each code defines and runs one scenario and prints its labelled result."""
    out = []

    def add(label, body):
        out.append((label, body))

    add("param", f"""
def f(x):
    x {op} {operand}
a = {setup}
f(a)
print('param', repr(a))""")
    add("alias", f"""
a = {setup}
b = a
b {op} {operand}
print('alias', repr(a), a is b)""")
    add("attribute", f"""
class C:
    def __init__(self, x):
        self.x = x
    def go(self):
        self.x {op} {operand}
a = {setup}
c = C(a)
c.go()
print('attribute', repr(a), c.x is a)""")
    add("attribute-outside", f"""
class C:
    def __init__(self, x):
        self.x = x
a = {setup}
c = C(a)
c.x {op} {operand}
print('attribute-outside', repr(a), c.x is a)""")
    add("dict-element", f"""
a = {setup}
d = {{'k': a}}
d['k'] {op} {operand}
print('dict-element', repr(a), d['k'] is a)""")
    add("list-element", f"""
a = {setup}
l = [a]
l[0] {op} {operand}
print('list-element', repr(a), l[0] is a)""")
    add("list-element-loop", f"""
a = {setup}
b = {setup}
for item in [a, b]:
    item {op} {operand}
print('list-element-loop', repr(a), repr(b))""")
    add("global", f"""
g = {setup}
def f():
    global g
    g {op} {operand}
h = g
f()
print('global', repr(g), repr(h), g is h)""")
    add("global-no-decl-alias", f"""
g = {setup}
def f():
    y = g
    y {op} {operand}
f()
print('global-no-decl-alias', repr(g))""")
    add("nonlocal", f"""
def outer():
    x = {setup}
    keep = x
    def inner():
        nonlocal x
        x {op} {operand}
    inner()
    return x, keep
r, k = outer()
print('nonlocal', repr(r), repr(k), r is k)""")
    add("closure-capture", f"""
def outer(x):
    def inner():
        x {op} {operand}
    return inner
a = {setup}
outer(a)()
print('closure-capture', repr(a))""")
    add("default-arg", f"""
def f(x={setup}):
    x {op} {operand}
    return repr(x)
print('default-arg', f(), f(), f())""")
    add("return-same", f"""
def f(x):
    x {op} {operand}
    return x
a = {setup}
r = f(a)
print('return-same', repr(a), r is a)""")
    add("tuple-holder", f"""
a = {setup}
t = (a, 1)
t[0] {op} {operand}
print('tuple-holder', repr(a), t[0] is a)""")
    add("star-args", f"""
def f(*args):
    args[0] {op} {operand}
a = {setup}
f(a)
print('star-args', repr(a))""")
    add("kwargs", f"""
def f(**kw):
    kw['x'] {op} {operand}
a = {setup}
f(x=a)
print('kwargs', repr(a))""")
    add("self-then-method", f"""
class C:
    def __init__(self):
        self.x = {setup}
        self.alias = self.x
    def go(self):
        self.x {op} {operand}
        return repr(self.alias), self.x is self.alias
print('self-then-method', C().go())""")
    add("generator-param", f"""
def gen(x):
    x {op} {operand}
    yield 1
a = {setup}
list(gen(a))
print('generator-param', repr(a))""")
    add("comprehension-source", f"""
a = {setup}
rows = [a for _ in range(2)]
for r in rows:
    r {op} {operand}
print('comprehension-source', repr(a), len(rows))""")
    return out


def method_scenarios(tname, setup, call):
    out = []

    def add(label, body):
        out.append((label, body))

    add(f"m:{call}:param", f"""
def f(x):
    {call}
a = {setup}
try:
    f(a)
except Exception as e:
    print({call!r}, 'param', type(e).__name__)
print('m param', {call!r}, repr(a))""")
    add(f"m:{call}:alias", f"""
a = {setup}
x = a
try:
    {call}
except Exception as e:
    print({call!r}, 'alias', type(e).__name__)
print('m alias', {call!r}, repr(a))""")
    add(f"m:{call}:attr", f"""
class C:
    def __init__(self, v):
        self.x = v
    def go(self):
        x = self.x
        {call}
a = {setup}
try:
    C(a).go()
except Exception as e:
    print({call!r}, 'attr', type(e).__name__)
print('m attr', {call!r}, repr(a))""")
    add(f"m:{call}:closure", f"""
def outer(x):
    def inner():
        {call}
    return inner
a = {setup}
try:
    outer(a)()
except Exception as e:
    print({call!r}, 'closure', type(e).__name__)
print('m closure', {call!r}, repr(a))""")
    add(f"m:{call}:element", f"""
a = {setup}
d = {{'k': a}}
l = [a]
x = d['k']
try:
    {call}
except Exception as e:
    print({call!r}, 'element', type(e).__name__)
print('m element', {call!r}, repr(l[0]), repr(d['k']), l[0] is d['k'])""")
    return out


def copy_scenarios(tname, setup):
    copies = {
        "list": ["list(a)", "a[:]", "copy.copy(a)", "a.copy()", "copy.deepcopy(a)", "[*a]", "a + []", "sorted(a)"],
        "dict": ["dict(a)", "a.copy()", "copy.copy(a)", "copy.deepcopy(a)", "{**a}", "dict(a.items())"],
        "set": ["set(a)", "a.copy()", "copy.copy(a)", "copy.deepcopy(a)", "{*a}", "a | set()", "a.union()"],
        "bytearray": ["bytearray(a)", "a[:]", "copy.copy(a)", "a.copy()", "copy.deepcopy(a)", "a + b''"],
        "deque": ["deque(a)", "a.copy()", "copy.copy(a)", "copy.deepcopy(a)", "deque(a, maxlen=10)"],
    }[tname]
    out = []
    for i, c in enumerate(copies):
        out.append((f"copy:{c}", f"""
a = {setup}
b = {c}
print('copy', {c!r}, b is a, b == a)
before = repr(a)
{"b.append(0)" if tname in ("list", "bytearray", "deque") else ("b.add(0)" if tname == "set" else "b['new'] = 0")}
print('copy orig-after-copy-mutation', {c!r}, repr(a), repr(a) == before)
{"a.append(5)" if tname in ("list", "bytearray", "deque") else ("a.add(5)" if tname == "set" else "a['n2'] = 5")}
print('copy copy-after-orig-mutation', {c!r}, repr(b))"""))
    if tname == "list":
        out.append(("copy:nested", """
inner = [1]
a = [inner, [2]]
b = list(a)
b[0].append(7)
c = copy.deepcopy(a)
c[1].append(8)
print('copy nested', a, b, c, b[0] is a[0], c[0] is a[0])
b[1] += [9]
print('copy nested +=', a, b)"""))
    if tname == "dict":
        out.append(("copy:nested", """
a = {'l': [1]}
b = dict(a)
b['l'] += [2]
c = copy.deepcopy(a)
c['l'].append(3)
print('copy nested', a, b, c, b['l'] is a['l'])"""))
    return out


EXTRA = [
    ("defaults", """
def f(x=[]):
    x.append(1)
    return len(x)
print('default list', f(), f(), f())
def g(x={}):
    x['k'] = len(x)
    return dict(x)
print('default dict', g(), g())
def h(x=set()):
    x.add(len(x))
    return sorted(x)
print('default set', h(), h())
def i(x=bytearray()):
    x.append(1)
    return bytes(x)
print('default bytearray', i(), i())
def j(x=None):
    if x is None:
        x = []
    x.append(1)
    return len(x)
print('default None', j(), j())
class K:
    items = []
    def __init__(self):
        self.items.append(1)
    def count(self):
        return len(K.items)
K()
K()
print('class attr shared', K().count())
class L:
    def __init__(self, items=[]):
        self.items = items
        items.append(0)
m1, m2 = L(), L()
print('init default shared', m1.items is m2.items, m1.items)
"""),
    ("immutable-controls", """
def inc(x):
    x += 1
n = 5
inc(n)
print('int', n)
def cat(s):
    s += 'x'
t = 'a'
cat(t)
print('str', t)
def tup(t):
    t += (3,)
tt = (1, 2)
tup(tt)
print('tuple', tt)
u = (1, 2)
v = u
v += (3,)
print('tuple alias', u, v)
f = 1.5
def fl(x):
    x *= 2
fl(f)
print('float', f)
b = b'ab'
c = b
c += b'c'
print('bytes alias', b, c)
fs = frozenset([1])
gs = fs
gs |= {2}
print('frozenset alias', fs, gs)
"""),
    ("identity", """
a = [1]
b = a
print(a is b, id(a) == id(b))
b = b + [2]
print(a, b, a is b)
c = a
c += [3]
print(a, c, a is c)
d = a * 1
print(d is a, d == a)
e = [[0] * 2] * 2
e[0][0] = 1
print(e)
f = [[0] * 2 for _ in range(2)]
f[0][0] = 1
print(f)
g = {'a': [1]}
h = g.copy()
h['a'].append(2)
print(g, h)
i = [1, 2, 3]
j = i[:]
j[0] = 9
print(i, j)
k = i
k[0] = 7
print(i, k)
s = {1}
t = s
t = t | {2}
print(s, t)
u = s
u |= {3}
print(s, u)
"""),
    ("sort-reverse-slice", """
def srt(x):
    x.sort()
a = [3, 1, 2]
srt(a)
print(a)
def rev(x):
    x.reverse()
rev(a)
print(a)
def setslice(x):
    x[:] = [9, 8]
setslice(a)
print(a)
def delslice(x):
    del x[:1]
delslice(a)
print(a)
def rebinding(x):
    x = x + [1]
    return x
b = [0]
rebinding(b)
print(b)
def augslice(x):
    x[0:1] += [5]
c = [[1], [2]]
try:
    augslice(c)
except Exception as e:
    print(type(e).__name__)
print(c)
def inplace_sorted(x):
    x = sorted(x)
d = [2, 1]
inplace_sorted(d)
print(d)
"""),
    ("loops-and-unpack", """
rows = [[1], [2], [3]]
for r in rows:
    r += [0]
print(rows)
for i in range(len(rows)):
    rows[i] += [1]
print(rows)
for r in rows:
    r = r + [9]
print(rows)
a, b = [1], [2]
a, b = b, a
a += [5]
print(a, b)
x = y = []
x += [1]
print(x, y, x is y)
p = q = {}
p |= {'k': 1}
print(p, q)
m = n = set()
m |= {1}
print(m, n)
v = w = bytearray()
v += b'x'
print(v, w)
dq = deque()
dq2 = dq
dq2 += [1]
print(dq, dq2)
ll = [[], []]
ll[0] += [1]
print(ll)
dd = {'a': [], 'b': []}
dd['a'] += [1]
dd['b'].append(2)
print(dd)
cc = {'k': 0}
cc['k'] += 1
print(cc)
st = {'s': set()}
st['s'] |= {1}
print(st)
dc = {'d': {}}
dc['d'] |= {'z': 1}
print(dc)
"""),
    ("nested-closures", """
def counter():
    items = []
    def add(v):
        items.append(v)
        return len(items)
    def add2(v):
        items.__iadd__([v])
        return len(items)
    def add3(v):
        nonlocal items
        items += [v]
        return len(items)
    return add, add2, add3, items
add, add2, add3, items = counter()
print(add(1), add2(2), add3(3), items)
def make():
    state = {'n': 0, 'l': []}
    def bump():
        state['n'] += 1
        state['l'] += [state['n']]
        return dict(state)
    return bump
b = make()
b()
print(b())
total = []
def collect(v):
    total.append(v)
def collect2(v):
    global total
    total += [v]
def collect3(v):
    total.extend([v])
collect(1)
collect2(2)
collect3(3)
print(total)
acc = [0]
fns = [lambda i=i: acc.append(i) for i in range(3)]
for f in fns:
    f()
print(acc)
def outer(x):
    def a():
        x.append(1)
    def b():
        x[:] = x + [2]
    def c():
        x.extend([3])
    a(); b(); c()
    return x
z = []
outer(z)
print(z)
"""),
    ("method-call-via-alias-in-class", """
class Box:
    def __init__(self, items):
        self.items = items
    def add(self, v):
        self.items.append(v)
    def add2(self, v):
        self.items += [v]
    def add3(self, v):
        self.items = self.items + [v]
a = []
b = Box(a)
b.add(1)
b.add2(2)
b.add3(3)
b.add(4)
print(a, b.items)
class D:
    def __init__(self, d):
        self.d = d
    def put(self, k, v):
        self.d[k] = v
    def put2(self, k, v):
        self.d |= {k: v}
    def put3(self, k, v):
        self.d = {**self.d, k: v}
m = {}
d = D(m)
d.put(1, 1)
d.put2(2, 2)
d.put3(3, 3)
d.put(4, 4)
print(m, d.d)
class S:
    def __init__(self, s):
        self.s = s
    def add(self, v):
        self.s |= {v}
    def sub(self, v):
        self.s -= {v}
    def inter(self, v):
        self.s &= {v}
t = {1, 2, 3}
s = S(t)
s.add(9)
s.sub(1)
print(t)
s.inter(9)
print(t, s.s)
"""),
]


_counter = [0]


def wrap(label, code):
    """A scenario in a function of its own (names of different scenarios never meet); the
    scenarios about module globals stay at module level, with names of their own."""
    import re
    _counter[0] += 1
    n = _counter[0]
    handler = "except Exception as e:\n    print(%r, 'EXC', type(e).__name__)\n" % label
    if label.startswith("global"):
        code = re.sub(r"\bg\b", "g%d" % n, code)
        return "try:" + "\n".join("    " + l if l else l for l in code.split("\n")) + "\n" + handler
    body = "\n".join("    " + l if l else l for l in code.split("\n"))
    return "def scenario%d():" % n + body + "\ntry:\n    scenario%d()\n" % n + handler


def programs():
    """[(name, [(label, block source)])]"""
    progs = []
    for tname, (setup, ops, methods) in TYPES.items():
        for op, operand in ops:
            safe = {"+=": "add", "*=": "mul", "|=": "or", "-=": "sub", "&=": "and", "^=": "xor"}[op]
            progs.append((f"{tname}_{safe}", [(l, wrap(l, c)) for l, c in scenarios(tname, setup, op, operand)]))
        blocks = []
        for call in methods:
            blocks += [(l, wrap(l, c)) for l, c in method_scenarios(tname, setup, call)]
        progs.append((f"{tname}_methods", blocks))
        progs.append((f"{tname}_copies", [(l, wrap(l, c)) for l, c in copy_scenarios(tname, setup)]))
    for name, code in EXTRA:
        # the extra programs are one block each: split them at the top-level statements that print
        progs.append((name.replace("-", "_"), [(name, code)]))
    return progs


def assemble(blocks):
    """(source, [(first line, last line, label)])"""
    src = IMPORTS
    lines = src.count("\n")
    spans = []
    for label, code in blocks:
        n = code.count("\n") + 1
        spans.append((lines + 1, lines + n + 1, label))
        src += code + "\n"
        lines += n
    return src, spans


def run(cmd, cwd, timeout=60):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return p.stdout, p.stderr, p.returncode
    except subprocess.TimeoutExpired:
        return "", "timeout", -9


def diff_lines(cp, zy):
    import difflib
    out = []
    for l in difflib.unified_diff(cp.splitlines(), zy.splitlines(), "python3", "zy", n=0, lineterm=""):
        if l.startswith(("---", "+++", "@@")):
            continue
        out.append(l[:170])
    return out


def check_programs(progs, zy, out, attempts=25):
    """Run [(name, [(label, block)])] under python3 and zy; print the comparison. Returns the number with differences."""
    import re
    os.makedirs(out, exist_ok=True)
    bad = 0
    for name, blocks in progs:
        dropped = []
        for attempt in range(attempts):
            src, spans = assemble(blocks)
            path = os.path.join(out, name + ".py")
            with open(path, "w") as f:
                f.write(src)
            zo, ze, zrc = run(["flock", "-o", "/tmp/zython-build.lock", zy, "run", path], out, 900)
            text = ze + zo
            if "error:" in text and zrc != 0 and ("Zython generated code" in text or "zig build failed" in text
                                                   or re.search(r"error: [^ ]*%s.py:\d+" % re.escape(name), text)):
                lines = {int(m) for m in re.findall(r"%s\.py:(\d+)" % re.escape(name), text)}
                hit = [sp for sp in spans if any(sp[0] <= n <= sp[1] for n in lines)]
                notes = [l.strip() for l in text.splitlines() if l.startswith("note: zig:")]
                first = (notes[0] if notes else text.strip().splitlines()[0])[:160]
                if not hit:
                    print(f"BUILD {name} (unmapped): {first}")
                    bad += 1
                    break
                for sp in hit:
                    dropped.append((sp[2], first))
                blocks = [b for b in blocks if b[0] not in {sp[2] for sp in hit}]
                if not blocks:
                    break
                continue
            break
        else:
            print(f"BUILD {name}: still failing after {len(dropped)} blocks dropped")
        reasons = {}
        for label, why in dropped:
            reasons.setdefault(why, []).append(label)
            bad += 1
        for why, labels in sorted(reasons.items(), key=lambda kv: -len(kv[1])):
            print(f"BUILD {name}: {len(labels)} blocks do not compile: {why}\n      e.g. {', '.join(labels[:4])}")
        if not blocks or "error:" in (ze + zo) and zrc != 0 and "Traceback" not in ze and not zo:
            continue
        src, _ = assemble(blocks)
        path = os.path.join(out, name + ".py")
        cp_out, cp_err, cp_rc = run([sys.executable, "-I", path], out)
        if cp_out == zo and cp_rc == zrc:
            print(f"same  {name}" + (f" ({len(dropped)} blocks do not compile)" if dropped else ""))
            continue
        bad += 1
        print(f"DIFF  {name}")
        for l in diff_lines(cp_out, zo)[:60]:
            print("   " + l)
        if zrc != cp_rc:
            print(f"   exit status: python3 {cp_rc}, zy {zrc}: {ze.strip().splitlines()[-1][:150] if ze.strip() else ''}")
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    progs = [p for p in programs() if a.only in p[0]]
    if a.list:
        print(" ".join(n for n, _ in progs))
        return
    out = a.out or tempfile.mkdtemp(prefix="aliasing_")
    bad = check_programs(progs, a.zy, out)
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
