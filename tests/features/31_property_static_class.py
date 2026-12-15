# property, staticmethod, classmethod
class T:
    scale = 2
    def __init__(self, c):
        self._c = c
    @property
    def c(self):
        return self._c
    @c.setter
    def c(self, v):
        if v < -273:
            raise ValueError("too cold")
        self._c = v
    @c.deleter
    def c(self):
        print("deleted")
        del self._c
    @property
    def f(self):
        return self._c * 9 / 5 + 32
    @staticmethod
    def conv(x):
        return x * T.scale
    @classmethod
    def make(cls, f):
        return cls((f - 32) * 5 / 9)
t = T(100)
print(t.c, t.f)
t.c = 0
print(t.f)
try:
    t.c = -300
except ValueError as e:
    print(e)
del t.c
print(T.conv(4), t.conv(5), T.make(212).c)
class U(T):
    scale = 10
print(U.make(32).c, U.conv(1), type(U.make(32)).__name__)
try:
    t.f = 3
except AttributeError:
    print("read-only")
