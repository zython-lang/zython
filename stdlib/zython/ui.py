"""zython.ui — pure-Zython retained & immediate-mode widget toolkit.

Renders onto `zython.gfx2d.Surface` with layout containers (`Row`, `Column`,
`Stack`, `Grid`, `ScrollArea`), themes, and standard widgets (`Label`,
`Button`, `TextInput`, `Checkbox`, `Slider`, `ListView`, `TreeView`, `Tabs`,
`MenuBar`, `Dialog`) plus an immediate-mode `ImGui` frame context.
"""

from zython.gfx2d import Color


class Rect:
    def __init__(self, x=0.0, y=0.0, w=0.0, h=0.0):
        self.x = float(x)
        self.y = float(y)
        self.w = float(w)
        self.h = float(h)

    def contains(self, px, py):
        return self.x <= px < self.x + self.w and self.y <= py < self.y + self.h


class Theme:
    def __init__(self, bg, panel, border, text, accent, hover, active, muted):
        self.bg = bg
        self.panel = panel
        self.border = border
        self.text = text
        self.accent = accent
        self.hover = hover
        self.active = active
        self.muted = muted

    @staticmethod
    def dark():
        return Theme(
            bg=Color(24, 26, 32),
            panel=Color(36, 40, 48),
            border=Color(68, 74, 88),
            text=Color(235, 238, 244),
            accent=Color(66, 135, 245),
            hover=Color(52, 58, 70),
            active=Color(46, 108, 210),
            muted=Color(140, 148, 165),
        )

    @staticmethod
    def light():
        return Theme(
            bg=Color(245, 246, 248),
            panel=Color(255, 255, 255),
            border=Color(200, 206, 216),
            text=Color(28, 32, 40),
            accent=Color(37, 99, 235),
            hover=Color(232, 236, 244),
            active=Color(29, 78, 216),
            muted=Color(110, 118, 132),
        )


class UIEvent:
    """Normalized input event consumed by widgets."""

    def __init__(self, kind, x=0.0, y=0.0, button=0, key="", text="", delta=0.0):
        self.kind = kind
        self.x = float(x)
        self.y = float(y)
        self.button = int(button)
        self.key = key
        self.text = text
        self.delta = float(delta)


class Widget:
    """Base retained-mode UI widget."""

    def __init__(self, width=0.0, height=0.0, padding=4.0, flex=0.0):
        self.rect = Rect(0.0, 0.0, width, height)
        self.pref_w = float(width)
        self.pref_h = float(height)
        self.padding = float(padding)
        self.flex = float(flex)
        self.visible = True
        self.enabled = True
        self.hovered = False
        self.focused = False
        self.children = []

    def measure(self):
        return (self.pref_w, self.pref_h)

    def layout(self, rect):
        self.rect = rect

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_move":
            self.hovered = self.rect.contains(ev.x, ev.y)
        for ch in self.children:
            if ch.handle_event(ev):
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        for ch in self.children:
            ch.render(surface, theme, font)


class Label(Widget):
    def __init__(self, text, width=0.0, height=24.0, font_size=14.0):
        super().__init__(width if width > 0.0 else float(len(text) * 8 + 8), height)
        self.text = text
        self.font_size = float(font_size)

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        if font is not None:
            font.draw_text(surface, self.text, self.rect.x + 2.0,
                           self.rect.y + self.rect.h * 0.72, self.font_size, theme.text)
        else:
            # Minimal fallback bar indicator when no TTF font is attached
            w = min(self.rect.w - 4.0, float(len(self.text) * 6))
            if w > 0.0:
                surface.fill_rect(self.rect.x + 2.0, self.rect.y + self.rect.h * 0.45,
                                  w, 2.0, theme.text)


class Button(Widget):
    def __init__(self, label, on_click=None, width=96.0, height=28.0):
        super().__init__(width, height)
        self.label = label
        self.on_click = on_click
        self.pressed = False
        self.clicks = 0

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        inside = self.rect.contains(ev.x, ev.y)
        if ev.kind == "mouse_move":
            self.hovered = inside
            return False
        if ev.kind == "mouse_down" and inside:
            self.pressed = True
            return True
        if ev.kind == "mouse_up":
            was = self.pressed
            self.pressed = False
            if was and inside:
                self.clicks += 1
                if self.on_click is not None:
                    self.on_click()
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        bg = theme.active if self.pressed else (theme.hover if self.hovered else theme.panel)
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, bg)
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.border, 1.0)
        if font is not None:
            font.draw_text(surface, self.label, self.rect.x + 8.0,
                           self.rect.y + self.rect.h * 0.7, 13.0, theme.text)


class Checkbox(Widget):
    def __init__(self, label, checked=False, on_change=None):
        super().__init__(float(len(label) * 8 + 28), 22.0)
        self.label = label
        self.checked = bool(checked)
        self.on_change = on_change

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            self.checked = not self.checked
            if self.on_change is not None:
                self.on_change(self.checked)
            return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        bx = self.rect.x + 2.0
        by = self.rect.y + 3.0
        surface.fill_rect(bx, by, 16.0, 16.0, theme.accent if self.checked else theme.panel)
        surface.stroke_rect(bx, by, 16.0, 16.0, theme.border, 1.0)
        if font is not None:
            font.draw_text(surface, self.label, bx + 22.0, by + 13.0, 13.0, theme.text)


class Slider(Widget):
    def __init__(self, lo=0.0, hi=1.0, value=0.5, width=140.0, height=22.0, on_change=None):
        super().__init__(width, height)
        self.lo = float(lo)
        self.hi = float(hi)
        self.value = float(value)
        self.on_change = on_change
        self.dragging = False

    def _set_from_x(self, px):
        if self.rect.w <= 1.0:
            return
        t = (px - self.rect.x) / self.rect.w
        if t < 0.0:
            t = 0.0
        if t > 1.0:
            t = 1.0
        self.value = self.lo + (self.hi - self.lo) * t
        if self.on_change is not None:
            self.on_change(self.value)

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            self.dragging = True
            self._set_from_x(ev.x)
            return True
        if ev.kind == "mouse_move" and self.dragging:
            self._set_from_x(ev.x)
            return True
        if ev.kind == "mouse_up" and self.dragging:
            self.dragging = False
            return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        cy = self.rect.y + self.rect.h * 0.5
        surface.fill_rect(self.rect.x, cy - 2.0, self.rect.w, 4.0, theme.border)
        span = self.hi - self.lo
        frac = 0.0 if abs(span) < 1e-12 else (self.value - self.lo) / span
        frac = max(0.0, min(1.0, frac))
        fill_w = self.rect.w * frac
        surface.fill_rect(self.rect.x, cy - 2.0, fill_w, 4.0, theme.accent)
        surface.fill_rect(self.rect.x + fill_w - 5.0, cy - 7.0, 10.0, 14.0, theme.text)


class TextInput(Widget):
    def __init__(self, text="", width=180.0, height=26.0, placeholder=""):
        super().__init__(width, height)
        self.text = text
        self.placeholder = placeholder
        self.cursor = len(text)

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_down":
            self.focused = self.rect.contains(ev.x, ev.y)
            return self.focused
        if not self.focused:
            return False
        if ev.kind == "text" and len(ev.text) > 0:
            self.text = self.text[:self.cursor] + ev.text + self.text[self.cursor:]
            self.cursor += len(ev.text)
            return True
        if ev.kind == "key_down":
            if ev.key == "Backspace" and self.cursor > 0:
                self.text = self.text[:self.cursor - 1] + self.text[self.cursor:]
                self.cursor -= 1
                return True
            if ev.key == "Delete" and self.cursor < len(self.text):
                self.text = self.text[:self.cursor] + self.text[self.cursor + 1:]
                return True
            if ev.key == "Left" and self.cursor > 0:
                self.cursor -= 1
                return True
            if ev.key == "Right" and self.cursor < len(self.text):
                self.cursor += 1
                return True
            if ev.key == "Home":
                self.cursor = 0
                return True
            if ev.key == "End":
                self.cursor = len(self.text)
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.panel)
        bc = theme.accent if self.focused else theme.border
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, bc, 1.0)
        shown = self.text if len(self.text) > 0 else self.placeholder
        col = theme.text if len(self.text) > 0 else theme.muted
        if font is not None and len(shown) > 0:
            font.draw_text(surface, shown, self.rect.x + 6.0, self.rect.y + self.rect.h * 0.72, 13.0, col)


class ListView(Widget):
    def __init__(self, items=None, width=180.0, height=120.0, row_height=22.0, on_select=None):
        super().__init__(width, height)
        self.items = [] if items is None else list(items)
        self.row_height = float(row_height)
        self.selected = -1
        self.scroll_y = 0.0
        self.on_select = on_select

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "scroll" and self.rect.contains(ev.x, ev.y):
            max_scroll = max(0.0, float(len(self.items)) * self.row_height - self.rect.h)
            self.scroll_y = max(0.0, min(max_scroll, self.scroll_y - ev.delta * self.row_height))
            return True
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            idx = int((ev.y - self.rect.y + self.scroll_y) // self.row_height)
            if 0 <= idx < len(self.items):
                self.selected = idx
                if self.on_select is not None:
                    self.on_select(idx, self.items[idx])
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.panel)
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.border, 1.0)
        surface.set_clip(self.rect.x + 1.0, self.rect.y + 1.0, self.rect.w - 2.0, self.rect.h - 2.0)
        for i in range(len(self.items)):
            ry = self.rect.y + float(i) * self.row_height - self.scroll_y
            if ry + self.row_height < self.rect.y or ry > self.rect.y + self.rect.h:
                continue
            if i == self.selected:
                surface.fill_rect(self.rect.x + 1.0, ry, self.rect.w - 2.0, self.row_height, theme.accent)
            if font is not None:
                font.draw_text(surface, str(self.items[i]), self.rect.x + 6.0,
                               ry + self.row_height * 0.72, 13.0, theme.text)
        surface.reset_clip()


class TreeNode:
    def __init__(self, label, children=None, expanded=True):
        self.label = label
        self.children = [] if children is None else list(children)
        self.expanded = bool(expanded)


class TreeView(Widget):
    def __init__(self, roots=None, width=200.0, height=160.0, row_height=20.0):
        super().__init__(width, height)
        self.roots = [] if roots is None else list(roots)
        self.row_height = float(row_height)
        self.selected = None

    def visible_rows(self):
        out = []
        def _walk(nodes, depth):
            for nd in nodes:
                out.append((nd, depth))
                if nd.expanded and len(nd.children) > 0:
                    _walk(nd.children, depth + 1)
        _walk(self.roots, 0)
        return out

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            rows = self.visible_rows()
            idx = int((ev.y - self.rect.y) // self.row_height)
            if 0 <= idx < len(rows):
                nd, _ = rows[idx]
                self.selected = nd
                if len(nd.children) > 0:
                    nd.expanded = not nd.expanded
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.panel)
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.border, 1.0)
        rows = self.visible_rows()
        for i in range(len(rows)):
            nd, depth = rows[i]
            ry = self.rect.y + float(i) * self.row_height
            if ry >= self.rect.y + self.rect.h:
                break
            if nd is self.selected:
                surface.fill_rect(self.rect.x + 1.0, ry, self.rect.w - 2.0, self.row_height, theme.accent)
            if font is not None:
                prefix = ("v " if nd.expanded else "> ") if len(nd.children) > 0 else "  "
                font.draw_text(surface, prefix + nd.label, self.rect.x + 6.0 + float(depth * 14),
                               ry + self.row_height * 0.72, 13.0, theme.text)


class Tabs(Widget):
    def __init__(self, tabs=None, width=300.0, height=200.0, header_h=28.0):
        super().__init__(width, height)
        self.tabs = [] if tabs is None else list(tabs)  # list of (title, widget)
        self.header_h = float(header_h)
        self.active_index = 0

    def layout(self, rect):
        self.rect = rect
        body = Rect(rect.x, rect.y + self.header_h, rect.w, max(0.0, rect.h - self.header_h))
        for _, w in self.tabs:
            w.layout(body)

    def handle_event(self, ev):
        if not self.visible or not self.enabled or len(self.tabs) == 0:
            return False
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            if ev.y < self.rect.y + self.header_h:
                tw = self.rect.w / float(len(self.tabs))
                idx = int((ev.x - self.rect.x) // max(1.0, tw))
                if 0 <= idx < len(self.tabs):
                    self.active_index = idx
                    return True
        if 0 <= self.active_index < len(self.tabs):
            return self.tabs[self.active_index][1].handle_event(ev)
        return False

    def render(self, surface, theme, font=None):
        if not self.visible or len(self.tabs) == 0:
            return
        tw = self.rect.w / float(len(self.tabs))
        for i in range(len(self.tabs)):
            tx = self.rect.x + float(i) * tw
            bg = theme.accent if i == self.active_index else theme.panel
            surface.fill_rect(tx, self.rect.y, tw, self.header_h, bg)
            surface.stroke_rect(tx, self.rect.y, tw, self.header_h, theme.border, 1.0)
            if font is not None:
                font.draw_text(surface, self.tabs[i][0], tx + 8.0, self.rect.y + self.header_h * 0.7, 13.0, theme.text)
        if 0 <= self.active_index < len(self.tabs):
            self.tabs[self.active_index][1].render(surface, theme, font)


class MenuBar(Widget):
    def __init__(self, menus=None, width=400.0, height=24.0):
        super().__init__(width, height)
        self.menus = [] if menus is None else list(menus)  # list of (title, [(label, cb)])
        self.open_index = -1

    def handle_event(self, ev):
        if not self.visible or not self.enabled:
            return False
        if ev.kind == "mouse_down" and self.rect.contains(ev.x, ev.y):
            idx = int((ev.x - self.rect.x) // 72.0)
            if 0 <= idx < len(self.menus):
                self.open_index = -1 if self.open_index == idx else idx
                return True
        return False

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.panel)
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.border, 1.0)
        for i in range(len(self.menus)):
            mx = self.rect.x + float(i) * 72.0
            if i == self.open_index:
                surface.fill_rect(mx, self.rect.y, 72.0, self.rect.h, theme.accent)
            if font is not None:
                font.draw_text(surface, self.menus[i][0], mx + 8.0, self.rect.y + self.rect.h * 0.72, 13.0, theme.text)


class Dialog(Widget):
    def __init__(self, title, content=None, width=320.0, height=180.0):
        super().__init__(width, height)
        self.title = title
        self.content = content
        self.visible = False

    def open(self):
        self.visible = True

    def close(self):
        self.visible = False

    def layout(self, rect):
        self.rect = rect
        if self.content is not None:
            self.content.layout(Rect(rect.x + 8.0, rect.y + 32.0, max(0.0, rect.w - 16.0), max(0.0, rect.h - 40.0)))

    def handle_event(self, ev):
        if not self.visible:
            return False
        if self.content is not None and self.content.handle_event(ev):
            return True
        return self.rect.contains(ev.x, ev.y)

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.bg)
        surface.fill_rect(self.rect.x, self.rect.y, self.rect.w, 28.0, theme.accent)
        surface.stroke_rect(self.rect.x, self.rect.y, self.rect.w, self.rect.h, theme.border, 1.0)
        if font is not None:
            font.draw_text(surface, self.title, self.rect.x + 8.0, self.rect.y + 19.0, 14.0, theme.text)
        if self.content is not None:
            self.content.render(surface, theme, font)


class Row(Widget):
    def __init__(self, children=None, spacing=6.0, padding=4.0):
        super().__init__(padding=padding)
        self.children = [] if children is None else list(children)
        self.spacing = float(spacing)

    def layout(self, rect):
        self.rect = rect
        n = len(self.children)
        if n == 0:
            return
        avail_w = max(0.0, rect.w - 2.0 * self.padding - self.spacing * float(n - 1))
        avail_h = max(0.0, rect.h - 2.0 * self.padding)
        fixed_w = 0.0
        flex_sum = 0.0
        for ch in self.children:
            if ch.flex > 0.0:
                flex_sum += ch.flex
            else:
                cw, _ = ch.measure()
                fixed_w += cw
        rem = max(0.0, avail_w - fixed_w)
        x = rect.x + self.padding
        y = rect.y + self.padding
        for ch in self.children:
            cw, ch_h = ch.measure()
            w = (rem * ch.flex / flex_sum) if (ch.flex > 0.0 and flex_sum > 0.0) else cw
            h = avail_h if ch_h <= 0.0 else min(avail_h, ch_h)
            ch.layout(Rect(x, y, w, h))
            x += w + self.spacing


class Column(Widget):
    def __init__(self, children=None, spacing=6.0, padding=4.0):
        super().__init__(padding=padding)
        self.children = [] if children is None else list(children)
        self.spacing = float(spacing)

    def layout(self, rect):
        self.rect = rect
        n = len(self.children)
        if n == 0:
            return
        avail_w = max(0.0, rect.w - 2.0 * self.padding)
        avail_h = max(0.0, rect.h - 2.0 * self.padding - self.spacing * float(n - 1))
        fixed_h = 0.0
        flex_sum = 0.0
        for ch in self.children:
            if ch.flex > 0.0:
                flex_sum += ch.flex
            else:
                _, ch_h = ch.measure()
                fixed_h += ch_h
        rem = max(0.0, avail_h - fixed_h)
        x = rect.x + self.padding
        y = rect.y + self.padding
        for ch in self.children:
            cw, ch_h = ch.measure()
            h = (rem * ch.flex / flex_sum) if (ch.flex > 0.0 and flex_sum > 0.0) else ch_h
            w = avail_w if cw <= 0.0 else min(avail_w, cw)
            ch.layout(Rect(x, y, w, h))
            y += h + self.spacing


class Stack(Widget):
    def __init__(self, children=None):
        super().__init__()
        self.children = [] if children is None else list(children)

    def layout(self, rect):
        self.rect = rect
        for ch in self.children:
            ch.layout(rect)


class Grid(Widget):
    def __init__(self, cols, children=None, spacing=6.0, padding=4.0):
        super().__init__(padding=padding)
        self.cols = max(1, int(cols))
        self.children = [] if children is None else list(children)
        self.spacing = float(spacing)

    def layout(self, rect):
        self.rect = rect
        n = len(self.children)
        if n == 0:
            return
        rows = (n + self.cols - 1) // self.cols
        cw = max(0.0, (rect.w - 2.0 * self.padding - self.spacing * float(self.cols - 1)) / float(self.cols))
        ch = max(0.0, (rect.h - 2.0 * self.padding - self.spacing * float(rows - 1)) / float(rows))
        for i in range(n):
            r = i // self.cols
            c = i % self.cols
            x = rect.x + self.padding + float(c) * (cw + self.spacing)
            y = rect.y + self.padding + float(r) * (ch + self.spacing)
            self.children[i].layout(Rect(x, y, cw, ch))


class ScrollArea(Widget):
    def __init__(self, child, width=240.0, height=180.0):
        super().__init__(width, height)
        self.child = child
        self.children = [child]
        self.scroll_y = 0.0

    def layout(self, rect):
        self.rect = rect
        cw, ch = self.child.measure()
        self.child.layout(Rect(rect.x, rect.y - self.scroll_y, max(rect.w - 10.0, cw), max(rect.h, ch)))

    def handle_event(self, ev):
        if ev.kind == "scroll" and self.rect.contains(ev.x, ev.y):
            self.scroll_y = max(0.0, self.scroll_y - ev.delta * 20.0)
            self.layout(self.rect)
            return True
        return self.child.handle_event(ev)

    def render(self, surface, theme, font=None):
        if not self.visible:
            return
        surface.set_clip(self.rect.x, self.rect.y, self.rect.w, self.rect.h)
        self.child.render(surface, theme, font)
        surface.reset_clip()
        # Scrollbar track
        surface.fill_rect(self.rect.x + self.rect.w - 8.0, self.rect.y, 8.0, self.rect.h, theme.panel)


class ImGui:
    """Immediate-mode UI context over a `zython.gfx2d.Surface`."""

    def __init__(self, theme=None, font=None):
        self.theme = Theme.dark() if theme is None else theme
        self.font = font
        self.surface = None
        self.mouse_x = 0.0
        self.mouse_y = 0.0
        self.mouse_down = False
        self.mouse_clicked = False
        self.cursor_x = 8.0
        self.cursor_y = 8.0
        self.spacing = 6.0
        self._stack = []

    def begin_frame(self, surface, events):
        self.surface = surface
        self.mouse_clicked = False
        for ev in events:
            if ev.kind == "mouse_move":
                self.mouse_x = ev.x
                self.mouse_y = ev.y
            elif ev.kind == "mouse_down":
                self.mouse_x = ev.x
                self.mouse_y = ev.y
                self.mouse_down = True
            elif ev.kind == "mouse_up":
                self.mouse_x = ev.x
                self.mouse_y = ev.y
                if self.mouse_down:
                    self.mouse_clicked = True
                self.mouse_down = False
        self.cursor_x = 8.0
        self.cursor_y = 8.0
        self._stack = []

    def _alloc_rect(self, w, h):
        r = Rect(self.cursor_x, self.cursor_y, w, h)
        if len(self._stack) > 0 and self._stack[len(self._stack) - 1][0] == "row":
            self.cursor_x += w + self.spacing
            st = self._stack[len(self._stack) - 1]
            if h > st[2]:
                self._stack[len(self._stack) - 1] = ("row", st[1], h)
        else:
            self.cursor_y += h + self.spacing
        return r

    def begin_row(self):
        self._stack.append(("row", self.cursor_x, 0.0))

    def end_row(self):
        if len(self._stack) > 0:
            _, start_x, max_h = self._stack.pop()
            self.cursor_x = start_x
            self.cursor_y += max_h + self.spacing

    def label(self, text, width=160.0, height=20.0):
        r = self._alloc_rect(width, height)
        if self.font is not None:
            self.font.draw_text(self.surface, text, r.x, r.y + height * 0.72, 13.0, self.theme.text)

    def button(self, text, width=96.0, height=26.0):
        r = self._alloc_rect(width, height)
        hot = r.contains(self.mouse_x, self.mouse_y)
        clicked = hot and self.mouse_clicked
        bg = self.theme.active if (hot and self.mouse_down) else (self.theme.hover if hot else self.theme.panel)
        self.surface.fill_rect(r.x, r.y, r.w, r.h, bg)
        self.surface.stroke_rect(r.x, r.y, r.w, r.h, self.theme.border, 1.0)
        if self.font is not None:
            self.font.draw_text(self.surface, text, r.x + 8.0, r.y + height * 0.7, 13.0, self.theme.text)
        return clicked

    def checkbox(self, text, checked):
        r = self._alloc_rect(float(len(text) * 8 + 28), 22.0)
        val = bool(checked)
        if r.contains(self.mouse_x, self.mouse_y) and self.mouse_clicked:
            val = not val
        self.surface.fill_rect(r.x, r.y + 3.0, 16.0, 16.0, self.theme.accent if val else self.theme.panel)
        self.surface.stroke_rect(r.x, r.y + 3.0, 16.0, 16.0, self.theme.border, 1.0)
        if self.font is not None:
            self.font.draw_text(self.surface, text, r.x + 22.0, r.y + 15.0, 13.0, self.theme.text)
        return val

    def slider(self, lo, hi, value, width=140.0):
        r = self._alloc_rect(width, 22.0)
        v = float(value)
        if r.contains(self.mouse_x, self.mouse_y) and (self.mouse_down or self.mouse_clicked):
            t = max(0.0, min(1.0, (self.mouse_x - r.x) / max(1.0, r.w)))
            v = float(lo) + (float(hi) - float(lo)) * t
        cy = r.y + r.h * 0.5
        self.surface.fill_rect(r.x, cy - 2.0, r.w, 4.0, self.theme.border)
        frac = 0.0 if abs(hi - lo) < 1e-12 else max(0.0, min(1.0, (v - lo) / (hi - lo)))
        self.surface.fill_rect(r.x, cy - 2.0, r.w * frac, 4.0, self.theme.accent)
        return v

    def end_frame(self):
        self.surface = None
