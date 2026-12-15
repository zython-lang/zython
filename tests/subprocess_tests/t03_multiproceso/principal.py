from multiprocessing import Process, Pipe, Pool


def eco(c):
    while True:
        m = c.recv()
        if m == "fin":
            break
        c.send(m + "!")


def cuadrado(x):
    return x * x


def main():
    a, b = Pipe()
    p = Process(target=eco, args=(b,))
    p.start()
    for w in ["uno", "dos"]:
        a.send(w)
        print(a.recv())
    a.send("fin")
    p.join()
    with Pool(4) as pool:
        print(sum(pool.map(cuadrado, range(100))))


if __name__ == "__main__":
    main()
