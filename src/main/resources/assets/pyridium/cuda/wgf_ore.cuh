// wgf_ore.cuh - OreFeature (Feature type FT_ORE). Record: [type, size, discardChanceBits, nTargets, (ruleOff, state)*]
#pragma once
#include "wgf_core.cuh"

#define FT_ORE 1

__device__ __forceinline__ int mthCeilF(float v) { int i = (int)v; return v > (float)i ? i + 1 : i; }

__device__ bool placeOre(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int size = f[1];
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
    for (int xp = xStart; xp <= xStart + sizeXZ; xp++)
        for (int zp = zStart; zp <= zStart + sizeXZ; zp++)
            if (yStart <= getHeight(HM_OFWG, xp, zp)) goto doPlace;
    return false;
doPlace:;
    int placed = 0;
    unsigned int tested[320];
    int nbits = sizeXZ * sizeY * sizeXZ;
    int nw = (nbits + 31) >> 5;
    for (int i = 0; i < nw; i++) tested[i] = 0;
    double data[64 * 4];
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
    for (int i1 = 0; i1 < size - 1; i1++) {
        if (!(data[i1 * 4 + 3] <= 0.0)) {
            for (int i2 = i1 + 1; i2 < size; i2++) {
                if (!(data[i2 * 4 + 3] <= 0.0)) {
                    double dx = data[i1 * 4] - data[i2 * 4];
                    double dy = data[i1 * 4 + 1] - data[i2 * 4 + 1];
                    double dz = data[i1 * 4 + 2] - data[i2 * 4 + 2];
                    double dr = data[i1 * 4 + 3] - data[i2 * 4 + 3];
                    if (dr * dr > dx * dx + dy * dy + dz * dz) {
                        if (dr > 0.0) data[i2 * 4 + 3] = -1.0; else data[i1 * 4 + 3] = -1.0;
                    }
                }
            }
        }
    }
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
        for (int x = xMin; x <= xMax; x++) {
            double xd = ((double)x + 0.5 - xx) / r;
            if (xd * xd < 1.0) {
                for (int y = yMin; y <= yMax; y++) {
                    double yd = ((double)y + 0.5 - yy) / r;
                    if (xd * xd + yd * yd < 1.0) {
                        for (int z = zMin; z <= zMax; z++) {
                            double zd = ((double)z + 0.5 - zz) / r;
                            if (xd * xd + yd * yd + zd * zd < 1.0 && !outsideBuildHeight(y)) {
                                int bi = x - xStart + (y - yStart) * sizeXZ + (z - zStart) * sizeXZ * sizeY;
                                if (!((tested[bi >> 5] >> (bi & 31)) & 1u)) {
                                    tested[bi >> 5] |= 1u << (bi & 31);
                                    if (canWrite(c, x, z)) {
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
                                            if (ok) { setBlockRaw(x, y, z, tg[1]); placed++; break; }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return placed > 0;
}
