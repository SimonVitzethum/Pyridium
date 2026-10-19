// wgf_misc_util.cuh - shared helpers of the Misc feature family (wgf_fam_misc.cuh): directions, Column.scan, small Vanilla utilities.
#pragma once
#include "wgf_core.cuh"

// Direction.values() order: DOWN UP NORTH SOUTH WEST EAST ; opposite = d ^ 1
__device__ __constant__ int MD_DX[6] = {0, 0, 0, 0, -1, 1};
__device__ __constant__ int MD_DY[6] = {-1, 1, 0, 0, 0, 0};
__device__ __constant__ int MD_DZ[6] = {0, 0, -1, 1, 0, 0};
// Direction.Plane.HORIZONTAL iteration order: NORTH EAST SOUTH WEST
__device__ __constant__ int MD_HORIZ[4] = {2, 5, 3, 4};

__device__ __forceinline__ bool mAir(int s) { return (gFlg[s] & F_AIR) != 0; }
__device__ __forceinline__ int mdOpp(int d) { return d ^ 1; }

// Level.getBlockState(pos.relative(dir))
__device__ __forceinline__ int getBlockRel(int x, int y, int z, int dir) { return getBlock(x + MD_DX[dir], y + MD_DY[dir], z + MD_DZ[dir]); }

// Mth.ceil(float)
__device__ __forceinline__ int mthCeilFl(float v) { int i = (int)v; return v > (float)i ? i + 1 : i; }
// Mth.ceil(double)
__device__ __forceinline__ int mthCeilD(double v) { int i = (int)v; return v > (double)i ? i + 1 : i; }
// Mth.clamp(float,float,float): value < min ? min : Math.min(value, max)
__device__ __forceinline__ float mthClampF(float v, float mn, float mx) { return v < mn ? mn : (v < mx ? v : mx); }
__device__ __forceinline__ int mthClampI(int v, int mn, int mx) { int a = v > mn ? v : mn; return a < mx ? a : mx; }
__device__ __forceinline__ double mthClampD(double v, double mn, double mx) { return v < mn ? mn : (v < mx ? v : mx); }
// Mth.inverseLerp / lerp / clampedLerp (float and double)
__device__ __forceinline__ double mthLerpD(double f, double a, double b) { return a + f * (b - a); }
__device__ __forceinline__ double mthInvLerpD(double v, double a, double b) { return (v - a) / (b - a); }
__device__ __forceinline__ double mthClampedLerpD(double f, double a, double b)
{
    if (f < 0.0) return a;
    return f > 1.0 ? b : mthLerpD(f, a, b);
}
__device__ __forceinline__ double mthClampedMapD(double v, double fa, double fb, double ta, double tb) { return mthClampedLerpD(mthInvLerpD(v, fa, fb), ta, tb); }
__device__ __forceinline__ float mthLerpF(float f, float a, float b) { return a + f * (b - a); }
__device__ __forceinline__ float mthInvLerpF(float v, float a, float b) { return (v - a) / (b - a); }
__device__ __forceinline__ float mthClampedLerpF(float f, float a, float b)
{
    if (f < 0.0f) return a;
    return f > 1.0f ? b : mthLerpF(f, a, b);
}
__device__ __forceinline__ float mthClampedMapF(float v, float fa, float fb, float ta, float tb) { return mthClampedLerpF(mthInvLerpF(v, fa, fb), ta, tb); }
// Mth.randomBetweenInclusive / Mth.randomBetween
template <class R> __device__ __forceinline__ int mthRandBetweenIncl(R& r, int mn, int mx) { return rNextInt(r, mx - mn + 1) + mn; }

// Column.scan(level, pos, searchRange, inside, validEdge) -> Optional<Column>(floor, ceiling as optional ints)
struct MCol {
    bool hasFloor, hasCeil;
    int floor, ceil;
    __device__ __forceinline__ bool hasHeight() const { return hasFloor && hasCeil; }
    __device__ __forceinline__ int height() const { return ceil - floor - 1; }
};
template <class In, class Edge>
__device__ bool mColScan(In inside, Edge edge, int x, int y, int z, int range, MCol& out)
{
    if (!inside(getBlock(x, y, z))) return false;
    int yy = y;
    for (int i = 1; i < range && inside(getBlock(x, yy, z)); i++) yy++;
    out.hasCeil = edge(getBlock(x, yy, z));
    out.ceil = yy;
    yy = y;
    for (int i = 1; i < range && inside(getBlock(x, yy, z)); i++) yy--;
    out.hasFloor = edge(getBlock(x, yy, z));
    out.floor = yy;
    return true;
}

// Optional-state convention of the infra state providers: a negative id means "no state" (getOptionalState() == null)
__device__ __forceinline__ bool hasState(int s) { return s >= 0; }
