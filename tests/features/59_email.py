import email
import email.utils
import email.policy
import email.charset
import email.encoders
from email import message_from_string, message_from_bytes
from email.message import Message, EmailMessage
from email.parser import Parser, HeaderParser, BytesParser
from email.feedparser import FeedParser
from email.generator import Generator, BytesGenerator
from email.header import Header, decode_header, make_header
from email.headerregistry import Address, Group
from email.mime.text import MIMEText
from email.mime.multipart import MIMEMultipart
from email.mime.application import MIMEApplication
from email.mime.base import MIMEBase
from email.utils import parseaddr, formataddr, getaddresses, parsedate_tz, parsedate_to_datetime, format_datetime, formatdate, quote, unquote

def err(e):
    print(type(e).__name__, "|", e)

# --- building a simple message
m = EmailMessage()
m["Subject"] = "Hello"
m["From"] = "Alice <alice@example.com>"
m["To"] = "bob@example.com, Carol <carol@example.org>"
m.set_content("Plain body\nsecond line\n")
print(m["subject"], "|", m["From"], "|", m.get_content_type(), m.get_content_charset())
print(m.keys(), "To" in m, "X-Nope" in m, m["X-Nope"], len(m))
print(m.as_string())
print([(a.display_name, a.username, a.domain, a.addr_spec) for a in m["To"].addresses])
print(m.get_content(), m.is_multipart(), m.get_content_maintype(), m.get_content_subtype())

# --- header API
m.add_header("X-Tag", "one")
m.add_header("X-Tag", "two", foo="bar baz")
print(m.get_all("X-Tag"), m.get_all("X-None", "dflt"))
m.replace_header("X-Tag", "uno")
print(m.items()[-2:])
del m["X-Tag"]
print("X-Tag" in m, m.get("X-Tag", "gone"))
try:
    m["Subject"] = "again"
except ValueError as e:
    err(e)
try:
    m["Bad"] = "line1\nline2"
except ValueError as e:
    err(e)

# --- multipart with attachment, alternative and serialisation
msg = EmailMessage(policy=email.policy.SMTP)
msg["Subject"] = "Report"
msg["To"] = Address("Zoë Ñu", "zoe", "example.com")
msg.set_content("text version")
msg.add_alternative("<p>html version</p>", subtype="html")
msg.add_attachment(b"\x00\x01\x02binary" * 20, maintype="application", subtype="octet-stream", filename="data.bin")
msg.add_attachment("a,b\n1,2\n", subtype="csv", filename="t.csv")
raw = msg.as_string().replace("\r\n", "\n")
import re
raw = re.sub(r'boundary="[^"]+"', 'boundary="B"', raw)
raw = re.sub(r'(?m)^--=+[0-9]+==', '--B', raw)
print(raw)
print(msg.is_multipart(), msg.get_content_type(), [p.get_content_type() for p in msg.walk()])
print([p.get_filename() for p in msg.iter_attachments()], len(list(msg.iter_parts())))
body = msg.get_body(preferencelist=("html", "plain"))
print(body.get_content_type(), body.get_content().strip(), msg.get_body().get_content_type())
att = list(msg.iter_attachments())[0]
print(att.get_content_type(), att.get_content_disposition(), len(att.get_content()), att.get_payload()[:20])

# --- parsing
SRC = (
    "From: sender@example.com\n"
    "To: a@x.com,\n b@y.org\n"
    "Subject: A long\n subject line\n"
    "Content-Type: multipart/mixed; boundary=XYZ\n"
    "MIME-Version: 1.0\n"
    "\n"
    "preamble text\n"
    "--XYZ\n"
    "Content-Type: text/plain; charset=us-ascii\n"
    "\n"
    "First part\n"
    "From here on\n"
    "--XYZ\n"
    "Content-Type: application/octet-stream; name=\"f.bin\"\n"
    "Content-Transfer-Encoding: base64\n"
    "Content-Disposition: attachment; filename=\"f.bin\"\n"
    "\n"
    "SGVsbG8gV29ybGQ=\n"
    "--XYZ--\n"
    "epilogue\n"
)
p = message_from_string(SRC)
print(type(p).__name__, p.is_multipart(), p.get_boundary(), repr(p.preamble), repr(p.epilogue), p.defects)
print(p["Subject"], "|", p["To"])
parts = p.get_payload()
print(len(parts), [q.get_content_type() for q in parts])
print(repr(parts[0].get_payload()), parts[1].get_payload(decode=True), parts[1].get_filename())
print(parts[0].get_param("charset"), parts[1].get_params(), parts[1].get_param("name"))
print(parts[0].get_charset(), p.get_default_type(), p.get_content_charset("none"))
print(str(p) == SRC, p.as_string(unixfrom=False) == SRC)
print([x.get_content_type() for x in p.walk()])
c = Parser().parsestr("Subject: x\n\nbody\n", headersonly=True)
print(c["Subject"], repr(c.get_payload()))
h = HeaderParser().parsestr("A: 1\nB: 2\n\nignored\n")
print(h.keys(), repr(h.get_payload()))
bm = BytesParser().parsebytes(b"Subject: caf\xc3\xa9\nContent-Type: text/plain\n\nbytes body\n")
print(bm["Content-Type"], bm.get_payload(), bm.as_bytes())
bm2 = message_from_bytes(b"Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: 8bit\n\ncaf\xc3\xa9\n")
print(bm2.get_payload(decode=True), bm2.get_payload(decode=True).decode("utf-8"), bm2.as_bytes())
fp = FeedParser()
fp.feed("Subject: fed\n")
fp.feed("X: y\n\nbo")
fp.feed("dy")
fm = fp.close()
print(fm["Subject"], fm["X"], repr(fm.get_payload()))
bad = message_from_string("Content-Type: multipart/mixed\n\nxx\n")
print([type(d).__name__ for d in bad.defects])

# --- Message API and quoted-printable / base64 payloads
q = message_from_string("Content-Type: text/plain; charset=iso-8859-1\nContent-Transfer-Encoding: quoted-printable\n\ncaf=E9 =3D ok\n")
print(q.get_payload(decode=True), q.get_payload(decode=True).decode("latin-1"))
n = Message()
n["Content-Type"] = "text/html"
n.set_payload("<b>x</b>")
n.set_param("charset", "utf-8")
n.set_type("text/plain")
print(n.as_string(), n.get_params(), n.get_content_type())
n.del_param("charset")
n.set_boundary("zzz") if n.is_multipart() else None
print(n.get_content_type(), n.get_params())
mm = MIMEMultipart("alternative")
mm["Subject"] = "mime"
mm.attach(MIMEText("plain", "plain"))
mm.attach(MIMEText("<i>h</i>", "html", "utf-8"))
mm.set_boundary("BB")
print(mm.as_string())
print(MIMEText("héllo", "plain", "utf-8").as_string())
ap = MIMEApplication(b"\xff\xfe\x00data", Name="x.dat")
print(ap.as_string())
print(ap.get_payload(decode=True), ap.get_param("Name"))
try:
    MIMEText("x").attach(MIMEText("y"))
except Exception as e:
    err(e)

# --- generator options
g = Message()
g["Subject"] = "From test"
g.set_payload("From the start\nbody\n")
import io
s = io.StringIO()
Generator(s, mangle_from_=True).flatten(g)
print(repr(s.getvalue()))
s2 = io.StringIO()
Generator(s2, mangle_from_=False, maxheaderlen=20).flatten(g)
print(repr(s2.getvalue()))
g["X-Long"] = "word " * 30
print(g.as_string(maxheaderlen=40))
print(bytes(g)[:40], str(g)[:20])

# --- utils
print(parseaddr("Foo Bar <foo@x.com>"), parseaddr("plain@x.com"), parseaddr("<a@b.c> (comment)"), parseaddr(""))
print(formataddr(("A B", "a@b.c")), formataddr(("", "a@b.c")), formataddr(("Dr. X, Jr.", "x@y.z")), formataddr(("Zoë", "z@y.z")))
print(getaddresses(["a@b.c, Foo <f@x.org>", "Bar <b@y.org>"]))
print(parsedate_tz("Mon, 20 Nov 1995 19:12:08 -0500"), email.utils.parsedate("Tue, 1 Jan 2002 10:00:00 GMT"))
dt = parsedate_to_datetime("Mon, 20 Nov 1995 19:12:08 -0500")
print(dt, format_datetime(dt), email.utils.mktime_tz(parsedate_tz("Mon, 20 Nov 1995 19:12:08 -0500")))
print(formatdate(0), formatdate(1700000000, usegmt=True), formatdate(1700000000, localtime=False))
print(quote('a"b\\c'), unquote('"a\\"b"'), email.utils.unquote("<x@y>"))
print(email.utils.collapse_rfc2231_value(("utf-8", "", "caf%C3%A9")), email.utils.decode_rfc2231("utf-8''caf%C3%A9"), email.utils.encode_rfc2231("café", "utf-8"))
print(email.utils.make_msgid(domain="example.com").endswith("@example.com>"), email.utils.make_msgid().startswith("<"))

# --- RFC 2047 headers
print(decode_header("=?utf-8?q?caf=C3=A9?= au lait"), decode_header("plain"))
print(str(make_header(decode_header("=?iso-8859-1?q?Andr=E9?= <a@b.c>"))))
print(str(make_header([(b"caf\xc3\xa9", "utf-8"), (b" ok", None)])))
print(Header("café", "utf-8").encode(), Header("héllo wörld", "iso-8859-1").encode(), Header("ascii only").encode())
print(Header("x" * 90 + " " + "y" * 20, header_name="Subject").encode().replace("\n", "|"))
hm = EmailMessage()
hm["Subject"] = "Ünïcode subject ✓"
hm["To"] = "José <jose@example.com>"
print(hm.as_string(), hm["Subject"], hm["To"].addresses[0].display_name)
rm = message_from_string("Subject: =?utf-8?b?w6lsw6l2ZQ==?=\nFrom: =?utf-8?q?Andr=C3=A9?= <a@b.c>\n\n", policy=email.policy.default)
print(rm["Subject"], "|", rm["From"], "|", rm["From"].addresses[0].display_name, type(rm).__name__)

# --- policies
print(email.policy.default.linesep == "\n", email.policy.SMTP.linesep == "\r\n", email.policy.compat32.mangle_from_, email.policy.default.max_line_length)
pp = email.policy.default.clone(linesep="\r\n", max_line_length=40)
print(pp.linesep == "\r\n", pp.max_line_length, email.policy.default.max_line_length, email.policy.HTTP.max_line_length)
try:
    email.policy.default.clone(bogus=1)
except TypeError as e:
    err(e)
cm = message_from_string("Subject: " + "w " * 50 + "\n\nx\n")
print(len(cm.as_string(policy=email.policy.compat32.clone(max_line_length=30)).splitlines()))
sm = email.policy.strict
try:
    message_from_string("Content-Type: multipart/mixed\n\nxx\n", policy=sm)
except Exception as e:
    print(type(e).__name__)

# --- addresses and groups
a = Address("Ann", addr_spec="ann@x.org")
print(a, repr(a), a.addr_spec, Address(username="u", domain="d.org"), Address("A, B", "ab", "c.d"))
print(Group("team", [a, Address("", "bob", "x.org")]), Group(None, [a]))
am = EmailMessage()
am["To"] = (a, Address("Bob", "bob", "x.org"))
am["Cc"] = "undisclosed: ;, x@y.z"
print(am["To"], "|", [str(x) for x in am["To"].addresses], "|", len(am["Cc"].groups))

# --- Message subclass as used by http.client
class MyMsg(Message):
    def matching(self, name):
        return [k for k, v in self._headers if k.lower() == name.lower()]
sm = Parser(_class=MyMsg).parsestr("Set-Cookie: a=1\nset-cookie: b=2\nX: y\n\n")
print(type(sm).__name__, sm.matching("Set-Cookie"), sm.get_all("set-cookie"), sm["x"])
print(email.charset.Charset("utf-8").body_encoding, email.charset.Charset("iso-8859-1").get_body_encoding(), email.charset.Charset("us-ascii").get_output_charset())
