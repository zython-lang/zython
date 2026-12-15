# multiprocessing: Process, Pool, Queue, Pipe
import multiprocessing as mp
def sq(x): return x * x
def child(q, v): q.put(v * 2)
def piper(conn):
    conn.send(("hello", 5))
    conn.close()
if __name__ == "__main__":
    with mp.Pool(2) as pool:
        print(pool.map(sq, range(6)))
        print(pool.apply(sq, (7,)))
    q = mp.Queue()
    ps = [mp.Process(target=child, args=(q, i)) for i in range(3)]
    for p in ps: p.start()
    vals = sorted(q.get() for _ in ps)
    for p in ps: p.join()
    print(vals, [p.exitcode for p in ps])
    a, b = mp.Pipe()
    p = mp.Process(target=piper, args=(b,))
    p.start()
    print(a.recv())
    p.join()
