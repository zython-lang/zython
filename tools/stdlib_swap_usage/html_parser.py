import html.parser
from html.parser import HTMLParser

class P(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.ev = []
    def handle_starttag(self, tag, attrs):
        self.ev.append(("start", tag, attrs))
    def handle_endtag(self, tag):
        self.ev.append(("end", tag))
    def handle_data(self, data):
        self.ev.append(("data", data))
    def handle_comment(self, data):
        self.ev.append(("comment", data))
    def handle_startendtag(self, tag, attrs):
        self.ev.append(("startend", tag, attrs))
p = P()
p.feed('<div class="a b" id=x>Hi &amp; <b>bye</b><br/><!-- c --><img src="i.png" alt></div>')
p.close()
for e in p.ev:
    print(e)
print(p.getpos(), p.get_starttag_text())
q = P()
q.feed("<scr")
q.feed("ipt>x</script>")
print(q.ev)
