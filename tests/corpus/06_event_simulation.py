"""Discrete-event simulation of a small supermarket: customers arrive, shop,
queue at the checkout with the fewest people, and some give up. Uses heapq,
random with a seed, dataclasses, a protocol of event handlers, and reports
per-lane statistics and a histogram of waiting times.
"""
import heapq
import itertools
import math
import random
from dataclasses import dataclass, field
from collections import deque
from statistics import mean, median


@dataclass(order=True)
class Event:
    time: float
    seq: int
    kind: str = field(compare=False)
    customer: "Customer" = field(compare=False, default=None)
    lane: int = field(compare=False, default=-1)


@dataclass
class Customer:
    ident: int
    arrived: float
    items: int
    patience: float
    queued_at: float = 0.0
    served_at: float = -1.0
    left_at: float = -1.0
    gave_up: bool = False


class Lane:
    def __init__(self, ident, speed, express=False):
        self.ident = ident
        self.speed = speed
        self.express = express
        self.queue = deque()
        self.busy = None
        self.served = 0
        self.busy_time = 0.0
        self.max_len = 0

    def accepts(self, customer):
        return not self.express or customer.items <= 10

    def load(self):
        return len(self.queue) + (1 if self.busy else 0)


class Simulation:
    def __init__(self, seed, lanes, hours):
        self.rnd = random.Random(seed)
        self.lanes = lanes
        self.end = hours * 60.0
        self.now = 0.0
        self.events = []
        self.seq = itertools.count()
        self.customers = []
        self.log = []

    def schedule(self, delay, kind, customer=None, lane=-1):
        heapq.heappush(self.events, Event(self.now + delay, next(self.seq), kind, customer, lane))

    def arrival_rate(self):
        # Busier around the middle of the day.
        hour = self.now / 60
        return 1.2 + 1.5 * math.exp(-((hour - 4) ** 2) / 2)

    def run(self):
        self.schedule(self.rnd.expovariate(self.arrival_rate()), "arrive")
        handlers = {"arrive": self.on_arrive, "queue": self.on_queue, "done": self.on_done, "renege": self.on_renege}
        while self.events:
            ev = heapq.heappop(self.events)
            self.now = ev.time
            handlers[ev.kind](ev)

    def on_arrive(self, ev):
        c = Customer(len(self.customers), self.now, max(1, int(self.rnd.gauss(14, 8))), self.rnd.uniform(4, 15))
        self.customers.append(c)
        shopping = c.items * self.rnd.uniform(0.3, 0.7)
        self.schedule(shopping, "queue", c)
        if self.now < self.end:
            self.schedule(self.rnd.expovariate(self.arrival_rate()), "arrive")

    def on_queue(self, ev):
        c = ev.customer
        c.queued_at = self.now
        options = [l for l in self.lanes if l.accepts(c)]
        lane = min(options, key=lambda l: (l.load(), not l.express, l.ident))
        lane.queue.append(c)
        lane.max_len = max(lane.max_len, len(lane.queue))
        self.schedule(c.patience, "renege", c, lane.ident)
        self.start_next(lane)

    def start_next(self, lane):
        if lane.busy or not lane.queue:
            return
        c = lane.queue.popleft()
        c.served_at = self.now
        lane.busy = c
        duration = 0.5 + c.items / lane.speed
        lane.busy_time += duration
        self.schedule(duration, "done", c, lane.ident)

    def on_done(self, ev):
        lane = self.lanes[ev.lane]
        c = ev.customer
        c.left_at = self.now
        lane.busy = None
        lane.served += 1
        self.start_next(lane)

    def on_renege(self, ev):
        c = ev.customer
        if c.served_at >= 0:
            return
        lane = self.lanes[ev.lane]
        if c in lane.queue:
            lane.queue.remove(c)
            c.gave_up = True
            c.left_at = self.now
            self.log.append(f"{self.now:7.2f}: customer {c.ident} gave up at lane {lane.ident} with {c.items} items")


def histogram(values, width, buckets):
    if not values:
        return []
    top = max(values)
    size = top / buckets if top else 1
    counts = [0] * buckets
    for v in values:
        counts[min(int(v / size), buckets - 1)] += 1
    peak = max(counts)
    lines = []
    for i, n in enumerate(counts):
        lo, hi = i * size, (i + 1) * size
        lines.append(f"  {lo:5.1f}-{hi:5.1f} | {'*' * round(n * width / peak):<{width}} {n}")
    return lines


def main():
    lanes = [Lane(0, 6.0), Lane(1, 5.0), Lane(2, 9.0, express=True), Lane(3, 4.0)]
    sim = Simulation(seed=2026, lanes=lanes, hours=8)
    sim.run()
    served = [c for c in sim.customers if not c.gave_up]
    gave_up = [c for c in sim.customers if c.gave_up]
    waits = [c.served_at - c.queued_at for c in served]
    total = [c.left_at - c.arrived for c in served]
    print(f"customers: {len(sim.customers)}, served: {len(served)}, gave up: {len(gave_up)}")
    print(f"wait: mean {mean(waits):.2f} median {median(waits):.2f} max {max(waits):.2f} minutes")
    print(f"time in store: mean {mean(total):.2f} minutes; closed at {sim.now / 60:.2f} h")
    for lane in lanes:
        util = lane.busy_time / sim.now
        kind = "express" if lane.express else "regular"
        print(f"lane {lane.ident} ({kind:7}) served {lane.served:4d}, busy {util:6.1%}, longest queue {lane.max_len}")
    print("waiting time histogram:")
    for line in histogram(waits, 30, 8):
        print(line)
    print("first give-ups:")
    for line in sim.log[:5]:
        print(" ", line)
    by_hour = {}
    for c in sim.customers:
        by_hour.setdefault(int(c.arrived // 60), []).append(c)
    print("arrivals by hour:", [len(by_hour.get(h, [])) for h in range(9)])
    big = max(sim.customers, key=lambda c: (c.items, -c.ident))
    print(f"biggest basket: customer {big.ident} with {big.items} items")


if __name__ == "__main__":
    main()
