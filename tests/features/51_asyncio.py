# async/await, asyncio
import asyncio
async def work(n, d):
    await asyncio.sleep(d)
    return n * 2
async def main():
    print(await work(1, 0))
    r = await asyncio.gather(work(1, 0.02), work(2, 0.01), work(3, 0))
    print(r)
    t = asyncio.create_task(work(5, 0))
    print(await t)
    q = asyncio.Queue()
    async def prod():
        for i in range(3):
            await q.put(i)
    async def cons():
        return [await q.get() for _ in range(3)]
    _, got = await asyncio.gather(prod(), cons())
    print(got)
    try:
        await asyncio.wait_for(asyncio.sleep(1), 0.01)
    except asyncio.TimeoutError:
        print("timeout")
    async def boom():
        raise ValueError("x")
    try:
        await boom()
    except ValueError as e:
        print("caught", e)
    lock = asyncio.Lock()
    async with lock:
        print(lock.locked())
asyncio.run(main())
