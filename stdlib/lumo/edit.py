"""
lumo.edit — a real text field.

Keys arrive and text arrives, but that is raw material: a real field needs a
cursor, selection, shortcuts and a clipboard, and all of that is logic, not
drawing. It lives here so no application has to write it again.

    field = Field()
    field.insert("hello")
    field.key_event(k, text, True, mods)
    field.html(True)            # the text with selection and cursor marked

Positions are **character indices**, not byte offsets: moving the cursor over
an accent or an emoji never splits the UTF-8 in half.

Drawing belongs to the CSS: `.sel` for the selection and `.caret` for the bar,
so the look and the blinking are declared as on the web, not computed here.

The clipboard is injected (`clipboard`) instead of imported from `sdl`, so this
module does not depend on the runtime and can be tested on its own.
"""


K_BACKSPACE = 8
K_TAB = 9
K_ENTER = 13
K_ESCAPE = 27
K_DELETE = 127
K_RIGHT = 1073741903
K_LEFT = 1073741904
K_DOWN = 1073741905
K_UP = 1073741906
K_HOME = 1073741898
K_END = 1073741901

# Kinds of edit, to group the undo history.
EDIT_NONE = 0
EDIT_TYPING = 1
EDIT_DELETING = 2

UNDO_MAX = 200


def characters(s):
    """Splits a string into characters, not bytes."""
    out = []
    i = 0
    while i < len(s):
        out.append(s[i])
        i = i + 1
    return out


def escape_html(s):
    """Escapes what would break the HTML if the user typed it.

    The pieces are joined at the end: appending character by character would
    make a new string per iteration, and this runs over everything written in
    a field each time it is redrawn.
    """
    parts = []
    i = 0
    while i < len(s):
        ch = s[i]
        if ch == "<":
            parts.append("&lt;")
        elif ch == ">":
            parts.append("&gt;")
        elif ch == "&":
            parts.append("&amp;")
        else:
            parts.append(ch)
        i = i + 1
    return "".join(parts)


class Snapshot:
    """A state of the field, for the undo history."""

    def __init__(self, text, caret, anchor):
        self.text = text
        self.caret = caret
        self.anchor = anchor


class Clipboard:
    """The clipboard. In a running application SDL backs it; the default is an
    in-memory one, which is what lets the module be tested."""

    def __init__(self):
        self.data = ""

    def get(self):
        return self.data

    def set(self, t):
        self.data = t
        return True


class Field:
    """An editable text field: content, cursor and selection."""

    def __init__(self, secret=False, max=0):
        self.chars: list[str] = []   # the content, character by character
        self.caret = 0      # where the cursor is (0..len)
        self.anchor = 0     # the other end of the selection
        self.secret = secret
        self.max = max      # character limit, 0 = no limit
        # History. Consecutive key presses are grouped into one step, as any
        # editor does: undoing letter by letter is not what anyone wants. A
        # word boundary, a deletion or moving the cursor closes the group.
        self.past: list[Snapshot] = []
        self.future: list[Snapshot] = []
        self.group = EDIT_NONE
        self.clipboard = Clipboard()

    # ── history ──────────────────────────────────────────
    def snapshot(self):
        return Snapshot(self.text(), self.caret, self.anchor)

    def restore(self, s):
        self.chars = characters(s.text)
        self.caret = s.caret if s.caret <= len(self.chars) else len(self.chars)
        self.anchor = s.anchor if s.anchor <= len(self.chars) else len(self.chars)

    def remember(self, kind):
        """Records the state before an edit, grouping it with the previous one."""
        self.future = []
        if kind != EDIT_NONE and kind == self.group and len(self.past) > 0:
            return
        self.past.append(self.snapshot())
        if len(self.past) > UNDO_MAX:
            trimmed = []
            i = len(self.past) - UNDO_MAX
            while i < len(self.past):
                trimmed.append(self.past[i])
                i = i + 1
            self.past = trimmed
        self.group = kind

    def break_group(self):
        """Closes the group: the next edit starts a new step."""
        self.group = EDIT_NONE

    def can_undo(self):
        return len(self.past) > 0

    def can_redo(self):
        return len(self.future) > 0

    def undo(self):
        if len(self.past) == 0:
            return False
        self.future.append(self.snapshot())
        s = self.past.pop()
        self.restore(s)
        self.group = EDIT_NONE
        return True

    def redo(self):
        if len(self.future) == 0:
            return False
        self.past.append(self.snapshot())
        s = self.future.pop()
        self.restore(s)
        self.group = EDIT_NONE
        return True

    # ── content ──────────────────────────────────────────
    def text(self):
        return "".join(self.chars)

    def set_text(self, s):
        """Replaces the content. A programmatic change: it clears the history,
        because there is no user edit to go back to."""
        self.chars = characters(s)
        self.caret = len(self.chars)
        self.anchor = self.caret
        self.past = []
        self.future = []
        self.group = EDIT_NONE

    def is_empty(self):
        return len(self.chars) == 0

    def length(self):
        return len(self.chars)

    # ── selection ────────────────────────────────────────
    def has_selection(self):
        return self.caret != self.anchor

    def sel_from(self):
        return self.caret if self.caret < self.anchor else self.anchor

    def sel_to(self):
        return self.anchor if self.caret < self.anchor else self.caret

    def selection(self):
        parts = []
        i = self.sel_from()
        b = self.sel_to()
        while i < b:
            parts.append(self.chars[i])
            i = i + 1
        return "".join(parts)

    def select_all(self):
        self.anchor = 0
        self.caret = len(self.chars)

    def delete_selection(self):
        """Deletes the selection, recorded as a single undo step."""
        if not self.has_selection():
            return False
        self.remember(EDIT_NONE)
        return self.delete_selection_raw()

    def delete_selection_raw(self):
        """The same, without touching the history: for callers that recorded their own."""
        if not self.has_selection():
            return False
        a = self.sel_from()
        b = self.sel_to()
        new_ = []
        i = 0
        while i < len(self.chars):
            if i < a or i >= b:
                new_.append(self.chars[i])
            i = i + 1
        self.chars = new_
        self.caret = a
        self.anchor = a
        return True

    # ── editing ──────────────────────────────────────────
    def insert(self, s):
        # A space or a newline closes the group, so undo goes word by word,
        # the granularity everyone expects.
        kind = EDIT_TYPING
        cs = characters(s)
        if _find(s, " ") >= 0 or _find(s, "\n") >= 0 or len(cs) > 1:
            kind = EDIT_NONE
        self.remember(kind)
        self.delete_selection_raw()
        i = 0
        while i < len(cs):
            if self.max > 0 and len(self.chars) >= self.max:
                break
            self.chars.insert(self.caret, cs[i])
            self.caret = self.caret + 1
            i = i + 1
        self.anchor = self.caret

    def backspace(self):
        self.remember(EDIT_DELETING)
        if self.delete_selection_raw():
            return
        if self.caret > 0:
            self.chars.pop(self.caret - 1)
            self.caret = self.caret - 1
            self.anchor = self.caret

    def delete_forward(self):
        self.remember(EDIT_DELETING)
        if self.delete_selection_raw():
            return
        if self.caret < len(self.chars):
            self.chars.pop(self.caret)

    def move_caret(self, a, extend):
        d = a
        if d < 0:
            d = 0
        if d > len(self.chars):
            d = len(self.chars)
        self.caret = d
        if not extend:
            self.anchor = d
        self.break_group()

    # ── keys ─────────────────────────────────────────────
    def key_event(self, key, text, down, mods):
        """Handles a key event. Returns True if something changed.

        It takes the fields of a `KeyEv` rather than the whole structure, so
        this module does not depend on the runtime and can be tested alone.

        It follows the shortcuts everyone expects: arrows with and without
        Shift to select, Ctrl+arrow by word, Home/End, Ctrl+A/C/X/V/Z/Y.
        """
        if not down:
            return False
        k_key = key
        shift = (mods & 3) != 0
        ctrl = (mods & 192) != 0

        if len(text) > 0:
            self.insert(text)
            return True
        if k_key == K_BACKSPACE:
            self.backspace()
            return True
        if k_key == K_DELETE:
            self.delete_forward()
            return True
        if k_key == K_LEFT:
            if ctrl:
                self.move_caret(self.word_back(), shift)
            else:
                self.move_caret(self.caret - 1, shift)
            return True
        if k_key == K_RIGHT:
            if ctrl:
                self.move_caret(self.word_forward(), shift)
            else:
                self.move_caret(self.caret + 1, shift)
            return True
        if k_key == K_HOME:
            self.move_caret(0, shift)
            return True
        if k_key == K_END:
            self.move_caret(len(self.chars), shift)
            return True
        if ctrl and k_key == 97:    # Ctrl+A
            self.select_all()
            return True
        if ctrl and k_key == 99:    # Ctrl+C
            self.clipboard.set(self.selection())
            return True
        if ctrl and k_key == 120:   # Ctrl+X
            self.clipboard.set(self.selection())
            self.delete_selection()
            return True
        if ctrl and k_key == 118:   # Ctrl+V
            self.insert(self.clipboard.get())
            return True
        if ctrl and k_key == 122:   # Ctrl+Z, and Ctrl+Shift+Z to redo
            if shift:
                return self.redo()
            return self.undo()
        if ctrl and k_key == 121:   # Ctrl+Y, the other redo
            return self.redo()
        return False

    def word_back(self):
        i = self.caret
        while i > 0 and self.chars[i - 1] == " ":
            i = i - 1
        while i > 0 and self.chars[i - 1] != " ":
            i = i - 1
        return i

    def word_forward(self):
        i = self.caret
        n = len(self.chars)
        while i < n and self.chars[i] != " ":
            i = i + 1
        while i < n and self.chars[i] == " ":
            i = i + 1
        return i

    # ── cursor position from a click ─────────────────────
    def caret_at(self, frac):
        """Places the cursor from the fraction of the width where the click
        happened. It approximates with an average character width: enough for
        monospaced fonts and short fields."""
        n = len(self.chars)
        i = int(frac * float(n) + 0.5)
        if i < 0:
            i = 0
        if i > n:
            i = n
        self.caret = i
        self.anchor = i

    # ── drawing──────────────────────────────────────────
    def html(self, has_focus):
        """The content, with the selection and the cursor marked.

        Returns HTML: the selection comes out as `<span class='sel'>` and the
        cursor as `<span class='caret'></span>`, so the CSS decides how they
        look and blink, as on the web.
        """
        parts = []
        a = self.sel_from()
        b = self.sel_to()
        open_span = False
        i = 0
        while i < len(self.chars) + 1:
            if has_focus and i == self.caret and not self.has_selection():
                if open_span:
                    parts.append("</span>")
                    open_span = False
                parts.append("<span class='caret'></span>")
            if i == len(self.chars):
                break
            if has_focus and i == a and a != b:
                parts.append("<span class='sel'>")
                open_span = True
            if has_focus and i == b and open_span:
                parts.append("</span>")
                open_span = False
            c = "*" if self.secret else escape_html(self.chars[i])
            parts.append(c)
            i = i + 1
        if open_span:
            parts.append("</span>")
        return "".join(parts)


def _find(s, sub):
    """The index of `sub` in `s`, or -1."""
    if len(sub) == 0:
        return 0
    if len(sub) > len(s):
        return -1
    i = 0
    while i <= len(s) - len(sub):
        if s[i:i + len(sub)] == sub:
            return i
        i = i + 1
    return -1
