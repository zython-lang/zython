import contextvars
from contextvars import ContextVar, Token, Context, copy_context
v = ContextVar("v", default=10)
w = ContextVar("w")
print(v.name, v.get(), v.get(5), w.get(None))
try:
    w.get()
except LookupError as e:
    print("LookupError")
t = v.set(20)
print(v.get(), isinstance(t, Token), t.var is v, t.old_value == Token.MISSING)
t2 = v.set(30)
print(v.get(), t2.old_value)
v.reset(t2)
print(v.get())
v.reset(t)
print(v.get())
try:
    v.reset(t)
except RuntimeError as e:
    print("RuntimeError")
w.set("x")
ctx = copy_context()
print(len(ctx), ctx[w], v in ctx, ctx.get(w), ctx.get(ContextVar("z"), "dflt"))
def inner():
    w.set("changed")
    return w.get()
print(ctx.run(inner), w.get(), ctx[w])
print(sorted(var.name for var in ctx), sorted(ctx.values()))
c2 = Context()
print(len(c2), list(c2.items()))
def reenter():
    return ctx.run(lambda: 1)
try:
    ctx.run(reenter)
except RuntimeError as e:
    print("RuntimeError")
