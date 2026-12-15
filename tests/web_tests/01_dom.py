import web


def test_done() -> None:
    "js: test_done"
    return None


def test_echo(s: str) -> str:
    "js: test_echo"
    return "eco:" + s


def main():
    print("valor:", web.get_value("inp"))
    print("numero:", web.input_number("num") + 0.5)
    print("check:", web.get_checked("chk"))
    web.set_checked("chk", False)
    print("check2:", web.get_checked("chk"))
    print("texto:", web.get_text("d"))
    web.set_text("d", "ñandú 🐍")
    print("texto2:", web.get_text("d"))
    web.set_attr("d", "data-x", "42")
    print("attr:", web.get_attr("d", "data-x"))
    web.add_class("d", "rojo")
    print("clase:", web.has_class("d", "rojo"), web.has_class("d", "azul"))
    web.create("d", "span", "s1")
    print("existe:", web.has("s1"), web.has("nada"))
    web.remove("s1")
    print("existe2:", web.has("s1"))
    web.set_value("inp", "otro")
    v = web.get_value("inp")
    print("valor2:", v.upper(), len(v))
    print("eco:", test_echo("zython"))
    print("js:", web.eval_js("return 6 * 7"))
    web.storage_set("k", "valor guardado")
    print("storage:", web.storage_get("k"), web.storage_has("k"), web.storage_get("no", "def"))
    web.storage_remove("k")
    print("storage2:", web.storage_has("k"))
    print("ventana:", web.window_width() > 0.0)
    r = web.rect("d")
    print("rect:", r[2] > 0.0)
    web.set_prop("inp", "placeholder", "escribe")
    print("prop:", web.get_prop("inp", "placeholder"), web.get_prop_num("num", "value"))
    web.set_prop_num("inp", "maxLength", 7.0)
    print("prop num:", web.get_prop_num("inp", "maxLength"))
    print("scroll:", web.scroll_y(), "mandos:", web.gamepad_count())
    total = 0
    for i in range(1000):
        total += len(web.get_value("inp"))
    print("total:", total)
    test_done()


main()
