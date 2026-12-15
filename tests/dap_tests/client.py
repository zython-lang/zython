import json, subprocess, sys, os, threading, queue
p = subprocess.Popen([sys.argv[1], "dap"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
msgs = queue.Queue()
def reader():
    while True:
        n = 0
        while True:
            l = p.stdout.readline()
            if not l: return
            l = l.strip()
            if not l: break
            if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
        msgs.put(json.loads(p.stdout.read(n)))
threading.Thread(target=reader, daemon=True).start()
seq = 0
outputs = []
def req(cmd, args=None):
    global seq; seq += 1
    b = json.dumps({"seq": seq, "type": "request", "command": cmd, "arguments": args or {}}).encode()
    p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); p.stdin.flush()
    return seq
def wait(pred, timeout=120):
    while True:
        m = msgs.get(timeout=timeout)
        if m.get("type") == "event" and m["event"] == "output":
            outputs.append(m["body"]["output"]); continue
        if pred(m): return m
def resp(s): return wait(lambda m: m.get("type") == "response" and m["request_seq"] == s)
def ev(name): return wait(lambda m: m.get("type") == "event" and m["event"] == name)
prog = os.path.abspath("prog.py")
resp(req("initialize", {"adapterID": "zy"})); ev("initialized")
r = resp(req("launch", {"program": prog})); print("launch", r["success"])
r = resp(req("setBreakpoints", {"source": {"path": prog}, "breakpoints": [{"line": 3}]})); print("bps", r["body"]["breakpoints"])
resp(req("configurationDone"))
ev("stopped")
st = resp(req("stackTrace", {"threadId": 1}))["body"]["stackFrames"]
print("stack", [(f["name"], f["line"]) for f in st])
vs = resp(req("variables", {"variablesReference": 1}))["body"]["variables"]
print("vars", [(v["name"], v["value"]) for v in vs])
ev_r = resp(req("evaluate", {"expression": "h * 5 + 1"}))
print("eval", ev_r["success"], ev_r["body"]["result"])
resp(req("next", {"threadId": 1})); ev("stopped")
st = resp(req("stackTrace", {"threadId": 1}))["body"]["stackFrames"]
print("after next", [(f["name"], f["line"]) for f in st][:2])
resp(req("setBreakpoints", {"source": {"path": prog}, "breakpoints": []}))
resp(req("continue", {"threadId": 1}))
e = ev("exited"); print("exit", e["body"]["exitCode"])
ev("terminated")
resp(req("disconnect"))
p.wait(timeout=20); print("adapter", p.returncode)
print("output", repr("".join(outputs)))
