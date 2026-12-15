"""zython.audio — low-latency audio streams, ring buffer, and polyphonic mixer.

Supports playback and capture via native backend hooks (`_zywindow` / ALSA /
PipeWire / WASAPI / CoreAudio) with a deterministic software backend for
headless execution and automated testing.
"""

import math


class AudioFormat:
    def __init__(self, sample_rate=48000, channels=2, frames_per_buffer=256):
        self.sample_rate = int(sample_rate)
        self.channels = int(channels)
        self.frames_per_buffer = int(frames_per_buffer)


class RingBuffer:
    """Fixed-capacity FIFO sample ring buffer for low-latency audio I/O."""

    def __init__(self, capacity):
        self.capacity = max(16, int(capacity))
        self._buf = [0.0] * self.capacity
        self._r = 0
        self._w = 0
        self._count = 0

    def available_read(self):
        return self._count

    def available_write(self):
        return self.capacity - self._count

    def write(self, samples):
        written = 0
        for s in samples:
            if self._count >= self.capacity:
                break
            self._buf[self._w] = float(s)
            self._w = (self._w + 1) % self.capacity
            self._count += 1
            written += 1
        return written

    def read(self, count):
        n = min(int(count), self._count)
        out = [0.0] * n
        for i in range(n):
            out[i] = self._buf[self._r]
            self._r = (self._r + 1) % self.capacity
            self._count -= 1
        return out

    def clear(self):
        self._r = 0
        self._w = 0
        self._count = 0


class Sound:
    """In-memory interleaved floating-point sound buffer."""

    def __init__(self, samples, sample_rate=48000, channels=1):
        self.samples = [float(s) for s in samples]
        self.sample_rate = int(sample_rate)
        self.channels = int(channels)

    def frame_count(self):
        return len(self.samples) // max(1, self.channels)

    @staticmethod
    def sine(freq_hz, duration_s, sample_rate=48000, amplitude=0.5, channels=1):
        n = max(1, int(round(duration_s * sample_rate)))
        out = [0.0] * (n * channels)
        step = 2.0 * math.pi * float(freq_hz) / float(sample_rate)
        for i in range(n):
            v = float(amplitude) * math.sin(step * float(i))
            for c in range(channels):
                out[i * channels + c] = v
        return Sound(out, sample_rate, channels)


class Voice:
    """Active playback instance inside a `Mixer`."""

    def __init__(self, sound, gain=1.0, pan=0.0, pitch=1.0, loop=False):
        self.sound = sound
        self.gain = float(gain)
        self.pan = max(-1.0, min(1.0, float(pan)))
        self.pitch = max(0.05, float(pitch))
        self.loop = bool(loop)
        self.pos = 0.0
        self.playing = True


class Mixer:
    """Polyphonic real-time stereo/mono audio mixer with soft clipping."""

    def __init__(self, sample_rate=48000, channels=2):
        self.sample_rate = int(sample_rate)
        self.channels = max(1, int(channels))
        self.master_gain = 1.0
        self.voices = []

    def play(self, sound, gain=1.0, pan=0.0, pitch=1.0, loop=False):
        v = Voice(sound, gain=gain, pan=pan, pitch=pitch, loop=loop)
        self.voices.append(v)
        return v

    def stop_all(self):
        self.voices = []

    def mix(self, num_frames):
        n = max(0, int(num_frames))
        ch = self.channels
        out = [0.0] * (n * ch)
        still_alive = []
        for v in self.voices:
            if not v.playing:
                continue
            snd = v.sound
            total = snd.frame_count()
            if total == 0:
                continue
            ratio = (float(snd.sample_rate) / float(self.sample_rate)) * v.pitch
            lg = v.gain * (1.0 if v.pan <= 0.0 else (1.0 - v.pan))
            rg = v.gain * (1.0 if v.pan >= 0.0 else (1.0 + v.pan))
            for f in range(n):
                fi = int(v.pos)
                if fi >= total:
                    if v.loop:
                        v.pos = v.pos - float(total)
                        fi = int(v.pos) % total
                    else:
                        v.playing = False
                        break
                frac = v.pos - float(fi)
                fi2 = (fi + 1) % total if v.loop else min(total - 1, fi + 1)
                if snd.channels == 1:
                    s0 = snd.samples[fi] * (1.0 - frac) + snd.samples[fi2] * frac
                    s1 = s0
                else:
                    s0 = snd.samples[fi * snd.channels] * (1.0 - frac) + snd.samples[fi2 * snd.channels] * frac
                    s1 = snd.samples[fi * snd.channels + 1] * (1.0 - frac) + snd.samples[fi2 * snd.channels + 1] * frac
                if ch == 1:
                    out[f] += 0.5 * (s0 * lg + s1 * rg)
                else:
                    out[f * ch] += s0 * lg
                    out[f * ch + 1] += s1 * rg
                v.pos += ratio
            if v.playing:
                still_alive.append(v)
        self.voices = still_alive
        mg = self.master_gain
        for i in range(len(out)):
            x = out[i] * mg
            if x > 1.0:
                x = 1.0
            elif x < -1.0:
                x = -1.0
            out[i] = x
        return out


class AudioStream:
    """Low-latency playback/capture audio stream with software & native backend support."""

    def __init__(self, fmt=None, mode="playback", backend="auto"):
        self.format = AudioFormat() if fmt is None else fmt
        self.mode = mode
        self.backend = backend
        self.started = False
        self.closed = False
        self.ring = RingBuffer(self.format.frames_per_buffer * self.format.channels * 16)
        self.captured = []
        self._native_handle = -1
        if backend != "headless":
            try:
                import _zywindow
                self._native_handle = _zywindow.audio_open(
                    self.format.sample_rate,
                    self.format.channels,
                    self.format.frames_per_buffer,
                    1 if mode == "capture" else 0,
                )
                if self._native_handle >= 0:
                    self.backend = "native"
                else:
                    self.backend = "software"
            except Exception:
                self.backend = "software"
        else:
            self.backend = "headless"

    def start(self):
        self.started = True

    def stop(self):
        self.started = False

    def write(self, samples):
        """Queue interleaved float samples (-1..1) for playback."""
        if self.closed:
            return 0
        if self._native_handle >= 0:
            try:
                import _zywindow
                pcm = bytearray(len(samples) * 2)
                for i in range(len(samples)):
                    v = int(round(max(-1.0, min(1.0, float(samples[i]))) * 32767.0))
                    if v < 0:
                        v += 65536
                    pcm[i * 2] = v & 0xFF
                    pcm[i * 2 + 1] = (v >> 8) & 0xFF
                return _zywindow.audio_write(self._native_handle, pcm)
            except Exception:
                pass
        return self.ring.write(samples)

    def push_capture(self, samples):
        """Inject captured samples (used in software/headless testing)."""
        return self.ring.write(samples)

    def read(self, num_frames):
        """Read `num_frames * channels` captured samples."""
        if self.closed:
            return []
        want = int(num_frames) * self.format.channels
        if self._native_handle >= 0:
            try:
                import _zywindow
                raw = _zywindow.audio_read(self._native_handle, want * 2)
                out = []
                for i in range(0, len(raw) - 1, 2):
                    v = raw[i] | (raw[i + 1] << 8)
                    if v >= 32768:
                        v -= 65536
                    out.append(float(v) / 32767.0)
                return out
            except Exception:
                pass
        return self.ring.read(want)

    def close(self):
        if not self.closed:
            self.closed = True
            self.started = False
            if self._native_handle >= 0:
                try:
                    import _zywindow
                    _zywindow.audio_close(self._native_handle)
                except Exception:
                    pass
                self._native_handle = -1
