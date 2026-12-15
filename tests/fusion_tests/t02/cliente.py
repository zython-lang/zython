import socket

c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
c.connect(("127.0.0.1", 47711))
for i in range(3):
    c.sendall(b"x")
    print("cliente: eco", len(c.recv(100)))
c.sendall(b"y")
r = c.recv(100)
print("cliente: tras la caída del servidor recv da", len(r), "bytes")
c.close()
