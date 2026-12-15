import subprocess
import sys

r = subprocess.run(["echo", "hola", "mundo"], capture_output=True, text=True)
print(r.returncode, repr(r.stdout))
r = subprocess.run(["sh", "-c", "echo err >&2; exit 3"], capture_output=True)
print(r.returncode, r.stdout, r.stderr)
out = subprocess.check_output(["tr", "a-z", "A-Z"], input="hola\n", text=True)
print(out.strip())
print(subprocess.call(["true"]), subprocess.call("exit 4", shell=True))
try:
    subprocess.run(["false"], check=True)
except subprocess.CalledProcessError as e:
    print("error:", e)
try:
    subprocess.run(["no_existe_zz"])
except FileNotFoundError as e:
    print("no existe:", e)
p = subprocess.Popen(["cat"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
o, e = p.communicate("linea 1\nlinea 2\n")
print(repr(o), p.returncode)
p = subprocess.Popen(["sh", "-c", "echo a; echo b"], stdout=subprocess.PIPE, text=True)
for i in range(2):
    print("leo", p.stdout.readline().strip())
print(p.wait())
try:
    subprocess.run(["sleep", "2"], timeout=0.2)
except subprocess.TimeoutExpired as e:
    print("timeout:", e)
r = subprocess.run("echo $ZZ", shell=True, capture_output=True, text=True, env={"ZZ": "valor"})
print(r.stdout.strip())
r = subprocess.run(["pwd"], capture_output=True, text=True, cwd="/tmp")
print(r.stdout.strip())
print(len(sys.executable) > 0)
