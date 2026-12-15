import contextlib, io
@contextlib.contextmanager
def tag(name):
    print("<" + name + ">")
    try:
        yield name.upper()
    finally:
        print("</" + name + ">")
with tag("a") as x, tag("b") as y:
    print(x, y)
with contextlib.suppress(KeyError, ValueError):
    {}["k"]
    print("not reached")
print("after suppress")
class C:
    def close(self):
        print("closed")
with contextlib.closing(C()):
    print("in closing")
with contextlib.nullcontext(5) as n:
    print(n)
out = io.StringIO()
with contextlib.redirect_stdout(out):
    print("captured")
print(repr(out.getvalue()))
with contextlib.ExitStack() as st:
    st.enter_context(tag("c"))
    st.callback(print, "callback")
    print("body")
try:
    with tag("d"):
        raise RuntimeError("boom")
except RuntimeError as e:
    print("caught", e)
