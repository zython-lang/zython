"""
lumo.sdl — the raw FFI layer over SDL3 and SDL3_ttf.

None of this is lumo's public API: these are the minimal bindings the renderer
needs. SDL's opaque handles (SDL_Window*, SDL_Renderer*, TTF_Font*, ...)
travel as 64-bit integers, which the C ABI passes exactly like pointers.

Each external function is declared with the docstring `extern: <symbol>` and
carries **an equivalent Python body**, so the file is still a valid Python
program that can be imported and tested with Python. The bodies return
neutral values, since without a screen there is nothing to return; what
matters is that the part that does not touch SDL (constants, event decoding,
colour packing) gives exactly the same result on both sides.

A `str` that crosses into C is copied by the compiler with its terminating
NUL, and a list or bytearray is passed by its buffer pointer, which lives as
long as the object does.
"""


# ─────────────────────────────────────────────────────────────
# Constants (taken from the SDL headers)
# ─────────────────────────────────────────────────────────────
INIT_VIDEO = 32
WINDOW_RESIZABLE = 32
WINDOW_BORDERLESS = 16
WINDOW_HIGH_PIXEL_DENSITY = 8192

EVENT_QUIT = 256
EVENT_WINDOW_RESIZED = 518
EVENT_WINDOW_CLOSE = 528
EVENT_KEY_DOWN = 768
EVENT_KEY_UP = 769
EVENT_TEXT_EDITING = 770
EVENT_TEXT_INPUT = 771
EVENT_MOUSE_MOTION = 1024
EVENT_MOUSE_DOWN = 1025
EVENT_MOUSE_UP = 1026
EVENT_MOUSE_WHEEL = 1027
EVENT_DROP_FILE = 4096
EVENT_DROP_TEXT = 4097
EVENT_WINDOW_PIXEL_SIZE_CHANGED = 519
EVENT_WINDOW_DISPLAY_SCALE_CHANGED = 532

# modifiers (SDL_KMOD_*)
KMOD_SHIFT = 3
KMOD_CTRL = 192
KMOD_ALT = 768
KMOD_GUI = 3072

# system cursors (SDL_SystemCursor)
CURSOR_DEFAULT = 0
CURSOR_TEXT = 1
CURSOR_WAIT = 2
CURSOR_CROSSHAIR = 3
CURSOR_MOVE = 5
CURSOR_NS_RESIZE = 7
CURSOR_EW_RESIZE = 8
CURSOR_POINTER = 11
CURSOR_NOT_ALLOWED = 12

PIXELFORMAT_RGBA32 = 376840196
TEXTUREACCESS_STATIC = 0
TEXTUREACCESS_TARGET = 2
BLENDMODE_BLEND = 1
BLENDMODE_ADD = 2
BLENDMODE_MOD = 4
BLENDMODE_MUL = 8
SCALEMODE_LINEAR = 1

# Offsets inside SDL_Event (a 128-byte union)
OFF_WINDOW_ID = 16    # shared by nearly every event
OFF_MOUSE_X = 28
OFF_MOUSE_Y = 32
OFF_MOUSE_BUTTON = 24
OFF_WHEEL_X = 24
OFF_WHEEL_Y = 28
OFF_KEY_KEYCODE = 28
OFF_TEXT_PTR = 24
OFF_MOUSE_DOWN = 25     # button pressed (1) or released (0)
OFF_MOUSE_CLICKS = 26   # 1 single, 2 double, 3 triple
OFF_KEY_MOD = 32        # Uint16 with the modifiers
OFF_KEY_REPEAT = 37     # 1 when it is auto-repeat from holding the key
OFF_KEY_SCANCODE = 24
OFF_DROP_X = 20
OFF_DROP_Y = 24
OFF_DROP_DATA = 40      # path of the dropped file, or the dropped text

EVENT_SIZE = 128        # sizeof(SDL_Event)


# ─────────────────────────────────────────────────────────────
# Structures with C layout
#
# The `"clayout"` marker gives them the memory layout of a C struct, with the
# offsets the library expects. Passing an instance to a `ptr` parameter hands
# over its address, which is how a pointer is obtained without an address-of
# operator.
# ─────────────────────────────────────────────────────────────
class FRect:
    """SDL_FRect: 4 floats."""

    "clayout"

    def __init__(self, x, y, w, h):
        self.x: f32 = x
        self.y: f32 = y
        self.w: f32 = w
        self.h: f32 = h

    def set(self, x, y, w, h):
        """Becomes that rectangle, without creating another. SDL calls read it
        and let go of it immediately, so one scratch rectangle is enough."""
        self.x = x
        self.y = y
        self.w = w
        self.h = h


class IRect:
    """SDL_Rect: 4 32-bit integers."""

    "clayout"

    def __init__(self, x, y, w, h):
        self.x: i32 = x
        self.y: i32 = y
        self.w: i32 = w
        self.h: i32 = h


class CBoxI:
    """A 64-bit integer, for an output through a pointer."""

    "clayout"

    def __init__(self):
        self.v: i64 = 0


class CBox32:
    """A C `int`, for an output through a pointer."""

    "clayout"

    def __init__(self):
        self.v: i32 = 0


class CBoxF:
    """A C `float`, for an output through a pointer."""

    "clayout"

    def __init__(self):
        self.v: f32 = 0.0


class FPoint:
    """SDL_FPoint: the centre of a rotation."""

    "clayout"

    def __init__(self, x, y):
        self.x: f32 = x
        self.y: f32 = y


# ─────────────────────────────────────────────────────────────
# Strings going to C
# ─────────────────────────────────────────────────────────────
def cstr(s):
    """A copy with a guaranteed terminating NUL.

    A `str` passed to an external function is already copied by the compiler
    with its terminator, so this is only needed when the buffer must be kept
    and its **address** passed later (`push_text_event`).
    """
    b = bytearray()
    for ch in s:
        c = ord(ch)
        if c < 128:
            b.append(c)
        elif c < 2048:
            b.append(192 | (c >> 6))
            b.append(128 | (c & 63))
        elif c < 65536:
            b.append(224 | (c >> 12))
            b.append(128 | ((c >> 6) & 63))
            b.append(128 | (c & 63))
        else:
            b.append(240 | (c >> 18))
            b.append(128 | ((c >> 12) & 63))
            b.append(128 | ((c >> 6) & 63))
            b.append(128 | (c & 63))
    b.append(0)
    return b


# ─────────────────────────────────────────────────────────────
# Initialisation
# ─────────────────────────────────────────────────────────────
def sdl_init(flags: u64) -> bool:
    "extern: SDL_Init"
    return False


def init_video():
    return sdl_init(INIT_VIDEO)


def quit_sdl() -> None:
    "extern: SDL_Quit"
    return None


def sdl_get_error() -> i64:
    "extern: SDL_GetError"
    return 0


def get_error():
    return read_cstring_at(sdl_get_error())


# ─────────────────────────────────────────────────────────────
# Window and renderer
# ─────────────────────────────────────────────────────────────
def sdl_create_window_and_renderer(title: str, w: i32, h: i32, flags: u64,
                                   pwin: ptr, pren: ptr) -> bool:
    "extern: SDL_CreateWindowAndRenderer"
    return False


def create_window(title, w, h, flags):
    """Returns (window, renderer); (0, 0) on failure."""
    pw = CBoxI()
    pr = CBoxI()
    if not sdl_create_window_and_renderer(title, w, h, flags, pw, pr):
        return 0, 0
    # The handles come back as Python ints: the box's native `i64` is the C
    # type, and leaving it as is would spread that width to the rest.
    return int(pw.v), int(pr.v)


def sdl_window_id(win: i64) -> u32:
    "extern: SDL_GetWindowID"
    return 0


def window_id(win):
    return int(sdl_window_id(win))


def destroy_window(win: i64) -> None:
    "extern: SDL_DestroyWindow"
    return None


def sdl_set_window_title(win: i64, title: str) -> None:
    "extern: SDL_SetWindowTitle"
    return None


def set_window_title(win, title):
    sdl_set_window_title(win, title)


def sdl_set_window_size(win: i64, w: i32, h: i32) -> bool:
    "extern: SDL_SetWindowSize"
    return False


def set_window_size(win, w, h):
    sdl_set_window_size(win, w, h)


def sdl_set_window_min_size(win: i64, w: i32, h: i32) -> bool:
    "extern: SDL_SetWindowMinimumSize"
    return False


def set_window_min_size(win, w, h):
    sdl_set_window_min_size(win, w, h)


def sdl_get_output_size(ren: i64, pw: ptr, ph: ptr) -> bool:
    "extern: SDL_GetRenderOutputSize"
    return False


def get_output_size(ren):
    pw = CBox32()
    ph = CBox32()
    sdl_get_output_size(ren, pw, ph)
    return int(pw.v), int(ph.v)


def sdl_set_render_vsync(ren: i64, on: i32) -> bool:
    "extern: SDL_SetRenderVSync"
    return False


def set_vsync(ren, on):
    sdl_set_render_vsync(ren, 1 if on else 0)


def sdl_get_window_position(win: i64, px: ptr, py: ptr) -> bool:
    "extern: SDL_GetWindowPosition"
    return False


def get_window_position(win):
    px = _OUT_I0
    py = _OUT_I1
    sdl_get_window_position(win, px, py)
    return int(px.v), int(py.v)


def sdl_set_window_position(win: i64, x: i32, y: i32) -> bool:
    "extern: SDL_SetWindowPosition"
    return False


def set_window_position(win, x, y):
    sdl_set_window_position(win, x, y)


def sdl_raise_window(win: i64) -> bool:
    "extern: SDL_RaiseWindow"
    return False


def raise_window(win):
    """Brings the window to the front, as a newly created one should be."""
    sdl_raise_window(win)


def sdl_set_window_fullscreen(win: i64, on: bool) -> bool:
    "extern: SDL_SetWindowFullscreen"
    return False


def set_window_fullscreen(win, on):
    sdl_set_window_fullscreen(win, on)


def sdl_get_display_scale(win: i64) -> f32:
    "extern: SDL_GetWindowDisplayScale"
    return 1.0


def get_display_scale(win):
    return float(sdl_get_display_scale(win))


# ─────────────────────────────────────────────────────────────
# Drawing
# ─────────────────────────────────────────────────────────────
def sdl_set_draw_color(ren: i64, r: u8, g: u8, b: u8, a: u8) -> bool:
    "extern: SDL_SetRenderDrawColor"
    return False


def set_draw_color(ren, r, g, b, a):
    sdl_set_draw_color(ren, r, g, b, a)


def sdl_set_draw_blend(ren: i64, mode: u32) -> bool:
    "extern: SDL_SetRenderDrawBlendMode"
    return False


def set_blend_mode(ren):
    sdl_set_draw_blend(ren, BLENDMODE_BLEND)


def set_render_blend(ren, mode):
    sdl_set_draw_blend(ren, mode)


def sdl_render_clear(ren: i64) -> bool:
    "extern: SDL_RenderClear"
    return False


def clear(ren):
    sdl_render_clear(ren)


def present(ren: i64) -> None:
    "extern: SDL_RenderPresent"
    return None


def sdl_render_fill_rect(ren: i64, rect: ptr) -> bool:
    "extern: SDL_RenderFillRect"
    return False


def fill_rect(ren, rect):
    sdl_render_fill_rect(ren, rect)


def sdl_render_line(ren: i64, x1: f32, y1: f32, x2: f32, y2: f32) -> bool:
    "extern: SDL_RenderLine"
    return False


def draw_line(ren, x1, y1, x2, y2):
    sdl_render_line(ren, x1, y1, x2, y2)


def sdl_set_clip_rect(ren: i64, rect: ptr) -> bool:
    "extern: SDL_SetRenderClipRect"
    return False


def set_clip(ren, x, y, w, h):
    sdl_set_clip_rect(ren, IRect(x, y, w, h))


def clear_clip(ren):
    sdl_set_clip_rect(ren, None)


def sdl_render_geometry(ren: i64, tex: i64, verts: list[f32], nverts: i32,
                        idx: list[i32], nidx: i32) -> bool:
    "extern: SDL_RenderGeometry"
    return False


def render_geometry(ren, verts, idx, tex=0):
    """The heart of the renderer: triangles with per-vertex colour.

    With a non-zero `tex` the triangles are textured with each vertex's u/v
    coordinates, which is how an image with rounded corners is drawn without
    clipping.

    Vertices travel as flat floats —eight per vertex: x, y, r, g, b, a, u, v—
    which is exactly C's `SDL_Vertex`. A `list[f32]` is a contiguous buffer
    with the same layout and size, and nothing has to be kept alive by hand.
    """
    n = len(verts) // 8
    if n == 0 or len(idx) == 0:
        return
    sdl_render_geometry(ren, tex, verts, n, idx, len(idx))


# ─────────────────────────────────────────────────────────────
# Textures (for supersampling and text)
# ─────────────────────────────────────────────────────────────
def sdl_create_texture(ren: i64, fmt: i32, access: i32, w: i32, h: i32) -> i64:
    "extern: SDL_CreateTexture"
    return 0


def create_target_texture(ren, w, h):
    return int(sdl_create_texture(ren, PIXELFORMAT_RGBA32, TEXTUREACCESS_TARGET, w, h))


def sdl_update_texture(tex: i64, rect: ptr, pixels: i64, pitch: i32) -> bool:
    "extern: SDL_UpdateTexture"
    return False


def create_texture_rgba(ren, w, h, pixels):
    """Uploads an RGBA buffer to a GPU texture."""
    tex = int(sdl_create_texture(ren, PIXELFORMAT_RGBA32, TEXTUREACCESS_STATIC, w, h))
    if tex == 0:
        return 0
    sdl_update_texture(tex, None, pixels, w * 4)
    set_texture_blend(tex)
    set_texture_scale_linear(tex)
    return tex


def sdl_set_render_target(ren: i64, tex: i64) -> bool:
    "extern: SDL_SetRenderTarget"
    return False


def set_render_target(ren, tex):
    sdl_set_render_target(ren, tex)


def sdl_set_texture_scale_mode(tex: i64, mode: i32) -> bool:
    "extern: SDL_SetTextureScaleMode"
    return False


def set_texture_scale_linear(tex):
    sdl_set_texture_scale_mode(tex, SCALEMODE_LINEAR)


def sdl_set_texture_blend_mode(tex: i64, mode: u32) -> bool:
    "extern: SDL_SetTextureBlendMode"
    return False


def set_texture_blend_mode(tex, mode):
    return sdl_set_texture_blend_mode(tex, mode)


def set_texture_blend(tex):
    sdl_set_texture_blend_mode(tex, BLENDMODE_BLEND)


def sdl_render_texture(ren: i64, tex: i64, src: ptr, dst: ptr) -> bool:
    "extern: SDL_RenderTexture"
    return False


def render_texture(ren, tex, dst):
    sdl_render_texture(ren, tex, None, dst)


def render_texture_part(ren, tex, src, dst):
    sdl_render_texture(ren, tex, src, dst)


def sdl_render_texture_rotated(ren: i64, tex: i64, src: ptr, dst: ptr,
                               angle: f64, center: ptr, flip: i32) -> bool:
    "extern: SDL_RenderTextureRotated"
    return False


def render_texture_rotated(ren, tex, dst, angle_deg, cx, cy):
    sdl_render_texture_rotated(ren, tex, None, dst, angle_deg, FPoint(cx, cy), 0)


def sdl_get_texture_size(tex: i64, pw: ptr, ph: ptr) -> bool:
    "extern: SDL_GetTextureSize"
    return False


def texture_size(tex):
    pw = CBoxF()
    ph = CBoxF()
    sdl_get_texture_size(tex, pw, ph)
    return float(pw.v), float(ph.v)


def sdl_set_texture_alpha(tex: i64, a: u8) -> bool:
    "extern: SDL_SetTextureAlphaMod"
    return False


def set_texture_alpha(tex, a):
    sdl_set_texture_alpha(tex, a)


def sdl_set_texture_color_mod(tex: i64, r: u8, g: u8, b: u8) -> bool:
    "extern: SDL_SetTextureColorMod"
    return False


def set_texture_color_mod(tex, r, g, b):
    """Tints a texture on the GPU: what `brightness()` and `saturate()` need to
    work on an image without reading its pixels back."""
    sdl_set_texture_color_mod(tex, r, g, b)


def destroy_texture(tex: i64) -> None:
    "extern: SDL_DestroyTexture"
    return None


# ─────────────────────────────────────────────────────────────
# Text (SDL3_ttf: FreeType + HarfBuzz underneath)
# ─────────────────────────────────────────────────────────────
def ttf_init() -> bool:
    "extern: TTF_Init"
    return False


def ttf_quit() -> None:
    "extern: TTF_Quit"
    return None


def ttf_open_font(path: str, size: f32) -> i64:
    "extern: TTF_OpenFont"
    return 0


def open_font(path, size):
    return int(ttf_open_font(path, size))


def close_font(font: i64) -> None:
    "extern: TTF_CloseFont"
    return None


def ttf_font_height(font: i64) -> i32:
    "extern: TTF_GetFontHeight"
    return 0


def font_height(font):
    return int(ttf_font_height(font))


def ttf_font_ascent(font: i64) -> i32:
    "extern: TTF_GetFontAscent"
    return 0


def font_ascent(font):
    return int(ttf_font_ascent(font))


def ttf_get_string_size(font: i64, text: str, n: u64, pw: ptr, ph: ptr) -> bool:
    "extern: TTF_GetStringSize"
    return False


def string_size(font, text):
    pw = CBox32()
    ph = CBox32()
    ttf_get_string_size(font, text, byte_len(text), pw, ph)
    return int(pw.v), int(ph.v)


def byte_len(s):
    """How many bytes the text takes in UTF-8.

    SDL_ttf measures in bytes, not characters: passing Python's `len(s)` would
    cut a string with accents right through its last character.
    """
    n = 0
    for ch in s:
        c = ord(ch)
        if c < 128:
            n = n + 1
        elif c < 2048:
            n = n + 2
        elif c < 65536:
            n = n + 3
        else:
            n = n + 4
    return n


def pack_color(r, g, b, a):
    """An SDL_Color is 4 bytes; the ABI passes it packed in one register."""
    return (r & 255) | ((g & 255) << 8) | ((b & 255) << 16) | ((a & 255) << 24)


def ttf_render_blended(font: i64, text: str, n: u64, color: u32) -> i64:
    "extern: TTF_RenderText_Blended"
    return 0


def render_text_surface(font, text, color):
    return int(ttf_render_blended(font, text, byte_len(text), color))


def ttf_render_wrapped(font: i64, text: str, n: u64, color: u32, wrap: i32) -> i64:
    "extern: TTF_RenderText_Blended_Wrapped"
    return 0


def render_text_wrapped_surface(font, text, color, wrap_px):
    return int(ttf_render_wrapped(font, text, byte_len(text), color, wrap_px))


def sdl_texture_from_surface(ren: i64, surf: i64) -> i64:
    "extern: SDL_CreateTextureFromSurface"
    return 0


def texture_from_surface(ren, surf):
    return int(sdl_texture_from_surface(ren, surf))


def destroy_surface(surf: i64) -> None:
    "extern: SDL_DestroySurface"
    return None


# ─────────────────────────────────────────────────────────────
# Events
# ─────────────────────────────────────────────────────────────
def sdl_poll_event(buf: bytearray) -> bool:
    "extern: SDL_PollEvent"
    return False


def poll_event(buf):
    """`buf` must hold at least 128 bytes (sizeof SDL_Event)."""
    return sdl_poll_event(buf)


def sdl_push_event(buf: bytearray) -> bool:
    "extern: SDL_PushEvent"
    return False


def read_u32(buf, off):
    return (buf[off] | (buf[off + 1] << 8) | (buf[off + 2] << 16)
            | (buf[off + 3] << 24))


def read_u16(buf, off):
    return buf[off] | (buf[off + 1] << 8)


def read_u8(buf, off):
    return buf[off]


def read_ptr(buf, off):
    return read_u32(buf, off) | (read_u32(buf, off + 4) << 32)


def ev_type(buf):
    return read_u32(buf, 0)


def read_f32(buf, off):
    """The four bytes of a float, interpreted as one.

    IEEE-754 is decoded by hand, which gives the same number on both sides.
    """
    bits = read_u32(buf, off)
    exp = (bits >> 23) & 255
    frac = bits & 8388607
    if exp == 255:
        return 0.0
    if exp == 0:
        v = float(frac) * 1.401298464324817e-45
    else:
        v = (1.0 + float(frac) / 8388608.0) * _pow2(exp - 127)
    if (bits >> 31) != 0:
        return -v
    return v


def _pow2(e):
    """2 to a signed integer power. Multiplying is exact in binary, so it gives
    the same value as the library power on both sides."""
    v = 1.0
    i = 0
    if e >= 0:
        while i < e:
            v = v * 2.0
            i = i + 1
        return v
    while i < -e:
        v = v * 0.5
        i = i + 1
    return v


def f32_bits(x):
    """The 32 bits of a float, the reverse of `read_f32`.

    Only needed to build synthetic events, which is how the app is tested
    without a screen: the value goes in here and comes out of `read_f32`, and
    all that is required is an exact round trip.
    """
    if x == 0.0:
        return 0
    sign = 0
    v = x
    if v < 0.0:
        sign = 1
        v = -v
    e = 127
    while v >= 2.0:
        v = v * 0.5
        e = e + 1
        if e >= 254:
            return (sign << 31) | (255 << 23)
    while v < 1.0:
        v = v * 2.0
        e = e - 1
        if e <= 0:
            return sign << 31          # subnormal: rounded to zero
    f = (v - 1.0) * 8388608.0
    frac = int(f)
    if f - float(frac) >= 0.5:
        frac = frac + 1
    if frac > 8388607:
        frac = 0
        e = e + 1
    return (sign << 31) | (e << 23) | frac


def _write_u32(ev, off, v):
    ev[off] = v & 255
    ev[off + 1] = (v >> 8) & 255
    ev[off + 2] = (v >> 16) & 255
    ev[off + 3] = (v >> 24) & 255


def _write_u64(ev, off, v):
    _write_u32(ev, off, v & 4294967295)
    _write_u32(ev, off + 4, (v >> 32) & 4294967295)


def _new_event(kind):
    ev = bytearray(EVENT_SIZE)
    _write_u32(ev, 0, kind)
    return ev


def push_mouse_event(kind, x, y, win_id=0):
    """Queues a mouse event.

    This tests the app without a screen along the same path as a real click:
    the SDL_Event is built byte by byte and queued, so the loop treats it
    exactly as if it came from the system.
    """
    ev = _new_event(kind)
    ev[OFF_MOUSE_BUTTON] = 1                                  # left button
    ev[OFF_MOUSE_BUTTON + 1] = 1 if kind == EVENT_MOUSE_DOWN else 0
    ev[OFF_MOUSE_BUTTON + 2] = 1                              # one click
    _write_u32(ev, OFF_MOUSE_X, f32_bits(x))
    _write_u32(ev, OFF_MOUSE_Y, f32_bits(y))
    _write_u32(ev, OFF_WINDOW_ID, win_id)
    sdl_push_event(ev)


def push_key_event(keycode, mods=0, win_id=0):
    """Queues a keyboard event, for testing without a screen."""
    ev = _new_event(EVENT_KEY_DOWN)
    _write_u32(ev, OFF_KEY_KEYCODE, keycode)
    ev[OFF_KEY_MOD] = mods & 255
    ev[OFF_KEY_MOD + 1] = (mods >> 8) & 255
    _write_u32(ev, OFF_WINDOW_ID, win_id)
    sdl_push_event(ev)


def c_addr_of(dst: bytearray, src: bytearray, n: u64) -> i64:
    "extern: memcpy"
    return 0


def addr_of(b):
    """The address of a bytearray's buffer.

    `memcpy` returns its destination, so copying zero bytes of a buffer onto
    itself yields its address without an address-of operator and without
    adding anything on the C side.
    """
    return int(c_addr_of(b, b, 0))


def push_text_event(buf):
    """Queues typed text. `buf` points to a NUL-terminated string.

    SDL copies the event structure but **not** the string, so the buffer must
    stay alive until the loop reads it.
    """
    ev = _new_event(EVENT_TEXT_INPUT)
    _write_u64(ev, OFF_TEXT_PTR, buf)
    sdl_push_event(ev)


def push_wheel_event(dy, win_id=0):
    """Queues a wheel event, to test scrolling without a screen."""
    ev = _new_event(EVENT_MOUSE_WHEEL)
    _write_u32(ev, OFF_WHEEL_Y, f32_bits(dy))
    _write_u32(ev, OFF_WINDOW_ID, win_id)
    sdl_push_event(ev)


# ─────────────────────────────────────────────────────────────
# Strings coming from C
# ─────────────────────────────────────────────────────────────
def c_strlen(p: i64) -> u64:
    "extern: strlen"
    return 0


def c_memcpy_in(dst: bytearray, src: i64, n: u64) -> ptr:
    "extern: memcpy"
    return None


_CSTR_BUFS: dict[int, bytearray] = {}

# Shared output boxes. The wrappers that use them are leaves: they ask SDL for
# a couple of numbers and return them converted, so two are never live at
# once. Some of these are called every frame.
_OUT_F0 = CBoxF()
_OUT_F1 = CBoxF()
_OUT_I0 = CBox32()
_OUT_I1 = CBox32()


def read_cstring_at(addr):
    """The text at an address, up to the NUL.

    It is copied at once with `memcpy` and decoded here.
    """
    if addr == 0:
        return ""
    n = int(c_strlen(addr))
    if n == 0:
        return ""
    # One buffer per length seen. The strings SDL or the engine return repeat
    # frame after frame, so in steady state all that remains is the returned
    # text.
    if n in _CSTR_BUFS:
        b = _CSTR_BUFS[n]
    else:
        b = bytearray(n)
        _CSTR_BUFS[n] = b
    c_memcpy_in(b, addr, n)
    return utf8_str(b, n)


def read_cstring(buf, off):
    """Reads the char* at `off` (for SDL_TextInputEvent)."""
    return read_cstring_at(read_ptr(buf, off))


def utf8_str(b, n):
    """UTF-8 bytes as text.

    The result must be a string of **characters**: `len()` of a text with
    accents counts characters, and treating each byte as one would split them.

    When `n` is the whole buffer —the case for everything coming from the
    engine and SDL— `decode` does it in a single copy. The path below goes
    character by character, for partial buffers.
    """
    if n == len(b):
        # Directly on the bytearray: `bytes(b)` would be an intermediate copy
        # made only to decode it.
        return b.decode("utf-8")
    out = ""
    i = 0
    while i < n:
        c = b[i]
        if c < 128:
            out = out + chr(c)
            i = i + 1
        elif c < 224:
            if i + 1 >= n:
                return out
            out = out + chr(((c & 31) << 6) | (b[i + 1] & 63))
            i = i + 2
        elif c < 240:
            if i + 2 >= n:
                return out
            out = out + chr(((c & 15) << 12) | ((b[i + 1] & 63) << 6)
                            | (b[i + 2] & 63))
            i = i + 3
        else:
            if i + 3 >= n:
                return out
            out = out + chr(((c & 7) << 18) | ((b[i + 1] & 63) << 12)
                            | ((b[i + 2] & 63) << 6) | (b[i + 3] & 63))
            i = i + 4
    return out


# ─────────────────────────────────────────────────────────────
# Cursor, keyboard and clipboard
# ─────────────────────────────────────────────────────────────
def sdl_hide_cursor() -> bool:
    "extern: SDL_HideCursor"
    return False


def hide_cursor():
    """Hides the system pointer: the equivalent of `cursor: none`."""
    sdl_hide_cursor()


def sdl_show_cursor() -> bool:
    "extern: SDL_ShowCursor"
    return False


def show_cursor():
    sdl_show_cursor()


def sdl_create_system_cursor(kind: i32) -> i64:
    "extern: SDL_CreateSystemCursor"
    return 0


def create_system_cursor(kind):
    return int(sdl_create_system_cursor(kind))


def sdl_set_cursor(cur: i64) -> bool:
    "extern: SDL_SetCursor"
    return False


def set_cursor(cur):
    sdl_set_cursor(cur)


def destroy_cursor(cur: i64) -> None:
    "extern: SDL_DestroyCursor"
    return None


def sdl_get_mods() -> u32:
    "extern: SDL_GetModState"
    return 0


def get_mods():
    return int(sdl_get_mods())


def sdl_start_text_input(win: i64) -> bool:
    "extern: SDL_StartTextInput"
    return False


def start_text_input(win):
    sdl_start_text_input(win)


def sdl_set_text_input_area(win: i64, rect: ptr, cursor: i32) -> bool:
    "extern: SDL_SetTextInputArea"
    return False


def set_text_input_area(win, x, y, w, h, cursor):
    """Where the field being edited is.

    The system uses it to place the IME candidate window (Chinese, Japanese,
    Korean) next to the text rather than in a corner of the screen.
    """
    sdl_set_text_input_area(win, IRect(x, y, w, h), cursor)


def sdl_set_clipboard(text: str) -> bool:
    "extern: SDL_SetClipboardText"
    return False


def set_clipboard(text):
    return sdl_set_clipboard(text)


def sdl_get_clipboard() -> i64:
    "extern: SDL_GetClipboardText"
    return 0


def sdl_free(p: i64) -> None:
    "extern: SDL_free"
    return None


def get_clipboard():
    p = sdl_get_clipboard()
    if p == 0:
        return ""
    out = read_cstring_at(p)
    sdl_free(p)
    return out


def sdl_compose_blend(src_c: u32, dst_c: u32, op_c: u32,
                      src_a: u32, dst_a: u32, op_a: u32) -> u32:
    "extern: SDL_ComposeCustomBlendMode"
    return 0


def compose_blend(src_c, dst_c, op_c, src_a, dst_a, op_a):
    return int(sdl_compose_blend(src_c, dst_c, op_c, src_a, dst_a, op_a))


def compose_blend_lcd():
    """Blend mode for subpixel text.

    `dst = src + dst*(1-src)` **per channel**: where the text's red channel
    covers, the background's red is replaced, and the same happens separately
    for green and blue. That is what lets each panel subpixel light up on its
    own.
    """
    FACTOR_ONE = 2
    FACTOR_ONE_MINUS_SRC_COLOR = 4
    FACTOR_ONE_MINUS_SRC_ALPHA = 6
    OP_ADD = 1
    return compose_blend(FACTOR_ONE, FACTOR_ONE_MINUS_SRC_COLOR, OP_ADD,
                         FACTOR_ONE, FACTOR_ONE_MINUS_SRC_ALPHA, OP_ADD)


def sdl_get_global_mouse(px: ptr, py: ptr) -> u32:
    "extern: SDL_GetGlobalMouseState"
    return 0


def get_global_mouse():
    """Where the pointer is on the desktop, in screen coordinates.

    A drag that leaves the window must still be followed, and each window has
    its own origin: the only frame of reference they all share is the screen.
    """
    px = _OUT_F0
    py = _OUT_F1
    sdl_get_global_mouse(px, py)
    return float(px.v), float(py.v)


# ─────────────────────────────────────────────────────────────
# Time and helpers
# ─────────────────────────────────────────────────────────────
def sdl_get_ticks() -> u64:
    "extern: SDL_GetTicks"
    return 0


def ticks_ms():
    return int(sdl_get_ticks())


def sdl_ticks_ns() -> u64:
    """A clock in nanoseconds.

    `SDL_GetTicks` rounds to milliseconds, and a millisecond is an eternity
    for an app animating at 240 Hz: the per-frame dt would come in steps
    (4, 4, 5, 4...) and the jitter would show. This is the same monotonic
    clock, without the rounding.
    """
    "extern: SDL_GetTicksNS"
    return 0


def ticks_ns():
    return int(sdl_ticks_ns())


def sdl_delay(ms: u32) -> None:
    "extern: SDL_Delay"
    return None


def delay_ms(ms):
    sdl_delay(ms)


def sdl_render_read_pixels(ren: i64, rect: ptr) -> i64:
    "extern: SDL_RenderReadPixels"
    return 0


def sdl_save_bmp(surf: i64, path: str) -> bool:
    "extern: SDL_SaveBMP"
    return False


def save_screenshot(ren, path):
    """Reads the framebuffer and writes it as BMP. For tests without a screen."""
    surf = sdl_render_read_pixels(ren, None)
    if surf == 0:
        return False
    ok = sdl_save_bmp(surf, path)
    destroy_surface(surf)
    return ok
