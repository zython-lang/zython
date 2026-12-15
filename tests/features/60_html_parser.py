from html.parser import HTMLParser
import html


class Collector(HTMLParser):
    def __init__(self):
        super().__init__()
        self.events = []

    def handle_starttag(self, tag, attrs):
        self.events.append(("start", tag, attrs))

    def handle_endtag(self, tag):
        self.events.append(("end", tag))

    def handle_startendtag(self, tag, attrs):
        self.events.append(("startend", tag, attrs))

    def handle_data(self, data):
        self.events.append(("data", data))

    def handle_comment(self, data):
        self.events.append(("comment", data))

    def handle_decl(self, decl):
        self.events.append(("decl", decl))

    def handle_pi(self, data):
        self.events.append(("pi", data))

    def handle_entityref(self, name):
        self.events.append(("entityref", name))

    def handle_charref(self, name):
        self.events.append(("charref", name))


DOC = """<!DOCTYPE html>
<html lang="en">
<head><title>Test &amp; more</title>
<meta charset="utf-8"/>
<!-- a comment -->
<script>if (a < b && c > d) { x = "</p>"; }</script>
<style>p > a { color: red }</style>
</head>
<body class='main' data-x=1 hidden>
<p>Hello, <b>world</b>! &copy; &#169; &#xA9;</p>
<a href="/x?a=1&amp;b=2">link</a><br><img src=a.png alt="">
<?php echo 1; ?>
</body></html>
"""

p = Collector()
p.feed(DOC)
p.close()
for e in p.events:
    print(e)

q = Collector()
q.convert_charrefs = False
q.feed("<p>a &amp; b &#65; &unknown; c</p>")
q.close()
print(q.events)

r = Collector()
for chunk in ["<di", "v id='z'>te", "xt</d", "iv>"]:
    r.feed(chunk)
r.close()
print(r.events)

print(p.getpos())


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            for k, v in attrs:
                if k == "href":
                    self.links.append(v)


lk = Links()
lk.feed('<a href="one">1</a> <A HREF="two">2</A> <a name=x>3</a>')
print(lk.links)

print(html.escape("<a href='x'>&</a>"), html.escape("\"'", quote=False))
print(html.unescape("&lt;p&gt; &amp;amp; &#x27; &eacute; &notanentity;"))
