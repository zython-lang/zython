# default, keyword, *args, **kwargs
def f(a, b=2, *args, c=3, **kw):
    return (a, b, args, c, sorted(kw.items()))
print(f(1))
print(f(1, 5, 6, 7))
print(f(1, c=9, z=1, y=2))
print(f(b=1, a=0))
def g(x, acc=[]):
    acc.append(x)
    return acc
g(1); print(g(2))
def h(*a, **k):
    return len(a), len(k)
print(h(), h(1, 2), h(x=1))
try:
    f()
except TypeError as e:
    print("TypeError")
try:
    f(1, 2, a=3)
except TypeError as e:
    print("TypeError dup")
print(f(*[1, 2], **{"c": 4}))
