# globals() / locals() snapshots
g1 = 5
def f(a, b=2):
    c = a + b
    return sorted(locals().items())
print(f(1))
print(globals()["g1"], "f" in globals(), "g1" in globals(), "nope" in globals())
globals()["made"] = 7
print(made)
def h():
    x = 1
    snap = locals()
    x = 2
    return snap["x"], x
print(h())
def k():
    return sorted(k for k in locals())
print(k())
class C:
    a = 1
    b = locals()["a"] + 1
print(C.b)
name = "dyn"
globals()[name] = 3
print(dyn)
print(type(globals()).__name__, __name__)
