// wgf_infra.cuh - shared device helpers of the infra layer (owner: infra): Direction tables in Vanilla order, state flag helpers,
// exact SimplexNoise (Biome.BIOME_INFO_NOISE) and PerlinNoise/NoiseStack sampling (NormalNoise based state providers).
// Everything here follows 26.3 Vanilla (float based GradientNoise family); expression order and float/double types are copied from the Java.
#pragma once
#include "wgf_core.cuh"

// ---- Direction (Direction.values() order: DOWN, UP, NORTH, SOUTH, WEST, EAST) ----
#define DIR_DOWN 0
#define DIR_UP 1
#define DIR_NORTH 2
#define DIR_SOUTH 3
#define DIR_WEST 4
#define DIR_EAST 5
__device__ __forceinline__ int dirDx(int d) { return d == DIR_WEST ? -1 : (d == DIR_EAST ? 1 : 0); }
__device__ __forceinline__ int dirDy(int d) { return d == DIR_DOWN ? -1 : (d == DIR_UP ? 1 : 0); }
__device__ __forceinline__ int dirDz(int d) { return d == DIR_NORTH ? -1 : (d == DIR_SOUTH ? 1 : 0); }
// Direction.Plane.HORIZONTAL iteration order: NORTH, EAST, SOUTH, WEST
__device__ __forceinline__ int planeHorizontal(int i) { return i == 0 ? DIR_NORTH : (i == 1 ? DIR_EAST : (i == 2 ? DIR_SOUTH : DIR_WEST)); }
// Direction.Plane.VERTICAL: UP, DOWN
__device__ __forceinline__ int planeVertical(int i) { return i == 0 ? DIR_UP : DIR_DOWN; }
__device__ __forceinline__ int dirOpposite(int d) { return d ^ 1; }   // DOWN<->UP, NORTH<->SOUTH, WEST<->EAST

// ---- state helpers (flags come from FullTables, see F_*) ----
__device__ __forceinline__ bool stateIsAir(int s) { return (gFlg[s] & F_AIR) != 0; }
__device__ __forceinline__ bool stateIsFluid(int s) { return (gFlg[s] & F_FLUID) != 0; }

// ---- packed double / int64 words in the feature table ----
__device__ __forceinline__ double ftDouble(const int* p) { return __hiloint2double(p[1], p[0]); }
__device__ __forceinline__ jlong ftLong(const int* p) { return (jlong)(((julong)(uint)p[1] << 32) | (julong)(uint)p[0]); }

// ---- GradientNoise (perms packed 4 per int at rec[0..63], offsets as doubles at rec[64..69]) ----
#define GN_WORDS 70
__device__ __forceinline__ int gnPerm(const int* rec, int i)
{
    int w = (uint)i & 255u;
    return (int)(((uint)rec[w >> 2] >> ((w & 3) * 8)) & 255u);
}
__device__ __forceinline__ double gnWrap(double x)
{
    const double HALF = 16777215.999999998;   // Math.nextDown(1.6777216E7)
    if (x >= -HALF && x < HALF) return x;
    return x - floor(x / 3.3554432E7 + 0.5) * 3.3554432E7;
}
__device__ __forceinline__ float gnGrad(int hash, float x, float y, float z)
{
    int h = hash & 15;
    int gx, gy, gz;
    switch (h) {
    case 0: case 12: gx = 1; gy = 1; gz = 0; break;
    case 1: case 14: gx = -1; gy = 1; gz = 0; break;
    case 2: gx = 1; gy = -1; gz = 0; break;
    case 3: gx = -1; gy = -1; gz = 0; break;
    case 4: gx = 1; gy = 0; gz = 1; break;
    case 5: gx = -1; gy = 0; gz = 1; break;
    case 6: gx = 1; gy = 0; gz = -1; break;
    case 7: gx = -1; gy = 0; gz = -1; break;
    case 8: gx = 0; gy = 1; gz = 1; break;
    case 9: case 13: gx = 0; gy = -1; gz = 1; break;
    case 10: gx = 0; gy = 1; gz = -1; break;
    default: gx = 0; gy = -1; gz = -1; break;   // 11, 15
    }
    float a = (float)gx * x;
    float b = (float)gy * y;
    float c = (float)gz * z;
    float ab = a + b;
    return ab + c;
}
__device__ __forceinline__ float gnLerp(float t, float a, float b) { float d = b - a; float m = t * d; return a + m; }
__device__ __forceinline__ float gnSmooth(float x)
{
    float a = x * 6.0f;
    float b = a - 15.0f;
    float c = x * b;
    float d = c + 10.0f;
    float x2 = x * x;
    float x3 = x2 * x;
    return x3 * d;
}
__device__ __forceinline__ float gnLerp3(float a1, float a2, float a3, float x000, float x100, float x010, float x110, float x001, float x101, float x011, float x111)
{
    float l00 = gnLerp(a1, x000, x100);
    float l10 = gnLerp(a1, x010, x110);
    float l0 = gnLerp(a2, l00, l10);
    float l01 = gnLerp(a1, x001, x101);
    float l11 = gnLerp(a1, x011, x111);
    float l1 = gnLerp(a2, l01, l11);
    return gnLerp(a3, l0, l1);
}
// PerlinNoise.get(x, y, z)
__device__ float perlinGet(const int* rec, double _x, double _y, double _z)
{
    double x = gnWrap(_x) + ftDouble(rec + 64);
    double y = gnWrap(_y) + ftDouble(rec + 66);
    double z = gnWrap(_z) + ftDouble(rec + 68);
    int fx = mthFloor(x), fy = mthFloor(y), fz = mthFloor(z);
    float rx = (float)(x - (double)fx);
    float ry = (float)(y - (double)fy);
    float rz = (float)(z - (double)fz);
    int x0 = gnPerm(rec, fx);
    int x1 = gnPerm(rec, fx + 1);
    int xy00 = gnPerm(rec, x0 + fy);
    int xy01 = gnPerm(rec, x0 + fy + 1);
    int xy10 = gnPerm(rec, x1 + fy);
    int xy11 = gnPerm(rec, x1 + fy + 1);
    float d000 = gnGrad(gnPerm(rec, xy00 + fz), rx, ry, rz);
    float d100 = gnGrad(gnPerm(rec, xy10 + fz), rx - 1.0f, ry, rz);
    float d010 = gnGrad(gnPerm(rec, xy01 + fz), rx, ry - 1.0f, rz);
    float d110 = gnGrad(gnPerm(rec, xy11 + fz), rx - 1.0f, ry - 1.0f, rz);
    float d001 = gnGrad(gnPerm(rec, xy00 + fz + 1), rx, ry, rz - 1.0f);
    float d101 = gnGrad(gnPerm(rec, xy10 + fz + 1), rx - 1.0f, ry, rz - 1.0f);
    float d011 = gnGrad(gnPerm(rec, xy01 + fz + 1), rx, ry - 1.0f, rz - 1.0f);
    float d111 = gnGrad(gnPerm(rec, xy11 + fz + 1), rx - 1.0f, ry - 1.0f, rz - 1.0f);
    float xa = gnSmooth(rx), ya = gnSmooth(ry), za = gnSmooth(rz);
    return gnLerp3(xa, ya, za, d000, d100, d010, d110, d001, d101, d011, d111);
}
// NoiseStack.Perlin.get(x, y, z): record [nLayers, then per layer: freq(lo,hi), amplitude(float bits), perlinRecordOff]
__device__ float noiseStackGet(const int* st, double x, double y, double z)
{
    float value = 0.0f;
    int n = st[0];
    for (int i = 0; i < n; i++) {
        const int* l = st + 1 + i * 4;
        double f = ftDouble(l);
        float amp = __int_as_float(l[2]);
        double lx = x * f, ly = y * f, lz = z * f;
        float s = perlinGet(gFT + l[3], lx, ly, lz);
        float m = amp * s;
        value = value + m;
    }
    return value;
}

// ---- SimplexNoise.get(x, y) (2D), record = GradientNoise record ----
__device__ float simplexGet2(const int* rec, double xin0, double yin0)
{
    const double SQRT_3 = sqrt(3.0);
    const double F2 = 0.5 * (SQRT_3 - 1.0);
    const double G2 = (3.0 - SQRT_3) / 6.0;
    double xin = xin0 + ftDouble(rec + 64);
    double yin = yin0 + ftDouble(rec + 66);
    double s = (xin + yin) * F2;
    int i = mthFloor(xin + s);
    int j = mthFloor(yin + s);
    double t = (double)(i + j) * G2;
    double X0 = (double)i - t;
    double Y0 = (double)j - t;
    double x0 = xin - X0;
    double y0 = yin - Y0;
    int i1, j1;
    if (x0 > y0) { i1 = 1; j1 = 0; } else { i1 = 0; j1 = 1; }
    double x1 = x0 - (double)i1 + G2;
    double y1 = y0 - (double)j1 + G2;
    double x2 = x0 - 1.0 + 2.0 * G2;
    double y2 = y0 - 1.0 + 2.0 * G2;
    int ii = i & 0xFF;
    int jj = j & 0xFF;
    int gi0 = gnPerm(rec, ii + gnPerm(rec, jj)) % 12;
    int gi1 = gnPerm(rec, ii + i1 + gnPerm(rec, jj + j1)) % 12;
    int gi2 = gnPerm(rec, ii + 1 + gnPerm(rec, jj + 1)) % 12;
    double n[3];
    int gis[3] = {gi0, gi1, gi2};
    double xs[3] = {x0, x1, x2}, ys[3] = {y0, y1, y2};
    for (int k = 0; k < 3; k++) {
        double t0 = 0.5 - xs[k] * xs[k] - ys[k] * ys[k] - 0.0 * 0.0;
        double n0;
        if (t0 < 0.0) n0 = 0.0;
        else {
            t0 *= t0;
            int h = gis[k];
            int gx, gy, gz;
            switch (h) {
            case 0: case 12: gx = 1; gy = 1; gz = 0; break;
            case 1: gx = -1; gy = 1; gz = 0; break;
            case 2: gx = 1; gy = -1; gz = 0; break;
            case 3: gx = -1; gy = -1; gz = 0; break;
            case 4: gx = 1; gy = 0; gz = 1; break;
            case 5: gx = -1; gy = 0; gz = 1; break;
            case 6: gx = 1; gy = 0; gz = -1; break;
            case 7: gx = -1; gy = 0; gz = -1; break;
            case 8: gx = 0; gy = 1; gz = 1; break;
            case 9: gx = 0; gy = -1; gz = 1; break;
            case 10: gx = 0; gy = 1; gz = -1; break;
            default: gx = 0; gy = -1; gz = -1; break;
            }
            double dot = (double)gx * xs[k] + (double)gy * ys[k] + (double)gz * 0.0;
            n0 = t0 * t0 * dot;
        }
        n[k] = n0;
    }
    return (float)(70.0 * (n[0] + n[1] + n[2]));
}
