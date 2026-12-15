"""Threads: a producer/consumer with queue.Queue and sentinels, a thread
pool with concurrent.futures (map, submit, as_completed, exceptions), a
bounded buffer with a Condition, a Barrier between phases, thread-local
state, and a word-count map/reduce. The output does not depend on timing.
"""
import queue
import threading
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed

DOCS = [
    "the quick brown fox jumps over the lazy dog",
    "never jump over the lazy dog quickly",
    "a quick movement of the enemy will jeopardize six gunboats",
    "all questions asked by five watched experts amaze the judge",
    "the five boxing wizards jump quickly",
] * 8


def producer_consumer(n_items, n_workers):
    q = queue.Queue(maxsize=5)
    results = []
    lock = threading.Lock()

    def worker(wid):
        local = 0
        while True:
            item = q.get()
            try:
                if item is None:
                    return
                local += 1
                with lock:
                    results.append(item * item)
            finally:
                q.task_done()

    threads = [threading.Thread(target=worker, args=(k,), name=f"worker-{k}") for k in range(n_workers)]
    for t in threads:
        t.start()
    for i in range(n_items):
        q.put(i)
    for _ in threads:
        q.put(None)
    q.join()
    for t in threads:
        t.join()
    return sorted(results), all(not t.is_alive() for t in threads)


class BoundedBuffer:
    def __init__(self, size):
        self.items = []
        self.size = size
        self.cond = threading.Condition()
        self.max_seen = 0

    def put(self, x):
        with self.cond:
            while len(self.items) >= self.size:
                self.cond.wait()
            self.items.append(x)
            self.max_seen = max(self.max_seen, len(self.items))
            self.cond.notify_all()

    def get(self):
        with self.cond:
            while not self.items:
                self.cond.wait()
            x = self.items.pop(0)
            self.cond.notify_all()
            return x


def condition_demo():
    buf = BoundedBuffer(3)
    got = []

    def consume():
        for _ in range(20):
            got.append(buf.get())

    c = threading.Thread(target=consume)
    c.start()
    for i in range(20):
        buf.put(i)
    c.join()
    return got == list(range(20)), buf.max_seen <= 3


def barrier_demo(n):
    barrier = threading.Barrier(n)
    log = []
    lock = threading.Lock()

    def phase_worker(k):
        with lock:
            log.append(("a", k))
        barrier.wait()
        with lock:
            log.append(("b", k))

    ts = [threading.Thread(target=phase_worker, args=(k,)) for k in range(n)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    first_b = next(i for i, (p, _) in enumerate(log) if p == "b")
    return all(p == "a" for p, _ in log[:first_b]) and first_b == n


def count_words(doc):
    return Counter(doc.split())


def risky(n):
    if n % 7 == 3:
        raise ValueError(f"bad input {n}")
    return n * 3


def pool_demo():
    with ThreadPoolExecutor(max_workers=4) as pool:
        counts = sum(pool.map(count_words, DOCS), Counter())
        futures = {pool.submit(risky, n): n for n in range(15)}
        ok, failed = {}, {}
        for fut in as_completed(futures):
            n = futures[fut]
            try:
                ok[n] = fut.result()
            except ValueError as e:
                failed[n] = str(e)
    return counts, dict(sorted(ok.items())), dict(sorted(failed.items()))


tls = threading.local()


def tls_demo():
    seen = {}
    lock = threading.Lock()

    def work(name):
        tls.name = name
        tls.calls = 0
        for _ in range(5):
            tls.calls += 1
        with lock:
            seen[name] = (tls.name, tls.calls)

    ts = [threading.Thread(target=work, args=(f"t{k}",)) for k in range(4)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    return dict(sorted(seen.items())), hasattr(tls, "name")


def counter_race(n_threads, n_incr):
    total = [0]
    lock = threading.Lock()

    def bump():
        for _ in range(n_incr):
            with lock:
                total[0] += 1

    ts = [threading.Thread(target=bump) for _ in range(n_threads)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    return total[0]


def main():
    squares, stopped = producer_consumer(50, 4)
    print("producer/consumer:", len(squares), sum(squares), stopped)
    print("condition:", condition_demo())
    print("barrier:", barrier_demo(5))
    counts, ok, failed = pool_demo()
    print("words:", counts.most_common(4), "total", sum(counts.values()))
    print("ok:", ok)
    print("failed:", failed)
    print("thread-local:", tls_demo())
    print("locked counter:", counter_race(8, 2500))
    event = threading.Event()
    timer = threading.Timer(0.01, event.set)
    timer.start()
    print("timer fired:", event.wait(timeout=5))
    timer.join()
    print("main thread:", threading.current_thread().name, "timer alive:", timer.is_alive())


if __name__ == "__main__":
    main()
