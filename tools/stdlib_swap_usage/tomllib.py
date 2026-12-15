import tomllib
from tomllib import loads, load, TOMLDecodeError
import io

doc = """
title = "zy"
n = 42
f = 1.5e2
b = true
d = 2024-01-02
arr = [1, 2, 3]
[tbl]
k = "v"
[[items]]
x = 1
[[items]]
x = 2
inline = { a = 1, b = "two" }
"""
r = loads(doc)
print(r["title"], r["n"], r["f"], r["b"], r["d"], r["arr"], r["tbl"], r["items"])
print(load(io.BytesIO(b"a = 'lit'\nb = '''multi\nline'''")))
try:
    loads("a = ")
except TOMLDecodeError as e:
    print("TOMLDecodeError", str(e)[:20])
print(loads("x = 0xFF\ny = 1_000\nz = inf")["x"], loads('"k.q" = 1\na.b = 2'))
