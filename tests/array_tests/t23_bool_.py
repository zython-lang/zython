# dtype=math.bool_ (numpy's name for bool) and the bitwise operators on bool
# arrays, in place too (`union |= reach > 0`), with an index of them.
import math

u = math.zeros(5, dtype=math.bool_)
w = math.array([True, False, True, False, False])
x = u | w
print(x.tolist())
u += w
print(u.tolist())
k = math.zeros(5, dtype=math.int64)
k |= math.array([1, 2, 3, 4, 5])
print(k.tolist())
u = math.zeros(5, dtype=math.bool_)
v = math.zeros(5, dtype=bool)
print(u.dtype, v.dtype)

class Layer:
    def __init__(self):
        self.H = 5
        self.hc = math.zeros((2, 5, 2), math.uint8)
        self.order = math.zeros((2, 5), math.int32)
        for i in range(5):
            self.hc[0, i, 0] = i
            self.hc[0, i, 1] = 10 + i
            self.order[0, i] = 4 - i


class S:
    def __init__(self, pre=None):
        self.layers = {0: pre} if pre is not None else {0: Layer()}
        self.init_reach = [math.ascontiguousarray(math.ones((1, 5)), dtype=math.float32) for _ in range(2)]
        self.init_reach[1][0, 1] = 0.0
        self.init_reach[0][0, 1] = 0.0

    def go(self, cfrd):
        L = self.layers[0]
        H_full = L.H
        support = math.ones(H_full, dtype=math.bool_)
        if cfrd:
            union = math.zeros(H_full, dtype=math.bool_)
            for p in range(2):
                union |= self.init_reach[p][0] > 0.0
            if 0 < int(union.sum()) < H_full:
                support = union
        H_real = int(support.sum())
        comp = H_real < H_full
        ord0 = L.order[0].astype(math.int64)
        if comp:
            ord0 = ord0[support[ord0]]
        hc_real = L.hc[0, ord0]
        if cfrd:
            hc_real = math.concatenate((hc_real, math.array([[0, 0]], dtype=math.uint8)), axis=0)
        return math.ascontiguousarray(hc_real, dtype=math.uint8)


s = S()
print(s.go(True).tolist(), s.go(False).shape)
