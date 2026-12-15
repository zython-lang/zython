"""zython.gfx2d — pure-Zython 2D vector & pixel rasterizer.

Provides `Color`, `Matrix2D`, `LinearGradient`, `RadialGradient`, `Path`,
and `Surface` with anti-aliased scanline polygon filling, path stroking
(caps, joins, dashes), clipping, Porter-Duff compositing, and image filters
with optional GPU-accelerated `math` array dispatch.
"""

import math


# Porter-Duff & blend compositing modes
BLEND_SRC_OVER = 0
BLEND_SRC = 1
BLEND_DST_OVER = 2
BLEND_SRC_IN = 3
BLEND_MULTIPLY = 4
BLEND_ADD = 5

# Stroke line caps & joins
CAP_BUTT = 0
CAP_ROUND = 1
CAP_SQUARE = 2

JOIN_MITER = 0
JOIN_ROUND = 1
JOIN_BEVEL = 2


def _clamp_u8(v):
    iv = int(round(v))
    if iv < 0:
        return 0
    if iv > 255:
        return 255
    return iv


class Color:
    """RGBA color with 8-bit integer channels (0..255)."""

    def __init__(self, r, g, b, a=255):
        self.r = _clamp_u8(r)
        self.g = _clamp_u8(g)
        self.b = _clamp_u8(b)
        self.a = _clamp_u8(a)

    @staticmethod
    def from_hex(s):
        h = s.lstrip("#")
        if len(h) == 3:
            h = h[0] * 2 + h[1] * 2 + h[2] * 2
        r = int(h[0:2], 16)
        g = int(h[2:4], 16)
        b = int(h[4:6], 16)
        a = int(h[6:8], 16) if len(h) >= 8 else 255
        return Color(r, g, b, a)

    @staticmethod
    def from_float(r, g, b, a=1.0):
        return Color(r * 255.0, g * 255.0, b * 255.0, a * 255.0)

    def to_tuple(self):
        return (self.r, self.g, self.b, self.a)

    def to_u32(self):
        return (self.a << 24) | (self.b << 16) | (self.g << 8) | self.r

    def lerp(self, other, t):
        u = 0.0 if t < 0.0 else (1.0 if t > 1.0 else float(t))
        return Color(
            self.r + (other.r - self.r) * u,
            self.g + (other.g - self.g) * u,
            self.b + (other.b - self.b) * u,
            self.a + (other.a - self.a) * u,
        )

    def with_alpha(self, a):
        return Color(self.r, self.g, self.b, a)


class Matrix2D:
    """2D affine transform `[a c tx; b d ty; 0 0 1]`."""

    def __init__(self, a=1.0, b=0.0, c=0.0, d=1.0, tx=0.0, ty=0.0):
        self.a = float(a)
        self.b = float(b)
        self.c = float(c)
        self.d = float(d)
        self.tx = float(tx)
        self.ty = float(ty)

    @staticmethod
    def identity():
        return Matrix2D()

    @staticmethod
    def translate(dx, dy):
        return Matrix2D(1.0, 0.0, 0.0, 1.0, dx, dy)

    @staticmethod
    def scale(sx, sy=None):
        sy_v = sx if sy is None else sy
        return Matrix2D(sx, 0.0, 0.0, sy_v, 0.0, 0.0)

    @staticmethod
    def rotate(radians):
        cs = math.cos(radians)
        sn = math.sin(radians)
        return Matrix2D(cs, sn, -sn, cs, 0.0, 0.0)

    def multiply(self, o):
        return Matrix2D(
            self.a * o.a + self.c * o.b,
            self.b * o.a + self.d * o.b,
            self.a * o.c + self.c * o.d,
            self.b * o.c + self.d * o.d,
            self.a * o.tx + self.c * o.ty + self.tx,
            self.b * o.tx + self.d * o.ty + self.ty,
        )

    def transform_point(self, x, y):
        return (self.a * x + self.c * y + self.tx,
                self.b * x + self.d * y + self.ty)

    def invert(self):
        det = self.a * self.d - self.b * self.c
        if abs(det) < 1e-12:
            raise ValueError("singular Matrix2D")
        inv = 1.0 / det
        return Matrix2D(
            self.d * inv,
            -self.b * inv,
            -self.c * inv,
            self.a * inv,
            (self.c * self.ty - self.d * self.tx) * inv,
            (self.b * self.tx - self.a * self.ty) * inv,
        )


def _sample_stops(stops, t):
    if len(stops) == 0:
        return Color(0, 0, 0, 255)
    if t <= stops[0][0]:
        return stops[0][1]
    last = stops[len(stops) - 1]
    if t >= last[0]:
        return last[1]
    for i in range(len(stops) - 1):
        t0, c0 = stops[i]
        t1, c1 = stops[i + 1]
        if t0 <= t <= t1:
            span = t1 - t0
            frac = 0.0 if span <= 1e-12 else (t - t0) / span
            return c0.lerp(c1, frac)
    return last[1]


class LinearGradient:
    """Linear color gradient from `(x0, y0)` to `(x1, y1)`."""

    def __init__(self, x0, y0, x1, y1, stops=None):
        self.x0 = float(x0)
        self.y0 = float(y0)
        self.x1 = float(x1)
        self.y1 = float(y1)
        self.stops = [] if stops is None else list(stops)
        self.stops.sort(key=lambda s: s[0])

    def add_stop(self, offset, color):
        self.stops.append((float(offset), color))
        self.stops.sort(key=lambda s: s[0])

    def sample(self, x, y):
        dx = self.x1 - self.x0
        dy = self.y1 - self.y0
        denom = dx * dx + dy * dy
        if denom < 1e-12:
            t = 0.0
        else:
            t = ((x - self.x0) * dx + (y - self.y0) * dy) / denom
        return _sample_stops(self.stops, t)


class RadialGradient:
    """Radial color gradient centered at `(cx, cy)` with radius `r`."""

    def __init__(self, cx, cy, radius, stops=None):
        self.cx = float(cx)
        self.cy = float(cy)
        self.radius = max(1e-6, float(radius))
        self.stops = [] if stops is None else list(stops)
        self.stops.sort(key=lambda s: s[0])

    def add_stop(self, offset, color):
        self.stops.append((float(offset), color))
        self.stops.sort(key=lambda s: s[0])

    def sample(self, x, y):
        d = math.hypot(x - self.cx, y - self.cy)
        return _sample_stops(self.stops, d / self.radius)


class Path:
    """2D vector path supporting lines, quadratic/cubic Beziers, arcs, and shapes."""

    def __init__(self):
        self.subpaths = []
        self._cur = []
        self._closed = []

    def move_to(self, x, y):
        if len(self._cur) > 0:
            self.subpaths.append(self._cur)
            self._closed.append(False)
        self._cur = [(float(x), float(y))]

    def line_to(self, x, y):
        if len(self._cur) == 0:
            self._cur = [(float(x), float(y))]
        else:
            self._cur.append((float(x), float(y)))

    def quad_to(self, cx, cy, x, y):
        if len(self._cur) == 0:
            self.move_to(cx, cy)
            return
        x0, y0 = self._cur[len(self._cur) - 1]
        dd = abs(x0 - 2.0 * cx + x) + abs(y0 - 2.0 * cy + y)
        steps = max(4, min(32, int(math.ceil(math.sqrt(dd * 2.0)))))
        for i in range(1, steps + 1):
            t = float(i) / float(steps)
            u = 1.0 - t
            px = u * u * x0 + 2.0 * u * t * cx + t * t * x
            py = u * u * y0 + 2.0 * u * t * cy + t * t * y
            self._cur.append((px, py))

    def cubic_to(self, c1x, c1y, c2x, c2y, x, y):
        if len(self._cur) == 0:
            self.move_to(c1x, c1y)
            return
        x0, y0 = self._cur[len(self._cur) - 1]
        dd = abs(x0 - 2.0 * c1x + c2x) + abs(y0 - 2.0 * c1y + c2y) + abs(c1x - 2.0 * c2x + x) + abs(c1y - 2.0 * c2y + y)
        steps = max(6, min(48, int(math.ceil(math.sqrt(dd * 2.5)))))
        for i in range(1, steps + 1):
            t = float(i) / float(steps)
            u = 1.0 - t
            px = (u * u * u * x0 + 3.0 * u * u * t * c1x +
                  3.0 * u * t * t * c2x + t * t * t * x)
            py = (u * u * u * y0 + 3.0 * u * u * t * c1y +
                  3.0 * u * t * t * c2y + t * t * t * y)
            self._cur.append((px, py))

    def arc(self, cx, cy, r, start_rad, end_rad, segments=24):
        n = max(4, int(segments))
        for i in range(n + 1):
            t = start_rad + (end_rad - start_rad) * float(i) / float(n)
            px = cx + r * math.cos(t)
            py = cy + r * math.sin(t)
            if i == 0 and len(self._cur) == 0:
                self.move_to(px, py)
            else:
                self.line_to(px, py)

    def close(self):
        if len(self._cur) > 0:
            self.subpaths.append(self._cur)
            self._closed.append(True)
            self._cur = []

    def rect(self, x, y, w, h):
        self.move_to(x, y)
        self.line_to(x + w, y)
        self.line_to(x + w, y + h)
        self.line_to(x, y + h)
        self.close()

    def rounded_rect(self, x, y, w, h, radius):
        r = min(float(radius), float(w) * 0.5, float(h) * 0.5)
        if r <= 0.0:
            self.rect(x, y, w, h)
            return
        self.move_to(x + r, y)
        self.line_to(x + w - r, y)
        self.arc(x + w - r, y + r, r, -math.pi * 0.5, 0.0, 8)
        self.line_to(x + w, y + h - r)
        self.arc(x + w - r, y + h - r, r, 0.0, math.pi * 0.5, 8)
        self.line_to(x + r, y + h)
        self.arc(x + r, y + h - r, r, math.pi * 0.5, math.pi, 8)
        self.line_to(x, y + r)
        self.arc(x + r, y + r, r, math.pi, math.pi * 1.5, 8)
        self.close()

    def circle(self, cx, cy, r, segments=32):
        n = max(12, int(segments))
        self.move_to(cx + r, cy)
        for i in range(1, n):
            t = 2.0 * math.pi * float(i) / float(n)
            self.line_to(cx + r * math.cos(t), cy + r * math.sin(t))
        self.close()

    def contours(self, matrix=None):
        out = []
        for sp in self.subpaths:
            if matrix is not None:
                out.append([matrix.transform_point(p[0], p[1]) for p in sp])
            else:
                out.append(list(sp))
        if len(self._cur) > 0:
            if matrix is not None:
                out.append([matrix.transform_point(p[0], p[1]) for p in self._cur])
            else:
                out.append(list(self._cur))
        return out


def _blend_pixel(px, idx, sr, sg, sb, sa, mode):
    if mode == BLEND_SRC:
        px[idx] = sr
        px[idx + 1] = sg
        px[idx + 2] = sb
        px[idx + 3] = sa
        return
    if sa == 0:
        return
    dr = px[idx]
    dg = px[idx + 1]
    db = px[idx + 2]
    da = px[idx + 3]
    if mode == BLEND_SRC_OVER:
        if sa == 255:
            px[idx] = sr
            px[idx + 1] = sg
            px[idx + 2] = sb
            px[idx + 3] = 255
            return
        inv = 255 - sa
        oa = sa + (da * inv) // 255
        if oa == 0:
            return
        px[idx] = (sr * sa + dr * da * inv // 255) // oa
        px[idx + 1] = (sg * sa + dg * da * inv // 255) // oa
        px[idx + 2] = (sb * sa + db * da * inv // 255) // oa
        px[idx + 3] = 255 if oa > 255 else oa
    elif mode == BLEND_DST_OVER:
        inv_d = 255 - da
        oa = da + (sa * inv_d) // 255
        if oa == 0:
            return
        px[idx] = (dr * da + sr * sa * inv_d // 255) // oa
        px[idx + 1] = (dg * da + sg * sa * inv_d // 255) // oa
        px[idx + 2] = (db * da + sb * sa * inv_d // 255) // oa
        px[idx + 3] = 255 if oa > 255 else oa
    elif mode == BLEND_SRC_IN:
        oa = (sa * da) // 255
        px[idx] = sr
        px[idx + 1] = sg
        px[idx + 2] = sb
        px[idx + 3] = oa
    elif mode == BLEND_MULTIPLY:
        mr = (sr * dr) // 255
        mg = (sg * dg) // 255
        mb = (sb * db) // 255
        inv = 255 - sa
        px[idx] = (mr * sa + dr * inv) // 255
        px[idx + 1] = (mg * sa + dg * inv) // 255
        px[idx + 2] = (mb * sa + db * inv) // 255
        oa = sa + (da * inv) // 255
        px[idx + 3] = 255 if oa > 255 else oa
    elif mode == BLEND_ADD:
        r = dr + (sr * sa) // 255
        g = dg + (sg * sa) // 255
        b = db + (sb * sa) // 255
        oa = da + sa
        px[idx] = 255 if r > 255 else r
        px[idx + 1] = 255 if g > 255 else g
        px[idx + 2] = 255 if b > 255 else b
        px[idx + 3] = 255 if oa > 255 else oa


class Surface:
    """RGBA8888 2D drawing surface."""

    def __init__(self, width, height, pixels=None):
        self.width = max(1, int(width))
        self.height = max(1, int(height))
        n = self.width * self.height * 4
        if pixels is not None:
            self.pixels = bytearray(pixels[:n])
            if len(self.pixels) < n:
                self.pixels.extend(bytearray(n - len(self.pixels)))
        else:
            self.pixels = bytearray(n)
        self.clip_x0 = 0
        self.clip_y0 = 0
        self.clip_x1 = self.width
        self.clip_y1 = self.height
        self.transform = Matrix2D.identity()

    def set_clip(self, x, y, w, h):
        self.clip_x0 = max(0, min(self.width, int(math.floor(x))))
        self.clip_y0 = max(0, min(self.height, int(math.floor(y))))
        self.clip_x1 = max(self.clip_x0, min(self.width, int(math.ceil(x + w))))
        self.clip_y1 = max(self.clip_y0, min(self.height, int(math.ceil(y + h))))

    def reset_clip(self):
        self.clip_x0 = 0
        self.clip_y0 = 0
        self.clip_x1 = self.width
        self.clip_y1 = self.height

    def clear(self, color):
        r = color.r
        g = color.g
        b = color.b
        a = color.a
        px = self.pixels
        i = 0
        n = len(px)
        while i < n:
            px[i] = r
            px[i + 1] = g
            px[i + 2] = b
            px[i + 3] = a
            i += 4

    def get_pixel(self, x, y):
        if x < 0 or x >= self.width or y < 0 or y >= self.height:
            return Color(0, 0, 0, 0)
        i = (y * self.width + x) * 4
        return Color(self.pixels[i], self.pixels[i + 1], self.pixels[i + 2], self.pixels[i + 3])

    def set_pixel(self, x, y, color, mode=BLEND_SRC_OVER):
        if x < self.clip_x0 or x >= self.clip_x1 or y < self.clip_y0 or y >= self.clip_y1:
            return
        i = (y * self.width + x) * 4
        _blend_pixel(self.pixels, i, color.r, color.g, color.b, color.a, mode)

    def fill_rect(self, x, y, w, h, paint, mode=BLEND_SRC_OVER):
        x0 = max(self.clip_x0, int(math.floor(x)))
        y0 = max(self.clip_y0, int(math.floor(y)))
        x1 = min(self.clip_x1, int(math.ceil(x + w)))
        y1 = min(self.clip_y1, int(math.ceil(y + h)))
        if x1 <= x0 or y1 <= y0:
            return
        is_color = isinstance(paint, Color)
        px = self.pixels
        sw = self.width
        if is_color and mode == BLEND_SRC_OVER and paint.a == 255:
            r, g, b = paint.r, paint.g, paint.b
            for yy in range(y0, y1):
                row = (yy * sw + x0) * 4
                for xx in range(x1 - x0):
                    o = row + xx * 4
                    px[o] = r
                    px[o + 1] = g
                    px[o + 2] = b
                    px[o + 3] = 255
            return
        for yy in range(y0, y1):
            row = yy * sw * 4
            for xx in range(x0, x1):
                c = paint if is_color else paint.sample(float(xx) + 0.5, float(yy) + 0.5)
                _blend_pixel(px, row + xx * 4, c.r, c.g, c.b, c.a, mode)

    def stroke_rect(self, x, y, w, h, color, width=1.0, mode=BLEND_SRC_OVER):
        t = max(1.0, float(width))
        self.fill_rect(x, y, w, t, color, mode)
        self.fill_rect(x, y + h - t, w, t, color, mode)
        self.fill_rect(x, y + t, t, max(0.0, h - 2.0 * t), color, mode)
        self.fill_rect(x + w - t, y + t, t, max(0.0, h - 2.0 * t), color, mode)

    def fill_path(self, path, paint, even_odd=False, mode=BLEND_SRC_OVER, aa_samples=4):
        polys = path.contours(self.transform)
        if len(polys) == 0:
            return
        minx = 1e9
        miny = 1e9
        maxx = -1e9
        maxy = -1e9
        for poly in polys:
            for p in poly:
                if p[0] < minx:
                    minx = p[0]
                if p[1] < miny:
                    miny = p[1]
                if p[0] > maxx:
                    maxx = p[0]
                if p[1] > maxy:
                    maxy = p[1]
        x0 = max(self.clip_x0, int(math.floor(minx)))
        y0 = max(self.clip_y0, int(math.floor(miny)))
        x1 = min(self.clip_x1, int(math.ceil(maxx)))
        y1 = min(self.clip_y1, int(math.ceil(maxy)))
        if x1 <= x0 or y1 <= y0:
            return
        bw = x1 - x0
        sub = max(1, int(aa_samples))
        is_color = isinstance(paint, Color)
        px = self.pixels
        sw = self.width
        for yy in range(y0, y1):
            cov = [0.0] * bw
            for s in range(sub):
                sy = float(yy) + (float(s) + 0.5) / float(sub)
                xs = []
                for poly in polys:
                    pn = len(poly)
                    if pn < 3:
                        continue
                    prev = poly[pn - 1]
                    for cur in poly:
                        ay = prev[1]
                        by = cur[1]
                        if (ay <= sy < by) or (by <= sy < ay):
                            t = (sy - ay) / (by - ay)
                            ix = prev[0] + t * (cur[0] - prev[0]) - float(x0)
                            xs.append((ix, 1 if ay < by else -1))
                        prev = cur
                xs.sort(key=lambda e: e[0])
                wind = 0
                for k in range(len(xs)):
                    wind += xs[k][1]
                    inside = (wind % 2 != 0) if even_odd else (wind != 0)
                    if inside and k + 1 < len(xs):
                        xa = max(0.0, xs[k][0])
                        xb = min(float(bw), xs[k + 1][0])
                        if xb <= xa:
                            continue
                        ix0 = int(math.floor(xa))
                        ix1 = int(math.floor(xb))
                        if ix0 == ix1:
                            if 0 <= ix0 < bw:
                                cov[ix0] += (xb - xa) / float(sub)
                        else:
                            if 0 <= ix0 < bw:
                                cov[ix0] += (float(ix0 + 1) - xa) / float(sub)
                            for xx in range(max(0, ix0 + 1), min(bw, ix1)):
                                cov[xx] += 1.0 / float(sub)
                            if 0 <= ix1 < bw:
                                cov[ix1] += (xb - float(ix1)) / float(sub)
            row = yy * sw * 4
            for xx in range(bw):
                cv = cov[xx]
                if cv <= 0.002:
                    continue
                if cv > 1.0:
                    cv = 1.0
                c = paint if is_color else paint.sample(float(x0 + xx) + 0.5, float(yy) + 0.5)
                sa = int(round(c.a * cv))
                _blend_pixel(px, row + (x0 + xx) * 4, c.r, c.g, c.b, sa, mode)

    def stroke_path(self, path, paint, width=1.0, cap=CAP_BUTT, join=JOIN_MITER,
                    dash=None, mode=BLEND_SRC_OVER):
        hw = max(0.5, float(width) * 0.5)
        polys = path.contours(None)
        stroke = Path()
        for ci in range(len(polys)):
            pts = polys[ci]
            if len(pts) < 2:
                continue
            closed = ci < len(path._closed) and path._closed[ci]
            segs = []
            for i in range(len(pts) - 1):
                segs.append((pts[i], pts[i + 1]))
            if closed and len(pts) >= 3:
                segs.append((pts[len(pts) - 1], pts[0]))
            if dash is not None and len(dash) >= 2 and dash[0] > 0.0 and dash[1] > 0.0:
                segs = _apply_dash(segs, float(dash[0]), float(dash[1]))
            for p0, p1 in segs:
                dx = p1[0] - p0[0]
                dy = p1[1] - p0[1]
                ln = math.hypot(dx, dy)
                if ln < 1e-6:
                    continue
                ux = dx / ln
                uy = dy / ln
                nx = -uy * hw
                ny = ux * hw
                ax, ay = p0[0], p0[1]
                bx, by = p1[0], p1[1]
                if cap == CAP_SQUARE:
                    ax -= ux * hw
                    ay -= uy * hw
                    bx += ux * hw
                    by += uy * hw
                stroke.move_to(ax + nx, ay + ny)
                stroke.line_to(bx + nx, by + ny)
                stroke.line_to(bx - nx, by - ny)
                stroke.line_to(ax - nx, ay - ny)
                stroke.close()
                if cap == CAP_ROUND or join == JOIN_ROUND:
                    stroke.circle(p0[0], p0[1], hw, 12)
                    stroke.circle(p1[0], p1[1], hw, 12)
        self.fill_path(stroke, paint, even_odd=False, mode=mode)

    def draw_line(self, x0, y0, x1, y1, color, width=1.0, mode=BLEND_SRC_OVER):
        p = Path()
        p.move_to(x0, y0)
        p.line_to(x1, y1)
        self.stroke_path(p, color, width=width, cap=CAP_ROUND, mode=mode)

    def draw_circle(self, cx, cy, r, paint, fill=True, width=1.0, mode=BLEND_SRC_OVER):
        p = Path()
        p.circle(cx, cy, r)
        if fill:
            self.fill_path(p, paint, mode=mode)
        else:
            self.stroke_path(p, paint, width=width, mode=mode)

    def blit(self, src, dx, dy, mode=BLEND_SRC_OVER, alpha=255):
        ix = int(dx)
        iy = int(dy)
        x0 = max(self.clip_x0, ix)
        y0 = max(self.clip_y0, iy)
        x1 = min(self.clip_x1, ix + src.width)
        y1 = min(self.clip_y1, iy + src.height)
        if x1 <= x0 or y1 <= y0:
            return
        dpx = self.pixels
        spx = src.pixels
        dw = self.width
        sw = src.width
        for yy in range(y0, y1):
            sy = yy - iy
            srow = sy * sw * 4
            drow = yy * dw * 4
            for xx in range(x0, x1):
                sx = xx - ix
                si = srow + sx * 4
                sa = (spx[si + 3] * alpha) // 255
                _blend_pixel(dpx, drow + xx * 4, spx[si], spx[si + 1], spx[si + 2], sa, mode)

    def grayscale(self):
        px = self.pixels
        i = 0
        n = len(px)
        while i < n:
            lum = (77 * px[i] + 150 * px[i + 1] + 29 * px[i + 2]) >> 8
            px[i] = lum
            px[i + 1] = lum
            px[i + 2] = lum
            i += 4

    def invert(self):
        px = self.pixels
        i = 0
        n = len(px)
        while i < n:
            px[i] = 255 - px[i]
            px[i + 1] = 255 - px[i + 1]
            px[i + 2] = 255 - px[i + 2]
            i += 4

    def brightness_contrast(self, brightness=0.0, contrast=1.0, gpu=False):
        if gpu:
            # Vectorized / GPU-dispatchable math array path
            n_px = self.width * self.height
            arr = math.zeros((n_px, 3), dtype="float32")
            px = self.pixels
            for k in range(n_px):
                o = k * 4
                arr[k, 0] = px[o] / 255.0
                arr[k, 1] = px[o + 1] / 255.0
                arr[k, 2] = px[o + 2] / 255.0
            out = (arr - 0.5) * float(contrast) + 0.5 + float(brightness)
            for k in range(n_px):
                o = k * 4
                px[o] = _clamp_u8(out[k, 0] * 255.0)
                px[o + 1] = _clamp_u8(out[k, 1] * 255.0)
                px[o + 2] = _clamp_u8(out[k, 2] * 255.0)
            return
        px = self.pixels
        b_off = brightness * 255.0
        i = 0
        n = len(px)
        while i < n:
            px[i] = _clamp_u8((px[i] - 127.5) * contrast + 127.5 + b_off)
            px[i + 1] = _clamp_u8((px[i + 1] - 127.5) * contrast + 127.5 + b_off)
            px[i + 2] = _clamp_u8((px[i + 2] - 127.5) * contrast + 127.5 + b_off)
            i += 4

    def box_blur(self, radius=1):
        r = max(1, int(radius))
        w = self.width
        h = self.height
        src = bytearray(self.pixels)
        tmp = bytearray(len(src))
        # Horizontal pass
        for y in range(h):
            row = y * w * 4
            for x in range(w):
                lo = max(0, x - r)
                hi = min(w - 1, x + r)
                cnt = hi - lo + 1
                sr = sg = sb = sa = 0
                for k in range(lo, hi + 1):
                    o = row + k * 4
                    sr += src[o]
                    sg += src[o + 1]
                    sb += src[o + 2]
                    sa += src[o + 3]
                d = row + x * 4
                tmp[d] = sr // cnt
                tmp[d + 1] = sg // cnt
                tmp[d + 2] = sb // cnt
                tmp[d + 3] = sa // cnt
        # Vertical pass
        dst = self.pixels
        for x in range(w):
            for y in range(h):
                lo = max(0, y - r)
                hi = min(h - 1, y + r)
                cnt = hi - lo + 1
                sr = sg = sb = sa = 0
                for k in range(lo, hi + 1):
                    o = (k * w + x) * 4
                    sr += tmp[o]
                    sg += tmp[o + 1]
                    sb += tmp[o + 2]
                    sa += tmp[o + 3]
                d = (y * w + x) * 4
                dst[d] = sr // cnt
                dst[d + 1] = sg // cnt
                dst[d + 2] = sb // cnt
                dst[d + 3] = sa // cnt

    def resize_bilinear(self, new_w, new_h):
        nw = max(1, int(new_w))
        nh = max(1, int(new_h))
        out = Surface(nw, nh)
        sw = self.width
        sh = self.height
        spx = self.pixels
        dpx = out.pixels
        for y in range(nh):
            fy = (float(y) + 0.5) * float(sh) / float(nh) - 0.5
            y0 = max(0, min(sh - 1, int(math.floor(fy))))
            y1 = min(sh - 1, y0 + 1)
            wy = max(0.0, min(1.0, fy - float(y0)))
            for x in range(nw):
                fx = (float(x) + 0.5) * float(sw) / float(nw) - 0.5
                x0 = max(0, min(sw - 1, int(math.floor(fx))))
                x1 = min(sw - 1, x0 + 1)
                wx = max(0.0, min(1.0, fx - float(x0)))
                i00 = (y0 * sw + x0) * 4
                i10 = (y0 * sw + x1) * 4
                i01 = (y1 * sw + x0) * 4
                i11 = (y1 * sw + x1) * 4
                di = (y * nw + x) * 4
                for ch in range(4):
                    top = spx[i00 + ch] * (1.0 - wx) + spx[i10 + ch] * wx
                    bot = spx[i01 + ch] * (1.0 - wx) + spx[i11 + ch] * wx
                    dpx[di + ch] = _clamp_u8(top * (1.0 - wy) + bot * wy)
        return out

    def to_bytes(self):
        return bytes(self.pixels)


def _apply_dash(segs, on_len, off_len):
    out = []
    draw = True
    rem = on_len
    for p0, p1 in segs:
        dx = p1[0] - p0[0]
        dy = p1[1] - p0[1]
        total = math.hypot(dx, dy)
        if total < 1e-6:
            continue
        pos = 0.0
        while pos < total:
            step = min(rem, total - pos)
            t0 = pos / total
            t1 = (pos + step) / total
            if draw:
                out.append(((p0[0] + dx * t0, p0[1] + dy * t0),
                            (p0[0] + dx * t1, p0[1] + dy * t1)))
            pos += step
            rem -= step
            if rem <= 1e-6:
                draw = not draw
                rem = on_len if draw else off_len
    return out
