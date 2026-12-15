// El texto MSL de los núcleos de Zython (codegen/gpu_cpp.zig, dialecto Metal)
// compilado para la CPU: las palabras de Metal como C++ y el mismo grupo de
// hilos y barreras que HIP (hip_cpu_prelude.h). Las funciones `precise::`
// son las de libm, las mismas que usa la versión HIP en la CPU: así los dos
// textos tienen que dar exactamente lo mismo (metal_vs_hip.py).
#include "hip_cpu_prelude.h"

typedef unsigned uint;
struct uint2 { unsigned x, y; };
#define kernel extern "C"
#define device
#define constant const
#define threadgroup static

namespace metal {
namespace precise {
using std::sin; using std::cos; using std::tan; using std::exp; using std::log;
using std::sqrt; using std::pow; using std::fabs; using std::floor;
}
using std::fmin; using std::fmax;
enum class mem_flags { mem_threadgroup = 1, mem_device = 2 };
inline mem_flags operator|(mem_flags a, mem_flags b) { return mem_flags(int(a) | int(b)); }
inline void threadgroup_barrier(mem_flags) { zy_block_barrier->arrive_and_wait(); }
}

// What the hand-written kernels (codegen/gpu_kernel_text.zig) use besides:
// 64-bit and byte types, bit casts, atomics; block memory is plain memory
// here, so both address spaces are the same pointers.
#include <atomic>
#include <bit>
#define ZY_TG
typedef unsigned long ulong;
typedef unsigned char uchar;
struct uint3 { unsigned x, y, z; };
template <typename T, typename U> inline T as_type(U x) { return std::bit_cast<T>(x); }
typedef std::atomic<int> atomic_int;
typedef std::atomic<unsigned> atomic_uint;
using std::memory_order_relaxed;
using std::atomic_fetch_add_explicit;
using std::atomic_fetch_sub_explicit;
using std::atomic_exchange_explicit;
using std::atomic_load_explicit;
using std::atomic_compare_exchange_weak_explicit;
inline int atomic_fetch_min_explicit(atomic_int* p, int v, std::memory_order o) { int old = p->load(o); while (!p->compare_exchange_weak(old, old < v ? old : v, o)) {} return old; }
inline int atomic_fetch_max_explicit(atomic_int* p, int v, std::memory_order o) { int old = p->load(o); while (!p->compare_exchange_weak(old, old > v ? old : v, o)) {} return old; }
namespace metal { namespace precise { using std::exp2; using std::log2; using std::log10; using std::asin; using std::acos; using std::atan; using std::atan2; using std::sinh; using std::cosh; using std::tanh; using std::hypot; } using std::fmod; using std::ceil; using std::trunc; using std::copysign; }
