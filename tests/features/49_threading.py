# threading: Thread, Lock, Event, Queue, join
import threading, queue
total = 0
lock = threading.Lock()
def work(n):
    global total
    for _ in range(n):
        with lock:
            total += 1
ts = [threading.Thread(target=work, args=(1000,)) for _ in range(4)]
for t in ts: t.start()
for t in ts: t.join()
print(total)
q = queue.Queue()
def prod():
    for i in range(5):
        q.put(i)
    q.put(None)
res = []
def cons():
    while (v := q.get()) is not None:
        res.append(v * v)
p, c = threading.Thread(target=prod), threading.Thread(target=cons)
p.start(); c.start(); p.join(); c.join()
print(res)
ev = threading.Event()
out = []
def waiter():
    ev.wait()
    out.append("woke")
w = threading.Thread(target=waiter); w.start()
ev.set(); w.join()
print(out, ev.is_set())
results = [0] * 4
def sq(i): results[i] = sum(j * j for j in range(10000 * (i + 1)))
ts = [threading.Thread(target=sq, args=(i,)) for i in range(4)]
[t.start() for t in ts]; [t.join() for t in ts]
print(results)
local = threading.local()
local.v = 1
print(local.v, threading.current_thread() is threading.main_thread())
# RLock, Semaphore, Condition
rl = threading.RLock()
depth = []
def reenter():
    with rl:
        with rl:
            depth.append(1)
t = threading.Thread(target=reenter); t.start(); t.join()
print(depth)
sem = threading.Semaphore(2)
active = 0
peak = 0
guard = threading.Lock()
def limited():
    global active, peak
    with sem:
        with guard:
            active += 1
            peak = max(peak, active)
        with guard:
            active -= 1
ts = [threading.Thread(target=limited) for _ in range(6)]
[t.start() for t in ts]; [t.join() for t in ts]
print(active, peak <= 2)
cond = threading.Condition()
box = []
def setter():
    with cond:
        box.append("v")
        cond.notify()
st = threading.Thread(target=setter)
with cond:
    st.start()
    while not box:
        cond.wait()
st.join()
print(box)
