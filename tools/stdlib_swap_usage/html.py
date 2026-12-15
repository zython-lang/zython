import html
import html.entities
from html import escape, unescape

print(escape("<a href=\"x\">T&C's</a>"), escape("<&>'\"", quote=False))
print(unescape("&lt;p&gt; &amp; &#65;&#x42; &eacute; &notanentity; &copy"))
print(html.entities.name2codepoint["amp"], html.entities.codepoint2name[60], html.entities.html5["lt;"], "gt" in html.entities.entitydefs)
print(unescape("&#0;&#128;&#xD800;&#1114112;") == "�€��")
