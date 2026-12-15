"""
lumo.select — text selection inside the document.

Drag over a paragraph, see what you selected highlighted, copy it with Ctrl+C.
One of those things nobody mentions until it is missing.

The selection does not live in the DOM but here: what is stored are the two
screen points the drag went between, and each frame walks the list of text
commands (already in document order) to decide which part of each line falls
inside. That makes it immune to the document being rebuilt: as long as the
text stays in the same place, the selection stays where it was.
"""

import lumo.sdl as sdl
from lumo.html import CMD_TEXT
from lumo.style import Color


def split_chars(s):
    """Splits a text into characters, not bytes."""
    out = []
    for ch in s:
        out.append(ch)
    return out


class Piece:
    """A piece of a line that fell inside the selection."""

    def __init__(self, x, y, w, h, text):
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.text = text


class Selection:
    """Drag selection over the document's text, with highlighting and copying."""

    def __init__(self):
        self.active = False
        self.dragging = False
        self.x0 = 0.0
        self.y0 = 0.0
        self.x1 = 0.0
        self.y1 = 0.0
        self.color = Color(70, 110, 200, 110)

    # ── gestures ─────────────────────────────────────────
    def begin(self, x, y):
        self.dragging = True
        self.active = True
        self.x0 = x
        self.y0 = y
        self.x1 = x
        self.y1 = y

    def move_to(self, x, y):
        if self.dragging:
            self.x1 = x
            self.y1 = y

    def release(self):
        self.dragging = False
        # A click without a drag clears the selection, as everywhere else.
        dx = self.x1 - self.x0
        dy = self.y1 - self.y0
        if dx * dx + dy * dy < 9:
            self.active = False

    def clear_selection(self):
        self.active = False
        self.dragging = False

    # ── what fell inside ─────────────────────────────────
    def pieces(self, doc, fonts, reg, scale):
        """The pieces of text that fall inside the drag.

        Lines are walked in document order and decided one by one. The first
        and the last are measured character by character so the cut falls
        right under the pointer, which is what makes the selection feel precise
        instead of rectangular.
        """
        out = []
        if not self.active:
            return out

        # The drag can go backwards: normalise it to "starts at the top".
        ax = self.x0
        ay = self.y0
        bx = self.x1
        by = self.y1
        if by < ay or (by == ay and bx < ax):
            ax = self.x1
            ay = self.y1
            bx = self.x0
            by = self.y0

        for i in range(doc.count):
            c = doc.cmd(i)
            if c.kind() != CMD_TEXT:
                continue
            y = c.y()
            h = c.h()
            if h <= 0:
                continue
            mid_y = y + h / 2.0
            # The line is in if its centre falls between the start and the end.
            if mid_y < ay - h / 2.0 or mid_y > by + h / 2.0:
                continue

            txt = doc.text_of(c)
            if len(txt) == 0:
                continue
            fi = doc.font_info(c.font_id())
            path = reg.path_for(fi.face, fi.bold, fi.italic)
            size_px = int(fi.size * scale + 0.5)

            from_x = c.x()
            to_x = c.x() + c.w()
            first_ = mid_y >= ay - h / 2.0 and mid_y <= ay + h / 2.0
            last_ = mid_y >= by - h / 2.0 and mid_y <= by + h / 2.0
            if first_ and ax > from_x:
                from_x = ax
            if last_ and bx < to_x:
                to_x = bx
            if to_x <= from_x:
                continue

            # Trim the text to what fell between `from_x` and `to_x`.
            chars = split_chars(txt)
            xx = c.x()
            piece = ""
            tx = from_x
            started = False
            for k in range(len(chars)):
                mw, mh = fonts.measure(path, size_px, chars[k])
                cw = mw / scale
                center_x = xx + cw / 2.0
                if center_x >= from_x and center_x <= to_x:
                    if not started:
                        tx = xx
                        started = True
                    piece = piece + chars[k]
                xx = xx + cw
            if not started:
                continue
            out.append(Piece(tx, y, xx - tx if xx > tx else 1.0, h, piece))
        return out

    def text(self, doc, fonts, reg, scale):
        """The selected content, as plain text."""
        out = ""
        ts = self.pieces(doc, fonts, reg, scale)
        for i in range(len(ts)):
            if i > 0:
                out = out + "\n"
            out = out + ts[i].text
        return out

    def copy_to_clipboard(self, doc, fonts, reg, scale):
        """Sends the selection to the system clipboard."""
        t = self.text(doc, fonts, reg, scale)
        if len(t) == 0:
            return False
        return sdl.set_clipboard(t)

    # ── drawing ──────────────────────────────────────────
    def paint(self, p, doc, fonts, reg, scale):
        """The highlight, painted under the text."""
        ts = self.pieces(doc, fonts, reg, scale)
        for t in ts:
            p.rect(t.x, t.y, t.w, t.h, self.color)
