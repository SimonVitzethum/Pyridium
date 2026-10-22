// wgf_ore.cuh - OreFeature (Feature type FT_ORE). Record: [type, size, discardChanceBits, nTargets, (ruleOff, state)*]
#pragma once
#include "wgf_core.cuh"

#define FT_ORE 1

__device__ __forceinline__ int mthCeilF(float v) { int i = (int)v; return v > (float)i ? i + 1 : i; }

// RuleTest tree contains a random leaf (RandomBlockMatchTest / RandomBlockStateMatchTest draw a float when they match)
__device__ bool ruleHasRandom(int off)
{
    const int* r = gFT + off;
    switch (r[0]) {
    case 2: return true;
    case 4: case 5: { for (int i = 0; i < r[1]; i++) if (ruleHasRandom(r[2 + i])) return true; return false; }
    case 6: return ruleHasRandom(r[1]);
    }
    return false;
}

// OreFeature.canPlaceOre for the targets in order; true = placed (state written)
__device__ bool oreTryBlock(FCtx& c, const int* f, float discard, int x, int y, int z)
{
    const int nt = f[3];
    int bs = getBlock(x, y, z);
    for (int t = 0; t < nt; t++) {
        const int* tg = f + 4 + t * 2;
        if (!ruleEval(c, tg[0], bs, x, y, z)) continue;
        bool ok;
        if (discard <= 0.0f) ok = true;
        else if (discard >= 1.0f) ok = false;
        else { float nf = rNextFloat(c.r); ok = nf >= discard; }
        if (!ok) {
            // !isAdjacentToAir
            ok = true;
            const int ox6[6] = {0, 0, 0, 0, -1, 1}, oy6[6] = {-1, 1, 0, 0, 0, 0}, oz6[6] = {0, 0, -1, 1, 0, 0};
            for (int d = 0; d < 6 && ok; d++)
                if (gFlg[getBlock(x + ox6[d], y + oy6[d], z + oz6[d])] & F_AIR) ok = false;
        }
        if (ok) { setBlockRaw(x, y, z, tg[1]); return true; }
    }
    return false;
}

// OreFeature.place / doPlace, lockstep warp: the random draws of the setup run redundantly on all lanes; the overlap pruning and the
// block loop of every sphere are split over the lanes. Features whose per-block test draws random numbers (discard chance in (0, 1),
// random rule tests) visit the candidate blocks of a sphere serially in Vanilla's x, y, z order (ballot order), so the draws match.
// Per block the ellipsoid test runs in float relative to the sphere (Vanilla: double); boundary blocks may rarely differ.
__device__ bool placeOre(FCtx& c, const int* f, int ox, int oy, int oz)
{
    unsigned int* tested = warpScratch();
    const int lane = laneId();
    const int size = f[1];
    FGUARD(size <= 64, "ore size > 64");
    const float discard = fbits(f[2]);
    const int nt = f[3];
    float dir = rNextFloat(c.r) * 3.1415927f;
    float spreadXY = (float)size / 8.0f;
    int maxRadius = mthCeilF(((float)size / 16.0f * 2.0f + 1.0f) / 2.0f);
    double sd = sin((double)dir), cd = cos((double)dir);
    double x0 = (double)ox + sd * (double)spreadXY;
    double x1 = (double)ox - sd * (double)spreadXY;
    double z0 = (double)oz + cd * (double)spreadXY;
    double z1 = (double)oz - cd * (double)spreadXY;
    int ra = rNextInt(c.r, 3);
    double y0 = (double)(oy + ra - 2);
    int rb = rNextInt(c.r, 3);
    double y1 = (double)(oy + rb - 2);
    int xStart = ox - mthCeilF(spreadXY) - maxRadius;
    int yStart = oy - 2 - maxRadius;
    int zStart = oz - mthCeilF(spreadXY) - maxRadius;
    int sizeXZ = 2 * (mthCeilF(spreadXY) + maxRadius);
    int sizeY = 2 * (2 + maxRadius);
    {
        int side = sizeXZ + 1;
        bool hit = false;
        for (int k = lane; k < side * side && !hit; k += 32)
            if (yStart <= getHeight(HM_OFWG, xStart + k / side, zStart + k % side)) hit = true;
        if (!__any_sync(WFULL, hit)) return false;
    }
    bool serial = discard > 0.0f && discard < 1.0f;
    for (int t = 0; t < nt && !serial; t++) serial = ruleHasRandom(f[4 + t * 2]);
    int nbits = sizeXZ * sizeY * sizeXZ;
    int nw = (nbits + 31) >> 5;
    if (nw > 320) nw = 320;
    for (int i = lane; i < nw; i += 32) tested[i] = 0;
    __syncwarp();
    ArenaScope as(c);
    double* data = (double*)aAlloc(c, 64 * 4 * 2);
    for (int i = 0; i < size; i++) {
        float step = (float)i / (float)size;
        double xx = x0 + (double)step * (x1 - x0);
        double yy = y0 + (double)step * (y1 - y0);
        double zz = z0 + (double)step * (z1 - z0);
        double nd = rNextDouble(c.r);
        double ss = nd * (double)size / 16.0;
        float sn = mthSin((double)(3.1415927f * step));
        double r = (((double)(sn + 1.0f)) * ss + 1.0) / 2.0;
        data[i * 4] = xx; data[i * 4 + 1] = yy; data[i * 4 + 2] = zz; data[i * 4 + 3] = r;
    }
    // overlap pruning: for a fixed i1 the i2 are independent; once i1 is removed (r = -1) nothing else changes in its row
    for (int i1 = 0; i1 < size - 1; i1++) {
        if (data[i1 * 4 + 3] <= 0.0) continue;
        for (int b = i1 + 1; b < size; b += 32) {
            int i2 = b + lane;
            bool killI2 = false, killI1 = false;
            if (i2 < size && !(data[i2 * 4 + 3] <= 0.0)) {
                double dx = data[i1 * 4] - data[i2 * 4];
                double dy = data[i1 * 4 + 1] - data[i2 * 4 + 1];
                double dz = data[i1 * 4 + 2] - data[i2 * 4 + 2];
                double dr = data[i1 * 4 + 3] - data[i2 * 4 + 3];
                if (dr * dr > dx * dx + dy * dy + dz * dz) {
                    if (dr > 0.0) killI2 = true; else killI1 = true;
                }
            }
            unsigned int k1 = __ballot_sync(WFULL, killI1);
            unsigned int k2 = __ballot_sync(WFULL, killI2);
            if (k1) k2 &= (1u << (__ffs((int)k1) - 1)) - 1u;      // kills after the first removal of i1 do not happen
            while (k2) {
                int bit = __ffs((int)k2) - 1;
                k2 &= k2 - 1;
                data[(b + bit) * 4 + 3] = -1.0;
            }
            if (k1) { data[i1 * 4 + 3] = -1.0; break; }
        }
    }
    int placed = 0;
    for (int i = 0; i < size; i++) {
        double r = data[i * 4 + 3];
        if (r < 0.0) continue;
        double xx = data[i * 4], yy = data[i * 4 + 1], zz = data[i * 4 + 2];
        int xMin = mthFloor(xx - r); if (xMin < xStart) xMin = xStart;
        int yMin = mthFloor(yy - r); if (yMin < yStart) yMin = yStart;
        int zMin = mthFloor(zz - r); if (zMin < zStart) zMin = zStart;
        int xMax = mthFloor(xx + r); if (xMax < xMin) xMax = xMin;
        int yMax = mthFloor(yy + r); if (yMax < yMin) yMax = yMin;
        int zMax = mthFloor(zz + r); if (zMax < zMin) zMax = zMin;
        const int ny = yMax - yMin + 1, nz = zMax - zMin + 1, nyz = ny * nz, tot = (xMax - xMin + 1) * nyz;
        const float rf = (float)r;
        const float bx = (float)((double)xMin + 0.5 - xx), by = (float)((double)yMin + 0.5 - yy), bz = (float)((double)zMin + 0.5 - zz);
        for (int base = 0; base < tot; base += 32) {
            int k = base + lane;
            bool cand = false;
            int x = 0, y = 0, z = 0;
            if (k < tot) {
                int ix = k / nyz, rem = k - ix * nyz, iy = rem / nz, iz = rem - iy * nz;
                x = xMin + ix; y = yMin + iy; z = zMin + iz;
                float xd = (bx + (float)ix) / rf, yd = (by + (float)iy) / rf, zd = (bz + (float)iz) / rf;
                if (xd * xd + yd * yd + zd * zd < 1.0f && !outsideBuildHeight(y)) {
                    int bi = x - xStart + (y - yStart) * sizeXZ + (z - zStart) * sizeXZ * sizeY;
                    unsigned int bit = 1u << (bi & 31);
                    if (!(atomicOr(&tested[bi >> 5], bit) & bit)) cand = canWrite(c, x, z);
                }
            }
            if (!serial) {
                bool ok = cand && oreTryBlock(c, f, discard, x, y, z);
                placed += __popc(__ballot_sync(WFULL, ok));
            } else {
                unsigned int m = __ballot_sync(WFULL, cand);
                while (m) {
                    int src = __ffs((int)m) - 1;
                    m &= m - 1;
                    int bx2 = __shfl_sync(WFULL, x, src), by2 = __shfl_sync(WFULL, y, src), bz2 = __shfl_sync(WFULL, z, src);
                    if (oreTryBlock(c, f, discard, bx2, by2, bz2)) placed++;
                }
            }
            __syncwarp();
        }
    }
    return placed > 0;
}
