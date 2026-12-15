# tuples built from sequences of unknown length
def mk(n):
    return tuple(range(n))
for n in (0, 1, 5):
    t = mk(n)
    print(t, len(t))
print(tuple("abc"), tuple([1, 2]), tuple({1: "a", 2: "b"}), tuple(x * x for x in range(4)))
words = "a b c d".split()
t = tuple(words)
print(t, t[1:3], t + (1,), t * 2, t.index("c"), t.count("a"))
def varargs(*a):
    return a
print(varargs(*range(4)), varargs())
print(tuple(sorted([3, 1, 2])), tuple(reversed(t)), tuple(map(str, range(3))))
a, *b = tuple(range(5))
print(a, b)
print((1, 2) < (1, 3), (1,) == (1,), hash((1, 2)) == hash((1, 2)), (1, "a") in [(1, "a")])
print(tuple(len(w) for w in ["x", "yy"]), ((1, 2), (3,)), ())
