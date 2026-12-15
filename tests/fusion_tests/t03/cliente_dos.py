import socket

c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
c.connect(("127.0.0.1", 47712))
for i in range(100):
    c.sendall(b"%d" % i)
    c.recv(100)
c.close()
print("cliente dos: listo")
