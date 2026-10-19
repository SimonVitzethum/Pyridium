// wgf_misc_nether.cuh - nether style features of the Misc family: ScatteredOreFeature, ReplaceBlobsFeature, DeltaFeature, SteppedColumnClusterFeature,
// FillLayerFeature. Records written by MiscEncoder.
#pragma once
#include "wgf_misc_util.cuh"

#define FT_SCATTERED_ORE 0x315
#define FT_REPLACE_BLOBS 0x316
#define FT_DELTA 0x317
#define FT_STEPPED_COLUMN 0x318
#define FT_FILL_LAYER 0x319

// Math.round(float): closest int, ties towards +infinity (exact: floor(a + 0.5))
__device__ __forceinline__ int mjRoundF(float a)
{
    float fl = floorf(a);
    float diff = a - fl;          // exact in float
    return (int)fl + (diff >= 0.5f ? 1 : 0);
}

// ---------------------------------------------------------------- ScatteredOreFeature  [type, size, discardBits, nTargets, (ruleOff, state)*]
__device__ bool placeScatteredOre(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int size = f[1];
    const float discard = fbits(f[2]);
    const int nt = f[3];
    int tries = rNextInt(c.r, size + 1);
    for (int i = 0; i < tries; i++) {
        int maxd = i < 7 ? i : 7;
        int xd, yd, zd;
        { float a = rNextFloat(c.r); float b = rNextFloat(c.r); xd = mjRoundF((a - b) * (float)maxd); }
        { float a = rNextFloat(c.r); float b = rNextFloat(c.r); yd = mjRoundF((a - b) * (float)maxd); }
        { float a = rNextFloat(c.r); float b = rNextFloat(c.r); zd = mjRoundF((a - b) * (float)maxd); }
        int x = ox + xd, y = oy + yd, z = oz + zd;
        int bs = getBlock(x, y, z);
        for (int t = 0; t < nt; t++) {
            const int* tg = f + 4 + t * 2;
            if (!ruleEval(c, tg[0], bs, x, y, z)) continue;
            bool ok;
            if (discard <= 0.0f) ok = true;
            else if (discard >= 1.0f) ok = false;
            else { float nf = rNextFloat(c.r); ok = nf >= discard; }
            if (!ok) {
                ok = true;
                for (int d = 0; d < 6 && ok; d++)
                    if (mAir(getBlockRel(x, y, z, d))) ok = false;
            }
            if (ok) { setBlock(c, x, y, z, tg[1]); break; }
        }
    }
    return true;
}

// BlockPos.withinBoxByManhattanDistance order (see the loops below): for depth: for x: for y: z = depth-|x|-|y| (then mirrored -z if != 0)

// ---------------------------------------------------------------- ReplaceBlobsFeature  [type, targetSet, replaceState, radiusNode]
__device__ bool placeReplaceBlobs(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int minY = gFC[FC_MINY], maxY = gFC[FC_MINY] + gFC[FC_H] - 1;
    int cy = oy < minY + 1 ? minY + 1 : (oy > maxY ? maxY : oy);
    bool found = false;
    while (cy > minY + 1) {
        if (inSet(f[1], getBlock(ox, cy, oz))) { found = true; break; }
        cy--;
    }
    if (!found) return false;
    int rx = pvInt(gFT, f[3], c.r);
    int ry = pvInt(gFT, f[3], c.r);
    int rz = pvInt(gFT, f[3], c.r);
    int maxR = rx > (ry > rz ? ry : rz) ? rx : (ry > rz ? ry : rz);
    bool replaced = false;
    bool stop = false;
    for (int md = 0; md <= rx + ry + rz && !stop; md++) {
        if (md > maxR) break;
        int mmx = rx < md ? rx : md;
        for (int mx = -mmx; mx <= mmx; mx++) {
            int ax = mx < 0 ? -mx : mx;
            int mmy = ry < md - ax ? ry : md - ax;
            for (int my = -mmy; my <= mmy; my++) {
                int ay = my < 0 ? -my : my;
                int mz = md - ax - ay;
                if (mz <= rz) {
                    for (int s = 0; s < (mz != 0 ? 2 : 1); s++) {
                        int px = ox + mx, py = cy + my, pz = oz + (s == 0 ? mz : -mz);
                        if (inSet(f[1], getBlock(px, py, pz))) { setBlock(c, px, py, pz, f[2]); replaced = true; }
                    }
                }
            }
        }
    }
    return replaced;
}

// ---------------------------------------------------------------- DeltaFeature
// [type, contentsBlockSet, contentsState, rimState, sizeNode, rimSizeNode, cannotReplaceSet]
__device__ bool deltaIsClear(const int* f, int x, int y, int z)
{
    int st = getBlock(x, y, z);
    if (inSet(f[1], st)) return false;
    if (inSet(f[6], st)) return false;
    for (int d = 0; d < 6; d++) {
        bool air = mAir(getBlockRel(x, y, z, d));
        if ((air && d != 1) || (!air && d == 1)) return false;
    }
    return true;
}
__device__ bool placeDelta(FCtx& c, const int* f, int ox, int oy, int oz)
{
    bool anyPlaced = false;
    double dd = rNextDouble(c.r);
    bool spawnRim = dd < 0.9;
    int rimX = 0, rimZ = 0;
    if (spawnRim) rimX = pvInt(gFT, f[5], c.r);
    if (spawnRim) rimZ = pvInt(gFT, f[5], c.r);
    bool hasRim = spawnRim && rimX != 0 && rimZ != 0;
    int rx = pvInt(gFT, f[4], c.r);
    int rz = pvInt(gFT, f[4], c.r);
    int limit = rx > rz ? rx : rz;
    for (int md = 0; md <= rx + rz; md++) {
        if (md > limit) break;
        int mmx = rx < md ? rx : md;
        for (int mx = -mmx; mx <= mmx; mx++) {
            int ax = mx < 0 ? -mx : mx;
            int mmy = 0 < md - ax ? 0 : md - ax;
            for (int my = -mmy; my <= mmy; my++) {
                int ay = my < 0 ? -my : my;
                int mz = md - ax - ay;
                if (mz <= rz) {
                    for (int s = 0; s < (mz != 0 ? 2 : 1); s++) {
                        int px = ox + mx, py = oy + my, pz = oz + (s == 0 ? mz : -mz);
                        if (deltaIsClear(f, px, py, pz)) {
                            if (hasRim) { anyPlaced = true; setBlock(c, px, py, pz, f[3]); }
                            int qx = px + rimX, qz = pz + rimZ;
                            if (deltaIsClear(f, qx, py, qz)) { anyPlaced = true; setBlock(c, qx, py, qz, f[2]); }
                        }
                    }
                }
            }
        }
    }
    return anyPlaced;
}

// ---------------------------------------------------------------- SteppedColumnClusterFeature
// [type, blockProvider, continueThroughPred, canReplacePred, cannotPlaceOnSet, clusterReachNode, columnCountNode, columnReachNode, heightNode]
__device__ bool scCanPlaceAt(FCtx& c, const int* f, int x, int y, int z)
{
    if (!evalBlockPredicate(c, f[3], x, y, z)) return false;
    int below = getBlock(x, y - 1, z);
    return !mAir(below) && !inSet(f[4], below);
}
__device__ bool scPlaceColumn(FCtx& c, const int* f, int ox, int oy, int oz, int columnHeight, int reach)
{
    bool placedAny = false;
    for (int z = oz - reach; z <= oz + reach; z++)
        for (int x = ox - reach; x <= ox + reach; x++) {
            int y = oy;
            int ddx = x - ox, ddz = z - oz;
            int stepLimit = (ddx < 0 ? -ddx : ddx) + (ddz < 0 ? -ddz : ddz);
            bool have = false;
            int cx = x, cy = y, cz = z;
            if (evalBlockPredicate(c, f[3], x, y, z)) {
                // findSurface
                int limit = stepLimit;
                while (cy > gFC[FC_MINY] + 1 && limit > 0) {
                    limit--;
                    if (scCanPlaceAt(c, f, cx, cy, cz)) { have = true; break; }
                    cy--;
                }
            } else {
                // findAir
                int limit = stepLimit;
                int maxY = gFC[FC_MINY] + gFC[FC_H] - 1;
                while (cy <= maxY && limit > 0) {
                    limit--;
                    int st = getBlock(cx, cy, cz);
                    if (inSet(f[4], st)) { have = false; break; }
                    if (mAir(st)) { have = true; break; }
                    cy++;
                }
            }
            if (have) {
                int blocksY = columnHeight - stepLimit / 2;
                while (blocksY >= 0) {
                    if (evalBlockPredicate(c, f[3], cx, cy, cz)) {
                        int st = evalStateProvider(c, f[1], cx, cy, cz);
                        setBlock(c, cx, cy, cz, st);
                        cy++;
                        placedAny = true;
                    } else {
                        if (!evalBlockPredicate(c, f[2], cx, cy, cz)) break;
                        cy++;
                    }
                    blocksY--;
                }
            }
        }
    return placedAny;
}
__device__ bool placeSteppedColumn(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!scCanPlaceAt(c, f, ox, oy, oz)) return false;
    int columnHeight = pvInt(gFT, f[8], c.r);
    int cr = pvInt(gFT, f[5], c.r);
    int clusterReach = columnHeight < cr ? columnHeight : cr;
    int count = pvInt(gFT, f[6], c.r);
    bool placed = false;
    for (int i = 0; i < count; i++) {
        int rx = rNextInt(c.r, 2 * clusterReach + 1);
        int ry = rNextInt(c.r, 1);
        int rz = rNextInt(c.r, 2 * clusterReach + 1);
        int px = ox - clusterReach + rx, py = oy + ry, pz = oz - clusterReach + rz;
        int ddx = px - ox, ddz = pz - oz;
        int dist = (ddx < 0 ? -ddx : ddx) + (py - oy < 0 ? oy - py : py - oy) + (ddz < 0 ? -ddz : ddz);
        int blocksToPlaceY = columnHeight - dist;
        if (blocksToPlaceY >= 0) {
            int reach = pvInt(gFT, f[7], c.r);
            placed |= scPlaceColumn(c, f, px, py, pz, blocksToPlaceY, reach);
        }
    }
    return placed;
}

// ---------------------------------------------------------------- FillLayerFeature  [type, height, state]
__device__ bool placeFillLayer(FCtx& c, const int* f, int ox, int oy, int oz)
{
    for (int dx = 0; dx < 16; dx++)
        for (int dz = 0; dz < 16; dz++) {
            int x = ox + dx, z = oz + dz;
            int y = gFC[FC_MINY] + f[1];
            if (mAir(getBlock(x, y, z))) setBlock(c, x, y, z, f[2]);
        }
    return true;
}

// ---------------------------------------------------------------- End features
#define FT_END_ISLAND 0x31a
#define FT_VOID_PLATFORM 0x31b
#define FT_END_PLATFORM 0x31c

// EndIslandFeature [type, endStoneState]
__device__ bool placeEndIsland(FCtx& c, const int* f, int ox, int oy, int oz)
{
    float size = (float)rNextInt(c.r, 3) + 4.0f;
    for (int y = 0; size > 0.5f; y--) {
        int xlo = mthFloor((double)(-size)), xhi = mthCeilFl(size);
        for (int x = xlo; x <= xhi; x++)
            for (int z = xlo; z <= xhi; z++) {
                float lim = (size + 1.0f) * (size + 1.0f);
                if ((float)(x * x + z * z) <= lim) setBlock(c, ox + x, oy + y, oz + z, f[1]);
            }
        int d = rNextInt(c.r, 2);
        size -= (float)d + 0.5f;
    }
    return true;
}

// VoidStartPlatformFeature [type, cobblestoneState, stoneState]; platform offset (8, 3, 8) is a constant of the Vanilla class
__device__ bool placeVoidStartPlatform(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int cx = ox >> 4, cz = oz >> 4;
    int dx = cx < 0 ? -cx : cx, dz = cz < 0 ? -cz : cz;
    if ((dx > dz ? dx : dz) > 1) return true;
    int py = oy + 3;
    for (int z = cz * 16; z <= cz * 16 + 15; z++)
        for (int x = cx * 16; x <= cx * 16 + 15; x++) {
            int ax = (8 - x) < 0 ? x - 8 : 8 - x, az = (8 - z) < 0 ? z - 8 : 8 - z;
            if ((ax > az ? ax : az) <= 16) setBlock(c, x, py, z, (x == 8 && z == 8) ? f[1] : f[2]);
        }
    return true;
}

// EndPlatformFeature [type, obsidianSet, airSet, obsidianState, airState]
__device__ bool placeEndPlatform(FCtx& c, const int* f, int ox, int oy, int oz)
{
    for (int dz = -2; dz <= 2; dz++)
        for (int dx = -2; dx <= 2; dx++)
            for (int dy = -1; dy < 3; dy++) {
                int x = ox + dx, y = oy + dy, z = oz + dz;
                int set = dy == -1 ? f[1] : f[2];
                if (!inSet(set, getBlock(x, y, z))) setBlock(c, x, y, z, dy == -1 ? f[3] : f[4]);
            }
    return true;
}

// ---------------------------------------------------------------- ChorusPlantFeature
// [type, supportsSet, chorusPlantSet, chorusFlowerSet, flowerAge5State, plantByConnections[64] (down 1, up 2, north 4, east 8, south 16, west 32)]
#define FT_CHORUS 0x314
__device__ void chSet(FCtx& c, const int* f, int x, int y, int z)
{
    int down = getBlock(x, y - 1, z), up = getBlock(x, y + 1, z);
    int n = getBlock(x, y, z - 1), e = getBlock(x + 1, y, z), s = getBlock(x, y, z + 1), w = getBlock(x - 1, y, z);
    int m = 0;
    if (inSet(f[2], down) || inSet(f[3], down) || inSet(f[1], down)) m |= 1;
    if (inSet(f[2], up) || inSet(f[3], up)) m |= 2;
    if (inSet(f[2], n) || inSet(f[3], n)) m |= 4;
    if (inSet(f[2], e) || inSet(f[3], e)) m |= 8;
    if (inSet(f[2], s) || inSet(f[3], s)) m |= 16;
    if (inSet(f[2], w) || inSet(f[3], w)) m |= 32;
    setBlock(c, x, y, z, f[5 + m]);
}
__device__ bool chAllEmpty(int x, int y, int z, int ignore)
{
    for (int h = 0; h < 4; h++) {
        int d = MD_HORIZ[h];
        if (d != ignore && !mAir(getBlock(x + MD_DX[d], y, z + MD_DZ[d]))) return false;
    }
    return true;
}
__device__ void chGrow(FCtx& c, const int* f, int cx, int cy, int cz, int sx, int sz, int maxSpread, int depth)
{
    int height = rNextInt(c.r, 4) + 1;
    if (depth == 0) height++;
    for (int i = 0; i < height; i++) {
        int ty = cy + i + 1;
        if (!chAllEmpty(cx, ty, cz, -1)) return;
        chSet(c, f, cx, ty, cz);
        chSet(c, f, cx, ty - 1, cz);
    }
    bool placedStem = false;
    if (depth < 4) {
        int stems = rNextInt(c.r, 4);
        if (depth == 0) stems++;
        for (int i = 0; i < stems; i++) {
            int d = MD_HORIZ[rNextInt(c.r, 4)];
            int tx = cx + MD_DX[d], ty = cy + height, tz = cz + MD_DZ[d];
            if ((tx - sx < 0 ? sx - tx : tx - sx) < maxSpread && (tz - sz < 0 ? sz - tz : tz - sz) < maxSpread && mAir(getBlock(tx, ty, tz))
                && mAir(getBlock(tx, ty - 1, tz)) && chAllEmpty(tx, ty, tz, mdOpp(d))) {
                placedStem = true;
                chSet(c, f, tx, ty, tz);
                int o = mdOpp(d);
                chSet(c, f, tx + MD_DX[o], ty, tz + MD_DZ[o]);
                chGrow(c, f, tx, ty, tz, sx, sz, maxSpread, depth + 1);
            }
        }
    }
    if (!placedStem) setBlock(c, cx, cy + height, cz, f[4]);
}
__device__ bool placeChorus(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (mAir(getBlock(ox, oy, oz)) && inSet(f[1], getBlock(ox, oy - 1, oz))) {
        chSet(c, f, ox, oy, oz);
        chGrow(c, f, ox, oy, oz, ox, oz, 8, 0);
        return true;
    }
    return false;
}

// ---------------------------------------------------------------- EndSpikeFeature
// [type, obsidianState, airState, bedrockState, fireState, ironBars[16] (north 1, south 2, west 4, east 8), nSpikes (0: from the level seed), (cx, cz, r, h, guarded)*]
#define FT_END_SPIKE 0x31d
__device__ void esPlace(FCtx& c, const int* f, int cx, int cz, int radius, int height, bool guarded)
{
    int minY = gFC[FC_MINY];
    for (int z = cz - radius; z <= cz + radius; z++)
        for (int y = minY; y <= height + 10; y++)
            for (int x = cx - radius; x <= cx + radius; x++) {
                double dx = (double)(x - cx), dz = (double)(z - cz);
                if (dx * dx + 0.0 + dz * dz <= (double)(radius * radius + 1) && y < height) setBlock(c, x, y, z, f[1]);
                else if (y > 65) setBlock(c, x, y, z, f[2]);
            }
    if (guarded) {
        for (int dx = -2; dx <= 2; dx++)
            for (int dz = -2; dz <= 2; dz++)
                for (int dy = 0; dy <= 3; dy++) {
                    bool isXSide = (dx < 0 ? -dx : dx) == 2, isZSide = (dz < 0 ? -dz : dz) == 2, top = dy == 3;
                    if (isXSide || isZSide || top) {
                        bool xEdge = dx == -2 || dx == 2 || top, zEdge = dz == -2 || dz == 2 || top;
                        int m = ((xEdge && dz != -2) ? 1 : 0) | ((xEdge && dz != 2) ? 2 : 0) | ((zEdge && dx != -2) ? 4 : 0) | ((zEdge && dx != 2) ? 8 : 0);
                        setBlock(c, cx + dx, height + dy, cz + dz, f[5 + m]);
                    }
                }
    }
    float yaw = rNextFloat(c.r) * 360.0f;   // endCrystal.snapTo(..., random.nextFloat() * 360.0F, 0.0F)
    (void)yaw;
    setBlock(c, cx, height, cz, f[3]);
    setBlock(c, cx, height + 1, cz, f[4]);
}
__device__ bool placeEndSpike(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int n = f[21];
    int ccx = ox >> 4, ccz = oz >> 4;
    if (n > 0) {
        for (int i = 0; i < n; i++) {
            const int* s = f + 22 + i * 5;
            if ((s[0] >> 4) == ccx && (s[1] >> 4) == ccz) esPlace(c, f, s[0], s[1], s[2], s[3], s[4] != 0);
        }
        return true;
    }
    // getSpikesForLevel: key = SingleThreadedRandomSource(seed).nextLong() & 65535; shuffled sizes from SingleThreadedRandomSource(key)
    jlong seed = (jlong)((julong)(uint)gFC[FC_SEEDLO] | ((julong)(uint)gFC[FC_SEEDHI] << 32));
    LRand r;
    lSeed(r, seed);
    jlong key = rNextLong(r) & 65535LL;
    lSeed(r, key);
    int sizes[10];
    for (int i = 0; i < 10; i++) sizes[i] = i;
    for (int i = 10; i > 1; i--) {
        int j = rNextInt(r, i);
        int t = sizes[i - 1]; sizes[i - 1] = sizes[j]; sizes[j] = t;
    }
    for (int i = 0; i < 10; i++) {
        double ang = 2.0 * (-3.141592653589793 + (3.141592653589793 / 10) * (double)i);
        int x = mthFloor(42.0 * cos(ang));
        int z = mthFloor(42.0 * sin(ang));
        int size = sizes[i];
        int radius = 2 + size / 3, height = 76 + size * 3;
        bool guarded = size == 1 || size == 2;
        if ((x >> 4) == ccx && (z >> 4) == ccz) esPlace(c, f, x, z, radius, height, guarded);
    }
    return true;
}

// ---------------------------------------------------------------- HugeFungusFeature (planted = false only)
// [type, validBaseSet, stemState, hatState, decorState, replaceablePred, canBeReplacedSet, hatBlockSet, placeVines, genDepth, airState, vinePlantState, vineHead[3] (age 23..25)]
#define FT_FUNGUS 0x313
__device__ void fgVines(FCtx& c, const int* f, int hx, int hy, int hz)
{
    int px = hx, py = hy - 1, pz = hz;
    if (mAir(getBlock(px, py, pz))) {
        int goal = rNextInt(c.r, 5) + 1;
        if (rNextInt(c.r, 7) == 0) goal *= 2;
        for (int h = 0; h <= goal; h++) {
            if (mAir(getBlock(px, py, pz))) {
                if (h == goal || !mAir(getBlock(px, py - 1, pz))) {
                    int age = rNextInt(c.r, 3);
                    setBlock(c, px, py, pz, f[12 + age]);
                    break;
                }
                setBlock(c, px, py, pz, f[11]);
            }
            py--;
        }
    }
}
__device__ void fgHatBlock(FCtx& c, const int* f, int x, int y, int z, float decorP, float hatP, float vinesP)
{
    float a = rNextFloat(c.r);
    if (a < decorP) { setBlock(c, x, y, z, f[4]); return; }
    float b = rNextFloat(c.r);
    if (b < hatP) {
        setBlock(c, x, y, z, f[3]);
        float v = rNextFloat(c.r);
        if (v < vinesP) fgVines(c, f, x, y, z);
    }
}
__device__ bool placeHugeFungus(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!inSet(f[1], getBlock(ox, oy - 1, oz))) return false;
    int total = rNextInt(c.r, 10) + 4;
    if (rNextInt(c.r, 12) == 0) total *= 2;
    if (oy + total + 1 >= f[9]) return false;
    float hf = rNextFloat(c.r);
    bool isHuge = hf < 0.06f;
    setBlock(c, ox, oy, oz, f[10]);
    // placeStem
    int sr = isHuge ? 1 : 0;
    for (int dx = -sr; dx <= sr; dx++)
        for (int dz = -sr; dz <= sr; dz++) {
            bool corner = isHuge && (dx < 0 ? -dx : dx) == sr && (dz < 0 ? -dz : dz) == sr;
            for (int dy = 0; dy < total; dy++) {
                int x = ox + dx, y = oy + dy, z = oz + dz;
                if (inSet(f[6], getBlock(x, y, z)) || evalBlockPredicate(c, f[5], x, y, z)) {
                    if (corner) {
                        float cf = rNextFloat(c.r);
                        if (cf < 0.1f) setBlock(c, x, y, z, f[2]);
                    } else setBlock(c, x, y, z, f[2]);
                }
            }
        }
    // placeHat
    bool vines = f[8] != 0;
    int hatHeight = rNextInt(c.r, 1 + total / 3) + 5;
    if (hatHeight > total) hatHeight = total;
    int hatStartY = total - hatHeight;
    for (int dy = hatStartY; dy <= total; dy++) {
        int rr = rNextInt(c.r, 3);
        int radius = dy < total - rr ? 2 : 1;
        if (hatHeight > 8 && dy < hatStartY + 4) radius = 3;
        if (isHuge) radius++;
        for (int dx = -radius; dx <= radius; dx++)
            for (int dz = -radius; dz <= radius; dz++) {
                bool ex = dx == -radius || dx == radius, ez = dz == -radius || dz == radius;
                bool inside = !ex && !ez && dy != total;
                bool corner = ex && ez;
                bool bottom = dy < hatStartY + 3;
                int x = ox + dx, y = oy + dy, z = oz + dz;
                if (inSet(f[6], getBlock(x, y, z))) {
                    if (bottom) {
                        if (!inside) {
                            if (inSet(f[7], getBlock(x, y - 1, z))) setBlock(c, x, y, z, f[3]);
                            else {
                                float d = rNextFloat(c.r);
                                if ((double)d < 0.15) {
                                    setBlock(c, x, y, z, f[3]);
                                    if (vines && rNextInt(c.r, 11) == 0) fgVines(c, f, x, y, z);
                                }
                            }
                        }
                    } else if (inside) fgHatBlock(c, f, x, y, z, 0.1f, 0.2f, vines ? 0.1f : 0.0f);
                    else if (corner) fgHatBlock(c, f, x, y, z, 0.01f, 0.7f, vines ? 0.083f : 0.0f);
                    else fgHatBlock(c, f, x, y, z, 5.0E-4f, 0.98f, vines ? 0.07f : 0.0f);
                }
            }
    }
    return true;
}
