// wgf_misc_plants.cuh - coral features and huge mushrooms of the Misc family: CoralTreeFeature, CoralClawFeature, HugeBrownMushroomFeature,
// HugeRedMushroomFeature (AbstractHugeMushroomFeature). Records written by MiscEncoder.
#pragma once
#include "wgf_misc_util.cuh"

#define FT_CORALTREE 0x30f
#define FT_CORALCLAW 0x310
#define FT_HUGEBROWN 0x311
#define FT_HUGERED 0x312

// Util.shuffle on a small array (Fisher-Yates from the end, nextInt(i))
template <class T> __device__ void mpShuffle(FCtx& c, T* a, int n)
{
    for (int i = n; i > 1; i--) {
        int j = rNextInt(c.r, i);
        T t = a[i - 1];
        a[i - 1] = a[j];
        a[j] = t;
    }
}

// ---------------------------------------------------------------- CoralTreeFeature  [type, placedFeatureOff]
__device__ bool placeCoralTree(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int pf = f[1];
    int x = ox, y = oy, z = oz;
    int trunk = rNextInt(c.r, 3) + 1;
    for (int i = 0; i < trunk; i++) {
        if (!placeNested(c, pf, x, y, z)) return true;
        y++;
    }
    int tx = x, ty = y, tz = z;
    int nBranches = rNextInt(c.r, 3) + 2;
    int dirs[4] = {0, 1, 2, 3};      // Direction.Plane.HORIZONTAL order N E S W (index into MD_HORIZ)
    mpShuffle(c, dirs, 4);
    for (int b = 0; b < nBranches; b++) {
        int d = MD_HORIZ[dirs[b]];
        x = tx + MD_DX[d]; y = ty; z = tz + MD_DZ[d];
        int branchHeight = rNextInt(c.r, 5) + 2;
        int seg = 0;
        for (int j = 0; j < branchHeight && placeNested(c, pf, x, y, z); j++) {
            seg++;
            y++;
            bool mv = (j == 0);
            if (!mv && seg >= 2) { float fl = rNextFloat(c.r); mv = fl < 0.25f; }
            if (mv) { x += MD_DX[d]; z += MD_DZ[d]; seg = 0; }
        }
    }
    return true;
}

// ---------------------------------------------------------------- CoralClawFeature  [type, placedFeatureOff]
__device__ bool placeCoralClaw(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int pf = f[1];
    if (!placeNested(c, pf, ox, oy, oz)) return false;
    int clawH = rNextInt(c.r, 4);                    // index into N E S W
    int nBranches = rNextInt(c.r, 2) + 2;
    int dirs[3] = {clawH, (clawH + 1) & 3, (clawH + 3) & 3};   // clawDirection, clockwise, counter-clockwise
    mpShuffle(c, dirs, 3);
    int clawDir = MD_HORIZ[clawH];
    for (int b = 0; b < nBranches; b++) {
        int bh = dirs[b];
        int bd = MD_HORIZ[bh];
        int x = ox, y = oy, z = oz;
        int sidewayLength = rNextInt(c.r, 2) + 1;
        x += MD_DX[bd]; z += MD_DZ[bd];
        int inway, segDir;
        if (bh == clawH) {
            segDir = clawDir;
            inway = rNextInt(c.r, 3) + 2;
        } else {
            y++;
            int pick = rNextInt(c.r, 2);
            segDir = pick == 0 ? bd : 1;     // {branchDirection, UP}
            inway = rNextInt(c.r, 3) + 3;
        }
        for (int i = 0; i < sidewayLength && placeNested(c, pf, x, y, z); i++) {
            x += MD_DX[segDir]; y += MD_DY[segDir]; z += MD_DZ[segDir];
        }
        int od = mdOpp(segDir);
        x += MD_DX[od]; y += MD_DY[od]; z += MD_DZ[od];
        y++;
        for (int i = 0; i < inway; i++) {
            x += MD_DX[clawDir]; z += MD_DZ[clawDir];
            if (!placeNested(c, pf, x, y, z)) break;
            float fl = rNextFloat(c.r);
            if (fl < 0.25f) y++;
        }
    }
    return true;
}

// ---------------------------------------------------------------- AbstractHugeMushroomFeature
// [type, stemProvider, foliageRadius, canPlaceOn predicate, replaceableByMushroomsSet, leavesSet, capTable[16 (brown) | 32 (red)]]
__device__ __forceinline__ void hmPlaceBlock(FCtx& c, const int* f, int x, int y, int z, int state)
{
    int cur = getBlock(x, y, z);
    if (mAir(cur) || inSet(f[4], cur)) setBlock(c, x, y, z, state);
}
__device__ bool hmPlaceCommon(FCtx& c, const int* f, int ox, int oy, int oz, bool red)
{
    int h = rNextInt(c.r, 3) + 4;
    if (rNextInt(c.r, 12) == 0) h *= 2;
    const int R = f[2];
    // isValidPosition
    int minY = gFC[FC_MINY], maxY = gFC[FC_MINY] + gFC[FC_H] - 1;
    if (!(oy >= minY + 1 && oy + h + 1 <= maxY)) return false;
    if (!evalBlockPredicate(c, f[3], ox, oy - 1, oz)) return false;
    for (int dy = 0; dy <= h; dy++) {
        int radius = 0;
        if (red) { if (dy < h && dy >= h - 3) radius = R; else if (dy == h) radius = R; }
        else radius = dy <= 3 ? 0 : R;
        for (int dx = -radius; dx <= radius; dx++)
            for (int dz = -radius; dz <= radius; dz++) {
                int s = getBlock(ox + dx, oy + dy, oz + dz);
                if (!mAir(s) && !inSet(f[5], s)) return false;
            }
    }
    const int* cap = f + 6;
    // makeCap
    if (!red) {
        for (int dx = -R; dx <= R; dx++)
            for (int dz = -R; dz <= R; dz++) {
                bool minX = dx == -R, maxX = dx == R, minZ = dz == -R, maxZ = dz == R;
                bool xEdge = minX || maxX, zEdge = minZ || maxZ;
                if (!xEdge || !zEdge) {
                    bool west = minX || (zEdge && dx == 1 - R);
                    bool east = maxX || (zEdge && dx == R - 1);
                    bool north = minZ || (xEdge && dz == 1 - R);
                    bool south = maxZ || (xEdge && dz == R - 1);
                    int idx = (west ? 1 : 0) | (east ? 2 : 0) | (north ? 4 : 0) | (south ? 8 : 0);
                    hmPlaceBlock(c, f, ox + dx, oy + h, oz + dz, cap[idx]);
                }
            }
    } else {
        for (int dy = h - 3; dy <= h; dy++) {
            int radius = dy < h ? R : R - 1;
            int center = R - 2;
            for (int dx = -radius; dx <= radius; dx++)
                for (int dz = -radius; dz <= radius; dz++) {
                    bool minX = dx == -radius, maxX = dx == radius, minZ = dz == -radius, maxZ = dz == radius;
                    bool xEdge = minX || maxX, zEdge = minZ || maxZ;
                    if (dy >= h || xEdge != zEdge) {
                        int idx = (dy >= h - 1 ? 1 : 0) | (dx < -center ? 2 : 0) | (dx > center ? 4 : 0) | (dz < -center ? 8 : 0) | (dz > center ? 16 : 0);
                        hmPlaceBlock(c, f, ox + dx, oy + dy, oz + dz, cap[idx]);
                    }
                }
        }
    }
    // placeTrunk
    for (int dy = 0; dy < h; dy++) {
        int st = evalStateProvider(c, f[1], ox, oy, oz);
        hmPlaceBlock(c, f, ox, oy + dy, oz, st);
    }
    return true;
}
