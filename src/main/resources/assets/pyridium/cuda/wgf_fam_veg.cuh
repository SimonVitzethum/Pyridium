// wgf_fam_veg.cuh - feature family Veg (type ids 0x100..0x1ff): selectors, simple blocks, columns, patches, vines, snow.
// Records are written by gen/VegEncoder.java (the FT_* ids and layouts are mirrored there). All Vanilla sources are
// net/minecraft/world/level/levelgen/feature/*.java (26.3); statements are split into Vanilla evaluation order.
#pragma once
#include "wgf_core.cuh"
#include "wgf_infra.cuh"
#include "wgf_pred.cuh"

// Direction.values() order: DOWN, UP, NORTH, SOUTH, WEST, EAST (same numbering as wgf_infra.cuh)
__device__ __forceinline__ int vdx(int d) { return d == 4 ? -1 : (d == 5 ? 1 : 0); }
__device__ __forceinline__ int vdy(int d) { return d == 0 ? -1 : (d == 1 ? 1 : 0); }
__device__ __forceinline__ int vdz(int d) { return d == 2 ? -1 : (d == 3 ? 1 : 0); }

// BlockStateProvider.getOptionalState: state id or -1 for Java null (wgf_state.cuh)
__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z);

#define FT_RANDOM_SELECTOR 0x101    // [t, n, (pf, chanceBits)*n, defaultPf]
#define FT_SIMPLE_RANDOM 0x102      // [t, n, pf*n]
#define FT_WEIGHTED_RANDOM 0x103    // [t, n, total, (pf, weight)*n]
#define FT_RANDOM_BOOLEAN 0x104     // [t, pfTrue, pfFalse]
#define FT_SEQUENCE 0x105           // [t, n, pf*n]
#define FT_OVERLAY 0x106            // [t, n, pf*n]
#define FT_SIMPLE_BLOCK 0x110       // [t, provider, siOff, fluidClassOff, waterSet, replaceableSet]
#define FT_BLOCK_COLUMN 0x111       // [t, nLayers, dx, dy, dz, prioritizeTip, predicate, (heightNode, provider)*n]

// ---- VegBlocks state info table: [kind, surviveSetAir, surviveSetWater, surviveSetOther, lowerDry, lowerWet, upperDry, upperWet] ----
#define FT_VINES 0x112              // see vegVines
#define FT_MULTIFACE 0x113          // see vegMultiface
#define FT_BAMBOO 0x114             // see vegBamboo
#define FT_PILLAR 0x115             // see vegPillar
#define FT_REPLACE_BLOCK 0x116
#define FT_REPLACE_BLOBS 0x117
#define FT_NEIGHBOR_SPREAD 0x118
#define FT_VEG_PATCH 0x119

#define FT_SNOW 0x120

#define SI_STRIDE 8
#define SK_DOUBLE 2

// RandomSelectorFeature
__device__ bool vegRandomSelector(FCtx& c, const int* f, int x, int y, int z)
{
    int n = f[1];
    for (int i = 0; i < n; i++) {
        float r = rNextFloat(c.r);
        if (r < fbits(f[3 + i * 2])) return placeNested(c, f[2 + i * 2], x, y, z);
    }
    return placeNested(c, f[2 + n * 2], x, y, z);
}

// WeightedList.getRandom: nextInt(totalWeight) + cumulative walk (empty list: no draw)
__device__ bool vegWeightedSelector(FCtx& c, const int* f, int x, int y, int z)
{
    int total = f[2];
    if (total == 0) return false;
    int sel = rNextInt(c.r, total);
    for (int i = 0; i < f[1]; i++) {
        sel -= f[4 + i * 2];
        if (sel < 0) return placeNested(c, f[3 + i * 2], x, y, z);
    }
    return false;
}

// SimpleBlockFeature
__device__ bool vegSimpleBlock(FCtx& c, const int* f, int x, int y, int z)
{
    int state = evalStateProviderOpt(c, f[1], x, y, z);
    if (state < 0) return false;
    const int* si = gFT + f[2] + state * SI_STRIDE;
    // BlockState.canSurvive(level, origin): table of the states below that let the block live, selected by the class of the state at origin
    int cur = getBlock(x, y, z);
    if (si[0] & 8) {
        if (!bpTree(si[1], x, y, z)) return false;      // survive as a decision tree over the surrounding states (SurviveCompiler)
    } else {
        int cls = (gFlg[cur] & F_AIR) ? 0 : (inSet(f[4], cur) ? 1 : 2);
        int set = si[1 + cls];
        if (set >= 0 && !inSet(set, getBlock(x, y - 1, z))) return false;
    }
    if ((si[0] & 7) == SK_DOUBLE) {
        int above = getBlock(x, y + 1, z);
        if (!(gFlg[above] & F_AIR)) {
            // !Objects.equals(stateToPlace.getFluidState(), aboveState.getFluidState()) || !aboveState.canBeReplaced()
            if (gFT[f[3] + state] != gFT[f[3] + above] || !inSet(f[5], above)) return false;
        }
        // DoublePlantBlock.placeAt: both halves take WATERLOGGED from level.isWaterAt(own position)
        bool wetLower = inSet(f[4], cur);
        bool wetUpper = inSet(f[4], above);
        setBlock(c, x, y, z, si[4 + (wetLower ? 1 : 0)]);
        setBlock(c, x, y + 1, z, si[6 + (wetUpper ? 1 : 0)]);
        return true;
    }
    setBlock(c, x, y, z, state);
    return true;
}

// BlockColumnFeature
__device__ bool vegBlockColumn(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int nl = f[1];
    int dx = f[2], dy = f[3], dz = f[4];
    FGUARD(nl <= 8, "BlockColumn layers > 8");
    int heights[8];
    int total = 0;
    for (int i = 0; i < nl; i++) {
        heights[i] = pvInt(gFT, f[7 + i * 2], c.r);
        total += heights[i];
    }
    if (total == 0) return false;
    int px = ox, py = oy, pz = oz;
    int nx = ox + dx, ny = oy + dy, nz = oz + dz;
    for (int y = 0; y < total; y++) {
        if (!evalBlockPredicate(c, f[6], nx, ny, nz)) {
            // truncate(layerHeights, totalHeight, y, prioritizeTip)
            int amountToRemove = total - y;
            bool tip = f[5] != 0;
            int dir = tip ? 1 : -1;
            int start = tip ? 0 : nl - 1;
            int end = tip ? nl : -1;
            for (int i = start; i != end && amountToRemove > 0; i += dir) {
                int thisLayer = heights[i];
                int rem = thisLayer < amountToRemove ? thisLayer : amountToRemove;
                amountToRemove -= rem;
                heights[i] -= rem;
            }
            break;
        }
        nx += dx; ny += dy; nz += dz;
    }
    for (int i = 0; i < nl; i++) {
        int count = heights[i];
        if (count != 0) {
            for (int y = 0; y < count; y++) {
                int st = evalStateProvider(c, f[8 + i * 2], px, py, pz);
                setBlock(c, px, py, pz, st);
                px += dx; py += dy; pz += dz;
            }
        }
    }
    return true;
}


// ---- canSurvive via the survive sets of a state info entry / record: sets3 = {setAir, setWater, setOther} (-1 = always) ----
__device__ __forceinline__ bool vegSurvive(const int* sets3, int waterSet, int x, int y, int z)
{
    int cur = getBlock(x, y, z);
    int cls = (gFlg[cur] & F_AIR) ? 0 : (inSet(waterSet, cur) ? 1 : 2);
    int set = sets3[cls];
    return set < 0 || inSet(set, getBlock(x, y - 1, z));
}
__device__ __forceinline__ bool vegIsAir(int x, int y, int z) { return (gFlg[getBlock(x, y, z)] & F_AIR) != 0; }

// Util.shuffle(list, random)
__device__ void vegShuffle(FCtx& c, int* a, int n)
{
    for (int i = n; i > 1; i--) {
        int swapTo = rNextInt(c.r, i);
        int t = a[i - 1];
        a[i - 1] = a[swapTo];
        a[swapTo] = t;
    }
}

// VinesFeature: [t, state[6] (index = Direction ordinal), attachSet[6]]
__device__ bool vegVines(FCtx& c, const int* f, int x, int y, int z)
{
    if (!vegIsAir(x, y, z)) return false;
    for (int d = 0; d < 6; d++) {
        if (d == 0) continue;     // Direction.DOWN
        if (inSet(f[7 + d], getBlock(x + vdx(d), y + vdy(d), z + vdz(d)))) {
            setBlock(c, x, y, z, f[1 + d]);
            return true;
        }
    }
    return false;
}

// ---- MultifaceGrowthFeature with the default spreader config ----
// [t, searchRange, nDirs, chanceBits, canBePlacedOnSet, waterBlockSet, blockSet, waterSourceSet, waterSourceBlockSet, supportedMask, firstStateId,
//  decodeOff, encodeOff, dirs[6], attachSet[6]]; state code = faceMask * 2 + waterlogged
__device__ __forceinline__ int mfCode(const int* f, int state) { return gFT[f[11] + state - f[10]]; }
__device__ __forceinline__ bool mfHasFace(const int* f, int state, int d) { return ((mfCode(f, state) >> (1 + d)) & 1) != 0; }
// MultifaceBlock.isValidStateForPlacement
__device__ bool mfValid(const int* f, int old, int px, int py, int pz, int d)
{
    if (!((f[9] >> d) & 1)) return false;
    if (inSet(f[6], old) && mfHasFace(f, old, d)) return false;
    return inSet(f[19 + d], getBlock(px + vdx(d), py + vdy(d), pz + vdz(d)));
}
// MultifaceBlock.getStateForPlacement(oldState, level, pos, direction): -1 for null
__device__ int mfState(const int* f, int old, int px, int py, int pz, int d)
{
    if (!mfValid(f, old, px, py, pz, d)) return -1;
    int code;
    if (inSet(f[6], old)) code = mfCode(f, old);
    else code = inSet(f[7], old) ? 1 : 0;
    code |= 1 << (d + 1);
    return gFT[f[12] + code];
}
// MultifaceSpreader.spreadFromFaceTowardRandomDirection (default config)
__device__ void mfSpread(FCtx& c, const int* f, int state, int px, int py, int pz, int face)
{
    int dirs[6] = {0, 1, 2, 3, 4, 5};
    vegShuffle(c, dirs, 6);
    for (int i = 0; i < 6; i++) {
        int sd = dirs[i];
        if ((sd >> 1) == (face >> 1)) continue;
        if (!(mfHasFace(f, state, face) && !mfHasFace(f, state, sd))) continue;
        for (int type = 0; type < 3; type++) {
            int sx, sy, sz, sf;
            if (type == 0) { sx = px; sy = py; sz = pz; sf = sd; }
            else if (type == 1) { sx = px + vdx(sd); sy = py + vdy(sd); sz = pz + vdz(sd); sf = face; }
            else { sx = px + vdx(sd) + vdx(face); sy = py + vdy(sd) + vdy(face); sz = pz + vdz(sd) + vdz(face); sf = sd ^ 1; }
            int existing = getBlock(sx, sy, sz);
            bool repl = (gFlg[existing] & F_AIR) || inSet(f[6], existing) || inSet(f[8], existing);
            if (repl && mfValid(f, existing, sx, sy, sz, sf)) {
                int ns = mfState(f, existing, sx, sy, sz, sf);
                if (ns >= 0 && setBlock(c, sx, sy, sz, ns)) return;
                break;
            }
        }
    }
}
// MultifaceGrowthFeature.placeGrowthIfPossible
__device__ bool mfGrow(FCtx& c, const int* f, int px, int py, int pz, int oldState, const int* dirs, int n)
{
    for (int j = 0; j < n; j++) {
        int d = dirs[j];
        int nb = getBlock(px + vdx(d), py + vdy(d), pz + vdz(d));
        if (inSet(f[4], nb)) {
            int ns = mfState(f, oldState, px, py, pz, d);
            if (ns < 0) return false;
            setBlock(c, px, py, pz, ns);
            float r = rNextFloat(c.r);
            if (r < fbits(f[3])) mfSpread(c, f, ns, px, py, pz, d);
            return true;
        }
    }
    return false;
}
__device__ bool vegMultiface(FCtx& c, const int* f, int x, int y, int z)
{
    int st0 = getBlock(x, y, z);
    if (!((gFlg[st0] & F_AIR) || inSet(f[5], st0))) return false;
    int nd = f[2];
    int dirs[6];
    for (int i = 0; i < nd; i++) dirs[i] = f[13 + i];
    vegShuffle(c, dirs, nd);
    if (mfGrow(c, f, x, y, z, st0, dirs, nd)) return true;
    for (int i = 0; i < nd; i++) {
        int sd = dirs[i];
        int pd[6];
        int np = 0;
        for (int j = 0; j < nd; j++) if (f[13 + j] != (sd ^ 1)) pd[np++] = f[13 + j];
        vegShuffle(c, pd, np);
        for (int k = 0; k < f[1]; k++) {
            int px = x + vdx(sd), py = y + vdy(sd), pz = z + vdz(sd);
            int state = getBlock(px, py, pz);
            if (!((gFlg[state] & F_AIR) || inSet(f[5], state)) && !inSet(f[6], state)) break;
            if (mfGrow(c, f, px, py, pz, state, pd, np)) return true;
        }
    }
    return false;
}

// BambooFeature: [t, probBits, surviveSet[3], waterSet, trunk, finalLarge, topLarge, topSmall, podzol, podzolReplaceableSet]
__device__ bool vegBamboo(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int placed = 0;
    if (vegIsAir(ox, oy, oz)) {
        if (vegSurvive(f + 2, f[5], ox, oy, oz)) {
            int height = rNextInt(c.r, 12) + 5;
            float pr = rNextFloat(c.r);
            if (pr < fbits(f[1])) {
                int r = rNextInt(c.r, 4) + 1;
                for (int xx = ox - r; xx <= ox + r; xx++)
                    for (int zz = oz - r; zz <= oz + r; zz++) {
                        int xd = xx - ox, zd = zz - oz;
                        if (xd * xd + zd * zd <= r * r) {
                            int py = getHeight(HM_WS, xx, zz) - 1;
                            if (inSet(f[11], getBlock(xx, py, zz))) setBlock(c, xx, py, zz, f[10]);
                        }
                    }
            }
            int by = oy;
            for (int i = 0; i < height && vegIsAir(ox, by, oz); i++) {
                setBlock(c, ox, by, oz, f[6]);
                by++;
            }
            if (by - oy >= 3) {
                setBlock(c, ox, by, oz, f[7]);
                by--;
                setBlock(c, ox, by, oz, f[8]);
                by--;
                setBlock(c, ox, by, oz, f[9]);
            }
        }
        placed++;
    }
    return placed > 0;
}

// SingleBlockPillarFeature: [t, provider, predicate, dx, dy, dz, chanceBits, capPf(-1)]
__device__ bool vegPillar(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int x = ox, y = oy, z = oz;
    while (evalBlockPredicate(c, f[2], x, y, z)) {
        float r = rNextFloat(c.r);
        if (!(r < fbits(f[6]))) break;
        if (outsideBuildHeight(y)) break;
        int st = evalStateProvider(c, f[1], x, y, z);
        setBlock(c, x, y, z, st);
        x += f[3]; y += f[4]; z += f[5];
    }
    x -= f[3]; y -= f[4]; z -= f[5];
    if (f[7] >= 0) placeNested(c, f[7], x, y, z);
    return true;
}

// ReplaceBlockFeature: [t, n, (ruleOff, state)*n]
__device__ bool vegReplaceBlock(FCtx& c, const int* f, int x, int y, int z)
{
    for (int i = 0; i < f[1]; i++) {
        if (ruleEval(c, f[2 + i * 2], getBlock(x, y, z), x, y, z)) {
            setBlock(c, x, y, z, f[3 + i * 2]);
            break;
        }
    }
    return true;
}

// ReplaceBlobsFeature: [t, targetBlockSet, replaceState, radiusNode]
__device__ bool vegReplaceBlobs(FCtx& c, const int* f, int ox, int oy, int oz)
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
    int mx = rx > ry ? rx : ry;
    if (rz > mx) mx = rz;
    bool any = false;
    for (int dx = -rx; dx <= rx; dx++)
        for (int dy = -ry; dy <= ry; dy++)
            for (int dz = -rz; dz <= rz; dz++) {
                int dist = (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy) + (dz < 0 ? -dz : dz);
                if (dist > mx) continue;
                int x = ox + dx, y = cy + dy, z = oz + dz;
                if (inSet(f[1], getBlock(x, y, z))) {
                    setBlock(c, x, y, z, f[2]);
                    any = true;
                }
            }
    return any;
}

// RandomNeighborSpreadFeature: [t, provider, acceptedSet, canReplacePredicate, attemptsNode, xzNode, yNode]
__device__ bool vegNeighborSpread(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int st = evalStateProvider(c, f[1], ox, oy, oz);
    setBlock(c, ox, oy, oz, st);
    int attempts = pvInt(gFT, f[4], c.r);
    for (int i = 0; i < attempts; i++) {
        int dx = pvInt(gFT, f[5], c.r);
        int dy = pvInt(gFT, f[6], c.r);
        int dz = pvInt(gFT, f[5], c.r);
        int px = ox + dx, py = oy + dy, pz = oz + dz;
        if (evalBlockPredicate(c, f[3], px, py, pz)) {
            int neighbours = 0;
            for (int d = 0; d < 6; d++) {
                if (inSet(f[2], getBlock(px + vdx(d), py + vdy(d), pz + vdz(d)))) neighbours++;
                if (neighbours > 1) break;
            }
            if (neighbours == 1) {
                int s2 = evalStateProvider(c, f[1], px, py, pz);
                setBlock(c, px, py, pz, s2);
            }
        }
    }
    return true;
}

// ---- VegetationPatchFeature / WaterloggedVegetationPatchFeature ----
// [t, waterlogged, replaceableSet, groundProvider, vegPf, surfaceDy, depthNode, extraBottomBits, verticalRange, vegChanceBits, xzNode,
//  extraEdgeBits, blockIdTable, waterloggedTable, waterState, sturdySet[6]]
#define PATCH_CAP 512
__device__ __forceinline__ unsigned vegPack(int dx, int dy, int dz) { return (unsigned)(dx + 128) | ((unsigned)(dz + 128) << 8) | ((unsigned)(dy + 32768) << 16); }
__device__ __forceinline__ void vegUnpack(unsigned p, int ox, int oy, int oz, int& x, int& y, int& z)
{
    x = ox + (int)(p & 255u) - 128;
    z = oz + (int)((p >> 8) & 255u) - 128;
    y = oy + (int)(p >> 16) - 32768;
}
// java.util.HashSet<BlockPos> bucket index in a table of size tn (Vec3i.hashCode, HashMap.hash spreading)
__device__ __forceinline__ int vegBucket(int x, int y, int z, int tn)
{
    unsigned h = ((unsigned)y + (unsigned)z * 31u) * 31u + (unsigned)x;
    h ^= h >> 16;
    return (int)(h & (unsigned)(tn - 1));
}
// iteration order of a HashSet<BlockPos> filled in the order of pk[0..n): bucket ascending, insertion order inside a bucket
__device__ void vegHashOrder(const unsigned* pk, int n, int ox, int oy, int oz, unsigned short* order)
{
    int tn = 16;
    while (n > (tn * 3) / 4) tn <<= 1;
    for (int i = 0; i < n; i++) order[i] = (unsigned short)i;
    for (int i = 1; i < n; i++) {
        unsigned short v = order[i];
        int x, y, z;
        vegUnpack(pk[v], ox, oy, oz, x, y, z);
        int kv = vegBucket(x, y, z, tn);
        int j = i - 1;
        while (j >= 0) {
            int x2, y2, z2;
            vegUnpack(pk[order[j]], ox, oy, oz, x2, y2, z2);
            if (vegBucket(x2, y2, z2, tn) > kv) { order[j + 1] = order[j]; j--; }
            else break;
        }
        order[j + 1] = v;
    }
}
__device__ bool vegPlaceGround(FCtx& c, const int* f, int bx, int by, int bz, int depth, bool write = true)
{
    for (int i = 0; i < depth; i++) {
        int stateToPlace = evalStateProvider(c, f[3], bx, by, bz);
        int belowState = getBlock(bx, by, bz);
        if (gFT[f[12] + stateToPlace] != gFT[f[12] + belowState]) {      // !stateToPlace.is(belowState.getBlock())
            if (!inSet(f[2], belowState)) return i != 0;
            if (write) setBlock(c, bx, by, bz, stateToPlace);
            by += f[5];
        }
    }
    return true;
}

// one column of VegetationPatchFeature.placeGroundPatch (column index col of the (2xr+1) x (2zr+1) area, Vanilla order dx outer, dz inner);
// write = false: dry run (same reads and draws, no writes). Returns true and the surface position if the column joined the surface set.
__device__ bool vegPatchColumn(FCtx& c, const int* f, int ox, int oy, int oz, int xr, int zr, int col, bool write, unsigned& packed)
{
    const int sdy = f[5];
    const float extraEdge = fbits(f[11]);
    const float extraBottom = fbits(f[7]);
    const int vr = f[8];
    const int sturdySetIdx = f[15 + (sdy < 0 ? 1 : 0)];
    const int nz = 2 * zr + 1;
    const int dx = col / nz - xr, dz = col % nz - zr;
    bool isXEdge = dx == -xr || dx == xr, isZEdge = dz == -zr || dz == zr;
    bool isEdge = isXEdge || isZEdge, isCorner = isXEdge && isZEdge;
    if (isCorner) return false;
    if (isEdge) {
        if (extraEdge == 0.0f) return false;
        float rr = rNextFloat(c.r);
        if (rr > extraEdge) return false;
    }
    int px = ox + dx, py = oy, pz = oz + dz;
    for (int off = 0; vegIsAir(px, py, pz) && off < vr; off++) py += sdy;
    for (int o2 = 0; !vegIsAir(px, py, pz) && o2 < vr; o2++) py -= sdy;
    int bx = px, by = py + sdy, bz = pz;
    int belowState = getBlock(bx, by, bz);
    if (!(vegIsAir(px, py, pz) && inSet(sturdySetIdx, belowState))) return false;
    int depth = pvInt(gFT, f[6], c.r);
    if (extraBottom > 0.0f) {
        float rr = rNextFloat(c.r);
        if (rr < extraBottom) depth += 1;
    }
    if (!vegPlaceGround(c, f, bx, by, bz, depth, write)) return false;
    packed = vegPack(bx - ox, by - oy, bz - oz);
    return true;
}

// placeGroundPatch on the lockstep warp: the columns are independent in the world but share the random stream. Lanes take 32 columns,
// guess the random steps of the columns before them (exclusive prefix sum), dry-run their column from that offset (jump-ahead) and
// measure its real consumption; repeat until guesses and measurements agree (the first lane is always right, so the correct prefix grows
// each round), then run the columns for real in parallel and append the surface positions in column order. Exact.
__device__ __noinline__ int vegPatchColumnsParallel(FCtx& c, const int* f, int ox, int oy, int oz, int xr, int zr, unsigned* sp)
{
    const int lane = laneId();
    const int ncol = (2 * xr + 1) * (2 * zr + 1);
    int ns = 0;
    unsigned int guess = 0;
    for (int b = 0; b < ncol; b += 32) {
        const int col = b + lane;
        unsigned int cost = guess;
        WRand mine;
        for (int round = 0; round < 33; round++) {
            unsigned int off = cost;
            for (int d = 1; d < 32; d <<= 1) { unsigned int v = __shfl_up_sync(WFULL, off, d); if (lane >= d) off += v; }
            off -= cost;                                   // exclusive prefix
            mine = c.r;
            if (off) xoJump(mine, off);
            unsigned int real = 0;
            if (col < ncol) {
                FCtx cl = c;
                cl.r = mine;
                cl.r.steps = 0;
                cl.par = true;
                unsigned p;
                vegPatchColumn(cl, f, ox, oy, oz, xr, zr, col, false, p);
                real = cl.r.steps;
            }
            if (__all_sync(WFULL, real == cost)) break;
            cost = real;
        }
        bool joined = false;
        unsigned packed = 0;
        if (col < ncol) {
            FCtx cl = c;
            cl.r = mine;
            cl.par = true;
            joined = vegPatchColumn(cl, f, ox, oy, oz, xr, zr, col, true, packed);
        }
        unsigned int m = __ballot_sync(WFULL, joined);
        int at = ns + __popc(m & ((1u << lane) - 1u));
        if (joined && at < PATCH_CAP) sp[at] = packed;
        ns += __popc(m);
        unsigned int total = cost;
        for (int d = 16; d; d >>= 1) total += __shfl_xor_sync(WFULL, total, d);
        if (total) xoJump(c.r, total);
        guess = cost;
        __syncwarp();
    }
    return ns < PATCH_CAP ? ns : PATCH_CAP;
}
__device__ __noinline__ bool vegPatch(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int xr = pvInt(gFT, f[10], c.r) + 1;
    int zr = pvInt(gFT, f[10], c.r) + 1;
    const int sdy = f[5];                      // surface direction (FLOOR: DOWN = -1, CEILING: UP = +1); outwards is the opposite
    const float extraEdge = fbits(f[11]);
    const float extraBottom = fbits(f[7]);
    const int vr = f[8];
    const int sturdySetIdx = f[15 + (sdy < 0 ? 1 : 0)];     // isFaceSturdy(.., surface.getDirection().getOpposite())
    ArenaScope as(c);
    unsigned* sp = aAlloc(c, PATCH_CAP);
    int ns = 0;
    if (!c.par) ns = vegPatchColumnsParallel(c, f, ox, oy, oz, xr, zr, sp);
    else for (int dx = -xr; dx <= xr; dx++) {
        bool isXEdge = dx == -xr || dx == xr;
        for (int dz = -zr; dz <= zr; dz++) {
            bool isZEdge = dz == -zr || dz == zr;
            bool isEdge = isXEdge || isZEdge;
            bool isCorner = isXEdge && isZEdge;
            bool isEdgeButNotCorner = isEdge && !isCorner;
            bool go = !isCorner;
            if (go && isEdgeButNotCorner) {
                go = false;
                if (extraEdge != 0.0f) {
                    float rr = rNextFloat(c.r);
                    go = !(rr > extraEdge);
                }
            }
            if (!go) continue;
            int px = ox + dx, py = oy, pz = oz + dz;
            for (int off = 0; vegIsAir(px, py, pz) && off < vr; off++) py += sdy;
            for (int o2 = 0; !vegIsAir(px, py, pz) && o2 < vr; o2++) py -= sdy;
            int bx = px, by = py + sdy, bz = pz;
            int belowState = getBlock(bx, by, bz);
            if (vegIsAir(px, py, pz) && inSet(sturdySetIdx, belowState)) {
                int depth = pvInt(gFT, f[6], c.r);
                if (extraBottom > 0.0f) {
                    float rr = rNextFloat(c.r);
                    if (rr < extraBottom) depth += 1;
                }
                if (vegPlaceGround(c, f, bx, by, bz, depth)) {
                    if (ns < PATCH_CAP) sp[ns++] = vegPack(bx - ox, by - oy, bz - oz);
                }
            }
        }
    }
    unsigned short* order = (unsigned short*)aAlloc(c, PATCH_CAP / 2);
    unsigned* ws = aAlloc(c, PATCH_CAP);
    int nw = 0;
    const unsigned* surf = sp;
    int nsurf = ns;
    if (f[1]) {
        // WaterloggedVegetationPatchFeature.placeGroundPatch: positions not exposed to a non-sturdy neighbour become water
        vegHashOrder(sp, ns, ox, oy, oz, order);
        for (int k = 0; k < ns; k++) {
            unsigned p = sp[order[k]];
            int x, y, z;
            vegUnpack(p, ox, oy, oz, x, y, z);
            bool exposed = false;
            const int dirs5[5] = {2, 5, 3, 4, 0};      // NORTH, EAST, SOUTH, WEST, DOWN
            for (int i = 0; i < 5 && !exposed; i++) {
                int d = dirs5[i];
                int tst = getBlock(x + vdx(d), y + vdy(d), z + vdz(d));
                if (!inSet(f[15 + (d ^ 1)], tst)) exposed = true;
            }
            if (!exposed) ws[nw++] = p;
        }
        for (int k = 0; k < nw; k++) {
            int x, y, z;
            vegUnpack(ws[k], ox, oy, oz, x, y, z);
            setBlock(c, x, y, z, f[14]);
        }
        surf = ws;
        nsurf = nw;
    }
    // distributeVegetation: iterates the HashSet
    vegHashOrder(surf, nsurf, ox, oy, oz, order);
    const float vchance = fbits(f[9]);
    for (int k = 0; k < nsurf; k++) {
        int x, y, z;
        vegUnpack(surf[order[k]], ox, oy, oz, x, y, z);
        if (vchance > 0.0f) {
            float rr = rNextFloat(c.r);
            if (rr < vchance) {
                if (f[1]) {
                    // WaterloggedVegetationPatchFeature.placeVegetation: super at placementPos.below(), then waterlog the placed state
                    if (placeNested(c, f[4], x, y - 1 - sdy, z)) {
                        int placedState = getBlock(x, y, z);
                        int wlState = gFT[f[13] + placedState];
                        if (wlState >= 0) setBlock(c, x, y, z, wlState);
                    }
                } else {
                    placeNested(c, f[4], x, y - sdy, z);
                }
            }
        }
    }
    return nsurf > 0;
}


// ---- SnowAndFreezeFeature (freeze_top_layer) ----
// [t, biomeTable (baseTempBits, modifier, hasPrecip)*, tempNoiseRec, infoNoiseRec, nFrozenLayers, (freqLo, freqHi, ampBits, rec)*4, iceState,
//  snowState, snowSurviveSet[3], waterSet, liquidWaterSet, snowBlockSet, snowyTable]
// Biome.getHeightAdjustedTemperature(pos, seaLevel) with the TemperatureModifier of the biome (NONE / FROZEN)
__device__ float vegBiomeTemp(const int* f, int biome, int x, int y, int z)
{
    const int* b = gFT + f[1] + biome * 3;
    float base = fbits(b[0]);
    float adj = base;
    if (b[1] == 1) {
        // TemperatureModifier.FROZEN
        float lv = 0.0f;
        for (int i = 0; i < f[4]; i++) {
            const int* l = f + 5 + i * 4;
            double fr = __hiloint2double(l[1], l[0]);
            float amp = fbits(l[2]);
            double sx = (double)x * 0.05;
            double sz = (double)z * 0.05;
            float s = simplexGet2(gFT + l[3], sx * fr, sz * fr);
            float m = amp * s;
            lv = lv + m;
        }
        double groundValueLargeVariation = (double)(lv * 7.0f);
        double groundValueEdgeVariation = (double)simplexGet2(gFT + f[3], (double)x * 0.2, (double)z * 0.2);
        double icePatches = groundValueLargeVariation + groundValueEdgeVariation;
        if (icePatches < 0.3) {
            double groundValueSmallVariation = (double)simplexGet2(gFT + f[3], (double)x * 0.09, (double)z * 0.09);
            if (groundValueSmallVariation < 0.8) adj = 0.2f;
        }
    }
    int snowLevel = gFC[FC_SEA] + 17;
    if (y > snowLevel) {
        float n = simplexGet2(gFT + f[2], (double)((float)x / 8.0f), (double)((float)z / 8.0f));
        float v = n * 8.0f;
        float d = v + (float)y;
        d = d - (float)snowLevel;
        d = d * 0.05f;
        d = d / 40.0f;
        return adj - d;
    }
    return adj;
}

__device__ bool vegSnowFreeze(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int minY = gFC[FC_MINY], topY = gFC[FC_MINY] + gFC[FC_H];
    for (int dx = 0; dx < 16; dx++) {
        for (int dz = 0; dz < 16; dz++) {
            int x = ox + dx, z = oz + dz;
            int y = getHeight(HM_MB, x, z);
            int by = y - 1;
            int biome = biomeAt(x, y, z);
            // biome.shouldFreeze(level, belowPos, false): cold enough, below is a water LiquidBlock (block light assumed 0 during decoration)
            float tBelow = vegBiomeTemp(f, biome, x, by, z);
            if (!(tBelow >= 0.15f)) {
                if (by >= minY && by < topY) {
                    if (inSet(f[27], getBlock(x, by, z))) setBlock(c, x, by, z, f[21]);
                }
            }
            // biome.shouldSnow(level, topPos)
            const int* bb = gFT + f[1] + biome * 3;
            if (bb[2] != 0) {
                float tTop = vegBiomeTemp(f, biome, x, y, z);
                if (!(tTop >= 0.15f) && y >= minY && y < topY) {
                    int st = getBlock(x, y, z);
                    if (((gFlg[st] & F_AIR) || inSet(f[28], st)) && vegSurvive(f + 23, f[26], x, y, z)) {
                        setBlock(c, x, y, z, f[22]);
                        int belowState = getBlock(x, by, z);
                        int sn = gFT[f[29] + belowState];
                        if (sn >= 0) setBlock(c, x, by, z, sn);
                    }
                }
            }
        }
    }
    return true;
}

__device__ bool placeFamVeg(FCtx& c, const int* f, int x, int y, int z)
{
    switch (f[0]) {
    case FT_RANDOM_SELECTOR: return vegRandomSelector(c, f, x, y, z);
    case FT_SIMPLE_RANDOM: {
        int idx = rNextInt(c.r, f[1]);
        return placeNested(c, f[2 + idx], x, y, z);
    }
    case FT_WEIGHTED_RANDOM: return vegWeightedSelector(c, f, x, y, z);
    case FT_RANDOM_BOOLEAN: {
        bool r = rNextBool(c.r);
        return placeNested(c, r ? f[1] : f[2], x, y, z);
    }
    case FT_SEQUENCE: {
        for (int i = 0; i < f[1]; i++)
            if (!placeNested(c, f[2 + i], x, y, z)) return false;
        return true;
    }
    case FT_OVERLAY: {
        bool any = false;
        for (int i = 0; i < f[1]; i++) any |= placeNested(c, f[2 + i], x, y, z);
        return any;
    }
    case FT_SIMPLE_BLOCK: return vegSimpleBlock(c, f, x, y, z);
    case FT_BLOCK_COLUMN: return vegBlockColumn(c, f, x, y, z);
    case FT_VINES: return vegVines(c, f, x, y, z);
    case FT_MULTIFACE: return vegMultiface(c, f, x, y, z);
    case FT_BAMBOO: return vegBamboo(c, f, x, y, z);
    case FT_PILLAR: return vegPillar(c, f, x, y, z);
    case FT_REPLACE_BLOCK: return vegReplaceBlock(c, f, x, y, z);
    case FT_REPLACE_BLOBS: return vegReplaceBlobs(c, f, x, y, z);
    case FT_NEIGHBOR_SPREAD: return vegNeighborSpread(c, f, x, y, z);
    case FT_VEG_PATCH: return vegPatch(c, f, x, y, z);
    case FT_SNOW: return vegSnowFreeze(c, f, x, y, z);
    }
    return false;
}
