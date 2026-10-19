// wgf_mods.cuh - placement modifiers beyond the core ones (owner: infra). Core handles BIOME, COUNT, SQUARE, HEIGHTRANGE, RARITY.
// Modifier type ids >= 16 are free for this file; records are written by gen/PlacementEncoder.java.
// Contract (FeaturePlacer): a modifier produces ALL its output positions (drawing from the random in Vanilla order)
// before any of them is processed further; modifiers with several distinct outputs must collect them first.
#pragma once
#include "wgf_core.cuh"
__device__ bool placeModExtra(FCtx& c, const int* pf, int k, const int* m, int x, int y, int z, bool& any)
{
    return false;   // TODO infra
}
