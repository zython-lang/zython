import io
import wsgiref.util
import wsgiref.headers
import wsgiref.handlers
import wsgiref.validate
from wsgiref.util import setup_testing_defaults, request_uri, shift_path_info, application_uri, is_hop_by_hop
from wsgiref.headers import Headers
from wsgiref.handlers import SimpleHandler
from wsgiref.validate import validator

env = {}
setup_testing_defaults(env)
print(request_uri(env), application_uri(env))
env["PATH_INFO"] = "/a/b/c"
env["SCRIPT_NAME"] = ""
print(shift_path_info(env), env["SCRIPT_NAME"], env["PATH_INFO"])
h = Headers([("Content-Type", "text/plain")])
h["X-A"] = "1"
h.add_header("X-B", "2", q="z")
print(h.get_all("X-B"), len(h), "x-a" in h)
print(str(h))
print(is_hop_by_hop("Connection"), is_hop_by_hop("X-A"))

def app(environ, start_response):
    start_response("200 OK", [("Content-Type", "text/plain")])
    return [b"hello ", environ["PATH_INFO"].encode()]

out = io.BytesIO()
e = {}
setup_testing_defaults(e)
e["PATH_INFO"] = "/x"
e["QUERY_STRING"] = ""
handler = SimpleHandler(io.BytesIO(), out, io.StringIO(), e)
handler.run(validator(app))
print(out.getvalue().split(b"\r\n\r\n")[-1])
print(out.getvalue().split(b"\r\n")[0])
