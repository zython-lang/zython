# Un servicio: responde en mayúsculas a cada petición.
import socket

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(("127.0.0.1", 47700))
srv.listen(1)
conn, addr = srv.accept()
atendidas = 0
while True:
    d = conn.recv(1024)
    if len(d) == 0:
        break
    conn.sendall(d.upper())
    atendidas += 1
conn.close()
srv.close()
print("servicio: atendidas", atendidas)
