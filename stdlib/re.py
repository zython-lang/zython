"""re: regular expressions with Python's syntax and API.

Patterns are parsed into a tree, compiled to a small program and run by a
backtracking matcher (the same model as CPython's `re`), so results, group
numbering and the order alternatives are tried in match CPython.
"""

A = 256
ASCII = 256
I = 2
IGNORECASE = 2
L = 4
LOCALE = 4
M = 8
MULTILINE = 8
S = 16
DOTALL = 16
U = 32
UNICODE = 32
X = 64
VERBOSE = 64
NOFLAG = 0


class error(Exception):
    """Exception raised for invalid regular expressions (CPython's
    `re.PatternError`): `msg`, `pattern`, `pos`, `lineno`, `colno`."""

    def __init__(self, msg, pattern=None, pos=None):
        self.msg = msg
        self.pattern = pattern
        self.pos = pos
        if pattern is not None and pos is not None:
            msg = '%s at position %d' % (msg, pos)
            if isinstance(pattern, str):
                newline = '\n'
            else:
                newline = b'\n'
            self.lineno = pattern.count(newline, 0, pos) + 1
            self.colno = pos - pattern.rfind(newline, 0, pos)
            if newline in pattern:
                msg = '%s (line %d, column %d)' % (msg, self.lineno, self.colno)
        else:
            self.lineno = self.colno = None
        super().__init__(msg)


PatternError = error


# Node kinds of the parsed pattern.
_N_CHAR = 0
_N_ANY = 1
_N_CLASS = 2
_N_CAT = 3
_N_ALT = 4
_N_GROUP = 5
_N_REP = 6
_N_BOL = 7
_N_EOL = 8
_N_WORDB = 9
_N_NWORDB = 10
_N_BACKREF = 11
_N_LOOK = 12
_N_STRBEG = 13
_N_STREND = 14
_N_EMPTY = 15

# Instructions of the compiled program.
_OP_CHAR = 0
_OP_ANY = 1
_OP_CLASS = 2
_OP_SPLIT = 3
_OP_JMP = 4
_OP_SAVE = 5
_OP_MATCH = 6
_OP_BOL = 7
_OP_EOL = 8
_OP_WORDB = 9
_OP_NWORDB = 10
_OP_BACKREF = 11
_OP_LOOK = 12
_OP_STRBEG = 13
_OP_STREND = 14
_OP_MARK = 15
_OP_PROGRESS = 16

# Items of a character class: (kind, lo, hi).
_C_RANGE = 0
_C_DIGIT = 1
_C_WORD = 2
_C_SPACE = 3
_C_NDIGIT = 4
_C_NWORD = 5
_C_NSPACE = 6


class _Node:
    def __init__(self, kind, val=0, val2=0):
        self.kind = kind
        self.val = val
        self.val2 = val2
        self.greedy = True
        self.kids = []


class _Class:
    def __init__(self):
        self.negate = False
        self.kinds = []
        self.los = []
        self.his = []


def _is_word(c, ascii_only):
    if c == 95:
        return True
    if ascii_only:
        return (48 <= c <= 57) or (65 <= c <= 90) or (97 <= c <= 122)
    return chr(c).isalnum()


def _is_digit(c, ascii_only):
    if ascii_only:
        return 48 <= c <= 57
    return chr(c).isdecimal()


def _is_space(c, ascii_only):
    if ascii_only:
        return c == 32 or (9 <= c <= 13)
    return chr(c).isspace()


def _lower(c):
    if 65 <= c <= 90:
        return c + 32
    if c < 128:
        return c
    s = chr(c).lower()
    if len(s) == 1:
        return ord(s)
    return c


def _upper(c):
    if 97 <= c <= 122:
        return c - 32
    if c < 128:
        return c
    s = chr(c).upper()
    if len(s) == 1:
        return ord(s)
    return c


class _Parser:
    def __init__(self, pattern, flags):
        self.src = [ord(ch) for ch in pattern]
        self.pattern = pattern
        self.i = 0
        self.flags = flags
        self.ngroups = 0
        self.names = {}
        self.classes = []
        self.read_inline_flags()

    def fail(self, msg):
        raise error(msg, self.pattern, self.i)

    def read_inline_flags(self):
        # `(?i)`, `(?ms)`... at the start of the pattern.
        while self.i + 2 < len(self.src) and self.src[self.i] == 40 and self.src[self.i + 1] == 63:
            j = self.i + 2
            f = 0
            while j < len(self.src) and chr(self.src[j]) in "aiLmsux":
                ch = chr(self.src[j])
                if ch == "i":
                    f |= IGNORECASE
                elif ch == "m":
                    f |= MULTILINE
                elif ch == "s":
                    f |= DOTALL
                elif ch == "x":
                    f |= VERBOSE
                elif ch == "a":
                    f |= ASCII
                j += 1
            if j < len(self.src) and self.src[j] == 41 and j > self.i + 2:
                self.flags |= f
                self.i = j + 1
            else:
                return

    def at_end(self):
        return self.i >= len(self.src)

    def peek(self):
        return self.src[self.i]

    def skip_verbose(self):
        if (self.flags & VERBOSE) == 0:
            return
        while self.i < len(self.src):
            c = self.src[self.i]
            if c == 32 or c == 9 or c == 10 or c == 13 or c == 11 or c == 12:
                self.i += 1
            elif c == 35:
                while self.i < len(self.src) and self.src[self.i] != 10:
                    self.i += 1
            else:
                return

    def parse(self):
        node = self.parse_alt()
        if not self.at_end():
            if self.peek() == 41:
                self.fail("unbalanced parenthesis")
            self.fail("unexpected character")
        return node

    def parse_alt(self):
        first = self.parse_seq()
        self.skip_verbose()
        if self.at_end() or self.peek() != 124:
            return first
        alt = _Node(_N_ALT)
        alt.kids.append(first)
        while not self.at_end() and self.peek() == 124:
            self.i += 1
            alt.kids.append(self.parse_seq())
            self.skip_verbose()
        return alt

    def parse_seq(self):
        seq = _Node(_N_CAT)
        while True:
            self.skip_verbose()
            if self.at_end():
                break
            c = self.peek()
            if c == 124 or c == 41:
                break
            seq.kids.append(self.parse_quant())
        if len(seq.kids) == 1:
            return seq.kids[0]
        if len(seq.kids) == 0:
            return _Node(_N_EMPTY)
        return seq

    def parse_int(self):
        start = self.i
        v = 0
        while not self.at_end() and 48 <= self.peek() <= 57:
            v = v * 10 + (self.peek() - 48)
            self.i += 1
        if self.i == start:
            return -1
        return v

    def parse_quant(self):
        atom = self.parse_atom()
        while True:
            self.skip_verbose()
            if self.at_end():
                return atom
            c = self.peek()
            lo = -1
            hi = -1
            if c == 42:
                lo = 0
                hi = -1
                self.i += 1
            elif c == 43:
                lo = 1
                hi = -1
                self.i += 1
            elif c == 63:
                lo = 0
                hi = 1
                self.i += 1
            elif c == 123:
                save = self.i
                self.i += 1
                a = self.parse_int()
                b = a
                if not self.at_end() and self.peek() == 44:
                    self.i += 1
                    b = self.parse_int()
                    if a < 0:
                        a = 0
                if self.at_end() or self.peek() != 125 or (a < 0 and b < 0):
                    # Not a repeat: a literal `{`.
                    self.i = save
                    return atom
                self.i += 1
                lo = a
                hi = b
                if hi >= 0 and hi < lo:
                    self.fail("min repeat greater than max repeat")
            else:
                return atom
            if atom.kind == _N_BOL or atom.kind == _N_EOL or atom.kind == _N_WORDB or atom.kind == _N_NWORDB or atom.kind == _N_LOOK or atom.kind == _N_REP and False:
                self.fail("nothing to repeat")
            rep = _Node(_N_REP, lo, hi)
            rep.kids.append(atom)
            if not self.at_end() and self.peek() == 63:
                rep.greedy = False
                self.i += 1
            elif not self.at_end() and self.peek() == 43:
                # Possessive: treated as greedy.
                self.i += 1
            atom = rep

    def parse_atom(self):
        c = self.peek()
        if c == 40:
            return self.parse_group()
        if c == 91:
            return self.parse_class()
        if c == 46:
            self.i += 1
            return _Node(_N_ANY)
        if c == 94:
            self.i += 1
            return _Node(_N_BOL)
        if c == 36:
            self.i += 1
            return _Node(_N_EOL)
        if c == 92:
            return self.parse_escape()
        if c == 42 or c == 43 or c == 63:
            self.fail("nothing to repeat")
        self.i += 1
        return _Node(_N_CHAR, c)

    def parse_group(self):
        start = self.i
        self.i += 1
        if not self.at_end() and self.peek() == 63:
            self.i += 1
            if self.at_end():
                self.fail("unexpected end of pattern")
            k = self.peek()
            if k == 58:
                self.i += 1
                inner = self.parse_alt()
                self.expect_close(start)
                return inner
            if k == 80 and self.i + 1 < len(self.src) and self.src[self.i + 1] == 60:
                self.i += 2
                name = self.read_name(62)
                self.ngroups += 1
                idx = self.ngroups
                if name in self.names:
                    self.fail("redefinition of group name " + repr(name))
                self.names[name] = idx
                inner = self.parse_alt()
                self.expect_close(start)
                g = _Node(_N_GROUP, idx)
                g.kids.append(inner)
                return g
            if k == 80 and self.i + 1 < len(self.src) and self.src[self.i + 1] == 61:
                self.i += 2
                name = self.read_name(41)
                if name not in self.names:
                    self.fail("unknown group name " + repr(name))
                return _Node(_N_BACKREF, self.names[name])
            if k == 60 and self.i + 1 < len(self.src) and (self.src[self.i + 1] == 61 or self.src[self.i + 1] == 33):
                neg = self.src[self.i + 1] == 33
                self.i += 2
                inner = self.parse_alt()
                self.expect_close(start)
                w = _width(inner)
                if w < 0:
                    self.fail("look-behind requires fixed-width pattern")
                look = _Node(_N_LOOK, 3 if neg else 2, w)
                look.kids.append(inner)
                return look
            if k == 61 or k == 33:
                self.i += 1
                inner = self.parse_alt()
                self.expect_close(start)
                look = _Node(_N_LOOK, 1 if k == 33 else 0, 0)
                look.kids.append(inner)
                return look
            if k == 35:
                while not self.at_end() and self.peek() != 41:
                    self.i += 1
                self.expect_close(start)
                return _Node(_N_EMPTY)
            # Scoped flags `(?i:...)`.
            saved = self.flags
            while not self.at_end() and chr(self.peek()) in "aiLmsux-":
                ch = chr(self.peek())
                if ch == "i":
                    self.flags |= IGNORECASE
                elif ch == "m":
                    self.flags |= MULTILINE
                elif ch == "s":
                    self.flags |= DOTALL
                elif ch == "x":
                    self.flags |= VERBOSE
                self.i += 1
            if not self.at_end() and self.peek() == 58:
                self.i += 1
                inner = self.parse_alt()
                self.expect_close(start)
                self.flags = saved
                return inner
            self.fail("unknown extension")
        self.ngroups += 1
        idx = self.ngroups
        inner = self.parse_alt()
        self.expect_close(start)
        g = _Node(_N_GROUP, idx)
        g.kids.append(inner)
        return g

    def read_name(self, close):
        start = self.i
        while not self.at_end() and self.peek() != close:
            self.i += 1
        if self.at_end():
            self.fail("missing group name terminator")
        name = self.pattern[start:self.i]
        self.i += 1
        if name == "" or not name.isidentifier():
            self.fail("bad character in group name " + repr(name))
        return name

    def expect_close(self, start):
        if self.at_end() or self.peek() != 41:
            raise error("missing ), unterminated subpattern", self.pattern, start)
        self.i += 1

    def class_node(self, cls):
        self.classes.append(cls)
        return _Node(_N_CLASS, len(self.classes) - 1, self.flags)

    def parse_escape(self):
        self.i += 1
        if self.at_end():
            self.fail("bad escape (end of pattern)")
        c = self.peek()
        self.i += 1
        ch = chr(c)
        if ch in "dDwWsS":
            cls = _Class()
            k = _C_DIGIT
            if ch == "D":
                k = _C_NDIGIT
            elif ch == "w":
                k = _C_WORD
            elif ch == "W":
                k = _C_NWORD
            elif ch == "s":
                k = _C_SPACE
            elif ch == "S":
                k = _C_NSPACE
            cls.kinds.append(k)
            cls.los.append(0)
            cls.his.append(0)
            return self.class_node(cls)
        if ch == "b":
            return _Node(_N_WORDB, 0, self.flags)
        if ch == "B":
            return _Node(_N_NWORDB, 0, self.flags)
        if ch == "A":
            return _Node(_N_STRBEG)
        if ch == "Z" or ch == "z":
            return _Node(_N_STREND)
        # (Three octal digits, `\101`: the character; else a group.)
        if 48 <= c <= 55 and self.i + 1 < len(self.src) and 48 <= self.src[self.i] <= 55 and 48 <= self.src[self.i + 1] <= 55:
            v = (c - 48) * 64 + (self.src[self.i] - 48) * 8 + (self.src[self.i + 1] - 48)
            if v > 255:
                self.fail("octal escape value \\" + chr(c) + chr(self.src[self.i]) + chr(self.src[self.i + 1]) + " outside of range 0-0o377")
            self.i += 2
            return _Node(_N_CHAR, v)
        if 49 <= c <= 57:
            n = c - 48
            while not self.at_end() and 48 <= self.peek() <= 57 and n * 10 + (self.peek() - 48) <= self.ngroups:
                n = n * 10 + (self.peek() - 48)
                self.i += 1
            if n > self.ngroups:
                self.fail("invalid group reference " + str(n))
            return _Node(_N_BACKREF, n)
        return _Node(_N_CHAR, self.escape_char(c))

    def escape_char(self, c):
        ch = chr(c)
        if ch == "n":
            return 10
        if ch == "t":
            return 9
        if ch == "r":
            return 13
        if ch == "f":
            return 12
        if ch == "v":
            return 11
        if ch == "a":
            return 7
        if "0" <= ch <= "7":
            # (In a set, `\041`: up to three octal digits.)
            v = c - 48
            k = 0
            while k < 2 and not self.at_end() and 48 <= self.peek() <= 55:
                v = v * 8 + (self.peek() - 48)
                self.i += 1
                k += 1
            return v
        if ch == "x" or ch == "u" or ch == "U":
            n = 2 if ch == "x" else (4 if ch == "u" else 8)
            if self.i + n > len(self.src):
                self.fail("incomplete escape \\" + ch)
            v = int(self.pattern[self.i:self.i + n], 16)
            self.i += n
            return v
        if ch == "N":
            self.fail("bad escape \\N")
        if ("a" <= ch <= "z") or ("A" <= ch <= "Z"):
            self.fail("bad escape \\" + ch)
        return c

    def parse_class(self):
        self.i += 1
        cls = _Class()
        if not self.at_end() and self.peek() == 94:
            cls.negate = True
            self.i += 1
        first = True
        while True:
            if self.at_end():
                self.fail("unterminated character set")
            c = self.peek()
            if c == 93 and not first:
                self.i += 1
                break
            first = False
            lo = 0
            if c == 92:
                self.i += 1
                if self.at_end():
                    self.fail("unterminated character set")
                e = self.peek()
                ch = chr(e)
                if ch in "dDwWsS":
                    self.i += 1
                    k = _C_DIGIT
                    if ch == "D":
                        k = _C_NDIGIT
                    elif ch == "w":
                        k = _C_WORD
                    elif ch == "W":
                        k = _C_NWORD
                    elif ch == "s":
                        k = _C_SPACE
                    elif ch == "S":
                        k = _C_NSPACE
                    cls.kinds.append(k)
                    cls.los.append(0)
                    cls.his.append(0)
                    continue
                self.i += 1
                if ch == "b":
                    lo = 8
                else:
                    lo = self.escape_char(e)
            else:
                lo = c
                self.i += 1
            hi = lo
            if self.i + 1 < len(self.src) and self.peek() == 45 and self.src[self.i + 1] != 93:
                self.i += 1
                h = self.peek()
                if h == 92:
                    self.i += 1
                    if self.at_end():
                        self.fail("unterminated character set")
                    e2 = self.peek()
                    self.i += 1
                    hi = self.escape_char(e2)
                else:
                    hi = h
                    self.i += 1
                if hi < lo:
                    self.fail("bad character range")
            cls.kinds.append(_C_RANGE)
            cls.los.append(lo)
            cls.his.append(hi)
        return self.class_node(cls)


def _width(node):
    """Fixed width of a node in characters, or -1 if it varies."""
    k = node.kind
    if k == _N_CHAR or k == _N_ANY or k == _N_CLASS:
        return 1
    if k == _N_CAT:
        total = 0
        for kid in node.kids:
            w = _width(kid)
            if w < 0:
                return -1
            total += w
        return total
    if k == _N_ALT:
        w0 = _width(node.kids[0])
        for kid in node.kids:
            if _width(kid) != w0:
                return -1
        return w0
    if k == _N_GROUP:
        return _width(node.kids[0])
    if k == _N_REP:
        if node.val != node.val2:
            return -1
        w = _width(node.kids[0])
        if w < 0:
            return -1
        return w * node.val
    if k == _N_BACKREF:
        return -1
    return 0


def _nullable(node):
    k = node.kind
    if k == _N_CHAR or k == _N_ANY or k == _N_CLASS:
        return False
    if k == _N_CAT:
        for kid in node.kids:
            if not _nullable(kid):
                return False
        return True
    if k == _N_ALT:
        for kid in node.kids:
            if _nullable(kid):
                return True
        return False
    if k == _N_GROUP:
        return _nullable(node.kids[0])
    if k == _N_REP:
        return node.val == 0 or _nullable(node.kids[0])
    return True


class _Compiler:
    def __init__(self, flags, nslots):
        self.ops = []
        self.a = []
        self.b = []
        self.flags = flags
        self.nslots = nslots

    def emit(self, op, a=0, b=0):
        self.ops.append(op)
        self.a.append(a)
        self.b.append(b)
        return len(self.ops) - 1

    def comp(self, node):
        k = node.kind
        if k == _N_CHAR:
            self.emit(_OP_CHAR, node.val, self.flags & IGNORECASE)
        elif k == _N_ANY:
            self.emit(_OP_ANY, self.flags & DOTALL)
        elif k == _N_CLASS:
            self.emit(_OP_CLASS, node.val, node.val2)
        elif k == _N_CAT:
            for kid in node.kids:
                self.comp(kid)
        elif k == _N_ALT:
            jumps = []
            n = len(node.kids)
            for idx in range(n):
                if idx < n - 1:
                    sp = self.emit(_OP_SPLIT)
                    self.a[sp] = sp + 1
                    self.comp(node.kids[idx])
                    jumps.append(self.emit(_OP_JMP))
                    self.b[sp] = len(self.ops)
                else:
                    self.comp(node.kids[idx])
            for j in jumps:
                self.a[j] = len(self.ops)
        elif k == _N_GROUP:
            self.emit(_OP_SAVE, 2 * node.val)
            self.comp(node.kids[0])
            self.emit(_OP_SAVE, 2 * node.val + 1)
        elif k == _N_REP:
            self.comp_rep(node)
        elif k == _N_BOL:
            self.emit(_OP_BOL, self.flags & MULTILINE)
        elif k == _N_EOL:
            self.emit(_OP_EOL, self.flags & MULTILINE)
        elif k == _N_WORDB:
            self.emit(_OP_WORDB, node.val2 & ASCII)
        elif k == _N_NWORDB:
            self.emit(_OP_NWORDB, node.val2 & ASCII)
        elif k == _N_BACKREF:
            self.emit(_OP_BACKREF, node.val, self.flags & IGNORECASE)
        elif k == _N_LOOK:
            look = self.emit(_OP_LOOK, node.val, node.val2)
            jmp = self.emit(_OP_JMP)
            self.comp(node.kids[0])
            self.emit(_OP_MATCH)
            self.a[jmp] = len(self.ops)
            if look < 0:
                return
        elif k == _N_STRBEG:
            self.emit(_OP_STRBEG)
        elif k == _N_STREND:
            self.emit(_OP_STREND)

    def star(self, kid, greedy):
        # L1: SPLIT L2, L3 / L2: [MARK] kid [PROGRESS] JMP L1 / L3:
        guard = _nullable(kid)
        l1 = self.emit(_OP_SPLIT)
        slot = 0
        if guard:
            slot = self.nslots
            self.nslots += 1
            self.emit(_OP_MARK, slot)
        self.comp(kid)
        prog = -1
        if guard:
            prog = self.emit(_OP_PROGRESS, slot)
        self.emit(_OP_JMP, l1)
        l3 = len(self.ops)
        if prog >= 0:
            # A pass that matched nothing leaves the loop (as CPython does).
            self.b[prog] = l3
        if greedy:
            self.a[l1] = l1 + 1
            self.b[l1] = l3
        else:
            self.a[l1] = l3
            self.b[l1] = l1 + 1

    def optional(self, kid, greedy):
        sp = self.emit(_OP_SPLIT)
        self.comp(kid)
        end = len(self.ops)
        if greedy:
            self.a[sp] = sp + 1
            self.b[sp] = end
        else:
            self.a[sp] = end
            self.b[sp] = sp + 1

    def comp_rep(self, node):
        kid = node.kids[0]
        lo = node.val
        hi = node.val2
        for _ in range(lo):
            self.comp(kid)
        if hi < 0:
            self.star(kid, node.greedy)
        else:
            for _ in range(hi - lo):
                self.optional(kid, node.greedy)


class Pattern:
    """A compiled regular expression."""

    def __init__(self, pattern, flags):
        p = _Parser(pattern, flags)
        tree = p.parse()
        self.pattern = pattern
        self.flags = p.flags | (0 if (p.flags & ASCII) != 0 else UNICODE)
        self.groups = p.ngroups
        self.groupindex = p.names
        self._classes = p.classes
        self._ascii = (p.flags & ASCII) != 0
        c = _Compiler(p.flags, 2 * (p.ngroups + 1))
        c.emit(_OP_SAVE, 0)
        c.comp(tree)
        c.emit(_OP_SAVE, 1)
        c.emit(_OP_MATCH)
        self._ops = c.ops
        self._a = c.a
        self._b = c.b
        self._nslots = c.nslots
        self._names = ["" for _ in range(p.ngroups + 1)]
        for name, idx in p.names.items():
            self._names[idx] = name

    def __repr__(self):
        if self.flags == UNICODE:
            return "re.compile(" + repr(self.pattern) + ")"
        return "re.compile(" + repr(self.pattern) + ", " + _flag_names(self.flags) + ")"

    def __eq__(self, other):
        return self.pattern == other.pattern and self.flags == other.flags

    def __hash__(self):
        return hash((self.pattern, self.flags))

    def _in_class(self, idx, c, icase):
        cls = self._classes[idx]
        hit = self._class_has(cls, c)
        if not hit and icase:
            lc = _lower(c)
            uc = _upper(c)
            hit = (lc != c and self._class_has(cls, lc)) or (uc != c and self._class_has(cls, uc))
        return hit != cls.negate

    def _class_has(self, cls, c):
        asc = self._ascii
        for j in range(len(cls.kinds)):
            k = cls.kinds[j]
            if k == _C_RANGE:
                if cls.los[j] <= c <= cls.his[j]:
                    return True
            elif k == _C_DIGIT:
                if _is_digit(c, asc):
                    return True
            elif k == _C_WORD:
                if _is_word(c, asc):
                    return True
            elif k == _C_SPACE:
                if _is_space(c, asc):
                    return True
            elif k == _C_NDIGIT:
                if not _is_digit(c, asc):
                    return True
            elif k == _C_NWORD:
                if not _is_word(c, asc):
                    return True
            elif k == _C_NSPACE:
                if not _is_space(c, asc):
                    return True
        return False

    def _run(self, cps, pc0, pos0, caps, end, need_end, forbid):
        """Run the program from `pc0` at `pos0`: the end position of the
        match (and `caps` filled in), or -1. A match must end at `need_end`
        (when >= 0) and must not be empty at `forbid`."""
        ops = self._ops
        oa = self._a
        ob = self._b
        st_k = []
        st_x = []
        st_y = []
        pc = pc0
        pos = pos0
        while True:
            op = ops[pc]
            ok = True
            if op == _OP_CHAR:
                if pos < end and (cps[pos] == oa[pc] or (ob[pc] != 0 and _lower(cps[pos]) == _lower(oa[pc]))):
                    pos += 1
                    pc += 1
                else:
                    ok = False
            elif op == _OP_CLASS:
                if pos < end and self._in_class(oa[pc], cps[pos], (ob[pc] & IGNORECASE) != 0):
                    pos += 1
                    pc += 1
                else:
                    ok = False
            elif op == _OP_ANY:
                if pos < end and (oa[pc] != 0 or cps[pos] != 10):
                    pos += 1
                    pc += 1
                else:
                    ok = False
            elif op == _OP_SPLIT:
                st_k.append(0)
                st_x.append(ob[pc])
                st_y.append(pos)
                pc = oa[pc]
            elif op == _OP_JMP:
                pc = oa[pc]
            elif op == _OP_SAVE or op == _OP_MARK:
                slot = oa[pc]
                st_k.append(1)
                st_x.append(slot)
                st_y.append(caps[slot])
                caps[slot] = pos
                pc += 1
            elif op == _OP_PROGRESS:
                if caps[oa[pc]] == pos:
                    pc = ob[pc]
                else:
                    pc += 1
            elif op == _OP_MATCH:
                if (need_end < 0 or pos == need_end) and pos != forbid:
                    return pos
                ok = False
            elif op == _OP_BOL:
                if pos == 0 or (oa[pc] != 0 and pos > 0 and cps[pos - 1] == 10):
                    pc += 1
                else:
                    ok = False
            elif op == _OP_EOL:
                if pos == end or (pos == end - 1 and cps[pos] == 10) or (oa[pc] != 0 and pos < end and cps[pos] == 10):
                    pc += 1
                else:
                    ok = False
            elif op == _OP_WORDB or op == _OP_NWORDB:
                asc = oa[pc] != 0 or self._ascii
                before = pos > 0 and _is_word(cps[pos - 1], asc)
                after = pos < end and _is_word(cps[pos], asc)
                at = before != after
                if at == (op == _OP_WORDB):
                    pc += 1
                else:
                    ok = False
            elif op == _OP_BACKREF:
                g = oa[pc]
                gs = caps[2 * g]
                ge = caps[2 * g + 1]
                if gs < 0 or ge < 0:
                    ok = False
                else:
                    n = ge - gs
                    if pos + n > end:
                        ok = False
                    else:
                        for j in range(n):
                            x = cps[gs + j]
                            y = cps[pos + j]
                            if x != y and not (ob[pc] != 0 and _lower(x) == _lower(y)):
                                ok = False
                                break
                        if ok:
                            pos += n
                            pc += 1
            elif op == _OP_LOOK:
                kind = oa[pc]
                sub = list(caps)
                hit = False
                if kind < 2:
                    hit = self._run(cps, pc + 2, pos, sub, end, -1, -1) >= 0
                else:
                    w = ob[pc]
                    if pos - w >= 0:
                        hit = self._run(cps, pc + 2, pos - w, sub, pos, pos, -1) == pos
                want = kind == 0 or kind == 2
                if hit == want:
                    if want:
                        for j in range(len(caps)):
                            if sub[j] != caps[j]:
                                st_k.append(1)
                                st_x.append(j)
                                st_y.append(caps[j])
                                caps[j] = sub[j]
                    pc += 1
                else:
                    ok = False
            elif op == _OP_STRBEG:
                if pos == 0:
                    pc += 1
                else:
                    ok = False
            elif op == _OP_STREND:
                if pos == len(cps):
                    pc += 1
                else:
                    ok = False
            if not ok:
                # Backtrack: undo saves until the last open alternative.
                found = False
                while len(st_k) > 0:
                    k = st_k.pop()
                    x = st_x.pop()
                    y = st_y.pop()
                    if k == 1:
                        caps[x] = y
                    else:
                        pc = x
                        pos = y
                        found = True
                        break
                if not found:
                    return -1

    def _match_at(self, string, cps, pos, endpos, anchored, full, must_advance=False):
        start = pos
        while start <= endpos:
            caps = [-1 for _ in range(self._nslots)]
            forbid = pos if (must_advance and start == pos) else -1
            e = self._run(cps, 0, start, caps, endpos, endpos if full else -1, forbid)
            if e >= 0:
                return Match(self, string, caps, pos, endpos)
            if anchored:
                return None
            start += 1
        return None

    def _bounds(self, n, pos, endpos):
        p = int(pos)
        if p < 0:
            p = 0
        if p > n:
            p = n
        e = n
        if endpos is not None:
            e = int(endpos)
        if e > n:
            e = n
        if e < p:
            e = p
        return (p, e)

    # The text arrives as `str(string)`: a value of no fixed type that holds
    # a text is matched as that text.
    def match(self, string, pos=0, endpos=None):
        s = str(string)
        cps = [ord(ch) for ch in s]
        b = self._bounds(len(cps), pos, endpos)
        return self._match_at(s, cps, b[0], b[1], True, False)

    def fullmatch(self, string, pos=0, endpos=None):
        s = str(string)
        cps = [ord(ch) for ch in s]
        b = self._bounds(len(cps), pos, endpos)
        return self._match_at(s, cps, b[0], b[1], True, True)

    def search(self, string, pos=0, endpos=None):
        s = str(string)
        cps = [ord(ch) for ch in s]
        b = self._bounds(len(cps), pos, endpos)
        return self._match_at(s, cps, b[0], b[1], False, False)

    def _all(self, string, pos=0, endpos=None):
        # CPython 3.7+: after an empty match the next one may start at the
        # same place only if it is not empty.
        s = str(string)
        cps = [ord(ch) for ch in s]
        out = []
        b = self._bounds(len(cps), pos, endpos)
        n = b[1]
        pos = b[0]
        must = False
        while pos <= n:
            m = self._match_at(s, cps, pos, n, False, False, must)
            if m is None:
                break
            out.append(m)
            must = m._caps[1] == m._caps[0]
            pos = m._caps[1]
        return out

    def finditer(self, string, pos=0, endpos=None):
        return iter(self._all(string, pos, endpos))

    def findall(self, string, pos=0, endpos=None):
        out = []
        for m in self._all(string, pos, endpos):
            if self.groups == 0:
                out.append(m.group(0))
            else:
                g = m.group(1)
                out.append("" if g is None else g)
        return out

    def _findall_tuples(self, string):
        out = []
        for m in self._all(string):
            out.append(m.groups(""))
        return out

    def split(self, string, maxsplit=0):
        s = str(string)
        out = []
        last = 0
        count = 0
        for m in self._all(s):
            if maxsplit > 0 and count >= maxsplit:
                break
            out.append(s[last:m._caps[0]])
            for gi in range(1, self.groups + 1):
                g = m.group(gi)
                out.append("" if g is None else g)
            last = m._caps[1]
            count += 1
        out.append(s[last:])
        return out

    def _split_groups(self, string, maxsplit=0):
        s = str(string)
        out = []
        last = 0
        count = 0
        for m in self._all(s):
            if maxsplit > 0 and count >= maxsplit:
                break
            out.append(s[last:m._caps[0]])
            for gi in range(1, self.groups + 1):
                out.append(m.group(gi))
            last = m._caps[1]
            count += 1
        out.append(s[last:])
        return out

    def subn(self, repl, string, count=0):
        s = str(string)
        parts = []
        last = 0
        n = 0
        for m in self._all(s):
            if count > 0 and n >= count:
                break
            parts.append(s[last:m._caps[0]])
            if isinstance(repl, str):
                parts.append(m.expand(repl))
            else:
                parts.append(repl(m))
            last = m._caps[1]
            n += 1
        parts.append(s[last:])
        return ("".join(parts), n)

    def sub(self, repl, string, count=0):
        return self.subn(repl, string, count)[0]

    def scanner(self, string):
        return iter(self._all(string))


class Match:
    """The result of a successful match."""

    def __init__(self, re, string, caps, pos, endpos):
        self.re = re
        self.string = string
        self._caps = caps
        self.pos = pos
        self.endpos = endpos
        last = -1
        best_end = -1
        for g in range(1, re.groups + 1):
            if caps[2 * g + 1] >= 0 and caps[2 * g + 1] >= best_end:
                # The group that closed last (Python's `lastindex`).
                if caps[2 * g + 1] > best_end or last < 0:
                    last = g
                best_end = caps[2 * g + 1]
        self.lastindex = None if last < 0 else last
        self.lastgroup = None
        if last >= 0 and re._names[last] != "":
            self.lastgroup = re._names[last]

    def _index(self, g):
        if isinstance(g, str):
            if g not in self.re.groupindex:
                raise IndexError("no such group")
            return int(self.re.groupindex[g])
        n = int(g)
        if n < 0 or n > self.re.groups:
            raise IndexError("no such group")
        return n

    def group(self, g=0):
        i = self._index(g)
        s = self._caps[2 * i]
        e = self._caps[2 * i + 1]
        if s < 0 or e < 0:
            return None
        return self.string[s:e]

    def __getitem__(self, g):
        return self.group(g)

    def groups(self, default=None):
        out = []
        for i in range(1, self.re.groups + 1):
            g = self.group(i)
            out.append(default if g is None else g)
        return tuple(out)

    def groupdict(self, default=None):
        d = {}
        for name, idx in self.re.groupindex.items():
            g = self.group(idx)
            d[name] = default if g is None else g
        return d

    def start(self, g=0):
        return self._caps[2 * self._index(g)]

    def end(self, g=0):
        return self._caps[2 * self._index(g) + 1]

    def span(self, g=0):
        i = self._index(g)
        return (self._caps[2 * i], self._caps[2 * i + 1])

    def expand(self, template):
        out = []
        t = template
        i = 0
        n = len(t)
        while i < n:
            ch = t[i]
            if ch != "\\" or i + 1 >= n:
                out.append(ch)
                i += 1
                continue
            nx = t[i + 1]
            if nx == "g" and i + 2 < n and t[i + 2] == "<":
                j = t.find(">", i + 3)
                if j < 0:
                    raise error("missing >, unterminated name")
                name = t[i + 3:j]
                if name.isdigit():
                    g = self.group(int(name))
                else:
                    if name not in self.re.groupindex:
                        raise IndexError("unknown group name " + repr(name))
                    g = self.group(self.re.groupindex[name])
                out.append("" if g is None else g)
                i = j + 1
            elif nx.isdigit():
                j = i + 1
                while j < n and j < i + 3 and t[j].isdigit():
                    j += 1
                gnum = int(t[i + 1:j])
                if gnum > self.re.groups:
                    raise error("invalid group reference " + str(gnum))
                g = self.group(gnum)
                out.append("" if g is None else g)
                i = j
            elif nx == "n":
                out.append("\n")
                i += 2
            elif nx == "t":
                out.append("\t")
                i += 2
            elif nx == "r":
                out.append("\r")
                i += 2
            elif nx == "\\":
                out.append("\\")
                i += 2
            elif nx.isalpha():
                raise error("bad escape \\" + nx)
            else:
                out.append("\\" + nx)
                i += 2
        return "".join(out)

    def __bool__(self):
        return True

    def __repr__(self):
        return "<re.Match object; span=(" + str(self._caps[0]) + ", " + str(self._caps[1]) + "), match=" + repr(self.group(0)) + ">"


def _lat(b):
    """Bytes as text, one character per byte (and back with `_unlat`)."""
    return bytes(b).decode("latin-1")


def _unlat(s):
    return s.encode("latin-1")


class BytesMatch:
    """A match of a bytes pattern: the same as `Match`, with bytes."""

    def __init__(self, re, m):
        self.re = re
        self._m = m
        self.string = _unlat(m.string)
        self.pos = m.pos
        self.endpos = m.endpos
        self.lastindex = m.lastindex
        self.lastgroup = m.lastgroup

    def group(self, g=0):
        x = self._m.group(g)
        if x is None:
            return None
        return _unlat(x)

    def __getitem__(self, g):
        return self.group(g)

    def groups(self, default=None):
        out = []
        for i in range(1, self.re.groups + 1):
            g = self.group(i)
            out.append(default if g is None else g)
        return tuple(out)

    def groupdict(self, default=None):
        d = {}
        for name, idx in self.re.groupindex.items():
            g = self.group(idx)
            d[name] = default if g is None else g
        return d

    def start(self, g=0):
        return self._m.start(g)

    def end(self, g=0):
        return self._m.end(g)

    def span(self, g=0):
        return self._m.span(g)

    def expand(self, template):
        return _unlat(self._m.expand(_lat(template)))

    def __bool__(self):
        return True

    def __repr__(self):
        return "<re.Match object; span=(" + str(self._m._caps[0]) + ", " + str(self._m._caps[1]) + "), match=" + repr(self.group(0)) + ">"


class BytesPattern:
    """A compiled bytes pattern: the text engine over the bytes as latin-1,
    with ASCII classes, as CPython has for bytes."""

    def __init__(self, pattern, flags):
        self._p = Pattern(_lat(pattern), flags | ASCII)
        self.pattern = pattern
        self.flags = flags
        self.groups = self._p.groups
        self.groupindex = self._p.groupindex

    def __repr__(self):
        if self.flags == 0:
            return "re.compile(" + repr(self.pattern) + ")"
        return "re.compile(" + repr(self.pattern) + ", " + _flag_names(self.flags) + ")"

    def __eq__(self, other):
        return self.pattern == other.pattern and self.flags == other.flags

    def __hash__(self):
        return hash((self.pattern, self.flags))

    def _wrap(self, m):
        if m is None:
            return None
        return BytesMatch(self, m)

    def match(self, string, pos=0, endpos=None):
        return self._wrap(self._p.match(_lat(string), pos, endpos))

    def fullmatch(self, string, pos=0, endpos=None):
        return self._wrap(self._p.fullmatch(_lat(string), pos, endpos))

    def search(self, string, pos=0, endpos=None):
        return self._wrap(self._p.search(_lat(string), pos, endpos))

    def _all(self, string, pos=0, endpos=None):
        return [BytesMatch(self, m) for m in self._p._all(_lat(string), pos, endpos)]

    def finditer(self, string, pos=0, endpos=None):
        return iter(self._all(string, pos, endpos))

    def findall(self, string, pos=0, endpos=None):
        out = []
        for m in self._p.findall(_lat(string), pos, endpos):
            out.append(_unlat(m))
        return out

    def _findall_tuples(self, string):
        out = []
        for t in self._p._findall_tuples(_lat(string)):
            out.append(tuple([_unlat(x) for x in t]))
        return out

    def split(self, string, maxsplit=0):
        return [_unlat(x) for x in self._p.split(_lat(string), maxsplit)]

    def subn(self, repl, string, count=0):
        s = _lat(string)
        parts = []
        last = 0
        n = 0
        for m in self._p._all(s):
            if count > 0 and n >= count:
                break
            parts.append(_unlat(s[last:m._caps[0]]))
            if isinstance(repl, bytes):
                parts.append(_unlat(m.expand(_lat(repl))))
            else:
                parts.append(bytes(repl(BytesMatch(self, m))))
            last = m._caps[1]
            n += 1
        parts.append(_unlat(s[last:]))
        return (b"".join(parts), n)

    def sub(self, repl, string, count=0):
        return self.subn(repl, string, count)[0]


def _flag_names(flags):
    names = []
    pairs = [(IGNORECASE, "re.IGNORECASE"), (LOCALE, "re.LOCALE"), (MULTILINE, "re.MULTILINE"),
             (DOTALL, "re.DOTALL"), (VERBOSE, "re.VERBOSE"), (ASCII, "re.ASCII")]
    for p in pairs:
        if (flags & p[0]) != 0:
            names.append(p[1])
    if len(names) == 0:
        return "0"
    return "|".join(names)


_cache: dict[str, Pattern] = {}


_bcache: dict[str, BytesPattern] = {}


def compile(pattern, flags=0):
    """Compile `pattern` into a Pattern (cached)."""
    if isinstance(pattern, Pattern):
        return pattern
    if isinstance(pattern, BytesPattern):
        return pattern
    # Bytes when the compiler knows it is bytes; a value of no fixed type
    # goes as text, as before.
    if __zy_static_bytes(pattern):
        return _compile_bytes(pattern, int(flags))
    if isinstance(pattern, str):
        return _compile_text(str(pattern), int(flags))
    # A value of no fixed type that holds the text: compiled as text.
    return _compile_text(str(pattern), int(flags))


def _compile_text(pattern, flags):
    key = str(flags) + ":" + pattern
    if key in _cache:
        return _cache[key]
    p = Pattern(pattern, flags)
    if len(_cache) > 512:
        _cache.clear()
    _cache[key] = p
    return p


def _compile_bytes(pattern, flags):
    key = str(flags) + ":" + _lat(pattern)
    if key in _bcache:
        return _bcache[key]
    p = BytesPattern(pattern, flags)
    if len(_bcache) > 512:
        _bcache.clear()
    _bcache[key] = p
    return p


def match(pattern, string, flags=0):
    return compile(pattern, flags).match(string)


def fullmatch(pattern, string, flags=0):
    return compile(pattern, flags).fullmatch(string)


def search(pattern, string, flags=0):
    return compile(pattern, flags).search(string)


def findall(pattern, string, flags=0):
    return compile(pattern, flags).findall(string)


def _findall_tuples(pattern, string, flags=0):
    return compile(pattern, flags)._findall_tuples(string)


def finditer(pattern, string, flags=0):
    return compile(pattern, flags).finditer(string)


def split(pattern, string, maxsplit=0, flags=0):
    return compile(pattern, flags).split(string, maxsplit)


def _split_groups(pattern, string, maxsplit=0, flags=0):
    return compile(pattern, flags)._split_groups(string, maxsplit)


def sub(pattern, repl, string, count=0, flags=0):
    return compile(pattern, flags).sub(repl, string, count)


def subn(pattern, repl, string, count=0, flags=0):
    return compile(pattern, flags).subn(repl, string, count)


def escape(pattern):
    """`pattern` with every special character backslash-escaped."""
    if __zy_static_bytes(pattern):
        return _unlat(_escape_text(_lat(pattern)))
    return _escape_text(pattern)


def _escape_text(pattern):
    # Lo mismo que CPython 3.7+: solo los caracteres especiales.
    special = "()[]{}?*+-|^$\\.&~# \t\n\r\v\f"
    out = []
    for ch in pattern:
        if ch in special:
            out.append("\\" + ch)
        else:
            out.append(ch)
    return "".join(out)


def purge():
    _cache.clear()
    _bcache.clear()
