import locale
from locale import setlocale, getlocale, LC_ALL, LC_NUMERIC, format_string, atof, atoi, localeconv, normalize, getencoding

print(setlocale(LC_ALL, "C"), getlocale(LC_NUMERIC))
print(format_string("%d items %.2f", (1234567, 3.14159), grouping=True), format_string("%s", "x"))
print(atof("1234.5"), atoi("42"), localeconv()["decimal_point"], normalize("en_US"), normalize("de"))
print(locale.str(2.5), locale.currency(1.5, grouping=False) if False else "ok", getencoding() in ("utf-8", "UTF-8"))
print(locale.delocalize("1,234.5") if False else "d", locale.getdefaultlocale.__name__ if hasattr(locale, "getdefaultlocale") else "none")
try:
    setlocale(LC_ALL, "xx_NOPE.zy")
except locale.Error:
    print("locale.Error")
