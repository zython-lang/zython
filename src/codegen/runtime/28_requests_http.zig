// ---- runtime/28_requests_http.zig ----
// ---- requests (sobre std.http.Client) ----
// `requests.get(url).text` hace una petición completa y deja el cuerpo en
// memoria, que es el uso habitual del módulo. El cliente y su Io viven solo
// durante la llamada; el cuerpo se queda en el asignador de strings. Un
// Un fallo de red lanza, como en Python: `requests` lanza allí
// `requests.exceptions.ConnectionError`, que hereda de `OSError`; aquí se
// lanza `ConnectionError`, que también, así que `except OSError` y
// `except ConnectionError` se comportan igual.
const __ZyResponse = struct {
    status: i64 = 0,
    body: []const u8 = "",
    url: []const u8 = "",
};
fn __zy_http_fetch(method: std.http.Method, url: []const u8, payload: []const u8) __ZyResponse {
    return __zy_http_fetch_try(method, url, payload) catch __zy_unhandled();
}
fn __zy_http_fetch_try(method: std.http.Method, url: []const u8, payload: []const u8) __zy_RErr!__ZyResponse {
    const gpa = __zy_coll_alloc();
    var threaded = std.Io.Threaded.init(gpa, .{});
    defer threaded.deinit();
    var client: std.http.Client = .{ .allocator = gpa, .io = threaded.io() };
    defer client.deinit();
    var body: std.Io.Writer.Allocating = .init(gpa);
    const res = client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = if (payload.len == 0) null else payload,
        .response_writer = &body.writer,
    }) catch |e| {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "failed to reach {s}: {s}", .{ url, @errorName(e) }) catch "connection failed";
        return __zy_raise(__ZY_CONNECTION_ERROR, __zy_str_alloc().dupe(u8, msg) catch "connection failed");
    };
    return .{ .status = @intFromEnum(res.status), .body = body.written(), .url = url };
}
fn __zy_requests_get(url: []const u8) __ZyResponse { return __zy_http_fetch(.GET, url, ""); }
fn __zy_requests_head(url: []const u8) __ZyResponse { return __zy_http_fetch(.HEAD, url, ""); }
fn __zy_requests_delete(url: []const u8) __ZyResponse { return __zy_http_fetch(.DELETE, url, ""); }
fn __zy_requests_post(url: []const u8, data: []const u8) __ZyResponse { return __zy_http_fetch(.POST, url, data); }
fn __zy_requests_put(url: []const u8, data: []const u8) __ZyResponse { return __zy_http_fetch(.PUT, url, data); }
fn __zy_requests_get_try(url: []const u8) __zy_RErr!__ZyResponse { return __zy_http_fetch_try(.GET, url, ""); }
fn __zy_requests_head_try(url: []const u8) __zy_RErr!__ZyResponse { return __zy_http_fetch_try(.HEAD, url, ""); }
fn __zy_requests_delete_try(url: []const u8) __zy_RErr!__ZyResponse { return __zy_http_fetch_try(.DELETE, url, ""); }
fn __zy_requests_post_try(url: []const u8, data: []const u8) __zy_RErr!__ZyResponse { return __zy_http_fetch_try(.POST, url, data); }
fn __zy_requests_put_try(url: []const u8, data: []const u8) __zy_RErr!__ZyResponse { return __zy_http_fetch_try(.PUT, url, data); }
fn __zy_resp_status_code(r: __ZyResponse) ZyInt { return ZyInt.fromI64(r.status); }
fn __zy_resp_text(r: __ZyResponse) []const u8 { return r.body; }
fn __zy_resp_ok(r: __ZyResponse) bool { return r.status >= 200 and r.status < 400; }
fn __zy_resp_url(r: __ZyResponse) []const u8 { return r.url; }
fn __zy_resp_reason(r: __ZyResponse) []const u8 { return __zy_http_reason(r.status); }
fn __zy_http_reason(status: i64) []const u8 {
    return switch (status) {
        200 => "OK",
        201 => "Created",
        204 => "No Content",
        301 => "Moved Permanently",
        302 => "Found",
        304 => "Not Modified",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        else => "",
    };
}

