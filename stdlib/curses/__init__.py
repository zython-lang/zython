"""curses — zero-terminfo VT100/ANSI terminal screen handling.

Provides a portable subset of Python's `curses` module built directly on
VT100/ANSI escape sequences (no ncurses/terminfo database required), plus a
buffer-backed rendering mode so applications and tests can run headlessly.
"""

import os
import sys


class error(Exception):
    """Exception raised when a curses operation fails."""
    pass


# Attributes (bitmask compatible with standard curses conventions)
A_NORMAL = 0
A_STANDOUT = 1 << 8
A_UNDERLINE = 1 << 9
A_REVERSE = 1 << 10
A_BLINK = 1 << 11
A_DIM = 1 << 12
A_BOLD = 1 << 13
A_PROTECT = 1 << 14
A_INVIS = 1 << 15
A_ALTCHARSET = 1 << 16
A_ITALIC = 1 << 17
A_COLOR = 0xFF << 18

# Standard ANSI 8 colors
COLOR_BLACK = 0
COLOR_RED = 1
COLOR_GREEN = 2
COLOR_YELLOW = 3
COLOR_BLUE = 4
COLOR_MAGENTA = 5
COLOR_CYAN = 6
COLOR_WHITE = 7

# Special key codes
ERR = -1
OK = 0
KEY_DOWN = 258
KEY_UP = 259
KEY_LEFT = 260
KEY_RIGHT = 261
KEY_HOME = 262
KEY_BACKSPACE = 263
KEY_F0 = 264
KEY_F1 = 265
KEY_F2 = 266
KEY_F3 = 267
KEY_F4 = 268
KEY_F5 = 269
KEY_F6 = 270
KEY_F7 = 271
KEY_F8 = 272
KEY_F9 = 273
KEY_F10 = 274
KEY_F11 = 275
KEY_F12 = 276
KEY_DC = 330
KEY_IC = 331
KEY_NPAGE = 338
KEY_PPAGE = 339
KEY_ENTER = 343
KEY_END = 360
KEY_RESIZE = 410
KEY_MOUSE = 409

# Alternate character set box-drawing characters (Unicode)
ACS_ULCORNER = "┌"
ACS_LLCORNER = "└"
ACS_URCORNER = "┐"
ACS_LRCORNER = "┘"
ACS_HLINE = "─"
ACS_VLINE = "│"
ACS_LTEE = "├"
ACS_RTEE = "┤"
ACS_BTEE = "┴"
ACS_TTEE = "┬"
ACS_PLUS = "┼"

LINES = 24
COLS = 80
COLORS = 256
COLOR_PAIRS = 256


class _State:
    def __init__(self):
        self.active = False
        self.stdscr = None
        self.stream = None
        self.input_queue = []
        self.echo_on = True
        self.cbreak_on = False
        self.raw_on = False
        self.cursor_vis = 1
        self.colors_started = False
        self.default_colors = False
        self.pairs = {}
        self.pairs[0] = (COLOR_WHITE, COLOR_BLACK)
        self.front_ch = []
        self.front_attr = []
        self.lines = 24
        self.cols = 80
        self.output_chunks = []


_st = _State()


def _detect_size():
    cols = 80
    lines = 24
    try:
        c = os.getenv("COLUMNS", "")
        if c != "":
            v = int(c)
            if v > 0:
                cols = v
    except Exception:
        pass
    try:
        r = os.getenv("LINES", "")
        if r != "":
            v = int(r)
            if v > 0:
                lines = v
    except Exception:
        pass
    try:
        import shutil
        sz = shutil.get_terminal_size((cols, lines))
        if sz.columns > 0:
            cols = sz.columns
        if sz.lines > 0:
            lines = sz.lines
    except Exception:
        pass
    return lines, cols


def _write_ansi(seq):
    if _st.stream is not None:
        _st.stream.write(seq)
    else:
        _st.output_chunks.append(seq)
        try:
            sys.stdout.write(seq)
        except Exception:
            pass


def _flush_ansi():
    if _st.stream is not None:
        try:
            _st.stream.flush()
        except Exception:
            pass
    else:
        try:
            sys.stdout.flush()
        except Exception:
            pass


def _attr_to_sgr(attr):
    codes = ["0"]
    if attr & A_BOLD:
        codes.append("1")
    if attr & A_DIM:
        codes.append("2")
    if attr & A_ITALIC:
        codes.append("3")
    if attr & A_UNDERLINE:
        codes.append("4")
    if attr & A_BLINK:
        codes.append("5")
    if (attr & A_REVERSE) or (attr & A_STANDOUT):
        codes.append("7")
    if attr & A_INVIS:
        codes.append("8")
    pair_num = (attr >> 18) & 0xFF
    if pair_num > 0 and pair_num in _st.pairs:
        fg, bg = _st.pairs[pair_num]
        if fg >= 0:
            if fg < 8:
                codes.append(str(30 + fg))
            else:
                codes.append("38;5;" + str(fg))
        if bg >= 0:
            if bg < 8:
                codes.append(str(40 + bg))
            else:
                codes.append("48;5;" + str(bg))
    return "\x1b[" + ";".join(codes) + "m"


def _reset_front(lines, cols):
    n = lines * cols
    _st.front_ch = [""] * n
    _st.front_attr = [-1] * n


def color_pair(pair_number):
    if pair_number < 0 or pair_number >= COLOR_PAIRS:
        raise error("color pair out of range")
    return (pair_number & 0xFF) << 18


def pair_number(attr):
    return (attr >> 18) & 0xFF


def start_color():
    _st.colors_started = True
    _st.pairs[0] = (COLOR_WHITE, COLOR_BLACK)


def has_colors():
    term = os.getenv("TERM", "")
    return term != "dumb"


def can_change_color():
    return has_colors()


def use_default_colors():
    _st.default_colors = True
    _st.pairs[0] = (-1, -1)


def init_pair(pair_number, fg, bg):
    if pair_number <= 0 or pair_number >= COLOR_PAIRS:
        raise error("init_pair() pair_number out of range")
    _st.pairs[pair_number] = (fg, bg)


def pair_content(pair_number):
    if pair_number < 0 or pair_number >= COLOR_PAIRS:
        raise error("pair_content() out of range")
    if pair_number in _st.pairs:
        return _st.pairs[pair_number]
    return (COLOR_WHITE, COLOR_BLACK)


def curs_set(visibility):
    if visibility < 0 or visibility > 2:
        raise error("curs_set() expects 0, 1, or 2")
    prev = _st.cursor_vis
    _st.cursor_vis = visibility
    if _st.active:
        _write_ansi("\x1b[?25l" if visibility == 0 else "\x1b[?25h")
    return prev


def echo():
    _st.echo_on = True


def noecho():
    _st.echo_on = False


def cbreak():
    _st.cbreak_on = True


def nocbreak():
    _st.cbreak_on = False


def raw():
    _st.raw_on = True


def noraw():
    _st.raw_on = False


def beep():
    if _st.active:
        _write_ansi("\x07")


def flash():
    if _st.active:
        _write_ansi("\x1b[?5h\x1b[?5l")


def isendwin():
    return not _st.active


def update_lines_cols():
    global LINES, COLS
    lines, cols = _detect_size()
    LINES = lines
    COLS = cols
    _st.lines = lines
    _st.cols = cols


def resizeterm(nlines, ncols):
    global LINES, COLS
    if nlines <= 0 or ncols <= 0:
        raise error("invalid terminal size")
    LINES = nlines
    COLS = ncols
    _st.lines = nlines
    _st.cols = ncols
    _reset_front(nlines, ncols)
    if _st.stdscr is not None:
        _st.stdscr.resize(nlines, ncols)


def ungetch(ch):
    if isinstance(ch, str) and len(ch) > 0:
        _st.input_queue.insert(0, ord(ch[0]))
    else:
        _st.input_queue.insert(0, int(ch))


def _decode_escape_seq(seq):
    table = {
        "\x1b[A": KEY_UP,
        "\x1b[B": KEY_DOWN,
        "\x1b[C": KEY_RIGHT,
        "\x1b[D": KEY_LEFT,
        "\x1b[H": KEY_HOME,
        "\x1b[F": KEY_END,
        "\x1b[1~": KEY_HOME,
        "\x1b[2~": KEY_IC,
        "\x1b[3~": KEY_DC,
        "\x1b[4~": KEY_END,
        "\x1b[5~": KEY_PPAGE,
        "\x1b[6~": KEY_NPAGE,
        "\x1bOP": KEY_F1,
        "\x1bOQ": KEY_F2,
        "\x1bOR": KEY_F3,
        "\x1bOS": KEY_F4,
        "\x1b[15~": KEY_F5,
        "\x1b[17~": KEY_F6,
        "\x1b[18~": KEY_F7,
        "\x1b[19~": KEY_F8,
        "\x1b[20~": KEY_F9,
        "\x1b[21~": KEY_F10,
        "\x1b[23~": KEY_F11,
        "\x1b[24~": KEY_F12,
    }
    if seq in table:
        return table[seq]
    return -1


class Window:
    """A curses character-cell window backed by a cell grid."""

    def __init__(self, nlines, ncols, begin_y=0, begin_x=0, parent=None):
        if nlines <= 0 or ncols <= 0:
            raise error("window dimensions must be positive")
        self._h = nlines
        self._w = ncols
        self._by = begin_y
        self._bx = begin_x
        self._parent = parent
        self._cy = 0
        self._cx = 0
        self._attr = A_NORMAL
        self._bkgd_ch = " "
        self._bkgd_attr = A_NORMAL
        self._keypad = False
        self._nodelay = False
        self._timeout = -1
        self._scrollok = False
        self._dirty = True
        n = nlines * ncols
        self._ch = [" "] * n
        self._at = [A_NORMAL] * n

    def getmaxyx(self):
        return (self._h, self._w)

    def getyx(self):
        return (self._cy, self._cx)

    def getbegyx(self):
        return (self._by, self._bx)

    def resize(self, nlines, ncols):
        if nlines <= 0 or ncols <= 0:
            raise error("invalid resize")
        new_ch = [self._bkgd_ch] * (nlines * ncols)
        new_at = [self._bkgd_attr] * (nlines * ncols)
        mh = min(self._h, nlines)
        mw = min(self._w, ncols)
        for y in range(mh):
            for x in range(mw):
                new_ch[y * ncols + x] = self._ch[y * self._w + x]
                new_at[y * ncols + x] = self._at[y * self._w + x]
        self._h = nlines
        self._w = ncols
        self._ch = new_ch
        self._at = new_at
        if self._cy >= nlines:
            self._cy = nlines - 1
        if self._cx >= ncols:
            self._cx = ncols - 1
        self._dirty = True

    def move(self, y, x):
        if y < 0 or y >= self._h or x < 0 or x >= self._w:
            raise error("move() returned ERR")
        self._cy = y
        self._cx = x

    def bkgd(self, ch, attr=A_NORMAL):
        c = chr(ch) if isinstance(ch, int) else (ch[0] if len(ch) > 0 else " ")
        self._bkgd_ch = c
        self._bkgd_attr = attr
        for i in range(len(self._ch)):
            if self._ch[i] == " ":
                self._ch[i] = c
            self._at[i] = self._at[i] | attr
        self._dirty = True

    def attron(self, attr):
        self._attr = self._attr | attr

    def attroff(self, attr):
        self._attr = self._attr & (~attr)

    def attrset(self, attr):
        self._attr = attr

    def keypad(self, flag):
        self._keypad = bool(flag)

    def nodelay(self, flag):
        self._nodelay = bool(flag)

    def timeout(self, delay):
        self._timeout = int(delay)

    def scrollok(self, flag):
        self._scrollok = bool(flag)

    def scroll(self, lines=1):
        if lines == 0:
            return
        if lines > 0:
            shift = min(lines, self._h)
            for y in range(self._h - shift):
                src_off = (y + shift) * self._w
                dst_off = y * self._w
                for x in range(self._w):
                    self._ch[dst_off + x] = self._ch[src_off + x]
                    self._at[dst_off + x] = self._at[src_off + x]
            for y in range(self._h - shift, self._h):
                off = y * self._w
                for x in range(self._w):
                    self._ch[off + x] = self._bkgd_ch
                    self._at[off + x] = self._bkgd_attr
        else:
            shift = min(-lines, self._h)
            y = self._h - 1
            while y >= shift:
                src_off = (y - shift) * self._w
                dst_off = y * self._w
                for x in range(self._w):
                    self._ch[dst_off + x] = self._ch[src_off + x]
                    self._at[dst_off + x] = self._at[src_off + x]
                y -= 1
            for y in range(shift):
                off = y * self._w
                for x in range(self._w):
                    self._ch[off + x] = self._bkgd_ch
                    self._at[off + x] = self._bkgd_attr
        self._dirty = True

    def erase(self):
        for i in range(len(self._ch)):
            self._ch[i] = self._bkgd_ch
            self._at[i] = self._bkgd_attr
        self._cy = 0
        self._cx = 0
        self._dirty = True

    def clear(self):
        self.erase()
        if self is _st.stdscr:
            _reset_front(_st.lines, _st.cols)

    def clrtoeol(self):
        off = self._cy * self._w
        for x in range(self._cx, self._w):
            self._ch[off + x] = self._bkgd_ch
            self._at[off + x] = self._bkgd_attr
        self._dirty = True

    def clrtobot(self):
        self.clrtoeol()
        for y in range(self._cy + 1, self._h):
            off = y * self._w
            for x in range(self._w):
                self._ch[off + x] = self._bkgd_ch
                self._at[off + x] = self._bkgd_attr
        self._dirty = True

    def _put_char(self, ch, attr):
        if ch == "\n":
            self.clrtoeol()
            self._cx = 0
            if self._cy + 1 < self._h:
                self._cy += 1
            elif self._scrollok:
                self.scroll(1)
            return
        if ch == "\r":
            self._cx = 0
            return
        if ch == "\t":
            nxt = ((self._cx // 8) + 1) * 8
            while self._cx < nxt and self._cx < self._w:
                self._put_char(" ", attr)
            return
        if self._cy < 0 or self._cy >= self._h or self._cx < 0 or self._cx >= self._w:
            return
        idx = self._cy * self._w + self._cx
        self._ch[idx] = ch
        self._at[idx] = attr
        self._dirty = True
        self._cx += 1
        if self._cx >= self._w:
            self._cx = 0
            if self._cy + 1 < self._h:
                self._cy += 1
            elif self._scrollok:
                self.scroll(1)
            else:
                self._cx = self._w - 1

    def addch(self, *args):
        n = len(args)
        if n == 1:
            ch = args[0]
            attr = self._attr
        elif n == 2:
            ch = args[0]
            attr = args[1]
        elif n == 3:
            self.move(args[0], args[1])
            ch = args[2]
            attr = self._attr
        elif n == 4:
            self.move(args[0], args[1])
            ch = args[2]
            attr = args[3]
        else:
            raise TypeError("addch() takes 1 to 4 arguments")
        c = chr(ch) if isinstance(ch, int) else (ch[0] if len(ch) > 0 else " ")
        self._put_char(c, attr)

    def addstr(self, *args):
        n = len(args)
        if n == 1:
            s = str(args[0])
            attr = self._attr
        elif n == 2:
            s = str(args[0])
            attr = args[1]
        elif n == 3:
            self.move(args[0], args[1])
            s = str(args[2])
            attr = self._attr
        elif n == 4:
            self.move(args[0], args[1])
            s = str(args[2])
            attr = args[3]
        else:
            raise TypeError("addstr() takes 1 to 4 arguments")
        for c in s:
            self._put_char(c, attr)

    def addnstr(self, *args):
        n = len(args)
        if n == 2:
            s = str(args[0])[:int(args[1])]
            attr = self._attr
        elif n == 3:
            s = str(args[0])[:int(args[1])]
            attr = args[2]
        elif n == 4:
            self.move(args[0], args[1])
            s = str(args[2])[:int(args[3])]
            attr = self._attr
        elif n == 5:
            self.move(args[0], args[1])
            s = str(args[2])[:int(args[3])]
            attr = args[4]
        else:
            raise TypeError("addnstr() takes 2 to 5 arguments")
        for c in s:
            self._put_char(c, attr)

    def hline(self, y, x, ch, n):
        c = chr(ch) if isinstance(ch, int) else ch[0]
        for i in range(n):
            if 0 <= y < self._h and 0 <= x + i < self._w:
                idx = y * self._w + (x + i)
                self._ch[idx] = c
                self._at[idx] = self._attr
        self._dirty = True

    def vline(self, y, x, ch, n):
        c = chr(ch) if isinstance(ch, int) else ch[0]
        for i in range(n):
            if 0 <= y + i < self._h and 0 <= x < self._w:
                idx = (y + i) * self._w + x
                self._ch[idx] = c
                self._at[idx] = self._attr
        self._dirty = True

    def border(self, ls=ACS_VLINE, rs=ACS_VLINE, ts=ACS_HLINE, bs=ACS_HLINE,
               tl=ACS_ULCORNER, tr=ACS_URCORNER, bl=ACS_LLCORNER, br=ACS_LRCORNER):
        def _c(v, default):
            if v == 0:
                return default
            if isinstance(v, int):
                return chr(v)
            return v[0] if len(v) > 0 else default
        ls_c = _c(ls, ACS_VLINE)
        rs_c = _c(rs, ACS_VLINE)
        ts_c = _c(ts, ACS_HLINE)
        bs_c = _c(bs, ACS_HLINE)
        tl_c = _c(tl, ACS_ULCORNER)
        tr_c = _c(tr, ACS_URCORNER)
        bl_c = _c(bl, ACS_LLCORNER)
        br_c = _c(br, ACS_LRCORNER)
        if self._h >= 2 and self._w >= 2:
            self.hline(0, 1, ts_c, self._w - 2)
            self.hline(self._h - 1, 1, bs_c, self._w - 2)
            self.vline(1, 0, ls_c, self._h - 2)
            self.vline(1, self._w - 1, rs_c, self._h - 2)
            self._ch[0] = tl_c
            self._at[0] = self._attr
            self._ch[self._w - 1] = tr_c
            self._at[self._w - 1] = self._attr
            self._ch[(self._h - 1) * self._w] = bl_c
            self._at[(self._h - 1) * self._w] = self._attr
            self._ch[(self._h - 1) * self._w + self._w - 1] = br_c
            self._at[(self._h - 1) * self._w + self._w - 1] = self._attr
            self._dirty = True

    def box(self, vertch=0, horch=0):
        self.border(vertch, vertch, horch, horch)

    def inch(self, y=None, x=None):
        yy = self._cy if y is None else y
        xx = self._cx if x is None else x
        if yy < 0 or yy >= self._h or xx < 0 or xx >= self._w:
            return 0
        idx = yy * self._w + xx
        return ord(self._ch[idx]) | self._at[idx]

    def instr(self, y, x, n=-1):
        if y < 0 or y >= self._h or x < 0 or x >= self._w:
            return b""
        end = self._w if n < 0 else min(self._w, x + n)
        chars = []
        off = y * self._w
        for xx in range(x, end):
            chars.append(self._ch[off + xx])
        return "".join(chars).encode("utf-8")

    def subwin(self, nlines, ncols, begin_y, begin_x):
        return Window(nlines, ncols, begin_y, begin_x, parent=self)

    def derwin(self, nlines, ncols, begin_y, begin_x):
        return Window(nlines, ncols, self._by + begin_y, self._bx + begin_x, parent=self)

    def noutrefresh(self):
        if not _st.active:
            return
        buf = []
        cur_attr = -1
        last_y = -1
        last_x = -1
        for y in range(self._h):
            sy = self._by + y
            if sy < 0 or sy >= _st.lines:
                continue
            for x in range(self._w):
                sx = self._bx + x
                if sx < 0 or sx >= _st.cols:
                    continue
                idx = y * self._w + x
                fidx = sy * _st.cols + sx
                ch = self._ch[idx]
                at = self._at[idx]
                if _st.front_ch[fidx] == ch and _st.front_attr[fidx] == at:
                    continue
                _st.front_ch[fidx] = ch
                _st.front_attr[fidx] = at
                if sy != last_y or sx != last_x:
                    buf.append("\x1b[" + str(sy + 1) + ";" + str(sx + 1) + "H")
                if at != cur_attr:
                    buf.append(_attr_to_sgr(at))
                    cur_attr = at
                buf.append(ch)
                last_y = sy
                last_x = sx + 1
        if cur_attr != -1:
            buf.append("\x1b[0m")
        cy = min(_st.lines - 1, max(0, self._by + self._cy))
        cx = min(_st.cols - 1, max(0, self._bx + self._cx))
        buf.append("\x1b[" + str(cy + 1) + ";" + str(cx + 1) + "H")
        self._dirty = False
        if len(buf) > 0:
            _write_ansi("".join(buf))

    def refresh(self):
        self.noutrefresh()
        doupdate()

    def getch(self):
        if len(_st.input_queue) > 0:
            return _st.input_queue.pop(0)
        if self._nodelay or self._timeout == 0:
            return ERR
        try:
            s = sys.stdin.read(1)
            if len(s) == 0:
                return ERR
            code = ord(s[0])
            if code == 27 and self._keypad:
                # Try to parse standard ANSI CSI/SS3 sequence from queued input
                seq = "\x1b"
                c1 = sys.stdin.read(1)
                if len(c1) > 0:
                    seq = seq + c1
                    if c1 == "[" or c1 == "O":
                        c2 = sys.stdin.read(1)
                        if len(c2) > 0:
                            seq = seq + c2
                            if c2 >= "0" and c2 <= "9":
                                c3 = sys.stdin.read(1)
                                if len(c3) > 0:
                                    seq = seq + c3
                                    if c3 >= "0" and c3 <= "9":
                                        c4 = sys.stdin.read(1)
                                        if len(c4) > 0:
                                            seq = seq + c4
                    k = _decode_escape_seq(seq)
                    if k != -1:
                        return k
            return code
        except Exception:
            return ERR

    def getkey(self):
        c = self.getch()
        if c == ERR:
            raise error("no input")
        if c == KEY_UP:
            return "KEY_UP"
        if c == KEY_DOWN:
            return "KEY_DOWN"
        if c == KEY_LEFT:
            return "KEY_LEFT"
        if c == KEY_RIGHT:
            return "KEY_RIGHT"
        if c == KEY_ENTER:
            return "KEY_ENTER"
        if c == KEY_BACKSPACE:
            return "KEY_BACKSPACE"
        if c == KEY_RESIZE:
            return "KEY_RESIZE"
        if 0 <= c <= 0x10FFFF:
            return chr(c)
        return "KEY_" + str(c)

    def render_lines(self):
        """Return the window's current contents as a list of row strings."""
        out = []
        for y in range(self._h):
            off = y * self._w
            out.append("".join(self._ch[off:off + self._w]))
        return out


def doupdate():
    if _st.active:
        _flush_ansi()


def newwin(nlines, ncols, begin_y=0, begin_x=0):
    return Window(nlines, ncols, begin_y, begin_x)


def initscr(stream=None, lines=0, cols=0):
    global LINES, COLS
    if lines > 0 and cols > 0:
        l, c = lines, cols
    else:
        l, c = _detect_size()
    LINES = l
    COLS = c
    _st.lines = l
    _st.cols = c
    _st.stream = stream
    _st.active = True
    _st.output_chunks = []
    _reset_front(l, c)
    _st.stdscr = Window(l, c, 0, 0)
    # Enter alternate screen buffer and clear.
    _write_ansi("\x1b[?1049h\x1b[2J\x1b[H")
    _flush_ansi()
    return _st.stdscr


def endwin():
    if not _st.active:
        return
    _write_ansi("\x1b[0m\x1b[?25h\x1b[?1049l")
    _flush_ansi()
    _st.active = False
    _st.echo_on = True
    _st.cbreak_on = False
    _st.raw_on = False


def wrapper(func, *args, **kwargs):
    stdscr = initscr()
    try:
        noecho()
        cbreak()
        stdscr.keypad(True)
        try:
            start_color()
        except Exception:
            pass
        return func(stdscr, *args, **kwargs)
    finally:
        if stdscr is not None:
            stdscr.keypad(False)
        echo()
        nocbreak()
        endwin()
