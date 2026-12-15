"""webaudio — sound in the browser (WebAudio), for `zy build --target web`.

Three ways, from the simplest to a game engine's:

    webaudio.tone(440.0, 0.2)                   # a beep
    snd = webaudio.load("jump.ogg")             # a file (without blocking)
    v = webaudio.play(snd, volume=0.8, loop=False)
    buf = webaudio.from_samples(samples, 1, 44100)    # list[float] from -1 to 1

    webaudio.stream(44100, 1024, 2)             # real-time synthesis:
    def web_audio(frames: int, channels: int) -> None:
        "export: web_audio"
        ...                                     # compute the samples
        webaudio.write(block)                   # interleaved, frames*channels

Browsers only let audio play after a user gesture (a click or a key): call
resume() from the web_event of that gesture.
"""


def resume() -> None:
    "js: web_audio_resume"
    return None


def time() -> float:
    """Seconds on the audio clock."""
    "js: web_audio_time"
    return 0.0


def _tone(freq: float, duration: float, volume: float, wave: str) -> None:
    "js: web_audio_tone"
    return None


def tone(freq, duration, volume=0.3, wave="sine"):
    """A tone: wave is "sine", "square", "sawtooth" or "triangle"."""
    _tone(freq, duration, volume, wave)


def _from_samples(samples: list[float], n: int, channels: int, rate: float) -> int:
    "js: web_audio_samples"
    return 0


def from_samples(samples, channels, rate):
    """A sound from interleaved samples from -1.0 to 1.0."""
    return _from_samples(samples, len(samples), channels, rate)


def load(url: str) -> int:
    """Start loading and decoding a file; ready() tells when it is done."""
    "js: web_audio_load"
    return 0


def ready(sound: int) -> bool:
    "js: web_audio_ready"
    return False


def _play(sound: int, volume: float, loop: bool, rate: float) -> int:
    "js: web_audio_play"
    return 0


def play(sound, volume=1.0, loop=False, rate=1.0):
    """Play `sound`; returns the voice, for stop() or set_volume()."""
    return _play(sound, volume, loop, rate)


def stop(voice: int) -> None:
    "js: web_audio_stop"
    return None


def set_volume(voice: int, volume: float) -> None:
    "js: web_audio_volume"
    return None


def stream(rate: float, frames: int, channels: int) -> int:
    """Ask the export web_audio(frames, channels) for blocks of `frames` samples."""
    "js: web_audio_stream"
    return 0


def _write(samples: list[float], n: int) -> None:
    "js: web_audio_write"
    return None


def write(samples):
    """Deliver the block web_audio was asked for (interleaved samples)."""
    _write(samples, len(samples))
