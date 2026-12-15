# Dynamic class/method mutation, MRO propagation, descriptors, closures,
# instance shadowing, introspection consistency, and dynamic dunders.

# 1. Temporal ordering & conditional patching
class A1:
    def f(self):
        return "original"

a1 = A1()
assert a1.f() == "original"
A1.f = lambda self: "patched"
assert a1.f() == "patched"
assert A1().f() == "patched"

flag = 1
if flag == 1:
    A1.f = lambda self: "branch_yes"
else:
    A1.f = lambda self: "branch_no"
assert a1.f() == "branch_yes"
assert A1().f() == "branch_yes"

# 2. Closure-capturing patching & nonlocal state
class A2:
    def f(self):
        return 0

def install_const(value):
    A2.f = lambda self: value

def install_counter(start):
    n = start
    def inc(self):
        nonlocal n
        n += 1
        return n
    A2.f = inc

a2 = A2()
assert a2.f() == 0
install_const(7)
assert a2.f() == 7
install_const(11)
assert a2.f() == 11
install_counter(10)
assert a2.f() == 11
assert a2.f() == 12
assert A2().f() == 13

# 3. Dynamic setattr / delattr / hasattr / getattr / __dict__ consistency
class A3:
    def f(self):
        return "F"
    def g(self):
        return "G"

a3 = A3()
for nm in ("f",):
    setattr(A3, nm, lambda self: "patched")
assert a3.f() == "patched"
assert a3.g() == "G"
assert getattr(a3, "f")() == "patched"
assert getattr(A3, "f")(a3) == "patched"
assert A3.f(a3) == "patched"
assert "f" in A3.__dict__ and "f" in vars(A3)

del A3.f
assert not hasattr(A3, "f")
assert not hasattr(a3, "f")
assert "f" not in A3.__dict__ and "f" not in vars(A3)
err_caught = False
try:
    a3.f()
except AttributeError:
    err_caught = True
assert err_caught

A3.f = lambda self: "reborn"
assert a3.f() == "reborn"
assert hasattr(A3, "f")

# 4. Adding a brand-new method at runtime & mutating self identity
class A4:
    def __init__(self, x):
        self.x = x

a4 = A4(5)
assert not hasattr(A4, "bump")
def bump_impl(self, d):
    self.x += d
    return (self is a4, self.x)
A4.bump = bump_impl
assert a4.bump(3) == (True, 8)
assert a4.x == 8

# 5. MRO propagation, subclass shielding, del Sub.f unmasking Base.f, super()
class Base:
    def f(self):
        return "base"
    def only_base(self):
        return "ob"

class Sub(Base):
    def f(self):
        return "sub"
    def via_super(self):
        return "S:" + super().f()

class Grand(Sub):
    pass

b, s, g = Base(), Sub(), Grand()
assert s.via_super() == "S:base"
Base.f = lambda self: "base2"
assert b.f() == "base2"
assert s.f() == "sub"
assert g.f() == "sub"
assert s.via_super() == "S:base2"
assert Base.f(s) == "base2"
del Sub.f
assert s.f() == "base2"
assert g.f() == "base2"
cannot_del = False
try:
    del Sub.only_base
except AttributeError:
    cannot_del = True
assert cannot_del

# 6. Instance-level shadowing (no self auto-binding) vs class patching
class A6:
    def f(self):
        return "cls"

x6, y6 = A6(), A6()
x6.f = lambda: "inst_only"
assert x6.f() == "inst_only"
assert y6.f() == "cls"
A6.f = lambda self: "cls2"
assert x6.f() == "inst_only"
assert y6.f() == "cls2"
del x6.f
assert x6.f() == "cls2"

# 7. Dynamic staticmethod, classmethod, property, and custom descriptors
class A7:
    def __init__(self, v):
        self._v = v
        self.val = 999
    def f(self, x):
        return x + 1

a7 = A7(5)
A7.f = staticmethod(lambda x: x * 10)
assert a7.f(4) == 40 and A7.f(4) == 40
A7.f = classmethod(lambda cls, x: cls.__name__ + ":" + str(x))
assert a7.f(4) == "A7:4" and A7.f(4) == "A7:4"

assert a7.val == 999
A7.val = property(
    lambda self: self._v * 2,
    lambda self, v: setattr(self, "_v", v),
    lambda self: setattr(self, "_v", -1),
)
assert a7.val == 10
a7.val = 25
assert a7.val == 50 and a7._v == 25
a7.val += 5
assert a7.val == 110 and a7._v == 55
del a7.val
assert a7.val == -2 and a7._v == -1
A7.mask = 1
A7.mask |= 4
assert A7.mask == 5

class DataDescr:
    def __get__(self, obj, cls=None):
        if obj is None:
            return "CLS"
        return "D:" + str(obj._v)
    def __set__(self, obj, v):
        obj._v = v * 3

A7.d = DataDescr()
a7.__dict__["d"] = "shadowed_by_data_descr"
assert a7.d == "D:-1" and A7.d == "CLS"
a7.d = 7
assert a7.d == "D:21" and a7._v == 21

# 8. Callable object (no __get__, must not bind self) & dynamic dunders
class Adder:
    def __init__(self, k):
        self.k = k
    def __call__(self, x):
        return self.k + x

class A8:
    def __init__(self, v):
        self.v = v
    def f(self, x):
        return x

a8 = A8(10)
assert not callable(a8)
A8.f = Adder(100)
assert a8.f(5) == 105 and A8.f(7) == 107

A8.__str__ = lambda self: "s:" + str(self.v)
A8.__repr__ = lambda self: "r:" + str(self.v)
A8.__len__ = lambda self: self.v
A8.__add__ = lambda self, o: self.v + o
A8.__call__ = lambda self, x: self.v * x
A8.__getitem__ = lambda self, k: self.v + k
A8.__getattr__ = lambda self, name: "miss:" + name

assert str(a8) == "s:10"
assert repr(a8) == "r:10"
assert len(a8) == 10
assert bool(a8) is True
assert (a8 + 5) == 15
assert callable(a8) is True
assert a8(3) == 30
assert a8[7] == 17
assert a8.unknown_attr == "miss:unknown_attr"
assert getattr(a8, "other") == "miss:other"

del A8.__call__
assert callable(a8) is False
not_callable_err = False
try:
    a8(1)
except TypeError:
    not_callable_err = True
assert not_callable_err

# 9. Dynamic set / frozenset methods on ZyAny + dynamic type(obj) / __subclasses__
class Box9:
    hex_digits = frozenset("0123456789abcdef")
    nums = {1, 2, 3}
Box9.tag = "ok"
fs = getattr(Box9, "hex_digits")
ms = getattr(Box9, "nums")
assert fs.issuperset("a1f") and not fs.issuperset("xyz") and fs.isdisjoint("xyz") and fs.issubset(fs)
assert sorted(ms.union([3, 4])) == [1, 2, 3, 4]
assert sorted(ms.intersection([2, 3, 9])) == [2, 3]
assert sorted(ms.difference([1])) == [2, 3]
assert sorted(ms.symmetric_difference([2, 4])) == [1, 3, 4]
ms.update([4, 5])
ms.difference_update([1])
assert sorted(ms) == [2, 3, 4, 5]
frozen_err = False
try:
    fs.add("z")
except AttributeError:
    frozen_err = True
assert frozen_err

print("OK: dynamic class mutation 8 families")
