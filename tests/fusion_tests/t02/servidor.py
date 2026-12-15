# El servidor falla a mitad de la conversación (una excepción sin capturar):
# su compartimento termina y el cliente ve el fin del flujo, como si hubiera
# muerto un proceso.
import socket

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(("127.0.0.1", 47711))
srv.listen(1)
conn, addr = srv.accept()
for i in range(3):
    d = conn.recv(100)
    conn.sendall(d)
datos = [1, 2, 3]
print("servidor: a punto de fallar")
print(datos[10])
