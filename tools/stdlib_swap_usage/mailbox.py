import mailbox
import os
import tempfile
from mailbox import mbox, Maildir, MaildirMessage, mboxMessage

d = tempfile.mkdtemp()
p = os.path.join(d, "box")
b = mbox(p)
k1 = b.add("From: a@x\nSubject: one\n\nfirst\n")
k2 = b.add(mboxMessage("From: b@x\nSubject: two\n\nsecond\n"))
b.flush()
print(len(b), sorted(b.keys()), b[k1]["Subject"], b.get_string(k2).splitlines()[-1])
print([m["Subject"] for m in b], k1 in b)
b.remove(k1)
b.close()
b2 = mbox(p)
print(len(b2), list(b2.values())[0]["Subject"])
b2.close()
md = Maildir(os.path.join(d, "md"), create=True)
key = md.add(MaildirMessage("Subject: m\n\nbody\n"))
print(len(md), md[key]["Subject"], md.get_folder if False else "ok", md[key].get_subdir())
md.close()
