# star unpacking
a, *b = [1, 2, 3, 4]
print(a, b)
*c, d = "xyz"
print(c, d)
h, *m, t = range(6)
print(h, m, t)
xs, ys = [1, 2], (3, 4)
print([*xs, *ys, 5], (*xs, *ys), {*xs, *ys} == {1, 2, 3, 4})
print({**{"a": 1, "b": 2}, **{"b": 3, "c": 4}})
def f(*args, **kw):
    return args, kw
print(f(*xs, *ys, **{"k": 1}, z=2))
(p, q), *r = [(1, 2), (3, 4), (5, 6)]
print(p, q, r)
for i, *rest in [(1, 2, 3), (4, 5)]:
    print(i, rest)
print(print.__name__, *"ab", sep="-")
