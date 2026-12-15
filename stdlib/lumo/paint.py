"""
lumo.paint — the rasterizer.

SDL3 draws axis-aligned rectangles, lines and triangles. Everything CSS asks
for (a different radius per corner, linear, radial and conic gradients with
many stops, borders with per-side width and colour, soft shadows) is built
here as geometry and sent in batches with SDL_RenderGeometry.

Three decisions define the quality:

  * **Batching**: a frame's shapes accumulate in a single vertex buffer and
    are sent together. The batch is only cut when a texture (text or image)
    is drawn or the clipping changes.

  * **Supersampling**: everything is painted into a texture at twice the
    resolution and reduced with linear filtering. Curves and text come out
    smooth, at less cost than computing coverage by hand.

  * **Per-vertex colour**: gradients need no shaders. The shape is
    tessellated and each vertex gets the colour sampled from the stops; the
    GPU interpolates (Gouraud). A gradient with many stops is simply
    subdivided more.

Vertices travel in a flat list of `f32`, eight per vertex
(x, y, r, g, b, a, u, v), which is exactly C's `SDL_Vertex`: the buffer handed
to SDL is the same one being filled, with no copies or conversions.
"""

import math

import lumo.sdl as sdl
from lumo.style import Color
from lumo.text import Fonts

VERT_SIZE = 8   # floats per vertex


class Mat:
    """A 3x3 projective matrix, the same one CSS `transform` uses.

        | a  c  e |
        | b  d  f |
        | g  h  1 |

    A full matrix rather than four separate fields, because transforms
    **compose**: if a card rotates and its button also scales, the button must
    end up rotated and scaled, in that order.

    The last row, `g` and `h`, is what enables perspective: with it a
    `rotateY` is not a flat squash, the near side really looks bigger, which
    is what CSS `perspective` does. In a flat transform `g` and `h` are zero
    and everything behaves as an affine transform.
    """

    def __init__(self, a, b, c, d, e, f, g=0.0, h=0.0):
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
        self.g = g
        self.h = h

    def set(self, a, b, c, d, e, f, g=0.0, h=0.0):
        """Becomes that matrix, without creating another."""
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
        self.g = g
        self.h = h

    def set_from(self, o):
        self.set(o.a, o.b, o.c, o.d, o.e, o.f, o.g, o.h)

    def set_mul(self, x, y):
        """Becomes `x` after `y`, in place.

        All eight values are computed before any is written, so it works even
        when `self` is `x` or `y`: exactly the case of an accumulator composed
        with itself.
        """
        a = x.a * y.a + x.c * y.b + x.e * y.g
        b = x.b * y.a + x.d * y.b + x.f * y.g
        c = x.a * y.c + x.c * y.d + x.e * y.h
        d = x.b * y.c + x.d * y.d + x.f * y.h
        e = x.a * y.e + x.c * y.f + x.e
        f = x.b * y.e + x.d * y.f + x.f
        g = x.g * y.a + x.h * y.b + y.g
        h = x.g * y.c + x.h * y.d + y.h
        self.set(a, b, c, d, e, f, g, h)

    def apply(self, x, y):
        w = self.g * x + self.h * y + 1.0
        if w < 0.0001:
            w = 0.0001   # behind the eye: clipped instead of mirrored
        return ((self.a * x + self.c * y + self.e) / w,
                (self.b * x + self.d * y + self.f) / w)

    def mul(self, o):
        """self after o: `o` is applied first, then `self`."""
        return Mat(
            self.a * o.a + self.c * o.b + self.e * o.g,
            self.b * o.a + self.d * o.b + self.f * o.g,
            self.a * o.c + self.c * o.d + self.e * o.h,
            self.b * o.c + self.d * o.d + self.f * o.h,
            self.a * o.e + self.c * o.f + self.e,
            self.b * o.e + self.d * o.f + self.f,
            self.g * o.a + self.h * o.b + o.g,
            self.g * o.c + self.h * o.d + o.h,
        )

    def is_identity(self):
        return (self.a == 1.0 and self.b == 0.0 and self.c == 0.0
                and self.d == 1.0 and self.e == 0.0 and self.f == 0.0)

    def scale_of(self):
        """Average scale, to adjust line thickness and radii."""
        sx = math.sqrt(self.a * self.a + self.b * self.b)
        sy = math.sqrt(self.c * self.c + self.d * self.d)
        return (sx + sy) / 2.0


def identity():
    return Mat(1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0)


def transform_about_into(out, cx, cy, tx, ty, sx, sy, rot_deg,
                         rot_x=0.0, rot_y=0.0, persp=0.0, tz=0.0):
    """Like `transform_about`, but written into an existing matrix.

    The flat case —that of nearly every element— allocates nothing. The rare
    3D rotation composes separate matrices and copies the result at the end.
    """
    r = rot_deg * math.pi / 180.0
    cs = math.cos(r)
    sn = math.sin(r)
    a = cs * sx
    b = sn * sx
    c = -sn * sy
    d = cs * sy
    out.set(a, b, c, d,
            cx + tx - (a * cx + c * cy), cy + ty - (b * cx + d * cy),
            0.0, 0.0)
    if rot_x == 0.0 and rot_y == 0.0 and tz == 0.0:
        return out
    p = persp if persp > 1.0 else 800.0
    ax = rot_x * math.pi / 180.0
    ay = rot_y * math.pi / 180.0
    k = p / (p - tz) if p - tz > 1.0 else 1.0
    m3 = Mat(math.cos(ay) * k, 0.0, 0.0, math.cos(ax) * k, 0.0, 0.0,
             -math.sin(ay) / p, -math.sin(ax) / p)
    t1 = Mat(1.0, 0.0, 0.0, 1.0, -cx, -cy, 0.0, 0.0)
    t2 = Mat(1.0, 0.0, 0.0, 1.0, cx, cy, 0.0, 0.0)
    out.set_mul(out, t2.mul(m3.mul(t1)))
    return out


def transform_about(cx, cy, tx, ty, sx, sy, rot_deg,
                    rot_x=0.0, rot_y=0.0, persp=0.0, tz=0.0):
    """CSS `transform` together with its `transform-origin`.

    `rot_x`, `rot_y` and `persp` are the three 3D pieces: turning the
    element's plane about its horizontal or vertical axis, and how far away
    the eye is. Without `perspective` the rotation is just a squash, which is
    exactly what CSS does when you do not declare it.
    """
    r = rot_deg * math.pi / 180.0
    cs = math.cos(r)
    sn = math.sin(r)
    # T(cx,cy) · T(tx,ty) · R · S · T(-cx,-cy)
    a = cs * sx
    b = sn * sx
    c = -sn * sy
    d = cs * sy
    flat = Mat(a, b, c, d,
               cx + tx - (a * cx + c * cy), cy + ty - (b * cx + d * cy),
               0.0, 0.0)
    if rot_x == 0.0 and rot_y == 0.0 and tz == 0.0:
        return flat

    # The 3D rotation happens about the origin with the eye at distance
    # `persp`; without a declared perspective a distant default is used.
    p = persp if persp > 1.0 else 800.0
    ax = rot_x * math.pi / 180.0
    ay = rot_y * math.pi / 180.0
    # `translateZ` moves the plane nearer or farther: under perspective that is
    # a scale about the origin, the same a browser applies.
    k = p / (p - tz) if p - tz > 1.0 else 1.0
    m3 = Mat(math.cos(ay) * k, 0.0, 0.0, math.cos(ax) * k, 0.0, 0.0,
             -math.sin(ay) / p, -math.sin(ax) / p)
    # Move the origin to the anchor, rotate, and move it back.
    t1 = Mat(1.0, 0.0, 0.0, 1.0, -cx, -cy, 0.0, 0.0)
    t2 = Mat(1.0, 0.0, 0.0, 1.0, cx, cy, 0.0, 0.0)
    return flat.mul(t2.mul(m3.mul(t1)))


class GradStop:
    def __init__(self, offset, col):
        self.offset = offset
        self.col = col


def sample_stops(stops, t):
    """The gradient's colour at position t (0..1), interpolated."""
    n = len(stops)
    if n == 0:
        return Color(0, 0, 0, 0)
    if n == 1:
        return stops[0].col
    if t <= stops[0].offset:
        return stops[0].col
    if t >= stops[n - 1].offset:
        return stops[n - 1].col
    for i in range(n - 1):
        a = stops[i]
        b = stops[i + 1]
        if t >= a.offset and t <= b.offset:
            span = b.offset - a.offset
            if span < 0.0001:
                return b.col
            return a.col.mix(b.col, (t - a.offset) / span)
    return stops[n - 1].col


# The start angles of the four corners of a rounded outline.
_A0 = [math.pi, math.pi * 1.5, 0.0, math.pi * 0.5]

# "No shape clipping". Shared and never modified: removing the clip is one of
# the most frequent things in a frame, and a new empty list each time would
# leave the previous one behind.
_NO_CLIP: list[tuple[f64, f64]] = []


class Painter:
    def __init__(self, ren, scale):
        self.ren = ren
        self.verts: list[f32] = []
        self.idx: list[i32] = []
        self.scale = scale
        self.draw_calls = 0
        self.clip_stack = []      # x, y, w, h per level
        self.alpha_mul = 1.0      # inherited opacity (animations)
        self.off_x = 0.0          # global offset (the element's transform)
        self.off_y = 0.0
        # The active affine transform, already composed with the ancestors'.
        # The identity is built once: `clear_transform` runs on every change
        # of document element, and nobody modifies a matrix in place through
        # `self.mat`; only the reference is replaced.
        self._ident = identity()
        self.mat = self._ident
        self.t_on = False
        self.t_rot = 0.0          # accumulated rotation, to rotate textures
        # Shape clipping (`clip-path`): a convex polygon in screen coordinates
        # each triangle is cut against before being emitted. That covers
        # `inset`, `circle` and `polygon`.
        self.clip_poly = []
        # Path work buffers. Outlines and clips are recomputed several times
        # per element and frame; reusing these avoids dozens of throwaway
        # lists per rounded card. There are two outline buffers because a
        # frame needs the outer and inner outline at once, and three clip
        # buffers because the band algorithm reads from one while writing to
        # another.
        self._pts_a: list[tuple[f64, f64]] = []
        self._pts_b: list[tuple[f64, f64]] = []
        self._clip_a: list[tuple[f64, f64]] = []
        self._clip_b: list[tuple[f64, f64]] = []
        self._clip_band: list[tuple[f64, f64]] = []
        self._cuts: list[f64] = []
        self._ring_a: list[int] = []
        self._ring_b: list[int] = []
        self._rr = [0.0, 0.0, 0.0, 0.0]
        self._cx = [0.0, 0.0, 0.0, 0.0]
        self._cy = [0.0, 0.0, 0.0, 0.0]

    def begin_frame(self):
        """Leaves the painter as if newly created, but keeps its buffers.

        A frame's vertex batch reaches hundreds of kilobytes. Reusing it
        allocates nothing in steady state, as any renderer does, instead of
        growing a new buffer from zero every frame.
        """
        self.verts.clear()
        self.idx.clear()
        self.draw_calls = 0
        self.alpha_mul = 1.0
        self.off_x = 0.0
        self.off_y = 0.0
        self.mat = self._ident
        self.t_on = False
        self.t_rot = 0.0
        self.clip_stack.clear()
        self.clip_poly = _NO_CLIP

    # ── batches────────────────────────────────────────────
    def nverts(self):
        return len(self.verts) // VERT_SIZE

    def flush(self):
        if len(self.verts) == 0:
            return
        sdl.render_geometry(self.ren, self.verts, self.idx)
        # `clear()` rather than `= []`: SDL already copied the vertices, so the
        # buffer can be reused. A new list per batch would throw away a whole
        # frame's storage on every flush, megabytes per second at 60 fps.
        self.verts.clear()
        self.idx.clear()
        self.draw_calls = self.draw_calls + 1

    def xform(self, x, y):
        """Maps a point from document space to screen space."""
        if not self.t_on:
            return x + self.off_x, y + self.off_y
        qx, qy = self.mat.apply(x, y)
        return qx + self.off_x, qy + self.off_y

    def set_matrix(self, m, rot_deg=0.0):
        self.mat = m
        self.t_on = not m.is_identity()
        self.t_rot = rot_deg

    def set_transform(self, cx, cy, sx, sy, rot_deg, tx, ty):
        self.set_matrix(transform_about(cx, cy, tx, ty, sx, sy, rot_deg), rot_deg)

    def set_transform_off(self, tx, ty):
        self.off_x = tx
        self.off_y = ty

    def clear_transform(self):
        self.mat = self._ident
        self.t_on = False
        self.t_rot = 0.0
        self.off_x = 0.0
        self.off_y = 0.0
        self.alpha_mul = 1.0

    def _push_vertex(self, px, py, c, a, u, v):
        n = self.nverts()
        self.verts.append(px)
        self.verts.append(py)
        self.verts.append(float(c.r) / 255.0)
        self.verts.append(float(c.g) / 255.0)
        self.verts.append(float(c.b) / 255.0)
        self.verts.append(a)
        self.verts.append(u)
        self.verts.append(v)
        return n

    def vertex(self, x, y, c, alpha=1.0):
        qx, qy = self.xform(x, y)
        return self._push_vertex(qx * self.scale, qy * self.scale, c,
                                 float(c.a) / 255.0 * alpha * self.alpha_mul,
                                 0.0, 0.0)

    def vertex_raw(self, x, y, c, alpha=1.0):
        """A vertex already in screen coordinates, not transformed again."""
        return self._push_vertex(x, y, c, float(c.a) / 255.0 * alpha, 0.0, 0.0)

    def vertex_uv(self, x, y, c, alpha, u, v):
        qx, qy = self.xform(x, y)
        return self._push_vertex(qx * self.scale, qy * self.scale, c,
                                 float(c.a) / 255.0 * alpha * self.alpha_mul,
                                 u, v)

    def vert_at(self, i, field):
        return float(self.verts[i * VERT_SIZE + field])

    def tri(self, a, b, c):
        if len(self.clip_poly) >= 3:
            self.tri_clipped(a, b, c)
            return
        self.idx.append(a)
        self.idx.append(b)
        self.idx.append(c)

    def tri_clipped(self, a, b, c):
        """Emits a triangle cut against the active `clip-path`."""
        piece = self.clip_tri(self.clip_poly,
                              self.vert_at(a, 0), self.vert_at(a, 1),
                              self.vert_at(b, 0), self.vert_at(b, 1),
                              self.vert_at(c, 0), self.vert_at(c, 1))
        if len(piece) < 3:
            return
        # The colour comes from the first vertex: within one shape's triangle
        # the three usually match, and where they do not, the difference is
        # invisible along a clip edge.
        col = Color(int(self.vert_at(a, 2) * 255.0),
                    int(self.vert_at(a, 3) * 255.0),
                    int(self.vert_at(a, 4) * 255.0),
                    int(self.vert_at(a, 5) * 255.0))
        saved = self.clip_poly
        self.clip_poly = _NO_CLIP
        v0 = self.vertex_raw(piece[0][0], piece[0][1], col, 1.0)
        prev = self.vertex_raw(piece[1][0], piece[1][1], col, 1.0)
        for i in range(2, len(piece)):
            cur = self.vertex_raw(piece[i][0], piece[i][1], col, 1.0)
            self.idx.append(v0)
            self.idx.append(prev)
            self.idx.append(cur)
            prev = cur
        self.clip_poly = saved

    # ── outline with a radius per corner ──────────────────
    def seg_for(self, r):
        seg = int(r * self.scale / 2.0) + 3
        if seg > 28:
            seg = 28
        return seg

    def outline_into(self, pts, x, y, w, h, r0, r1, r2, r3, seg):
        """A clockwise outline with a radius per corner, written into the list
        it is given.

        It always emits 4*(seg+1) points, even with radius 0, so two different
        outlines (the outer and inner edge of a frame, for example) have the
        same number of vertices and can be stitched without special cases.
        """
        pts.clear()
        half_w = w / 2.0
        half_h = h / 2.0
        rr = self._rr
        rr[0] = r0
        rr[1] = r1
        rr[2] = r2
        rr[3] = r3
        for i in range(4):
            if rr[i] < 0:
                rr[i] = 0.0
            if rr[i] > half_w:
                rr[i] = half_w
            if rr[i] > half_h:
                rr[i] = half_h

        cx = self._cx
        cy = self._cy
        cx[0] = x + rr[0]
        cx[1] = x + w - rr[1]
        cx[2] = x + w - rr[2]
        cx[3] = x + rr[3]
        cy[0] = y + rr[0]
        cy[1] = y + rr[1]
        cy[2] = y + h - rr[2]
        cy[3] = y + h - rr[3]

        for c in range(4):
            for s in range(seg + 1):
                t = float(s) / float(seg)
                ang = _A0[c] + t * (math.pi / 2.0)
                pts.append((cx[c] + math.cos(ang) * rr[c],
                            cy[c] + math.sin(ang) * rr[c]))
        return pts

    def outline(self, x, y, w, h, r0, r1, r2, r3, seg):
        """The outline in a new list. Inside the painter, `outline_into` is
        used with a reused buffer."""
        pts: list[tuple[f64, f64]] = []
        self.outline_into(pts, x, y, w, h, r0, r1, r2, r3, seg)
        return pts

    # ── solid fill ────────────────────────────────────────
    def fill_rect4(self, x, y, w, h, r0, r1, r2, r3, col, alpha=1.0):
        if w <= 0 or h <= 0 or col.a == 0 or alpha <= 0:
            return
        rmax = r0
        if r1 > rmax:
            rmax = r1
        if r2 > rmax:
            rmax = r2
        if r3 > rmax:
            rmax = r3
        pts = self.outline_into(self._pts_a, x, y, w, h, r0, r1, r2, r3,
                                self.seg_for(rmax))
        n = len(pts)
        if n < 3:
            return
        center = self.vertex(x + w / 2.0, y + h / 2.0, col, alpha)
        first = self.vertex(pts[0][0], pts[0][1], col, alpha)
        prev = first
        for i in range(1, n):
            cur = self.vertex(pts[i][0], pts[i][1], col, alpha)
            self.tri(center, prev, cur)
            prev = cur
        self.tri(center, prev, first)

    def fill_round_rect(self, x, y, w, h, r, col, alpha=1.0):
        self.fill_rect4(x, y, w, h, r, r, r, r, col, alpha)

    # ── gradients ─────────────────────────────────────────
    def clip_half_into(self, out, poly, nx, ny, d):
        """Clips `poly` against the half-plane n*p <= d (Sutherland-Hodgman),
        writing into `out`. `out` and `poly` must be different lists."""
        out.clear()
        n = len(poly)
        if n == 0:
            return out
        for i in range(n):
            a = poly[i]
            b = poly[(i + 1) % n]
            da = a[0] * nx + a[1] * ny - d
            db = b[0] * nx + b[1] * ny - d
            a_in = da <= 0
            b_in = db <= 0
            if a_in:
                out.append(a)
            if a_in != b_in:
                t = da / (da - db)
                out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
        return out

    def clip_half(self, poly, nx, ny, d):
        """Like `clip_half_into`, but into a new list."""
        out: list[tuple[f64, f64]] = []
        self.clip_half_into(out, poly, nx, ny, d)
        return out

    def fill_poly(self, poly, gx1, gy1, dx, dy, len2, stops, alpha):
        """A fan over a polygon, colouring each vertex by its projection."""
        n = len(poly)
        if n < 3:
            return
        # A Color is a value (see `style.Color`): creating one per vertex
        # allocates nothing.
        v0 = self.vertex(
            poly[0][0], poly[0][1],
            sample_stops(stops, ((poly[0][0] - gx1) * dx
                                 + (poly[0][1] - gy1) * dy) / len2),
            alpha)
        prev = self.vertex(
            poly[1][0], poly[1][1],
            sample_stops(stops, ((poly[1][0] - gx1) * dx
                                 + (poly[1][1] - gy1) * dy) / len2),
            alpha)
        for i in range(2, n):
            t = ((poly[i][0] - gx1) * dx + (poly[i][1] - gy1) * dy) / len2
            cur = self.vertex(poly[i][0], poly[i][1],
                              sample_stops(stops, t), alpha)
            self.tri(v0, prev, cur)
            prev = cur

    # ── text ──────────────────────────────────────────────
    def text(self, fonts, path, size_px, s, x, y, col, alpha=1.0):
        """Writes text on the canvas. Returns the width it took.

        Whatever the app draws with the `Painter` (a chart, a board, a 3D
        scene) also needs labels: axes, prices, titles. The app creates `fonts`
        once with `Fonts(p.ren)`; it caches open fonts and textures, so
        repeating the same string every frame costs nothing.

        Text is rasterized at the physical size (with supersampling applied)
        and drawn at the logical size, which keeps it sharp.
        """
        if len(s) == 0:
            return 0.0
        t = fonts.texture(path, int(size_px * self.scale + 0.5), s, col)
        if t.tex == 0:
            return 0.0
        w = t.w / self.scale
        h = t.h / self.scale
        self.texture_alpha(t.tex, x, y, w, h, alpha)
        return w

    def text_width(self, fonts, path, size_px, s):
        """How wide that text would be, without drawing it: for centring."""
        w, h = fonts.measure(path, int(size_px * self.scale + 0.5), s)
        return w / self.scale

    def text_size(self, fonts, path, size_px, s):
        """Width and height of a line of text."""
        w, h = fonts.measure(path, int(size_px * self.scale + 0.5), s)
        return w / self.scale, h / self.scale

    def text_align(self, fonts, path, size_px, s, x, y, col, ax=0.0, ay=0.0,
                   alpha=1.0):
        """Anchored text: `ax`/`ay` are 0 = left/top, .5 = centre, 1 = right/bottom.

        Centring a label over a bar or pinning a price to an axis's right edge
        is half of what a chart does; with only the top-left corner you would
        measure by hand every time.
        """
        tw, th = self.text_size(fonts, path, size_px, s)
        return self.text(fonts, path, size_px, s, x - tw * ax, y - th * ay, col,
                         alpha)

    def text_rot(self, fonts, path, size_px, s, x, y, grados, col, ax=0.5,
                 ay=0.5, alpha=1.0):
        """Text rotated about its anchor. For the labels of a vertical axis."""
        if len(s) == 0:
            return
        t = fonts.texture(path, int(size_px * self.scale + 0.5), s, col)
        if t.tex == 0:
            return
        w = t.w / self.scale
        h = t.h / self.scale
        before_m = self.mat
        before_on = self.t_on
        before_rot = self.t_rot
        self.set_matrix(transform_about(x, y, 1.0, 1.0, 0.0, 0.0, grados),
                        grados)
        self.texture_alpha(t.tex, x - w * ax, y - h * ay, w, h, alpha)
        self.mat = before_m
        self.t_on = before_on
        self.t_rot = before_rot

    def text_block(self, fonts, path, size_px, lines, x, y, col,
                   leading_=1.35, ax=0.0, alpha=1.0):
        """Several lines, one below the other. Returns the total height."""
        step_ = size_px * leading_
        yy = y
        for l in lines:
            self.text_align(fonts, path, size_px, l, x, yy, col, ax, 0.0, alpha)
            yy = yy + step_
        return yy - y

    # ── strokes───────────────────────────────────────────
    def stroke_poly(self, pts, grosor, col, closed=False, alpha=1.0):
        """Strokes a polyline with round joins.

        Chaining `line()` would leave a notch at each vertex: the two segments
        meet and a triangular gap opens between them. A circle the diameter of
        the stroke at each join covers it, which is what `line-join: round`
        does.
        """
        n = len(pts)
        if n < 2:
            return
        for i in range(n - 1):
            self.line(pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1],
                      grosor, col, alpha)
        if closed:
            self.line(pts[n - 1][0], pts[n - 1][1], pts[0][0], pts[0][1],
                      grosor, col, alpha)
        if grosor > 1.5:
            from_i = 0 if closed else 1
            to_i = n if closed else n - 1
            for i in range(from_i, to_i):
                self.circle(pts[i][0], pts[i][1], grosor / 2.0, col, alpha)

    def dashed_line(self, x1, y1, x2, y2, grosor, col, trazo=6.0, gap_px=5.0,
                    alpha=1.0):
        """A dashed line. For guides, grids and reference lines."""
        dx = x2 - x1
        dy = y2 - y1
        d = math.sqrt(dx * dx + dy * dy)
        if d < 0.01:
            return
        ux = dx / d
        uy = dy / d
        t = 0.0
        while t < d:
            t2 = t + trazo
            if t2 > d:
                t2 = d
            self.line(x1 + ux * t, y1 + uy * t, x1 + ux * t2, y1 + uy * t2,
                      grosor, col, alpha)
            t = t2 + gap_px

    def bezier(self, x1, y1, cx1, cy1, cx2, cy2, x2, y2, grosor, col,
               alpha=1.0):
        """A stroked cubic Bézier, the same as in an SVG `path`."""
        steps_ = self.seg_for((abs(x2 - x1) + abs(y2 - y1) + abs(cx1 - x1)
                               + abs(cy1 - y1)) / 2.0)
        if steps_ < 8:
            steps_ = 8
        pts = []
        for i in range(steps_ + 1):
            t = float(i) / float(steps_)
            u = 1.0 - t
            a = u * u * u
            b = 3.0 * u * u * t
            c = 3.0 * u * t * t
            d = t * t * t
            pts.append((a * x1 + b * cx1 + c * cx2 + d * x2,
                        a * y1 + b * cy1 + c * cy2 + d * y2))
        self.stroke_poly(pts, grosor, col, False, alpha)

    def set_clip_poly(self, pts):
        """Turns on shape clipping. An empty list turns it off."""
        self.flush()
        self.clip_poly = pts

    def clear_clip_poly(self):
        if len(self.clip_poly) > 0:
            self.flush()
            self.clip_poly = _NO_CLIP

    def clip_tri(self, poly, ax, ay, bx, by, cx, cy):
        """Cuts a triangle against a convex polygon (Sutherland-Hodgman).

        Each edge is clipped against each side of the shape; what survives is
        the inside part, ready to be drawn as a fan. It is what a GPU does with
        a clip plane.
        """
        out_pts = [(ax, ay), (bx, by), (cx, cy)]
        n = len(poly)
        for i in range(n):
            p1 = poly[i]
            p2 = poly[(i + 1) % n]
            ex = p2[0] - p1[0]
            ey = p2[1] - p1[1]
            in_pts = out_pts
            out_pts = []
            m = len(in_pts)
            if m == 0:
                return out_pts
            for j in range(m):
                a = in_pts[j]
                b = in_pts[(j + 1) % m]
                # Cross product: positive is the inside.
                da = ex * (a[1] - p1[1]) - ey * (a[0] - p1[0])
                db = ex * (b[1] - p1[1]) - ey * (b[0] - p1[0])
                if da <= 0:
                    out_pts.append(a)
                if (da <= 0) != (db <= 0):
                    t = da / (da - db)
                    out_pts.append((a[0] + (b[0] - a[0]) * t,
                                    a[1] + (b[1] - a[1]) * t))
        return out_pts

    def poly(self, pts, col, alpha=1.0):
        """A single-colour convex polygon, as a fan of triangles.

        This is the primitive you need when what you draw is not a box: a 3D
        projection, a candle, the area under a curve. It joins the same batch
        as everything else, so a thousand polygons are still a single draw
        call.
        """
        n = len(pts)
        if n < 3:
            return
        v0 = self.vertex(pts[0][0], pts[0][1], col, alpha)
        prev = self.vertex(pts[1][0], pts[1][1], col, alpha)
        for i in range(2, n):
            cur = self.vertex(pts[i][0], pts[i][1], col, alpha)
            self.tri(v0, prev, cur)
            prev = cur

    def rect(self, x, y, w, h, col, alpha=1.0):
        """A rectangle without rounded corners: two triangles and little more."""
        if w <= 0 or h <= 0:
            return
        a = self.vertex(x, y, col, alpha)
        b = self.vertex(x + w, y, col, alpha)
        c = self.vertex(x + w, y + h, col, alpha)
        d = self.vertex(x, y + h, col, alpha)
        self.tri(a, b, c)
        self.tri(a, c, d)

    def fill_linear(self, x, y, w, h, r0, r1, r2, r3, gx1, gy1, gx2, gy2,
                    stops, alpha=1.0):
        """Linear gradient, in bands perpendicular to the gradient's axis.

        A fan from the centre would produce triangles that cross the axis and
        mix colours from different segments (it looks like an hourglass).
        Cutting the shape into bands perpendicular to the axis keeps each
        triangle within a single segment, and the GPU's interpolation gives the
        right ramp, rounded corners included.
        """
        if w <= 0 or h <= 0 or len(stops) == 0:
            return
        dx = gx2 - gx1
        dy = gy2 - gy1
        len2 = dx * dx + dy * dy
        if len2 < 0.0001:
            self.fill_rect4(x, y, w, h, r0, r1, r2, r3, stops[0].col, alpha)
            return

        rmax = r0
        if r1 > rmax:
            rmax = r1
        if r2 > rmax:
            rmax = r2
        if r3 > rmax:
            rmax = r3
        shape = self.outline_into(self._pts_a, x, y, w, h, r0, r1, r2, r3,
                                  self.seg_for(rmax))
        if len(shape) < 3:
            return

        # Cuts: the stops themselves plus subdivisions, so the ramp stays
        # smooth even over long stretches between two colours.
        cuts = self._cuts
        cuts.clear()
        extent = math.sqrt(len2)
        per_stop = 6
        for i in range(len(stops) - 1):
            a = stops[i].offset
            b = stops[i + 1].offset
            for k in range(per_stop):
                cuts.append(a + (b - a) * float(k) / float(per_stop))
        cuts.append(stops[len(stops) - 1].offset)

        # Unit normal of the axis, to express the cuts as half-planes.
        ux = dx / extent
        uy = dy / extent
        base = gx1 * ux + gy1 * uy

        # Three rotating buffers: the band being painted, the remaining
        # polygon and the one just read. Clipping into the list being read
        # does not work, and two new lists per cut would be the largest
        # allocation in all of painting.
        current = self._clip_a
        current.clear()
        for q in range(len(shape)):
            current.append(shape[q])
        spare = self._clip_b
        band = self._clip_band
        for i in range(len(cuts) - 1):
            d_hi = base + cuts[i + 1] * extent
            # band = the part of the polygon that projects below the cut
            self.clip_half_into(band, current, ux, uy, d_hi)
            # the rest goes on to the next band
            self.clip_half_into(spare, current, -ux, -uy, -d_hi)
            tmp = current
            current = spare
            spare = tmp
            self.fill_poly(band, gx1, gy1, dx, dy, len2, stops, alpha)
        self.fill_poly(current, gx1, gy1, dx, dy, len2, stops, alpha)

    def fill_radial(self, x, y, w, h, cx, cy, rx, ry, stops, alpha=1.0):
        """Radial gradient: concentric rings, one per colour segment."""
        if w <= 0 or h <= 0 or len(stops) == 0 or rx <= 0 or ry <= 0:
            return
        rings = 16
        seg = 32
        # Two rotating rings: the one just emitted and the previous one, which
        # the triangles are stitched to.
        prev_ring = self._ring_a
        prev_ring.clear()
        cur = self._ring_b
        center = self.vertex(cx, cy, sample_stops(stops, 0.0), alpha)

        for ring in range(1, rings + 1):
            t = float(ring) / float(rings)
            col = sample_stops(stops, t)
            cur.clear()
            for s in range(seg + 1):
                ang = float(s) / float(seg) * (math.pi * 2.0)
                px = cx + math.cos(ang) * rx * t
                py = cy + math.sin(ang) * ry * t
                if px < x:
                    px = x
                if px > x + w:
                    px = x + w
                if py < y:
                    py = y
                if py > y + h:
                    py = y + h
                cur.append(self.vertex(px, py, col, alpha))
            if ring == 1:
                for s in range(seg):
                    self.tri(center, cur[s], cur[s + 1])
            else:
                for s in range(seg):
                    self.tri(prev_ring[s], cur[s], cur[s + 1])
                    self.tri(prev_ring[s], cur[s + 1], prev_ring[s + 1])
            tmp_ring = prev_ring
            prev_ring = cur
            cur = tmp_ring

    def fill_conic(self, x, y, w, h, cx, cy, angle0, stops, alpha=1.0):
        """Conic gradient: a fan where the colour depends on the angle."""
        if len(stops) == 0:
            return
        seg = 96
        rad = math.sqrt(w * w + h * h)
        center = self.vertex(cx, cy, sample_stops(stops, 0.0), alpha)
        prev = 0
        for s in range(seg + 1):
            t = float(s) / float(seg)
            ang = angle0 + t * (math.pi * 2.0)
            px = cx + math.cos(ang - math.pi / 2.0) * rad
            py = cy + math.sin(ang - math.pi / 2.0) * rad
            v = self.vertex(px, py, sample_stops(stops, t), alpha)
            if s > 0:
                self.tri(center, prev, v)
            prev = v

    # ── borders───────────────────────────────────────────
    def borders(self, x, y, w, h, r0, r1, r2, r3, wt, wr, wb, wl,
                ct, cr, cb, cl, alpha=1.0):
        """The ring between the outer and the inner outline.

        If all four sides share width and colour the ring is even; when they
        differ, each quarter of the outline takes its side's colour, which is
        what a browser does as soon as there are rounded corners.
        """
        if wt <= 0 and wr <= 0 and wb <= 0 and wl <= 0:
            return
        rmax = r0
        if r1 > rmax:
            rmax = r1
        if r2 > rmax:
            rmax = r2
        if r3 > rmax:
            rmax = r3
        seg = self.seg_for(rmax)
        outer = self.outline_into(self._pts_a, x, y, w, h, r0, r1, r2, r3, seg)
        inner = self.outline_into(self._pts_b, x + wl, y + wt,
                                  w - wl - wr, h - wt - wb,
                                  r0 - wl, r1 - wr, r2 - wr, r3 - wl, seg)
        n = len(outer)
        if n != len(inner) or n < 3:
            return

        per_corner = seg + 1
        base = self.nverts()
        for i in range(n):
            corner = i // per_corner
            col = ct
            if corner == 1:
                col = cr
            elif corner == 2:
                col = cb
            elif corner == 3:
                col = cl
            self.vertex(outer[i][0], outer[i][1], col, alpha)
            self.vertex(inner[i][0], inner[i][1], col, alpha)
        for i in range(n):
            j = (i + 1) % n
            o0 = base + i * 2
            i0 = base + i * 2 + 1
            o1 = base + j * 2
            i1 = base + j * 2 + 1
            self.tri(o0, o1, i0)
            self.tri(i0, o1, i1)

    # ── shadows──────────────────────────────────────────
    def shadow(self, x, y, w, h, r, blur, spread, dx, dy, col, alpha=1.0):
        """box-shadow as concentric layers with quadratic falloff.

        The opacity profile is chosen to match a browser's Gaussian blur.
        """
        if blur <= 0 and spread <= 0:
            self.fill_round_rect(x + dx, y + dy, w, h, r, col, alpha)
            return
        layers = 10
        for i in range(layers):
            t = float(i) / float(layers - 1)
            grow = spread + blur * t
            falloff = (1.0 - t) * (1.0 - t)
            a = alpha * falloff / float(layers) * 3.2
            self.fill_round_rect(x + dx - grow, y + dy - grow, w + grow * 2.0,
                                 h + grow * 2.0, r + grow, col, a)

    def stroke_round_rect(self, x, y, w, h, r, bw, col, alpha=1.0):
        """An outline of uniform width and colour: the common `border` case."""
        self.borders(x, y, w, h, r, r, r, r, bw, bw, bw, bw, col, col, col, col,
                     alpha)

    def circle(self, cx, cy, rad, col, alpha=1.0):
        self.fill_round_rect(cx - rad, cy - rad, rad * 2.0, rad * 2.0, rad, col,
                             alpha)

    def line(self, x1, y1, x2, y2, thick, col, alpha=1.0):
        dx = x2 - x1
        dy = y2 - y1
        d = math.sqrt(dx * dx + dy * dy)
        if d < 0.001:
            return
        nx = -dy / d * thick / 2.0
        ny = dx / d * thick / 2.0
        a = self.vertex(x1 + nx, y1 + ny, col, alpha)
        b = self.vertex(x2 + nx, y2 + ny, col, alpha)
        c = self.vertex(x2 - nx, y2 - ny, col, alpha)
        e = self.vertex(x1 - nx, y1 - ny, col, alpha)
        self.tri(a, b, c)
        self.tri(a, c, e)

    def image_rect4(self, tex, x, y, w, h, r0, r1, r2, r3, alpha=1.0):
        """Draws an image with rounded corners.

        Instead of clipping (SDL clips only to straight rectangles), the rounded
        outline is tessellated and each vertex gets texture coordinates. The
        GPU does the rest.
        """
        if tex == 0 or w <= 0 or h <= 0:
            return
        self.flush()
        rmax = r0
        if r1 > rmax:
            rmax = r1
        if r2 > rmax:
            rmax = r2
        if r3 > rmax:
            rmax = r3
        pts = self.outline_into(self._pts_a, x, y, w, h, r0, r1, r2, r3,
                                self.seg_for(rmax))
        n = len(pts)
        if n < 3:
            return

        white = Color(255, 255, 255, 255)
        center = self.vertex_uv(x + w / 2.0, y + h / 2.0, white, alpha, 0.5, 0.5)
        first = self.vertex_uv(pts[0][0], pts[0][1], white, alpha,
                               (pts[0][0] - x) / w, (pts[0][1] - y) / h)
        prev = first
        for i in range(1, n):
            cur = self.vertex_uv(pts[i][0], pts[i][1], white, alpha,
                                 (pts[i][0] - x) / w, (pts[i][1] - y) / h)
            self.tri(center, prev, cur)
            prev = cur
        self.tri(center, prev, first)

        sdl.render_geometry(self.ren, self.verts, self.idx, tex)
        self.verts.clear()
        self.idx.clear()
        self.draw_calls = self.draw_calls + 1

    # ── textures ──────────────────────────────────────────
    def texture(self, tex, x, y, w, h):
        self.texture_alpha(tex, x, y, w, h, 1.0)

    def texture_alpha(self, tex, x, y, w, h, alpha):
        """Draws a texture honouring the active transform and opacity."""
        if tex == 0:
            return
        self.flush()
        a = alpha
        if a < 0:
            a = 0.0
        if a > 1:
            a = 1.0
        sdl.set_texture_alpha(tex, int(a * 255.0))

        # The corners are transformed like the geometry.
        p0x, p0y = self.xform(x, y)
        p1x, p1y = self.xform(x + w, y + h)
        dst = sdl.FRect(p0x * self.scale, p0y * self.scale,
                        (p1x - p0x) * self.scale, (p1y - p0y) * self.scale)
        if self.t_on and self.t_rot != 0:
            # With rotation SDL must do it: the centre is the element's.
            qx, qy = self.xform(x + w / 2.0, y + h / 2.0)
            esc = self.mat.scale_of()
            dw = w * esc * self.scale
            dh = h * esc * self.scale
            r = sdl.FRect(qx * self.scale - dw / 2.0, qy * self.scale - dh / 2.0,
                          dw, dh)
            sdl.render_texture_rotated(self.ren, tex, r, self.t_rot, dw / 2.0,
                                       dh / 2.0)
        else:
            sdl.render_texture(self.ren, tex, dst)
        if a < 1:
            sdl.set_texture_alpha(tex, 255)
        self.draw_calls = self.draw_calls + 1

    # ── clipping──────────────────────────────────────────
    def push_clip(self, x, y, w, h):
        """Intersects with the current clip, like a nested overflow:hidden."""
        nx = x
        ny = y
        nw = w
        nh = h
        depth = len(self.clip_stack) // 4
        if depth > 0:
            b = (depth - 1) * 4
            px = self.clip_stack[b]
            py = self.clip_stack[b + 1]
            pw = self.clip_stack[b + 2]
            ph = self.clip_stack[b + 3]
            if nx < px:
                nw = nw - (px - nx)
                nx = px
            if ny < py:
                nh = nh - (py - ny)
                ny = py
            if nx + nw > px + pw:
                nw = px + pw - nx
            if ny + nh > py + ph:
                nh = py + ph - ny
        if nw < 0:
            nw = 0.0
        if nh < 0:
            nh = 0.0
        self.clip_stack.append(nx)
        self.clip_stack.append(ny)
        self.clip_stack.append(nw)
        self.clip_stack.append(nh)
        self.apply_clip()

    def pop_clip(self):
        n = len(self.clip_stack)
        if n >= 4:
            for _ in range(4):
                self.clip_stack.pop()
        self.apply_clip()

    def apply_clip(self):
        self.flush()
        depth = len(self.clip_stack) // 4
        if depth == 0:
            sdl.clear_clip(self.ren)
            return
        b = (depth - 1) * 4
        sdl.set_clip(self.ren,
                     int(self.clip_stack[b] * self.scale),
                     int(self.clip_stack[b + 1] * self.scale),
                     int(self.clip_stack[b + 2] * self.scale),
                     int(self.clip_stack[b + 3] * self.scale))

    def reset_clip(self):
        self.clip_stack.clear()
        self.flush()
        sdl.clear_clip(self.ren)
