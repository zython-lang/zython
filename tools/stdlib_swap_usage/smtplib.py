import smtplib
from smtplib import SMTP, SMTPException, SMTPServerDisconnected, quoteaddr, quotedata

print(quoteaddr("Bob <b@x.org>"), quoteaddr("plain@x.org"), quotedata("a\n.b\r\n"))
print(smtplib.SMTP_PORT, smtplib.SMTP_SSL_PORT, issubclass(SMTPServerDisconnected, SMTPException))
s = SMTP()
try:
    s.sendmail("a@x", ["b@y"], "msg")
except SMTPServerDisconnected as e:
    print("SMTPServerDisconnected", e)
print(smtplib.CRLF.encode(), smtplib.bCRLF, smtplib.LMTP_PORT)
e = smtplib.SMTPResponseException(550, b"nope")
print(e.smtp_code, e.smtp_error, str(e))
