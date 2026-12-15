import web

BOOM = 1
AFTER = 2
END = 3


def test_done() -> None:
    "js: test_done"
    return None


class C:
    def __init__(self):
        self.n = 0


c = C()


def web_event(code: int) -> None:
    "export: web_event"
    if code == BOOM:
        c.n += 1
        try:
            x = [1, 2, 3]
            print(x[c.n + 5])
        except IndexError as e:
            print("capturada:", e)
        d = {"a": 1}
        print(d["zz"])
    elif code == AFTER:
        print("no deberia correr")
    elif code == END:
        test_done()


def main():
    web.set_timeout(10.0, BOOM)
    web.set_timeout(50.0, AFTER)
    web.eval_js("setTimeout(() => fetch('/__log', {method: 'POST', body: JSON.stringify([9999, 'done', ''])}), 400)")
    print("main ok")


main()
