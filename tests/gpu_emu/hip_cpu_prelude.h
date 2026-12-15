// El texto de los núcleos HIP de Zython (codegen/gpu_cpp.zig) compilado para
// la CPU: la hiprtc simulada (mock_hip.zig) lo antepone. Cada bloque corre
// con un hilo real por hilo de GPU (256, de un grupo que se crea una vez) y
// `__syncthreads()` es una barrera de verdad: la misma semántica que en la
// GPU, incluidos los errores de sincronización.
#include <algorithm>
#include <barrier>
#include <cmath>
#include <functional>
#include <pthread.h>
#include <cstdio>
#include <cstring>
#include <cerrno>
#include <vector>

using std::max;
using std::min;

#define __global__
#define __device__
#define __host__
// Un bloque a la vez: la memoria compartida es la de la función.
#define __shared__ static

struct ZyDim3 { unsigned x, y, z; };
inline thread_local ZyDim3 threadIdx;
inline ZyDim3 blockIdx, blockDim, gridDim;
inline std::barrier<>* zy_block_barrier;
#define __syncthreads() zy_block_barrier->arrive_and_wait()

// Los 256 "hilos de GPU": esperan un bloque, lo ejecutan y avisan.
// Con pthread y pilas de 256 KB: 256 hilos con la pila por omisión (8 MB)
// son 2 GB de memoria virtual, y con un límite (`ulimit -v`) no se crean.
struct ZyPool {
    unsigned n;
    std::barrier<> start, done;
    std::function<void()> body;
    bool quit = false;
    struct Arg { ZyPool* pool; unsigned t; };
    std::vector<Arg> args;
    static void* worker(void* p) {
        Arg* a = static_cast<Arg*>(p);
        for (;;) {
            a->pool->start.arrive_and_wait();
            if (a->pool->quit) return nullptr;
            // The block's shape can change from launch to launch.
            threadIdx = {a->t % blockDim.x, (a->t / blockDim.x) % blockDim.y, a->t / (blockDim.x * blockDim.y)};
            a->pool->body();
            a->pool->done.arrive_and_wait();
        }
    }
    explicit ZyPool(unsigned n_) : n(n_), start(n_ + 1), done(n_ + 1), args(n_) {
        // La pila tiene que caber el TLS estático del proceso (el runtime de
        // Zython tiene variables `threadlocal` grandes): se dobla hasta que
        // el hilo se crea.
        size_t stack = 256 * 1024;
        for (unsigned t = 0; t < n; t++) {
            args[t] = {this, t};
            for (;;) {
                pthread_attr_t attr;
                pthread_attr_init(&attr);
                pthread_attr_setstacksize(&attr, stack);
                pthread_t th;
                int e = pthread_create(&th, &attr, worker, &args[t]);
                pthread_attr_destroy(&attr);
                if (e == 0) { pthread_detach(th); break; }
                if (e != EINVAL || stack >= (size_t)64 << 20) { fprintf(stderr, "zy_pool: pthread_create: %s (hilo %u)\n", strerror(e), t); abort(); }
                stack *= 2;
            }
        }
    }
};

inline void zy_run_block3(ZyDim3 bid, ZyDim3 bdim, ZyDim3 gdim, std::function<void()> body) {
    static ZyPool* pool = nullptr;
    static std::barrier<>* bar = nullptr;
    unsigned n = bdim.x * bdim.y * bdim.z;
    if (pool == nullptr || pool->n != n) {
        pool = new ZyPool(n);  // se queda: el proceso de prueba es corto
        bar = new std::barrier<>(n);
    }
    blockIdx = bid;
    blockDim = bdim;
    gridDim = gdim;
    zy_block_barrier = bar;
    pool->body = std::move(body);
    pool->start.arrive_and_wait();
    pool->done.arrive_and_wait();
}

inline void zy_run_block(unsigned bid, unsigned bdim, std::function<void()> body) {
    zy_run_block3({bid, 0, 0}, {bdim, 1, 1}, {1, 1, 1}, std::move(body));
}

// What hiprtc gives kernels: atomics and bit casts.
#include <bit>
inline unsigned __float_as_uint(float x) { return std::bit_cast<unsigned>(x); }
inline float __uint_as_float(unsigned x) { return std::bit_cast<float>(x); }
inline long long __double_as_longlong(double x) { return std::bit_cast<long long>(x); }
inline double __longlong_as_double(long long x) { return std::bit_cast<double>(x); }
inline unsigned atomicCAS(unsigned* p, unsigned c, unsigned v) { __atomic_compare_exchange_n(p, &c, v, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); return c; }
inline unsigned long long atomicCAS(unsigned long long* p, unsigned long long c, unsigned long long v) { __atomic_compare_exchange_n(p, &c, v, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); return c; }
inline float atomicAdd(float* p, float v) { unsigned* q = (unsigned*)p; unsigned old = *q, seen; do { seen = old; old = atomicCAS(q, seen, __float_as_uint(__uint_as_float(seen) + v)); } while (old != seen); return __uint_as_float(old); }
inline double atomicAdd(double* p, double v) { unsigned long long* q = (unsigned long long*)p; unsigned long long old = *q, seen; do { seen = old; old = atomicCAS(q, seen, (unsigned long long)__double_as_longlong(__longlong_as_double(seen) + v)); } while (old != seen); return __longlong_as_double(old); }
