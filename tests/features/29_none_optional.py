# None and Optional values
from typing import Optional
def find(xs, v) -> Optional[int]:
    for i, x in enumerate(xs):
        if x == v:
            return i
    return None
print(find([1, 2, 3], 2), find([1], 9))
r = find([1], 9)
print(r is None, r is not None, r == None, bool(None), str(None), repr(None))
x: int | None = None
print(x or "default", (x if x is not None else -1))
def f(a=None):
    if a is None:
        a = []
    a.append(1)
    return a
print(f(), f([5]))
print(type(None).__name__, None == 0, None is False, [None] * 2, {None: 1})
def noret():
    pass
print(noret(), isinstance(None, type(None)), print() is None)
d = {"a": None}
print(d.get("a"), d.get("b"), d.get("a", 5))
try:
    None + 1
except TypeError:
    print("TypeError")
try:
    None.x
except AttributeError:
    print("AttributeError")

# A number or None against another kind of number (`gettimeout() == 0`).
def timeout_kind(t):
    if t == 0:
        return "zero"
    if t != 0 and t:
        return "pos"
    return "none"
print(timeout_kind(None), timeout_kind(0.0), timeout_kind(2.5), timeout_kind(0.5) == "pos")
