from lumo.edit import Field, Snapshot, characters, escape_html
from lumo.edit import K_LEFT, K_RIGHT, K_HOME, K_END, K_BACKSPACE, K_DELETE


def main():
    f = Field()
    f.insert("hola mundo")
    print(f.text(), f.caret, f.length(), f.is_empty())

    f.move_caret(4, False)
    f.move_caret(0, True)
    print(f.selection(), f.has_selection(), f.sel_from(), f.sel_to())

    # Ctrl+C and Ctrl+X
    f.key_event(99, "", True, 192)
    print(f.clipboard.get())
    f.select_all()
    f.key_event(120, "", True, 192)
    print(f.text(), f.is_empty())

    # undo and redo
    print(f.undo(), f.text())
    print(f.redo(), f.text())

    # pegar
    f.set_text("abc")
    f.move_caret(3, False)
    f.clipboard.set("XY")
    f.key_event(118, "", True, 192)
    print(f.text())

    # arrows and selection with shift
    f.set_text("uno dos tres")
    f.move_caret(12, False)
    f.key_event(K_LEFT, "", True, 192)
    print(f.caret)
    f.key_event(K_HOME, "", True, 0)
    print(f.caret, f.has_selection())
    f.key_event(K_RIGHT, "", True, 1)
    print(f.caret, f.anchor, f.selection())

    # borrado
    f.set_text("abcd")
    f.move_caret(2, False)
    f.backspace()
    print(f.text(), f.caret)
    f.delete_forward()
    print(f.text())

    # palabra a palabra
    f.set_text("uno dos tres")
    f.move_caret(12, False)
    print(f.word_back())
    f.move_caret(0, False)
    print(f.word_forward())

    # character limit
    g = Field(False, 3)
    g.insert("abcdef")
    print(g.text(), g.length())

    # campo secreto
    h = Field(True, 0)
    h.insert("clave")
    print(h.html(False))

    # html with selection and cursor
    k = Field()
    k.insert("ab")
    print(k.html(True))
    k.move_caret(0, False)
    k.move_caret(2, True)
    print(k.html(True))
    print(k.html(False))

    # escapes
    print(escape_html("<a & b>"))
    print(characters("abc"))

    # the history groups what was typed
    m = Field()
    m.insert("a")
    m.insert("b")
    m.insert("c")
    print(m.text(), m.can_undo())
    m.undo()
    print(m.text())

    s = Snapshot("xy", 1, 1)
    print(s.text, s.caret, s.anchor)

    n = Field()
    n.insert("hola")
    n.caret_at(0.5)
    print(n.caret)


main()
