"""
lumo.css (declarations) — from a CSS declaration to the animatable fields.

Everything that turns a property's text into numbers lives here: the
`transform` functions, shadows, clipping, outlines, transitions and the final
dispatch done by `apply_decl`. Lexing is in `css_text` and the values in
`css_fx`; this module is the bridge between the two.
"""

from lumo.style import Color
from lumo.css_text import (
    EZ_CUBIC, EZ_STEPS, CH_COUNT,
    strip, split_on, lower, contains, index_of, substr, ends_with,
    parse_float, parse_time, parse_color, parse_ease,
    fn_args, fn_args_raw, fn_has_pct, split_args, layout_index,
)
from lumo.css_fx import FxProps, Trans, channel_of


def parse_transform(value, p):
    p.has_transform = True
    low = lower(value)
    if contains(low, "translatex("):
        a = fn_args(value, "translatex(")
        if len(a) > 0:
            p.tx = a[0]
            p.tx_pct = fn_has_pct(value, "translatex(")
    if contains(low, "translatey("):
        a = fn_args(value, "translatey(")
        if len(a) > 0:
            p.ty = a[0]
            p.ty_pct = fn_has_pct(value, "translatey(")
    if (contains(low, "translate(") and not contains(low, "translatex(")
            and not contains(low, "translatey(")):
        a = fn_args(value, "translate(")
        pct = fn_has_pct(value, "translate(")
        if len(a) > 0:
            p.tx = a[0]
            p.tx_pct = pct
        if len(a) > 1:
            p.ty = a[1]
            p.ty_pct = pct
    if contains(low, "scalex("):
        a = fn_args(value, "scalex(")
        if len(a) > 0:
            p.sx = a[0]
    if contains(low, "scaley("):
        a = fn_args(value, "scaley(")
        if len(a) > 0:
            p.sy = a[0]
    if (contains(low, "scale(") and not contains(low, "scalex(")
            and not contains(low, "scaley(")):
        a = fn_args(value, "scale(")
        if len(a) > 0:
            p.sx = a[0]
            p.sy = a[1] if len(a) > 1 else a[0]
    if (contains(low, "rotate(") and not contains(low, "rotatex(")
            and not contains(low, "rotatey(")):
        a = fn_args(value, "rotate(")
        if len(a) > 0:
            p.rot = a[0]
    if contains(low, "rotatex("):
        a = fn_args(value, "rotatex(")
        if len(a) > 0:
            p.rot_x = a[0]
    if contains(low, "rotatey("):
        a = fn_args(value, "rotatey(")
        if len(a) > 0:
            p.rot_y = a[0]
    if contains(low, "rotatez("):
        a = fn_args(value, "rotatez(")
        if len(a) > 0:
            p.rot = a[0]
    if contains(low, "perspective("):
        a = fn_args(value, "perspective(")
        if len(a) > 0:
            p.persp = a[0]
    if contains(low, "translatez("):
        a = fn_args(value, "translatez(")
        if len(a) > 0:
            p.tz = a[0]
    if contains(low, "translate3d("):
        a = fn_args(value, "translate3d(")
        if len(a) > 0:
            p.tx = a[0]
        if len(a) > 1:
            p.ty = a[1]
        if len(a) > 2:
            p.tz = a[2]


def _starts_color(t):
    """The token starts a colour: `#rrggbb` or an `rgb(...)` function."""
    return t[0] == "#" or contains(lower(t), "rgb")


def _starts_number(t):
    c = t[0]
    return (c >= "0" and c <= "9") or c == "-" or c == "."


def parse_shadow(value, p):
    """box-shadow: dx dy blur [spread] color."""
    v = strip(value)
    if lower(v) == "none":
        p.has_shadow = True
        p.sh_col = Color(0, 0, 0, 0)
        return
    # The colour can come first or last, so it is set aside first.
    col = Color(0, 0, 0, 160)
    nums = []
    toks = split_on(v, " ")
    i = 0
    while i < len(toks):
        t = strip(toks[i])
        if len(t) == 0:
            i = i + 1
            continue
        if _starts_color(t):
            # `rgb(...)` may have been split at the spaces: rebuild it.
            if contains(lower(t), "rgb") and not contains(t, ")"):
                joined = t
                j = i + 1
                while j < len(toks) and not contains(joined, ")"):
                    joined = joined + toks[j]
                    j = j + 1
                col = parse_color(joined)
                i = j
                continue
            col = parse_color(t)
        elif _starts_number(t):
            nums.append(parse_float(t))
        i = i + 1

    p.has_shadow = True
    p.sh_col = col
    p.sh_inset = contains(lower(v), "inset")
    if len(nums) > 0:
        p.sh_dx = nums[0]
    if len(nums) > 1:
        p.sh_dy = nums[1]
    if len(nums) > 2:
        p.sh_blur = nums[2]
    if len(nums) > 3:
        p.sh_spread = nums[3]


def parse_clip_path(value, p):
    """`clip-path: inset(...) | circle(...) | polygon(...)`.

    Clipping cuts the geometry against the shape, so it works for any convex
    figure. `none` turns it off.
    """
    low = lower(strip(value))
    p.has_transform = True
    if low == "none" or len(low) == 0:
        p.clip_kind = 0
        return
    if contains(low, "inset("):
        a = fn_args(value, "inset(")
        p.clip_kind = 1
        p.clip_a = a[0] if len(a) > 0 else 0.0          # top
        p.clip_b = a[1] if len(a) > 1 else p.clip_a     # right
        p.clip_c = a[2] if len(a) > 2 else p.clip_a     # bottom
        p.clip_d = a[3] if len(a) > 3 else p.clip_b     # left
        return
    if contains(low, "circle("):
        a = fn_args(value, "circle(")
        p.clip_kind = 2
        p.clip_a = a[0] if len(a) > 0 else 50.0   # radius
        p.clip_b = a[1] if len(a) > 1 else 50.0   # centre x, in %
        p.clip_c = a[2] if len(a) > 2 else 50.0   # centre y, in %
        return
    if contains(low, "polygon("):
        a = fn_args(value, "polygon(")
        p.clip_kind = 3
        n = len(a) // 2
        if n > 8:
            n = 8
        for i in range(n * 2):
            p.clip_pts[i] = a[i]
        p.clip_n = n
        return
    p.clip_kind = 0


def parse_outline(value, p):
    """`outline: 2px solid #5b8cff`, or `none`."""
    v = strip(value)
    p.has_outline = True
    if lower(v) == "none" or lower(v) == "0":
        p.out_w = 0.0
        p.out_col = Color(0, 0, 0, 0)
        return
    col = Color(255, 255, 255, 255)
    width_ = 1.0
    for t in split_on(v, " "):
        tok = strip(t)
        if len(tok) == 0:
            continue
        if _starts_color(tok):
            col = parse_color(tok)
        elif (tok[0] >= "0" and tok[0] <= "9") or tok[0] == ".":
            width_ = parse_float(tok)
    p.out_w = width_
    p.out_col = col


def parse_text_shadow(value, p):
    """`text-shadow: dx dy blur color`.

    Reuses the `box-shadow` splitting (the syntax is the same minus the
    `spread`) and is stored separately, because it is painted differently:
    repeating the text underneath instead of drawing a rectangle.
    """
    aux = FxProps()
    if lower(strip(value)) == "none":
        p.has_textshadow = True
        p.ts_col = Color(0, 0, 0, 0)
        return
    parse_shadow(value, aux)
    p.has_textshadow = True
    p.ts_dx = aux.sh_dx
    p.ts_dy = aux.sh_dy
    p.ts_blur = aux.sh_blur
    p.ts_col = aux.sh_col


def parse_transition(value, trans):
    """`transition: transform 1s ease-out, opacity .3s linear 100ms`.

    Each property can carry its own duration, curve and delay. Keeping them
    separate is what lets a card move over one second while its opacity
    changes over 0.85, exactly as in real CSS.
    """
    for parte in split_args(value):
        toks = split_on(strip(parte), " ")
        t = Trans()
        channel = -2   # no property named: applies to all of them
        times = 0
        for i in range(len(toks)):
            tok = strip(toks[i])
            if len(tok) == 0:
                continue
            low = lower(tok)
            if contains(low, "cubic-bezier"):
                t.ease = EZ_CUBIC
                a = fn_args(parte, "cubic-bezier(")
                if len(a) >= 4:
                    t.e1 = a[0]
                    t.e2 = a[1]
                    t.e3 = a[2]
                    t.e4 = a[3]
                continue
            if contains(low, "steps("):
                t.ease = EZ_STEPS
                a = fn_args(parte, "steps(")
                t.steps = int(a[0]) if len(a) > 0 else 1
                continue
            if contains(low, "ms") or ends_with(low, "s"):
                if times == 0:
                    t.ms = parse_time(tok)
                else:
                    t.delay = parse_time(tok)
                times = times + 1
                continue
            if (contains(low, "ease") or low == "linear"
                    or contains(low, "spring") or contains(low, "back")):
                t.ease = parse_ease(tok)
                continue
            if low == "none":
                continue
            c = channel_of(tok)
            if c != -1:
                channel = c
        t.ms_set = True
        t.delay_set = t.delay > 0
        if channel == -2:
            for c in range(CH_COUNT):
                trans[c] = t
        elif channel >= 0:
            trans[channel] = t


def color_de_borde(value):
    """Extracts the colour from a shorthand such as `1px solid #333`."""
    for tok in split_on(strip(value), " "):
        t = strip(tok)
        if len(t) == 0:
            continue
        if _starts_color(t):
            return parse_color(t)
    return parse_color(value)


def _origin_value(t):
    lt = lower(t)
    if lt == "left" or lt == "top":
        return 0.0
    if lt == "right" or lt == "bottom":
        return 1.0
    if lt == "center":
        return 0.5
    return parse_float(t) / 100.0


def _apply_filter(v, p):
    """`filter: blur(2px) brightness(1.2)`: a chained list."""
    low_f = lower(v)
    if contains(low_f, "blur("):
        a = fn_args(v, "blur(")
        p.blur = a[0] if len(a) > 0 else 0.0
        p.has_blur = True
    if contains(low_f, "brightness("):
        a = fn_args(v, "brightness(")
        k = a[0] if len(a) > 0 else 1.0
        # A percentage arrives as 120; a bare factor as 1.2.
        if fn_has_pct(v, "brightness("):
            k = k / 100.0
        p.bright = k
        p.has_bright = True
    if contains(low_f, "saturate("):
        a = fn_args(v, "saturate(")
        k = a[0] if len(a) > 0 else 1.0
        if fn_has_pct(v, "saturate("):
            k = k / 100.0
        p.sat = k
        p.has_sat = True
    if contains(low_f, "grayscale("):
        a = fn_args(v, "grayscale(")
        k = a[0] if len(a) > 0 else 1.0
        if fn_has_pct(v, "grayscale("):
            k = k / 100.0
        # grayscale(k) is saturate(1 - k): the same control from the other end.
        p.sat = 1.0 - k
        p.has_sat = True
    if contains(low_f, "drop-shadow("):
        raw = fn_args_raw(v, "drop-shadow(")
        sh = FxProps()
        parse_shadow(raw, sh)
        p.ds_dx = sh.sh_dx
        p.ds_dy = sh.sh_dy
        p.ds_blur = sh.sh_blur
        p.ds_col = sh.sh_col
        if p.ds_col.a == 0:
            p.ds_col = Color(0, 0, 0, 150)
        p.has_ds = True


def _apply_animation(v, an):
    toks = split_on(v, " ")
    time_seen = 0
    for i in range(len(toks)):
        t = strip(toks[i])
        if len(t) == 0:
            continue
        lt = lower(t)
        if lt == "infinite":
            an.loop = True
        elif lt == "reverse":
            an.reverse = True
        elif (lt == "alternate" or lt == "both" or lt == "forwards"
              or lt == "backwards" or lt == "normal" or lt == "none"):
            continue
        elif contains(t, "ms") or ends_with(lt, "s"):
            if time_seen == 0:
                an.ms = parse_time(t)
            else:
                an.delay = parse_time(t)
            time_seen = time_seen + 1
        elif contains(lt, "steps("):
            # `steps(n)` is a curve, not the animation's name: without this
            # the name would be overwritten and the animation would never run.
            an.ease = EZ_STEPS
            a = fn_args(v, "steps(")
            an.steps = int(a[0]) if len(a) > 0 else 1
        elif contains(lt, "cubic-bezier"):
            an.ease = EZ_CUBIC
            a = fn_args(v, "cubic-bezier(")
            if len(a) >= 4:
                an.e1 = a[0]
                an.e2 = a[1]
                an.e3 = a[2]
                an.e4 = a[3]
        elif (contains(lt, "ease") or contains(lt, "linear")
              or contains(lt, "spring") or contains(lt, "back")):
            an.ease = parse_ease(t)
        else:
            # A copy: `t` is a view into the attribute's text, and storing it
            # as is would keep that whole text alive.
            an.name = t + ""


def _apply_blend(v, p):
    b = lower(v)
    if b == "multiply":
        p.blend = 1
    elif b == "screen":
        p.blend = 2
    elif b == "plus-lighter" or b == "lighter" or b == "plus":
        p.blend = 3
    else:
        p.blend = 0
    p.has_transform = True


def apply_decl(name, value, p, trans, an):
    """Applies a declaration if it is one lumo handles. Returns whether it was used."""
    n = lower(strip(name))
    v = strip(value)

    if n == "transform":
        parse_transform(v, p)
        return True
    if n == "opacity":
        p.opacity = parse_float(v)
        p.has_opacity = True
        return True
    if n == "visibility":
        # `visibility` is treated as opacity 0/1: in practice that is what shows.
        p.opacity = 0.0 if lower(v) == "hidden" else 1.0
        p.has_opacity = True
        return True
    if n == "color":
        p.col_text = parse_color(v)
        p.has_color = True
        return True
    if n == "background-color" or (n == "background"
                                   and not contains(lower(v), "gradient")):
        p.col_bg = parse_color(v)
        p.has_bg = True
        return True
    if n == "border-color" or n == "border":
        p.col_border = color_de_borde(v)
        p.has_border = True
        return True
    if n == "mix-blend-mode":
        _apply_blend(v, p)
        return True
    if n == "clip-path":
        parse_clip_path(v, p)
        return True
    if n == "perspective":
        p.persp = parse_float(v)
        p.has_transform = True
        return True
    if n == "transform-origin":
        toks = split_on(v, " ")
        vals = []
        for i in range(len(toks)):
            t = strip(toks[i])
            if len(t) == 0:
                continue
            vals.append(_origin_value(t))
        if len(vals) > 0:
            p.origin_x = vals[0]
            p.origin_y = vals[1] if len(vals) > 1 else 0.5
            p.has_origin = True
        return True
    if n == "box-shadow":
        parse_shadow(v, p)
        return True
    if n == "text-shadow":
        parse_text_shadow(v, p)
        return True
    if n == "outline":
        parse_outline(v, p)
        return True
    if n == "outline-offset":
        p.out_off = parse_float(v)
        p.has_outline = True
        return True
    if n == "outline-color":
        p.out_col = parse_color(v)
        p.has_outline = True
        return True
    if n == "outline-width":
        p.out_w = parse_float(v)
        p.has_outline = True
        return True

    lp = layout_index(n)
    if lp >= 0 and not contains(v, "%") and not contains(lower(v), "calc"):
        # Stored with its unit: `em` is relative to the element's font size,
        # unknown here, and the value goes back to litehtml as is so that it
        # resolves it.
        p.lay[lp] = parse_float(v)
        p.lay_on = p.lay_on | (1 << lp)
        if contains(lower(v), "em"):
            p.lay_em = p.lay_em | (1 << lp)
        p.has_spacing = True
        # Returning True takes nothing away from litehtml: it gets the whole
        # sheet anyway. This only says whether the rule matters to lumo, and it
        # does: without recording it there would be nothing to animate to when
        # the rule is a `:hover`.
        return True

    if n == "filter":
        _apply_filter(v, p)
        return True
    if n == "backdrop-filter" or n == "-webkit-backdrop-filter":
        if contains(lower(v), "blur("):
            a = fn_args(v, "blur(")
            p.backdrop = a[0] if len(a) > 0 else 0.0
            p.has_backdrop = True
        return True
    if n == "transition-delay":
        # Only the delay: the duration and the curve come from `transition`.
        for c in range(CH_COUNT):
            trans[c].delay = parse_time(v)
            trans[c].delay_set = True
        return True
    if n == "transition" or n == "transition-duration":
        parse_transition(v, trans)
        return True
    if n == "animation":
        _apply_animation(v, an)
        return True
    return False
