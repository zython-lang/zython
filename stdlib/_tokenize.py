"""_tokenize: the tokenizer that `tokenize` builds on.

In CPython this is C (Python/Python-tokenize.c on top of Parser/lexer). The
module keeps one thing, `TokenizerIter(readline, *, extra_tokens,
encoding=None)`: an iterator of `(type, string, (srow, scol), (erow, ecol),
line)` tuples, as `tokenize.generate_tokens` and `tokenize.tokenize` read
them (always with `extra_tokens=True`: operators as OP, COMMENT, NL and the
NEWLINE/INDENT/DEDENT/ENDMARKER of the `tokenize` module).

This is the lexer of CPython 3.14 written by hand, state machine and all,
for that mode: f-strings and t-strings as FSTRING_*/TSTRING_* tokens (the
`{{` of a literal part, the nested format specifiers, `=`), triple-quoted
strings, `\\` continuations, open brackets giving NL. The `SyntaxError`s
carry the message, line and offset of the C ones, and `tokenize` turns them
into `TokenError`.
"""

import token

ENDMARKER = token.ENDMARKER
NAME = token.NAME
NUMBER = token.NUMBER
STRING = token.STRING
NEWLINE = token.NEWLINE
INDENT = token.INDENT
DEDENT = token.DEDENT
OP = token.OP
FSTRING_START = token.FSTRING_START
FSTRING_MIDDLE = token.FSTRING_MIDDLE
FSTRING_END = token.FSTRING_END
TSTRING_START = token.TSTRING_START
TSTRING_MIDDLE = token.TSTRING_MIDDLE
TSTRING_END = token.TSTRING_END
COMMENT = token.COMMENT
NL = token.NL

_TABSIZE = 8
_ALTTABSIZE = 1
_MAXINDENT = 100
_MAXLEVEL = 200
_MAXFSTRINGLEVEL = 150
_MAX_EXPR_NESTING = 3

_TWO_CHARS = ('!=', '%=', '&=', '**', '*=', '+=', '-=', '->', '//', '/=', ':=',
              '<<', '<=', '<>', '==', '>=', '>>', '@=', '^=', '|=')
_THREE_CHARS = ('**=', '//=', '<<=', '>>=')


def _isdigit(c):
    return c != '' and '0' <= c <= '9'


def _isxdigit(c):
    return c != '' and (('0' <= c <= '9') or ('a' <= c <= 'f') or ('A' <= c <= 'F'))


def _is_ident_start(c):
    return c != '' and (('a' <= c <= 'z') or ('A' <= c <= 'Z') or c == '_' or ord(c) >= 128)


def _is_ident_char(c):
    return c != '' and (('a' <= c <= 'z') or ('A' <= c <= 'Z') or ('0' <= c <= '9') or c == '_' or ord(c) >= 128)


def _blen(s):
    # The length of `s` in UTF-8 bytes: some of CPython's offsets are byte offsets.
    n = 0
    for ch in s:
        o = ord(ch)
        if o < 0x80:
            n += 1
        elif o < 0x800:
            n += 2
        elif o < 0x10000:
            n += 3
        else:
            n += 4
    return n


def _syntax_error(msg, lineno, offset, text):
    return SyntaxError(msg, ('<string>', lineno, offset, text, lineno, offset))


def _tab_error(msg, lineno, offset, text):
    return TabError(msg, ('<string>', lineno, offset, text, lineno, offset))


def _indentation_error(msg, lineno, offset, text):
    return IndentationError(msg, ('<string>', lineno, offset, text, lineno, offset))


class _Mode:
    # One entry of the stack of tokenizer modes: the bottom is the regular
    # code; each f-string/t-string being read pushes one, which is in
    # expression mode (`regular`) between its braces.
    def __init__(self):
        self.regular = True
        self.is_t = False
        self.quote = ''
        self.quote_size = 0
        self.raw = False
        self.start_line = 0
        self.start_col = 0
        self.first_line = 0
        self.curly_depth = 0
        self.expr_start_depth = -1
        self.in_format_spec = False


class TokenizerIter:
    def __init__(self, readline, *, extra_tokens, encoding=None):
        self.readline = readline
        self.extra_tokens = extra_tokens
        self.encoding = encoding
        self.line = ''
        self.pos = 0
        self.lineno = 0
        self.hist = []
        self.hist_first = 1
        self.start_null = True
        self.eof = False
        self.implicit_newline = False
        self.atbol = True
        self.level = 0
        self.pendin = 0
        self.indstack = [0]
        self.altindstack = [0]
        self.comment_newline = False
        self.first_lineno = 0
        self.mls = 0
        self.modes = [_Mode()]
        self.finished = False
        self.start_line = 0
        self.start_col = 0

    def __iter__(self):
        return self

    # ---- reading ----

    def _underflow(self):
        if self.eof:
            return False
        try:
            line = self.readline()
        except StopIteration:
            line = ''
        if isinstance(line, bytes):
            enc = self.encoding
            if enc is None:
                enc = 'utf-8'
            line = line.decode(enc)
        if line == '':
            self.eof = True
            return False
        if '\0' in line:
            raise _syntax_error('source code cannot contain null bytes', self.lineno + 1, 0, '')
        if line[-1] != '\n':
            line = line + '\n'
            self.implicit_newline = True
        else:
            self.implicit_newline = False
        self.lineno += 1
        if self.start_null and len(self.modes) == 1:
            self.hist = [line]
            self.hist_first = self.lineno
        else:
            self.hist.append(line)
        self.line = line
        self.pos = 0
        return True

    def _nextc(self):
        if self.pos < len(self.line):
            c = self.line[self.pos]
            self.pos += 1
            return c
        if not self._underflow():
            return ''
        self.pos = 1
        return self.line[0]

    def _backup(self, c):
        if c != '':
            self.pos -= 1

    def _set_start(self):
        # tok->start = tok->cur - 1 (the character just read)
        self.start_null = False
        self.start_line = self.lineno
        self.start_col = self.pos - 1

    def _set_start_here(self):
        self.start_null = False
        self.start_line = self.lineno
        self.start_col = self.pos

    def _slice(self, sl, sc, el, ec):
        if sl == el:
            i = sl - self.hist_first
            if 0 <= i < len(self.hist):
                return self.hist[i][sc:ec]
            return ''
        i = sl - self.hist_first
        j = el - self.hist_first
        if i < 0 or j >= len(self.hist):
            return ''
        parts = [self.hist[i][sc:]]
        k = i + 1
        while k < j:
            parts.append(self.hist[k])
            k += 1
        parts.append(self.hist[j][:ec])
        return ''.join(parts)

    # ---- errors ----

    def _error(self, msg, offset):
        # tok->lineno and the current line, offset in characters
        return _syntax_error(msg, self.lineno, offset, self.line.rstrip('\n'))

    def _error_at(self, msg, lineno, offset):
        i = lineno - self.hist_first
        text = ''
        if 0 <= i < len(self.hist):
            text = self.hist[i].rstrip('\n')
        return _syntax_error(msg, lineno, offset, text)

    def _eof_error(self, offset):
        e = SyntaxError('unexpected EOF in multi-line statement')
        e.lineno = self.lineno
        e.offset = offset
        return e

    def _kind(self, m):
        if m.is_t:
            return 't-string'
        return 'f-string'

    # ---- the iterator ----

    def __next__(self):
        if self.finished:
            raise StopIteration
        try:
            r = self._get()
        except BaseException:
            self.finished = True
            raise
        typ = r[0]
        sl = r[1]
        sc = r[2]
        el = r[3]
        ec = r[4]
        text = r[5]
        if typ == ENDMARKER:
            self.finished = True
        is_trailing = typ == ENDMARKER or (typ == DEDENT and self.eof)
        strlit = typ == STRING or typ == FSTRING_MIDDLE or typ == TSTRING_MIDDLE
        if is_trailing:
            line = ''
        elif strlit:
            line = ''.join(self.hist[self.mls:])
            if self.implicit_newline:
                line = line[:-1]
        else:
            line = self.line
            if self.implicit_newline:
                line = line[:-1]
        if is_trailing:
            sl = self.lineno + 1
            el = sl
            sc = 0
            ec = 0
        return (typ, text, (sl, sc), (el, ec), line)

    def _make(self, typ, sl, sc, el, ec):
        return (typ, sl, sc, el, ec, self._slice(sl, sc, el, ec))

    def _get(self):
        m = self.modes[-1]
        if m.regular:
            return self._get_normal(m)
        return self._get_fstring(m)

    # ---- regular mode ----

    def _indent_error(self):
        return _tab_error('inconsistent use of tabs and spaces in indentation',
                             self.lineno, len(self.line), self.line.rstrip('\n'))

    def _continuation_line(self):
        # After a backslash: the line must end there. Returns the next char
        # (already backed up), or raises.
        c = self._nextc()
        if c == '\r':
            c = self._nextc()
        if c != '\n':
            raise _syntax_error('unexpected character after line continuation character',
                                self.lineno, self._buffer_chars(), self.line.rstrip('\n'))
        c = self._nextc()
        if c == '':
            raise self._eof_error(self._buffer_bytes())
        self._backup(c)
        return c

    def _get_normal(self, m):
        extra = self.extra_tokens
        blankline = False
        while True:
            # nextline:
            self.start_null = True
            blankline = False
            if self.atbol:
                col = 0
                altcol = 0
                self.atbol = False
                cont_line_col = 0
                while True:
                    c = self._nextc()
                    if c == ' ':
                        col += 1
                        altcol += 1
                    elif c == '\t':
                        col = (col // _TABSIZE + 1) * _TABSIZE
                        altcol = (altcol // _ALTTABSIZE + 1) * _ALTTABSIZE
                    elif c == '\014':
                        col = 0
                        altcol = 0
                    elif c == '\\':
                        if cont_line_col == 0:
                            cont_line_col = col
                        c = self._continuation_line_indent()
                    else:
                        break
                self._backup(c)
                if c == '#' or c == '\n' or c == '\r':
                    blankline = True
                if (not blankline) and self.level == 0:
                    if cont_line_col != 0:
                        col = cont_line_col
                        altcol = cont_line_col
                    top = self.indstack[-1]
                    if col == top:
                        if altcol != self.altindstack[-1]:
                            raise self._indent_error()
                    elif col > top:
                        if len(self.indstack) >= _MAXINDENT:
                            raise _indentation_error('too many levels of indentation',
                                                self.lineno, len(self.line), self.line.rstrip('\n'))
                        if altcol <= self.altindstack[-1]:
                            raise self._indent_error()
                        self.pendin += 1
                        self.indstack.append(col)
                        self.altindstack.append(altcol)
                    else:
                        while len(self.indstack) > 1 and col < self.indstack[-1]:
                            self.pendin -= 1
                            self.indstack.pop()
                            self.altindstack.pop()
                        if col != self.indstack[-1]:
                            raise _indentation_error('unindent does not match any outer indentation level',
                                                self.lineno, len(self.line), self.line.rstrip('\n'))
                        if altcol != self.altindstack[-1]:
                            raise self._indent_error()

            self._set_start_here()

            # pending indents and dedents
            if self.pendin != 0:
                if self.pendin < 0:
                    self.pendin += 1
                    return self._make(DEDENT, self.lineno, self.pos, self.lineno, self.pos)
                self.pendin -= 1
                return (INDENT, self.lineno, 0, self.lineno, self.pos, self.line[:self.pos])

            # again:
            again = True
            while again:
                again = False
                self.start_null = True
                c = self._nextc()
                while c == ' ' or c == '\t' or c == '\014':
                    c = self._nextc()
                self._set_start()
                sl = self.start_line
                sc = self.start_col

                if c == '#':
                    while c != '' and c != '\n' and c != '\r':
                        c = self._nextc()
                    self._backup(c)
                    self.comment_newline = blankline
                    return self._make(COMMENT, sl, sc, self.lineno, self.pos)

                if c == '':
                    if self.level > 0:
                        raise self._eof_error(self._eof_offset())
                    return (ENDMARKER, self.lineno, self.pos, self.lineno, self.pos, '')

                # identifier, or the prefix of a string
                if _is_ident_start(c):
                    saw_b = False
                    saw_r = False
                    saw_u = False
                    saw_f = False
                    saw_t = False
                    plen = 0
                    pc = c
                    while True:
                        lc = pc.lower()
                        if lc == 'b' and not saw_b:
                            saw_b = True
                        elif lc == 'u' and not saw_u:
                            saw_u = True
                        elif lc == 'r' and not saw_r:
                            saw_r = True
                        elif lc == 'f' and not saw_f:
                            saw_f = True
                        elif lc == 't' and not saw_t:
                            saw_t = True
                        else:
                            break
                        plen += 1
                        pc = self._nextc()
                        if pc == '"' or pc == "'":
                            return self._string_after_prefix(pc, sl, sc, saw_b, saw_r, saw_u, saw_f, saw_t, plen)
                    c = pc
                    while _is_ident_char(c):
                        c = self._nextc()
                    self._backup(c)
                    return self._make(NAME, sl, sc, self.lineno, self.pos)

                if c == '\r':
                    c = self._nextc()

                # newline
                if c == '\n':
                    self.atbol = True
                    if blankline or self.level > 0:
                        self.comment_newline = False
                        return self._nl(sl, sc)
                    if self.comment_newline:
                        self.comment_newline = False
                        return self._nl(sl, sc)
                    # NEWLINE: the text is the end of line itself
                    ln = self.lineno
                    ecol = len(self.line)
                    if self.implicit_newline:
                        txt = self.line[sc:ecol - 1]
                    elif self.line[sc] == '\r':
                        txt = '\r\n'
                    else:
                        txt = '\n'
                    return (NEWLINE, ln, sc, ln, ecol, txt)

                # a period, or a number starting with one
                if c == '.':
                    c = self._nextc()
                    if _isdigit(c):
                        self._number_fraction(c)
                        return self._make(NUMBER, sl, sc, self.lineno, self.pos)
                    elif c == '.':
                        c = self._nextc()
                        if c == '.':
                            return self._make(OP, sl, sc, self.lineno, self.pos)
                        self._backup(c)
                        self._backup('.')
                    else:
                        self._backup(c)
                    return self._make(OP, sl, sc, self.lineno, self.pos)

                # number
                if _isdigit(c):
                    self._number(c)
                    return self._make(NUMBER, sl, sc, self.lineno, self.pos)

                # string
                if c == '"' or c == "'":
                    return self._string(c, sl, sc, 0)

                # line continuation
                if c == '\\':
                    self._continuation_line()
                    again = True
                    continue

                # punctuation of an f-string's expression
                if (c == ':' or c == '}' or c == '!' or c == '{') and len(self.modes) > 1 and m.expr_start_depth >= 0:
                    cursor = m.curly_depth
                    if c != '{':
                        cursor -= 1
                    if c == ':' and cursor == m.expr_start_depth:
                        m.regular = False
                        m.in_format_spec = True
                        return self._make(OP, sl, sc, self.lineno, self.pos)

                # two- and three-character operators
                c2 = self._nextc()
                if c2 != '' and (c + c2) in _TWO_CHARS:
                    c3 = self._nextc()
                    if c3 != '' and (c + c2 + c3) in _THREE_CHARS:
                        pass
                    else:
                        self._backup(c3)
                    return self._make(OP, sl, sc, self.lineno, self.pos)
                self._backup(c2)

                # brackets
                if c == '(' or c == '[' or c == '{':
                    if self.level >= _MAXLEVEL:
                        raise self._error('too many nested parentheses', self.pos)
                    self.level += 1
                    if len(self.modes) > 1:
                        m.curly_depth += 1
                elif c == ')' or c == ']' or c == '}':
                    if len(self.modes) > 1 and m.curly_depth == 0:
                        if c == '}':
                            raise self._error("%s: single '}' is not allowed" % self._kind(m), self.pos)
                        raise self._error("%s: unmatched '%s'" % (self._kind(m), c), self.pos)
                    if self.level > 0:
                        self.level -= 1
                    if len(self.modes) > 1:
                        m.curly_depth -= 1
                        if c == '}' and m.curly_depth == m.expr_start_depth:
                            m.expr_start_depth -= 1
                            m.regular = False
                            m.in_format_spec = False

                if c < ' ' or c == '\x7f':
                    raise self._error('invalid non-printable character U+%04X' % ord(c), self.pos)

                return self._make(OP, sl, sc, self.lineno, self.pos)
            # (a continuation line restarts the token)

    def _continuation_line_indent(self):
        # a backslash inside the indentation
        c = self._nextc()
        if c == '\r':
            c = self._nextc()
        if c != '\n':
            raise _syntax_error('unexpected character after line continuation character',
                                self.lineno, self._buffer_chars(), self.line.rstrip('\n'))
        c = self._nextc()
        if c == '':
            raise self._eof_error(0)
        self._backup(c)
        return c

    def _buffer_chars(self):
        # The characters CPython holds in its buffer: the lines since the
        # last time it started over.
        total = 0
        for ln in self.hist:
            total += len(ln)
        return total

    def _buffer_bytes(self):
        total = 0
        for ln in self.hist:
            total += _blen(ln)
        return total

    def _eof_offset(self):
        # CPython keeps the lines of an open f-string in its buffer: the
        # offset counts all of them (in bytes).
        if len(self.modes) > 1:
            return self._buffer_bytes()
        return 0

    def _nl(self, sl, sc):
        ln = self.lineno
        if self.implicit_newline:
            txt = ''
        elif self.line[sc] == '\r':
            txt = '\r\n'
        else:
            txt = '\n'
        return (NL, ln, sc, ln, self.pos, txt)

    # ---- numbers ----

    def _decimal_tail(self):
        while True:
            c = self._nextc()
            while _isdigit(c):
                c = self._nextc()
            if c != '_':
                break
            c = self._nextc()
            if not _isdigit(c):
                self._backup(c)
                raise self._error('invalid decimal literal', self.pos)
        return c

    def _number_end(self, c):
        # c is the character after the integer or fraction part: the
        # exponent and the imaginary suffix, then the end of the number.
        if c == 'e' or c == 'E':
            e = c
            c = self._nextc()
            if c == '+' or c == '-':
                c = self._nextc()
                if not _isdigit(c):
                    self._backup(c)
                    raise self._error('invalid decimal literal', self.pos)
            elif not _isdigit(c):
                self._backup(c)
                self._backup(e)
                return
            c = self._decimal_tail()
        if c == 'j' or c == 'J':
            c = self._nextc()
        self._backup(c)

    def _number_fraction(self, c):
        # c is the first digit after the point
        c = self._decimal_tail()
        self._number_end(c)

    def _number(self, c):
        if c == '0':
            c = self._nextc()
            if c == 'x' or c == 'X':
                c = self._nextc()
                while True:
                    if c == '_':
                        c = self._nextc()
                    if not _isxdigit(c):
                        self._backup(c)
                        raise self._error('invalid hexadecimal literal', self.pos)
                    c = self._nextc()
                    while _isxdigit(c):
                        c = self._nextc()
                    if c != '_':
                        break
                self._backup(c)
            elif c == 'o' or c == 'O':
                c = self._nextc()
                while True:
                    if c == '_':
                        c = self._nextc()
                    if c == '' or c < '0' or c >= '8':
                        if _isdigit(c):
                            raise self._error("invalid digit '%s' in octal literal" % c, self.pos)
                        self._backup(c)
                        raise self._error('invalid octal literal', self.pos)
                    c = self._nextc()
                    while c != '' and '0' <= c < '8':
                        c = self._nextc()
                    if c != '_':
                        break
                if _isdigit(c):
                    raise self._error("invalid digit '%s' in octal literal" % c, self.pos)
                self._backup(c)
            elif c == 'b' or c == 'B':
                c = self._nextc()
                while True:
                    if c == '_':
                        c = self._nextc()
                    if c != '0' and c != '1':
                        if _isdigit(c):
                            raise self._error("invalid digit '%s' in binary literal" % c, self.pos)
                        self._backup(c)
                        raise self._error('invalid binary literal', self.pos)
                    c = self._nextc()
                    while c == '0' or c == '1':
                        c = self._nextc()
                    if c != '_':
                        break
                if _isdigit(c):
                    raise self._error("invalid digit '%s' in binary literal" % c, self.pos)
                self._backup(c)
            else:
                while True:
                    if c == '_':
                        c = self._nextc()
                        if not _isdigit(c):
                            self._backup(c)
                            raise self._error('invalid decimal literal', self.pos)
                    if c != '0':
                        break
                    c = self._nextc()
                if _isdigit(c):
                    c = self._decimal_tail()
                if c == '.':
                    c = self._nextc()
                    if _isdigit(c):
                        c = self._decimal_tail()
                self._number_end(c)
        else:
            c = self._decimal_tail()
            if c == '.':
                c = self._nextc()
                if _isdigit(c):
                    c = self._decimal_tail()
            self._number_end(c)

    # ---- strings ----

    def _string_after_prefix(self, quote, sl, sc, saw_b, saw_r, saw_u, saw_f, saw_t, plen):
        # the prefix letters have been read, `quote` is next (already read)
        bad = ''
        if saw_u:
            if saw_b:
                bad = 'ub'
            elif saw_r:
                bad = 'ur'
            elif saw_f:
                bad = 'uf'
            elif saw_t:
                bad = 'ut'
        elif saw_b:
            if saw_f:
                bad = 'bf'
            elif saw_t:
                bad = 'bt'
        elif saw_f and saw_t:
            bad = 'ft'
        if bad != '':
            raise self._error_at("'%s' and '%s' prefixes are incompatible" % (bad[0], bad[1]), sl,
                                 _blen(self.line[:sc]) + 1)
        if saw_f or saw_t:
            return self._fstring_start(quote, sl, sc, saw_r, saw_t)
        return self._string(quote, sl, sc, plen)

    def _string(self, quote, sl, sc, plen):
        quote_size = 1
        end_quote_size = 0
        saw_escaped_quote = False
        self.first_lineno = self.lineno
        self.mls = self.lineno - self.hist_first
        c = self._nextc()
        if c == quote:
            c = self._nextc()
            if c == quote:
                quote_size = 3
            else:
                end_quote_size = 1
        if c != quote:
            self._backup(c)
        while end_quote_size != quote_size:
            c = self._nextc()
            if c == '' or (quote_size == 1 and c == '\n'):
                detected = self.lineno
                top = self.modes[-1]
                if len(self.modes) > 1 and top.quote == quote and top.quote_size == quote_size:
                    raise self._error_at("%s: expecting '}'" % self._kind(top), self.first_lineno, sc + 1)
                if quote_size == 3:
                    raise self._error_at('unterminated triple-quoted string literal (detected at line %d)' % detected,
                                         self.first_lineno, sc + 1)
                hint = ''
                if saw_escaped_quote:
                    hint = '; perhaps you escaped the end quote?'
                raise self._error_at('unterminated string literal (detected at line %d)%s' % (detected, hint),
                                     self.first_lineno, sc + 1)
            if c == quote:
                end_quote_size += 1
            else:
                end_quote_size = 0
                if c == '\\':
                    c = self._nextc()
                    if c == quote:
                        saw_escaped_quote = True
                    if c == '\r':
                        c = self._nextc()
        return self._make(STRING, sl, sc, self.lineno, self.pos)

    def _fstring_start(self, quote, sl, sc, raw, is_t):
        quote_size = 1
        self.first_lineno = self.lineno
        self.mls = self.lineno - self.hist_first
        after = self._nextc()
        if after == quote:
            after2 = self._nextc()
            if after2 == quote:
                quote_size = 3
            else:
                self._backup(after2)
                self._backup(after)
        if after != quote:
            self._backup(after)
        if len(self.modes) >= _MAXFSTRINGLEVEL:
            raise self._error('too many nested f-strings', self.pos)
        nm = _Mode()
        nm.regular = False
        nm.is_t = is_t
        nm.quote = quote
        nm.quote_size = quote_size
        nm.raw = raw
        nm.start_line = sl
        nm.start_col = sc
        nm.first_line = self.lineno
        self.modes.append(nm)
        if is_t:
            return self._make(TSTRING_START, sl, sc, self.lineno, self.pos)
        return self._make(FSTRING_START, sl, sc, self.lineno, self.pos)

    def _get_fstring(self, m):
        self._set_start_here()
        sl = self.lineno
        sc = self.pos
        self.first_lineno = self.lineno
        mid = TSTRING_MIDDLE if m.is_t else FSTRING_MIDDLE
        end = TSTRING_END if m.is_t else FSTRING_END
        kind = self._kind(m)

        start_char = self._nextc()
        if start_char == '{':
            peek1 = self._nextc()
            self._backup(peek1)
            self._backup(start_char)
            if peek1 != '{':
                m.expr_start_depth += 1
                if m.expr_start_depth >= _MAX_EXPR_NESTING:
                    raise self._error('%s: expressions nested too deeply' % kind, self.pos)
                m.regular = True
                return self._get_normal(m)
        else:
            self._backup(start_char)

        # the end of the string?
        i = 0
        is_end = True
        while i < m.quote_size:
            q = self._nextc()
            if q != m.quote:
                self._backup(q)
                is_end = False
                break
            i += 1
        if is_end:
            self.modes.pop()
            return self._make(end, sl, sc, self.lineno, self.pos)

        # f_string_middle:
        self.mls = self.lineno - self.hist_first
        end_quote_size = 0
        unicode_escape = False
        while end_quote_size != m.quote_size:
            c = self._nextc()
            in_format_spec = m.in_format_spec and m.expr_start_depth >= 0
            if c == '' or (m.quote_size == 1 and c == '\n'):
                if in_format_spec and c == '\n':
                    raise self._error('%s: newlines are not allowed in format specifiers for single quoted %ss' % (kind, kind),
                                      self.pos)
                detected = self.lineno
                if m.quote_size == 3:
                    raise self._error_at('unterminated triple-quoted %s literal (detected at line %d)' % (kind, detected),
                                         m.start_line, m.start_col + 1)
                raise self._error_at('unterminated %s literal (detected at line %d)' % (kind, detected),
                                     m.start_line, m.start_col + 1)
            if c == m.quote:
                end_quote_size += 1
                continue
            else:
                end_quote_size = 0
            if c == '{':
                peek = self._nextc()
                if peek != '{' or in_format_spec:
                    self._backup(peek)
                    self._backup(c)
                    m.expr_start_depth += 1
                    if m.expr_start_depth >= _MAX_EXPR_NESTING:
                        raise self._error('%s: expressions nested too deeply' % kind, self.pos)
                    m.regular = True
                    return self._make(mid, sl, sc, self.lineno, self.pos)
                return self._make(mid, sl, sc, self.lineno, self.pos - 1)
            elif c == '}':
                if unicode_escape:
                    return self._make(mid, sl, sc, self.lineno, self.pos)
                peek = self._nextc()
                cursor = m.curly_depth
                if peek == '}' and (not in_format_spec) and cursor == 0:
                    return self._make(mid, sl, sc, self.lineno, self.pos - 1)
                self._backup(peek)
                self._backup(c)
                m.regular = True
                return self._make(mid, sl, sc, self.lineno, self.pos)
            elif c == '\\':
                peek = self._nextc()
                if peek == '\r':
                    peek = self._nextc()
                if peek == '{' or peek == '}':
                    self._backup(peek)
                    continue
                if not m.raw:
                    if peek == 'N':
                        peek = self._nextc()
                        if peek == '{':
                            unicode_escape = True
                        else:
                            self._backup(peek)
        # the closing quotes belong to the FSTRING_END
        k = 0
        while k < m.quote_size:
            self._backup(m.quote)
            k += 1
        return self._make(mid, sl, sc, self.lineno, self.pos)
