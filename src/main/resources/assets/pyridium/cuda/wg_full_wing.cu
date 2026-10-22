// wg_full_wing.cu - biome window gather on a dense biome grid (no slot tables built on the CPU).
// The terrain batch is the chunk rectangle (sw x sd chunks, chunk j = (j % sw, j / sw)); the biome grid (gw chunks wide) covers the tile
// plus a 1-chunk ring. window: 6x6 quarts (x/z quart -1..4 around the chunk) of terrain biome indices.
// bindings: 0 biome grid output (cell * quarts + qy + (qx + qz * 4) * qh), 2 bioMap (biome pipe index -> terrain pipe index), 3 window out
// push: a0 chunks, a1 qh, a2 quarts per chunk (biome output), a3 vertical subsampling ys, a4 qh of the biome output, a5 sw, a6 grid width,
//       a7 = (rect origin z - grid origin z) << 16 | (rect origin x - grid origin x)
#include "wg_full_common.cuh"
extern "C" __global__ void __launch_bounds__(128) wg_full_wing(FullPush p)
{
    int c = blockIdx.y;
    int qh = p.a[1];
    int t = blockIdx.x * blockDim.x + threadIdx.x;
    if (c >= p.a[0] || t >= 36 * qh) return;
    const int* bio = (const int*)vf_b[0];
    const int* map = (const int*)vf_b[2];
    int* win = (int*)vf_b[3];
    int y = t % qh, cell = t / qh;
    int ix = cell % 6, iz = cell / 6;
    int qx = ix - 1, qz = iz - 1;
    int dxc = qx < 0 ? -1 : (qx > 3 ? 1 : 0), dzc = qz < 0 ? -1 : (qz > 3 ? 1 : 0);
    int lx = qx - 4 * dxc, lz = qz - 4 * dzc;
    int gx = (p.a[7] & 0xffff) + c % p.a[5] + dxc, gz = (p.a[7] >> 16) + c / p.a[5] + dzc;
    int slot = gz * p.a[6] + gx;
    int b = bio[(size_t)slot * p.a[2] + y / p.a[3] + (lx + lz * 4) * p.a[4]];
    win[(size_t)c * 36 * qh + t] = map[b];
}
