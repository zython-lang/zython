# del of names, items, slices and attributes
x = 1
del x
try:
    print(x)
except NameError:
    print("x gone")
l = list(range(10))
del l[0]
del l[2:4]
del l[::3]
print(l)
d = {"a": 1, "b": 2, "c": 3}
del d["b"]
print(d)
class C:
    pass
c = C()
c.v = 5
c.w = 6
del c.v
print(hasattr(c, "v"), c.w)
try:
    del c.v
except AttributeError:
    print("no attr")
a, b = 1, 2
del a, b
try:
    del d["zz"]
except KeyError as e:
    print("KeyError", e)
