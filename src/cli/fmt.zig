//! `zy fmt`: the standard layout of Python source.
//!
//! It normalizes without restyling, so it never changes what a program means:
//! indentation is 4 spaces per level, trailing whitespace goes, a comma is
//! followed by one space and preceded by none, brackets hug what they hold,
//! runs of spaces become one, an inline comment sits two spaces after the code
//! and starts with `# `, at most two blank lines at the top level and one in
//! a block, two blank lines before a top-level `def`/`class` and one before a
//! method. Strings (also triple-quoted ones that span lines) and the lines
//! inside brackets keep their own text and indentation.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;

pub const Error = error{ OutOfMemory, Unbalanced };

const Line = struct {
    /// The text without its leading whitespace and without the newline.
    text: []const u8,
    /// Leading whitespace width (tabs count to the next multiple of 8).
    width: usize,
    /// Continues a bracket or a triple-quoted string of an earlier line:
    /// its text is kept as written.
    continued: bool,
    /// Inside a string: written exactly as it was.
    verbatim: bool,
    blank: bool,
};

/// Whether the string whose quote is at `i` has an `f`/`t` prefix (its
/// `{...}` hold expressions, which may have strings of their own).
fn isFString(s: []const u8, i: usize) bool {
    var j = i;
    var f = false;
    while (j > 0 and j + 3 > i and std.ascii.isAlphabetic(s[j - 1])) : (j -= 1) {
        const c = std.ascii.toLower(s[j - 1]);
        if (c == 'f' or c == 't') f = true;
        if (c != 'f' and c != 't' and c != 'r' and c != 'b' and c != 'u') return false;
    }
    if (j > 0 and (std.ascii.isAlphanumeric(s[j - 1]) or s[j - 1] == '_')) return false;
    return f;
}

/// The end (just past the closing quote) of the string whose opening quote
/// is at `i`; null when it is still open at the end of the line.
fn skipString(s: []const u8, i: usize) ?usize {
    const q = s[i];
    const triple = i + 2 < s.len and s[i + 1] == q and s[i + 2] == q;
    const fstr = isFString(s, i);
    var j = i + @as(usize, if (triple) 3 else 1);
    var braces: usize = 0;
    while (j < s.len) {
        const c = s[j];
        if (braces > 0) {
            // An expression of an f-string: its own strings and brackets.
            if (c == '"' or c == '\'') {
                j = skipString(s, j) orelse return null;
                continue;
            }
            if (c == '{' or c == '[' or c == '(') braces += 1;
            if (c == '}' or c == ']' or c == ')') braces -= 1;
            j += 1;
            continue;
        }
        if (c == '\\') {
            j += 2;
            continue;
        }
        if (fstr and c == '{') {
            if (j + 1 < s.len and s[j + 1] == '{') {
                j += 2;
                continue;
            }
            braces = 1;
            j += 1;
            continue;
        }
        if (c == q) {
            if (!triple) return j + 1;
            if (j + 2 < s.len and s[j + 1] == q and s[j + 2] == q) return j + 3;
        }
        j += 1;
    }
    return null;
}

/// A string still open at the end of a line: its quote, and whether it is
/// triple-quoted (a one-line string continues after a backslash-newline).
const Open = struct { q: u8, triple: bool };

/// Tracks brackets and strings over one line, starting inside `open` if it
/// is set; leaves in it the string still open at the end.
fn scanLine(s: []const u8, depth: *usize, open: *?Open) void {
    var i: usize = 0;
    while (i < s.len) {
        if (open.*) |o| {
            if (s[i] == '\\') {
                // A backslash at the very end continues a one-line string.
                if (i + 1 >= s.len) return;
                i += 2;
                continue;
            }
            if (o.triple) {
                if (i + 2 < s.len and s[i] == o.q and s[i + 1] == o.q and s[i + 2] == o.q) {
                    open.* = null;
                    i += 3;
                    continue;
                }
            } else if (s[i] == o.q) {
                open.* = null;
                i += 1;
                continue;
            }
            i += 1;
            continue;
        }
        const ch = s[i];
        if (ch == '#') return;
        if (ch == '"' or ch == '\'') {
            if (skipString(s, i)) |e| {
                i = e;
                continue;
            }
            const triple = i + 2 < s.len and s[i + 1] == ch and s[i + 2] == ch;
            // Not closed on this line: the rest of it is inside.
            open.* = .{ .q = ch, .triple = triple };
            break;
        }
        if (ch == '(' or ch == '[' or ch == '{') depth.* += 1;
        if (ch == ')' or ch == ']' or ch == '}') depth.* -|= 1;
        i += 1;
    }
    // A one-line string not continued: unterminated (left to the parser).
    if (open.*) |o| if (!o.triple and !(s.len > 0 and s[s.len - 1] == '\\')) {
        open.* = null;
    };
}

pub fn format(a: std.mem.Allocator, src: []const u8) Error![]u8 {
    var lines = std.ArrayList(Line).empty;
    // Split into physical lines, noting which continue an open bracket or a
    // triple-quoted string.
    var depth: usize = 0;
    var open: ?Open = null;
    var it = std.mem.splitScalar(u8, src, '\n');
    var continued_next = false;
    while (it.next()) |raw0| {
        const raw = std.mem.trimEnd(u8, raw0, "\r");
        // Inside a string the line is part of its value: kept byte for byte.
        if (open != null) {
            scanLine(raw, &depth, &open);
            try lines.append(a, .{ .text = raw0, .width = 0, .continued = true, .verbatim = true, .blank = false });
            continued_next = open == null and depth == 0 and raw.len > 0 and raw[raw.len - 1] == '\\';
            continue;
        }
        var w: usize = 0;
        var k: usize = 0;
        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t')) : (k += 1) {
            w = if (raw[k] == '\t') (w / 8 + 1) * 8 else w + 1;
        }
        const was_cont = continued_next or depth > 0;
        scanLine(raw, &depth, &open);
        // A line that ends inside a string keeps its trailing whitespace.
        const body = if (open != null) raw[k..] else std.mem.trimEnd(u8, raw[k..], " \t");
        try lines.append(a, .{ .text = body, .width = w, .continued = was_cont, .verbatim = false, .blank = body.len == 0 });
        continued_next = open == null and body.len > 0 and body[body.len - 1] == '\\';
    }
    // A file that ends with a newline gives an empty last piece.
    if (lines.items.len > 0 and lines.items[lines.items.len - 1].blank and std.mem.endsWith(u8, src, "\n")) _ = lines.pop();

    var out = std.ArrayList(u8).empty;
    // Indentation levels: the widths seen, as a stack.
    var stack = std.ArrayList(usize).empty;
    try stack.append(a, 0);
    var pending_blank: usize = 0;
    var prev_kind: enum { none, code, deco, comment, opener } = .none;
    var prev_level: usize = 0;
    var first = true;
    var cont_shift: isize = 0;
    var opened = false;
    for (lines.items) |ln| {
        if (ln.verbatim) {
            try out.appendSlice(a, ln.text);
            try out.append(a, '\n');
            continue;
        }
        if (ln.continued) {
            // Kept as written, moved with its statement's new indentation.
            if (ln.text.len == 0) {
                try out.append(a, '\n');
                continue;
            }
            const nw: isize = @as(isize, @intCast(ln.width)) + cont_shift;
            try out.appendNTimes(a, ' ', @intCast(@max(nw, 0)));
            try out.appendSlice(a, ln.text);
            try out.append(a, '\n');
            continue;
        }
        if (ln.blank) {
            pending_blank += 1;
            continue;
        }
        // A comment takes the level of the deepest block it reaches, without
        // opening or closing one.
        if (ln.text[0] == '#') {
            var lv: usize = 0;
            for (stack.items, 0..) |sw, si| {
                if (sw <= ln.width) lv = si;
            }
            // The first lines of a block that has just opened.
            if (opened and ln.width > stack.items[stack.items.len - 1]) lv = stack.items.len;
            try out.appendNTimes(a, '\n', if (first) 0 else @min(pending_blank, if (lv == 0) @as(usize, 2) else 1));
            pending_blank = 0;
            try out.appendNTimes(a, ' ', lv * 4);
            try normalizeLine(a, &out, ln.text);
            try out.append(a, '\n');
            first = false;
            prev_kind = .comment;
            continue;
        }
        // The level of this line.
        while (stack.items.len > 1 and ln.width < stack.items[stack.items.len - 1]) _ = stack.pop();
        if (ln.width > stack.items[stack.items.len - 1]) try stack.append(a, ln.width);
        const level = stack.items.len - 1;
        cont_shift = @as(isize, @intCast(level * 4)) - @as(isize, @intCast(ln.width));
        const is_def = startsWord(ln.text, "def") or startsWord(ln.text, "class") or startsWord(ln.text, "async def");
        const is_deco = ln.text[0] == '@';
        // Blank lines before this one.
        var want = @min(pending_blank, if (level == 0) @as(usize, 2) else 1);
        if (!first and (is_def or is_deco) and prev_kind != .deco and prev_kind != .opener) {
            if (level == 0 and prev_kind != .comment) want = 2;
            if (level > 0 and prev_kind != .comment and prev_level >= level and want < 1) want = 1;
        }
        if (prev_kind == .opener) want = @min(want, 1);
        if (first) want = 0;
        try out.appendNTimes(a, '\n', want);
        pending_blank = 0;
        try out.appendNTimes(a, ' ', level * 4);
        try normalizeLine(a, &out, ln.text);
        try out.append(a, '\n');
        first = false;
        prev_level = level;
        prev_kind = if (is_deco) .deco else if (endsCode(ln.text, ':')) .opener else .code;
        opened = prev_kind == .opener;
    }
    return out.toOwnedSlice(a);
}

/// `zy fmt [--check] [paths]`: formats the files in place (a directory: its
/// `.py` and `.zy` files, recursively; none: the current directory). With
/// `--check`, nothing is written: it lists the files that would change and
/// fails if there are any. `-` formats standard input to standard output.
pub fn run(a: std.mem.Allocator, io: Io, args: []const []const u8, out: *Writer, err: *Writer) !u8 {
    var check = false;
    var paths = std.ArrayList([]const u8).empty;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--check")) {
            check = true;
        } else if (std.mem.eql(u8, arg, "-")) {
            var buf: [8192]u8 = undefined;
            var r = Io.File.stdin().readerStreaming(io, &buf);
            const src = try r.interface.allocRemaining(a, .limited(64 << 20));
            const res = format(a, src) catch src;
            if (check) return if (std.mem.eql(u8, res, src)) 0 else 1;
            try out.writeAll(res);
            return 0;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try err.print("error: unknown option '{s}' (zy fmt [--check] [paths])\n", .{arg});
            return 2;
        } else try paths.append(a, arg);
    }
    if (paths.items.len == 0) try paths.append(a, ".");
    var files = std.ArrayList([]const u8).empty;
    for (paths.items) |p| {
        if (Dir.cwd().openDir(io, p, .{ .iterate = true })) |d0| {
            var d = d0;
            d.close(io);
            try collect(a, io, p, &files);
        } else |_| try files.append(a, p);
    }
    var changed: usize = 0;
    var failed = false;
    for (files.items) |f| {
        const src = Dir.cwd().readFileAlloc(io, f, a, .limited(64 << 20)) catch {
            try err.print("error: cannot read '{s}'\n", .{f});
            failed = true;
            continue;
        };
        const res = try format(a, src);
        if (std.mem.eql(u8, res, src)) continue;
        changed += 1;
        if (check) {
            try out.print("would reformat {s}\n", .{f});
            continue;
        }
        Dir.cwd().writeFile(io, .{ .sub_path = f, .data = res }) catch {
            try err.print("error: cannot write '{s}'\n", .{f});
            failed = true;
            continue;
        };
        try out.print("reformatted {s}\n", .{f});
    }
    if (check and changed > 0) {
        try out.print("{d} file{s} would be reformatted, {d} left unchanged\n", .{ changed, if (changed == 1) "" else "s", files.items.len - changed });
        return 1;
    }
    if (!check and changed > 0) try out.print("{d} file{s} reformatted, {d} left unchanged\n", .{ changed, if (changed == 1) "" else "s", files.items.len - changed });
    return if (failed) 1 else 0;
}

/// The `.py` and `.zy` files under `dir`, sorted, skipping hidden folders,
/// `zy-out` and `zy_packages`.
fn collect(a: std.mem.Allocator, io: Io, dir: []const u8, files: *std.ArrayList([]const u8)) !void {
    var d = Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    var names = std.ArrayList([]const u8).empty;
    var subdirs = std.ArrayList([]const u8).empty;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.name.len == 0 or e.name[0] == '.') continue;
        const full = if (std.mem.eql(u8, dir, ".")) try a.dupe(u8, e.name) else try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, e.name });
        if (e.kind == .directory) {
            if (std.mem.eql(u8, e.name, "zy-out") or std.mem.eql(u8, e.name, "zy_packages") or std.mem.eql(u8, e.name, "__pycache__")) continue;
            try subdirs.append(a, full);
        } else if (e.kind == .file and (std.mem.endsWith(u8, e.name, ".py") or std.mem.endsWith(u8, e.name, ".zy"))) {
            try names.append(a, full);
        }
    }
    const lt = struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt;
    std.mem.sort([]const u8, names.items, {}, lt);
    std.mem.sort([]const u8, subdirs.items, {}, lt);
    try files.appendSlice(a, names.items);
    for (subdirs.items) |sd| try collect(a, io, sd, files);
}

fn startsWord(t: []const u8, w: []const u8) bool {
    return std.mem.startsWith(u8, t, w) and t.len > w.len and (t[w.len] == ' ' or t[w.len] == '(');
}

/// Whether the code part of the line (before a comment) ends with `c`.
fn endsCode(t: []const u8, c: u8) bool {
    const code = codePart(t);
    const tr = std.mem.trimEnd(u8, code, " \t");
    return tr.len > 0 and tr[tr.len - 1] == c;
}

/// The line up to its comment (outside strings).
fn codePart(t: []const u8) []const u8 {
    var i: usize = 0;
    while (i < t.len) {
        const ch = t[i];
        if (ch == '#') return t[0..i];
        if (ch == '"' or ch == '\'') {
            i = skipString(t, i) orelse return t;
            continue;
        }
        i += 1;
    }
    return t;
}

/// The spacing of one logical line's first physical line.
fn normalizeLine(a: std.mem.Allocator, out: *std.ArrayList(u8), t: []const u8) Error!void {
    var i: usize = 0;
    var last: u8 = 0; // the last character written (not a space)
    var pending_space = false;
    while (i < t.len) {
        const ch = t[i];
        if (ch == ' ' or ch == '\t') {
            pending_space = true;
            i += 1;
            continue;
        }
        if (ch == '#') {
            // An inline comment two spaces after the code; `#x` → `# x`.
            if (last != 0) try out.appendSlice(a, "  ");
            const c = std.mem.trimEnd(u8, t[i..], " \t");
            if (c.len > 1 and c[1] != ' ' and c[1] != '!' and c[1] != ':' and c[1] != '#') {
                try out.appendSlice(a, "# ");
                try out.appendSlice(a, c[1..]);
            } else try out.appendSlice(a, c);
            return;
        }
        // A string: copied as written, with any prefix (r, b, f, rb...).
        if (ch == '"' or ch == '\'') {
            const start = i;
            i = skipString(t, i) orelse t.len;
            try space(a, out, &pending_space, last, ch);
            try out.appendSlice(a, t[start..i]);
            last = ch;
            continue;
        }
        if (ch == ',') {
            try out.append(a, ',');
            pending_space = false;
            last = ',';
            i += 1;
            // One space after, unless a closer or the end follows.
            var j = i;
            while (j < t.len and (t[j] == ' ' or t[j] == '\t')) j += 1;
            if (j < t.len and t[j] != ')' and t[j] != ']' and t[j] != '}' and t[j] != '#') pending_space = true;
            if (j < t.len and t[j] == '#') pending_space = true;
            i = j;
            continue;
        }
        if (ch == ')' or ch == ']' or ch == '}') {
            pending_space = false;
            try out.append(a, ch);
            last = ch;
            i += 1;
            continue;
        }
        if (ch == '(' or ch == '[' or ch == '{') {
            try space(a, out, &pending_space, last, ch);
            try out.append(a, ch);
            last = ch;
            i += 1;
            // Nothing between an opener and what it holds.
            while (i < t.len and (t[i] == ' ' or t[i] == '\t')) i += 1;
            continue;
        }
        // A word or a number (with its string prefix if a string follows).
        if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch >= 0x80) {
            const start = i;
            while (i < t.len and (std.ascii.isAlphanumeric(t[i]) or t[i] == '_' or t[i] >= 0x80 or
                (t[i] == '.' and i > start and std.ascii.isDigit(t[start])))) i += 1;
            // A string prefix directly before its quote: keep them together.
            if (i < t.len and (t[i] == '"' or t[i] == '\'') and i - start <= 3) {
                try space(a, out, &pending_space, last, ch);
                try out.appendSlice(a, t[start..i]);
                last = 'r';
                pending_space = false;
                continue;
            }
            try space(a, out, &pending_space, last, ch);
            try out.appendSlice(a, t[start..i]);
            last = t[i - 1];
            continue;
        }
        // An operator or other punctuation: as written, spaces collapsed.
        try space(a, out, &pending_space, last, ch);
        try out.append(a, ch);
        last = ch;
        i += 1;
    }
}

fn space(a: std.mem.Allocator, out: *std.ArrayList(u8), pending: *bool, last: u8, next: u8) Error!void {
    _ = next;
    if (pending.* and last != 0 and last != '(' and last != '[' and last != '{') try out.append(a, ' ');
    pending.* = false;
}

test "format basics" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const out = try format(arena.allocator(), "import os\ndef f( a ,b ):\n  return a+b   # sum\nclass C:\n  x=1\n  def m(self):\n     return [ 1,2 ]\n");
    try std.testing.expectEqualStrings("import os\n\n\ndef f(a, b):\n    return a+b  # sum\n\n\nclass C:\n    x=1\n\n    def m(self):\n        return [1, 2]\n", out);
}

test "format comments and strings" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const out = try format(arena.allocator(), "if x:\n  # why\n  y = '''a  \n   b'''\n  z = f(1,\n        2)\n# end\n");
    try std.testing.expectEqualStrings("if x:\n    # why\n    y = '''a  \n   b'''\n    z = f(1,\n          2)\n# end\n", out);
}
