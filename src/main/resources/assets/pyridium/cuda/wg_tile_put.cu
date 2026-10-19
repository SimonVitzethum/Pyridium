// wg_tile_put.cu - copies a terrain batch into the tile: block states and biome quarts. One block per chunk.
// Bindings: 0 tile states, 2 tile biomes, 10 source states (batch layout), 11 biome pipeline output, 12 map (per chunk: tile index, biome slot).
// Push: a0 = chunk count, a1 = quarts per chunk, a2 = height.
#include "wgf_core.cuh"
struct ExactPush { int task; int chunkCount; int a2; int a3; int a4; int a5; int a6; int a7; };
extern "C" __global__ void __launch_bounds__(256) wg_tile_put(ExactPush p)
{
    int j = blockIdx.x;
    if (j >= p.chunkCount) return;
    const int* map = (const int*)vf_b[12];
    int tile = map[j * 2], slot = map[j * 2 + 1];
    const int* src = (const int*)vf_b[10] + (size_t)j * p.a2 * 256;
    int* dst = gTS + (size_t)tile * p.a2 * 256;
    for (int i = threadIdx.x; i < p.a2 * 256; i += 256) dst[i] = src[i];
    const int* bs = (const int*)vf_b[11] + (size_t)slot * p.a3;
    int* bd = (int*)gTB + (size_t)tile * p.a3;
    for (int i = threadIdx.x; i < p.a3; i += 256) bd[i] = bs[i];
}
