# Petición/respuesta de 64 bytes entre dos procesos por un socket TCP a la
# propia máquina: un servidor y un cliente, los dos programas normales.
# Con Zython, si los dos extremos son Zython, la conexión va por la Ruta
# Directa (docs/INVESTIGACION_BYPASS.md); ZY_RUTA_DIRECTA=0 la apaga.
import os
import socket
import time

N = 50000
MSG = b"x" * 64


def libre(desde: int) -> int:
    p = desde
    while p < desde + 100:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            s.bind(("127.0.0.1", p))
            s.close()
            return p
        except OSError:
            s.close()
            p += 1
    return desde


def recv_exact(c, n: int) -> bytes:
    got = b""
    while len(got) < n:
        part = c.recv(n - len(got))
        if len(part) == 0:
            return got
        got += part
    return got


def main():
    puerto = libre(47300)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", puerto))
    srv.listen(1)
    pid = os.fork()
    if pid == 0:
        conn, addr = srv.accept()
        for i in range(N):
            m = recv_exact(conn, 64)
            conn.sendall(m)
        conn.close()
        os._exit(0)
    cli = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    cli.connect(("127.0.0.1", puerto))
    t0 = time.perf_counter()
    total = 0
    for i in range(N):
        cli.sendall(MSG)
        r = recv_exact(cli, 64)
        total += len(r)
    t1 = time.perf_counter()
    cli.close()
    os.waitpid(pid, 0)
    srv.close()
    print(total)
    us = (t1 - t0) / N * 1e6
    print("ida y vuelta:", round(us, 2), "us")


main()
