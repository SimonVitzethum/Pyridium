// wgf_tree_misc.cuh - FallenTreeFeature, RootSystemFeature, HugeFungusFeature (family Tree, see wgf_fam_tree.cuh).
//
//   FT_FALLEN 0x202 [type, G, trunkProvider, logLengthNode, sturdyUpSet, nStump, nLog, decorators[nStump + nLog]]
//   FT_ROOTSYSTEM 0x203 [type, treePlacedFeature, requiredVerticalSpace, levelTestDistance, maxLevelDeviation, rootRadius, rootReplaceableSet,
//        rootProvider, rootPlacementAttempts, rootColumnMaxHeight, hangingRootRadius, hangingRootsVerticalSpan, hangingRootProvider,
//        hangingRootPlacementAttempts, allowedVerticalWater, allowedTreePositionPredicate, G, solidSet, lavaSet, hangingRootsBlockSet, sturdyDownSet]
//   FT_FUNGUS 0x204 [type, validBaseSet, stemState, hatState, decorState, replaceablePredicate, planted(0), hatIsNetherWart, replaceableSet,
//        weepingVine age states[3], weepingVinePlant, hatBlockSet (states of the hat block)]
#pragma once
#include "wgf_tree_deco.cuh"

#define FT_FALLEN 0x202
#define FT_ROOTSYSTEM 0x203
#define FT_FUNGUS 0x204

// ---------------------------------------------------------------- FallenTreeFeature
__device__ __noinline__ void trFallenDecorate(FCtx& c, const int* f, unsigned int* logsRel, int nLogs, int ox, int oy, int oz, int firstDeco, int nDeco)
{
    if (nDeco <= 0) return;
    ArenaScope as(c);
    Tree t;
    t.mem = aAlloc(c, TR_WORDS);
    t.c = &c; t.f = f; t.g = gFT + f[1];
    t.tp = (const int*)0; t.fp = (const int*)0; t.rp = (const int*)0;
    t.ox = ox; t.oy = oy; t.oz = oz;
    t.nT = nLogs; t.nR = t.nA = t.nF = 0;
    t.bx0 = t.by0 = t.bz0 = 0x7fffffff;
    t.bx1 = t.by1 = t.bz1 = -0x7fffffff;
    t.extraValid = -1;
    for (int i = 0; i < nLogs; i++) TR_T(t)[i] = logsRel[i];
    trSortLikeContext(t, TR_T(t), t.nT);
    for (int i = 0; i < nDeco; i++) trRunDecorator(t, gFT + f[7 + firstDeco + i]);
}

__device__ bool placeFallenTree(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int* g = gFT + f[1];
    const int trunkProv = f[2];
    const int sturdy = f[4];
    const int nStump = f[5], nLog = f[6];
    // placeStump
    {
        int st = evalStateProvider(c, trunkProv, ox, oy, oz);
        setBlock(c, ox, oy, oz, st);
        // pack relative to the origin like Tree does
        unsigned int u = (unsigned int)((0 + 512) & 1023) | ((unsigned int)((0 + 512) & 1023) << 10) | ((unsigned int)((0 + 512) & 1023) << 20);
        trFallenDecorate(c, f, &u, 1, ox, oy, oz, 0, nStump);
    }
    int dir = rNextInt(c.r, 4);
    int ll = pvInt(gFT, f[3], c.r) - 2;
    int rr = rNextInt(c.r, 2);
    int lx = ox + trHx(dir) * (2 + rr), ly = oy, lz = oz + trHz(dir) * (2 + rr);
    // setGroundHeightForFallenLogStartPos
    ly += 1;
    for (int i = 0; i < 6; i++) {
        bool may = inSet(g[TG_VALID], getBlock(lx, ly, lz)) && inSet(sturdy, getBlock(lx, ly - 1, lz));
        if (may) break;
        ly--;
    }
    // canPlaceEntireFallenLog
    int gap = 0;
    int cx = lx, cz = lz;
    for (int i = 0; i < ll; i++) {
        if (!inSet(g[TG_VALID], getBlock(cx, ly, cz))) return true;
        if (!inSet(sturdy, getBlock(cx, ly - 1, cz))) { if (++gap > 2) return true; }
        else gap = 0;
        cx += trHx(dir);
        cz += trHz(dir);
    }
    // placeFallenLog
    FGUARD(ll <= 16, "FallenTree log length > 16");
    unsigned int rel[16];
    int n = 0;
    int axis = trHaxis(dir);
    for (int i = 0; i < ll; i++) {
        int st = evalStateProvider(c, trunkProv, lx, ly, lz);
        st = trPropSet(g[TG_AXIS], st, axis);
        setBlock(c, lx, ly, lz, st);
        unsigned int u = (unsigned int)((lx - ox + 512) & 1023) | ((unsigned int)((ly - oy + 512) & 1023) << 10) | ((unsigned int)((lz - oz + 512) & 1023) << 20);
        bool dup = false;
        for (int k = 0; k < n; k++) if (rel[k] == u) dup = true;
        if (!dup && n < 16) rel[n++] = u;
        lx += trHx(dir);
        lz += trHz(dir);
    }
    trFallenDecorate(c, f, rel, n, ox, oy, oz, nStump, nLog);
    return true;
}

// ---------------------------------------------------------------- RootSystemFeature
__device__ bool trRsSpaceForTree(FCtx& c, const int* f, int x, int y, int z)
{
    const int* g = gFT + f[16];
    const int reqSpace = f[2], levelTest = f[3], maxDev = f[4], allowedWater = f[14];
    for (int i = 1; i <= reqSpace; i++) {
        int s = getBlock(x, y + i, z);
        if (trIsAir(s)) continue;
        int blocksAboveGround = i + 1;
        if (!(blocksAboveGround <= allowedWater && inSet(g[TG_WATERANY], s))) return false;
    }
    if (levelTest > 0) {
        for (int i = 0; i < 4; i++) {
            // Direction.from2DDataValue: 0 SOUTH 1 WEST 2 NORTH 3 EAST
            int h = (i == 0) ? 2 : (i == 1 ? 3 : (i == 2 ? 0 : 1));
            int cx = x + trHx(h) * levelTest, cz = z + trHz(h) * levelTest;
            int below = getBlock(cx, y - maxDev, cz), above = getBlock(cx, y + maxDev, cz);
            if (trIsAir(below) || !trIsAir(above)) return false;
        }
    }
    return true;
}
__device__ bool placeRootSystem(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!trIsAir(getBlock(ox, oy, oz))) return false;
    int wy = oy;
    bool placedTree = false;
    int yy = 0;
    for (; yy < f[9]; yy++) {
        wy++;
        if (getHeight(HM_WS, ox, oz) < wy) break;
        if (evalBlockPredicate(c, f[15], ox, wy, oz) && trRsSpaceForTree(c, f, ox, wy, oz)) {
            int below = getBlock(ox, wy - 1, oz);
            if (inSet(f[18], below) || !inSet(f[17], below)) break;
            if (placeNested(c, f[1], ox, wy, oz)) {
                // placeDirt(origin, origin.y + y)
                const int rootRadius = f[5], attempts = f[8];
                for (int y = oy; y < oy + yy; y++) {
                    for (int i = 0; i < attempts; i++) {
                        int a = rNextInt(c.r, rootRadius); int b = rNextInt(c.r, rootRadius);
                        int px = ox + (a - b);
                        int d1 = rNextInt(c.r, rootRadius); int d2 = rNextInt(c.r, rootRadius);
                        int pz = oz + (d1 - d2);
                        if (inSet(f[6], getBlock(px, y, pz))) {
                            int st = evalStateProvider(c, f[7], px, y, pz);
                            setBlock(c, px, y, pz, st);
                        }
                    }
                }
                placedTree = true;
                break;
            }
        }
    }
    if (placedTree) {
        // placeRoots (hanging roots)
        for (int i = 0; i < f[13]; i++) {
            int a = rNextInt(c.r, f[10]); int b = rNextInt(c.r, f[10]);
            int px = ox + (a - b);
            int d1 = rNextInt(c.r, f[11]); int d2 = rNextInt(c.r, f[11]);
            int py = oy + (d1 - d2);
            int e1 = rNextInt(c.r, f[10]); int e2 = rNextInt(c.r, f[10]);
            int pz = oz + (e1 - e2);
            if (trIsAir(getBlock(px, py, pz))) {
                int st = evalStateProvider(c, f[12], px, py, pz);
                // canSurvive (HangingRootsBlock: block above has a sturdy down face) && above.isFaceSturdy(DOWN)
                int above = getBlock(px, py + 1, pz);
                bool sturdy = inSet(f[20], above);
                bool survive = inSet(f[19], st) ? sturdy : false;
                if (survive && sturdy) setBlock(c, px, py, pz, st);
            }
        }
    }
    return true;
}

// ---------------------------------------------------------------- HugeFungusFeature
__device__ bool trFungusReplaceable(FCtx& c, const int* f, int x, int y, int z, bool checkPlants)
{
    if (inSet(f[8], getBlock(x, y, z))) return true;
    return checkPlants ? evalBlockPredicate(c, f[5], x, y, z) : false;
}
__device__ void trFungusWeeping(FCtx& c, const int* f, int hx, int hy, int hz)
{
    int py = hy - 1;
    if (!trIsAir(getBlock(hx, py, hz))) return;
    int goal = mthNextInt(c.r, 1, 5);
    if (rNextInt(c.r, 7) == 0) goal *= 2;
    for (int height = 0; height <= goal; height++) {
        if (trIsAir(getBlock(hx, py, hz))) {
            if (height == goal || !trIsAir(getBlock(hx, py - 1, hz))) {
                int age = mthNextInt(c.r, 23, 25);
                setBlock(c, hx, py, hz, f[9 + (age - 23)]);
                break;
            }
            setBlock(c, hx, py, hz, f[12]);
        }
        py--;
    }
}
__device__ void trFungusHatBlock(FCtx& c, const int* f, int x, int y, int z, float decorP, float hatP, float vineP)
{
    float a = rNextFloat(c.r);
    if (a < decorP) { setBlock(c, x, y, z, f[4]); return; }
    float b = rNextFloat(c.r);
    if (b < hatP) {
        setBlock(c, x, y, z, f[3]);
        float v = rNextFloat(c.r);
        if (v < vineP) trFungusWeeping(c, f, x, y, z);
    }
}
__device__ bool placeHugeFungus(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!inSet(f[1], getBlock(ox, oy - 1, oz))) return false;
    int totalHeight = mthNextInt(c.r, 4, 13);
    if (rNextInt(c.r, 12) == 0) totalHeight *= 2;
    if (oy + totalHeight + 1 >= gFC[FC_H]) return false;       // planted fungi are rejected by the encoder
    bool isHuge;
    { float a = rNextFloat(c.r); isHuge = a < 0.06f; }
    setBlock(c, ox, oy, oz, gFC[FC_AIR]);
    // placeStem
    int stemRadius = isHuge ? 1 : 0;
    for (int dx = -stemRadius; dx <= stemRadius; dx++)
        for (int dz = -stemRadius; dz <= stemRadius; dz++) {
            bool corner = isHuge && trIabs(dx) == stemRadius && trIabs(dz) == stemRadius;
            for (int dy = 0; dy < totalHeight; dy++) {
                if (trFungusReplaceable(c, f, ox + dx, oy + dy, oz + dz, true)) {
                    if (corner) { float a = rNextFloat(c.r); if (a < 0.1f) setBlock(c, ox + dx, oy + dy, oz + dz, f[2]); }
                    else setBlock(c, ox + dx, oy + dy, oz + dz, f[2]);
                }
            }
        }
    // placeHat
    bool placeVines = f[7] != 0;
    int hatHeight;
    { int a = rNextInt(c.r, 1 + totalHeight / 3) + 5; hatHeight = a < totalHeight ? a : totalHeight; }
    int hatStartY = totalHeight - hatHeight;
    for (int dy = hatStartY; dy <= totalHeight; dy++) {
        int rr = rNextInt(c.r, 3);
        int radius = dy < totalHeight - rr ? 2 : 1;
        if (hatHeight > 8 && dy < hatStartY + 4) radius = 3;
        if (isHuge) radius++;
        for (int dx = -radius; dx <= radius; dx++)
            for (int dz = -radius; dz <= radius; dz++) {
                bool edgeX = dx == -radius || dx == radius, edgeZ = dz == -radius || dz == radius;
                bool inside = !edgeX && !edgeZ && dy != totalHeight;
                bool corner = edgeX && edgeZ;
                bool hatBottom = dy < hatStartY + 3;
                int x = ox + dx, y = oy + dy, z = oz + dz;
                if (trFungusReplaceable(c, f, x, y, z, false)) {
                    if (hatBottom) {
                        if (!inside) {
                            if (inSet(f[13], getBlock(x, y - 1, z))) setBlock(c, x, y, z, f[3]);
                            else {
                                float a = rNextFloat(c.r);
                                if ((double)a < 0.15) {
                                    setBlock(c, x, y, z, f[3]);
                                    if (placeVines) { int b = rNextInt(c.r, 11); if (b == 0) trFungusWeeping(c, f, x, y, z); }
                                }
                            }
                        }
                    } else if (inside) trFungusHatBlock(c, f, x, y, z, 0.1f, 0.2f, placeVines ? 0.1f : 0.0f);
                    else if (corner) trFungusHatBlock(c, f, x, y, z, 0.01f, 0.7f, placeVines ? 0.083f : 0.0f);
                    else trFungusHatBlock(c, f, x, y, z, 5.0E-4f, 0.98f, placeVines ? 0.07f : 0.0f);
                }
            }
    }
    return true;
}
