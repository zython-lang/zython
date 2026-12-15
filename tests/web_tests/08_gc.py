import web

TICK = 1


def test_done() -> None:
    "js: test_done"
    return None


def test_mem_kb() -> float:
    "js: test_mem_kb"
    return 0.0


class Nodo:
    def __init__(self, v):
        self.v = v
        self.otro = None
        self.hijos = []


class Estado:
    def __init__(self):
        self.vueltas = 0
        self.total = 0
        self.mem_inicio = 0.0


st = Estado()


def basura(k):
    # Ciclos y listas que el nivel 1 no puede demostrar muertos: solo el
    # recolector los recoge (en WebAssembly, al volver a JavaScript).
    s = 0
    for i in range(20000):
        a = Nodo(i + k)
        b = Nodo(i)
        a.otro = b
        b.otro = a
        a.hijos.append(b)
        s += a.v - b.v
    return s


def web_event(code: int) -> None:
    "export: web_event"
    st.total += basura(st.vueltas)
    st.vueltas += 1
    if st.vueltas == 5:
        st.mem_inicio = test_mem_kb()
    if st.vueltas == 60:
        crece = test_mem_kb() - st.mem_inicio
        print("total", st.total)
        print("memoria estable", crece < 4096.0)
        test_done()
    else:
        web.set_timeout(0.0, TICK)


def main():
    web.set_timeout(0.0, TICK)


main()
