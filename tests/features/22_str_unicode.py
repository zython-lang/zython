# str with full Unicode
s = "héllo wörld ñ 日本語 😀"
print(s, len(s), s.upper(), s.title())
print(s[::-1], s[1], s[-1], s[2:7])
print(ord("😀"), chr(0x1F600), "é" == "é", "\N{GREEK SMALL LETTER ALPHA}")
print(s.encode("utf-8"), len(s.encode("utf-8")), len(s.encode("utf-16")))
print("ß".upper(), "İ".lower() == "i̇", "ǅ".swapcase(), "Σ".lower())
print("日本語".center(9, "*"), "a\tb".expandtabs(4))
print("a,b;c".split(","), "  x ".strip(), "x".join("abc"), "aXbXc".split("X", 1))
print("abc".find("c"), "abcabc".rfind("b"), "abc".replace("b", "ZZ"), "abc" < "abd")
print("été".isalpha(), "٣".isdigit(), "٣".isdecimal(), " ".isspace(), "ab1".isalnum())
import unicodedata
print(unicodedata.name("é"), unicodedata.normalize("NFD", "é") == "é")
print(repr("tab\t\n'q'\"​"), ascii("é日"))
print("%s|%5s|%-5s|" % ("日", "日", "日"))
print(sorted("banana"), "ab" * 3, "x" in "xyz")
