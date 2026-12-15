import gpu
import math

def sq(v):
    w = v * v
    return w

@gpu.kernel
def block_sums(x, partial, total):
    tile = gpu.shared(math.float32, 128)
    t = gpu.thread.x
    i = gpu.block.x * gpu.block.dim.x + t
    tile[t] = sq(x[i]) if i < len(x) else 0.0
    gpu.syncthreads()
    s = gpu.block.dim.x // 2
    while s > 0:
        if t < s:
            tile[t] += tile[t + s]
        gpu.syncthreads()
        s //= 2
    if t == 0:
        partial[gpu.block.x] = tile[0]
        gpu.atomic_add(total, 0, tile[0])

@gpu.kernel
def matmul(a, b, c):
    row = gpu.block.y * gpu.block.dim.y + gpu.thread.y
    col = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if row < c.shape[0] and col < c.shape[1]:
        acc = 0.0
        for k in range(a.shape[1]):
            acc += a[row, k] * b[k, col]
        c[row, col] = acc

@gpu.kernel
def histogram(v, bins, nb):
    i = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if i >= len(v):
        return
    k = v[i] % nb
    gpu.atomic_add(bins, k, 1)

n = 1000
x = math.arange(n).astype(math.float32) / 100
partial = math.zeros(8, dtype=math.float32)
total = math.zeros(1, dtype=math.float32)
block_sums(x, partial, total, grid=8, block=128)
want = 0.0
for i in range(n):
    want += float(x[i]) * float(x[i])
print(round(float(partial.sum()), 1), round(want, 1), abs(float(total[0]) - want) < 1.0)

a = math.arange(12.0).reshape((3, 4))
b = math.arange(20.0).reshape((4, 5))
c = math.zeros((3, 5))
matmul(a, b, c, grid=(2, 1), block=(4, 4))
print(c)
print(bool((c == a @ b).all()))

v = math.arange(100) * 7
bins = math.zeros(5, dtype=math.int64)
histogram(v, bins, 5, grid=4, block=32)
print(bins, int(bins.sum()))

# Every coordinate, 3-D grids and blocks.
@gpu.kernel
def coords(out):
    t = (gpu.thread.z * gpu.block.dim.y + gpu.thread.y) * gpu.block.dim.x + gpu.thread.x
    b = (gpu.block.z * gpu.grid.dim.y + gpu.block.y) * gpu.grid.dim.x + gpu.block.x
    g = b * gpu.block.dim.x * gpu.block.dim.y * gpu.block.dim.z + t
    out[g] = g * 10 + gpu.thread.z

o = math.zeros(2 * 3 * 2 * 2 * 2 * 1, dtype=math.int64)
coords(o, grid=(2, 3, 2), block=(2, 2, 1))
print(bool((o // 10 == math.arange(len(o))).all()))

# Loops, break/continue, negative indices, int32 arrays, the same kernel
# with other argument types.
@gpu.kernel
def collatz(n0, steps):
    i = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if i >= len(n0):
        return
    v = n0[i]
    c = 0
    while True:
        if v == 1:
            break
        if v % 2 == 0:
            v //= 2
            c += 1
            continue
        v = 3 * v + 1
        c += 1
    steps[i] = c
    if i == len(n0) - 1:
        steps[-1] = c * 100

starts = math.arange(1, 17).astype(math.int32)
st = math.zeros(16, dtype=math.int32)
collatz(starts, st, grid=1, block=16)
print(st)
st64 = math.zeros(16, dtype=math.int64)
collatz(math.arange(1, 17), st64, grid=1, block=16)
print(st64)

@gpu.kernel
def series(out, terms, scale):
    i = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if i < len(out):
        x = i / len(out)
        s = 0.0
        for k in range(terms - 1, -1, -1):
            s = s * x + 1.0 / (k + 1)
        out[i] = scale * math.exp(-x) * s + math.floor(x * 3) + abs(-i) % 3 + max(i, 2) - min(i, 2)

ser = math.zeros(5)
series(ser, 6, 2.5, grid=1, block=8)
print(ser)
ser32 = math.zeros(5, dtype=math.float32)
series(ser32, 6, 2.5, grid=1, block=8)
print(ser32)

@gpu.kernel
def extremes(v, mm, swapped):
    i = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if i < len(v):
        gpu.atomic_min(mm, 0, v[i])
        gpu.atomic_max(mm, 1, v[i])
        old = gpu.atomic_exchange(swapped, i, -v[i])
        if old != 0:
            gpu.atomic_add(mm, 2, 1)

vals = (math.arange(50) * 37) % 101 - 50
mm = math.array([1000, -1000, 0])
sw = math.ones(50, dtype=math.int64)
extremes(vals, mm, sw, grid=2, block=32)
print(mm, int(vals.min()), int(vals.max()), bool((sw == -vals).all()))
