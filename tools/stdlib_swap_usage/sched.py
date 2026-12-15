import sched
from sched import scheduler

now = [0.0]
def timefunc():
    return now[0]
def delayfunc(d):
    now[0] += d
out = []
s = scheduler(timefunc, delayfunc)
s.enter(5, 1, out.append, ("five",))
s.enter(2, 1, out.append, ("two",))
e = s.enterabs(7, 2, out.append, argument=("seven",))
s.enter(2, 0, out.append, ("two-hi",))
print(s.empty(), len(s.queue))
s.cancel(e)
print(len(s.queue))
s.run()
print(out, now[0], s.empty())
print(s.run(blocking=False))
