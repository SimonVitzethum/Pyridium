// wgf_misc_biome.cuh - Biome.getTemperature / warmEnoughToRain / shouldFreeze for the Misc family (lakes, icebergs ...).
// Table record (written by MiscEncoder.biomeTable): [nBiomes, noiseBlockOff, (baseTemperatureBits, temperatureModifierKind)*nBiomes]
// kind: 0 NONE, 1 FROZEN. Noise block: [TEMPERATURE_NOISE perms(256), BIOME_INFO_NOISE perms(256),
//   3 x FROZEN_TEMPERATURE_NOISE layers (perms(256), frequency lo, frequency hi, amplitude bits)] (Simplex noise, noise offset discarded = 0).
#pragma once
#include "wgf_core.cuh"

__device__ __constant__ int MB_GRAD[12][3] = {{1, 1, 0}, {-1, 1, 0}, {1, -1, 0}, {-1, -1, 0}, {1, 0, 1}, {-1, 0, 1},
                                                {1, 0, -1}, {-1, 0, -1}, {0, 1, 1}, {0, -1, 1}, {0, 1, -1}, {0, -1, -1}};

__device__ __forceinline__ int mbPerm(const int* perms, int x) { return perms[x & 0xFF] & 0xFF; }
__device__ __forceinline__ double mbCorner(int index, double x, double y, double base)
{
    double t0 = base - x * x - y * y - 0.0 * 0.0;
    if (t0 < 0.0) return 0.0;
    t0 *= t0;
    double dot = (double)MB_GRAD[index][0] * x + (double)MB_GRAD[index][1] * y + (double)MB_GRAD[index][2] * 0.0;
    return t0 * t0 * dot;
}
// SimplexNoise.get(x, y) (2D) with offset 0
__device__ float mbSimplex2(const int* perms, double xin, double yin)
{
    const double SQRT_3 = sqrt(3.0);
    const double F2 = 0.5 * (SQRT_3 - 1.0);
    const double G2 = (3.0 - SQRT_3) / 6.0;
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
    int ii = i & 0xFF, jj = j & 0xFF;
    int gi0 = mbPerm(perms, ii + mbPerm(perms, jj)) % 12;
    int gi1 = mbPerm(perms, ii + i1 + mbPerm(perms, jj + j1)) % 12;
    int gi2 = mbPerm(perms, ii + 1 + mbPerm(perms, jj + 1)) % 12;
    double n0 = mbCorner(gi0, x0, y0, 0.5);
    double n1 = mbCorner(gi1, x1, y1, 0.5);
    double n2 = mbCorner(gi2, x2, y2, 0.5);
    return (float)(70.0 * (n0 + n1 + n2));
}

// Biome.TemperatureModifier.modifyTemperature(pos, base)
__device__ float mbModifyTemperature(const int* tbl, int kind, int x, int z, float base)
{
    if (kind == 0) return base;
    const int* nz = gFT + tbl[1];
    double fx = (double)x * 0.05, fz = (double)z * 0.05;
    float value = 0.0f;
    for (int l = 0; l < 3; l++) {
        const int* L = nz + 512 + l * 259;
        double freq = __longlong_as_double((jlong)((julong)(uint)L[256] | ((julong)(uint)L[257] << 32)));
        float amp = __int_as_float(L[258]);
        float g = mbSimplex2(L, fx * freq, fz * freq);
        value += amp * g;
    }
    double large = (double)(value * 7.0f);
    double edge = (double)mbSimplex2(nz + 256, (double)x * 0.2, (double)z * 0.2);
    double icePatches = large + edge;
    if (icePatches < 0.3) {
        double small = (double)mbSimplex2(nz + 256, (double)x * 0.09, (double)z * 0.09);
        if (small < 0.8) return 0.2f;
    }
    return base;
}

// Biome.getTemperature(pos) = getHeightAdjustedTemperature(pos, seaLevel) of the biome at pos (Level.getBiome)
__device__ float mbTemperature(const int* tbl, int x, int y, int z)
{
    int b = biomeAt(x, y, z);
    float base = __int_as_float(tbl[2 + b * 2]);
    int kind = tbl[3 + b * 2];
    float adj = mbModifyTemperature(tbl, kind, x, z, base);
    int snowLevel = gFC[FC_SEA] + 17;
    if (y > snowLevel) {
        const int* nz = gFT + tbl[1];
        float v = mbSimplex2(nz, (double)((float)x / 8.0f), (double)((float)z / 8.0f)) * 8.0f;
        return adj - (v + (float)y - (float)snowLevel) * 0.05f / 40.0f;
    }
    return adj;
}
__device__ __forceinline__ bool mbWarmEnoughToRain(const int* tbl, int x, int y, int z) { return mbTemperature(tbl, x, y, z) >= 0.15f; }

// Biome.shouldFreeze(level, pos, checkNeighbors = false); block light is 0 during decoration (< 10). candSet: states with fluid == WATER and a LiquidBlock
__device__ bool miscShouldFreezeNoNeighbors(int tblOff, int candSet, int x, int y, int z)
{
    const int* tbl = gFT + tblOff;
    if (mbWarmEnoughToRain(tbl, x, y, z)) return false;
    if (!outsideBuildHeight(y)) {
        if (inSet(candSet, getBlock(x, y, z))) return true;
    }
    return false;
}
