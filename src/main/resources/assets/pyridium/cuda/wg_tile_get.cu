// wg_tile_get.cu - gathers the biome quarts of tile chunks into a dense per-output-chunk array. One block per chunk.
// Bindings: 2 tile biomes, 10 output, 12 map (per chunk: tile index). Push: a0 = chunk count, a1 = quarts per chunk.
#include "wgf_core.cuh"
struct ExactPush { int task; int chunkCount; int a2; int a3; int a4; int a5; int a6; int a7; };
extern "C" __global__ void __launch_bounds__(256) wg_tile_get(ExactPush p)
{
    int j = blockIdx.x;
    if (j >= p.chunkCount) return;
    int tile = ((const int*)vf_b[12])[j];
    const int* bs = gTB + (size_t)tile * p.a2;
    int* bd = (int*)vf_b[10] + (size_t)j * p.a2;
    for (int i = threadIdx.x; i < p.a2; i += 256) bd[i] = bs[i];
}
