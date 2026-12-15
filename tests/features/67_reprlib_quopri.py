# reprlib limits, quopri round trips, filecmp, bytes from tuples.
import filecmp
import os
import quopri
import reprlib
import tempfile

print(reprlib.repr(list(range(100))))
print(reprlib.repr("x" * 100))
print(reprlib.repr((1,)), reprlib.repr(()), reprlib.repr(tuple(range(10))))
print(reprlib.repr({i: str(i) for i in range(10)}))
print(reprlib.repr(set(range(20))), reprlib.repr(set()), reprlib.repr(frozenset([3, 1, 2])))
print(reprlib.repr(10 ** 60))
print(reprlib.repr([[1, [2, [3, [4, [5, [6, [7]]]]]]]]))
r = reprlib.Repr(maxlist=2, maxstring=10, fillvalue="~")
print(r.repr([1, 2, 3, 4]), r.repr("abcdefghijklmnop"))
r2 = reprlib.Repr(indent=2)
print(r2.repr([1, 2, [3, 4]]))
r3 = reprlib.Repr(indent="--", maxlevel=2)
print(r3.repr({"a": [1, 2], "b": 3}))


class Node:
    def __init__(self, v):
        self.v = v
        self.kids = []

    @reprlib.recursive_repr()
    def __repr__(self):
        return "Node(%r, %r)" % (self.v, self.kids)


n = Node(1)
n.kids.append(n)
print(repr(n))

for raw in (b"caf\xe9 = x", b"hello\tworld \nline2\n", b"a" * 100, b"tab\t\n"):
    enc = quopri.encodestring(raw)
    print(enc, quopri.decodestring(enc) == raw)
print(quopri.encodestring(b"a b_c", quotetabs=True, header=True))
print(quopri.decodestring(b"a_b=3Dc", header=True), quopri.decodestring(b"soft=\nbreak"))

d = tempfile.mkdtemp()
a = os.path.join(d, "a")
b = os.path.join(d, "b")
c = os.path.join(d, "c")
open(a, "w").write("same")
open(b, "w").write("same")
open(c, "w").write("diff")
print(filecmp.cmp(a, b, shallow=False), filecmp.cmp(a, c, shallow=False), filecmp.cmp(a, b))
print(bytes((65, 66)), bytes((67,)), b"ab" < b"b", b"b" <= b"ab", ord(b"z"))
