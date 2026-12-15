# explicit parallel loops: par(...) with num_threads, schedule, chunk_size, reductions
def par(it, **kw):
    # Plain-Python stand-in so CPython runs the same program serially.
    return it
total = 0
for i in par(range(1000), num_threads=4):
    total += i
print(total)
count = 0
for i in par(range(100), num_threads=2, schedule="dynamic", chunk_size=7):
    if i % 3 == 0:
        count += 1
print(count)
out = [0] * 50
for i in par(range(50), schedule="static", chunk_size=5):
    out[i] = i * i
print(sum(out), out[7])
sq = 0
for i in par(range(1, 101), num_threads=3, schedule="guided"):
    sq += i * i
print(sq)
m = 0
for i in par(range(500)):
    m = max(m, (i * 37) % 101)
print(m)
