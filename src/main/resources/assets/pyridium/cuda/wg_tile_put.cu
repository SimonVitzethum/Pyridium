// wg_tile_put.cu - copies a terrain batch (chunk rectangle) into the tile: block states and biome quarts. One block per chunk.
// Bindings: 0 tile states, 2 tile biomes, 10 source states (batch layout), 11 biome grid output, 12 config ints:
//   0 rect width (chunks), 1 tile width, 2 rect x - tile x, 3 rect z - tile z, 4 biome grid width, 5 rect x - grid x, 6 rect z - grid z
// Push: a0 = chunk count, a2 = height, a3 = quarts per chunk.
#include "wgf_core.cuh"
struct ExactPush { int task; int chunkCount; int a2; int a3; int a4; int a5; int a6; int a7; };
extern "C" __global__ void __launch_bounds__(256) wg_tile_put(ExactPush p)
{
    int j = blockIdx.x;
    if (j >= p.chunkCount) return;
    const int* cfg = (const int*)vf_b[12];
    int jx = j % cfg[0], jz = j / cfg[0];
    int tile = (cfg[3] + jz) * cfg[1] + cfg[2] + jx;
    int slot = (cfg[6] + jz) * cfg[4] + cfg[5] + jx;
    const int* src = (const int*)vf_b[10] + (size_t)j * p.a2 * 256;
    int* dst = gTS + (size_t)tile * p.a2 * 256;
    for (int i = threadIdx.x; i < p.a2 * 256; i += 256) dst[i] = src[i];
    const int* bs = (const int*)vf_b[11] + (size_t)slot * p.a3;
    int* bd = (int*)gTB + (size_t)tile * p.a3;
    for (int i = threadIdx.x; i < p.a3; i += 256) bd[i] = bs[i];
}
