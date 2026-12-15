"""
Candlestick chart: 50,000 bars, zoom, pan, footprint and volume profile.

This is the hard case for an interface library: a huge amount of data, all of
it redrawn every frame, and none of it able to go through layout. lumo splits
the work the way the web does: **the frame is HTML and CSS** (the top bar, the
legend, the footer) and **the application paints the canvas**, like a
`<canvas>`. The chart area is an empty `<div>` whose box is read with
`element_rect()`, so the chart repositions itself whenever the window changes
or the CSS changes the layout.

What is drawn depends on the zoom level, as on a real trading platform:

  · far away       thin candles, no separate wick
  · normal         body and wick
  · very close     footprint: inside each candle, the price ladder with the
                   volume traded at bid and at ask

And always, against the right edge, the volume profile of what is on screen.
"""

from lumo.app import View, Config, Fonts_, envvar, run
from lumo.paint import Painter
from lumo.style import Color
from lumo.text import Fonts, system_font


N = 50000             # candles
EMA_N = 200
PROFILE_W = 118.0     # width of the volume profile, in px
AXIS_W = 68.0         # width of the price axis

GREEN = Color(38, 200, 130, 255)
RED = Color(240, 78, 92, 255)
GREEN_T = Color(38, 200, 130, 90)
RED_T = Color(240, 78, 92, 90)
GRID = Color(255, 255, 255, 16)
LABEL = Color(150, 152, 162, 255)
EMA_COL = Color(255, 176, 46, 255)


def atof(s):
    """The digits of a string, as a number."""
    v = 0.0
    for ch in s:
        if ch >= "0" and ch <= "9":
            v = v * 10.0 + float(ord(ch) - 48)
    return v


def fmt2(v):
    """Two decimals, without relying on float formatting."""
    neg = v < 0
    x = -v if neg else v
    ip = int(x)
    dec = int((x - float(ip)) * 100.0 + 0.5)
    if dec >= 100:
        ip = ip + 1
        dec = dec - 100
    s = str(ip) + "." + ("0" if dec < 10 else "") + str(dec)
    return "-" + s if neg else s


def fmt0(v):
    n = int(v + 0.5)
    if n >= 1000:
        m = n // 1000
        r = (n % 1000) // 100
        return str(m) + "." + str(r) + "k"
    return str(n)


class Candles(View):
    def __init__(self):
        self.f_mono = system_font(False, True)
        self.f_sans = system_font()
        # ── data (structure of arrays: traversed by column) ──
        self.o: list[float] = []
        self.h: list[float] = []
        self.l: list[float] = []
        self.c: list[float] = []
        self.vol: list[float] = []
        self.ema: list[float] = []

        # ── vista ────────────────────────────────────────
        self.from_i = float(N - 260)   # primera vela visible (fraccionaria)
        self.width_ = 260.0            # how many candles fit on screen
        self.dragging = False
        self.ax = 0.0
        self.drag_from = 0.0
        self.was_pressed = False

        # ── the chart box, as the layout gives it ──
        self.gx = 0.0
        self.gy = 0.0
        self.gw = 0.0
        self.gh = 0.0

        # ── reading under the pointer, for the legend ─
        self.cursor_i = -1
        self.mx = -1.0
        self.my = -1.0
        self.fonts = Fonts(0)
        self.fuentes_ok = False
        self.generate()

    # ═════════════════════════════════════════════════════
    #  Datos
    # ═════════════════════════════════════════════════════
    def generate(self):
        """A random walk with varying volatility, generated once.

        The generator is a linear congruential one with a fixed seed: the same
        series on every run, which makes screenshots comparable.
        """
        seed = 987654321
        price = 100.0
        base_vol = 0.9

        for i in range(N):
            # two numbers per candle: direction and size
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            r1 = float(seed % 100000) / 100000.0
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            r2 = float(seed % 100000) / 100000.0
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            r3 = float(seed % 100000) / 100000.0

            # volatility drifts slowly: there are calm stretches and wild ones
            base_vol = base_vol + (r3 - 0.5) * 0.03
            if base_vol < 0.35:
                base_vol = 0.35
            if base_vol > 2.2:
                base_vol = 2.2

            step_ = (r1 - 0.5) * base_vol * price * 0.012
            op = price
            cl = price + step_
            range_ = abs(step_) + r2 * base_vol * price * 0.006 + 0.01
            height_ = (op if op > cl else cl) + range_ * r2
            bajo = (op if op < cl else cl) - range_ * (1.0 - r2)
            if cl < 1:
                cl = 1.0
                bajo = 0.9

            self.o.append(op)
            self.h.append(height_)
            self.l.append(bajo)
            self.c.append(cl)
            # volume follows the range: big candles trade more
            self.vol.append(400.0 + range_ / price * 90000.0 * (0.4 + r2))
            price = cl

        # a 200-period EMA, in a single pass
        k = 2.0 / float(EMA_N + 1)
        e = self.c[0]
        for i in range(N):
            e = self.c[i] * k + e * (1.0 - k)
            self.ema.append(e)

    # ═════════════════════════════════════════════════════
    #  Interaccion
    # ═════════════════════════════════════════════════════
    def on_frame(self, ctx, doc):
        ctx.capture_wheel = True   # the wheel zooms instead of scrolling
        self.mx = ctx.mouse_x
        self.my = ctx.mouse_y

        ok, rx, ry, rw, rh = doc.element_rect("#chart")
        if ok:
            self.gx = rx
            self.gy = ry
            self.gw = rw
            self.gh = rh

        usable = self.gw - AXIS_W
        if usable < 10:
            usable = 10.0

        # ── wheel zoom, anchored at the pointer ──
        if ctx.wheel_dy != 0 and self.inside():
            frac = (self.mx - self.gx) / usable
            if frac < 0:
                frac = 0.0
            if frac > 1:
                frac = 1.0
            under_cursor = self.from_i + frac * self.width_
            f = 0.86 if ctx.wheel_dy > 0 else 1.0 / 0.86
            self.width_ = self.width_ * f
            if self.width_ < 6:
                self.width_ = 6.0
            if self.width_ > float(N):
                self.width_ = float(N)
            self.from_i = under_cursor - frac * self.width_
            self.limitar()
            ctx.rebuild = True

        # ── paneo arrastrando ────────────────────────────
        if ctx.pressed and not self.was_pressed and self.inside():
            self.dragging = True
            self.ax = self.mx
            self.drag_from = self.from_i
        if not ctx.pressed:
            self.dragging = False
        if self.dragging:
            dpx = self.mx - self.ax
            self.from_i = self.drag_from - dpx / usable * self.width_
            self.limitar()
            ctx.rebuild = True
        self.was_pressed = ctx.pressed

        # ── candle under the pointer, for the legend ──
        new_ = -1
        if self.inside():
            new_ = int(self.from_i + (self.mx - self.gx) / usable * self.width_)
            if new_ < 0 or new_ >= N:
                new_ = -1
        if new_ != self.cursor_i:
            self.cursor_i = new_
            ctx.rebuild = True

    def inside(self):
        return (self.mx >= self.gx and self.mx < self.gx + self.gw
                and self.my >= self.gy and self.my < self.gy + self.gh)

    def limitar(self):
        if self.from_i < 0:
            self.from_i = 0.0
        limit = float(N) - self.width_
        if self.from_i > limit:
            self.from_i = limit

    def on_click(self, id):
        if id == "all":
            self.width_ = float(N)
            self.from_i = 0.0
        elif id == "recent":
            self.width_ = 260.0
            self.from_i = float(N) - self.width_
        elif id == "zoom-in":
            self.width_ = self.width_ * 0.6
            if self.width_ < 6:
                self.width_ = 6.0
        elif id == "zoom-out":
            self.width_ = self.width_ / 0.6
            if self.width_ > float(N):
                self.width_ = float(N)
        self.limitar()

    # ═════════════════════════════════════════════════════
    #  Pintura
    # ═════════════════════════════════════════════════════
    def on_paint_bg(self, p, doc, w, h):
        """The canvas goes **under** the document.

        The same as a `<canvas>` with a negative `z-index` on the web: the top
        bar, the buttons and the labels stay on top because they are HTML with
        their own background, and the chart's slot shows the canvas because it
        is transparent. Painting on top would hide the controls.
        """
        self.paint(p, doc)

    def paint(self, p, doc):
        if self.gw < 20 or self.gh < 20:
            return
        if not self.fuentes_ok:
            self.fonts = Fonts(p.ren)
            self.fuentes_ok = True

        usable = self.gw - AXIS_W
        i0 = int(self.from_i)
        i1 = int(self.from_i + self.width_) + 1
        if i0 < 0:
            i0 = 0
        if i1 > N:
            i1 = N
        if i1 <= i0:
            return

        # ── visible price range ──
        lo = self.l[i0]
        hi = self.h[i0]
        for i in range(i0, i1):
            if self.l[i] < lo:
                lo = self.l[i]
            if self.h[i] > hi:
                hi = self.h[i]
        margin = (hi - lo) * 0.06 + 0.0001
        lo = lo - margin
        hi = hi + margin
        span = hi - lo

        p.push_clip(self.gx, self.gy, self.gw, self.gh)

        # ── grid and price axis ──
        lines = 6
        for g in range(lines + 1):
            t = float(g) / float(lines)
            y = self.gy + self.gh * t
            p.rect(self.gx, y, usable, 1.0, GRID)
            price = hi - span * t
            p.text(self.fonts, self.f_mono, 11.0, fmt2(price),
                   self.gx + usable + 8.0, y - 7.0, LABEL)

        step_ = usable / self.width_
        body_ = step_ * 0.72
        if body_ < 1:
            body_ = 1.0
        footprint = step_ >= 34     # at this spacing the numbers fit

        # With 50,000 candles on screen there are twenty per pixel: drawing them
        # all is wasted work that changes no pixel. Once the spacing drops below
        # half a pixel they are grouped per column and each group's range is
        # drawn, which looks exactly the same.
        if step_ < 0.5:
            cols = int(usable)
            por_col = float(i1 - i0) / float(cols)
            for k in range(cols):
                a = i0 + int(float(k) * por_col)
                b = i0 + int(float(k + 1) * por_col)
                if b <= a:
                    b = a + 1
                if b > i1:
                    b = i1
                gl = self.l[a]
                gh2 = self.h[a]
                for i in range(a, b):
                    if self.l[i] < gl:
                        gl = self.l[i]
                    if self.h[i] > gh2:
                        gh2 = self.h[i]
                col = GREEN if self.c[b - 1] >= self.o[a] else RED
                yh = self.gy + (hi - gh2) / span * self.gh
                yl = self.gy + (hi - gl) / span * self.gh
                p.rect(self.gx + float(k), yh, 1.0, yl - yh + 1.0, col)
        else:
            for i in range(i0, i1):
                x = self.gx + (float(i) - self.from_i) * step_
                cx = x + step_ / 2.0
                up_ = self.c[i] >= self.o[i]
                col = GREEN if up_ else RED

                yh = self.gy + (hi - self.h[i]) / span * self.gh
                yl = self.gy + (hi - self.l[i]) / span * self.gh
                yo = self.gy + (hi - self.o[i]) / span * self.gh
                yc = self.gy + (hi - self.c[i]) / span * self.gh
                y0 = yo if yo < yc else yc
                y1 = yo if yo > yc else yc
                if y1 - y0 < 1:
                    y1 = y0 + 1.0

                if step_ >= 2.2:
                    p.rect(cx - 0.5, yh, 1.0, yl - yh, col)

                if footprint:
                    # the body becomes an outline: the ladder goes inside
                    bx = cx - body_ / 2.0
                    p.rect(bx, y0, body_, 1.5, col)
                    p.rect(bx, y1 - 1.5, body_, 1.5, col)
                    p.rect(bx, y0, 1.5, y1 - y0, col)
                    p.rect(bx + body_ - 1.5, y0, 1.5, y1 - y0, col)
                    self.paint_footprint(p, i, cx, body_, y0, y1, yh, yl, span)
                else:
                    p.rect(cx - body_ / 2.0, y0, body_, y1 - y0, col)

        # ── EMA 200 ──────────────────────────────────────
        px = 0.0
        py = 0.0
        first_ = True
        for i in range(i0, i1):
            x = self.gx + (float(i) - self.from_i) * step_ + step_ / 2.0
            y = self.gy + (hi - self.ema[i]) / span * self.gh
            if not first_:
                p.line(px, py, x, y, 1.6, EMA_COL)
            px = x
            py = y
            first_ = False

        # ── volume profile, against the right edge ──
        self.paint_profile(p, i0, i1, lo, hi)

        # ── pointer crosshair ──
        if self.inside():
            p.rect(self.mx, self.gy, 1.0, self.gh, Color(255, 255, 255, 40))
            p.rect(self.gx, self.my, usable, 1.0, Color(255, 255, 255, 40))
            cursor_price = hi - (self.my - self.gy) / self.gh * span
            p.rect(self.gx + usable, self.my - 9.0, AXIS_W, 18.0,
                   Color(40, 42, 52, 235))
            p.text(self.fonts, self.f_mono, 11.0, fmt2(cursor_price),
                   self.gx + usable + 8.0, self.my - 7.0,
                   Color(235, 236, 240, 255))

        p.pop_clip()

    def paint_footprint(self, p, i, cx, body_, y0, y1, yh, yl, span):
        """The order flow inside the candle: how much traded at bid and at ask.

        The levels are spread over the candle's range and the volume follows a
        bell centred on the body, the shape it usually has in reality. The
        bid/ask imbalance comes from the candle's direction, so a green candle
        shows more aggressive buying.
        """
        height_ = yl - yh
        if height_ < 8:
            return
        niveles = int(height_ / 13.0)
        if niveles < 2:
            niveles = 2
        if niveles > 26:
            niveles = 26
        hlev = height_ / float(niveles)
        up_ = self.c[i] >= self.o[i]
        mid = (y0 + y1) / 2.0

        seed = (i * 2654435761) & 0x7FFFFFFF
        for k in range(niveles):
            y = yh + float(k) * hlev
            # bell: more volume near the body of the candle
            d = (y + hlev / 2.0 - mid) / (height_ / 2.0 + 0.001)
            weight = 1.0 - d * d * 0.75
            if weight < 0.12:
                weight = 0.12

            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            r = float(seed % 1000) / 1000.0
            total = self.vol[i] / float(niveles) * weight * (0.6 + r * 0.8)
            sesgo = 0.62 if up_ else 0.38
            ask = total * sesgo
            bid = total - ask

            # the level's background, tinted by the side that dominated
            dom = GREEN_T if ask > bid else RED_T
            p.rect(cx - body_ / 2.0, y + 1.0, body_, hlev - 2.0, dom)

            t = fmt0(bid) + " x " + fmt0(ask)
            tw = p.text_width(self.fonts, self.f_mono, 9.0, t)
            if tw < body_ - 6.0:
                p.text(self.fonts, self.f_mono, 9.0, t, cx - tw / 2.0,
                       y + hlev / 2.0 - 6.0, Color(226, 228, 236, 255))

    def paint_profile(self, p, i0, i1, lo, hi):
        """Volume profile of what is visible, always against the right edge."""
        bins = 64
        acc = []
        for _ in range(bins):
            acc.append(0.0)
        span = hi - lo
        if span <= 0:
            return

        for i in range(i0, i1):
            # a candle's volume is spread over the bins its range touches
            ka = int((hi - self.h[i]) / span * float(bins))
            kb = int((hi - self.l[i]) / span * float(bins))
            if ka < 0:
                ka = 0
            if kb > bins - 1:
                kb = bins - 1
            if kb < ka:
                kb = ka
            share = self.vol[i] / float(kb - ka + 1)
            for k in range(ka, kb + 1):
                acc[k] = acc[k] + share

        maxv = 0.0001
        for k in range(bins):
            if acc[k] > maxv:
                maxv = acc[k]

        hbin = self.gh / float(bins)
        x1 = self.gx + self.gw - AXIS_W
        for k in range(bins):
            width_ = acc[k] / maxv * PROFILE_W
            y = self.gy + float(k) * hbin
            # the point of control (where most traded) is marked differently
            col = Color(120, 132, 170, 110)
            if acc[k] > maxv * 0.92:
                col = Color(255, 176, 46, 150)
            p.rect(x1 - width_, y + 0.5, width_, hbin - 1.0, col)

    # ═════════════════════════════════════════════════════
    #  The frame: real HTML and CSS
    # ═════════════════════════════════════════════════════
    def css(self):
        return """
:root { --ease: cubic-bezier(.22,.61,.36,1);
        --panel:#12141c; --line:#232735; --fg:#e6e8f0; --dim:#8a8fa3;
        --up:#26c882; --down:#f04e5c; }
* { box-sizing:border-box; }
/* no background: the chart is painted behind and must show through */
body { margin:0; color:var(--fg);
       font-family:sans-serif; font-size:13px;
       display:flex; flex-direction:column; height:100vh; }

.top { display:flex; align-items:center; gap:18px;
       padding:10px 16px; background:var(--panel);
       border-bottom:1px solid var(--line); }
.sym { font-size:17px; font-weight:600; letter-spacing:.02em; }
.tf { display:flex; gap:6px; }
.tf span { padding:5px 11px; border:1px solid var(--line); color:var(--dim);
           font-family:mono; font-size:12px;
           transition: color .25s var(--ease), border-color .25s var(--ease),
                       background .25s var(--ease); }
.tf span:hover { color:var(--fg); border-color:#3a4056; background:#1a1e2a; }
.grow { flex:1; }
.pill { font-family:mono; font-size:12px; color:var(--dim);
        border:1px solid var(--line); padding:5px 10px; }

/* the chart box: empty on purpose, the application paints it */
.wrap { flex:1; position:relative; }
#chart { position:absolute; inset:0; }

.legend { position:absolute; top:12px; left:14px; z-index:2;
          display:flex; gap:16px; font-family:mono; font-size:12px;
          background:rgba(10,11,16,.72); border:1px solid var(--line);
          padding:7px 12px; }
.legend b { font-weight:400; color:var(--dim); margin-right:5px; }
.up { color:var(--up); } .down { color:var(--down); }
.ema { color:#ffb02e; }

.foot { display:flex; gap:20px; align-items:center;
        padding:7px 16px; background:var(--panel);
        border-top:1px solid var(--line); color:var(--dim);
        font-family:mono; font-size:11.5px; }
"""

    def html(self):
        i = self.cursor_i
        if i < 0:
            i = int(self.from_i + self.width_) - 1
            if i < 0:
                i = 0
            if i >= N:
                i = N - 1
        up_ = self.c[i] >= self.o[i]
        cls = "up" if up_ else "down"
        step_ = (self.gw - AXIS_W) / self.width_
        if step_ >= 34:
            mode_ = "footprint"
        elif step_ >= 2.2:
            mode_ = "candles"
        else:
            mode_ = "compressed"

        return ("<div class='top'>"
                "<span class='sym'>HLCN / USD</span>"
                "<span class='tf'>"
                "<span data-action='zoom-in'>+</span>"
                "<span data-action='zoom-out'>-</span>"
                "<span data-action='recent'>recent</span>"
                "<span data-action='all'>all</span>"
                "</span>"
                "<span class='grow'></span>"
                "<span class='pill'>" + str(N) + " candles</span>"
                "<span class='pill'>" + str(int(self.width_)) + " in view</span>"
                "<span class='pill'>" + mode_ + "</span>"
                "</div>"

                "<div class='wrap'>"
                "<div id='chart'></div>"
                "<div class='legend'>"
                "<span><b>O</b>" + fmt2(self.o[i]) + "</span>"
                "<span><b>H</b>" + fmt2(self.h[i]) + "</span>"
                "<span><b>L</b>" + fmt2(self.l[i]) + "</span>"
                "<span><b>C</b><span class='" + cls + "'>" + fmt2(self.c[i])
                + "</span></span>"
                "<span><b>VOL</b>" + fmt0(self.vol[i]) + "</span>"
                "<span class='ema'><b>EMA200</b>" + fmt2(self.ema[i]) + "</span>"
                "</div>"
                "</div>"

                "<div class='foot'>"
                "<span>wheel: zoom at the pointer</span>"
                "<span>drag: pan</span>"
                "<span>zoom in until the footprint appears inside each candle</span>"
                "<span>the volume profile follows what you are looking at</span>"
                "</div>")


def main():
    fonts = Fonts_()
    fonts.add("sans-serif", system_font(), system_font(True))
    fonts.add("mono", system_font(False, True), system_font(False, True))
    chart = Candles()
    cfg = Config("lumo - candles", 1280, 760)
    cfg.resizable = True
    cfg.bg = Color(10, 11, 16, 255)
    cfg.scale = 1.0

    fr = envvar("LUMO_FRAMES")
    if len(fr) > 0:
        cfg.max_frames = int(atof(fr))
        cfg.vsync = False
        cfg.force_size = True
    shot = envvar("LUMO_SHOT")
    if len(shot) > 0:
        cfg.shot_path = shot
        cfg.max_frames = 40
        cfg.vsync = False
        cfg.force_size = True
        z = envvar("LUMO_ZOOM")
        if len(z) > 0:
            chart.width_ = float(int(z))
            chart.from_i = float(N) - chart.width_
        mx = envvar("LUMO_MOUSE_X")
        my = envvar("LUMO_MOUSE_Y")
        if len(mx) > 0:
            cfg.fake_mouse_x = float(int(mx))
            cfg.fake_mouse_y = float(int(my))
    run(chart, cfg, fonts)


main()
