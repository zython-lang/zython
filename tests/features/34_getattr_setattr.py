# __getattr__, __setattr__, object.__setattr__, super().__setattr__
class Dyn:
    def __init__(self):
        object.__setattr__(self, "log", [])
        self.a = 1
    def __getattr__(self, n):
        if n.startswith("_"):
            raise AttributeError(n)
        return "dyn_" + n
    def __setattr__(self, n, v):
        self.log.append(n)
        object.__setattr__(self, n, v * 2)
d = Dyn()
print(d.a, d.zz, d.log)
d.b = 5
print(d.b, d.log, hasattr(d, "_p"))
class Base:
    def __setattr__(self, n, v):
        print("base set", n)
        super().__setattr__(n, v)
class Child(Base):
    def __setattr__(self, n, v):
        super().__setattr__(n, v + 1)
c = Child()
c.x = 1
print(c.x)
class Frozen:
    def __init__(self): object.__setattr__(self, "v", 1)
    def __setattr__(self, n, v): raise AttributeError("frozen")
f = Frozen()
try:
    f.v = 2
except AttributeError as e:
    print(e, f.v)
class G:
    def __getattribute__(self, n):
        return "ga_" + n
print(G().foo)
