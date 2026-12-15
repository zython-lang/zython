# isinstance, issubclass, type(), callable, hasattr
class A: pass
class B(A):
    v = 1
    def m(self): pass
b = B()
print(isinstance(b, A), isinstance(b, (int, B)), isinstance(3, int), isinstance(True, int), isinstance("s", object))
print(issubclass(B, A), issubclass(bool, int), issubclass(B, (int, A)), issubclass(int, A))
print(type(b), type(3), type("a"), type(None), type([]), type(len), type(B), type(type))
print(type(b) is B, type(3) == int, type(1.5).__name__, type(b).__mro__)
print(callable(len), callable(B), callable(b), callable(b.m), callable(3), callable(lambda: 0))
print(hasattr(b, "v"), hasattr(b, "m"), hasattr(b, "zz"), hasattr(3, "real"), hasattr("", "upper"))
T = type("T", (A,), {"k": 5, "hi": lambda self: "hi"})
print(T.k, T().hi(), isinstance(T(), A), T.__name__)
try:
    isinstance(3, 4)
except TypeError:
    print("TypeError")
print(type(1) is type(2), type(True).__name__, type((1,)), type({1}), type({}))
