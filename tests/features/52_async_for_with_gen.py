# async for/with, async generators and comprehensions
import asyncio
async def agen(n):
    for i in range(n):
        await asyncio.sleep(0)
        yield i
class ACM:
    async def __aenter__(self):
        print("aenter"); return self
    async def __aexit__(self, *a):
        print("aexit")
class AIt:
    def __init__(self): self.i = 0
    def __aiter__(self): return self
    async def __anext__(self):
        if self.i >= 3: raise StopAsyncIteration
        self.i += 1
        return self.i * 10
async def main():
    async for v in agen(3):
        print(v)
    print([v async for v in agen(4) if v % 2 == 0])
    print({v: v * v async for v in agen(3)})
    async with ACM() as a:
        print(type(a).__name__)
    print([v async for v in AIt()])
    print(sum([v for v in [1, 2]]), [await asyncio.sleep(0, r) for r in "ab"])
    g = agen(2)
    print(await g.__anext__(), await g.asend(None))
    try:
        await g.__anext__()
    except StopAsyncIteration:
        print("done")
    async def ag2():
        try:
            yield 1
            yield 2
        finally:
            print("closed")
    x = ag2()
    await x.__anext__()
    await x.aclose()
asyncio.run(main())
