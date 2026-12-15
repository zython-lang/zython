# positional-only and keyword-only parameters
def f(a, b, /, c, *, d, e=5):
    return (a, b, c, d, e)
print(f(1, 2, 3, d=4))
print(f(1, 2, c=3, d=4, e=6))
for call in (lambda: f(a=1, b=2, c=3, d=4),
             lambda: f(1, 2, 3, 4),
             lambda: f(1, 2, 3)):
    try:
        call()
    except TypeError:
        print("TypeError")
def g(a, /, **kw):
    return a, kw
print(g(1, a=2))
def h(*, k):
    return k
print(h(k=7))
print((lambda x, /, y: x + y)(1, y=2))
