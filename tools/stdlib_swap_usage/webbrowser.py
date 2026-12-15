import webbrowser
from webbrowser import GenericBrowser, BackgroundBrowser, Error, register, get

b = GenericBrowser("echo")
register("mine", None, b)
g = get("mine")
print(type(g).__name__, g.name, g is b)
print(webbrowser.open.__name__, webbrowser.open_new.__name__, webbrowser.open_new_tab.__name__)
c = BackgroundBrowser("true")
register("bg", None, c)
print(get("bg").name)
print(get("mine %s").args if hasattr(get("mine %s"), "args") else "no-args")
try:
    get("no-such-browser-zy")
except Error as e:
    print("Error", e)
print(issubclass(Error, Exception))
