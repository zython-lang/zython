import this
print(this.c, len(this.s), this.d["A"], "".join([this.d.get(c, c) for c in this.s])[:30])
