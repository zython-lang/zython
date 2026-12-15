"""
lumo.css (style sheet) — the rules, the keyframes and the arithmetic.

This is what lumo adds on top of litehtml: the rules whose declarations lumo
handles (`StyleSheet`), `@keyframes`, and the functions the engine does not
understand and that must be resolved before handing the sheet over —`var()`,
`calc()`, `clamp()`, `min()` and `max()`.
"""

from lumo.css_text import (
    ST_NORMAL, ST_HOVER, ST_ACTIVE, ST_FOCUS, CH_COUNT,
    strip, split_on, lower, contains, index_of, substr, ends_with,
    parse_float, closing_of, split_args, unquoted,
)
from lumo.css_fx import FxProps, Trans, Anim, FxRule, KeyFrame, KeyFrames
from lumo.css_decl import apply_decl


def strip_comments(css):
    """The sheet without its `/* ... */`.

    The pieces are joined once at the end. Appending character by character
    would make a new string per iteration, which over a ten-kilobyte sheet is
    quadratic in time and memory.
    """
    parts = []
    i = 0
    start = 0
    n = len(css)
    while i < n:
        if i + 1 < n and css[i] == "/" and css[i + 1] == "*":
            if i > start:
                parts.append(css[start:i])
            i = i + 2
            while i + 1 < n and not (css[i] == "*" and css[i + 1] == "/"):
                i = i + 1
            i = i + 2
            start = i
        else:
            i = i + 1
    if start < n:
        parts.append(css[start:n])
    return "".join(parts)


def matching_brace(s, open_at):
    """The index of the brace that closes the one at `open_at`."""
    depth = 0
    for i in range(open_at, len(s)):
        if s[i] == "{":
            depth = depth + 1
        elif s[i] == "}":
            depth = depth - 1
            if depth == 0:
                return i
    return len(s) - 1


class StyleSheet:
    """The extension rules extracted from a style sheet."""

    def __init__(self):
        self.rules: list[FxRule] = []
        self.keyframes: list[KeyFrames] = []

    def parse(self, css):
        self.rules: list[FxRule] = []
        self.keyframes: list[KeyFrames] = []
        text = strip_comments(css)
        i = 0
        n = len(text)

        while i < n:
            open_ = index_of(text, "{", i)
            if open_ < 0:
                break
            head = strip(substr(text, i, open_))

            if contains(lower(head), "@keyframes"):
                close = matching_brace(text, open_)
                self.parse_keyframes(head, substr(text, open_ + 1, close))
                i = close + 1
                continue

            close = index_of(text, "}", open_)
            if close < 0:
                break
            body = substr(text, open_ + 1, close)
            self.parse_rule(head, body)
            i = close + 1

    def parse_rule(self, selectors, body):
        props = FxProps()
        trans: list[Trans] = []
        for _ in range(CH_COUNT):
            trans.append(Trans())
        an = Anim()
        used = False

        decls = split_on(body, ";")
        for i in range(len(decls)):
            colon = index_of(decls[i], ":")
            if colon < 0:
                continue
            name = substr(decls[i], 0, colon)
            value = substr(decls[i], colon + 1, len(decls[i]))
            if apply_decl(name, value, props, trans, an):
                used = True

        if not used:
            return

        for s in split_on(selectors, ","):
            sel = strip(s)
            if len(sel) == 0:
                continue
            # The pseudo-element always comes last, after the state:
            # `a:hover::after`. It is removed first to expose the `:hover` and
            # handle it as in any other rule.
            pseudo = -1
            if ends_with(lower(sel), "::before"):
                pseudo = 0
                sel = strip(substr(sel, 0, len(sel) - 8))
            elif ends_with(lower(sel), "::after"):
                pseudo = 1
                sel = strip(substr(sel, 0, len(sel) - 7))

            state = ST_NORMAL
            if ends_with(lower(sel), ":hover"):
                state = ST_HOVER
                sel = strip(substr(sel, 0, len(sel) - 6))
            elif ends_with(lower(sel), ":active"):
                state = ST_ACTIVE
                sel = strip(substr(sel, 0, len(sel) - 7))
            elif ends_with(lower(sel), ":focus"):
                state = ST_FOCUS
                sel = strip(substr(sel, 0, len(sel) - 6))
            elif ends_with(lower(sel), ":focus-visible"):
                state = ST_FOCUS
                sel = strip(substr(sel, 0, len(sel) - 14))
            self.rules.append(
                FxRule(sel, state, pseudo, props, _copy_trans(trans), an.copy()))

    def parse_keyframes(self, head, body):
        at = index_of(lower(head), "@keyframes")
        name = strip(substr(head, at + 10, len(head)))
        frames = []

        i = 0
        n = len(body)
        while i < n:
            open_ = index_of(body, "{", i)
            if open_ < 0:
                break
            close = index_of(body, "}", open_)
            if close < 0:
                break
            sel = lower(strip(substr(body, i, open_)))
            inner = substr(body, open_ + 1, close)

            if sel == "from":
                at_pct = 0.0
            elif sel == "to":
                at_pct = 1.0
            else:
                at_pct = parse_float(sel) / 100.0

            props = FxProps()
            kf_trans: list[Trans] = []
            for _ in range(CH_COUNT):
                kf_trans.append(Trans())
            kf_an = Anim()
            for d in split_on(inner, ";"):
                colon = index_of(d, ":")
                if colon < 0:
                    continue
                apply_decl(substr(d, 0, colon), substr(d, colon + 1, len(d)),
                           props, kf_trans, kf_an)
            frames.append(KeyFrame(at_pct, props))
            i = close + 1

        self.keyframes.append(KeyFrames(name, frames))

    def find_keyframes(self, name):
        for i in range(len(self.keyframes)):
            if self.keyframes[i].name == name:
                return i
        return -1


def _copy_trans(trans):
    out: list[Trans] = []
    for t in trans:
        out.append(t.copy())
    return out


# ─────────────────────────────────────────────────────────
# CSS math functions
# ─────────────────────────────────────────────────────────
def unit_to_px(value_, unit, vw, vh, root_px):
    """Converts a value with a unit to pixels."""
    u = lower(unit)
    if u == "px" or len(u) == 0:
        return value_
    if u == "vw":
        return value_ * vw / 100.0
    if u == "vh":
        return value_ * vh / 100.0
    if u == "vmin":
        return value_ * (vw if vw < vh else vh) / 100.0
    if u == "vmax":
        return value_ * (vw if vw > vh else vh) / 100.0
    if u == "rem" or u == "em":
        return value_ * root_px
    if u == "pt":
        return value_ * 96.0 / 72.0
    if u == "pc":
        return value_ * 16.0
    if u == "in":
        return value_ * 96.0
    if u == "cm":
        return value_ * 96.0 / 2.54
    if u == "mm":
        return value_ * 96.0 / 25.4
    return value_


def _is_digit(c):
    return c >= "0" and c <= "9"


def _is_alpha(c):
    return (c >= "a" and c <= "z") or (c >= "A" and c <= "Z")


def _precedence(o):
    if o == "*" or o == "/":
        return 2
    if o == "+" or o == "-":
        return 1
    return 0


def _apply_to(pn, o):
    if len(pn) < 2:
        return
    d = pn.pop()
    a = pn.pop()
    if o == "+":
        pn.append(a + d)
    elif o == "-":
        pn.append(a - d)
    elif o == "*":
        pn.append(a * d)
    elif o == "/":
        pn.append(a / d if d != 0 else 0.0)


def eval_expr(expr, vw, vh, root_px):
    """Evaluates a CSS arithmetic expression and returns (pixels, resolved).

    Supports + - * / and parentheses, with absolute units and units relative to
    the viewport. Percentages depend on the parent element, so they are left
    to the layout engine: the result says so, and the expression stays as it
    was.
    """
    n = len(expr)

    # ── lexing ──────────────────────────────────────────
    nums = []
    ops = []
    order = []       # 0 = number, 1 = operator
    i = 0
    awaiting_value = True

    while i < n:
        c = expr[i]
        if c == " " or c == "\t" or c == "\n" or c == "\r":
            i = i + 1
            continue
        if c == "%":      # needs the parent: left to the layout engine
            return 0.0, False
        if (_is_digit(c) or c == "." or (c == "-" and awaiting_value)
                or (c == "+" and awaiting_value)):
            j = i
            if expr[j] == "+" or expr[j] == "-":
                j = j + 1
            while j < n and (_is_digit(expr[j]) or expr[j] == "."):
                j = j + 1
            num = parse_float(substr(expr, i, j))
            # The unit, right after the number.
            k = j
            while k < n and _is_alpha(expr[k]):
                k = k + 1
            unit = substr(expr, j, k)
            if k < n and expr[k] == "%":
                return 0.0, False
            nums.append(unit_to_px(num, unit, vw, vh, root_px))
            order.append(0)
            i = k
            awaiting_value = False
            continue
        if c == "(" or c == ")" or c == "+" or c == "-" or c == "*" or c == "/":
            ops.append(c)
            order.append(1)
            awaiting_value = c != ")"
            i = i + 1
            continue
        # Anything else (an unresolved nested function, for example).
        return 0.0, False

    # ── evaluation with two stacks (the shunting-yard algorithm) ──
    num_stack = []
    op_stack = []
    in_i = 0
    op_i = 0

    for t in range(len(order)):
        if order[t] == 0:
            num_stack.append(nums[in_i])
            in_i = in_i + 1
            continue
        o = ops[op_i]
        op_i = op_i + 1
        if o == "(":
            op_stack.append(o)
        elif o == ")":
            while len(op_stack) > 0 and op_stack[len(op_stack) - 1] != "(":
                _apply_to(num_stack, op_stack.pop())
            if len(op_stack) > 0:
                op_stack.pop()
        else:
            while (len(op_stack) > 0 and op_stack[len(op_stack) - 1] != "("
                   and _precedence(op_stack[len(op_stack) - 1]) >= _precedence(o)):
                _apply_to(num_stack, op_stack.pop())
            op_stack.append(o)

    while len(op_stack) > 0:
        _apply_to(num_stack, op_stack.pop())

    if len(num_stack) == 0:
        return 0.0, False
    return num_stack[0], True


def parse_font_faces(css):
    """Families and files declared with `@font-face`.

    Returns a flat list: family, regular, bold, italic, and again. Files are
    grouped by family, and the weight decides which slot each one goes in.

    Declaring fonts in the CSS, not only from code, matters more than it
    seems: it is what makes a style sheet copied from the web work untouched.
    """
    out = []
    fams = []
    reg = []
    neg = []
    cur = []

    i = 0
    low = lower(css)
    while True:
        at = index_of(low, "@font-face", i)
        if at < 0:
            break
        opens = index_of(css, "{", at)
        if opens < 0:
            break
        closes = index_of(css, "}", opens)
        if closes < 0:
            break
        body_ = substr(css, opens + 1, closes)
        i = closes + 1

        fam = ""
        url = ""
        weight = 400
        italic_ = False
        for d in split_on(body_, ";"):
            c = index_of(d, ":")
            if c < 0:
                continue
            nm = lower(strip(substr(d, 0, c)))
            val = strip(substr(d, c + 1, len(d)))
            if nm == "font-family":
                fam = unquoted(val)
            elif nm == "src":
                u = index_of(lower(val), "url(")
                if u >= 0:
                    end_ = index_of(val, ")", u)
                    if end_ > 0:
                        url = unquoted(strip(substr(val, u + 4, end_)))
            elif nm == "font-weight":
                pv = int(parse_float(val))
                if pv > 0:
                    weight = pv
                elif lower(val) == "bold":
                    weight = 700
            elif nm == "font-style":
                italic_ = lower(val) == "italic"

        if len(fam) == 0 or len(url) == 0:
            continue
        k = -1
        for q in range(len(fams)):
            if fams[q] == fam:
                k = q
                break
        if k < 0:
            fams.append(fam)
            reg.append("")
            neg.append("")
            cur.append("")
            k = len(fams) - 1
        if italic_:
            cur[k] = url
        elif weight >= 600:
            neg[k] = url
        else:
            reg[k] = url

    for q in range(len(fams)):
        r = reg[q]
        if len(r) == 0:
            r = neg[q] if len(neg[q]) > 0 else cur[q]
        out.append(fams[q])
        out.append(r)
        out.append(neg[q] if len(neg[q]) > 0 else r)
        out.append(cur[q] if len(cur[q]) > 0 else r)
    return out


def is_global_scope(sel):
    """`:root`, `html`, `body` and `*` define for the whole document."""
    s = lower(strip(sel))
    return s == ":root" or s == "html" or s == "body" or s == "*" or s == ""


def scope_covers(defn, use_sel):
    """How well a defining selector covers a using one; -1 if it does not.

    The value is the length of the defining selector, so the most specific
    definition wins: with `.card` and `.card.warn` both defining `--accent`, a
    use inside `.card.warn` takes the second.

    A definition applies to its own block and to any block whose selector
    starts with it followed by a separator. That is the component pattern
    (`.card` defines, `.card .label` uses), which is what enables a theme per
    component.
    """
    if is_global_scope(defn):
        return 0
    d = strip(defn)
    u = strip(use_sel)
    if d == u:
        return len(d)
    if len(u) <= len(d):
        return -1
    if substr(u, 0, len(d)) != d:
        return -1
    c = u[len(d)]
    # A separator: another simple selector, a combinator or a state.
    if (c == " " or c == "." or c == ":" or c == "#" or c == ">"
            or c == "[" or c == "+" or c == "~" or c == "\t"):
        return len(d)
    return -1


def best_var(names, scopes, values_, name_, use_sel):
    """The value of `name_` seen from a block with selector `use_sel`."""
    found = False
    best = ""
    best_score = -1
    for k in range(len(names)):
        if names[k] != name_:
            continue
        score = -1
        for d in split_on(scopes[k], ","):   # the definition can list several
            for u in split_on(use_sel, ","):
                sc = scope_covers(d, u)
                if sc > score:
                    score = sc
        if score >= 0 and score >= best_score:
            best_score = score
            best = values_[k]
            found = True
    return found, best


def _enclosing(stack):
    """The selector of the nearest block that has one."""
    for k in range(len(stack) - 1, -1, -1):
        if len(stack[k]) > 0:
            return stack[k]
    return ""


def resolve_css_vars(css):
    """Replaces `var(--name)` with its value, respecting scope.

    A definition applies to the block that carries it and to the blocks nested
    under that selector, so the component pattern works:

        .card       { --accent: #5b8cff }
        .card.warn  { --accent: #f04e5c }
        .card .tag  { color: var(--accent) }

    A `.warn` card paints its tag red without duplicating a single rule.
    Definitions in `:root`, `html`, `body` or `*` are global, which is how
    nearly every sheet declares its palette, and a use with no matching
    definition falls back to the second argument of `var()` if there is one.
    """
    text = strip_comments(css)

    # ── collect the definitions, with their block's selector ──
    names = []
    scopes = []
    values_ = []

    stack = []    # selector of each open block
    head = ""     # what was seen since the last brace or semicolon
    i = 0
    n = len(text)

    while i < n:
        c = text[i]
        if c == "{":
            sel = strip(head)
            if len(sel) > 0 and sel[0] == "@":
                # An at-rule does not change the scope: its contents keep the
                # selector of the enclosing block.
                stack.append("")
            else:
                stack.append(sel)
            head = ""
        elif c == "}":
            if len(stack) > 0:
                stack.pop()
            head = ""
        elif c == ";":
            decl = strip(head)
            if len(decl) > 2 and substr(decl, 0, 2) == "--":
                colon = index_of(decl, ":")
                if colon > 0:
                    names.append(strip(substr(decl, 0, colon)))
                    scopes.append(_enclosing(stack))
                    values_.append(strip(substr(decl, colon + 1, len(decl))))
            head = ""
        else:
            head = head + c
        i = i + 1

    if len(names) == 0:
        return css

    # ── replace the uses, in several passes in case they are nested ──
    out = text
    for _ in range(6):
        changed = False
        res = ""
        stack2 = []
        head2 = ""
        j = 0
        nb = len(out)

        while j < nb:
            c2 = out[j]
            if c2 == "v" and j + 4 <= nb and substr(out, j, j + 4) == "var(":
                closes = closing_of(out, j + 3)
                if closes < 0:
                    res = res + c2
                    j = j + 1
                    continue
                inside = strip(substr(out, j + 4, closes))
                comma = index_of(inside, ",")
                name_ = strip(substr(inside, 0, comma)) if comma >= 0 else inside
                alt = (strip(substr(inside, comma + 1, len(inside)))
                       if comma >= 0 else "")
                found, value = best_var(names, scopes, values_, name_,
                                        _enclosing(stack2))
                res = res + (value if found else alt)
                changed = True
                j = closes + 1
                continue

            if c2 == "{":
                sel2 = strip(head2)
                if len(sel2) > 0 and sel2[0] == "@":
                    stack2.append("")
                else:
                    stack2.append(sel2)
                head2 = ""
            elif c2 == "}":
                if len(stack2) > 0:
                    stack2.pop()
                head2 = ""
            elif c2 == ";":
                head2 = ""
            else:
                head2 = head2 + c2

            res = res + c2
            j = j + 1

        out = res
        if not changed:
            break
    return out


_MATH_FNS = ["clamp(", "calc(", "min(", "max("]


def _innermost_math(out, low):
    """The innermost math function: the one with none inside it.

    Returns (position, name); position is -1 when none is left.
    """
    best = -1
    name_ = ""
    for f in _MATH_FNS:
        pos = 0
        while True:
            at = index_of(low, f, pos)
            if at < 0:
                break
            # It must start an identifier, not sit inside another one.
            before_ok = True
            if at > 0:
                pc = low[at - 1]
                if _is_digit(pc) or (pc >= "a" and pc <= "z") or pc == "-":
                    before_ok = False
            if before_ok:
                closes = closing_of(out, at + len(f) - 1)
                body_ = lower(substr(out, at + len(f), closes))
                nested = (contains(body_, "clamp(") or contains(body_, "calc(")
                          or contains(body_, "min(") or contains(body_, "max("))
                if not nested and (best < 0 or at < best):
                    best = at
                    name_ = f
            pos = at + 1
    return best, name_


def resolve_css_math(css, vw, vh, root_px=16.0):
    """Resolves `calc()`, `clamp()`, `min()` and `max()` to pixels.

    litehtml understands viewport-relative units (`vw`, `vh`, `rem`) but not
    the CSS math functions, and responsive typography is written as
    `clamp(min, vw, max)`. Since the CSS is reloaded whenever the window
    changes size, resolving them here against the current viewport gives the
    same result a browser would.

    Resolution goes from the inside out, so nested functions work too.
    Expressions with percentages are passed on to the layout engine, which
    knows the parent element.
    """
    out = css
    turns = 0
    while turns < 40:
        turns = turns + 1
        best, name_ = _innermost_math(out, lower(out))
        if best < 0:
            break

        opens = best + len(name_) - 1
        closes = closing_of(out, opens)
        body_ = substr(out, opens + 1, closes)
        args = split_args(body_)

        ok = True
        vals = []
        for a in range(len(args)):
            v, ok = eval_expr(args[a], vw, vh, root_px)
            if not ok:
                break
            vals.append(v)

        if not ok or len(vals) == 0:
            # Unresolvable: neutralise it, so no syntax the engine cannot read
            # is left behind.
            replacement = "0px"
        elif name_ == "clamp(" and len(vals) >= 3:
            v = vals[1]
            if v < vals[0]:
                v = vals[0]
            if v > vals[2]:
                v = vals[2]
            replacement = str(int(v)) + "px"
        elif name_ == "min(":
            v = vals[0]
            for a in range(1, len(vals)):
                if vals[a] < v:
                    v = vals[a]
            replacement = str(int(v)) + "px"
        elif name_ == "max(":
            v = vals[0]
            for a in range(1, len(vals)):
                if vals[a] > v:
                    v = vals[a]
            replacement = str(int(v)) + "px"
        else:   # calc
            replacement = str(int(vals[0])) + "px"

        out = substr(out, 0, best) + replacement + substr(out, closes + 1, len(out))
    return out
