# functions and builtins as values
ops = {"len": len, "int": int, "abs": abs, "str": str}
print(ops["len"]([1, 2]), ops["int"]("7"), ops["abs"](-3), ops["str"](9))
print(list(map(int, ["1", "2"])), list(map(len, ["a", "bb"])))
def apply(f, *a):
    return f(*a)
print(apply(max, 3, 9, 2), apply(pow, 2, 10), apply(sorted, [3, 1, 2]))
def sq(x):
    return x * x
fl = [sq, abs, lambda v: v + 1]
print([f(-3) for f in fl])
print(sq.__name__, len.__name__, callable(sq))
compose = lambda f, g: lambda x: f(g(x))
print(compose(sq, abs)(-4))
print(list(filter(str.isdigit, ["1", "a", "22"])))
print(sorted([-3, 2, -1], key=abs), min([3, -4], key=abs))
