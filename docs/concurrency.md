# Concurrency

Zython runs `threading`, `multiprocessing` and `asyncio` programs as CPython
does, with the same results, and adds real parallelism where it is safe.

## Threads

```python
import threading

results = []
lock = threading.Lock()

def work(n):
    total = sum(i * i for i in range(n))
    with lock:
        results.append(total)

threads = [threading.Thread(target=work, args=(1_000_000,)) for _ in range(4)]
for t in threads:
    t.start()
for t in threads:
    t.join()
print(len(results))
```

**There is a GIL, as in CPython.** Only one thread runs Python code at a time,
so code that shares lists, dicts or objects between threads is correct
without extra care, exactly as it is in CPython. Threads switch at the same
kind of points CPython uses (blocking calls, and periodically in loops).

**A thread that only computes runs without the GIL.** When a thread's target
function (and everything it calls) only does arithmetic, reads and writes
elements of existing lists and arrays of numbers, and reads and writes
numeric fields of objects, it does not need the GIL: the compiler proves this
and that thread runs in parallel with the others on its own core. Creating
objects, calling methods, printing or raising keeps a function on the GIL.
Nothing changes in what the program prints; it just finishes sooner.

Available: `Thread` (with `target`, `args` and `kwargs`; `start`, `join`,
`is_alive`), `Lock`, `RLock`, `Semaphore`,
`BoundedSemaphore`, `Event`, `Barrier`, `active_count`, `get_ident`; and from
`queue`, `Queue` (which automatically lowers to a cache-line-padded lock-free
SPSC ring buffer when statically proven single-producer/single-consumer) and
`SimpleQueue`. `threading.local` is planned. An exception in a thread is reported the
way CPython reports it (`Exception in thread Thread-1:` and the traceback) and the other threads continue.

## Parallel loops

`@par` on a `for` over a `range` spreads the iterations over the cores. The
iterations have to be independent; a variable the body only updates with
`+=`, `*=`, `|=`, `&=`, `^=` or `x = max(x, e)` / `x = min(x, e)` is a
reduction, combined in order so the result is the one a serial loop gives.

```python
@par(num_threads=8, schedule="dynamic", chunk_size=64)
for i in range(n):
    total += f(i)
    best = max(best, g(i))

@par(collapse=2)                  # both loops as one: every (i, j) pair
for i in range(rows):
    for j in range(cols):
        acc += m[i][j]

@par
for i in range(n):
    with critical():              # one thread at a time
        found.append(i)
```

| Option | Meaning |
|---|---|
| `num_threads=N` | how many threads (default: the cores) |
| `schedule="static"` / `"dynamic"` / `"guided"`, `chunk_size=N` | how the iterations are handed out |
| `collapse=2` | the two nested `range` loops as one |
| `ordered=True` | the iterations in their order (the loop runs in series) |
| `gpu=True` | a loop of `out[i] = expr(x[i], ..., i)` over `math` arrays (arithmetic, comparisons, `math` functions) runs as one GPU kernel when there is a GPU; any other body runs on the CPU cores |

`@simd` on a `for` over a `range` (or `for v in simd(range(n))`) lets a
reduction be regrouped, as C's `#pragma omp simd reduction`: a sum such as
`acc += a[i] * b[i]`, a product `acc *= x[i]`, or `lo = min(lo, x[i])` /
`hi = max(hi, x[i])` may then be computed in SIMD lanes (in the optimized
build, `ZY_OPT=ReleaseFast`). The iterations run in their order and the
arithmetic stays IEEE's (NaN and infinities as usual); only the grouping of
the sum or product changes, so the result can differ from the serial one in
its last bits, and a min or max reduction, as OpenMP's, assumes its values
are not NaN. That is why it is opt-in: a loop without it gives exactly
Python's result.

`with critical():` makes a block run in one thread at a time. A body with
`break`, `return` or `yield`, or that assigns a variable from outside that
is not a reduction, runs in series, with the same result. For threads that
meet at a point, `threading.Barrier` works as in Python.

## Processes

`multiprocessing` starts real operating-system processes:

```python
from multiprocessing import Pool

def square(x):
    return x * x

with Pool(4) as pool:
    print(pool.map(square, range(10)))
```

`Process`, `Pool` (`map`, `starmap`, `imap`, `imap_unordered`, `apply`, used directly or with `with`),
`Queue`, `SimpleQueue`, `Pipe` and `cpu_count` are available. On Windows,
which has no `fork`, a `Process` runs on a thread of its own with its own
copy of the arguments, so the program behaves the same.

`subprocess` runs other programs. When the child is itself a Python or
Zython program, it runs inside the same executable instead of starting an
interpreter.

## asyncio

`async def`, `await`, `async for`, `async with`, asynchronous generators and
comprehensions work as in CPython. `asyncio` provides `run`, `gather`,
`sleep`, `create_task`, `wait_for` (with `TimeoutError`), `Queue`, `Event`,
and TCP streams with `open_connection` and `start_server`.

```python
import asyncio

async def fetch(i):
    await asyncio.sleep(0.1)
    return i * 2

async def main():
    print(await asyncio.gather(*[fetch(i) for i in range(5)]))

asyncio.run(main())
```

Tasks are lightweight: thousands of them cost little memory.

## Arrays

Operations on `math` arrays are split across all CPU cores (and run on the
GPU when there is one) without any threading code in your program. See
[math.md](math.md).
