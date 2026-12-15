import web

CLICK = 1
KEY = 2
ONCE = 3
TICK = 4
GET = 5
POST = 6
WHEEL = 7
MISS = 8


def test_done() -> None:
    "js: test_done"
    return None


class St:
    def __init__(self):
        self.ticks = 0
        self.timer = 0
        self.frames = 0
        self.pending = 4
        self.req_get = 0
        self.req_post = 0
        self.req_miss = 0


st = St()


def finish_one():
    st.pending -= 1
    if st.pending == 0:
        print("fin")
        test_done()


def web_event(code: int) -> None:
    "export: web_event"
    if code == CLICK:
        print("click en", web.event_target(), web.event_type())
    elif code == KEY:
        print("tecla", web.event_key(), web.event_code(), web.shift(), web.ctrl())
        web.prevent_default()
    elif code == WHEEL:
        print("rueda", web.wheel_y())
    elif code == ONCE:
        print("timeout")
        finish_one()
    elif code == TICK:
        st.ticks += 1
        print("tick", st.ticks)
        if st.ticks == 3:
            web.clear_timer(st.timer)
            finish_one()
    elif code == GET:
        print("get", web.fetch_status(st.req_get), web.fetch_text(st.req_get))
        b = web.fetch_bytes(st.req_get)
        print("bytes", len(b), b[0])
        web.free(st.req_get)
        finish_one()
    elif code == POST:
        print("post", web.fetch_status(st.req_post), web.fetch_text(st.req_post))
        web.free(st.req_post)
    elif code == MISS:
        print("404", web.fetch_status(st.req_miss))


def web_frame(t: float) -> None:
    "export: web_frame"
    st.frames += 1
    if st.frames == 3:
        web.cancel_frames()
        print("frames", st.frames, t > 0.0)
        finish_one()


def main():
    web.listen("b", "click", CLICK)
    web.listen("window", "keydown", KEY)
    web.listen("d", "wheel", WHEEL)
    web.eval_js("window.__zy_click('b')")
    web.eval_js("window.dispatchEvent(new KeyboardEvent('keydown', {key: 'A', code: 'KeyA', shiftKey: true}))")
    web.eval_js("document.getElementById('d').dispatchEvent(new WheelEvent('wheel', {deltaY: 120}))")
    web.set_timeout(20.0, ONCE)
    st.timer = web.set_interval(5.0, TICK)
    st.req_get = web.fetch("/__echo", GET)
    st.req_post = web.fetch("/__post", POST, "POST", "cuerpo ñ", "Content-Type: text/plain")
    st.req_miss = web.fetch("/no-existe", MISS)
    web.request_frames()
    print("main terminado")


main()
