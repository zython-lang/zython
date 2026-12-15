# Un servicio con dos clientes a la vez (dos conexiones).
import socket

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(("127.0.0.1", 47712))
srv.listen(2)
a, _ = srv.accept()
b, _ = srv.accept()
total = 0
vivos = 2
while vivos > 0:
    vivos = 0
    for c in [a, b]:
        d = c.recv(100)
        if len(d) > 0:
            vivos += 1
            total += int(d)
            c.sendall(b"ok")
print("servicio: suma", total)
