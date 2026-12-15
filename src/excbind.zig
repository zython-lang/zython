//! A qué se liga `except E as e`.
//!
//! En Python `e` es la instancia lanzada, no su mensaje: `e.campo` funciona y
//! guardar `e` en una lista guarda el objeto. Zython puede darlo cuando sabe con
//! certeza de qué clase es el objeto que hay en el estado de la excepción.
//!
//! La certeza exige dos cosas, y las dos son por la misma razón: un struct de
//! Zig no garantiza el orden de sus campos, así que mirar el puntero de una
//! subclase como si fuera de la base leería basura.
//!
//!   - el manejador nombra **una sola** clase, y
//!   - esa clase **no tiene descendientes** en el programa.
//!
//! Cuando no se cumple, `e` sigue siendo el mensaje. Esa degradación es ruidosa
//! —`e.campo` no compila— y nunca silenciosa, que es lo que importa.
//!
//! El typechecker, el monomorfizador y el generador toman esta decisión por
//! separado, y si discreparan el programa se compilaría con un tipo y se
//! emitiría con otro. Por eso es una sola función y no tres.

const std = @import("std");
const ast = @import("ast.zig");
const Node = ast.Node;

pub fn exactHandlerClass(
    types_: []const []const u8,
    classes: *const std.StringHashMap(*Node),
    arena: std.mem.Allocator,
) ?[]const u8 {
    if (types_.len != 1) return null;
    const cname = types_[0];
    if (!classes.contains(cname)) return null;

    // ¿Desciende alguna clase de ésta, aunque sea por varios saltos?
    var desc = std.StringHashMap(void).init(arena);
    defer desc.deinit();
    desc.put(cname, {}) catch return null;
    var grew = true;
    while (grew) {
        grew = false;
        var it = classes.iterator();
        while (it.next()) |e| {
            if (desc.contains(e.key_ptr.*)) continue;
            for (e.value_ptr.*.data.class_def.bases) |b| {
                if (desc.contains(b)) {
                    desc.put(e.key_ptr.*, {}) catch return null;
                    grew = true;
                    break;
                }
            }
        }
    }
    if (desc.count() != 1) return null;
    return cname;
}

/// A single handler class of the program that other classes derive from
/// (`except AppError as e` with `class NotFound(AppError)`): `e` may be an
/// object of any of them, held as a dynamic value.
pub fn userHandlerHierarchy(
    types_: []const []const u8,
    classes: *const std.StringHashMap(*Node),
    arena: std.mem.Allocator,
) bool {
    if (types_.len != 1) return false;
    if (!classes.contains(types_[0])) return false;
    return exactHandlerClass(types_, classes, arena) == null;
}

/// The expression of an `except` entry that is an attribute chain of a
/// variable (`except self._error`, `except p.errs`): matched by its value
/// when it runs, so the passes type it as any expression. Null for a plain
/// name or a chain that starts at no variable (`socket.error`, a module's).
/// One decision for the typechecker, the monomorphizer and the generator.
pub fn handlerValueNode(tn: ?*Node, scope: anytype) ?*Node {
    const n = tn orelse return null;
    // Any expression but a name or a chain of attributes (`ftperrors()`):
    // its value, always.
    if (n.kind != .member and n.kind != .identifier) return n;
    var head = n;
    while (head.kind == .member) head = head.data.member.target;
    if (head.kind != .identifier) return null;
    if (scope.lookup(head.data.identifier.name) == null) return null;
    return n;
}
