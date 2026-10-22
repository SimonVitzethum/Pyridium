// wgf_tree_core.cuh - per-tree working state of the exact tree engine (family Tree, see wgf_fam_tree.cuh).
//
// TreeFeature.place keeps four java.util.HashSet<BlockPos> (roots, trunks, foliage, decorations). Their *iteration order* is observable:
// TreeDecorator.Context copies them into lists (HashSet order) and sorts them stably by Y, and the decorators consume random numbers in
// list order. We therefore keep each set in insertion order (dedup on insert, like Set.add) and reproduce the HashMap iteration order on
// demand: bucket index = (h ^ h>>>16) & (cap-1) with h = Vec3i.hashCode(), cap = 16 doubled while size > 0.75 cap; inside a bucket
// insertion order. (Treeified bins - 9+ positions in one bucket - are not modelled, they do not occur for tree shapes.)
// The decoration set is never read back (only its bounding box matters), so only bounds are kept for it.
//
// Memory (16 KB thread stack!): positions are packed relative to the tree origin into 32 bits (10 bits per axis, +512 offset), arrays are
// reused between phases: after the decorators the foliage array becomes the BitSetDiscreteVoxelShape and trunk-free scratch the BFS queue.
#pragma once
#include "wgf_core.cuh"

// ---- global tree config record G (word offsets; written by TreeEncoder.global) ----
#define TG_VALID 0       // state set: air || REPLACEABLE_BY_TREES                 (TreeFeature.validTreePos)
#define TG_LOGS 1        // state set: BlockTags.LOGS
#define TG_AIRLEAVES 2   // state set: air || LEAVES                               (TreeFeature.isAirOrLeaves)
#define TG_VINE 3        // state set: Blocks.VINE
#define TG_PERSIST 4     // state set: states with PERSISTENT=true
#define TG_WATERSRC 5    // state set: fluidState.isSourceOfType(WATER)
#define TG_WATERANY 6    // state set: fluidState.is(FluidTags.WATER)
#define TG_AXIS 7        // property table RotatedPillarBlock.AXIS  (ordinals X=0,Y=1,Z=2)
#define TG_WL 8          // property table WATERLOGGED (ordinal false=0,true=1)
#define TG_DIST 9        // property table LeavesBlock.DISTANCE (ordinal = value-1)
#define TG_DISTINFO 10   // [nStates, d...]: LeavesBlock.getOptionalDistanceAt (-1 none, 0 PREVENTS_NEARBY_LEAF_DECAY, else DISTANCE)
#define TG_REPLACEABLE 11 // state set: canBeReplaced()
#define TG_WATERBLOCK 12 // state set: Blocks.WATER (any level)
#define TG_AIR_OR_VINE 13 // state set: air || VINE

// property table record: [nStates, 8, info[nStates], states[k*8 + ordinal]], info = -1 (no property) or k*16 + ordinal
__device__ __forceinline__ int trPropOrd(int tab, int st) { int v = gFT[tab + 2 + st]; return v < 0 ? -1 : (v & 15); }
__device__ __forceinline__ int trPropSet(int tab, int st, int ord)
{
    int v = gFT[tab + 2 + st];
    if (v < 0) return st;
    return gFT[tab + 2 + gFT[tab] + ((v >> 4) << 3) + ord];
}
__device__ __forceinline__ bool trIsAir(int st) { return (gFlg[st] & F_AIR) != 0; }

// Optional state provider (BlockStateProvider.getOptionalState): -1 where Vanilla returns null (extension point, wgf_core.cuh)

// ---- direction helpers: horizontal index h: 0 N, 1 E, 2 S, 3 W (Direction.Plane.HORIZONTAL order); 6-way: 0 DOWN 1 UP 2 NORTH 3 SOUTH 4 WEST 5 EAST ----
__device__ __forceinline__ int trHx(int h) { return (h == 1) - (h == 3); }
__device__ __forceinline__ int trHz(int h) { return (h == 2) - (h == 0); }
__device__ __forceinline__ int trHaxis(int h) { return (h & 1) ? 0 : 2; }     // X=0, Z=2
__device__ __forceinline__ int tr6x(int d) { return (d == 5) - (d == 4); }
__device__ __forceinline__ int tr6y(int d) { return (d == 1) - (d == 0); }
__device__ __forceinline__ int tr6z(int d) { return (d == 3) - (d == 2); }

__device__ __forceinline__ int trFloorF(float v) { int i = (int)v; return v < (float)i ? i - 1 : i; }
__device__ __forceinline__ int trIabs(int v) { return v < 0 ? -v : v; }
__device__ __forceinline__ float trSqrtF(float v) { return (float)sqrt((double)v); }       // Mth.sqrt(float)

#define TR_NT 384
#define TR_NR 192
#define TR_NA 256
#define TR_NF 1024
#define TR_NS 128

// attachment word1 layout: bits0-7 radiusOffsetXZ (+128), bit 8 doubleTrunk, bits 16-31 extra (fancy: branchBase - oy + 32768)
struct Tree {
    FCtx* c;
    const int* f;      // TreeFeature record
    const int* g;      // global record
    const int* tp;     // trunk placer record
    const int* fp;     // foliage placer record
    const int* rp;     // root placer record or nullptr
    int ox, oy, oz;    // origin (packing base)
    int nT, nR, nA, nF;
    int bx0, by0, bz0, bx1, by1, bz1;   // bounding box of all sets (+ decorations); empty while bx0 > bx1
    int extraValid;    // additional TrunkPlacer.validTreePos state set or -1
    unsigned int* mem;      // TR_WORDS in the chunk arena
};
#define TR_WORDS (TR_NT + TR_NR + TR_NA * 2 + TR_NS + TR_NF)
#define TR_T(t) ((t).mem)
#define TR_R(t) ((t).mem + TR_NT)
#define TR_A(t) ((t).mem + TR_NT + TR_NR)
#define TR_S(t) ((t).mem + TR_NT + TR_NR + TR_NA * 2)
#define TR_F(t) ((t).mem + TR_NT + TR_NR + TR_NA * 2 + TR_NS)

__device__ __forceinline__ unsigned int trPack(const Tree& t, int x, int y, int z)
{
    return (unsigned int)((x - t.ox + 512) & 1023) | ((unsigned int)((y - t.oy + 512) & 1023) << 10) | ((unsigned int)((z - t.oz + 512) & 1023) << 20);
}
__device__ __forceinline__ int trUx(const Tree& t, unsigned int u) { return (int)(u & 1023u) - 512 + t.ox; }
__device__ __forceinline__ int trUy(const Tree& t, unsigned int u) { return (int)((u >> 10) & 1023u) - 512 + t.oy; }
__device__ __forceinline__ int trUz(const Tree& t, unsigned int u) { return (int)((u >> 20) & 1023u) - 512 + t.oz; }

__device__ __forceinline__ void trBound(Tree& t, int x, int y, int z)
{
    if (x < t.bx0) t.bx0 = x;
    if (y < t.by0) t.by0 = y;
    if (z < t.bz0) t.bz0 = z;
    if (x > t.bx1) t.bx1 = x;
    if (y > t.by1) t.by1 = y;
    if (z > t.bz1) t.bz1 = z;
}

// Set.add (dedup, insertion order); the block is written with WorldGenRegion.setBlock(pos, state, 19)
__device__ __forceinline__ bool trSetHas(const unsigned int* a, int n, unsigned int u)
{
    for (int i = 0; i < n; i++) if (a[i] == u) return true;
    return false;
}
__device__ __forceinline__ void trSetAdd(unsigned int* a, int& n, int cap, unsigned int u)
{
    if (trSetHas(a, n, u)) return;
    if (n < cap) a[n++] = u;
}
__device__ __forceinline__ void trSetTrunk(Tree& t, int x, int y, int z, int st)
{
    trSetAdd(TR_T(t), t.nT, TR_NT, trPack(t, x, y, z));
    trBound(t, x, y, z);
    setBlock(*t.c, x, y, z, st);
}
__device__ __forceinline__ void trSetRoot(Tree& t, int x, int y, int z, int st)
{
    trSetAdd(TR_R(t), t.nR, TR_NR, trPack(t, x, y, z));
    trBound(t, x, y, z);
    setBlock(*t.c, x, y, z, st);
}
__device__ __forceinline__ void trSetFoliage(Tree& t, int x, int y, int z, int st)
{
    trSetAdd(TR_F(t), t.nF, TR_NF, trPack(t, x, y, z));
    trBound(t, x, y, z);
    setBlock(*t.c, x, y, z, st);
}
__device__ __forceinline__ bool trFoliageHas(Tree& t, int x, int y, int z) { return trSetHas(TR_F(t), t.nF, trPack(t, x, y, z)); }
// decoration setter: only the bounding box is needed later; returns whether the block was written (ensureCanWrite)
__device__ __forceinline__ bool trSetDeco(Tree& t, int x, int y, int z, int st)
{
    trBound(t, x, y, z);
    return setBlock(*t.c, x, y, z, st);
}

__device__ __forceinline__ void trAtt(Tree& t, int x, int y, int z, int radiusOff, bool dbl, int extra = 0)
{
    if (t.nA >= TR_NA) return;
    unsigned int* a = TR_A(t) + t.nA * 2;
    a[0] = trPack(t, x, y, z);
    a[1] = (unsigned int)((radiusOff + 128) & 255) | (dbl ? 256u : 0u) | ((unsigned int)((extra + 32768) & 65535) << 16);
    t.nA++;
}
__device__ __forceinline__ int trAttR(const unsigned int* a) { return (int)(a[1] & 255u) - 128; }
__device__ __forceinline__ bool trAttDbl(const unsigned int* a) { return (a[1] & 256u) != 0; }
__device__ __forceinline__ int trAttExtra(const unsigned int* a) { return (int)(a[1] >> 16) - 32768; }

// ---- tests on the world ----
__device__ __forceinline__ bool trValidTreePos(const Tree& t, int x, int y, int z) { return inSet(t.g[TG_VALID], getBlock(x, y, z)); }
// TrunkPlacer.validTreePos (virtual): UpwardsBranching additionally accepts canGrowThrough
__device__ __forceinline__ bool trTrunkValid(const Tree& t, int x, int y, int z)
{
    int s = getBlock(x, y, z);
    if (inSet(t.g[TG_VALID], s)) return true;
    return t.extraValid >= 0 && inSet(t.extraValid, s);
}
// TrunkPlacer.isFree
__device__ __forceinline__ bool trIsFree(const Tree& t, int x, int y, int z)
{
    int s = getBlock(x, y, z);
    if (inSet(t.g[TG_VALID], s)) return true;
    if (t.extraValid >= 0 && inSet(t.extraValid, s)) return true;
    return inSet(t.g[TG_LOGS], s);
}
__device__ __forceinline__ bool trAirAt(int x, int y, int z) { return trIsAir(getBlock(x, y, z)); }

// ---- HashSet iteration order + stable sort by Y (TreeDecorator.Context lists) ----
__device__ __forceinline__ int trHashCap(int n)
{
    int c = 16;
    while (n > (c * 3) / 4) c <<= 1;
    return c;
}
__device__ __forceinline__ unsigned int trBucket(int x, int y, int z, int cap)
{
    unsigned int h = (((unsigned int)y + (unsigned int)z * 31u) * 31u) + (unsigned int)x;
    h ^= h >> 16;
    return h & (unsigned int)(cap - 1);
}
// sorts a[0..n) (insertion order) into the list order: HashSet iteration order, then stable by Y
__device__ void trSortLikeContext(const Tree& t, unsigned int* a, int n)
{
    int cap = trHashCap(n);
    // pass 1: stable insertion sort by bucket (= HashSet iteration order)
    for (int i = 1; i < n; i++) {
        unsigned int u = a[i];
        unsigned int bu = trBucket(trUx(t, u), trUy(t, u), trUz(t, u), cap);
        int j = i - 1;
        while (j >= 0) {
            unsigned int v = a[j];
            if (trBucket(trUx(t, v), trUy(t, v), trUz(t, v), cap) <= bu) break;
            a[j + 1] = v;
            j--;
        }
        a[j + 1] = u;
    }
    // pass 2: stable insertion sort by Y
    for (int i = 1; i < n; i++) {
        unsigned int u = a[i];
        int yu = trUy(t, u);
        int j = i - 1;
        while (j >= 0 && trUy(t, a[j]) > yu) {
            a[j + 1] = a[j];
            j--;
        }
        a[j + 1] = u;
    }
}
