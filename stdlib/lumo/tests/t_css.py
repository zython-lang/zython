from lumo.css_text import strip, lower, split_on, contains, index_of, substr, ends_with
from lumo.css_text import parse_float, parse_time, parse_color, parse_ease, hex_digit
from lumo.css_text import fn_args, fn_args_raw, fn_has_pct, split_args, closing_of, unquoted
from lumo.css_text import layout_name, layout_index, EZ_IN_OUT, EZ_CUBIC, LP_GAP


def main():
    print(strip("  hola  "), lower("ABCdef"))
    print(split_on("a,b,c", ","))
    print(parse_float("12.5px"), parse_float("-3"), parse_float("abc"), parse_float("+0.25"))
    print(parse_time("250ms"), parse_time("0.25s"), parse_time("7"))

    c1 = parse_color("#f80")
    c2 = parse_color("#ff8800")
    c3 = parse_color("rgba(255, 0, 0, 0.5)")
    print(c1.r, c1.g, c1.b, c1.a)
    print(c2.r == c1.r and c2.g == c1.g and c2.b == c1.b)
    print(c3.r, c3.a)
    c4 = parse_color("#11223344")
    print(c4.r, c4.g, c4.b, c4.a)
    print(parse_color("transparent").a, parse_color("white").r, parse_color("nope").r)

    print(parse_ease("ease-in-out") == EZ_IN_OUT, parse_ease("cubic-bezier(.1,.2)") == EZ_CUBIC)
    print(parse_ease("linear"), parse_ease("spring"), parse_ease("zzz"))

    print(fn_args("translate(10px, 20px)", "translate"))
    print(fn_args_raw("drop-shadow(2px 4px 6px #000)", "drop-shadow"))
    print(fn_has_pct("scale(50%)", "scale"), fn_has_pct("scale(2)", "scale"))
    print(split_args("a, f(b, c), d"))
    print(closing_of("f(a(b), c) x", 1))

    print(contains("hola mundo", "mundo"), contains("x", "yy"))
    print(index_of("hola mundo", "mundo"), index_of("hola", "zz"))
    print(substr("abcdef", 2, 4), substr("abc", -1, 99))
    print(ends_with("x.css", ".css"), ends_with("a", "abc"))
    print(hex_digit("a"), hex_digit("F"), hex_digit("z"))
    print(layout_name(LP_GAP), layout_index("gap"), layout_index("nada"))
    print(unquoted("\"Inter\""), unquoted("'x'"), unquoted("y"))


main()
