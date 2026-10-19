// wgf_state.cuh - BlockStateProvider evaluation (owner: infra). Record layout is defined by gen/StateProviderEncoder.java.
#pragma once
#include "wgf_core.cuh"
__device__ int evalStateProvider(FCtx& c, int off, int x, int y, int z)
{
    return gFC[FC_AIR];   // TODO infra
}
