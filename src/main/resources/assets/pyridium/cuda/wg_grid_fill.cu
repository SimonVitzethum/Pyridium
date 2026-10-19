// wg_grid_fill.cu - writes the block minima (x, z) of a dense chunk grid into an ivec2 array (binding 0), so that no
// per-chunk coordinate list has to be produced on the CPU. Push: a0 = count, a1 = grid width (chunks), a2/a3 = origin chunk x/z.
#include "wg_prelude.cuh"
struct FillPush { int a[8]; };
extern "C" __global__ void __launch_bounds__(256) wg_grid_fill(FillPush p)
{
    int i = blockIdx.x * 256 + threadIdx.x;
    if (i >= p.a[0]) return;
    int* out = (int*)vf_b[0];
    out[i * 2] = (p.a[2] + i % p.a[1]) * 16;
    out[i * 2 + 1] = (p.a[3] + i / p.a[1]) * 16;
}
