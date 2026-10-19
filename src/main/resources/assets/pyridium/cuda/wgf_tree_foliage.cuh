// wgf_tree_foliage.cuh - FoliagePlacer ports (foliageplacers/*.java). Records fp: [type, radiusNode, offsetNode, ...]
//   1 blob [h]  2 bush [h]  3 fancy [h]  4 acacia  5 pine [heightNode]  6 spruce [trunkHeightNode]  7 mega_pine [crownHeightNode]
//   8 mega_jungle [h]  9 dark_oak  10 random_spread [foliageHeightNode, attempts]
//  11 cherry [heightNode, wideBottomLayerHoleChance, cornerHoleChance, hangingLeavesChance, hangingLeavesExtensionChance] (float bits)
//  12 poplar [heightNode, sideHoleChance]
#pragma once
#include "wgf_tree_trunk.cuh"

#define FP_BLOB 1
#define FP_BUSH 2
#define FP_FANCY 3
#define FP_ACACIA 4
#define FP_PINE 5
#define FP_SPRUCE 6
#define FP_MEGAPINE 7
#define FP_MEGAJUNGLE 8
#define FP_DARKOAK 9
#define FP_RANDSPREAD 10
#define FP_CHERRY 11
#define FP_POPLAR 12

// FoliagePlacer.tryPlaceLeaf
__device__ bool trTryPlaceLeaf(Tree& t, int x, int y, int z)
{
    int s = getBlock(x, y, z);
    bool persistent = inSet(t.g[TG_PERSIST], s);
    if (!persistent && inSet(t.g[TG_VALID], s)) {
        int fs = evalStateProvider(*t.c, t.f[TF_FOLP], x, y, z);
        int wl = trPropOrd(t.g[TG_WL], fs);
        if (wl >= 0) fs = trPropSet(t.g[TG_WL], fs, inSet(t.g[TG_WATERSRC], s) ? 1 : 0);
        trSetFoliage(t, x, y, z, fs);
        return true;
    }
    return false;
}

// FoliagePlacer.shouldSkipLocation (type specific, draws included)
__device__ bool trSkip(Tree& t, int dx, int y, int dz, int r, bool dbl)
{
    FCtx& c = *t.c;
    const int* fp = t.fp;
    switch (fp[0]) {
    case FP_BLOB:
        if (dx == r && dz == r) { int b = rNextInt(c.r, 2); return b == 0 || y == 0; }
        return false;
    case FP_BUSH:
        if (dx == r && dz == r) { int b = rNextInt(c.r, 2); return b == 0; }
        return false;
    case FP_FANCY: {
        float a = (float)dx + 0.5f, b = (float)dz + 0.5f;
        return a * a + b * b > (float)(r * r);
    }
    case FP_ACACIA:
        return y == 0 ? ((dx > 1 || dz > 1) && dx != 0 && dz != 0) : (dx == r && dz == r && r > 0);
    case FP_PINE:
    case FP_SPRUCE:
        return dx == r && dz == r && r > 0;
    case FP_MEGAPINE:
    case FP_MEGAJUNGLE:
        return dx + dz >= 7 ? true : (dx * dx + dz * dz > r * r);
    case FP_DARKOAK:
        if (y == -1 && !dbl) return dx == r && dz == r;
        return y == 1 ? (dx + dz > r * 2 - 2) : false;
    case FP_RANDSPREAD:
        return false;
    case FP_CHERRY: {
        if (y == -1 && (dx == r || dz == r)) { float f = rNextFloat(c.r); if (f < fbits(fp[4])) return true; }
        bool corner = dx == r && dz == r;
        bool wide = r > 2;
        if (wide) {
            if (corner) return true;
            if (dx + dz > r * 2 - 2) { float f = rNextFloat(c.r); return f < fbits(fp[5]); }
            return false;
        }
        if (corner) { float f = rNextFloat(c.r); return f < fbits(fp[5]); }
        return false;
    }
    }
    return false;
}

// FoliagePlacer.shouldSkipLocationSigned (+ DarkOak override)
__device__ bool trSkipSigned(Tree& t, int dx, int y, int dz, int r, bool dbl)
{
    if (t.fp[0] == FP_DARKOAK) {
        if (!(y != 0 || !dbl || (dx != -r && dx < r) || (dz != -r && dz < r))) return true;
    }
    int mdx, mdz;
    if (dbl) {
        int a = trIabs(dx), b = trIabs(dx - 1); mdx = a < b ? a : b;
        int c2 = trIabs(dz), d = trIabs(dz - 1); mdz = c2 < d ? c2 : d;
    } else {
        mdx = trIabs(dx);
        mdz = trIabs(dz);
    }
    return trSkip(t, mdx, y, mdz, r, dbl);
}

__device__ void trPlaceLeavesRow(Tree& t, int ox, int oy, int oz, int r, int y, bool dbl)
{
    int off = dbl ? 1 : 0;
    for (int dx = -r; dx <= r + off; dx++)
        for (int dz = -r; dz <= r + off; dz++)
            if (!trSkipSigned(t, dx, y, dz, r, dbl)) trTryPlaceLeaf(t, ox + dx, oy + y, oz + dz);
}

// FoliagePlacer.tryPlaceExtension
__device__ bool trTryPlaceExtension(Tree& t, float chance, int lx, int ly, int lz, int px, int py, int pz)
{
    int d = trIabs(px - lx) + trIabs(py - ly) + trIabs(pz - lz);
    if (d >= 7) return false;
    float f = rNextFloat(t.c->r);
    if (f > chance) return false;
    return trTryPlaceLeaf(t, px, py, pz);
}

__device__ void trPlaceLeavesRowHanging(Tree& t, int ox, int oy, int oz, int r, int y, bool dbl, float hang, float hangExt)
{
    trPlaceLeavesRow(t, ox, oy, oz, r, y, dbl);
    int off = dbl ? 1 : 0;
    int lx = ox, ly = oy - 1, lz = oz;      // logPos = origin.below()
    for (int along = 0; along < 4; along++) {
        int toEdge = (along + 1) & 3;                       // getClockWise
        bool positive = (toEdge == 1 || toEdge == 2);       // EAST, SOUTH
        int offsetToEdge = positive ? r + off : r;
        int px = ox + trHx(toEdge) * offsetToEdge + trHx(along) * (-r);
        int py = oy + y - 1;
        int pz = oz + trHz(toEdge) * offsetToEdge + trHz(along) * (-r);
        int offsetAlong = -r;
        while (offsetAlong < r + off) {
            bool leavesAbove = trFoliageHas(t, px, py + 1, pz);
            if (leavesAbove && trTryPlaceExtension(t, hang, lx, ly, lz, px, py, pz)) {
                trTryPlaceExtension(t, hangExt, lx, ly, lz, px, py - 1, pz);
            }
            offsetAlong++;
            px += trHx(along);
            pz += trHz(along);
        }
    }
}

// ---- poplar helpers ----
__device__ __forceinline__ bool trPopShapeRow(int foliageHeight, int y) { return foliageHeight - 1 == y || foliageHeight - 2 == y; }
__device__ __forceinline__ int trPopCorners(int dx, int dz, int r, bool partial, bool flip)
{
    bool small = flip ? ((dx > 0 && dz > 0) || (dz < 0 && dx < 0)) : ((dx > 0 && dz < 0) || (dz > 0 && dx < 0));
    return small ? r - 1 : (partial ? r + 1 : r);
}
__device__ __forceinline__ bool trPopWithin(int r, int adx, int adz, int corners, int sideRemoval) { return adx + adz <= r * 2 - (corners + sideRemoval); }

__device__ void trPopRow(Tree& t, int ox, int oy, int oz, int r, int y, bool dbl, int fh, bool flip)
{
    FCtx& c = *t.c;
    int off = dbl ? 1 : 0;
    const float sideHole = fbits(t.fp[4]);
    for (int dx = -r; dx <= r + off; dx++) {
        for (int dz = -r; dz <= r + off; dz++) {
            bool partial = trPopShapeRow(fh, y);
            int corners = trPopCorners(dx, dz, r, partial, flip);
            int adx = trIabs(dx), adz = trIabs(dz);
            bool edge = adx == r || adz == r;
            bool skip;
            if (partial && edge) skip = true;
            else {
                float f = rNextFloat(c.r);
                int extra = f <= sideHole ? 1 : 0;
                skip = !trPopWithin(r, adx, adz, corners, extra);
            }
            if (!skip) trTryPlaceLeaf(t, ox + dx, oy + y, oz + dz);
        }
    }
}
__device__ void trPopLogs(Tree& t, int ox, int oy, int oz, int r, int y, bool dbl, int fh, bool flip)
{
    FCtx& c = *t.c;
    int off = dbl ? 1 : 0;
    for (int dx = -r; dx <= r + off; dx++) {
        for (int dz = -r; dz <= r + off; dz++) {
            int adz = trIabs(dz), adx = trIabs(dx);
            int corners = trPopCorners(dx, dz, r, trPopShapeRow(fh, y), flip);
            if (trPopWithin(r, adx, adz, corners, 2) && ((adz == 0 && r - adx >= 4) || (adx == 0 && r - adz >= 4))) {
                int px = ox + dx, py = oy + y, pz = oz + dz;
                int cur = getBlock(px, py, pz);
                int fs = evalStateProvider(c, t.f[TF_FOLP], px, py, pz);     // predicate evaluates the foliage provider (random!)
                if (cur == fs) {
                    int ts = evalStateProvider(c, t.f[TF_TRUNKP], px, py, pz);
                    ts = trPropSet(t.g[TG_AXIS], ts, adz == 0 ? 0 : 2);
                    trSetFoliage(t, px, py, pz, ts);
                }
            }
        }
    }
}

__device__ int trFoliageHeight(Tree& t, int treeHeight)
{
    FCtx& c = *t.c;
    const int* fp = t.fp;
    switch (fp[0]) {
    case FP_BLOB: case FP_BUSH: case FP_FANCY: case FP_MEGAJUNGLE: return fp[3];
    case FP_ACACIA: case FP_DARKOAK: return fp[0] == FP_ACACIA ? 0 : 4;
    case FP_PINE: case FP_MEGAPINE: case FP_RANDSPREAD: case FP_CHERRY: case FP_POPLAR: return pvInt(gFT, fp[3], c.r);
    case FP_SPRUCE: { int s = pvInt(gFT, fp[3], c.r); int v = treeHeight - s; return v > 4 ? v : 4; }
    }
    return 0;
}
__device__ int trFoliageRadius(Tree& t, int trunkHeight)
{
    FCtx& c = *t.c;
    int r = pvInt(gFT, t.fp[1], c.r);
    if (t.fp[0] == FP_PINE) {
        int m = trunkHeight + 1; if (m < 1) m = 1;
        int b = rNextInt(c.r, m);
        return r + b;
    }
    return r;
}

__device__ void trCreateFoliage(Tree& t, const unsigned int* att, int treeHeight, int foliageHeight, int leafRadius)
{
    FCtx& c = *t.c;
    const int* fp = t.fp;
    int offset = pvInt(gFT, fp[2], c.r);
    int ax = trUx(t, att[0]), ay = trUy(t, att[0]), az = trUz(t, att[0]);
    int rOff = trAttR(att);
    bool dbl = trAttDbl(att);
    int fh = foliageHeight;      // + foliageHeightOffset (always 0)
    switch (fp[0]) {
    case FP_BLOB:
    case FP_BUSH:
        for (int yo = offset; yo >= offset - fh; yo--) {
            int cr;
            if (fp[0] == FP_BLOB) { cr = leafRadius + rOff - 1 - yo / 2; if (cr < 0) cr = 0; }
            else cr = leafRadius + rOff - 1 - yo;
            trPlaceLeavesRow(t, ax, ay, az, cr, yo, dbl);
        }
        break;
    case FP_FANCY:
        for (int yo = offset; yo >= offset - foliageHeight; yo--) {
            int cr = leafRadius + (yo != offset && yo != offset - foliageHeight ? 1 : 0);
            trPlaceLeavesRow(t, ax, ay, az, cr, yo, dbl);
        }
        break;
    case FP_ACACIA: {
        int fy = ay + offset;
        trPlaceLeavesRow(t, ax, fy, az, leafRadius + rOff, -1 - fh, dbl);
        trPlaceLeavesRow(t, ax, fy, az, leafRadius - 1, -fh, dbl);
        trPlaceLeavesRow(t, ax, fy, az, leafRadius + rOff - 1, 0, dbl);
        break;
    }
    case FP_PINE: {
        int cr = 0;
        for (int yo = offset; yo >= offset - fh; yo--) {
            trPlaceLeavesRow(t, ax, ay, az, cr, yo, dbl);
            if (cr >= 1 && yo == offset - fh + 1) cr--;
            else if (cr < leafRadius + rOff) cr++;
        }
        break;
    }
    case FP_SPRUCE: {
        int cr = rNextInt(c.r, 2);
        int maxR = 1, minR = 0;
        for (int yo = offset; yo >= -fh; yo--) {
            trPlaceLeavesRow(t, ax, ay, az, cr, yo, dbl);
            if (cr >= maxR) {
                cr = minR;
                minR = 1;
                int m = maxR + 1, lim = leafRadius + rOff;
                maxR = m < lim ? m : lim;
            } else cr++;
        }
        break;
    }
    case FP_MEGAPINE: {
        int prevR = 0;
        for (int yy = ay - fh + offset; yy <= ay + offset; yy++) {
            int yo = ay - yy;
            int smooth = leafRadius + rOff + trFloorF((float)yo / (float)fh * 3.5f);
            int jagged = (yo > 0 && smooth == prevR && (yy & 1) == 0) ? smooth + 1 : smooth;
            trPlaceLeavesRow(t, ax, yy, az, jagged, 0, dbl);
            prevR = smooth;
        }
        break;
    }
    case FP_MEGAJUNGLE: {
        int leafHeight;
        if (dbl) leafHeight = fh;
        else { int b = rNextInt(c.r, 2); leafHeight = 1 + b; }
        for (int yo = offset; yo >= offset - leafHeight; yo--) {
            int cr = leafRadius + rOff + 1 - yo;
            trPlaceLeavesRow(t, ax, ay, az, cr, yo, dbl);
        }
        break;
    }
    case FP_DARKOAK: {
        int py = ay + offset;
        if (dbl) {
            trPlaceLeavesRow(t, ax, py, az, leafRadius + 2, -1, dbl);
            trPlaceLeavesRow(t, ax, py, az, leafRadius + 3, 0, dbl);
            trPlaceLeavesRow(t, ax, py, az, leafRadius + 2, 1, dbl);
            if (rNextBool(c.r)) trPlaceLeavesRow(t, ax, py, az, leafRadius, 2, dbl);
        } else {
            trPlaceLeavesRow(t, ax, py, az, leafRadius + 2, -1, dbl);
            trPlaceLeavesRow(t, ax, py, az, leafRadius + 1, 0, dbl);
        }
        break;
    }
    case FP_RANDSPREAD: {
        for (int i = 0; i < fp[4]; i++) {
            int a1 = rNextInt(c.r, leafRadius); int a2 = rNextInt(c.r, leafRadius);
            int b1 = rNextInt(c.r, foliageHeight); int b2 = rNextInt(c.r, foliageHeight);
            int c1 = rNextInt(c.r, leafRadius); int c2 = rNextInt(c.r, leafRadius);
            trTryPlaceLeaf(t, ax + (a1 - a2), ay + (b1 - b2), az + (c1 - c2));
        }
        break;
    }
    case FP_CHERRY: {
        int py = ay + offset;
        int cr = leafRadius + rOff - 1;
        trPlaceLeavesRow(t, ax, py, az, cr - 2, fh - 3, dbl);
        trPlaceLeavesRow(t, ax, py, az, cr - 1, fh - 4, dbl);
        for (int y = fh - 5; y >= 0; y--) trPlaceLeavesRow(t, ax, py, az, cr, y, dbl);
        trPlaceLeavesRowHanging(t, ax, py, az, cr, -1, dbl, fbits(fp[6]), fbits(fp[7]));
        trPlaceLeavesRowHanging(t, ax, py, az, cr - 1, -2, dbl, fbits(fp[6]), fbits(fp[7]));
        break;
    }
    case FP_POPLAR: {
        int py = ay + offset;
        int cr = leafRadius + rOff - 1;
        bool flip = rNextBool(c.r);
        trPopRow(t, ax, py, az, cr - 2, fh - 1, dbl, fh, flip);
        trPopRow(t, ax, py, az, cr - 1, fh - 2, dbl, fh, flip);
        trPopRow(t, ax, py, az, cr - 1, fh - 3, dbl, fh, flip);
        for (int y = fh - 4; y >= 1; y--) trPopRow(t, ax, py, az, cr, y, dbl, fh, flip);
        trPopLogs(t, ax, py, az, cr, fh - 4, dbl, fh, flip);
        trPopRow(t, ax, py, az, cr - 1, 0, dbl, fh, flip);
        int cl = cr - 2; cl = cl < 1 ? 1 : (cl > 2 ? 2 : cl);
        trPopRow(t, ax, py, az, cl, -1, dbl, fh, flip);
        break;
    }
    }
}
