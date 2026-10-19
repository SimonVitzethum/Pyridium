// wgf_fam_misc.cuh - feature family Misc (type ids 0x300..0x3ff): disks, lakes, springs, ice, geodes, dripstone, fossils, mushrooms, corals.
// Records are written by gen/MiscEncoder.java; layouts are documented in the included headers.
#pragma once
#include "wgf_core.cuh"
#include "wgf_misc_util.cuh"
#include "wgf_misc_ground.cuh"
#include "wgf_misc_cave.cuh"
#include "wgf_misc_geode.cuh"
#include "wgf_misc_plants.cuh"
#include "wgf_misc_nether.cuh"
#include "wgf_misc_template.cuh"

__device__ bool placeFamMisc(FCtx& c, const int* f, int x, int y, int z)
{
    switch (f[0]) {
    case FT_DISK: return placeDisk(c, f, x, y, z);
    case FT_SPRING: return placeSpring(c, f, x, y, z);
    case FT_LAKE: return placeLake(c, f, x, y, z);
    case FT_BLOCKBLOB: return placeBlockBlob(c, f, x, y, z);
    case FT_SPIKE: return placeSpike(c, f, x, y, z);
    case FT_ICEBERG: return placeIceberg(c, f, x, y, z);
    case FT_BLUEICE: return placeBlueIce(c, f, x, y, z);
    case FT_MAGMA: return placeMagma(c, f, x, y, z);
    case FT_SPELEOTHEM: return placeSpeleothem(c, f, x, y, z);
    case FT_SPELEOCLUSTER: return placeSpeleoCluster(c, f, x, y, z);
    case FT_LARGEDRIP: return placeLargeDripstone(c, f, x, y, z);
    case FT_GEODE: return placeGeode(c, f, x, y, z);
    case FT_CORALTREE: return placeCoralTree(c, f, x, y, z);
    case FT_CORALCLAW: return placeCoralClaw(c, f, x, y, z);
    case FT_HUGEBROWN: return hmPlaceCommon(c, f, x, y, z, false);
    case FT_HUGERED: return hmPlaceCommon(c, f, x, y, z, true);
    case FT_SCATTERED_ORE: return placeScatteredOre(c, f, x, y, z);
    case FT_REPLACE_BLOBS: return placeReplaceBlobs(c, f, x, y, z);
    case FT_DELTA: return placeDelta(c, f, x, y, z);
    case FT_STEPPED_COLUMN: return placeSteppedColumn(c, f, x, y, z);
    case FT_FILL_LAYER: return placeFillLayer(c, f, x, y, z);
    case FT_FOSSIL: return placeFossil(c, f, x, y, z);
    case FT_TEMPLATE: return placeTemplateFeature(c, f, x, y, z);
    case FT_END_ISLAND: return placeEndIsland(c, f, x, y, z);
    case FT_VOID_PLATFORM: return placeVoidStartPlatform(c, f, x, y, z);
    case FT_END_PLATFORM: return placeEndPlatform(c, f, x, y, z);
    case FT_CHORUS: return placeChorus(c, f, x, y, z);
    case FT_END_SPIKE: return placeEndSpike(c, f, x, y, z);
    case FT_FUNGUS: return placeHugeFungus(c, f, x, y, z);
    case FT_MONSTERROOM: return placeMonsterRoom(c, f, x, y, z);
    }
    return false;
}
