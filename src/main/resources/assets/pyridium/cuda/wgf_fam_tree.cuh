// wgf_fam_tree.cuh - feature family Tree (type ids 0x200..0x2ff): TreeFeature (+ trunk/foliage/root placers, decorators),
// FallenTreeFeature, RootSystemFeature, HugeFungusFeature. Records are written by gen/TreeEncoder.java.
//
//   FT_TREE 0x201 [type, G, trunkProvider, foliageProvider, belowTrunkProvider, ignoreVines, trunkPlacer, foliagePlacer, rootPlacer|-1,
//                  size, nDecorators, decorators[nDecorators]]
//     size: [kind 0 two_layers / 1 three_layers, minClippedHeight|-1, limit, lowerSize, upperSize, middleSize, upperLimit]
//   see wgf_tree_trunk.cuh / wgf_tree_foliage.cuh / wgf_tree_deco.cuh for the placer and decorator records.
//
// Port of TreeFeature.place / doPlace / updateLeaves. NOT ported: StructureTemplate.updateShapeAtEdge (BlockState.updateShape on the
// faces of the tree shape). For the blocks that touch a tree in worldgen (logs, leaves, vines, dirt/grass, air, water) updateShape
// leaves the state unchanged (LeavesBlock.updateShape only schedules ticks), so it is skipped.
#pragma once
#include "wgf_tree_deco.cuh"

#define FT_TREE 0x201

__device__ __forceinline__ int trSizeAt(const int* sz, int treeHeight, int y)
{
    if (sz[0] == 0) return y < sz[2] ? sz[3] : sz[4];
    if (y < sz[2]) return sz[3];
    return y >= treeHeight - sz[6] ? sz[4] : sz[5];
}

// TreeFeature.getMaxFreeTreeHeight
__device__ int trMaxFreeHeight(Tree& t, int maxTreeHeight, int ox, int oy, int oz)
{
    const int* sz = gFT + t.f[TF_SIZE];
    const bool ignoreVines = t.f[TF_IGNOREVINES] != 0;
    for (int y = 0; y <= maxTreeHeight + 1; y++) {
        int r = trSizeAt(sz, maxTreeHeight, y);
        for (int x = -r; x <= r; x++)
            for (int z = -r; z <= r; z++) {
                int px = ox + x, py = oy + y, pz = oz + z;
                if (!trIsFree(t, px, py, pz) || (!ignoreVines && inSet(t.g[TG_VINE], getBlock(px, py, pz)))) return y - 2;
            }
    }
    return maxTreeHeight;
}

// TreeFeature.updateLeaves: breadth-first leaf distance update. The pending sets toCheck[0..6] share one queue array (entry = level<<16 | voxel
// index); the BitSetDiscreteVoxelShape is a bit array in the (now unused) foliage array.
#define TR_SHAPE_MAX 32768
__device__ void trUpdateLeaves(Tree& t)
{
    FCtx& c = *t.c;
    const int sx = t.bx1 - t.bx0 + 1, sy = t.by1 - t.by0 + 1, sz = t.bz1 - t.bz0 + 1;
    if (sx <= 0 || sy <= 0 || sz <= 0) return;
    if ((long long)sx * sy * sz > TR_SHAPE_MAX) return;     // bounds volume cap (stack budget): such trees keep distance 7
    unsigned int* shape = TR_F(t);
    int words = (sx * sy * sz + 31) >> 5;
    for (int i = 0; i < words; i++) shape[i] = 0u;
    // decorations and roots are filled in the shape first (decorations are never in the BFS: no DISTANCE property)
    {
        const unsigned int* rt = TR_R(t);
        for (int i = 0; i < t.nR; i++) {
            int x = trUx(t, rt[i]) - t.bx0, y = trUy(t, rt[i]) - t.by0, z = trUz(t, rt[i]) - t.bz0;
            int idx = x + sx * (y + sy * z);
            shape[idx >> 5] |= 1u << (idx & 31);
        }
    }
    unsigned int* q = t.mem + TR_NT;
    const int qcap = TR_NR + TR_NA * 2 + TR_NS;
    int nq = 0;
    const unsigned int* logs = TR_T(t);
    for (int i = 0; i < t.nT && nq < qcap; i++) {
        int x = trUx(t, logs[i]) - t.bx0, y = trUy(t, logs[i]) - t.by0, z = trUz(t, logs[i]) - t.bz0;
        q[nq++] = (unsigned int)(x + sx * (y + sy * z));       // level 0
    }
    const int distInfo = t.g[TG_DISTINFO] + 1;
    const int distTab = t.g[TG_DIST];
    int smallest = 0;
    for (;;) {
        if (smallest >= 7) return;
        // pop any entry of this level
        int e = -1;
        for (int k = nq - 1; k >= 0; k--)
            if ((int)(q[k] >> 16) == smallest) { e = (int)(q[k] & 0xffffu); q[k] = q[--nq]; break; }
        if (e < 0) { smallest++; continue; }
        int lx = e % sx, ly = (e / sx) % sy, lz = e / (sx * sy);
        int x = lx + t.bx0, y = ly + t.by0, z = lz + t.bz0;
        if (smallest != 0) {
            int st = getBlock(x, y, z);
            setBlock(c, x, y, z, trPropSet(distTab, st, smallest - 1));
        }
        shape[e >> 5] |= 1u << (e & 31);
        for (int d = 0; d < 6; d++) {
            int nx = lx + tr6x(d), ny = ly + tr6y(d), nz = lz + tr6z(d);
            if (nx < 0 || ny < 0 || nz < 0 || nx >= sx || ny >= sy || nz >= sz) continue;
            int ni = nx + sx * (ny + sy * nz);
            if ((shape[ni >> 5] >> (ni & 31)) & 1u) continue;
            int cur = getBlock(nx + t.bx0, ny + t.by0, nz + t.bz0);
            int od = gFT[distInfo + cur];
            if (od < 0) continue;
            int nd = od < smallest + 1 ? od : smallest + 1;
            if (nd < 7) {
                unsigned int ent = ((unsigned int)nd << 16) | (unsigned int)ni;
                bool dup = false;
                for (int k = 0; k < nq; k++) if (q[k] == ent) { dup = true; break; }
                if (!dup && nq < qcap) q[nq++] = ent;
                if (nd < smallest) smallest = nd;
            }
        }
    }
}

__device__ __noinline__ bool placeTreeFeature(FCtx& c, const int* f, int ox, int oy, int oz)
{
    ArenaScope as(c);
    Tree t;
    t.mem = aAlloc(c, TR_WORDS);
    t.c = &c; t.f = f;
    t.g = gFT + f[TF_G];
    t.tp = gFT + f[TF_TRUNKPL];
    t.fp = gFT + f[TF_FOLPL];
    t.rp = f[TF_ROOTPL] >= 0 ? gFT + f[TF_ROOTPL] : (const int*)0;
    t.ox = ox; t.oy = oy; t.oz = oz;
    t.nT = t.nR = t.nA = t.nF = 0;
    t.bx0 = t.by0 = t.bz0 = 0x7fffffff;
    t.bx1 = t.by1 = t.bz1 = -0x7fffffff;
    t.extraValid = t.tp[0] == TP_UPWARDS ? t.tp[7] : -1;

    // ---- doPlace
    int treeHeight = trTreeHeight(t);
    int foliageHeight = trFoliageHeight(t, treeHeight);
    int trunkHeight = treeHeight - foliageHeight;
    int leafRadius = trFoliageRadius(t, trunkHeight);
    int tox = ox, toy = oy, toz = oz;
    if (t.rp) toy = oy + pvInt(gFT, t.rp[1], c.r);
    int minY = oy < toy ? oy : toy;
    int maxY = (oy > toy ? oy : toy) + treeHeight + 1;
    const int levelMinY = gFC[FC_MINY], levelMaxY = gFC[FC_MINY] + gFC[FC_H] - 1;
    if (!(minY >= levelMinY + 1 && maxY <= levelMaxY + 1)) return false;
    const int* sz = gFT + f[TF_SIZE];
    int clipped = trMaxFreeHeight(t, treeHeight, tox, toy, toz);
    if (!(clipped >= treeHeight || (sz[1] >= 0 && clipped >= sz[1]))) return false;
    if (t.rp && !trPlaceRoots(t, ox, oy, oz, tox, toy, toz)) return false;
    trPlaceTrunk(t, clipped, tox, toy, toz);
    {
        int nAtt = t.nA;
        for (int k = 0; k < nAtt; k++) trCreateFoliage(t, TR_A(t) + k * 2, clipped, foliageHeight, leafRadius);
    }
    // ---- TreeFeature.place after doPlace
    if (!(t.nT > 0 || t.nF > 0)) return false;
    const int nDeco = f[TF_NDECO];
    if (nDeco > 0) {
        trSortLikeContext(t, TR_T(t), t.nT);
        trSortLikeContext(t, TR_F(t), t.nF);
        trSortLikeContext(t, TR_R(t), t.nR);
        for (int i = 0; i < nDeco; i++) trRunDecorator(t, gFT + f[TF_DECO + i]);
    }
    if (t.bx0 > t.bx1) return false;
    trUpdateLeaves(t);
    return true;
}

// feature types of the other files of this family
#include "wgf_tree_misc.cuh"

__device__ bool placeFamTree(FCtx& c, const int* f, int x, int y, int z)
{
    switch (f[0]) {
    case FT_TREE: return placeTreeFeature(c, f, x, y, z);
    case FT_FALLEN: return placeFallenTree(c, f, x, y, z);
    case FT_ROOTSYSTEM: return placeRootSystem(c, f, x, y, z);
    case FT_FUNGUS: return placeHugeFungus(c, f, x, y, z);
    }
    return false;
}
