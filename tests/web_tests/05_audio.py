import math
import web
import webaudio

DONE = 1


def test_done() -> None:
    "js: test_done"
    return None


class Synth:
    def __init__(self):
        self.phase = 0.0
        self.blocks = 0
        self.buf: list[float] = []


synth = Synth()


def web_audio(frames: int, channels: int) -> None:
    "export: web_audio"
    buf = synth.buf
    buf.clear()
    for i in range(frames):
        s = math.sin(synth.phase) * 0.1
        synth.phase += 2.0 * math.pi * 440.0 / 44100.0
        for c in range(channels):
            buf.append(s)
    webaudio.write(buf)
    synth.blocks += 1


def web_event(code: int) -> None:
    "export: web_event"
    if code == DONE:
        print("bloques pedidos", synth.blocks > 0)
        test_done()


def main():
    webaudio.resume()
    samples: list[float] = []
    for i in range(4410):
        samples.append(math.sin(i * 0.05))
    snd = webaudio.from_samples(samples, 1, 44100)
    print("sonido", snd > 0, webaudio.ready(snd))
    v = webaudio.play(snd, 0.5)
    print("voz", v > 0)
    webaudio.set_volume(v, 0.2)
    webaudio.stop(v)
    webaudio.tone(880.0, 0.05)
    node = webaudio.stream(44100, 1024, 2)
    print("stream", node > 0)
    web.set_timeout(1500.0, DONE)


main()
