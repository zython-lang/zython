import json, subprocess, sys, os
p = subprocess.Popen([sys.argv[1], "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def send(m):
    b = json.dumps(m).encode()
    p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); p.stdin.flush()
def recv():
    n = 0
    while True:
        l = p.stdout.readline().strip()
        if not l: break
        if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
    return json.loads(p.stdout.read(n))
uri = "file://" + os.path.abspath("app.py")
text = open("app.py").read()
send({"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}); print("init", list(recv()["result"]["capabilities"])[:3])
send({"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":uri,"text":text}}})
print("diag", recv()["params"]["diagnostics"])
send({"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":uri},"position":{"line":11,"character":8}}})
print("hover", recv()["result"]["contents"]["value"])
send({"jsonrpc":"2.0","id":3,"method":"textDocument/definition","params":{"textDocument":{"uri":uri},"position":{"line":12,"character":22}}})
r = recv()["result"]; print("def", r["uri"].split("/")[-1], r["range"]["start"])
send({"jsonrpc":"2.0","id":4,"method":"textDocument/completion","params":{"textDocument":{"uri":uri},"position":{"line":12,"character":39}}})
print("compl", [i["label"] for i in recv()["result"]][:6])
send({"jsonrpc":"2.0","id":10,"method":"textDocument/hover","params":{"textDocument":{"uri":uri},"position":{"line":9,"character":23}}})
print("local_hover", recv()["result"]["contents"]["value"])
send({"jsonrpc":"2.0","id":11,"method":"textDocument/references","params":{"textDocument":{"uri":uri},"position":{"line":9,"character":23}}})
print("refs", [(x["range"]["start"]["line"], x["range"]["start"]["character"]) for x in recv()["result"]])
send({"jsonrpc":"2.0","id":12,"method":"textDocument/rename","params":{"textDocument":{"uri":uri},"position":{"line":7,"character":5},"newName":"resize"}})
print("rename", [(x["range"]["start"]["line"], x["range"]["start"]["character"], x["newText"]) for x in recv()["result"]["changes"][uri]])
send({"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":uri},"contentChanges":[{"text":text + "\nz = 1 + 'a'\n"}]}})
send({"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":uri}}})
print("diag2", [(d["range"]["start"], d["message"]) for d in recv()["params"]["diagnostics"]])
send({"jsonrpc":"2.0","id":5,"method":"shutdown"}); recv()
send({"jsonrpc":"2.0","method":"exit"}); p.wait(timeout=10); print("exit", p.returncode)
