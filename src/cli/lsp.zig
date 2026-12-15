//! `zy lsp`: a Language Server Protocol server over standard input/output.
//!
//! Diagnostics, hover (with the types the compiler inferred), go to
//! definition, completion and the document's symbols. Each analysis is a
//! `zy check --symbols` of the document in a child process (symbols.zig), so
//! the compiler always starts from a clean state; an edited document that is
//! not saved yet is analysed from a copy next to it.

const std = @import("std");
const pybuiltins = @import("../pybuiltins.zig");
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const json = std.json;

const Symbol = struct {
    kind: []const u8,
    name: []const u8,
    file: []const u8,
    line: usize,
    col: usize,
    detail: []const u8,
    doc: ?[]const u8 = null,
    scope_start: usize = 0,
    scope_end: usize = 0,
};

const Doc = struct {
    text: []const u8,
    /// The text changed since the last analysis.
    dirty: bool = true,
    symbols: []Symbol = &.{},
};

const Server = struct {
    gpa: std.mem.Allocator,
    io: Io,
    self_exe: []const u8,
    out: *Writer,
    docs: std.StringHashMapUnmanaged(Doc) = .empty,
    /// Owns the documents' texts and symbols (one allocation per change; a
    /// language server's session is short enough).
    arena: std.mem.Allocator,

    fn send(s: *Server, body: []const u8) !void {
        try s.out.print("Content-Length: {d}\r\n\r\n", .{body.len});
        try s.out.writeAll(body);
        try s.out.flush();
    }

    fn reply(s: *Server, id: json.Value, result: []const u8) !void {
        var b = std.ArrayList(u8).empty;
        defer b.deinit(s.gpa);
        try b.appendSlice(s.gpa, "{\"jsonrpc\":\"2.0\",\"id\":");
        try appendJson(s.gpa, &b, id);
        try b.appendSlice(s.gpa, ",\"result\":");
        try b.appendSlice(s.gpa, result);
        try b.appendSlice(s.gpa, "}");
        try s.send(b.items);
    }

    fn notify(s: *Server, method: []const u8, params: []const u8) !void {
        const body = try std.fmt.allocPrint(s.arena, "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        try s.send(body);
    }

    /// Analyse a document and publish its diagnostics.
    fn analyse(s: *Server, uri: []const u8) !void {
        const d = s.docs.getPtr(uri) orelse return;
        const path = uriToPath(uri);
        const slash = std.mem.lastIndexOfScalar(u8, path, '/');
        const dir = if (slash) |i| path[0..i] else ".";
        const base = if (slash) |i| path[i + 1 ..] else path;
        // The text as the editor has it, in a copy next to the file (its
        // imports resolve as they would for the file itself).
        const tmp_name = try std.fmt.allocPrint(s.arena, ".{s}.zylsp.py", .{base});
        const tmp_path = try std.fmt.allocPrint(s.arena, "{s}/{s}", .{ dir, tmp_name });
        Dir.cwd().writeFile(s.io, .{ .sub_path = tmp_path, .data = d.text }) catch return;
        defer Dir.cwd().deleteFile(s.io, tmp_path) catch {};
        const r = std.process.run(s.gpa, s.io, .{ .argv = &.{ s.self_exe, "check", "--symbols", tmp_name }, .cwd = .{ .path = dir } }) catch return;
        defer s.gpa.free(r.stdout);
        defer s.gpa.free(r.stderr);
        d.dirty = false;
        const parsed = json.parseFromSliceLeaky(json.Value, s.arena, r.stdout, .{}) catch return;
        if (parsed != .object) return;
        var diags = std.ArrayList(u8).empty;
        try diags.appendSlice(s.arena, "[");
        var first_diag = true;
        if (parsed.object.get("ok")) |ok| if (ok == .bool and !ok.bool) {
            if (parsed.object.get("diagnostics")) |arr| if (arr == .array and arr.array.items.len > 0) {
                for (arr.array.items) |e| {
                    if (e != .object) continue;
                    const line = intOf(e.object.get("line")) -| 1;
                    const col = intOf(e.object.get("col")) -| 1;
                    const msg = strOf(e.object.get("msg")) orelse "error";
                    const efile = strOf(e.object.get("file")) orelse "";
                    const here = std.mem.eql(u8, efile, tmp_name) or std.mem.endsWith(u8, efile, tmp_name);
                    const shown = if (here) msg else try std.fmt.allocPrint(s.arena, "{s}:{d}: {s}", .{ efile, line + 1, msg });
                    const l = if (here) line else 0;
                    const c = if (here) col else 0;
                    if (!first_diag) try diags.appendSlice(s.arena, ",");
                    first_diag = false;
                    try diags.print(s.arena, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":1,\"source\":\"zy\",\"message\":", .{ l, c, l, c + 1 });
                    try appendJsonStr(s.arena, &diags, shown);
                    try diags.appendSlice(s.arena, "}");
                }
            };
            if (first_diag) if (parsed.object.get("error")) |e| if (e == .object) {
                const line = intOf(e.object.get("line")) -| 1;
                const col = intOf(e.object.get("col")) -| 1;
                const msg = strOf(e.object.get("msg")) orelse "error";
                const efile = strOf(e.object.get("file")) orelse "";
                // An error in an imported file shows at the top of this one.
                const here = std.mem.eql(u8, efile, tmp_name) or std.mem.endsWith(u8, efile, tmp_name);
                const shown = if (here) msg else try std.fmt.allocPrint(s.arena, "{s}:{d}: {s}", .{ efile, line + 1, msg });
                const l = if (here) line else 0;
                const c = if (here) col else 0;
                try diags.print(s.arena, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":1,\"source\":\"zy\",\"message\":", .{ l, c, l, c + 1 });
                try appendJsonStr(s.arena, &diags, shown);
                try diags.appendSlice(s.arena, "}");
            };
        };
        try diags.appendSlice(s.arena, "]");
        if (parsed.object.get("symbols")) |syms| if (syms == .array) {
            var list = std.ArrayList(Symbol).empty;
            for (syms.array.items) |v| {
                if (v != .object) continue;
                var sym = Symbol{
                    .kind = strOf(v.object.get("kind")) orelse "",
                    .name = strOf(v.object.get("name")) orelse "",
                    .file = strOf(v.object.get("file")) orelse "",
                    .line = intOf(v.object.get("line")),
                    .col = intOf(v.object.get("col")),
                    .detail = strOf(v.object.get("detail")) orelse "",
                    .doc = strOf(v.object.get("doc")),
                    .scope_start = intOf(v.object.get("scope_start")),
                    .scope_end = intOf(v.object.get("scope_end")),
                };
                // Back to the real file, as an absolute path.
                if (std.mem.eql(u8, sym.file, tmp_name)) sym.file = path else if (sym.file.len > 0 and sym.file[0] != '/') sym.file = try std.fmt.allocPrint(s.arena, "{s}/{s}", .{ dir, sym.file });
                try list.append(s.arena, sym);
            }
            d.symbols = list.items;
        };
        const params = try std.fmt.allocPrint(s.arena, "{{\"uri\":\"{s}\",\"diagnostics\":{s}}}", .{ uri, diags.items });
        try s.notify("textDocument/publishDiagnostics", params);
    }

    fn handle(s: *Server, msg: json.Value) !bool {
        if (msg != .object) return true;
        const method = strOf(msg.object.get("method")) orelse return true;
        const id = msg.object.get("id");
        const params = msg.object.get("params") orelse json.Value{ .null = {} };
        if (std.mem.eql(u8, method, "initialize")) {
            try s.reply(id.?,
                \\{"capabilities":{"textDocumentSync":{"openClose":true,"change":1,"save":{"includeText":false}},"hoverProvider":true,"definitionProvider":true,"completionProvider":{"triggerCharacters":["."]},"documentSymbolProvider":true,"documentFormattingProvider":true,"referencesProvider":true,"renameProvider":true},"serverInfo":{"name":"zy","version":"0.1.0"}}
            );
        } else if (std.mem.eql(u8, method, "shutdown")) {
            try s.reply(id.?, "null");
        } else if (std.mem.eql(u8, method, "exit")) {
            return false;
        } else if (std.mem.eql(u8, method, "textDocument/didOpen")) {
            const td = field(params, "textDocument");
            const uri = try s.arena.dupe(u8, strOf(field(td, "uri")) orelse return true);
            const text = try s.arena.dupe(u8, strOf(field(td, "text")) orelse "");
            try s.docs.put(s.arena, uri, .{ .text = text });
            try s.analyse(uri);
        } else if (std.mem.eql(u8, method, "textDocument/didChange")) {
            const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return true;
            const changes = field(params, "contentChanges");
            if (changes == .array and changes.array.items.len > 0) {
                const last = changes.array.items[changes.array.items.len - 1];
                if (s.docs.getPtr(uri)) |d| {
                    d.text = try s.arena.dupe(u8, strOf(field(last, "text")) orelse d.text);
                    d.dirty = true;
                }
            }
        } else if (std.mem.eql(u8, method, "textDocument/didSave")) {
            const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return true;
            try s.analyse(uri);
        } else if (std.mem.eql(u8, method, "textDocument/didClose")) {
            const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return true;
            _ = s.docs.remove(uri);
        } else if (std.mem.eql(u8, method, "textDocument/hover")) {
            try s.reply(id.?, try s.hover(params));
        } else if (std.mem.eql(u8, method, "textDocument/definition")) {
            try s.reply(id.?, try s.definition(params));
        } else if (std.mem.eql(u8, method, "textDocument/completion")) {
            try s.reply(id.?, try s.completion(params));
        } else if (std.mem.eql(u8, method, "textDocument/documentSymbol")) {
            try s.reply(id.?, try s.documentSymbols(params));
        } else if (std.mem.eql(u8, method, "textDocument/formatting")) {
            try s.reply(id.?, try s.formatting(params));
        } else if (std.mem.eql(u8, method, "textDocument/references")) {
            try s.reply(id.?, try s.references(params));
        } else if (std.mem.eql(u8, method, "textDocument/rename")) {
            try s.reply(id.?, try s.rename(params));
        } else if (id) |i| {
            // A request this server does not answer: an empty result.
            try s.reply(i, "null");
        }
        return true;
    }

    /// The document of a request, analysed if it changed.
    fn docFor(s: *Server, params: json.Value) !?*Doc {
        const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return null;
        const d = s.docs.getPtr(uri) orelse return null;
        if (d.dirty) try s.analyse(uri);
        return s.docs.getPtr(uri);
    }

    /// The word under the cursor, the name before a `.` in front of it, and
    /// the 0-based line number.
    fn wordAt(text: []const u8, params: json.Value) struct { word: []const u8, owner: ?[]const u8, line: usize } {
        const pos = field(params, "position");
        const line_no = intOf(pos.object.get("line"));
        const ch = intOf(pos.object.get("character"));
        var it = std.mem.splitScalar(u8, text, '\n');
        var k: usize = 0;
        while (it.next()) |line| : (k += 1) {
            if (k != line_no) continue;
            const c = @min(ch, line.len);
            var a = c;
            while (a > 0 and isIdent(line[a - 1])) a -= 1;
            var b = c;
            while (b < line.len and isIdent(line[b])) b += 1;
            var owner: ?[]const u8 = null;
            if (a > 0 and line[a - 1] == '.') {
                var o = a - 1;
                while (o > 0 and isIdent(line[o - 1])) o -= 1;
                if (o < a - 1) owner = line[o .. a - 1];
            }
            return .{ .word = line[a..b], .owner = owner, .line = line_no };
        }
        return .{ .word = "", .owner = null, .line = line_no };
    }

    fn inScope(sym: Symbol, line1: usize) bool {
        if (sym.scope_start == 0) return true;
        return line1 >= sym.scope_start and line1 <= sym.scope_end;
    }

    /// The class of `owner` (an in-scope local, a class name, or a module
    /// variable holding an object of a class).
    fn ownerClass(d: *Doc, owner: []const u8, line1: usize) ?[]const u8 {
        for (d.symbols) |sym| {
            if (std.mem.eql(u8, sym.kind, "local") and inScope(sym, line1) and std.mem.eql(u8, sym.name, owner)) {
                const colon = std.mem.indexOf(u8, sym.detail, ": ") orelse continue;
                return sym.detail[colon + 2 ..];
            }
        }
        for (d.symbols) |sym| {
            if (std.mem.eql(u8, sym.kind, "class") and std.mem.eql(u8, sym.name, owner)) return sym.name;
            if (std.mem.eql(u8, sym.kind, "variable") and std.mem.eql(u8, sym.name, owner)) {
                const colon = std.mem.indexOf(u8, sym.detail, ": ") orelse return null;
                return sym.detail[colon + 2 ..];
            }
        }
        return null;
    }

    fn find(d: *Doc, word: []const u8, owner: ?[]const u8, line1: usize, a: std.mem.Allocator) ?Symbol {
        if (word.len == 0) return null;
        if (owner) |o| if (ownerClass(d, o, line1)) |cls| {
            const full = std.fmt.allocPrint(a, "{s}.{s}", .{ cls, word }) catch return null;
            for (d.symbols) |sym| if (std.mem.eql(u8, sym.name, full)) return sym;
        };
        if (owner == null) {
            for (d.symbols) |sym| {
                if (std.mem.eql(u8, sym.kind, "local") and inScope(sym, line1) and std.mem.eql(u8, sym.name, word)) return sym;
            }
        }
        for (d.symbols) |sym| {
            if (std.mem.eql(u8, sym.kind, "local")) continue;
            if (std.mem.eql(u8, sym.name, word)) return sym;
        }
        // A member, whatever the object (`self.x`).
        for (d.symbols) |sym| {
            const dot = std.mem.lastIndexOfScalar(u8, sym.name, '.') orelse continue;
            if (std.mem.eql(u8, sym.name[dot + 1 ..], word)) return sym;
        }
        return null;
    }

    fn hover(s: *Server, params: json.Value) ![]const u8 {
        const d = (try s.docFor(params)) orelse return "null";
        const w = wordAt(d.text, params);
        const sym = find(d, w.word, w.owner, w.line + 1, s.arena) orelse return "null";
        var md = std.ArrayList(u8).empty;
        try md.print(s.arena, "```python\n{s}\n```", .{sym.detail});
        if (sym.doc) |doc| try md.print(s.arena, "\n\n{s}", .{std.mem.trim(u8, doc, " \n")});
        var b = std.ArrayList(u8).empty;
        try b.appendSlice(s.arena, "{\"contents\":{\"kind\":\"markdown\",\"value\":");
        try appendJsonStr(s.arena, &b, md.items);
        try b.appendSlice(s.arena, "}}");
        return b.items;
    }

    fn definition(s: *Server, params: json.Value) ![]const u8 {
        const d = (try s.docFor(params)) orelse return "null";
        const w = wordAt(d.text, params);
        const sym = find(d, w.word, w.owner, w.line + 1, s.arena) orelse return "null";
        return location(s.arena, sym);
    }

    fn completion(s: *Server, params: json.Value) ![]const u8 {
        const d = (try s.docFor(params)) orelse return "[]";
        const w = wordAt(d.text, params);
        const line1 = w.line + 1;
        var b = std.ArrayList(u8).empty;
        try b.appendSlice(s.arena, "[");
        var first = true;
        if (w.owner) |o| {
            if (ownerClass(d, o, line1)) |cls| for (d.symbols) |sym| {
                if (!std.mem.startsWith(u8, sym.name, cls) or sym.name.len <= cls.len or sym.name[cls.len] != '.') continue;
                const member = sym.name[cls.len + 1 ..];
                if (std.mem.startsWith(u8, member, "__")) continue;
                try item(s.arena, &b, &first, member, if (std.mem.eql(u8, sym.kind, "method")) 2 else 5, sym.detail);
            };
        } else {
            for (d.symbols) |sym| {
                if (std.mem.indexOfScalar(u8, sym.name, '.') != null) continue;
                if (std.mem.eql(u8, sym.kind, "local") and !inScope(sym, line1)) continue;
                const kind: u8 = if (std.mem.eql(u8, sym.kind, "function")) 3 else if (std.mem.eql(u8, sym.kind, "class")) 7 else 6;
                try item(s.arena, &b, &first, sym.name, kind, sym.detail);
            }
            for (keywords) |kw| try item(s.arena, &b, &first, kw, 14, "keyword");
            for (pybuiltins.all) |bi| try item(s.arena, &b, &first, bi.name, 3, "built-in");
        }
        try b.appendSlice(s.arena, "]");
        return b.items;
    }

    const RefRange = struct { line0: usize, start_ch: usize, end_ch: usize };

    /// Scan `text` for whole-word identifier occurrences of `target`, skipping
    /// comments and string literals. If `scope_start > 0`, restrict to 1-based
    /// lines `[scope_start, scope_end]`. If `member_only`, match only attribute
    /// accesses (`.name`) or method definitions (`def name`).
    fn scanRefs(a: std.mem.Allocator, text: []const u8, target: []const u8, scope_start: usize, scope_end: usize, member_only: bool) ![]RefRange {
        var out = std.ArrayList(RefRange).empty;
        if (target.len == 0) return out.items;
        var in_triple: u8 = 0;
        var it = std.mem.splitScalar(u8, text, '\n');
        var line0: usize = 0;
        while (it.next()) |raw| : (line0 += 1) {
            const line1 = line0 + 1;
            const line = std.mem.trimEnd(u8, raw, "\r");
            const in_range = scope_start == 0 or (line1 >= scope_start and line1 <= scope_end);
            var i: usize = 0;
            var in_quote: u8 = 0;
            while (i < line.len) {
                const c = line[i];
                if (in_triple != 0) {
                    if (c == '\\' and i + 1 < line.len) {
                        i += 2;
                        continue;
                    }
                    if (c == in_triple and i + 2 < line.len and line[i + 1] == in_triple and line[i + 2] == in_triple) {
                        in_triple = 0;
                        i += 3;
                        continue;
                    }
                    i += 1;
                    continue;
                }
                if (in_quote != 0) {
                    if (c == '\\' and i + 1 < line.len) {
                        i += 2;
                        continue;
                    }
                    if (c == in_quote) in_quote = 0;
                    i += 1;
                    continue;
                }
                if (c == '#') break;
                if (c == '\'' or c == '"') {
                    if (i + 2 < line.len and line[i + 1] == c and line[i + 2] == c) {
                        in_triple = c;
                        i += 3;
                    } else {
                        in_quote = c;
                        i += 1;
                    }
                    continue;
                }
                if (isIdent(c) and !std.ascii.isDigit(c)) {
                    const start = i;
                    while (i < line.len and isIdent(line[i])) i += 1;
                    if (in_range and std.mem.eql(u8, line[start..i], target)) {
                        const preceded_by_dot = start > 0 and line[start - 1] == '.';
                        const is_def = start >= 4 and std.mem.eql(u8, line[start - 4 .. start], "def ");
                        if (member_only) {
                            if (preceded_by_dot or is_def) try out.append(a, .{ .line0 = line0, .start_ch = start, .end_ch = i });
                        } else if (!preceded_by_dot) {
                            try out.append(a, .{ .line0 = line0, .start_ch = start, .end_ch = i });
                        }
                    }
                    continue;
                }
                i += 1;
            }
        }
        return out.items;
    }

    fn references(s: *Server, params: json.Value) ![]const u8 {
        const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return "[]";
        const d = (try s.docFor(params)) orelse return "[]";
        const w = wordAt(d.text, params);
        if (w.word.len == 0) return "[]";
        const sym = find(d, w.word, w.owner, w.line + 1, s.arena);
        const is_local = sym != null and std.mem.eql(u8, sym.?.kind, "local");
        const is_member = w.owner != null or (sym != null and (std.mem.eql(u8, sym.?.kind, "method") or std.mem.eql(u8, sym.?.kind, "field")));
        var b = std.ArrayList(u8).empty;
        try b.appendSlice(s.arena, "[");
        var first = true;
        if (is_local) {
            const refs = try scanRefs(s.arena, d.text, w.word, sym.?.scope_start, sym.?.scope_end, false);
            for (refs) |r| {
                if (!first) try b.appendSlice(s.arena, ",");
                first = false;
                try b.appendSlice(s.arena, "{\"uri\":");
                try appendJsonStr(s.arena, &b, uri);
                try b.print(s.arena, ",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ r.line0, r.start_ch, r.line0, r.end_ch });
            }
        } else {
            var it = s.docs.iterator();
            while (it.next()) |e| {
                const refs = try scanRefs(s.arena, e.value_ptr.text, w.word, 0, 0, is_member);
                for (refs) |r| {
                    if (!first) try b.appendSlice(s.arena, ",");
                    first = false;
                    try b.appendSlice(s.arena, "{\"uri\":");
                    try appendJsonStr(s.arena, &b, e.key_ptr.*);
                    try b.print(s.arena, ",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ r.line0, r.start_ch, r.line0, r.end_ch });
                }
            }
        }
        try b.appendSlice(s.arena, "]");
        return b.items;
    }

    fn rename(s: *Server, params: json.Value) ![]const u8 {
        const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return "null";
        const new_name = strOf(field(params, "newName")) orelse return "null";
        const d = (try s.docFor(params)) orelse return "null";
        const w = wordAt(d.text, params);
        if (w.word.len == 0) return "null";
        const sym = find(d, w.word, w.owner, w.line + 1, s.arena);
        const is_local = sym != null and std.mem.eql(u8, sym.?.kind, "local");
        const is_member = w.owner != null or (sym != null and (std.mem.eql(u8, sym.?.kind, "method") or std.mem.eql(u8, sym.?.kind, "field")));
        var b = std.ArrayList(u8).empty;
        try b.appendSlice(s.arena, "{\"changes\":{");
        var first_doc = true;
        if (is_local) {
            const refs = try scanRefs(s.arena, d.text, w.word, sym.?.scope_start, sym.?.scope_end, false);
            if (refs.len > 0) {
                try appendJsonStr(s.arena, &b, uri);
                try b.appendSlice(s.arena, ":[");
                for (refs, 0..) |r, i| {
                    if (i > 0) try b.appendSlice(s.arena, ",");
                    try b.print(s.arena, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"newText\":", .{ r.line0, r.start_ch, r.line0, r.end_ch });
                    try appendJsonStr(s.arena, &b, new_name);
                    try b.appendSlice(s.arena, "}");
                }
                try b.appendSlice(s.arena, "]");
            }
        } else {
            var it = s.docs.iterator();
            while (it.next()) |e| {
                const refs = try scanRefs(s.arena, e.value_ptr.text, w.word, 0, 0, is_member);
                if (refs.len == 0) continue;
                if (!first_doc) try b.appendSlice(s.arena, ",");
                first_doc = false;
                try appendJsonStr(s.arena, &b, e.key_ptr.*);
                try b.appendSlice(s.arena, ":[");
                for (refs, 0..) |r, i| {
                    if (i > 0) try b.appendSlice(s.arena, ",");
                    try b.print(s.arena, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"newText\":", .{ r.line0, r.start_ch, r.line0, r.end_ch });
                    try appendJsonStr(s.arena, &b, new_name);
                    try b.appendSlice(s.arena, "}");
                }
                try b.appendSlice(s.arena, "]");
            }
        }
        try b.appendSlice(s.arena, "}}");
        return b.items;
    }

    /// `zy fmt` on the document: one edit that replaces all of it (none when
    /// it is already formatted).
    fn formatting(s: *Server, params: json.Value) ![]const u8 {
        const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return "null";
        const d = s.docs.getPtr(uri) orelse return "null";
        const res = @import("fmt.zig").format(s.arena, d.text) catch return "null";
        if (std.mem.eql(u8, res, d.text)) return "[]";
        const lines = std.mem.count(u8, d.text, "\n") + 1;
        var b = std.ArrayList(u8).empty;
        try b.print(s.arena, "[{{\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":{d},\"character\":0}}}},\"newText\":", .{lines});
        try appendJsonStr(s.arena, &b, res);
        try b.appendSlice(s.arena, "}]");
        return b.items;
    }

    fn documentSymbols(s: *Server, params: json.Value) ![]const u8 {
        const d = (try s.docFor(params)) orelse return "[]";
        const uri = strOf(field(field(params, "textDocument"), "uri")) orelse return "[]";
        const path = uriToPath(uri);
        var b = std.ArrayList(u8).empty;
        try b.appendSlice(s.arena, "[");
        var first = true;
        for (d.symbols) |sym| {
            if (std.mem.eql(u8, sym.kind, "local")) continue;
            if (!std.mem.eql(u8, sym.file, path)) continue;
            const kind: u8 = if (std.mem.eql(u8, sym.kind, "function")) 12 else if (std.mem.eql(u8, sym.kind, "class")) 5 else if (std.mem.eql(u8, sym.kind, "method")) 6 else if (std.mem.eql(u8, sym.kind, "field")) 8 else 13;
            if (!first) try b.appendSlice(s.arena, ",");
            first = false;
            try b.appendSlice(s.arena, "{\"name\":");
            try appendJsonStr(s.arena, &b, sym.name);
            try b.print(s.arena, ",\"kind\":{d},\"location\":{s}}}", .{ kind, try location(s.arena, sym) });
        }
        try b.appendSlice(s.arena, "]");
        return b.items;
    }
};

const keywords = [_][]const u8{ "def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "import", "from", "as", "with", "try", "except", "finally", "raise", "pass", "break", "continue", "lambda", "yield", "None", "True", "False", "global", "nonlocal", "assert", "del", "async", "await", "match", "case" };

fn item(a: std.mem.Allocator, b: *std.ArrayList(u8), first: *bool, label: []const u8, kind: u8, detail: []const u8) !void {
    if (!first.*) try b.appendSlice(a, ",");
    first.* = false;
    try b.appendSlice(a, "{\"label\":");
    try appendJsonStr(a, b, label);
    try b.print(a, ",\"kind\":{d},\"detail\":", .{kind});
    try appendJsonStr(a, b, detail);
    try b.appendSlice(a, "}");
}

fn location(a: std.mem.Allocator, sym: Symbol) ![]const u8 {
    var b = std.ArrayList(u8).empty;
    try b.appendSlice(a, "{\"uri\":");
    try appendJsonStr(a, &b, try std.fmt.allocPrint(a, "file://{s}", .{sym.file}));
    const l = sym.line -| 1;
    const c = sym.col -| 1;
    try b.print(a, ",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ l, c, l, c });
    return b.items;
}

fn isIdent(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn uriToPath(uri: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, uri, "file://")) uri[7..] else uri;
}

fn field(v: json.Value, name: []const u8) json.Value {
    if (v != .object) return .{ .null = {} };
    return v.object.get(name) orelse .{ .null = {} };
}

fn strOf(v: ?json.Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

fn intOf(v: ?json.Value) usize {
    const x = v orelse return 0;
    return if (x == .integer and x.integer >= 0) @intCast(x.integer) else 0;
}

fn appendJson(a: std.mem.Allocator, b: *std.ArrayList(u8), v: json.Value) !void {
    var aw: Writer.Allocating = .init(a);
    try json.Stringify.value(v, .{}, &aw.writer);
    try b.appendSlice(a, aw.written());
}

fn appendJsonStr(a: std.mem.Allocator, b: *std.ArrayList(u8), s: []const u8) !void {
    var aw: Writer.Allocating = .init(a);
    try json.Stringify.value(s, .{}, &aw.writer);
    try b.appendSlice(a, aw.written());
}

/// Serve until `exit` (or the end of the input).
pub fn run(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: Io, out: *Writer) !void {
    var exe_buf: [4096]u8 = undefined;
    const n = std.process.executablePath(io, &exe_buf) catch 0;
    var s = Server{ .gpa = gpa, .io = io, .self_exe = if (n > 0) try arena.dupe(u8, exe_buf[0..n]) else "zy", .out = out, .arena = arena };
    var in_buf: [64 * 1024]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &in_buf);
    const r = &reader.interface;
    while (true) {
        // Headers, then `Content-Length` bytes of JSON.
        var len: usize = 0;
        while (true) {
            const line = r.takeDelimiterExclusive('\n') catch return;
            r.toss(1);
            const l = std.mem.trimEnd(u8, line, "\r");
            if (l.len == 0) break;
            if (std.ascii.startsWithIgnoreCase(l, "content-length:")) len = std.fmt.parseInt(usize, std.mem.trim(u8, l[15..], " "), 10) catch 0;
        }
        if (len == 0) continue;
        const body = try arena.alloc(u8, len);
        r.readSliceAll(body) catch return;
        const msg = json.parseFromSliceLeaky(json.Value, arena, body, .{}) catch continue;
        if (!(try s.handle(msg))) return;
    }
}
