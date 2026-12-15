#!/usr/bin/env python3
"""`_tokenize` / `tokenize` / `linecache` / `traceback`: python3 -I against `zy run`.

One program runs `_tokenize.TokenizerIter` (the C module under python3, ours under zy) over about forty sources (operators, numbers, strings of every kind, f-strings and t-strings with `{{`, nested format
specifiers and `=`, continuations, open brackets, indentation, CRLF, the sources that end without a newline, and the sources that must
fail) and whole files (`tools/stdlib_swap_usage/tokenize.py`, `stdlib/cpython/*.py`), printing every token tuple (and the error
type, message, line and offset when there is one). The outputs under python3 and zy must be equal.
Then the swap-usage programs of tokenize, linecache and traceback, and one for `linecache.getline` and `traceback.format_exc()`.

    python3 tools/tokenize_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list] [--files N]
"""
import argparse
import difflib
import glob
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

SOURCES = [
    ("simple", "x = 1\nif x:\n    y = x + 2  # c\nelse:\n    y = 0\nprint(y)\n"),
    ("no-final-newline", "x = 1\nif x:\n    y = 2"),
    ("empty", ""),
    ("only-comment", "# only a comment"),
    ("blank-lines", "\n\n  \nx = 1\n\n\n"),
    ("dedents", "if a:\n    if b:\n        c\n    d\ne\n"),
    ("dedent-eof", "def f():\n    if x:\n        return 1"),
    ("comment-indent", "if x:\n    y\n  # shallower comment\n    z\n"),
    ("numbers", "0 1_000 0x_ff 0o17 0b101 1.5 .5 5. 1e10 1E-3 1_0.0_1 3j 1.5J 0e0 007 1abc 1if 2\n"),
    ("operators", "a **= b // c >> d <<= e != f <> g -> h := i ... @ ~ ^ | & % $ ? !\n"),
    ("strings", "a = 'x' \"y\" '''z\nw''' \"\"\"q\"\"\" r'\\d' b'x' rb'\\x' Br\"y\" u'u' '\\\nc'\n"),
    ("fstring-basic", 'f"a{x}b{y!r}c{z:>10}d{w=}e"\n'),
    ("fstring-braces", 'f"a{{b}}c{{{x}}}d"\n'),
    ("fstring-nested-spec", 'f"{x:{y}.{z}}" f"{a:{b:{c}}}"\n'),
    ("fstring-quotes", "f'{\"a\"}' f\"{'a'}\" f\"{\"a\"}\" f'''{x['k']}'''\n"),
    ("fstring-multiline", 'x = f"""ab\ncd{y}\nef""" + 1\n'),
    ("fstring-expr-multiline", 'if 1:\n  x = f"""{\n  a\n}"""\nz\n'),
    ("fstring-colon", 'f"{x:=5}" f"{(x:=5)}" f"{lambda x:1}" f"{x!r:^{w}}" f"{x:%Y-%m-%d}"\n'),
    ("fstring-escapes", 'f"\\N{BULLET} \\{x} \\n {y}" rf"\\{x}" fr"\\N{x}"\n'),
    ("tstring", 't"a{b}c" t"""x\n{y}""" tr"\\{z}" rt"{w!r:>5}"\n'),
    ("concatenation", 'f"a" f"b{c}" "d" f"{e}"\n'),
    ("continuation", "x = 1 + \\\n    2\nif a and \\\n   b:\n    pass\n"),
    ("brackets", "a = (1,\n     2,\n  # c\n\n     3)\nb = [\n]\nc = {\n 'k':\n 1}\n"),
    ("crlf", "x = 1\r\nif x:\r\n    y = 2  # c\r\n\r\n"),
    ("unicode", "é = 'ñ'\nπ = 3.14 # ∑\nclass Ä: pass\n"),
    ("async", "async def f():\n    await x\n    async for a in b: pass\n"),
    ("decorators-lambda", "@dec(1)\ndef f(a, *b, c=lambda x: x, **d) -> int: ...\n"),
    ("semicolons", "a = 1; b = 2;\nif a: b\n"),
    ("tabs", "if x:\n\ty = 1\n\tif y:\n\t\tz = 2\n"),
    ("formfeed", "x = 1\n\x0c\ny = 2\n"),
    ("error-eof-bracket", "x = (1,\n"),
    ("error-eof-bracket2", "foo(\n    a,\n    b\n"),
    ("error-triple", 'x = """abc\ndef\n'),
    ("error-string", "x = 'abc\ny = 1\n"),
    ("error-fstring", 'x = f"abc\n'),
    ("error-fstring-brace", 'x = f"abc}"\n'),
    ("error-fstring-nesting", 'f"{x:{y:{z:{w}}}}"\n'),
    ("error-continuation", "x = 1 \\ y\n"),
    ("error-continuation-eof", "x = 1 \\\n"),
    ("error-dedent", "if x:\n        a\n    b\n"),
    ("error-tabs", "if x:\n        a\n\tb\n"),
    ("error-number", "x = 1_\ny = 0x\nz = 0b12\n"),
    ("error-prefix", "x = ur'abc'\n"),
    ("error-nonprintable", "x = 1 \x01\n"),
]

PROGRAM = '''\
import _tokenize

SOURCES = %(sources)r
FILES = %(files)r


def dump(name, lines):
    print("==", name)
    pos = [0]

    def readline():
        if pos[0] >= len(lines):
            return ""
        pos[0] += 1
        return lines[pos[0] - 1]

    n = 0
    try:
        for t in _tokenize.TokenizerIter(readline, extra_tokens=True):
            print(t)
            n += 1
    except SyntaxError as e:
        print(type(e).__name__, e.msg, e.lineno, e.offset)
    print("tokens", n)


for name, lines in SOURCES:
    dump(name, lines)
for path in FILES:
    with open(path) as f:
        dump(path, f.readlines())
'''

GETLINE = '''\
import linecache
import os
import tempfile
import traceback

p = os.path.join(tempfile.mkdtemp(), "mod_for_linecache.py")
with open(p, "w") as f:
    f.write("def f():\\n    return 1 / 0\\n\\nvalue = f()\\n")
print(repr(linecache.getline(p, 1)), repr(linecache.getline(p, 2)), repr(linecache.getline(p, 9)))
print(len(linecache.getlines(p)))
src = open(p).read()
ns = {}
code = compile(src, p, "exec")
try:
    exec(code, ns)
except ZeroDivisionError:
    text = traceback.format_exc()
    print(text.replace(p, "<mod>"))
try:
    1 / 0
except ZeroDivisionError as e:
    print(traceback.format_exception_only(type(e), e))
    print(traceback.format_exception(e)[-1])
'''


def run(cmd, timeout):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
                           env={**os.environ, "ZYTHON_STDLIB": os.environ.get("ZYTHON_STDLIB") or os.path.join(ROOT, "stdlib")})
        return p.stdout, p.stderr, p.returncode
    except subprocess.TimeoutExpired:
        return "", "timeout", -9


def first_diff(a, b, limit=8):
    out = []
    for l in difflib.unified_diff(a.splitlines(), b.splitlines(), "python3", "zy", n=1, lineterm=""):
        if l.startswith(("---", "+++")):
            continue
        out.append(l[:200])
        if len(out) >= limit:
            break
    return out


def check(name, path, zy, out):
    cp_out, cp_err, cp_rc = run([sys.executable, "-I", path], 900)
    zy_out, zy_err, zy_rc = run(["flock", "-o", "/tmp/zython-build.lock", "bash", "-c",
                                 f"ulimit -v 2500000; timeout 900 {zy} run {path}"], 1800)
    if cp_out == zy_out and cp_rc == zy_rc:
        print(f"OK   {name}  ({len(cp_out.splitlines())} lines)")
        return 0
    print(f"DIFF {name}: python3 rc={cp_rc}, zy rc={zy_rc}")
    for l in first_diff(cp_out, zy_out):
        print("     " + l)
    if zy_rc != 0:
        for l in zy_err.strip().splitlines()[:8]:
            print("     zy: " + l[:200])
    return 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out", "Debug", "bin", "zy"))
    ap.add_argument("--out", default=None)
    ap.add_argument("--only", default="", help="only programs whose name contains this")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--files", type=int, default=6, help="how many stdlib/cpython/*.py files to tokenize whole")
    args = ap.parse_args()
    out = args.out or tempfile.mkdtemp(prefix="tokenize_check_")
    os.makedirs(out, exist_ok=True)

    files = [os.path.join(ROOT, "tools", "stdlib_swap_usage", "tokenize.py")]
    cands = ["tokenize.py", "token.py", "linecache.py", "textwrap.py", "bisect.py", "keyword.py", "tabnanny.py", "traceback.py"]
    for c in cands:
        p = os.path.join(ROOT, "stdlib", "cpython", c)
        if os.path.exists(p) and len(files) < args.files + 1:
            files.append(p)

    import io
    sources = [(n, io.StringIO(t, newline="").readlines()) for n, t in SOURCES]
    progs = [("sources", PROGRAM % {"sources": sources, "files": files}), ("getline_traceback", GETLINE)]
    for u in ("tokenize", "linecache", "traceback"):
        with open(os.path.join(ROOT, "tools", "stdlib_swap_usage", u + ".py")) as f:
            progs.append(("usage_" + u, f.read()))
    if args.list:
        for name, _ in progs:
            print(name)
        for n, _ in SOURCES:
            print("  source:", n)
        return 0
    bad = 0
    for name, src in progs:
        if args.only not in name:
            continue
        path = os.path.join(out, name + ".py")
        with open(path, "w") as f:
            f.write(src)
        bad += check(name, path, args.zy, out)
    print(f"{bad} differing; programs in {out}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
