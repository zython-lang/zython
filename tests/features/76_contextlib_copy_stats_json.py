import contextlib, io, os, tempfile
out = io.StringIO()
with contextlib.redirect_stdout(out):
    print("captured")
print(repr(out.getvalue()))
err = io.StringIO()
with contextlib.redirect_stderr(err):
    import sys
    print("e", file=sys.stderr)
print(repr(err.getvalue()))
log = []
with contextlib.ExitStack() as st:
    st.callback(log.append, 1)
    st.callback(log.append, 2)
print(log)
class Track(contextlib.ContextDecorator):
    def __enter__(self):
        print("enter")
        return self
    def __exit__(self, *exc):
        print("exit")
        return False
@Track()
def work():
    print("work")
work()
d = tempfile.mkdtemp()
with contextlib.chdir(d):
    print(os.getcwd() == os.path.realpath(d))
with contextlib.suppress(KeyError):
    {}["x"]
print("ok")
class R(contextlib.AbstractContextManager):
    def __exit__(self, *a):
        return None
with R() as r:
    print(type(r).__name__)

import copy, queue
from dataclasses import dataclass
@dataclass
class P:
    x: int
    y: int
p = P(1, 2)
print(copy.replace(p, y=5))
class Holder:
    def __init__(self):
        self.lq = queue.LifoQueue()
        self.pq = queue.PriorityQueue()
h = Holder()
for i in (3, 1, 2):
    h.lq.put(i)
    h.pq.put(i)
print([h.lq.get() for _ in range(3)], [h.pq.get() for _ in range(3)])

import statistics
from datetime import datetime, timedelta, tzinfo
n = statistics.NormalDist(10, 2)
print(round(n.cdf(12), 6), round(n.pdf(10), 6), round(n.inv_cdf(0.5), 6), n.mean, n.stdev)
m = statistics.NormalDist.from_samples([1, 2, 3, 4, 5])
print(round(m.mean, 3), round(m.stdev, 3))
class Fixed(tzinfo):
    def __init__(self, h):
        self.h = h
    def utcoffset(self, dt):
        return timedelta(hours=self.h)
    def dst(self, dt):
        return timedelta(0)
    def tzname(self, dt):
        return "F%+d" % self.h
d = datetime(2024, 1, 1, 12, tzinfo=Fixed(3))
print(d, d.tzname(), d.utcoffset(), d.isoformat())

import json, numbers
try:
    json.loads('{"a": 1,}')
except json.JSONDecodeError as e:
    print("JSONDecodeError", e, e.pos, e.lineno, e.colno)
try:
    json.loads('[1, 2')
except ValueError as e:
    print(type(e).__name__, e)
print(isinstance(1, numbers.Number), isinstance(1.5, numbers.Real), isinstance(2, numbers.Integral), isinstance("x", numbers.Number))
