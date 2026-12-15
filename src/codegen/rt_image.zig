// ---- _zyimage: el lienzo de dibujo (rt_image.zig) ----
//
// Lo que necesita una biblioteca de gráficos (`math.plot`) por debajo: un
// lienzo RGBA con polígonos suavizados, trazos con grosor, uniones y guiones,
// texto con una fuente TrueType y salida a PNG. Se pega en el programa
// generado cuando éste usa `_zyimage` (ver codegen/mod.zig).
//
// El rasterizador acumula el área firmada que cada borde deja en cada píxel
// (el método de font-rs y stb_truetype 2): la cobertura exacta de un polígono
// sin muestreo, suave en cualquier ángulo. Un trazo se convierte en polígonos
// (un cuadrilátero por segmento y un círculo en cada unión) que se rellenan
// juntos con la regla del no-cero, así que las partes que se solapan no se
// pintan dos veces aunque el color sea transparente.

const __ZyCanvasState = struct {
    w: usize,
    h: usize,
    px: []u8,
    clip: [4]f64,
    acc: std.ArrayList(f32) = .empty,
    path: std.ArrayList([2]f64) = .empty,
    starts: std.ArrayList(usize) = .empty,
};
const __ZyCanvas = *__ZyCanvasState;

fn __zy__zyimage_canvas(w_in: i64, h_in: i64) __ZyCanvas {
    const w: usize = @intCast(@max(w_in, 1));
    const h: usize = @intCast(@max(h_in, 1));
    const c = __zy_heap.create(__ZyCanvasState) catch @panic("MemoryError");
    const px = __zy_gc_atomic.alloc(u8, w * h * 4) catch @panic("MemoryError");
    @memset(px, 255);
    c.* = .{ .w = w, .h = h, .px = px, .clip = .{ 0, 0, @floatFromInt(w), @floatFromInt(h) } };
    return c;
}

fn __ZyCanvas_width(c: __ZyCanvas) ZyInt {
    return ZyInt.fromI64(@intCast(c.w));
}
fn __ZyCanvas_height(c: __ZyCanvas) ZyInt {
    return ZyInt.fromI64(@intCast(c.h));
}

fn __ZyCanvas_set_clip(c: __ZyCanvas, x0: f64, y0: f64, x1: f64, y1: f64) void {
    const W: f64 = @floatFromInt(c.w);
    const H: f64 = @floatFromInt(c.h);
    c.clip = .{ @max(0, @min(x0, x1)), @max(0, @min(y0, y1)), @min(W, @max(x0, x1)), @min(H, @max(y0, y1)) };
}
fn __ZyCanvas_reset_clip(c: __ZyCanvas) void {
    c.clip = .{ 0, 0, @floatFromInt(c.w), @floatFromInt(c.h) };
}

fn __ZyCanvas_fill(c: __ZyCanvas, r: f64, g: f64, b: f64, a: f64) void {
    const px = [4]u8{ __zy_img_u8(r), __zy_img_u8(g), __zy_img_u8(b), __zy_img_u8(a) };
    var i: usize = 0;
    while (i < c.px.len) : (i += 4) c.px[i..][0..4].* = px;
}

fn __zy_img_u8(v: f64) u8 {
    return @intFromFloat(@round(@max(0, @min(1, v)) * 255.0));
}

// ── Caminos ───────────────────────────────────────────────────────

fn __zy_img_begin(c: __ZyCanvas) void {
    c.path.clearRetainingCapacity();
    c.starts.clearRetainingCapacity();
}
fn __zy_img_contour(c: __ZyCanvas) void {
    c.starts.append(__zy_heap, c.path.items.len) catch @panic("MemoryError");
}
fn __zy_img_pt(c: __ZyCanvas, x: f64, y: f64) void {
    c.path.append(__zy_heap, .{ x, y }) catch @panic("MemoryError");
}

/// Un círculo como polígono (sentido antihorario en pantalla).
fn __zy_img_circle_path(c: __ZyCanvas, cx: f64, cy: f64, r: f64) void {
    if (r <= 0) return;
    const n: usize = @intFromFloat(@min(128, @max(8, @ceil(r * 2.5))));
    __zy_img_contour(c);
    for (0..n) |i| {
        const t = @as(f64, @floatFromInt(i)) * (2.0 * std.math.pi) / @as(f64, @floatFromInt(n));
        __zy_img_pt(c, cx + r * @cos(t), cy + r * @sin(t));
    }
}

/// Recorta un contorno contra el rectángulo de recorte (Sutherland-Hodgman).
fn __zy_img_clip_poly(pts: []const [2]f64, clip: [4]f64, out: *std.ArrayList([2]f64)) void {
    var a: std.ArrayList([2]f64) = .empty;
    defer a.deinit(__zy_heap);
    var b: std.ArrayList([2]f64) = .empty;
    defer b.deinit(__zy_heap);
    a.appendSlice(__zy_heap, pts) catch @panic("MemoryError");
    inline for (0..4) |edge| {
        b.clearRetainingCapacity();
        const n = a.items.len;
        if (n > 0) {
            var prev = a.items[n - 1];
            for (a.items) |cur| {
                const cin = __zy_img_inside(cur, clip, edge);
                const pin = __zy_img_inside(prev, clip, edge);
                if (cin) {
                    if (!pin) b.append(__zy_heap, __zy_img_cross(prev, cur, clip, edge)) catch {};
                    b.append(__zy_heap, cur) catch {};
                } else if (pin) {
                    b.append(__zy_heap, __zy_img_cross(prev, cur, clip, edge)) catch {};
                }
                prev = cur;
            }
        }
        std.mem.swap(std.ArrayList([2]f64), &a, &b);
    }
    out.appendSlice(__zy_heap, a.items) catch @panic("MemoryError");
}
inline fn __zy_img_inside(p: [2]f64, clip: [4]f64, comptime edge: usize) bool {
    return switch (edge) {
        0 => p[0] >= clip[0],
        1 => p[1] >= clip[1],
        2 => p[0] <= clip[2],
        else => p[1] <= clip[3],
    };
}
inline fn __zy_img_cross(p: [2]f64, q: [2]f64, clip: [4]f64, comptime edge: usize) [2]f64 {
    const axis: usize = if (edge == 0 or edge == 2) 0 else 1;
    const v = clip[edge];
    const t = (v - p[axis]) / (q[axis] - p[axis]);
    var r = [2]f64{ p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t };
    r[axis] = v;
    return r;
}

/// Rellena el camino acumulado (regla del no-cero) con un color.
fn __zy_img_fill_path(c: __ZyCanvas, r: f64, g: f64, b: f64, a: f64) void {
    if (a <= 0) return;
    // Recorte de cada contorno.
    var pts: std.ArrayList([2]f64) = .empty;
    defer pts.deinit(__zy_heap);
    var st: std.ArrayList(usize) = .empty;
    defer st.deinit(__zy_heap);
    const n = c.starts.items.len;
    for (0..n) |k| {
        const lo = c.starts.items[k];
        const hi = if (k + 1 < n) c.starts.items[k + 1] else c.path.items.len;
        if (hi - lo < 3) continue;
        st.append(__zy_heap, pts.items.len) catch @panic("MemoryError");
        __zy_img_clip_poly(c.path.items[lo..hi], c.clip, &pts);
    }
    if (pts.items.len < 3) return;
    // La caja que ocupa.
    var minx: f64 = std.math.inf(f64);
    var miny: f64 = std.math.inf(f64);
    var maxx: f64 = -std.math.inf(f64);
    var maxy: f64 = -std.math.inf(f64);
    for (pts.items) |p| {
        minx = @min(minx, p[0]);
        miny = @min(miny, p[1]);
        maxx = @max(maxx, p[0]);
        maxy = @max(maxy, p[1]);
    }
    if (!(maxx > minx and maxy > miny)) return;
    const x0: usize = @intFromFloat(@floor(minx));
    const y0: usize = @intFromFloat(@floor(miny));
    const x1: usize = @min(c.w, @as(usize, @intFromFloat(@ceil(maxx))));
    const y1: usize = @min(c.h, @as(usize, @intFromFloat(@ceil(maxy))));
    if (x1 <= x0 or y1 <= y0) return;
    const bw = x1 - x0 + 2;
    const bh = y1 - y0;
    c.acc.clearRetainingCapacity();
    c.acc.appendNTimes(__zy_heap, 0, bw * bh + 2) catch @panic("MemoryError");
    const acc = c.acc.items;
    const ox: f64 = @floatFromInt(x0);
    const oy: f64 = @floatFromInt(y0);
    const m = st.items.len;
    for (0..m) |k| {
        const lo = st.items[k];
        const hi = if (k + 1 < m) st.items[k + 1] else pts.items.len;
        if (hi - lo < 2) continue;
        var prev = pts.items[hi - 1];
        for (pts.items[lo..hi]) |cur| {
            __zy_img_line(acc, bw, bh, prev[0] - ox, prev[1] - oy, cur[0] - ox, cur[1] - oy);
            prev = cur;
        }
    }
    // Acumula cada fila y mezcla.
    const cr = r * 255.0;
    const cg = g * 255.0;
    const cb = b * 255.0;
    const ca = @min(1.0, @max(0.0, a));
    for (0..bh) |yy| {
        var s: f32 = 0;
        const row = acc[yy * bw ..][0..bw];
        const prow = c.px[((y0 + yy) * c.w + x0) * 4 ..];
        for (0..x1 - x0) |xx| {
            s += row[xx];
            const cov = @min(@abs(s), 1.0);
            if (cov < 0.0005) continue;
            const sa = ca * cov;
            const p = prow[xx * 4 ..][0..4];
            const da = @as(f64, @floatFromInt(p[3])) / 255.0;
            const oa = sa + da * (1.0 - sa);
            if (oa <= 0) continue;
            const kd = da * (1.0 - sa) / oa;
            const ks = sa / oa;
            p[0] = @intFromFloat(@round(cr * ks + @as(f64, @floatFromInt(p[0])) * kd));
            p[1] = @intFromFloat(@round(cg * ks + @as(f64, @floatFromInt(p[1])) * kd));
            p[2] = @intFromFloat(@round(cb * ks + @as(f64, @floatFromInt(p[2])) * kd));
            p[3] = @intFromFloat(@round(oa * 255.0));
        }
    }
}

/// Deja en `acc` el área firmada que el borde (x0,y0)→(x1,y1) aporta a cada
/// píxel (la suma de una fila de izquierda a derecha es la cobertura).
fn __zy_img_line(acc: []f32, w: usize, h: usize, ax: f64, ay: f64, bx: f64, by: f64) void {
    if (@abs(ay - by) < 1e-12) return;
    const dir: f32 = if (ay < by) 1 else -1;
    const p0x: f32 = @floatCast(if (ay < by) ax else bx);
    const p0y: f32 = @floatCast(if (ay < by) ay else by);
    const p1x: f32 = @floatCast(if (ay < by) bx else ax);
    const p1y: f32 = @floatCast(if (ay < by) by else ay);
    const wf: f32 = @floatFromInt(w - 2);
    const dxdy = (p1x - p0x) / (p1y - p0y);
    var x = p0x;
    if (p0y < 0) x -= p0y * dxdy;
    var y: usize = if (p0y > 0) @intFromFloat(p0y) else 0;
    const yend: usize = @min(h, @as(usize, @intFromFloat(@max(0, @ceil(p1y)))));
    while (y < yend) : (y += 1) {
        const ls = y * w;
        const yf: f32 = @floatFromInt(y);
        const dy = @min(yf + 1, p1y) - @max(yf, p0y);
        const xnext = x + dxdy * dy;
        const d = dy * dir;
        // Dentro de la caja (el recorte ya dejó los puntos en ella; esto
        // protege del redondeo).
        const xa = @max(0, @min(wf, @min(x, xnext)));
        const xb = @max(0, @min(wf, @max(x, xnext)));
        const x0floor = @floor(xa);
        const x0i: usize = @intFromFloat(x0floor);
        const x1ceil = @ceil(xb);
        const x1i: usize = @intFromFloat(x1ceil);
        if (x1i <= x0i + 1) {
            const xmf = 0.5 * (xa + xb) - x0floor;
            acc[ls + x0i] += d - d * xmf;
            acc[ls + x0i + 1] += d * xmf;
        } else {
            const s = 1.0 / (xb - xa);
            const x0f = xa - x0floor;
            const a0 = 0.5 * s * (1.0 - x0f) * (1.0 - x0f);
            const x1f = xb - x1ceil + 1.0;
            const am = 0.5 * s * x1f * x1f;
            acc[ls + x0i] += d * a0;
            if (x1i == x0i + 2) {
                acc[ls + x0i + 1] += d * (1.0 - a0 - am);
            } else {
                const a1 = s * (1.5 - x0f);
                acc[ls + x0i + 1] += d * (a1 - a0);
                var xi = x0i + 2;
                while (xi < x1i - 1) : (xi += 1) acc[ls + xi] += d * s;
                const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s;
                acc[ls + x1i - 1] += d * (1.0 - a2 - am);
            }
            acc[ls + x1i] += d * am;
        }
        x = xnext;
    }
}

// ── Formas ─────────────────────────────────────────────────────────

fn __ZyCanvas_fill_rect(c: __ZyCanvas, x: f64, y: f64, w: f64, h: f64, r: f64, g: f64, b: f64, a: f64) void {
    __zy_img_begin(c);
    __zy_img_contour(c);
    __zy_img_pt(c, x, y);
    __zy_img_pt(c, x + w, y);
    __zy_img_pt(c, x + w, y + h);
    __zy_img_pt(c, x, y + h);
    __zy_img_fill_path(c, r, g, b, a);
}

fn __zy_img_floats(xs: anytype) []const f64 {
    const X = @TypeOf(xs);
    if (comptime X == ZyAny) {
        const sl = xs.iterSlice();
        const out = __zy_heap.alloc(f64, sl.len) catch @panic("MemoryError");
        for (sl, 0..) |e, i| out[i] = e.asF64();
        return out;
    }
    if (comptime @typeInfo(X) == .@"struct" and @hasField(X, "items")) {
        const E = @typeInfo(@TypeOf(xs.items.items)).pointer.child;
        if (comptime E == f64) return xs.items.items;
        const out = __zy_heap.alloc(f64, xs.items.items.len) catch @panic("MemoryError");
        for (xs.items.items, 0..) |e, i| {
            out[i] = if (comptime E == ZyAny) e.asF64() else if (comptime E == ZyInt) e.toF64() else if (comptime @typeInfo(E) == .float) @floatCast(e) else @floatFromInt(e);
        }
        return out;
    }
    if (comptime @typeInfo(X) == .@"struct" and @hasDecl(X, "__zy_nd")) return xs.contiguous().flat();
    return xs;
}

/// Un polígono (xs, ys).
fn __ZyCanvas_fill_poly(c: __ZyCanvas, xs_in: anytype, ys_in: anytype, r: f64, g: f64, b: f64, a: f64) void {
    const xs = __zy_img_floats(xs_in);
    const ys = __zy_img_floats(ys_in);
    __zy_img_begin(c);
    __zy_img_contour(c);
    for (0..@min(xs.len, ys.len)) |i| __zy_img_pt(c, xs[i], ys[i]);
    __zy_img_fill_path(c, r, g, b, a);
}

fn __ZyCanvas_circle(c: __ZyCanvas, x: f64, y: f64, radius: f64, r: f64, g: f64, b: f64, a: f64) void {
    __zy_img_begin(c);
    __zy_img_circle_path(c, x, y, radius);
    __zy_img_fill_path(c, r, g, b, a);
}

/// Una línea poligonal con grosor. `cap`: 0 plano, 1 redondo, 2 cuadrado.
/// `join`: 0 inglete (redondo si el ángulo es muy agudo), 1 redondo, 2 bisel.
/// `dash_on`/`dash_off` > 0 la hacen discontinua (en píxeles).
fn __ZyCanvas_stroke(c: __ZyCanvas, xs_in: anytype, ys_in: anytype, width: f64, r: f64, g: f64, b: f64, a: f64, cap: i64, join: i64, dash_on: f64, dash_off: f64) void {
    const xs = __zy_img_floats(xs_in);
    const ys = __zy_img_floats(ys_in);
    const n = @min(xs.len, ys.len);
    if (n == 0 or width <= 0) return;
    __zy_img_begin(c);
    const hw = width / 2.0;
    if (dash_on > 0 and dash_off > 0) {
        // Cada tramo encendido es una línea con sus propios extremos.
        var on = true;
        var left = dash_on;
        var seg: std.ArrayList([2]f64) = .empty;
        defer seg.deinit(__zy_heap);
        seg.append(__zy_heap, .{ xs[0], ys[0] }) catch {};
        var i: usize = 1;
        var px = xs[0];
        var py = ys[0];
        while (i < n) {
            const dx = xs[i] - px;
            const dy = ys[i] - py;
            const d = @sqrt(dx * dx + dy * dy);
            if (d <= left) {
                left -= d;
                px = xs[i];
                py = ys[i];
                if (on) seg.append(__zy_heap, .{ px, py }) catch {};
                i += 1;
                continue;
            }
            const t = left / d;
            px += dx * t;
            py += dy * t;
            if (on) {
                seg.append(__zy_heap, .{ px, py }) catch {};
                __zy_img_polyline(c, seg.items, hw, cap, join);
                seg.clearRetainingCapacity();
            } else {
                seg.append(__zy_heap, .{ px, py }) catch {};
            }
            on = !on;
            left = if (on) dash_on else dash_off;
        }
        if (on and seg.items.len >= 2) __zy_img_polyline(c, seg.items, hw, cap, join);
    } else {
        var pts: std.ArrayList([2]f64) = .empty;
        defer pts.deinit(__zy_heap);
        for (0..n) |i| pts.append(__zy_heap, .{ xs[i], ys[i] }) catch {};
        __zy_img_polyline(c, pts.items, hw, cap, join);
    }
    __zy_img_fill_path(c, r, g, b, a);
}

/// Los polígonos de un trazo: un cuadrilátero por segmento, la unión y los
/// extremos. Todos en el mismo sentido, así se unen con el no-cero.
fn __zy_img_polyline(c: __ZyCanvas, pts_in: []const [2]f64, hw: f64, cap: i64, join: i64) void {
    // Sin puntos repetidos (un segmento de largo cero no tiene dirección).
    var pts: std.ArrayList([2]f64) = .empty;
    defer pts.deinit(__zy_heap);
    for (pts_in) |p| {
        if (!std.math.isFinite(p[0]) or !std.math.isFinite(p[1])) continue;
        if (pts.items.len > 0) {
            const q = pts.items[pts.items.len - 1];
            if (@abs(q[0] - p[0]) < 1e-9 and @abs(q[1] - p[1]) < 1e-9) continue;
        }
        pts.append(__zy_heap, p) catch {};
    }
    const n = pts.items.len;
    if (n == 0) return;
    if (n == 1) {
        if (cap == 1) __zy_img_circle_path(c, pts.items[0][0], pts.items[0][1], hw);
        return;
    }
    const P = pts.items;
    for (0..n - 1) |i| {
        var ax = P[i][0];
        var ay = P[i][1];
        var bx = P[i + 1][0];
        var by = P[i + 1][1];
        const dx = bx - ax;
        const dy = by - ay;
        const len = @sqrt(dx * dx + dy * dy);
        const ux = dx / len;
        const uy = dy / len;
        // Extremos cuadrados: el segmento se alarga medio grosor.
        if (cap == 2) {
            if (i == 0) {
                ax -= ux * hw;
                ay -= uy * hw;
            }
            if (i == n - 2) {
                bx += ux * hw;
                by += uy * hw;
            }
        }
        const nx = -uy * hw;
        const ny = ux * hw;
        __zy_img_contour(c);
        __zy_img_pt(c, ax + nx, ay + ny);
        __zy_img_pt(c, ax - nx, ay - ny);
        __zy_img_pt(c, bx - nx, by - ny);
        __zy_img_pt(c, bx + nx, by + ny);
        // La unión con el siguiente segmento.
        if (i + 1 < n - 1) {
            const cx = P[i + 2][0] - bx;
            const cy = P[i + 2][1] - by;
            const cl = @sqrt(cx * cx + cy * cy);
            const vx = cx / cl;
            const vy = cy / cl;
            const cross = ux * vy - uy * vx;
            const dot = ux * vx + uy * vy;
            if (join == 1) {
                __zy_img_circle_path(c, bx, by, hw);
            } else {
                // El lado exterior de la curva: el hueco que dejan los dos
                // cuadriláteros, un triángulo (bisel) o hasta la punta
                // (inglete, si no es demasiado agudo: límite habitual: 4).
                const s: f64 = if (cross > 0) -1 else 1;
                const e1x = bx + s * (-uy) * hw;
                const e1y = by + s * ux * hw;
                const e2x = bx + s * (-vy) * hw;
                const e2y = by + s * vx * hw;
                const miter = 1.0 / @sqrt(@max(1e-12, (1.0 + dot) / 2.0));
                __zy_img_contour(c);
                __zy_img_pt(c, bx, by);
                if (join == 0 and miter <= 4.0) {
                    // Punta del inglete: sobre la bisectriz exterior.
                    const mx = (e1x + e2x) / 2.0 - bx;
                    const my = (e1y + e2y) / 2.0 - by;
                    const ml = @sqrt(mx * mx + my * my);
                    if (ml > 1e-12) {
                        const k = hw * miter / ml;
                        __zy_img_pt(c, e1x, e1y);
                        __zy_img_pt(c, bx + mx * k, by + my * k);
                        __zy_img_pt(c, e2x, e2y);
                    } else {
                        __zy_img_pt(c, e1x, e1y);
                        __zy_img_pt(c, e2x, e2y);
                    }
                } else {
                    __zy_img_pt(c, e1x, e1y);
                    __zy_img_pt(c, e2x, e2y);
                }
                // Mismo sentido que los cuadriláteros.
                __zy_img_fix_orient(c);
            }
        }
    }
    if (cap == 1) {
        __zy_img_circle_path(c, P[0][0], P[0][1], hw);
        __zy_img_circle_path(c, P[n - 1][0], P[n - 1][1], hw);
    }
}

/// Deja el último contorno en el mismo sentido que un cuadrilátero de trazo
/// (área firmada negativa en coordenadas de pantalla).
fn __zy_img_fix_orient(c: __ZyCanvas) void {
    const lo = c.starts.items[c.starts.items.len - 1];
    const pts = c.path.items[lo..];
    var area: f64 = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        area += p[0] * q[1] - q[0] * p[1];
    }
    if (area > 0) std.mem.reverse([2]f64, pts);
}

// ── Imágenes ───────────────────────────────────────────────────────

/// Pinta una imagen RGBA de `iw`×`ih` (floats 0..1, 4 por píxel) en el
/// rectángulo (x, y, w, h), con el vecino más cercano (como `imshow` con
/// `interpolation='nearest'`, lo más fiel para mapas de datos).
fn __ZyCanvas_image(c: __ZyCanvas, rgba_in: anytype, iw_in: i64, ih_in: i64, x: f64, y: f64, w: f64, h: f64) void {
    const rgba = __zy_img_floats(rgba_in);
    const iw: usize = @intCast(iw_in);
    const ih: usize = @intCast(ih_in);
    if (iw == 0 or ih == 0 or w <= 0 or h <= 0) return;
    const x0: usize = @intFromFloat(@max(c.clip[0], @floor(x)));
    const y0: usize = @intFromFloat(@max(c.clip[1], @floor(y)));
    const x1: usize = @intFromFloat(@min(c.clip[2], @ceil(x + w)));
    const y1: usize = @intFromFloat(@min(c.clip[3], @ceil(y + h)));
    var yy = y0;
    while (yy < y1) : (yy += 1) {
        const fy = (@as(f64, @floatFromInt(yy)) + 0.5 - y) / h;
        if (fy < 0 or fy >= 1) continue;
        const sy: usize = @min(ih - 1, @as(usize, @intFromFloat(fy * @as(f64, @floatFromInt(ih)))));
        var xx = x0;
        while (xx < x1) : (xx += 1) {
            const fx = (@as(f64, @floatFromInt(xx)) + 0.5 - x) / w;
            if (fx < 0 or fx >= 1) continue;
            const sx: usize = @min(iw - 1, @as(usize, @intFromFloat(fx * @as(f64, @floatFromInt(iw)))));
            const s = rgba[(sy * iw + sx) * 4 ..][0..4];
            const p = c.px[(yy * c.w + xx) * 4 ..][0..4];
            const sa = @max(0, @min(1, s[3]));
            const da = @as(f64, @floatFromInt(p[3])) / 255.0;
            const oa = sa + da * (1.0 - sa);
            if (oa <= 0) continue;
            inline for (0..3) |k| {
                const v = (s[k] * 255.0 * sa + @as(f64, @floatFromInt(p[k])) * da * (1.0 - sa)) / oa;
                p[k] = @intFromFloat(@round(@max(0, @min(255, v))));
            }
            p[3] = @intFromFloat(@round(oa * 255.0));
        }
    }
}

fn __ZyCanvas_save_png(c: __ZyCanvas, path: []const u8) void {
    __zy__zyimage_write_png(path, @intCast(c.w), @intCast(c.h), c.px);
}

/// Los píxeles (RGBA) como bytes, para mostrarlos en una ventana o en el
/// navegador.
fn __ZyCanvas_rgba(c: __ZyCanvas) ZyBytes {
    return ZyBytes.fromSlice(c.px);
}

/// Embedded DejaVu Sans TrueType font bytes for `zython.font.Font.default()`.
fn __zy__zyimage_default_font_bytes() ZyBytes {
    return ZyBytes.fromSlice(__zy_font_ttf);
}

// ── Texto ──────────────────────────────────────────────────────────
//
// Una fuente TrueType leída a mano: `cmap` (formatos 4 y 12) para pasar de
// carácter a glifo, `glyf`/`loca` para los contornos (cuadráticos, simples y
// compuestos), `hmtx` para los avances y `kern` para el ajuste entre pares.
// La fuente es DejaVu Sans (licencia libre), incrustada en el programa.

const __zy_font_ttf = @embedFile("DejaVuSans.ttf");

const __ZyFont = struct {
    data: []const u8,
    upem: f64,
    ascent: f64,
    descent: f64,
    nglyphs: usize,
    nhmetrics: usize,
    loca_long: bool,
    cmap: usize = 0,
    cmap_fmt: u16 = 0,
    glyf: usize = 0,
    loca: usize = 0,
    hmtx: usize = 0,
    kern: usize = 0,
    kern_n: usize = 0,
};

var __zy_font: ?__ZyFont = null;

inline fn __zy_ttf_u16(d: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, d[o..][0..2], .big);
}
inline fn __zy_ttf_i16(d: []const u8, o: usize) i16 {
    return std.mem.readInt(i16, d[o..][0..2], .big);
}
inline fn __zy_ttf_u32(d: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, d[o..][0..4], .big);
}

fn __zy_ttf_table(d: []const u8, tag: *const [4]u8) usize {
    const n = __zy_ttf_u16(d, 4);
    for (0..n) |i| {
        const r = 12 + i * 16;
        if (std.mem.eql(u8, d[r..][0..4], tag)) return __zy_ttf_u32(d, r + 8);
    }
    return 0;
}

fn __zy_font_get() *__ZyFont {
    if (__zy_font == null) {
        const d: []const u8 = __zy_font_ttf;
        const head = __zy_ttf_table(d, "head");
        const hhea = __zy_ttf_table(d, "hhea");
        const maxp = __zy_ttf_table(d, "maxp");
        var f = __ZyFont{
            .data = d,
            .upem = @floatFromInt(__zy_ttf_u16(d, head + 18)),
            .loca_long = __zy_ttf_i16(d, head + 50) != 0,
            .ascent = @floatFromInt(__zy_ttf_i16(d, hhea + 4)),
            .descent = @floatFromInt(__zy_ttf_i16(d, hhea + 6)),
            .nhmetrics = __zy_ttf_u16(d, hhea + 34),
            .nglyphs = __zy_ttf_u16(d, maxp + 4),
        };
        f.glyf = __zy_ttf_table(d, "glyf");
        f.loca = __zy_ttf_table(d, "loca");
        f.hmtx = __zy_ttf_table(d, "hmtx");
        // cmap: la tabla de Unicode completo (formato 12) o la del plano
        // básico (formato 4).
        const cm = __zy_ttf_table(d, "cmap");
        const nsub = __zy_ttf_u16(d, cm + 2);
        for (0..nsub) |i| {
            const r = cm + 4 + i * 8;
            const pid = __zy_ttf_u16(d, r);
            const eid = __zy_ttf_u16(d, r + 2);
            const off = cm + __zy_ttf_u32(d, r + 4);
            const fmt = __zy_ttf_u16(d, off);
            if (fmt == 12 and (pid == 3 and eid == 10 or pid == 0)) {
                f.cmap = off;
                f.cmap_fmt = 12;
            } else if (fmt == 4 and f.cmap_fmt != 12 and (pid == 3 and eid == 1 or pid == 0)) {
                f.cmap = off;
                f.cmap_fmt = 4;
            }
        }
        const kern = __zy_ttf_table(d, "kern");
        if (kern != 0 and __zy_ttf_u16(d, kern) == 0 and __zy_ttf_u16(d, kern + 2) > 0) {
            const sub = kern + 4;
            const coverage = __zy_ttf_u16(d, sub + 4);
            if (coverage >> 8 == 0 and coverage & 1 == 1) {
                f.kern = sub + 14;
                f.kern_n = __zy_ttf_u16(d, sub + 6);
            }
        }
        __zy_font = f;
    }
    return &__zy_font.?;
}

fn __zy_font_glyph(f: *const __ZyFont, cp: u32) u16 {
    const d = f.data;
    if (f.cmap_fmt == 12) {
        const n = __zy_ttf_u32(d, f.cmap + 12);
        var lo: usize = 0;
        var hi: usize = n;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const g = f.cmap + 16 + mid * 12;
            const s = __zy_ttf_u32(d, g);
            const e = __zy_ttf_u32(d, g + 4);
            if (cp < s) {
                hi = mid;
            } else if (cp > e) {
                lo = mid + 1;
            } else return @intCast(__zy_ttf_u32(d, g + 8) + (cp - s));
        }
        return 0;
    }
    if (f.cmap_fmt == 4) {
        if (cp > 0xffff) return 0;
        const segx2 = __zy_ttf_u16(d, f.cmap + 6);
        const ends = f.cmap + 14;
        const starts = ends + segx2 + 2;
        const deltas = starts + segx2;
        const ranges = deltas + segx2;
        var i: usize = 0;
        while (i < segx2) : (i += 2) {
            const e = __zy_ttf_u16(d, ends + i);
            if (cp > e) continue;
            const s = __zy_ttf_u16(d, starts + i);
            if (cp < s) return 0;
            const delta = __zy_ttf_u16(d, deltas + i);
            const ro = __zy_ttf_u16(d, ranges + i);
            if (ro == 0) return @truncate(cp +% delta);
            const gi = __zy_ttf_u16(d, ranges + i + ro + (cp - s) * 2);
            if (gi == 0) return 0;
            return @truncate(gi +% delta);
        }
    }
    return 0;
}

fn __zy_font_advance(f: *const __ZyFont, g: u16) f64 {
    const i: usize = @min(g, f.nhmetrics - 1);
    return @floatFromInt(__zy_ttf_u16(f.data, f.hmtx + i * 4));
}

fn __zy_font_kern(f: *const __ZyFont, a: u16, b: u16) f64 {
    if (f.kern == 0) return 0;
    const key = (@as(u32, a) << 16) | b;
    var lo: usize = 0;
    var hi: usize = f.kern_n;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const r = f.kern + mid * 6;
        const k = __zy_ttf_u32(f.data, r);
        if (key < k) {
            hi = mid;
        } else if (key > k) {
            lo = mid + 1;
        } else return @floatFromInt(__zy_ttf_i16(f.data, r + 4));
    }
    return 0;
}

fn __zy_font_glyf_range(f: *const __ZyFont, g: u16) [2]usize {
    const d = f.data;
    if (g >= f.nglyphs) return .{ 0, 0 };
    if (f.loca_long) {
        return .{ __zy_ttf_u32(d, f.loca + @as(usize, g) * 4), __zy_ttf_u32(d, f.loca + (@as(usize, g) + 1) * 4) };
    }
    return .{ @as(usize, __zy_ttf_u16(d, f.loca + @as(usize, g) * 2)) * 2, @as(usize, __zy_ttf_u16(d, f.loca + (@as(usize, g) + 1) * 2)) * 2 };
}

/// La transformación de un glifo a píxeles: x' = a·x + c·y + e, y' = b·x +
/// d·y + f (en unidades de la fuente, con y hacia arriba).
const __ZyXform = struct { a: f64, b: f64, c: f64, d: f64, e: f64, f: f64 };

/// Añade al camino del lienzo los contornos del glifo `g`.
fn __zy_font_outline(cv: __ZyCanvas, f: *const __ZyFont, g: u16, t: __ZyXform, depth: usize) void {
    if (depth > 8) return;
    const d = f.data;
    const r = __zy_font_glyf_range(f, g);
    if (r[1] <= r[0]) return;
    const base = f.glyf + r[0];
    const ncont = __zy_ttf_i16(d, base);
    if (ncont < 0) {
        // Compuesto: cada componente con su desplazamiento y escala.
        var p = base + 10;
        while (true) {
            const flags = __zy_ttf_u16(d, p);
            const gi = __zy_ttf_u16(d, p + 2);
            p += 4;
            var dx: f64 = 0;
            var dy: f64 = 0;
            if (flags & 1 != 0) {
                dx = @floatFromInt(__zy_ttf_i16(d, p));
                dy = @floatFromInt(__zy_ttf_i16(d, p + 2));
                p += 4;
            } else {
                dx = @floatFromInt(@as(i8, @bitCast(d[p])));
                dy = @floatFromInt(@as(i8, @bitCast(d[p + 1])));
                p += 2;
            }
            var ma: f64 = 1;
            var mb: f64 = 0;
            var mc: f64 = 0;
            var md: f64 = 1;
            const f2 = struct {
                fn v(dd: []const u8, o: usize) f64 {
                    return @as(f64, @floatFromInt(__zy_ttf_i16(dd, o))) / 16384.0;
                }
            };
            if (flags & 8 != 0) {
                ma = f2.v(d, p);
                md = ma;
                p += 2;
            } else if (flags & 0x40 != 0) {
                ma = f2.v(d, p);
                md = f2.v(d, p + 2);
                p += 4;
            } else if (flags & 0x80 != 0) {
                ma = f2.v(d, p);
                mb = f2.v(d, p + 2);
                mc = f2.v(d, p + 4);
                md = f2.v(d, p + 6);
                p += 8;
            }
            if (flags & 2 == 0) {
                dx = 0;
                dy = 0;
            }
            // Componer: t ∘ (m, (dx, dy)).
            const ct = __ZyXform{
                .a = t.a * ma + t.c * mb,
                .b = t.b * ma + t.d * mb,
                .c = t.a * mc + t.c * md,
                .d = t.b * mc + t.d * md,
                .e = t.a * dx + t.c * dy + t.e,
                .f = t.b * dx + t.d * dy + t.f,
            };
            __zy_font_outline(cv, f, gi, ct, depth + 1);
            if (flags & 0x20 == 0) break;
        }
        return;
    }
    const nc: usize = @intCast(ncont);
    if (nc == 0) return;
    const ends = base + 10;
    const npts: usize = @as(usize, __zy_ttf_u16(d, ends + (nc - 1) * 2)) + 1;
    const ilen = __zy_ttf_u16(d, ends + nc * 2);
    var p = ends + nc * 2 + 2 + ilen;
    const flags = __zy_heap.alloc(u8, npts) catch @panic("MemoryError");
    defer __zy_heap.free(flags);
    const xs = __zy_heap.alloc(f64, npts) catch @panic("MemoryError");
    defer __zy_heap.free(xs);
    const ys = __zy_heap.alloc(f64, npts) catch @panic("MemoryError");
    defer __zy_heap.free(ys);
    var i: usize = 0;
    while (i < npts) {
        const fl = d[p];
        p += 1;
        flags[i] = fl;
        i += 1;
        if (fl & 8 != 0) {
            var rep = d[p];
            p += 1;
            while (rep > 0 and i < npts) : (rep -= 1) {
                flags[i] = fl;
                i += 1;
            }
        }
    }
    var v: i32 = 0;
    for (0..npts) |k| {
        const fl = flags[k];
        if (fl & 2 != 0) {
            const dv: i32 = d[p];
            p += 1;
            v += if (fl & 16 != 0) dv else -dv;
        } else if (fl & 16 == 0) {
            v += __zy_ttf_i16(d, p);
            p += 2;
        }
        xs[k] = @floatFromInt(v);
    }
    v = 0;
    for (0..npts) |k| {
        const fl = flags[k];
        if (fl & 4 != 0) {
            const dv: i32 = d[p];
            p += 1;
            v += if (fl & 32 != 0) dv else -dv;
        } else if (fl & 32 == 0) {
            v += __zy_ttf_i16(d, p);
            p += 2;
        }
        ys[k] = @floatFromInt(v);
    }
    // Cada contorno: puntos sobre la curva y de control (cuadráticos); entre
    // dos de control seguidos hay uno implícito en el punto medio.
    var start: usize = 0;
    for (0..nc) |ci| {
        const end: usize = __zy_ttf_u16(d, ends + ci * 2);
        const m = end + 1 - start;
        if (m >= 2) {
            __zy_img_contour(cv);
            // El primer punto sobre la curva.
            var first: usize = 0;
            while (first < m and flags[start + first] & 1 == 0) first += 1;
            var sx: f64 = undefined;
            var sy: f64 = undefined;
            if (first == m) {
                // Todos de control: empieza en el medio de los dos primeros.
                sx = (xs[start] + xs[start + 1]) / 2;
                sy = (ys[start] + ys[start + 1]) / 2;
                first = 0;
            } else {
                sx = xs[start + first];
                sy = ys[start + first];
                first += 1;
            }
            __zy_font_emit(cv, t, sx, sy);
            var cx: f64 = sx;
            var cy: f64 = sy;
            var ctrl: ?[2]f64 = null;
            for (0..m) |kk| {
                const k = start + (first + kk) % m;
                const on = flags[k] & 1 != 0;
                const x = xs[k];
                const y = ys[k];
                if (on) {
                    if (ctrl) |q| {
                        __zy_font_quad(cv, t, cx, cy, q[0], q[1], x, y);
                        ctrl = null;
                    } else __zy_font_emit(cv, t, x, y);
                    cx = x;
                    cy = y;
                } else {
                    if (ctrl) |q| {
                        const mx = (q[0] + x) / 2;
                        const my = (q[1] + y) / 2;
                        __zy_font_quad(cv, t, cx, cy, q[0], q[1], mx, my);
                        cx = mx;
                        cy = my;
                    }
                    ctrl = .{ x, y };
                }
            }
            // Cerrar hasta el inicio.
            if (ctrl) |q| __zy_font_quad(cv, t, cx, cy, q[0], q[1], sx, sy);
        }
        start = end + 1;
    }
}

inline fn __zy_font_emit(cv: __ZyCanvas, t: __ZyXform, x: f64, y: f64) void {
    __zy_img_pt(cv, t.a * x + t.c * y + t.e, t.b * x + t.d * y + t.f);
}

fn __zy_font_quad(cv: __ZyCanvas, t: __ZyXform, x0: f64, y0: f64, qx: f64, qy: f64, x1: f64, y1: f64) void {
    // Tantos tramos como hagan falta para un error de ~0.1 px.
    const scale = @sqrt(@abs(t.a * t.d - t.b * t.c));
    const dd = @abs(x0 - 2 * qx + x1) + @abs(y0 - 2 * qy + y1);
    const n: usize = @intFromFloat(@min(24, @max(2, @ceil(@sqrt(dd * scale * 2.5)))));
    for (1..n + 1) |i| {
        const s = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        const u = 1 - s;
        __zy_font_emit(cv, t, u * u * x0 + 2 * u * s * qx + s * s * x1, u * u * y0 + 2 * u * s * qy + s * s * y1);
    }
}

/// El ancho de `s` a `size` píxeles por em (con el ajuste entre pares).
fn __zy_text_width(s: []const u8, size: f64) f64 {
    const f = __zy_font_get();
    var w: f64 = 0;
    var prev: u16 = 0;
    const view = std.unicode.Utf8View.init(s) catch return 0;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        const g = __zy_font_glyph(f, cp);
        if (prev != 0) w += __zy_font_kern(f, prev, g);
        w += __zy_font_advance(f, g);
        prev = g;
    }
    return w * size / f.upem;
}

fn __ZyCanvas_text_width(c: __ZyCanvas, s: []const u8, size: f64) f64 {
    _ = c;
    return __zy_text_width(s, size);
}

/// La altura de la línea sobre y bajo la base, la de "lp"
/// (la parte de arriba de la `l`, la de abajo de la `p`).
fn __zy_text_lp(size: f64) [2]f64 {
    const f = __zy_font_get();
    const up = __zy_font_ybounds(f, __zy_font_glyph(f, 'l'))[1];
    const down = __zy_font_ybounds(f, __zy_font_glyph(f, 'p'))[0];
    return .{ up * size / f.upem, -down * size / f.upem };
}
fn __zy_font_ybounds(f: *const __ZyFont, g: u16) [2]f64 {
    const r = __zy_font_glyf_range(f, g);
    if (r[1] <= r[0]) return .{ 0, 0 };
    const b = f.glyf + r[0];
    return .{ @floatFromInt(__zy_ttf_i16(f.data, b + 4)), @floatFromInt(__zy_ttf_i16(f.data, b + 8)) };
}
fn __ZyCanvas_text_ascent(c: __ZyCanvas, size: f64) f64 {
    _ = c;
    return __zy_text_lp(size)[0];
}
fn __ZyCanvas_text_descent(c: __ZyCanvas, size: f64) f64 {
    _ = c;
    return __zy_text_lp(size)[1];
}

/// Escribe `s` con la fuente a `size` píxeles por em. (x, y) es el punto de
/// anclaje; `ha` (0 izquierda, 1 centro, 2 derecha) y `va` (0 base, 1 centro,
/// 2 arriba, 3 abajo) dicen qué punto de la caja del texto va ahí, después de
/// girarlo `angle` grados (antihorario), como `rotation_mode='default'`.
fn __ZyCanvas_text(c: __ZyCanvas, s: []const u8, x: f64, y: f64, size: f64, r: f64, g: f64, b: f64, a: f64, angle: f64, ha: i64, va: i64) void {
    const f = __zy_font_get();
    const w = __zy_text_width(s, size);
    const lp = __zy_text_lp(size);
    // La caja sin girar, con la base en y = 0 (y hacia arriba).
    const bx0: f64 = 0;
    const bx1: f64 = w;
    const by0: f64 = -lp[1];
    const by1: f64 = lp[0];
    const th = angle * std.math.pi / 180.0;
    const cs = @cos(th);
    const sn = @sin(th);
    // La caja girada (en coordenadas con y hacia arriba).
    var minx: f64 = std.math.inf(f64);
    var maxx: f64 = -std.math.inf(f64);
    var miny: f64 = std.math.inf(f64);
    var maxy: f64 = -std.math.inf(f64);
    for ([_][2]f64{ .{ bx0, by0 }, .{ bx1, by0 }, .{ bx1, by1 }, .{ bx0, by1 } }) |p| {
        const rx = p[0] * cs - p[1] * sn;
        const ry = p[0] * sn + p[1] * cs;
        minx = @min(minx, rx);
        maxx = @max(maxx, rx);
        miny = @min(miny, ry);
        maxy = @max(maxy, ry);
    }
    const ox: f64 = switch (ha) {
        1 => (minx + maxx) / 2,
        2 => maxx,
        else => minx,
    };
    // La base (va = 0) solo tiene sentido sin girar: es y = 0.
    const oy: f64 = switch (va) {
        1 => (miny + maxy) / 2,
        2 => maxy,
        3 => miny,
        else => 0,
    };
    // Del sistema del texto (y arriba, anclaje en `(ox, oy)`) a la pantalla
    // (y abajo, anclaje en (x, y)).
    const k = size / f.upem;
    __zy_img_begin(c);
    var pen: f64 = 0;
    var prev: u16 = 0;
    const view = std.unicode.Utf8View.init(s) catch return;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        const gi = __zy_font_glyph(f, cp);
        if (prev != 0) pen += __zy_font_kern(f, prev, gi) * k;
        // Punto del glifo (u, v) en unidades → texto: (pen + u·k, v·k) →
        // girado → pantalla.
        const t = __ZyXform{
            .a = k * cs,
            .b = -k * sn,
            .c = -k * sn,
            .d = -k * cs,
            .e = x + (pen * cs) - ox,
            .f = y - (pen * sn) + oy,
        };
        __zy_font_outline(c, f, gi, t, 0);
        pen += __zy_font_advance(f, gi) * k;
        prev = gi;
    }
    __zy_img_fill_path(c, r, g, b, a);
}
