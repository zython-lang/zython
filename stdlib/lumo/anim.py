"""
lumo.anim — transitions and animations, with CSS semantics.

On every frame, for each element that carries extension rules, three things
are computed:

  1. the **target** value, combining the base rule with the `:hover` or
     `:active` one where it applies (as the CSS cascade does);
  2. the **current** value, which moves towards the target following the
     declared `transition` and its curve;
  3. the contribution of an `animation` with `@keyframes`, evaluated by time.

The result is a list of `ElemFx` that the renderer applies when painting.
None of this touches the layout again: moving, scaling, rotating or fading an
element costs the same as drawing it. It is the same reason why, on the web,
animating `transform` and `opacity` beats animating `top`/`width`.
"""

import math

from lumo.css_text import (
    EZ_LINEAR, EZ_EASE, EZ_IN, EZ_OUT, EZ_IN_OUT, EZ_BACK, EZ_SPRING,
    EZ_CUBIC, EZ_STEPS,
    ST_NORMAL, ST_HOVER, ST_FOCUS, ST_ACTIVE,
    CH_TRANSFORM, CH_OPACITY, CH_FILTER, CH_SHADOW, CH_COLOR, CH_BG,
    CH_BORDER, CH_TEXTSHADOW, CH_SPACING, CH_COUNT,
    LP_COUNT, layout_name, split_on, index_of, substr,
)
from lumo.css_fx import FxProps, Trans, Anim
from lumo.css_sheet import StyleSheet
from lumo.css_decl import apply_decl
from lumo.style import Color
from lumo.view import ElemFx


def bezier_x(t, x1, x2):
    u = 1.0 - t
    return 3.0 * u * u * t * x1 + 3.0 * u * t * t * x2 + t * t * t


def bezier_y(t, y1, y2):
    u = 1.0 - t
    return 3.0 * u * u * t * y1 + 3.0 * u * t * t * y2 + t * t * t


def ease_cubic(x, x1, y1, x2, y2):
    """CSS `cubic-bezier(x1,y1,x2,y2)`.

    The curve is parametrised by t, but what is known is the progress on the
    x axis (time), so x(t)=x is first solved with Newton's method and then
    y(t) is evaluated. Browsers use the same method.
    """
    if x <= 0:
        return 0.0
    if x >= 1:
        return 1.0
    t = x
    for _ in range(8):
        xe = bezier_x(t, x1, x2) - x
        if xe < 0.0001 and xe > -0.0001:
            break
        d = (3.0 * (1.0 - t) * (1.0 - t) * x1
             + 6.0 * (1.0 - t) * t * (x2 - x1)
             + 3.0 * t * t * (1.0 - x2))
        if d < 0.0001 and d > -0.0001:
            break
        t = t - xe / d
        if t < 0:
            t = 0.0
        if t > 1:
            t = 1.0
    return bezier_y(t, y1, y2)


def ease_de(an, x):
    """An `animation`'s curve, with its parameters.

    `steps(n)` and `cubic-bezier(...)` take arguments, so the kind of curve is
    not enough on its own: its numbers have to travel with it.
    """
    if an.ease == EZ_STEPS:
        n = an.steps if an.steps > 0 else 1
        k = float(int(x * float(n))) / float(n)
        return k if k < 1 else 1.0
    if an.ease == EZ_CUBIC:
        return ease_cubic(x, an.e1, an.e2, an.e3, an.e4)
    return ease(an.ease, x)


def ease(kind, x):
    """The equivalents of the CSS curves."""
    t = x
    if t < 0:
        t = 0.0
    if t > 1:
        t = 1.0
    if kind == EZ_LINEAR:
        return t
    if kind == EZ_IN:
        return t * t * t
    if kind == EZ_OUT:
        return 1.0 - math.pow(1.0 - t, 3.0)
    if kind == EZ_IN_OUT:
        if t < 0.5:
            return 4.0 * t * t * t
        return 1.0 - math.pow(-2.0 * t + 2.0, 3.0) / 2.0
    if kind == EZ_BACK:
        c1 = 1.70158
        c3 = c1 + 1.0
        return 1.0 + c3 * math.pow(t - 1.0, 3.0) + c1 * math.pow(t - 1.0, 2.0)
    if kind == EZ_STEPS:
        return t
    if kind == EZ_SPRING:
        # Damped oscillation: overshoots a little and comes back.
        if t >= 1:
            return 1.0
        p = 0.32
        return 1.0 - math.pow(2.0, -9.0 * t) * math.cos(2.0 * math.pi * t / p * 0.5)
    # EZ_EASE, the CSS default
    return 1.0 - math.pow(1.0 - t, 2.4)


def almost(a, b, tol=0.0005):
    d = a - b
    if d < 0:
        d = -d
    return d < tol


def same_color(a, b):
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a


def same_transform(a, b):
    return (almost(a.tx, b.tx) and almost(a.ty, b.ty) and almost(a.sx, b.sx)
            and almost(a.sy, b.sy) and almost(a.rot, b.rot)
            and almost(a.rot_x, b.rot_x) and almost(a.rot_y, b.rot_y)
            and almost(a.persp, b.persp) and almost(a.tz, b.tz)
            and a.tx_pct == b.tx_pct and a.ty_pct == b.ty_pct)


def same_shadow(a, b):
    return (almost(a.sh_dx, b.sh_dx) and almost(a.sh_dy, b.sh_dy)
            and almost(a.sh_blur, b.sh_blur)
            and almost(a.sh_spread, b.sh_spread)
            and same_color(a.sh_col, b.sh_col))


def same_text_shadow(a, b):
    return (almost(a.ts_dx, b.ts_dx) and almost(a.ts_dy, b.ts_dy)
            and almost(a.ts_blur, b.ts_blur) and same_color(a.ts_col, b.ts_col))


def almost_equal(a, b):
    """Are they the same target?

    Compared with a tolerance so floating-point noise does not restart the
    transition: if the target "changed" every frame, the animation would never
    progress.
    """
    d = (abs(a.tx - b.tx) + abs(a.ty - b.ty) + abs(a.sx - b.sx) * 100.0
         + abs(a.sy - b.sy) * 100.0 + abs(a.rot - b.rot)
         + abs(a.opacity - b.opacity) * 100.0 + abs(a.blur - b.blur)
         + abs(a.backdrop - b.backdrop) + abs(a.sh_blur - b.sh_blur)
         + abs(a.sh_spread - b.sh_spread) + abs(a.sh_dy - b.sh_dy)
         + abs(float(a.sh_col.a) - float(b.sh_col.a)))
    return d < 0.02


class Channel:
    """A running transition of one property."""

    def __init__(self):
        self.t0 = 0.0      # start time
        self.dur = 0.0
        self.delay = 0.0
        self.ease = EZ_OUT
        self.e1 = 0.25
        self.e2 = 0.1
        self.e3 = 0.25
        self.e4 = 1.0
        self.steps = 0
        self.active_ = False

    def advance(self, reloj):
        """How far this transition has progressed, with the curve applied."""
        if not self.active_ or self.dur <= 0:
            return 1.0
        t = reloj - self.t0 - self.delay
        if t <= 0:
            return 0.0
        if t >= self.dur:
            return 1.0
        x = t / self.dur
        if self.ease == EZ_CUBIC:
            return ease_cubic(x, self.e1, self.e2, self.e3, self.e4)
        if self.ease == EZ_STEPS and self.steps > 0:
            # `steps(n)`: progress jumps in steps, without interpolation.
            return float(int(x * float(self.steps))) / float(self.steps)
        return ease(self.ease, x)


class ElemState:
    """An element's running transitions, one per property.

    CSS allows `transition: transform 1s, opacity .3s`: each property runs on
    its own clock, curve and delay. With a single timer the movement and the
    fade would end together, which reads differently.
    """

    def __init__(self, el, key_, channels):
        self.el = el
        self.key_ = key_       # stable identity: the HTML `id` if there is one
        self.from_props = FxProps()
        self.toward = FxProps()
        self.cur = FxProps()
        self.channels = channels
        self.ready = False
        # The frame's workspace. Everything the animator computes for this
        # element fits here and is rewritten on each pass: the cascade target,
        # the per-channel timing, the `@keyframes` result and the effect sent
        # to the painter. This avoids allocating a dozen throwaway objects per
        # element on every frame, sixty times a second.
        self.target = FxProps()
        self.anim_out = FxProps()
        self.spare = FxProps()
        self.trans: list[Trans] = []
        for _ in range(CH_COUNT):
            self.trans.append(Trans())
        self.fx = ElemFx(el)
        # One set of colours per `FxProps` buffer, rotating with them.


class Animator:
    """Resolves rules to elements and animates them over time."""

    def __init__(self):
        self.sheet = StyleSheet()
        self.states: list[ElemState] = []
        self.clock = 0.0            # ms since start
        # Properties taken from each element's `style` attribute.
        self.inline_el = []
        self.inline_props: list[FxProps] = []
        # True when an animated property changed the layout this frame and it
        # must be measured again before painting.
        self.layout_dirty = False
        # The focused element: it drives `:focus` as the pointer drives
        # `:hover`. The app sets it, because the app decides who has focus.
        self.focused = -1
        # Work lists, reused every frame for the same reason as the
        # `ElemState` buffers.
        self.out: list[ElemFx] = []
        self.touched: list[int] = []
        self.changed: list[bool] = []
        for _ in range(CH_COUNT):
            self.changed.append(False)
        self.kf = FxProps()
        self.found: list[int] = []
        # Element index -> state, valid until the next reload.
        self.el_state: dict[int, int] = {}
        # Pieces of the layout style and the last thing sent for each state,
        # so the call is not repeated when nothing changed. "\x00" is a value
        # no real declaration can have.
        self._inl_pool: list[FxProps] = []
        self._inl_tr: list[Trans] = []
        for _ in range(CH_COUNT):
            self._inl_tr.append(Trans())
        self._inl_anim = Anim()
        self.last_decl: list[str] = []

    def load(self, css):
        self.sheet.parse(css)

    def resolve(self, doc):
        """Turns each selector into element indices, with litehtml's matcher.

        Must be called after every `doc.load()`.

        Transition state is **not** cleared here: element indices are assigned
        in document order, so they survive reloads of the same structure.
        Clearing them would make any app that regenerates its HTML often (the
        norm when showing changing data) lose transitions halfway and jump.
        """
        # The document is a new one: element indices no longer mean the same,
        # so the `state_for` cache is dropped.
        self.el_state = {}
        for i in range(len(self.sheet.rules)):
            # `X::before` / `X::after`: litehtml does not return them from a
            # query (they are not HTML nodes), so the base element is found
            # first and its pseudo-element, which does have an index, is
            # reached from it.
            pseudo = self.sheet.rules[i].pseudo
            found = doc.select_into(self.found, self.sheet.rules[i].selector)
            # The rule's existing lists are refilled: this runs for every rule
            # each time the app rebuilds its HTML, which for one showing
            # changing data is twenty times a second.
            els = self.sheet.rules[i].elements
            carriers = self.sheet.rules[i].carriers
            els.clear()
            carriers.clear()
            for k in range(len(found)):
                base_el = found[k]
                el = base_el
                if pseudo >= 0:
                    el = doc.pseudo_of(base_el, pseudo)
                    if el < 0:
                        continue
                els.append(el)
                carriers.append(base_el)
        self.read_inline_styles(doc, doc.element_count())

    def read_inline_styles(self, doc, n):
        """Collects the lumo properties that arrive through the `style` attribute.

        The equivalent of `element.style.transform = ...` in JavaScript: it
        gives the app frame-by-frame control without rewriting the style sheet.
        """
        self.inline_el.clear()
        self.inline_props.clear()
        # The timing and the animation are scratch values: the same set serves
        # every element, reset. The properties are kept, so they come from a
        # pool that grows and is reused across reloads.
        tr = self._inl_tr
        for c in range(CH_COUNT):
            tr[c].reset()
        an_inline = self._inl_anim
        an_inline.reset()
        used_n = 0
        for i in range(n):
            raw = doc.element_style(i)
            if len(raw) == 0:
                continue
            while len(self._inl_pool) <= used_n:
                self._inl_pool.append(FxProps())
            props = self._inl_pool[used_n]
            props.reset()
            used_ = False
            for d in split_on(raw, ";"):
                colon = index_of(d, ":")
                if colon < 0:
                    continue
                if apply_decl(substr(d, 0, colon), substr(d, colon + 1, len(d)),
                              props, tr, an_inline):
                    used_ = True
            if used_:
                self.inline_el.append(i)
                self.inline_props.append(props)
                used_n = used_n + 1

    def resolve_sel(self, doc, sel):
        """How many elements match a selector. Useful for diagnostics."""
        return len(doc.select(sel))

    def state_for(self, doc, el):
        """An element's transition state, looked up by a stable identity.

        If the element has an `id`, that is the key. Without one, the key is
        its structural path in the tree ("/0/2/1"), stable for the same reason:
        both survive a rebuild that adds or removes nodes elsewhere and shifts
        every index. The same idea as React's `key`.

        Using the raw index would mean that inserting a single node —opening a
        drop-down, showing a row— hands every state to another element, and
        they all animate from a value that was never theirs.
        """
        # Between two document reloads element indices do not move, so neither
        # does the state that belongs to each one. It is remembered: otherwise
        # the engine would be asked for the element's `id` and path —two new
        # strings— and the state list walked comparing text, once per animated
        # element per frame. `resolve` clears the cache, and it is exactly what
        # runs after every reload.
        hit = self.el_state.get(el, -1)
        if hit >= 0:
            self.states[hit].el = el
            return hit
        id = doc.element_id(el)
        if len(id) == 0:
            id = doc.element_path(el)
        for i in range(len(self.states)):
            if len(id) > 0:
                if self.states[i].key_ == id:
                    self.states[i].el = el
                    self.el_state[el] = i
                    return i
            elif len(self.states[i].key_) == 0 and self.states[i].el == el:
                self.el_state[el] = i
                return i
        channels: list[Channel] = []
        for _ in range(CH_COUNT):
            channels.append(Channel())
        # The state keeps a copy: `id` is only compared on the other paths, so
        # Zython always frees it on the way out.
        self.states.append(ElemState(el, id + "", channels))
        self.el_state[el] = len(self.states) - 1
        return len(self.states) - 1

    def elements_at(self, doc, x, y):
        """The chain of elements under the pointer (for :hover and :active)."""
        return doc.elements_at(x, y)

    def _touched(self):
        """The elements that carry a rule or an inline style."""
        touched = self.touched
        touched.clear()
        for i in range(len(self.inline_el)):
            touched.append(self.inline_el[i])
        for i in range(len(self.sheet.rules)):
            for k in range(len(self.sheet.rules[i].elements)):
                el = self.sheet.rules[i].elements[k]
                seen = False
                for j in range(len(touched)):
                    if touched[j] == el:
                        seen = True
                        break
                if not seen:
                    touched.append(el)
        return touched

    def update(self, doc, dt_ms, hover_chain, pressed):
        self.clock = self.clock + dt_ms
        self.layout_dirty = False
        out = self.out
        out.clear()
        if len(self.sheet.rules) == 0:
            return out

        touched = self._touched()

        for ti in range(len(touched)):
            el = touched[ti]
            hovered = False
            for h in range(len(hover_chain)):
                if hover_chain[h] == el:
                    hovered = True
                    break

            # 1. target: base + hover/active, as the cascade works
            st_ = self.state_for(doc, el)
            target = self.states[st_].target
            target.reset()
            trans = self.states[st_].trans
            for c in range(CH_COUNT):
                trans[c].reset()
            anim_idx = -1
            anim_rule = -1

            for ri in range(len(self.sheet.rules)):
                applies = False
                over = hovered
                for k in range(len(self.sheet.rules[ri].elements)):
                    if self.sheet.rules[ri].elements[k] == el:
                        applies = True
                        # The state comes from the carrier, which in a
                        # pseudo-element rule is the parent element.
                        port = self.sheet.rules[ri].carriers[k]
                        if port != el:
                            over = False
                            for h in range(len(hover_chain)):
                                if hover_chain[h] == port:
                                    over = True
                                    break
                        break
                if not applies:
                    continue
                st = self.sheet.rules[ri].state
                if st == ST_HOVER and not over:
                    continue
                if st == ST_FOCUS and el != self.focused:
                    continue
                if st == ST_ACTIVE and not (over and pressed):
                    continue
                target.merge_into(self.sheet.rules[ri].props)
                # Timing cascades channel by channel and field by field: a rule
                # that only declares `transition-delay` must not erase the
                # duration another one set.
                for c in range(CH_COUNT):
                    t = self.sheet.rules[ri].trans[c]
                    if t.ms_set:
                        trans[c].ms = t.ms
                        trans[c].ease = t.ease
                        trans[c].e1 = t.e1
                        trans[c].e2 = t.e2
                        trans[c].e3 = t.e3
                        trans[c].e4 = t.e4
                        trans[c].steps = t.steps
                        trans[c].ms_set = True
                    if t.delay_set:
                        trans[c].delay = t.delay
                        trans[c].delay_set = True
                if len(self.sheet.rules[ri].anim.name) > 0:
                    ki = self.sheet.find_keyframes(self.sheet.rules[ri].anim.name)
                    if ki >= 0:
                        anim_idx = ki
                        anim_rule = ri

            # The `style` attribute beats the style sheet, as in CSS.
            inline_i = -1
            for q in range(len(self.inline_el)):
                if self.inline_el[q] == el:
                    inline_i = q
                    break
            if inline_i >= 0:
                target.merge_into(self.inline_props[inline_i])

            # 2. start the channels whose target changed
            if not self.states[st_].ready:
                self.states[st_].cur.copy_from(target)
                self.states[st_].toward.copy_from(target)
                self.states[st_].from_props.copy_from(target)
                self.states[st_].ready = True
            else:
                self._advance(st_, target, trans)

            end_pct = self.states[st_].cur

            # Keyframe animation, on top of everything above.
            if anim_idx >= 0:
                # Not copied: it is only read here, and a copy would be one
                # object per element and frame.
                an = self.sheet.rules[anim_rule].anim
                dur = an.ms if an.ms > 0 else 1000.0
                elapsed = self.clock - an.delay
                if elapsed < 0:
                    elapsed = 0.0
                prog = elapsed / dur
                if an.loop:
                    prog = prog - float(int(prog))
                elif prog > 1:
                    prog = 1.0
                if an.reverse:
                    prog = 1.0 - prog
                sampled = self.sample_keyframes(anim_idx, prog, an)
                self.states[st_].anim_out.copy_from(end_pct)
                self.states[st_].anim_out.merge_into(sampled)
                end_pct = self.states[st_].anim_out

            # 4. translate into a paint effect
            out.append(self._to_fx(doc, self.states[st_].fx, el, end_pct,
                                   trans, st_))

        return out

    def _advance(self, st_, target, trans):
        """Starts the channels that changed and blends each property with the
        progress of **its own** channel."""
        prev_ = self.states[st_].toward
        changed = self.changed
        changed[CH_TRANSFORM] = not same_transform(prev_, target)
        changed[CH_OPACITY] = not almost(prev_.opacity, target.opacity)
        changed[CH_FILTER] = (not almost(prev_.blur, target.blur)
                              or not almost(prev_.backdrop, target.backdrop))
        changed[CH_SHADOW] = not same_shadow(prev_, target)
        changed[CH_TEXTSHADOW] = not same_text_shadow(prev_, target)
        cam_lay = False
        for q in range(LP_COUNT):
            if not almost(prev_.lay[q], target.lay[q]):
                cam_lay = True
                break
        changed[CH_SPACING] = cam_lay
        changed[CH_COLOR] = not same_color(prev_.col_text, target.col_text)
        changed[CH_BG] = not same_color(prev_.col_bg, target.col_bg)
        changed[CH_BORDER] = not same_color(prev_.col_border, target.col_border)

        something = False
        for c in range(CH_COUNT):
            if changed[c]:
                something = True
                break
        if something:
            # Start from the current value, which is what CSS does when a
            # transition is interrupted halfway.
            #
            # The current value becomes the starting one, and the buffer that
            # held the starting one is free for this frame's current value.
            # Rotating the two avoids copying them or building another.
            libre = self.states[st_].from_props
            self.states[st_].from_props = self.states[st_].cur
            self.states[st_].cur = libre
            self.states[st_].toward.copy_from(target)
            for c in range(CH_COUNT):
                if not changed[c]:
                    continue
                channel = self.states[st_].channels[c]
                channel.t0 = self.clock
                channel.dur = trans[c].ms
                channel.delay = trans[c].delay
                channel.ease = trans[c].ease
                channel.e1 = trans[c].e1
                channel.e2 = trans[c].e2
                channel.e3 = trans[c].e3
                channel.e4 = trans[c].e4
                channel.steps = trans[c].steps
                channel.active_ = trans[c].ms > 0

        # 3. blend each property with the progress of ITS channel
        d = self.states[st_].from_props
        h = self.states[st_].toward
        cur = self.states[st_].cur

        kt = self.states[st_].channels[CH_TRANSFORM].advance(self.clock)
        cur.tx = d.tx + (h.tx - d.tx) * kt
        cur.ty = d.ty + (h.ty - d.ty) * kt
        cur.sx = d.sx + (h.sx - d.sx) * kt
        cur.sy = d.sy + (h.sy - d.sy) * kt
        cur.rot = d.rot + (h.rot - d.rot) * kt
        cur.rot_x = d.rot_x + (h.rot_x - d.rot_x) * kt
        cur.rot_y = d.rot_y + (h.rot_y - d.rot_y) * kt
        cur.tz = d.tz + (h.tz - d.tz) * kt
        cur.persp = h.persp if h.persp > 0 else d.persp
        cur.blend = h.blend
        cur.clip_kind = h.clip_kind
        cur.clip_a = h.clip_a
        cur.clip_b = h.clip_b
        cur.clip_c = h.clip_c
        cur.clip_d = h.clip_d
        for q in range(len(h.clip_pts)):
            cur.clip_pts[q] = h.clip_pts[q]
        cur.clip_n = h.clip_n
        cur.tx_pct = h.tx_pct
        cur.ty_pct = h.ty_pct
        cur.origin_x = h.origin_x
        cur.origin_y = h.origin_y

        ko = self.states[st_].channels[CH_OPACITY].advance(self.clock)
        cur.opacity = d.opacity + (h.opacity - d.opacity) * ko

        kf = self.states[st_].channels[CH_FILTER].advance(self.clock)
        cur.blur = d.blur + (h.blur - d.blur) * kf
        cur.backdrop = d.backdrop + (h.backdrop - d.backdrop) * kf

        ks = self.states[st_].channels[CH_SHADOW].advance(self.clock)
        cur.sh_dx = d.sh_dx + (h.sh_dx - d.sh_dx) * ks
        cur.sh_dy = d.sh_dy + (h.sh_dy - d.sh_dy) * ks
        cur.sh_blur = d.sh_blur + (h.sh_blur - d.sh_blur) * ks
        cur.sh_spread = d.sh_spread + (h.sh_spread - d.sh_spread) * ks
        # A Color is a value: blending it allocates nothing (see `style.Color`).
        cur.sh_col = d.sh_col.mix(h.sh_col, ks)
        cur.sh_inset = h.sh_inset

        kts = self.states[st_].channels[CH_TEXTSHADOW].advance(self.clock)
        cur.ts_dx = d.ts_dx + (h.ts_dx - d.ts_dx) * kts
        cur.ts_dy = d.ts_dy + (h.ts_dy - d.ts_dy) * kts
        cur.ts_blur = d.ts_blur + (h.ts_blur - d.ts_blur) * kts
        cur.ts_col = d.ts_col.mix(h.ts_col, kts)

        ksp = self.states[st_].channels[CH_SPACING].advance(self.clock)
        for q in range(LP_COUNT):
            cur.lay[q] = d.lay[q] + (h.lay[q] - d.lay[q]) * ksp
        cur.lay_em = h.lay_em
        cur.lay_on = h.lay_on

        cur.col_text = d.col_text.mix(h.col_text, self.states[st_].channels[CH_COLOR].advance(self.clock))
        cur.col_bg = d.col_bg.mix(h.col_bg, self.states[st_].channels[CH_BG].advance(self.clock))
        cur.col_border = d.col_border.mix(h.col_border, self.states[st_].channels[CH_BORDER].advance(self.clock))

        cur.has_transform = h.has_transform
        cur.has_opacity = h.has_opacity
        cur.has_shadow = h.has_shadow
        cur.has_blur = h.has_blur
        cur.has_backdrop = h.has_backdrop
        cur.has_color = h.has_color
        cur.has_bg = h.has_bg
        cur.has_border = h.has_border
        cur.has_origin = h.has_origin
        cur.has_textshadow = h.has_textshadow
        cur.has_spacing = h.has_spacing

    def _to_fx(self, doc, fx, el, end_pct, trans, st_):
        fx.reset(el)
        fx.tx = end_pct.tx
        fx.ty = end_pct.ty
        fx.tx_pct = end_pct.tx_pct
        fx.ty_pct = end_pct.ty_pct
        fx.sx = end_pct.sx
        fx.sy = end_pct.sy
        fx.rot = end_pct.rot
        fx.rot_x = end_pct.rot_x
        fx.rot_y = end_pct.rot_y
        fx.tz = end_pct.tz
        fx.persp = end_pct.persp
        fx.blend = end_pct.blend
        fx.clip_kind = end_pct.clip_kind
        fx.clip_a = end_pct.clip_a
        fx.clip_b = end_pct.clip_b
        fx.clip_c = end_pct.clip_c
        fx.clip_d = end_pct.clip_d
        for q in range(len(end_pct.clip_pts)):
            fx.clip_pts[q] = end_pct.clip_pts[q]
        fx.clip_n = end_pct.clip_n
        fx.opacity = end_pct.opacity
        fx.blur = end_pct.blur
        fx.backdrop = end_pct.backdrop
        fx.bright = end_pct.bright
        fx.sat = end_pct.sat
        if end_pct.has_ds:
            fx.ds_dx = end_pct.ds_dx
            fx.ds_dy = end_pct.ds_dy
            fx.ds_blur = end_pct.ds_blur
            fx.ds_col = end_pct.ds_col
        fx.origin_x = end_pct.origin_x
        fx.origin_y = end_pct.origin_y
        if end_pct.has_color:
            fx.col_text = end_pct.col_text
            fx.has_color = True
        if end_pct.has_bg:
            fx.col_bg = end_pct.col_bg
            fx.has_bg = True
        if end_pct.has_border:
            fx.col_border = end_pct.col_border
            fx.has_border = True
        if end_pct.has_shadow:
            fx.sh_blur = end_pct.sh_blur
            fx.sh_spread = end_pct.sh_spread
            fx.sh_dx = end_pct.sh_dx
            fx.sh_dy = end_pct.sh_dy
            fx.sh_col = end_pct.sh_col
        if end_pct.has_outline:
            fx.out_w = end_pct.out_w
            fx.out_off = end_pct.out_off
            fx.out_col = end_pct.out_col
        fx.sh_inset = end_pct.sh_inset
        if end_pct.has_textshadow:
            fx.ts_blur = end_pct.ts_blur
            fx.ts_dx = end_pct.ts_dx
            fx.ts_dy = end_pct.ts_dy
            fx.ts_col = end_pct.ts_col
        # Properties that move the layout cannot be resolved at paint time:
        # `letter-spacing` changes the text's width, so painting it
        # differently is not enough. The animated value goes back to litehtml
        # before measuring, exactly as a browser does.
        #
        # It is sent **only while the transition is in flight**. A static value
        # is left alone: sending it anyway would turn it into an inline style,
        # which beats the whole cascade and breaks what an `@media` or a grid
        # stretch decides. When it ends it is cleared, and the value comes from
        # the CSS again, which by then agrees.
        if end_pct.has_spacing:
            floats = trans[CH_SPACING].ms > 0
            # Local: when the block ends Zython frees the list and its strings.
            parts = []
            if floats:
                for q in range(LP_COUNT):
                    if (end_pct.lay_on >> q) & 1 == 0:
                        continue
                    em = ((end_pct.lay_em >> q) & 1) != 0
                    u = "em" if em else "px"
                    # Name and colon in a single new string, so everything in
                    # `parts` is owned by it and freed with the list.
                    parts.append(layout_name(q) + ":")
                    parts.append(str(end_pct.lay[q]))
                    parts.append(u)
                    parts.append(";")
            decl = "".join(parts) if len(parts) > 0 else ""
            # Sent only when it really changed. Sending it anyway would cost a
            # new string and a C call per element and frame, for the engine to
            # answer that nothing changed.
            if st_ >= len(self.last_decl):
                while len(self.last_decl) <= st_:
                    self.last_decl.append("\x00")
            if self.last_decl[st_] != decl:
                self.last_decl[st_] = decl
                if doc.set_layout_style(el, decl):
                    self.layout_dirty = True
        return fx

    def sample_keyframes(self, kf, t, an):
        frames = self.sheet.keyframes[kf].frames
        n = len(frames)
        if n == 0:
            return FxProps()
        if n == 1:
            return frames[0].props
        if t <= frames[0].at:
            return frames[0].props
        if t >= frames[n - 1].at:
            return frames[n - 1].props
        for i in range(n - 1):
            a = frames[i]
            b = frames[i + 1]
            if t >= a.at and t <= b.at:
                span = b.at - a.at
                if span < 0.0001:
                    return b.props
                local = ease_de(an, (t - a.at) / span)
                mixed = self.kf
                mixed.copy_from(a.props)
                mixed.lerp_into(b.props, local)
                mixed.has_transform = a.props.has_transform or b.props.has_transform
                mixed.has_opacity = a.props.has_opacity or b.props.has_opacity
                return mixed
        return frames[n - 1].props
