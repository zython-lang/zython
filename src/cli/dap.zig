//! `zy dap`: a Debug Adapter Protocol server over standard input/output.
//!
//! `launch` builds the program with the debugger hook (`zy build
//! --debug-hooks`: every statement calls `__zy_dbg_line`, runtime file 17)
//! and runs it over a portable TCP loopback socket (`127.0.0.1:0` via
//! `ZY_DBG_PORT`, working on Linux, macOS and Windows). When the program stops
//! it writes `S line depth`, its frames (`F name\tfile\tline`), parameters and
//! in-scope local variables (`V name\trepr`), and `E`; the adapter answers with
//! breakpoints (`b file\tline`, `B` clears) and a run command (`c` continue,
//! `s` step in, `n` step over, `o` step out).

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const json = std.json;

const Frame = struct { name: []const u8, file: []const u8, line: usize };
const Var = struct { name: []const u8, value: []const u8 };

const Adapter = struct {
    gpa: std.mem.Allocator,
    io: Io,
    out: *Writer,
    self_exe: []const u8,
    env: *std.process.Environ.Map,
    lock: Io.Mutex = .init,
    cmd_lock: Io.Mutex = .init,
    seq: usize = 1,
    /// The last stop: its frames (innermost first) and variables.
    frames: std.ArrayListUnmanaged(Frame) = .empty,
    vars: std.ArrayListUnmanaged(Var) = .empty,
    /// Breakpoints by file, to send when the program starts and on change.
    breaks: std.StringHashMapUnmanaged([]const usize) = .empty,
    dbg_server: ?Io.net.Server = null,
    dbg_stream: ?Io.net.Stream = null,
    child: ?std.process.Child = null,
    program: []const u8 = "",
    cwd: []const u8 = ".",
    stop_on_entry: bool = false,

    fn send(a: *Adapter, body: []const u8) void {
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        a.out.print("Content-Length: {d}\r\n\r\n", .{body.len}) catch {};
        a.out.writeAll(body) catch {};
        a.out.flush() catch {};
    }

    fn nextSeq(a: *Adapter) usize {
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        a.seq += 1;
        return a.seq;
    }

    fn respond(a: *Adapter, req: json.Value, success: bool, body: []const u8, message: ?[]const u8) void {
        const cmd_name = strOf(field(req, "command")) orelse "";
        const rseq = intOf(field(req, "seq"));
        var b: Writer.Allocating = .init(a.gpa);
        defer b.deinit();
        const w = &b.writer;
        w.print("{{\"seq\":{d},\"type\":\"response\",\"request_seq\":{d},\"success\":{},\"command\":\"{s}\"", .{ a.nextSeq(), rseq, success, cmd_name }) catch return;
        if (message) |m| {
            w.writeAll(",\"message\":") catch return;
            json.Stringify.value(m, .{}, w) catch return;
        }
        w.print(",\"body\":{s}}}", .{body}) catch return;
        a.send(b.written());
    }

    fn event(a: *Adapter, name: []const u8, body: []const u8) void {
        var b: Writer.Allocating = .init(a.gpa);
        defer b.deinit();
        b.writer.print("{{\"seq\":{d},\"type\":\"event\",\"event\":\"{s}\",\"body\":{s}}}", .{ a.nextSeq(), name, body }) catch return;
        a.send(b.written());
    }

    fn output(a: *Adapter, category: []const u8, text: []const u8) void {
        var b: Writer.Allocating = .init(a.gpa);
        defer b.deinit();
        b.writer.print("{{\"category\":\"{s}\",\"output\":", .{category}) catch return;
        json.Stringify.value(text, .{}, &b.writer) catch return;
        b.writer.writeAll("}") catch return;
        a.event("output", b.written());
    }

    fn command(a: *Adapter, text: []const u8) void {
        a.cmd_lock.lockUncancelable(a.io);
        defer a.cmd_lock.unlock(a.io);
        const s = a.dbg_stream orelse return;
        var wbuf: [1024]u8 = undefined;
        var w = s.writer(a.io, &wbuf);
        w.interface.writeAll(text) catch return;
        w.interface.flush() catch {};
    }

    fn sendBreaks(a: *Adapter) void {
        a.command("B\n");
        a.lock.lockUncancelable(a.io);
        var entries = std.ArrayList(struct { path: []const u8, ln: usize }).empty;
        defer entries.deinit(a.gpa);
        var it = a.breaks.iterator();
        while (it.next()) |e| for (e.value_ptr.*) |ln| {
            entries.append(a.gpa, .{ .path = e.key_ptr.*, .ln = ln }) catch continue;
        };
        a.lock.unlock(a.io);
        for (entries.items) |e| {
            const t = std.fmt.allocPrint(a.gpa, "b {s}\t{d}\n", .{ e.path, e.ln }) catch continue;
            defer a.gpa.free(t);
            a.command(t);
        }
    }

    /// Build with the hook. Null on success, else the compiler's message.
    fn build(a: *Adapter) !?[]const u8 {
        const r = std.process.run(a.gpa, a.io, .{ .argv = &.{ a.self_exe, "build", "--debug-hooks", a.program }, .cwd = .{ .path = a.cwd } }) catch |e| return @errorName(e);
        defer a.gpa.free(r.stdout);
        const ok = switch (r.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (ok) {
            a.gpa.free(r.stderr);
            return null;
        }
        return r.stderr;
    }

    fn start(a: *Adapter) !void {
        const exe_ext = if (@import("builtin").os.tag == .windows) ".exe" else "";
        const exe = try std.fmt.allocPrint(a.gpa, "{s}/zy-out/program{s}", .{ a.cwd, exe_ext });
        const addr = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        const srv = try addr.listen(a.io, .{ .reuse_address = true });
        a.dbg_server = srv;
        const port = srv.socket.address.getPort();
        const port_s = try std.fmt.allocPrint(a.gpa, "{d}", .{port});
        try a.env.put("ZY_DBG_PORT", port_s);
        a.child = try std.process.spawn(a.io, .{ .argv = &.{exe}, .cwd = .{ .path = a.cwd }, .environ_map = a.env, .stdout = .pipe, .stderr = .pipe });
        _ = try std.Thread.spawn(.{}, pipeThread, .{ a, a.child.?.stdout.?, "stdout" });
        _ = try std.Thread.spawn(.{}, pipeThread, .{ a, a.child.?.stderr.?, "stderr" });
        _ = try std.Thread.spawn(.{}, eventsThread, .{a});
    }

    fn evalExpr(a: *Adapter, raw: []const u8) ?[]const u8 {
        const expr = std.mem.trim(u8, raw, " \t\r\n");
        if (expr.len == 0) return null;
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        for (a.vars.items) |v| {
            if (std.mem.eql(u8, v.name, expr)) return a.gpa.dupe(u8, v.value) catch null;
        }
        var ev = ExprEval{ .gpa = a.gpa, .vars = a.vars.items, .src = expr };
        const val = ev.parseExpr() orelse return null;
        ev.skipWs();
        if (ev.pos != ev.src.len) return null;
        return val.format(a.gpa) catch null;
    }

    fn handle(a: *Adapter, req: json.Value) !bool {
        const cmd = strOf(field(req, "command")) orelse return true;
        const args = field(req, "arguments");
        if (std.mem.eql(u8, cmd, "initialize")) {
            a.respond(req, true,
                \\{"supportsConfigurationDoneRequest":true,"supportsTerminateRequest":true,"supportsEvaluateForHovers":true}
            , null);
            a.event("initialized", "{}");
        } else if (std.mem.eql(u8, cmd, "launch")) {
            const prog = strOf(field(args, "program")) orelse {
                a.respond(req, false, "{}", "launch needs a \"program\"");
                return true;
            };
            const slash = std.mem.lastIndexOfAny(u8, prog, "/\\");
            a.cwd = if (slash) |i| try a.gpa.dupe(u8, prog[0..i]) else ".";
            a.program = try a.gpa.dupe(u8, if (slash) |i| prog[i + 1 ..] else prog);
            const soe = field(args, "stopOnEntry");
            a.stop_on_entry = soe == .bool and soe.bool;
            if (try a.build()) |msg| {
                a.program = "";
                a.output("stderr", msg);
                a.respond(req, false, "{}", "the program does not compile");
                a.event("terminated", "{}");
                return true;
            }
            a.respond(req, true, "{}", null);
        } else if (std.mem.eql(u8, cmd, "setBreakpoints")) {
            const path = strOf(field(field(args, "source"), "path")) orelse "";
            const bps = field(args, "breakpoints");
            var lines = std.ArrayList(usize).empty;
            var body: Writer.Allocating = .init(a.gpa);
            defer body.deinit();
            try body.writer.writeAll("{\"breakpoints\":[");
            if (bps == .array) for (bps.array.items, 0..) |bp, i| {
                const ln = intOf(field(bp, "line"));
                try lines.append(a.gpa, ln);
                if (i > 0) try body.writer.writeAll(",");
                try body.writer.print("{{\"verified\":true,\"line\":{d}}}", .{ln});
            };
            try body.writer.writeAll("]}");
            a.lock.lockUncancelable(a.io);
            try a.breaks.put(a.gpa, try a.gpa.dupe(u8, path), lines.items);
            a.lock.unlock(a.io);
            if (a.dbg_stream != null) a.sendBreaks();
            a.respond(req, true, body.written(), null);
        } else if (std.mem.eql(u8, cmd, "configurationDone")) {
            a.respond(req, true, "{}", null);
            if (a.program.len > 0) a.start() catch |e| {
                a.output("stderr", @errorName(e));
                a.event("terminated", "{}");
            };
        } else if (std.mem.eql(u8, cmd, "threads")) {
            a.respond(req, true, "{\"threads\":[{\"id\":1,\"name\":\"main\"}]}", null);
        } else if (std.mem.eql(u8, cmd, "stackTrace")) {
            var body: Writer.Allocating = .init(a.gpa);
            defer body.deinit();
            try body.writer.writeAll("{\"stackFrames\":[");
            a.lock.lockUncancelable(a.io);
            for (a.frames.items, 0..) |f, i| {
                if (i > 0) try body.writer.writeAll(",");
                try body.writer.print("{{\"id\":{d},\"name\":", .{i + 1});
                try json.Stringify.value(f.name, .{}, &body.writer);
                try body.writer.writeAll(",\"source\":{\"path\":");
                try json.Stringify.value(f.file, .{}, &body.writer);
                try body.writer.print("}},\"line\":{d},\"column\":1}}", .{f.line});
            }
            const n = a.frames.items.len;
            a.lock.unlock(a.io);
            try body.writer.print("],\"totalFrames\":{d}}}", .{n});
            a.respond(req, true, body.written(), null);
        } else if (std.mem.eql(u8, cmd, "scopes")) {
            const frame = intOf(field(args, "frameId"));
            a.respond(req, true, if (frame == 1) "{\"scopes\":[{\"name\":\"Locals\",\"variablesReference\":1,\"expensive\":false}]}" else "{\"scopes\":[]}", null);
        } else if (std.mem.eql(u8, cmd, "variables")) {
            var body: Writer.Allocating = .init(a.gpa);
            defer body.deinit();
            try body.writer.writeAll("{\"variables\":[");
            a.lock.lockUncancelable(a.io);
            for (a.vars.items, 0..) |v, i| {
                if (i > 0) try body.writer.writeAll(",");
                try body.writer.writeAll("{\"name\":");
                try json.Stringify.value(v.name, .{}, &body.writer);
                try body.writer.writeAll(",\"value\":");
                try json.Stringify.value(v.value, .{}, &body.writer);
                try body.writer.writeAll(",\"variablesReference\":0}");
            }
            a.lock.unlock(a.io);
            try body.writer.writeAll("]}");
            a.respond(req, true, body.written(), null);
        } else if (std.mem.eql(u8, cmd, "evaluate")) {
            const expr = strOf(field(args, "expression")) orelse "";
            if (a.evalExpr(expr)) |res| {
                defer a.gpa.free(res);
                var body: Writer.Allocating = .init(a.gpa);
                defer body.deinit();
                try body.writer.writeAll("{\"result\":");
                try json.Stringify.value(res, .{}, &body.writer);
                try body.writer.writeAll(",\"variablesReference\":0}");
                a.respond(req, true, body.written(), null);
            } else {
                a.respond(req, false, "{}", "cannot evaluate expression");
            }
        } else if (std.mem.eql(u8, cmd, "continue")) {
            a.respond(req, true, "{\"allThreadsContinued\":true}", null);
            a.command("c\n");
        } else if (std.mem.eql(u8, cmd, "next")) {
            a.respond(req, true, "{}", null);
            a.command("n\n");
        } else if (std.mem.eql(u8, cmd, "stepIn")) {
            a.respond(req, true, "{}", null);
            a.command("s\n");
        } else if (std.mem.eql(u8, cmd, "stepOut")) {
            a.respond(req, true, "{}", null);
            a.command("o\n");
        } else if (std.mem.eql(u8, cmd, "disconnect") or std.mem.eql(u8, cmd, "terminate")) {
            if (a.child) |*ch| ch.kill(a.io);
            a.respond(req, true, "{}", null);
            if (std.mem.eql(u8, cmd, "disconnect")) return false;
        } else {
            a.respond(req, true, "{}", null);
        }
        return true;
    }
};

const EvalVal = union(enum) {
    int: i64,
    float: f64,
    raw: []const u8,

    fn asF64(v: EvalVal) ?f64 {
        return switch (v) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            .raw => null,
        };
    }

    fn format(v: EvalVal, a: std.mem.Allocator) ![]const u8 {
        return switch (v) {
            .int => |i| std.fmt.allocPrint(a, "{d}", .{i}),
            .float => |f| std.fmt.allocPrint(a, "{d}", .{f}),
            .raw => |s| a.dupe(u8, s),
        };
    }
};

const ExprEval = struct {
    gpa: std.mem.Allocator,
    vars: []const Var,
    src: []const u8,
    pos: usize = 0,

    fn skipWs(e: *ExprEval) void {
        while (e.pos < e.src.len and (e.src[e.pos] == ' ' or e.src[e.pos] == '\t')) e.pos += 1;
    }

    fn parseExpr(e: *ExprEval) ?EvalVal {
        var left = e.parseTerm() orelse return null;
        while (true) {
            e.skipWs();
            if (e.pos >= e.src.len) break;
            const op = e.src[e.pos];
            if (op != '+' and op != '-') break;
            e.pos += 1;
            const right = e.parseTerm() orelse return null;
            if (left == .int and right == .int) {
                left = .{ .int = if (op == '+') left.int +% right.int else left.int -% right.int };
            } else if (left.asF64() != null and right.asF64() != null) {
                const l = left.asF64().?;
                const r = right.asF64().?;
                left = .{ .float = if (op == '+') l + r else l - r };
            } else return null;
        }
        return left;
    }

    fn parseTerm(e: *ExprEval) ?EvalVal {
        var left = e.parseUnary() orelse return null;
        while (true) {
            e.skipWs();
            if (e.pos >= e.src.len) break;
            const op = e.src[e.pos];
            if (op != '*' and op != '/' and op != '%') break;
            var fdiv = false;
            if (op == '/' and e.pos + 1 < e.src.len and e.src[e.pos + 1] == '/') {
                fdiv = true;
                e.pos += 2;
            } else {
                e.pos += 1;
            }
            const right = e.parseUnary() orelse return null;
            if (op == '*' and left == .int and right == .int) {
                left = .{ .int = left.int *% right.int };
            } else if (fdiv and left == .int and right == .int) {
                if (right.int == 0) return null;
                left = .{ .int = @divFloor(left.int, right.int) };
            } else if (op == '%' and left == .int and right == .int) {
                if (right.int == 0) return null;
                left = .{ .int = @mod(left.int, right.int) };
            } else if (left.asF64() != null and right.asF64() != null) {
                const l = left.asF64().?;
                const r = right.asF64().?;
                if ((op == '/' or op == '%') and r == 0.0) return null;
                left = .{ .float = switch (op) {
                    '*' => l * r,
                    '/' => if (fdiv) @floor(l / r) else l / r,
                    else => @mod(l, r),
                } };
            } else return null;
        }
        return left;
    }

    fn parseUnary(e: *ExprEval) ?EvalVal {
        e.skipWs();
        if (e.pos < e.src.len and (e.src[e.pos] == '-' or e.src[e.pos] == '+')) {
            const neg = e.src[e.pos] == '-';
            e.pos += 1;
            const v = e.parseUnary() orelse return null;
            if (!neg) return v;
            return switch (v) {
                .int => |i| .{ .int = -%i },
                .float => |f| .{ .float = -f },
                .raw => null,
            };
        }
        return e.parseAtom();
    }

    fn parseAtom(e: *ExprEval) ?EvalVal {
        e.skipWs();
        if (e.pos >= e.src.len) return null;
        if (e.src[e.pos] == '(') {
            e.pos += 1;
            const v = e.parseExpr() orelse return null;
            e.skipWs();
            if (e.pos >= e.src.len or e.src[e.pos] != ')') return null;
            e.pos += 1;
            return v;
        }
        if (std.ascii.isDigit(e.src[e.pos])) {
            const start = e.pos;
            var is_flt = false;
            while (e.pos < e.src.len and (std.ascii.isDigit(e.src[e.pos]) or e.src[e.pos] == '.')) {
                if (e.src[e.pos] == '.') is_flt = true;
                e.pos += 1;
            }
            const tok = e.src[start..e.pos];
            if (is_flt) return .{ .float = std.fmt.parseFloat(f64, tok) catch return null };
            return .{ .int = std.fmt.parseInt(i64, tok, 10) catch return null };
        }
        if (std.ascii.isAlphabetic(e.src[e.pos]) or e.src[e.pos] == '_') {
            const start = e.pos;
            while (e.pos < e.src.len and (std.ascii.isAlphanumeric(e.src[e.pos]) or e.src[e.pos] == '_')) e.pos += 1;
            const name = e.src[start..e.pos];
            if (std.mem.eql(u8, name, "len")) {
                e.skipWs();
                if (e.pos < e.src.len and e.src[e.pos] == '(') {
                    e.pos += 1;
                    const inner = e.parseAtom() orelse return null;
                    e.skipWs();
                    if (e.pos >= e.src.len or e.src[e.pos] != ')') return null;
                    e.pos += 1;
                    if (inner == .raw) {
                        const s = inner.raw;
                        if (s.len >= 2 and ((s[0] == '\'' and s[s.len - 1] == '\'') or (s[0] == '"' and s[s.len - 1] == '"'))) {
                            return .{ .int = @intCast(s.len - 2) };
                        }
                        if (s.len >= 2 and ((s[0] == '[' and s[s.len - 1] == ']') or (s[0] == '(' and s[s.len - 1] == ')'))) {
                            const mid = std.mem.trim(u8, s[1 .. s.len - 1], " ");
                            if (mid.len == 0) return .{ .int = 0 };
                            return .{ .int = @intCast(std.mem.count(u8, mid, ",") + 1) };
                        }
                    }
                    return null;
                }
            }
            for (e.vars) |v| {
                if (std.mem.eql(u8, v.name, name)) {
                    if (std.fmt.parseInt(i64, v.value, 10)) |iv| return .{ .int = iv } else |_| {}
                    if (std.fmt.parseFloat(f64, v.value)) |fv| return .{ .float = fv } else |_| {}
                    return .{ .raw = v.value };
                }
            }
            return null;
        }
        return null;
    }
};

/// The program's stops, as `stopped` events; its end, as `terminated`.
fn eventsThread(a: *Adapter) void {
    var stream_opt: ?Io.net.Stream = null;
    if (a.dbg_server) |*srv| {
        stream_opt = srv.accept(a.io) catch null;
        srv.deinit(a.io);
        a.dbg_server = null;
    }
    if (stream_opt) |stream| {
        a.cmd_lock.lockUncancelable(a.io);
        a.dbg_stream = stream;
        a.cmd_lock.unlock(a.io);
        a.sendBreaks();
        a.command(if (a.stop_on_entry) "s\n" else "c\n");
        var buf: [8192]u8 = undefined;
        var rd = stream.reader(a.io, &buf);
        var frames = std.ArrayListUnmanaged(Frame).empty;
        var vars = std.ArrayListUnmanaged(Var).empty;
        var line_no: usize = 0;
        var first_stop = true;
        while (true) {
            const raw = rd.interface.takeDelimiterExclusive('\n') catch break;
            rd.interface.toss(1);
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len < 1) continue;
            switch (line[0]) {
                'S' => {
                    frames = .empty;
                    vars = .empty;
                    var it = std.mem.splitScalar(u8, line[2..], ' ');
                    line_no = std.fmt.parseInt(usize, it.next() orelse "0", 10) catch 0;
                },
                'F' => {
                    var it = std.mem.splitScalar(u8, line[2..], '\t');
                    const name = a.gpa.dupe(u8, it.next() orelse "") catch "";
                    const file = a.gpa.dupe(u8, it.next() orelse "") catch "";
                    const ln = std.fmt.parseInt(usize, it.next() orelse "0", 10) catch 0;
                    frames.append(a.gpa, .{ .name = name, .file = file, .line = ln }) catch {};
                },
                'V' => {
                    const t = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
                    vars.append(a.gpa, .{ .name = a.gpa.dupe(u8, line[2..t]) catch "", .value = a.gpa.dupe(u8, line[t + 1 ..]) catch "" }) catch {};
                },
                'E' => {
                    a.lock.lockUncancelable(a.io);
                    a.frames = frames;
                    a.vars = vars;
                    a.lock.unlock(a.io);
                    const reason = if (first_stop and a.stop_on_entry) "entry" else "breakpoint";
                    first_stop = false;
                    const body = std.fmt.allocPrint(a.gpa, "{{\"reason\":\"{s}\",\"threadId\":1,\"allThreadsStopped\":true}}", .{reason}) catch continue;
                    a.event("stopped", body);
                },
                else => {},
            }
        }
        a.cmd_lock.lockUncancelable(a.io);
        a.dbg_stream = null;
        a.cmd_lock.unlock(a.io);
        stream.close(a.io);
    }
    var code: u32 = 0;
    if (a.child) |*ch| {
        const term = ch.wait(a.io) catch null;
        if (term) |t| code = switch (t) {
            .exited => |x| x,
            else => 1,
        };
    }
    const body = std.fmt.allocPrint(a.gpa, "{{\"exitCode\":{d}}}", .{code}) catch "{\"exitCode\":0}";
    a.event("exited", body);
    a.event("terminated", "{}");
}

/// The program's output, as `output` events.
fn pipeThread(a: *Adapter, file: Io.File, category: []const u8) void {
    var buf: [4096]u8 = undefined;
    var r = file.readerStreaming(a.io, &buf);
    while (true) {
        const n = r.interface.readSliceShort(buf[0..]) catch break;
        if (n == 0) break;
        a.output(category, buf[0..n]);
    }
}

fn field(v: json.Value, name: []const u8) json.Value {
    if (v != .object) return .{ .null = {} };
    return v.object.get(name) orelse .{ .null = {} };
}

fn strOf(v: json.Value) ?[]const u8 {
    return if (v == .string) v.string else null;
}

fn intOf(v: json.Value) usize {
    return if (v == .integer and v.integer >= 0) @intCast(v.integer) else 0;
}

pub fn run(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: Io, env: *std.process.Environ.Map, out: *Writer) !void {
    var exe_buf: [4096]u8 = undefined;
    const n = std.process.executablePath(io, &exe_buf) catch 0;
    var a = Adapter{ .gpa = gpa, .io = io, .out = out, .self_exe = if (n > 0) try arena.dupe(u8, exe_buf[0..n]) else "zy", .env = env };
    var in_buf: [64 * 1024]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &in_buf);
    const r = &reader.interface;
    while (true) {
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
        if (!(try a.handle(msg))) return;
    }
}
