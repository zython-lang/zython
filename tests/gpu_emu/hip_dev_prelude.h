// Lo que hiprtc ya define (sin las cabeceras de ROCm): para comprobar aquí,
// con el clang del sistema en modo HIP, que el texto de los núcleos compila
// para una GPU de AMD. Solo declara; no enlaza la biblioteca matemática.
#define __global__ __attribute__((global))
#define __device__ __attribute__((device))
#define __shared__ __attribute__((shared))
#define __host__ __attribute__((host))
struct ZyTid { __declspec(property(get = gx)) unsigned x; __declspec(property(get = gy)) unsigned y; __declspec(property(get = gz)) unsigned z;
  __device__ unsigned gx() const { return __builtin_amdgcn_workitem_id_x(); } __device__ unsigned gy() const { return __builtin_amdgcn_workitem_id_y(); } __device__ unsigned gz() const { return __builtin_amdgcn_workitem_id_z(); } };
struct ZyBid { __declspec(property(get = gx)) unsigned x; __declspec(property(get = gy)) unsigned y; __declspec(property(get = gz)) unsigned z;
  __device__ unsigned gx() const { return __builtin_amdgcn_workgroup_id_x(); } __device__ unsigned gy() const { return __builtin_amdgcn_workgroup_id_y(); } __device__ unsigned gz() const { return __builtin_amdgcn_workgroup_id_z(); } };
struct ZyBdim { __declspec(property(get = gx)) unsigned x; __declspec(property(get = gy)) unsigned y; __declspec(property(get = gz)) unsigned z;
  __device__ unsigned gx() const { return __builtin_amdgcn_workgroup_size_x(); } __device__ unsigned gy() const { return __builtin_amdgcn_workgroup_size_y(); } __device__ unsigned gz() const { return __builtin_amdgcn_workgroup_size_z(); } };
// The grid's size in blocks comes from the dispatch packet in ROCm; declared
// here only to compile.
__device__ unsigned zy_gdim(int);
struct ZyGdim { __declspec(property(get = gx)) unsigned x; __declspec(property(get = gy)) unsigned y; __declspec(property(get = gz)) unsigned z;
  __device__ unsigned gx() const { return zy_gdim(0); } __device__ unsigned gy() const { return zy_gdim(1); } __device__ unsigned gz() const { return zy_gdim(2); } };
static __device__ const ZyTid threadIdx;
static __device__ const ZyBid blockIdx;
static __device__ const ZyBdim blockDim;
static __device__ const ZyGdim gridDim;
__device__ inline unsigned atomicCAS(unsigned* p, unsigned c, unsigned v) { __atomic_compare_exchange_n(p, &c, v, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED); return c; }
__device__ inline unsigned long long atomicCAS(unsigned long long* p, unsigned long long c, unsigned long long v) { __atomic_compare_exchange_n(p, &c, v, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED); return c; }
__device__ inline float atomicAdd(float* p, float v) { return __atomic_fetch_add(p, v, __ATOMIC_RELAXED); }
__device__ inline double atomicAdd(double* p, double v) { return __atomic_fetch_add(p, v, __ATOMIC_RELAXED); }
__device__ inline unsigned __float_as_uint(float x) { return __builtin_bit_cast(unsigned, x); }
__device__ inline float __uint_as_float(unsigned x) { return __builtin_bit_cast(float, x); }
__device__ inline long long __double_as_longlong(double x) { return __builtin_bit_cast(long long, x); }
__device__ inline double __longlong_as_double(long long x) { return __builtin_bit_cast(double, x); }
#define __syncthreads() __builtin_amdgcn_s_barrier()
#define ZY_M1(nm) __device__ float nm##f(float); __device__ double nm(double);
ZY_M1(sin) ZY_M1(cos) ZY_M1(tan) ZY_M1(exp) ZY_M1(log) ZY_M1(sqrt) ZY_M1(fabs) ZY_M1(floor)
ZY_M1(exp2) ZY_M1(log2) ZY_M1(log10) ZY_M1(asin) ZY_M1(acos) ZY_M1(atan) ZY_M1(sinh) ZY_M1(cosh) ZY_M1(tanh) ZY_M1(ceil) ZY_M1(trunc)
#define ZY_M2(nm) __device__ float nm##f(float, float); __device__ double nm(double, double);
ZY_M2(fmod) ZY_M2(atan2) ZY_M2(hypot) ZY_M2(copysign)
__device__ double pow(double, double);
__device__ float powf(float, float);
__device__ float fminf(float, float); __device__ float fmaxf(float, float);
__device__ double fmin(double, double); __device__ double fmax(double, double);
__device__ float fmin(float, float); __device__ float fmax(float, float);
__device__ int min(int, int); __device__ int max(int, int);
