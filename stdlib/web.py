"""web — the browser from Python (WebAssembly).

With `zy build --target web`, every function marked `"js: name"` is a direct
call into `zython.js`: the DOM, events, timers, storage, networking and the 2D
canvas. On any other target (CPython, or Zython native) its Python body runs
instead, which does nothing visible or imitates the browser (storage is a
dictionary, time is the clock's), so the same program runs and can be tested
anywhere.

The browser calls the program through the functions it defines and marks with
`export:`:

    def web_frame(t: float) -> None:
        "export: web_frame"          # every frame, after request_frames()

    def web_event(code: int) -> None:
        "export: web_event"          # an event from listen(), a timer,
                                     # a fetch() response or a socket message

Strings cross without copies, numbers as numbers, and browser objects
(contexts, images, requests) as integers. Colours are r, g, b, a from 0 to 255.
"""

import time


# ── console and time ─────────────────────────────────────

def log(msg: str) -> None:
    "js: web_log"
    print(msg)


def now() -> float:
    """Milliseconds since the page loaded (high resolution)."""
    "js: web_now"
    return time.perf_counter() * 1000.0


def eval_js(code: str) -> str:
    """Run `code` as the body of a JavaScript function and return what it
    returns, as a string. The door to any browser API."""
    "js: web_eval"
    return ""


# ── DOM ─────────────────────────────────────────────────
# `id` is an element id; "window", "document" and "body" also work.

def has(id: str) -> bool:
    "js: web_has"
    return False


def set_text(id: str, text: str) -> None:
    "js: web_set_text"
    return None


def get_text(id: str) -> str:
    "js: web_get_text"
    return ""


def set_html(id: str, html: str) -> None:
    "js: web_set_html"
    return None


def append_html(id: str, html: str) -> None:
    "js: web_append_html"
    return None


def set_attr(id: str, name: str, value: str) -> None:
    "js: web_set_attr"
    return None


def get_attr(id: str, name: str) -> str:
    "js: web_get_attr"
    return ""


def remove_attr(id: str, name: str) -> None:
    "js: web_remove_attr"
    return None


def set_style(id: str, prop: str, value: str) -> None:
    "js: web_set_style"
    return None


def add_class(id: str, cls: str) -> None:
    "js: web_add_class"
    return None


def remove_class(id: str, cls: str) -> None:
    "js: web_remove_class"
    return None


def toggle_class(id: str, cls: str, on: bool) -> None:
    "js: web_toggle_class"
    return None


def has_class(id: str, cls: str) -> bool:
    "js: web_has_class"
    return False


def get_value(id: str) -> str:
    """The value of an <input>, <textarea> or <select>."""
    "js: web_get_value"
    return ""


def set_value(id: str, value: str) -> None:
    "js: web_set_value"
    return None


def input_number(id: str) -> float:
    "js: web_input_number"
    return 0.0


def get_checked(id: str) -> bool:
    "js: web_get_checked"
    return False


def set_checked(id: str, on: bool) -> None:
    "js: web_set_checked"
    return None


def create(parent: str, tag: str, id: str) -> None:
    """Create a `tag` element with that `id` at the end of `parent`."""
    "js: web_create"
    return None


def remove(id: str) -> None:
    "js: web_remove"
    return None


def focus(id: str) -> None:
    "js: web_focus"
    return None


def blur(id: str) -> None:
    "js: web_blur"
    return None


def _rect(id: str, which: int) -> float:
    "js: web_rect"
    return 0.0


def rect(id):
    """(x, y, width, height) of the element in the window."""
    return (_rect(id, 0), _rect(id, 1), _rect(id, 2), _rect(id, 3))


def scroll_into_view(id: str) -> None:
    "js: web_scroll_into_view"
    return None


def set_title(title: str) -> None:
    "js: web_set_title"
    return None


def alert(msg: str) -> None:
    "js: web_alert"
    print(msg)


def confirm(msg: str) -> bool:
    "js: web_confirm"
    return True


def _prompt(msg: str, default: str) -> str:
    "js: web_prompt"
    return default


def prompt(msg, default=""):
    return _prompt(msg, default)


def open_url(url: str) -> None:
    "js: web_open"
    return None


def _location(which: int) -> str:
    "js: web_location"
    return ""


def location_href():
    return _location(0)


def location_hash():
    return _location(1)


def location_query():
    return _location(2)


def location_path():
    return _location(3)


def set_hash(h: str) -> None:
    "js: web_set_hash"
    return None


def _window_size(which: int) -> float:
    "js: web_window_size"
    return 0.0


def window_width():
    return _window_size(0)


def window_height():
    return _window_size(1)


def pixel_ratio() -> float:
    "js: web_pixel_ratio"
    return 1.0


def clipboard_write(text: str) -> None:
    "js: web_clipboard_write"
    return None


def get_prop(id: str, key: str) -> str:
    """Any property of the element, as a string (`get_prop("v", "src")`)."""
    "js: web_get_prop"
    return ""


def set_prop(id: str, key: str, value: str) -> None:
    "js: web_set_prop"
    return None


def get_prop_num(id: str, key: str) -> float:
    """Any numeric property (`get_prop_num("list", "scrollTop")`)."""
    "js: web_get_prop_num"
    return 0.0


def set_prop_num(id: str, key: str, value: float) -> None:
    "js: web_set_prop_num"
    return None


def _scroll(which: int) -> float:
    "js: web_scroll"
    return 0.0


def scroll_x():
    return _scroll(0)


def scroll_y():
    return _scroll(1)


def scroll_to(x: float, y: float) -> None:
    "js: web_scroll_to"
    return None


# ── gamepads (Gamepad API) ───────────────────────────────

def gamepad_count() -> int:
    "js: web_gamepad_count"
    return 0


def gamepad_axis(pad: int, axis: int) -> float:
    """From -1.0 to 1.0; on the standard gamepad, 0/1 are the left stick."""
    "js: web_gamepad_axis"
    return 0.0


def gamepad_button(pad: int, button: int) -> float:
    """De 0.0 (suelto) a 1.0 (a fondo)."""
    "js: web_gamepad_button"
    return 0.0


def gamepad_id(pad: int) -> str:
    "js: web_gamepad_id"
    return ""


def fullscreen(id: str) -> None:
    "js: web_fullscreen"
    return None


def pointer_lock(id: str) -> None:
    "js: web_pointer_lock"
    return None


# ── events ──────────────────────────────────────────────

def listen(id: str, event: str, code: int) -> None:
    """When `event` fires on `id`, call web_event(code). During that call the
    event_* functions describe the event."""
    "js: web_listen"
    return None


def listen_window(event, code):
    listen("window", event, code)


def event_type() -> str:
    "js: web_event_type"
    return ""


def event_target() -> str:
    """The id of the element the event came from."""
    "js: web_event_target"
    return ""


def event_value() -> str:
    """The value of the <input> the event came from."""
    "js: web_event_value"
    return ""


def event_x() -> float:
    """Position of the mouse (or the first touch) relative to the element."""
    "js: web_event_x"
    return 0.0


def event_y() -> float:
    "js: web_event_y"
    return 0.0


def _event_client(axis: int) -> float:
    "js: web_event_client"
    return 0.0


def event_client_x():
    return _event_client(0)


def event_client_y():
    return _event_client(1)


def _event_movement(axis: int) -> float:
    "js: web_event_movement"
    return 0.0


def movement_x():
    return _event_movement(0)


def movement_y():
    return _event_movement(1)


def event_button() -> int:
    "js: web_event_button"
    return 0


def event_buttons() -> int:
    "js: web_event_buttons"
    return 0


def _event_wheel(axis: int) -> float:
    "js: web_event_wheel"
    return 0.0


def wheel_x():
    """Wheel movement, in pixels."""
    return _event_wheel(0)


def wheel_y():
    return _event_wheel(1)


def event_key() -> str:
    """La tecla: "a", "Enter", "ArrowLeft", " "..."""
    "js: web_event_key"
    return ""


def event_code() -> str:
    """The physical key: "KeyA", "Space", "ArrowLeft"..."""
    "js: web_event_code"
    return ""


def event_key_code() -> int:
    "js: web_event_key_code"
    return 0


def _event_mods() -> int:
    "js: web_event_mods"
    return 0


def shift():
    return (_event_mods() & 1) != 0


def ctrl():
    return (_event_mods() & 2) != 0


def alt():
    return (_event_mods() & 4) != 0


def meta():
    return (_event_mods() & 8) != 0


def event_repeat() -> bool:
    "js: web_event_repeat"
    return False


def touch_count() -> int:
    "js: web_event_touches"
    return 0


def _event_touch(i: int, axis: int) -> float:
    "js: web_event_touch"
    return 0.0


def touch_x(i):
    return _event_touch(i, 0)


def touch_y(i):
    return _event_touch(i, 1)


def touch_id(i: int) -> int:
    "js: web_event_touch_id"
    return -1


def prevent_default() -> None:
    "js: web_prevent_default"
    return None


def stop_propagation() -> None:
    "js: web_stop_propagation"
    return None


# ── frames and timers ──────────────────────────────────

def request_frames() -> None:
    """Ask the browser to call web_frame(t) every frame."""
    "js: web_request_frames"
    return None


def cancel_frames() -> None:
    "js: web_cancel_frames"
    return None


def set_timeout(ms: float, code: int) -> int:
    """Call web_event(code) once, in `ms` milliseconds."""
    "js: web_set_timeout"
    return 0


def set_interval(ms: float, code: int) -> int:
    """Call web_event(code) every `ms` milliseconds."""
    "js: web_set_interval"
    return 0


def clear_timer(timer: int) -> None:
    "js: web_clear_timer"
    return None


# ── local storage (localStorage) ──────────────────────

_store: dict[str, str] = {}


def _storage_get(key: str) -> str:
    "js: web_storage_get"
    return _store.get(key, "")


def storage_has(key: str) -> bool:
    "js: web_storage_has"
    return key in _store


def storage_get(key, default=""):
    if storage_has(key):
        return _storage_get(key)
    return default


def storage_set(key: str, value: str) -> None:
    "js: web_storage_set"
    _store[key] = value


def storage_remove(key: str) -> None:
    "js: web_storage_remove"
    if key in _store:
        del _store[key]


def storage_clear() -> None:
    "js: web_storage_clear"
    _store.clear()


# ── network ───────────────────────────────────────────────

def _fetch(url: str, method: str, body: str, headers: str, code: int) -> int:
    "js: web_fetch"
    return 0


def fetch(url, code, method="GET", body="", headers=""):
    """Request `url` without blocking. When it finishes, web_event(code) is
    called; then fetch_status(r) is the HTTP status (-1 if the network failed)
    and fetch_text(r) or fetch_bytes(r) the body. `headers` is one
    "Name: value" per line. Release the response with free(r)."""
    return _fetch(url, method, body, headers, code)


def fetch_status(r: int) -> int:
    "js: web_fetch_status"
    return -1


def fetch_text(r: int) -> str:
    "js: web_fetch_text"
    return ""


def _fetch_size(r: int) -> int:
    "js: web_fetch_size"
    return 0


def _fetch_bytes(r: int, buf: bytearray, n: int) -> None:
    "js: web_fetch_bytes"
    return None


def fetch_bytes(r):
    n = _fetch_size(r)
    buf = bytearray(n)
    _fetch_bytes(r, buf, n)
    return buf


def free(handle: int) -> None:
    """Release a browser object (a response, a socket, an image...)."""
    "js: web_free"
    return None


def ws_open(url: str, code: int) -> int:
    """Open a WebSocket. web_event(code) is called when it connects, for each
    message, and when it closes."""
    "js: web_ws_open"
    return 0


def ws_state(ws: int) -> int:
    """0 conectando, 1 abierto, 2 cerrando, 3 cerrado."""
    "js: web_ws_state"
    return 3


def ws_pending(ws: int) -> int:
    "js: web_ws_pending"
    return 0


def ws_recv(ws: int) -> str:
    "js: web_ws_recv"
    return ""


def ws_send(ws: int, msg: str) -> None:
    "js: web_ws_send"
    return None


def ws_close(ws: int) -> None:
    "js: web_ws_close"
    return None


# ── canvas 2D ───────────────────────────────────────────

def canvas(id: str) -> int:
    """The 2D context of the <canvas id=...> (0 if there is none)."""
    "js: web_canvas"
    return 1


def _canvas_size(c: int, which: int) -> float:
    "js: web_canvas_size"
    return 0.0


def canvas_width(c):
    return _canvas_size(c, 0)


def canvas_height(c):
    return _canvas_size(c, 1)


def set_canvas_size(c: int, w: int, h: int) -> None:
    "js: web_set_canvas_size"
    return None


def _fill_style(c: int, r: int, g: int, b: int, a: int) -> None:
    "js: web_fill_style"
    return None


def fill_style(c, r, g, b, a=255):
    _fill_style(c, r, g, b, a)


def _stroke_style(c: int, r: int, g: int, b: int, a: int) -> None:
    "js: web_stroke_style"
    return None


def stroke_style(c, r, g, b, a=255):
    _stroke_style(c, r, g, b, a)


def fill_css(c: int, css: str) -> None:
    """Any CSS colour: "#ff8800", "hsl(200 50% 40%)"."""
    "js: web_fill_css"
    return None


def stroke_css(c: int, css: str) -> None:
    "js: web_stroke_css"
    return None


def line_width(c: int, w: float) -> None:
    "js: web_line_width"
    return None


def line_cap(c: int, cap: str) -> None:
    "js: web_line_cap"
    return None


def line_join(c: int, join: str) -> None:
    "js: web_line_join"
    return None


def global_alpha(c: int, a: float) -> None:
    "js: web_global_alpha"
    return None


def composite(c: int, op: str) -> None:
    "js: web_composite"
    return None


def shadow(c: int, blur: float, r: int, g: int, b: int, a: int, dx: float, dy: float) -> None:
    "js: web_shadow"
    return None


def image_smoothing(c: int, on: bool) -> None:
    "js: web_image_smoothing"
    return None


def fill_rect(c: int, x: float, y: float, w: float, h: float) -> None:
    "js: web_fill_rect"
    return None


def stroke_rect(c: int, x: float, y: float, w: float, h: float) -> None:
    "js: web_stroke_rect"
    return None


def clear_rect(c: int, x: float, y: float, w: float, h: float) -> None:
    "js: web_clear_rect"
    return None


def clear(c: int) -> None:
    "js: web_clear"
    return None


def fill_circle(c: int, x: float, y: float, r: float) -> None:
    "js: web_fill_circle"
    return None


def stroke_circle(c: int, x: float, y: float, r: float) -> None:
    "js: web_stroke_circle"
    return None


def line(c: int, x1: float, y1: float, x2: float, y2: float, width: float) -> None:
    "js: web_line"
    return None


def begin_path(c: int) -> None:
    "js: web_begin_path"
    return None


def close_path(c: int) -> None:
    "js: web_close_path"
    return None


def move_to(c: int, x: float, y: float) -> None:
    "js: web_move_to"
    return None


def line_to(c: int, x: float, y: float) -> None:
    "js: web_line_to"
    return None


def arc(c: int, x: float, y: float, r: float, start: float, end: float, ccw: bool) -> None:
    "js: web_arc"
    return None


def ellipse(c: int, x: float, y: float, rx: float, ry: float, rotation: float, start: float, end: float) -> None:
    "js: web_ellipse"
    return None


def quad_to(c: int, cx: float, cy: float, x: float, y: float) -> None:
    "js: web_quad_to"
    return None


def bezier_to(c: int, c1x: float, c1y: float, c2x: float, c2y: float, x: float, y: float) -> None:
    "js: web_bezier_to"
    return None


def rect_path(c: int, x: float, y: float, w: float, h: float) -> None:
    "js: web_path_rect"
    return None


def round_rect(c: int, x: float, y: float, w: float, h: float, r: float) -> None:
    """Start a path with a rounded rectangle (then fill or stroke)."""
    "js: web_round_rect"
    return None


def fill(c: int) -> None:
    "js: web_fill"
    return None


def stroke(c: int) -> None:
    "js: web_stroke"
    return None


def clip(c: int) -> None:
    "js: web_clip"
    return None


def save(c: int) -> None:
    "js: web_save"
    return None


def restore(c: int) -> None:
    "js: web_restore"
    return None


def translate(c: int, x: float, y: float) -> None:
    "js: web_translate"
    return None


def rotate(c: int, angle: float) -> None:
    "js: web_rotate"
    return None


def scale(c: int, x: float, y: float) -> None:
    "js: web_scale"
    return None


def set_transform(c: int, a: float, b: float, cc: float, d: float, e: float, f: float) -> None:
    "js: web_set_transform"
    return None


def font(c: int, spec: str) -> None:
    "js: web_font"
    return None


def text_align(c: int, align: str) -> None:
    "js: web_text_align"
    return None


def text_baseline(c: int, baseline: str) -> None:
    "js: web_text_baseline"
    return None


def fill_text(c: int, text: str, x: float, y: float) -> None:
    "js: web_fill_text"
    return None


def stroke_text(c: int, text: str, x: float, y: float) -> None:
    "js: web_stroke_text"
    return None


def measure_text(c: int, text: str) -> float:
    "js: web_measure_text"
    return 0.0


# In batches: thousands of shapes with a single call to the browser.

def _fill_rects(c: int, data: list[float], n: int) -> None:
    "js: web_fill_rects"
    return None


def fill_rects(c, data):
    """`data` = [x, y, w, h, x, y, w, h, ...] with the current fill colour."""
    _fill_rects(c, data, len(data))


def _fill_circles(c: int, data: list[float], n: int) -> None:
    "js: web_fill_circles"
    return None


def fill_circles(c, data):
    """`data` = [x, y, r, x, y, r, ...]."""
    _fill_circles(c, data, len(data))


def _lines(c: int, data: list[float], n: int) -> None:
    "js: web_lines"
    return None


def lines(c, data):
    """`data` = [x1, y1, x2, y2, ...] with the current stroke."""
    _lines(c, data, len(data))


def _polyline(c: int, data: list[float], n: int, close: bool, filled: bool) -> None:
    "js: web_polyline"
    return None


def polyline(c, points, close=False):
    """`points` = [x, y, x, y, ...], stroked."""
    _polyline(c, points, len(points), close, False)


def polygon(c, points):
    """`points` = [x, y, x, y, ...], filled."""
    _polyline(c, points, len(points), True, True)


def put_pixels(c: int, pixels: bytearray, x: int, y: int, w: int, h: int) -> None:
    """Copy `pixels` (RGBA, w*h*4 bytes) to the canvas at (x, y)."""
    "js: web_put_pixels"
    return None


def _get_pixels(c: int, pixels: bytearray, x: int, y: int, w: int, h: int) -> None:
    "js: web_get_pixels"
    return None


def get_pixels(c, x, y, w, h):
    buf = bytearray(w * h * 4)
    _get_pixels(c, buf, x, y, w, h)
    return buf


def load_image(url: str) -> int:
    """Start loading an image; image_ready() tells when it can be drawn."""
    "js: web_load_image"
    return 0


def image_ready(img: int) -> bool:
    "js: web_image_ready"
    return False


def _image_size(img: int, which: int) -> float:
    "js: web_image_size"
    return 0.0


def image_width(img):
    return _image_size(img, 0)


def image_height(img):
    return _image_size(img, 1)


def draw_image(c: int, img: int, x: float, y: float, w: float, h: float) -> None:
    """Draw an image from load_image() or a canvas from offscreen()."""
    "js: web_draw_image"
    return None


def draw_image_part(c: int, img: int, sx: float, sy: float, sw: float, sh: float,
                    x: float, y: float, w: float, h: float) -> None:
    "js: web_draw_image_part"
    return None


def offscreen(w: int, h: int) -> int:
    """A 2D canvas outside the page, to draw on and then draw_image()."""
    "js: web_offscreen"
    return 0
