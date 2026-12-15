# closures and lambda, late binding
fs = [lambda: i for i in range(3)]
print([f() for f in fs])
gs = [lambda i=i: i for i in range(3)]
print([g() for g in gs])
def adder(n):
    return lambda x: x + n
add5 = adder(5)
print(add5(1), adder(10)(1))
def make():
    fns = []
    for k in range(3):
        def f():
            return k
        fns.append(f)
    return fns
print([f() for f in make()])
x = 1
def late():
    return x
x = 2
print(late())
print((lambda a, b=2, *c, **d: (a, b, c, d))(1, 3, 4, z=5))
print(sorted(["bb", "a", "ccc"], key=lambda s: -len(s)))
