"""zython.font — pure-Zython TrueType/OpenType (TTF/OTF) parser, analytic
scanline glyph rasterizer, text shaping (basic ligatures & BiDi), and layout.

Zero external dependencies (no FreeType, no HarfBuzz).
"""

import math


def _u16(d, o):
    return (d[o] << 8) | d[o + 1]


def _i16(d, o):
    v = (d[o] << 8) | d[o + 1]
    return v - 65536 if v >= 32768 else v


def _u32(d, o):
    return (d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3]


def _is_rtl_char(cp):
    # Hebrew (0x0590-0x05FF), Arabic (0x0600-0x06FF), Syriac/Thaana/Arabic Ext
    if 0x0590 <= cp <= 0x08FF:
        return True
    if 0xFB1D <= cp <= 0xFDFF:
        return True
    if 0xFE70 <= cp <= 0xFEFF:
        return True
    return False


def _apply_basic_ligatures(text, font):
    """Replace standard Latin ligature sequences when the font provides the glyph."""
    pairs = [
        ("ffi", "\ufb03"),
        ("ffl", "\ufb04"),
        ("fi", "\ufb01"),
        ("fl", "\ufb02"),
        ("ff", "\ufb00"),
    ]
    out = []
    i = 0
    n = len(text)
    while i < n:
        matched = False
        for seq, lig in pairs:
            sl = len(seq)
            if i + sl <= n and text[i:i + sl] == seq:
                if font.glyph_index(ord(lig)) != 0:
                    out.append(lig)
                    i += sl
                    matched = True
                    break
        if not matched:
            out.append(text[i])
            i += 1
    return "".join(out)


def reorder_bidi(text):
    """Split text into LTR and RTL runs and return visually ordered string.

    Uses a lightweight run-based BiDi reordering: contiguous RTL runs (Hebrew,
    Arabic) are reversed visually while embedded LTR runs keep logical order.
    """
    if len(text) <= 1:
        return text
    has_rtl = False
    for ch in text:
        if _is_rtl_char(ord(ch)):
            has_rtl = True
            break
    if not has_rtl:
        return text
    runs = []
    cur_rtl = _is_rtl_char(ord(text[0]))
    cur = []
    for ch in text:
        cp = ord(ch)
        if ch == " " or ch == "\t":
            cur.append(ch)
            continue
        r = _is_rtl_char(cp)
        if r != cur_rtl and len(cur) > 0:
            runs.append((cur_rtl, "".join(cur)))
            cur = [ch]
            cur_rtl = r
        else:
            cur.append(ch)
    if len(cur) > 0:
        runs.append((cur_rtl, "".join(cur)))
    # Base direction from first strong character
    base_rtl = runs[0][0]
    if base_rtl:
        runs.reverse()
    out = []
    for is_rtl, seg in runs:
        if is_rtl:
            out.append(seg[::-1])
        else:
            out.append(seg)
    return "".join(out)


class GlyphBitmap:
    """Rasterized alpha coverage bitmap for one glyph."""

    def __init__(self, width, height, bearing_x, bearing_y, advance, alpha):
        self.width = width
        self.height = height
        self.bearing_x = bearing_x
        self.bearing_y = bearing_y
        self.advance = advance
        self.alpha = alpha


class Font:
    """TrueType / OpenType (SFNT) font loaded from raw bytes or file."""

    def __init__(self, data):
        if isinstance(data, bytearray):
            self.data = bytes(data)
        else:
            self.data = data
        if len(self.data) < 12:
            raise ValueError("font data too short")
        self.tables = {}
        num_tables = _u16(self.data, 4)
        for i in range(num_tables):
            rec = 12 + i * 16
            if rec + 16 > len(self.data):
                break
            tag = self.data[rec:rec + 4].decode("latin1")
            off = _u32(self.data, rec + 8)
            ln = _u32(self.data, rec + 12)
            self.tables[tag] = (off, ln)
        if "head" not in self.tables or "hhea" not in self.tables or "maxp" not in self.tables:
            raise ValueError("missing required TrueType tables")
        head_off = self.tables["head"][0]
        hhea_off = self.tables["hhea"][0]
        maxp_off = self.tables["maxp"][0]
        self.units_per_em = float(_u16(self.data, head_off + 18))
        self.loca_long = _i16(self.data, head_off + 50) != 0
        self.ascent = float(_i16(self.data, hhea_off + 4))
        self.descent = float(_i16(self.data, hhea_off + 6))
        self.line_gap = float(_i16(self.data, hhea_off + 8))
        self.num_hmetrics = _u16(self.data, hhea_off + 34)
        self.num_glyphs = _u16(self.data, maxp_off + 4)
        self.glyf_off = self.tables["glyf"][0] if "glyf" in self.tables else 0
        self.loca_off = self.tables["loca"][0] if "loca" in self.tables else 0
        self.hmtx_off = self.tables["hmtx"][0] if "hmtx" in self.tables else 0
        self.cmap_off = 0
        self.cmap_fmt = 0
        if "cmap" in self.tables:
            cm = self.tables["cmap"][0]
            nsub = _u16(self.data, cm + 2)
            for i in range(nsub):
                r = cm + 4 + i * 8
                pid = _u16(self.data, r)
                eid = _u16(self.data, r + 2)
                sub = cm + _u32(self.data, r + 4)
                fmt = _u16(self.data, sub)
                if fmt == 12 and ((pid == 3 and eid == 10) or pid == 0):
                    self.cmap_off = sub
                    self.cmap_fmt = 12
                elif fmt == 4 and self.cmap_fmt != 12 and ((pid == 3 and eid == 1) or pid == 0):
                    self.cmap_off = sub
                    self.cmap_fmt = 4
        self.kern_off = 0
        self.kern_n = 0
        if "kern" in self.tables:
            k = self.tables["kern"][0]
            if _u16(self.data, k) == 0 and _u16(self.data, k + 2) > 0:
                sub = k + 4
                cov = _u16(self.data, sub + 4)
                if (cov >> 8) == 0 and (cov & 1) == 1:
                    self.kern_off = sub + 14
                    self.kern_n = _u16(self.data, sub + 6)
        self._glyph_cache = {}

    @staticmethod
    def from_bytes(data):
        return Font(data)

    @staticmethod
    def load(path):
        f = open(path, "rb")
        data = f.read()
        f.close()
        return Font(data)

    @staticmethod
    def default():
        """Load Zython's built-in DejaVu Sans TrueType font."""
        import _zyimage
        return Font(_zyimage.default_font_bytes())

    def glyph_index(self, codepoint):
        d = self.data
        cp = int(codepoint)
        if self.cmap_fmt == 12:
            n = _u32(d, self.cmap_off + 12)
            lo = 0
            hi = n
            while lo < hi:
                mid = (lo + hi) // 2
                g = self.cmap_off + 16 + mid * 12
                s = _u32(d, g)
                e = _u32(d, g + 4)
                if cp < s:
                    hi = mid
                elif cp > e:
                    lo = mid + 1
                else:
                    return _u32(d, g + 8) + (cp - s)
            return 0
        if self.cmap_fmt == 4:
            if cp > 0xFFFF:
                return 0
            segx2 = _u16(d, self.cmap_off + 6)
            ends = self.cmap_off + 14
            starts = ends + segx2 + 2
            deltas = starts + segx2
            ranges = deltas + segx2
            i = 0
            while i < segx2:
                e = _u16(d, ends + i)
                if cp > e:
                    i += 2
                    continue
                s = _u16(d, starts + i)
                if cp < s:
                    return 0
                delta = _u16(d, deltas + i)
                ro = _u16(d, ranges + i)
                if ro == 0:
                    return (cp + delta) & 0xFFFF
                gi = _u16(d, ranges + i + ro + (cp - s) * 2)
                if gi == 0:
                    return 0
                return (gi + delta) & 0xFFFF
        return 0

    def advance_units(self, glyph_id):
        if self.hmtx_off == 0 or self.num_hmetrics == 0:
            return self.units_per_em * 0.5
        i = glyph_id if glyph_id < self.num_hmetrics else (self.num_hmetrics - 1)
        return float(_u16(self.data, self.hmtx_off + i * 4))

    def kern_units(self, g_left, g_right):
        if self.kern_off == 0 or self.kern_n == 0:
            return 0.0
        key = (g_left << 16) | g_right
        d = self.data
        lo = 0
        hi = self.kern_n
        while lo < hi:
            mid = (lo + hi) // 2
            r = self.kern_off + mid * 6
            k = _u32(d, r)
            if key < k:
                hi = mid
            elif key > k:
                lo = mid + 1
            else:
                return float(_i16(d, r + 4))
        return 0.0

    def _glyf_range(self, g):
        if self.glyf_off == 0 or self.loca_off == 0 or g >= self.num_glyphs:
            return (0, 0)
        d = self.data
        if self.loca_long:
            return (_u32(d, self.loca_off + g * 4), _u32(d, self.loca_off + (g + 1) * 4))
        return (_u16(d, self.loca_off + g * 2) * 2, _u16(d, self.loca_off + (g + 1) * 2) * 2)

    def _collect_contours(self, g, a, b, c, dd, tx, ty, out, depth=0):
        if depth > 8:
            return
        r0, r1 = self._glyf_range(g)
        if r1 <= r0:
            return
        d = self.data
        base = self.glyf_off + r0
        ncont = _i16(d, base)
        if ncont < 0:
            # Compound glyph
            p = base + 10
            while True:
                flags = _u16(d, p)
                gi = _u16(d, p + 2)
                p += 4
                if flags & 1:
                    dx = float(_i16(d, p))
                    dy = float(_i16(d, p + 2))
                    p += 4
                else:
                    bx = d[p]
                    by = d[p + 1]
                    dx = float(bx - 256 if bx >= 128 else bx)
                    dy = float(by - 256 if by >= 128 else by)
                    p += 2
                ma = 1.0
                mb = 0.0
                mc = 0.0
                md = 1.0
                if flags & 8:
                    ma = float(_i16(d, p)) / 16384.0
                    md = ma
                    p += 2
                elif flags & 0x40:
                    ma = float(_i16(d, p)) / 16384.0
                    md = float(_i16(d, p + 2)) / 16384.0
                    p += 4
                elif flags & 0x80:
                    ma = float(_i16(d, p)) / 16384.0
                    mb = float(_i16(d, p + 2)) / 16384.0
                    mc = float(_i16(d, p + 4)) / 16384.0
                    md = float(_i16(d, p + 6)) / 16384.0
                    p += 8
                na = a * ma + c * mb
                nb = b * ma + dd * mb
                nc = a * mc + c * md
                nd = b * mc + dd * md
                ntx = a * dx + c * dy + tx
                nty = b * dx + dd * dy + ty
                self._collect_contours(gi, na, nb, nc, nd, ntx, nty, out, depth + 1)
                if (flags & 0x20) == 0:
                    break
            return
        if ncont == 0:
            return
        ends = []
        for k in range(ncont):
            ends.append(_u16(d, base + 10 + k * 2))
        npts = ends[ncont - 1] + 1
        ins_len = _u16(d, base + 10 + ncont * 2)
        p = base + 12 + ncont * 2 + ins_len
        flags = []
        while len(flags) < npts:
            f = d[p]
            p += 1
            flags.append(f)
            if f & 8:
                rep = d[p]
                p += 1
                for _ in range(rep):
                    flags.append(f)
        xs = [0.0] * npts
        cur_x = 0
        for i in range(npts):
            f = flags[i]
            if f & 2:
                v = d[p]
                p += 1
                cur_x += v if (f & 16) else -v
            elif (f & 16) == 0:
                cur_x += _i16(d, p)
                p += 2
            xs[i] = float(cur_x)
        ys = [0.0] * npts
        cur_y = 0
        for i in range(npts):
            f = flags[i]
            if f & 4:
                v = d[p]
                p += 1
                cur_y += v if (f & 32) else -v
            elif (f & 32) == 0:
                cur_y += _i16(d, p)
                p += 2
            ys[i] = float(cur_y)
        start = 0
        for end in ends:
            contour = []
            for i in range(start, end + 1):
                px = a * xs[i] + c * ys[i] + tx
                py = b * xs[i] + dd * ys[i] + ty
                contour.append((px, py, (flags[i] & 1) != 0))
            out.append(contour)
            start = end + 1

    def glyph_contours(self, codepoint, size_px):
        """Return flattened polyline contours for `codepoint` at `size_px` (y down)."""
        g = self.glyph_index(codepoint)
        scale = size_px / self.units_per_em
        raw = []
        self._collect_contours(g, scale, 0.0, 0.0, -scale, 0.0, 0.0, raw)
        polys = []
        for c in raw:
            if len(c) < 2:
                continue
            pts = []
            # Find first on-curve point or synthesize midpoint
            first_on = -1
            for i in range(len(c)):
                if c[i][2]:
                    first_on = i
                    break
            ordered = []
            if first_on >= 0:
                for k in range(len(c)):
                    ordered.append(c[(first_on + k) % len(c)])
            else:
                p0 = c[0]
                p_last = c[len(c) - 1]
                ordered.append(((p0[0] + p_last[0]) * 0.5, (p0[1] + p_last[1]) * 0.5, True))
                for pt in c:
                    ordered.append(pt)
            sx = ordered[0][0]
            sy = ordered[0][1]
            cx = sx
            cy = sy
            pts.append((sx, sy))
            has_ctrl = False
            qx = 0.0
            qy = 0.0
            for k in range(1, len(ordered)):
                px, py, on = ordered[k]
                if on:
                    if has_ctrl:
                        _flatten_quad(pts, cx, cy, qx, qy, px, py)
                        has_ctrl = False
                    else:
                        pts.append((px, py))
                    cx = px
                    cy = py
                else:
                    if has_ctrl:
                        mx = (qx + px) * 0.5
                        my = (qy + py) * 0.5
                        _flatten_quad(pts, cx, cy, qx, qy, mx, my)
                        cx = mx
                        cy = my
                    qx = px
                    qy = py
                    has_ctrl = True
            if has_ctrl:
                _flatten_quad(pts, cx, cy, qx, qy, sx, sy)
            if len(pts) >= 3:
                polys.append(pts)
        return polys

    def rasterize_glyph(self, codepoint, size_px):
        """Rasterize a single Unicode codepoint into a `GlyphBitmap`."""
        key = (int(codepoint), int(round(size_px * 4.0)))
        if key in self._glyph_cache:
            return self._glyph_cache[key]
        g = self.glyph_index(codepoint)
        scale = size_px / self.units_per_em
        adv = self.advance_units(g) * scale
        polys = self.glyph_contours(codepoint, size_px)
        if len(polys) == 0:
            bm = GlyphBitmap(0, 0, 0, 0, adv, bytearray(0))
            self._glyph_cache[key] = bm
            return bm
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
        x0 = int(math.floor(minx))
        y0 = int(math.floor(miny))
        x1 = int(math.ceil(maxx))
        y1 = int(math.ceil(maxy))
        w = max(1, x1 - x0)
        h = max(1, y1 - y0)
        alpha = bytearray(w * h)
        # 4x vertical supersampled scanline non-zero winding rasterizer
        sub = 4
        for row in range(h):
            cov = [0.0] * w
            for s in range(sub):
                sy = float(y0 + row) + (float(s) + 0.5) / float(sub)
                xs = []
                for poly in polys:
                    pn = len(poly)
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
                    if wind != 0 and k + 1 < len(xs):
                        xa = xs[k][0]
                        xb = xs[k + 1][0]
                        if xb <= 0.0 or xa >= float(w):
                            continue
                        xa = max(0.0, xa)
                        xb = min(float(w), xb)
                        ix0 = int(math.floor(xa))
                        ix1 = int(math.floor(xb))
                        if ix0 == ix1:
                            if 0 <= ix0 < w:
                                cov[ix0] += (xb - xa) / float(sub)
                        else:
                            if 0 <= ix0 < w:
                                cov[ix0] += (float(ix0 + 1) - xa) / float(sub)
                            for xx in range(max(0, ix0 + 1), min(w, ix1)):
                                cov[xx] += 1.0 / float(sub)
                            if 0 <= ix1 < w:
                                cov[ix1] += (xb - float(ix1)) / float(sub)
            off = row * w
            for xx in range(w):
                v = int(round(min(1.0, max(0.0, cov[xx])) * 255.0))
                alpha[off + xx] = v
        bm = GlyphBitmap(w, h, x0, y0, adv, alpha)
        self._glyph_cache[key] = bm
        return bm

    def line_height(self, size_px):
        return (self.ascent - self.descent + self.line_gap) * (size_px / self.units_per_em)

    def shape(self, text, size_px, ligatures=True, bidi=True):
        """Shape `text` into a list of `(codepoint, x_offset, advance)` tuples."""
        s = reorder_bidi(text) if bidi else text
        if ligatures:
            s = _apply_basic_ligatures(s, self)
        scale = size_px / self.units_per_em
        pen = 0.0
        prev_g = 0
        out = []
        for ch in s:
            cp = ord(ch)
            g = self.glyph_index(cp)
            if prev_g != 0:
                pen += self.kern_units(prev_g, g) * scale
            adv = self.advance_units(g) * scale
            out.append((cp, pen, adv))
            pen += adv
            prev_g = g
        return out

    def measure(self, text, size_px, ligatures=True, bidi=True):
        """Return `(width, height)` in pixels of `text` at `size_px`."""
        shaped = self.shape(text, size_px, ligatures=ligatures, bidi=bidi)
        w = 0.0
        if len(shaped) > 0:
            last = shaped[len(shaped) - 1]
            w = last[1] + last[2]
        return (w, self.line_height(size_px))

    def wrap_text(self, text, size_px, max_width):
        """Wrap `text` into lines that fit within `max_width` pixels."""
        lines = []
        for para in text.split("\n"):
            words = para.split(" ")
            cur = ""
            for w in words:
                cand = w if cur == "" else (cur + " " + w)
                cw, _ = self.measure(cand, size_px)
                if cur != "" and cw > max_width:
                    lines.append(cur)
                    cur = w
                else:
                    cur = cand
            lines.append(cur)
        return lines

    def draw_text(self, surface, text, x, y, size_px, color, ligatures=True, bidi=True):
        """Rasterize and alpha-blend `text` onto a `zython.gfx2d.Surface` at baseline `(x, y)`."""
        shaped = self.shape(text, size_px, ligatures=ligatures, bidi=bidi)
        r = color.r
        g = color.g
        b = color.b
        ca = color.a
        sw = surface.width
        sh = surface.height
        px = surface.pixels
        for cp, pen_x, _ in shaped:
            bm = self.rasterize_glyph(cp, size_px)
            if bm.width == 0 or bm.height == 0:
                continue
            gx = int(round(x + pen_x)) + bm.bearing_x
            gy = int(round(y)) + bm.bearing_y
            for row in range(bm.height):
                dy = gy + row
                if dy < 0 or dy >= sh:
                    continue
                srow = row * bm.width
                drow = dy * sw * 4
                for col in range(bm.width):
                    dx = gx + col
                    if dx < 0 or dx >= sw:
                        continue
                    cov = bm.alpha[srow + col]
                    if cov == 0:
                        continue
                    sa = (cov * ca) // 255
                    if sa == 0:
                        continue
                    di = drow + dx * 4
                    inv = 255 - sa
                    px[di] = (r * sa + px[di] * inv) // 255
                    px[di + 1] = (g * sa + px[di + 1] * inv) // 255
                    px[di + 2] = (b * sa + px[di + 2] * inv) // 255
                    oa = sa + (px[di + 3] * inv) // 255
                    px[di + 3] = 255 if oa > 255 else oa


def _flatten_quad(pts, x0, y0, qx, qy, x1, y1):
    dd = abs(x0 - 2.0 * qx + x1) + abs(y0 - 2.0 * qy + y1)
    n = int(math.ceil(math.sqrt(dd * 2.5)))
    if n < 2:
        n = 2
    if n > 20:
        n = 20
    for i in range(1, n + 1):
        s = float(i) / float(n)
        u = 1.0 - s
        pts.append((u * u * x0 + 2.0 * u * s * qx + s * s * x1,
                    u * u * y0 + 2.0 * u * s * qy + s * s * y1))
