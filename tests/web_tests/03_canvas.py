import web


def test_done() -> None:
    "js: test_done"
    return None


def px(c, x, y):
    p = web.get_pixels(c, x, y, 1, 1)
    return (p[0], p[1], p[2], p[3])


def main():
    c = web.canvas("c")
    print("canvas", c > 0, web.canvas_width(c), web.canvas_height(c))
    print("sin canvas", web.canvas("nada"))
    web.image_smoothing(c, False)
    web.fill_style(c, 255, 0, 0)
    web.fill_rect(c, 0, 0, 10, 10)
    print("rojo", px(c, 5, 5))
    web.fill_css(c, "#00ff00")
    web.fill_rects(c, [10.0, 0.0, 5.0, 5.0, 20.0, 0.0, 5.0, 5.0])
    print("verdes", px(c, 12, 2), px(c, 22, 2), px(c, 17, 2))
    web.fill_style(c, 0, 0, 255)
    web.fill_circles(c, [40.0, 10.0, 4.0])
    print("azul", px(c, 40, 10))
    web.clear(c)
    print("limpio", px(c, 5, 5))
    w = 8
    h = 4
    buf = bytearray(w * h * 4)
    for i in range(w * h):
        buf[i * 4] = 10
        buf[i * 4 + 1] = 20
        buf[i * 4 + 2] = 30
        buf[i * 4 + 3] = 255
    web.put_pixels(c, buf, 30, 30, w, h)
    print("pixeles", px(c, 33, 31), px(c, 29, 31))
    web.save(c)
    web.translate(c, 50.0, 40.0)
    web.fill_style(c, 1, 2, 3)
    web.fill_rect(c, 0, 0, 2, 2)
    web.restore(c)
    print("transform", px(c, 50, 40))
    web.stroke_style(c, 255, 255, 0)
    web.line_width(c, 3.0)
    web.polyline(c, [0.0, 45.0, 20.0, 45.0])
    print("linea", px(c, 10, 45))
    web.font(c, "10px sans-serif")
    print("texto", web.measure_text(c, "hola") > 5.0)
    off = web.offscreen(4, 4)
    web.fill_style(off, 9, 8, 7)
    web.fill_rect(off, 0, 0, 4, 4)
    web.draw_image(c, off, 60, 0, 4, 4)
    print("offscreen", px(c, 61, 1))
    t0 = web.now()
    data: list[float] = []
    for i in range(20000):
        data.append(float(i % 64))
        data.append(float(i % 48))
        data.append(1.0)
        data.append(1.0)
    web.fill_rects(c, data)
    t1 = web.now()
    for i in range(20000):
        web.fill_rect(c, float(i % 64), float(i % 48), 1.0, 1.0)
    t2 = web.now()
    web.log("lote 20000: " + str(t1 - t0) + " ms, sueltas: " + str(t2 - t1) + " ms")
    test_done()


main()
