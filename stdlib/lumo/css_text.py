"""
lumo.css, part one — the text helpers and the value parsers.

The helpers work on Python strings directly, character by character. Their
behaviour is fixed: the same edge cases, the same defaults and the same order
of checks as the CSS rules they implement.
"""

from lumo.style import Color


# ─────────────────────────────────────────────────────────────
# Easing curves
# ─────────────────────────────────────────────────────────────
EZ_LINEAR = 0
EZ_EASE = 1
EZ_IN = 2
EZ_OUT = 3
EZ_IN_OUT = 4
EZ_BACK = 5
EZ_SPRING = 6
EZ_CUBIC = 7   # cubic-bezier(x1,y1,x2,y2), as in CSS
EZ_STEPS = 8   # steps(n), for animations that jump

# Selector states
ST_NORMAL = 0
ST_HOVER = 1
ST_ACTIVE = 2
ST_FOCUS = 3

# Channels animated separately
CH_TRANSFORM = 0
CH_OPACITY = 1
CH_FILTER = 2
CH_SHADOW = 3
CH_COLOR = 4
CH_BG = 5
CH_BORDER = 6
CH_TEXTSHADOW = 7
CH_SPACING = 8
CH_COUNT = 9

# Layout properties that are interpolated
LP_LETTER = 0
LP_WIDTH = 1
LP_HEIGHT = 2
LP_PAD_L = 3
LP_PAD_R = 4
LP_PAD_T = 5
LP_PAD_B = 6
LP_MAR_L = 7
LP_MAR_R = 8
LP_MAR_T = 9
LP_MAR_B = 10
LP_FONT = 11
LP_GAP = 12
LP_RADIUS = 13
LP_TOP = 14
LP_LEFT = 15
LP_COUNT = 16

_LAYOUT_NAMES = [
    "letter-spacing", "width", "height",
    "padding-left", "padding-right", "padding-top", "padding-bottom",
    "margin-left", "margin-right", "margin-top", "margin-bottom",
    "font-size", "gap", "border-radius", "top", "left",
]


def layout_name(i):
    if i < 0 or i >= LP_COUNT:
        return ""
    return _LAYOUT_NAMES[i]


def layout_index(n):
    i = 0
    while i < LP_COUNT:
        if _LAYOUT_NAMES[i] == n:
            return i
        i = i + 1
    return -1


# ─────────────────────────────────────────────────────────────
# Text helpers
# ─────────────────────────────────────────────────────────────
def strip(s):
    n = len(s)
    i = 0
    while i < n and (s[i] == " " or s[i] == "\t" or s[i] == "\n" or s[i] == "\r"):
        i = i + 1
    j = n
    while j > i and (s[j - 1] == " " or s[j - 1] == "\t" or s[j - 1] == "\n" or s[j - 1] == "\r"):
        j = j - 1
    return s[i:j]


def split_on(s, sep):
    """Splits on one character.

    It is `str.split` with a one-character separator: the pieces are views
    into `s`, with no allocation per piece.
    """
    return s.split(sep)


def lower(s):
    """Lower case.

    `str.lower()` does it in one pass and one allocation, which keeps long
    style-sheet values linear.
    """
    return s.lower()


def contains(hay, needle):
    if len(needle) == 0:
        return True
    if len(needle) > len(hay):
        return False
    i = 0
    while i <= len(hay) - len(needle):
        if hay[i:i + len(needle)] == needle:
            return True
        i = i + 1
    return False


def index_of(hay, needle, from_=0):
    if len(needle) == 0 or len(needle) > len(hay):
        return -1
    i = from_
    if i < 0:
        i = 0
    while i <= len(hay) - len(needle):
        if hay[i:i + len(needle)] == needle:
            return i
        i = i + 1
    return -1


def substr(s, start, end):
    a = start
    z = end
    if a < 0:
        a = 0
    if z > len(s):
        z = len(s)
    if z < a:
        return ""
    return s[a:z]


def ends_with(s, suffix):
    if len(suffix) > len(s):
        return False
    return s[len(s) - len(suffix):] == suffix


def _is_digit(c):
    return c >= "0" and c <= "9"


def parse_float(s):
    """A signed decimal; a unit right after it is ignored."""
    n = len(s)
    i = 0
    while i < n and (s[i] == " " or s[i] == "\t"):
        i = i + 1
    sign = 1.0
    if i < n and (s[i] == "+" or s[i] == "-"):
        if s[i] == "-":
            sign = -1.0
        i = i + 1
    val = 0.0
    seen = False
    while i < n and _is_digit(s[i]):
        val = val * 10.0 + float(ord(s[i]) - 48)
        i = i + 1
        seen = True
    if i < n and s[i] == ".":
        i = i + 1
        frac = 0.1
        while i < n and _is_digit(s[i]):
            val = val + float(ord(s[i]) - 48) * frac
            frac = frac / 10.0
            i = i + 1
            seen = True
    if not seen:
        return 0.0
    return sign * val


def parse_time(s):
    """Returns milliseconds: accepts both `250ms` and `0.25s`."""
    v = parse_float(s)
    t = lower(strip(s))
    if ends_with(t, "ms"):
        return v
    if ends_with(t, "s"):
        return v * 1000.0
    return v


def hex_digit(c):
    if c >= "0" and c <= "9":
        return ord(c) - 48
    if c >= "a" and c <= "f":
        return ord(c) - 87
    if c >= "A" and c <= "F":
        return ord(c) - 55
    return -1


def parse_color(s):
    """#rgb, #rrggbb, #rrggbbaa, rgb(...), rgba(...) and a few named colours."""
    t = strip(s)
    if len(t) == 0:
        return Color(0, 0, 0, 0)

    if t[0] == "#":
        digits = []
        i = 1
        while i < len(t):
            d = hex_digit(t[i])
            if d < 0:
                break
            digits.append(d)
            i = i + 1
        if len(digits) == 3:
            return Color(digits[0] * 17, digits[1] * 17, digits[2] * 17, 255)
        if len(digits) >= 6:
            r = digits[0] * 16 + digits[1]
            g = digits[2] * 16 + digits[3]
            bl = digits[4] * 16 + digits[5]
            a = 255
            if len(digits) >= 8:
                a = digits[6] * 16 + digits[7]
            return Color(r, g, bl, a)
        return Color(0, 0, 0, 255)

    low = lower(t)
    if contains(low, "rgba(") or contains(low, "rgb("):
        open_ = index_of(low, "(")
        close = index_of(low, ")", open_)
        if open_ >= 0 and close > open_:
            inner = substr(low, open_ + 1, close)
            parts = split_on(inner, ",")
            r = 0.0
            g = 0.0
            bl = 0.0
            a = 1.0
            if len(parts) > 0:
                r = parse_float(parts[0])
            if len(parts) > 1:
                g = parse_float(parts[1])
            if len(parts) > 2:
                bl = parse_float(parts[2])
            if len(parts) > 3:
                a = parse_float(parts[3])
            return Color(r, g, bl, a * 255.0)

    if low == "transparent":
        return Color(0, 0, 0, 0)
    if low == "black":
        return Color(0, 0, 0, 255)
    if low == "white":
        return Color(255, 255, 255, 255)
    return Color(0, 0, 0, 255)


def parse_ease(s):
    t = lower(strip(s))
    if contains(t, "cubic-bezier"):
        return EZ_CUBIC
    if contains(t, "linear"):
        return EZ_LINEAR
    if contains(t, "ease-in-out"):
        return EZ_IN_OUT
    if contains(t, "ease-in"):
        return EZ_IN
    if contains(t, "ease-out"):
        return EZ_OUT
    if contains(t, "back"):
        return EZ_BACK
    if contains(t, "spring"):
        return EZ_SPRING
    if contains(t, "ease"):
        return EZ_EASE
    return EZ_OUT


def closing_of(s, open_at):
    """The parenthesis that closes the one at `open_at`, counting nested ones."""
    depth = 0
    i = open_at
    while i < len(s):
        if s[i] == "(":
            depth = depth + 1
        elif s[i] == ")":
            depth = depth - 1
            if depth == 0:
                return i
        i = i + 1
    return -1


def fn_args(value, name):
    """Extracts the numbers of `name(...)` inside `value`."""
    out = []
    at = index_of(lower(value), name)
    if at < 0:
        return out
    open_ = index_of(value, "(", at)
    close = index_of(value, ")", open_)
    if open_ < 0 or close < 0:
        return out
    inner = substr(value, open_ + 1, close)
    parts = split_on(inner, ",")
    i = 0
    while i < len(parts):
        out.append(parse_float(parts[i]))
        i = i + 1
    return out


def fn_args_raw(value, name):
    """The text inside `name(...)`, as is: for functions that take more than
    numbers, such as `drop-shadow(2px 4px 6px #000)`."""
    at = index_of(lower(value), name)
    if at < 0:
        return ""
    open_ = index_of(value, "(", at)
    if open_ < 0:
        return ""
    close = closing_of(value, open_)
    if close < 0:
        return ""
    return strip(substr(value, open_ + 1, close))


def fn_has_pct(value, name):
    """Are the arguments of `name(...)` percentages?"""
    at = index_of(lower(value), name)
    if at < 0:
        return False
    open_ = index_of(value, "(", at)
    close = index_of(value, ")", open_)
    if open_ < 0 or close < 0:
        return False
    return contains(substr(value, open_ + 1, close), "%")


def split_args(inner):
    """Splits on top-level commas: `a, f(b, c), d` gives three."""
    out = []
    depth = 0
    cur = ""
    i = 0
    while i < len(inner):
        c = inner[i]
        if c == "(":
            depth = depth + 1
        elif c == ")":
            depth = depth - 1
        if c == "," and depth == 0:
            out.append(strip(cur))
            cur = ""
        else:
            cur = cur + c
        i = i + 1
    out.append(strip(cur))
    return out


def unquoted(s):
    t = strip(s)
    if len(t) >= 2:
        if (t[0] == "\"" and t[len(t) - 1] == "\"") or (t[0] == "'" and t[len(t) - 1] == "'"):
            return t[1:len(t) - 1]
    return t
