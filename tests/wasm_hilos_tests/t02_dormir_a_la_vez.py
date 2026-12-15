import threading
import time


def dormir():
    time.sleep(0.5)


t = time.perf_counter()
hs = [threading.Thread(target=dormir) for i in range(4)]
for h in hs:
    h.start()
for h in hs:
    h.join()
print("a la vez:", time.perf_counter() - t < 0.9)
