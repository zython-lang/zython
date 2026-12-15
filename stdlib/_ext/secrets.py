"""secrets: what is written in Python (the rest is native), as CPython's:
tokens from the system's randomness (`os.urandom`)."""

import base64
import os
from hmac import compare_digest
from random import SystemRandom

DEFAULT_ENTROPY = 32  # number of bytes to return by default


def token_bytes(nbytes=None):
    """A random byte string of `nbytes` bytes (a default when None)."""
    if nbytes is None:
        nbytes = DEFAULT_ENTROPY
    return os.urandom(nbytes)


def token_urlsafe(nbytes=None):
    """A random URL-safe text string, Base64 encoded (about 1.3 characters
    per byte)."""
    tok = token_bytes(nbytes)
    return base64.urlsafe_b64encode(tok).rstrip(b"=").decode("ascii")


def randbits(k):
    """An int with `k` random bits."""
    if k < 0:
        raise ValueError("number of bits must be non-negative")
    numbytes = (k + 7) // 8
    x = int.from_bytes(os.urandom(numbytes), "big")
    return x >> (numbytes * 8 - k)
