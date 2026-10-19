// wgf_misc_cave.cuh - dripstone / speleothem features of the Misc family: SpeleothemFeature, SpeleothemClusterFeature, LargeDripstoneFeature
// (+ SpeleothemUtils). Records are written by MiscEncoder (see layouts at each function).
#pragma once
#include "wgf_misc_util.cuh"

#define FT_SPELEOTHEM 0x309
#define FT_SPELEOCLUSTER 0x30a
#define FT_LARGEDRIP 0x30b

// Float provider used by this family: [0, pvNode] (generic node) or [1, mean, deviation, min, max] (ClampedNormalFloat, bits)
__device__ float mFloat(FCtx& c, int off)
{
    const int* p = gFT + off;
    if (p[0] == 0) return pvFloat(gFT, p[1], c.r);
    // ClampedNormalFloat.sample = Mth.clamp(Mth.normal(random, mean, deviation), min, max); normal = mean + (float)nextGaussian * deviation
    float mean = fbits(p[1]), dev = fbits(p[2]), mn = fbits(p[3]), mx = fbits(p[4]);
    double g = rGaussian(c.r);
    float v = mean + (float)g * dev;
    return mthClampF(v, mn, mx);
}

// Speleothem config pointer: [baseState, repSet, baseOrRepSet, waterSet, pointedTableOff]
// pointed table: [dirIdx(0 down,1 up)*10 + thickness*2 + waterlogged], thickness 0 TIP_MERGE 1 TIP 2 FRUSTUM 3 MIDDLE 4 BASE
struct SpCfg { int baseState, rep, baseOrRep, water, pointed; };

__device__ __forceinline__ bool spPlaceBase(FCtx& c, const SpCfg& s, int x, int y, int z)
{
    if (inSet(s.rep, getBlock(x, y, z))) { setBlock(c, x, y, z, s.baseState); return true; }
    return false;
}
__device__ void spGrow(FCtx& c, const SpCfg& s, int x, int y, int z, int dir, int height, bool merged)
{
    if (!inSet(s.baseOrRep, getBlockRel(x, y, z, mdOpp(dir)))) return;
    const int* tbl = gFT + s.pointed;
    int px = x, py = y, pz = z;
    int d = dir == 0 ? 0 : 1;
    int n = height;
    // buildBaseToTipColumn: [BASE, MIDDLE x (n-3)] if n >= 3, FRUSTUM if n >= 2, TIP / TIP_MERGE
    for (int i = 0; i < n; i++) {
        int th;
        if (i == n - 1) th = merged ? 0 : 1;
        else if (i == n - 2) th = 2;
        else if (i == 0) th = 4;
        else th = 3;
        int wl = inSet(s.water, getBlock(px, py, pz)) ? 1 : 0;
        setBlock(c, px, py, pz, tbl[d * 10 + th * 2 + wl]);
        px += MD_DX[dir]; py += MD_DY[dir]; pz += MD_DZ[dir];
    }
}

// ---------------------------------------------------------------- SpeleothemFeature
// [type, baseState, repSet, baseOrRepSet, waterSet, pointedOff, tallerBits, dirSpreadBits, r2Bits, r3Bits, emptyOrWaterSet]
__device__ bool placeSpeleothem(FCtx& c, const int* f, int x, int y, int z)
{
    SpCfg s = {f[1], f[2], f[3], f[4], f[5]};
    bool above = inSet(s.baseOrRep, getBlock(x, y + 1, z));
    bool below = inSet(s.baseOrRep, getBlock(x, y - 1, z));
    int dir;
    if (above && below) dir = rNextBool(c.r) ? 0 : 1;
    else if (above) dir = 0;
    else if (below) dir = 1;
    else return false;
    int rx = x + MD_DX[mdOpp(dir)], ry = y + MD_DY[mdOpp(dir)], rz = z + MD_DZ[mdOpp(dir)];
    // createPatchOfBaseBlocks
    spPlaceBase(c, s, rx, ry, rz);
    for (int h = 0; h < 4; h++) {
        int d = MD_HORIZ[h];
        float a = rNextFloat(c.r);
        if (!(a > fbits(f[7]))) {
            int x1 = rx + MD_DX[d], y1 = ry, z1 = rz + MD_DZ[d];
            spPlaceBase(c, s, x1, y1, z1);
            float b = rNextFloat(c.r);
            if (!(b > fbits(f[8]))) {
                int d2 = rNextInt(c.r, 6);
                int x2 = x1 + MD_DX[d2], y2 = y1 + MD_DY[d2], z2 = z1 + MD_DZ[d2];
                spPlaceBase(c, s, x2, y2, z2);
                float cc = rNextFloat(c.r);
                if (!(cc > fbits(f[9]))) {
                    int d3 = rNextInt(c.r, 6);
                    spPlaceBase(c, s, x2 + MD_DX[d3], y2 + MD_DY[d3], z2 + MD_DZ[d3]);
                }
            }
        }
    }
    int height = 1;
    float t = rNextFloat(c.r);
    if (t < fbits(f[6]) && inSet(f[10], getBlockRel(x, y, z, dir))) height = 2;
    spGrow(c, s, x, y, z, dir, height, false);
    return true;
}

// ---------------------------------------------------------------- SpeleothemClusterFeature
// [type, baseState, repSet, baseOrRepSet, waterSet, pointedOff, range, heightNode, radiusNode, maxHeightDiff, heightDeviation, thicknessNode,
//  densityOff, wetnessOff, chanceMaxBits, maxDistEdge, maxDistCenter, emptyOrWaterSet, neitherSet, baseStoneSet, adjWaterSet(=baseStone|waterFluid),
//  lavaSet, waterBlockSet, baseBlockIsSet, pointedIsSet, waterState]
struct ClIn { int set; __device__ bool operator()(int s) const { return inSet(set, s); } };
struct ClEdge { int set; __device__ bool operator()(int s) const { return inSet(set, s); } };

__device__ bool clCanBeAdj(const int* f, int x, int y, int z) { return inSet(f[20], getBlock(x, y, z)); }
__device__ bool clCanPlacePool(const int* f, int x, int y, int z)
{
    int st = getBlock(x, y, z);
    if (!inSet(f[22], st) && !inSet(f[23], st) && !inSet(f[24], st)) {
        if (inSet(f[25], getBlock(x, y + 1, z))) return false;   // fluid is water tag
        for (int h = 0; h < 4; h++) {
            int d = MD_HORIZ[h];
            if (!clCanBeAdj(f, x + MD_DX[d], y, z + MD_DZ[d])) return false;
        }
        return clCanBeAdj(f, x, y - 1, z);
    }
    return false;
}
__device__ int clSpeleoHeight(FCtx& c, const int* f, int dx, int dz, float density, int maxHeight)
{
    float rf = rNextFloat(c.r);
    if (rf > density) return 0;
    int dist = (dx < 0 ? -dx : dx) + (dz < 0 ? -dz : dz);
    float heightMean = (float)mthClampedMapD((double)dist, 0.0, (double)f[16], (double)maxHeight / 2.0, 0.0);
    // randomBetweenBiased -> ClampedNormalFloat.sample(random, mean, (float)deviation, 0.0F, (float)maxHeight)
    double g = rGaussian(c.r);
    float v = heightMean + (float)g * (float)f[10];
    v = mthClampF(v, 0.0f, (float)maxHeight);
    return (int)v;
}
__device__ void clReplaceBase(FCtx& c, const SpCfg& s, int x, int y, int z, int maxCount, int dir)
{
    for (int i = 0; i < maxCount; i++) {
        if (!spPlaceBase(c, s, x, y, z)) return;
        x += MD_DX[dir]; y += MD_DY[dir]; z += MD_DZ[dir];
    }
}
__device__ void clPlaceColumn(FCtx& c, const int* f, const SpCfg& s, int px, int py, int pz, int dx, int dz, float chanceOfWater, double chanceStal, int clusterHeight,
                              float density)
{
    ClIn in = {f[17]};
    ClEdge ed = {f[18]};
    MCol base;
    if (!mColScan(in, ed, px, py, pz, f[6], base)) return;
    bool hasCeil = base.hasCeil, hasBaseFloor = base.hasFloor;
    if (!hasCeil && !hasBaseFloor) return;
    int ceilY = base.ceil, baseFloorY = base.floor;
    float wp = rNextFloat(c.r);
    bool wantPool = wp < chanceOfWater;
    bool colHasFloor = base.hasFloor;
    int colFloor = base.floor;
    if (wantPool && hasBaseFloor && clCanPlacePool(f, px, baseFloorY, pz)) {
        colFloor = baseFloorY - 1;
        colHasFloor = true;
        setBlock(c, px, baseFloorY, pz, f[26]);
    }
    bool hasFloor = colHasFloor;
    int floorY = colFloor;
    double ws = rNextDouble(c.r);
    bool wantStalactite = ws < chanceStal;
    int stalactiteHeight;
    if (hasCeil && wantStalactite && !inSet(f[21], getBlock(px, ceilY, pz))) {
        int ceilingThickness = pvInt(gFT, f[11], c.r);
        clReplaceBase(c, s, px, ceilY, pz, ceilingThickness, 1);
        int maxH;
        if (hasFloor) maxH = clusterHeight < ceilY - floorY ? clusterHeight : ceilY - floorY;
        else maxH = clusterHeight;
        stalactiteHeight = clSpeleoHeight(c, f, dx, dz, density, maxH);
    } else stalactiteHeight = 0;
    double wg = rNextDouble(c.r);
    bool wantStalagmite = wg < chanceStal;
    int stalagmiteHeight;
    if (hasFloor && wantStalagmite && !inSet(f[21], getBlock(px, floorY, pz))) {
        int floorThickness = pvInt(gFT, f[11], c.r);
        clReplaceBase(c, s, px, floorY, pz, floorThickness, 0);
        if (hasCeil) {
            int diff = f[9];
            int rb = mthRandBetweenIncl(c.r, -diff, diff);
            int v = stalactiteHeight + rb;
            stalagmiteHeight = v > 0 ? v : 0;
        } else stalagmiteHeight = clSpeleoHeight(c, f, dx, dz, density, clusterHeight);
    } else stalagmiteHeight = 0;
    int actualStalagmiteHeight, actualStalactiteHeight;
    if (hasCeil && hasFloor && ceilY - stalactiteHeight <= floorY + stalagmiteHeight) {
        int lowestBottom = ceilY - stalactiteHeight > floorY + 1 ? ceilY - stalactiteHeight : floorY + 1;
        int highestTop = floorY + stalagmiteHeight < ceilY - 1 ? floorY + stalagmiteHeight : ceilY - 1;
        int actualBottom = mthRandBetweenIncl(c.r, lowestBottom, highestTop + 1);
        int actualTop = actualBottom - 1;
        actualStalactiteHeight = ceilY - actualBottom;
        actualStalagmiteHeight = actualTop - floorY;
    } else {
        actualStalactiteHeight = stalactiteHeight;
        actualStalagmiteHeight = stalagmiteHeight;
    }
    bool mergeTips = rNextBool(c.r);
    mergeTips = mergeTips && actualStalactiteHeight > 0 && actualStalagmiteHeight > 0 && hasCeil && hasFloor
                && actualStalactiteHeight + actualStalagmiteHeight == ceilY - floorY - 1;
    if (hasCeil) spGrow(c, s, px, ceilY - 1, pz, 0, actualStalactiteHeight, mergeTips);
    if (hasFloor) spGrow(c, s, px, floorY + 1, pz, 1, actualStalagmiteHeight, mergeTips);
}
__device__ bool placeSpeleoCluster(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!inSet(f[17], getBlock(ox, oy, oz))) return false;
    SpCfg s = {f[1], f[2], f[3], f[4], f[5]};
    int height = pvInt(gFT, f[7], c.r);
    float wetness = mFloat(c, f[13]);
    float density = mFloat(c, f[12]);
    int xRadius = pvInt(gFT, f[8], c.r);
    int zRadius = pvInt(gFT, f[8], c.r);
    for (int dx = -xRadius; dx <= xRadius; dx++)
        for (int dz = -zRadius; dz <= zRadius; dz++) {
            int xd = xRadius - (dx < 0 ? -dx : dx);
            int zd = zRadius - (dz < 0 ? -dz : dz);
            int dist = xd < zd ? xd : zd;
            double chance = (double)mthClampedMapF((float)dist, 0.0f, (float)f[15], fbits(f[14]), 1.0f);
            clPlaceColumn(c, f, s, ox + dx, oy, oz + dz, dx, dz, wetness, chance, height, density);
        }
    return true;
}

// ---------------------------------------------------------------- LargeDripstoneFeature
// [type, repSet, baseOrLavaSet, range, radiusNode, minRadius, maxRadius, heightScaleOff, maxRatioBits, stalactiteBluntOff, stalagmiteBluntOff, windOff,
//  minRadiusForWind, minBluntnessBits, emptyOrWaterSet, emptyWaterLavaSet, dripstoneState, lavaSet, baseStoneSet]
struct LdWind {
    bool on;
    int originY, maxOffset;
    double wx, wz;
    __device__ void offset(int& x, int y, int& z) const
    {
        if (!on) return;
        int dy = originY - y;
        double tx = wx * (double)dy, tz = wz * (double)dy;
        int dx = mthClampI(mthFloor(tx), -maxOffset, maxOffset);
        int dz = mthClampI(mthFloor(tz), -maxOffset, maxOffset);
        x += dx; z += dz;
    }
};
struct LdDrip {
    int rx, ry, rz;
    bool up;
    int radius;
    double bluntness, scale;
};
__device__ double ldSpeleothemHeight(double xz, double radius, double scale, double bluntness)
{
    if (xz < bluntness) xz = bluntness;
    double r = xz / radius * 0.384;
    double part1 = 0.75 * pow(r, 1.3333333333333333);
    double part2 = pow(r, 0.6666666666666666);
    double part3 = 0.3333333333333333 * log(r);
    double hr = scale * (part1 - part2 - part3);
    hr = hr > 0.0 ? hr : 0.0;
    return hr / 0.384 * radius;
}
__device__ __forceinline__ int ldHeightAtRadius(const LdDrip& d, float r) { return (int)ldSpeleothemHeight((double)r, (double)d.radius, d.scale, d.bluntness); }
__device__ bool ldCircleEmbedded(const int* f, int x, int y, int z, int xzRadius)
{
    if (inSet(f[15], getBlock(x, y, z))) return false;
    float angleInc = 6.0f / (float)xzRadius;
    const float twoPi = (float)(3.141592653589793 * 2.0);
    for (float angle = 0.0f; angle < twoPi; angle += angleInc) {
        int dx = (int)(mthCos((double)angle) * (float)xzRadius);
        int dz = (int)(mthSin((double)angle) * (float)xzRadius);
        if (inSet(f[15], getBlock(x + dx, y, z + dz))) return false;
    }
    return true;
}
__device__ bool ldMoveBack(const int* f, LdDrip& d, const LdWind& wind)
{
    while (d.radius > 1) {
        int ny = d.ry;
        int h = ldHeightAtRadius(d, 0.0f);
        int maxTries = h < 10 ? h : 10;
        for (int i = 0; i < maxTries; i++) {
            if (inSet(f[17], getBlock(d.rx, ny, d.rz))) return false;
            int wx = d.rx, wz = d.rz;
            wind.offset(wx, ny, wz);
            if (ldCircleEmbedded(f, wx, ny, wz, d.radius)) { d.ry = ny; return true; }
            ny += d.up ? -1 : 1;
        }
        d.radius /= 2;
    }
    return false;
}
__device__ void ldPlace(FCtx& c, const int* f, const LdDrip& d, const LdWind& wind)
{
    for (int dx = -d.radius; dx <= d.radius; dx++)
        for (int dz = -d.radius; dz <= d.radius; dz++) {
            float cr = sqrtf((float)(dx * dx + dz * dz));
            if (!(cr > (float)d.radius)) {
                int height = ldHeightAtRadius(d, cr);
                if (height > 0) {
                    float rf = rNextFloat(c.r);
                    if ((double)rf < 0.2) {
                        float m = mthBetween(c.r, 0.8f, 1.0f);
                        height = (int)((float)height * m);
                    }
                    int px = d.rx + dx, py = d.ry, pz = d.rz + dz;
                    bool out = false;
                    int maxY = d.up ? getHeight(HM_WSG, px, pz) : 0x7fffffff;
                    for (int i = 0; i < height && py < maxY; i++) {
                        int wx = px, wz = pz;
                        wind.offset(wx, py, wz);
                        int ws = getBlock(wx, py, wz);
                        if (inSet(f[15], ws)) {
                            out = true;
                            setBlock(c, wx, py, wz, f[16]);
                        } else if (out && inSet(f[18], ws)) break;
                        py += d.up ? 1 : -1;
                    }
                }
            }
        }
}
__device__ bool placeLargeDripstone(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (!inSet(f[14], getBlock(ox, oy, oz))) return false;
    ClIn in = {f[14]};
    ClEdge ed = {f[2]};
    MCol col;
    if (!mColScan(in, ed, ox, oy, oz, f[3], col) || !col.hasHeight()) return false;
    if (col.height() < 4) return false;
    int maxByHeight = (int)((float)col.height() * fbits(f[8]));
    int maxRadius = mthClampI(maxByHeight, f[5], f[6]);
    int radius = mthRandBetweenIncl(c.r, f[5], maxRadius);
    LdDrip stalactite, stalagmite;
    stalactite.rx = ox; stalactite.ry = col.ceil - 1; stalactite.rz = oz; stalactite.up = false; stalactite.radius = radius;
    { float b = mFloat(c, f[9]); float s = mFloat(c, f[7]); stalactite.bluntness = (double)b; stalactite.scale = (double)s; }
    stalagmite.rx = ox; stalagmite.ry = col.floor + 1; stalagmite.rz = oz; stalagmite.up = true; stalagmite.radius = radius;
    { float b = mFloat(c, f[10]); float s = mFloat(c, f[7]); stalagmite.bluntness = (double)b; stalagmite.scale = (double)s; }
    float minBl = fbits(f[13]);
    LdWind wind;
    wind.on = false; wind.originY = 0; wind.maxOffset = 0; wind.wx = 0.0; wind.wz = 0.0;
    bool sa = stalactite.radius >= f[12] && (float)stalactite.bluntness >= minBl;
    bool sg = stalagmite.radius >= f[12] && (float)stalagmite.bluntness >= minBl;
    // Java compares double >= float: widen the float
    sa = stalactite.radius >= f[12] && stalactite.bluntness >= (double)minBl;
    sg = stalagmite.radius >= f[12] && stalagmite.bluntness >= (double)minBl;
    if (sa && sg) {
        float speed = mFloat(c, f[11]);
        float direction = mthBetween(c.r, 0.0f, 3.1415927f);
        wind.on = true; wind.originY = oy; wind.maxOffset = 16 - radius;
        wind.wx = (double)(mthCos((double)direction) * speed);
        wind.wz = (double)(mthSin((double)direction) * speed);
    }
    bool e1 = ldMoveBack(f, stalactite, wind);
    bool e2 = ldMoveBack(f, stalagmite, wind);
    if (e1) ldPlace(c, f, stalactite, wind);
    if (e2) ldPlace(c, f, stalagmite, wind);
    return true;
}
