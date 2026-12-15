"""
lumo.form — checkboxes, radio groups and drop-downs.

The engine lays out and styles `<input>` and `<select>`, but a control is not a
tag: it is state plus the rules that change it. That logic is what every
application would rewrite, so it lives here.

    form = Form()
    form.add_check("terms", False)
    form.add_choice("plan", options, 0)
    ...
    if form.click(id):      # the control consumed it
        return
    ...
    return form.check("terms", "I accept") + form.choice("plan")

`Form.click` and `Form.key` return True when they took the event, so the
application only sees what is left.
"""

from lumo.edit import escape_html


KIND_CHECK = 0
KIND_RADIO = 1
KIND_CHOICE = 2

# Separator between a drop-down's id and the number of one of its options,
# inside the option's `data-action`. It has to be printable text: the HTML
# specification has the parser replace control characters in attribute values
# with U+FFFD, so a control character here would come back mangled and `click`
# would not recognise the option.
OPT_SEP = "::opt::"

K_ENTER_ = 13
K_SPACE_ = 32
K_ESC_ = 27
K_UP_ = 1073741906
K_DOWN_ = 1073741905


class Control:
    """A control: what it is, what it holds and what it offers."""

    def __init__(self, id, kind):
        self.id = id
        self.kind = kind
        self.on = False              # checkbox and radio: whether it is set
        self.group = ""              # radio: the group it belongs to
        self.options: list[str] = []  # drop-down: the labels, in order
        self.index = 0               # drop-down: the chosen option
        self.open = False            # drop-down: whether the list is open
        self.hot = 0                 # drop-down: the option under the keyboard


class Form:
    """The controls of a screen, by id."""

    def __init__(self):
        self.items: list[Control] = []

    # ── declare ──────────────────────────────────────────
    def add_check(self, id, checked=False):
        c = Control(id, KIND_CHECK)
        c.on = checked
        self.items.append(c)

    def add_radio(self, group, id, selected=False):
        """An option of a radio group. Setting one clears the others."""
        c = Control(id, KIND_RADIO)
        c.group = group
        c.on = selected
        self.items.append(c)

    def add_choice(self, id, options, index=0):
        c = Control(id, KIND_CHOICE)
        c.options = options
        k = index
        if k < 0:
            k = 0
        if k >= len(c.options):
            k = len(c.options) - 1 if len(c.options) > 0 else 0
        c.index = k
        c.hot = k
        self.items.append(c)

    def find(self, id):
        i = 0
        while i < len(self.items):
            if self.items[i].id == id:
                return i
            i = i + 1
        return -1

    # ── read ─────────────────────────────────────────────
    def checked(self, id):
        i = self.find(id)
        return self.items[i].on if i >= 0 else False

    def chosen(self, group):
        """The id of the selected option in a radio group, or empty."""
        i = 0
        while i < len(self.items):
            if self.items[i].kind == KIND_RADIO and self.items[i].group == group:
                if self.items[i].on:
                    return self.items[i].id
            i = i + 1
        return ""

    def value(self, id):
        """The label of a drop-down's chosen option."""
        i = self.find(id)
        if i < 0 or len(self.items[i].options) == 0:
            return ""
        k = self.items[i].index
        if k < 0 or k >= len(self.items[i].options):
            return ""
        return self.items[i].options[k]

    def index_of(self, id):
        i = self.find(id)
        return self.items[i].index if i >= 0 else -1

    # ── write ────────────────────────────────────────────
    def set_checked(self, id, on):
        i = self.find(id)
        if i >= 0:
            self.items[i].on = on

    def select(self, group_or_id, index):
        i = self.find(group_or_id)
        if i >= 0 and i < len(self.items):
            n = len(self.items[i].options)
            if n > 0:
                k = index
                if k < 0:
                    k = 0
                if k >= n:
                    k = n - 1
                self.items[i].index = k
                self.items[i].hot = k

    def close_all(self):
        i = 0
        while i < len(self.items):
            self.items[i].open = False
            i = i + 1

    # ── events ───────────────────────────────────────────
    def click(self, action):
        """Handles a click on a control. True if it took it."""
        # an option of an open drop-down: "id::opt::n"
        sep = _find(action, OPT_SEP)
        if sep > 0:
            id = action[0:sep]
            num = action[sep + len(OPT_SEP):len(action)]
            i = self.find(id)
            if i >= 0 and self.items[i].kind == KIND_CHOICE:
                # The index is clamped against the option list. `index` is
                # read later without checks, both here in `value()` and by the
                # application to index its own tables, so an out-of-range
                # number in the action would become an out-of-bounds read
                # later and elsewhere, where its origin is no longer visible.
                k = atoi_(num)
                n = len(self.items[i].options)
                if n == 0:
                    return False
                if k < 0:
                    k = 0
                if k >= n:
                    k = n - 1
                self.items[i].index = k
                self.items[i].hot = k
                self.items[i].open = False
                return True
            return False

        i = self.find(action)
        if i < 0:
            return False
        kind = self.items[i].kind
        if kind == KIND_CHECK:
            self.items[i].on = not self.items[i].on
            return True
        if kind == KIND_RADIO:
            group = self.items[i].group
            k = 0
            while k < len(self.items):
                if self.items[k].kind == KIND_RADIO and self.items[k].group == group:
                    self.items[k].on = False
                k = k + 1
            self.items[i].on = True
            return True
        if kind == KIND_CHOICE:
            was = self.items[i].open
            self.close_all()
            self.items[i].open = not was
            self.items[i].hot = self.items[i].index
            return True
        return False

    def key(self, focus, key, text):
        """Keyboard input on the focused control. True if it took it.

        Space toggles a checkbox or a radio button, Enter opens a drop-down and
        chooses the option under the cursor, the arrows walk the list and
        Escape closes it: the behaviour of these controls on any desktop.
        """
        i = self.find(focus)
        if i < 0:
            return False
        kind = self.items[i].kind

        if kind == KIND_CHOICE and self.items[i].open:
            if key == K_UP_:
                self.items[i].hot = self.items[i].hot - 1
                if self.items[i].hot < 0:
                    self.items[i].hot = len(self.items[i].options) - 1
                return True
            if key == K_DOWN_:
                self.items[i].hot = self.items[i].hot + 1
                if self.items[i].hot >= len(self.items[i].options):
                    self.items[i].hot = 0
                return True
            if key == K_ENTER_ or text == " ":
                self.items[i].index = self.items[i].hot
                self.items[i].open = False
                return True
            if key == K_ESC_:
                self.items[i].open = False
                return True
            return False

        if text == " " or key == K_SPACE_:
            return self.click(focus)
        if kind == KIND_CHOICE and key == K_ENTER_:
            return self.click(focus)
        return False

    # ── HTML ─────────────────────────────────────────────
    def check(self, id, label):
        i = self.find(id)
        if i < 0:
            return ""
        on = " is-on" if self.items[i].on else ""
        return ("<label class='lm-check" + on + "' id='" + id + "' data-action='" + id
                + "' role='checkbox'><span class='lm-box'></span>"
                + "<span class='lm-label'>" + escape_html(label) + "</span></label>")

    def radio(self, id, label):
        i = self.find(id)
        if i < 0:
            return ""
        on = " is-on" if self.items[i].on else ""
        return ("<label class='lm-radio" + on + "' id='" + id + "' data-action='" + id
                + "' role='radio'><span class='lm-dot'></span>"
                + "<span class='lm-label'>" + escape_html(label) + "</span></label>")

    def choice(self, id):
        """A drop-down: the closed box, plus the list when it is open.

        The list is a sibling with `position: absolute`, so it paints over what
        follows without leaving the document. An ancestor with
        `overflow: hidden` would clip it, which is the one thing to keep in
        mind when placing it.
        """
        i = self.find(id)
        if i < 0:
            return ""
        open_ = self.items[i].open
        out = ("<div class='lm-choice" + (" is-open" if open_ else "")
               + "' id='" + id + "-wrap'>"
               + "<div class='lm-value' id='" + id + "' data-action='" + id
               + "' role='combobox'>"
               + escape_html(self.value(id))
               + "<span class='lm-arrow'></span></div>")
        if open_:
            out = out + "<div class='lm-list'>"
            k = 0
            while k < len(self.items[i].options):
                cls = "lm-opt"
                if k == self.items[i].index:
                    cls = cls + " is-sel"
                if k == self.items[i].hot:
                    cls = cls + " is-hot"
                out = (out + "<div class='" + cls + "' data-action='" + id + OPT_SEP
                       + str(k) + "'>" + escape_html(self.items[i].options[k]) + "</div>")
                k = k + 1
            out = out + "</div>"
        return out + "</div>"


def atoi_(s):
    n = 0
    i = 0
    while i < len(s):
        c = ord(s[i])
        if c < 48 or c > 57:
            break
        n = n * 10 + (c - 48)
        i = i + 1
    return n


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


def form_css():
    """A default look for the controls, meant to be overridden.

    It is ordinary CSS over the classes this module writes, so an application
    can replace any part of it, or ignore it and write its own.
    """
    return """
.lm-check, .lm-radio { display:flex; align-items:center; gap:9px;
    cursor:pointer; user-select:none;
    transition: color .2s ease; }
.lm-check .lm-box { width:16px; height:16px; border:1px solid #3a4056;
    background:#0d0f18; position:relative;
    transition: background .18s ease, border-color .18s ease; }
.lm-check .lm-box::after { content:''; position:absolute; left:4px; top:1px;
    width:5px; height:9px; border:2px solid #0d0f18; border-top:0;
    border-left:0; transform: rotate(42deg) scale(0);
    transition: transform .18s cubic-bezier(.2,1.4,.4,1); }
.lm-check.is-on .lm-box { background:#5b8cff; border-color:#5b8cff; }
.lm-check.is-on .lm-box::after { transform: rotate(42deg) scale(1); }
.lm-check:hover .lm-box, .lm-radio:hover .lm-dot { border-color:#5b8cff; }
.lm-check:focus .lm-box, .lm-radio:focus .lm-dot,
.lm-choice .lm-value:focus { outline:2px solid #5b8cff; outline-offset:2px; }

.lm-radio .lm-dot { width:16px; height:16px; border:1px solid #3a4056;
    border-radius:50%; background:#0d0f18; position:relative;
    transition: border-color .18s ease; }
.lm-radio .lm-dot::after { content:''; position:absolute; left:4px; top:4px;
    width:8px; height:8px; border-radius:50%; background:#5b8cff;
    transform: scale(0); transition: transform .18s cubic-bezier(.2,1.4,.4,1); }
.lm-radio.is-on .lm-dot::after { transform: scale(1); }

.lm-choice { position:relative; width:220px; }
.lm-choice .lm-value { display:flex; align-items:center; height:38px;
    padding:0 12px; background:#0d0f18; border:1px solid #3a4056;
    cursor:pointer; user-select:none;
    transition: border-color .2s ease, background .2s ease; }
.lm-choice .lm-value:hover { border-color:#5b8cff; }
.lm-choice .lm-arrow { margin-left:auto; width:7px; height:7px;
    border-right:1.5px solid #8a8fa3; border-bottom:1.5px solid #8a8fa3;
    transform: rotate(45deg) translateY(-2px);
    transition: transform .2s ease; }
.lm-choice.is-open .lm-arrow { transform: rotate(225deg) translateY(-2px); }
.lm-choice .lm-list { position:absolute; left:0; right:0; top:40px; z-index:50;
    background:#12141c; border:1px solid #3a4056; padding:4px 0; }
.lm-choice .lm-opt { padding:7px 12px; cursor:pointer;
    transition: background .15s ease, color .15s ease; }
.lm-choice .lm-opt:hover, .lm-choice .lm-opt.is-hot { background:#1b1f2c;
    color:#fff; }
.lm-choice .lm-opt.is-sel { color:#5b8cff; }
"""
