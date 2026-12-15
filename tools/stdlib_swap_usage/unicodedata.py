import unicodedata as u

print(u.name("a"), u.name("€"), u.lookup("GREEK SMALL LETTER ALPHA"))
print(u.category("a"), u.category("1"), u.category(" "), u.category("é"))
print(u.normalize("NFD", "é") == "é", u.normalize("NFC", "é") == "é")
print(u.numeric("½"), u.digit("7"), u.decimal("٣"), u.combining("́"))
print(u.east_asian_width("中"), u.bidirectional("a"), u.mirrored("("))
print(u.normalize("NFKC", "ﬁ"), u.is_normalized("NFC", "abc"))
