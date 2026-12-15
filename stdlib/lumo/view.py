"""
lumo.view — paints the list of commands litehtml emits.

It walks the commands in order and turns them into rasterizer calls. On top of
that it applies **per-element effects** (move, scale, rotate, opacity,
shadow): since each command knows which element it belongs to, a whole element
can be animated without redoing the layout. It is the same trick a browser
uses to run a `transform` or `opacity` transition at 60 fps without touching
the layout.
"""

import math

import lumo.sdl as sdl
from lumo.html import (
    CMD_RECT, CMD_LINEAR, CMD_RADIAL, CMD_CONIC, CMD_TEXT, CMD_BORDERS,
    CMD_IMAGE, CMD_CLIP_PUSH, CMD_CLIP_POP, CMD_MARKER,
)
from lumo.paint import (
    GradStop, Mat, identity, transform_about, transform_about_into,
)
from lumo.style import Color, CLEAR
from lumo.text import Fonts


def _zeros16():
    out = []
    for _ in range(16):
        out.append(0.0)
    return out


class ElemFx:
    """An effect applied to a whole element when painting it."""

    def __init__(self, el):
        self.el = el
        self.tx = 0.0
        self.ty = 0.0
        self.tx_pct = False    # tx is a % of the element's width
        self.ty_pct = False    # ty, of its height
        self.sx = 1.0
        self.sy = 1.0
        self.rot = 0.0
        self.rot_x = 0.0
        self.rot_y = 0.0
        self.tz = 0.0
        self.persp = 0.0
        self.blend = 0
        self.clip_kind = 0
        self.clip_a = 0.0
        self.clip_b = 0.0
        self.clip_c = 0.0
        self.clip_d = 0.0
        self.clip_pts = _zeros16()
        self.clip_n = 0
        self.opacity = 1.0
        # Shadow added underneath the element.
        self.sh_blur = 0.0
        self.sh_spread = 0.0
        self.out_w = 0.0
        self.out_off = 0.0
        self.out_col = CLEAR
        self.sh_inset = False
        self.ts_dx = 0.0
        self.ts_dy = 0.0
        self.ts_blur = 0.0
        self.ts_col = CLEAR
        self.sh_dx = 0.0
        self.sh_dy = 0.0
        self.sh_col = CLEAR
        # Blurs (filter and backdrop-filter).
        self.blur = 0.0
        self.backdrop = 0.0
        # filter: brightness() / saturate(), on every colour the element
        # paints, and drop-shadow(), which follows the painted shape.
        self.bright = 1.0
        self.sat = 1.0
        self.ds_dx = 0.0
        self.ds_dy = 0.0
        self.ds_blur = 0.0
        self.ds_col = CLEAR
        # Colours that replace the command's while a transition runs.
        self.col_text = CLEAR
        self.col_bg = CLEAR
        self.col_border = CLEAR
        self.has_color = False
        self.has_bg = False
        self.has_border = False
        # transform-origin, as a fraction of the element.
        self.origin_x = 0.5
        self.origin_y = 0.5


    def reset(self, el):
        """Becomes a freshly created effect again, without allocating.

        The animator keeps one `ElemFx` per element and refills it every
        frame instead of building a new one sixty times a second.
        """
        self.el = el
        self.tx = 0.0
        self.ty = 0.0
        self.tx_pct = False    # tx is a % of the element's width
        self.ty_pct = False    # ty, of its height
        self.sx = 1.0
        self.sy = 1.0
        self.rot = 0.0
        self.rot_x = 0.0
        self.rot_y = 0.0
        self.tz = 0.0
        self.persp = 0.0
        self.blend = 0
        self.clip_kind = 0
        self.clip_a = 0.0
        self.clip_b = 0.0
        self.clip_c = 0.0
        self.clip_d = 0.0
        i = 0
        while i < len(self.clip_pts):
            self.clip_pts[i] = 0.0
            i = i + 1
        self.clip_n = 0
        self.opacity = 1.0
        self.sh_blur = 0.0
        self.sh_spread = 0.0
        self.out_w = 0.0
        self.out_off = 0.0
        self.out_col = CLEAR
        self.sh_inset = False
        self.ts_dx = 0.0
        self.ts_dy = 0.0
        self.ts_blur = 0.0
        self.ts_col = CLEAR
        self.sh_dx = 0.0
        self.sh_dy = 0.0
        self.sh_col = CLEAR
        self.blur = 0.0
        self.backdrop = 0.0
        self.bright = 1.0
        self.sat = 1.0
        self.ds_dx = 0.0
        self.ds_dy = 0.0
        self.ds_blur = 0.0
        self.ds_col = CLEAR
        self.col_text = CLEAR
        self.col_bg = CLEAR
        self.col_border = CLEAR
        self.has_color = False
        self.has_bg = False
        self.has_border = False
        self.origin_x = 0.5
        self.origin_y = 0.5

    def is_identity(self):
        return (self.tx == 0 and self.ty == 0 and self.sx == 1 and self.sy == 1
                and self.rot == 0 and self.opacity == 1 and self.sh_col.a == 0)

    def copy(self):
        f = ElemFx(self.el)
        f.tx = self.tx
        f.ty = self.ty
        f.tx_pct = self.tx_pct
        f.ty_pct = self.ty_pct
        f.sx = self.sx
        f.sy = self.sy
        f.rot = self.rot
        f.rot_x = self.rot_x
        f.rot_y = self.rot_y
        f.tz = self.tz
        f.persp = self.persp
        f.blend = self.blend
        f.clip_kind = self.clip_kind
        f.clip_a = self.clip_a
        f.clip_b = self.clip_b
        f.clip_c = self.clip_c
        f.clip_d = self.clip_d
        pts = []
        for v in self.clip_pts:
            pts.append(v)
        f.clip_pts = pts
        f.clip_n = self.clip_n
        f.opacity = self.opacity
        f.sh_blur = self.sh_blur
        f.sh_spread = self.sh_spread
        f.out_w = self.out_w
        f.out_off = self.out_off
        f.out_col = self.out_col
        f.sh_inset = self.sh_inset
        f.ts_dx = self.ts_dx
        f.ts_dy = self.ts_dy
        f.ts_blur = self.ts_blur
        f.ts_col = self.ts_col
        f.sh_dx = self.sh_dx
        f.sh_dy = self.sh_dy
        f.sh_col = self.sh_col
        f.blur = self.blur
        f.backdrop = self.backdrop
        f.bright = self.bright
        f.sat = self.sat
        f.ds_dx = self.ds_dx
        f.ds_dy = self.ds_dy
        f.ds_blur = self.ds_blur
        f.ds_col = self.ds_col
        f.col_text = self.col_text
        f.col_bg = self.col_bg
        f.col_border = self.col_border
        f.has_color = self.has_color
        f.has_bg = self.has_bg
        f.has_border = self.has_border
        f.origin_x = self.origin_x
        f.origin_y = self.origin_y
        return f


class Composite:
    """An element's effective transform and opacity, inheritance included."""

    def __init__(self, m, alpha, rot, ready_):
        self.m = m
        self.alpha = alpha
        self.rot = rot
        self.ready_ = ready_


def cut_utf8(s):
    """Splits a text into characters, not bytes.

    Needed for `letter-spacing`: the extra space goes after each character,
    and in UTF-8 a character can take several bytes.
    """
    out = []
    for ch in s:
        out.append(ch)
    return out


def filter_color(f, col):
    """Applies `brightness()` and `saturate()` to a colour.

    Both are per-channel arithmetic, so they are resolved at paint time
    without any shader: brightness scales the channels and saturation moves
    them towards or away from the pixel's luminance, with the coefficients a
    browser uses.
    """
    if f.bright == 1 and f.sat == 1:
        return col
    r = float(col.r)
    g = float(col.g)
    b = float(col.b)
    if f.sat != 1:
        lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r = lum + (r - lum) * f.sat
        g = lum + (g - lum) * f.sat
        b = lum + (b - lum) * f.sat
    r = r * f.bright
    g = g * f.bright
    b = b * f.bright
    if r < 0:
        r = 0.0
    if g < 0:
        g = 0.0
    if b < 0:
        b = 0.0
    if r > 255:
        r = 255.0
    if g > 255:
        g = 255.0
    if b > 255:
        b = 255.0
    return Color(int(r), int(g), int(b), col.a)


def find_fx(fx, el):
    """The effect for an element, or -1. A linear search.

    Inside the renderer `Renderer.fx_of` is used instead: it gives the same
    answer from a dictionary built once per frame, since this is asked for
    every element **and** every draw command.
    """
    if el < 0:
        return -1
    for i in range(len(fx)):
        if fx[i].el == el:
            return i
    return -1


class Renderer:
    """Turns commands into geometry, with a text cache and per-element effects."""

    def __init__(self, ren, reg, scale):
        self.fonts = Fonts(ren)
        self.reg = reg
        self.scale = scale
        self.images = []
        self.ren = ren
        self.target = 0      # texture painted into (so the backdrop can be read)
        self.scratch = 0     # auxiliary texture for blurs
        self.scratch_w = 0
        self.scratch_h = 0
        self.subpixel = False   # subpixel antialiasing for text
        # Self-scrolling containers: element index and current scroll. The
        # scroll is applied as a translation of the element's **content**, not
        # the element, and the clipping comes from litehtml through its
        # `overflow`. The same mechanics as a browser, and it costs no
        # relayout: it is painting.
        self.scroll_el = []
        self.scroll_off = []
        self.scroll_max = []
        self.scroll_offx = []
        self.scroll_maxx = []
        self.blend_screen = 0   # `screen` mode, created the first time it is used
        # Painting workspace, reused frame after frame.
        self.comp_cache: list[Composite] = []
        self._ident_comp = Composite(identity(), 1.0, 0.0, True)
        # `compose` work matrices. The recursion over the parent finishes
        # before they are touched, so one of each is enough.
        self._tmp_mat = identity()
        self._local_mat = identity()
        self._stops: list[GradStop] = []
        self._stop_pool: list[GradStop] = []
        # Element -> index in the frame's effect list.
        self._fx_of: dict[int, int] = {}
        self._r0 = sdl.FRect(0.0, 0.0, 0.0, 0.0)
        self._r1 = sdl.FRect(0.0, 0.0, 0.0, 0.0)
        self._backdrop_done: list[int] = []
        self._pending_blur: list[int] = []
        # `position: sticky`: how far each stuck element must move down to stay
        # in view. Resolved at paint time because it depends on the scroll.
        self.sticky_el = []
        self.sticky_dy = []

    def set_target(self, target):
        """The texture this frame is painted into."""
        self.target = target

    def close(self):
        if self.scratch != 0:
            sdl.destroy_texture(self.scratch)
            self.scratch = 0
        self.fonts.close()

    def ensure_scratch(self, w, h):
        if self.scratch != 0 and self.scratch_w >= w and self.scratch_h >= h:
            return self.scratch
        if self.scratch != 0:
            sdl.destroy_texture(self.scratch)
        nw = w if w > self.scratch_w else self.scratch_w
        nh = h if h > self.scratch_h else self.scratch_h
        self.scratch = sdl.create_target_texture(self.ren, nw, nh)
        sdl.set_texture_scale_linear(self.scratch)
        sdl.set_texture_blend(self.scratch)
        self.scratch_w = nw
        self.scratch_h = nh
        return self.scratch

    def sticky_of(self, el):
        for i in range(len(self.sticky_el)):
            if self.sticky_el[i] == el:
                return self.sticky_dy[i]
        return 0.0

    def scroll_of(self, el):
        """How far that container's content is scrolled vertically."""
        for i in range(len(self.scroll_el)):
            if self.scroll_el[i] == el:
                return self.scroll_off[i]
        return 0.0

    def scroll_x_of(self, el):
        for i in range(len(self.scroll_el)):
            if self.scroll_el[i] == el:
                return self.scroll_offx[i] if i < len(self.scroll_offx) else 0.0
        return 0.0

    def blur_region(self, p, x, y, w, h, radius):
        """Blurs whatever is already painted inside a rectangle.

        Instead of convolving by hand it relies on the GPU's bilinear filter:
        the region is shrunk into a small texture and enlarged again. Each trip
        averages neighbouring pixels, so two passes come very close to a
        Gaussian falloff at a fraction of the cost. Game engines use the same
        technique for bloom.
        """
        if self.target == 0 or radius <= 0 or w <= 1 or h <= 1:
            return
        p.flush()

        px = x * self.scale
        py = y * self.scale
        pw = w * self.scale
        ph = h * self.scale

        # The larger the radius, the stronger the reduction: blurrier and cheaper.
        factor = radius * self.scale / 2.0
        if factor < 2:
            factor = 2.0
        if factor > 12:
            factor = 12.0
        sw = int(pw / factor)
        sh = int(ph / factor)
        if sw < 2:
            sw = 2
        if sh < 2:
            sh = 2

        scratch = self.ensure_scratch(sw, sh)
        if scratch == 0:
            return

        for _ in range(2):
            # Shrink the region into the small texture...
            sdl.set_render_target(self.ren, scratch)
            sdl.set_draw_color(self.ren, 0, 0, 0, 0)
            sdl.clear(self.ren)
            self._r0.set(px, py, pw, ph)
            self._r1.set(0.0, 0.0, float(sw), float(sh))
            sdl.render_texture_part(self.ren, self.target, self._r0, self._r1)
            # ...and enlarge it back onto the target.
            sdl.set_render_target(self.ren, self.target)
            self._r0.set(0.0, 0.0, float(sw), float(sh))
            self._r1.set(px, py, pw, ph)
            sdl.render_texture_part(self.ren, scratch, self._r0, self._r1)
        p.draw_calls = p.draw_calls + 4

    def compose(self, doc, fx, el, cache):
        """An element's effective transform: its own, composed with its
        ancestors'.

        This is what makes all of a card's content move when the card moves.
        In CSS a `transform` establishes a new coordinate system for the whole
        subtree; here that is reproduced by multiplying the matrices from the
        root down. The result is memoised because all children share the same
        chain.
        """
        if el < 0:
            return self._ident_comp
        while len(cache) <= el:
            cache.append(Composite(identity(), 1.0, 0.0, False))
        if cache[el].ready_:
            return cache[el]

        # The ancestor first, to inherit its space.
        parent = doc.element_parent(el)
        base = self.compose(doc, fx, parent, cache)

        # The accumulator is the matrix already in this slot: it is filled in
        # place instead of building one per composition. This runs for every
        # element and every frame.
        res = cache[el]
        m = res.m
        m.set_from(base.m)
        alpha = base.alpha
        rot = base.rot

        # If the parent scrolls, its content is shifted. That is applied here,
        # going from parent to child, and not on the parent itself, so its
        # background and border stay still while the inside moves, which is
        # what `overflow: auto` does.
        if parent >= 0:
            off = self.scroll_of(parent)
            offx = self.scroll_x_of(parent)
            if off != 0 or offx != 0:
                self._tmp_mat.set(1.0, 0.0, 0.0, 1.0, -offx, -off)
                m.set_mul(m, self._tmp_mat)

        # `position: sticky` belongs to the element, not its content.
        stick = self.sticky_of(el)
        if stick != 0:
            self._tmp_mat.set(1.0, 0.0, 0.0, 1.0, 0.0, stick)
            m.set_mul(m, self._tmp_mat)

        i = self.fx_of(el)
        if i >= 0:
            f = fx[i]
            ok, bx, by, bw, bh = doc.element_box(el)
            if ok:
                tx = f.tx
                ty = f.ty
                if f.tx_pct:
                    tx = bw * f.tx / 100.0
                if f.ty_pct:
                    ty = bh * f.ty / 100.0
                local = transform_about_into(self._local_mat,
                                             bx + bw * f.origin_x,
                                             by + bh * f.origin_y,
                                             tx, ty, f.sx, f.sy, f.rot,
                                             f.rot_x, f.rot_y, f.persp, f.tz)
                m.set_mul(m, local)
                rot = base.rot + f.rot
            alpha = base.alpha * f.opacity

        res.alpha = alpha
        res.rot = rot
        res.ready_ = True
        return res

    def fx_of(self, el):
        """An element's effect, through the frame's index."""
        if el < 0:
            return -1
        return self._fx_of.get(el, -1)

    def paint(self, p, doc, fx):
        n = doc.count
        # The effect index, once per frame instead of a linear search per
        # query.
        self._fx_of.clear()
        for q in range(len(fx)):
            self._fx_of[fx[q].el] = q
        cur_el = -1
        cur_fx = -1
        # The transform cache lives in the renderer and is only marked as not
        # computed at the start of the frame: its slots are rewritten in place,
        # so a stable document allocates nothing here.
        cache = self.comp_cache
        for q in range(len(cache)):
            cache[q].ready_ = False
        # litehtml draws all siblings' backgrounds first and their contents
        # afterwards, so the same element is "entered" several times per frame.
        # The blur must be applied only once: otherwise the second pass would
        # blur the element's own content.
        backdrop_done = self._backdrop_done
        backdrop_done.clear()
        pending_blur = self._pending_blur
        pending_blur.clear()
        blend_actual = 0

        # Shadows go under everything the element draws: first.
        for i in range(len(fx)):
            if fx[i].sh_col.a > 0 and not fx[i].sh_inset:
                ok, bx, by, bw, bh = doc.element_box(fx[i].el)
                if ok:
                    p.set_transform_off(fx[i].tx, fx[i].ty)
                    p.shadow(bx, by, bw, bh, 8.0, fx[i].sh_blur,
                             fx[i].sh_spread, fx[i].sh_dx, fx[i].sh_dy,
                             fx[i].sh_col, fx[i].opacity)
                    p.clear_transform()

        for i in range(n):
            c = doc.cmd(i)
            el = c.el_id()

            # Element change: recompute the active effect.
            if el != cur_el:
                # filter: blur is recorded and applied at the end of the frame,
                # once the element's content is fully painted.
                if cur_fx >= 0 and fx[cur_fx].blur > 0:
                    seen = False
                    for d in range(len(pending_blur)):
                        if pending_blur[d] == cur_fx:
                            seen = True
                            break
                    if not seen:
                        pending_blur.append(cur_fx)
                cur_el = el
                cur_fx = self.fx_of(el)
                p.clear_transform()

                # The effective transform includes every ancestor's, which is
                # why content travels with its container.
                comp = self.compose(doc, fx, el, cache)
                p.set_matrix(comp.m, comp.rot)
                p.alpha_mul = comp.alpha

                # Shape clipping and blend mode are per element.
                p.clear_clip_poly()
                if cur_fx >= 0 and fx[cur_fx].clip_kind != 0:
                    self.apply_clip_poly(p, doc, fx[cur_fx])
                mode_ = fx[cur_fx].blend if cur_fx >= 0 else 0
                if mode_ != blend_actual:
                    p.flush()
                    sdl.set_render_blend(self.ren, self.sdl_mode(mode_))
                    blend_actual = mode_

                if cur_fx >= 0:
                    f = fx[cur_fx]
                    ok, bx, by, bw, bh = doc.element_box(el)
                    # backdrop-filter: what is behind is blurred BEFORE painting
                    # the element, at its already transformed position.
                    if f.backdrop > 0 and ok:
                        already = False
                        for d in range(len(backdrop_done)):
                            if backdrop_done[d] == el:
                                already = True
                                break
                        if not already:
                            backdrop_done.append(el)
                            qx, qy = comp.m.apply(bx, by)
                            self.blur_region(p, qx, qy, bw, bh, f.backdrop)

            k = c.kind()
            if k == CMD_RECT:
                # A running colour transition overrides the command's colour:
                # the engine only knows the final state.
                col_fondo = Color(c.col_r(), c.col_g(), c.col_b(), c.col_a())
                if cur_fx >= 0 and fx[cur_fx].has_bg:
                    col_fondo = fx[cur_fx].col_bg
                if cur_fx >= 0:
                    col_fondo = filter_color(fx[cur_fx], col_fondo)
                    # `drop-shadow` follows what is painted, so a box's shadow is
                    # the box itself, offset and blurred.
                    if fx[cur_fx].ds_col.a > 0:
                        f = fx[cur_fx]
                        p.shadow(c.x(), c.y(), c.w(), c.h(), c.radius(0),
                                 f.ds_blur, 0.0, f.ds_dx, f.ds_dy, f.ds_col)
                p.fill_rect4(c.x(), c.y(), c.w(), c.h(),
                             c.radius(0), c.radius(1), c.radius(2), c.radius(3),
                             col_fondo)
            elif k == CMD_LINEAR:
                stops = self.read_stops(doc, c)
                if cur_fx >= 0:
                    stops = self.filter_stops(fx[cur_fx], stops)
                p.fill_linear(c.x(), c.y(), c.w(), c.h(),
                              c.radius(0), c.radius(1), c.radius(2), c.radius(3),
                              c.gx1(), c.gy1(), c.gx2(), c.gy2(), stops)
            elif k == CMD_RADIAL:
                stops = self.read_stops(doc, c)
                if cur_fx >= 0:
                    stops = self.filter_stops(fx[cur_fx], stops)
                p.fill_radial(c.x(), c.y(), c.w(), c.h(),
                              c.gx1(), c.gy1(), c.grad_r1(), c.grad_r2(), stops)
            elif k == CMD_CONIC:
                stops = self.read_stops(doc, c)
                if cur_fx >= 0:
                    stops = self.filter_stops(fx[cur_fx], stops)
                p.fill_conic(c.x(), c.y(), c.w(), c.h(),
                             c.gx1(), c.gy1(), c.grad_angle(), stops)
            elif k == CMD_BORDERS:
                bt = Color(c.border_col(0, 0), c.border_col(0, 1),
                           c.border_col(0, 2), c.border_col(0, 3))
                br = Color(c.border_col(1, 0), c.border_col(1, 1),
                           c.border_col(1, 2), c.border_col(1, 3))
                bb = Color(c.border_col(2, 0), c.border_col(2, 1),
                           c.border_col(2, 2), c.border_col(2, 3))
                bl = Color(c.border_col(3, 0), c.border_col(3, 1),
                           c.border_col(3, 2), c.border_col(3, 3))
                if cur_fx >= 0 and fx[cur_fx].has_border:
                    bt = fx[cur_fx].col_border
                    br = bt
                    bb = bt
                    bl = bt
                if cur_fx >= 0:
                    bt = filter_color(fx[cur_fx], bt)
                    br = filter_color(fx[cur_fx], br)
                    bb = filter_color(fx[cur_fx], bb)
                    bl = filter_color(fx[cur_fx], bl)
                p.borders(c.x(), c.y(), c.w(), c.h(),
                          c.radius(0), c.radius(1), c.radius(2), c.radius(3),
                          c.border_w(0), c.border_w(1), c.border_w(2),
                          c.border_w(3), bt, br, bb, bl)
            elif k == CMD_TEXT:
                # The shared transparent colour, to ask whether there is a
                # tint without creating one per text command and frame.
                tint = CLEAR
                if cur_fx >= 0 and fx[cur_fx].has_color:
                    tint = fx[cur_fx].col_text
                if cur_fx >= 0 and fx[cur_fx].ts_col.a > 0:
                    self.draw_text_shadow(p, doc, c, fx[cur_fx])
                elif cur_fx >= 0 and fx[cur_fx].ds_col.a > 0:
                    # A drop-shadow on text is a text shadow: it follows the
                    # letters, not the box around them.
                    f2 = fx[cur_fx]
                    as_text = f2.copy()
                    as_text.ts_dx = f2.ds_dx
                    as_text.ts_dy = f2.ds_dy
                    as_text.ts_blur = f2.ds_blur
                    as_text.ts_col = f2.ds_col
                    self.draw_text_shadow(p, doc, c, as_text)
                if cur_fx >= 0 and (fx[cur_fx].bright != 1 or fx[cur_fx].sat != 1):
                    base_col = tint
                    if base_col.a == 0:
                        base_col = Color(c.col_r(), c.col_g(), c.col_b(),
                                         c.col_a())
                    tint = filter_color(fx[cur_fx], base_col)
                self.draw_text(p, doc, c, tint)
            elif k == CMD_MARKER:
                col = Color(c.col_r(), c.col_g(), c.col_b(), c.col_a())
                if cur_fx >= 0:
                    col = filter_color(fx[cur_fx], col)
                p.circle(c.x() + c.w() / 2.0, c.y() + c.h() / 2.0,
                         c.w() / 4.0 if c.w() < c.h() else c.h() / 4.0, col)
            elif k == CMD_IMAGE:
                id = c.image_id()
                if id >= 0 and id < len(self.images):
                    if cur_fx >= 0 and fx[cur_fx].ds_col.a > 0:
                        self.draw_image_shadow(p, self.images[id], c, fx[cur_fx])
                    if cur_fx >= 0 and (fx[cur_fx].bright != 1
                                        or fx[cur_fx].sat != 1):
                        # The GPU can tint a texture by itself: brightness and
                        # saturation on an image are a colour mod, without
                        # reading pixels back.
                        wcol = filter_color(fx[cur_fx],
                                            Color(255, 255, 255, 255))
                        p.flush()
                        sdl.set_texture_color_mod(self.images[id], wcol.r,
                                                  wcol.g, wcol.b)
                        p.image_rect4(self.images[id], c.x(), c.y(), c.w(),
                                      c.h(), c.radius(0), c.radius(1),
                                      c.radius(2), c.radius(3))
                        p.flush()
                        sdl.set_texture_color_mod(self.images[id], 255, 255, 255)
                    else:
                        p.image_rect4(self.images[id], c.x(), c.y(), c.w(),
                                      c.h(), c.radius(0), c.radius(1),
                                      c.radius(2), c.radius(3))
            elif k == CMD_CLIP_PUSH:
                p.push_clip(c.x(), c.y(), c.w(), c.h())
            elif k == CMD_CLIP_POP:
                p.pop_clip()

        if cur_fx >= 0 and fx[cur_fx].blur > 0:
            seen = False
            for d in range(len(pending_blur)):
                if pending_blur[d] == cur_fx:
                    seen = True
                    break
            if not seen:
                pending_blur.append(cur_fx)

        p.clear_transform()
        for i in range(len(pending_blur)):
            f = fx[pending_blur[i]]
            ok, bx, by, bw, bh = doc.element_box(f.el)
            if ok:
                self.blur_region(p, bx + f.tx, by + f.ty, bw, bh, f.blur)
        p.clear_clip_poly()
        if blend_actual != 0:
            p.flush()
            sdl.set_render_blend(self.ren, sdl.BLENDMODE_BLEND)

        # ── inset shadows and outlines, above the content ──
        p.clear_transform()
        for i in range(len(fx)):
            f = fx[i]
            if f.sh_col.a > 0 and f.sh_inset:
                ok, bx, by, bw, bh = doc.element_box(f.el)
                if ok:
                    p.set_transform_off(f.tx, f.ty)
                    self.inner_shadow(p, bx, by, bw, bh, f)
                    p.clear_transform()
            if f.out_w > 0 and f.out_col.a > 0:
                ok2, ox, oy, ow, oh = doc.element_box(f.el)
                if ok2:
                    p.set_transform_off(f.tx, f.ty)
                    off = f.out_off
                    # An outline takes no space: it is drawn outside the box.
                    p.stroke_round_rect(ox - off - f.out_w / 2.0,
                                        oy - off - f.out_w / 2.0,
                                        ow + (off + f.out_w / 2.0) * 2.0,
                                        oh + (off + f.out_w / 2.0) * 2.0,
                                        0.0, f.out_w, f.out_col, f.opacity)
                    p.clear_transform()

        p.clear_transform()
        self.paint_scrollbars(p, doc)
        p.reset_clip()
        p.flush()

    def sdl_mode(self, mode_):
        """Translates a CSS `mix-blend-mode` into SDL's.

        SDL provides `multiply` and `plus`; `screen` (src + dst - src*dst) is
        built as a custom blend, which is exactly its formula.
        """
        if mode_ == 1:
            return sdl.BLENDMODE_MUL
        if mode_ == 3:
            return sdl.BLENDMODE_ADD
        if mode_ == 2:
            if self.blend_screen == 0:
                # ONE_MINUS_DST_COLOR * src  +  ONE * dst
                self.blend_screen = sdl.compose_blend(8, 2, 1, 2, 6, 1)
            return self.blend_screen
        return sdl.BLENDMODE_BLEND

    def apply_clip_poly(self, p, doc, f):
        """Turns the element's `clip-path` into a screen polygon."""
        ok, x, y, w, h = doc.element_box(f.el)
        if not ok:
            return
        pts = []

        if f.clip_kind == 1:      # inset(top right bottom left)
            x0 = x + f.clip_d
            y0 = y + f.clip_a
            x1 = x + w - f.clip_b
            y1 = y + h - f.clip_c
            pts.append((x0, y0))
            pts.append((x1, y0))
            pts.append((x1, y1))
            pts.append((x0, y1))
        elif f.clip_kind == 2:    # circle(radius at cx cy)
            cx = x + w * f.clip_b / 100.0
            cy = y + h * f.clip_c / 100.0
            side = w if w < h else h
            r = f.clip_a * side / 100.0
            n = 40
            for i in range(n):
                a = float(i) * 6.2831853 / float(n)
                pts.append((cx + math.cos(a) * r, cy + math.sin(a) * r))
        elif f.clip_kind == 3:    # polygon(x% y%, ...)
            for i in range(f.clip_n):
                pts.append((x + w * f.clip_pts[i * 2] / 100.0,
                            y + h * f.clip_pts[i * 2 + 1] / 100.0))
        if len(pts) < 3:
            return
        # To screen coordinates: clipping comes after the transform.
        scr = []
        for q in pts:
            tx, ty = p.xform(q[0], q[1])
            scr.append((tx * self.scale, ty * self.scale))
        p.set_clip_poly(scr)

    def inner_shadow(self, p, x, y, w, h, f):
        """`box-shadow: inset`: the shadow falls **inside** the box.

        Built from four gradient bands, one per side, which is what the eye
        sees: dark against the edge, fading towards the centre.
        """
        r = f.sh_blur + f.sh_spread
        if r <= 0:
            return
        layers_ = 8
        for i in range(layers_):
            t = float(i) / float(layers_ - 1)
            g = r * t
            a = f.opacity * (1.0 - t) * (1.0 - t) / float(layers_) * 3.2
            col = f.sh_col
            # Four bands of increasing thickness, inwards.
            p.rect(x + g + f.sh_dx, y + g + f.sh_dy, w - g * 2.0, 1.0, col, a)
            p.rect(x + g + f.sh_dx, y + h - g - 1.0 + f.sh_dy, w - g * 2.0, 1.0,
                   col, a)
            p.rect(x + g + f.sh_dx, y + g + f.sh_dy, 1.0, h - g * 2.0, col, a)
            p.rect(x + w - g - 1.0 + f.sh_dx, y + g + f.sh_dy, 1.0,
                   h - g * 2.0, col, a)

    def paint_scrollbars(self, p, doc):
        """The scroll bar of each self-scrolling container.

        Drawn last, above the content and without a transform, so it does not
        move with what it scrolls. It only appears when there is something to
        scroll, like a browser's.
        """
        for i in range(len(self.scroll_el)):
            ok, bx, by, bw, bh = doc.element_box(self.scroll_el[i])
            if not ok:
                continue
            limit = self.scroll_max[i]
            if limit > 0:
                x = bx + bw - 8.0
                y = by
                height_ = bh
                thumb_h = height_ * height_ / (height_ + limit)
                if thumb_h < 24:
                    thumb_h = 24.0
                t = self.scroll_off[i] / limit
                thumb_y = y + (height_ - thumb_h) * t
                p.fill_round_rect(x, y, 6.0, height_, 3.0,
                                  Color(255, 255, 255, 16))
                p.fill_round_rect(x, thumb_y, 6.0, thumb_h, 3.0,
                                  Color(255, 255, 255, 62))
            limit_x = self.scroll_maxx[i] if i < len(self.scroll_maxx) else 0.0
            if limit_x > 0:
                y2 = by + bh - 8.0
                width_ = bw
                thumb_w = width_ * width_ / (width_ + limit_x)
                if thumb_w < 24:
                    thumb_w = 24.0
                t2 = self.scroll_offx[i] / limit_x
                thumb_x = bx + (width_ - thumb_w) * t2
                p.fill_round_rect(bx, y2, width_, 6.0, 3.0,
                                  Color(255, 255, 255, 16))
                p.fill_round_rect(thumb_x, y2, thumb_w, 6.0, 3.0,
                                  Color(255, 255, 255, 62))

    def read_stops(self, doc, c):
        """A gradient's colour stops, in a reused list.

        A gradient command is read and drawn before the next one is read, so
        the same list serves them all.
        """
        out = self._stops
        out.clear()
        first = c.stop_first()
        n = 0 if first < 0 else c.stop_count()
        for i in range(n):
            # The pool only grows: shrinking it would discard `GradStop`s that a
            # gradient with more stops needs again on the next frame.
            while len(self._stop_pool) <= i:
                self._stop_pool.append(GradStop(0.0, Color(0, 0, 0, 0)))
            g = self._stop_pool[i]
            s = doc.stop(first + i)
            g.offset = s.offset
            g.col = Color(s.r, s.g, s.b, s.a)
            out.append(g)
        return out

    def filter_stops(self, f, stops):
        """The same gradient, with `brightness()` and `saturate()` applied."""
        if f.bright == 1 and f.sat == 1:
            return stops
        out = []
        for s in stops:
            out.append(GradStop(s.offset, filter_color(f, s.col)))
        return out

    def draw_image_shadow(self, p, tex, c, f):
        """`drop-shadow` on an image: the silhouette of its alpha, not its box.

        The image is drawn again in the shadow's colour, offset. A blur radius
        turns that into a ring of copies with decreasing opacity, which follows
        the image's transparency: the whole reason to use `drop-shadow` on an
        icon instead of `box-shadow`.
        """
        col = f.ds_col
        p.flush()
        sdl.set_texture_color_mod(tex, col.r, col.g, col.b)

        copies = 1
        if f.ds_blur > 1:
            copies = 8
        alpha = float(col.a) / 255.0
        if copies > 1:
            alpha = alpha / float(copies) * 2.2
            if alpha > 1:
                alpha = 1.0

        prev = p.alpha_mul
        p.alpha_mul = prev * alpha
        if copies == 1:
            p.image_rect4(tex, c.x() + f.ds_dx, c.y() + f.ds_dy, c.w(), c.h(),
                          c.radius(0), c.radius(1), c.radius(2), c.radius(3))
        else:
            rad = f.ds_blur / 2.0
            for i in range(copies):
                ang = float(i) * 2.0 * math.pi / float(copies)
                p.image_rect4(tex, c.x() + f.ds_dx + math.cos(ang) * rad,
                              c.y() + f.ds_dy + math.sin(ang) * rad,
                              c.w(), c.h(), c.radius(0), c.radius(1),
                              c.radius(2), c.radius(3))
        p.alpha_mul = prev
        p.flush()
        sdl.set_texture_color_mod(tex, 255, 255, 255)

    def draw_text_shadow(self, p, doc, c, f):
        """`text-shadow`, with a real blur.

        The text is drawn once into a small texture and enlarged again: the
        GPU's bilinear filter averages neighbours on the way down and up, the
        same technique `filter: blur` uses here and engines use for bloom.
        """
        txt = doc.text_of(c)
        if len(txt) == 0:
            return
        fi = doc.font_info(c.font_id())
        path = self.reg.path_for(fi.face, fi.bold, fi.italic)
        if len(path) == 0:
            return
        size_px = int(fi.size * self.scale + 0.5)
        t = self.fonts.texture(path, size_px, txt, f.ts_col)
        if t.tex == 0:
            return
        w = t.w / self.scale
        h = t.h / self.scale
        x = c.x() + f.ts_dx
        y = c.y() + f.ts_dy

        if f.ts_blur <= 0.5 or self.target == 0:
            p.texture_alpha(t.tex, x, y, w, h, p.alpha_mul)
            return

        p.flush()
        # A margin so the halo is not cut at the edge.
        m = f.ts_blur
        # The halo is drawn outside the batch (to its own texture and back), so
        # the painter's active transform has to be applied by hand. Otherwise
        # the text would move with its animation and the shadow would stay
        # behind.
        c0x, c0y = p.xform(x - m, y - m)
        c1x, c1y = p.xform(x + w + m, y + h + m)
        rx = c0x * self.scale
        ry = c0y * self.scale
        rw = (c1x - c0x) * self.scale
        rh = (c1y - c0y) * self.scale
        if rw <= 1 or rh <= 1:
            return

        # The larger the radius, the smaller the texture: blurrier and cheaper.
        factor = f.ts_blur * self.scale / 2.0
        if factor < 2:
            factor = 2.0
        if factor > 16:
            factor = 16.0
        sw = int(rw / factor)
        sh = int(rh / factor)
        if sw < 2:
            sw = 2
        if sh < 2:
            sh = 2
        scratch = self.ensure_scratch(sw, sh)
        if scratch == 0:
            p.texture_alpha(t.tex, x, y, w, h, p.alpha_mul)
            return

        # The text, reduced into the small texture.
        sdl.set_render_target(self.ren, scratch)
        sdl.set_draw_color(self.ren, 0, 0, 0, 0)
        sdl.clear(self.ren)
        sdl.render_texture_part(
            self.ren, t.tex,
            sdl.FRect(0.0, 0.0, t.w, t.h),
            sdl.FRect(m * self.scale / factor, m * self.scale / factor,
                      t.w / factor, t.h / factor))
        # And back up: the filtering is what blurs it.
        sdl.set_render_target(self.ren, self.target)
        sdl.set_texture_alpha(scratch, int(255.0 * p.alpha_mul))
        sdl.render_texture_part(self.ren, scratch,
                                sdl.FRect(0.0, 0.0, float(sw), float(sh)),
                                sdl.FRect(rx, ry, rw, rh))
        sdl.set_texture_alpha(scratch, 255)
        p.draw_calls = p.draw_calls + 2

    def draw_text(self, p, doc, c, tint=None):
        txt = doc.text_of(c)
        if len(txt) == 0:
            return
        if tint is None:
            tint = Color(0, 0, 0, 0)
        fi = doc.font_info(c.font_id())
        path = self.reg.path_for(fi.face, fi.bold, fi.italic)
        if len(path) == 0:
            return
        # Rasterized at the physical size, drawn at the logical size.
        size_px = int(fi.size * self.scale + 0.5)
        col = Color(c.col_r(), c.col_g(), c.col_b(), c.col_a())
        if tint.a > 0:
            col = tint
        # `letter-spacing` puts space after each character, so the string can
        # no longer be drawn at once: it goes letter by letter, advancing each
        # one's width plus the spacing. The texture cache is per string, so a
        # whole alphabet is just a few entries.
        if fi.spacing != 0:
            x = c.x()
            # The text is walked as is, without splitting it into a list first:
            # a list would be one more allocation per draw command, and storing
            # the characters in it would make the compiler treat the text as
            # retained and never free it.
            for ch in txt:
                if self.subpixel:
                    g = self.fonts.texture_lcd(path, size_px, ch, col)
                else:
                    g = self.fonts.texture(path, size_px, ch, col)
                if g.tex != 0:
                    p.texture_alpha(g.tex, x, c.y(), g.w / self.scale,
                                    g.h / self.scale, p.alpha_mul)
                    x = x + g.w / self.scale + fi.spacing
                else:
                    x = x + fi.spacing
            return

        if self.subpixel:
            t = self.fonts.texture_lcd(path, size_px, txt, col)
        else:
            t = self.fonts.texture(path, size_px, txt, col)
        if t.tex == 0:
            return
        w = t.w / self.scale
        h = t.h / self.scale
        p.texture_alpha(t.tex, c.x(), c.y(), w, h, p.alpha_mul)

        if fi.underline:
            uy = c.y() + h * 0.86
            p.line(c.x(), uy, c.x() + w, uy, 1.0, col)
        if fi.strike:
            sy = c.y() + h * 0.55
            p.line(c.x(), sy, c.x() + w, sy, 1.0, col)
