import array
import copy
import warnings

warnings.simplefilter("ignore")


def t(f):
    try:
        return f()
    except Exception as e:
        return (type(e).__name__, str(e))


print(array.typecodes, array.ArrayType is array.array, array.array.__name__, array.array.__module__)
LIMITS = {"b": (-129, 128), "B": (-1, 256), "h": (-32769, 32768), "H": (-1, 65536),
          "i": (-2 ** 31 - 1, 2 ** 31), "I": (-1, 2 ** 32), "l": (-2 ** 63 - 1, 2 ** 63), "L": (-1, 2 ** 64),
          "q": (-2 ** 63 - 1, 2 ** 63), "Q": (-1, 2 ** 64)}
for tc in "bBuwhHiIlLqQfd":
    print(tc, array.array(tc).itemsize)
    if tc in LIMITS:
        lo, hi = LIMITS[tc]
        print(" ", t(lambda: array.array(tc, [lo])), t(lambda: array.array(tc, [hi])))
    print(" ", t(lambda: array.array(tc, ["a"])), t(lambda: array.array(tc, [1.5])), t(lambda: array.array(tc, [None])))
for tc in "bBhHiIlLqQ":
    lo, hi = LIMITS[tc]
    print(tc, array.array(tc, [lo + 1, hi - 1, 0 if lo < 0 else 1, True]))
print(t(lambda: array.array("x")), t(lambda: array.array("ab")), t(lambda: array.array(1)),
      t(lambda: array.array("i", 1)), t(lambda: array.array("i", "abc")),
      t(lambda: array.array("u", [1])), t(lambda: array.array("i", b"abc")))
print(array.array("d", b"\x00" * 8), array.array("u", "hé"), array.array("w", "x\U0001F600"))
a = array.array("i", [1, 2, 3])
print(t(lambda: a.pop(5)), t(lambda: array.array("i").pop()), t(lambda: a.remove(9)), t(lambda: a.index(9)),
      t(lambda: a[5]), t(lambda: a.__setitem__(5, 1)), t(lambda: a.insert(1, "x")), t(lambda: a.frombytes(b"abc")),
      t(lambda: a.fromlist(1)), t(lambda: a.fromlist([1, "a"])), t(lambda: a.extend([1, "a"])))
print(a)
print(t(lambda: a.extend(array.array("d"))), t(lambda: a + array.array("d")), t(lambda: a + [1]),
      t(lambda: a * "a"), t(lambda: a[::0]), t(lambda: a.__setitem__(slice(0, 2), [1])),
      t(lambda: a.__setitem__(slice(0, 2), array.array("d"))), t(lambda: a.fromunicode("a")),
      t(lambda: a.tounicode()), t(lambda: a[1.5]), t(lambda: a["a"]))
print(repr(a), repr(array.array("i")), repr(array.array("u", "hé")), repr(array.array("d", [1.5])), str(a))
print(a.tobytes(), a.typecode, a.itemsize, a.buffer_info()[1], len(a))
b = array.array("i", [1, 2, 3, 4, 5, 6])
b[1:3] = array.array("i", [9])
print(b)
del b[::2]
print(b)
b[::-1] = array.array("i", [1, 2])
print(b)
print(t(lambda: b.__setitem__(slice(None, None, 2), array.array("i", [1]))))
b[0] = 7
b[-1] = 8
del b[0]
print(b, b[1:], b[::-1], b[-2:], len(b))
print(a == array.array("i", [1, 2, 3]), a == [1, 2, 3], a != 5, a < array.array("i", [1, 2, 4]),
      array.array("d", [1]) == array.array("i", [1]), a >= a, a <= array.array("i", [0]))
print(array.array("f", [0.1])[0], t(lambda: array.array("f", [1e40])), array.array("f", [1.5, -2.25]))
print(t(lambda: array.array("d", [1]) * -1), array.array("i", [1, 2]) * 2, 2 * array.array("i", [1]),
      t(lambda: array.array("i", [1]) * (2 ** 63)))
c = array.array("i", [3, 1, 2, 1])
print(c.count(1), c.index(1), c.index(1, 2), t(lambda: c.index(3, 1)), c.index(2, -2), c.index(1, -4, 2))
c.reverse()
c.append(5)
c.insert(0, 9)
c.insert(-1, 8)
c.insert(100, 7)
c.insert(-100, 6)
print(c, c.pop(), c.pop(0), c.pop(-2), c)
c.extend([1, 2])
c.extend(array.array("i", [4]))
c.extend(range(2))
c += array.array("i", [0])
c *= 2
print(c, c.tolist(), 2 in c, 99 in c, "a" in c, list(c)[:3], [x for x in c][-2:])
c.clear()
print(c, len(c))
print(array.array("b", [1, 2]).tobytes(), array.array("h", [1, -2]).tobytes(), array.array("d", [1.5]).tobytes())
d = array.array("h", [1, 2, 258])
d.byteswap()
print(d, d.tobytes())
d.byteswap()
print(d)
e = array.array("q")
e.frombytes(array.array("q", [2 ** 40, -5]).tobytes())
print(e, array.array("B", b"abc"), array.array("B", bytearray(b"xy")), array.array("b", memoryview(b"ab")))
u = array.array("w", "abc")
print(u.tounicode(), u.tolist(), u[1], u[::2], repr(u), t(lambda: u.append(1)))
u.fromunicode("de")
u.append("f")
u.extend("gh")
print(u, len(u))
print(copy.copy(a), copy.deepcopy(a), copy.copy(a) == a, copy.copy(a) is a)


def again(x, proto):
    r = x.__reduce_ex__(proto)
    return r[0](*r[1])


for proto in range(0, 6):
    print(proto, again(a, proto), again(array.array("d", [1.5]), proto), again(array.array("w", "xy"), proto))
print(a.__reduce_ex__(2), a.__reduce_ex__(3)[1][1:3], a.__reduce_ex__(3)[0] is array._array_reconstructor)
print(array._array_reconstructor(array.array, "h", 4, b"\x01\x00\xff\xff"), array._array_reconstructor(array.array, "i", 9, b"\x00\x00\x00\x07"))
print(array.array("i", iter([1, 2])), array.array("i", (i for i in range(3))), array.array("i", range(3)),
      array.array("i", array.array("i", [5])), array.array("i", [1, 2]) + array.array("i", [3]))
print(t(lambda: array.array("d", array.array("i", [5]))), t(lambda: array.array("i", array.array("d", [5.0]))),
      t(lambda: array.array("u", array.array("w", "a"))))
print(t(lambda: array.array("i", [1]).__sizeof__() > 0))


class Idx:
    def __index__(self):
        return 2


class Flt:
    def __float__(self):
        return 2.5


print(array.array("i", [Idx()]), array.array("d", [Flt(), Idx(), 3]), a[Idx()], t(lambda: array.array("i", [Flt()])))
import io
f = io.BytesIO()
array.array("i", [1, 2, 3]).tofile(f)
f.seek(0)
g = array.array("i")
g.fromfile(f, 2)
print(g, t(lambda: g.fromfile(f, 5)), g, t(lambda: g.fromfile(f, -1)))
