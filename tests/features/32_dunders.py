# operator overloading and container/numeric dunders
class V:
    def __init__(self, *c): self.c = list(c)
    def __repr__(self): return f"V{tuple(self.c)}"
    def __add__(self, o): return V(*[a + b for a, b in zip(self.c, o.c)])
    def __radd__(self, o): return self if o == 0 else NotImplemented
    def __iadd__(self, o):
        self.c = [a + b for a, b in zip(self.c, o.c)]
        return self
    def __mul__(self, k): return V(*[a * k for a in self.c])
    def __rmul__(self, k): return self * k
    def __matmul__(self, o): return sum(a * b for a, b in zip(self.c, o.c))
    def __neg__(self): return V(*[-a for a in self.c])
    def __eq__(self, o): return self.c == o.c
    def __lt__(self, o): return self.c < o.c
    def __hash__(self): return hash(tuple(self.c))
    def __len__(self): return len(self.c)
    def __getitem__(self, i):
        return V(*self.c[i]) if isinstance(i, slice) else self.c[i]
    def __setitem__(self, i, v): self.c[i] = v
    def __delitem__(self, i): del self.c[i]
    def __iter__(self): return iter(self.c)
    def __reversed__(self): return iter(self.c[::-1])
    def __contains__(self, x): return x in self.c
    def __bool__(self): return any(self.c)
    def __format__(self, spec): return "<" + ",".join(format(a, spec) for a in self.c) + ">"
    def __bytes__(self): return bytes(self.c)
    def __abs__(self): return sum(a * a for a in self.c) ** 0.5
    def __call__(self, k): return self.c[k]
a, b = V(1, 2, 3), V(4, 5, 6)
print(a + b, sum([a, b]), a * 2, 3 * a, a @ b, -a, a == V(1, 2, 3), a < b, len(a))
a += b
print(a, a[1], a[1:], list(reversed(a)), 5 in a, bool(V(0)), f"{a:.1f}", bytes(V(65, 66)))
a[0] = 9; del a[1]
print(a, {V(1): 1}[V(1)], sorted([b, a])[0], abs(V(3, 4)), a(0), max(V(1, 5)))
# comparison and numeric dunders not used above
class N:
    def __init__(self, v): self.v = v
    def __repr__(self): return f"N({self.v})"
    def __eq__(self, o): return self.v == o.v
    def __ne__(self, o): return self.v != o.v
    def __le__(self, o): return self.v <= o.v
    def __gt__(self, o): return self.v > o.v
    def __ge__(self, o): return self.v >= o.v
    def __sub__(self, o): return N(self.v - o.v)
    def __truediv__(self, o): return N(self.v / o.v)
    def __floordiv__(self, o): return N(self.v // o.v)
    def __mod__(self, o): return N(self.v % o.v)
    def __pow__(self, o): return N(self.v ** o.v)
    def __divmod__(self, o): return divmod(self.v, o.v)
    def __and__(self, o): return N(self.v & o.v)
    def __or__(self, o): return N(self.v | o.v)
    def __xor__(self, o): return N(self.v ^ o.v)
    def __lshift__(self, o): return N(self.v << o.v)
    def __rshift__(self, o): return N(self.v >> o.v)
    def __invert__(self): return N(~self.v)
    def __pos__(self): return N(+self.v)
    def __int__(self): return int(self.v)
    def __float__(self): return float(self.v)
    def __index__(self): return int(self.v)
    def __round__(self, n=0): return N(round(self.v, n))
    def __rsub__(self, o): return N(o - self.v)
x, y = N(7), N(2)
print(x - y, x / y, x // y, x % y, x ** y, divmod(x, y), x & y, x | y, x ^ y)
print(x << y, x >> y, ~x, +x, int(N(3.9)), float(x), [10, 20, 30, 40, 50, 60, 70, 80][x], round(N(2.567), 1))
print(x != y, x <= y, x > y, x >= y, 10 - x)
