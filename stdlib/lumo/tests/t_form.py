from lumo.form import Form, Control, OPT_SEP, atoi_, form_css
from lumo.form import KIND_CHECK, KIND_RADIO, KIND_CHOICE
from lumo.form import K_ENTER_, K_UP_, K_DOWN_, K_ESC_, K_SPACE_


def main():
    f = Form()
    f.add_check("terms", False)
    f.add_choice("plan", ["Free", "Pro", "Team"], 1)
    f.add_radio("size", "s", True)
    f.add_radio("size", "m", False)

    print(f.checked("terms"), f.value("plan"), f.chosen("size"), f.index_of("plan"))
    print(f.find("plan"), f.find("nada"))

    print(f.click("terms"), f.checked("terms"))
    print(f.click("plan"), f.items[1].open)
    print(f.click("plan" + OPT_SEP + "2"), f.value("plan"), f.items[1].open)
    print(f.click("m"), f.chosen("size"))
    print(f.click("desconocido"))

    # index out of range: clamped, never out of bounds
    f.click("plan")
    f.click("plan" + OPT_SEP + "99")
    print(f.value("plan"), f.index_of("plan"))
    f.click("plan")
    f.click("plan" + OPT_SEP + "0")
    print(f.value("plan"))

    # teclado
    f.click("plan")
    print(f.key("plan", K_DOWN_, ""), f.items[1].hot)
    print(f.key("plan", K_UP_, ""), f.items[1].hot)
    print(f.key("plan", K_UP_, ""), f.items[1].hot)
    print(f.key("plan", K_ENTER_, ""), f.value("plan"), f.items[1].open)
    print(f.key("terms", 0, " "), f.checked("terms"))
    print(f.key("nada", 0, " "))

    f.click("plan")
    print(f.key("plan", K_ESC_, ""), f.items[1].open)

    f.set_checked("terms", True)
    print(f.checked("terms"))
    f.select("plan", 0)
    print(f.value("plan"))
    f.select("plan", 99)
    print(f.value("plan"))

    print(f.check("terms", "I accept the <terms>"))
    print(f.radio("s", "Small"))
    f.close_all()
    print(f.choice("plan"))
    f.click("plan")
    print(f.choice("plan"))
    print(f.check("nada", "x"), f.radio("nada", "x"), f.choice("nada"))

    print(atoi_("42"), atoi_("7x"), atoi_("x"), atoi_(""))
    print(len(form_css()) > 100)

    c = Control("z", KIND_CHECK)
    print(c.id, c.kind, c.on, c.index, c.open, c.hot, len(c.options))


main()
