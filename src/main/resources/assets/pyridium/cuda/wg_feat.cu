// wg_feat.cu - exact feature decoration of tile chunks (see wgf_core.cuh). One warp per chunk in lockstep: all 32 lanes run the
// (serial) Vanilla logic redundantly with identical state and results; hot loops (ore blobs, ...) split their iterations over the lanes.
//
// Extension layout (each owner edits only its own files):
//   wgf_pred.cuh   BlockPredicate evaluation              evalBlockPredicate
//   wgf_state.cuh  BlockStateProvider evaluation          evalStateProvider
//   wgf_mods.cuh   placement modifiers beyond the core    placeModExtra
//   wgf_ore.cuh    family 0: OreFeature (type 1)
//   wgf_fam_veg.cuh   family 1 (type ids 0x100..0x1ff): vegetation, selectors, patches, columns, vines ...
//   wgf_fam_tree.cuh  family 2 (0x200..0x2ff): TreeFeature, trunk/foliage/root placers, decorators
//   wgf_fam_misc.cuh  family 3 (0x300..0x3ff): disks, lakes, springs, ice, geodes, dripstone, fossils, mushrooms, corals ...
#include "wgf_core.cuh"
#include "wgf_pred.cuh"
#include "wgf_state.cuh"
#include "wgf_mods.cuh"
#include "wgf_ore.cuh"
#include "wgf_fam_veg.cuh"
#include "wgf_fam_tree.cuh"
#include "wgf_fam_misc.cuh"

struct ExactPush { int task; int chunkCount; int scratchFloats; int coordEntries; int coordSegs; int pad0; int pad1; int pad2; };

// Feature record dispatch: [type, ...], family = type >> 8
__device__ bool placeConfigured(FCtx& c, int featOff, int x, int y, int z)
{
    const int* f = gFT + featOff;
    switch (f[0] >> 8) {
    case 0: if (f[0] == FT_ORE) return placeOre(c, f, x, y, z); return false;
    case 1: return placeFamVeg(c, f, x, y, z);
    case 2: return placeFamTree(c, f, x, y, z);
    case 3: return placeFamMisc(c, f, x, y, z);
    }
    return false;
}

extern "C" __global__ void __launch_bounds__(64) wg_feat(ExactPush p)
{
    int i = (blockIdx.x * blockDim.x + threadIdx.x) >> 5;      // one warp per chunk
    if (i >= p.chunkCount) return;
    // decorated chunks of this launch, enumerated by index arithmetic (no chunk lists): scratchFloats / coordEntries = first tile
    // column / row, coordSegs = chunks per row, pad0 = stride (3: one colour of the 9 waves, 1: all chunks at once)
    int W = gFC[FC_W];
    int tile = (p.coordEntries + p.pad0 * (i / p.coordSegs)) * W + p.scratchFloats + p.pad0 * (i % p.coordSegs);
    int cx = gFC[FC_X0] + tile % W, cz = gFC[FC_Z0] + tile / W;
    FCtx c;
    wInit(c.r);
    c.cx0 = cx; c.cz0 = cz;
    c.ar = gArena + (size_t)i * ARENA_WORDS;
    c.arTop = 0;
    c.par = false;
    jlong seed = (jlong)((julong)(uint)gFC[FC_SEEDLO] | ((julong)(uint)gFC[FC_SEEDHI] << 32));
    jlong deco = wDecorationSeed(c.r, seed, cx * 16, cz * 16);
    // biomes present in the 3x3 chunks
    const int BW = gFC[FC_BW];
    unsigned int present[8];
    for (int w = 0; w < BW; w++) present[w] = 0;
    for (int dz = -1; dz <= 1; dz++)
        for (int dx = -1; dx <= 1; dx++) {
            int t = tileOf((cx + dx) * 16, (cz + dz) * 16);
            if (t < 0) continue;
            for (int w = 0; w < BW; w++) present[w] |= gBSet[(size_t)t * BW + w];
        }
    int minY = gFC[FC_MINY];
    int nBiomes = gFC[FC_NBIOMES];
    for (int step = 0; step < gFC[FC_NSTEPS]; step++) {
        const int* st = gFT + gFT[gFC[FC_DIR] + step];
        int nf = st[0], mw = st[1];
        for (int w = 0; w < mw; w++) {
            unsigned int u = 0;
            for (int b = 0; b < nBiomes; b++)
                if ((present[b >> 5] >> (b & 31)) & 1u) u |= (unsigned int)st[2 + nf + b * mw + w];
            while (u) {
                int bit = __ffs((int)u) - 1;
                u &= u - 1;
                int idx = w * 32 + bit;
                const int* pf = gFT + st[2 + idx];
                if (pf[0] < 0) continue;
                wFeatureSeed(c.r, deco, idx, step);
                if (vf_b[11] && laneId() == 0) { ((volatile int*)vf_b[11])[i] = ((step + 1) << 16) | idx; __threadfence_system(); }
                c.topStep = step; c.topIdx = idx;
                if (gFC[FC_PROF]) {
                    long long t0 = clock64();
                    placeRec(c, pf, 0, cx * 16, minY, cz * 16);
                    unsigned long long* pr = (unsigned long long*)vf_b[10] + ((size_t)step * FPROF_IDX + (idx < FPROF_IDX ? idx : FPROF_IDX - 1)) * 2;
                    if (laneId() == 0) {
                        atomicAdd(pr, (unsigned long long)(clock64() - t0));
                        atomicAdd(pr + 1, 1ull);
                    }
                } else
                    placeRec(c, pf, 0, cx * 16, minY, cz * 16);
            }
        }
    }
}
