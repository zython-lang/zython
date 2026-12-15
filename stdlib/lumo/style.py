"""
lumo.style — colours, units and chainable styles.

The aim is that writing a style reads as close as possible to writing CSS.

    S().bg(rgb(0x1A1A1F)).pad(24).gap(12).radius(10).grow(1)

Each method returns a modified copy, so chaining has no surprises. In Python
an object is a reference, so the copy is explicit, with `_copy()`: the same
difference that calls for `list(xs)` instead of `ys = xs`.
"""


def _f(v):
    """A number from the public API, as a float.

    The conversion is explicit so that `pad(24)` stores the same value compiled
    with Zython as run with Python.
    """
    return float(v)


def clampf(v, lo, hi):
    if v < lo:
        return lo
    if v > hi:
        return hi
    return v


def _u8(v):
    """A colour channel: an integer from 0 to 255.

    Rounded, not truncated: a blend that gives 50.99999 is 51, so the result
    does not depend on the last bit of the computation (a fused multiply-add
    can change it)."""
    n = int(v + 0.5) if v >= 0 else 0
    if n < 0:
        return 0
    if n > 255:
        return 255
    return n


class Color:
    """An RGBA colour. Immutable: never modified after it is created.

    That is not just a convention: it is what lets Zython emit it as a value
    (a struct of four floats) instead of a heap object, so creating one
    allocates nothing, there is nothing to free and it cannot leak. That is why
    there is no `set`: whoever needs another colour creates another one.
    """

    def __init__(self, r, g, b, a):
        self.r = _u8(r)
        self.g = _u8(g)
        self.b = _u8(b)
        self.a = _u8(a)

    def alpha(self, a):
        """The same colour with another opacity (0..1)."""
        return Color(self.r, self.g, self.b, clampf(a, 0.0, 1.0) * 255.0)

    def mix(self, other, t):
        """Linear interpolation: t=0 is self, t=1 is other."""
        k = clampf(t, 0.0, 1.0)
        # A Color is never modified after creation, so at both ends the
        # existing one can be returned instead of making an equal one. It
        # matters: a transition at rest blends with k=1 on every frame and
        # every channel, which would be one throwaway object per channel and
        # frame.
        if k >= 1.0:
            return other
        if k <= 0.0:
            return self
        return Color(
            self.r + (other.r - self.r) * k,
            self.g + (other.g - self.g) * k,
            self.b + (other.b - self.b) * k,
            self.a + (other.a - self.a) * k,
        )

    def lighten(self, t):
        return self.mix(Color(255, 255, 255, self.a), t)

    def darken(self, t):
        return self.mix(Color(0, 0, 0, self.a), t)

    def is_clear(self):
        return self.a == 0

    def __eq__(self, other):
        return (self.r == other.r and self.g == other.g
                and self.b == other.b and self.a == other.a)

    def __repr__(self):
        return "Color(" + str(self.r) + ", " + str(self.g) + ", " + str(self.b) + ", " + str(self.a) + ")"


# Transparent, created once. A Color is never modified after creation, so
# everything that starts "without a colour" can point here instead of making
# its own. With one effects structure per element and frame, that saves seven
# identical objects per element.
CLEAR = Color(0, 0, 0, 0)


def rgb(hex):
    """rgb(0xFF5B28), as in CSS."""
    return Color((hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF, 255)


def rgba(hex, a):
    c = rgb(hex)
    return Color(c.r, c.g, c.b, clampf(a, 0.0, 1.0) * 255.0)


def transparent():
    """The null colour. A function rather than a constant on purpose: a
    module-level shared object could be mutated from anywhere."""
    return Color(0, 0, 0, 0)


# ─────────────────────────────────────────────────────────────
# Size units
# ─────────────────────────────────────────────────────────────
SIZE_AUTO = 0   # whatever the content takes
SIZE_PX = 1     # fixed pixels
SIZE_PCT = 2    # % of the parent
SIZE_FILL = 3   # all the free space


class Size:
    def __init__(self, kind, value):
        self.kind = kind
        self.value = value

    def __eq__(self, other):
        return self.kind == other.kind and self.value == other.value

    def __repr__(self):
        return "Size(" + str(self.kind) + ", " + str(self.value) + ")"


def auto():
    return Size(SIZE_AUTO, 0.0)


def px(v):
    return Size(SIZE_PX, _f(v))


def pct(v):
    return Size(SIZE_PCT, _f(v))


def fill():
    return Size(SIZE_FILL, 0.0)


# ─────────────────────────────────────────────────────────────
# Alignment (the flexbox equivalents)
# ─────────────────────────────────────────────────────────────
START = 0
CENTER = 1
END = 2
STRETCH = 3
BETWEEN = 4
AROUND = 5

ROW = 0
COL = 1

# Easing curves
EASE_LINEAR = 0
EASE_OUT_CUBIC = 1
EASE_IN_OUT_CUBIC = 2
EASE_OUT_BACK = 3
EASE_SPRING = 4
EASE_OUT_EXPO = 5

# Entrance and continuous animations
ANIM_NONE = 0
ANIM_FADE_IN = 1
ANIM_SLIDE_UP = 2
ANIM_SLIDE_LEFT = 3
ANIM_SCALE_IN = 4
ANIM_PULSE = 5
ANIM_SPIN = 6
ANIM_FLOAT = 7
ANIM_SHIMMER = 8

# Text alignment inside its box
TEXT_LEFT = 0
TEXT_CENTER = 1
TEXT_RIGHT = 2


class Style:
    def __init__(self):
        # box
        self.w = auto()
        self.h = auto()
        self.min_w = 0.0
        self.min_h = 0.0
        self.max_w = 0.0
        self.pad_t = 0.0
        self.pad_r = 0.0
        self.pad_b = 0.0
        self.pad_l = 0.0
        self.gap_v = 0.0
        self.grow_v = 0.0
        # layout
        self.dir = COL
        self.align = START
        self.justify = START
        self.wrap_text = False
        self.scroll = False
        # painting
        self.bg_color = transparent()
        self.fg_color = Color(235, 235, 240, 255)
        self.border_w = 0.0
        self.border_color = transparent()
        self.radius_v = 0.0
        self.shadow_v = 0.0
        self.opacity_v = 1.0
        # text
        self.font_size = 15.0
        self.font_bold = False
        self.text_align = TEXT_LEFT
        self.line_height = 1.35
        # gradients
        self.has_grad = False
        self.grad_from = transparent()
        self.grad_to = transparent()
        self.grad_angle = 180.0
        # transform
        self.tx = 0.0
        self.ty = 0.0
        self.sx = 1.0
        self.sy = 1.0
        self.rot = 0.0
        # effects
        self.blur_px = 0.0
        self.shadow_color = Color(0, 0, 0, 255)
        self.shadow_y = 0.35
        self.shadow_spread = 0.0
        self.clip_children = False
        # transitions and animation
        self.transition_ms = 0.0
        self.anim_kind = ANIM_NONE
        self.anim_ms = 0.0
        self.anim_delay = 0.0
        self.ease_kind = EASE_OUT_CUBIC
        # interaction
        self.hover_bg = transparent()
        self.hover_fg = transparent()
        self.hover_scale = 1.0
        self.hover_lift = 0.0
        self.hover_border = transparent()
        self.cursor_pointer = False

    def _copy(self):
        """A copy of this style.

        Without it, chaining would mutate the starting style and `base.bg(X)`
        would leave `base` with that background: the classic silent bug of
        mistaking a value for a reference.
        """
        c = Style()
        c.w = self.w
        c.h = self.h
        c.min_w = self.min_w
        c.min_h = self.min_h
        c.max_w = self.max_w
        c.pad_t = self.pad_t
        c.pad_r = self.pad_r
        c.pad_b = self.pad_b
        c.pad_l = self.pad_l
        c.gap_v = self.gap_v
        c.grow_v = self.grow_v
        c.dir = self.dir
        c.align = self.align
        c.justify = self.justify
        c.wrap_text = self.wrap_text
        c.scroll = self.scroll
        c.bg_color = self.bg_color
        c.fg_color = self.fg_color
        c.border_w = self.border_w
        c.border_color = self.border_color
        c.radius_v = self.radius_v
        c.shadow_v = self.shadow_v
        c.opacity_v = self.opacity_v
        c.font_size = self.font_size
        c.font_bold = self.font_bold
        c.text_align = self.text_align
        c.line_height = self.line_height
        c.has_grad = self.has_grad
        c.grad_from = self.grad_from
        c.grad_to = self.grad_to
        c.grad_angle = self.grad_angle
        c.tx = self.tx
        c.ty = self.ty
        c.sx = self.sx
        c.sy = self.sy
        c.rot = self.rot
        c.blur_px = self.blur_px
        c.shadow_color = self.shadow_color
        c.shadow_y = self.shadow_y
        c.shadow_spread = self.shadow_spread
        c.clip_children = self.clip_children
        c.transition_ms = self.transition_ms
        c.anim_kind = self.anim_kind
        c.anim_ms = self.anim_ms
        c.anim_delay = self.anim_delay
        c.ease_kind = self.ease_kind
        c.hover_bg = self.hover_bg
        c.hover_fg = self.hover_fg
        c.hover_scale = self.hover_scale
        c.hover_lift = self.hover_lift
        c.hover_border = self.hover_border
        c.cursor_pointer = self.cursor_pointer
        return c

    # ── box ───────────────────────────────────────────────
    def width(self, s):
        c = self._copy()
        c.w = s
        return c

    def height(self, s):
        c = self._copy()
        c.h = s
        return c

    def size(self, w, h):
        c = self._copy()
        c.w = w
        c.h = h
        return c

    def min_size(self, w, h):
        c = self._copy()
        c.min_w = _f(w)
        c.min_h = _f(h)
        return c

    def max_width(self, w):
        c = self._copy()
        c.max_w = _f(w)
        return c

    def pad(self, v):
        c = self._copy()
        c.pad_t = _f(v)
        c.pad_r = _f(v)
        c.pad_b = _f(v)
        c.pad_l = _f(v)
        return c

    def pad_xy(self, x, y):
        c = self._copy()
        c.pad_l = _f(x)
        c.pad_r = _f(x)
        c.pad_t = _f(y)
        c.pad_b = _f(y)
        return c

    def pad_sides(self, t, r, b, l):
        c = self._copy()
        c.pad_t = _f(t)
        c.pad_r = _f(r)
        c.pad_b = _f(b)
        c.pad_l = _f(l)
        return c

    def gap(self, v):
        c = self._copy()
        c.gap_v = _f(v)
        return c

    def grow(self, v):
        c = self._copy()
        c.grow_v = _f(v)
        return c

    # ── layout ────────────────────────────────────────────
    def row(self):
        c = self._copy()
        c.dir = ROW
        return c

    def col(self):
        c = self._copy()
        c.dir = COL
        return c

    def items(self, a):
        """align-items: how children are aligned on the cross axis."""
        c = self._copy()
        c.align = a
        return c

    def content(self, j):
        """justify-content: how they are distributed on the main axis."""
        c = self._copy()
        c.justify = j
        return c

    def scrollable(self):
        c = self._copy()
        c.scroll = True
        return c

    # ── painting──────────────────────────────────────────
    def bg(self, col):
        c = self._copy()
        c.bg_color = col
        return c

    def color(self, col):
        c = self._copy()
        c.fg_color = col
        return c

    def border(self, w, col):
        c = self._copy()
        c.border_w = _f(w)
        c.border_color = col
        return c

    def radius(self, v):
        c = self._copy()
        c.radius_v = _f(v)
        return c

    def shadow(self, v):
        c = self._copy()
        c.shadow_v = _f(v)
        return c

    def opacity(self, v):
        c = self._copy()
        c.opacity_v = clampf(_f(v), 0.0, 1.0)
        return c

    # ── text ──────────────────────────────────────────────
    def font(self, size):
        c = self._copy()
        c.font_size = _f(size)
        return c

    def bold(self):
        c = self._copy()
        c.font_bold = True
        return c

    def wrap(self):
        c = self._copy()
        c.wrap_text = True
        return c

    def align_text(self, a):
        c = self._copy()
        c.text_align = a
        return c

    def leading(self, v):
        c = self._copy()
        c.line_height = _f(v)
        return c

    # ── interaction ───────────────────────────────────────
    def hover(self, bg):
        c = self._copy()
        c.hover_bg = bg
        return c

    def hover_text(self, fg):
        c = self._copy()
        c.hover_fg = fg
        return c

    def clickable(self):
        c = self._copy()
        c.cursor_pointer = True
        return c

    # ── gradients and transforms ──────────────────────────
    def gradient(self, a, b, angle=180.0):
        c = self._copy()
        c.has_grad = True
        c.grad_from = a
        c.grad_to = b
        c.grad_angle = _f(angle)
        return c

    def translate(self, x, y):
        c = self._copy()
        c.tx = _f(x)
        c.ty = _f(y)
        return c

    def scale(self, s):
        c = self._copy()
        c.sx = _f(s)
        c.sy = _f(s)
        return c

    def scale_xy(self, x, y):
        c = self._copy()
        c.sx = _f(x)
        c.sy = _f(y)
        return c

    def rotate(self, deg):
        c = self._copy()
        c.rot = _f(deg)
        return c

    def blur(self, v):
        c = self._copy()
        c.blur_px = _f(v)
        return c

    def box_shadow(self, spread, col, y=0.35):
        c = self._copy()
        c.shadow_spread = _f(spread)
        c.shadow_color = col
        c.shadow_y = _f(y)
        return c

    def overflow_hidden(self):
        c = self._copy()
        c.clip_children = True
        return c

    def transition(self, ms, ease=EASE_OUT_CUBIC):
        c = self._copy()
        c.transition_ms = _f(ms)
        c.ease_kind = ease
        return c

    def anim(self, kind, ms=600.0, delay=0.0):
        c = self._copy()
        c.anim_kind = kind
        c.anim_ms = _f(ms)
        c.anim_delay = _f(delay)
        return c

    def ease(self, kind):
        c = self._copy()
        c.ease_kind = kind
        return c

    def hover_zoom(self, s):
        c = self._copy()
        c.hover_scale = _f(s)
        return c

    def hover_raise(self, v):
        c = self._copy()
        c.hover_lift = _f(v)
        return c

    def hover_outline(self, col):
        c = self._copy()
        c.hover_border = col
        return c


def S():
    """The starting point of every style."""
    return Style()
