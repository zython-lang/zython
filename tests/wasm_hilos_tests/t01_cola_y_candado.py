import threading
import time
import queue

q = queue.Queue()
res = []
lock = threading.Lock()


def productor(n):
    for i in range(n):
        q.put(i)
    q.put(-1)


def consumidor():
    total = 0
    while True:
        x = q.get()
        if x < 0:
            break
        total += x
    with lock:
        res.append(total)


def trabajo(k):
    s = 0
    for i in range(200000):
        s += i % (k + 3)
    with lock:
        res.append(s)


hs = [threading.Thread(target=consumidor), threading.Thread(target=productor, args=(5000,))]
for k in range(3):
    hs.append(threading.Thread(target=trabajo, args=(k,)))
for h in hs:
    h.start()
for h in hs:
    h.join()
print(sorted(res))
try:
    raise ValueError("en el principal")
except ValueError as e:
    print("capturado:", e)
