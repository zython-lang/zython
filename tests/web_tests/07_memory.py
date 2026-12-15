import web


def test_done() -> None:
    "js: test_done"
    return None


def main():
    c = web.canvas("c")
    # Hacer crecer la memoria del módulo (memory.grow desprende los búferes
    # de JS) y seguir usando texto, listas y píxeles después.
    big: list[float] = []
    for i in range(3_000_000):
        big.append(float(i))
    print("grande", len(big), big[-1])
    web.set_text("d", "después de crecer")
    print("texto", web.get_text("d"))
    web.fill_style(c, 7, 8, 9)
    web.fill_rects(c, [0.0, 0.0, 4.0, 4.0])
    p = web.get_pixels(c, 1, 1, 1, 1)
    print("pixel", p[0], p[1], p[2])
    s = "x" * 5_000_000
    web.set_attr("d", "data-n", str(len(s)))
    print("attr", web.get_attr("d", "data-n"))
    test_done()


main()
