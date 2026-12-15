"""
math.plot — 2D plots.

    import math
    import math.plot as plt

    x = math.linspace(0, 2 * math.pi, 200)
    plt.plot(x, math.sin(x), label="sin")
    plt.plot(x, math.cos(x), "--", label="cos")
    plt.title("Functions")
    plt.legend()
    plt.savefig("functions.png")

Two styles: the stateful one (`plt.plot`, `plt.title`...) on the current
figure and axes, and the object-oriented one (`fig, ax = plt.subplots()`,
`ax.plot(...)`). The output is PNG (the runtime's canvas, `_zyimage`) or SVG,
depending on the extension given to `savefig`.

Everything is drawn by the same code (`_Painter`) on a canvas that is either
the pixel one or one that writes SVG: both have the same methods.
"""

import math
import _zyimage

# ── Colores ─────────────────────────────────────────────────────────

_CYCLE = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd",
          "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22", "#17becf"]

_NAMED = {
    "b": "#0000ff", "g": "#008000", "r": "#ff0000", "c": "#00bfbf",
    "m": "#bf00bf", "y": "#bfbf00", "k": "#000000", "w": "#ffffff",
    "blue": "#0000ff", "green": "#008000", "red": "#ff0000", "cyan": "#00ffff",
    "magenta": "#ff00ff", "yellow": "#ffff00", "black": "#000000",
    "white": "#ffffff", "gray": "#808080", "grey": "#808080",
    "orange": "#ffa500", "purple": "#800080", "brown": "#a52a2a",
    "pink": "#ffc0cb", "olive": "#808000", "navy": "#000080",
    "teal": "#008080", "lime": "#00ff00", "gold": "#ffd700",
    "silver": "#c0c0c0", "maroon": "#800000", "coral": "#ff7f50",
    "salmon": "#fa8072", "skyblue": "#87ceeb", "steelblue": "#4682b4",
    "darkblue": "#00008b", "darkred": "#8b0000", "darkgreen": "#006400",
    "darkorange": "#ff8c00", "lightblue": "#add8e6", "lightgreen": "#90ee90",
    "lightgray": "#d3d3d3", "lightgrey": "#d3d3d3", "darkgray": "#a9a9a9",
    "darkgrey": "#a9a9a9", "violet": "#ee82ee", "indigo": "#4b0082",
    "crimson": "#dc143c", "turquoise": "#40e0d0", "tomato": "#ff6347",
    "orchid": "#da70d6", "khaki": "#f0e68c", "beige": "#f5f5dc",
    "chocolate": "#d2691e", "tan": "#d2b48c", "plum": "#dda0dd",
    "tab:blue": "#1f77b4", "tab:orange": "#ff7f0e", "tab:green": "#2ca02c",
    "tab:red": "#d62728", "tab:purple": "#9467bd", "tab:brown": "#8c564b",
    "tab:pink": "#e377c2", "tab:gray": "#7f7f7f", "tab:grey": "#7f7f7f",
    "tab:olive": "#bcbd22", "tab:cyan": "#17becf",
}


def _hexval(ch):
    o = ord(ch.lower())
    if o >= 97:
        return o - 87
    return o - 48


def _hex(h, alpha):
    s = h[1:]
    if len(s) == 3:
        s = s[0] + s[0] + s[1] + s[1] + s[2] + s[2]
    r = (_hexval(s[0]) * 16 + _hexval(s[1])) / 255.0
    g = (_hexval(s[2]) * 16 + _hexval(s[3])) / 255.0
    b = (_hexval(s[4]) * 16 + _hexval(s[5])) / 255.0
    a = alpha
    if len(s) == 8:
        a = alpha * (_hexval(s[6]) * 16 + _hexval(s[7])) / 255.0
    return (r, g, b, a)


def _color_str(s, alpha):
    t = s.strip().lower()
    if t.startswith("#"):
        return _hex(t, alpha)
    if len(t) == 2 and t[0] == "c" and t[1].isdigit():
        return _hex(_CYCLE[int(t[1])], alpha)
    if t in _NAMED:
        return _hex(_NAMED[t], alpha)
    # A grey level as a string: "0.5".
    v = float(t)
    return (v, v, v, alpha)


def _rgba(c, alpha, default):
    """A colour: None (the default), a name or `#hex`, or an (r, g, b) tuple
    with values between 0 and 1."""
    if c is None:
        return (default[0], default[1], default[2], alpha)
    if isinstance(c, str):
        return _color_str(c, alpha)
    return (float(c[0]), float(c[1]), float(c[2]), alpha)


def _floats(v):
    out = []
    for e in v:
        out.append(float(e))
    return out


# ── Line style and "r--o" formats ──────────────────────────────────

class _Fmt:
    def __init__(self):
        self.color = ""
        self.ls = ""
        self.marker = ""


def _parse_fmt(fmt):
    f = _Fmt()
    i = 0
    n = len(fmt)
    while i < n:
        ch = fmt[i]
        two = fmt[i:i + 2]
        if two == "--" or two == "-.":
            f.ls = two
            i += 2
            continue
        if ch == "-" or ch == ":":
            f.ls = ch
        elif ch in "bgrcmykw":
            f.color = ch
        elif ch in "o.,sv^<>xX+*Dd|_p":
            f.marker = ch
        i += 1
    return f


def _dashes(ls, lw):
    """(on, off) in points, scaled by the line width."""
    if ls == "--" or ls == "dashed":
        return (3.7 * lw, 1.6 * lw)
    if ls == ":" or ls == "dotted":
        return (1.0 * lw, 1.65 * lw)
    if ls == "-." or ls == "dashdot":
        return (6.4 * lw, 1.6 * lw)
    return (0.0, 0.0)


# ── Artistas ────────────────────────────────────────────────────────

class _Line:
    def __init__(self, xs, ys, color, lw, ls, marker, ms, label, zorder):
        self.xs = xs
        self.ys = ys
        self.color = color
        self.lw = lw
        self.ls = ls
        self.marker = marker
        self.ms = ms
        self.label = label
        self.zorder = zorder


class _Scatter:
    def __init__(self, xs, ys, sizes, color, marker, label):
        self.xs = xs
        self.ys = ys
        self.sizes = sizes
        self.color = color
        self.marker = marker
        self.label = label


class _Patch:
    """A filled polygon (a bar, a fill_between band), in data coordinates."""

    def __init__(self, xs, ys, color, edge, lw, label):
        self.xs = xs
        self.ys = ys
        self.color = color
        self.edge = edge
        self.lw = lw
        self.label = label


class _Text:
    def __init__(self, x, y, s, size, color, ha, va, rotation):
        self.x = x
        self.y = y
        self.s = s
        self.size = size
        self.color = color
        self.ha = ha
        self.va = va
        self.rotation = rotation


class _Image:
    def __init__(self, rgba, w, h, extent):
        self.rgba = rgba
        self.w = w
        self.h = h
        self.extent = extent


class _LegendEntry:
    def __init__(self, label, kind, color, lw, ls, marker):
        self.label = label
        self.kind = kind
        self.color = color
        self.lw = lw
        self.ls = ls
        self.marker = marker


# ── Ticks ───────────────────────────────────────────────────────────
#
# Ticks come from a "round numbers" locator: steps of 1, 2, 2.5, 5 and 10 times
# a power of ten, the smallest that leaves at most `nbins` intervals, with the
# number of intervals depending on the size of the axis.

def _scale_range(vmin, vmax, n):
    dv = abs(vmax - vmin)
    meanv = (vmax + vmin) / 2.0
    offset = 0.0
    if dv > 0.0 and abs(meanv) / dv >= 100.0:
        offset = math.copysign(10.0 ** math.floor(math.log10(abs(meanv))), meanv)
    scale = 10.0 ** math.floor(math.log10(dv / n))
    return (scale, offset)


def _edge_tol(step, offset):
    if offset > 0.0:
        digits = math.log10(offset / step)
        return min(0.4999, max(1e-10, 10.0 ** (digits - 12.0)))
    return 1e-10


def _edge_le(x, step, tol):
    d = float(math.floor(x / step))
    m = x - d * step
    if abs(m / step - 1.0) < tol:
        return d + 1.0
    return d


def _edge_ge(x, step, tol):
    d = float(math.floor(x / step))
    m = x - d * step
    if abs(m / step) < tol:
        return d
    return d + 1.0


def _ticks(vmin, vmax, nbins):
    if vmax < vmin:
        t = vmin
        vmin = vmax
        vmax = t
    if vmax - vmin <= 0.0:
        return [vmin]
    sc = _scale_range(vmin, vmax, nbins)
    scale = sc[0]
    offset = sc[1]
    lo = vmin - offset
    hi = vmax - offset
    base = [1.0, 2.0, 2.5, 5.0, 10.0]
    steps = []
    for b in base[:-1]:
        steps.append(0.1 * b * scale)
    for b in base:
        steps.append(b * scale)
    steps.append(10.0 * base[1] * scale)
    raw = (hi - lo) / nbins
    istep = len(steps) - 1
    for i in range(len(steps)):
        if steps[i] >= raw:
            istep = i
            break
    result = []
    k = istep
    while k >= 0:
        step = steps[k]
        tol = _edge_tol(step, abs(offset))
        best = float(math.floor(lo / step)) * step
        a = _edge_le(lo - best, step, tol)
        b = _edge_ge(hi - best, step, tol)
        ticks = []
        j = a
        while j <= b + 0.5:
            ticks.append(j * step + best)
            j += 1.0
        count = 0
        for t in ticks:
            if t <= hi and t >= lo:
                count += 1
        result = ticks
        if count >= 2:
            break
        k -= 1
    out = []
    for t in result:
        out.append(t + offset)
    return out


_MINUS = "−"


def _tick_labels(locs, vmin, vmax):
    """The tick labels: just enough decimals to tell them apart, with a
    common `1eN` factor shown apart when the numbers are very large or small."""
    shown = []
    for v in locs:
        lo = min(vmin, vmax)
        hi = max(vmin, vmax)
        if v >= lo - 1e-9 * abs(hi - lo) and v <= hi + 1e-9 * abs(hi - lo):
            shown.append(v)
    big = 0.0
    for v in shown:
        big = max(big, abs(v))
    oom = 0
    if big > 0.0:
        e = int(math.floor(math.log10(big)))
        if e <= -5 or e >= 6:
            oom = e
    scale = 10.0 ** oom
    vals = []
    for v in locs:
        vals.append(v / scale)
    rng = 0.0
    if len(vals) >= 2:
        rng = max(vals) - min(vals)
    if rng == 0.0:
        for v in vals:
            rng = max(rng, abs(v))
    if rng == 0.0:
        rng = 1.0
    rng_oom = int(math.floor(math.log10(rng)))
    sig = max(0, 3 - rng_oom)
    thresh = 1e-3 * 10.0 ** rng_oom
    while sig >= 0:
        worst = 0.0
        for v in vals:
            worst = max(worst, abs(v - round(v, sig)))
        if worst < thresh:
            sig -= 1
        else:
            break
    sig += 1
    labels = []
    for v in vals:
        s = f"{v:.{sig}f}"
        if s.startswith("-"):
            # "-0.0" is not a tick.
            if float(s) == 0.0:
                s = s[1:]
            else:
                s = _MINUS + s[1:]
        labels.append(s)
    offset_text = ""
    if oom != 0:
        if oom < 0:
            offset_text = "1e" + _MINUS + str(-oom)
        else:
            offset_text = "1e" + str(oom)
    return (labels, offset_text)


# ── Ejes ────────────────────────────────────────────────────────────

class Axes:
    def __init__(self, fig, left, bottom, width, height):
        self.fig = fig
        # Position in fractions of the figure (y upwards).
        self.left = left
        self.bottom = bottom
        self.width = width
        self.height = height
        self.lines = []
        self.scatters = []
        self.patches = []
        self.texts = []
        self.images = []
        self.legend_entries = []
        self.title_text = ""
        self.xlabel_text = ""
        self.ylabel_text = ""
        self.xlim_set = False
        self.ylim_set = False
        self.xlo = 0.0
        self.xhi = 1.0
        self.ylo = 0.0
        self.yhi = 1.0
        self.show_grid = False
        self.show_legend = False
        self.legend_loc = "best"
        self.color_index = 0
        self.xticks_set = False
        self.yticks_set = False
        self.xtick_locs = []
        self.ytick_locs = []
        self.xtick_names = []
        self.ytick_names = []
        self.equal_aspect = False
        self.sticky_y0 = False
        self.sticky_x = False
        self.axis_on = True

    def _next_color(self):
        c = _hex(_CYCLE[self.color_index % 10], 1.0)
        self.color_index += 1
        return c

    # ── Artistas ──

    def plot(self, x, y=None, fmt="", color=None, linewidth=1.5, linestyle="", marker="", markersize=6.0, label="", alpha=1.0, lw=None, ls=None, zorder=2.0):
        if y is None:
            ys = _floats(x)
            xs = []
            for i in range(len(ys)):
                xs.append(float(i))
        else:
            xs = _floats(x)
            ys = _floats(y)
        f = _parse_fmt(fmt)
        width = linewidth
        if lw is not None:
            width = float(lw)
        style = linestyle
        if ls is not None:
            style = ls
        if style == "":
            style = f.ls
        mk = marker
        if mk == "":
            mk = f.marker
        if style == "" and mk != "" and f.ls == "":
            style = "None"
        if style == "":
            style = "-"
        auto = self._next_color()
        if color is None and f.color != "":
            c = _color_str(f.color, alpha)
        else:
            c = _rgba(color, alpha, auto)
        self.lines.append(_Line(xs, ys, c, width, style, mk, markersize, label, zorder))
        if label != "" and not label.startswith("_"):
            self.legend_entries.append(_LegendEntry(label, "line", c, width, style, mk))

    def scatter(self, x, y, s=36.0, color=None, c=None, marker="o", alpha=1.0, label=""):
        xs = _floats(x)
        ys = _floats(y)
        sizes = []
        for i in range(len(xs)):
            sizes.append(float(s))
        auto = self._next_color()
        col = _rgba(color, alpha, auto)
        if c is not None:
            col = _rgba(c, alpha, auto)
        self.scatters.append(_Scatter(xs, ys, sizes, col, marker, label))
        if label != "":
            self.legend_entries.append(_LegendEntry(label, "marker", col, 1.0, "None", marker))

    def bar(self, x, height, width=0.8, color=None, edgecolor=None, linewidth=0.0, label="", alpha=1.0, bottom=0.0, align="center"):
        hs = _floats(height)
        xs = []
        for i, v in enumerate(x):
            xs.append(float(i))
        self._bars(x, xs, hs, width, color, edgecolor, linewidth, label, alpha, bottom, align)

    def _bars(self, x, xs, hs, width, color, edgecolor, linewidth, label, alpha, bottom, align):
        # Text categories go at 0, 1, 2... with their name as the tick.
        if isinstance(x, list) and len(x) > 0 and isinstance(x[0], str):
            self.xticks_set = True
            self.xtick_locs = xs
            self.xtick_names = x
        elif len(xs) > 0:
            xs = _floats(x)
        auto = self._next_color()
        col = _rgba(color, alpha, auto)
        edge = _rgba(edgecolor, alpha, (0.0, 0.0, 0.0))
        lw = linewidth
        if edgecolor is None:
            lw = 0.0
        for i in range(len(xs)):
            x0 = xs[i] - width / 2.0
            if align == "edge":
                x0 = xs[i]
            b = bottom
            t = bottom + hs[i]
            self.patches.append(_Patch([x0, x0 + width, x0 + width, x0], [b, b, t, t], col, edge, lw, label))
        self.sticky_y0 = True
        if label != "":
            self.legend_entries.append(_LegendEntry(label, "patch", col, 0.0, "", ""))

    def hist(self, x, bins=10, color=None, edgecolor=None, alpha=1.0, label="", range=None, linewidth=0.0):
        data = _floats(x)
        lo = min(data)
        hi = max(data)
        if range is not None:
            lo = float(range[0])
            hi = float(range[1])
        if hi == lo:
            lo -= 0.5
            hi += 0.5
        width = (hi - lo) / bins
        # `range` is a parameter here (as in the API): loops use while.
        counts = []
        edges = []
        k = 0
        while k <= bins:
            if k < bins:
                counts.append(0.0)
            edges.append(lo + k * width)
            k += 1
        for v in data:
            if v < lo or v > hi:
                continue
            k = int((v - lo) / width)
            if k >= bins:
                k = bins - 1
            counts[k] += 1.0
        auto = self._next_color()
        col = _rgba(color, alpha, auto)
        edge = _rgba(edgecolor, alpha, (0.0, 0.0, 0.0))
        lw = linewidth
        if edgecolor is None:
            lw = 0.0
        elif lw == 0.0:
            lw = 1.0
        k = 0
        while k < bins:
            x0 = edges[k]
            x1 = edges[k + 1]
            self.patches.append(_Patch([x0, x1, x1, x0], [0.0, 0.0, counts[k], counts[k]], col, edge, lw, label))
            k += 1
        self.sticky_y0 = True
        if label != "":
            self.legend_entries.append(_LegendEntry(label, "patch", col, 0.0, "", ""))
        return (counts, edges)

    def fill_between(self, x, y1, y2=0.0, color=None, alpha=1.0, label=""):
        xs = _floats(x)
        a = _floats(y1)
        if isinstance(y2, float) or isinstance(y2, int):
            b = []
            for i in range(len(xs)):
                b.append(float(y2))
        else:
            b = _floats(y2)
        px = []
        py = []
        for i in range(len(xs)):
            px.append(xs[i])
            py.append(a[i])
        i = len(xs) - 1
        while i >= 0:
            px.append(xs[i])
            py.append(b[i])
            i -= 1
        auto = self._next_color()
        col = _rgba(color, alpha, auto)
        self.patches.append(_Patch(px, py, col, col, 0.0, label))
        if label != "":
            self.legend_entries.append(_LegendEntry(label, "patch", col, 0.0, "", ""))

    def axhline(self, y=0.0, color="k", linewidth=1.0, linestyle="-", label=""):
        c = _rgba(color, 1.0, (0.0, 0.0, 0.0))
        # Stored as a line in axis fractions (the drawing resolves it).
        self.lines.append(_Line([-1e300, 1e300], [float(y), float(y)], c, linewidth, linestyle, "", 0.0, label, 2.0))

    def axvline(self, x=0.0, color="k", linewidth=1.0, linestyle="-", label=""):
        c = _rgba(color, 1.0, (0.0, 0.0, 0.0))
        self.lines.append(_Line([float(x), float(x)], [-1e300, 1e300], c, linewidth, linestyle, "", 0.0, label, 2.0))

    def text(self, x, y, s, fontsize=10.0, color="k", ha="left", va="baseline", rotation=0.0):
        c = _rgba(color, 1.0, (0.0, 0.0, 0.0))
        self.texts.append(_Text(float(x), float(y), s, float(fontsize), c, ha, va, float(rotation)))

    def imshow(self, data, cmap="viridis", vmin=None, vmax=None):
        rows = []
        for r in data:
            rows.append(_floats(r))
        h = len(rows)
        w = len(rows[0])
        lo = rows[0][0]
        hi = rows[0][0]
        for r in rows:
            for v in r:
                lo = min(lo, v)
                hi = max(hi, v)
        if vmin is not None:
            lo = float(vmin)
        if vmax is not None:
            hi = float(vmax)
        rgba = []
        for r in rows:
            for v in r:
                t = 0.5
                if hi > lo:
                    t = (v - lo) / (hi - lo)
                c = _cmap(cmap, t)
                rgba.append(c[0])
                rgba.append(c[1])
                rgba.append(c[2])
                rgba.append(1.0)
        self.images.append(_Image(rgba, w, h, (-0.5, w - 0.5, h - 0.5, -0.5)))
        if not self.xlim_set:
            self.xlo = -0.5
            self.xhi = w - 0.5
            self.xlim_set = True
        if not self.ylim_set:
            self.ylo = h - 0.5
            self.yhi = -0.5
            self.ylim_set = True
        self.equal_aspect = True

    # ── Decoration ──

    def set_title(self, s):
        self.title_text = s

    def set_xlabel(self, s):
        self.xlabel_text = s

    def set_ylabel(self, s):
        self.ylabel_text = s

    def set_xlim(self, lo, hi):
        self.xlo = float(lo)
        self.xhi = float(hi)
        self.xlim_set = True

    def set_ylim(self, lo, hi):
        self.ylo = float(lo)
        self.yhi = float(hi)
        self.ylim_set = True

    def set_xticks(self, locs, labels=None):
        self.xticks_set = True
        self.xtick_locs = _floats(locs)
        if labels is not None:
            self.xtick_names = labels

    def set_yticks(self, locs, labels=None):
        self.yticks_set = True
        self.ytick_locs = _floats(locs)
        if labels is not None:
            self.ytick_names = labels

    def grid(self, visible=True):
        self.show_grid = visible

    def legend(self, loc="best"):
        self.show_legend = True
        self.legend_loc = loc

    def set_aspect(self, a):
        self.equal_aspect = a == "equal"

    def axis(self, what):
        if what == "off":
            self.axis_on = False
        elif what == "equal":
            self.equal_aspect = True

    # ── Limits ──

    def _data_limits(self):
        """(xmin, xmax, ymin, ymax) of everything drawn."""
        xmin = 1e300
        xmax = -1e300
        ymin = 1e300
        ymax = -1e300
        for ln in self.lines:
            for v in ln.xs:
                if abs(v) < 1e299:
                    xmin = min(xmin, v)
                    xmax = max(xmax, v)
            for v in ln.ys:
                if abs(v) < 1e299:
                    ymin = min(ymin, v)
                    ymax = max(ymax, v)
        for sc in self.scatters:
            for v in sc.xs:
                xmin = min(xmin, v)
                xmax = max(xmax, v)
            for v in sc.ys:
                ymin = min(ymin, v)
                ymax = max(ymax, v)
        for p in self.patches:
            for v in p.xs:
                xmin = min(xmin, v)
                xmax = max(xmax, v)
            for v in p.ys:
                ymin = min(ymin, v)
                ymax = max(ymax, v)
        if xmin > xmax:
            xmin = 0.0
            xmax = 1.0
        if ymin > ymax:
            ymin = 0.0
            ymax = 1.0
        return (xmin, xmax, ymin, ymax)

    def _autoscale(self):
        lim = self._data_limits()
        if not self.xlim_set:
            lo = lim[0]
            hi = lim[1]
            if hi == lo:
                d = 0.05 * abs(lo) if lo != 0.0 else 0.05
                lo -= d
                hi += d
            m = 0.05 * (hi - lo)
            self.xlo = lo - m
            self.xhi = hi + m
        if not self.ylim_set:
            lo = lim[2]
            hi = lim[3]
            if hi == lo:
                d = 0.05 * abs(lo) if lo != 0.0 else 0.05
                lo -= d
                hi += d
            m = 0.05 * (hi - lo)
            nlo = lo - m
            nhi = hi + m
            # Bars start at zero: the margin does not cross it.
            if self.sticky_y0:
                if lo >= 0.0 and nlo < 0.0:
                    nlo = 0.0
                if hi <= 0.0 and nhi > 0.0:
                    nhi = 0.0
            self.ylo = nlo
            self.yhi = nhi


# ── Figura ──────────────────────────────────────────────────────────

class Figure:
    def __init__(self, figsize=(6.4, 4.8), dpi=100.0):
        self.w_in = float(figsize[0])
        self.h_in = float(figsize[1])
        self.dpi = float(dpi)
        self.axes = []
        self.suptitle_text = ""

    def add_subplot(self, nrows=1, ncols=1, index=1):
        return _grid_axes(self, nrows, ncols, index)

    def suptitle(self, s):
        self.suptitle_text = s

    def savefig(self, fname, dpi=None):
        d = self.dpi
        if dpi is not None:
            d = float(dpi)
        _save(self, fname, d)

    def tight_layout(self):
        pass


def _grid_axes(fig, nrows, ncols, index):
    left = 0.125
    right = 0.9
    bottom = 0.11
    top = 0.88
    ws = 0.2
    hs = 0.2
    cell_w = (right - left) / (ncols + ws * (ncols - 1))
    cell_h = (top - bottom) / (nrows + hs * (nrows - 1))
    r = (index - 1) // ncols
    c = (index - 1) % ncols
    x0 = left + c * cell_w * (1.0 + ws)
    y1 = top - r * cell_h * (1.0 + hs)
    ax = Axes(fig, x0, y1 - cell_h, cell_w, cell_h)
    fig.axes.append(ax)
    return ax


# ── Colour maps ─────────────────────────────────────────────────────

_VIRIDIS = [(0.267004, 0.004874, 0.329415), (0.282623, 0.140926, 0.457517),
            (0.253935, 0.265254, 0.529983), (0.206756, 0.371758, 0.553117),
            (0.163625, 0.471133, 0.558148), (0.127568, 0.566949, 0.550556),
            (0.134692, 0.658636, 0.517649), (0.266941, 0.748751, 0.440573),
            (0.477504, 0.821444, 0.318195), (0.741388, 0.873449, 0.149561),
            (0.993248, 0.906157, 0.143936)]
_PLASMA = [(0.050383, 0.029803, 0.527975), (0.254627, 0.013882, 0.615419),
           (0.417642, 0.000564, 0.658390), (0.562738, 0.051545, 0.641509),
           (0.692840, 0.165141, 0.564522), (0.798216, 0.280197, 0.469538),
           (0.881443, 0.392529, 0.383229), (0.949217, 0.517763, 0.295662),
           (0.988260, 0.652325, 0.211364), (0.988648, 0.809579, 0.145357),
           (0.940015, 0.975158, 0.131326)]
_INFERNO = [(0.001462, 0.000466, 0.013866), (0.087411, 0.044556, 0.224813),
            (0.258234, 0.038571, 0.406485), (0.416331, 0.090203, 0.432943),
            (0.578304, 0.148039, 0.404411), (0.735683, 0.215906, 0.330245),
            (0.865006, 0.316822, 0.226055), (0.954506, 0.468744, 0.099874),
            (0.987622, 0.645320, 0.039886), (0.964394, 0.843848, 0.273391),
            (0.988362, 0.998364, 0.644924)]
_COOLWARM = [(0.229806, 0.298718, 0.753683), (0.334560, 0.441239, 0.861653),
             (0.455534, 0.581123, 0.938896), (0.584391, 0.705224, 0.982905),
             (0.706102, 0.793556, 0.954474), (0.865003, 0.865003, 0.865003),
             (0.946343, 0.766627, 0.694287), (0.958852, 0.644657, 0.545725),
             (0.927107, 0.502233, 0.410919), (0.853303, 0.339819, 0.286719),
             (0.705673, 0.015556, 0.150233)]


def _lerp_table(tab, t):
    if t != t:
        t = 0.0
    t = min(1.0, max(0.0, t))
    pos = t * (len(tab) - 1)
    i = int(pos)
    if i >= len(tab) - 1:
        i = len(tab) - 2
    f = pos - i
    a = tab[i]
    b = tab[i + 1]
    return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f)


def _cmap(name, t):
    if name == "gray" or name == "grey" or name == "Greys_r":
        v = min(1.0, max(0.0, t))
        return (v, v, v)
    if name == "plasma":
        return _lerp_table(_PLASMA, t)
    if name == "inferno" or name == "hot" or name == "magma":
        return _lerp_table(_INFERNO, t)
    if name == "coolwarm" or name == "RdBu_r" or name == "bwr":
        return _lerp_table(_COOLWARM, t)
    return _lerp_table(_VIRIDIS, t)


# ── State (the current figure and axes) ───────────────────────────

class _State:
    def __init__(self):
        self.figs = []
        self.cur = -1
        self.cur_ax = -1


_state = _State()


def figure(figsize=(6.4, 4.8), dpi=100.0):
    f = Figure(figsize, dpi)
    _state.figs.append(f)
    _state.cur = len(_state.figs) - 1
    _state.cur_ax = -1
    return f


def gcf():
    if _state.cur < 0:
        figure()
    return _state.figs[_state.cur]


def gca():
    f = gcf()
    if _state.cur_ax < 0 or _state.cur_ax >= len(f.axes):
        _grid_axes(f, 1, 1, 1)
        _state.cur_ax = len(f.axes) - 1
    return f.axes[_state.cur_ax]


def subplot(nrows, ncols, index):
    f = gcf()
    ax = _grid_axes(f, nrows, ncols, index)
    _state.cur_ax = len(f.axes) - 1
    return ax


def subplots(nrows=1, ncols=1, figsize=(6.4, 4.8), dpi=100.0):
    f = figure(figsize, dpi)
    k = 1
    while k <= nrows * ncols:
        _grid_axes(f, nrows, ncols, k)
        k += 1
    _state.cur_ax = 0
    return (f, f.axes[0])


def plot(x, y=None, fmt="", color=None, linewidth=1.5, linestyle="", marker="", markersize=6.0, label="", alpha=1.0):
    gca().plot(x, y, fmt, color=color, linewidth=linewidth, linestyle=linestyle, marker=marker, markersize=markersize, label=label, alpha=alpha)


def scatter(x, y, s=36.0, color=None, marker="o", alpha=1.0, label=""):
    gca().scatter(x, y, s=s, color=color, marker=marker, alpha=alpha, label=label)


def bar(x, height, width=0.8, color=None, edgecolor=None, label="", alpha=1.0):
    gca().bar(x, height, width=width, color=color, edgecolor=edgecolor, label=label, alpha=alpha)


def hist(x, bins=10, color=None, edgecolor=None, alpha=1.0, label=""):
    return gca().hist(x, bins=bins, color=color, edgecolor=edgecolor, alpha=alpha, label=label)


def fill_between(x, y1, y2=0.0, color=None, alpha=1.0, label=""):
    gca().fill_between(x, y1, y2, color=color, alpha=alpha, label=label)


def axhline(y=0.0, color="k", linewidth=1.0, linestyle="-"):
    gca().axhline(y, color=color, linewidth=linewidth, linestyle=linestyle)


def axvline(x=0.0, color="k", linewidth=1.0, linestyle="-"):
    gca().axvline(x, color=color, linewidth=linewidth, linestyle=linestyle)


def text(x, y, s, fontsize=10.0, color="k", ha="left", va="baseline"):
    gca().text(x, y, s, fontsize=fontsize, color=color, ha=ha, va=va)


def imshow(data, cmap="viridis"):
    gca().imshow(data, cmap=cmap)


def title(s):
    gca().set_title(s)


def xlabel(s):
    gca().set_xlabel(s)


def ylabel(s):
    gca().set_ylabel(s)


def xlim(lo, hi):
    gca().set_xlim(lo, hi)


def ylim(lo, hi):
    gca().set_ylim(lo, hi)


def xticks(locs, labels=None):
    gca().set_xticks(locs, labels)


def yticks(locs, labels=None):
    gca().set_yticks(locs, labels)


def grid(visible=True):
    gca().grid(visible)


def legend(loc="best"):
    gca().legend(loc)


def suptitle(s):
    gcf().suptitle(s)


def tight_layout():
    pass


def savefig(fname, dpi=None):
    gcf().savefig(fname, dpi)


def close():
    if _state.cur >= 0:
        _state.figs.pop(_state.cur)
    _state.cur = len(_state.figs) - 1
    _state.cur_ax = -1


def clf():
    f = gcf()
    f.axes = []
    _state.cur_ax = -1


def show(dpi=None):
    """Show the current figure in a native `zython.window` window when a display
    is available, or save a temporary PNG and open it with the system viewer."""
    import os
    import sys
    fig = gcf()
    d = fig.dpi if dpi is None else float(dpi)
    w = int(round(fig.w_in * d))
    h = int(round(fig.h_in * d))
    use_native = os.getenv("ZY_PLOT_VIEWER", "") != "external"
    if use_native:
        try:
            import zython.window as _zwin
            if _zwin.has_display():
                cv = _zyimage.canvas(w, h)
                _draw_figure(fig, cv, d)
                title = fig.suptitle_text if fig.suptitle_text != "" else "Zython Plot"
                win = _zwin.Window(w, h, title=title)
                if win.open and win.backend != "headless":
                    win.present(cv.rgba(), w, h)
                    import time
                    while win.open:
                        for ev in win.poll_events():
                            if ev.kind == "close":
                                win.close()
                                break
                            if ev.kind == "key_down" and (ev.key == 9 or ev.key == 24):
                                win.close()
                                break
                        time.sleep(0.016)
                    win.close()
                    return
                win.close()
        except Exception:
            pass
    tmp = os.getenv("TMPDIR", "")
    if tmp == "":
        tmp = os.getenv("TEMP", "")
    if tmp == "":
        tmp = os.getenv("TMP", "")
    if tmp == "":
        tmp = "C:\\Windows\\Temp" if sys.platform == "win32" else "/tmp"
    path = os.path.join(tmp, "zython_plot_" + str(os.getpid()) + ".png")
    fig.savefig(path, d)
    if sys.platform == "win32":
        os.system('start "" "' + path + '"')
    elif sys.platform == "darwin":
        os.system("open '" + path + "'")
    else:
        os.system("xdg-open '" + path + "' >/dev/null 2>&1 &")


# ── Dibujo ──────────────────────────────────────────────────────────

class _SvgCanvas:
    """A canvas with the pixel canvas's methods that writes SVG."""

    def __init__(self, w, h):
        self.w = w
        self.h = h
        self.parts = []
        self.clip_id = 0
        self.clip_open = False
        self.metrics = _zyimage.canvas(1, 1)

    def _col(self, r, g, b):
        return "#" + _hex2(r) + _hex2(g) + _hex2(b)

    def set_clip(self, x0, y0, x1, y1):
        self.reset_clip()
        self.clip_id += 1
        cid = "c" + str(self.clip_id)
        self.parts.append(f'<clipPath id="{cid}"><rect x="{x0:.3f}" y="{y0:.3f}" width="{x1 - x0:.3f}" height="{y1 - y0:.3f}"/></clipPath><g clip-path="url(#{cid})">')
        self.clip_open = True

    def reset_clip(self):
        if self.clip_open:
            self.parts.append("</g>")
            self.clip_open = False

    def fill(self, r, g, b, a):
        self.fill_rect(0.0, 0.0, float(self.w), float(self.h), r, g, b, a)

    def fill_rect(self, x, y, w, h, r, g, b, a):
        self.parts.append(f'<rect x="{x:.3f}" y="{y:.3f}" width="{w:.3f}" height="{h:.3f}" fill="{self._col(r, g, b)}" fill-opacity="{a:.3f}"/>')

    def fill_poly(self, xs, ys, r, g, b, a):
        pts = []
        for i in range(len(xs)):
            pts.append(f"{xs[i]:.3f},{ys[i]:.3f}")
        self.parts.append(f'<polygon points="{" ".join(pts)}" fill="{self._col(r, g, b)}" fill-opacity="{a:.3f}"/>')

    def circle(self, x, y, rad, r, g, b, a):
        self.parts.append(f'<circle cx="{x:.3f}" cy="{y:.3f}" r="{rad:.3f}" fill="{self._col(r, g, b)}" fill-opacity="{a:.3f}"/>')

    def stroke(self, xs, ys, width, r, g, b, a, cap, join, on, off):
        pts = []
        for i in range(len(xs)):
            pts.append(f"{xs[i]:.3f},{ys[i]:.3f}")
        caps = ["butt", "round", "square"]
        joins = ["miter", "round", "bevel"]
        dash = ""
        if on > 0.0 and off > 0.0:
            dash = f' stroke-dasharray="{on:.3f},{off:.3f}"'
        self.parts.append(f'<polyline points="{" ".join(pts)}" fill="none" stroke="{self._col(r, g, b)}" stroke-opacity="{a:.3f}" stroke-width="{width:.3f}" stroke-linecap="{caps[cap]}" stroke-linejoin="{joins[join]}"{dash}/>')

    def image(self, rgba, iw, ih, x, y, w, h):
        cw = w / iw
        ch = h / ih
        for j in range(ih):
            for i in range(iw):
                k = (j * iw + i) * 4
                self.fill_rect(x + i * cw, y + j * ch, cw + 0.05, ch + 0.05, rgba[k], rgba[k + 1], rgba[k + 2], rgba[k + 3])

    def text(self, s, x, y, size, r, g, b, a, angle, ha, va):
        # The same box as the pixel canvas: computed with its metrics.
        w = self.metrics.text_width(s, size)
        asc = self.metrics.text_ascent(size)
        desc = self.metrics.text_descent(size)
        th = angle * math.pi / 180.0
        cs = math.cos(th)
        sn = math.sin(th)
        corners = [(0.0, -desc), (w, -desc), (w, asc), (0.0, asc)]
        minx = 1e300
        maxx = -1e300
        miny = 1e300
        maxy = -1e300
        for p in corners:
            rx = p[0] * cs - p[1] * sn
            ry = p[0] * sn + p[1] * cs
            minx = min(minx, rx)
            maxx = max(maxx, rx)
            miny = min(miny, ry)
            maxy = max(maxy, ry)
        ox = minx
        if ha == 1:
            ox = (minx + maxx) / 2.0
        elif ha == 2:
            ox = maxx
        oy = 0.0
        if va == 1:
            oy = (miny + maxy) / 2.0
        elif va == 2:
            oy = maxy
        elif va == 3:
            oy = miny
        tx = x - ox
        ty = y + oy
        esc = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        rot = ""
        if angle != 0.0:
            rot = f' transform="rotate({-angle:.3f} {tx:.3f} {ty:.3f})"'
        self.parts.append(f'<text x="{tx:.3f}" y="{ty:.3f}" font-family="DejaVu Sans, sans-serif" font-size="{size:.3f}" fill="{self._col(r, g, b)}" fill-opacity="{a:.3f}"{rot}>{esc}</text>')

    def text_width(self, s, size):
        return self.metrics.text_width(s, size)

    def text_ascent(self, size):
        return self.metrics.text_ascent(size)

    def text_descent(self, size):
        return self.metrics.text_descent(size)

    def document(self):
        self.reset_clip()
        head = f'<?xml version="1.0" encoding="utf-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="{self.w}" height="{self.h}" viewBox="0 0 {self.w} {self.h}">\n'
        return head + "\n".join(self.parts) + "\n</svg>\n"


def _hex2(v):
    n = int(round(min(1.0, max(0.0, v)) * 255.0))
    d = "0123456789abcdef"
    return d[n // 16] + d[n % 16]


def _ha(s):
    if s == "center":
        return 1
    if s == "right":
        return 2
    return 0


def _va(s):
    if s == "center" or s == "center_baseline":
        return 1
    if s == "top":
        return 2
    if s == "bottom":
        return 3
    return 0


def _save(fig, fname, dpi):
    w = int(round(fig.w_in * dpi))
    h = int(round(fig.h_in * dpi))
    if fname.lower().endswith(".svg"):
        _save_svg(fig, fname, dpi, w, h)
    else:
        _save_png(fig, fname, dpi, w, h)


def _save_svg(fig, fname, dpi, w, h):
    cv = _SvgCanvas(w, h)
    _draw_figure(fig, cv, dpi)
    f = open(fname, "w")
    f.write(cv.document())
    f.close()


def _save_png(fig, fname, dpi, w, h):
    cv = _zyimage.canvas(w, h)
    _draw_figure(fig, cv, dpi)
    cv.save_png(fname)


def _draw_figure(fig, cv, dpi):
    W = fig.w_in * dpi
    H = fig.h_in * dpi
    cv.fill(1.0, 1.0, 1.0, 1.0)
    for ax in fig.axes:
        _draw_axes(ax, cv, dpi, W, H)
    if fig.suptitle_text != "":
        cv.text(fig.suptitle_text, W / 2.0, 0.02 * H, 12.0 * dpi / 72.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1, 2)


def _snap(v, lw):
    """A straight line at the pixel centre, so it comes out sharp."""
    if int(round(lw)) % 2 == 1:
        return float(math.floor(v)) + 0.5
    return float(round(v))


def _draw_axes(ax, cv, dpi, W, H):
    pt = dpi / 72.0
    ax._autoscale()
    # The box in pixels (y downwards).
    x0 = ax.left * W
    x1 = (ax.left + ax.width) * W
    y0 = (1.0 - ax.bottom - ax.height) * H
    y1 = (1.0 - ax.bottom) * H
    if ax.equal_aspect:
        # Equal units on both axes: the box shrinks and is centred.
        dx = abs(ax.xhi - ax.xlo)
        dy = abs(ax.yhi - ax.ylo)
        if dx > 0.0 and dy > 0.0:
            sx = (x1 - x0) / dx
            sy = (y1 - y0) / dy
            s = min(sx, sy)
            cx = (x0 + x1) / 2.0
            cy = (y0 + y1) / 2.0
            x0 = cx - dx * s / 2.0
            x1 = cx + dx * s / 2.0
            y0 = cy - dy * s / 2.0
            y1 = cy + dy * s / 2.0
    xlo = ax.xlo
    xhi = ax.xhi
    ylo = ax.ylo
    yhi = ax.yhi
    sx = (x1 - x0) / (xhi - xlo)
    sy = (y1 - y0) / (yhi - ylo)

    # Fondo.
    cv.fill_rect(x0, y0, x1 - x0, y1 - y0, 1.0, 1.0, 1.0, 1.0)

    # Ticks.
    xlen_pt = (x1 - x0) / pt
    ylen_pt = (y1 - y0) / pt
    nbx = min(9, max(1, int(math.floor(xlen_pt / 30.0))))
    nby = min(9, max(1, int(math.floor(ylen_pt / 20.0))))
    if ax.xticks_set:
        xt = ax.xtick_locs
    else:
        xt = _ticks(min(xlo, xhi), max(xlo, xhi), nbx)
    if ax.yticks_set:
        yt = ax.ytick_locs
    else:
        yt = _ticks(min(ylo, yhi), max(ylo, yhi), nby)
    xl = _tick_labels(xt, xlo, xhi)
    yl = _tick_labels(yt, ylo, yhi)
    xnames = xl[0]
    ynames = yl[0]
    if len(ax.xtick_names) > 0:
        xnames = []
        for n in ax.xtick_names:
            xnames.append(str(n))
    if len(ax.ytick_names) > 0:
        ynames = []
        for n in ax.ytick_names:
            ynames.append(str(n))

    lw_axis = 0.8 * pt
    eps_x = 1e-9 * abs(xhi - xlo)
    eps_y = 1e-9 * abs(yhi - ylo)

    # Images.
    cv.set_clip(x0, y0, x1, y1)
    for im in ax.images:
        ex = im.extent
        px0 = x0 + (ex[0] - xlo) * sx
        px1 = x0 + (ex[1] - xlo) * sx
        py0 = y1 - (ex[3] - ylo) * sy
        py1 = y1 - (ex[2] - ylo) * sy
        cv.image(im.rgba, im.w, im.h, min(px0, px1), min(py0, py1), abs(px1 - px0), abs(py1 - py0))

    # Barras y bandas.
    for p in ax.patches:
        pxs = []
        pys = []
        for i in range(len(p.xs)):
            pxs.append(x0 + (p.xs[i] - xlo) * sx)
            pys.append(y1 - (p.ys[i] - ylo) * sy)
        cv.fill_poly(pxs, pys, p.color[0], p.color[1], p.color[2], p.color[3])
        if p.lw > 0.0:
            pxs.append(pxs[0])
            pys.append(pys[0])
            cv.stroke(pxs, pys, p.lw * pt, p.edge[0], p.edge[1], p.edge[2], p.edge[3], 0, 0, 0.0, 0.0)

    # Rejilla.
    if ax.show_grid and ax.axis_on:
        gw = 0.8 * pt
        for t in xt:
            if t < min(xlo, xhi) - eps_x or t > max(xlo, xhi) + eps_x:
                continue
            gx = _snap(x0 + (t - xlo) * sx, gw)
            cv.stroke([gx, gx], [y0, y1], gw, 0.690, 0.690, 0.690, 1.0, 0, 0, 0.0, 0.0)
        for t in yt:
            if t < min(ylo, yhi) - eps_y or t > max(ylo, yhi) + eps_y:
                continue
            gy = _snap(y1 - (t - ylo) * sy, gw)
            cv.stroke([x0, x1], [gy, gy], gw, 0.690, 0.690, 0.690, 1.0, 0, 0, 0.0, 0.0)

    # Lines.
    for ln in ax.lines:
        pxs = []
        pys = []
        for i in range(len(ln.xs)):
            vx = ln.xs[i]
            vy = ln.ys[i]
            if vx < -1e299:
                vx = min(xlo, xhi)
            if vx > 1e299:
                vx = max(xlo, xhi)
            if vy < -1e299:
                vy = min(ylo, yhi)
            if vy > 1e299:
                vy = max(ylo, yhi)
            pxs.append(x0 + (vx - xlo) * sx)
            pys.append(y1 - (vy - ylo) * sy)
        c = ln.color
        if ln.ls != "None" and ln.ls != "none" and ln.ls != " ":
            d = _dashes(ln.ls, ln.lw)
            cap = 2
            if d[0] > 0.0:
                cap = 0
            cv.stroke(pxs, pys, ln.lw * pt, c[0], c[1], c[2], c[3], cap, 1, d[0] * pt, d[1] * pt)
        if ln.marker != "":
            for i in range(len(pxs)):
                _marker(cv, ln.marker, pxs[i], pys[i], ln.ms * pt / 2.0, c)

    # Puntos.
    for sc in ax.scatters:
        for i in range(len(sc.xs)):
            px = x0 + (sc.xs[i] - xlo) * sx
            py = y1 - (sc.ys[i] - ylo) * sy
            _marker(cv, sc.marker, px, py, math.sqrt(sc.sizes[i]) * pt / 2.0, sc.color)

    # User text (in data coordinates).
    for tx in ax.texts:
        px = x0 + (tx.x - xlo) * sx
        py = y1 - (tx.y - ylo) * sy
        c = tx.color
        cv.text(tx.s, px, py, tx.size * pt, c[0], c[1], c[2], c[3], tx.rotation, _ha(tx.ha), _va(tx.va))
    cv.reset_clip()

    if not ax.axis_on:
        if ax.title_text != "":
            cv.text(ax.title_text, (x0 + x1) / 2.0, y0 - 6.0 * pt, 12.0 * pt, 0.0, 0.0, 0.0, 1.0, 0.0, 1, 0)
        return

    # Marco.
    sw = lw_axis
    lx = _snap(x0, sw)
    rx = _snap(x1, sw)
    ty = _snap(y0, sw)
    by = _snap(y1, sw)
    cv.stroke([lx, lx], [ty - sw / 2.0, by + sw / 2.0], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)
    cv.stroke([rx, rx], [ty - sw / 2.0, by + sw / 2.0], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)
    cv.stroke([lx - sw / 2.0, rx + sw / 2.0], [ty, ty], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)
    cv.stroke([lx - sw / 2.0, rx + sw / 2.0], [by, by], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)

    # Tick marks and labels.
    tlen = 3.5 * pt
    pad = 3.5 * pt
    fs = 10.0 * pt
    label_h = cv.text_ascent(fs) + cv.text_descent(fs)
    for i in range(len(xt)):
        t = xt[i]
        if t < min(xlo, xhi) - eps_x or t > max(xlo, xhi) + eps_x:
            continue
        px = _snap(x0 + (t - xlo) * sx, sw)
        cv.stroke([px, px], [by, by + tlen], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)
        if i < len(xnames):
            cv.text(xnames[i], px, by + tlen + pad, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 1, 2)
    ymax_w = 0.0
    for i in range(len(yt)):
        t = yt[i]
        if t < min(ylo, yhi) - eps_y or t > max(ylo, yhi) + eps_y:
            continue
        py = _snap(y1 - (t - ylo) * sy, sw)
        cv.stroke([lx - tlen, lx], [py, py], sw, 0.0, 0.0, 0.0, 1.0, 0, 0, 0.0, 0.0)
        if i < len(ynames):
            ymax_w = max(ymax_w, cv.text_width(ynames[i], fs))
            cv.text(ynames[i], lx - tlen - pad, py, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 2, 1)
    if xl[1] != "" and len(ax.xtick_names) == 0:
        cv.text(xl[1], x1, by + tlen + pad + label_h + 2.0 * pt, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 2, 2)
    if yl[1] != "" and len(ax.ytick_names) == 0:
        cv.text(yl[1], x0, y0 - 3.0 * pt, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 0, 3)

    # Axis names and title.
    if ax.xlabel_text != "":
        cv.text(ax.xlabel_text, (x0 + x1) / 2.0, by + tlen + pad + label_h + 4.0 * pt, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 1, 2)
    if ax.ylabel_text != "":
        cv.text(ax.ylabel_text, lx - tlen - pad - ymax_w - 4.0 * pt, (y0 + y1) / 2.0, fs, 0.0, 0.0, 0.0, 1.0, 90.0, 2, 1)
    if ax.title_text != "":
        cv.text(ax.title_text, (x0 + x1) / 2.0, y0 - 6.0 * pt, 12.0 * pt, 0.0, 0.0, 0.0, 1.0, 0.0, 1, 0)

    if ax.show_legend and len(ax.legend_entries) > 0:
        _draw_legend(ax, cv, pt, x0, y0, x1, y1, sx, sy)


def _marker(cv, m, x, y, r, c):
    if m == "o" or m == "":
        cv.circle(x, y, r, c[0], c[1], c[2], c[3])
    elif m == ".":
        cv.circle(x, y, r * 0.5, c[0], c[1], c[2], c[3])
    elif m == ",":
        cv.fill_rect(x - 0.5, y - 0.5, 1.0, 1.0, c[0], c[1], c[2], c[3])
    elif m == "s":
        cv.fill_rect(x - r, y - r, 2.0 * r, 2.0 * r, c[0], c[1], c[2], c[3])
    elif m == "^":
        cv.fill_poly([x, x + r, x - r], [y - r, y + r, y + r], c[0], c[1], c[2], c[3])
    elif m == "v":
        cv.fill_poly([x, x + r, x - r], [y + r, y - r, y - r], c[0], c[1], c[2], c[3])
    elif m == "D" or m == "d":
        cv.fill_poly([x, x + r, x, x - r], [y - r, y, y + r, y], c[0], c[1], c[2], c[3])
    elif m == "x" or m == "X":
        w = max(1.0, r / 3.0)
        cv.stroke([x - r, x + r], [y - r, y + r], w, c[0], c[1], c[2], c[3], 0, 0, 0.0, 0.0)
        cv.stroke([x - r, x + r], [y + r, y - r], w, c[0], c[1], c[2], c[3], 0, 0, 0.0, 0.0)
    elif m == "+":
        w = max(1.0, r / 3.0)
        cv.stroke([x - r, x + r], [y, y], w, c[0], c[1], c[2], c[3], 0, 0, 0.0, 0.0)
        cv.stroke([x, x], [y - r, y + r], w, c[0], c[1], c[2], c[3], 0, 0, 0.0, 0.0)
    else:
        cv.circle(x, y, r, c[0], c[1], c[2], c[3])


def _draw_legend(ax, cv, pt, x0, y0, x1, y1, sx, sy):
    fs = 10.0 * pt
    em = fs
    handle = 2.0 * em
    textpad = 0.8 * em
    border = 0.4 * em
    spacing = 0.5 * em
    axpad = 0.5 * em
    row_h = cv.text_ascent(fs) + cv.text_descent(fs)
    tw = 0.0
    for e in ax.legend_entries:
        tw = max(tw, cv.text_width(e.label, fs))
    n = len(ax.legend_entries)
    bw = 2.0 * border + handle + textpad + tw
    bh = 2.0 * border + n * row_h + (n - 1) * spacing
    # The nine positions: the one covering the least data wins ("best").
    cands = [(x1 - axpad - bw, y0 + axpad), (x0 + axpad, y0 + axpad),
             (x0 + axpad, y1 - axpad - bh), (x1 - axpad - bw, y1 - axpad - bh),
             (x1 - axpad - bw, (y0 + y1 - bh) / 2.0), (x0 + axpad, (y0 + y1 - bh) / 2.0),
             ((x0 + x1 - bw) / 2.0, y1 - axpad - bh), ((x0 + x1 - bw) / 2.0, y0 + axpad),
             ((x0 + x1 - bw) / 2.0, (y0 + y1 - bh) / 2.0)]
    names = ["upper right", "upper left", "lower left", "lower right", "right",
             "center left", "lower center", "upper center", "center"]
    pick = 0
    if ax.legend_loc != "best":
        for i in range(len(names)):
            if names[i] == ax.legend_loc:
                pick = i
    else:
        best = -1
        for i in range(len(cands)):
            lx = cands[i][0]
            ly = cands[i][1]
            bad = 0
            for ln in ax.lines:
                for k in range(len(ln.xs)):
                    px = x0 + (ln.xs[k] - ax.xlo) * sx
                    py = y1 - (ln.ys[k] - ax.ylo) * sy
                    if px >= lx and px <= lx + bw and py >= ly and py <= ly + bh:
                        bad += 1
            for sc in ax.scatters:
                for k in range(len(sc.xs)):
                    px = x0 + (sc.xs[k] - ax.xlo) * sx
                    py = y1 - (sc.ys[k] - ax.ylo) * sy
                    if px >= lx and px <= lx + bw and py >= ly and py <= ly + bh:
                        bad += 1
            for p in ax.patches:
                for k in range(len(p.xs)):
                    px = x0 + (p.xs[k] - ax.xlo) * sx
                    py = y1 - (p.ys[k] - ax.ylo) * sy
                    if px >= lx and px <= lx + bw and py >= ly and py <= ly + bh:
                        bad += 1
            if best < 0 or bad < best:
                best = bad
                pick = i
    lx = cands[pick][0]
    ly = cands[pick][1]
    _round_rect(cv, lx, ly, bw, bh, 0.2 * em, (1.0, 1.0, 1.0, 0.8), (0.8, 0.8, 0.8, 0.8), 1.0 * pt)
    y = ly + border
    for e in ax.legend_entries:
        cy = y + row_h / 2.0
        hx0 = lx + border
        hx1 = hx0 + handle
        c = e.color
        if e.kind == "patch":
            cv.fill_rect(hx0, cy - 0.35 * em, handle, 0.7 * em, c[0], c[1], c[2], c[3])
        else:
            if e.ls != "None" and e.ls != "":
                d = _dashes(e.ls, e.lw)
                cv.stroke([hx0, hx1], [cy, cy], e.lw * pt, c[0], c[1], c[2], c[3], 2, 1, d[0] * pt, d[1] * pt)
            if e.marker != "":
                _marker(cv, e.marker, (hx0 + hx1) / 2.0, cy, 3.0 * pt, c)
        cv.text(e.label, hx1 + textpad, cy, fs, 0.0, 0.0, 0.0, 1.0, 0.0, 0, 1)
        y += row_h + spacing


def _round_rect(cv, x, y, w, h, r, face, edge, lw):
    xs = []
    ys = []
    steps = 6
    corners = [(x + w - r, y + r, -90.0), (x + w - r, y + h - r, 0.0), (x + r, y + h - r, 90.0), (x + r, y + r, 180.0)]
    for cc in corners:
        for k in range(steps + 1):
            a = (cc[2] + 90.0 * k / steps) * math.pi / 180.0
            xs.append(cc[0] + r * math.cos(a))
            ys.append(cc[1] + r * math.sin(a))
    cv.fill_poly(xs, ys, face[0], face[1], face[2], face[3])
    xs.append(xs[0])
    ys.append(ys[0])
    cv.stroke(xs, ys, lw, edge[0], edge[1], edge[2], edge[3], 0, 1, 0.0, 0.0)
