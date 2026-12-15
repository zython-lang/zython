import concurrent.futures
from concurrent.futures import ThreadPoolExecutor, as_completed, wait, Future, ALL_COMPLETED

def sq(x):
    return x * x

with ThreadPoolExecutor(max_workers=3) as ex:
    futs = [ex.submit(sq, i) for i in range(6)]
    print(sorted(f.result() for f in as_completed(futs)))
    print(list(ex.map(sq, [1, 2, 3])))
    done, not_done = wait(futs, return_when=ALL_COMPLETED)
    print(len(done), len(not_done))
f = Future()
f.set_result(9)
print(f.result(), f.done(), f.cancelled())
g = Future()
g.set_exception(ValueError("bad"))
try:
    g.result()
except ValueError as e:
    print("ValueError", e)
print(concurrent.futures.TimeoutError.__name__)
