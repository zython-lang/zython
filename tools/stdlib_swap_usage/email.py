import email
import email.message
import email.utils
import email.mime.text
from email import message_from_string, message_from_bytes
from email.message import EmailMessage, Message
from email.mime.text import MIMEText
from email.utils import formataddr, parseaddr, formatdate, parsedate_to_datetime, getaddresses

raw = "From: A <a@x.org>\nTo: b@y.org\nSubject: Hi\nContent-Type: text/plain; charset=utf-8\n\nbody line\n"
m = message_from_string(raw)
print(m["Subject"], m["from"], m.get_content_type(), m.get_payload(), m.is_multipart(), sorted(m.keys()))
em = EmailMessage()
em["From"] = "me@x.org"
em["To"] = "you@y.org, z@w.org"
em["Subject"] = "Test"
em.set_content("hello body")
print(em["To"], em.get_content().strip(), em.get_content_type(), len(em.as_string().splitlines()) > 4)
mt = MIMEText("txt", "plain", "utf-8")
mt["Subject"] = "S"
print(mt.get_content_charset(), mt.get_payload(decode=True), mt["Content-Transfer-Encoding"])
print(formataddr(("Bob B", "b@x.org")), parseaddr("Alice <a@b.c>"), getaddresses(["a@b.c, D <d@e.f>"]))
print(formatdate(0, usegmt=True), parsedate_to_datetime("Thu, 01 Jan 1970 00:00:00 +0000").year)
print(message_from_bytes(b"A: 1\n\nx")["A"], Message().get("x", "dflt"))
