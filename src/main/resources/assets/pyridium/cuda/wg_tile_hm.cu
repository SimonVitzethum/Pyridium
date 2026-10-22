// wg_tile_hm.cu - heightmaps (6 types, WG types frozen from here on) and per-chunk biome sets of tile chunks.
// One block (256 threads = columns) per listed chunk. Bindings as wgf_core.cuh (0 states, 1 heightmaps, 2 biomes, 3 biome sets,
// 5 flags, 6 config). Push: a0 = chunk count, a2 = first tile chunk.
#include "wgf_core.cuh"
struct ExactPush { int task; int chunkCount; int a2; int a3; int a4; int a5; int a6; int a7; };
extern "C" __global__ void __launch_bounds__(256) wg_tile_hm(ExactPush p)
{
    int k = blockIdx.x;
    if (k >= p.chunkCount) return;
    int tile = p.a2 + k;            // a2 = first tile chunk (all tile chunks are processed in index order)
    int tid = threadIdx.x;
    int H = gFC[FC_H];
    int z = tid & 15, x = tid >> 4;
    const int* col = gTS + (size_t)tile * H * 256 + z + x * 16;
    int h[6] = {0, 0, 0, 0, 0, 0};
    for (int yi = H - 1; yi >= 0; yi--) {
        int fl = gFlg[stId(col[yi * 256])];
        int y1 = yi + 1;
        if (!(fl & F_AIR)) { if (!h[0]) h[0] = y1; if (!h[1]) h[1] = y1; }
        if (fl & F_MOTION) { if (!h[2]) h[2] = y1; if (!h[3]) h[3] = y1; }
        if ((fl & F_HM_MB) && !h[4]) h[4] = y1;
        if ((fl & F_HM_NL) && !h[5]) h[5] = y1;
    }
    for (int t = 0; t < 6; t++) gHM[((size_t)tile * 6 + t) * 256 + tid] = (unsigned short)h[t];
    // biome set
    int qn = gFC[FC_QH] * 16, BW = gFC[FC_BW];
    unsigned int* bs = (unsigned int*)gBSet + (size_t)tile * BW;
    for (int q = tid; q < qn; q += 256) {
        int b = gTB[(size_t)tile * qn + q];
        atomicOr(bs + (b >> 5), 1u << (b & 31));
    }
}
