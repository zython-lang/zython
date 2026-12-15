"""An asyncio pipeline: producers feed a bounded queue, workers transform
items concurrently with a semaphore-limited "fetch", results are collected,
retried on failure, cancelled on timeout, and summarized. Deterministic: the
sleeps are tiny and the order of the output does not depend on timing.
"""
import asyncio
from dataclasses import dataclass, field


class FetchError(Exception):
    pass


@dataclass(order=True)
class Job:
    priority: int
    ident: int = field(compare=False)
    payload: str = field(compare=False)
    attempts: int = field(default=0, compare=False)


@dataclass
class Stats:
    done: int = 0
    failed: int = 0
    retried: int = 0
    cancelled: int = 0
    bytes: int = 0
    by_worker: dict = field(default_factory=dict)


async def fetch(job, sem, flaky):
    async with sem:
        await asyncio.sleep(0)
        if job.ident in flaky and job.attempts < flaky[job.ident]:
            raise FetchError(f"job {job.ident} failed (attempt {job.attempts + 1})")
        return job.payload.upper() * (1 + job.ident % 3)


async def producer(queue, name, items):
    for k, text in enumerate(items):
        job = Job(priority=len(text) % 3, ident=hash_id(name, k), payload=text)
        await queue.put(job)
    return name


def hash_id(name, k):
    h = 0
    for ch in name:
        h = (h * 31 + ord(ch)) % 1000
    return h * 10 + k


async def worker(name, queue, results, stats, sem, flaky, retries):
    while True:
        job = await queue.get()
        try:
            try:
                data = await fetch(job, sem, flaky)
            except FetchError as e:
                job.attempts += 1
                if job.attempts <= retries:
                    stats.retried += 1
                    await queue.put(job)
                else:
                    stats.failed += 1
                    results.append((job.ident, f"FAILED: {e}"))
                continue
            stats.done += 1
            stats.bytes += len(data)
            stats.by_worker[name] = stats.by_worker.get(name, 0) + 1
            results.append((job.ident, data))
        finally:
            queue.task_done()


async def slow_task(n):
    try:
        await asyncio.sleep(10)
        return n
    except asyncio.CancelledError:
        return -n


async def run_pipeline():
    queue = asyncio.PriorityQueue(maxsize=4)
    results = []
    stats = Stats()
    sem = asyncio.Semaphore(2)
    flaky = {hash_id("alpha", 1): 1, hash_id("beta", 0): 5}
    producers = [
        producer(queue, "alpha", ["red", "green", "blue"]),
        producer(queue, "beta", ["one", "two"]),
        producer(queue, "gamma", ["x", "yy", "zzz", "wwww"]),
    ]
    workers = [asyncio.create_task(worker(f"w{i}", queue, results, stats, sem, flaky, 2)) for i in range(3)]
    names = await asyncio.gather(*producers)
    await queue.join()
    for w in workers:
        w.cancel()
    outcome = await asyncio.gather(*workers, return_exceptions=True)
    print("producers:", names)
    print("workers stopped:", [type(o).__name__ for o in outcome])
    for ident, data in sorted(results):
        print(f"  {ident:5d} {data}")
    print(f"done={stats.done} failed={stats.failed} retried={stats.retried} bytes={stats.bytes}")
    print("busy workers:", sorted(stats.by_worker) != [], sum(stats.by_worker.values()))
    return stats


async def timeouts():
    try:
        await asyncio.wait_for(asyncio.sleep(5), timeout=0.01)
    except asyncio.TimeoutError:
        print("wait_for timed out")
    task = asyncio.create_task(slow_task(7))
    await asyncio.sleep(0)
    task.cancel()
    print("cancelled task returned", await task)


async def chain():
    async def step(i, value):
        await asyncio.sleep(0)
        return value * 2 + i

    value = 1
    for i in range(10):
        value = await step(i, value)
    return value


async def generator_demo():
    async def ticks(n):
        for i in range(n):
            await asyncio.sleep(0)
            yield i * i

    squares = [v async for v in ticks(6)]
    total = 0
    async for v in ticks(4):
        total += v
    return squares, total


async def main():
    stats = await run_pipeline()
    await timeouts()
    print("chain:", await chain())
    squares, total = await generator_demo()
    print("squares:", squares, "sum:", total)
    lock = asyncio.Lock()
    counter = 0

    async def bump(k):
        nonlocal counter
        for _ in range(k):
            async with lock:
                tmp = counter
                await asyncio.sleep(0)
                counter = tmp + 1

    await asyncio.gather(bump(5), bump(7), bump(3))
    print("counter:", counter)
    event = asyncio.Event()
    seen = []

    async def waiter(name):
        await event.wait()
        seen.append(name)

    tasks = [asyncio.create_task(waiter(n)) for n in "abc"]
    await asyncio.sleep(0)
    event.set()
    await asyncio.gather(*tasks)
    print("event woke:", sorted(seen))
    return stats.done


if __name__ == "__main__":
    print("result:", asyncio.run(main()))
