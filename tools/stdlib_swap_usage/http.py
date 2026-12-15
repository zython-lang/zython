import http
import http.cookies
from http import HTTPStatus, HTTPMethod
from http.cookies import SimpleCookie, Morsel, CookieError

print(HTTPStatus.OK, HTTPStatus.OK.value, HTTPStatus.NOT_FOUND.phrase, HTTPStatus(500).name, HTTPStatus.IM_A_TEAPOT.description)
print(HTTPStatus.ACCEPTED.is_success, HTTPStatus.FOUND.is_redirection, HTTPStatus.NOT_FOUND.is_client_error, HTTPStatus.BAD_GATEWAY.is_server_error, HTTPStatus.CONTINUE.is_informational)
print(HTTPMethod.GET, HTTPMethod.POST.value, HTTPMethod("DELETE").description if hasattr(HTTPMethod.GET, "description") else "")
c = SimpleCookie()
c["sid"] = "abc123"
c["sid"]["path"] = "/"
c["sid"]["httponly"] = True
c["lang"] = "en"
print(c.output(sep="|"))
c2 = SimpleCookie("a=1; b=two")
print(c2["a"].value, c2["b"].coded_value, sorted(c2.keys()))
m = Morsel()
m.set("k", "v w", '"v w"')
print(m.key, m.value, m.OutputString())
try:
    Morsel().set("bad key", "v", "v")
except CookieError:
    print("CookieError")
