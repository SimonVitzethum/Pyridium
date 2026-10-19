// wgf_pred.cuh - BlockPredicate evaluation (owner: infra). Record layout is defined by gen/PredicateEncoder.java.
//
// Records ([kind, ...]):
//   BP_TRUE                                   always true (true, unobstructed - no entities exist during worldgen)
//   BP_SET     dx dy dz set                   state at pos+offset is a member of the state set (matching_blocks/tag/fluids, replaceable,
//                                             solid, has_sturdy_face ... every pure BlockState predicate is compiled to a set)
//   BP_ALL     n child*                       AllOfPredicate
//   BP_ANY     n child*                       AnyOfPredicate
//   BP_NOT     child
//   BP_INSIDE  dx dy dz                       InsideWorldBoundsPredicate
//   BP_HEIGHT  minNode maxNode                HeightRangePredicate (anchors resolved at compile time, height provider constant nodes)
//   BP_VOLUME  minx miny minz maxx maxy maxz child   VolumeMatchPredicate (loop order x, z, y like Vanilla)
//   BP_BIOMES  set(biome bitset: word offset)  MatchingBiomesPredicate   [dx dy dz are not offsets in Vanilla: biome at pos]
//   BP_TREE    dx dy dz root                  position dependent predicates compiled to a decision tree (would_survive), see below
// Decision tree nodes: [0, value] leaf, [1, dx, dy, dz, set, thenOff, elseOff] (state at pos+d in set ? then : else).
#pragma once
#include "wgf_core.cuh"

#define BP_TRUE 0
#define BP_SET 1
#define BP_ALL 2
#define BP_ANY 3
#define BP_NOT 4
#define BP_INSIDE 5
#define BP_HEIGHT 6
#define BP_VOLUME 7
#define BP_BIOMES 8
#define BP_TREE 9

__device__ bool bpTree(int root, int x, int y, int z)
{
    const int* n = gFT + root;
    while (n[0] == 1) {
        int s = getBlock(x + n[1], y + n[2], z + n[3]);
        n = gFT + (inSet(n[4], s) ? n[5] : n[6]);
    }
    return n[1] != 0;
}

__device__ bool evalBlockPredicate(FCtx& c, int off, int x, int y, int z)
{
    const int* p = gFT + off;
    switch (p[0]) {
    case BP_TRUE: return true;
    case BP_SET: return inSet(p[4], getBlock(x + p[1], y + p[2], z + p[3]));
    case BP_ALL: {
        for (int i = 0; i < p[1]; i++)
            if (!evalBlockPredicate(c, p[2 + i], x, y, z)) return false;
        return true;
    }
    case BP_ANY: {
        for (int i = 0; i < p[1]; i++)
            if (evalBlockPredicate(c, p[2 + i], x, y, z)) return true;
        return false;
    }
    case BP_NOT: return !evalBlockPredicate(c, p[1], x, y, z);
    case BP_INSIDE: return !outsideBuildHeight(y + p[2]);
    case BP_HEIGHT: {
        int mn = pvHeight(gFT, p[1], c.r);
        int mx = pvHeight(gFT, p[2], c.r);
        return y >= mn && y <= mx;
    }
    case BP_VOLUME: {
        for (int ox = p[1]; ox <= p[4]; ox++)
            for (int oz = p[3]; oz <= p[6]; oz++)
                for (int oy = p[2]; oy <= p[5]; oy++)
                    if (!evalBlockPredicate(c, p[7], x + ox, y + oy, z + oz)) return false;
        return true;
    }
    case BP_BIOMES: {
        int b = biomeAt(x, y, z);
        return (gFT[p[1] + (b >> 5)] >> (b & 31)) & 1;
    }
    case BP_TREE: return bpTree(p[4], x + p[1], y + p[2], z + p[3]);
    }
    return false;
}
