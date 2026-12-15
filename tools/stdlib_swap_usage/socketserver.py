import socketserver
import threading
import socket
from socketserver import TCPServer, ThreadingTCPServer, BaseRequestHandler, StreamRequestHandler

class H(StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline().strip()
        self.wfile.write(b"echo:" + line + b"\n")
srv = TCPServer(("127.0.0.1", 0), H)
port = srv.server_address[1]
t = threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.05})
t.start()
c = socket.create_connection(("127.0.0.1", port))
c.sendall(b"ping\n")
print(c.makefile().readline().strip())
c.close()
srv.shutdown()
srv.server_close()
t.join()
print(issubclass(ThreadingTCPServer, TCPServer), BaseRequestHandler.__name__, srv.allow_reuse_address)
