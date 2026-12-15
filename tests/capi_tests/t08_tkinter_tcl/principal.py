# tkinter de CPython sin pantalla: el intérprete Tcl del _tkinter real,
# variables, comandos de Python llamados desde Tcl y sus errores.
import tkinter

tcl = tkinter.Tcl()
print(tcl.eval("expr {2 + 3 * 4}"), tcl.call("string", "toupper", "zython"))
v = tkinter.StringVar(tcl, value="hola")
iv = tkinter.IntVar(tcl, value=7)
bv = tkinter.BooleanVar(tcl, value=False)
print(v.get(), iv.get() * 2, bv.get(), tcl.getboolean("yes"))
calls = []


def py_add(a, b):
    calls.append((a, b))
    return int(a) + int(b)


name = tcl.register(py_add)
print(tcl.eval("%s 20 22" % name), calls)
print(tcl.splitlist("a {b c} d"), tcl.eval("llength {1 2 3}"))
try:
    tcl.eval("error {boom}")
except tkinter.TclError as e:
    print("TclError:", e)
tcl.deletecommand(name)
try:
    tcl.eval("%s 1 2" % name)
except tkinter.TclError as e:
    print("TclError:", str(e).split(" ")[0])
