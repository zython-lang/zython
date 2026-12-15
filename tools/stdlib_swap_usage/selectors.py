import selectors
import socket
from selectors import DefaultSelector, EVENT_READ, EVENT_WRITE, SelectorKey

a, b = socket.socketpair()
sel = DefaultSelector()
k = sel.register(a, EVENT_READ, data="A")
print(k.fileobj is a, k.events, k.data, len(sel.get_map()), sel.get_key(a).data)
print(sel.select(timeout=0))
b.send(b"x")
ev = sel.select(timeout=1)
print([(key.data, mask) for key, mask in ev])
sel.modify(a, EVENT_READ | EVENT_WRITE, "A2")
print(sel.get_key(a).data, sel.get_key(a).events)
sel.unregister(a)
print(len(sel.get_map()), isinstance(sel, selectors.BaseSelector))
sel.close()
a.close()
b.close()
