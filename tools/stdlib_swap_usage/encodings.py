import encodings
import encodings.aliases
from encodings import normalize_encoding, search_function

print(normalize_encoding("UTF-8"), normalize_encoding("latin 1"), normalize_encoding("a-b.c"))
print(encodings.aliases.aliases["utf8"], encodings.aliases.aliases["latin1"], "ascii" in encodings.aliases.aliases.values())
ci = search_function("utf-8")
print(ci.name if ci else None, search_function("no-such-enc-zy"))
