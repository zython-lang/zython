"""
lumo.app — the window, the frame loop and the bridge to your code.

This is the part JavaScript would do in a web app: collect events, decide what
changed and paint again. Here compiled code does it.

The model is that of a modern app, with no mutable DOM:

    state in Zython  ──►  html()/css()  ──►  litehtml parses and lays out
          ▲                                          │
          └───────── on_click / on_key ◄──────────  events

When the state changes it is marked `dirty` and the runtime generates the HTML
again. Parsing and laying out a normal-sized document takes under a
millisecond, so it can happen on every interaction unnoticed. What is **not**
redone per frame is animation: `transform`, `opacity` and shadows are applied
at paint time, without touching the layout.

To use it, subclass `View`:

    class MyApp(View):
        def __init__(self):
            self.counter = 0
        def html(self):  return "<div id='n'>" + str(self.counter) + "</div>"
        def css(self):   return "#n { color: #fff; }"
        def on_click(self, id): self.counter = self.counter + 1
"""

import os

import lumo.sdl as sdl
import lumo.html as lh
from lumo.anim import Animator
from lumo.css_sheet import parse_font_faces, resolve_css_math, resolve_css_vars
from lumo.html import Document, rd_cstr
from lumo.paint import Painter
from lumo.text import FontRegistry
from lumo.view import Renderer
from lumo.style import Color


def envvar(name):
    """An environment variable's value, or empty if it is not set.

    `os.getenv` returns `None` when the variable does not exist, and nearly all
    startup code just checks `len()`, so the conversion is done here once.
    """
    v = os.getenv(name)
    if v is None:
        return ""
    return v


JOB_READ_FILE = 1
"""Built-in background job: read a whole file. The payload is the path and the
result is the content. It needs no application code."""


class KeyEv:
    """A key or a piece of text that arrived this frame.

    `on_key` is enough for the simple case, but it does not say whether the
    key was released, which modifiers were held, or whether it is auto-repeat.
    Any shortcut (Ctrl+C, Shift+arrow) needs that, so the raw events also
    arrive through `ctx.keys`.
    """

    def __init__(self, win, key, text, down, repeat, mods):
        self.win = win        # window: -1 the main one, 0.. a secondary one
        self.key = key        # keycode (0 when this is text)
        self.text = text      # what was typed, with the keyboard layout applied
        self.down = down      # True on press, False on release
        self.repeat = repeat  # True when it is auto-repeat
        self.mods = mods      # SHIFT / CTRL / ALT / GUI mask

    def shift(self):
        return (self.mods & 3) != 0

    def ctrl(self):
        return (self.mods & 192) != 0

    def alt(self):
        return (self.mods & 768) != 0


class Click:
    """A click, with everything `on_click(id)` does not tell you."""

    def __init__(self, id, x, y, button, clicks, mods):
        self.id = id          # the `data-action` or the `id`, empty if none
        self.x = x
        self.y = y
        self.button = button  # 1 left, 2 middle, 3 right
        self.clicks = clicks  # 1 single, 2 double, 3 triple
        self.mods = mods


class JobDone:
    """A finished background job, ready for the frame that asked for it."""

    def __init__(self, id, kind, result):
        self.id = id          # what `start_job` returned
        self.kind = kind      # the kind it was started with
        self.result = result


def lh_open_file_dialog(win: i64, many: i32) -> None:
    "extern: lh_open_file_dialog"
    return None


def lh_save_file_dialog(win: i64) -> None:
    "extern: lh_save_file_dialog"
    return None


def lh_pick_folder_dialog(win: i64) -> None:
    "extern: lh_pick_folder_dialog"
    return None


def lh_dialog_state() -> i32:
    "extern: lh_dialog_state"
    return 0


def lh_dialog_count() -> i32:
    "extern: lh_dialog_count"
    return 0


def lh_dialog_path(i: i32) -> i64:
    "extern: lh_dialog_path"
    return 0


def lh_dialog_clear() -> None:
    "extern: lh_dialog_clear"
    return None


class Ctx:
    """What the app needs to know and change on every frame.

    The equivalent of what `window`, `event` and `scrollTo` give you on the
    web: viewport size, pointer position, wheel, and the scroll as a value you
    can read **and write**, which is what guided scrolling needs.
    """

    def __init__(self):
        self.dt_ms = 0.0        # time since the previous frame
        self.time_ms = 0.0      # time since start
        self.width = 0.0        # viewport
        self.height = 0.0
        self.mouse_x = -1.0     # pointer, in window coordinates (-1 outside)
        self.mouse_y = -1.0
        self.pressed = False
        self.wheel_dy = 0.0     # wheel accumulated this frame
        self.wheel_dx = 0.0     # the same, horizontally
        self.scroll = 0.0       # current scroll; assigning it scrolls
        self.doc_height = 0.0
        self.capture_wheel = False  # True = the app handles the wheel
        self.rebuild = False        # True = regenerate the HTML
        self.window = 0             # the window handle, in case it must be touched

        # ── detailed input ───────────────────────────────
        self.buttons = 0        # button mask: 1 left, 2 middle, 4 right
        self.mods = 0           # current modifiers
        self.clicks: list[Click] = []      # this frame's clicks
        self.keys: list[KeyEv] = []        # this frame's keyboard events
        self.dropped: list[str] = []       # files or text dropped on the window
        # Text the system is composing (IME): not final yet, but shown
        # underlined while the user chooses. It becomes empty as soon as the
        # composition ends and the real text appears in `keys`.
        self.composing = ""
        self.focus = ""         # id of the focused element (drives :focus)
        # Background jobs that finished during this frame. Reading them here is
        # the safe point: the loop is the only thread that touches the state.
        self.jobs_done: list[JobDone] = []
        self.jobs_started: list[int] = []  # queued kinds, emptied by the runtime
        self.jobs_payload: list[str] = []
        self.jobs_id: list[int] = []
        # True = the app handles Tab and Enter itself. By default the runtime
        # walks the focusable elements with Tab and activates the focused one
        # with Enter, as expected of any desktop interface.
        self.capture_tab = False
        # Scroll of each `overflow: auto|scroll` container, by `id`. The app
        # can read and write it: "jump to the end of the list" or "back to
        # the top" are things the app needs to do, not only the user with the
        # wheel.
        self.boxes_id: list[str] = []
        self.boxes_scroll: list[float] = []
        self.boxes_max: list[float] = []

        # ── secondary windows ────────────────────────────
        # A dialog, a palette, a separate panel: each with its own HTML and
        # CSS, drawn by the same engine. The app declares them here and the
        # runtime creates, paints and closes them.
        self.win_title: list[str] = []
        self.win_w: list[int] = []
        self.win_h: list[int] = []
        self.win_html: list[str] = []
        self.win_css: list[str] = []
        self.win_alive: list[bool] = []
        self.win_click: list[str] = []   # "window:action" pairs of this frame
        # The pointer inside each secondary window, and where each one is on
        # the desktop. A drag that crosses from one window to another must be
        # followed somewhere, and the screen is the only frame of reference
        # they share.
        self.win_mouse_x: list[float] = []
        self.win_mouse_y: list[float] = []
        self.win_pressed: list[bool] = []
        self.win_x: list[int] = []
        self.win_y: list[int] = []
        self.win_move_to: list[int] = []  # "n:x:y" requests the runtime serves
        self.win_focus: list[str] = []    # focused element of each secondary window
        self.win_scroll: list[float] = [] # how far each one is scrolled
        self.win_borderless: list[bool] = []  # windows without a system frame
        # Document handle of each secondary window and its SDL id. A window
        # with a tab strip must be able to ask where its tabs ended up, just
        # as the main window asks its document.
        self.win_doc: list[int] = []
        self.win_id: list[int] = []
        # The main window, in the same terms.
        self.window_x = 0
        self.window_y = 0
        self.global_mouse_x = 0.0
        self.global_mouse_y = 0.0
        self.scale_ui = 1.0     # monitor scale, to react to a DPI change

        # ── window requests (served by the runtime) ──
        self.title_req = ""     # if not empty, the title is changed
        self.fullscreen = -1    # 1 enter, 0 leave, -1 leave as is
        self.cursor = ""        # cursor requested by the app ("" = the CSS one)
        self.next_job = 1       # id given to the next job

    # ── background jobs ─────────────────────────────────
    def start_job(self, kind, payload):
        """Runs something outside the loop and returns the job id.

        The job runs on a separate thread, so it cannot touch the application:
        it receives its payload and returns a string. The result arrives in
        `ctx.jobs_done` on a later frame, where changing state is safe, and the
        runtime regenerates the HTML for you.

        `JOB_READ_FILE` is built in. Any other kind calls the function the
        application exports as `lumo_job_run`.
        """
        id = self.next_job
        self.next_job = self.next_job + 1
        self.jobs_started.append(kind)
        self.jobs_payload.append(payload)
        self.jobs_id.append(id)
        return id

    # ── secondary windows ────────────────────────────────
    def open_window(self, title, width, height, borderless=False):
        """Opens a separate window and returns its number.

        With `borderless=True` the system draws no title bar, which is what an
        application that paints its own frame wants (its own tab strip, for
        example).
        """
        self.win_title.append(title)
        self.win_w.append(width)
        self.win_h.append(height)
        self.win_html.append("")
        self.win_css.append("")
        self.win_alive.append(True)
        self.win_borderless.append(borderless)
        return len(self.win_title) - 1

    def move_window(self, n, x, y):
        """Moves a secondary window to that point on the desktop."""
        self.win_move_to.append(n)
        self.win_move_to.append(x)
        self.win_move_to.append(y)

    def win_action_at(self, n, x, y):
        """The `data-action` of the element at that point of a window.

        The same question `doc.action_at` answers for the main window, and what
        tells a tab strip which tab was grabbed.
        """
        if n < 0 or n >= len(self.win_doc) or self.win_doc[n] == 0:
            return ""
        return rd_cstr(lh.lh_action_at(self.win_doc[n], x, y))

    def win_element_rect(self, n, selector):
        """Where an element of a secondary window is, in its viewport."""
        if n < 0 or n >= len(self.win_doc) or self.win_doc[n] == 0:
            return False, 0.0, 0.0, 0.0, 0.0
        x = sdl.CBoxF()
        y = sdl.CBoxF()
        w = sdl.CBoxF()
        h = sdl.CBoxF()
        ok = lh.lh_element_rect(self.win_doc[n], selector, x, y, w, h)
        return ok != 0, x.v, y.v, w.v, h.v

    def win_hover_id(self, n):
        """The id of the element under that window's pointer."""
        if n < 0 or n >= len(self.win_doc) or self.win_doc[n] == 0:
            return ""
        return rd_cstr(lh.lh_hover_id(self.win_doc[n]))

    def window_rect(self, n):
        """Where a window is and how big it is, in screen coordinates.

        `n` equal to -1 is the main window. This tells you which window the
        pointer is over when a drag ends, or whether it ended over none.
        """
        if n < 0:
            return self.window_x, self.window_y, int(self.width), int(self.height)
        if n >= len(self.win_x):
            return 0, 0, 0, 0
        return self.win_x[n], self.win_y[n], self.win_w[n], self.win_h[n]

    def window_at(self, x, y):
        """The window under a desktop point: -1 the main one, -2 none.

        Secondary windows are checked first, because a new one sits on top.
        """
        for k in range(len(self.win_x) - 1, -1, -1):
            if not self.window_open(k):
                continue
            rx, ry, rw, rh = self.window_rect(k)
            if x >= rx and x < rx + rw and y >= ry and y < ry + rh:
                return k
        mx, my, mw, mh = self.window_rect(-1)
        if x >= mx and x < mx + mw and y >= my and y < my + mh:
            return -1
        return -2

    def set_window_content(self, n, html, css):
        """The content of a secondary window."""
        if n < 0 or n >= len(self.win_html):
            return
        self.win_html[n] = html
        self.win_css[n] = css

    def close_window(self, n):
        if n >= 0 and n < len(self.win_alive):
            self.win_alive[n] = False

    def window_open(self, n):
        return n >= 0 and n < len(self.win_alive) and self.win_alive[n]

    def clicks_of(self, n):
        """Actions triggered in that window during this frame."""
        out = []
        pre = str(n) + ":"
        for c in self.win_click:
            if c.find(pre) == 0:
                out.append(c[len(pre):])
        return out

    # ── system file dialogs ─────────────────────────────
    def open_file(self, many=False):
        """Opens the system dialog. It does not block: the answer arrives later."""
        lh_open_file_dialog(self.window, 1 if many else 0)

    def save_file(self):
        lh_save_file_dialog(self.window)

    def pick_folder(self):
        lh_pick_folder_dialog(self.window)

    def chosen_files(self):
        """What was chosen, or empty while there is no answer.

        The list is returned once and cleared, so the loop does not process it
        again on the next frame.
        """
        out = []
        if lh_dialog_state() != 2:
            return out
        n = lh_dialog_count()
        for i in range(n):
            out.append(rd_cstr(lh_dialog_path(i)))
        lh_dialog_clear()
        return out

    def dialog_cancelled(self):
        if lh_dialog_state() != 3:
            return False
        lh_dialog_clear()
        return True

    def scroll_of(self, id):
        """How far that container is scrolled."""
        for i in range(len(self.boxes_id)):
            if self.boxes_id[i] == id:
                return self.boxes_scroll[i]
        return 0.0

    def max_scroll_of(self, id):
        """How far that container can scroll."""
        for i in range(len(self.boxes_id)):
            if self.boxes_id[i] == id:
                return self.boxes_max[i]
        return 0.0

    def set_scroll(self, id, v):
        """Scrolls a container to that position, clamped to its maximum."""
        for i in range(len(self.boxes_id)):
            if self.boxes_id[i] == id:
                x = v
                if x < 0:
                    x = 0.0
                if x > self.boxes_max[i]:
                    x = self.boxes_max[i]
                self.boxes_scroll[i] = x
                return
        self.boxes_id.append(id)
        self.boxes_scroll.append(v if v > 0 else 0.0)
        self.boxes_max.append(0.0)


class View:
    """What a lumo application implements.

    A base class with empty implementations: subclass it and override what
    you need.
    """

    def html(self):
        """The document. Regenerated when the state changes."""
        return ""

    def css(self):
        """The style sheet. Read once per reload."""
        return ""

    def on_click(self, id):
        """A click on an element with an `id` or a `data-action`."""
        return None

    def on_key(self, key, text):
        """A key or a piece of typed text."""
        return None

    def on_frame(self, ctx, doc):
        """Called once per frame.

        `ctx` carries the time, the viewport, the pointer and the wheel, and
        lets you write `ctx.scroll` (for guided scrolling) and `ctx.rebuild`
        (to ask for the HTML to be regenerated). `doc` tells where any element
        is with `element_rect(selector)`, the equivalent of
        `getBoundingClientRect`.
        """
        return None

    def on_paint_bg(self, p, doc, w, h):
        """Free drawing behind the document: the equivalent of `<canvas>`.

        It receives the same painter the engine uses, so any geometry can be
        drawn. `doc.element_rect(selector)` gives any element's position, so
        the drawing can be anchored to the layout.
        """
        return None

    def on_paint_fg(self, p, doc, w, h):
        """Free drawing on top of the document: cursors, overlays."""
        return None


class Config:
    def __init__(self, title, width=1000, height=680):
        self.title = title
        self.width = width
        self.height = height
        self.scale = 2.0         # supersampling: 2 = smooth, 1 = fast
        self.bg = Color(10, 10, 13, 255)
        self.vsync = True
        self.resizable = True
        # Headless mode: useful for tests and automatic screenshots.
        self.max_frames = 0      # 0 = run until the window is closed
        self.shot_path = ""      # if not empty, the last frame is saved
        self.fake_mouse_x = -1.0 # simulated pointer (-1 = none)
        self.fake_mouse_y = -1.0
        self.fake_click_x = -1.0 # simulated click halfway through the run
        self.fake_click_y = -1.0
        self.force_size = False  # lay out at the requested size even if the window differs
        self.hide_cursor = False # hide the system pointer
        # Subpixel text antialiasing (ClearType style). For LCD panels with
        # horizontal RGB subpixels and no supersampling, because rescaling
        # destroys the subpixel structure: turning it on forces scale = 1.
        self.subpixel_text = False
        # User preferences, visible from the CSS through
        # `@media (prefers-reduced-motion: reduce)` y `(prefers-color-scheme: dark)`.
        self.reduced_motion = False
        self.dark_theme = True
        self.shot_at_ms = -1.0   # capture at that moment instead of by frame count
        # Keyboard navigation handled by the runtime: Tab and Shift+Tab move
        # the focus through the focusable elements and Enter activates it.
        self.tab_navigation = True
        # How many worker threads the background job pool runs. Two are enough
        # for an interface that queues something slow now and then; an
        # application whose work IS computation (a solver, an importer, a
        # batch of images) wants one per core. Fixed once, when the first job
        # is queued.
        self.job_workers = 2


class Fonts_:
    """Fonts registered in both the engine and the rasterizer."""

    def __init__(self):
        self.families: list[str] = []
        self.reg: list[str] = []
        self.bold: list[str] = []
        self.italic: list[str] = []
        self.fallback: list[bool] = []  # families in the fallback chain

    def add(self, family, regular, bold="", italic="", fallback=False):
        """Registers a family.

        With `fallback=True` the family also joins the glyph fallback chain:
        any character the family the CSS asked for cannot draw is looked up
        here, in registration order. That is what keeps an emoji or a CJK
        character from showing up as an empty box.
        """
        self.families.append(family)
        self.reg.append(regular)
        self.bold.append(bold)
        self.italic.append(italic)
        self.fallback.append(fallback)


def register_font_faces(css, doc, r):
    """Registers the fonts declared with `@font-face` in the CSS.

    Fonts can still be registered from code, which is handier when the app
    ships its own, but a sheet written for the web declares them here, and
    this lets such a sheet be used as is.
    """
    faces = parse_font_faces(css)
    alguna = False
    i = 0
    while i + 3 < len(faces):
        fam = faces[i]
        if r.reg.face_for(fam) < 0:
            r.reg.add(fam, faces[i + 1], faces[i + 2], faces[i + 3])
            doc.add_font(fam, faces[i + 1], faces[i + 2], faces[i + 3])
            alguna = True
        i = i + 4
    return alguna


def is_svg(path):
    n = len(path)
    if n < 4:
        return False
    return (path[n - 4] == "." and (path[n - 3] == "s" or path[n - 3] == "S")
            and (path[n - 2] == "v" or path[n - 2] == "V")
            and (path[n - 1] == "g" or path[n - 1] == "G"))


def request_pending_images(doc, want_path, want_win, scale, win):
    """Hands the images a document asked for to the loader thread.

    litehtml announces which URLs it needs while laying out. Decoding them
    inside the frame would make a view with a dozen images open with a
    visible stutter, so the work goes to the thread and the frame carries on.
    The document lays out without them and again as they arrive, which is
    exactly what a browser does.

    Each request remembers who asked for it, because each window has its own
    document and textures: the same file wanted by two windows is two
    requests, each registered where it belongs.
    """
    pend = doc.pending_images()
    if len(pend) == 0:
        return False
    for i in range(len(pend)):
        path = pend[i]
        already = False
        for k in range(len(want_path)):
            if want_path[k] == path and want_win[k] == win:
                already = True
                break
        if already:
            continue
        want_path.append(path)
        want_win.append(win)
        doc.loader_request(path, scale)
    doc.clear_pending_images()
    return True


def register_loaded_image(doc, r, ren, path, px, w, h, was_svg, scale):
    """Uploads a decoded image and tells the document its size.

    Creating the texture is the only part that cannot leave the loop: the
    renderer belongs to this thread. It is also the cheap part.

    SVGs are rasterized with the supersampling factor applied and registered
    at their logical size: layout treats them as an image of their natural
    size while the pixels carry the detail of the final resolution.
    """
    if px == 0:
        # Unreadable: registered at zero so it is not requested again.
        doc.register_image(path, 0, 0, -1)
        return
    tex = sdl.create_texture_rgba(ren, w, h, px)
    doc.free_image(px)
    if tex == 0:
        doc.register_image(path, 0, 0, -1)
        return
    r.images.append(tex)
    if was_svg:
        doc.register_image(path, int(float(w) / scale), int(float(h) / scale),
                           len(r.images) - 1)
    else:
        doc.register_image(path, w, h, len(r.images) - 1)


def move_focus(doc, focus, back):
    """The id of the element after (or before) the focused one.

    Walking the focusable elements in document order is what Tab does on the
    web. It wraps around at both ends, and with nothing focused it starts at
    the first, or at the last when going backwards.
    """
    els = doc.focusables()
    if len(els) == 0:
        return ""

    cur = -1
    if len(focus) > 0:
        for i in range(len(els)):
            if doc.element_id(els[i]) == focus:
                cur = i
                break

    next_ = 0
    if cur < 0:
        next_ = len(els) - 1 if back else 0
    else:
        next_ = cur - 1 if back else cur + 1
        if next_ < 0:
            next_ = len(els) - 1
        elif next_ >= len(els):
            next_ = 0
    return doc.element_id(els[next_])


def scroll_into_view(doc, id, scroll, viewport_h):
    """Scrolls just enough for that element to be visible.

    Tabbing to a field below the fold while the page stays still is the
    classic way a long form becomes unusable with the keyboard.
    """
    idx = doc.element_index(id)
    if idx < 0:
        return scroll
    ok, rx, ry, rw, rh = doc.element_doc_rect_idx(idx)
    if not ok:
        return scroll
    margin = 24.0
    top = ry - margin
    bottom = ry + rh + margin
    out = scroll
    if bottom > scroll + viewport_h:
        out = bottom - viewport_h
    if top < out:
        out = top
    if out < 0:
        out = 0.0
    return out


class _Win:
    """A live secondary window: its handles, its document and its animator."""

    def __init__(self, win, ren, doc, rnd, anim, painter):
        self.win = win
        self.ren = ren
        self.doc = doc
        self.rnd = rnd
        self.anim = anim
        self.painter = painter
        self.loaded = ""


def _cursor_index(wanted):
    """The system cursor (index in `curs`) matching the CSS name.

    An index rather than the string: the loop remembers the current cursor as
    an integer, and the name the engine returns each frame is freed at once
    instead of being kept.
    """
    if wanted == "pointer":
        return 1
    if wanted == "text":
        return 2
    if wanted == "crosshair":
        return 3
    if wanted == "move" or wanted == "grab" or wanted == "grabbing":
        return 4
    if wanted == "ns-resize" or wanted == "row-resize":
        return 5
    if wanted == "ew-resize" or wanted == "col-resize":
        return 6
    if wanted == "not-allowed" or wanted == "no-drop":
        return 7
    return 0


def _find_win(v, wid):
    """Which secondary window has that SDL id, or -1."""
    for k in range(len(v)):
        if v[k].win != 0 and sdl.window_id(v[k].win) == wid:
            return k
    return -1


def _grow(xs, n, value):
    while len(xs) < n:
        xs.append(value)


def run(app, cfg, fonts):
    """Opens the window and runs the loop until it is closed."""
    if not sdl.init_video():
        print("lumo: could not start SDL:", sdl.get_error())
        return
    if not sdl.ttf_init():
        print("lumo: could not start SDL_ttf:", sdl.get_error())
        return

    flags = 0
    if cfg.resizable:
        flags = flags | sdl.WINDOW_RESIZABLE
    win, ren = sdl.create_window(cfg.title, cfg.width, cfg.height, flags)
    if win == 0 or ren == 0:
        print("lumo: could not create the window:", sdl.get_error())
        return
    sdl.set_window_min_size(win, 240, 180)
    if cfg.hide_cursor:
        sdl.hide_cursor()
    # Without this SDL3 emits no text events and `on_key` would not receive
    # what is typed: only raw keycodes would arrive, with no accents, no
    # capitals and nothing that depends on the keyboard layout.
    sdl.start_text_input(win)
    sdl.set_blend_mode(ren)
    sdl.set_vsync(ren, cfg.vsync)

    # ── fonts: the same in the engine and the rasterizer ──
    scale_ = 1.0 if cfg.subpixel_text else cfg.scale
    doc = Document()
    doc.set_scale(scale_)
    registry = FontRegistry()
    for i in range(len(fonts.families)):
        face = doc.add_font(fonts.families[i], fonts.reg[i], fonts.bold[i],
                            fonts.italic[i])
        if fonts.fallback[i]:
            doc.add_fallback_font(face)
        registry.add(fonts.families[i], fonts.reg[i], fonts.bold[i],
                     fonts.italic[i])
    if len(fonts.families) > 0:
        doc.set_default_font(fonts.families[0], 16.0)

    renderer = Renderer(ren, registry, scale_)
    renderer.subpixel = cfg.subpixel_text
    anim = Animator()

    user_css = app.css()

    # The real size may differ from the requested one: the window manager
    # decides. `w`/`h` are CSS pixels (what layout sees) and the target texture
    # is multiplied by the scale, which is where the smoothing comes from.
    w, h = sdl.get_output_size(ren)
    # With `force_size` layout uses the requested size even if the manager
    # granted another: that is what makes screenshots reproducible.
    if cfg.force_size:
        w = cfg.width
        h = cfg.height
    target = sdl.create_target_texture(ren, int(float(w) * scale_),
                                       int(float(h) * scale_))
    sdl.set_texture_scale_linear(target)

    # The CSS is prepared for the current size: the math functions (`clamp`,
    # `calc`, `min`, `max`) are resolved against the current viewport. It is
    # redone when the size changes, so the result follows the window as it
    # would in a browser.
    css = resolve_css_math(resolve_css_vars(user_css), float(w), float(h))
    # The size it was resolved for: while it does not change, the CSS stays valid.
    css_w = w
    css_h = h
    doc.set_prefs(cfg.reduced_motion, cfg.dark_theme)
    anim.load(css)
    # Fonts declared with `@font-face` are registered before the first load:
    # otherwise layout would measure with the wrong font.
    register_font_faces(css, doc, renderer)

    # ── first load ───────────────────────────────────────
    want_path = []
    want_win = []
    # Background jobs in flight: the id the app knows and the one the pool gave.
    job_app_ids = []
    job_pool_ids = []
    doc.load(app.html(), css)
    doc.render(float(w), float(h))
    if request_pending_images(doc, want_path, want_win, scale_, -1):
        # On the very first layout it is worth waiting a moment: a small app
        # would otherwise flash once without its images. After this the loader
        # is never waited for again.
        until_ms = sdl.ticks_ms() + 120
        while len(want_path) > 0 and sdl.ticks_ms() < until_ms:
            while doc.loader_ready() > 0:
                gp, gpx, gw, gh, gsvg = doc.loader_take()
                if gpx == 0 and gp == "":
                    break
                for q in range(len(want_path)):
                    if want_path[q] == gp:
                        want_path.pop(q)
                        want_win.pop(q)
                        break
                register_loaded_image(doc, renderer, ren, gp, gpx, gw, gh, gsvg,
                                      scale_)
    doc.render(float(w), float(h))
    doc.build(0.0)
    anim.resolve(doc)

    ev = bytearray(sdl.EVENT_SIZE)
    ctx = Ctx()
    # A single painter for the window's whole life: its vertex buffers are
    # reused frame after frame instead of growing and being dropped each time.
    p = Painter(ren, scale_)

    running = True
    frame = 0
    mouse_x = cfg.fake_mouse_x
    mouse_y = cfg.fake_mouse_y
    if mouse_x >= 0:
        doc.mouse_move(mouse_x, mouse_y)

    pressed = False
    # What was pressed: kept here and not in the engine, because the document
    # is reloaded when the state changes and that clears its internal state.
    pressed_action = ""
    # Scroll of each `overflow: auto|scroll` container. The key is the HTML
    # `id`, not the index, so the scroll survives a document rebuild, just
    # like animations.
    sc_ids = []
    sc_val = []
    sc_valx = []
    # The last value handed to the app, to tell "the app moved it" from "the
    # app still has the previous frame's value".
    sc_seen = []
    buttons_ = 0     # mask of pressed mouse buttons
    # System cursors, created once.
    curs = [sdl.create_system_cursor(sdl.CURSOR_DEFAULT),
            sdl.create_system_cursor(sdl.CURSOR_POINTER),
            sdl.create_system_cursor(sdl.CURSOR_TEXT),
            sdl.create_system_cursor(sdl.CURSOR_CROSSHAIR),
            sdl.create_system_cursor(sdl.CURSOR_MOVE),
            sdl.create_system_cursor(sdl.CURSOR_NS_RESIZE),
            sdl.create_system_cursor(sdl.CURSOR_EW_RESIZE),
            sdl.create_system_cursor(sdl.CURSOR_NOT_ALLOWED)]
    cur_current = 0   # index in `curs`: 0 is the default cursor
    v: list[_Win] = []      # live secondary windows
    scroll_y = 0.0
    doc_h = 0.0
    last_ns = sdl.ticks_ns()
    start_ns = last_ns
    dirty = False

    # Per-phase clock, with `LUMO_TRACE=1`. A slow frame is slow for a specific
    # reason —rebuilding the HTML, measuring, animating or painting— and this
    # tells which. When off it costs nothing: one flag check per phase.
    trace = len(envvar("LUMO_TRACE")) > 0
    t_html = 0.0
    t_layout = 0.0
    t_anim = 0.0
    t_paint = 0.0
    t_bg = 0.0
    t_els = 0.0
    t_frames = 0
    t_mark = 0

    while running:
        # ── events ───────────────────────────────────────
        while sdl.poll_event(ev):
            t = sdl.ev_type(ev)
            if t == sdl.EVENT_QUIT:
                running = False
            elif t == sdl.EVENT_WINDOW_CLOSE:
                # Closing a secondary window does not end the program.
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    ctx.win_alive[k] = False
                else:
                    running = False
            elif t == sdl.EVENT_WINDOW_RESIZED:
                if cfg.force_size:
                    continue
                w, h = sdl.get_output_size(ren)
                sdl.destroy_texture(target)
                target = sdl.create_target_texture(ren, int(float(w) * scale_),
                                                   int(float(h) * scale_))
                sdl.set_texture_scale_linear(target)
                dirty = True
            elif t == sdl.EVENT_MOUSE_MOTION:
                # A secondary window tracks its own pointer: the app must be
                # able to read a drag that starts there just like one here.
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    _grow(ctx.win_mouse_x, k + 1, -1.0)
                    _grow(ctx.win_mouse_y, k + 1, -1.0)
                    ctx.win_mouse_x[k] = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                    ctx.win_mouse_y[k] = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                    dirty = True
                    continue
                # With a simulated pointer the real one is ignored: otherwise
                # the mouse of the machine running the test would override it.
                if cfg.fake_mouse_x >= 0:
                    continue
                mouse_x = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                mouse_y = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                # All in viewport coordinates: the shim adds the scroll.
                if doc.mouse_move(mouse_x, mouse_y):
                    dirty = True
            elif t == sdl.EVENT_MOUSE_DOWN:
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    _grow(ctx.win_mouse_x, k + 1, -1.0)
                    _grow(ctx.win_mouse_y, k + 1, -1.0)
                    _grow(ctx.win_pressed, k + 1, False)
                    ctx.win_mouse_x[k] = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                    ctx.win_mouse_y[k] = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                    ctx.win_pressed[k] = True
                    act_d = v[k].doc.action_at(ctx.win_mouse_x[k],
                                               ctx.win_mouse_y[k])
                    if len(act_d) > 0:
                        ctx.win_click.append(str(k) + ":down:" + act_d)
                    dirty = True
                    continue
                # The event carries its own coordinates: it does not depend on
                # a motion event having arrived first.
                mouse_x = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                mouse_y = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                btn = sdl.read_u8(ev, sdl.OFF_MOUSE_BUTTON)
                if btn >= 1 and btn <= 3:
                    buttons_ = buttons_ | (1 << (btn - 1))
                pressed = (buttons_ & 1) != 0
                if btn == 1:
                    pressed_action = doc.action_at(mouse_x, mouse_y)
                    doc.mouse_down(mouse_x, mouse_y)
            elif t == sdl.EVENT_MOUSE_UP:
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    ax2 = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                    ay2 = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                    _grow(ctx.win_mouse_x, k + 1, -1.0)
                    _grow(ctx.win_mouse_y, k + 1, -1.0)
                    _grow(ctx.win_pressed, k + 1, False)
                    ctx.win_mouse_x[k] = ax2
                    ctx.win_mouse_y[k] = ay2
                    ctx.win_pressed[k] = False
                    act = v[k].doc.action_at(ax2, ay2)
                    if len(act) > 0:
                        ctx.win_click.append(str(k) + ":" + act)
                    dirty = True
                    continue
                mouse_x = sdl.read_f32(ev, sdl.OFF_MOUSE_X)
                mouse_y = sdl.read_f32(ev, sdl.OFF_MOUSE_Y)
                btn = sdl.read_u8(ev, sdl.OFF_MOUSE_BUTTON)
                times_ = sdl.read_u8(ev, sdl.OFF_MOUSE_CLICKS)
                if btn >= 1 and btn <= 3:
                    buttons_ = buttons_ & ~(1 << (btn - 1))
                pressed = (buttons_ & 1) != 0
                id = doc.action_at(mouse_x, mouse_y)
                if btn == 1:
                    doc.mouse_up(mouse_x, mouse_y)
                # The full click also arrives raw: with position, button and
                # click count. `on_click(id)` is still the shortcut for the
                # simple case, but a context menu or a click on a canvas needs
                # this.
                ctx.clicks.append(Click(id, mouse_x, mouse_y, btn,
                                        times_ if times_ > 0 else 1,
                                        sdl.get_mods()))
                # A "button" click counts when released over the same element
                # it was pressed on, as on the web.
                if btn == 1 and len(id) > 0 and id == pressed_action:
                    app.on_click(id)
                    dirty = True
                if btn == 1:
                    pressed_action = ""
            elif t == sdl.EVENT_MOUSE_WHEEL:
                dy = sdl.read_f32(ev, sdl.OFF_WHEEL_Y)
                dx = sdl.read_f32(ev, sdl.OFF_WHEEL_X)

                # The wheel belongs to the window underneath, and a secondary
                # window scrolls its own document.
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    _grow(ctx.win_scroll, k + 1, 0.0)
                    vw_k, vh_k = sdl.get_output_size(v[k].ren)
                    new_s = ctx.win_scroll[k] - dy * 60.0
                    tope_w = v[k].doc.content_height() - float(vh_k)
                    if tope_w < 0:
                        tope_w = 0.0
                    if new_s < 0:
                        new_s = 0.0
                    if new_s > tope_w:
                        new_s = tope_w
                    ctx.win_scroll[k] = new_s
                    dirty = True
                    continue

                ctx.wheel_dy = ctx.wheel_dy + dy
                ctx.wheel_dx = ctx.wheel_dx + dx
                # As in a browser: the wheel goes first to the deepest
                # self-scrolling container under the pointer, and only when
                # there is none, or it reached its limit, does the page move.
                consumed = False
                if not ctx.capture_wheel and mouse_x >= 0:
                    chain_ = doc.elements_at(mouse_x, mouse_y)
                    for ci in range(len(chain_)):
                        e = chain_[ci]
                        is_sc, ch_, bh_, cw_, bw_ = doc.scroll_info(e)
                        if not is_sc:
                            continue
                        limit = ch_ - bh_
                        limit_x = cw_ - bw_
                        if limit <= 0 and limit_x <= 0:
                            continue
                        key_ = doc.element_id(e)
                        if len(key_) == 0:
                            continue
                        k2 = -1
                        for q in range(len(sc_ids)):
                            if sc_ids[q] == key_:
                                k2 = q
                                break
                        if k2 < 0:
                            sc_ids.append(key_)
                            sc_val.append(0.0)
                            sc_valx.append(0.0)
                            k2 = len(sc_ids) - 1
                        # With Shift, or when the container can only move
                        # horizontally, the wheel scrolls in x: what a browser
                        # does.
                        is_h = dx != 0 or (sdl.get_mods() & sdl.KMOD_SHIFT) != 0
                        if limit <= 0:
                            is_h = True
                        if is_h and limit_x > 0:
                            d = dx if dx != 0 else dy
                            nhx = sc_valx[k2] - d * 60.0
                            if nhx < 0:
                                nhx = 0.0
                            if nhx > limit_x:
                                nhx = limit_x
                            if nhx != sc_valx[k2]:
                                sc_valx[k2] = nhx
                                consumed = True
                                dirty = True
                        elif limit > 0:
                            new_ = sc_val[k2] - dy * 60.0
                            if new_ < 0:
                                new_ = 0.0
                            if new_ > limit:
                                new_ = limit
                            if new_ != sc_val[k2]:
                                sc_val[k2] = new_
                                consumed = True
                                dirty = True
                        break
                if consumed:
                    continue
                if not ctx.capture_wheel:
                    scroll_y = scroll_y - dy * 60.0
                    if scroll_y < 0:
                        scroll_y = 0.0
                    max_scroll = doc_h - float(h)
                    if max_scroll < 0:
                        max_scroll = 0.0
                    if scroll_y > max_scroll:
                        scroll_y = max_scroll
            elif t == sdl.EVENT_KEY_DOWN or t == sdl.EVENT_KEY_UP:
                kc = sdl.read_u32(ev, sdl.OFF_KEY_KEYCODE)
                mods = sdl.read_u16(ev, sdl.OFF_KEY_MOD)
                rep = sdl.read_u8(ev, sdl.OFF_KEY_REPEAT) != 0

                # Which window is typing: the system says so, and each has its
                # own focus, so Tab in a detached panel walks that panel.
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                if k >= 0:
                    _grow(ctx.win_focus, k + 1, "")
                    used = False
                    if (cfg.tab_navigation and not ctx.capture_tab
                            and t == sdl.EVENT_KEY_DOWN):
                        if kc == 9:
                            back_k = (mods & sdl.KMOD_SHIFT) != 0
                            nx = move_focus(v[k].doc, ctx.win_focus[k], back_k)
                            if len(nx) > 0:
                                ctx.win_focus[k] = nx
                            used = True
                        elif kc == 13 and len(ctx.win_focus[k]) > 0:
                            fi = v[k].doc.element_index(ctx.win_focus[k])
                            if fi >= 0:
                                fa = v[k].doc.element_action(fi)
                                if len(fa) > 0:
                                    ctx.win_click.append(str(k) + ":" + fa)
                                    used = True
                    if not used:
                        ctx.keys.append(KeyEv(k, kc, "",
                                              t == sdl.EVENT_KEY_DOWN, rep, mods))
                        if t == sdl.EVENT_KEY_DOWN:
                            app.on_key(kc, "")
                    dirty = True
                    continue

                # Keyboard navigation, unless the app took it over. Tab walks
                # the focusable elements and Enter activates the focused one,
                # the contract of any desktop interface. The event is not
                # forwarded when the runtime consumed it, so the app never sees
                # a Tab it did not ask for.
                consumed = False
                if (cfg.tab_navigation and not ctx.capture_tab
                        and t == sdl.EVENT_KEY_DOWN):
                    if kc == 9:      # Tab
                        back = (mods & sdl.KMOD_SHIFT) != 0
                        next_id = move_focus(doc, ctx.focus, back)
                        if len(next_id) > 0:
                            ctx.focus = next_id
                            scroll_y = scroll_into_view(doc, next_id, scroll_y,
                                                        float(h))
                            ctx.scroll = scroll_y
                        consumed = True
                    elif kc == 13 and len(ctx.focus) > 0:    # Enter
                        idx = doc.element_index(ctx.focus)
                        if idx >= 0:
                            action = doc.element_action(idx)
                            if len(action) > 0:
                                app.on_click(action)
                                consumed = True

                if not consumed:
                    ctx.keys.append(KeyEv(-1, kc, "",
                                          t == sdl.EVENT_KEY_DOWN, rep, mods))
                    if t == sdl.EVENT_KEY_DOWN:
                        app.on_key(kc, "")
                dirty = True
            elif t == sdl.EVENT_TEXT_EDITING:
                # Composition in progress: shown, but not committed.
                ctx.composing = sdl.read_cstring(ev, sdl.OFF_TEXT_PTR)
                dirty = True
            elif t == sdl.EVENT_TEXT_INPUT:
                ctx.composing = ""
                txt = sdl.read_cstring(ev, sdl.OFF_TEXT_PTR)
                k = _find_win(v, sdl.read_u32(ev, sdl.OFF_WINDOW_ID))
                ctx.keys.append(KeyEv(k, 0, txt, True, False, sdl.get_mods()))
                app.on_key(0, txt)
                dirty = True
            elif t == sdl.EVENT_DROP_FILE or t == sdl.EVENT_DROP_TEXT:
                # Drag and drop: the file path or the text arrives.
                ctx.dropped.append(
                    sdl.read_cstring_at(sdl.read_ptr(ev, sdl.OFF_DROP_DATA)))
                dirty = True
            elif t == sdl.EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
                # The monitor or its scale changed: layout depends on it.
                dirty = True

        # ── time ─────────────────────────────────────────
        # The clock is in nanoseconds and dt comes from it: at 240 Hz a frame
        # lasts 4.16 ms, and rounded to the millisecond animation would
        # stutter. `time_ms` counts from start, not from SDL_Init.
        now_ns = sdl.ticks_ns()
        dt = float(now_ns - last_ns) / 1000000.0
        if dt > 100:
            dt = 100.0   # after a long pause, do not skip the whole animation
        last_ns = now_ns

        ctx.window = win
        ctx.dt_ms = dt
        ctx.time_ms = float(now_ns - start_ns) / 1000000.0
        ctx.width = float(w)
        ctx.height = float(h)
        ctx.mouse_x = mouse_x
        ctx.mouse_y = mouse_y
        ctx.pressed = pressed
        ctx.scroll = scroll_y
        doc_h = doc.content_height()
        ctx.doc_height = doc_h
        ctx.rebuild = False

        # Where everything is on the desktop: the pointer and each window. A
        # drag across windows needs a common frame of reference, and that is
        # the screen.
        gmx, gmy = sdl.get_global_mouse()
        ctx.global_mouse_x = gmx
        ctx.global_mouse_y = gmy
        wpx, wpy = sdl.get_window_position(win)
        ctx.window_x = wpx
        ctx.window_y = wpy
        nwin = len(ctx.win_title)
        _grow(ctx.win_x, nwin, 0)
        _grow(ctx.win_y, nwin, 0)
        _grow(ctx.win_mouse_x, nwin, -1.0)
        _grow(ctx.win_mouse_y, nwin, -1.0)
        _grow(ctx.win_pressed, nwin, False)
        _grow(ctx.win_doc, nwin, 0)
        _grow(ctx.win_id, nwin, 0)
        for k in range(len(v)):
            if v[k].win != 0:
                vx, vy = sdl.get_window_position(v[k].win)
                ctx.win_x[k] = vx
                ctx.win_y[k] = vy
                ctx.win_doc[k] = v[k].doc.ctx
                ctx.win_id[k] = sdl.window_id(v[k].win)
            else:
                ctx.win_doc[k] = 0

        # Jobs that finished on a thread: handed to the app here, the only
        # place where touching its state is safe, and the frame is marked dirty
        # so the interface is redrawn with what arrived.
        ctx.jobs_done = []
        while doc.job_ready() > 0:
            gid, gkind, gres = doc.job_take()
            if gid == 0:
                break
            app_id = gid
            for q in range(len(job_pool_ids)):
                if job_pool_ids[q] == gid:
                    app_id = job_app_ids[q]
                    job_pool_ids.pop(q)
                    job_app_ids.pop(q)
                    break
            ctx.jobs_done.append(JobDone(app_id, gkind, gres))
            dirty = True

        app.on_frame(ctx, doc)

        # What the app queued during this frame goes to the thread pool.
        for q in range(len(ctx.jobs_started)):
            pool_id = doc.job_start(ctx.jobs_started[q], ctx.jobs_payload[q],
                                    cfg.job_workers)
            job_app_ids.append(ctx.jobs_id[q])
            job_pool_ids.append(pool_id)
        ctx.jobs_started = []
        ctx.jobs_payload = []
        ctx.jobs_id = []

        # The app may have moved the scroll or asked for a reload.
        scroll_before = scroll_y
        scroll_y = ctx.scroll
        if scroll_y < 0:
            scroll_y = 0.0
        limit = doc_h - float(h)
        if limit < 0:
            limit = 0.0
        if scroll_y > limit:
            scroll_y = limit
        # The content moved under the pointer: `:hover` must update even
        # though the mouse did not move, as in a browser.
        if scroll_y != scroll_before and mouse_x >= 0:
            doc.build(scroll_y)
            doc.mouse_move(mouse_x, mouse_y)
        if ctx.rebuild:
            dirty = True

        # A window the app asked to move: this is how a detached panel lands
        # where it was dropped.
        mi = 0
        while mi + 2 < len(ctx.win_move_to):
            wn = ctx.win_move_to[mi]
            if wn >= 0 and wn < len(v) and v[wn].win != 0:
                sdl.set_window_position(v[wn].win, ctx.win_move_to[mi + 1],
                                        ctx.win_move_to[mi + 2])
                sdl.raise_window(v[wn].win)
            mi = mi + 3
        ctx.win_move_to = []

        # ── the app's requests to the window ─────────────
        if len(ctx.title_req) > 0:
            sdl.set_window_title(win, ctx.title_req)
            ctx.title_req = ""
        if ctx.fullscreen >= 0:
            sdl.set_window_fullscreen(win, ctx.fullscreen == 1)
            ctx.fullscreen = -1

        # ── cursor: the one the app asks for, or the CSS one ──
        # This is what makes a button feel like a button. `cursor:pointer`
        # comes from the CSS by the same path as in a browser: litehtml
        # resolves the property of the element under the pointer and here it
        # is translated into the system cursor.
        if len(ctx.cursor) > 0:
            cur_want = _cursor_index(ctx.cursor)
        else:
            css_cursor = doc.cursor()
            cur_want = _cursor_index(css_cursor)
        if cur_want != cur_current:
            cur_current = cur_want
            sdl.set_cursor(curs[cur_want])

        # This frame's input has been consumed.
        ctx.wheel_dy = 0.0
        ctx.wheel_dx = 0.0
        ctx.clicks = []
        ctx.keys = []
        ctx.dropped = []
        ctx.buttons = buttons_
        ctx.mods = sdl.get_mods()

        # Images the threads finished. Each result goes to the document that
        # asked for it, which can be any of the windows. Uploading is cheap and
        # belongs to this thread, but layout must be redone now that the real
        # size is known.
        while doc.loader_ready() > 0:
            ip, ipx, iw, ih, isvg = doc.loader_take()
            if ipx == 0 and ip == "":
                break
            owner = -1
            for q in range(len(want_path)):
                if want_path[q] == ip:
                    owner = want_win[q]
                    want_path.pop(q)
                    want_win.pop(q)
                    break
            if owner >= 0 and owner < len(v) and v[owner].win != 0:
                register_loaded_image(v[owner].doc, v[owner].rnd, v[owner].ren,
                                      ip, ipx, iw, ih, isvg, scale_)
                v[owner].loaded = ""   # lay out again with the real size
            else:
                register_loaded_image(doc, renderer, ren, ip, ipx, iw, ih, isvg,
                                      scale_)
            dirty = True

        # ── reload only when something changed ───────────
        if dirty:
            # The CSS is redone against the current viewport: that is what makes
            # `clamp(...vw...)` respond to the window size. Its only inputs are
            # the sheet and that size, so it is only redone when the size
            # changes, instead of reparsing the whole sheet every frame.
            if w != css_w or h != css_h:
                css_w = w
                css_h = h
                new_css = resolve_css_math(resolve_css_vars(user_css), float(w),
                                           float(h))
                if new_css != css:
                    css = new_css
                    anim.load(css)
                    if register_font_faces(css, doc, renderer):
                        dirty = True
            if trace:
                t_mark = sdl.ticks_ns()
            page = app.html()
            if trace:
                t_html = t_html + float(sdl.ticks_ns() - t_mark) / 1000000.0
                t_mark = sdl.ticks_ns()
            doc.load(page, css)
            doc_h = doc.render(float(w), float(h))
            if trace:
                t_layout = t_layout + float(sdl.ticks_ns() - t_mark) / 1000000.0
            # New images go to the loader; the document lays out without them
            # and again when they arrive.
            request_pending_images(doc, want_path, want_win, scale_, -1)
            anim.resolve(doc)
            # The document is new: it must be told again where the pointer is,
            # or the CSS `:hover`s would switch off until the next mouse move.
            if mouse_x >= 0:
                doc.build(scroll_y)
                doc.mouse_move(mouse_x, mouse_y)
            dirty = False

        # If the app changed the value by hand, its value wins. The comparison
        # is against what was handed to it, not the current state: otherwise
        # the old value the app still holds would override what the wheel just
        # moved in this same frame.
        for q in range(len(ctx.boxes_id)):
            k2 = -1
            for r in range(len(sc_ids)):
                if sc_ids[r] == ctx.boxes_id[q]:
                    k2 = r
                    break
            delivered = ctx.boxes_scroll[q]
            if k2 < 0:
                sc_ids.append(ctx.boxes_id[q])
                sc_val.append(delivered)
                sc_seen.append(delivered)
            elif k2 < len(sc_seen) and delivered != sc_seen[k2]:
                sc_val[k2] = delivered
                dirty = True

        # The scrolling containers, resolved to this document's indices. They
        # are cleared, not replaced: they are the renderer's internal lists.
        renderer.scroll_el.clear()
        renderer.scroll_off.clear()
        renderer.scroll_max.clear()
        renderer.scroll_offx.clear()
        renderer.scroll_maxx.clear()
        _grow(sc_valx, len(sc_ids), 0.0)
        for q in range(len(sc_ids)):
            e = doc.element_index(sc_ids[q])
            if e < 0:
                continue
            is_sc, ch_, bh_, cw_, bw_ = doc.scroll_info(e)
            limit2 = ch_ - bh_ if is_sc else 0.0
            if limit2 < 0:
                limit2 = 0.0
            if sc_val[q] > limit2:
                sc_val[q] = limit2
            limit_x = cw_ - bw_ if is_sc else 0.0
            if limit_x < 0:
                limit_x = 0.0
            if sc_valx[q] > limit_x:
                sc_valx[q] = limit_x
            renderer.scroll_el.append(e)
            renderer.scroll_off.append(sc_val[q])
            renderer.scroll_max.append(limit2)
            renderer.scroll_offx.append(sc_valx[q])
            renderer.scroll_maxx.append(limit_x)

        # And back to the app, so it can read them.
        ctx.boxes_id = []
        ctx.boxes_scroll = []
        ctx.boxes_max = []
        sc_seen = []
        for q in range(len(sc_ids)):
            e2 = doc.element_index(sc_ids[q])
            if e2 < 0:
                continue
            is_sc2, ch2, bh2, cw2, bw2 = doc.scroll_info(e2)
            lim2 = ch2 - bh2 if is_sc2 else 0.0
            ctx.boxes_id.append(sc_ids[q])
            ctx.boxes_scroll.append(sc_val[q])
            ctx.boxes_max.append(lim2 if lim2 > 0 else 0.0)
            sc_seen.append(sc_val[q])

        # ── position: sticky ─────────────────────────────
        # Resolved here and not in layout because it depends on the scroll:
        # the element shifts just enough not to cross its edge, and lets go
        # once its container has scrolled past.
        renderer.sticky_el.clear()
        renderer.sticky_dy.clear()
        n_els = doc.element_count()
        for e in range(n_els):
            is_st, st_top = doc.sticky_info(e)
            if not is_st:
                continue
            ok_b, bx, by, bw, bh = doc.element_doc_rect_idx(e)
            if not ok_b:
                continue
            viewport_y = by - scroll_y
            if viewport_y >= st_top:
                continue
            dy = st_top - viewport_y
            # It does not leave its container: when that ends, it takes it along.
            parent = doc.element_parent(e)
            if parent >= 0:
                ok_p, px, py, pw, ph = doc.element_doc_rect_idx(parent)
                if ok_p:
                    margin = (py + ph) - (by + bh)
                    if dy > margin:
                        dy = margin if margin > 0 else 0.0
            renderer.sticky_el.append(e)
            renderer.sticky_dy.append(dy)

        doc.build(scroll_y)

        # ── animations (they do not touch the layout) ────
        # The app decides the focus: here the id is only translated to an element.
        anim.focused = doc.element_index(ctx.focus) if len(ctx.focus) > 0 else -1
        if anim.focused >= 0:
            ok_f, fx_, fy_, fw_, fh_ = doc.element_box(anim.focused)
            if ok_f:
                sdl.set_text_input_area(win, int(fx_), int(fy_), int(fw_),
                                        int(fh_), 0)
        ctx.scale_ui = sdl.get_display_scale(win)
        if trace:
            t_mark = sdl.ticks_ns()
        chain = anim.elements_at(doc, mouse_x, mouse_y)
        fx = anim.update(doc, dt, chain, pressed)
        if trace:
            t_anim = t_anim + float(sdl.ticks_ns() - t_mark) / 1000000.0
            t_mark = sdl.ticks_ns()

        # Some properties cannot be resolved at paint time because they change
        # the size of things; `letter-spacing` is the classic one. When one of
        # them moved this frame, the value goes back to litehtml and the
        # document is measured and built again before painting, which is what
        # a browser does on every frame of a layout animation.
        if anim.layout_dirty and doc.flush_layout_styles():
            doc_h = doc.render(float(w), float(h))
            doc.build(scroll_y)

        # ── painting ─────────────────────────────────────
        sdl.set_render_target(ren, target)
        sdl.set_draw_color(ren, cfg.bg.r, cfg.bg.g, cfg.bg.b, cfg.bg.a)
        sdl.clear(ren)

        p.begin_frame()
        renderer.set_target(target)
        app.on_paint_bg(p, doc, float(w), float(h))
        p.flush()
        if trace:
            t_bg = t_bg + float(sdl.ticks_ns() - t_mark) / 1000000.0
            t_mark = sdl.ticks_ns()
        renderer.paint(p, doc, fx)
        if trace:
            t_els = t_els + float(sdl.ticks_ns() - t_mark) / 1000000.0
            t_mark = sdl.ticks_ns()
        app.on_paint_fg(p, doc, float(w), float(h))
        p.flush()

        sdl.set_render_target(ren, 0)
        sdl.set_draw_color(ren, 0, 0, 0, 255)
        sdl.clear(ren)
        sdl.render_texture(ren, target, sdl.FRect(0.0, 0.0, float(w), float(h)))
        sdl.present(ren)
        renderer.fonts.end_frame()
        if trace:
            t_paint = t_paint + float(sdl.ticks_ns() - t_mark) / 1000000.0
            t_frames = t_frames + 1

        # ── secondary windows ────────────────────────────
        # Each with its own document and renderer, on the same engine. They are
        # created when the app declares them, reloaded when their HTML changes
        # and destroyed when closed.
        ctx.win_click = []
        while len(v) < len(ctx.win_title):
            k = len(v)
            flags2 = sdl.WINDOW_RESIZABLE
            if k < len(ctx.win_borderless) and ctx.win_borderless[k]:
                flags2 = flags2 | sdl.WINDOW_BORDERLESS
            w2, r2 = sdl.create_window(ctx.win_title[k], ctx.win_w[k],
                                       ctx.win_h[k], flags2)
            d2 = Document()
            d2.set_scale(scale_)
            for q in range(len(fonts.families)):
                face2 = d2.add_font(fonts.families[q], fonts.reg[q],
                                    fonts.bold[q], fonts.italic[q])
                if fonts.fallback[q]:
                    d2.add_fallback_font(face2)
            if len(fonts.families) > 0:
                d2.set_default_font(fonts.families[0], 16.0)
            reg2 = FontRegistry()
            for q in range(len(fonts.families)):
                reg2.add(fonts.families[q], fonts.reg[q], fonts.bold[q],
                         fonts.italic[q])
            v.append(_Win(w2, r2, d2, Renderer(r2, reg2, scale_), Animator(),
                          Painter(r2, scale_)))
            _grow(ctx.win_scroll, len(v), 0.0)
            _grow(ctx.win_focus, len(v), "")
            sdl.start_text_input(w2)

        for k in range(len(v)):
            if v[k].win == 0:
                continue
            if not ctx.win_alive[k]:
                sdl.destroy_window(v[k].win)
                v[k].win = 0
                continue
            vw_k, vh_k = sdl.get_output_size(v[k].ren)
            stamp = ctx.win_html[k] + "\x01" + ctx.win_css[k]
            if stamp != v[k].loaded:
                # The CSS goes through the same preprocessing as the main
                # window's, so `var()`, `clamp()` and the rest behave the same
                # here, and the animator is reloaded with it.
                css_k = resolve_css_math(resolve_css_vars(ctx.win_css[k]),
                                         float(vw_k), float(vh_k))
                v[k].doc.load(ctx.win_html[k], css_k)
                v[k].anim.load(css_k)
                v[k].loaded = stamp
                request_pending_images(v[k].doc, want_path, want_win, scale_, k)
            v[k].doc.render(float(vw_k), float(vh_k))

            _grow(ctx.win_scroll, k + 1, 0.0)
            max_k = v[k].doc.content_height() - float(vh_k)
            if max_k < 0:
                max_k = 0.0
            if ctx.win_scroll[k] > max_k:
                ctx.win_scroll[k] = max_k
            v[k].doc.build(ctx.win_scroll[k])
            v[k].anim.resolve(v[k].doc)

            # This window's pointer drives its `:hover` and its cursor,
            # exactly as in the main window.
            mxk = ctx.win_mouse_x[k] if k < len(ctx.win_mouse_x) else -1.0
            myk = ctx.win_mouse_y[k] if k < len(ctx.win_mouse_y) else -1.0
            if mxk >= 0:
                v[k].doc.mouse_move(mxk, myk)
            chain_k = v[k].anim.elements_at(v[k].doc, mxk, myk)
            pressed_k = ctx.win_pressed[k] if k < len(ctx.win_pressed) else False
            _grow(ctx.win_focus, k + 1, "")
            v[k].anim.focused = (v[k].doc.element_index(ctx.win_focus[k])
                                 if len(ctx.win_focus[k]) > 0 else -1)
            fx_k = v[k].anim.update(v[k].doc, dt, chain_k, pressed_k)
            if v[k].anim.layout_dirty and v[k].doc.flush_layout_styles():
                v[k].doc.render(float(vw_k), float(vh_k))
                v[k].doc.build(ctx.win_scroll[k])
                fx_k = v[k].anim.update(v[k].doc, 0.0, chain_k, pressed_k)

            sdl.set_render_target(v[k].ren, 0)
            sdl.set_draw_color(v[k].ren, cfg.bg.r, cfg.bg.g, cfg.bg.b, 255)
            sdl.clear(v[k].ren)
            v[k].painter.begin_frame()
            p2 = v[k].painter
            v[k].rnd.set_target(0)
            v[k].rnd.paint(p2, v[k].doc, fx_k)
            p2.flush()
            sdl.present(v[k].ren)
            v[k].rnd.fonts.end_frame()

        frame = frame + 1
        # Capture by time: snapshots an animation at an exact moment,
        # regardless of how many frames fit in a second.
        by_time = cfg.shot_at_ms >= 0 and ctx.time_ms >= cfg.shot_at_ms
        # A simulated click, to test the app without a screen. Real SDL events
        # are queued, so the loop processes them along the same path as a real
        # click; press and release are ten frames apart, the case where the
        # document is reloaded in between.
        if cfg.fake_click_x >= 0:
            if frame == cfg.max_frames // 2:
                sdl.push_mouse_event(sdl.EVENT_MOUSE_MOTION, cfg.fake_click_x,
                                     cfg.fake_click_y)
                sdl.push_mouse_event(sdl.EVENT_MOUSE_DOWN, cfg.fake_click_x,
                                     cfg.fake_click_y)
            elif frame == cfg.max_frames // 2 + 10:
                sdl.push_mouse_event(sdl.EVENT_MOUSE_UP, cfg.fake_click_x,
                                     cfg.fake_click_y)

        if (cfg.max_frames > 0 and frame >= cfg.max_frames) or by_time:
            if len(cfg.shot_path) > 0:
                # Read from the target texture rather than the window, so the
                # capture comes out at layout size and full resolution.
                sdl.set_render_target(ren, target)
                ok_shot = sdl.save_screenshot(ren, cfg.shot_path)
                sdl.set_render_target(ren, 0)
                if not ok_shot:
                    print("lumo: could not save the screenshot:", sdl.get_error())
            running = False

    if trace and t_frames > 0:
        n_ = float(t_frames)
        print("lumo: " + str(t_frames) + " fotogramas; ms/fotograma  html="
              + str(round(t_html / n_, 3)) + "  maqueta="
              + str(round(t_layout / n_, 3)) + "  anima="
              + str(round(t_anim / n_, 3)) + "  pinta="
              + str(round(t_paint / n_, 3)) + "  (fondo="
              + str(round(t_bg / n_, 3)) + " elementos="
              + str(round(t_els / n_, 3)) + ")")

    for k in range(len(v)):
        if v[k].win != 0:
            sdl.destroy_window(v[k].win)

    for i in range(len(renderer.images)):
        sdl.destroy_texture(renderer.images[i])
    renderer.close()
    doc.close()
    sdl.destroy_texture(target)
    doc.job_stop()
    doc.loader_stop()
    sdl.destroy_window(win)
    sdl.ttf_quit()
    sdl.quit_sdl()
