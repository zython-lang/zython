# __class_getitem__
class Box:
    def __class_getitem__(cls, item):
        return f"{cls.__name__}[{getattr(item, '__name__', item)}]"
print(Box[int], Box["x"], Box[1])
class Typed:
    cache = {}
    def __class_getitem__(cls, t):
        if t not in cls.cache:
            cls.cache[t] = type(f"Typed_{t.__name__}", (cls,), {"t": t})
        return cls.cache[t]
a = Typed[int]
print(a.__name__, a.t is int, Typed[int] is a, issubclass(a, Typed))
print(list[int], dict[str, int])
class Sub(Box): pass
print(Sub[float])
x: Box[int] = None
print(x)
