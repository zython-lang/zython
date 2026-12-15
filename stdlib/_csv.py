"""CSV parsing and writing (CPython's `_csv`, in Python).

The reader is `_csv.c`'s state machine, character by character; the writer
quotes and escapes as it does; dialects are validated with its messages.
`csv.py` (CPython's own) is built on this module.
"""

QUOTE_MINIMAL = 0
QUOTE_ALL = 1
QUOTE_NONNUMERIC = 2
QUOTE_NONE = 3
QUOTE_STRINGS = 4
QUOTE_NOTNULL = 5

_QUOTINGS = (QUOTE_MINIMAL, QUOTE_ALL, QUOTE_NONNUMERIC, QUOTE_NONE, QUOTE_STRINGS, QUOTE_NOTNULL)


class Error(Exception):
    pass


_dialects = {}
_field_limit = 128 * 1024

# The parser's states (`_csv.c`).
_START_RECORD = 0
_START_FIELD = 1
_ESCAPED_CHAR = 2
_IN_FIELD = 3
_IN_QUOTED_FIELD = 4
_ESCAPE_IN_QUOTED_FIELD = 5
_QUOTE_IN_QUOTED_FIELD = 6
_EAT_CRNL = 7
_AFTER_ESCAPED_CRNL = 8


def _type_name(v):
    return type(v).__name__


def _char(name, v, dflt, allow_none):
    if v is None:
        if allow_none:
            return None
        v = dflt
    if not isinstance(v, str):
        if allow_none:
            raise TypeError('"%s" must be a unicode character or None, not %s' % (name, _type_name(v)))
        raise TypeError('"%s" must be a unicode character, not %s' % (name, _type_name(v)))
    if len(v) != 1:
        if allow_none:
            raise TypeError('"%s" must be a unicode character or None, not a string of length %d' % (name, len(v)))
        raise TypeError('"%s" must be a unicode character, not a string of length %d' % (name, len(v)))
    return v


_NOT_GIVEN = object()


class Dialect:
    """CSV dialect

The Dialect type records CSV parsing and generation options.
"""

    def __init__(self, dialect=None, delimiter=_NOT_GIVEN, doublequote=_NOT_GIVEN, escapechar=_NOT_GIVEN,
                 lineterminator=_NOT_GIVEN, quotechar=_NOT_GIVEN, quoting=_NOT_GIVEN,
                 skipinitialspace=_NOT_GIVEN, strict=_NOT_GIVEN):
        if dialect is not None:
            if isinstance(dialect, str):
                dialect = get_dialect(dialect)

        def pick(name, given, dflt):
            if given is not _NOT_GIVEN:
                return given
            if dialect is not None and hasattr(dialect, name):
                return getattr(dialect, name)
            return dflt

        delim = pick("delimiter", delimiter, ",")
        dq = pick("doublequote", doublequote, True)
        esc = pick("escapechar", escapechar, None)
        lt = pick("lineterminator", lineterminator, "\r\n")
        qc = pick("quotechar", quotechar, '"')
        qu = pick("quoting", quoting, QUOTE_MINIMAL)
        sis = pick("skipinitialspace", skipinitialspace, False)
        st = pick("strict", strict, False)

        self._delimiter = _char("delimiter", delim, ",", False)
        self._escapechar = _char("escapechar", esc, None, True)
        self._quotechar = _char("quotechar", qc, '"', True)
        if not isinstance(lt, str):
            raise TypeError('"lineterminator" must be a string, not %s' % _type_name(lt))
        self._lineterminator = lt
        if not isinstance(qu, int) or isinstance(qu, bool) or qu not in _QUOTINGS:
            raise TypeError('bad "quoting" value')
        self._quoting = qu
        self._doublequote = bool(dq)
        self._skipinitialspace = bool(sis)
        self._strict = bool(st)
        if self._delimiter in "\r\n":
            raise ValueError("bad delimiter value")
        if self._quotechar is not None and self._quotechar in "\r\n":
            raise ValueError("bad quotechar value")
        if self._escapechar is not None and self._escapechar in "\r\n":
            raise ValueError("bad escapechar value")
        if self._lineterminator and self._delimiter in self._lineterminator:
            raise ValueError("bad delimiter or lineterminator value")
        if self._quotechar is not None and self._quotechar == self._delimiter:
            raise ValueError("bad delimiter or quotechar value")
        if self._escapechar is not None and self._escapechar == self._delimiter:
            raise ValueError("bad delimiter or escapechar value")
        if self._escapechar is not None and self._escapechar == self._quotechar:
            raise ValueError("bad escapechar or quotechar value")

    @property
    def delimiter(self):
        return self._delimiter

    @property
    def doublequote(self):
        return self._doublequote

    @property
    def escapechar(self):
        return self._escapechar

    @property
    def lineterminator(self):
        return self._lineterminator

    @property
    def quotechar(self):
        return self._quotechar

    @property
    def quoting(self):
        return self._quoting

    @property
    def skipinitialspace(self):
        return self._skipinitialspace

    @property
    def strict(self):
        return self._strict


def _make_dialect(dialect, kwargs):
    if isinstance(dialect, Dialect) and not kwargs:
        return dialect
    return Dialect(dialect, **kwargs)


class Reader:
    """CSV reader

Reader objects are responsible for reading and parsing tabular data
in CSV format.
"""

    def __init__(self, csvfile, dialect, kwargs):
        self.input_iter = iter(csvfile)
        self.dialect = _make_dialect(dialect, kwargs)
        self.line_num = 0
        self._fields = None
        self._field = []
        self._state = _START_RECORD
        self._unquoted = True

    def __iter__(self):
        return self

    def _reset(self):
        self._fields = []
        self._field = []
        self._state = _START_RECORD
        self._unquoted = True

    def _save_field(self):
        d = self.dialect
        text = "".join(self._field)
        if self._unquoted and len(self._field) == 0 and (d._quoting == QUOTE_NOTNULL or d._quoting == QUOTE_STRINGS):
            value = None
        elif self._unquoted and len(self._field) != 0 and (d._quoting == QUOTE_NONNUMERIC or d._quoting == QUOTE_STRINGS):
            value = float(text)
        else:
            value = text
        self._fields.append(value)
        self._field = []
        self._unquoted = True

    def _add_char(self, c):
        if len(self._field) >= _field_limit:
            raise Error("field larger than field limit (%d)" % _field_limit)
        self._field.append(c)

    def _process(self, c, eol):
        # (`eol`: the end of a line, the C module's EOL.)
        d = self.dialect
        st = self._state
        if st == _START_RECORD:
            if eol:
                return
            if c == "\n" or c == "\r":
                self._state = _EAT_CRNL
                return
            st = _START_FIELD
            self._state = _START_FIELD
        if st == _START_FIELD:
            if eol or c == "\n" or c == "\r":
                self._save_field()
                self._state = _START_RECORD if eol else _EAT_CRNL
            elif c == d._quotechar and d._quoting != QUOTE_NONE:
                self._unquoted = False
                self._state = _IN_QUOTED_FIELD
            elif c == d._escapechar:
                self._state = _ESCAPED_CHAR
            elif c == " " and d._skipinitialspace:
                pass
            elif c == d._delimiter:
                self._save_field()
            else:
                self._add_char(c)
                self._state = _IN_FIELD
            return
        if st == _ESCAPED_CHAR:
            if not eol and (c == "\n" or c == "\r"):
                self._add_char(c)
                self._state = _AFTER_ESCAPED_CRNL
                return
            if eol:
                c = "\n"
            self._add_char(c)
            self._state = _IN_FIELD
            return
        if st == _AFTER_ESCAPED_CRNL:
            if eol:
                return
            st = _IN_FIELD
        if st == _IN_FIELD:
            if eol or c == "\n" or c == "\r":
                self._save_field()
                self._state = _START_RECORD if eol else _EAT_CRNL
            elif c == d._escapechar:
                self._state = _ESCAPED_CHAR
            elif c == d._delimiter:
                self._save_field()
                self._state = _START_FIELD
            else:
                self._add_char(c)
            return
        if st == _IN_QUOTED_FIELD:
            if eol:
                pass
            elif c == d._escapechar:
                self._state = _ESCAPE_IN_QUOTED_FIELD
            elif c == d._quotechar and d._quoting != QUOTE_NONE:
                if d._doublequote:
                    self._state = _QUOTE_IN_QUOTED_FIELD
                else:
                    self._state = _IN_FIELD
            else:
                self._add_char(c)
            return
        if st == _ESCAPE_IN_QUOTED_FIELD:
            if eol:
                c = "\n"
            self._add_char(c)
            self._state = _IN_QUOTED_FIELD
            return
        if st == _QUOTE_IN_QUOTED_FIELD:
            if not eol and d._quoting != QUOTE_NONE and c == d._quotechar:
                self._add_char(c)
                self._state = _IN_QUOTED_FIELD
            elif not eol and c == d._delimiter:
                self._save_field()
                self._state = _START_FIELD
            elif eol or c == "\n" or c == "\r":
                self._save_field()
                self._state = _START_RECORD if eol else _EAT_CRNL
            elif not d._strict:
                self._add_char(c)
                self._state = _IN_FIELD
            else:
                raise Error("'%s' expected after '%s'" % (d._delimiter, d._quotechar))
            return
        if st == _EAT_CRNL:
            if eol:
                self._state = _START_RECORD
            elif c == "\n" or c == "\r":
                pass
            else:
                raise Error("new-line character seen in unquoted field - do you need to open the file with newline=''?")
            return

    def __next__(self):
        self._reset()
        while True:
            try:
                line = next(self.input_iter)
            except StopIteration:
                if len(self._field) != 0 or self._state == _IN_QUOTED_FIELD:
                    if self.dialect._strict:
                        raise Error("unexpected end of data")
                    self._save_field()
                    break
                raise
            if not isinstance(line, str):
                raise Error("iterator should return strings, not %s (the file should be opened in text mode)" % _type_name(line))
            self.line_num += 1
            for c in line:
                self._process(c, False)
            self._process("", True)
            if self._state == _START_RECORD:
                break
        fields = self._fields
        self._fields = None
        return fields


class Writer:
    """CSV writer

Writer objects are responsible for generating tabular data
in CSV format from sequence input.
"""

    def __init__(self, fileobj, dialect, kwargs):
        try:
            self._write = fileobj.write
        except AttributeError:
            raise TypeError('argument 1 must have a "write" method') from None
        self.dialect = _make_dialect(dialect, kwargs)

    def _append(self, out, field, quoted):
        d = self.dialect
        lt = d._lineterminator
        data = []
        for c in field:
            want_escape = False
            if c == d._delimiter or c == d._escapechar or c == d._quotechar or c == "\n" or c == "\r" or c in lt:
                if d._quoting == QUOTE_NONE:
                    want_escape = True
                else:
                    if c == d._quotechar:
                        if d._doublequote:
                            data.append(d._quotechar)
                        else:
                            want_escape = True
                    elif c == d._escapechar:
                        want_escape = True
                    if not want_escape:
                        quoted = True
                if want_escape:
                    if d._escapechar is None:
                        raise Error("need to escape, but no escapechar set")
                    data.append(d._escapechar)
            data.append(c)
        if quoted and d._quotechar is None:
            raise Error("need to escape, but no escapechar set")
        text = "".join(data)
        if quoted:
            text = d._quotechar + text + d._quotechar
        out.append(text)

    def writerow(self, row):
        """Construct and write a CSV record from an iterable of fields."""
        d = self.dialect
        try:
            fields = iter(row)
        except TypeError:
            raise Error("iterable expected, not %s" % _type_name(row)) from None
        out = []
        for field in fields:
            if d._quoting == QUOTE_NONNUMERIC:
                quoted = not isinstance(field, (int, float))
            elif d._quoting == QUOTE_ALL:
                quoted = True
            elif d._quoting == QUOTE_STRINGS:
                quoted = isinstance(field, str)
            elif d._quoting == QUOTE_NOTNULL:
                quoted = field is not None
            else:
                quoted = False
            if field is None:
                text = ""
            elif isinstance(field, str):
                text = field
            else:
                text = str(field)
            self._append(out, text, quoted)
        if len(out) == 1 and out[0] == "":
            if d._quoting == QUOTE_NONE:
                raise Error("single empty field record must be quoted")
            out[0] = d._quotechar + d._quotechar
        return self._write(d._delimiter.join(out) + d._lineterminator)

    def writerows(self, rows):
        """Construct and write a series of iterables to a csv file."""
        for row in rows:
            self.writerow(row)


def reader(csvfile, dialect=None, **fmtparams):
    """    csv_reader = reader(iterable [, dialect='excel']
                        [optional keyword args])
    for row in csv_reader:
        process(row)
"""
    return Reader(csvfile, dialect, fmtparams)


def writer(fileobj, dialect=None, **fmtparams):
    """    csv_writer = csv.writer(fileobj [, dialect='excel']
                            [optional keyword args])
    for row in sequence:
        csv_writer.writerow(row)
"""
    return Writer(fileobj, dialect, fmtparams)


def register_dialect(name, dialect=None, **fmtparams):
    """Create a mapping from a string name to a dialect class."""
    if not isinstance(name, str):
        raise TypeError("dialect name must be a string")
    _dialects[name] = _make_dialect(dialect, fmtparams)


def unregister_dialect(name):
    """Delete the name/dialect mapping associated with a string name."""
    if name not in _dialects:
        raise Error("unknown dialect")
    del _dialects[name]


def get_dialect(name):
    """Return the dialect instance associated with name."""
    if name not in _dialects:
        raise Error("unknown dialect")
    return _dialects[name]


def list_dialects():
    """Return a list of all known dialect names."""
    return list(_dialects)


def field_size_limit(*args):
    """Sets an upper limit on parsed fields.

Returns old limit. If limit is not given, no new limit is set and
the old limit is returned"""
    global _field_limit
    if len(args) > 1:
        raise TypeError("field_size_limit expected at most 1 argument, got %d" % len(args))
    old = _field_limit
    if args:
        limit = args[0]
        if not isinstance(limit, int):
            raise TypeError("limit must be an integer")
        _field_limit = limit
    return old
