#!/usr/bin/env python3
"""Text and bytes semantics: python3 -I against `zy run`.

Same technique as tools/exceptions_check.py: every scenario is a function of its own in a generated program
(tools/aliasing_check.py runs them: a scenario that does not compile is dropped and reported, the rest are compared
on stdout and exit status). Each row prints `expr OK repr(result)` or `expr EXC type str(e)`.

    python3 tools/text_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list] [--each] [--rows N]
"""
import argparse
import itertools
import os
import re
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aliasing_check as ac  # noqa: E402

ac.IMPORTS = "import math\nimport sys\n"

ROW_SIZE = [4]


def row(expr):
    """One table row: an expression (printed) or, with a leading '!', a statement."""
    lab = repr(expr.lstrip("!"))
    body = expr[1:] if expr.startswith("!") else f"print({lab}, 'OK', repr({expr}))"
    return (f"    try:\n        {body}\n    except BaseException as e:\n"
            f"        print({lab}, 'EXC', type(e).__name__, repr(str(e)))\n")


def valid(expr):
    """A row that python3 itself cannot compile would take the whole program down."""
    import warnings
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            compile("def go():\n" + row(expr), "<row>", "exec")
        return True
    except SyntaxError:
        return False


def table(label, exprs, pre=""):
    out = []
    size = ROW_SIZE[0]
    exprs = [x for x in exprs if valid(x)]
    for i in range(0, len(exprs), size):
        rows = "".join(row(x) for x in exprs[i:i + size])
        out.append((f"{label}#{i // size}", ac.wrap(f"{label}#{i // size}", "\n" + pre + "def go():\n" + rows + "go()")))
    return out


def calls(recv, meth, argsets):
    return [f"{recv}.{meth}({a})" for a in argsets]


STRS = ["'a,b,,c'", "'  x  y '", "'abc'", "''", "'ñandú ΣΑΣ'", "'a\\tb\\n\\rc'", "'ß ǆ ﬁ İ'"]
BYTES = ["b'a,b,,c'", "b'  x  y '", "b'abc'", "b''", "bytearray(b'a,b,,c')", "bytearray(b' x ')"]


# ---- methods ------------------------------------------------------------------------------------

def split_family():
    out = []
    for p, (s, sep) in {"str": ("'a,b,,c, d'", "','"), "bytes": ("b'a,b,,c, d'", "b','"),
                        "bytearray": ("bytearray(b'a,b,,c, d')", "b','")}.items():
        ex = []
        for m in ("split", "rsplit"):
            for a in ("", sep, f"{sep}, 1", f"{sep}, 0", f"{sep}, -1", f"{sep}, 100", "None, 1", "maxsplit=1", f"{sep}, maxsplit=2"):
                ex.append(f"{s}.{m}({a})")
        ex += [f"{s}.{m}({a})" for m in ("split", "rsplit") for a in ("''", "b''")]
        ex += [f"{s}.{m}({a})" for m in ("partition", "rpartition") for a in (sep, "'zz'" if p == "str" else "b'zz'", "''" if p == "str" else "b''")]
        ex += [f"{s}.partition(1)", f"{s}.split(1)"]
        out += table(f"split:{p}", ex)
    ws = ["'  a  b\\tc\\n d  '", "b'  a  b\\tc\\n d  '", "'\\xa0a\\u2003b\\u200b'", "' \\x1c\\x1d\\x1e\\x1f\\x85a'"]
    ex = []
    for w in ws:
        ex += [f"{w}.split()", f"{w}.split(None, 1)", f"{w}.rsplit(None, 1)", f"{w}.split(None, 0)", f"{w}.strip()"]
    out += table("split:whitespace", ex)
    return out


def strip_family():
    out = []
    for s, ch in (("'xxabcxx'", "'x'"), ("'xyabcyx'", "'xy'"), ("'abc'", "''"), ("'  abc  '", "None"), ("b'xxabcxx'", "b'x'"),
                  ("b'  abc  '", "None"), ("bytearray(b'xyabcyx')", "b'xy'")):
        ex = [f"{s}.{m}({ch})" for m in ("strip", "lstrip", "rstrip")]
        ex += [f"{s}.{m}()" for m in ("strip", "lstrip", "rstrip")]
        out += table("strip:" + re.sub(r"\W", "", s)[:12], ex)
    ex = ["'a'.strip(1)", "b'a'.strip('a')", "'a'.strip('a', 'b')"]
    for s, pre in (("'prefix-body-suffix'", "'prefix-'"), ("b'prefix-body-suffix'", "b'prefix-'")):
        suf = "'-suffix'" if s[0] != "b" else "b'-suffix'"
        ex += [f"{s}.removeprefix({pre})", f"{s}.removesuffix({suf})", f"{s}.removeprefix({s})", f"{s}.removeprefix({suf})",
               f"{s}.removeprefix({'b' if s[0] == 'b' else ''}'')", f"{s}.removesuffix(1)"]
    out += table("strip:misc", ex)
    return out


def search_family():
    out = []
    idx = ["", "0", "2", "-2", "-100", "100", "0, 3", "1, -1", "-3, -1", "3, 1", "None, 2", "2, None", "5, 100", "0, 0", "-1, -2"]
    for s, sub in (("'abcabc'", "'bc'"), ("'abcabc'", "''"), ("b'abcabc'", "b'bc'"), ("b'abcabc'", "b''"), ("bytearray(b'abcabc')", "b'c'"),
                   ("'ñandúñ'", "'ñ'"), ("b'abcabc'", "98"), ("''", "''")):
        ex = []
        for m in ("find", "rfind", "index", "rindex", "count"):
            for i in idx:
                ex.append(f"{s}.{m}({sub}{', ' + i if i else ''})")
        out += table("search:" + re.sub(r"\W", "", s + sub)[:14], ex)
    ex = []
    for s, sub in (("'abcabc'", "'bc'"), ("b'abcabc'", "b'bc'")):
        for m in ("startswith", "endswith"):
            ex += [f"{s}.{m}({sub})", f"{s}.{m}(({sub}, {sub}))", f"{s}.{m}(())", f"{s}.{m}(({sub},), 1)", f"{s}.{m}({sub}, -2)",
                   f"{s}.{m}({sub}, 0, -1)", f"{s}.{m}({sub}, 5, 2)", f"{s}.{m}('')", f"{s}.{m}(['a'])", f"{s}.{m}(1)", f"{s}.{m}({sub}, 100)",
                   f"{s}.{m}('', 100)", f"{s}.{m}('', 6)", f"{s}.{m}('', 7)"]
    out += table("search:startswith", ex)
    ex = ["'a' in 'abc'", "'' in 'abc'", "'' in ''", "'abc' in 'abc'", "'abcd' in 'abc'", "b'' in b'abc'", "98 in b'abc'", "'a' in b'abc'",
          "b'a' in 'abc'", "300 in b'abc'", "-1 in b'abc'", "1 in 'abc'", "'ñ' in 'ñandú'", "b'a' in bytearray(b'abc')", "bytearray(b'a') in b'abc'"]
    out += table("search:in", ex)
    return out


def edit_family():
    out = []
    ex = []
    for s, a, b in (("'aaaa'", "'a'", "'bb'"), ("b'aaaa'", "b'a'", "b'bb'"), ("'abc'", "''", "'-'"), ("b'abc'", "b''", "b'-'"), ("''", "''", "'x'")):
        for c in ("", ", 0", ", 1", ", 2", ", -1", ", 100", ", count=1"):
            ex.append(f"{s}.replace({a}, {b}{c})")
    ex += ["'abc'.replace('a')", "'abc'.replace(1, 'a')", "'abc'.replace('a', 1)", "b'abc'.replace('a', b'b')"]
    out += table("edit:replace", ex)
    ex = []
    for s in ("'a\\tbc\\td\\te'", "'\\t\\ta'", "'ab\\n\\tc'", "'a\\rb\\tc'", "b'a\\tbc\\td'", "bytearray(b'\\ta')"):
        ex += [f"{s}.expandtabs()", f"{s}.expandtabs(4)", f"{s}.expandtabs(1)", f"{s}.expandtabs(0)", f"{s}.expandtabs(-1)", f"{s}.expandtabs(tabsize=3)"]
    out += table("edit:expandtabs", ex)
    ex = []
    for s in ("'a\\nb\\r\\nc\\rd\\x0be\\x0cf\\x1cg\\x1dh\\x1ei\\x85j\\u2028k\\u2029l'", "'a\\n'", "'\\n'", "''", "'a\\n\\nb'", "'a\\r\\n'", "b'a\\nb\\r\\nc\\rd\\x0be'", "bytearray(b'a\\nb')"):
        ex += [f"{s}.splitlines()", f"{s}.splitlines(True)", f"{s}.splitlines(keepends=True)", f"{s}.splitlines(0)"]
    out += table("edit:splitlines", ex)
    ex = []
    for s in ("'abc'", "b'abc'", "'-5'", "'+5'", "''", "'abcdef'", "bytearray(b'12')", "'ñ'"):
        ex += [f"{s}.zfill(6)", f"{s}.zfill(0)", f"{s}.zfill(-1)", f"{s}.zfill(2)"]
        for m in ("center", "ljust", "rjust"):
            fill = "b'*'" if s[0] in "bB" else "'*'"
            ex += [f"{s}.{m}(7)", f"{s}.{m}(7, {fill})", f"{s}.{m}(2)", f"{s}.{m}(0, {fill})", f"{s}.{m}(8, {fill})", f"{s}.{m}(4, {fill})"]
    ex += ["'a'.center(5, '**')", "'a'.center(5, '')", "'a'.center(5, 1)", "b'a'.center(5, 'x')", "'a'.center('5')"]
    out += table("edit:justify", ex)
    ex = []
    for s in ("'Hello World'", "'ñandú ΣΑΣ'", "'ß ǆ ﬁ İ ǅ'", "'ΑΣ Σ'", "'a1b2 c3d'", "\"they're bill's\"", "'ǆungla ǈ'", "'ÀÉÎ ÕÜ'", "'ᾳ ﬃ ŉ'", "'\\u0130'", "'I'"):
        ex += [f"{s}.{m}()" for m in ("upper", "lower", "title", "swapcase", "casefold", "capitalize")]
    for s in ("b'Hello World'", "b'abc DEF 1x'", "bytearray(b'hello wORLD')", "b'\\xe9\\xc9a'"):
        ex += [f"{s}.{m}()" for m in ("upper", "lower", "title", "swapcase", "capitalize")]
    out += table("edit:case", ex)
    return out


def predicates():
    out = []
    chars = ["''", "'a'", "'A1'", "'1'", "'²'", "'½'", "'٣'", "'Ⅷ'", "'a b'", "' '", "'\\t'", "'_a1'", "'1a'", "'ñ'", "'日本'", "'ǅ'", "'\\x00'",
             "'\\u200b'", "'\\u2028'", "'\\xa0'", "'\\x85'", "'a\\n'", "'\\U0001d7ce'", "'\\U0001f600'", "'\\ud800'", "'ª'", "'ǆ'", "'ᾈ'", "'€'"]
    for c in chars:
        ex = [f"{c}.{m}()" for m in ("isdigit", "isnumeric", "isdecimal", "isidentifier", "isprintable", "isalpha", "isalnum", "isspace",
                                      "isupper", "islower", "istitle", "isascii")]
        out += table("pred:str" + re.sub(r"\W", "", c)[:8] + str(len(out)), ex)
    for c in ("b''", "b'a'", "b'A1'", "b'1'", "b' '", "b'\\t\\n\\x0b\\x0c\\r '", "b'\\xe9'", "b'ab cd'", "b'Ab Cd'", "bytearray(b'ab')"):
        ex = [f"{c}.{m}()" for m in ("isdigit", "isalpha", "isalnum", "isspace", "isupper", "islower", "istitle", "isascii")]
        out += table("pred:bytes" + str(len(out)), ex)
    return out


def translate_family():
    out = []
    ex = ["str.maketrans('ab', 'xy')", "str.maketrans('ab', 'xy', 'c')", "str.maketrans({'a': 'x', 98: None, 'c': 'yz'})",
          "str.maketrans('ab', 'x')", "str.maketrans('a')", "str.maketrans({'ab': 'x'})", "str.maketrans({1.5: 'x'})",
          "'abcabc'.translate(str.maketrans('ab', 'xy'))", "'abcabc'.translate({97: 'Z', 98: None})", "'abc'.translate({97: 98})",
          "'abc'.translate({97: 'xyz'})", "'abc'.translate({97: 1114112})", "'abc'.translate({97: -1})", "'abc'.translate({97: 1.5})", "'abc'.translate([])",
          "'abc'.translate(['A', 'B'])", "'abc'.translate('x')", "'ñandú'.translate({ord('ñ'): 'n', ord('ú'): None})",
          "bytes.maketrans(b'ab', b'xy')", "bytes.maketrans(b'ab', b'x')", "bytes.maketrans('ab', 'xy')",
          "b'abcabc'.translate(bytes.maketrans(b'ab', b'xy'))", "b'abc'.translate(None, b'b')", "b'abc'.translate(None)", "b'abc'.translate(b'x')",
          "b'abc'.translate(bytes(range(256)), b'ac')", "bytearray(b'abc').translate(None, b'a')", "len(bytes.maketrans(b'a', b'b'))"]
    out += table("translate", ex)
    return out


def encode_family():
    out = []
    ex = []
    for s in ("'abc'", "'ñandú'", "'日本'", "'a\\u20acb'", "'\\U0001f600'", "'\\ud800'", "'a\\udc80b'", "''"):
        ex += [f"{s}.encode()", f"{s}.encode('ascii')", f"{s}.encode('ascii', 'ignore')", f"{s}.encode('ascii', 'replace')",
               f"{s}.encode('ascii', 'xmlcharrefreplace')", f"{s}.encode('ascii', 'backslashreplace')", f"{s}.encode('ascii', 'namereplace')",
               f"{s}.encode('latin-1', 'replace')", f"{s}.encode('latin-1', 'strict')", f"{s}.encode('utf-8', 'surrogatepass')",
               f"{s}.encode('utf-8', 'ignore')", f"{s}.encode('utf-8', 'replace')", f"{s}.encode('utf-16')", f"{s}.encode('utf-16-le')",
               f"{s}.encode('utf-32-be')", f"{s}.encode('ascii', 'surrogateescape')", f"{s}.encode('nosuchcodec')", f"{s}.encode('ascii', 'nosuchhandler')",
               f"{s}.encode(encoding='utf-8', errors='strict')", f"{s}.encode('UTF8')", f"{s}.encode('Latin_1')"]
    out += table("encode:str", ex)
    ex = []
    for b in ("b'abc'", "b'\\xc3\\xb1'", "b'\\xff'", "b'a\\xffb'", "b'\\xe2\\x82'", "b'\\xed\\xa0\\x80'", "b'\\xf0\\x9f\\x98\\x80'", "b''", "b'\\xc0\\x80'", "bytearray(b'ab\\xff')"):
        ex += [f"{b}.decode()", f"{b}.decode('ascii')", f"{b}.decode('utf-8', 'ignore')", f"{b}.decode('utf-8', 'replace')",
               f"{b}.decode('utf-8', 'backslashreplace')", f"{b}.decode('utf-8', 'surrogateescape')", f"{b}.decode('utf-8', 'surrogatepass')",
               f"{b}.decode('latin-1')", f"{b}.decode('utf-16')", f"{b}.decode('nosuchcodec')", f"{b}.decode('cp1252', 'replace')",
               f"{b}.decode(encoding='utf-8', errors='strict')", f"str({b}, 'utf-8')", f"str({b}, 'utf-8', 'replace')"]
    out += table("encode:bytes", ex)
    return out


def byteslike():
    out = []
    ex = ["b'abc'[0]", "b'abc'[-1]", "b'abc'[1:]", "b'abc'[::-1]", "b'abc'[5]", "bytearray(b'abc')[0]", "bytearray(b'abc')[1:]", "list(b'abc')",
          "tuple(bytearray(b'ab'))", "bytes([65, 66])", "bytes([256])", "bytes([-1])", "bytes(3)", "bytes(-1)", "bytes('a')", "bytes('a', 'utf-8')",
          "bytes(b'x')", "bytes(bytearray(b'x'))", "bytes([1.5])", "bytes(['a'])", "bytearray(3)", "bytearray('a', 'ascii')", "bytes(range(3))",
          "b'a' + b'b'", "b'a' + bytearray(b'b')", "bytearray(b'a') + b'b'", "b'a' + 'b'", "b'ab' * 3", "b'ab' * 0", "b'ab' * -1", "3 * b'ab'", "b'ab' * 1.5",
          "b'a' == bytearray(b'a')", "b'a' == 'a'", "b'a' < b'b'", "b'a' < bytearray(b'b')", "b'a' < 'b'", "b'ab' < b'a'", "bytearray(b'a') == bytearray(b'a')",
          "hash(b'a') == hash(bytearray(b'a'))", "bytes.fromhex('41 42')", "bytes.fromhex('4')", "bytes.fromhex('zz')", "b'AB'.hex()", "b'AB'.hex(':')",
          "b'AB'.hex(':', 1)", "bytearray(b'AB').hex()", "b'a,b'.join([b'x', b'y'])", "b','.join([b'x', 'y'])", "b','.join([])", "b','.join(bytearray(b'ab'))",
          "b'ab'.join([b'x', bytearray(b'y')])", "bytes(b'x').decode()", "repr(b'a\\'b\"c')", "repr(b'a\"c')", "repr(b'\\x00\\xff\\n\\t\\\\')", "str(b'x')", "repr(bytearray(b'a\\'b'))",
          "repr(bytearray())", "b'%d-%s' % (1, b'x')", "b'%s' % 'x'", "b'%b' % (b'x',)", "b'%c' % 65", "b'%r' % (1,)", "b'%a' % ('é',)", "b'%x' % 255",
          "b'abc'.isalpha()", "b'\\xe9'.isalpha()", "bytes(1) == b'\\x00'", "bool(b'')", "len(bytearray(b'abc'))", "max(b'abc')", "sum(b'abc')", "sorted(b'cba')",
          "b'a'.zfill(3)", "bytearray(b'abc').pop()", "bytearray(b'abc').pop(0)", "bytearray().pop()"]
    out += table("bytes:misc", ex)
    ex = ["!b = bytearray(b'abc'); b[0] = 90; print(b)", "!b = bytearray(b'abc'); b[0] = 256; print(b)", "!b = bytearray(b'abc'); b[0] = b'x'",
          "!b = bytearray(b'abc'); b[1:2] = b'XYZ'; print(b)", "!b = bytearray(b'abc'); b.append(300)", "!b = bytearray(b'abc'); b.extend([1, 2]); print(b)",
          "!b = bytearray(b'abc'); b.extend('x')", "!b = bytearray(b'abc'); del b[0]; print(b)", "!b = bytearray(b'abc'); b += b'd'; print(b)",
          "!b = bytearray(b'abc'); b *= 2; print(b)", "!b = bytearray(b'abc'); b.insert(1, 120); print(b)", "!b = bytearray(b'abc'); b.remove(98); print(b)",
          "!b = bytearray(b'abc'); b.reverse(); print(b)", "!b = bytearray(b'abc'); b.clear(); print(b)", "!b = bytearray(b'abc'); print(b.copy() == b)",
          "!b = bytearray(b'abc'); b[::2] = b'XY'; print(b)", "!b = bytearray(b'abc'); b[::2] = b'X'", "!b = bytearray(b'abc'); b[5:7] = b'Z'; print(b)",
          "!print(bytearray(b'a').take(1))", "!print(bytearray.fromhex('4142'))"]
    out += table("bytes:mutate", ex)
    return out


# ---- formatting ---------------------------------------------------------------------------------

def format_spec():
    out = []
    specs = ["", "10", "<10", ">10", "^10", "*<10", "0>10", "=10", "+", "-", " ", "+10", "010", "#x", "#o", "#b", "#010x", "#X", ",", "_", ",d", "_d", "_x", "_b", "_o",
             ",.2f", "_.2f", "10,.2f", ".0f", ".1f", ".3f", "e", ".2e", "E", ".0e", "g", ".3g", "G", "#g", "#.3g", ".0g", "%", ".1%", "#.0%", "n", "c", "s", ".2s", "10s", "<5s",
             "x", "X", "b", "o", "d", "f", "F", "r", "a", "10.3", ".3", "010.3f", "+.2f", " .2f", "=+10.2f", "^+10.2f", "z.1f", "#", "#d", "#.0f", "_.3f", "1_0", "5.5s", "=5", "<", "?", "10.", "10.x"]
    vals = ["42", "-42", "0", "255", "3.14159", "-3.14159", "0.0", "-0.0", "float('inf')", "-float('inf')", "float('nan')", "1e20", "1e-7", "123456789.123456789",
            "2**70", "-(2**70)", "True", "False", "'hello'", "'ñandú'", "65", "1234567.891", "0.000123456", "1e100", "5e-324", "12345678", "0.5", "2.5", "1.5", "2.675", "1e16", "1e15"]
    for v in vals:
        ex = [f"format({v}, {s!r})" for s in specs]
        out += table("fmt:" + re.sub(r"\W", "", v)[:12] + str(len(out)), ex)
    ex = ["format(65, 'c')", "format(0x1f600, 'c')", "format(-1, 'c')", "format(0x110000, 'c')", "format(1.5, 'c')", "format('a', 'c')", "format(1, 's')", "format(1.5, 'd')",
          "format('a', 'd')", "format('a', '+')", "format('a', '=5')", "format('a', '010')", "format('a', ',')", "format(1, 'z')", "format(1.5, 'x')", "format(True, 'd')", "format(True, 'x')",
          "format(True, '')", "format(True, 's')", "format(None, '')", "format(None, '>6')", "format([1], '')", "format([1], '10')", "format(1j, '')", "format(1j, '.2f')",
          "format(3+4j, '10.2e')", "format(1, ',d')", "format(1.5, '_d')", "format(1, ',x')", "format(1, ',b')", "format(2**64, '_x')", "format(2**64, ',')", "format(2**64, 'e')",
          "format(10**400, 'e')", "format(10**400, 'f')", "format(2**64, 'c')", "format(1, '1000000000000000000000')", "format(1, ',,')", "format(1, '__')", "format(1, '.')", "format(1, '.-1')",
          "format(1.0, 'n')", "format(1234567.5, 'n')", "format(12, 'n')", "format(1e22, 'n')", "format(255, '#_x')", "format(255, '#010_x')", "format(-255, '#010_x')",
          "format(-255, '=+#12_x')", "format(0, '#x')", "format(0, '#b')", "format(1.5, '#x')", "format('é', '5')", "format('éé', '^6')", "format('é', '*^4')", "format('', '5')", "format('abc', '.0')",
          "format('abc', '.10')", "format('abc', '5.2')", "format(1+2j, 'g')", "format(float('inf'), '010')", "format(float('nan'), '010.3f')", "format(-float('inf'), '+010')",
          "format(float('nan'), '+')", "format(float('nan'), ' ')", "format(-0.0, '+')", "format(-0.0, ' ')", "format(-0.0, 'z.1f')", "format(-0.0001, 'z.1f')", "format(-0.0001, '.1f')",
          "format(0.1+0.2, '.17g')", "format(1/3, '.20f')", "format(1e23, 'f')", "format(1e23, '.0f')", "format(123456789012345678, 'e')", "format(0.1, '.30f')"]
    out += table("fmt:misc", ex)
    return out


def fstrings():
    out = []
    pre = "x = 3.14159\ni = 42\ns = 'ñ\\'a\"b'\nw = 12\np = 3\nnames = {'k': 5}\nclass O:\n    attr = 'at'\n    def __format__(self, spec):\n        return 'O<' + spec + '>'\n    def __repr__(self):\n        return 'O()'\nobj = O()\nlst = [10, 20]\n"
    ex = ["f'{x}'", "f'{x:.2f}'", "f'{x!r}'", "f'{x!s}'", "f'{x!a}'", "f'{s!r}'", "f'{s!s}'", "f'{s!a}'", "f'{s!r:>20}'", "f'{s!a:^20}'", "f'{i=}'", "f'{i = }'", "f'{x=:.2f}'",
          "f'{x=!r}'", "f'{s=}'", "f'{i=:>6}'", "f'{lst[0]=}'", "f'{names[\"k\"]=}'", "f'{i:{w}}'", "f'{x:{w}.{p}f}'", "f'{x:{w}.{p}}'", "f'{i:>{w}}'", "f'{i:{\">\"}{w}}'", "f'{i:{w}{\"d\"}}'",
          "f'{x:{\"\"}}'", "f'{obj}'", "f'{obj:abc}'", "f'{obj:{w}}'", "f'{obj!r}'", "f'{obj!s}'", "f'{obj=}'", "f'{obj.attr}'", "f'{lst[1]}'", "f'{names[\"k\"]}'", "f'{{}}'", "f'{{{i}}}'",
          "f'{{i}}'", "f'{i}{i}'", "f'a{i}b{x:.1f}c'", "f'{i if i > 3 else 0}'", "f'{(lambda: 7)()}'", "f'{i:,}'", "f'{i * 1000:,}'", "f'{x:e}'", "f'{i:#x}'", "f'{i:b}'", "f'{i!r:>{w}}'",
          "f'{\"nested\"}'", "f'{f\"{i}\"}'", "f'{f\"{i:{w}}\"}'", "f'{\"a\" \"b\"}'", "f'{i:{w}.{p}}'", "f'{s:{w}}'", "f'{None}'", "f'{None:>6}'", "f'{True}'", "f'{True:d}'", "f'{1+2j}'",
          "f'{i!r}' f'{x}'", "f'{i:{w}}' 'plain'", "f'{ i }'", "f'{i:\\n}'", "f'{\"\\n\"}'", "f'{i!s:5}|'", "f'{x:{p}}'", "f'{x:.{p}}'", "f'{x:{w}.{p}e}'", "f'''{i}\n{x}'''",
          "rf'{i}\\n'", "f'\\N{BULLET}{i}'", "f'\\x41{i}'", "f'{i:>{w}{\"\"}}'"]
    out += table("fstring", ex, pre)
    return out


def percent_format():
    out = []
    ex = ["'%s' % 1", "'%s' % (1,)", "'%s' % ((1, 2),)", "'%s' % (1, 2)", "'%s %s' % (1,)", "'%s %s' % (1, 2, 3)", "'%d' % 3.9", "'%d' % -3.9", "'%d' % '3'", "'%i' % 3", "'%u' % 3",
          "'%5d|%-5d|%05d|%+d|% d' % (1, 2, 3, 4, 5)", "'%x %X %o %#x %#o %#X' % (255, 255, 8, 255, 8, 255)", "'%x' % -255", "'%#x' % 0", "'%b' % 5", "'%e %E' % (12345.678, 0.00012)",
          "'%f %F' % (1.5, 2.5)", "'%.2f' % 2.675", "'%10.3f|%-10.3f|' % (3.14159, 3.14159)", "'%g %G' % (1e-5, 1e20)", "'%g' % 100000", "'%g' % 1000000", "'%#g' % 1.0", "'%.0f' % 0.5", "'%.0f' % 1.5",
          "'%r' % 'a'", "'%r' % ('é',)", "'%a' % ('é',)", "'%a' % ('日\\n',)", "'%s' % 'é'", "'%c' % 65", "'%c' % 'a'", "'%c' % 'ab'", "'%c' % -1", "'%c' % 0x110000", "'%c' % 1.5", "'%%' % ()", "'%5%' % ()",
          "'100%%' % ()", "'%' % ()", "'%z' % 1", "'%(a)s' % {'a': 1}", "'%(a)s %(b)d' % {'a': 'x', 'b': 2}", "'%(a)s' % {'b': 1}", "'%(a)s' % (1,)", "'%(a)s' % 1", "'%s' % {'a': 1}", "'%(a)s %s' % {'a': 1}",
          "'%s %(a)s' % {'a': 1}", "'%(a)5.1f|' % {'a': 3.14159}", "'%*d' % (5, 1)", "'%-*d|' % (5, 1)", "'%.*f' % (2, 3.14159)", "'%*d' % (1,)", "'%.*f' % ('a', 1.0)", "'%s' % None", "'%d' % None",
          "'%s %r' % ('a', 'a')", "'%5s|%-5s|%.2s|' % ('abc', 'abc', 'abc')", "'%5r|' % 'a'", "'%s' % [1, 'a']", "'%s' % (1.0,)", "'%d' % True", "'%s' % True", "'%f' % 1", "'%d' % 2**70",
          "'%x' % 2**70", "'%e' % 2**70", "'%f' % float('inf')", "'%f' % float('nan')", "'%d' % float('inf')", "'%d' % float('nan')", "'%5.1f' % -0.0", "'%+f' % float('inf')", "'%010f' % float('inf')",
          "'%s' % 'a' % ()", "'%s' % ()", "'%s' % []", "'%d %d' % [1, 2]", "'%.3d' % 5", "'%+.3d' % 5", "'%x' % 1.5", "'%o' % 1.5", "'%ld' % 3", "'%hd' % 3", "'%lld' % 3", "'%.3s' % 'ñandú'",
          "'%-10s|' % 'ñ'", "'% 5d' % -3", "'%+5d' % 3", "'%#5x' % 255", "'%#05x' % 255", "'%-#5x|' % 255", "'%.0e' % 12345.0", "'%#.0e' % 12345.0", "'%#.0f' % 3.0", "'%g' % 0.0001", "'%g' % 0.00001", "'%g' % 1e16",
          "'%.10g' % 1e16", "'%r' % 1.5", "'%s' % 1e22", "'%s' % 10**25", "'%s' % (2**70,)"]
    out += table("percent", ex)
    return out


def str_format():
    out = []
    pre = "class P:\n    x = 5\n    d = {'k': 'v', 1: 'one'}\n    l = [7, 8]\n    def __str__(self):\n        return 'P!'\n    def __repr__(self):\n        return 'P()'\n    def __format__(self, s):\n        return 'P<' + s + '>'\np = P()\nd = {'k': 'v', 'n': 3}\nl = [10, 20, 30]\nt = (1, 'two')\n"
    ex = ["'{}'.format(1)", "'{} {}'.format(1, 2)", "'{0} {1} {0}'.format('a', 'b')", "'{1} {0}'.format('a', 'b')", "'{a} {b}'.format(a=1, b=2)", "'{0} {a}'.format(1, a=2)", "'{}'.format()", "'{0}{}'.format(1, 2)",
          "'{}{0}'.format(1, 2)", "'{1}'.format(1)", "'{a}'.format(b=1)", "'{.x}'.format(p)", "'{0.x}'.format(p)", "'{0.d[k]}'.format(p)", "'{0.d[1]}'.format(p)", "'{0.l[1]}'.format(p)", "'{0.l[-1]}'.format(p)",
          "'{0[0]}'.format(l)", "'{0[-1]}'.format(l)", "'{0[k]}'.format(d)", "'{k}'.format(**d)", "'{0[1]}'.format(t)", "'{0[5]}'.format(t)", "'{0[x]}'.format(t)", "'{0[}'.format(t)", "'{0.nope}'.format(p)",
          "'{!r}'.format('a')", "'{!s}'.format('a')", "'{!a}'.format('é')", "'{0!r:>8}'.format('a')", "'{!x}'.format(1)", "'{!}'.format(1)", "'{!rr}'.format(1)", "'{0!s}'.format(p)", "'{0!r}'.format(p)",
          "'{0}'.format(p)", "'{0:xyz}'.format(p)", "'{:>{}}'.format('a', 5)", "'{:{}}'.format('a', 5)", "'{:{}{}}'.format(1, '>', 5)", "'{0:{1}}'.format('a', 5)", "'{0:{w}}'.format('a', w=5)",
          "'{:{}.{}f}'.format(3.14159, 8, 2)", "'{0:{1}.{2}f}'.format(3.14159, 8, 2)", "'{:{}}'.format('a')", "'{:{x}}'.format('a')", "'{:{{}}}'.format('a')", "'{{}}'.format()", "'{{{}}}'.format(1)",
          "'{{{{}}}}'.format()", "'}'.format()", "'{'.format()", "'}}'.format()", "'{{'.format()", "'{:}'.format(1)", "'{:'.format(1)", "'{0:'.format(1)", "'{a.b}'.format(a=p)", "'{a[0]}'.format(a=l)",
          "'{ }'.format(1)", "'{ 0}'.format(1)", "'{0 }'.format(1)", "'{-1}'.format(1)", "'{+1}'.format(1)", "'{1.5}'.format(1)", "'{0.real}'.format(1)", "'{0.imag}'.format(1.5)", "'{0.__class__.__name__}'.format(1)",
          "'{0.__class__}'.format(1)", "'{0[0]}'.format('abc')", "'{0[0]}'.format({0: 'z'})", "'{0[0]}'.format({'0': 'z'})", "'{0[00]}'.format(l)", "'{0[ 0]}'.format(l)", "'{:d}'.format('a')", "'{:s}'.format(1)",
          "'{:,}'.format(1234567)", "'{:_}'.format(1234567)", "'{:>10,.2f}'.format(1234567.891)", "'{:08.3f}'.format(-3.14159)", "'{:+}'.format(5)", "'{:e}'.format(1234.5)", "'{:%}'.format(0.256)",
          "'{:x}'.format(255)", "'{:#b}'.format(5)", "'{:c}'.format(65)", "'{:^7}'.format('ab')", "'{:*^7}'.format('ab')", "'{:é^7}'.format('ab')", "'{:10}'.format('ñ')", "'{:10}'.format(5)", "'{:<10}'.format(5)",
          "'{}'.format(None)", "'{}'.format([1, 'a'])", "'{}'.format((1,))", "'{}'.format({1: 'a'})", "'{}'.format(1.0)", "'{}'.format(1e22)", "'{}'.format(True)", "'{!r}'.format(None)", "'{:>5}'.format(True)",
          "str.format('{}', 1)", "'{} {}'.format(*t)", "'{a}{b}'.format(**{'a': 1, 'b': 2})", "'{a}'.format(**{'a': 1}, a=2)", "'{0}'.format(*[], **{})", "'{}'.format(*[1, 2])", "'x'.format(1, 2, a=3)",
          "'{:{}}'.format(5, '')", "'{:{}}'.format(5, 'x')", "'{:{:{}}}'.format(5, 'x', 1)", "'{a}'.format_map({'a': 1})", "'{a}'.format_map({})",
          "'{a[0]}'.format_map({'a': l})", "'{}'.format_map({})", "'{a}'.format_map(1)", "'%s' % p", "'%r' % p", "'{}'.format(p)", "str(p)", "repr(p)", "f'{p}'", "f'{p!s}'", "f'{p!r}'", "f'{p:q}'"]
    out += table("strformat", ex, pre)
    return out


def reprs():
    out = []
    ex = ["repr('a')", "repr('a\\'b')", "repr('a\"b')", "repr('a\\'b\"c')", "repr('\\'')", "repr('\"')", "repr('\\\\')", "repr('\\n\\r\\t')", "repr('\\x00\\x01\\x1f\\x7f')", "repr('\\x80\\x9f\\xa0\\xad')",
          "repr('\\xe9')", "repr('\\u00e9')", "repr('\\u200b\\u2028\\u2029')", "repr('\\ufeff\\ufffe\\uffff')", "repr('\\ud800')", "repr('\\udfff')", "repr('\\U0001f600')", "repr('\\U00010000')", "repr('\\U0010ffff')",
          "repr('\\U000e0001')", "repr('日本語')", "repr('ñandú')", "repr('\\u0301')", "repr('e\\u0301')", "repr('\\u05d0\\u200f')", "repr('\\u2160')", "repr('\\u3000')", "repr('\\u00a0')", "repr('\\U0001d7ce')",
          "repr('\\u0378')", "repr('\\ue000')", "repr('\\U000f0000')", "ascii('é')", "ascii('日\\n')", "ascii('\\U0001f600')", "ascii('a\\'b')", "ascii('\\x7f\\x80')", "ascii('\\ud800')", "ascii(['é', 'a'])",
          "repr('')", "repr('a' * 3)", "repr(['a\\'', 'b\"'])", "repr(('é',))", "repr({'a': 'é'})", "str('é')", "str(['é'])", "'a\\'b'.__repr__()", "repr('%s')", "repr('\\N{BULLET}')", "'\\N{LATIN SMALL LETTER E WITH ACUTE}'",
          "'\\x41\\101\\u0041\\U00000041'", "'\\8'", "'\\z'", "len('\\U0001f600')", "len('\\ud83d\\ude00')", "'\\ud83d\\ude00' == '\\U0001f600'", "'a\\\nb'", "r'\\n'", "r'\\''", "'\\'' '\"'", "'\\0'", "'\\00'", "'\\400'",
          "repr(chr(127))", "repr(chr(160))", "repr(chr(173))", "repr(chr(0x1ffff))", "repr(chr(0x2ffff))", "repr(chr(0x3134a))", "repr(chr(0xe0100))", "repr(chr(0x10fffd))"]
    out += table("repr", ex)
    return out


def ordchr():
    out = []
    ex = ["ord('a')", "ord('')", "ord('ab')", "ord(b'a')", "ord(b'ab')", "ord(bytearray(b'a'))", "ord(1)", "ord('\\U0010ffff')", "ord('\\ud800')", "ord('\\x00')", "ord('\\U0001f600')",
          "chr(0)", "chr(97)", "chr(255)", "chr(256)", "chr(0xd800)", "chr(0xdfff)", "chr(0xffff)", "chr(0x10000)", "chr(0x10ffff)", "chr(0x110000)", "chr(-1)", "chr(2**32)", "chr(2**64)", "chr(1.5)", "chr('a')",
          "chr(True)", "chr(None)", "len(chr(0x10ffff))", "ord(chr(0x10ffff))", "[ord(c) for c in 'aé日\\U0001f600']", "''.join(chr(c) for c in (72, 105))", "chr(0x41) + chr(0x42)", "ord('€')", "hex(ord('€'))"]
    out += table("ordchr", ex)
    return out


def slicing():
    out = []
    ex = []
    for s in ("'abcdef'", "b'abcdef'", "'ñandú日'", "''", "bytearray(b'abcdef')"):
        ex += [f"{s}[::-1]", f"{s}[::-2]", f"{s}[1::-1]", f"{s}[:1:-1]", f"{s}[-1:-4:-1]", f"{s}[4:1:-1]", f"{s}[1:4:-1]", f"{s}[::2]", f"{s}[1::3]", f"{s}[10:-10:-1]",
               f"{s}[-10:10:2]", f"{s}[100:]", f"{s}[:100]", f"{s}[-100:]", f"{s}[:-100]", f"{s}[2:-2]", f"{s}[::0]", f"{s}[::-100]", f"{s}[None:None:-1]", f"{s}[5:0:-2]", f"{s}[-1:-100:-1]",
               f"{s}[2**70:]", f"{s}[:2**70]", f"{s}[::2**70]", f"{s}[::-2**70]", f"{s}[-2**70::-1]", f"{s}['a':]", f"{s}[1.5:]", f"{s}[True:]", f"{s}[0]", f"{s}[-1]", f"{s}[6]", f"{s}[-7]", f"{s}['a']", f"{s}[1.0]",
               f"{s}[slice(None, None, -1)]", f"{s}[slice(2)]", f"{s}[slice(1, None)]"]
    out += table("slice", ex)
    ex = ["'ab' * 3", "'ab' * 0", "'ab' * -1", "'ab' * -100", "3 * 'ab'", "-1 * 'ab'", "'' * 5", "'ab' * True", "'ab' * 1.5", "'ab' * '2'", "'ab' * 2**70", "'ab' * 10**18", "'' * 2**70", "'ab' * None",
          "'a' + 'b'", "'a' + 1", "1 + 'a'", "'a' + b'b'", "'é' * 2", "[0] * -1", "'abc' < 'abd'", "'abc' < 'ab'", "'' < 'a'", "'a' < 'B'", "'é' < 'z'", "'é' > 'z'", "'日' > '\\U0001f600'", "'\\U0001f600' > '\\uffff'",
          "'\\ud800' < '\\U00010000'", "'\\uffff' < '\\U00010000'", "'a' < 1", "'a' == 1", "'a' != 'a'", "'é' == 'e\\u0301'", "'ß'.upper() == 'SS'", "'ß'.casefold() == 'ss'", "'ǆ' < 'ǅ'", "sorted(['é', 'z', 'a', 'Z', 'ñ', '日', 'A', '\\U0001f600', '\\uffff', ''])",
          "sorted(['b', 'B', 'a', 'A'], key=str.lower)", "sorted(['ñ', 'n', 'o'])", "max('abc', 'abd')", "min('é', 'e', 'z')", "max(['é', '日', 'z'])", "'a' <= 'a'", "'a' >= 'b'", "'abc'.__lt__('abd')", "'abc'.__lt__(1)",
          "'abc'.__eq__('abc')", "'abc'.__eq__(1)", "'abc' is 'abc'", "hash('a') == hash('a')", "'a' in 'abc'", "'' in 'a'", "'abc' in ''", "'a' not in 'abc'", "'ab' in ('ab', 'c')", "'a' in ('ab', 'c')", "'é'.__len__()", "len('日本')",
          "len('e\\u0301')", "'e\\u0301'.__len__()", "list('aé日')", "tuple('ab')", "set('aab') == {'a', 'b'}", "'-'.join('abc')", "'-'.join(['a', 1])", "'-'.join([])", "'-'.join(['a'])", "''.join(['é', '日'])", "'-'.join(('a', 'b'))",
          "'-'.join({'a': 1, 'b': 2})", "'-'.join(iter('ab'))", "'-'.join(1)", "'a b'.split() == ['a', 'b']", "'abc'.index('d')", "'abc'.rindex('d')", "'abc'.find(1)", "'abc'.count('')", "''.count('')", "'abc'.count('', 1)", "'abc'.count('', 4)",
          "'abc'.count('', -1)", "'abc'.count('', 0, -5)", "'a'.encode().decode()", "str(1)", "str(1.5)", "str(None)", "str(b'a')", "str(b'a', 'ascii')", "str(bytearray(b'a'), 'ascii')", "str('a', 'ascii')", "str(1, 'ascii')", "str(object=1)", "str(b'a', errors='strict')",
          "'abc'[1:2][0]", "'abc'.__getitem__(1)", "'abc'.__getitem__(slice(1))", "'abc'.__contains__('a')", "'abc'.__mod__(())", "'%s'.__mod__(1)", "'abc'.__add__('d')", "'abc'.__mul__(2)", "'abc'.__rmul__(2)", "'abc'.__hash__() == hash('abc')"]
    out += table("strops", ex)
    return out


def programs():
    return [(name, fn()) for name, fn in (("split", split_family), ("strip", strip_family), ("search", search_family), ("edit", edit_family),
                                          ("predicates", predicates), ("translate", translate_family), ("encode", encode_family),
                                          ("bytes", byteslike), ("formatspec", format_spec), ("fstrings", fstrings), ("percent", percent_format),
                                          ("strformat", str_format), ("reprs", reprs), ("ordchr", ordchr), ("slicing", slicing))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ac.ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--each", action="store_true", help="every scenario as a program of its own (slow; names the scenario that differs)")
    ap.add_argument("--rows", type=int, default=4, help="rows per scenario (1 names the exact row)")
    a = ap.parse_args()
    ROW_SIZE[0] = a.rows
    progs = [p for p in programs() if a.only in p[0]]
    if a.each:
        progs = [(re.sub(r"\W", "_", label), [(label, code)]) for _, blocks in progs for label, code in blocks]
    if a.list:
        for n, b in progs:
            print(n, len(b))
        return
    out = a.out or tempfile.mkdtemp(prefix="text_")
    bad = ac.check_programs(progs, a.zy, out)
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
