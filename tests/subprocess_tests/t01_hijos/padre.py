import subprocess
import sys
import time

r = subprocess.run([sys.executable, "hijo.py", "hola", "3"], capture_output=True, text=True)
print("rc", r.returncode)
print(r.stdout, end="")
r = subprocess.run([sys.executable, "hijo.py", "dos", "1"], input="entrada del padre\n", capture_output=True, text=True)
print(r.stdout, end="")
r = subprocess.run([sys.executable, "falla.py"], capture_output=True, text=True)
print("falla rc", r.returncode, "stderr tiene Traceback:", "Traceback" in r.stderr, "ZeroDivisionError" in r.stderr)
r = subprocess.run([sys.executable, "sale.py"], capture_output=True, text=True)
print("sale rc", r.returncode, r.stdout.strip())
t = time.perf_counter()
for i in range(20):
    subprocess.run([sys.executable, "sale.py"], capture_output=True)
dt = (time.perf_counter() - t) / 20
print("rapido:", dt < 0.5)
