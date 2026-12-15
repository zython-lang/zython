"""Test of the animation engine without a document: the curves, the channels
and keyframe sampling."""

import lumo.anim as anim
from lumo.css_fx import FxProps, Anim
from lumo.css_text import EZ_LINEAR, EZ_CUBIC, EZ_STEPS, EZ_SPRING
from lumo.style import Color


def main():
    for k in range(9):
        row = []
        for x in [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0, 1.5, -0.5]:
            row.append(round(anim.ease(k, x), 6))
        print(k, row)

    print([round(anim.bezier_x(t, 0.25, 0.75), 6) for t in [0.0, 0.5, 1.0]])
    print([round(anim.bezier_y(t, 0.1, 1.0), 6) for t in [0.0, 0.5, 1.0]])
    for p in [[0.25, 0.1, 0.25, 1.0], [0.42, 0.0, 0.58, 1.0], [0.0, 0.0, 1.0, 1.0]]:
        row = []
        for x in [0.0, 0.2, 0.4, 0.6, 0.8, 1.0]:
            row.append(round(anim.ease_cubic(x, p[0], p[1], p[2], p[3]), 6))
        print(row)

    an = Anim()
    an.ease = EZ_STEPS
    an.steps = 4
    print([round(anim.ease_de(an, x), 6) for x in [0.0, 0.2, 0.5, 0.9, 1.0]])
    an.ease = EZ_CUBIC
    print([round(anim.ease_de(an, x), 6) for x in [0.0, 0.5, 1.0]])
    an.ease = EZ_SPRING
    print([round(anim.ease_de(an, x), 6) for x in [0.0, 0.5, 1.0]])

    c = anim.Channel()
    print(round(c.advance(50.0), 6))
    c.active_ = True
    c.dur = 200.0
    c.delay = 50.0
    print([round(c.advance(t), 6) for t in [0.0, 50.0, 100.0, 150.0, 250.0, 400.0]])
    c.ease = EZ_STEPS
    c.steps = 5
    print([round(c.advance(t), 6) for t in [60.0, 100.0, 200.0, 249.0]])

    a = FxProps()
    b = FxProps()
    print(anim.almost(1.0, 1.0004), anim.almost(1.0, 1.01))
    print(anim.same_color(Color(1, 2, 3, 4), Color(1, 2, 3, 4)),
          anim.same_color(Color(1, 2, 3, 4), Color(1, 2, 3, 5)))
    print(anim.same_transform(a, b), anim.same_shadow(a, b),
          anim.same_text_shadow(a, b), anim.almost_equal(a, b))
    b.sx = 2.0
    print(anim.same_transform(a, b), anim.almost_equal(a, b))

    st = anim.ElemState(3, "x", [])
    print(st.el, st.key_, st.ready, len(st.channels))

    # keyframe sampling over a real style sheet
    A = anim.Animator()
    A.load("@keyframes pop { from { opacity: 0; transform: scale(.5); } "
           "50% { opacity: .5; } to { opacity: 1; transform: scale(1); } }")
    kf = A.sheet.find_keyframes("pop")
    print(kf, len(A.sheet.keyframes[0].frames))
    an2 = Anim()
    an2.ease = EZ_LINEAR
    for t in [0.0, 0.25, 0.5, 0.75, 1.0]:
        p = A.sample_keyframes(kf, t, an2)
        print(round(t, 3), round(p.opacity, 6), round(p.sx, 6))

    print(A.clock, A.focused, A.layout_dirty, len(A.states),
          len(A.sheet.rules))


main()
