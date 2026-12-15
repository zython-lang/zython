"""Test of the font layer that needs no screen: the family registry and the
choice of variant."""

import lumo.text as text
from lumo.style import Color


def main():
    r = text.FontRegistry()
    i = r.add("Inter", "/f/inter.ttf", "/f/inter-b.ttf", "/f/inter-i.ttf",
              "/f/inter-bi.ttf")
    j = r.add("Solo", "/f/solo.ttf")
    print(i, j, r.face_for("Inter"), r.face_for("Solo"), r.face_for("Nada"))
    print(r.path_for(i, False, False))
    print(r.path_for(i, True, False))
    print(r.path_for(i, False, True))
    print(r.path_for(i, True, True))
    print(r.path_for(j, True, True))
    print(r.path_for(-1, False, False), r.path_for(9, False, False))

    f = text.Fonts(0)
    print(f.hits, f.misses, f.lcd_mode, len(f.tex_vals))
    col = Color(10, 20, 30, 255)
    print(f._packed(col), f._packed(Color(0, 0, 0, 1)))
    # Empty cache: nothing to find, with or without subpixel.
    print(f._cached(False, "/f/inter.ttf", 16, "hola", col))
    print(f._cached(True, "/f/inter.ttf", 16, "hola", col))
    # An entry is recorded by hand and looked up by the same data and by other data.
    f._remember(False, "/f/inter.ttf", 16, "hola", col, text.TextTex(0, 4.0, 5.0))
    print(f._cached(False, "/f/inter.ttf", 16, "hola", col))
    print(f._cached(True, "/f/inter.ttf", 16, "hola", col))
    print(f._cached(False, "/f/inter.ttf", 17, "hola", col))
    print(f._cached(False, "/f/otra.ttf", 16, "hola", col))
    print(f._cached(False, "/f/inter.ttf", 16, "adios", col))
    print(f.hits, len(f.tex_vals))
    print(f.measure("/no/existe.ttf", 16, "hola"))


main()
