#!/usr/bin/env python3
"""Generate src/data/unicode_names.txt: `NAME;HEX` per line.

Used for `\\N{NAME}` escapes and `unicodedata.name`/`lookup`. Names that
end in the code point itself (`CJK UNIFIED IDEOGRAPH-4E00`) are left out:
they are computed from the name.
"""
import os
import unicodedata

HEX_SUFFIXED = ("CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-",
                "TANGUT IDEOGRAPH-", "KHITAN SMALL SCRIPT CHARACTER-",
                "NUSHU CHARACTER-", "EGYPTIAN HIEROGLYPH-")

out = os.path.join(os.path.dirname(__file__), "..", "src", "data", "unicode_names.txt")
lines = []
for cp in range(0x110000):
    name = unicodedata.name(chr(cp), "")
    if not name or name.startswith(HEX_SUFFIXED):
        continue
    lines.append("%s;%X\n" % (name, cp))
# Aliases of the control characters, which have no name of their own
# (marked with `=`: `lookup` finds them, `name` does not give them).
ALIASES = ["NULL", "START OF HEADING", "START OF TEXT", "END OF TEXT",
           "END OF TRANSMISSION", "ENQUIRY", "ACKNOWLEDGE", "ALERT", "BELL",
           "BACKSPACE", "CHARACTER TABULATION", "HORIZONTAL TABULATION",
           "LINE FEED", "NEW LINE", "END OF LINE", "LINE TABULATION",
           "VERTICAL TABULATION", "FORM FEED", "CARRIAGE RETURN",
           "SHIFT OUT", "SHIFT IN", "DATA LINK ESCAPE", "END OF MEDIUM",
           "SUBSTITUTE", "ESCAPE", "FILE SEPARATOR", "GROUP SEPARATOR",
           "RECORD SEPARATOR", "UNIT SEPARATOR", "DELETE", "NEXT LINE",
           "NO BREAK HERE", "ZERO WIDTH NO-BREAK SPACE", "BYTE ORDER MARK",
           "NUL", "LF", "CR", "TAB", "ESC", "DEL", "NBSP", "SP", "BOM", "ZWNBSP"]
for name in ALIASES:
    try:
        lines.append("=%s;%X\n" % (name, ord(unicodedata.lookup(name))))
    except KeyError:
        pass
with open(out, "w") as f:
    f.write("".join(lines))
print("unicode %s: %d names" % (unicodedata.unidata_version, len(lines)))
