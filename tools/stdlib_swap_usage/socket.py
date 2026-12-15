import socket

print(repr(socket.AF_INET), repr(socket.SOCK_DGRAM), socket.AF_INET == 2, isinstance(socket.SOCK_STREAM, int))

# TCP: a server and a client on the loopback.
srv = socket.create_server(("127.0.0.1", 0))
host, port = srv.getsockname()
print(host, port > 0, srv.family.name, srv.type.name, srv.gettimeout())
cli = socket.create_connection((host, port), timeout=5)
conn, addr = srv.accept()
print(addr[0], cli.getpeername() == (host, port), conn.getsockname() == (host, port))
cli.sendall(b"hello world")
buf = bytearray(5)
print(conn.recv_into(buf), buf, conn.recv(100))
conn.sendall(b"line 1\nline 2\n")
f = cli.makefile("rb")
print(f.readline(), f.readline())
f.close()
cli.shutdown(socket.SHUT_WR)
print(conn.recv(10))
conn.settimeout(0.1)
print(conn.gettimeout(), conn.getblocking())
d = conn.dup()
print(d.fileno() != conn.fileno(), d.family == conn.family)
d.close()
conn.setblocking(False)
try:
    conn.recv(10)
except BlockingIOError:
    print("BlockingIOError")
with cli, conn, srv:
    pass
print(cli.fileno(), conn.fileno(), srv.fileno())

# Options.
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
print(s.getsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR) != 0, s.getsockopt(socket.SOL_SOCKET, socket.SO_TYPE))
s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
print(s.getsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY) != 0)
print(s.connect_ex(("127.0.0.1", 1)))
s.close()

# UDP.
u1 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
u1.bind(("127.0.0.1", 0))
u2 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
u2.sendto(b"datagram", u1.getsockname())
data, frm = u1.recvfrom(100)
print(data, frm == u2.getsockname())
u1.close(); u2.close()

# AF_UNIX pair.
a, b = socket.socketpair()
a.sendall(b"pair")
print(b.recv(4), a.family.name)
a.close(); b.close()

# Names and addresses.
print(socket.gethostbyname("localhost"), len(socket.gethostname()) > 0)
print(socket.getaddrinfo("127.0.0.1", 80, socket.AF_INET, socket.SOCK_STREAM))
print(socket.getnameinfo(("127.0.0.1", 80), socket.NI_NUMERICHOST | socket.NI_NUMERICSERV))
print(socket.getservbyname("http", "tcp"), socket.gethostbyaddr("127.0.0.1")[2])
print(socket.getfqdn("127.0.0.1") != "")
print(socket.inet_aton("127.1"), socket.inet_ntoa(b"\x0a\x00\x00\x01"))
print(socket.inet_pton(socket.AF_INET6, "::1"), socket.inet_ntop(socket.AF_INET6, b"\x20\x01\x0d\xb8" + bytes(10) + b"\x00\x01"))
print(socket.htons(1), socket.ntohs(256), socket.htonl(1), socket.ntohl(1))
try:
    socket.getaddrinfo("no-such-host.invalid", 80)
except socket.gaierror as e:
    print("gaierror", e.errno)
try:
    socket.create_connection(("127.0.0.1", 1), timeout=2)
except ConnectionRefusedError as e:
    print("ConnectionRefusedError", e.errno)
try:
    socket.inet_aton("1.2.3.4.5")
except OSError as e:
    print("OSError", e)
print(socket.timeout is TimeoutError, issubclass(socket.gaierror, OSError), socket.error is OSError)
