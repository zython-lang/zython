# PEP 695: type aliases and generics
type IntList = list[int]
type Pair[T] = tuple[T, T]

def first[T](xs: list[T]) -> T:
    return xs[0]

class Box[T]:
    def __init__(self, v: T):
        self.v = v
    def get(self) -> T:
        return self.v

def total[N: (int, float)](a: N, b: N) -> N:
    return a + b

v: IntList = [1, 2, 3]
print(first(v), first(["a", "b"]))
print(Box(5).get(), Box("s").get())
print(total(1, 2), total(1.5, 2.5))
print(IntList.__value__)
print(Pair.__name__)
# bounds, several parameters, aliases with parameters
def clamp[T: int](v: T, lo: T, hi: T) -> T:
    return max(lo, min(v, hi))
class Pairing[K, V]:
    def __init__(self, k: K, v: V):
        self.k, self.v = k, v
    def swap(self) -> "Pairing[V, K]":
        return Pairing(self.v, self.k)
type Table[K, V] = dict[K, list[V]]
t: Table[str, int] = {"a": [1, 2]}
print(clamp(15, 0, 10), clamp(-3, 0, 10))
p = Pairing("k", 3).swap()
print(p.k, p.v, t)
print(Table.__name__, [x.__name__ for x in Table.__type_params__])
