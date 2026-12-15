import threading


def f(k):
    print("hilo", k)


h = threading.Thread(target=f, args=(1,))
print("antes")
h.start()
h.join()
print("fin")
