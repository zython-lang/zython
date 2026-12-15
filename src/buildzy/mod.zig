//! `build.zy`: the project file (dependencies, C libraries, flags) and its parser.

const std = @import("std");
const types = @import("../types.zig");

const TypeStore = types.TypeStore;
const Type = types.Type;

pub const BuildError = error{
    UnexpectedToken,
    InvalidSection,
    MissingValue,
    OutOfMemory,
};

pub const Diagnostic = struct {
    msg: []const u8,
    line: usize,
    col: usize,
};

pub const Dep = struct {
    name: []const u8,
    version: []const u8,
};

/// Parsed contents of a build.zy file.
pub const BuildConfig = struct {
    arena: std.mem.Allocator,
    project: ?[]const u8 = null,
    version: ?[]const u8 = null,
    /// variable name -> type annotation string (e.g. "age" -> "u8")
    types: std.StringHashMap([]const u8),
    deps: std.ArrayList(Dep),
    /// Banderas de enlazado, tal cual se le pasan a `zig build-exe`: bibliotecas
    /// (`-lSDL3`), rutas (`-L/usr/local/lib`, `-I/usr/include/...`) y objetos
    /// `.o`. Sin esto no se puede hablar con ninguna biblioteca del sistema.
    link: std.ArrayList([]const u8),
    /// `unsafe:`: the modules allowed to use `bare` and `zython.lowlevel`
    /// (file stems, one per line; `*` at the end matches a prefix). Empty:
    /// no restriction.
    unsafe: std.ArrayList([]const u8),
    /// `linker_script = "kernel.ld"`: the program is linked with it.
    linker_script: ?[]const u8 = null,
    /// `kernel = true`: freestanding ring-0 kernel flags (-mno-red-zone, no SSE/AVX).
    kernel: bool = false,
    /// `code_model = "kernel"`: explicit -mcmodel passed to Zig/LLVM.
    code_model: ?[]const u8 = null,
    /// `opt = "ReleaseSafe"`: project-default optimization mode (overridden by ZY_OPT).
    opt: ?[]const u8 = null,
    /// `retpoline = true`: enable x86-64 Spectre v2 retpoline mitigations.
    retpoline: bool = false,
    /// `cet_ibt = true`: enable hardware branch-target / shadow-stack hardening (x86-64 CET / aarch64 PAC+BTI).
    cet_ibt: bool = false,
    /// `zero_call_used_regs = true`: request clearing call-used registers on return where supported.
    zero_call_used_regs: bool = false,
    /// `core_strict_noalloc = true`: forbid implicit allocations outside `@boot_init` at compile time.
    core_strict_noalloc: bool = false,
    /// `free_threaded = true`: spawn `threading.Thread` as true 1:1 OS threads without the GIL.
    free_threaded: bool = false,
    /// `targets:`: project-defined target aliases (`name = zig-triple`, e.g. `x86_64-custom = x86_64-linux-gnu`).
    targets: std.StringHashMap([]const u8),

    pub fn init(arena: std.mem.Allocator) BuildConfig {
        return .{
            .arena = arena,
            .types = std.StringHashMap([]const u8).init(arena),
            .deps = std.ArrayList(Dep).empty,
            .link = std.ArrayList([]const u8).empty,
            .unsafe = std.ArrayList([]const u8).empty,
            .targets = std.StringHashMap([]const u8).init(arena),
        };
    }

    /// Build a TypeHints map (variable name -> *Type) from the `types:` section.
    /// Resolves annotation strings via the type store.
    pub fn toTypeHints(self: *BuildConfig, store: *TypeStore) BuildError!std.StringHashMap(*Type) {
        var hints = std.StringHashMap(*Type).init(self.arena);
        var it = self.types.iterator();
        while (it.next()) |entry| {
            const ty = (types.parseAnnotation(store, entry.value_ptr.*) catch return BuildError.OutOfMemory) orelse continue;
            try hints.put(entry.key_ptr.*, ty);
        }
        return hints;
    }
};

const Section = enum {
    none,
    types,
    deps,
    link,
    unsafe,
    targets,
};

pub const Parser = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    config: BuildConfig,
    diag: ?Diagnostic = null,

    pub fn init(arena: std.mem.Allocator, src: []const u8) Parser {
        return .{ .arena = arena, .src = src, .config = BuildConfig.init(arena) };
    }

    fn fail(self: *Parser, msg: []const u8, line: usize, col: usize, comptime e: BuildError) BuildError {
        self.diag = .{ .msg = msg, .line = line, .col = col };
        return e;
    }

    pub fn parse(self: *Parser) BuildError!*BuildConfig {
        var line_no: usize = 0;
        var it = std.mem.splitScalar(u8, self.src, '\n');
        var section: Section = .none;

        while (it.next()) |raw_line| {
            line_no += 1;
            const line = stripComment(raw_line);
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len == 0) continue;

            // Section header: `types:`, `deps:` (a bare token ending in ':').
            if (isSectionHeader(trimmed)) |hdr| {
                section = parseSectionName(hdr) orelse {
                    const m = try std.fmt.allocPrint(self.arena, "unknown section '{s}'", .{hdr});
                    return self.fail(m, line_no, 1, BuildError.InvalidSection);
                };
                continue;
            }

            // La sección `link:` son banderas sueltas, una por línea, no pares
            // `clave = valor`: se le pasan a `zig build-exe` tal cual.
            if (section == .link) {
                try self.config.link.append(self.arena, try self.arena.dupe(u8, unquote(trimmed)));
                continue;
            }
            if (section == .unsafe) {
                try self.config.unsafe.append(self.arena, try self.arena.dupe(u8, unquote(trimmed)));
                continue;
            }

            // key = value line
            const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse {
                const m = try std.fmt.allocPrint(self.arena, "expected 'key = value' on line", .{});
                return self.fail(m, line_no, 1, BuildError.MissingValue);
            };
            const key = std.mem.trim(u8, trimmed[0..eq], " \t");
            const val_raw = std.mem.trim(u8, trimmed[eq + 1 ..], " \t");
            const val = unquote(val_raw);

            switch (section) {
                .none => {
                    if (std.mem.eql(u8, key, "project")) {
                        self.config.project = try self.arena.dupe(u8, val);
                    } else if (std.mem.eql(u8, key, "version")) {
                        self.config.version = try self.arena.dupe(u8, val);
                    } else if (std.mem.eql(u8, key, "linker_script")) {
                        self.config.linker_script = try self.arena.dupe(u8, val);
                    } else if (std.mem.eql(u8, key, "kernel")) {
                        self.config.kernel = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else if (std.mem.eql(u8, key, "code_model")) {
                        self.config.code_model = try self.arena.dupe(u8, val);
                    } else if (std.mem.eql(u8, key, "opt")) {
                        self.config.opt = try self.arena.dupe(u8, val);
                    } else if (std.mem.eql(u8, key, "retpoline")) {
                        self.config.retpoline = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else if (std.mem.eql(u8, key, "cet_ibt")) {
                        self.config.cet_ibt = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else if (std.mem.eql(u8, key, "zero_call_used_regs")) {
                        self.config.zero_call_used_regs = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else if (std.mem.eql(u8, key, "core_strict_noalloc")) {
                        self.config.core_strict_noalloc = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else if (std.mem.eql(u8, key, "free_threaded")) {
                        self.config.free_threaded = std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1");
                    } else {
                        const m = try std.fmt.allocPrint(self.arena, "unknown top-level key '{s}'", .{key});
                        return self.fail(m, line_no, 1, BuildError.UnexpectedToken);
                    }
                },
                .types => {
                    try self.config.types.put(
                        try self.arena.dupe(u8, key),
                        try self.arena.dupe(u8, val),
                    );
                },
                .deps => {
                    try self.config.deps.append(self.arena, .{
                        .name = try self.arena.dupe(u8, key),
                        .version = try self.arena.dupe(u8, val),
                    });
                },
                .targets => {
                    try self.config.targets.put(
                        try self.arena.dupe(u8, key),
                        try self.arena.dupe(u8, val),
                    );
                },
                .link, .unsafe => unreachable, // tratadas arriba
            }
        }

        const cfg = try self.arena.create(BuildConfig);
        cfg.* = self.config;
        return cfg;
    }
};

fn stripComment(line: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, line, '#')) |i| return line[0..i];
    return line;
}

/// If `trimmed` is a bare section header like "types:" returns "types".
fn isSectionHeader(trimmed: []const u8) ?[]const u8 {
    if (trimmed.len < 2) return null;
    if (trimmed[trimmed.len - 1] != ':') return null;
    const name = std.mem.trim(u8, trimmed[0 .. trimmed.len - 1], " \t");
    // A header has no '=' and is a single identifier word.
    if (std.mem.indexOfScalar(u8, name, '=') != null) return null;
    if (std.mem.indexOfScalar(u8, name, ' ') != null) return null;
    return name;
}

fn parseSectionName(name: []const u8) ?Section {
    if (std.mem.eql(u8, name, "types")) return .types;
    if (std.mem.eql(u8, name, "deps")) return .deps;
    if (std.mem.eql(u8, name, "link")) return .link;
    if (std.mem.eql(u8, name, "unsafe")) return .unsafe;
    if (std.mem.eql(u8, name, "targets")) return .targets;
    return null;
}

fn unquote(s: []const u8) []const u8 {
    if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') {
        return s[1 .. s.len - 1];
    }
    return s;
}

/// Convenience: parse a build.zy from file path. Returns null config text if file is absent.
pub fn parseFile(arena: std.mem.Allocator, path: []const u8) BuildError!?*BuildConfig {
    const file = std.fs.cwd().openFile(path, .{}) catch return null;
    defer file.close();
    const data = file.readToEndAlloc(arena, 1 << 20) catch return BuildError.OutOfMemory;
    var p = Parser.init(arena, data);
    return try p.parse();
}

// ====================== TESTS ======================

const testing = std.testing;

const sample =
    \\project = "myapp"
    \\version = "1.0.0"
    \\
    \\types:
    \\    age = u8
    \\    price = f32
    \\
    \\deps:
    \\    raylib = "5.0"
;

test "parse project and version" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser.init(a, sample);
    const cfg = try p.parse();
    try testing.expectEqualStrings("myapp", cfg.project.?);
    try testing.expectEqualStrings("1.0.0", cfg.version.?);
}

test "parse types section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser.init(a, sample);
    const cfg = try p.parse();
    try testing.expectEqualStrings("u8", cfg.types.get("age").?);
    try testing.expectEqualStrings("f32", cfg.types.get("price").?);
}

test "parse deps section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser.init(a, sample);
    const cfg = try p.parse();
    try testing.expectEqual(@as(usize, 1), cfg.deps.items.len);
    try testing.expectEqualStrings("raylib", cfg.deps.items[0].name);
    try testing.expectEqualStrings("5.0", cfg.deps.items[0].version);
}

test "toTypeHints resolves types" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser.init(a, sample);
    const cfg = try p.parse();
    var store = TypeStore.init(a);
    var hints = try cfg.toTypeHints(&store);
    const age = hints.get("age").?;
    try testing.expectEqual(types.TypeKind.int, age.kind);
    try testing.expectEqual(@as(u8, 8), age.int.bits);
    try testing.expectEqual(false, age.int.signed);
    const price = hints.get("price").?;
    try testing.expectEqual(types.TypeKind.float, price.kind);
    try testing.expectEqual(@as(u8, 32), price.float.bits);
}

test "comments and blank lines ignored" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\# a comment
        \\project = "x"  # inline comment
        \\
        \\types:
        \\    n = i64
    ;
    var p = Parser.init(a, src);
    const cfg = try p.parse();
    try testing.expectEqualStrings("x", cfg.project.?);
    try testing.expectEqualStrings("i64", cfg.types.get("n").?);
}

test "unknown section errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\bogus:
        \\    x = 1
    ;
    var p = Parser.init(a, src);
    try testing.expectError(BuildError.InvalidSection, p.parse());
}

test "typechecker integration uses build.zy hints" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lexer = @import("../lexer.zig");
    const parser = @import("../parser.zig");
    const typechecker = @import("../typechecker.zig");

    const zy_src =
        \\types:
        \\    edad = u8
    ;
    var bp = Parser.init(a, zy_src);
    const cfg = try bp.parse();

    var lex = lexer.Lexer.init(a, "edad = leer()");
    const toks = try lex.tokenize();
    var pp = parser.Parser.init(a, toks);
    const prog = try pp.parseProgram();

    const store = try a.create(TypeStore);
    store.* = TypeStore.init(a);

    var hints = try cfg.toTypeHints(store);
    var tc = typechecker.TypeChecker.init(a, store);
    tc.setHints(&hints);
    try tc.check(prog); // should not error: edad resolved from build.zy
}
