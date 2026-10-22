// wg_carve_exact.cu - Vanilla-exact cave/canyon carvers (CaveWorldCarver, CanyonWorldCarver, 26.3).
// Vanilla simulates every tunnel once per *target* chunk within 8 chunks (CarvingMask per chunk). Carving only ORs
// bits into the mask, so the simulation is run once per (source chunk, carver) and scatters the ellipsoids into the
// masks of all batch chunks it touches (same result, ~100x less work). The mask is applied later by the aquifer
// kernel (pass 4, wg_exact_aquifer.cu).
// Tile mode, driven entirely on the GPU: source chunks are the dense grid around the tile (tile + 8 chunks on every side), the
// carver list of a source chunk comes from the biome at (4cx, 0, 4cz) computed by the biome point pipeline (no CPU lookup),
// one thread per (source chunk, carver slot).
// Bindings: 0 carver table, 1 source biomes (int per source chunk), 2 mask (per tile chunk), 3 biome -> carver ids
// ([count, id * mpb] per biome), 4 sine table, 5 config
// Config ints: 0 seedLo 1 seedHi 2 minY 3 height 4 tile x0 (chunk) 5 maskMinY 6 maskMaxY 7..10 batch AABB x0 z0 x1 z1 (blocks)
// 11 type mask 12 tile z0 13 tile width 14 tile depth 15 source grid width 16 source x0 (chunk) 17 source z0 18 carver slots per biome
#include "wg_prelude.cuh"
#include "wgv_provider.cuh"

#define gCT ((const int*)vf_b[0])
#define gMask ((unsigned int*)vf_b[2])
#define gBTab ((const int*)vf_b[3])
#define gSrcBiome ((const int*)vf_b[1])
#define gSin ((const float*)vf_b[4])
#define gCfg ((const int*)vf_b[5])

#define MASK_WORDS 12     // per column: 384 bits (bit = y - minY)

struct ExactPush { int task; int chunkCount; int scratchFloats; int coordEntries; int coordSegs; int pad0; int pad1; int pad2; };

__device__ __forceinline__ float mthSin(double i) { return gSin[(int)((jlong)(i * 10430.378350470453) & 65535LL)]; }
__device__ __forceinline__ float mthCos(double i) { return gSin[(int)((jlong)(i * 10430.378350470453 + 16384.0) & 65535LL)]; }

__device__ __forceinline__ int chunkIndex(int cx, int cz)
{
    int tx = cx - gCfg[4], tz = cz - gCfg[12];
    if (tx < 0 || tz < 0 || tx >= gCfg[13] || tz >= gCfg[14]) return -1;
    return tz * gCfg[13] + tx;
}

// shape of the carve test: 0 cave (floor level), 1 canyon (width factors)
struct Skip {
    int mode;
    double floorLevel;
    float floorLevelF;
    const float* width;     // canyon: per y index (local memory)
    int minGenY;
    int sx, sz;             // source chunk: Vanilla only lets sources within 8 chunks of the target chunk carve into it
};

// FP32 (Vanilla: double; the coordinates are relative to the ellipsoid, so only blocks within float rounding of the surface can differ)
__device__ __forceinline__ bool shouldSkip(const Skip& s, float xd, float yd, float zd, int y)
{
    if (s.mode == 0) {
        if (yd <= s.floorLevelF) return true;
        return xd * xd + yd * yd + zd * zd >= 1.0f;
    }
    int yIndex = y - s.minGenY;
    float w = s.width[yIndex - 1];
    float q = xd * xd + zd * zd;
    float r = yd * yd / 6.0f;
    return q * w + r >= 1.0f;
}

// WorldCarver.carveEllipsoid, scattered into every batch chunk the ellipsoid touches
__device__ void carveEllipsoid(double x, double y, double z, double hr, double vr, const Skip& skip)
{
    int minYb = gCfg[5], maxYb = gCfg[6], baseY = gCfg[2];
    int x0 = mthFloor(x - hr) - 1, x1 = mthFloor(x + hr);
    int z0 = mthFloor(z - hr) - 1, z1 = mthFloor(z + hr);
    int ymin = mthFloor(y - vr) - 1;
    if (ymin < minYb) ymin = minYb;
    int ymax = mthFloor(y + vr) + 1;
    if (ymax > maxYb) ymax = maxYb;
    // quick reject against the batch box
    if (x1 < gCfg[7] || x0 >= gCfg[9] || z1 < gCfg[8] || z0 >= gCfg[10]) return;
    // lockstep warp: the columns of the ellipsoid are split over the lanes (mask bits are ORed, order does not matter)
    const int nzc = z1 - z0 + 1, ncol = (x1 - x0 + 1) * nzc;
    const float hrf = (float)hr, vrf = (float)vr;
    const float bx = (float)((double)x0 + 0.5 - x), bz = (float)((double)z0 + 0.5 - z), by = (float)((double)ymax - 0.5 - y);
    for (int col = threadIdx.x & 31; col < ncol; col += 32) {
        int wx = x0 + col / nzc, wz = z0 + col % nzc;
        float xd = (bx + (float)(wx - x0)) / hrf;
        {
            float zd = (bz + (float)(wz - z0)) / hrf;
            if (xd * xd + zd * zd >= 1.0f) continue;
            int cx = wx >> 4, cz = wz >> 4;
            if (cx < skip.sx - 8 || cx > skip.sx + 8 || cz < skip.sz - 8 || cz > skip.sz + 8) continue;
            int lastIdx = chunkIndex(cx, cz);
            if (lastIdx < 0) continue;
            unsigned int* col = gMask + ((size_t)lastIdx * 256 + ((wx & 15) << 4) + (wz & 15)) * MASK_WORDS;
            int curWord = -1;
            unsigned int bits = 0;
            for (int wy = ymax; wy > ymin; wy--) {
                float yd = (by - (float)(ymax - wy)) / vrf;
                if (shouldSkip(skip, xd, yd, zd, wy)) continue;
                int b = wy - baseY;
                int w = b >> 5;
                if (w != curWord) {
                    if (curWord >= 0 && bits) atomicOr(col + curWord, bits);
                    curWord = w;
                    bits = 0;
                }
                bits |= 1u << (b & 31);
            }
            if (curWord >= 0 && bits) atomicOr(col + curWord, bits);
        }
    }
}

// ---- pruning: stop a tunnel that can no longer reach the batch (conservative, never changes results) ----
__device__ __forceinline__ bool farFromBatch(double x, double z, int remaining)
{
    double dx = x < gCfg[7] ? gCfg[7] - x : (x > gCfg[9] ? x - gCfg[9] : 0.0);
    double dz = z < gCfg[8] ? gCfg[8] - z : (z > gCfg[10] ? z - gCfg[10] : 0.0);
    double lim = (double)remaining + 80.0;
    return dx * dx + dz * dz > lim * lim;
}

// ================= cave =================
struct CaveTunnel { jlong seed; double x, y, z; float thickness, hRot, vRot; int step; double yScale; };

__device__ void caveRun(const int* rec, CaveTunnel t0, double hrm, double vrm, int dist, const Skip& skip)
{
    CaveTunnel q[8];
    int qn = 0;
    q[qn++] = t0;
    while (qn > 0) {
        CaveTunnel t = q[--qn];
        LRand r;
        lSeed(r, t.seed);
        int splitPoint = rNextInt(r, dist / 2) + dist / 4;
        bool steep = rNextInt(r, 6) == 0;
        float yRota = 0.0f, xRota = 0.0f;
        double x = t.x, y = t.y, z = t.z;
        float hRot = t.hRot, vRot = t.vRot;
        for (int step = t.step; step < dist; step++) {
            float s1 = 3.1415927f * (float)step / (float)dist;
            double hr = 1.5 + (double)(mthSin((double)s1) * t.thickness);
            double vr = hr * t.yScale;
            float cosX = mthCos((double)vRot);
            x += (double)(mthCos((double)hRot) * cosX);
            y += (double)mthSin((double)vRot);
            z += (double)(mthSin((double)hRot) * cosX);
            vRot *= steep ? 0.92f : 0.7f;
            vRot += xRota * 0.1f;
            hRot += yRota * 0.1f;
            xRota *= 0.9f;
            yRota *= 0.75f;
            float a = rNextFloat(r); float b = rNextFloat(r); float c = rNextFloat(r);
            xRota += (a - b) * c * 2.0f;
            a = rNextFloat(r); b = rNextFloat(r); c = rNextFloat(r);
            yRota += (a - b) * c * 4.0f;
            if (step == splitPoint && t.thickness > 1.0f) {
                for (int k = 0; k < 2; k++) {
                    CaveTunnel ch;
                    ch.seed = rNextLong(r);
                    float th = rNextFloat(r) * 0.5f + 0.5f;
                    ch.thickness = th;
                    ch.hRot = k == 0 ? hRot - 1.5707964f : hRot + 1.5707964f;
                    ch.vRot = vRot / 3.0f;
                    ch.x = x; ch.y = y; ch.z = z;
                    ch.step = step;
                    ch.yScale = 1.0;
                    if (qn < 8) q[qn++] = ch;
                }
                break;
            }
            if (rNextInt(r, 4) != 0) {
                if (farFromBatch(x, z, dist - step)) break;
                carveEllipsoid(x, y, z, hr * hrm, vr * vrm, skip);
            }
        }
    }
}

__device__ void caveCarve(const int* rec, LRand& r, int sx, int sz, int minGenY, int sea)
{
    const int* t = gCT;
    const int maxDistance = 112;
    int caveCount = pvInt(t, rec[3], r);
    for (int cave = 0; cave < caveCount; cave++) {
        double x = (double)(sx * 16 + rNextInt(r, 16));
        double y = (double)pvHeight(t, rec[2], r);
        double z = (double)(sz * 16 + rNextInt(r, 16));
        double hrm = (double)pvFloat(t, rec[7], r);
        double vrm = (double)pvFloat(t, rec[8], r);
        double startVrm = (double)pvFloat(t, rec[9], r);
        double floorLevel = (double)pvFloat(t, rec[10], r);
        Skip skip; skip.mode = 0; skip.floorLevel = floorLevel; skip.floorLevelF = (float)floorLevel; skip.width = nullptr; skip.minGenY = minGenY; skip.sx = sx; skip.sz = sz;
        int tunnels = 1;
        if (rNextInt(r, 4) == 0) {
            double yScale = (double)pvFloat(t, rec[6], r);
            float thickness = 1.0f + rNextFloat(r) * 6.0f;
            double hr = 1.5 + (double)(mthSin((double)1.5707964f) * thickness);
            double vr = hr * yScale;
            carveEllipsoid(x + 1.0, y, z, hr, vr, skip);
            tunnels += rNextInt(r, 4);
        }
        for (int i = 0; i < tunnels; i++) {
            float hRot = rNextFloat(r) * 6.2831855f;
            float vRot = (rNextFloat(r) - 0.5f) / 4.0f;
            float thickness = pvFloat(t, rec[4], r);
            if (rec[5] && rNextInt(r, 10) == 0) {
                float a = rNextFloat(r); float b = rNextFloat(r);
                thickness *= a * b * 3.0f + 1.0f;
            }
            int distance = maxDistance - rNextInt(r, maxDistance / 4);
            CaveTunnel tn;
            tn.seed = rNextLong(r);
            tn.x = x; tn.y = y; tn.z = z;
            tn.thickness = thickness; tn.hRot = hRot; tn.vRot = vRot; tn.step = 0; tn.yScale = startVrm;
            caveRun(rec, tn, hrm, vrm, distance, skip);
        }
    }
}

// ================= canyon =================
__device__ void canyonCarve(const int* rec, LRand& r, int sx, int sz, int minGenY, int depth)
{
    const int* t = gCT;
    const int maxDistance = 112;
    double x = (double)(sx * 16 + rNextInt(r, 16));
    int yi = pvHeight(t, rec[2], r);
    double y = (double)yi;
    double z = (double)(sz * 16 + rNextInt(r, 16));
    float hRot = rNextFloat(r) * 6.2831855f;
    float vRot = pvFloat(t, rec[3], r);
    double yScale = (double)pvFloat(t, rec[10], r);
    float thickness = pvFloat(t, rec[5], r);
    float df = pvFloat(t, rec[4], r);
    int distance = (int)((float)maxDistance * df);
    LRand tr;
    lSeed(tr, rNextLong(r));
    // initWidthFactors
    float width[400];
    if (depth > 400) return;
    float wf = 1.0f;
    int smooth = rec[6];
    for (int yIndex = 0; yIndex < depth; yIndex++) {
        if (yIndex == 0 || rNextInt(tr, smooth) == 0) {
            float a = rNextFloat(tr); float b = rNextFloat(tr);
            wf = 1.0f + a * b;
        }
        width[yIndex] = wf * wf;
    }
    Skip skip; skip.mode = 1; skip.floorLevel = 0; skip.floorLevelF = 0.0f; skip.width = width; skip.minGenY = minGenY; skip.sx = sx; skip.sz = sz;
    float yRota = 0.0f, xRota = 0.0f;
    float vrDefault = pvF(rec[8]), vrCenter = pvF(rec[9]);
    for (int step = 0; step < distance; step++) {
        float s1 = (float)step * 3.1415927f / (float)distance;
        double hr = 1.5 + (double)(mthSin((double)s1) * thickness);
        double vr = hr * yScale;
        float hf = pvFloat(t, rec[7], tr);
        hr *= (double)hf;
        // updateVerticalRadius
        float vm = 1.0f - fabsf(0.5f - (float)step / (float)distance) * 2.0f;
        float factor = vrDefault + vrCenter * vm;
        float rb = mthBetween(tr, 0.75f, 1.0f);
        vr = (double)factor * vr * (double)rb;
        float xc = mthCos((double)vRot);
        float xs = mthSin((double)vRot);
        x += (double)(mthCos((double)hRot) * xc);
        y += (double)xs;
        z += (double)(mthSin((double)hRot) * xc);
        vRot *= 0.7f;
        vRot += xRota * 0.05f;
        hRot += yRota * 0.05f;
        xRota *= 0.8f;
        yRota *= 0.5f;
        float a = rNextFloat(tr); float b = rNextFloat(tr); float c = rNextFloat(tr);
        xRota += (a - b) * c * 2.0f;
        a = rNextFloat(tr); b = rNextFloat(tr); c = rNextFloat(tr);
        yRota += (a - b) * c * 4.0f;
        if (rNextInt(tr, 4) != 0) {
            if (farFromBatch(x, z, distance - step)) break;
            carveEllipsoid(x, y, z, hr, vr, skip);
        }
    }
}

// one lockstep warp per (source chunk, carver slot): the tunnel simulation runs redundantly on all lanes, carveEllipsoid splits its columns
extern "C" __global__ void __launch_bounds__(64) wg_carve_exact(ExactPush p)
{
    int i = (blockIdx.x * blockDim.x + threadIdx.x) >> 5;
    if (i >= p.chunkCount) return;
    int mpb = gCfg[18];
    int src = i / mpb, k = i % mpb;
    int sx = gCfg[16] + src % gCfg[15], sz = gCfg[17] + src / gCfg[15];
    const int* tab = gBTab + gSrcBiome[src] * (1 + mpb);
    if (k >= tab[0]) return;
    int cid = tab[1 + k];
    if (cid < 0) return;
    const int* rec = gCT + gCT[1] + cid * 16;
    jlong seed = (jlong)((julong)(uint)gCfg[0] | ((julong)(uint)gCfg[1] << 32));
    LRand r;
    lLargeFeatureSeed(r, seed + k, sx, sz);
    float f = rNextFloat(r);
    if (!(f <= pvF(rec[1]))) return;
    int minGenY = gCfg[2], depth = gCfg[3];
    if (!((gCfg[11] >> rec[0]) & 1)) return;     // diagnostics: bit per carver type (0 cave, 1 canyon)
    if (rec[0] == 0) caveCarve(rec, r, sx, sz, minGenY, 0);
    else canyonCarve(rec, r, sx, sz, minGenY, depth);
}
