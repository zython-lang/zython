import _markupbase
from _markupbase import ParserBase

class P(ParserBase):
    def error(self, message):
        raise ValueError(message)
    def unknown_decl(self, data):
        self.seen = data
    def handle_comment(self, data):
        self.comment = data
    def handle_decl(self, data):
        self.decl = data
p = P()
p.reset()
print(p.getpos(), p.lineno, p.offset)
p.rawdata = "ab\ncd"
print(p.updatepos(0, 5), p.getpos())
p.rawdata = "<![CDATA[ x ]]>"
print(p.parse_marked_section(0), p.seen)
p.rawdata = "<!-- hi --> tail"
print(p.parse_comment(0), p.comment)
p.rawdata = "<!DOCTYPE html>"
print(p.parse_declaration(0), p.decl)
