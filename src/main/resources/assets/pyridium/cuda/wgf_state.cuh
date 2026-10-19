// wgf_state.cuh - BlockStateProvider evaluation (owner: infra). Record layout is defined by gen/StateProviderEncoder.java.
//
// Records ([kind, ...]); states are Block.BLOCK_STATE_REGISTRY ids, floats/doubles are stored as bit patterns:
//   SP_SIMPLE        state
//   SP_WEIGHTED      n total (state weight)*n                   WeightedList.getRandomOrThrow: nextInt(total), cumulative walk
//   SP_RANDOM_BLOCK  n state*n                                  HolderSet.getRandomElement (no draw when n == 0; getState then reads the level)
//   SP_ROTATED       src dir(-1 = Direction.getRandom) table0..table5   trySetValue(AXIS/FACING/HORIZONTAL_FACING) as sparse state maps
//   SP_RANDOMIZED    src intNode minV width table               setValue(IntegerProperty, values.sample(random)) as sparse state map
//   SP_NOISE         stack scaleLo scaleHi n state*n             NoiseProvider
//   SP_THRESHOLD     stack scaleLo scaleHi thr(float) chance(float) default nLow nHigh low* high*   NoiseThresholdProvider
//   SP_DUAL          stack scaleLo scaleHi slowStack slowScale(float) varMin varMaxPlus1 n state*n    DualNoiseProvider
//   SP_RULE          fallback(-1 none) n (pred then)*n           RuleBasedStateProvider
// Sparse state map: [count, width, (in, out0..out{width-1})*count] sorted by `in`; a state without an entry maps to itself.
#pragma once
#include "wgf_core.cuh"
#include "wgf_infra.cuh"

#define SP_SIMPLE 0
#define SP_WEIGHTED 1
#define SP_RANDOM_BLOCK 2
#define SP_ROTATED 3
#define SP_RANDOMIZED 4
#define SP_NOISE 5
#define SP_THRESHOLD 6
#define SP_DUAL 7
#define SP_RULE 8

// sparse state map lookup: returns the value-th output for `in` (identity when absent)
__device__ int spMapLookup(int table, int in, int value)
{
    const int* t = gFT + table;
    int cnt = t[0], w = t[1];
    int lo = 0, hi = cnt - 1;
    while (lo <= hi) {
        int mid = (lo + hi) >> 1;
        int key = t[2 + mid * (1 + w)];
        if (key == in) return t[2 + mid * (1 + w) + 1 + value];
        if (key < in) lo = mid + 1; else hi = mid - 1;
    }
    return in;
}

// NoiseBasedStateProvider.getNoiseValue(pos, scale): noise.get(x * scale, y * scale, z * scale)
__device__ float spNoiseValue(int stack, int x, int y, int z, double scale)
{
    double sx = (double)x * scale;
    double sy = (double)y * scale;
    double sz = (double)z * scale;
    return noiseStackGet(gFT + stack, sx, sy, sz);
}
// NoiseProvider.getRandomState(states, noiseValue)
__device__ __forceinline__ int spPickByNoise(const int* states, int n, float noiseValue)
{
    float t = (1.0f + noiseValue) / 2.0f;
    float pv = t < 0.0f ? 0.0f : fminf(t, 0.9999f);   // Mth.clamp(float): value < min ? min : Math.min(value, max)
    float f = pv * (float)n;
    return states[(int)f];
}

// returns the state id, or -1 for Java null (only RandomBlockProvider without blocks / RuleBased without a match)
__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z);

__device__ int evalStateProvider(FCtx& c, int off, int x, int y, int z)
{
    int r = evalStateProviderOpt(c, off, x, y, z);
    return r < 0 ? getBlock(x, y, z) : r;   // RandomBlockProvider.getState / RuleBasedStateProvider.getState fall back to the level
}

__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z)
{
    const int* p = gFT + off;
    switch (p[0]) {
    case SP_SIMPLE: return p[1];
    case SP_WEIGHTED: {
        int sel = rNextInt(c.r, p[2]);
        const int* e = p + 3;
        for (int i = 0; i < p[1]; i++) {
            sel -= e[i * 2 + 1];
            if (sel < 0) return e[i * 2];
        }
        return e[0];
    }
    case SP_RANDOM_BLOCK: {
        if (p[1] == 0) return -1;
        int i = rNextInt(c.r, p[1]);
        return p[2 + i];
    }
    case SP_ROTATED: {
        int d = p[2];
        if (d < 0) d = rNextInt(c.r, 6);
        int s = evalStateProvider(c, p[1], x, y, z);
        return spMapLookup(p[3 + d], s, 0);
    }
    case SP_RANDOMIZED: {
        int s = evalStateProvider(c, p[1], x, y, z);
        int v = pvInt(gFT, p[2], c.r);
        int idx = v - p[3];
        if (idx < 0 || idx >= p[4]) return s;     // Vanilla would throw (value out of range); never in valid data
        return spMapLookup(p[5], s, idx);
    }
    case SP_NOISE: {
        double scale = ftDouble(p + 2);
        float nv = spNoiseValue(p[1], x, y, z, scale);
        return spPickByNoise(p + 5, p[4], nv);
    }
    case SP_THRESHOLD: {
        double scale = ftDouble(p + 2);
        double local = (double)spNoiseValue(p[1], x, y, z, scale);
        float thr = __int_as_float(p[4]);
        const int* low = p + 9;
        const int* high = low + p[7];
        if (local < (double)thr) return low[rNextInt(c.r, p[7])];
        float f = rNextFloat(c.r);
        if (f < __int_as_float(p[5])) return high[rNextInt(c.r, p[8])];
        return p[6];
    }
    case SP_DUAL: {
        double scale = ftDouble(p + 2);
        float slowScale = __int_as_float(p[5]);
        // getSlowNoiseValue: pos * slowScale is a float product
        float vn = noiseStackGet(gFT + p[4], (double)((float)x * slowScale), (double)((float)y * slowScale), (double)((float)z * slowScale));
        double varietyNoise = (double)vn;
        // (int) Mth.clampedMap(varietyNoise, -1.0, 1.0, min, max + 1)
        double minV = (double)p[6], maxV = (double)p[7];
        double inv = (varietyNoise - (-1.0)) / (1.0 - (-1.0));
        double fac = inv;   // Mth.inverseLerp(value, from, to) = (value - from) / (to - from)
        double mapped = fac < 0.0 ? minV : (fac > 1.0 ? maxV : minV + fac * (maxV - minV));
        int localVariety = (int)mapped;
        const int* states = p + 9;
        int n = p[8];
        // possibleStates: localVariety entries picked by the slow noise at shifted positions
        // then getRandomState(possibleStates, pos, scale): index by the main noise over the list of size localVariety
        float nvMain = spNoiseValue(p[1], x, y, z, scale);
        float t = (1.0f + nvMain) / 2.0f;
        float pv = t < 0.0f ? 0.0f : fminf(t, 0.9999f);
        float fi = pv * (float)localVariety;
        int pick = (int)fi;
        // only the picked list entry is observable: entry `pick` = getRandomState(states, slowNoise(pos + (pick*54545, 0, pick*34234)))
        int sx = x + jmul32(pick, 54545), sz = z + jmul32(pick, 34234);
        float sv = noiseStackGet(gFT + p[4], (double)((float)sx * slowScale), (double)((float)y * slowScale), (double)((float)sz * slowScale));
        return spPickByNoise(states, n, sv);
    }
    case SP_RULE: {
        for (int i = 0; i < p[2]; i++) {
            if (evalBlockPredicate(c, p[3 + i * 2], x, y, z)) {
                int s = evalStateProviderOpt(c, p[3 + i * 2 + 1], x, y, z);
                if (s >= 0) return s;
            }
        }
        if (p[1] < 0) return -1;
        return evalStateProviderOpt(c, p[1], x, y, z);
    }
    }
    return gFC[FC_AIR];
}
__device__ int evalStateProviderOpt(FCtx& c, int off, int x, int y, int z)
{
    return evalStateProvider(c, off, x, y, z);   // TODO infra: -1 for null
}
