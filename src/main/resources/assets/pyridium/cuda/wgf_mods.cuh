// wgf_mods.cuh - placement modifiers beyond the core ones (owner: infra). Core handles BIOME, COUNT, SQUARE, HEIGHTRANGE, RARITY.
// Modifier type ids >= 16 are free for this file; records are written by gen/PlacementEncoder.java.
// Contract (FeaturePlacer): a modifier produces ALL its output positions (drawing from the random in Vanilla order)
// before any of them is processed further; modifiers with several distinct outputs must collect them first.
//
// Records:
//   OFFSET        xNode yNode zNode          OffsetPlacement (int provider nodes, sampled x, y, z)
//   HEIGHTMAP     type                       HeightmapPlacement
//   PRED_FILTER   pred                       BlockPredicateFilter
//   RANDOM_CHANCE chance(float)              RandomChancePlacement
//   SURFACE_REL   type min max               SurfaceRelativeThresholdFilter
//   SURFACE_WATER maxDepth                   SurfaceWaterDepthFilter
//   NOISE_COUNT   ratio factorLo factorHi offsetLo offsetHi simplex     NoiseBasedCountPlacement
//   NOISE_THRESH  levelLo levelHi below above simplex                   NoiseThresholdCountPlacement
//   EVERY_LAYER   countNode emptySet bedrockSet  CountOnEveryLayerPlacement
//   ENV_SCAN      dir target allowed maxSteps  EnvironmentScanPlacement
//   FIXED         n (x y z)*n                FixedPlacement
//   RANDOM_SEL    n subRecordOff*n           RandomlySelectedPlacement (sub records are complete modifier records, any type)
//   CUBOID        xzNode yNode edges interior CuboidPlacement
#pragma once
#include "wgf_core.cuh"
#include "wgf_infra.cuh"
#include "wgf_pred.cuh"

#define MODX_OFFSET 16
#define MOD_HEIGHTMAP 17
#define MOD_PRED_FILTER 18
#define MOD_RANDOM_CHANCE 19
#define MOD_SURFACE_REL 20
#define MOD_SURFACE_WATER 21
#define MOD_NOISE_COUNT 22
#define MOD_NOISE_THRESH 23
#define MOD_EVERY_LAYER 24
#define MOD_ENV_SCAN 25
#define MOD_FIXED 26
#define MOD_RANDOM_SEL 27
#define MOD_CUBOID 28

// max outputs of CountOnEveryLayerPlacement kept on the thread stack (count per layer * layers; 2.5 KB)
#define EVERY_LAYER_CAP 640

__device__ bool applyModifier(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z, bool& any);

// CountOnEveryLayerPlacement.findOnGroundYPosition; returns INT_MAX when there is no such layer.
// emptySet: air / water / lava blocks (CountOnEveryLayerPlacement.isEmpty), bedrockSet: the bedrock block (both compiled from the Vanilla predicates)
__device__ int findOnGroundY(int x, int yStart, int z, int layerToPlaceOn, int emptySet, int bedrockSet)
{
    int currentLayer = 0;
    int currentBlock = getBlock(x, yStart, z);
    int minY = gFC[FC_MINY];
    for (int y = yStart; y >= minY + 1; y--) {
        int below = getBlock(x, y - 1, z);
        if (!inSet(emptySet, below) && inSet(emptySet, currentBlock) && !inSet(bedrockSet, below)) {
            if (currentLayer == layerToPlaceOn) return y;
            currentLayer++;
        }
        currentBlock = below;
    }
    return 0x7fffffff;
}

// lockstep warp, constant count: every layer round draws exactly 2 steps per column (in_square-like ox, oz), so lane i of a round starts at
// stream offset 2 i (jump-ahead); the column scans run in parallel and the outputs are appended in Vanilla's order (ballot prefix).
__device__ __noinline__ int modEveryLayerCollect(FCtx& c, const int* m, int x, int z, unsigned int* out)
{
    const int lane = laneId();
    const int n = gFT[m[1] * PV_NODE + 1];
    int nOut = 0;
    int layer = 0;
    bool foundAny;
    do {
        foundAny = false;
        for (int b = 0; b < n; b += 32) {
            WRand mine = c.r;
            xoJump(mine, (unsigned int)(2 * lane));
            bool found = false;
            unsigned int e = 0;
            if (b + lane < n) {
                int ox = rNextInt(mine, 16);
                int oz = rNextInt(mine, 16);
                int px = ox + x, pz = oz + z;
                int py = findOnGroundY(px, getHeight(HM_MB, px, pz), pz, layer, m[2], m[3]);
                if (py != 0x7fffffff) {
                    found = true;
                    e = (unsigned int)(ox | (oz << 4)) | ((unsigned int)(py - gFC[FC_MINY]) << 8);
                }
            }
            unsigned int mk = __ballot_sync(WFULL, found);
            int at = nOut + __popc(mk & ((1u << lane) - 1u));
            if (found && at < EVERY_LAYER_CAP) out[at] = e;
            nOut += __popc(mk);
            if (nOut > EVERY_LAYER_CAP) nOut = EVERY_LAYER_CAP;
            foundAny |= mk != 0;
            int cnt = n - b < 32 ? n - b : 32;
            xoJump(c.r, (unsigned int)(2 * cnt));
            __syncwarp();
        }
        layer++;
    } while (foundAny);
    return nOut;
}

// out of line: the collection buffer must only occupy stack while this modifier runs
__device__ __noinline__ bool modEveryLayer(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z)
{
    if (!c.par && gFT[m[1] * PV_NODE] == 0) {
        ArenaScope as(c);
        unsigned int* out = aAlloc(c, EVERY_LAYER_CAP);
        int nOut = modEveryLayerCollect(c, m, x, z, out);
        bool any = false;
        for (int i = 0; i < nOut; i++) {
            unsigned int e = out[i];
            any |= placeRec(c, pf, k + 1, x + (int)(e & 15), (int)(e >> 8) + gFC[FC_MINY], z + (int)((e >> 4) & 15));
        }
        return any;
    }
    // collect every output first (Vanilla's modifier computes them all before any is placed); packed: dx(4) dz(4) y-minY(24)
    ArenaScope as(c);
    unsigned int* out = aAlloc(c, EVERY_LAYER_CAP);
    int nOut = 0;
    int layer = 0;
    bool foundAny;
    do {
        foundAny = false;
        for (int i = 0; i < pvInt(gFT, m[1], c.r); i++) {     // the count is sampled again for every loop condition check
            int ox = rNextInt(c.r, 16);
            int px = ox + x;
            int oz = rNextInt(c.r, 16);
            int pz = oz + z;
            int startY = getHeight(HM_MB, px, pz);
            int py = findOnGroundY(px, startY, pz, layer, m[2], m[3]);
            if (py != 0x7fffffff) {
                if (nOut < EVERY_LAYER_CAP) out[nOut++] = (unsigned int)(ox | (oz << 4)) | ((unsigned int)(py - gFC[FC_MINY]) << 8);
                foundAny = true;
            }
        }
        layer++;
    } while (foundAny);
    bool any = false;
    for (int i = 0; i < nOut; i++) {
        unsigned int e = out[i];
        any |= placeRec(c, pf, k + 1, x + (int)(e & 15), (int)(e >> 8) + gFC[FC_MINY], z + (int)((e >> 4) & 15));
    }
    return any;
}

// all outputs of a modifier record -> continuation at k + 1 (applyModifier is also used for the sub records of RandomlySelected)
__device__ bool applyModifier(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z, bool& any)
{
    switch (m[0]) {
    case MOD_BIOME: {
        int b = biomeAt(x, y, z);
        if (biomeHasFeature(b, c.topStep, c.topIdx)) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_COUNT: {
        int n = pvInt(gFT, m[1], c.r);
        for (int i = 0; i < n; i++) any |= placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_SQUARE: {
        int dx = rNextInt(c.r, 16);
        int nx = dx + x;
        int dz = rNextInt(c.r, 16);
        int nz = dz + z;
        any = placeRec(c, pf, k + 1, nx, y, nz);
        return true;
    }
    case MOD_HEIGHTRANGE: {
        int ny = pvHeight(gFT, m[1], c.r);
        any = placeRec(c, pf, k + 1, x, ny, z);
        return true;
    }
    case MOD_RARITY: {
        float f = rNextFloat(c.r);
        if (f < 1.0f / (float)m[1]) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MODX_OFFSET: {
        int dx = pvInt(gFT, m[1], c.r);
        int dy = pvInt(gFT, m[2], c.r);
        int dz = pvInt(gFT, m[3], c.r);
        any = placeRec(c, pf, k + 1, x + dx, y + dy, z + dz);
        return true;
    }
    case MOD_HEIGHTMAP: {
        int h = getHeight(m[1], x, z);
        if (h > gFC[FC_MINY]) any = placeRec(c, pf, k + 1, x, h, z);
        return true;
    }
    case MOD_PRED_FILTER: {
        if (evalBlockPredicate(c, m[1], x, y, z)) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_RANDOM_CHANCE: {
        float f = rNextFloat(c.r);
        if (f < __int_as_float(m[1])) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_SURFACE_REL: {
        jlong surfaceY = (jlong)getHeight(m[1], x, z);
        jlong minY = surfaceY + (jlong)m[2];
        jlong maxY = surfaceY + (jlong)m[3];
        if (minY <= (jlong)y && (jlong)y <= maxY) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_SURFACE_WATER: {
        int yOceanFloor = getHeight(HM_OF, x, z);
        int ySurface = getHeight(HM_WS, x, z);
        if (ySurface - yOceanFloor <= m[1]) any = placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_NOISE_COUNT: {
        double factor = ftDouble(m + 2);
        double offset = ftDouble(m + 4);
        double fx = (double)x / factor;
        double fz = (double)z / factor;
        double flowerNoise = (double)simplexGet2(gFT + m[6], fx, fz);
        int n = (int)ceil((flowerNoise + offset) * (double)m[1]);
        for (int i = 0; i < n; i++) any |= placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_NOISE_THRESH: {
        double level = ftDouble(m + 1);
        double fx = (double)x / 200.0;
        double fz = (double)z / 200.0;
        double flowerNoise = (double)simplexGet2(gFT + m[5], fx, fz);
        int n = flowerNoise < level ? m[3] : m[4];
        for (int i = 0; i < n; i++) any |= placeRec(c, pf, k + 1, x, y, z);
        return true;
    }
    case MOD_EVERY_LAYER: any = modEveryLayer(c, pf, k, m, x, y, z); return true;
    case MOD_ENV_SCAN: {
        int dy = dirDy(m[1]);
        int py = y;
        bool found = false;
        if (evalBlockPredicate(c, m[3], x, py, z)) {
            bool done = false;
            for (int i = 0; i < m[4]; i++) {
                if (evalBlockPredicate(c, m[2], x, py, z)) { found = true; done = true; break; }
                py += dy;
                if (outsideBuildHeight(py)) { done = true; break; }
                if (!evalBlockPredicate(c, m[3], x, py, z)) break;
            }
            if (!done && evalBlockPredicate(c, m[2], x, py, z)) found = true;
            if (found) any = placeRec(c, pf, k + 1, x, py, z);
        }
        return true;
    }
    case MOD_FIXED: {
        int cx = x >> 4, cz = z >> 4;
        for (int i = 0; i < m[1]; i++) {
            int px = m[2 + i * 3], py = m[3 + i * 3], pz = m[4 + i * 3];
            if (cx == (px >> 4) && cz == (pz >> 4)) any |= placeRec(c, pf, k + 1, px, py, pz);
        }
        return true;
    }
    case MOD_RANDOM_SEL: {
        int i = rNextInt(c.r, m[1]);
        applyModifier(c, pf, k, gFT + m[2 + i], x, y, z, any);
        return true;
    }
    case MOD_CUBOID: {
        int height = pvInt(gFT, m[2], c.r);
        int width = pvInt(gFT, m[1], c.r);
        int length = pvInt(gFT, m[1], c.r);
        bool edges = m[3] != 0, interior = m[4] != 0;
        for (int ix = 0; ix <= width; ix++)
            for (int iy = 0; iy <= height; iy++)
                for (int iz = 0; iz <= length; iz++) {
                    if ((edges || (ix != 0 && ix != width || iy != 0 && iy != height))
                        && (edges || (iz != 0 && iz != length || iy != 0 && iy != height))
                        && (edges || (ix != 0 && ix != width || iz != 0 && iz != length))
                        && (interior || ix == 0 || ix == width || iy == 0 || iy == height || iz == 0 || iz == length))
                        any |= placeRec(c, pf, k + 1, ix + x, iy + y, iz + z);
                }
        return true;
    }
    }
    return false;
}

__device__ bool placeModExtra(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z, bool& any)
{
    return applyModifier(c, pf, k, m, x, y, z, any);
}

// single-output modifiers of a speculation prefix (same draws and tests as applyModifier); false = no output
__device__ __noinline__ bool modStep(FCtx& c, const int* m, int& x, int& y, int& z)
{
    switch (m[0]) {
    case MOD_BIOME: return biomeHasFeature(biomeAt(x, y, z), c.topStep, c.topIdx);
    case MOD_SQUARE: {
        int dx = rNextInt(c.r, 16);
        x += dx;
        int dz = rNextInt(c.r, 16);
        z += dz;
        return true;
    }
    case MOD_HEIGHTRANGE: y = pvHeight(gFT, m[1], c.r); return true;
    case MOD_RARITY: { float f = rNextFloat(c.r); return f < 1.0f / (float)m[1]; }
    case MODX_OFFSET: {
        int dx = pvInt(gFT, m[1], c.r);
        int dy = pvInt(gFT, m[2], c.r);
        int dz = pvInt(gFT, m[3], c.r);
        x += dx; y += dy; z += dz;
        return true;
    }
    case MOD_HEIGHTMAP: { int h = getHeight(m[1], x, z); if (h <= gFC[FC_MINY]) return false; y = h; return true; }
    case MOD_PRED_FILTER: return evalBlockPredicate(c, m[1], x, y, z);
    case MOD_RANDOM_CHANCE: { float f = rNextFloat(c.r); return f < __int_as_float(m[1]); }
    case MOD_SURFACE_REL: {
        jlong surfaceY = (jlong)getHeight(m[1], x, z);
        return surfaceY + (jlong)m[2] <= (jlong)y && (jlong)y <= surfaceY + (jlong)m[3];
    }
    case MOD_SURFACE_WATER: return getHeight(HM_WS, x, z) - getHeight(HM_OF, x, z) <= m[1];
    case MOD_ENV_SCAN: {
        int dy = dirDy(m[1]);
        int py = y;
        if (!evalBlockPredicate(c, m[3], x, py, z)) return false;
        bool found = false, done = false;
        for (int i = 0; i < m[4]; i++) {
            if (evalBlockPredicate(c, m[2], x, py, z)) { found = true; done = true; break; }
            py += dy;
            if (outsideBuildHeight(py)) { done = true; break; }
            if (!evalBlockPredicate(c, m[3], x, py, z)) break;
        }
        if (!done && evalBlockPredicate(c, m[2], x, py, z)) found = true;
        if (found) y = py;
        return found;
    }
    }
    return false;
}
