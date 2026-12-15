# Su cliente: le pide cosas y comprueba las respuestas.
import socket


c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
c.connect(("127.0.0.1", 47700))
print("cliente:", c.recv(1024) if False else "conectado")
N = 2000
ok = 0
for i in range(N):
    c.sendall(b"hola %d" % i)
    r = c.recv(1024)
    if r == (b"HOLA %d" % i):
        ok += 1
c.close()
print("cliente: correctas", ok, "de", N)
