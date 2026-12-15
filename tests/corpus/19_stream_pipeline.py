"""Stream processing with generators and itertools: a sensor feed is
generated lazily, cleaned, windowed, aggregated and split with tee; alerts
come from a small rule engine built with functools.partial and operator,
and the results are summarized without ever holding the whole stream.
"""
import itertools
import math
import operator
import random
from collections import deque, namedtuple
from functools import partial, reduce

Reading = namedtuple("Reading", "t sensor value")


def feed(seed, n):
    rnd = random.Random(seed)
    sensors = ["temp", "humidity", "pressure"]
    base = {"temp": 21.0, "humidity": 45.0, "pressure": 1013.0}
    for t in range(n):
        for s in sensors:
            if rnd.random() < 0.02:
                yield Reading(t, s, None)
                continue
            drift = math.sin(t / 25) * (3 if s == "temp" else 10 if s == "humidity" else 4)
            spike = 25 if rnd.random() < 0.01 else 0
            yield Reading(t, s, round(base[s] + drift + rnd.gauss(0, 0.5) + spike, 2))


def drop_missing(stream, counter):
    for r in stream:
        if r.value is None:
            counter["missing"] += 1
            continue
        yield r


def despike(stream, limit, counter):
    last = {}
    for r in stream:
        prev = last.get(r.sensor)
        if prev is not None and abs(r.value - prev) > limit:
            counter["spikes"] += 1
            yield r._replace(value=prev)
            continue
        last[r.sensor] = r.value
        yield r


def sliding(iterable, n):
    it = iter(iterable)
    window = deque(itertools.islice(it, n), maxlen=n)
    if len(window) == n:
        yield tuple(window)
    for x in it:
        window.append(x)
        yield tuple(window)


def chunked(iterable, n):
    it = iter(iterable)
    while chunk := list(itertools.islice(it, n)):
        yield chunk


def moving_average(values, n):
    for w in sliding(values, n):
        yield round(sum(w) / n, 3)


def rule(field, op, threshold, name):
    return name, lambda stats: op(stats[field], threshold)


RULES = [
    rule("max", operator.gt, 26.0, "temp high"),
    rule("min", operator.lt, 17.0, "temp low"),
    rule("spread", operator.ge, 6.0, "temp unstable"),
]


def stats_of(values):
    values = list(values)
    return {"min": min(values), "max": max(values), "mean": sum(values) / len(values),
            "spread": max(values) - min(values), "n": len(values)}


def main():
    counter = {"missing": 0, "spikes": 0}
    stream = despike(drop_missing(feed(seed=42, n=400), counter), limit=8, counter=counter)
    by_sensor = {}
    a, b = itertools.tee(stream)
    temps = (r.value for r in a if r.sensor == "temp")
    others = (r for r in b if r.sensor != "temp")
    alerts = []
    temp_stats = []
    for k, chunk in enumerate(chunked(temps, 50)):
        st = stats_of(chunk)
        temp_stats.append(st)
        for name, check in RULES:
            if check(st):
                alerts.append(f"chunk {k}: {name} ({st['min']:.1f}..{st['max']:.1f})")
    for sensor, group in itertools.groupby(sorted(others, key=operator.attrgetter("sensor")), key=operator.attrgetter("sensor")):
        values = [r.value for r in group]
        by_sensor[sensor] = values
    print("cleaning:", counter)
    print("temp chunks:", [(s["n"], round(s["mean"], 2)) for s in temp_stats])
    for line in alerts:
        print("alert:", line)
    for sensor, values in sorted(by_sensor.items()):
        ma = list(moving_average(values, 20))
        print(f"{sensor}: n={len(values)} first ma {ma[0]} last ma {ma[-1]} min ma {min(ma)} max ma {max(ma)}")
    running = list(itertools.accumulate(by_sensor["humidity"][:10], max))
    print("running max humidity:", running)
    product = reduce(operator.mul, (1 + v / 1000 for v in by_sensor["pressure"][:5]))
    print("compound:", round(product, 6))
    pairs = list(itertools.pairwise(by_sensor["pressure"][:6]))
    print("deltas:", [round(b - a, 2) for a, b in pairs])
    clipped = map(partial(min, 1015.0), by_sensor["pressure"][:8])
    print("clipped:", list(clipped))
    combos = sum(1 for c in itertools.combinations(range(10), 3) if sum(c) % 5 == 0)
    perms = list(itertools.islice(itertools.permutations("abcd", 2), 5))
    print("combinations % 5:", combos, "perms:", ["".join(p) for p in perms])
    cycle = list(itertools.islice(itertools.cycle([1, 2, 3]), 7))
    rep = list(itertools.repeat("x", 3))
    zipped = list(itertools.zip_longest("ab", [1, 2, 3], fillvalue="-"))
    print("cycle:", cycle, "repeat:", rep, "zip_longest:", zipped)
    print("starmap:", list(itertools.starmap(pow, [(2, 5), (3, 3), (10, 2)])),
          "compress:", list(itertools.compress("ABCDEF", [1, 0, 1, 0, 1, 1])),
          "dropwhile:", list(itertools.dropwhile(lambda x: x < 4, [1, 3, 5, 2, 7])),
          "takewhile:", list(itertools.takewhile(lambda x: x < 4, [1, 3, 5, 2, 7])))
    print("filterfalse:", list(itertools.filterfalse(lambda x: x % 3, range(12))),
          "chain:", list(itertools.chain.from_iterable([[1], [2, 3], []])),
          "count:", list(itertools.islice(itertools.count(10, 5), 4)))
    groups = {k: len(list(g)) for k, g in itertools.groupby("aaabbcdddd")}
    print("runs:", groups, "batched:", list(itertools.batched(range(7), 3)))


if __name__ == "__main__":
    main()
