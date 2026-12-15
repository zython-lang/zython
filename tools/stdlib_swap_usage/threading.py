import threading

out = []
lock = threading.Lock()


def work(n):
    with lock:
        out.append(n)


ts = [threading.Thread(target=work, args=(i,)) for i in range(4)]
for t in ts:
    t.start()
for t in ts:
    t.join()
print(sorted(out), threading.current_thread().name)
ev = threading.Event()
print(ev.is_set(), ev.wait(0.01))
ev.set()
print(ev.is_set(), threading.active_count() >= 1)
