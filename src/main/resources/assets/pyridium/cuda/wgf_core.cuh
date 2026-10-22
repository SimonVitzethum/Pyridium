// wgf_core.cuh - exact Vanilla feature engine core (26.3): tile world access, heightmaps, biome zoom, placement modifiers.
//
// The engine decorates a "tile" of chunks that were generated up to and including carvers. One thread decorates one chunk
// (ChunkGenerator.applyBiomeDecoration): per step, the placed features of all biomes present in the 3x3 chunks around it in
// ascending index order, each with its own WorldgenRandom(Xoroshiro) seeded like Vanilla. Writes are limited to the 3x3 chunks
// (WorldGenRegion write zone). Chunks of one launch ("wave") never touch each other (3-chunk colouring on the host).
//
// Bindings: 0 tile states (int per block, index ((tile*H + y)*256 + z + x*16)), 1 heightmaps (ushort [tile][6][256]),
// 2 tile biomes (int [tile][qh*16], index qy + (qx + qz*4)*qh), 3 per chunk biome sets (uint [tile][BW]),
// 4 feature table (ints), 5 state flags, 6 config ints, 7 wave chunk list, 8 state sets (bitsets of state ids).
#pragma once
#include "wgv_provider.cuh"

#define gTS ((int*)vf_b[0])
#define gHM ((unsigned short*)vf_b[1])
#define gTB ((const int*)vf_b[2])
#define gBSet ((const unsigned int*)vf_b[3])
#define gFT ((const int*)vf_b[4])
#define gFlg ((const int*)vf_b[5])
#define gFC ((const int*)vf_b[6])
#define gWave ((const int*)vf_b[7])
#define gSets ((const unsigned int*)vf_b[8])
#define gSinT ((const float*)vf_b[9])     // Mth.SIN table

// config layout
#define FC_MINY 0
#define FC_H 1
#define FC_X0 2          // tile origin chunk x/z
#define FC_Z0 3
#define FC_W 4           // tile size in chunks
#define FC_D 5
#define FC_SEEDLO 6
#define FC_SEEDHI 7
#define FC_QH 8          // quarts per column
#define FC_NBIOMES 9
#define FC_BW 10         // biome set words
#define FC_NSTEPS 11
#define FC_DIR 12        // word offset of the step directory in the feature table
#define FC_ZOOMLO 13
#define FC_ZOOMHI 14
#define FC_SETW 15       // words per state set
#define FC_AIR 16        // air state id
#define FC_SEA 17
#define FC_PROF 18       // 1: per placed feature clock64 sums into binding 10 ([step][FPROF_IDX] x {cycles, calls})
#define FPROF_IDX 512

// state flags (FullTables)
#define F_AIR 1
#define F_FLUID 2
#define F_MOTION 4
#define F_LEAVES 8
#define F_HM_MB 65536
#define F_HM_NL 131072

#define HM_WSG 0
#define HM_WS 1
#define HM_OFWG 2
#define HM_OF 3
#define HM_MB 4
#define HM_NL 5

// lockstep warp (one chunk per warp, see wg_feat.cu)
#define WFULL 0xffffffffu
__device__ __forceinline__ int laneId() { return threadIdx.x & 31; }
__device__ __forceinline__ int warpInBlock() { return threadIdx.x >> 5; }
#define FEAT_WARPS 2         // warps per block of wg_feat (64 threads)
// per-warp shared scratch of the lane-parallel features (ore tested bits, geode crystal candidates, ...)
#define WSCRATCH_WORDS 1536
__shared__ unsigned int gWarpScratch[FEAT_WARPS][WSCRATCH_WORDS];
__device__ __forceinline__ unsigned int* warpScratch() { return gWarpScratch[warpInBlock()]; }

struct FCtx {
    WRand r;
    int cx0, cz0;          // generating chunk
    int topStep, topIdx;   // placed feature being placed (BiomeFilter)
    unsigned int* ar;      // per-chunk arena (binding 12) for the big work arrays of features, LIFO with the recursion
    int arTop;
    bool par;              // inside a lane-parallel count loop: lanes diverge, no further warp-cooperative code
};
// arena instead of large local arrays: keeps the CUDA stack small (nested datapack features recurse deeply) and, in lockstep, one copy per
// chunk instead of one per lane. ArenaScope restores the top when the feature returns.
#define ARENA_WORDS 16384
#define gArena ((unsigned int*)vf_b[12])
__device__ __forceinline__ unsigned int* aAlloc(FCtx& c, int words)
{
    unsigned int* p = c.ar + c.arTop;
    c.arTop += (words + 3) & ~3;
    if (c.arTop > ARENA_WORDS) { if ((threadIdx.x & 31) == 0) printf("pyridium arena overflow (%d words)\n", c.arTop); __trap(); }
    return p;
}
struct ArenaScope {
    FCtx& c;
    int top;
    __device__ ArenaScope(FCtx& cc) : c(cc), top(cc.arTop) {}
    __device__ ~ArenaScope() { c.arTop = top; }
};

// Mth.sin / Mth.cos (double argument, table lookup)
__device__ __forceinline__ float mthSin(double i) { return gSinT[(int)((jlong)(i * 10430.378350470453) & 65535LL)]; }
__device__ __forceinline__ float mthCos(double i) { return gSinT[(int)((jlong)(i * 10430.378350470453 + 16384.0) & 65535LL)]; }

__device__ __forceinline__ int stId(int s) { return s & 0x3fffffff; }

__device__ __forceinline__ int tileOf(int x, int z)
{
    int tx = (x >> 4) - gFC[FC_X0], tz = (z >> 4) - gFC[FC_Z0];
    if (tx < 0 || tz < 0 || tx >= gFC[FC_W] || tz >= gFC[FC_D]) return -1;
    return tz * gFC[FC_W] + tx;
}
__device__ __forceinline__ size_t sIdx(int tile, int x, int yi, int z) { return ((size_t)tile * gFC[FC_H] + yi) * 256 + (z & 15) + (x & 15) * 16; }

// Level.getBlockState: out of build height / tile -> air
__device__ __forceinline__ int getBlock(int x, int y, int z)
{
    int yi = y - gFC[FC_MINY];
    if (yi < 0 || yi >= gFC[FC_H]) return gFC[FC_AIR];
    int t = tileOf(x, z);
    if (t < 0) return gFC[FC_AIR];
    return stId(gTS[sIdx(t, x, yi, z)]);
}
__device__ __forceinline__ bool outsideBuildHeight(int y) { int yi = y - gFC[FC_MINY]; return yi < 0 || yi >= gFC[FC_H]; }
__device__ __forceinline__ bool canWrite(const FCtx& c, int x, int z)
{
    int dx = (x >> 4) - c.cx0, dz = (z >> 4) - c.cz0;
    return dx >= -1 && dx <= 1 && dz >= -1 && dz <= 1;
}

__device__ __forceinline__ bool hmOpaque(int type, int fl)
{
    switch (type) {
    case HM_WSG: case HM_WS: return !(fl & F_AIR);
    case HM_OFWG: case HM_OF: return (fl & F_MOTION) != 0;
    case HM_MB: return (fl & F_HM_MB) != 0;
    default: return (fl & F_HM_NL) != 0;
    }
}
// Level.getHeight(type, x, z): first free y above the highest matching block
__device__ __forceinline__ int getHeight(int type, int x, int z)
{
    int t = tileOf(x, z);
    if (t < 0) return gFC[FC_MINY];
    return (int)gHM[((size_t)t * 6 + type) * 256 + (z & 15) + (x & 15) * 16] + gFC[FC_MINY];
}
// ProtoChunk.setBlockState: live heightmaps (the WG types are frozen after carving) via Heightmap.update
__device__ void hmUpdate(int type, int tile, int x, int y, int z, int fl)
{
    unsigned short* h = gHM + ((size_t)tile * 6 + type) * 256 + (z & 15) + (x & 15) * 16;
    int minY = gFC[FC_MINY];
    int first = (int)*h + minY;
    if (y <= first - 2) return;
    if (hmOpaque(type, fl)) {
        if (y >= first) *h = (unsigned short)(y + 1 - minY);
    } else if (first - 1 == y) {
        for (int yy = y - 1; yy >= minY; yy--) {
            int f2 = gFlg[stId(gTS[sIdx(tile, x, yy - minY, z)])];
            if (hmOpaque(type, f2)) { *h = (unsigned short)(yy + 1 - minY); return; }
        }
        *h = 0;
    }
}
// WorldGenRegion.setBlock for worldgen: write-zone check, state + live heightmaps
__device__ bool setBlock(const FCtx& c, int x, int y, int z, int state)
{
    if (outsideBuildHeight(y) || !canWrite(c, x, z)) return false;
    int t = tileOf(x, z);
    if (t < 0) return false;
    int yi = y - gFC[FC_MINY];
    gTS[sIdx(t, x, yi, z)] = state;
    int fl = gFlg[stId(state)];
    hmUpdate(HM_WS, t, x, y, z, fl);
    hmUpdate(HM_OF, t, x, y, z, fl);
    hmUpdate(HM_MB, t, x, y, z, fl);
    hmUpdate(HM_NL, t, x, y, z, fl);
    return true;
}
// LevelChunkSection.setBlockState (bulk section access): no heightmap maintenance
__device__ __forceinline__ void setBlockRaw(int x, int y, int z, int state)
{
    int t = tileOf(x, z);
    if (t < 0) return;
    gTS[sIdx(t, x, y - gFC[FC_MINY], z)] = state;
}

// ---- state sets (rule tests, block predicates) ----
__device__ __forceinline__ bool inSet(int set, int state)
{
    return (gSets[(size_t)set * gFC[FC_SETW] + (state >> 5)] >> (state & 31)) & 1u;
}

// ---- RuleTest trees: [kind, ...]  0 always, 1 set(set), 2 random set(set, probBits), 3 height(min, max), 4 any(n, child...),
// 5 all(n, child...), 6 not(child). Random leaves draw only when the block matches (short-circuit like Vanilla). ----
__device__ bool ruleEval(FCtx& c, int off, int state, int x, int y, int z)
{
    const int* r = gFT + off;
    switch (r[0]) {
    case 0: return true;
    case 1: return inSet(r[1], state);
    case 2: {
        if (!inSet(r[1], state)) return false;
        float f = rNextFloat(c.r);
        return f < __int_as_float(r[2]);
    }
    case 3: return r[1] <= y && y <= r[2];
    case 4: { for (int i = 0; i < r[1]; i++) if (ruleEval(c, r[2 + i], state, x, y, z)) return true; return false; }
    case 5: { for (int i = 0; i < r[1]; i++) if (!ruleEval(c, r[2 + i], state, x, y, z)) return false; return true; }
    case 6: return !ruleEval(c, r[1], state, x, y, z);
    }
    return false;
}

// ---- BiomeManager.getBiome (zoomed) ----
__device__ __forceinline__ jlong lcgNext(jlong seed, jlong inc)
{
    return jadd64(jmul64(seed, jadd64(jmul64(seed, 6364136223846793005LL), 1442695040888963407LL)), inc);
}
// fiddled distance in exact integers: fiddle = 9 (k - 512) / 10240, corner offsets are quarters -> distance * 10240^2 (no FP64)
__device__ __forceinline__ int fiddleI(jlong rval) { return 9 * ((int)((rval >> 24) & 1023LL) - 512); }
__device__ __forceinline__ unsigned int fiddledDistanceI(jlong seed, int xr, int yr, int zr, int dx, int dy, int dz)
{
    jlong r = seed;
    r = lcgNext(r, xr); r = lcgNext(r, yr); r = lcgNext(r, zr);
    r = lcgNext(r, xr); r = lcgNext(r, yr); r = lcgNext(r, zr);
    int fx = fiddleI(r);
    r = lcgNext(r, seed);
    int fy = fiddleI(r);
    r = lcgNext(r, seed);
    int fz = fiddleI(r);
    int a = dz + fz, b = dy + fy, c = dx + fx;
    return (unsigned int)(a * a) + (unsigned int)(b * b) + (unsigned int)(c * c);
}
// tile biome at a quart position (ChunkAccess.getNoiseBiome with y clamped)
__device__ __forceinline__ int noiseBiome(int qx, int qy, int qz)
{
    int qh = gFC[FC_QH];
    int minQ = gFC[FC_MINY] >> 2;
    int qyc = qy < minQ ? minQ : (qy > minQ + qh - 1 ? minQ + qh - 1 : qy);
    int t = tileOf(qx << 2, qz << 2);
    if (t < 0) return 0;
    return gTB[(size_t)t * qh * 16 + (qyc - minQ) + ((qx & 3) + (qz & 3) * 4) * qh];
}
__device__ int biomeAt(int x, int y, int z)
{
    jlong seed = (jlong)((julong)(uint)gFC[FC_ZOOMLO] | ((julong)(uint)gFC[FC_ZOOMHI] << 32));
    int ax = x - 2, ay = y - 2, az = z - 2;
    int px = ax >> 2, py = ay >> 2, pz = az >> 2;
    int fx = 2560 * (ax & 3), fy = 2560 * (ay & 3), fz = 2560 * (az & 3);
    int minI = 0;
    unsigned int minD = 0xffffffffu;
    for (int i = 0; i < 8; i++) {
        bool xe = (i & 4) == 0, ye = (i & 2) == 0, ze = (i & 1) == 0;
        int cx = xe ? px : px + 1, cy = ye ? py : py + 1, cz = ze ? pz : pz + 1;
        int dx = xe ? fx : fx - 10240, dy = ye ? fy : fy - 10240, dz = ze ? fz : fz - 10240;
        unsigned int nd = fiddledDistanceI(seed, cx, cy, cz, dx, dy, dz);
        if (minD > nd) { minI = i; minD = nd; }
    }
    return noiseBiome((minI & 4) == 0 ? px : px + 1, (minI & 2) == 0 ? py : py + 1, (minI & 1) == 0 ? pz : pz + 1);
}

// ---- feature table access ----
// directory: gFT[FC_DIR + s] = word offset of step s: [nFeat, MW, pfOff[nFeat], masks[nBiomes][MW]]
__device__ __forceinline__ bool biomeHasFeature(int biome, int step, int idx)
{
    const int* st = gFT + gFT[gFC[FC_DIR] + step];
    int nf = st[0], mw = st[1];
    const int* mask = st + 2 + nf + biome * mw;
    return (mask[idx >> 5] >> (idx & 31)) & 1;
}

// ---- placement modifiers: [type, ...]; the PlacedFeature record is [nMods, featOff, modOff...] ----
#define MOD_BIOME 1
#define MOD_COUNT 2
#define MOD_SQUARE 3
#define MOD_HEIGHTRANGE 4
#define MOD_RARITY 5

__device__ bool placeConfigured(FCtx& c, int featOff, int x, int y, int z);

// ---- extension points (implemented in the owner's header, see wg_feat.cu) ----
// BlockPredicate.test(level, pos): record at word offset `off` of the feature table          (wgf_pred.cuh)
__device__ bool evalBlockPredicate(FCtx& c, int off, int x, int y, int z);
// BlockStateProvider.getState(random, pos) -> block state id                                   (wgf_state.cuh)
__device__ int evalStateProvider(FCtx& c, int off, int x, int y, int z);
// BlockStateProvider.getOptionalState: the state id, or -1 where Vanilla returns null (rule based / random block providers)   (wgf_state.cuh)
__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z);
// Placement modifiers beyond the core ones: returns true if the modifier type was handled; `any` accumulates
// placed-ness, the modifier recurses with placeRec(c, pf, k + 1, ...) for each output position              (wgf_mods.cuh)
__device__ bool placeModExtra(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z, bool& any);
__device__ bool placeRec(FCtx& c, const int* pf, int k, int x, int y, int z);
// PlacedFeature.place without biome check (nested placed features of selectors etc.): same random, no BiomeFilter
__device__ __forceinline__ bool placeNested(FCtx& c, int pfOff, int x, int y, int z)
{
    const int* pf = gFT + pfOff;
    if (pf[0] < 0) return false;
    return placeRec(c, pf, 0, x, y, z);
}

// ---- Xoroshiro jump-ahead (gen/XoroJump.java): T^(2^b) as 32 nibble tables of 16 {lo, hi} entries, binding 13 ----
#define gJump ((const julong*)vf_b[13])
__device__ __noinline__ void xoJump(WRand& r, unsigned int steps)
{
    for (int b = 0; steps; b++, steps >>= 1) {
        if (!(steps & 1u)) continue;
        julong nlo = 0, nhi = 0;
        const julong* tb = gJump + (size_t)b * 32 * 16 * 2;
        #pragma unroll 8
        for (int q = 0; q < 32; q++) {
            int v = (int)((q < 16 ? r.lo >> (q * 4) : r.hi >> ((q - 16) * 4)) & 15ULL);
            const julong* e = tb + (q * 16 + v) * 2;
            nlo ^= __ldg(e);
            nhi ^= __ldg(e + 1);
        }
        r.lo = nlo; r.hi = nhi;
    }
}

// count loop whose attempts all consume `steps` random steps (DrawAnalysis): attempt a starts at stream offset a * steps, so the lanes run
// attempts a = lane, lane + 32, ... concurrently (each with its own copy of the random); afterwards the warp's random is advanced by n * steps.
// Attempts of one batch that read/write overlapping blocks race (accepted: chunk-crossing feature parallelism).
__device__ __noinline__ bool placeCountParallel(FCtx& c, const int* pf, int k, int n, int steps, int x, int y, int z)
{
    const int lane = laneId();
    WRand mine = c.r;
    if (steps) xoJump(mine, (unsigned int)(lane * steps));
    bool anyl = false;
    for (int b = 0; b < n; b += 32) {
        if (b + lane < n) {
            FCtx cl = c;
            cl.r = mine;
            cl.par = true;
            anyl |= placeRec(cl, pf, k + 1, x, y, z);
        }
        if (steps && b + 32 < n) xoJump(mine, (unsigned int)(32 * steps));
    }
    __syncwarp();
    if (steps) xoJump(c.r, (unsigned int)(n * steps));
    return __any_sync(WFULL, anyl);
}

// one single-output modifier of a speculation prefix (DrawAnalysis.specPrefix): moves the position, false = filtered out. Same draws and
// tests as placeRec / applyModifier.
__device__ bool modStep(FCtx& c, const int* m, int& x, int& y, int& z);

// count loop with a speculation prefix (`plen` modifiers ending at the first filter, `psteps` random steps): the lanes test 32 attempts
// assuming all earlier ones failed at that filter (jump-ahead to offset j * psteps); attempts before the first passing one are exactly
// that; the first passing attempt then runs normally on the lockstep warp from its true state, and the speculation restarts after it.
__device__ __noinline__ bool placeCountSpeculative(FCtx& c, const int* pf, int k, int n, int plen, int psteps, int x, int y, int z)
{
    const int lane = laneId();
    bool any = false;
    int i = 0;
    while (i < n) {
        WRand mine = c.r;
        if (psteps) xoJump(mine, (unsigned int)(lane * psteps));
        bool pass = false;
        if (i + lane < n) {
            FCtx cl = c;
            cl.r = mine;
            cl.par = true;
            int px = x, py = y, pz = z;
            pass = true;
            for (int j = 0; j < plen && pass; j++) pass = modStep(cl, gFT + pf[2 + k + 1 + j], px, py, pz);
        }
        unsigned int m = __ballot_sync(WFULL, pass);
        int avail = n - i < 32 ? n - i : 32;
        if (!m) {
            if (psteps) xoJump(c.r, (unsigned int)(avail * psteps));
            i += avail;
            continue;
        }
        int p = __ffs((int)m) - 1;
        if (psteps && p) xoJump(c.r, (unsigned int)(p * psteps));
        any |= placeRec(c, pf, k + 1, x, y, z);       // the passing attempt, exact, on the lockstep warp
        i += p + 1;
    }
    return any;
}

// two-path count loop (dpc): prefix of `plen` modifiers to the first filter with `s0` steps, then a static lane-safe rest with `s1` steps.
// The lanes predict the pass mask of the next 32 attempts, place their stream at offset lane * s0 + (predicted passes before) * s1,
// evaluate the prefix and repeat with the evaluated mask until it is a fixed point (lane 0 is always right, so the correct prefix grows
// every round). Then the passing lanes run their rest in parallel and the warp random advances by cnt * s0 + passes * s1. Exact.
__device__ __noinline__ bool placeCountPredicted(FCtx& c, const int* pf, int k, int n, int plen, int s0, int s1, int x, int y, int z)
{
    const int lane = laneId();
    const unsigned int below = (1u << lane) - 1u;
    bool anyl = false;
    unsigned int guess = 0;
    for (int i = 0; i < n; ) {
        const int cnt = n - i < 32 ? n - i : 32;
        const unsigned int valid = cnt == 32 ? 0xffffffffu : (1u << cnt) - 1u;
        guess &= valid;
        WRand mine;
        int px = x, py = y, pz = z;
        bool pass = false;
        for (int round = 0; round < 33; round++) {
            mine = c.r;
            unsigned int off = (unsigned int)(lane * s0 + __popc(guess & below) * s1);
            if (off) xoJump(mine, off);
            pass = false;
            px = x; py = y; pz = z;
            if (lane < cnt) {
                FCtx cl = c;
                cl.r = mine;
                cl.par = true;
                pass = true;
                for (int j = 0; j < plen && pass; j++) pass = modStep(cl, gFT + pf[2 + k + 1 + j], px, py, pz);
                mine = cl.r;
            }
            unsigned int actual = __ballot_sync(WFULL, pass) & valid;
            if (actual == guess) break;
            guess = actual;
        }
        if (pass) {
            FCtx cl = c;
            cl.r = mine;
            cl.par = true;
            anyl |= placeRec(cl, pf, k + 1 + plen, px, py, pz);
        }
        __syncwarp();
        xoJump(c.r, (unsigned int)(cnt * s0 + __popc(guess) * s1));
        i += cnt;
    }
    return __any_sync(WFULL, anyl);
}

__device__ bool placeRec(FCtx& c, const int* pf, int k, int x, int y, int z)
{
    if (k == pf[0]) return placeConfigured(c, pf[1], x, y, z);
    const int* m = gFT + pf[2 + k];
    bool any = false;
    switch (m[0]) {
    case MOD_BIOME: {
        int b = biomeAt(x, y, z);
        if (biomeHasFeature(b, c.topStep, c.topIdx)) any = placeRec(c, pf, k + 1, x, y, z);
        break;
    }
    case MOD_COUNT: {
        int n = pvInt(gFT, m[1], c.r);
        if (m[2] >= 0 && n > 1 && !c.par) { any = placeCountParallel(c, pf, k, n, m[2], x, y, z); break; }
        if (m[5] > 0 && m[3] > 0 && n > 1 && !c.par) { any = placeCountPredicted(c, pf, k, n, m[3], m[4], m[5], x, y, z); break; }
        if (m[3] > 0 && n > 1 && !c.par) { any = placeCountSpeculative(c, pf, k, n, m[3], m[4], x, y, z); break; }
        for (int i = 0; i < n; i++) any |= placeRec(c, pf, k + 1, x, y, z);
        break;
    }
    case MOD_SQUARE: {
        int dx = rNextInt(c.r, 16);
        int nx = dx + x;
        int dz = rNextInt(c.r, 16);
        int nz = dz + z;
        any = placeRec(c, pf, k + 1, nx, y, nz);
        break;
    }
    case MOD_HEIGHTRANGE: {
        int ny = pvHeight(gFT, m[1], c.r);
        any = placeRec(c, pf, k + 1, x, ny, z);
        break;
    }
    case MOD_RARITY: {
        float f = rNextFloat(c.r);
        if (f < 1.0f / (float)m[1]) any = placeRec(c, pf, k + 1, x, y, z);
        break;
    }
    default:
        placeModExtra(c, pf, k, m, x, y, z, any);
        break;
    }
    return any;
}

// ---- fixed device buffers: configurations beyond them (datapacks) are skipped and reported once per launch block ----
#define FGUARD(cond, what) do { if (!(cond)) { if ((threadIdx.x & 31) == 0) printf("pyridium FGUARD %s (%s:%d)\n", what, __FILE__, __LINE__); return false; } } while (0)

// ---- tables for ore etc. ----
__device__ __forceinline__ float fbits(int v) { return __int_as_float(v); }
