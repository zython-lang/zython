// ---- runtime/16_exceptions.zig ----
// ---- Exceptions (Fase 1) ----
// A raised Python exception is represented by a small descriptor stored in a
// thread-local global. Functions that can raise return `__zy_RErr!T`; `raise`
// sets `__zy_exc` and returns `error.ZyRaise`, which propagates via Zig's
// error unions until a `try/except` catches it (matching by type id against
// the built-in hierarchy) or it reaches the top level and aborts with a
// Python-style traceback.
const __zy_RErr = error{ZyRaise};

const ZyExc = struct {
    type_id: u32 = 0,
    msg: []const u8 = "",
    // Where it was raised, for the traceback.
    line: u32 = 0,
    file: []const u8 = "",
    // The call stack rendered at raise time (the frames are gone by the
    // time the exception reaches the top).
    tb: []const u8 = "",
    // Chained cause (`raise X from Y`): type id + message of the cause, or 0.
    cause_id: u32 = 0,
    cause_msg: []const u8 = "",
    // The tracebacks of the cause and of the context (the exception being
    // handled), as they were when those were raised: printed above this
    // one's when nothing catches it.
    cause_tb: []const u8 = "",
    context_tb: []const u8 = "",
    // Raised with `from` (a cause or None): `__suppress_context__`.
    suppress: bool = false,
    // Which exception object this is (`e is ex`), 0 until one is asked for.
    uid: u32 = 0,
    // The exception being handled when this one was raised (`__context__`),
    // and which object it is.
    context_id: u32 = 0,
    context_msg: []const u8 = "",
    context_uid: u32 = 0,
    /// The cause and the context as the exception objects they are (their
    /// own object, arguments and chain), when they are known as such: the
    /// exception being handled, or `raise X from e` with `e` an exception
    /// value (`e.__cause__ is e.__context__`, `e.__cause__.code`).
    cause_ref: ?*const __ZyExcVal = null,
    context_ref: ?*const __ZyExcVal = null,
    // La instancia lanzada, cuando la excepción es de una clase del
    // usuario. `except E as e` la recupera para que `e` sea el objeto y no
    // solo su mensaje. `obj_id` dice de qué clase es exactamente.
    obj: ?*anyopaque = null,
    obj_id: u32 = 0,
    /// Los argumentos con que se lanzó (`raise E(a, b)`), como tupla
    /// dinámica; null si se lanzó solo con un mensaje (entonces `e.args`
    /// es `(mensaje,)`).
    args: ?ZyAny = null,
    /// Attributes set on a built-in exception value (`e.extra = 5`): a
    /// `dict[str, Any]` handle.
    xattrs: ?*anyopaque = null,
    /// The column (1-based) of the operator that raised, when known (a
    /// division by zero): where the traceback's `^^` goes.
    col: u32 = 0,
};

// The single in-flight exception. Only valid while an `error.ZyRaise` is
// propagating; handlers read it immediately after catching.
threadlocal var __zy_exc: ZyExc = .{};

// Built-in exception type ids. Mirrors a subset of Python's hierarchy. The
// parent table drives `except`-by-type matching (an `except Parent` catches
// any subclass). User-defined exception classes are appended at ids >= 1000
// by generated code via __zy_user_exc_parent.
const __ZY_BASE_EXCEPTION: u32 = 1;
const __ZY_EXCEPTION: u32 = 2;
const __ZY_VALUE_ERROR: u32 = 3;
const __ZY_TYPE_ERROR: u32 = 4;
const __ZY_KEY_ERROR: u32 = 5;
const __ZY_INDEX_ERROR: u32 = 6;
const __ZY_ZERO_DIVISION_ERROR: u32 = 7;
const __ZY_RUNTIME_ERROR: u32 = 8;
const __ZY_STOP_ITERATION: u32 = 9;
const __ZY_ASSERTION_ERROR: u32 = 10;
const __ZY_ATTRIBUTE_ERROR: u32 = 11;
const __ZY_NAME_ERROR: u32 = 12;
const __ZY_NOT_IMPLEMENTED_ERROR: u32 = 13;
const __ZY_OVERFLOW_ERROR: u32 = 14;
const __ZY_ARITHMETIC_ERROR: u32 = 15;
const __ZY_LOOKUP_ERROR: u32 = 16;
const __ZY_OS_ERROR: u32 = 17;
const __ZY_FILE_NOT_FOUND_ERROR: u32 = 18;
const __ZY_IO_ERROR: u32 = 19;
const __ZY_KEYBOARD_INTERRUPT: u32 = 20;
const __ZY_CONNECTION_ERROR: u32 = 21;
const __ZY_CONNECTION_REFUSED_ERROR: u32 = 22;
const __ZY_TIMEOUT_ERROR: u32 = 23;
const __ZY_PERMISSION_ERROR: u32 = 24;
const __ZY_IS_A_DIRECTORY_ERROR: u32 = 25;
const __ZY_QUEUE_EMPTY: u32 = 26;
const __ZY_QUEUE_FULL: u32 = 27;
const __ZY_EOF_ERROR: u32 = 28;
const __ZY_BROKEN_PIPE_ERROR: u32 = 29;
const __ZY_AIO_QUEUE_EMPTY: u32 = 30;
const __ZY_AIO_QUEUE_FULL: u32 = 31;
const __ZY_SYNTAX_ERROR: u32 = 32;
const __ZY_SUBPROCESS_ERROR: u32 = 33;
const __ZY_CALLED_PROCESS_ERROR: u32 = 34;
const __ZY_TIMEOUT_EXPIRED: u32 = 35;
const __ZY_FILE_EXISTS_ERROR: u32 = 36;
const __ZY_NOT_A_DIRECTORY_ERROR: u32 = 37;
const __ZY_UNICODE_ERROR: u32 = 38;
const __ZY_UNICODE_DECODE_ERROR: u32 = 39;
const __ZY_UNICODE_ENCODE_ERROR: u32 = 40;
const __ZY_UNICODE_TRANSLATE_ERROR: u32 = 41;
const __ZY_IMPORT_ERROR: u32 = 42;
const __ZY_MODULE_NOT_FOUND_ERROR: u32 = 43;
const __ZY_RECURSION_ERROR: u32 = 44;
const __ZY_MEMORY_ERROR: u32 = 45;
const __ZY_SYSTEM_EXIT: u32 = 46;
const __ZY_GENERATOR_EXIT: u32 = 47;
const __ZY_STOP_ASYNC_ITERATION: u32 = 48;
const __ZY_BUFFER_ERROR: u32 = 49;
const __ZY_CHILD_PROCESS_ERROR: u32 = 50;
const __ZY_PROCESS_LOOKUP_ERROR: u32 = 51;
const __ZY_INTERRUPTED_ERROR: u32 = 52;
const __ZY_BLOCKING_IO_ERROR: u32 = 53;
const __ZY_CONNECTION_RESET_ERROR: u32 = 54;
const __ZY_CONNECTION_ABORTED_ERROR: u32 = 55;
const __ZY_UNBOUND_LOCAL_ERROR: u32 = 56;
const __ZY_FLOATING_POINT_ERROR: u32 = 57;
const __ZY_INDENTATION_ERROR: u32 = 58;
const __ZY_TAB_ERROR: u32 = 59;
const __ZY_REFERENCE_ERROR: u32 = 60;
const __ZY_SYSTEM_ERROR: u32 = 61;
const __ZY_PYTHON_FINALIZATION_ERROR: u32 = 62;
const __ZY_WARNING: u32 = 63;
const __ZY_USER_WARNING: u32 = 64;
const __ZY_DEPRECATION_WARNING: u32 = 65;
const __ZY_PENDING_DEPRECATION_WARNING: u32 = 66;
const __ZY_SYNTAX_WARNING: u32 = 67;
const __ZY_RUNTIME_WARNING: u32 = 68;
const __ZY_FUTURE_WARNING: u32 = 69;
const __ZY_IMPORT_WARNING: u32 = 70;
const __ZY_UNICODE_WARNING: u32 = 71;
const __ZY_BYTES_WARNING: u32 = 72;
const __ZY_RESOURCE_WARNING: u32 = 73;
const __ZY_ENCODING_WARNING: u32 = 74;
const __ZY_JSON_DECODE_ERROR: u32 = 76;
const __ZY_AIO_CANCELLED: u32 = 77;
const __ZY_AIO_INVALID_STATE: u32 = 78;
const __ZY_SOCKET_GAIERROR: u32 = 79;
const __ZY_SOCKET_HERROR: u32 = 80;
const __ZY_INCOMPLETE_INPUT_ERROR: u32 = 81;
const __ZY_FIRST_USER_EXC: u32 = 1000;
/// Exception classes made when the program runs (a C extension's, by
/// `PyErr_NewException`): numbered from here, each with its full name and
/// its parent's id, so `except` tells them apart as Python does.
const __ZY_FIRST_DYN_EXC: u32 = 1 << 30;
const __ZyDynExc = struct { name: []const u8, parent: u32 };
var __zy_dyn_excs: std.ArrayListUnmanaged(__ZyDynExc) = .empty;
fn __zy_dyn_exc_new(name: []const u8, parent: u32) u32 {
    __zy_dyn_excs.append(__zy_heap, .{ .name = name, .parent = parent }) catch @panic("MemoryError");
    return __ZY_FIRST_DYN_EXC + @as(u32, @intCast(__zy_dyn_excs.items.len - 1));
}

fn __zy_exc_name(id: u32) []const u8 {
    if (id >= __ZY_FIRST_DYN_EXC and id - __ZY_FIRST_DYN_EXC < __zy_dyn_excs.items.len) return __zy_dyn_excs.items[id - __ZY_FIRST_DYN_EXC].name;
    return switch (id) {
        __ZY_BASE_EXCEPTION => "BaseException",
        __ZY_EXCEPTION => "Exception",
        __ZY_VALUE_ERROR => "ValueError",
        __ZY_TYPE_ERROR => "TypeError",
        __ZY_KEY_ERROR => "KeyError",
        __ZY_INDEX_ERROR => "IndexError",
        __ZY_ZERO_DIVISION_ERROR => "ZeroDivisionError",
        __ZY_RUNTIME_ERROR => "RuntimeError",
        __ZY_STOP_ITERATION => "StopIteration",
        __ZY_ASSERTION_ERROR => "AssertionError",
        __ZY_ATTRIBUTE_ERROR => "AttributeError",
        __ZY_NAME_ERROR => "NameError",
        __ZY_NOT_IMPLEMENTED_ERROR => "NotImplementedError",
        __ZY_OVERFLOW_ERROR => "OverflowError",
        __ZY_ARITHMETIC_ERROR => "ArithmeticError",
        __ZY_LOOKUP_ERROR => "LookupError",
        __ZY_OS_ERROR => "OSError",
        __ZY_FILE_NOT_FOUND_ERROR => "FileNotFoundError",
        __ZY_IO_ERROR => "IOError",
        __ZY_KEYBOARD_INTERRUPT => "KeyboardInterrupt",
        __ZY_CONNECTION_ERROR => "ConnectionError",
        __ZY_CONNECTION_REFUSED_ERROR => "ConnectionRefusedError",
        __ZY_TIMEOUT_ERROR => "TimeoutError",
        __ZY_PERMISSION_ERROR => "PermissionError",
        __ZY_IS_A_DIRECTORY_ERROR => "IsADirectoryError",
        __ZY_FILE_EXISTS_ERROR => "FileExistsError",
        __ZY_NOT_A_DIRECTORY_ERROR => "NotADirectoryError",
        __ZY_UNICODE_ERROR => "UnicodeError",
        __ZY_UNICODE_DECODE_ERROR => "UnicodeDecodeError",
        __ZY_UNICODE_ENCODE_ERROR => "UnicodeEncodeError",
        __ZY_UNICODE_TRANSLATE_ERROR => "UnicodeTranslateError",
        __ZY_IMPORT_ERROR => "ImportError",
        __ZY_MODULE_NOT_FOUND_ERROR => "ModuleNotFoundError",
        __ZY_RECURSION_ERROR => "RecursionError",
        __ZY_MEMORY_ERROR => "MemoryError",
        __ZY_SYSTEM_EXIT => "SystemExit",
        __ZY_GENERATOR_EXIT => "GeneratorExit",
        __ZY_STOP_ASYNC_ITERATION => "StopAsyncIteration",
        __ZY_BUFFER_ERROR => "BufferError",
        __ZY_CHILD_PROCESS_ERROR => "ChildProcessError",
        __ZY_PROCESS_LOOKUP_ERROR => "ProcessLookupError",
        __ZY_INTERRUPTED_ERROR => "InterruptedError",
        __ZY_BLOCKING_IO_ERROR => "BlockingIOError",
        __ZY_CONNECTION_RESET_ERROR => "ConnectionResetError",
        __ZY_CONNECTION_ABORTED_ERROR => "ConnectionAbortedError",
        __ZY_UNBOUND_LOCAL_ERROR => "UnboundLocalError",
        __ZY_FLOATING_POINT_ERROR => "FloatingPointError",
        __ZY_INDENTATION_ERROR => "IndentationError",
        __ZY_TAB_ERROR => "TabError",
        __ZY_REFERENCE_ERROR => "ReferenceError",
        __ZY_SYSTEM_ERROR => "SystemError",
        __ZY_PYTHON_FINALIZATION_ERROR => "PythonFinalizationError",
        __ZY_WARNING => "Warning",
        __ZY_USER_WARNING => "UserWarning",
        __ZY_DEPRECATION_WARNING => "DeprecationWarning",
        __ZY_PENDING_DEPRECATION_WARNING => "PendingDeprecationWarning",
        __ZY_SYNTAX_WARNING => "SyntaxWarning",
        __ZY_RUNTIME_WARNING => "RuntimeWarning",
        __ZY_FUTURE_WARNING => "FutureWarning",
        __ZY_IMPORT_WARNING => "ImportWarning",
        __ZY_UNICODE_WARNING => "UnicodeWarning",
        __ZY_BYTES_WARNING => "BytesWarning",
        __ZY_RESOURCE_WARNING => "ResourceWarning",
        __ZY_ENCODING_WARNING => "EncodingWarning",
        // Como las nombra CPython en una traza.
        __ZY_QUEUE_EMPTY => "_queue.Empty",
        __ZY_QUEUE_FULL => "queue.Full",
        __ZY_EOF_ERROR => "EOFError",
        __ZY_BROKEN_PIPE_ERROR => "BrokenPipeError",
        __ZY_AIO_QUEUE_EMPTY => "asyncio.queues.QueueEmpty",
        __ZY_AIO_QUEUE_FULL => "asyncio.queues.QueueFull",
        __ZY_SYNTAX_ERROR => "SyntaxError",
        __ZY_SUBPROCESS_ERROR => "subprocess.SubprocessError",
        __ZY_CALLED_PROCESS_ERROR => "subprocess.CalledProcessError",
        __ZY_TIMEOUT_EXPIRED => "subprocess.TimeoutExpired",
        __ZY_JSON_DECODE_ERROR => "json.decoder.JSONDecodeError",
        __ZY_AIO_CANCELLED => "asyncio.exceptions.CancelledError",
        __ZY_AIO_INVALID_STATE => "asyncio.exceptions.InvalidStateError",
        __ZY_SOCKET_GAIERROR => "socket.gaierror",
        __ZY_SOCKET_HERROR => "socket.herror",
        __ZY_INCOMPLETE_INPUT_ERROR => "_IncompleteInputError",
        else => __zy_user_exc_name(id),
    };
}

// Built-in parent links. Returns 0 for roots (BaseException's parent).
fn __zy_builtin_parent(id: u32) u32 {
    if (id >= __ZY_FIRST_DYN_EXC and id - __ZY_FIRST_DYN_EXC < __zy_dyn_excs.items.len) return __zy_dyn_excs.items[id - __ZY_FIRST_DYN_EXC].parent;
    return switch (id) {
        __ZY_BASE_EXCEPTION => 0,
        __ZY_EXCEPTION => __ZY_BASE_EXCEPTION,
        __ZY_KEYBOARD_INTERRUPT => __ZY_BASE_EXCEPTION,
        __ZY_VALUE_ERROR => __ZY_EXCEPTION,
        __ZY_TYPE_ERROR => __ZY_EXCEPTION,
        __ZY_RUNTIME_ERROR => __ZY_EXCEPTION,
        __ZY_STOP_ITERATION => __ZY_EXCEPTION,
        __ZY_ASSERTION_ERROR => __ZY_EXCEPTION,
        __ZY_ATTRIBUTE_ERROR => __ZY_EXCEPTION,
        __ZY_NAME_ERROR => __ZY_EXCEPTION,
        __ZY_ARITHMETIC_ERROR => __ZY_EXCEPTION,
        __ZY_LOOKUP_ERROR => __ZY_EXCEPTION,
        __ZY_OS_ERROR => __ZY_EXCEPTION,
        __ZY_OVERFLOW_ERROR => __ZY_ARITHMETIC_ERROR,
        __ZY_ZERO_DIVISION_ERROR => __ZY_ARITHMETIC_ERROR,
        __ZY_KEY_ERROR => __ZY_LOOKUP_ERROR,
        __ZY_INDEX_ERROR => __ZY_LOOKUP_ERROR,
        __ZY_NOT_IMPLEMENTED_ERROR => __ZY_RUNTIME_ERROR,
        __ZY_FILE_NOT_FOUND_ERROR => __ZY_OS_ERROR,
        __ZY_IO_ERROR => __ZY_OS_ERROR,
        __ZY_PERMISSION_ERROR => __ZY_OS_ERROR,
        __ZY_IS_A_DIRECTORY_ERROR => __ZY_OS_ERROR,
        __ZY_FILE_EXISTS_ERROR => __ZY_OS_ERROR,
        __ZY_NOT_A_DIRECTORY_ERROR => __ZY_OS_ERROR,
        __ZY_TIMEOUT_ERROR => __ZY_OS_ERROR,
        __ZY_CONNECTION_ERROR => __ZY_OS_ERROR,
        __ZY_CONNECTION_REFUSED_ERROR => __ZY_CONNECTION_ERROR,
        __ZY_QUEUE_EMPTY => __ZY_EXCEPTION,
        __ZY_QUEUE_FULL => __ZY_EXCEPTION,
        __ZY_EOF_ERROR => __ZY_EXCEPTION,
        __ZY_BROKEN_PIPE_ERROR => __ZY_CONNECTION_ERROR,
        __ZY_AIO_QUEUE_EMPTY => __ZY_EXCEPTION,
        __ZY_AIO_QUEUE_FULL => __ZY_EXCEPTION,
        __ZY_SYNTAX_ERROR => __ZY_EXCEPTION,
        __ZY_SUBPROCESS_ERROR => __ZY_EXCEPTION,
        __ZY_CALLED_PROCESS_ERROR, __ZY_TIMEOUT_EXPIRED => __ZY_SUBPROCESS_ERROR,
        __ZY_UNICODE_ERROR => __ZY_VALUE_ERROR,
        __ZY_UNICODE_DECODE_ERROR => __ZY_UNICODE_ERROR,
        __ZY_UNICODE_ENCODE_ERROR => __ZY_UNICODE_ERROR,
        __ZY_UNICODE_TRANSLATE_ERROR => __ZY_UNICODE_ERROR,
        __ZY_IMPORT_ERROR => __ZY_EXCEPTION,
        __ZY_MODULE_NOT_FOUND_ERROR => __ZY_IMPORT_ERROR,
        __ZY_RECURSION_ERROR => __ZY_RUNTIME_ERROR,
        __ZY_MEMORY_ERROR => __ZY_EXCEPTION,
        __ZY_SYSTEM_EXIT => __ZY_BASE_EXCEPTION,
        __ZY_GENERATOR_EXIT => __ZY_BASE_EXCEPTION,
        __ZY_STOP_ASYNC_ITERATION => __ZY_EXCEPTION,
        __ZY_BUFFER_ERROR => __ZY_EXCEPTION,
        __ZY_CHILD_PROCESS_ERROR => __ZY_OS_ERROR,
        __ZY_PROCESS_LOOKUP_ERROR => __ZY_OS_ERROR,
        __ZY_INTERRUPTED_ERROR => __ZY_OS_ERROR,
        __ZY_BLOCKING_IO_ERROR => __ZY_OS_ERROR,
        __ZY_CONNECTION_RESET_ERROR => __ZY_CONNECTION_ERROR,
        __ZY_CONNECTION_ABORTED_ERROR => __ZY_CONNECTION_ERROR,
        __ZY_UNBOUND_LOCAL_ERROR => __ZY_NAME_ERROR,
        __ZY_FLOATING_POINT_ERROR => __ZY_ARITHMETIC_ERROR,
        __ZY_INDENTATION_ERROR => __ZY_SYNTAX_ERROR,
        __ZY_TAB_ERROR => __ZY_INDENTATION_ERROR,
        __ZY_REFERENCE_ERROR => __ZY_EXCEPTION,
        __ZY_SYSTEM_ERROR => __ZY_EXCEPTION,
        __ZY_PYTHON_FINALIZATION_ERROR => __ZY_RUNTIME_ERROR,
        __ZY_WARNING => __ZY_EXCEPTION,
        __ZY_USER_WARNING => __ZY_WARNING,
        __ZY_DEPRECATION_WARNING => __ZY_WARNING,
        __ZY_PENDING_DEPRECATION_WARNING => __ZY_WARNING,
        __ZY_SYNTAX_WARNING => __ZY_WARNING,
        __ZY_RUNTIME_WARNING => __ZY_WARNING,
        __ZY_FUTURE_WARNING => __ZY_WARNING,
        __ZY_IMPORT_WARNING => __ZY_WARNING,
        __ZY_UNICODE_WARNING => __ZY_WARNING,
        __ZY_BYTES_WARNING => __ZY_WARNING,
        __ZY_RESOURCE_WARNING => __ZY_WARNING,
        __ZY_ENCODING_WARNING => __ZY_WARNING,
        __ZY_JSON_DECODE_ERROR => __ZY_VALUE_ERROR,
        __ZY_AIO_CANCELLED => __ZY_BASE_EXCEPTION,
        __ZY_AIO_INVALID_STATE => __ZY_EXCEPTION,
        __ZY_SOCKET_GAIERROR, __ZY_SOCKET_HERROR => __ZY_OS_ERROR,
        __ZY_INCOMPLETE_INPUT_ERROR => __ZY_SYNTAX_ERROR,
        else => __zy_user_exc_parent(id),
    };
}

/// A built-in (or user) exception class used as a value: `cat = UserWarning`,
/// `(ValueError, TypeError)` in a list, `issubclass(cat, Warning)`.
const __ZyExcClass = struct {
    id: u32,
    pub const __zy_pyname = "type";
    /// Called through a dynamic value (`category(message)`): the exception.
    pub const __zy_dyncall = __zy_excclass_dyncall;
    /// One class object per exception class: equal, and the same object
    /// (`type(e) is SyntaxError`), when it is the same class.
    pub fn __zy_eq_m(self: __ZyExcClass, o: __ZyExcClass) bool {
        return self.id == o.id;
    }
    /// The same class, the same hash (a key of a dict: `(text, category)`).
    pub fn __zy_hash_m(self: *const __ZyExcClass) ZyInt {
        return ZyInt.fromI64(@as(i64, self.id) *% 1000003 +% 0x5EC1A55);
    }
    pub fn __zy_repr_m(self: __ZyExcClass) []const u8 {
        const n = __zy_exc_name(self.id);
        // (A class of the program without a module in its name: `__main__`'s.)
        const pre = if (self.id >= __ZY_FIRST_USER_EXC and std.mem.indexOfScalar(u8, n, '.') == null) "__main__." else "";
        return std.mem.concat(__zy_heap, u8, &.{ "<class '", pre, n, "'>" }) catch "<class>";
    }
};
fn __zy_excclass_dyncall(p: *anyopaque, _: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
    const c: *__ZyExcClass = @ptrCast(@alignCast(p));
    const xs = args.iterSlice();
    var e = __ZyExcVal{ .type_id = c.id, .msg = if (xs.len > 0) (if (xs[0] == .str) xs[0].str else __zy_str(xs[0])) else "", .uid = __zy_exc_next_uid() };
    if (xs.len > 0) {
        var l = ZyList(ZyAny).init();
        for (xs) |x| l.append(x);
        e.args_v = .{ .tuple = __zy_box_handle(l) };
    }
    return ZyAny.from(e);
}
fn __zy_excclass_name(c: __ZyExcClass) []const u8 {
    const n = __zy_exc_name(c.id);
    return if (std.mem.lastIndexOfScalar(u8, n, '.')) |k| n[k + 1 ..] else n;
}
fn __zy_excclass_module(c: __ZyExcClass) []const u8 {
    const n = __zy_exc_name(c.id);
    if (std.mem.lastIndexOfScalar(u8, n, '.')) |k| return n[0..k];
    return if (c.id >= __ZY_FIRST_USER_EXC) "__main__" else "builtins";
}
fn __zy_excclass_isa(a: __ZyExcClass, b: __ZyExcClass) bool {
    return __zy_exc_isa(a.id, b.id);
}

/// The exception id of a class however it is held: an exception class
/// value, a class of the program (its type, or a class object in a dynamic
/// value), or such a value in an optional; 0 for any other class or value.
fn __zy_exc_class_id(x: anytype) u32 {
    const T = @TypeOf(x);
    if (comptime T == __ZyExcClass) return x.id;
    // (An exception value standing for its class: `exc_type` of `__exit__`.)
    if (comptime T == __ZyExcVal) return x.type_id;
    if (comptime T == type) return if (comptime @typeInfo(x) == .@"struct" and @hasDecl(x, "__zy_exc_id")) x.__zy_exc_id else 0;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_exc_class_id(v) else 0;
    if (comptime T == ZyAny) {
        if (x != .obj) return 0;
        if (x.obj.vt == __zy_obj_vt(__ZyExcClass)) return @as(*__ZyExcClass, @ptrCast(@alignCast(x.obj.ptr))).id;
        if (x.obj.vt == __zy_obj_vt(__ZyClassObj)) {
            const co: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
            if (co.vt) |v| return v.exc_id;
        }
        return 0;
    }
    return 0;
}

// True if `id` is `target` or a subclass of it (walks the parent chain).
fn __zy_exc_isa(id: u32, target: u32) bool {
    var cur = id;
    var guard: u32 = 0;
    while (cur != 0 and guard < 64) : (guard += 1) {
        if (cur == target) return true;
        // A class of the program with more bases: each of them too.
        if (cur >= 1000) for (__zy_user_exc_extra(cur)) |b| if (__zy_exc_isa(b, target)) return true;
        cur = __zy_builtin_parent(cur);
    }
    return false;
}

/// True if `id` is the class named `name` or a subclass of it (the name as
/// a program writes it: the last part of a dotted one).
fn __zy_exc_isa_name(id: u32, name: []const u8) bool {
    var cur = id;
    var guard: u32 = 0;
    while (cur != 0 and guard < 64) : (guard += 1) {
        const full = __zy_exc_name(cur);
        const short = if (std.mem.lastIndexOfScalar(u8, full, '.')) |k| full[k + 1 ..] else full;
        if (std.mem.eql(u8, short, name)) return true;
        if (cur >= 1000) for (__zy_user_exc_extra(cur)) |b| if (__zy_exc_isa_name(b, name)) return true;
        cur = __zy_builtin_parent(cur);
    }
    return false;
}

/// `except NAME:` with NAME a value known when it runs (an alias, `Error =
/// ValueError`; a parameter, posixpath's `ignored_error=OSError`; a tuple
/// of them): whether the caught exception (`id`) is of one of its classes.
/// Anything else matches nothing (Python's TypeError when it is reached).
fn __zy_exc_matches_value(id: u32, v: anytype) bool {
    const T = @TypeOf(v);
    if (comptime T == type) return if (comptime @typeInfo(v) == .@"struct" and @hasDecl(v, "__zy_exc_id")) __zy_exc_isa(id, v.__zy_exc_id) else false;
    if (comptime T == __ZyExcClass) return __zy_exc_isa(id, v.id);
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_exc_matches_value(id, x) else false;
    if (comptime @typeInfo(T) == .pointer) return __zy_exc_matches_value(id, v.*);
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (v) |x| if (__zy_exc_matches_value(id, x)) return true;
        return false;
    }
    return __zy_exc_matches_any(id, ZyAny.from(v));
}
fn __zy_exc_matches_any(id: u32, v: ZyAny) bool {
    if (v == .tuple or v == .list) {
        for (v.iterSlice()) |c| if (__zy_exc_matches_any(id, c)) return true;
        return false;
    }
    if (v != .obj) return false;
    if (v.obj.vt == __zy_obj_vt(__ZyExcClass)) return __zy_exc_isa(id, @as(*__ZyExcClass, @ptrCast(@alignCast(v.obj.ptr))).id);
    // An exception class of a C extension (`_tkinter.TclError`).
    if (comptime @hasDecl(__zy_mod, "__zy_capi_exc_id")) if (__zy_mod.__zy_capi_exc_id(v)) |cid| return __zy_exc_isa(id, cid);
    if (v.obj.vt == __zy_obj_vt(__ZyClassObj)) {
        const c: *__ZyClassObj = @ptrCast(@alignCast(v.obj.ptr));
        // A class of the program: its id; a built-in one: by its name.
        if (c.vt) |vt| if (vt.exc_id != 0) return __zy_exc_isa(id, vt.exc_id);
        // (The built-in ones are numbered from 1 up to the last of them.)
        var b: u32 = 1;
        while (b <= __ZY_AIO_INVALID_STATE) : (b += 1) {
            if (std.mem.eql(u8, __zy_exc_name(b), c.__name__)) return __zy_exc_isa(id, b);
        }
    }
    return false;
}

// Set the in-flight exception and signal propagation.
// Render the current call stack; called when an exception is raised.
var __zy_tb_buf: [8192]u8 = undefined;
fn __zy_capture_tb(file: []const u8, line: u32) void {
    // (Its own frames: not the ones of an earlier `__zy_raise`.)
    __zy_raise_depth = 0;
    if (file.len == 0) return;
    var off: usize = 0;
    const n = @min(__zy_depth, __zy_frames.len);
    var i: usize = 0;
    while (i + 1 < n) : (i += 1) {
        const fr = __zy_frames[i];
        const ff = if (fr.file.len > 0) fr.file else if (std.mem.eql(u8, file, __zy_src_path)) file else __zy_src_path;
        const part = std.fmt.bufPrint(__zy_tb_buf[off..], "  File \"{s}\", line {d}, in {s}\n", .{ ff, fr.line, fr.name }) catch break;
        off += part.len;
    }
    const last = std.fmt.bufPrint(__zy_tb_buf[off..], "  File \"{s}\", line {d}, in {s}\n", .{ file, line, if (n > 0) __zy_frames[n - 1].name else "<module>" }) catch "";
    off += last.len;
    __zy_exc.tb = __zy_tb_buf[0..off];
}
/// Escribe una traza ya capturada añadiendo, bajo cada marco, su línea de
/// código (se busca al imprimir, no al lanzar).
/// Whether tracebacks get color, as CPython 3.14 decides it: PYTHON_COLORS
/// (0/1) first, then NO_COLOR, FORCE_COLOR, TERM=dumb, and whether stderr is
/// a terminal.
var __zy_tb_color_state: u8 = 0; // 0 unknown, 1 no, 2 yes
fn __zy_tb_color() bool {
    if (comptime __zy_is_wasm) return false;
    if (__zy_tb_color_state != 0) return __zy_tb_color_state == 2;
    const yes = blk: {
        if (std.c.getenv("PYTHON_COLORS")) |v| {
            const t = std.mem.span(v);
            if (std.mem.eql(u8, t, "0")) break :blk false;
            if (std.mem.eql(u8, t, "1")) break :blk true;
        }
        if (std.c.getenv("NO_COLOR")) |v| if (std.mem.span(v).len > 0) break :blk false;
        if (std.c.getenv("FORCE_COLOR")) |v| if (std.mem.span(v).len > 0) break :blk true;
        if (std.c.getenv("TERM")) |v| if (std.mem.eql(u8, std.mem.span(v), "dumb")) break :blk false;
        if (comptime @import("builtin").os.tag == .windows) break :blk false;
        break :blk std.c.isatty(2) == 1;
    };
    __zy_tb_color_state = if (yes) 2 else 1;
    return yes;
}
/// `  File "path", line N, in name`, colored like CPython when it applies.
fn __zy_write_frame_line(l: []const u8) void {
    if (__zy_tb_color()) parts: {
        const q1 = std.mem.indexOf(u8, l, "File \"") orelse break :parts;
        const q2 = std.mem.indexOfScalarPos(u8, l, q1 + 6, '"') orelse break :parts;
        const ln = std.mem.indexOfPos(u8, l, q2, ", line ") orelse break :parts;
        var e = ln + 7;
        while (e < l.len and l[e] >= '0' and l[e] <= '9') e += 1;
        const in_at = std.mem.indexOfPos(u8, l, e, ", in ") orelse break :parts;
        __zy_write_stderr(l[0 .. q1 + 5]);
        __zy_write_stderr("\x1b[35m");
        __zy_write_stderr(l[q1 + 5 .. q2 + 1]);
        __zy_write_stderr("\x1b[0m, line \x1b[35m");
        __zy_write_stderr(l[ln + 7 .. e]);
        __zy_write_stderr("\x1b[0m, in \x1b[35m");
        __zy_write_stderr(l[in_at + 5 ..]);
        __zy_write_stderr("\x1b[0m\n");
        return;
    }
    __zy_write_stderr(l);
    __zy_write_stderr("\n");
}
/// `Name: message`, the last line of a traceback.
fn __zy_write_exc_line(name: []const u8, msg: []const u8) void {
    const c = __zy_tb_color();
    if (c) __zy_write_stderr("\x1b[1;35m");
    __zy_write_stderr(name);
    if (c) __zy_write_stderr("\x1b[0m");
    if (msg.len > 0) {
        __zy_write_stderr(": ");
        if (c) __zy_write_stderr("\x1b[35m");
        __zy_write_stderr(msg);
        if (c) __zy_write_stderr("\x1b[0m");
    }
    __zy_write_stderr("\n");
}
/// (`type_id`: the exception's whose frames they are, for what its last
/// line underlines.)
fn __zy_write_tb(tb: []const u8, type_id: u32) void {
    var lines: [256][]const u8 = undefined;
    var n: usize = 0;
    var it0 = std.mem.splitScalar(u8, tb, '\n');
    while (it0.next()) |l| {
        if (l.len == 0 or n == lines.len) continue;
        lines[n] = l;
        n += 1;
    }
    for (lines[0..n], 0..) |l, i| {
        __zy_write_frame_line(l);
        // `  File "ruta", line N, in f`
        const q1 = std.mem.indexOf(u8, l, "File \"") orelse continue;
        const q2 = std.mem.indexOfScalarPos(u8, l, q1 + 6, '"') orelse continue;
        const ln = std.mem.indexOfPos(u8, l, q2, "line ") orelse continue;
        var e = ln + 5;
        while (e < l.len and l[e] >= '0' and l[e] <= '9') e += 1;
        const num = std.fmt.parseInt(u32, l[ln + 5 .. e], 10) catch continue;
        if (__zy_src_stmt(l[q1 + 6 .. q2], num)) |src| {
            // The part of the line that raised, underlined as CPython does:
            // the call into the next frame, or the operator that failed.
            const span: ?__ZyCaretSpan = if (i + 1 < n) blk: {
                const nl = lines[i + 1];
                const at = std.mem.lastIndexOf(u8, nl, ", in ") orelse break :blk null;
                break :blk __zy_caret_call(src, nl[at + 5 ..]);
            } else __zy_caret_last(src, num, type_id);
            __zy_write_src(src, span);
        }
    }
}

/// What to underline in a stripped source line: `[start, end)` with
/// `[hi_start, hi_end)` the `^` part, the rest `~`.
const __ZyCaretSpan = struct { start: usize, end: usize, hi_start: usize, hi_end: usize };

fn __zy_ident_char(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}
/// The bracket that closes the one at `i`, outside strings.
fn __zy_match_close(s: []const u8, i: usize) ?usize {
    var depth: usize = 0;
    var j = i;
    var q: u8 = 0;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (q != 0) {
            if (c == '\\') j += 1 else if (c == q) q = 0;
            continue;
        }
        switch (c) {
            '"', '\'' => q = c,
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => {
                depth -= 1;
                if (depth == 0) return j;
            },
            else => {},
        }
    }
    return null;
}
/// The bracket that opens the one closing at `i`.
fn __zy_match_open(s: []const u8, i: usize) ?usize {
    var depth: usize = 0;
    var j: usize = i + 1;
    while (j > 0) {
        j -= 1;
        switch (s[j]) {
            ')', ']', '}' => depth += 1,
            '(', '[', '{' => {
                depth -= 1;
                if (depth == 0) return j;
            },
            else => {},
        }
    }
    return null;
}
/// `name(...)` in the line (the call into the frame of that name): the
/// callee (with its `obj.` chain) `~`, the parenthesized arguments `^`.
fn __zy_caret_call(src: []const u8, callee: []const u8) ?__ZyCaretSpan {
    if (callee.len == 0 or callee[0] == '<') return null;
    var from: usize = 0;
    var found: ?__ZyCaretSpan = null;
    while (std.mem.indexOfPos(u8, src, from, callee)) |at| {
        from = at + 1;
        if (at > 0 and __zy_ident_char(src[at - 1])) continue;
        var p = at + callee.len;
        while (p < src.len and src[p] == ' ') p += 1;
        if (p >= src.len or src[p] != '(') continue;
        // Two calls of it on the line: which one failed is not known here.
        if (found != null) return null;
        const close = __zy_match_close(src, p) orelse return null;
        var start = at;
        while (start > 0) {
            const c = src[start - 1];
            if (__zy_ident_char(c) or c == '.') {
                start -= 1;
                continue;
            }
            // (`C().m(...)`, `xs[0].m(...)`: what a call or an item before the
            // `.` gives is part of the callee too.)
            if ((c == ')' or c == ']') and start < src.len and src[start] == '.') {
                start = __zy_match_open(src, start - 1) orelse break;
                continue;
            }
            break;
        }
        found = .{ .start = start, .end = close + 1, .hi_start = p, .hi_end = close + 1 };
    }
    // (Not called by its name here — a generator resumed by `list(g)`, a
    // `for` —: the one call the line makes, if it makes only one.)
    if (found == null) found = __zy_caret_only_call(src);
    return __zy_caret_whole(src, found orelse return null);
}
/// The span of the only call `name(...)` in a source line (outside text
/// literals); null if it makes none or several.
fn __zy_caret_only_call(src: []const u8) ?__ZyCaretSpan {
    var found: ?__ZyCaretSpan = null;
    var i: usize = 0;
    var quote: u8 = 0;
    while (i < src.len) : (i += 1) {
        const c = src[i];
        if (quote != 0) {
            if (c == '\\') {
                i += 1;
            } else if (c == quote) quote = 0;
            continue;
        }
        if (c == '"' or c == '\'') {
            quote = c;
            continue;
        }
        if (c != '(' or i == 0 or !__zy_ident_char(src[i - 1])) continue;
        var start = i;
        while (start > 0 and (__zy_ident_char(src[start - 1]) or src[start - 1] == '.')) start -= 1;
        // (A keyword before a parenthesis is no call: `if(`, `not(`.)
        const word = src[start..i];
        for ([_][]const u8{ "if", "elif", "while", "not", "and", "or", "in", "is", "return", "yield", "lambda", "for", "assert", "del" }) |k| {
            if (std.mem.eql(u8, word, k)) break;
        } else {
            if (found != null) return null;
            const close = __zy_match_close(src, i) orelse return null;
            found = .{ .start = start, .end = close + 1, .hi_start = i, .hi_end = close + 1 };
        }
    }
    return found;
}
/// An operand around an operator: a name chain, a number, or a bracketed
/// expression with what it calls or indexes.
fn __zy_operand_left(s: []const u8, end_excl: usize) usize {
    var j = end_excl;
    while (j > 0 and s[j - 1] == ' ') j -= 1;
    while (j > 0) {
        const c = s[j - 1];
        if (c == ')' or c == ']' or c == '}') {
            j = __zy_match_open(s, j - 1) orelse return j;
        } else if (__zy_ident_char(c) or c == '.') {
            j -= 1;
        } else break;
    }
    return j;
}
fn __zy_operand_right(s: []const u8, start: usize) usize {
    var j = start;
    while (j < s.len and s[j] == ' ') j += 1;
    if (j < s.len and (s[j] == '-' or s[j] == '+')) j += 1;
    while (j < s.len) {
        const c = s[j];
        if (c == '(' or c == '[' or c == '{') {
            j = (__zy_match_close(s, j) orelse return s.len) + 1;
        } else if (__zy_ident_char(c) or c == '.') {
            j += 1;
        } else break;
    }
    return j;
}
/// The binary operation whose operator is at column `col` (1-based, of the
/// whole line): its operands `~`, the operator `^`.
fn __zy_caret_binop(src: []const u8, indent: usize, col: u32) ?__ZyCaretSpan {
    if (col == 0 or col - 1 < indent) return null;
    const op = col - 1 - indent;
    if (op >= src.len) return null;
    var op_end = op;
    while (op_end < src.len and (src[op_end] == '/' or src[op_end] == '%' or src[op_end] == '*' or src[op_end] == '=')) op_end += 1;
    if (op_end == op) return null;
    const start = __zy_operand_left(src, op);
    const end = __zy_operand_right(src, op_end);
    return __zy_caret_whole(src, .{ .start = start, .end = end, .hi_start = op, .hi_end = op_end });
}
/// The innermost frame: the operator of a division by zero (its column
/// is known), or the one subscript of an IndexError/KeyError line.
fn __zy_caret_last(src: []const u8, line: u32, type_id: u32) ?__ZyCaretSpan {
    if (type_id == __zy_exc.type_id and __zy_exc.col > 0 and line == __zy_exc.line) return __zy_caret_binop(src, __zy_src_indent(src), __zy_exc.col);
    // A division of values of no fixed type: the line's only division.
    if (type_id == __ZY_ZERO_DIVISION_ERROR) {
        var at: ?usize = null;
        var j: usize = 0;
        var q: u8 = 0;
        while (j < src.len) : (j += 1) {
            const c = src[j];
            if (q != 0) {
                if (c == '\\') j += 1 else if (c == q) q = 0;
                continue;
            }
            if (c == '"' or c == '\'') q = c;
            if (c == '#') break;
            if (c == '/' or c == '%') {
                if (at != null) return null;
                at = j;
                if (j + 1 < src.len and src[j + 1] == c) j += 1;
            }
        }
        if (at) |a| return __zy_caret_binop(src, 0, @intCast(a + 1));
        return null;
    }
    if (type_id == __ZY_INDEX_ERROR or type_id == __ZY_KEY_ERROR) return __zy_caret_subscript(src);
    return null;
}
/// The line's only subscript (`xs[i]`): the value `~`, `[i]` `^`.
fn __zy_caret_subscript(src: []const u8) ?__ZyCaretSpan {
    var found: ?__ZyCaretSpan = null;
    var j: usize = 0;
    var q: u8 = 0;
    while (j < src.len) : (j += 1) {
        const c = src[j];
        if (q != 0) {
            if (c == '\\') j += 1 else if (c == q) q = 0;
            continue;
        }
        if (c == '"' or c == '\'') {
            q = c;
            continue;
        }
        if (c != '[' or j == 0) continue;
        const p = src[j - 1];
        if (!(__zy_ident_char(p) or p == ')' or p == ']' or p == '}')) continue;
        if (found != null) return null;
        const close = __zy_match_close(src, j) orelse return null;
        found = .{ .start = __zy_operand_left(src, j), .end = close + 1, .hi_start = j, .hi_end = close + 1 };
    }
    const sp = found orelse return null;
    return __zy_caret_whole(src, sp);
}
/// None where CPython leaves the line bare: `name = <the segment>` (a
/// single plain name assigned exactly that, parentheses aside).
fn __zy_caret_whole(src: []const u8, sp: __ZyCaretSpan) ?__ZyCaretSpan {
    if (sp.end <= sp.start or sp.end > src.len) return null;
    var after = std.mem.trim(u8, src[sp.end..], " )");
    if (std.mem.indexOfScalar(u8, after, '#')) |h| after = std.mem.trim(u8, after[0..h], " ");
    if (after.len == 0) {
        const before = std.mem.trimEnd(u8, src[0..sp.start], " (");
        // `return f(...)`: a call of a plain name, the whole returned value
        // (CPython's `_should_show_carets`).
        if (std.mem.eql(u8, std.mem.trim(u8, before, " "), "return")) {
            const seg = src[sp.start..sp.end];
            if (std.mem.indexOfScalar(u8, seg, '(')) |par| if (par > 0) {
                var name_only = !std.ascii.isDigit(seg[0]);
                for (seg[0..par]) |c| if (!__zy_ident_char(c)) {
                    name_only = false;
                };
                if (name_only) return null;
            };
        }
        if (before.len >= 2 and before[before.len - 1] == '=') {
            const lhs = std.mem.trim(u8, before[0 .. before.len - 1], " ");
            const op_c = if (lhs.len > 0) lhs[lhs.len - 1] else ' ';
            var plain = lhs.len > 0 and !std.ascii.isDigit(lhs[0]) and op_c != '=' and op_c != '!' and op_c != '<' and op_c != '>';
            for (lhs) |c| if (!__zy_ident_char(c)) {
                plain = false;
            };
            if (plain) return null;
        }
    }
    return sp;
}
/// How far the stripped line `src` was indented (it is a slice of the
/// program's text).
fn __zy_src_indent(src: []const u8) usize {
    const text = __zy_src_text orelse return 0;
    const base = @intFromPtr(text.ptr);
    const at = @intFromPtr(src.ptr);
    if (at < base or at > base + text.len) return 0;
    var k = at - base;
    var n: usize = 0;
    while (k > 0 and text[k - 1] != '\n') : (k -= 1) n += 1;
    return n;
}
fn __zy_write_carets(sp: __ZyCaretSpan) void {
    var buf: [512]u8 = undefined;
    if (sp.end + 4 > buf.len) return;
    const c = __zy_tb_color();
    __zy_write_stderr("    ");
    @memset(buf[0..sp.start], ' ');
    __zy_write_stderr(buf[0..sp.start]);
    var j = sp.start;
    while (j < sp.end) {
        const hi = j >= sp.hi_start and j < sp.hi_end;
        var k = j;
        while (k < sp.end and (k >= sp.hi_start and k < sp.hi_end) == hi) k += 1;
        @memset(buf[0 .. k - j], if (hi) '^' else '~');
        if (c) __zy_write_stderr(if (hi) "\x1b[1;31m" else "\x1b[31m");
        __zy_write_stderr(buf[0 .. k - j]);
        if (c) __zy_write_stderr("\x1b[0m");
        j = k;
    }
    __zy_write_stderr("\n");
}

/// Set the in-flight exception and capture its traceback.
/// Como `__zy_set_exc`, pero guardando además la instancia lanzada.
/// `raise v` with `v` a dynamic value (`raise error(msg)` with `error` a
/// class taken from a dict): an exception object of the program, by its
/// class's id; a caught exception; or a class, built with no arguments
/// first. Anything else is Python's TypeError.
fn __zy_raise_dyn(v0: ZyAny, file: []const u8, line: u32) void {
    var v = v0;
    if (v == .obj and (v.obj.vt == __zy_obj_vt(__ZyClassObj) or v.obj.vt == __zy_obj_vt(__ZyExcClass))) {
        var no_args = ZyList(ZyAny).init();
        no_args.is_tuple = true;
        // (What building it raises is the exception.)
        v = __zy_call_obj_try(v, no_args, ZyAny.fromNone()) catch return;
    }
    if (v == .obj) {
        if (v.obj.vt.exc_id != 0) {
            __zy_set_exc_obj(v.obj.vt.exc_id, v.obj.ptr, __zy_str(v), file, line);
            return;
        }
        if (v.obj.vt == __zy_obj_vt(__ZyExcVal)) {
            const e: *__ZyExcVal = @ptrCast(@alignCast(v.obj.ptr));
            __zy_exc_reraise(e.*, file, line);
            return;
        }
    }
    __zy_set_exc(__ZY_TYPE_ERROR, "exceptions must derive from BaseException", file, line);
}
fn __zy_set_exc_obj(id: u32, obj: *anyopaque, msg: []const u8, file: []const u8, line: u32) void {
    __zy_exc = .{ .type_id = id, .msg = msg, .file = file, .line = line, .obj = obj, .obj_id = id };
    __zy_exc_set_context();
    __zy_capture_tb(file, line);
}
fn __zy_set_exc(id: u32, msg: []const u8, file: []const u8, line: u32) void {
    __zy_exc = .{ .type_id = id, .msg = msg, .file = file, .line = line };
    __zy_exc_set_context();
    __zy_capture_tb(file, line);
}
fn __zy_set_exc_from(id: u32, msg: []const u8, cause_id: u32, cause_msg: []const u8, file: []const u8, line: u32) void {
    __zy_exc = .{ .type_id = id, .msg = msg, .cause_id = cause_id, .cause_msg = cause_msg, .suppress = true, .file = file, .line = line };
    __zy_exc_set_context();
    __zy_capture_tb(file, line);
}

fn __zy_raise(id: u32, msg: []const u8) __zy_RErr {
    // Sin traza completa (esto puede estar en un bucle que captura), pero
    // con la línea en curso, para que una excepción no capturada diga dónde.
    const top: ?*const __ZyFrame = if (__zy_depth > 0 and __zy_depth <= __zy_frames.len) &__zy_frames[__zy_depth - 1] else null;
    const line: u32 = if (top) |f| f.line else 0;
    // (The file of the frame it is raised in: a module's own, or the
    // program's.)
    const file: []const u8 = if (line == 0) "" else if (top.?.file.len > 0) top.?.file else __zy_src_path;
    __zy_exc = .{ .type_id = id, .msg = msg, .file = file, .line = line };
    // The frames it is raised through, as they are (a copy: formatted only
    // if a handler asks, `__zy_exc_keep_tb`).
    const n = @min(__zy_depth, __zy_frames.len);
    @memcpy(__zy_raise_frames[0..n], __zy_frames[0..n]);
    __zy_raise_depth = n;
    __zy_exc_set_context();
    return error.ZyRaise;
}
/// The message of a UnicodeDecodeError / UnicodeEncodeError /
/// UnicodeTranslateError from its fields (its args: encoding, object, start,
/// end, reason), as CPython writes it.
fn __zy_unicode_err_msg(id: u32, encoding: []const u8, object: ZyAny, start: i64, end: i64, reason: []const u8) []const u8 {
    const a = __zy_str_alloc();
    if (__zy_exc_isa(id, __ZY_UNICODE_DECODE_ERROR)) {
        const bs: []const u8 = if (object.isBytesLike()) __zy_b_view(object) else "";
        if (end - start == 1 and start >= 0 and start < bs.len)
            return std.fmt.allocPrint(a, "'{s}' codec can't decode byte 0x{x:0>2} in position {d}: {s}", .{ encoding, bs[@intCast(start)], start, reason }) catch reason;
        return std.fmt.allocPrint(a, "'{s}' codec can't decode bytes in position {d}-{d}: {s}", .{ encoding, start, end - 1, reason }) catch reason;
    }
    // (Encode, translate: the character at `start` of the text.)
    const s: []const u8 = if (object == .str) object.str else "";
    var cp: ?u21 = null;
    var i: usize = 0;
    var k: i64 = 0;
    while (i < s.len) : (k += 1) {
        const d = __zy_cp_at(s, i);
        if (k == start) {
            cp = d.cp;
            break;
        }
        i += d.size;
    }
    const what = if (__zy_exc_isa(id, __ZY_UNICODE_ENCODE_ERROR)) "encode" else "translate";
    const pre = if (__zy_exc_isa(id, __ZY_UNICODE_ENCODE_ERROR)) std.fmt.allocPrint(a, "'{s}' codec can't ", .{encoding}) catch "" else "can't ";
    if (end - start == 1) if (cp) |c| {
        var chb: [16]u8 = undefined;
        const ch = if (c < 0x100) std.fmt.bufPrint(&chb, "\\x{x:0>2}", .{c}) catch "" else if (c < 0x10000) std.fmt.bufPrint(&chb, "\\u{x:0>4}", .{c}) catch "" else std.fmt.bufPrint(&chb, "\\U{x:0>8}", .{c}) catch "";
        return std.fmt.allocPrint(a, "{s}{s} character '{s}' in position {d}: {s}", .{ pre, what, ch, start, reason }) catch reason;
    };
    return std.fmt.allocPrint(a, "{s}{s} characters in position {d}-{d}: {s}", .{ pre, what, start, end - 1, reason }) catch reason;
}
/// Raise a UnicodeDecodeError / UnicodeEncodeError as CPython builds one:
/// its args `(encoding, object, start, end, reason)` (`e.encoding`...,
/// `e.args`), its message from them (`__zy_unicode_err_msg`). Every codec of
/// the runtime raises them through here.
fn __zy_raise_unicode(id: u32, encoding: []const u8, object: ZyAny, start: usize, end: usize, reason: []const u8) __zy_RErr {
    const st: i64 = @intCast(start);
    const en: i64 = @intCast(end);
    _ = __zy_raise(id, __zy_unicode_err_msg(id, encoding, object, st, en, reason)) catch {};
    var xs = ZyList(ZyAny).init();
    xs.append(ZyAny{ .str = encoding });
    xs.append(object);
    xs.append(ZyAny.from(st));
    xs.append(ZyAny.from(en));
    xs.append(ZyAny{ .str = reason });
    __zy_exc.args = .{ .tuple = __zy_box_handle(xs) };
    return error.ZyRaise;
}
/// The exceptions being handled (`except` blocks running), innermost last,
/// each the caught exception with its identity: what `sys.exception()` and
/// `sys.exc_info()` give, and the `__context__` of one raised while a
/// handler runs. The handler's code enters it and leaves it (by a `defer`:
/// at its end, and on `return`, `break` or a raise out of it).
threadlocal var __zy_handling: [32]ZyExc = undefined;
threadlocal var __zy_handling_n: usize = 0;
fn __zy_exc_enter() void {
    // (The object `except ... as e` and `sys.exception()` both give.)
    if (__zy_exc.uid == 0) __zy_exc.uid = __zy_exc_next_uid();
    __zy_exc_raised.put(std.heap.c_allocator, __zy_exc.uid, {}) catch @panic("MemoryError");
    __zy_exc_keep_tb(&__zy_exc);
    if (__zy_handling_n < __zy_handling.len) __zy_handling[__zy_handling_n] = __zy_exc;
    __zy_handling_n += 1;
}
fn __zy_exc_leave() void {
    if (__zy_handling_n > 0) __zy_handling_n -= 1;
}
/// The exception being handled, innermost; null outside every handler.
fn __zy_exc_handled() ?*ZyExc {
    if (__zy_handling_n == 0 or __zy_handling_n > __zy_handling.len) return null;
    return &__zy_handling[__zy_handling_n - 1];
}
/// A bare `raise`: the exception being handled, innermost (not the last one
/// raised: an inner `try` that handled another leaves it as it was), or
/// Python's RuntimeError outside every handler.
fn __zy_reraise_handled() void {
    if (__zy_exc_handled()) |h| {
        __zy_exc = h.*;
        return;
    }
    __zy_exc = .{ .type_id = __ZY_RUNTIME_ERROR, .msg = "No active exception to reraise" };
}
/// One step of an iterator's `__next__`: its value, or null at its end
/// (None from the method's own optional, or StopIteration raised).
fn __zy_iter_next_opt(r: anytype) __zy_IterNextT(@TypeOf(r)) {
    const R = @TypeOf(r);
    const v = if (comptime @typeInfo(R) == .error_union) (r catch {
        if (__zy_exc.type_id == __ZY_STOP_ITERATION) return null;
        __zy_unhandled();
    }) else r;
    return v;
}
fn __zy_iter_next_opt_try(r: anytype) __zy_RErr!__zy_IterNextT(@TypeOf(r)) {
    const R = @TypeOf(r);
    const v = if (comptime @typeInfo(R) == .error_union) (r catch |e| {
        if (__zy_exc.type_id == __ZY_STOP_ITERATION) return null;
        return e;
    }) else r;
    return v;
}
/// The items of `xs` where an exception its iterator raises can be caught
/// (an object of the program with `__next__`: `__zy_iter_p_try`).
fn __zy_as_slice_try(xs: anytype) __zy_RErr!@TypeOf(__zy_as_slice(xs)) {
    const T = @TypeOf(xs);
    if (comptime __zy_isObjPtr(T) and @hasDecl(@typeInfo(T).pointer.child, "__zy_iter_p_try")) {
        if (comptime @TypeOf(__zy_as_slice(xs)) == []const ZyAny) return xs.__zy_iter_p_try();
    }
    return __zy_as_slice(xs);
}
fn __zy_IterNextT(comptime R: type) type {
    const P = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
    return if (@typeInfo(P) == .optional) P else ?P;
}
/// Unwrap the outer optional returned by a user class's `__next__` method
/// (`null` signals StopIteration, matching `for` loops and direct `next(it)`).
fn __zy_UnwrapNextT(comptime R: type) type {
    return if (@typeInfo(R) == .optional) @typeInfo(R).optional.child else R;
}
fn __zy_unwrap_next(r: anytype) __zy_UnwrapNextT(@TypeOf(r)) {
    const R = @TypeOf(r);
    if (comptime @typeInfo(R) == .optional) {
        return r orelse {
            _ = __zy_raise(__ZY_STOP_ITERATION, "") catch {};
            __zy_unhandled();
        };
    }
    return r;
}
fn __zy_unwrap_next_try(r: anytype) __zy_RErr!__zy_UnwrapNextT(@TypeOf(r)) {
    const R = @TypeOf(r);
    if (comptime @typeInfo(R) == .optional) {
        return r orelse __zy_raise(__ZY_STOP_ITERATION, "");
    }
    return r;
}
/// `type(e)` of a caught exception: a builtin one's class object (what its
/// name gives, `__ZyExcClass`), a class of the program by its name.
/// `__exit__`'s `exc_type`: the exception standing for its class.
fn __zy_exc_as_class(e: ?__ZyExcVal) ?__ZyExcVal {
    var x = e orelse return null;
    x.as_class = true;
    return x;
}
fn __zy_exc_type_of(e: __ZyExcVal) ZyAny {
    if (e.type_id < __ZY_FIRST_USER_EXC) return ZyAny.from(__ZyExcClass{ .id = e.type_id });
    return ZyAny.from(__zy_type_named(__zy_exc_short_name(e.type_id)));
}
/// A new exception raised inside a handler: the handled one is its context.
fn __zy_exc_set_context() void {
    const h = __zy_exc_handled() orelse return;
    __zy_exc.context_id = h.type_id;
    __zy_exc.context_msg = h.msg;
    // (Its frames as kept when it was caught: the buffer they were first
    // rendered in is the next raise's.)
    const htb = if (h.uid != 0) (__zy_exc_tbs.get(h.uid) orelse h.tb) else h.tb;
    const hv = __zy_exc_ref(__zy_exc_val_of(h));
    __zy_exc.context_uid = h.uid;
    __zy_exc.context_tb = htb;
    __zy_exc.context_ref = hv;
    // (`raise X from e` with `e` the exception being handled: its traceback,
    // and that same object.)
    if (__zy_exc.cause_id != 0 and __zy_exc.cause_id == h.type_id and std.mem.eql(u8, __zy_exc.cause_msg, h.msg)) {
        __zy_exc.cause_tb = htb;
        __zy_exc.cause_ref = hv;
    }
}
/// An exception value kept where a chain points to it.
fn __zy_exc_ref(v: __ZyExcVal) *const __ZyExcVal {
    const p = std.heap.c_allocator.create(__ZyExcVal) catch @panic("MemoryError");
    p.* = v;
    return p;
}
/// `raise X from c` once `X` is raised (its context set): `X.__cause__` is
/// `c` itself when `c` is an exception value or an object of an exception
/// class of the program: the exception being handled when it is that one
/// (`e.__cause__ is e.__context__`, with its traceback).
fn __zy_exc_cause_of(c: anytype) void {
    const T = @TypeOf(c);
    var val: ?__ZyExcVal = null;
    var ptr: ?*anyopaque = null;
    if (comptime @typeInfo(T) == .optional) {
        if (c) |x| __zy_exc_cause_of(x);
        return;
    }
    if (comptime T == __ZyExcVal) {
        val = c;
    } else if (comptime T == ZyAny) {
        if (c != .obj) return;
        if (c.obj.vt == __zy_obj_vt(__ZyExcVal)) val = @as(*const __ZyExcVal, @ptrCast(@alignCast(c.obj.ptr))).* else ptr = c.obj.ptr;
    } else if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) {
        ptr = @ptrCast(@constCast(c));
        // (An object of an exception class of the program: that object.)
        const C = @typeInfo(T).pointer.child;
        if (comptime @typeInfo(C) == .@"struct" and @hasDecl(C, "__zy_exc_id")) {
            val = .{ .type_id = C.__zy_exc_id, .msg = if (comptime @hasField(C, "__zy_msg")) c.__zy_msg else "", .obj = ptr, .obj_id = C.__zy_exc_id };
        }
    } else return;
    if (__zy_exc.context_ref) |h| {
        const same = (ptr != null and h.obj == ptr) or (if (val) |v| v.uid != 0 and v.uid == h.uid else false);
        if (same) {
            __zy_exc.cause_ref = h;
            __zy_exc.cause_tb = __zy_exc.context_tb;
            return;
        }
    }
    if (val) |v| __zy_exc.cause_ref = __zy_exc_ref(v);
}
/// `raise v from cause` once `v` is the exception being raised: its cause
/// (`from None`: 0, no context shown), with the cause's traceback when it is
/// the exception being handled (`__zy_exc_set_context`).
fn __zy_exc_set_cause(cause_id: u32, cause_msg: []const u8) void {
    __zy_exc.cause_id = cause_id;
    __zy_exc.cause_msg = cause_msg;
    __zy_exc.suppress = true;
    __zy_exc_set_context();
}
fn __zy_raise_at(id: u32, msg: []const u8, file: []const u8, line: u32) __zy_RErr {
    __zy_set_exc(id, msg, file, line);
    return error.ZyRaise;
}
/// `a == b` on text where either side may be None (`?[]const u8`).
fn __zy_opt_str_eq(a: anytype, b: anytype) bool {
    // An optional of a value of any type (`self.e = f()`, None or a str):
    // what it holds against the other, by value.
    inline for (.{ @TypeOf(a), @TypeOf(b) }) |T| {
        const C = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
        if (comptime C == ZyAny) return ZyAny.eql(__zy_opt_any(a), __zy_opt_any(b));
    }
    // An optional of something else (`nargs` an int or None) against a
    // text: equal only when both are None.
    inline for (.{ @TypeOf(a), @TypeOf(b) }) |T| {
        const C = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
        if (comptime T != @TypeOf(null) and !isStringType(C)) {
            const a_none = if (comptime @typeInfo(@TypeOf(a)) == .optional) a == null else @TypeOf(a) == @TypeOf(null);
            const b_none = if (comptime @typeInfo(@TypeOf(b)) == .optional) b == null else @TypeOf(b) == @TypeOf(null);
            return a_none and b_none;
        }
    }
    const an: ?[]const u8 = a;
    const bn: ?[]const u8 = b;
    if (an == null or bn == null) return an == null and bn == null;
    return std.mem.eql(u8, an.?, bn.?);
}
/// A value that may be None, as a dynamic value (None for null).
fn __zy_opt_any(x: anytype) ZyAny {
    const T = @TypeOf(x);
    if (comptime T == @TypeOf(null)) return ZyAny.fromNone();
    if (comptime @typeInfo(T) == .optional) return if (x) |v| ZyAny.from(v) else ZyAny.fromNone();
    return ZyAny.from(x);
}
/// Evaluates a value that nothing uses.
fn __zy_drop(x: anytype) void {
    _ = x;
}
/// `f.__name__` of a function value: the Python name of the function.
fn __zy_fn_name(tag: []const u8) []const u8 {
    if (std.mem.startsWith(u8, tag, "zy___bi_")) return tag["zy___bi_".len..];
    if (std.mem.startsWith(u8, tag, "zy___lambda")) return "<lambda>";
    if (std.mem.startsWith(u8, tag, "zy___partial")) return "partial";
    const t = if (std.mem.startsWith(u8, tag, "zy_")) tag[3..] else tag;
    if (std.mem.lastIndexOf(u8, t, "__")) |i| if (i > 0 and i + 2 < t.len) return t[i + 2 ..];
    return t;
}
fn __zy_fn_display(tag0: []const u8) []const u8 {
    var tag = tag0;
    if (std.mem.lastIndexOf(u8, tag, "__zy_")) |i| tag = tag[0..i];
    return __zy_fn_name(tag);
}
noinline fn __zy_bad_fncall(f: anytype) noreturn {
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "TypeError: {s}() cannot be called with these arguments", .{__zy_fn_display(@tagName(f))}) catch "TypeError: function cannot be called with these arguments";
    @panic(msg);
}
noinline fn __zy_bad_fncall_try(f: anytype) __zy_RErr!noreturn {
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "{s}() cannot be called with these arguments", .{__zy_fn_display(@tagName(f))}) catch "function cannot be called with these arguments";
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
/// `ValueError("x")` as a value: the exception object, not raised yet.
fn __zy_exc_new(id: u32, msg: []const u8, args: anytype) __ZyExcVal {
    var e = __ZyExcVal{ .type_id = id, .msg = msg, .uid = __zy_exc_next_uid() };
    const fs = @typeInfo(@TypeOf(args)).@"struct".fields;
    if (fs.len == 0) return e;
    var xs = ZyList(ZyAny).init();
    inline for (args) |a| xs.append(__zy_any_of(a) orelse return e);
    e.args_v = .{ .tuple = __zy_box_handle(xs) };
    if (fs.len > 1) {
        e.type_id = __zy_oserror_class(id, xs.slice());
        e.msg = e.__zy_str_m();
    }
    return e;
}
/// `OSError(errno, strerror, ...)` is of the subclass for its errno, as
/// CPython's OSError.__new__ makes it (PEP 3151: `OSError(2, 'x')` is a
/// FileNotFoundError); only OSError itself, with two to five arguments.
fn __zy_oserror_class(id: u32, xs: []const ZyAny) u32 {
    if (id != __ZY_OS_ERROR or xs.len < 2 or xs.len > 5) return id;
    if (xs[0] != .int) return id;
    const en = xs[0].int.toI64();
    if (en < std.math.minInt(i32) or en > std.math.maxInt(i32)) return id;
    return __zy_errno_exc(@intCast(en));
}
/// `cls(*xs)` with `cls` an exception class: the arguments from a sequence.
fn __zy_exc_new_seq(id: u32, xs: anytype) __ZyExcVal {
    var e = __ZyExcVal{ .type_id = id, .uid = __zy_exc_next_uid() };
    var out = ZyList(ZyAny).init();
    for (xs.slice()) |x| out.append(ZyAny.from(x));
    e.args_v = .{ .tuple = __zy_box_handle(out) };
    e.type_id = __zy_oserror_class(id, out.slice());
    e.msg = e.__zy_str_m();
    return e;
}
/// `raise E(a, b)`: los argumentos, para `e.args` (solo si todos se pueden
/// guardar como valores dinámicos).
fn __zy_exc_set_args(args: anytype) void {
    var xs = ZyList(ZyAny).init();
    inline for (args) |a| xs.append(__zy_any_of(a) orelse return);
    __zy_exc.args = .{ .tuple = __zy_box_handle(xs) };
}
/// Set an extra attribute on the in-flight built-in exception (e.g.
/// `CalledProcessError.returncode`, `TimeoutExpired.timeout`).
fn __zy_exc_set_xattr(name: []const u8, v: ZyAny) void {
    const d: *ZyDict([]const u8, ZyAny) = if (__zy_exc.xattrs) |h| @ptrCast(@alignCast(h)) else blk: {
        const p = __zy_pool_create(ZyDict([]const u8, ZyAny));
        p.* = ZyDict([]const u8, ZyAny).init();
        __zy_exc.xattrs = @ptrCast(p);
        break :blk p;
    };
    d.put(name, v);
}
/// `x` as a dynamic value: directly when it can be one, a list of a boxable
/// element type as a copy of dynamic values (`ValueError("bad", [1, 2])`),
/// null otherwise.
/// ¿Es `x` None? Un valor sin contenido (`void`, `null`), un opcional
/// vacío o un dinámico que guarda None.
fn __zy_is_none(x: anytype) bool {
    const T = @TypeOf(x);
    if (comptime T == void or T == @TypeOf(null)) return true;
    if (comptime T == ZyAny) return x == .none;
    if (comptime @typeInfo(T) == .optional) return x == null;
    return false;
}
fn __zy_any_of(x: anytype) ?ZyAny {
    const T = @TypeOf(x);
    if (comptime __zy_boxable(T)) return ZyAny.from(x);
    if (comptime @typeInfo(T) == .optional) {
        const inner = x orelse return ZyAny.fromNone();
        return __zy_any_of(inner);
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "is_tuple") and @hasDecl(T, "slice")) {
        const E = @typeInfo(@TypeOf(@constCast(&x).slice())).pointer.child;
        if (comptime !__zy_boxable(E)) return null;
        var out = ZyList(ZyAny).init();
        for (@constCast(&x).slice()) |e| out.append(ZyAny.from(e));
        out.is_tuple = x.is_tuple;
        return ZyAny.from(out);
    }
    return null;
}
fn __zy_boxable(comptime T: type) bool {
    if (T == ZyAny or T == ZyInt or T == bool or T == @TypeOf(null)) return true;
    if (comptime isStringType(T)) return true;
    if (T == ZyList(ZyAny) or T == ZyDict(ZyAny, ZyAny) or T == ZySet(ZyAny)) return true;
    // (Bytes, an object of the program, a typed container: as a dynamic
    // value holds them, `UnicodeDecodeError("utf-8", b"x", 0, 1, "bad")`.)
    if (T == ZyBytes or T == ZyBytearray or __zy_isObjPtr(T) or __zy_isTypedContainer(T)) return true;
    if (comptime __zy_isTupleStruct(T)) {
        inline for (@typeInfo(T).@"struct".fields) |f| if (!__zy_boxable(f.type)) return false;
        return true;
    }
    return switch (@typeInfo(T)) {
        .int, .comptime_int, .float, .comptime_float => true,
        .optional => |o| __zy_boxable(o.child),
        else => false,
    };
}

/// `except ... as e`: la excepción como objeto (`e.args`, `str(e)`,
/// `repr(e)`, `type(e).__name__`, `isinstance(e, KeyError)`, `raise e`).
const __ZyExcVal = struct {
    type_id: u32 = 0,
    msg: []const u8 = "",
    args_v: ?ZyAny = null,
    /// La causa (`raise X from Y`): su id y su mensaje, o 0.
    cause_id: u32 = 0,
    cause_msg: []const u8 = "",
    suppress: bool = false,
    uid: u32 = 0,
    context_id: u32 = 0,
    context_msg: []const u8 = "",
    context_uid: u32 = 0,
    /// The cause and the context as the exception objects they are (their
    /// own object, arguments and chain), when they are known as such: the
    /// exception being handled, or `raise X from e` with `e` an exception
    /// value (`e.__cause__ is e.__context__`, `e.__cause__.code`).
    cause_ref: ?*const __ZyExcVal = null,
    context_ref: ?*const __ZyExcVal = null,
    /// The raised object, for an exception class of the program.
    obj: ?*anyopaque = null,
    obj_id: u32 = 0,
    xattrs: ?*anyopaque = null,
    /// The exception standing for its class: `__exit__`'s `exc_type`
    /// (`with_stmt.zig`), which compares, subclasses and names as the
    /// class and shows as it (`<class 'ValueError'>`).
    as_class: bool = false,
    const __Self = @This();
    /// `e.args`: la tupla de argumentos (o `(mensaje,)`, o `()`).
    fn args(self: __Self) ZyAny {
        if (self.args_v) |a| return a;
        var xs = ZyList(ZyAny).init();
        if (self.msg.len > 0) xs.append(ZyAny{ .str = self.msg });
        return .{ .tuple = __zy_box_handle(xs) };
    }
    /// `str(e)`: el argumento si es uno solo, la tupla si son varios.
    fn __zy_str_m(self: __Self) []const u8 {
        if (self.as_class) return self.__zy_repr_m();
        // An object of a class of the program with its own `__str__`.
        if (self.obj != null) if (__zy_excval_obj(self)) |o| if (o == .obj) for (o.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__str__")) {
            var w = __ZyBuf{};
            o.print(&w);
            return __zy_str_dupe(w.bytes());
        };
        const a = self.args_v orelse {
            // A class of the program derived from KeyError shows its key
            // with repr, as the built-in one does.
            if (self.type_id >= 1000 and self.msg.len > 0 and __zy_exc_isa(self.type_id, __ZY_KEY_ERROR)) return __zy_repr(self.msg);
            return self.msg;
        };
        const xs = a.asTuple().slice();
        var w = __ZyBuf{};
        if (xs.len == 0) return "";
        // UnicodeDecodeError(encoding, object, start, end, reason) and its
        // kin: the message from those fields.
        if (xs.len == 5 and xs[0] == .str and xs[2] == .int and xs[3] == .int and xs[4] == .str and __zy_exc_isa(self.type_id, __ZY_UNICODE_ERROR) and self.type_id != __ZY_UNICODE_ERROR)
            return __zy_unicode_err_msg(self.type_id, xs[0].str, xs[1], xs[2].asI64(), xs[3].asI64(), xs[4].str);
        // UnicodeTranslateError(object, start, end, reason).
        if (xs.len == 4 and xs[1] == .int and xs[2] == .int and xs[3] == .str and self.type_id == __ZY_UNICODE_TRANSLATE_ERROR)
            return __zy_unicode_err_msg(self.type_id, "", xs[0], xs[1].asI64(), xs[2].asI64(), xs[3].str);
        // SyntaxError(msg, (filename, lineno, offset, text)): `msg (file, line N)`.
        if (xs.len == 2 and xs[1] == .tuple and __zy_exc_isa(self.type_id, __ZY_SYNTAX_ERROR)) {
            const d = xs[1].asTuple().slice();
            if (d.len >= 2) {
                xs[0].print(&w);
                if (d[0] != .none) {
                    w.writeAll(" (");
                    d[0].print(&w);
                    w.writeAll(", line ");
                } else w.writeAll(" (line ");
                d[1].print(&w);
                w.writeAll(")");
                return __zy_str_dupe(w.bytes());
            }
        }
        // OSError(errno, strerror[, filename[, winerror[, filename2]]]):
        // `[Errno 2] text: 'file'`.
        if (xs.len >= 2 and xs.len <= 5 and __zy_exc_isa(self.type_id, __ZY_OS_ERROR)) return __zy_oserr_text(a, "");
        // KeyError muestra la clave con su repr (`'k'`), como Python.
        if (xs.len == 1) {
            if (__zy_exc_isa(self.type_id, __ZY_KEY_ERROR)) xs[0].repr(&w) else xs[0].print(&w);
        } else a.print(&w);
        return __zy_str_dupe(w.bytes());
    }
    /// `repr(e)`: `ValueError('negativo', -1)`, `KeyError('k')`.
    fn __zy_repr_m(self: __Self) []const u8 {
        var w = __ZyBuf{};
        if (self.as_class) {
            var e = self;
            e.as_class = false;
            __zy_exc_type_of(e).repr(&w);
            return __zy_str_dupe(w.bytes());
        }
        w.writeAll(__zy_exc_short_name(self.type_id));
        const a = self.args();
        const xs = a.asTuple().slice();
        if (xs.len == 1) {
            w.writeAll("(");
            xs[0].repr(&w);
            w.writeAll(")");
        } else a.print(&w);
        return __zy_str_dupe(w.bytes());
    }
};
var __zy_exc_uids: u32 = 0;
/// The frames of each caught exception object, as they were when it was
/// raised (`traceback.print_exception(e)`; the buffer they were rendered in
/// is reused by the next raise).
var __zy_exc_tbs: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
/// The frames of the last exception the runtime raised (`__zy_raise`).
threadlocal var __zy_raise_frames: [64]__ZyFrame = undefined;
threadlocal var __zy_raise_depth: usize = 0;
/// Those frames as a traceback's lines (null: none kept).
/// (From frame `first`: a caught exception's traceback starts at the frame
/// that catches it, as CPython's `__traceback__`; an uncaught one's, 0.)
fn __zy_raise_frames_text(first: usize) ?[]const u8 {
    if (__zy_raise_depth == 0) return null;
    const a = std.heap.c_allocator;
    var out = std.ArrayList(u8).empty;
    for (__zy_raise_frames[@min(first, __zy_raise_depth - 1)..__zy_raise_depth]) |fr| {
        const ff = if (fr.file.len > 0) fr.file else __zy_src_path;
        out.print(a, "  File \"{s}\", line {d}, in {s}\n", .{ ff, fr.line, fr.name }) catch return null;
    }
    return out.items;
}
fn __zy_exc_keep_tb(x: *const ZyExc) void {
    if (x.uid == 0 or __zy_exc_tbs.contains(x.uid)) return;
    const a = std.heap.c_allocator;
    // (From the frame that handles it down to where it was raised, as a
    // traceback is: the frames above the handler's are not in it.)
    const t = if (x.tb.len > 0) (a.dupe(u8, __zy_tb_from(x.tb, if (__zy_depth > 0) __zy_depth - 1 else 0)) catch return) else if (x.file.len > 0 and x.line > 0 and __zy_raise_depth > 0) blk: {
        // Raised by the runtime: its frames as they were then.
        // (Caught here: from this frame, the one handling it.)
        const out = __zy_raise_frames_text(if (__zy_depth > 0) __zy_depth - 1 else 0) orelse return;
        __zy_raise_depth = 0;
        break :blk out;
    } else if (x.file.len > 0 and x.line > 0)
        (std.fmt.allocPrint(a, "  File \"{s}\", line {d}, in {s}\n", .{ x.file, x.line, if (__zy_depth > 0 and __zy_depth <= __zy_frames.len) __zy_frames[__zy_depth - 1].name else "<module>" }) catch return)
    else
        return;
    __zy_exc_tbs.put(a, x.uid, t) catch {};
    // (An object of an exception class of the program: by its address too.)
    if (x.obj) |p| __zy_exc_tbs_obj.put(a, @intFromPtr(p), t) catch {};
    // (And those of its cause and context, the objects `__cause__` and
    // `__context__` give when they were not caught as ones.)
    if (x.cause_tb.len > 0) __zy_exc_tbs.put(a, __ZyExcChain.derivedUid(x.uid, 'c'), a.dupe(u8, x.cause_tb) catch return) catch {};
    if (x.context_tb.len > 0 and x.context_uid == 0) __zy_exc_tbs.put(a, __ZyExcChain.derivedUid(x.uid, 'x'), a.dupe(u8, x.context_tb) catch return) catch {};
}
/// `tb` (one line per frame, outermost first) without its first `skip`
/// frames; all of it when it has no more than those.
fn __zy_tb_from(tb: []const u8, skip: usize) []const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (n < skip) : (n += 1) {
        const nl = std.mem.indexOfScalarPos(u8, tb, i, '\n') orelse return tb;
        if (nl + 1 >= tb.len) return tb;
        i = nl + 1;
    }
    return tb[i..];
}
/// `e._zy_tb`: those frames, one `  File "...", line N, in f` line each.
fn __zy_excval_tb_text(e: __ZyExcVal) []const u8 {
    return __zy_exc_tbs.get(e.uid) orelse "";
}
/// The frames of a raised object of an exception class of the program.
var __zy_exc_tbs_obj: std.AutoHashMapUnmanaged(usize, []const u8) = .empty;
/// `e._zy_tb` / `e._zy_tb_fmt` of such an object (null: never raised).
fn __zy_obj_exc_tb(p: *anyopaque, fmt: bool) ?[]const u8 {
    const tb = __zy_exc_tbs_obj.get(@intFromPtr(p)) orelse return null;
    return if (fmt) __zy_tb_render(tb, __zy_exc.type_id) else tb;
}
/// `e._zy_tb_fmt`: those frames as an uncaught exception's traceback
/// shows them: each with its source line and the part underlined, no color.
fn __zy_excval_tb_fmt(e: __ZyExcVal) []const u8 {
    return __zy_tb_render(__zy_exc_tbs.get(e.uid) orelse return "", e.type_id);
}
fn __zy_tb_render(tb: []const u8, type_id: u32) []const u8 {
    var buf = std.ArrayList(u8).empty;
    const saved_color = __zy_tb_color_state;
    __zy_tb_color_state = 1;
    __zy_stderr_capture = &buf;
    __zy_write_tb(tb, type_id);
    __zy_stderr_capture = null;
    __zy_tb_color_state = saved_color;
    return buf.items;
}
fn __zy_exc_next_uid() u32 {
    __zy_exc_uids +%= 1;
    if (__zy_exc_uids == 0) __zy_exc_uids = 1;
    return __zy_exc_uids;
}
fn __zy_exc_val() __ZyExcVal {
    return __zy_exc_val_of(&__zy_exc);
}
/// An exception (the caught one, or one being handled) as a value.
fn __zy_exc_val_of(x: *ZyExc) __ZyExcVal {
    // The same caught exception is the same object each time it is read.
    if (x.uid == 0) x.uid = __zy_exc_next_uid();
    __zy_exc_raised.put(std.heap.c_allocator, x.uid, {}) catch @panic("MemoryError");
    __zy_exc_keep_tb(x);
    return .{ .uid = x.uid, .type_id = x.type_id, .msg = x.msg, .args_v = x.args, .cause_id = x.cause_id, .cause_msg = x.cause_msg, .suppress = x.suppress, .context_id = x.context_id, .context_msg = x.context_msg, .context_uid = x.context_uid, .cause_ref = x.cause_ref, .context_ref = x.context_ref, .obj = x.obj, .obj_id = x.obj_id, .xattrs = x.xattrs };
}
/// A call's result as an error union (the identity when it already is one).
fn __zy_eu(v: anytype) __zy_RErr!__zy_EuPayload(@TypeOf(v)) {
    return v;
}
fn __zy_EuPayload(comptime T: type) type {
    return if (@typeInfo(T) == .error_union) @typeInfo(T).error_union.payload else T;
}
/// A call whose exception ends the program here (a bridge the runtime calls):
/// the value, whether or not this specialization can raise.
fn __zy_noerr(v: anytype) __zy_EuPayload(@TypeOf(v)) {
    if (comptime @typeInfo(@TypeOf(v)) == .error_union) return v catch __zy_unhandled();
    return v;
}
