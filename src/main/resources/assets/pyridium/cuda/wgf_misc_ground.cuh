// wgf_misc_ground.cuh - ground / water / ice features of the Misc family: DiskFeature, SpringFeature, BlockBlobFeature, SpikeFeature (ice spike),
// BlueIceFeature, UnderwaterMagmaFeature, IcebergFeature, MonsterRoomFeature, LakeFeature.
// Every function follows the Vanilla (26.3) source statement by statement; all draws are split into ordered statements.
#pragma once
#include "wgf_misc_util.cuh"
#include "wgf_misc_biome.cuh"

#define FT_DISK 0x300
#define FT_SPRING 0x301
#define FT_LAKE 0x302
#define FT_BLOCKBLOB 0x303
#define FT_SPIKE 0x304
#define FT_ICEBERG 0x305
#define FT_BLUEICE 0x306
#define FT_MAGMA 0x307
#define FT_MONSTERROOM 0x30e

// ---------------------------------------------------------------- DiskFeature
// [type, stateProvider, targetPredicate, radiusIntProvider, halfHeight]
__device__ bool placeDisk(FCtx& c, const int* f, int ox, int oy, int oz)
{
    bool placedAny = false;
    int top = oy + f[4];
    int bottom = oy - f[4] - 1;
    int r = pvInt(gFT, f[3], c.r);
    for (int z = oz - r; z <= oz + r; z++) {
        for (int x = ox - r; x <= ox + r; x++) {
            int xd = x - ox, zd = z - oz;
            if (xd * xd + zd * zd <= r * r) {
                bool placedHere = false;
                for (int y = top; y > bottom; y--) {
                    if (evalBlockPredicate(c, f[2], x, y, z)) {
                        int state = evalStateProviderOpt(c, f[1], x, y, z);
                        if (hasState(state)) {
                            setBlock(c, x, y, z, state);
                            placedHere = true;
                        }
                    }
                }
                placedAny |= placedHere;
            }
        }
    }
    return placedAny;
}

// ---------------------------------------------------------------- SpringFeature
// [type, fluidBlockState, requiresBlockBelow, rockCount, holeCount, validBlocksSet]
__device__ bool placeSpring(FCtx& c, const int* f, int x, int y, int z)
{
    const int valid = f[5];
    if (!inSet(valid, getBlock(x, y + 1, z))) return false;
    if (f[2] && !inSet(valid, getBlock(x, y - 1, z))) return false;
    int cur = getBlock(x, y, z);
    if (!mAir(cur) && !inSet(valid, cur)) return false;
    int rock = 0, hole = 0;
    for (int d = 0; d < 6; d++) {
        if (d == 1) continue;   // west, east, north, south, below
        int s = getBlockRel(x, y, z, d);
        if (inSet(valid, s)) rock++;
        if (mAir(s)) hole++;
    }
    if (rock == f[3] && hole == f[4]) {
        setBlock(c, x, y, z, f[1]);
        return true;
    }
    return false;
}

// ---------------------------------------------------------------- BlockBlobFeature
// [type, state, canPlaceOn predicate]
__device__ bool placeBlockBlob(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int minY = gFC[FC_MINY];
    while (oy > minY + 3 && !evalBlockPredicate(c, f[2], ox, oy - 1, oz)) oy--;
    if (oy <= minY + 3) return false;
    for (int cc = 0; cc < 3; cc++) {
        int xr = rNextInt(c.r, 2);
        int yr = rNextInt(c.r, 2);
        int zr = rNextInt(c.r, 2);
        float tr = (float)(xr + yr + zr) * 0.333f + 0.5f;
        float tr2 = tr * tr;
        for (int z = oz - zr; z <= oz + zr; z++)
            for (int y = oy - yr; y <= oy + yr; y++)
                for (int x = ox - xr; x <= ox + xr; x++) {
                    double dx = (double)(x - ox), dy = (double)(y - oy), dz = (double)(z - oz);
                    double d = dx * dx + dy * dy + dz * dz;
                    if (d <= (double)tr2) setBlock(c, x, y, z, f[1]);
                }
        int a = rNextInt(c.r, 2);
        int b = rNextInt(c.r, 2);
        int e = rNextInt(c.r, 2);
        ox += -1 + a;
        oy += -b;
        oz += -1 + e;
    }
    return true;
}

// ---------------------------------------------------------------- SpikeFeature (ice spike)
// [type, state, canPlaceOn, canReplace]
__device__ bool placeSpike(FCtx& c, const int* f, int ox, int oy, int oz)
{
    const int state = f[1];
    int minY = gFC[FC_MINY];
    while (mAir(getBlock(ox, oy, oz)) && oy > minY + 2) oy--;
    if (!evalBlockPredicate(c, f[2], ox, oy, oz)) return false;
    int t = rNextInt(c.r, 4);
    oy += t;
    int h0 = rNextInt(c.r, 4);
    int height = h0 + 7;
    int w0 = rNextInt(c.r, 2);
    int width = height / 4 + w0;
    if (width > 1) {
        if (rNextInt(c.r, 60) == 0) {
            int u = rNextInt(c.r, 30);
            oy += 10 + u;
        }
    }
    for (int yOff = 0; yOff < height; yOff++) {
        float scale = (1.0f - (float)yOff / (float)height) * (float)width;
        int newWidth = mthCeilFl(scale);
        for (int xo = -newWidth; xo <= newWidth; xo++) {
            float dx = (float)(xo < 0 ? -xo : xo) - 0.25f;
            for (int zo = -newWidth; zo <= newWidth; zo++) {
                float dz = (float)(zo < 0 ? -zo : zo) - 0.25f;
                bool first = (xo == 0 && zo == 0) || !(dx * dx + dz * dz > scale * scale);
                if (!first) continue;
                bool edge = !(xo != -newWidth && xo != newWidth && zo != -newWidth && zo != newWidth);
                bool second;
                if (!edge) second = true;
                else { float rf = rNextFloat(c.r); second = !(rf > 0.75f); }
                if (second) {
                    int px = ox + xo, py = oy + yOff, pz = oz + zo;
                    int s = getBlock(px, py, pz);
                    if (mAir(s) || evalBlockPredicate(c, f[3], px, py, pz)) setBlock(c, px, py, pz, state);
                    if (yOff != 0 && newWidth > 1) {
                        int qy = oy - yOff;
                        s = getBlock(px, qy, pz);
                        if (mAir(s) || evalBlockPredicate(c, f[3], px, qy, pz)) setBlock(c, px, qy, pz, state);
                    }
                }
            }
        }
    }
    int pillarWidth = width - 1;
    if (pillarWidth < 0) pillarWidth = 0;
    else if (pillarWidth > 1) pillarWidth = 1;
    for (int xo = -pillarWidth; xo <= pillarWidth; xo++) {
        for (int zo = -pillarWidth; zo <= pillarWidth; zo++) {
            int cx = ox + xo, cy = oy - 1, cz = oz + zo;
            int runLength = 50;
            if ((xo < 0 ? -xo : xo) == 1 && (zo < 0 ? -zo : zo) == 1) runLength = rNextInt(c.r, 5);
            while (cy > 50) {
                int s = getBlock(cx, cy, cz);
                if (!mAir(s) && !evalBlockPredicate(c, f[3], cx, cy, cz) && s != state) break;
                setBlock(c, cx, cy, cz, state);
                cy--;
                if (--runLength <= 0) {
                    int dd = rNextInt(c.r, 5);
                    cy -= dd + 1;
                    runLength = rNextInt(c.r, 5);
                }
            }
        }
    }
    return true;
}

// ---------------------------------------------------------------- BlueIceFeature
// [type, waterSet, packedIceSet, iceSet, blueIceState]
__device__ bool placeBlueIce(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (oy > gFC[FC_SEA] - 1) return false;
    if (!inSet(f[1], getBlock(ox, oy, oz)) && !inSet(f[1], getBlock(ox, oy - 1, oz))) return false;
    bool found = false;
    for (int d = 0; d < 6; d++)
        if (d != 0 && inSet(f[2], getBlockRel(ox, oy, oz, d))) { found = true; break; }
    if (!found) return false;
    setBlock(c, ox, oy, oz, f[4]);
    for (int i = 0; i < 200; i++) {
        int a = rNextInt(c.r, 5);
        int b = rNextInt(c.r, 6);
        int yOff = a - b;
        int xzDiff = 3;
        if (yOff < 2) xzDiff += yOff / 2;
        if (xzDiff >= 1) {
            int x1 = rNextInt(c.r, xzDiff);
            int x2 = rNextInt(c.r, xzDiff);
            int z1 = rNextInt(c.r, xzDiff);
            int z2 = rNextInt(c.r, xzDiff);
            int px = ox + (x1 - x2), py = oy + yOff, pz = oz + (z1 - z2);
            int ps = getBlock(px, py, pz);
            if (mAir(ps) || inSet(f[1], ps) || inSet(f[2], ps) || inSet(f[3], ps)) {
                for (int d = 0; d < 6; d++) {
                    int rs = getBlockRel(px, py, pz, d);
                    if (rs == f[4]) { setBlock(c, px, py, pz, f[4]); break; }
                }
            }
        }
    }
    return true;
}

// ---------------------------------------------------------------- UnderwaterMagmaFeature
// [type, floorSearchRange, radius, probabilityBits, waterSet, magmaState, visibleFromOutside[6] sets (per covered direction)]
struct MagmaIn { int set; __device__ bool operator()(int s) const { return inSet(set, s); } };
struct MagmaEdge { int set; __device__ bool operator()(int s) const { return !inSet(set, s); } };
__device__ bool placeMagma(FCtx& c, const int* f, int ox, int oy, int oz)
{
    MCol col;
    MagmaIn in = {f[4]};
    MagmaEdge ed = {f[4]};
    if (!mColScan(in, ed, ox, oy, oz, f[1], col) || !col.hasFloor) return false;
    int fy = col.floor;
    int rad = f[2];
    float prob = fbits(f[3]);
    int placed = 0;
    for (int z = oz - rad; z <= oz + rad; z++)
        for (int y = fy - rad; y <= fy + rad; y++)
            for (int x = ox - rad; x <= ox + rad; x++) {
                float rf = rNextFloat(c.r);
                if (!(rf < prob)) continue;
                int s = getBlock(x, y, z);
                bool waterOrAir = inSet(f[4], s) || mAir(s);
                if (waterOrAir) continue;
                // !isVisibleFromOutside(pos.below(), UP)
                if (inSet(f[6 + 1], getBlock(x, y - 1, z))) continue;
                bool ok = true;
                for (int h = 0; h < 4 && ok; h++) {
                    int d = MD_HORIZ[h];
                    if (inSet(f[6 + mdOpp(d)], getBlockRel(x, y, z, d))) ok = false;
                }
                if (ok) { setBlock(c, x, y, z, f[5]); placed++; }
            }
    return placed > 0;
}

// ---------------------------------------------------------------- IcebergFeature
// [type, mainState, snowBlockSet, iceSet, waterSet, packedIceSet, blueIceSet, snowLayerSet, airState, waterState, snowBlockState]
struct IceCfg {
    const int* f;
    __device__ bool isIcebergState(int s) const { return inSet(f[5], s) || inSet(f[2], s) || inSet(f[6], s); }
};

__device__ __forceinline__ double icePow2(double v) { return v * v; }

__device__ double iceSignedDistEllipse(int xo, int zo, int ox, int oz, int a, int cc, double angle)
{
    double t1 = (((double)(xo - ox)) * cos(angle) - ((double)(zo - oz)) * sin(angle)) / (double)a;
    double t2 = (((double)(xo - ox)) * sin(angle) + ((double)(zo - oz)) * cos(angle)) / (double)cc;
    return icePow2(t1) + icePow2(t2) - 1.0;
}
__device__ double iceSignedDistCircle(FCtx& c, int xo, int zo, int radius)
{
    float rf = rNextFloat(c.r);
    float off = 10.0f * mthClampF(rf, 0.2f, 0.8f) / (float)radius;
    double p1 = (double)(xo * xo), p2 = (double)(zo * zo), p3 = (double)(radius * radius);
    return (double)off + p1 + p2 - p3;
}
__device__ int iceRadiusRound(FCtx& c, int yOff, int height, int width)
{
    float k = 3.5f - rNextFloat(c.r);
    float scale = (1.0f - (float)(yOff * yOff) / ((float)height * k)) * (float)width;
    int draw = rNextInt(c.r, 5);
    if (height > 15 + draw) {
        int d2 = rNextInt(c.r, 6);   // evaluated only for the condition below, which is always evaluated
        int tempYOff;
        if (yOff < 3 + d2) tempYOff = yOff / 2; else tempYOff = yOff;
        scale = (1.0f - (float)tempYOff / ((float)height * k * 0.4f)) * (float)width;
    }
    return mthCeilFl(scale / 2.0f);
}
__device__ int iceRadiusEllipse(int yOff, int height, int width)
{
    float scale = (1.0f - (float)(yOff * yOff) / ((float)height * 1.0f)) * (float)width;
    return mthCeilFl(scale / 2.0f);
}
__device__ int iceRadiusSteep(FCtx& c, int yOff, int height, int width)
{
    float k = 1.0f + rNextFloat(c.r) / 2.0f;
    float scale = (1.0f - (float)yOff / ((float)height * k)) * (float)width;
    return mthCeilFl(scale / 2.0f);
}
__device__ void iceSetBlock(FCtx& c, const int* f, int px, int py, int pz, int hDiff, int height, bool isEllipse, bool snowOnTop, int mainState)
{
    int state = getBlock(px, py, pz);
    if (mAir(state) || inSet(f[2], state) || inSet(f[3], state) || inSet(f[4], state)) {
        bool randomness = true;
        if (isEllipse) { double d = rNextDouble(c.r); randomness = d > 0.05; }
        int divisor = isEllipse ? 3 : 2;
        bool snow = false;
        if (snowOnTop && !inSet(f[4], state)) {
            int mx = height / divisor; if (mx < 1) mx = 1;
            int rn = rNextInt(c.r, mx);
            double lim = (double)rn + (double)height * 0.6;
            if ((double)hDiff <= lim && randomness) snow = true;
        }
        if (snow) setBlock(c, px, py, pz, f[10]);
        else setBlock(c, px, py, pz, mainState);
    }
}
__device__ void iceGenBlock(FCtx& c, const int* f, int ox, int oy, int oz, int height, int xo, int yOff, int zo, int radius, int a, bool isEllipse,
                            int ellC, double shapeAngle, bool snowOnTop, int mainState)
{
    double sd;
    if (isEllipse) {
        int cc = ellC;
        if (yOff > 0 && height - yOff <= 3) cc -= 4 - (height - yOff);
        sd = iceSignedDistEllipse(xo, zo, 0, 0, a, cc, shapeAngle);
    } else {
        sd = iceSignedDistCircle(c, xo, zo, radius);
    }
    if (sd < 0.0) {
        int px = ox + xo, py = oy + yOff, pz = oz + zo;
        double compareVal;
        if (isEllipse) compareVal = -0.5;
        else { int n = rNextInt(c.r, 3); compareVal = (double)(-6 - n); }
        if (sd > compareVal) {
            double d = rNextDouble(c.r);
            if (d > 0.9) return;
        }
        iceSetBlock(c, f, px, py, pz, height - yOff, height, isEllipse, snowOnTop, mainState);
    }
}
__device__ void iceCarve(FCtx& c, const int* f, int radius, int yOff, int ox, int oy, int oz, bool underWater, double angle, int lox, int loz,
                         int ellA, int ellC)
{
    IceCfg ic = {f};
    int a = radius + 1 + ellA / 3;
    int cc = (radius - 3 < 3 ? radius - 3 : 3) + ellC / 2 - 1;
    for (int xo = -a; xo < a; xo++)
        for (int zo = -a; zo < a; zo++) {
            double sd = iceSignedDistEllipse(xo, zo, lox, loz, a, cc, angle);
            if (sd < 0.0) {
                int px = ox + xo, py = oy + yOff, pz = oz + zo;
                int state = getBlock(px, py, pz);
                if (ic.isIcebergState(state) || inSet(f[2], state)) {
                    if (underWater) setBlock(c, px, py, pz, f[9]);
                    else {
                        setBlock(c, px, py, pz, f[8]);
                        if (inSet(f[7], getBlock(px, py + 1, pz))) setBlock(c, px, py + 1, pz, f[8]);
                    }
                }
            }
        }
}
__device__ void iceSmooth(FCtx& c, const int* f, int ox, int oy, int oz, int width, int height, bool isEllipse, int ellA)
{
    IceCfg ic = {f};
    int a = isEllipse ? ellA : width / 2;
    for (int x = -a; x <= a; x++)
        for (int z = -a; z <= a; z++)
            for (int yOff = 0; yOff <= height; yOff++) {
                int px = ox + x, py = oy + yOff, pz = oz + z;
                int state = getBlock(px, py, pz);
                if (ic.isIcebergState(state) || inSet(f[7], state)) {
                    if (mAir(getBlock(px, py - 1, pz))) {
                        setBlock(c, px, py, pz, f[8]);
                        setBlock(c, px, py + 1, pz, f[8]);
                    } else if (ic.isIcebergState(state)) {
                        int counter = 0;
                        // west, east, north, south
                        if (!ic.isIcebergState(getBlock(px - 1, py, pz))) counter++;
                        if (!ic.isIcebergState(getBlock(px + 1, py, pz))) counter++;
                        if (!ic.isIcebergState(getBlock(px, py, pz - 1))) counter++;
                        if (!ic.isIcebergState(getBlock(px, py, pz + 1))) counter++;
                        if (counter >= 3) setBlock(c, px, py, pz, f[8]);
                    }
                }
            }
}
__device__ bool placeIceberg(FCtx& c, const int* f, int ox, int oy, int oz)
{
    oy = gFC[FC_SEA];
    const int mainState = f[1];
    bool snowOnTop;
    { double d = rNextDouble(c.r); snowOnTop = d > 0.7; }
    double shapeAngle;
    { double d = rNextDouble(c.r); shapeAngle = d * 2.0 * 3.141592653589793; }
    int ellA = 11 - rNextInt(c.r, 5);
    int ellC = 3 + rNextInt(c.r, 3);
    bool isEllipse;
    { double d = rNextDouble(c.r); isEllipse = d > 0.7; }
    int overWaterHeight;
    if (isEllipse) { int n = rNextInt(c.r, 6); overWaterHeight = n + 6; }
    else { int n = rNextInt(c.r, 15); overWaterHeight = n + 3; }
    if (!isEllipse) {
        double d = rNextDouble(c.r);
        if (d > 0.9) { int n = rNextInt(c.r, 19); overWaterHeight += n + 7; }
    }
    int r1 = rNextInt(c.r, 11);
    int underWaterHeight = overWaterHeight + r1;
    if (underWaterHeight > 18) underWaterHeight = 18;
    int r2 = rNextInt(c.r, 7);
    int r3 = rNextInt(c.r, 5);
    int width = overWaterHeight + r2 - r3;
    if (width > 11) width = 11;
    int a = isEllipse ? ellA : 11;
    for (int xo = -a; xo < a; xo++)
        for (int zo = -a; zo < a; zo++)
            for (int yOff = 0; yOff < overWaterHeight; yOff++) {
                int radius = isEllipse ? iceRadiusEllipse(yOff, overWaterHeight, width) : iceRadiusRound(c, yOff, overWaterHeight, width);
                if (isEllipse || xo < radius)
                    iceGenBlock(c, f, ox, oy, oz, overWaterHeight, xo, yOff, zo, radius, a, isEllipse, ellC, shapeAngle, snowOnTop, mainState);
            }
    iceSmooth(c, f, ox, oy, oz, width, overWaterHeight, isEllipse, ellA);
    for (int xo = -a; xo < a; xo++)
        for (int zo = -a; zo < a; zo++)
            for (int yOff = -1; yOff > -underWaterHeight; yOff--) {
                int newA = a;
                if (isEllipse) newA = mthCeilFl((float)a * (1.0f - (float)(yOff * yOff) / ((float)underWaterHeight * 8.0f)));
                int radius = iceRadiusSteep(c, -yOff, underWaterHeight, width);
                if (xo < radius)
                    iceGenBlock(c, f, ox, oy, oz, underWaterHeight, xo, yOff, zo, radius, newA, isEllipse, ellC, shapeAngle, snowOnTop, mainState);
            }
    bool doCutOut;
    if (isEllipse) { double d = rNextDouble(c.r); doCutOut = d > 0.1; }
    else { double d = rNextDouble(c.r); doCutOut = d > 0.7; }
    if (doCutOut) {
        int height = overWaterHeight;
        bool sx = rNextBool(c.r);
        int randomSignX = sx ? -1 : 1;
        bool sz = rNextBool(c.r);
        int randomSignZ = sz ? -1 : 1;
        int m1 = width / 2 - 2; if (m1 < 1) m1 = 1;
        int xOff = rNextInt(c.r, m1);
        if (rNextBool(c.r)) {
            int m2 = width - width / 2 - 1; if (m2 < 1) m2 = 1;
            xOff = width / 2 + 1 - rNextInt(c.r, m2);
        }
        int m3 = width / 2 - 2; if (m3 < 1) m3 = 1;
        int zOff = rNextInt(c.r, m3);
        if (rNextBool(c.r)) {
            int m4 = width - width / 2 - 1; if (m4 < 1) m4 = 1;
            zOff = width / 2 + 1 - rNextInt(c.r, m4);
        }
        if (isEllipse) {
            int m5 = ellA - 5; if (m5 < 1) m5 = 1;
            int v = rNextInt(c.r, m5);
            xOff = v; zOff = v;
        }
        int lox = randomSignX * xOff, loz = randomSignZ * zOff;
        double angle;
        if (isEllipse) angle = shapeAngle + (3.141592653589793 / 2);
        else { double d = rNextDouble(c.r); angle = d * 2.0 * 3.141592653589793; }
        for (int yOff = 0; yOff < height - 3; yOff++) {
            int radius = iceRadiusRound(c, yOff, height, width);
            iceCarve(c, f, radius, yOff, ox, oy, oz, false, angle, lox, loz, ellA, ellC);
        }
        for (int yOff = -1;; yOff--) {
            int lim = rNextInt(c.r, 5);
            if (!(yOff > -height + lim)) break;
            int radius = iceRadiusSteep(c, -yOff, height, width);
            iceCarve(c, f, radius, yOff, ox, oy, oz, true, angle, lox, loz, ellA, ellC);
        }
    }
    return true;
}

// ---------------------------------------------------------------- MonsterRoomFeature
// [type, solidSet, cannotReplaceSet, chestSet, spawnerSet, caveAir, mossyCobble, cobble, chestDefault, spawner, solidRenderSet,
//  chestFacing[4] (NORTH EAST SOUTH WEST), chestFacingDefault(0..3 index of the default FACING)]
__device__ __forceinline__ bool mrSafeSet(FCtx& c, const int* f, int x, int y, int z, int state)
{
    if (!inSet(f[2], getBlock(x, y, z))) { setBlock(c, x, y, z, state); return true; }
    return false;
}
__device__ int mrReorient(const int* f, int x, int y, int z)
{
    int solidNeighbor = -1;
    for (int h = 0; h < 4; h++) {
        int s = getBlockRel(x, y, z, MD_HORIZ[h]);
        if (inSet(f[3], s)) return f[8];
        if (inSet(f[10], s)) {
            if (solidNeighbor != -1) { solidNeighbor = -1; break; }
            solidNeighbor = h;
        }
    }
    if (solidNeighbor != -1) return f[11 + ((solidNeighbor + 2) & 3)];
    int lockDir = f[15];                         // index into NESW of the default facing
    int dd = MD_HORIZ[lockDir];
    if (inSet(f[10], getBlock(x + MD_DX[dd], y, z + MD_DZ[dd]))) { lockDir = (lockDir + 2) & 3; dd = MD_HORIZ[lockDir]; }
    if (inSet(f[10], getBlock(x + MD_DX[dd], y, z + MD_DZ[dd]))) { lockDir = (lockDir + 1) & 3; dd = MD_HORIZ[lockDir]; }
    if (inSet(f[10], getBlock(x + MD_DX[dd], y, z + MD_DZ[dd]))) { lockDir = (lockDir + 2) & 3; dd = MD_HORIZ[lockDir]; }
    return f[11 + lockDir];
}
__device__ bool placeMonsterRoom(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int minYw = gFC[FC_MINY];
    int xr = rNextInt(c.r, 2) + 2;
    int minX = -xr - 1, maxX = xr + 1;
    int zr = rNextInt(c.r, 2) + 2;
    int minZ = -zr - 1, maxZ = zr + 1;
    int holeCount = 0;
    for (int dx = minX; dx <= maxX; dx++)
        for (int dy = -1; dy <= 4; dy++)
            for (int dz = minZ; dz <= maxZ; dz++) {
                int px = ox + dx, py = oy + dy, pz = oz + dz;
                bool solid = inSet(f[1], getBlock(px, py, pz));
                if (dy == -1 && !solid) return false;
                if (dy == 4 && !solid) return false;
                if ((dx == minX || dx == maxX || dz == minZ || dz == maxZ) && dy == 0 && mAir(getBlock(px, py, pz)) && mAir(getBlock(px, py + 1, pz)))
                    holeCount++;
            }
    if (holeCount >= 1 && holeCount <= 5) {
        for (int dx = minX; dx <= maxX; dx++)
            for (int dy = 3; dy >= -1; dy--)
                for (int dz = minZ; dz <= maxZ; dz++) {
                    int px = ox + dx, py = oy + dy, pz = oz + dz;
                    int wallState = getBlock(px, py, pz);
                    if (dx == minX || dy == -1 || dz == minZ || dx == maxX || dy == 4 || dz == maxZ) {
                        if (py >= minYw && !inSet(f[1], getBlock(px, py - 1, pz))) {
                            setBlock(c, px, py, pz, f[5]);
                        } else if (inSet(f[1], wallState) && !inSet(f[3], wallState)) {
                            if (dy == -1) {
                                int n = rNextInt(c.r, 4);
                                if (n != 0) { mrSafeSet(c, f, px, py, pz, f[6]); continue; }
                            }
                            mrSafeSet(c, f, px, py, pz, f[7]);
                        }
                    } else if (!inSet(f[3], wallState) && !inSet(f[4], wallState)) {
                        mrSafeSet(c, f, px, py, pz, f[5]);
                    }
                }
        for (int cc = 0; cc < 2; cc++) {
            for (int i = 0; i < 3; i++) {
                int xo = rNextInt(c.r, xr * 2 + 1);
                int xc = ox + xo - xr;
                int yc = oy;
                int zo = rNextInt(c.r, zr * 2 + 1);
                int zc = oz + zo - zr;
                if (mAir(getBlock(xc, yc, zc))) {
                    int wallCount = 0;
                    for (int h = 0; h < 4; h++)
                        if (inSet(f[1], getBlockRel(xc, yc, zc, MD_HORIZ[h]))) wallCount++;
                    if (wallCount == 1) {
                        int cs = mrReorient(f, xc, yc, zc);
                        bool placed = mrSafeSet(c, f, xc, yc, zc, cs);
                        if (placed) { rNextLong(c.r); }   // RandomizableContainer.setBlockEntityLootTable: random.nextLong() if the chest block entity exists
                        break;
                    }
                }
            }
        }
        bool sp = mrSafeSet(c, f, ox, oy, oz, f[9]);
        if (sp) { rNextInt(c.r, 4); }   // Util.getRandom(MOBS): only evaluated if the spawner block entity exists
        return true;
    }
    return false;
}

// ---------------------------------------------------------------- LakeFeature
// [type, fluidProvider, barrierProvider, canPlaceFeature, canReplaceAirOrFluid, canReplaceBarrier, solidSet, liquidSet, waterFluidSet(state's fluid is #water),
//  caveAir, ice, biomeTempTable, freezeCandidateSet (water-source LiquidBlock states)]
__device__ __forceinline__ bool lkGrid(const unsigned int* g, int i) { return (g[i >> 5] >> (i & 31)) & 1u; }
__device__ bool lkEdge(const unsigned int* g, int xx, int yy, int zz)
{
    return !lkGrid(g, (xx * 16 + zz) * 8 + yy)
        && ((xx < 15 && lkGrid(g, ((xx + 1) * 16 + zz) * 8 + yy)) || (xx > 0 && lkGrid(g, ((xx - 1) * 16 + zz) * 8 + yy))
            || (zz < 15 && lkGrid(g, (xx * 16 + zz + 1) * 8 + yy)) || (zz > 0 && lkGrid(g, (xx * 16 + (zz - 1)) * 8 + yy))
            || (yy < 7 && lkGrid(g, (xx * 16 + zz) * 8 + yy + 1)) || (yy > 0 && lkGrid(g, (xx * 16 + zz) * 8 + (yy - 1))));
}
__device__ bool placeLake(FCtx& c, const int* f, int ox, int oy, int oz)
{
    if (oy <= gFC[FC_MINY] + 4) return false;
    ox -= 8; oy -= 4; oz -= 8;
    unsigned int grid[64];
    for (int i = 0; i < 64; i++) grid[i] = 0;
    int spots = rNextInt(c.r, 4) + 4;
    for (int i = 0; i < spots; i++) {
        double xr = rNextDouble(c.r) * 6.0 + 3.0;
        double yr = rNextDouble(c.r) * 4.0 + 2.0;
        double zr = rNextDouble(c.r) * 6.0 + 3.0;
        double xp = rNextDouble(c.r) * (16.0 - xr - 2.0) + 1.0 + xr / 2.0;
        double yp = rNextDouble(c.r) * (8.0 - yr - 4.0) + 2.0 + yr / 2.0;
        double zp = rNextDouble(c.r) * (16.0 - zr - 2.0) + 1.0 + zr / 2.0;
        for (int xx = 1; xx < 15; xx++)
            for (int zz = 1; zz < 15; zz++)
                for (int yy = 1; yy < 7; yy++) {
                    double xd = ((double)xx - xp) / (xr / 2.0);
                    double yd = ((double)yy - yp) / (yr / 2.0);
                    double zd = ((double)zz - zp) / (zr / 2.0);
                    double d = xd * xd + yd * yd + zd * zd;
                    if (d < 1.0) { int gi = (xx * 16 + zz) * 8 + yy; grid[gi >> 5] |= 1u << (gi & 31); }
                }
    }
    int fluid = evalStateProvider(c, f[1], ox, oy, oz);
    for (int xx = 0; xx < 16; xx++)
        for (int zz = 0; zz < 16; zz++)
            for (int yy = 0; yy < 8; yy++) {
                if (lkEdge(grid, xx, yy, zz)) {
                    int px = ox + xx, py = oy + yy, pz = oz + zz;
                    int bs = getBlock(px, py, pz);
                    if (yy >= 4 && inSet(f[7], bs)) return false;
                    if (yy < 4 && !inSet(f[6], bs) && bs != fluid) return false;
                    if (!evalBlockPredicate(c, f[3], px, py, pz)) return false;
                }
            }
    for (int xx = 0; xx < 16; xx++)
        for (int zz = 0; zz < 16; zz++)
            for (int yy = 0; yy < 8; yy++)
                if (lkGrid(grid, (xx * 16 + zz) * 8 + yy)) {
                    int px = ox + xx, py = oy + yy, pz = oz + zz;
                    if (evalBlockPredicate(c, f[4], px, py, pz)) setBlock(c, px, py, pz, yy >= 4 ? f[9] : fluid);
                }
    int barrier = evalStateProvider(c, f[2], ox, oy, oz);
    if (!mAir(barrier)) {
        for (int xx = 0; xx < 16; xx++)
            for (int zz = 0; zz < 16; zz++)
                for (int yy = 0; yy < 8; yy++) {
                    bool check = lkEdge(grid, xx, yy, zz);
                    bool go = false;
                    if (check) {
                        if (yy < 4) go = true;
                        else go = rNextInt(c.r, 2) != 0;
                    }
                    if (go) {
                        int px = ox + xx, py = oy + yy, pz = oz + zz;
                        int bs = getBlock(px, py, pz);
                        if (inSet(f[6], bs) && evalBlockPredicate(c, f[5], px, py, pz)) setBlock(c, px, py, pz, barrier);
                    }
                }
    }
    if (inSet(f[8], fluid)) {
        for (int xx = 0; xx < 16; xx++)
            for (int zz = 0; zz < 16; zz++) {
                int px = ox + xx, py = oy + 4, pz = oz + zz;
                if (miscShouldFreezeNoNeighbors(f[11], f[12], px, py, pz) && evalBlockPredicate(c, f[4], px, py, pz)) setBlock(c, px, py, pz, f[10]);
            }
    }
    return true;
}
