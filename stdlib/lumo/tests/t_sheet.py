"""Test of CSS declarations and the style sheet: what turns a property's text
into numbers, and what extracts rules and keyframes."""

import lumo.css_decl as css_decl
import lumo.css_sheet as cs
from lumo.css_fx import FxProps, Trans, Anim
from lumo.css_text import CH_COUNT, CH_TRANSFORM, CH_OPACITY


def show(p):
    print(round(p.tx, 3), round(p.ty, 3), p.tx_pct, p.ty_pct,
          round(p.sx, 3), round(p.sy, 3), round(p.rot, 3),
          round(p.rot_x, 3), round(p.rot_y, 3), round(p.tz, 3),
          round(p.persp, 3))


def main():
    p = FxProps()
    css_decl.parse_transform("translateX(10px) translateY(-4px) rotate(45deg)", p)
    show(p)
    p = FxProps()
    css_decl.parse_transform("translate(50%, 20%) scale(2)", p)
    show(p)
    p = FxProps()
    css_decl.parse_transform("translate3d(1px,2px,3px) perspective(500px) rotateX(10deg)", p)
    show(p)

    p = FxProps()
    css_decl.parse_shadow("2px 4px 6px #112233", p)
    print(p.sh_dx, p.sh_dy, p.sh_blur, p.sh_spread, p.sh_col.r, p.sh_col.g,
          p.sh_col.b, p.sh_col.a, p.sh_inset)
    p = FxProps()
    css_decl.parse_shadow("inset 0 0 12px 3px rgb(10, 20, 30)", p)
    print(p.sh_dx, p.sh_dy, p.sh_blur, p.sh_spread, p.sh_col.r, p.sh_col.g,
          p.sh_col.b, p.sh_inset)
    p = FxProps()
    css_decl.parse_shadow("none", p)
    print(p.sh_col.a, p.has_shadow)

    p = FxProps()
    css_decl.parse_clip_path("inset(10% 20%)", p)
    print(p.clip_kind, p.clip_a, p.clip_b, p.clip_c, p.clip_d)
    p = FxProps()
    css_decl.parse_clip_path("circle(40% at 30% 70%)", p)
    print(p.clip_kind, p.clip_a, p.clip_b, p.clip_c)
    p = FxProps()
    css_decl.parse_clip_path("polygon(0% 0%, 100% 0%, 50% 100%)", p)
    print(p.clip_kind, p.clip_n, p.clip_pts[0], p.clip_pts[3], p.clip_pts[5])

    p = FxProps()
    css_decl.parse_outline("3px solid #5b8cff", p)
    print(p.out_w, p.out_col.r, p.out_col.g, p.out_col.b)
    p = FxProps()
    css_decl.parse_outline("none", p)
    print(p.out_w, p.out_col.a)

    p = FxProps()
    css_decl.parse_text_shadow("1px 2px 3px #000", p)
    print(p.ts_dx, p.ts_dy, p.ts_blur, p.ts_col.r, p.has_textshadow)

    trans = []
    for _ in range(CH_COUNT):
        trans.append(Trans())
    css_decl.parse_transition("transform 1s ease-out, opacity .3s linear 100ms",
                              trans)
    print(round(trans[CH_TRANSFORM].ms, 3), trans[CH_TRANSFORM].ease,
          round(trans[CH_OPACITY].ms, 3), round(trans[CH_OPACITY].delay, 3))

    print(css_decl.color_de_borde("1px solid #334455").r,
          css_decl.color_de_borde("1px solid #334455").b)

    # apply_decl over a batch of declarations
    p = FxProps()
    an = Anim()
    tr = []
    for _ in range(CH_COUNT):
        tr.append(Trans())
    for nm, val in [("opacity", ".5"), ("color", "#ff0000"),
                    ("background-color", "#00ff00"), ("mix-blend-mode", "screen"),
                    ("transform-origin", "left top"), ("outline-offset", "4px"),
                    ("filter", "blur(3px) brightness(120%) grayscale(0.25)"),
                    ("backdrop-filter", "blur(8px)"),
                    ("animation", "pop 1.2s steps(3) infinite reverse"),
                    ("margin-left", "12px"), ("no-existe", "1")]:
        print(nm, css_decl.apply_decl(nm, val, p, tr, an))
    print(round(p.opacity, 3), p.col_text.r, p.col_bg.g, p.blend,
          p.origin_x, p.origin_y, p.out_off, round(p.blur, 3),
          round(p.bright, 3), round(p.sat, 3), round(p.backdrop, 3))
    print(an.name, round(an.ms, 3), an.ease, an.steps, an.loop, an.reverse)

    # a whole style sheet
    ss = cs.StyleSheet()
    ss.parse("""
      /* un comentario */
      .card { transform: scale(1); transition: transform .4s ease; }
      .card:hover { transform: scale(1.08); }
      .card::after { opacity: .5; }
      a:focus { outline: 2px solid #fff; }
      @keyframes pop { from { opacity: 0; } 50% { opacity: .5; } to { opacity: 1; } }
    """)
    print(len(ss.rules))
    for r in ss.rules:
        print(r.selector, r.state, r.pseudo, round(r.props.sx, 3),
              round(r.props.opacity, 3))
    print(len(ss.keyframes), ss.keyframes[0].name,
          len(ss.keyframes[0].frames), ss.find_keyframes("pop"),
          ss.find_keyframes("nada"))
    for f in ss.keyframes[0].frames:
        print(round(f.at, 3), round(f.props.opacity, 3))

    # units and arithmetic
    for u in ["px", "vw", "vh", "vmin", "vmax", "rem", "pt", "pc", "in", "cm",
              "mm", "zz"]:
        print(u, round(cs.unit_to_px(10.0, u, 800.0, 600.0, 16.0), 4))
    for e in ["10px + 2 * 5px", "(1px + 2px) * 3", "4vw", "100% - 2px",
              "10px / 4", "2rem", "raro(3)"]:
        v, ok = cs.eval_expr(e, 800.0, 600.0, 16.0)
        print(e, round(v, 4), ok)

    print(cs.resolve_css_math(
        "h1{font-size:clamp(16px,4vw,32px);width:calc(10px + 2 * 5px);"
        "height:min(20px,5px);top:max(1px,9px);left:calc(50% - 10px);}",
        800.0, 600.0))
    print(cs.resolve_css_vars(
        ":root{--a:#111;--b:2px;}"
        ".card{--a:#222;}"
        ".card .tag{color:var(--a);border:var(--b) solid var(--a);}"
        ".x{color:var(--nope,#333);}"))
    print(cs.parse_font_faces(
        "@font-face{font-family:'I';src:url(i.ttf);}"
        "@font-face{font-family:'I';src:url(ib.ttf);font-weight:bold;}"
        "@font-face{font-family:'I';src:url(ii.ttf);font-style:italic;}"
        "@font-face{font-family:'J';src:url(j.woff);}"))
    print(cs.is_global_scope(":root"), cs.is_global_scope(".card"))
    print(cs.scope_covers(".card", ".card .tag"), cs.scope_covers(".card", ".c"),
          cs.scope_covers(":root", ".x"), cs.scope_covers(".card", ".cardx"))
    print(cs.matching_brace("a{b{c}}", 1), cs.strip_comments("a/*x*/b/*y*/c"))


main()
