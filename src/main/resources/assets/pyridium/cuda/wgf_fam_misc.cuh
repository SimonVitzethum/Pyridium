// wgf_fam_misc.cuh - feature family Misc (type ids 0x300..0x3ff): disks, lakes, springs, ice, geodes, dripstone, fossils, mushrooms, corals.
// Records are written by gen/MiscEncoder.java. Define FT_* ids here (inside the family range).
#pragma once
#include "wgf_core.cuh"
__device__ bool placeFamMisc(FCtx& c, const int* f, int x, int y, int z)
{
    switch (f[0]) {
    }
    return false;
}
