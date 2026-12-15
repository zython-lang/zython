"""
lumo.html — the bridge to the litehtml engine.

The C++ shim hands over a list of draw commands in flat memory. That memory is
read here at explicit offsets rather than through a mirror structure, so the
field layout never has to match C's by assumption. The offsets come from the
`lh_cmd` structure in `shim/lumo_html.h`.

Each command is copied whole with `memcpy` into a `bytearray` and decoded
here. Copying 160 bytes at once is also cheaper than twenty calls into C to
read field by field.
"""

import lumo.sdl as sdl

# ── command kinds (must match lumo_html.h) ──
CMD_RECT = 0
CMD_LINEAR = 1
CMD_RADIAL = 2
CMD_CONIC = 3
CMD_TEXT = 4
CMD_BORDERS = 5
CMD_IMAGE = 6
CMD_CLIP_PUSH = 7
CMD_CLIP_POP = 8
CMD_MARKER = 9

CMD_STRIDE = 160
STOP_STRIDE = 8

# offsets inside lh_cmd
O_KIND = 0
O_X = 4
O_Y = 8
O_W = 12
O_H = 16
O_RTL_X = 20
O_RTR_X = 28
O_RBR_X = 36
O_RBL_X = 44
O_R = 52
O_GX1 = 56
O_GY1 = 60
O_GX2 = 64
O_GY2 = 68
O_GRAD_R1 = 72
O_GRAD_R2 = 76
O_GRAD_ANGLE = 80
O_STOP_FIRST = 84
O_STOP_COUNT = 88
O_TEXT_OFF = 92
O_TEXT_LEN = 96
O_FONT_ID = 100
O_BW_T = 104
O_BW_R = 108
O_BW_B = 112
O_BW_L = 116
O_BC = 120
O_IMAGE_ID = 152
O_EL_ID = 156

FONT_INFO_SIZE = 28


# ── reading raw memory ────────────────────────────────
def read_at(addr, n):
    """The `n` bytes at `addr`, copied into a bytearray."""
    b = bytearray(n)
    if addr != 0 and n > 0:
        sdl.c_memcpy_in(b, addr, n)
    return b


def read_into(b, addr, n):
    """Like `read_at`, but into an existing bytearray.

    The command reader is called once per draw command per frame: at sixty
    frames per second, a new bytearray each time would be the largest memory
    churn of all the painting.
    """
    if addr != 0 and n > 0:
        sdl.c_memcpy_in(b, addr, n)


def rd_i32(b, off):
    """A signed 32-bit integer."""
    v = sdl.read_u32(b, off)
    if v >= 2147483648:
        return v - 4294967296
    return v


# One read buffer per requested length. A document's labels repeat frame after
# frame, so in steady state this allocates nothing: the only thing left per
# piece of text is the string returned.
_RD_BUFS: dict[int, bytearray] = {}


def rd_str(addr, n):
    """Text of known length, not necessarily NUL-terminated."""
    if addr == 0 or n <= 0:
        return ""
    if n in _RD_BUFS:
        b = _RD_BUFS[n]
    else:
        b = bytearray(n)
        _RD_BUFS[n] = b
    read_into(b, addr, n)
    return sdl.utf8_str(b, n)


def rd_cstr(addr):
    return sdl.read_cstring_at(addr)


def bytes_cstr(b):
    """The text at the start of a bytearray, up to the NUL."""
    n = 0
    while n < len(b) and b[n] != 0:
        n = n + 1
    return sdl.utf8_str(b, n)


# ── a draw command ────────────────────────────────────
class Cmd:
    """A command already copied from the engine's buffer."""

    def __init__(self, b):
        self.b = b

    def kind(self):
        return rd_i32(self.b, O_KIND)

    def x(self):
        return sdl.read_f32(self.b, O_X)

    def y(self):
        return sdl.read_f32(self.b, O_Y)

    def w(self):
        return sdl.read_f32(self.b, O_W)

    def h(self):
        return sdl.read_f32(self.b, O_H)

    def radius(self, corner):
        """0=top-left, 1=top-right, 2=bottom-right, 3=bottom-left (x radius)."""
        offs = O_RTL_X
        if corner == 1:
            offs = O_RTR_X
        elif corner == 2:
            offs = O_RBR_X
        elif corner == 3:
            offs = O_RBL_X
        return sdl.read_f32(self.b, offs)

    def col_r(self):
        return self.b[O_R]

    def col_g(self):
        return self.b[O_R + 1]

    def col_b(self):
        return self.b[O_R + 2]

    def col_a(self):
        return self.b[O_R + 3]

    def gx1(self):
        return sdl.read_f32(self.b, O_GX1)

    def gy1(self):
        return sdl.read_f32(self.b, O_GY1)

    def gx2(self):
        return sdl.read_f32(self.b, O_GX2)

    def gy2(self):
        return sdl.read_f32(self.b, O_GY2)

    def grad_r1(self):
        return sdl.read_f32(self.b, O_GRAD_R1)

    def grad_r2(self):
        return sdl.read_f32(self.b, O_GRAD_R2)

    def grad_angle(self):
        return sdl.read_f32(self.b, O_GRAD_ANGLE)

    def stop_first(self):
        return rd_i32(self.b, O_STOP_FIRST)

    def stop_count(self):
        return rd_i32(self.b, O_STOP_COUNT)

    def text_off(self):
        return rd_i32(self.b, O_TEXT_OFF)

    def text_len(self):
        return rd_i32(self.b, O_TEXT_LEN)

    def font_id(self):
        return rd_i32(self.b, O_FONT_ID)

    def border_w(self, side):
        """0=top, 1=right, 2=bottom, 3=left."""
        return sdl.read_f32(self.b, O_BW_T + side * 4)

    def border_col(self, side, channel):
        return self.b[O_BC + side * 4 + channel]

    def image_id(self):
        return rd_i32(self.b, O_IMAGE_ID)

    def el_id(self):
        return rd_i32(self.b, O_EL_ID)


class Stop:
    def __init__(self, offset, r, g, b, a):
        self.offset = offset
        self.r = r
        self.g = g
        self.b = b
        self.a = a

    def set(self, offset, r, g, b, a):
        self.offset = offset
        self.r = r
        self.g = g
        self.b = b
        self.a = a


class FontInfo:
    def __init__(self, face, size, bold, italic, underline, strike, spacing):
        self.face = face
        self.size = size
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.spacing = spacing   # letter-spacing in px, after each character

    def set(self, face, size, bold, italic, underline, strike, spacing):
        self.face = face
        self.size = size
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.spacing = spacing


# ── shim bindings ──────────────────────────────────────
def lh_create() -> i64:
    "extern: lh_create"
    return 0


def lh_destroy(ctx: i64) -> None:
    "extern: lh_destroy"
    return None


def lh_add_font(ctx: i64, fam: str, rg: str, bd: str, it: str,
                bi: str) -> i32:
    "extern: lh_add_font"
    return 0


def lh_add_fallback_font(ctx: i64, face: i32) -> None:
    "extern: lh_add_fallback_font"
    return None


def lh_set_scale(ctx: i64, scale: f32) -> None:
    "extern: lh_set_scale"
    return None


def lh_set_default_font(ctx: i64, fam: str, size_px: f32) -> None:
    "extern: lh_set_default_font"
    return None


def lh_load(ctx: i64, html: str, css: str) -> None:
    "extern: lh_load"
    return None


def lh_render(ctx: i64, w: f32, h: f32) -> f32:
    "extern: lh_render"
    return 0.0


def lh_content_height(ctx: i64) -> f32:
    "extern: lh_content_height"
    return 0.0


def lh_draw(ctx: i64, scroll_y: f32) -> None:
    "extern: lh_draw"
    return None


def lh_cmd_count(ctx: i64) -> i32:
    "extern: lh_cmd_count"
    return 0


def lh_cmds(ctx: i64) -> i64:
    "extern: lh_cmds"
    return 0


def lh_stops(ctx: i64) -> i64:
    "extern: lh_stops"
    return 0


def lh_text_buf(ctx: i64) -> i64:
    "extern: lh_text_buf"
    return 0


def lh_font_at_into(ctx: i64, id: i32, out: bytearray) -> None:
    "extern: lh_font_at_into"
    return None


def lh_mouse_move(ctx: i64, x: f32, y: f32) -> i32:
    "extern: lh_mouse_move"
    return 0


def lh_mouse_down(ctx: i64, x: f32, y: f32) -> i32:
    "extern: lh_mouse_down"
    return 0


def lh_mouse_up(ctx: i64, x: f32, y: f32) -> i32:
    "extern: lh_mouse_up"
    return 0


def lh_mouse_leave(ctx: i64) -> i32:
    "extern: lh_mouse_leave"
    return 0


def lh_last_click(ctx: i64) -> i64:
    "extern: lh_last_click"
    return 0


def lh_last_href(ctx: i64) -> i64:
    "extern: lh_last_href"
    return 0


def lh_cursor(ctx: i64) -> i64:
    "extern: lh_cursor"
    return 0


def lh_action_at(ctx: i64, x: f32, y: f32) -> i64:
    "extern: lh_action_at"
    return 0


def lh_hover_id(ctx: i64) -> i64:
    "extern: lh_hover_id"
    return 0


def lh_element_rect(ctx: i64, sel: str, px: ptr, py: ptr, pw: ptr,
                    ph: ptr) -> i32:
    "extern: lh_element_rect"
    return 0


def lh_element_doc_rect(ctx: i64, sel: str, px: ptr, py: ptr, pw: ptr,
                        ph: ptr) -> i32:
    "extern: lh_element_doc_rect"
    return 0


def lh_element_parent(ctx: i64, idx: i32) -> i32:
    "extern: lh_element_parent"
    return 0


def lh_set_layout_style(ctx: i64, idx: i32, decls: str) -> i32:
    "extern: lh_set_layout_style"
    return 0


def lh_flush_layout_styles(ctx: i64) -> i32:
    "extern: lh_flush_layout_styles"
    return 0


def lh_select(ctx: i64, sel: str, out: list[i32], cap: i32) -> i32:
    "extern: lh_select"
    return 0


def lh_focusables(ctx: i64, out: list[i32], cap: i32) -> i32:
    "extern: lh_focusables"
    return 0


def lh_element_action(ctx: i64, idx: i32) -> i64:
    "extern: lh_element_action"
    return 0


def lh_elements_at(ctx: i64, x: f32, y: f32, out: list[i32], cap: i32) -> i32:
    "extern: lh_elements_at"
    return 0


def lh_element_count(ctx: i64) -> i32:
    "extern: lh_element_count"
    return 0


def lh_scroll_y(ctx: i64) -> f32:
    "extern: lh_scroll_y"
    return 0.0


def lh_a11y_role(ctx: i64, idx: i32) -> i64:
    "extern: lh_a11y_role"
    return 0


def lh_a11y_name(ctx: i64, idx: i32) -> i64:
    "extern: lh_a11y_name"
    return 0


def lh_set_prefs(ctx: i64, reduced: i32, dark: i32) -> None:
    "extern: lh_set_prefs"
    return None


def lh_sticky_info(ctx: i64, idx: i32, ptop: ptr) -> i32:
    "extern: lh_sticky_info"
    return 0


def lh_scroll_info(ctx: i64, idx: i32, pch: ptr, pbh: ptr, pcw: ptr,
                   pbw: ptr) -> i32:
    "extern: lh_scroll_info"
    return 0


def lh_pseudo_of(ctx: i64, idx: i32, kind: i32) -> i32:
    "extern: lh_pseudo_of"
    return 0


def lh_element_id_of(ctx: i64, idx: i32) -> i64:
    "extern: lh_element_id_of"
    return 0


def lh_element_path(ctx: i64, idx: i32) -> i64:
    "extern: lh_element_path"
    return 0


def lh_element_style(ctx: i64, idx: i32) -> i64:
    "extern: lh_element_style"
    return 0


def lh_element_index(ctx: i64, id: str) -> i32:
    "extern: lh_element_index"
    return 0


def lh_element_box(ctx: i64, idx: i32, px: ptr, py: ptr, pw: ptr,
                   ph: ptr) -> i32:
    "extern: lh_element_box"
    return 0


def lh_register_image(ctx: i64, url: str, w: i32, h: i32, id: i32) -> None:
    "extern: lh_register_image"
    return None


def lh_pending_image_count(ctx: i64) -> i32:
    "extern: lh_pending_image_count"
    return 0


def lh_pending_image(ctx: i64, i: i32) -> i64:
    "extern: lh_pending_image"
    return 0


def lh_decode_image(path: str, pw: ptr, ph: ptr) -> i64:
    "extern: lh_decode_image"
    return 0


def lh_rasterize_svg(path: str, scale: f32, req_w: i32, req_h: i32, pw: ptr,
                     ph: ptr) -> i64:
    "extern: lh_rasterize_svg"
    return 0


def lh_rasterize_svg_data(data: str, scale: f32, req_w: i32, req_h: i32,
                          pw: ptr, ph: ptr) -> i64:
    "extern: lh_rasterize_svg_data"
    return 0


def lh_job_start(kind: i32, payload: str, workers: i32) -> i32:
    "extern: lh_job_start"
    return 0


def lh_job_ready() -> i32:
    "extern: lh_job_ready"
    return 0


def lh_job_result_size() -> i32:
    "extern: lh_job_result_size"
    return 0


def lh_job_take(pkind: ptr, out: bytearray, cap: i32) -> i32:
    "extern: lh_job_take"
    return 0


def lh_job_result(id: i32, text: str) -> None:
    "extern: lh_job_result"
    return None


def lh_job_stop() -> None:
    "extern: lh_job_stop"
    return None


def lh_loader_request(path: str, scale: f32) -> None:
    "extern: lh_loader_request"
    return None


def lh_loader_ready() -> i32:
    "extern: lh_loader_ready"
    return 0


def lh_loader_take(out: bytearray, cap: i32, pw: ptr, ph: ptr,
                   psvg: ptr) -> i64:
    "extern: lh_loader_take"
    return 0


def lh_loader_stop() -> None:
    "extern: lh_loader_stop"
    return None


def lh_free_image(pixels: i64) -> None:
    "extern: lh_free_image"
    return None


def lh_clear_pending_images(ctx: i64) -> None:
    "extern: lh_clear_pending_images"
    return None


def job_result(id, text):
    """Posts a background job's result, from the worker thread.

    A plain function rather than a method because the worker has no document:
    it only knows the id it was called with. The C side copies the text, so
    nothing here has to survive the trip back.
    """
    lh_job_result(id, text)


# ── the document──────────────────────────────────────
class Document:
    """A live HTML+CSS document: parses, lays out and emits draw commands."""

    def __init__(self):
        # The handle comes back as a Python int: the native `i64` is the C
        # type, and leaving it as is would spread that width to everything
        # that touches it.
        self.ctx = int(lh_create())
        self.cmds_at = 0
        self.stops_at = 0
        self.text_at = 0
        self.count = 0
        # Reused readers. Each is refilled in place and the same object is
        # always returned: callers consume one before asking for the next, so
        # a new one per draw command is not needed.
        self._cmd = Cmd(bytearray(CMD_STRIDE))
        self._stop = Stop(0.0, 0, 0, 0, 0)
        self._stop_b = bytearray(STOP_STRIDE)
        self._fi = FontInfo(0, 0.0, False, False, False, False, 0.0)
        self._fi_b = bytearray(FONT_INFO_SIZE)
        # Output buffer of the selector matcher. It is queried once per rule
        # on every document reload; a new 256-integer list per query would
        # take more memory than the whole document with an ordinary sheet.
        # Reused shim output boxes. The functions that use them are all
        # leaves —they ask the engine for a rectangle and return numbers—, so
        # two are never live at once, and `compose` queries every element's
        # box on every frame.
        self._box0 = sdl.CBoxF()
        self._box1 = sdl.CBoxF()
        self._box2 = sdl.CBoxF()
        self._box3 = sdl.CBoxF()
        self._hit_buf: list[i32] = []
        for _ in range(64):
            self._hit_buf.append(0)
        self._hit_out: list[int] = []
        self._sel_buf: list[i32] = []
        for _ in range(256):
            self._sel_buf.append(0)

    def close(self):
        if self.ctx != 0:
            lh_destroy(self.ctx)
            self.ctx = 0

    def add_font(self, family, regular, bold="", italic="", bold_italic=""):
        return int(lh_add_font(self.ctx, family, regular, bold, italic, bold_italic))

    def add_fallback_font(self, face):
        """Adds a face to the glyph fallback chain, by the index `add_font`
        returned. When the family the CSS asked for has no glyph for a
        character, the fallbacks are tried in registration order."""
        lh_add_fallback_font(self.ctx, face)

    def set_scale(self, scale):
        """Tells the engine the resolution it will be rasterized at."""
        lh_set_scale(self.ctx, scale)

    def set_default_font(self, family, size_px):
        lh_set_default_font(self.ctx, family, size_px)

    def load(self, html, css):
        """Parses the HTML and applies the style sheet."""
        lh_load(self.ctx, html, css)

    def render(self, width, height):
        """Lays out for a given viewport. Returns the document height."""
        return float(lh_render(self.ctx, width, height))

    def content_height(self):
        return float(lh_content_height(self.ctx))

    def build(self, scroll_y):
        """Builds the list of draw commands."""
        lh_draw(self.ctx, scroll_y)
        self.count = int(lh_cmd_count(self.ctx))
        self.cmds_at = int(lh_cmds(self.ctx))
        self.stops_at = int(lh_stops(self.ctx))
        self.text_at = int(lh_text_buf(self.ctx))

    def cmd(self, i):
        """Command `i`. **The same object is reused** on every call: read it
        before asking for the next one."""
        read_into(self._cmd.b, self.cmds_at + i * CMD_STRIDE, CMD_STRIDE)
        return self._cmd

    def stop(self, i):
        """Gradient stop `i`, also on a reused object."""
        b = self._stop_b
        read_into(b, self.stops_at + i * STOP_STRIDE, STOP_STRIDE)
        self._stop.set(sdl.read_f32(b, 0), b[4], b[5], b[6], b[7])
        return self._stop

    def text_of(self, c):
        return rd_str(self.text_at + c.text_off(), c.text_len())

    def font_info(self, id):
        """`lh_font_at` fills a 28-byte structure through an output pointer, so
        the struct-passing ABI does not matter."""
        b = self._fi_b
        lh_font_at_into(self.ctx, id, b)
        self._fi.set(rd_i32(b, 0), sdl.read_f32(b, 4),
                     rd_i32(b, 8) != 0, rd_i32(b, 12) != 0,
                     rd_i32(b, 16) != 0, rd_i32(b, 20) != 0,
                     sdl.read_f32(b, 24))
        return self._fi

    # ── events ──────────────────────────────────────────
    def mouse_move(self, x, y):
        return lh_mouse_move(self.ctx, x, y) != 0

    def mouse_down(self, x, y):
        return lh_mouse_down(self.ctx, x, y) != 0

    def mouse_up(self, x, y):
        return lh_mouse_up(self.ctx, x, y) != 0

    def mouse_leave(self):
        return lh_mouse_leave(self.ctx) != 0

    def last_click(self):
        return rd_cstr(lh_last_click(self.ctx))

    def last_href(self):
        return rd_cstr(lh_last_href(self.ctx))

    def cursor(self):
        return rd_cstr(lh_cursor(self.ctx))

    def action_at(self, x, y):
        """The action of the element under a point, independent of engine state."""
        return rd_cstr(lh_action_at(self.ctx, x, y))

    def hover_id(self):
        return rd_cstr(lh_hover_id(self.ctx))

    # ── DOM queries ─────────────────────────────────────
    def element_rect(self, selector):
        """The element's rectangle in **viewport** coordinates.

        The equivalent of `getBoundingClientRect()`: if the page is scrolled,
        the returned `y` already has the scroll subtracted. To compute where to
        scroll to, use `element_doc_rect`.
        """
        x = self._box0
        x.v = 0.0
        y = self._box1
        y.v = 0.0
        w = self._box2
        w.v = 0.0
        h = self._box3
        h.v = 0.0
        ok = lh_element_rect(self.ctx, selector, x, y, w, h)
        return ok != 0, float(x.v), float(y.v), float(w.v), float(h.v)

    def element_doc_rect(self, selector):
        """The element's rectangle in **document** coordinates.

        The equivalent of `offsetTop`: independent of the scroll, which is what
        you want when computing where to go.
        """
        x = self._box0
        x.v = 0.0
        y = self._box1
        y.v = 0.0
        w = self._box2
        w.v = 0.0
        h = self._box3
        h.v = 0.0
        ok = lh_element_doc_rect(self.ctx, selector, x, y, w, h)
        return ok != 0, float(x.v), float(y.v), float(w.v), float(h.v)

    def element_parent(self, idx):
        """The element containing it in the DOM (-1 at the root)."""
        return int(lh_element_parent(self.ctx, idx))

    def set_layout_style(self, idx, decls):
        """An animated declaration that **changes the layout**
        (`letter-spacing`...).

        It cannot be resolved at paint time: it changes the text's width and so
        everything after it, so it goes back to litehtml before measuring.
        Returns True when the value changed and the layout must be redone.
        """
        return lh_set_layout_style(self.ctx, idx, decls) != 0

    def flush_layout_styles(self):
        """Applies the pending declarations. True if layout must be measured again."""
        return lh_flush_layout_styles(self.ctx) != 0

    def select(self, sel):
        """Indices of the elements a selector matches."""
        out: list[int] = []
        self.select_into(out, sel)
        return out

    def select_into(self, out, sel):
        """Like `select`, but into an existing list."""
        out.clear()
        buf = self._sel_buf
        n = int(lh_select(self.ctx, sel, buf, 256))
        for i in range(n):
            out.append(int(buf[i]))
        return out

    def focusables(self):
        """Elements that can take keyboard focus, in document order.

        The rule is the web's: an explicit `tabindex` of zero or more, a tag
        that is focusable by itself (`button`, `input`, `textarea`, `select`,
        `a` with `href`), or anything with a `data-action`, which is how an
        interactive element is written in lumo. `tabindex="-1"` opts out.

        Only elements with an `id` are listed: focus is addressed by id, so one
        without it could not be reached.
        """
        buf: list[i32] = []
        for _ in range(512):
            buf.append(0)
        n = int(lh_focusables(self.ctx, buf, 512))
        out = []
        for i in range(n):
            out.append(int(buf[i]))
        return out

    def element_action(self, idx):
        """An element's `data-action`, or its `id` if it has none."""
        return rd_cstr(lh_element_action(self.ctx, idx))

    def elements_at(self, x, y):
        """The chain of elements under a point, from innermost to outermost.

        On reused lists: this is asked once per frame to know what is under the
        pointer, and the caller consumes it before asking again.
        """
        buf = self._hit_buf
        n = int(lh_elements_at(self.ctx, x, y, buf, 64))
        out = self._hit_out
        out.clear()
        for i in range(n):
            out.append(int(buf[i]))
        return out

    def element_count(self):
        """How many elements the document has."""
        return int(lh_element_count(self.ctx))

    def element_doc_rect_idx(self, idx):
        """An element's box by index, in **document** coordinates."""
        ok, x, y, w, h = self.element_box(idx)
        return ok, x, y + self.scroll_now(), w, h

    def scroll_now(self):
        return float(lh_scroll_y(self.ctx))

    def a11y_role(self, idx):
        """The element's accessible role (`button`, `link`, `heading`...)."""
        return rd_cstr(lh_a11y_role(self.ctx, idx))

    def a11y_name(self, idx):
        """Accessible name: `aria-label`, `alt`, `title` or its text."""
        return rd_cstr(lh_a11y_name(self.ctx, idx))

    def set_prefs(self, reduced_motion, dark_theme):
        """Preferences the CSS can query with `@media`."""
        lh_set_prefs(self.ctx, 1 if reduced_motion else 0,
                     1 if dark_theme else 0)

    def sticky_info(self, idx):
        """Is it `position: sticky`? And at what offset does it stick."""
        top = self._box0
        top.v = 0.0
        r = lh_sticky_info(self.ctx, idx, top)
        return r != 0, float(top.v)

    def scroll_info(self, idx):
        """Does the element scroll on its own? And how much content it has.

        Returns (scrolls, content height, box height, content width, box
        width). That is what a panel, a list or a table needs to scroll by
        itself on both axes, like any `overflow: auto` on the web.
        """
        ch = self._box0
        ch.v = 0.0
        bh = self._box1
        bh.v = 0.0
        cw = self._box2
        cw.v = 0.0
        bw = self._box3
        bw.v = 0.0
        r = lh_scroll_info(self.ctx, idx, ch, bh, cw, bw)
        return r != 0, float(ch.v), float(bh.v), float(cw.v), float(bw.v)

    def pseudo_of(self, idx, kind):
        """An element's `::before` (kind 0) or `::after` (kind 1), or -1.

        Pseudo-elements are not in the HTML: the cascade creates them when a
        rule gives them `content`. Even so they have their own index and box,
        and animate like any other element.
        """
        return int(lh_pseudo_of(self.ctx, idx, kind))

    def element_id(self, idx):
        """The element's `id` attribute, or an empty string."""
        return rd_cstr(lh_element_id_of(self.ctx, idx))

    def element_path(self, idx):
        """An element's structural path ("/0/2/1").

        The identity of an element without an `id`: it survives a rebuild that
        inserts or removes nodes elsewhere in the document, which an index does
        not. Transition state is keyed by it, so opening a drop-down does not
        make every element after it animate from a value that belonged to
        another.
        """
        return rd_cstr(lh_element_path(self.ctx, idx))

    def element_style(self, idx):
        """An element's raw `style` attribute, by index."""
        return rd_cstr(lh_element_style(self.ctx, idx))

    def element_index(self, id):
        return int(lh_element_index(self.ctx, id))

    def element_box(self, idx):
        x = self._box0
        x.v = 0.0
        y = self._box1
        y.v = 0.0
        w = self._box2
        w.v = 0.0
        h = self._box3
        h.v = 0.0
        ok = lh_element_box(self.ctx, idx, x, y, w, h)
        return ok != 0, float(x.v), float(y.v), float(w.v), float(h.v)

    def register_image(self, url, w, h, id):
        lh_register_image(self.ctx, url, w, h, id)

    def pending_images(self):
        out = []
        n = int(lh_pending_image_count(self.ctx))
        for i in range(n):
            out.append(rd_cstr(lh_pending_image(self.ctx, i)))
        return out

    def decode_image(self, path):
        """Decodes a file to RGBA. Returns (pixels, width, height)."""
        w = sdl.CBox32()
        h = sdl.CBox32()
        px = int(lh_decode_image(path, w, h))
        return px, int(w.v), int(h.v)

    def rasterize_svg(self, path, scale, req_w, req_h):
        """Rasterizes an SVG to RGBA. Returns (pixels, width, height).

        It rasterizes at the final size instead of scaling pixels: an SVG is a
        vector drawing, so requesting it with the supersampling factor applied
        gives sharp edges rather than an enlarged image.
        """
        w = sdl.CBox32()
        h = sdl.CBox32()
        px = int(lh_rasterize_svg(path, scale, req_w, req_h, w, h))
        return px, int(w.v), int(h.v)

    def rasterize_svg_data(self, data, scale, req_w, req_h):
        """The same, but from the SVG's source text."""
        w = sdl.CBox32()
        h = sdl.CBox32()
        px = int(lh_rasterize_svg_data(data, scale, req_w, req_h, w, h))
        return px, int(w.v), int(h.v)

    # ── background jobs ────────────────────────────────
    def job_start(self, kind, payload, workers=2):
        """Queues a job on the thread pool and returns its id."""
        return int(lh_job_start(kind, payload, workers))

    def job_ready(self):
        """How many finished jobs are waiting for the app to collect them."""
        return int(lh_job_ready())

    def job_take(self):
        """Collects a finished job: (id, kind, result)."""
        size = int(lh_job_result_size()) + 1
        if size < 64:
            size = 64
        buf = bytearray(size)
        kind = sdl.CBox32()
        id = int(lh_job_take(kind, buf, size))
        text = bytes_cstr(buf) if id != 0 else ""
        return id, int(kind.v), text

    def job_stop(self):
        """Empties the queue and waits for the worker threads."""
        lh_job_stop()

    # ── background image loader ────────────────────────
    def loader_request(self, path, scale):
        """Queues a decode on the worker thread."""
        lh_loader_request(path, scale)

    def loader_ready(self):
        """How many decoded images are waiting to be uploaded to the GPU."""
        return int(lh_loader_ready())

    def loader_take(self):
        """Collects a decoded image: (path, pixels, width, height, was svg).

        The pixels belong to the caller, who frees them with `free_image` once
        they are on the GPU.
        """
        buf = bytearray(1024)
        w = sdl.CBox32()
        h = sdl.CBox32()
        svg = sdl.CBox32()
        px = int(lh_loader_take(buf, 1024, w, h, svg))
        path = bytes_cstr(buf) if px != 0 else ""
        return path, px, int(w.v), int(h.v), svg.v != 0

    def loader_stop(self):
        """Empties the queue and waits for the worker thread."""
        lh_loader_stop()

    def free_image(self, pixels):
        lh_free_image(pixels)

    def clear_pending_images(self):
        lh_clear_pending_images(self.ctx)
