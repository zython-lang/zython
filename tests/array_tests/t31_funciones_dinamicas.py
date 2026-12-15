# The library's functions of an array held as a dynamic value (a list that
# holds arrays of two dtypes, as a program's ranges): reductions that count
# or leave NaN out, tests of elements, `~`, `&` of booleans, `len`, the
# weighted average of an array of any rank.
import math
class H:
    pass
h = H()
h.r = [math.array([1.0, float('nan'), 2.0, 0.5], dtype=math.float32),
       math.array([0.0, 3.0, 0.0, 1.0], dtype=math.float64)]
CLS = math.array([0, 1, 1, 2])
mask = math.array([1.0, 0.0, 1.0, 1.0], dtype=math.float32)
for q in range(2):
    r = h.r[q]
    print(int(math.count_nonzero(r)), float(math.nanmax(r)), float(math.nanmin(r)),
          float(math.nansum(r)), float(math.nanmean(r)), len(r))
    ok = ~math.isnan(r)
    print(ok.tolist(), math.isfinite(r).tolist(), math.isinf(r).tolist(), math.logical_not(ok).tolist())
    cm = (CLS == 1) & ok
    print(cm.tolist(), (ok | (CLS == 0)).tolist(), r[cm].tolist(), float(math.mean(r[cm])))
    sums = math.bincount(CLS, weights=math.nan_to_num(r, nan=0.0), minlength=4)
    cnts = math.bincount(CLS, weights=ok.astype(math.float64), minlength=4)
    print((sums / math.maximum(cnts, 1.0)).astype(math.float32).tolist())
    print(round(float(math.std(r[ok])), 6), round(float(math.var(r[ok], ddof=1)), 6), float(math.median(r[ok])))
print(math.prod(int(math.count_nonzero(x)) for x in h.r))
strat = math.array([[0.2, 0.5, 0.3, 0.1], [0.8, 0.5, 0.7, 0.9]])
m = math.array([True, False, True, True])
w = math.array([1.0, 2.0, 3.0, 4.0])[m]
print(math.average(strat[:, m], axis=1, weights=w).tolist(), math.average(strat[:, m], axis=1).tolist())
# Stores of an array of any rank: by indices, by a mask, a slice, `copyto`.
ids = math.array([0, 2, 3]).astype(math.int64)
bf = math.array([0.5, 0.25, 2.0], dtype=math.float32)
for q in range(2):
    out = math.zeros(4, dtype=math.float32)
    out[ids] = math.asarray(h.r[q], dtype=math.float32)[ids] * bf
    out2 = math.zeros(4)
    out2[m] = h.r[q][m]
    out2[1:3] = h.r[q][1:3] * 2
    out3 = math.zeros(4)
    math.copyto(out3, h.r[q])
    print(out.tolist(), out2.tolist(), out3.tolist())
# Reads by an index of no fixed type: the indices it holds when it runs.
h.ids = math.array([0, 2, 3]).astype(math.int64)
ids = h.ids
g = math.arange(8.0).reshape((2, 4))
print(g[:, ids].tolist(), g[1, ids].tolist(), g[0][ids].tolist(), float(g[1, h.ids[0]]))
print(float(math.average(h.r[1], axis=0)), float(math.average(h.r[1], axis=0, weights=math.array([1.0, 2.0, 3.0, 4.0]))))
# A mask over an array made from a dynamic value (of a rank known when it runs).
for q in range(2):
    rq = math.asarray(h.r[q], dtype=math.float64)
    out = math.zeros(4)
    out[CLS == 1] = rq[CLS == 1]
    print(rq[CLS == 1].tolist(), out.tolist())
# A mask of a rank known when it runs among the parts of an index.
S2 = math.asarray([[0.9, 0.1, 0.4, 0.2], [0.1, 0.9, 0.6, 0.8]][0:2], dtype=math.float64)
for q in range(2):
    rq = math.asarray(h.r[q], dtype=math.float64)
    mk = (CLS == 1) & ~math.isnan(rq)
    print(S2[:, mk].tolist(), math.nonzero(mk)[0].tolist())
# The truth of an array of one element: that element's (of more: ValueError).
okv = ~math.isnan(math.asarray(h.r[0], dtype=math.float64))
print([i for i in range(4) if okv[i]], bool(okv[1]), bool(math.array([0.0])), bool(math.array([2.0])))
try:
    if okv:
        print("no")
except ValueError as e:
    print("ValueError", e)
