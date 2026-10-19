// wgf_misc_geode.cuh - GeodeFeature (amethyst geode) of the Misc family, incl. the NormalNoise (PerlinNoise stack) seeded from the world seed
// with WorldgenRandom(LegacyRandomSource(seed)) exactly like GeodeFeature.place. Host only supplies octave parameters.
//
// Record layout (MiscEncoder.geode):
//  0 type, 1..5 providers (filling, inner, alternateInner, middle, outer), 6 nPlacements, 7 placementsOff (nPlacements * 12 words: [dir*2+waterlogged]),
//  8 cannotReplaceSet, 9 invalidSet, 10/11 filling(double), 12/13 inner, 14/15 middle, 16/17 outer, 18/19 baseCrackSize, 20 crackChance(double lo), 21 chanceHi,
//  22 crackPointOffset, 23/24 usePotential(double), 25/26 useAlternate(double), 27 requireAlt, 28 outerWallNode, 29 outerWallMax, 30 distNode,
//  31 pointOffsetNode, 32 minGen, 33 maxGen, 34/35 noiseMultiplier(double), 36 invalidThreshold, 37 nOctaves, 38.. per octave: [freq0 lo, hi, freq1 lo, hi, valueFactorBits, hash]
//  (after octaves, at 38 + 6*nOct:) clusterGrowSet, sourceFluidSet, airState
#pragma once
#include "wgf_misc_util.cuh"

#define FT_GEODE 0x308

__device__ __constant__ signed char MG_GRAD[16][3] = {{1, 1, 0}, {-1, 1, 0}, {1, -1, 0}, {-1, -1, 0}, {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
                                                    {0, 1, 1}, {0, -1, 1}, {0, 1, -1}, {0, -1, -1}, {1, 1, 0}, {0, -1, 1}, {-1, 1, 0}, {0, -1, -1}};

__device__ __forceinline__ double mgD(const int* w) { return __longlong_as_double((jlong)((julong)(uint)w[0] | ((julong)(uint)w[1] << 32))); }

struct MPerlin {
    unsigned char p[256];
    double ox, oy, oz;
};
// new PerlinNoise(RandomSource): GradientNoise(random, 256.0)
__device__ void mgPerlinInit(MPerlin& n, LRand& r)
{
    n.ox = rNextDouble(r) * 256.0;
    n.oy = rNextDouble(r) * 256.0;
    n.oz = rNextDouble(r) * 256.0;
    for (int i = 0; i < 256; i++) n.p[i] = (unsigned char)i;
    for (int i = 0; i < 256; i++) {
        int off = rNextInt(r, 256 - i);
        unsigned char t = n.p[i];
        n.p[i] = n.p[off + i];
        n.p[off + i] = t;
    }
}
__device__ __forceinline__ int mgPerm(const MPerlin& n, int x) { return n.p[x & 0xFF]; }
__device__ __forceinline__ float mgGradDot(int hash, float x, float y, float z)
{
    int h = hash & 15;
    return (float)MG_GRAD[h][0] * x + (float)MG_GRAD[h][1] * y + (float)MG_GRAD[h][2] * z;
}
__device__ __forceinline__ float mgSmooth(float x) { return x * x * x * (x * (x * 6.0f - 15.0f) + 10.0f); }
__device__ __forceinline__ float mgLerp(float a, float p0, float p1) { return p0 + a * (p1 - p0); }
__device__ __forceinline__ float mgLerp2(float a1, float a2, float x00, float x10, float x01, float x11) { return mgLerp(a2, mgLerp(a1, x00, x10), mgLerp(a1, x01, x11)); }
__device__ __forceinline__ double mgWrap(double x)
{
    const double HALF = 16777215.999999998;   // Math.nextDown(1.6777216E7)
    return (x >= -HALF && x < HALF) ? x : x - floor(x / 3.3554432E7 + 0.5) * 3.3554432E7;
}
// PerlinNoise.get(x, y, z)
__device__ float mgPerlinGet(const MPerlin& n, double _x, double _y, double _z)
{
    double x = mgWrap(_x) + n.ox, y = mgWrap(_y) + n.oy, z = mgWrap(_z) + n.oz;
    int fx = mthFloor(x), fy = mthFloor(y), fz = mthFloor(z);
    float rx = (float)(x - (double)fx), ry = (float)(y - (double)fy), rz = (float)(z - (double)fz);
    int x0 = mgPerm(n, fx), x1 = mgPerm(n, fx + 1);
    int xy00 = mgPerm(n, x0 + fy), xy01 = mgPerm(n, x0 + fy + 1), xy10 = mgPerm(n, x1 + fy), xy11 = mgPerm(n, x1 + fy + 1);
    float d000 = mgGradDot(mgPerm(n, xy00 + fz), rx, ry, rz);
    float d100 = mgGradDot(mgPerm(n, xy10 + fz), rx - 1.0f, ry, rz);
    float d010 = mgGradDot(mgPerm(n, xy01 + fz), rx, ry - 1.0f, rz);
    float d110 = mgGradDot(mgPerm(n, xy11 + fz), rx - 1.0f, ry - 1.0f, rz);
    float d001 = mgGradDot(mgPerm(n, xy00 + fz + 1), rx, ry, rz - 1.0f);
    float d101 = mgGradDot(mgPerm(n, xy10 + fz + 1), rx - 1.0f, ry, rz - 1.0f);
    float d011 = mgGradDot(mgPerm(n, xy01 + fz + 1), rx, ry - 1.0f, rz - 1.0f);
    float d111 = mgGradDot(mgPerm(n, xy11 + fz + 1), rx - 1.0f, ry - 1.0f, rz - 1.0f);
    float xa = mgSmooth(rx), ya = mgSmooth(ry), za = mgSmooth(rz);
    return mgLerp(za, mgLerp2(xa, ya, d000, d100, d010, d110), mgLerp2(xa, ya, d001, d101, d011, d111));
}

struct MGeodeNoise {
    MPerlin n[4];
    int count;           // layers (2 per octave)
    double freq[4];
    float amp[4];
};
// NormalNoise.create(new WorldgenRandom(new LegacyRandomSource(seed)))
__device__ void mgNoiseInit(MGeodeNoise& g, const int* f)
{
    jlong seed = (jlong)((julong)(uint)gFC[FC_SEEDLO] | ((julong)(uint)gFC[FC_SEEDHI] << 32));
    LRand r;
    lSeed(r, seed);
    jlong first = rNextLong(r);    // forkPositional() seeds
    jlong second = rNextLong(r);
    int nOct = f[37];
    g.count = nOct * 2;
    for (int o = 0; o < nOct; o++) {
        const int* w = f + 38 + o * 6;
        int hash = w[5];
        LRand a;
        lSeed(a, (jlong)hash ^ first);
        mgPerlinInit(g.n[o * 2], a);
        LRand b;
        lSeed(b, (jlong)hash ^ second);
        mgPerlinInit(g.n[o * 2 + 1], b);
        g.freq[o * 2] = mgD(w);
        g.freq[o * 2 + 1] = mgD(w + 2);
        g.amp[o * 2] = __int_as_float(w[4]);
        g.amp[o * 2 + 1] = __int_as_float(w[4]);
    }
}
// NoiseStack.get(x, y, z)
__device__ float mgNoiseGet(const MGeodeNoise& g, double x, double y, double z)
{
    float value = 0.0f;
    for (int i = 0; i < g.count; i++) {
        double fr = g.freq[i];
        float v = mgPerlinGet(g.n[i], x * fr, y * fr, z * fr);
        value += g.amp[i] * v;
    }
    return value;
}

#define MG_BOX_WORDS 1460

__device__ __forceinline__ bool mgSafeSet(FCtx& c, const int* f, int x, int y, int z, int state)
{
    if (!inSet(f[8], getBlock(x, y, z))) { setBlock(c, x, y, z, state); return true; }
    return false;
}

__device__ bool placeGeode(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int nOct = f[37];
    const int tail = 38 + nOct * 6;
    int px[20], py[20], pz[20], poff[20];
    int numPoints = pvInt(gFT, f[30], c.r);
    MGeodeNoise noise;
    mgNoiseInit(noise, f);
    int crackX[3], crackY[3], crackZ[3];
    int nCrack = 0;
    double crackSizeAdjustment = (double)numPoints / (double)f[29];
    double innerAir = 1.0 / sqrt(mgD(f + 10));
    double innermostBlockLayer = 1.0 / sqrt(mgD(f + 12) + crackSizeAdjustment);
    double innerCrust = 1.0 / sqrt(mgD(f + 14) + crackSizeAdjustment);
    double outerCrust = 1.0 / sqrt(mgD(f + 16) + crackSizeAdjustment);
    double cd = rNextDouble(c.r);
    double crackSize = 1.0 / sqrt(mgD(f + 18) + cd / 2.0 + (numPoints > 3 ? crackSizeAdjustment : 0.0));
    float cf = rNextFloat(c.r);
    bool shouldGenerateCrack = (double)cf < mgD(f + 20);
    int numInvalid = 0;
    for (int i = 0; i < numPoints; i++) {
        int x = pvInt(gFT, f[28], c.r);
        int y = pvInt(gFT, f[28], c.r);
        int z = pvInt(gFT, f[28], c.r);
        int qx = ox + x, qy = oy + y, qz = oz + z;
        int st = getBlock(qx, qy, qz);
        if (mAir(st) || inSet(f[9], st)) {
            if (++numInvalid > f[36]) return false;
        }
        px[i] = qx; py[i] = qy; pz[i] = qz;
        poff[i] = pvInt(gFT, f[31], c.r);
    }
    if (shouldGenerateCrack) {
        int offsetIndex = rNextInt(c.r, 4);
        int co = numPoints * 2 + 1;
        int ax = 0, az = 0;
        if (offsetIndex == 0) { ax = co; az = 0; }
        else if (offsetIndex == 1) { ax = 0; az = co; }
        else if (offsetIndex == 2) { ax = co; az = co; }
        else { ax = 0; az = 0; }
        crackX[0] = ox + ax; crackY[0] = oy + 7; crackZ[0] = oz + az;
        crackX[1] = ox + ax; crackY[1] = oy + 5; crackZ[1] = oz + az;
        crackX[2] = ox + ax; crackY[2] = oy + 1; crackZ[2] = oz + az;
        nCrack = 3;
    }
    unsigned int potential[MG_BOX_WORDS];
    for (int i = 0; i < MG_BOX_WORDS; i++) potential[i] = 0;
    const int mn = f[32], mx = f[33];
    const int span = mx - mn + 1;
    const double noiseMul = mgD(f + 34);
    for (int z = oz + mn; z <= oz + mx; z++)
        for (int y = oy + mn; y <= oy + mx; y++)
            for (int x = ox + mn; x <= ox + mx; x++) {
                double noiseOffset = (double)mgNoiseGet(noise, (double)x, (double)y, (double)z) * noiseMul;
                double distSumShell = 0.0;
                for (int i = 0; i < numPoints; i++) {
                    double dx = (double)(x - px[i]), dy = (double)(y - py[i]), dz = (double)(z - pz[i]);
                    double ds = dx * dx + dy * dy + dz * dz;
                    double inv = 1.0 / sqrt(ds + (double)poff[i]);
                    distSumShell += inv + noiseOffset;
                }
                if (!(distSumShell < outerCrust)) {
                    if (distSumShell >= innerAir) {
                        int s = evalStateProvider(c, f[1], x, y, z);
                        mgSafeSet(c, f, x, y, z, s);
                    } else {
                        double distSumCrack = 0.0;
                        for (int i = 0; i < nCrack; i++) {
                            double dx = (double)(x - crackX[i]), dy = (double)(y - crackY[i]), dz = (double)(z - crackZ[i]);
                            double ds = dx * dx + dy * dy + dz * dz;
                            double inv = 1.0 / sqrt(ds + (double)f[22]);
                            distSumCrack += inv + noiseOffset;
                        }
                        if (shouldGenerateCrack && distSumCrack >= crackSize) {
                            mgSafeSet(c, f, x, y, z, f[tail + 2]);
                        } else if (distSumShell >= innermostBlockLayer) {
                            float uf = rNextFloat(c.r);
                            bool useAlt = (double)uf < mgD(f + 25);
                            int s = evalStateProvider(c, useAlt ? f[3] : f[2], x, y, z);
                            mgSafeSet(c, f, x, y, z, s);
                            bool cond = !f[27] || useAlt;
                            if (cond) {
                                float pf = rNextFloat(c.r);
                                if ((double)pf < mgD(f + 23)) {
                                    int bi = (x - ox - mn) + ((y - oy - mn) + (z - oz - mn) * span) * span;
                                    potential[bi >> 5] |= 1u << (bi & 31);
                                }
                            }
                        } else if (distSumShell >= innerCrust) {
                            int s = evalStateProvider(c, f[4], x, y, z);
                            mgSafeSet(c, f, x, y, z, s);
                        } else if (distSumShell >= outerCrust) {
                            int s = evalStateProvider(c, f[5], x, y, z);
                            mgSafeSet(c, f, x, y, z, s);
                        }
                    }
                }
            }
    // potential crystal placements (insertion order = iteration order)
    int total = span * span * span;
    for (int bi = 0; bi < total; bi++) {
        if (!((potential[bi >> 5] >> (bi & 31)) & 1u)) continue;
        int lx = bi % span, rest = bi / span, ly = rest % span, lz = rest / span;
        int cx = ox + mn + lx, cy = oy + mn + ly, cz = oz + mn + lz;
        int pi = rNextInt(c.r, f[6]);
        const int* tbl = gFT + f[7] + pi * 12;
        for (int d = 0; d < 6; d++) {
            int qx = cx + MD_DX[d], qy = cy + MD_DY[d], qz = cz + MD_DZ[d];
            int ps = getBlock(qx, qy, qz);
            int wl = inSet(f[tail + 1], ps) ? 1 : 0;
            if (inSet(f[tail], ps)) {
                mgSafeSet(c, f, qx, qy, qz, tbl[d * 2 + wl]);
                break;
            }
        }
    }
    return true;
}
