# classes, single and multiple inheritance, super()
class A:
    def __init__(self):
        self.tags = ["A"]
    def who(self):
        return "A"
class B(A):
    def __init__(self):
        super().__init__()
        self.tags.append("B")
    def who(self):
        return "B>" + super().who()
class C(A):
    def __init__(self):
        super().__init__()
        self.tags.append("C")
    def who(self):
        return "C>" + super().who()
class D(B, C):
    def __init__(self):
        super().__init__()
        self.tags.append("D")
    def who(self):
        return "D>" + super().who()
d = D()
print(d.tags, d.who())
print([k.__name__ for k in D.__mro__])
print(isinstance(d, C), issubclass(D, A), D.__bases__[0].__name__)
class E(A):
    x = 1
class F(E):
    pass
F.x = 5
print(E.x, F.x, F().who())
print(super(B, d).who(), type(d).__name__, d.__class__ is D)

# A class held by a class (`wrapper = W` in its body): a class, read through
# the object or the class, called, and tested with isinstance.
class Wrapped:
    def __init__(self, x):
        self.x = x

class Holder:
    wrapper = Wrapped
    def is_wrapped(self, r):
        w = self.wrapper
        return w is not None and isinstance(r, w)
    def make(self, v):
        return self.wrapper(v)

class SubHolder(Holder):
    pass

sh = SubHolder()
print(sh.is_wrapped(Wrapped(1)), sh.is_wrapped(3), sh.make(5).x, Holder.wrapper is Wrapped, sh.wrapper.__name__)

# A copy of a dict of strings, kept where any value goes, takes items of any
# type (`environ = os_environ.copy(); environ.update(base)`).
class Env:
    base = {"A": "1"}
    def __init__(self, extra):
        self.env = self.base.copy()
        self.env.update(extra)
e = Env({"B": (1, 2)})
print(sorted(e.env.items()), Env.base)

# A class's function called through a name that holds the class
# (`def _real_close(self, _ss=Base): _ss.close(self)`), and two classes of
# one name: each object runs its own class's method by name.
class Closer:
    def close(self):
        print("Closer.close", type(self).__name__)
class Door(Closer):
    def close(self):
        print("Door.close")
        self._real()
    def _real(self, _base=Closer):
        _base.close(self)
Door().close()
def make_named():
    class Twin:
        def who(self):
            return "inner"
    return Twin
class Twin:
    def who(self):
        return "outer"
objs = [make_named()(), Twin(), 1]
print(getattr(objs[0], "who")(), getattr(objs[1], "who")())
