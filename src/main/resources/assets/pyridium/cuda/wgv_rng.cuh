// wgv_rng.cuh - Vanilla-exact random sources (26.3) for the exact decoration/carver stages.
//
//  LRand = LegacyRandomSource / SingleThreadedRandomSource / WorldgenRandom(Legacy)  (Java LCG)
//  WRand = WorldgenRandom(XoroshiroRandomSource): NOTE WorldgenRandom extends LegacyRandomSource and overrides only
//          next(bits) = (int)(xoroshiro.nextLong() >>> 64 - bits), so nextInt(bound)/nextLong/nextFloat/nextDouble/
//          nextBoolean are the BitRandomSource defaults on top of that - NOT Xoroshiro's own Lemire nextInt.
//
// All generic samplers are templates over R (anything with next(bits)). Every expression with several random draws
// is split into statements: C++ leaves the evaluation order of operands unspecified, Java fixes it.
#pragma once
#include "wg_prelude.cuh"

struct LRand {
    julong s;
    __device__ __forceinline__ int next(int bits)
    {
        s = (s * 0x5DEECE66DULL + 0xBULL) & 0xFFFFFFFFFFFFULL;
        return (int)(uint)(s >> (48 - bits));
    }
};
__device__ __forceinline__ void lSeed(LRand& r, jlong seed) { r.s = ((julong)seed ^ 0x5DEECE66DULL) & 0xFFFFFFFFFFFFULL; }

// Xoroshiro128++ and its seeding (RandomSupport)
__device__ __forceinline__ julong xrotl(julong x, int k) { return (x << k) | (x >> (64 - k)); }
__device__ __forceinline__ julong mixStafford13(julong z)
{
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

struct WRand {
    julong lo, hi;
    double nextNextGaussian;
    bool haveNextNextGaussian;
    unsigned int steps;          // Xoroshiro steps taken (dry-run fixed points measure the consumption of an iteration)
    __device__ __forceinline__ julong nextLong64()
    {
        steps++;
        julong s0 = lo, s1 = hi;
        julong res = xrotl(s0 + s1, 17) + s0;
        s1 ^= s0;
        lo = xrotl(s0, 49) ^ s1 ^ (s1 << 21);
        hi = xrotl(s1, 28);
        return res;
    }
    __device__ __forceinline__ int next(int bits) { return (int)(nextLong64() >> (64 - bits)); }
};
// XoroshiroRandomSource.setSeed(long) = Xoroshiro128PlusPlus(upgradeSeedTo128bit(seed)); WorldgenRandom.setSeed forwards
// it and does NOT reset the Gaussian cache of the wrapper.
__device__ __forceinline__ void wSeed(WRand& r, jlong seed)
{
    julong lo = (julong)seed ^ 0x6A09E667F3BCC909ULL;
    julong hi = lo + 0x9E3779B97F4A7C15ULL;
    r.lo = mixStafford13(lo);
    r.hi = mixStafford13(hi);
    if ((r.lo | r.hi) == 0ULL) { r.lo = 0x9E3779B97F4A7C15ULL; r.hi = 0x6A09E667F3BCC909ULL; }   // Xoroshiro128PlusPlus ctor guard
}
__device__ __forceinline__ void wInit(WRand& r) { r.haveNextNextGaussian = false; r.nextNextGaussian = 0.0; r.steps = 0; }

// ---- BitRandomSource defaults ----
template <class R> __device__ __forceinline__ int rNextInt(R& r) { return r.next(32); }
template <class R> __device__ __forceinline__ int rNextInt(R& r, int bound)
{
    if ((bound & (bound - 1)) == 0) return (int)(((jlong)bound * (jlong)r.next(31)) >> 31);
    int sample, modulo;
    do {
        sample = r.next(31);
        modulo = sample % bound;
    } while ((int)((uint)sample - (uint)modulo + (uint)(bound - 1)) < 0);
    return modulo;
}
template <class R> __device__ __forceinline__ jlong rNextLong(R& r)
{
    int upper = r.next(32);
    int lower = r.next(32);
    return (jlong)((julong)(jlong)upper << 32) + (jlong)lower;
}
template <class R> __device__ __forceinline__ bool rNextBool(R& r) { return r.next(1) != 0; }
template <class R> __device__ __forceinline__ float rNextFloat(R& r) { return (float)r.next(24) * 5.9604645E-8f; }
template <class R> __device__ __forceinline__ double rNextDouble(R& r)
{
    int upper = r.next(26);
    int lower = r.next(27);
    jlong combined = ((jlong)upper << 27) + lower;
    float f = (float)combined * 1.110223E-16f;     // Java: long * float is a float product
    return (double)f;
}
// RandomSource.nextInt(origin, bound) default: origin + nextInt(bound - origin)
template <class R> __device__ __forceinline__ int rNextIntRange(R& r, int origin, int bound) { return origin + rNextInt(r, bound - origin); }
// MarsagliaPolarGaussian (state lives in the WRand; LRand callers must not use it)
__device__ __forceinline__ double rGaussian(WRand& r)
{
    if (r.haveNextNextGaussian) { r.haveNextNextGaussian = false; return r.nextNextGaussian; }
    double x, y, rr;
    do {
        double a = rNextDouble(r);
        x = 2.0 * a - 1.0;
        double b = rNextDouble(r);
        y = 2.0 * b - 1.0;
        rr = x * x + y * y;
    } while (rr >= 1.0 || rr == 0.0);
    double m = sqrt(-2.0 * log(rr) / rr);
    r.nextNextGaussian = y * m;
    r.haveNextNextGaussian = true;
    return x * m;
}

// ---- WorldgenRandom seeding ----
__device__ __forceinline__ void lLargeFeatureSeed(LRand& r, jlong seed, int cx, int cz)
{
    lSeed(r, seed);
    jlong xs = rNextLong(r);
    jlong zs = rNextLong(r);
    jlong res = jmul64((jlong)cx, xs) ^ jmul64((jlong)cz, zs) ^ seed;
    lSeed(r, res);
}
// WorldgenRandom.setDecorationSeed(seed, blockX, blockZ) on the Xoroshiro source
__device__ __forceinline__ jlong wDecorationSeed(WRand& r, jlong seed, int bx, int bz)
{
    wSeed(r, seed);
    jlong xs = rNextLong(r) | 1LL;
    jlong zs = rNextLong(r) | 1LL;
    jlong res = jadd64(jmul64((jlong)bx, xs), jmul64((jlong)bz, zs)) ^ seed;
    wSeed(r, res);
    return res;
}
__device__ __forceinline__ void wFeatureSeed(WRand& r, jlong decorationSeed, int index, int step)
{
    wSeed(r, decorationSeed + (jlong)index + 10000LL * (jlong)step);
}

// ---- Mth helpers ----
__device__ __forceinline__ int mthFloor(double d) { int i = (int)d; return d < (double)i ? i - 1 : i; }
template <class R> __device__ __forceinline__ int mthNextInt(R& r, int mn, int mx) { return mn >= mx ? mn : rNextInt(r, mx - mn + 1) + mn; }
template <class R> __device__ __forceinline__ int mthBetweenIncl(R& r, int mn, int mx) { return rNextInt(r, mx - mn + 1) + mn; }
template <class R> __device__ __forceinline__ float mthBetween(R& r, float mn, float mx) { float f = rNextFloat(r); return f * (mx - mn) + mn; }
