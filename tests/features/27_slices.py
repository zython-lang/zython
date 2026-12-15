# slice objects, slice.indices
s = slice(1, 8, 2)
print(s, s.start, s.stop, s.step)
print(s.indices(5), s.indices(100), slice(None, None, -1).indices(4), slice(-3, None).indices(10))
l = list(range(10))
print(l[s], l[slice(None, 3)], l[slice(None, None, -2)], "abcdef"[slice(1, -1)])
print(slice(1, 2) == slice(1, 2), slice(None), repr(slice(1, 2, 3)))
l[slice(0, 2)] = ["a"]
print(l)
del l[slice(None, None, 2)]
print(l)
print((1, 2, 3, 4)[slice(1, 3)], b"abcd"[slice(2)], range(10)[slice(2, 8, 3)])
class G:
    def __getitem__(self, k):
        return k
g = G()
print(g[1:2], g[::3], g[1:2, 3], g[...])
try:
    slice(1, 2, 0).indices(5)
except ValueError as e:
    print("ValueError", e)
print(list(range(10)[::-3]), l[-100:100])
