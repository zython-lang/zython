import io
import tokenize
from tokenize import generate_tokens, tokenize as tk, untokenize, TokenInfo, NAME, OP, NUMBER, STRING, NEWLINE, ENDMARKER, detect_encoding

src = "def f(x):\n    return x + 1  # c\n"
toks = list(generate_tokens(io.StringIO(src).readline))
print([(tokenize.tok_name[t.type], t.string) for t in toks][:12])
print(toks[0], toks[-1].type == ENDMARKER)
bt = list(tk(io.BytesIO(b"a = 'b'\n").readline))
print([t.string for t in bt])
print(detect_encoding(io.BytesIO(b"# -*- coding: latin-1 -*-\nx").readline))
print(untokenize([(NAME, "x"), (OP, "="), (NUMBER, "1")]))
try:
    list(generate_tokens(io.StringIO("(1,\n").readline))
except tokenize.TokenError as e:
    print("TokenError")
