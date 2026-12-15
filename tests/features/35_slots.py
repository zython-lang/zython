# __slots__
class P:
    __slots__ = ("x", "y")
    def __init__(self, x, y):
        self.x, self.y = x, y
p = P(1, 2)
print(p.x, p.y, hasattr(p, "__dict__"))
try:
    p.z = 3
except AttributeError:
    print("AttributeError")
p.x = 10
print(p.x, P.__slots__)
class Q(P):
    __slots__ = ("z",)
q = Q(1, 2)
q.z = 3
print(q.x, q.y, q.z)
class R(P):
    pass
r = R(1, 2)
r.extra = "ok"
print(r.extra, r.__dict__)
del p.x
print(hasattr(p, "x"))
class S:
    __slots__ = ["a"]
s = S()
try:
    s.a
except AttributeError:
    print("unset slot")
