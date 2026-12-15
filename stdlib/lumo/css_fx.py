"""
lumo.css, part two — the animatable values and their containers.

Fixed-size vectors (the clip polygon) are lists of 16 floats, and since a
Python assignment shares the reference, copies are made explicitly in
`copy()` and `copy_from()`.
"""

from lumo.style import Color, CLEAR
from lumo.css_text import lower, strip, layout_index
from lumo.css_text import EZ_OUT, CH_TRANSFORM, CH_OPACITY, CH_FILTER, CH_SHADOW
from lumo.css_text import CH_COLOR, CH_BG, CH_BORDER, CH_TEXTSHADOW, CH_SPACING
from lumo.css_text import LP_COUNT


def _zeros16():
    out = []
    i = 0
    while i < 16:
        out.append(0.0)
        i = i + 1
    return out


def _zero_list(xs):
    """Zeroes an existing list without rebuilding it."""
    i = 0
    while i < len(xs):
        xs[i] = 0.0
        i = i + 1


def _fill_list(src, dst):
    """Copies `src` over `dst`, which already has the size. No allocation."""
    i = 0
    while i < len(src):
        dst[i] = src[i]
        i = i + 1


def _copy_list(xs):
    out = []
    i = 0
    while i < len(xs):
        out.append(xs[i])
        i = i + 1
    return out


class Trans:
    """The timing of a property in transition."""

    def __init__(self):
        self.ms = 0.0
        self.delay = 0.0
        self.ease = EZ_OUT
        self.e1 = 0.25
        self.e2 = 0.1
        self.e3 = 0.25
        self.e4 = 1.0
        self.steps = 0
        # Record what each rule declared: `transition-delay` must not override
        # the duration or the curve set by `transition`.
        self.ms_set = False
        self.delay_set = False

    def reset(self):
        """Back to the defaults without creating another object.

        An animation's structures are recomputed every frame. If each
        recomputation built them anew, the frame loop would keep allocating
        memory it never looks at again.
        """
        self.ms = 0.0
        self.delay = 0.0
        self.ease = EZ_OUT
        self.e1 = 0.25
        self.e2 = 0.1
        self.e3 = 0.25
        self.e4 = 1.0
        self.steps = 0
        self.ms_set = False
        self.delay_set = False

    def copy(self):
        t = Trans()
        t.ms = self.ms
        t.delay = self.delay
        t.ease = self.ease
        t.e1 = self.e1
        t.e2 = self.e2
        t.e3 = self.e3
        t.e4 = self.e4
        t.steps = self.steps
        t.ms_set = self.ms_set
        t.delay_set = self.delay_set
        return t


def channel_of(name_):
    """The channel a CSS property belongs to; -1 if it is not animated."""
    n = lower(strip(name_))
    if n == "all":
        return -2
    if n == "transform":
        return CH_TRANSFORM
    if n == "opacity" or n == "visibility":
        return CH_OPACITY
    if n == "filter" or n == "backdrop-filter":
        return CH_FILTER
    if n == "box-shadow":
        return CH_SHADOW
    if n == "color":
        return CH_COLOR
    if n == "background" or n == "background-color":
        return CH_BG
    if n == "border" or n == "border-color":
        return CH_BORDER
    if n == "text-shadow":
        return CH_TEXTSHADOW
    if layout_index(n) >= 0 or n == "word-spacing":
        return CH_SPACING
    return -1


class FxProps:
    """An element's animatable values.

    Colours are shared by reference on purpose. Owning them per `FxProps` and
    filling them in place saves about 224 bytes per frame but makes the
    program 70% slower, because `merge_into` runs for every rule and element
    on every frame and would go from seven assignments to twenty-eight with
    range clamping.
    """

    def __init__(self):
        self.tx = 0.0
        self.ty = 0.0
        self.tx_pct = False   # the offset is a % of the element's width
        self.ty_pct = False   # the same, of the height
        self.sx = 1.0
        self.sy = 1.0
        self.rot = 0.0
        self.rot_x = 0.0      # rotateX: turns about the horizontal axis
        self.rot_y = 0.0      # rotateY: about the vertical one
        self.tz = 0.0         # translateZ: moves the plane nearer or farther
        self.persp = 0.0      # perspective: how far away the eye is
        # mix-blend-mode: 0 normal, 1 multiply, 2 screen, 3 plus/lighter
        self.blend = 0
        # clip-path: 0 none, 1 inset, 2 circle, 3 polygon
        self.clip_kind = 0
        self.clip_a = 0.0
        self.clip_b = 0.0
        self.clip_c = 0.0
        self.clip_d = 0.0
        self.clip_pts = _zeros16()
        self.clip_n = 0
        self.opacity = 1.0
        self.blur = 0.0
        self.backdrop = 0.0
        # filter: brightness() and saturate(), as multipliers on every colour
        # the element paints. 1 means "leave it as it is".
        self.bright = 1.0
        self.sat = 1.0
        # filter: drop-shadow(). Unlike box-shadow it follows the shape
        # actually painted, so an icon casts its own shadow, not its box's.
        self.ds_dx = 0.0
        self.ds_dy = 0.0
        self.ds_blur = 0.0
        self.ds_col = CLEAR
        self.sh_dx = 0.0
        self.sh_dy = 0.0
        self.sh_blur = 0.0
        self.sh_spread = 0.0
        self.sh_col = CLEAR
        # text-shadow: painted by repeating the text underneath, blurred
        self.ts_dx = 0.0
        self.ts_dy = 0.0
        self.ts_blur = 0.0
        self.ts_col = CLEAR
        # outline: a border drawn **outside** the box that takes no space.
        # It is what marks the focus in any interface.
        self.out_w = 0.0
        self.out_off = 0.0
        self.out_col = CLEAR
        self.sh_inset = False   # `box-shadow: inset`: the shadow falls inwards
        # Animated layout values, by LP_* index. `lay_on` says which were
        # declared and `lay_em` whether the value is in `em` rather than pixels.
        self.lay = _zeros16()
        self.lay_on = 0
        self.lay_em = 0
        # colours: animated by interpolating and overriding the command's colour when painting
        self.col_text = CLEAR
        self.col_bg = CLEAR
        self.col_border = CLEAR
        self.origin_x = 0.5   # transform-origin, as a fraction of the element
        self.origin_y = 0.5
        self.has_color = False
        self.has_bg = False
        self.has_border = False
        self.has_origin = False
        # flags for what was actually declared (so defaults do not override)
        self.has_transform = False
        self.has_opacity = False
        self.has_shadow = False
        self.has_blur = False
        self.has_backdrop = False
        self.has_bright = False
        self.has_sat = False
        self.has_ds = False
        self.has_textshadow = False
        self.has_outline = False
        self.has_spacing = False


    def reset(self):
        """Back to the defaults without creating another object.

        The two 16-slot lists are zeroed instead of rebuilt, and the colours
        point at the shared transparent one: a Color is never modified after
        creation, so sharing it is safe.
        """
        self.tx = 0.0
        self.ty = 0.0
        self.tx_pct = False   # the offset is a % of the element's width
        self.ty_pct = False   # the same, of the height
        self.sx = 1.0
        self.sy = 1.0
        self.rot = 0.0
        self.rot_x = 0.0      # rotateX: turns about the horizontal axis
        self.rot_y = 0.0      # rotateY: about the vertical one
        self.tz = 0.0         # translateZ: moves the plane nearer or farther
        self.persp = 0.0      # perspective: how far away the eye is
        self.blend = 0
        self.clip_kind = 0
        self.clip_a = 0.0
        self.clip_b = 0.0
        self.clip_c = 0.0
        self.clip_d = 0.0
        _zero_list(self.clip_pts)
        self.clip_n = 0
        self.opacity = 1.0
        self.blur = 0.0
        self.backdrop = 0.0
        self.bright = 1.0
        self.sat = 1.0
        self.ds_dx = 0.0
        self.ds_dy = 0.0
        self.ds_blur = 0.0
        self.ds_col = CLEAR
        self.sh_dx = 0.0
        self.sh_dy = 0.0
        self.sh_blur = 0.0
        self.sh_spread = 0.0
        self.sh_col = CLEAR
        self.ts_dx = 0.0
        self.ts_dy = 0.0
        self.ts_blur = 0.0
        self.ts_col = CLEAR
        self.out_w = 0.0
        self.out_off = 0.0
        self.out_col = CLEAR
        self.sh_inset = False   # `box-shadow: inset`: the shadow falls inwards
        _zero_list(self.lay)
        self.lay_on = 0
        self.lay_em = 0
        self.col_text = CLEAR
        self.col_bg = CLEAR
        self.col_border = CLEAR
        self.origin_x = 0.5   # transform-origin, as a fraction of the element
        self.origin_y = 0.5
        self.has_color = False
        self.has_bg = False
        self.has_border = False
        self.has_origin = False
        self.has_transform = False
        self.has_opacity = False
        self.has_shadow = False
        self.has_blur = False
        self.has_backdrop = False
        self.has_bright = False
        self.has_sat = False
        self.has_ds = False
        self.has_textshadow = False
        self.has_outline = False
        self.has_spacing = False
    def copy_from(self, o):
        """Becomes a copy of `o`, without allocating.

        The in-place version of `copy()`. The two 16-slot lists are refilled
        instead of rebuilt: they are most of what a copy costs.
        """
        self.tx = o.tx
        self.ty = o.ty
        self.tx_pct = o.tx_pct
        self.ty_pct = o.ty_pct
        self.sx = o.sx
        self.sy = o.sy
        self.rot = o.rot
        self.rot_x = o.rot_x
        self.rot_y = o.rot_y
        self.tz = o.tz
        self.persp = o.persp
        self.blend = o.blend
        self.clip_kind = o.clip_kind
        self.clip_a = o.clip_a
        self.clip_b = o.clip_b
        self.clip_c = o.clip_c
        self.clip_d = o.clip_d
        _fill_list(o.clip_pts, self.clip_pts)
        self.clip_n = o.clip_n
        self.opacity = o.opacity
        self.blur = o.blur
        self.backdrop = o.backdrop
        self.bright = o.bright
        self.sat = o.sat
        self.ds_dx = o.ds_dx
        self.ds_dy = o.ds_dy
        self.ds_blur = o.ds_blur
        self.ds_col = o.ds_col
        self.sh_dx = o.sh_dx
        self.sh_dy = o.sh_dy
        self.sh_blur = o.sh_blur
        self.sh_spread = o.sh_spread
        self.sh_col = o.sh_col
        self.ts_dx = o.ts_dx
        self.ts_dy = o.ts_dy
        self.ts_blur = o.ts_blur
        self.ts_col = o.ts_col
        self.out_w = o.out_w
        self.out_off = o.out_off
        self.out_col = o.out_col
        self.sh_inset = o.sh_inset
        _fill_list(o.lay, self.lay)
        self.lay_on = o.lay_on
        self.lay_em = o.lay_em
        self.col_text = o.col_text
        self.col_bg = o.col_bg
        self.col_border = o.col_border
        self.origin_x = o.origin_x
        self.origin_y = o.origin_y
        self.has_color = o.has_color
        self.has_bg = o.has_bg
        self.has_border = o.has_border
        self.has_origin = o.has_origin
        self.has_transform = o.has_transform
        self.has_opacity = o.has_opacity
        self.has_shadow = o.has_shadow
        self.has_blur = o.has_blur
        self.has_backdrop = o.has_backdrop
        self.has_bright = o.has_bright
        self.has_sat = o.has_sat
        self.has_ds = o.has_ds
        self.has_textshadow = o.has_textshadow
        self.has_outline = o.has_outline
        self.has_spacing = o.has_spacing

    def copy(self):
        o = FxProps()
        o.copy_from(self)
        return o

    def merge_into(self, other):
        """Puts `other` on top of self, in place."""
        if other.has_transform:
            self.tx = other.tx
            self.ty = other.ty
            self.tx_pct = other.tx_pct
            self.ty_pct = other.ty_pct
            self.sx = other.sx
            self.sy = other.sy
            self.rot = other.rot
            self.rot_x = other.rot_x
            self.rot_y = other.rot_y
            self.tz = other.tz
            self.persp = other.persp
            self.has_transform = True
        if other.has_opacity:
            self.opacity = other.opacity
            self.has_opacity = True
        if other.has_shadow:
            self.sh_dx = other.sh_dx
            self.sh_dy = other.sh_dy
            self.sh_blur = other.sh_blur
            self.sh_spread = other.sh_spread
            self.sh_col = other.sh_col
            self.sh_inset = other.sh_inset
            self.has_shadow = True
        if other.has_outline:
            self.out_w = other.out_w
            self.out_off = other.out_off
            self.out_col = other.out_col
            self.has_outline = True
        if other.has_textshadow:
            self.ts_dx = other.ts_dx
            self.ts_dy = other.ts_dy
            self.ts_blur = other.ts_blur
            self.ts_col = other.ts_col
            self.has_textshadow = True
        if other.has_blur:
            self.blur = other.blur
            self.has_blur = True
        if other.has_backdrop:
            self.backdrop = other.backdrop
            self.has_backdrop = True
        if other.has_bright:
            self.bright = other.bright
            self.has_bright = True
        if other.has_sat:
            self.sat = other.sat
            self.has_sat = True
        if other.has_ds:
            self.ds_dx = other.ds_dx
            self.ds_dy = other.ds_dy
            self.ds_blur = other.ds_blur
            self.ds_col = other.ds_col
            self.has_ds = True
        if other.has_color:
            self.col_text = other.col_text
            self.has_color = True
        if other.has_bg:
            self.col_bg = other.col_bg
            self.has_bg = True
        if other.has_border:
            self.col_border = other.col_border
            self.has_border = True
        if other.has_origin:
            self.origin_x = other.origin_x
            self.origin_y = other.origin_y
            self.has_origin = True
        if other.blend != 0:
            self.blend = other.blend
        if other.clip_kind != 0:
            self.clip_kind = other.clip_kind
            self.clip_a = other.clip_a
            self.clip_b = other.clip_b
            self.clip_c = other.clip_c
            self.clip_d = other.clip_d
            _fill_list(other.clip_pts, self.clip_pts)
            self.clip_n = other.clip_n
        if other.has_spacing:
            i = 0
            while i < LP_COUNT:
                bit = 1 << i
                if (other.lay_on & bit) != 0:
                    self.lay[i] = other.lay[i]
                    self.lay_on = self.lay_on | bit
                    if (other.lay_em & bit) != 0:
                        self.lay_em = self.lay_em | bit
                    else:
                        self.lay_em = self.lay_em & (~bit)
                i = i + 1
            self.has_spacing = True

    def merge(self, other):
        """Puts `other` on top of self, respecting what each one declared."""
        out = self.copy()
        out.merge_into(other)
        return out

    def lerp_into(self, other, t):
        """The interpolation of `lerp`, written over self.

        Field by field, each depending only on its own previous value, so doing
        it in place gives exactly the same result as building another.
        """
        self.tx = self.tx + (other.tx - self.tx) * t
        self.ty = self.ty + (other.ty - self.ty) * t
        # the target decides the unit: interpolating % against px means nothing
        self.tx_pct = other.tx_pct
        self.ty_pct = other.ty_pct
        self.sx = self.sx + (other.sx - self.sx) * t
        self.sy = self.sy + (other.sy - self.sy) * t
        self.rot = self.rot + (other.rot - self.rot) * t
        self.rot_x = self.rot_x + (other.rot_x - self.rot_x) * t
        self.rot_y = self.rot_y + (other.rot_y - self.rot_y) * t
        self.tz = self.tz + (other.tz - self.tz) * t
        self.persp = other.persp if other.persp > 0 else self.persp
        self.blend = other.blend if other.blend != 0 else self.blend
        # clipping is not interpolated: the target's is taken
        self.clip_kind = other.clip_kind if other.clip_kind != 0 else self.clip_kind
        self.clip_a = other.clip_a if other.clip_kind != 0 else self.clip_a
        self.clip_b = other.clip_b if other.clip_kind != 0 else self.clip_b
        self.clip_c = other.clip_c if other.clip_kind != 0 else self.clip_c
        self.clip_d = other.clip_d if other.clip_kind != 0 else self.clip_d
        if other.clip_kind != 0:
            _fill_list(other.clip_pts, self.clip_pts)
        self.clip_n = other.clip_n if other.clip_kind != 0 else self.clip_n
        self.opacity = self.opacity + (other.opacity - self.opacity) * t
        self.blur = self.blur + (other.blur - self.blur) * t
        self.backdrop = self.backdrop + (other.backdrop - self.backdrop) * t
        self.bright = self.bright + (other.bright - self.bright) * t
        self.sat = self.sat + (other.sat - self.sat) * t
        self.ds_dx = self.ds_dx + (other.ds_dx - self.ds_dx) * t
        self.ds_dy = self.ds_dy + (other.ds_dy - self.ds_dy) * t
        self.ds_blur = self.ds_blur + (other.ds_blur - self.ds_blur) * t
        self.ds_col = self.ds_col.mix(other.ds_col, t)
        self.sh_dx = self.sh_dx + (other.sh_dx - self.sh_dx) * t
        self.sh_dy = self.sh_dy + (other.sh_dy - self.sh_dy) * t
        self.sh_blur = self.sh_blur + (other.sh_blur - self.sh_blur) * t
        self.sh_spread = self.sh_spread + (other.sh_spread - self.sh_spread) * t
        self.sh_col = self.sh_col.mix(other.sh_col, t)
        self.sh_inset = other.sh_inset
        self.ts_dx = self.ts_dx + (other.ts_dx - self.ts_dx) * t
        self.ts_dy = self.ts_dy + (other.ts_dy - self.ts_dy) * t
        self.ts_blur = self.ts_blur + (other.ts_blur - self.ts_blur) * t
        self.ts_col = self.ts_col.mix(other.ts_col, t)
        self.out_w = self.out_w + (other.out_w - self.out_w) * t
        self.out_off = self.out_off + (other.out_off - self.out_off) * t
        self.out_col = self.out_col.mix(other.out_col, t)
        self.col_text = self.col_text.mix(other.col_text, t)
        self.col_bg = self.col_bg.mix(other.col_bg, t)
        self.col_border = self.col_border.mix(other.col_border, t)
        self.origin_x = other.origin_x
        self.origin_y = other.origin_y
        self.has_color = self.has_color or other.has_color
        self.has_bg = self.has_bg or other.has_bg
        self.has_border = self.has_border or other.has_border
        self.has_origin = self.has_origin or other.has_origin
        new_on = 0
        new_em = 0
        i = 0
        while i < LP_COUNT:
            bit = 1 << i
            on_a = (self.lay_on & bit) != 0
            on_b = (other.lay_on & bit) != 0
            if on_a and on_b:
                self.lay[i] = self.lay[i] + (other.lay[i] - self.lay[i]) * t
                new_on = new_on | bit
                if (other.lay_em & bit) != 0:
                    new_em = new_em | bit
            elif on_b:
                self.lay[i] = other.lay[i]
                new_on = new_on | bit
                if (other.lay_em & bit) != 0:
                    new_em = new_em | bit
            elif on_a:
                self.lay[i] = self.lay[i]
                new_on = new_on | bit
                if (self.lay_em & bit) != 0:
                    new_em = new_em | bit
            i = i + 1
        self.lay_on = new_on
        self.lay_em = new_em
        self.has_spacing = self.has_spacing or other.has_spacing
        self.has_transform = self.has_transform or other.has_transform
        self.has_opacity = self.has_opacity or other.has_opacity
        self.has_shadow = self.has_shadow or other.has_shadow
        self.has_blur = self.has_blur or other.has_blur
        self.has_backdrop = self.has_backdrop or other.has_backdrop
        self.has_bright = self.has_bright or other.has_bright
        self.has_sat = self.has_sat or other.has_sat
        self.has_ds = self.has_ds or other.has_ds
        self.has_textshadow = self.has_textshadow or other.has_textshadow
        self.has_outline = self.has_outline or other.has_outline

    def lerp(self, other, t):
        """Interpolation between two states. What cannot be interpolated —the
        clipping, the blend mode— takes the target value."""
        o = self.copy()
        o.lerp_into(other, t)
        return o


class Anim:
    """What `animation: name 1.1s steps(2) infinite reverse` declares."""

    def __init__(self):
        self.name = ""
        self.ms = 0.0
        self.delay = 0.0
        self.ease = EZ_OUT
        self.loop = False
        self.steps = 1
        self.reverse = False
        self.e1 = 0.25
        self.e2 = 0.1
        self.e3 = 0.25
        self.e4 = 1.0

    def reset(self):
        """Back to the defaults without creating another object."""
        self.name = ""
        self.ms = 0.0
        self.delay = 0.0
        self.ease = EZ_OUT
        self.loop = False
        self.steps = 1
        self.reverse = False
        self.e1 = 0.25
        self.e2 = 0.1
        self.e3 = 0.25
        self.e4 = 1.0

    def copy(self):
        a = Anim()
        a.name = self.name
        a.ms = self.ms
        a.delay = self.delay
        a.ease = self.ease
        a.loop = self.loop
        a.steps = self.steps
        a.reverse = self.reverse
        a.e1 = self.e1
        a.e2 = self.e2
        a.e3 = self.e3
        a.e4 = self.e4
        return a


class FxRule:
    """A rule with extension properties, ready to be resolved."""

    def __init__(self, selector, state, pseudo, props, trans, anim):
        self.selector = selector   # without the state or pseudo-element suffix
        self.state = state
        self.pseudo = pseudo       # 0 = ::before, 1 = ::after, -1 = the element
        self.props = props
        self.trans: list[Trans] = trans   # one entry per channel (CH_*)
        self.anim = anim
        self.elements: list[int] = []     # indices resolved by litehtml
        # Who owns the `:hover`. The same as `elements` except in
        # pseudo-element rules: `a:hover::after` paints on the `::after` but is
        # triggered by the pointer over the `a`. Without that distinction an
        # `::after` that starts outside its parent's box would never activate.
        self.carriers: list[int] = []


class KeyFrame:
    def __init__(self, at, props):
        self.at = at   # 0..1
        self.props = props


class KeyFrames:
    def __init__(self, name, frames):
        self.name = name
        self.frames: list[KeyFrame] = frames
