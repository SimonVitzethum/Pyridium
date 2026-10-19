// wgf_state.cuh - BlockStateProvider evaluation (owner: infra). Record layout is defined by gen/StateProviderEncoder.java.
#pragma once
#include "wgf_core.cuh"
__device__ int evalStateProvider(FCtx& c, int off, int x, int y, int z)
{
    return gFC[FC_AIR];   // TODO infra
}
__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z)
{
    return evalStateProvider(c, off, x, y, z);   // TODO infra: -1 for null
}
