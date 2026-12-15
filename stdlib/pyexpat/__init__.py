"""An XML parser with the interface of Expat (`pyexpat`).

`ParserCreate(encoding=None, namespace_separator=None)` gives a parser whose
handlers (`StartElementHandler`, `CharacterDataHandler`, ...) are called as
`Parse(data, isfinal)`/`ParseFile(file)` read the document: the XML
declaration, the DOCTYPE with its internal entity declarations, elements and
attributes (as a dict, or a flat list with `ordered_attributes`), text with
character and entity references, CDATA sections, comments and processing
instructions, and namespaces when a separator is given. Well-formedness
errors raise `ExpatError` with Expat's codes, messages and positions.
"""

from pyexpat import errors
from pyexpat import model

EXPAT_VERSION = "expat_2.7.1"
version_info = (2, 7, 1)
native_encoding = "UTF-8"
features = [("sizeof(XML_Char)", 1), ("sizeof(XML_LChar)", 1), ("XML_DTD", 0), ("XML_CONTEXT_BYTES", 1024), ("XML_NS", 0)]

XML_PARAM_ENTITY_PARSING_NEVER = 0
XML_PARAM_ENTITY_PARSING_UNLESS_STANDALONE = 1
XML_PARAM_ENTITY_PARSING_ALWAYS = 2


class ExpatError(Exception):
    """A document that is not well-formed: `code`, `lineno`, `offset`."""

    def __init__(self, msg: str, code: int = 0, lineno: int = 0, offset: int = 0):
        Exception.__init__(self, msg)
        self.code = code
        self.lineno = lineno
        self.offset = offset


error = ExpatError


def ErrorString(code):
    """The message of an Expat error code (None for an unknown one)."""
    if code in errors.messages:
        return errors.messages[code]
    return None


_PREDEFINED = {"lt": "<", "gt": ">", "amp": "&", "quot": '"', "apos": "'"}

_NAME_START = ":_"


def _is_name_start(c: str) -> bool:
    return c.isalpha() or c in _NAME_START or ord(c) > 127


def _is_name_char(c: str) -> bool:
    return c.isalnum() or c in ":_-." or ord(c) > 127


class XMLParserType:
    """A parser (`ParserCreate()`)."""

    def __init__(self, encoding=None, namespace_separator=None):
        self._encoding = encoding
        self._sep = namespace_separator
        self.buffer_text = False
        self.buffer_size = 8192
        self.buffer_used = 0
        self.ordered_attributes = False
        self.specified_attributes = False
        self.namespace_prefixes = False
        self.intern: dict[str, str] = {}
        self.ErrorCode = 0
        self.ErrorLineNumber = 1
        self.ErrorColumnNumber = 0
        self.ErrorByteIndex = -1
        self.CurrentLineNumber = 1
        self.CurrentColumnNumber = 0
        self.CurrentByteIndex = -1
        self.StartElementHandler = None
        self.EndElementHandler = None
        self.CharacterDataHandler = None
        self.ProcessingInstructionHandler = None
        self.CommentHandler = None
        self.StartCdataSectionHandler = None
        self.EndCdataSectionHandler = None
        self.StartNamespaceDeclHandler = None
        self.EndNamespaceDeclHandler = None
        self.XmlDeclHandler = None
        self.StartDoctypeDeclHandler = None
        self.EndDoctypeDeclHandler = None
        self.EntityDeclHandler = None
        self.NotationDeclHandler = None
        self.UnparsedEntityDeclHandler = None
        self.ElementDeclHandler = None
        self.AttlistDeclHandler = None
        self.DefaultHandler = None
        self.DefaultHandlerExpand = None
        self.ExternalEntityRefHandler = None
        self.SkippedEntityHandler = None
        self.NotStandaloneHandler = None
        self._base = None
        self._data: list[str] = []
        self._raw: list[bytes] = []
        self._done = False
        self._text = ""
        self._pos = 0
        self._entities: dict[str, str] = {}
        self._ns: list[list[tuple[str, str]]] = []
        self._pending: list[str] = []
        self._reparse = True

    # -- configuration -------------------------------------------------

    def SetBase(self, base):
        self._base = base

    def GetBase(self):
        return self._base

    def GetInputContext(self):
        return None

    def SetParamEntityParsing(self, flag):
        return 1

    def UseForeignDTD(self, flag=True):
        return None

    def GetReparseDeferralEnabled(self):
        return self._reparse

    def SetReparseDeferralEnabled(self, enabled):
        self._reparse = bool(enabled)

    def ExternalEntityParserCreate(self, context, encoding=None):
        p = XMLParserType(encoding, self._sep)
        p.StartElementHandler = self.StartElementHandler
        p.EndElementHandler = self.EndElementHandler
        p.CharacterDataHandler = self.CharacterDataHandler
        return p

    # -- input ------------------------------------------------------------

    def Parse(self, data, isfinal=False):
        """Feed `data` (text or bytes); the document is read when it is final."""
        if self._done:
            self._fail(36, 0)
        if isinstance(data, str):
            self._data.append(data)
        else:
            self._raw.append(bytes(data))
        if isfinal:
            self._done = True
            self._run()
        return 1

    def ParseFile(self, file):
        """Read the whole document from a file object."""
        data = file.read()
        return self.Parse(data, True)

    def _decode(self) -> str:
        raw = b"".join(self._raw)
        enc = self._encoding
        if enc is None:
            enc = "utf-8"
            if raw.startswith(b"<?xml"):
                end = raw.find(b"?>")
                head = raw[:end] if end >= 0 else raw
                k = head.find(b"encoding")
                if k >= 0:
                    rest = head[k + 8:].lstrip(b" =\t\r\n")
                    if rest[:1] in (b'"', b"'"):
                        q = rest[:1]
                        e = rest[1:].split(q)[0]
                        enc = e.decode("ascii").lower()
            if raw.startswith(b"\xef\xbb\xbf"):
                raw = raw[3:]
        if enc in ("utf8", "utf-8"):
            return raw.decode("utf-8")
        if enc in ("latin-1", "latin1", "iso-8859-1", "iso8859-1"):
            return raw.decode("latin-1")
        if enc in ("ascii", "us-ascii"):
            return raw.decode("ascii")
        return raw.decode(str(enc))

    # -- errors and positions ---------------------------------------------

    def _where(self, pos: int):
        line = self._text.count("\n", 0, pos) + 1
        col = pos - (self._text.rfind("\n", 0, pos) + 1)
        return line, col

    def _fail(self, code: int, pos: int):
        line, col = self._where(pos)
        self.ErrorCode = code
        self.ErrorLineNumber = line
        self.ErrorColumnNumber = col
        self.ErrorByteIndex = pos
        msg = errors.messages[code] if code in errors.messages else "error"
        raise ExpatError("%s: line %d, column %d" % (msg, line, col), code, line, col)

    def _at(self, pos: int):
        line, col = self._where(pos)
        self.CurrentLineNumber = line
        self.CurrentColumnNumber = col
        self.CurrentByteIndex = pos

    # -- text --------------------------------------------------------------

    def _chars(self, s: str):
        """Character data: buffered with `buffer_text`, otherwise reported
        a line at a time, as Expat does."""
        if s == "":
            return
        if self.buffer_text:
            self._pending.append(s)
            return
        if self.CharacterDataHandler is None:
            return
        start = 0
        n = len(s)
        i = 0
        while i < n:
            if s[i] == "\n":
                if i > start:
                    self.CharacterDataHandler(s[start:i])
                self.CharacterDataHandler("\n")
                start = i + 1
            i += 1
        if start < n:
            self.CharacterDataHandler(s[start:])

    def _flush(self):
        if self._pending:
            s = "".join(self._pending)
            self._pending = []
            if self.CharacterDataHandler is not None:
                self.CharacterDataHandler(s)

    def _ref(self, i: int) -> tuple:
        """The reference that starts at `i` (`&...;`): its text and the end."""
        t = self._text
        end = t.find(";", i)
        if end < 0:
            self._fail(4, i)
        name = t[i + 1:end]
        if name.startswith("#"):
            try:
                if name.startswith("#x"):
                    cp = int(name[2:], 16)
                else:
                    cp = int(name[1:])
            except ValueError:
                self._fail(4, i)
            if cp == 0 or cp > 0x10FFFF:
                self._fail(14, i)
            return chr(cp), end + 1
        if name in _PREDEFINED:
            return _PREDEFINED[name], end + 1
        if name in self._entities:
            return self._entities[name], end + 1
        if name == "" or not _is_name_start(name[0]):
            self._fail(4, i)
        self._fail(11, i)
        return "", end + 1

    # -- the document ----------------------------------------------------

    def _run(self):
        text = "".join(self._data) if self._data else self._decode()
        self._text = text.replace("\r\n", "\n").replace("\r", "\n")
        t = self._text
        n = len(t)
        i = 0
        stack: list[str] = []
        seen_root = False
        if t.startswith("<?xml") and (len(t) > 5 and t[5] in " \t\n"):
            i = self._xml_decl(0)
        while i < n:
            c = t[i]
            if c == "<":
                if t.startswith("<!--", i):
                    i = self._comment(i)
                elif t.startswith("<![CDATA[", i):
                    if not stack:
                        self._fail(2, i)
                    i = self._cdata(i)
                elif t.startswith("<!DOCTYPE", i):
                    if seen_root:
                        self._fail(2, i)
                    i = self._doctype(i)
                elif t.startswith("<?", i):
                    if t.startswith("<?xml", i) and i + 5 < n and t[i + 5] in " \t\n?":
                        self._fail(17, i)
                    i = self._pi(i)
                elif t.startswith("</", i):
                    i = self._end_tag(i, stack)
                    if not stack:
                        self._after_root(i)
                        return
                else:
                    if seen_root and not stack:
                        self._fail(9, i)
                    seen_root = True
                    i = self._start_tag(i, stack)
                    if not stack:
                        self._after_root(i)
                        return
            elif stack:
                j = i
                while j < n and t[j] != "<" and t[j] != "&":
                    j += 1
                # `]]>` is no character data: Expat's invalid token, at its `>`.
                k = t.find("]]>", i, j)
                if k >= 0:
                    if k > i:
                        self._at(i)
                        self._chars(t[i:k])
                    self._fail(4, k + 2)
                if j > i:
                    self._at(i)
                    self._chars(t[i:j])
                    i = j
                if i < n and t[i] == "&":
                    self._at(i)
                    s, i = self._ref(i)
                    if not self.buffer_text and self.CharacterDataHandler is not None:
                        self.CharacterDataHandler(s)
                    else:
                        self._chars(s)
            else:
                if c in " \t\n":
                    i += 1
                else:
                    if seen_root:
                        self._fail(9, i)
                    self._fail(2, i)
        if stack:
            self._fail(3, n)
        if not seen_root:
            self._fail(3, n)

    def _after_root(self, i: int):
        """Only comments, processing instructions and space may follow."""
        t = self._text
        n = len(t)
        while i < n:
            if t[i] in " \t\n":
                i += 1
            elif t.startswith("<!--", i):
                i = self._comment(i)
            elif t.startswith("<?", i):
                i = self._pi(i)
            else:
                self._fail(9, i)

    def _xml_decl(self, i: int) -> int:
        t = self._text
        end = t.find("?>", i)
        if end < 0:
            self._fail(5, i)
        body = t[i + 5:end]
        version = None
        encoding = None
        standalone = -1
        for key in ("version", "encoding", "standalone"):
            k = body.find(key)
            if k < 0:
                continue
            rest = body[k + len(key):].lstrip(" \t\n")
            if not rest.startswith("="):
                self._fail(30, i)
            rest = rest[1:].lstrip(" \t\n")
            if rest[:1] not in ('"', "'"):
                self._fail(30, i)
            q = rest[0]
            val = rest[1:].split(q)[0]
            if key == "version":
                version = val
            elif key == "encoding":
                encoding = val
            else:
                standalone = 1 if val == "yes" else 0
        if version is None:
            self._fail(30, i)
        if self.XmlDeclHandler is not None:
            self._at(i)
            self.XmlDeclHandler(version, encoding, standalone)
        return end + 2

    def _comment(self, i: int) -> int:
        t = self._text
        end = t.find("-->", i + 4)
        if end < 0:
            self._fail(5, i)
        body = t[i + 4:end]
        if "--" in body:
            self._fail(4, i + 4 + body.find("--") + 2)
        self._flush()
        if self.CommentHandler is not None:
            self._at(i)
            self.CommentHandler(body)
        return end + 3

    def _cdata(self, i: int) -> int:
        t = self._text
        end = t.find("]]>", i + 9)
        if end < 0:
            # (Expat finds it unclosed where the text ends.)
            self._fail(20, len(t))
        self._flush()
        self._at(i)
        if self.StartCdataSectionHandler is not None:
            self.StartCdataSectionHandler()
        self._chars(t[i + 9:end])
        self._flush()
        if self.EndCdataSectionHandler is not None:
            self.EndCdataSectionHandler()
        return end + 3

    def _pi(self, i: int) -> int:
        t = self._text
        end = t.find("?>", i + 2)
        if end < 0:
            self._fail(5, i)
        body = t[i + 2:end]
        k = 0
        while k < len(body) and body[k] not in " \t\n":
            k += 1
        target = body[:k]
        if target == "" or not _is_name_start(target[0]):
            self._fail(4, i + 2)
        data = body[k:].lstrip(" \t\n")
        self._flush()
        if self.ProcessingInstructionHandler is not None:
            self._at(i)
            self.ProcessingInstructionHandler(target, data)
        return end + 2

    def _quoted(self, s: str, k: int):
        """A quoted literal at `k` of `s`: its value and the index after it."""
        q = s[k]
        end = s.find(q, k + 1)
        if end < 0:
            return None, len(s)
        return s[k + 1:end], end + 1

    def _doctype(self, i: int) -> int:
        t = self._text
        n = len(t)
        k = i + 9
        while k < n and t[k] in " \t\n":
            k += 1
        s = k
        while k < n and _is_name_char(t[k]):
            k += 1
        name = t[s:k]
        if name == "":
            self._fail(2, i)
        while k < n and t[k] in " \t\n":
            k += 1
        sysid = None
        pubid = None
        if t.startswith("SYSTEM", k):
            k += 6
            while k < n and t[k] in " \t\n":
                k += 1
            sysid, k = self._quoted(t, k)
        elif t.startswith("PUBLIC", k):
            k += 6
            while k < n and t[k] in " \t\n":
                k += 1
            pubid, k = self._quoted(t, k)
            while k < n and t[k] in " \t\n":
                k += 1
            sysid, k = self._quoted(t, k)
        while k < n and t[k] in " \t\n":
            k += 1
        has_subset = 0
        subset = ""
        if k < n and t[k] == "[":
            has_subset = 1
            end = t.find("]", k)
            # A ']' inside a quoted literal of the subset does not end it.
            j = k + 1
            while j < n:
                if t[j] in "\"'":
                    q = t[j]
                    j = t.find(q, j + 1)
                    if j < 0:
                        self._fail(5, k)
                    j += 1
                    continue
                if t[j] == "]":
                    break
                j += 1
            end = j
            subset = t[k + 1:end]
            k = end + 1
            while k < n and t[k] in " \t\n":
                k += 1
        if k >= n or t[k] != ">":
            self._fail(2, k)
        self._at(i)
        if self.StartDoctypeDeclHandler is not None:
            self.StartDoctypeDeclHandler(name, sysid, pubid, has_subset)
        if subset:
            self._subset(subset, k)
        if self.EndDoctypeDeclHandler is not None:
            self.EndDoctypeDeclHandler()
        return k + 1

    def _subset(self, sub: str, at: int):
        """The internal subset: entity and notation declarations are read,
        the rest is skipped."""
        n = len(sub)
        k = 0
        while k < n:
            if sub.startswith("<!ENTITY", k):
                end = k + 8
                parts: list[str] = []
                quoted: list[str] = []
                while end < n and sub[end] != ">":
                    if sub[end] in "\"'":
                        v, end = self._quoted(sub, end)
                        quoted.append("" if v is None else v)
                        parts.append("\x00")
                        continue
                    if sub[end] in " \t\n":
                        end += 1
                        continue
                    s = end
                    while end < n and sub[end] not in " \t\n>\"'":
                        end += 1
                    parts.append(sub[s:end])
                is_pe = 0
                if parts and parts[0] == "%":
                    is_pe = 1
                    parts = parts[1:]
                name = parts[0] if parts else ""
                value = None
                sysid = None
                pubid = None
                notation = None
                qi = 0
                if len(parts) > 1 and parts[1] == "\x00":
                    value = quoted[0]
                elif len(parts) > 1 and parts[1] == "SYSTEM":
                    sysid = quoted[0] if quoted else None
                elif len(parts) > 1 and parts[1] == "PUBLIC":
                    pubid = quoted[0] if quoted else None
                    sysid = quoted[1] if len(quoted) > 1 else None
                if "NDATA" in parts:
                    j = parts.index("NDATA")
                    if j + 1 < len(parts):
                        notation = parts[j + 1]
                if value is not None and not is_pe:
                    self._entities[name] = self._expand_value(value)
                if self.EntityDeclHandler is not None:
                    self.EntityDeclHandler(name, is_pe, value, self._base, sysid, pubid, notation)
                k = end + 1
            elif sub.startswith("<!--", k):
                end = sub.find("-->", k)
                if self.CommentHandler is not None:
                    self.CommentHandler(sub[k + 4:end])
                k = end + 3
            elif sub.startswith("<!", k) or sub.startswith("<?", k):
                end = sub.find(">", k)
                if end < 0:
                    break
                k = end + 1
            else:
                k += 1

    def _expand_value(self, v: str) -> str:
        """An entity value: its character references replaced."""
        out: list[str] = []
        i = 0
        n = len(v)
        while i < n:
            if v.startswith("&#", i):
                end = v.find(";", i)
                name = v[i + 2:end]
                cp = int(name[1:], 16) if name.startswith("x") else int(name)
                out.append(chr(cp))
                i = end + 1
            else:
                out.append(v[i])
                i += 1
        return "".join(out)

    # -- elements ----------------------------------------------------------

    def _name_at(self, i: int):
        t = self._text
        n = len(t)
        if i >= n or not _is_name_start(t[i]):
            self._fail(4, i)
        j = i
        while j < n and _is_name_char(t[j]):
            j += 1
        return t[i:j], j

    def _attr_value(self, raw: str, at: int) -> str:
        out: list[str] = []
        i = 0
        n = len(raw)
        while i < n:
            c = raw[i]
            if c == "&":
                end = raw.find(";", i)
                if end < 0:
                    self._fail(4, at + i)
                save = self._text
                s, _ = self._ref_in(raw, i, at)
                out.append(s)
                i = end + 1
            elif c == "<":
                self._fail(4, at + i)
            elif c in "\t\n":
                out.append(" ")
                i += 1
            else:
                out.append(c)
                i += 1
        return "".join(out)

    def _ref_in(self, s: str, i: int, at: int):
        end = s.find(";", i)
        name = s[i + 1:end]
        if name.startswith("#"):
            cp = int(name[2:], 16) if name.startswith("#x") else int(name[1:])
            return chr(cp), end + 1
        if name in _PREDEFINED:
            return _PREDEFINED[name], end + 1
        if name in self._entities:
            return self._entities[name], end + 1
        self._fail(11, at + i)
        return "", end + 1

    def _start_tag(self, i: int, stack: list[str]) -> int:
        t = self._text
        n = len(t)
        name, k = self._name_at(i + 1)
        names: list[str] = []
        values: list[str] = []
        while True:
            s = k
            while k < n and t[k] in " \t\n":
                k += 1
            if k >= n:
                self._fail(5, i)
            if t[k] == ">" or t.startswith("/>", k):
                break
            if k == s:
                self._fail(4, k)
            name_at = k
            an, k = self._name_at(k)
            while k < n and t[k] in " \t\n":
                k += 1
            if k >= n or t[k] != "=":
                self._fail(4, k)
            k += 1
            while k < n and t[k] in " \t\n":
                k += 1
            if k >= n or t[k] not in "\"'":
                self._fail(4, k)
            q = t[k]
            end = t.find(q, k + 1)
            if end < 0:
                self._fail(5, i)
            if an in names:
                self._fail(8, name_at)
            names.append(an)
            values.append(self._attr_value(t[k + 1:end], k + 1))
            k = end + 1
        empty = t.startswith("/>", k)
        k = k + 2 if empty else k + 1
        self._flush()
        self._at(i)
        if self._sep is not None:
            ename, anames, avalues, decls = self._ns_start(name, names, values, i)
        else:
            ename = name
            anames = names
            avalues = values
            decls = []
        if self.StartElementHandler is not None:
            if self.ordered_attributes:
                flat: list[str] = []
                for x in range(len(anames)):
                    flat.append(anames[x])
                    flat.append(avalues[x])
                self.StartElementHandler(ename, flat)
            else:
                d: dict[str, str] = {}
                for x in range(len(anames)):
                    d[anames[x]] = avalues[x]
                self.StartElementHandler(ename, d)
        if empty:
            if self.EndElementHandler is not None:
                self.EndElementHandler(ename)
            if self._sep is not None:
                self._ns_end()
        else:
            stack.append(name)
        return k

    def _end_tag(self, i: int, stack: list[str]) -> int:
        t = self._text
        n = len(t)
        name, k = self._name_at(i + 2)
        while k < n and t[k] in " \t\n":
            k += 1
        if k >= n or t[k] != ">":
            self._fail(4, k)
        if not stack or stack[-1] != name:
            self._fail(7, i + 2)
        stack.pop()
        self._flush()
        self._at(i)
        ename = self._ns_name(name, True, i) if self._sep is not None else name
        if self.EndElementHandler is not None:
            self.EndElementHandler(ename)
        if self._sep is not None:
            self._ns_end()
        return k + 1

    # -- namespaces ----------------------------------------------------------

    def _lookup(self, prefix: str):
        for frame in reversed(self._ns):
            for p, u in reversed(frame):
                if p == prefix:
                    return u
        if prefix == "xml":
            return "http://www.w3.org/XML/1998/namespace"
        return None

    def _ns_name(self, qname: str, is_element: bool, at: int) -> str:
        sep = str(self._sep)
        if ":" in qname:
            prefix, local = qname.split(":", 1)
            uri = self._lookup(prefix)
            if uri is None:
                self._fail(27, at)
            if self.namespace_prefixes:
                return str(uri) + sep + local + sep + prefix
            return str(uri) + sep + local
        if is_element:
            uri = self._lookup("")
            if uri:
                return str(uri) + sep + qname
        return qname

    def _ns_start(self, name: str, names: list[str], values: list[str], at: int):
        frame: list[tuple[str, str]] = []
        anames: list[str] = []
        avalues: list[str] = []
        for x in range(len(names)):
            an = names[x]
            if an == "xmlns":
                frame.append(("", values[x]))
            elif an.startswith("xmlns:"):
                frame.append((an[6:], values[x]))
            else:
                anames.append(an)
                avalues.append(values[x])
        self._ns.append(frame)
        for p, u in frame:
            if self.StartNamespaceDeclHandler is not None:
                self.StartNamespaceDeclHandler(p if p else None, u if u else None)
        ename = self._ns_name(name, True, at)
        out_names = [self._ns_name(an, False, at) for an in anames]
        return ename, out_names, avalues, frame

    def _ns_end(self):
        frame = self._ns.pop()
        for p, u in reversed(frame):
            if self.EndNamespaceDeclHandler is not None:
                self.EndNamespaceDeclHandler(p if p else None)


def ParserCreate(encoding=None, namespace_separator=None, intern=None):
    """A new parser; with `namespace_separator`, names are `uri<sep>local`."""
    if namespace_separator is not None and len(namespace_separator) > 1:
        raise ValueError("namespace_separator must be at most one character, omitted, or None")
    p = XMLParserType(encoding, namespace_separator)
    if intern is not None:
        p.intern = intern
    return p
