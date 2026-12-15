"""zython.textbuf — piece-table text buffer, multi-cursor editing, undo/redo,
and incremental syntax highlighting for editors and IDEs.
"""


class _Piece:
    def __init__(self, source, start, length):
        # source: 0 = original buffer, 1 = add buffer
        self.source = source
        self.start = start
        self.length = length


class _EditOp:
    def __init__(self, kind, offset, text):
        # kind: 0 = insert, 1 = delete
        self.kind = kind
        self.offset = offset
        self.text = text


class PieceTable:
    """Piece-table text buffer with O(pieces) edits, line queries, and grouped undo/redo."""

    def __init__(self, initial=""):
        self._orig = initial
        self._add = []
        self._add_len = 0
        self._pieces = []
        if len(initial) > 0:
            self._pieces.append(_Piece(0, 0, len(initial)))
        self._length = len(initial)
        self._undo = []
        self._redo = []
        self._group = None
        self._version = 0

    def __len__(self):
        return self._length

    def version(self):
        return self._version

    def _add_str(self):
        return "".join(self._add)

    def _piece_text(self, p, add_s):
        if p.source == 0:
            return self._orig[p.start:p.start + p.length]
        return add_s[p.start:p.start + p.length]

    def text(self):
        add_s = self._add_str()
        parts = []
        for p in self._pieces:
            parts.append(self._piece_text(p, add_s))
        return "".join(parts)

    def slice(self, start, end):
        if start < 0:
            start = 0
        if end > self._length:
            end = self._length
        if end <= start:
            return ""
        add_s = self._add_str()
        out = []
        pos = 0
        for p in self._pieces:
            pend = pos + p.length
            if pend <= start:
                pos = pend
                continue
            if pos >= end:
                break
            lo = max(start, pos) - pos
            hi = min(end, pend) - pos
            if p.source == 0:
                out.append(self._orig[p.start + lo:p.start + hi])
            else:
                out.append(add_s[p.start + lo:p.start + hi])
            pos = pend
        return "".join(out)

    def _apply_insert(self, offset, text):
        if len(text) == 0:
            return
        if offset < 0:
            offset = 0
        if offset > self._length:
            offset = self._length
        add_start = self._add_len
        self._add.append(text)
        self._add_len += len(text)
        new_p = _Piece(1, add_start, len(text))
        if len(self._pieces) == 0:
            self._pieces.append(new_p)
            self._length += len(text)
            self._version += 1
            return
        pos = 0
        idx = 0
        while idx < len(self._pieces):
            p = self._pieces[idx]
            if offset == pos:
                # Merge adjacent append-only insert if possible
                if idx > 0:
                    prev = self._pieces[idx - 1]
                    if prev.source == 1 and prev.start + prev.length == add_start:
                        prev.length += len(text)
                        self._length += len(text)
                        self._version += 1
                        return
                self._pieces.insert(idx, new_p)
                self._length += len(text)
                self._version += 1
                return
            if offset < pos + p.length:
                left_len = offset - pos
                right_len = p.length - left_len
                left = _Piece(p.source, p.start, left_len)
                right = _Piece(p.source, p.start + left_len, right_len)
                self._pieces[idx] = left
                self._pieces.insert(idx + 1, new_p)
                self._pieces.insert(idx + 2, right)
                self._length += len(text)
                self._version += 1
                return
            pos += p.length
            idx += 1
        # Append at end
        last = self._pieces[len(self._pieces) - 1]
        if last.source == 1 and last.start + last.length == add_start:
            last.length += len(text)
        else:
            self._pieces.append(new_p)
        self._length += len(text)
        self._version += 1

    def _apply_delete(self, offset, length):
        if length <= 0 or offset >= self._length:
            return ""
        if offset < 0:
            length += offset
            offset = 0
        if offset + length > self._length:
            length = self._length - offset
        if length <= 0:
            return ""
        removed = self.slice(offset, offset + length)
        end = offset + length
        new_pieces = []
        pos = 0
        for p in self._pieces:
            pend = pos + p.length
            if pend <= offset or pos >= end:
                new_pieces.append(p)
            else:
                if pos < offset:
                    new_pieces.append(_Piece(p.source, p.start, offset - pos))
                if pend > end:
                    cut = end - pos
                    new_pieces.append(_Piece(p.source, p.start + cut, pend - end))
            pos = pend
        self._pieces = new_pieces
        self._length -= length
        self._version += 1
        return removed

    def _record(self, op):
        self._redo = []
        if self._group is not None:
            self._group.append(op)
        else:
            self._undo.append([op])

    def begin_group(self):
        if self._group is None:
            self._group = []

    def end_group(self):
        if self._group is not None:
            if len(self._group) > 0:
                self._undo.append(self._group)
            self._group = None

    def insert(self, offset, text):
        if len(text) == 0:
            return
        if offset < 0:
            offset = 0
        if offset > self._length:
            offset = self._length
        self._apply_insert(offset, text)
        self._record(_EditOp(0, offset, text))

    def delete(self, offset, length):
        removed = self._apply_delete(offset, length)
        if len(removed) > 0:
            self._record(_EditOp(1, offset, removed))
        return removed

    def undo(self):
        if len(self._undo) == 0:
            return False
        ops = self._undo.pop()
        i = len(ops) - 1
        while i >= 0:
            op = ops[i]
            if op.kind == 0:
                self._apply_delete(op.offset, len(op.text))
            else:
                self._apply_insert(op.offset, op.text)
            i -= 1
        self._redo.append(ops)
        return True

    def redo(self):
        if len(self._redo) == 0:
            return False
        ops = self._redo.pop()
        for op in ops:
            if op.kind == 0:
                self._apply_insert(op.offset, op.text)
            else:
                self._apply_delete(op.offset, len(op.text))
        self._undo.append(ops)
        return True

    def lines(self):
        return self.text().split("\n")

    def line_count(self):
        return len(self.lines())

    def line_text(self, line_index):
        ls = self.lines()
        if line_index < 0 or line_index >= len(ls):
            return ""
        return ls[line_index]

    def offset_to_line_col(self, offset):
        if offset < 0:
            offset = 0
        if offset > self._length:
            offset = self._length
        prefix = self.slice(0, offset)
        line = prefix.count("\n")
        nl = prefix.rfind("\n")
        col = offset if nl < 0 else (len(prefix) - nl - 1)
        return (line, col)

    def line_col_to_offset(self, line, col):
        ls = self.lines()
        if line < 0:
            return 0
        if line >= len(ls):
            return self._length
        off = 0
        for i in range(line):
            off += len(ls[i]) + 1
        c = max(0, min(col, len(ls[line])))
        return off + c


class Cursor:
    """A single cursor/selection with anchor and active head byte/char offsets."""

    def __init__(self, head, anchor=-1):
        self.head = head
        self.anchor = head if anchor < 0 else anchor

    def start(self):
        return min(self.head, self.anchor)

    def end(self):
        return max(self.head, self.anchor)

    def has_selection(self):
        return self.head != self.anchor


class MultiCursorEditor:
    """Multi-cursor editing over a `PieceTable` with atomic grouped undo."""

    def __init__(self, initial=""):
        self.buf = PieceTable(initial)
        self.cursors = [Cursor(0, 0)]

    def set_cursor(self, offset, anchor=-1):
        clamped = max(0, min(offset, len(self.buf)))
        anc = clamped if anchor < 0 else max(0, min(anchor, len(self.buf)))
        self.cursors = [Cursor(clamped, anc)]

    def add_cursor(self, offset, anchor=-1):
        clamped = max(0, min(offset, len(self.buf)))
        anc = clamped if anchor < 0 else max(0, min(anchor, len(self.buf)))
        self.cursors.append(Cursor(clamped, anc))
        self._normalize_cursors()

    def _normalize_cursors(self):
        self.cursors.sort(key=lambda c: (c.start(), c.end()))
        merged = []
        for c in self.cursors:
            if len(merged) == 0:
                merged.append(c)
            else:
                prev = merged[len(merged) - 1]
                if c.start() <= prev.end():
                    new_end = max(prev.end(), c.end())
                    merged[len(merged) - 1] = Cursor(new_end, prev.start())
                else:
                    merged.append(c)
        self.cursors = merged

    def insert_all(self, text):
        self.buf.begin_group()
        # Apply from right to left so earlier offsets stay valid
        n = len(self.cursors)
        deltas = [0] * n
        i = n - 1
        while i >= 0:
            c = self.cursors[i]
            s = c.start()
            e = c.end()
            if e > s:
                self.buf.delete(s, e - s)
            self.buf.insert(s, text)
            deltas[i] = len(text) - (e - s)
            i -= 1
        self.buf.end_group()
        shift = 0
        for i in range(n):
            c = self.cursors[i]
            pos = c.start() + shift + len(text)
            c.head = pos
            c.anchor = pos
            shift += deltas[i]

    def delete_backward_all(self):
        self.buf.begin_group()
        n = len(self.cursors)
        starts = [0] * n
        deltas = [0] * n
        i = n - 1
        while i >= 0:
            c = self.cursors[i]
            s = c.start()
            e = c.end()
            if e > s:
                self.buf.delete(s, e - s)
                starts[i] = s
                deltas[i] = -(e - s)
            elif s > 0:
                self.buf.delete(s - 1, 1)
                starts[i] = s - 1
                deltas[i] = -1
            else:
                starts[i] = 0
                deltas[i] = 0
            i -= 1
        self.buf.end_group()
        shift = 0
        for i in range(n):
            pos = max(0, starts[i] + shift)
            self.cursors[i].head = pos
            self.cursors[i].anchor = pos
            shift += deltas[i]

    def undo(self):
        return self.buf.undo()

    def redo(self):
        return self.buf.redo()

    def text(self):
        return self.buf.text()


class TokenSpan:
    def __init__(self, start, end, kind):
        self.start = start
        self.end = end
        self.kind = kind


_PY_KEYWORDS = {
    "False", "None", "True", "and", "as", "assert", "async", "await",
    "break", "class", "continue", "def", "del", "elif", "else", "except",
    "finally", "for", "from", "global", "if", "import", "in", "is",
    "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try",
    "while", "with", "yield", "match", "case", "type",
}


class Highlighter:
    """Incremental line-based syntax highlighter preserving multi-line string state."""

    def __init__(self, keywords=None):
        self._kw = _PY_KEYWORDS if keywords is None else keywords
        self._line_cache = []
        self._end_state = []

    def invalidate_from(self, line_index):
        if line_index <= 0:
            self._line_cache = []
            self._end_state = []
        elif line_index < len(self._line_cache):
            self._line_cache = self._line_cache[:line_index]
            self._end_state = self._end_state[:line_index]

    def highlight_line(self, line, state_in=0):
        # state: 0 = normal, 1 = inside ''', 2 = inside """
        spans = []
        n = len(line)
        i = 0
        state = state_in
        while i < n:
            if state != 0:
                q = "'''" if state == 1 else '"""'
                end = line.find(q, i)
                if end < 0:
                    spans.append(TokenSpan(i, n, "string"))
                    return spans, state
                spans.append(TokenSpan(i, end + 3, "string"))
                i = end + 3
                state = 0
                continue
            ch = line[i]
            if ch == " " or ch == "\t" or ch == "\r":
                i += 1
                continue
            if ch == "#":
                spans.append(TokenSpan(i, n, "comment"))
                break
            if ch == "'" or ch == '"':
                if line[i:i + 3] == ch * 3:
                    st = 1 if ch == "'" else 2
                    end = line.find(ch * 3, i + 3)
                    if end < 0:
                        spans.append(TokenSpan(i, n, "string"))
                        return spans, st
                    spans.append(TokenSpan(i, end + 3, "string"))
                    i = end + 3
                    continue
                j = i + 1
                while j < n:
                    if line[j] == "\\" and j + 1 < n:
                        j += 2
                        continue
                    if line[j] == ch:
                        j += 1
                        break
                    j += 1
                spans.append(TokenSpan(i, j, "string"))
                i = j
                continue
            if ch >= "0" and ch <= "9":
                j = i + 1
                while j < n and (line[j].isalnum() or line[j] == "." or line[j] == "_"):
                    j += 1
                spans.append(TokenSpan(i, j, "number"))
                i = j
                continue
            if ch.isalpha() or ch == "_":
                j = i + 1
                while j < n and (line[j].isalnum() or line[j] == "_"):
                    j += 1
                word = line[i:j]
                kind = "keyword" if word in self._kw else "ident"
                spans.append(TokenSpan(i, j, kind))
                i = j
                continue
            spans.append(TokenSpan(i, i + 1, "punct"))
            i += 1
        return spans, state

    def highlight_lines(self, lines):
        out = []
        state = 0
        for idx in range(len(lines)):
            if idx < len(self._line_cache):
                prev_line, prev_in, prev_spans = self._line_cache[idx]
                if prev_line == lines[idx] and prev_in == state:
                    out.append(prev_spans)
                    state = self._end_state[idx]
                    continue
            spans, next_state = self.highlight_line(lines[idx], state)
            if idx < len(self._line_cache):
                self._line_cache[idx] = (lines[idx], state, spans)
                self._end_state[idx] = next_state
            else:
                self._line_cache.append((lines[idx], state, spans))
                self._end_state.append(next_state)
            out.append(spans)
            state = next_state
        if len(self._line_cache) > len(lines):
            self._line_cache = self._line_cache[:len(lines)]
            self._end_state = self._end_state[:len(lines)]
        return out
