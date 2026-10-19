// wgf_fam_veg.cuh - feature family Veg (type ids 0x100..0x1ff): vegetation, selectors, patches, columns, vines.
// Records are written by gen/VegEncoder.java. Define FT_* ids here (inside the family range).
#pragma once
#include "wgf_core.cuh"
__device__ bool placeFamVeg(FCtx& c, const int* f, int x, int y, int z)
{
    switch (f[0]) {
    }
    return false;
}
