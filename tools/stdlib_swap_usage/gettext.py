import gettext
from gettext import NullTranslations, GNUTranslations, gettext as g, ngettext, translation, c2py

print(g("hello"), ngettext("one", "many", 1), ngettext("one", "many", 3))
nt = NullTranslations()
print(nt.gettext("x"), nt.ngettext("a", "b", 2), nt.pgettext("ctx", "m"), nt.info(), nt.charset())
plural = c2py("n != 1")
print(plural(0), plural(1), plural(5), c2py("(n%10==1 && n%100!=11 ? 0 : 1)")(21))
try:
    translation("zy_nosuch", localedir="/nonexistent")
except OSError as e:
    print("OSError", type(e).__name__)
print(translation("zy_nosuch", localedir="/nonexistent", fallback=True).gettext("fb"))
gettext.textdomain("zy")
print(gettext.textdomain(), gettext.dgettext("zy", "z"))
