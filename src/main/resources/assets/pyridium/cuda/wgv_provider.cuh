// wgv_provider.cuh - IntProvider / FloatProvider / HeightProvider as node tables (see ProviderCompiler.java).
// Node = 8 ints: [kind, a0..a6]; floats are stored as bit patterns. Anchors of height providers are
// resolved on the host (WorldGenerationContext is fixed per dimension).
#pragma once
#include "wgv_rng.cuh"

#define PV_NODE 8
__device__ __forceinline__ float pvF(int v) { return __int_as_float(v); }

// ---- IntProvider kinds: 0 constant(v) 1 uniform(min,max) 2 biased_to_bottom(min,max) 3 clamped(src,min,max)
// 4 clamped_normal(mean,dev,min,max) 5 trapezoid(min,max,plateau) 6 very_biased_to_bottom(min,max)
// 7 weighted_list(aux offset, count, total) ; weights aux: [node, weight] pairs
template <class R> __device__ int pvInt(const int* t, int n, R& r)
{
    const int* p = t + n * PV_NODE;
    switch (p[0]) {
    case 0: return p[1];
    case 1: return mthBetweenIncl(r, p[1], p[2]);
    case 2: { int a = rNextInt(r, p[2] - p[1] + 1); int b = rNextInt(r, a + 1); return p[1] + b; }
    case 3: { int v = pvInt(t, p[1], r); return v < p[2] ? p[2] : (v > p[3] ? p[3] : v); }
    case 5: {
        int mn = p[1], mx = p[2], pl = p[3];
        if (pl == 0 && mx == -mn) { int a = rNextInt(r, mx + 1); int b = rNextInt(r, mx + 1); return a - b; }
        int range = mx - mn;
        if (pl == range) return mthBetweenIncl(r, mn, mx);
        int ps = (range - pl) / 2, pe = range - ps;
        int a = mthBetweenIncl(r, 0, pe); int b = mthBetweenIncl(r, 0, ps);
        return mn + a + b;
    }
    case 6: { int a = rNextInt(r, p[2] - p[1] + 1); int b = rNextInt(r, a + 1); int c = rNextInt(r, b + 1); return p[1] + c; }
    case 7: {
        int sel = rNextInt(r, p[3]);
        const int* aux = t + p[1];
        int acc = 0;
        for (int i = 0; i < p[2]; i++) { acc += aux[i * 2 + 1]; if (sel < acc) return pvInt(t, aux[i * 2], r); }
        return pvInt(t, aux[0], r);
    }
    }
    return 0;
}

// ---- FloatProvider kinds: 0 constant(v) 1 uniform(min,max) 2 trapezoid(min,max,plateau) [4 clamped_normal not exact yet]
template <class R> __device__ float pvFloat(const int* t, int n, R& r)
{
    const int* p = t + n * PV_NODE;
    switch (p[0]) {
    case 0: return pvF(p[1]);
    case 1: return mthBetween(r, pvF(p[1]), pvF(p[2]));
    case 2: {
        float mn = pvF(p[1]), mx = pvF(p[2]), pl = pvF(p[3]);
        float range = mx - mn;
        float ps = (range - pl) / 2.0f;
        float pe = range - ps;
        float a = rNextFloat(r); float b = rNextFloat(r);
        return mn + a * pe + b * ps;
    }
    }
    return 0.0f;
}

// ---- HeightProvider kinds: 0 constant(y) 1 uniform(min,max) 2 biased_to_bottom(min,max,inner)
// 3 very_biased_to_bottom(min,max,inner) 4 trapezoid(min,max,plateau) 5 weighted_list(aux,count,total)
template <class R> __device__ int pvHeight(const int* t, int n, R& r)
{
    const int* p = t + n * PV_NODE;
    switch (p[0]) {
    case 0: return p[1];
    case 1: return p[1] > p[2] ? p[1] : mthBetweenIncl(r, p[1], p[2]);
    case 2: {
        int mn = p[1], mx = p[2], inner = p[3];
        if (mx - mn - inner + 1 <= 0) return mn;
        int limit = rNextInt(r, mx - mn - inner + 1);
        return rNextInt(r, limit + inner) + mn;
    }
    case 3: {
        int mn = p[1], mx = p[2], inner = p[3];
        if (mx - mn - inner + 1 <= 0) return mn;
        int up = mthNextInt(r, mn + inner, mx);
        int biased = mthNextInt(r, mn, up - 1);
        return mthNextInt(r, mn, biased - 1 + inner);
    }
    case 4: {
        int mn = p[1], mx = p[2], pl = p[3];
        if (mn > mx) return mn;
        int range = mx - mn;
        if (pl >= range) return mthBetweenIncl(r, mn, mx);
        int ps = (range - pl) / 2, pe = range - ps;
        int a = mthBetweenIncl(r, 0, pe); int b = mthBetweenIncl(r, 0, ps);
        return mn + a + b;
    }
    case 5: {
        int sel = rNextInt(r, p[3]);
        const int* aux = t + p[1];
        int acc = 0;
        for (int i = 0; i < p[2]; i++) { acc += aux[i * 2 + 1]; if (sel < acc) return pvHeight(t, aux[i * 2], r); }
        return pvHeight(t, aux[0], r);
    }
    }
    return 0;
}
