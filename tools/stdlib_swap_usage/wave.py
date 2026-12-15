import io
import wave
import struct

buf = io.BytesIO()
with wave.open(buf, "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(8000)
    w.writeframes(struct.pack("<4h", 0, 1000, -1000, 32767))
data = buf.getvalue()
print(len(data), data[:4], data[8:12])
with wave.open(io.BytesIO(data), "rb") as r:
    print(r.getnchannels(), r.getsampwidth(), r.getframerate(), r.getnframes(), r.getcomptype())
    print(struct.unpack("<4h", r.readframes(4)), r.tell(), r.getparams())
    r.rewind()
    print(r.readframes(2) == data[44:48])
try:
    wave.open(io.BytesIO(b"xxxxxxxxxxxx"), "rb")
except wave.Error as e:
    print("wave.Error")
