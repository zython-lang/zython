# getattr(self, n) with n one of the texts the program fixes (a loop over
# literals): it reaches those fields only, and the others keep their types.
import math


class S:
    def __init__(self):
        self.hc = math.zeros((3, 2), math.uint8)
        self._a = math.ones(4, dtype=math.float32)
        self._b = math.zeros(4, dtype=math.float32)

    def bufs(self):
        return [getattr(self, n) for n in ("_a", "_b")]

    def grow(self):
        return math.concatenate((self.hc, math.array([[1, 2]], dtype=math.uint8)), axis=0)


s = S()
print([b.tolist() for b in s.bufs()])
print(s.grow().tolist())
