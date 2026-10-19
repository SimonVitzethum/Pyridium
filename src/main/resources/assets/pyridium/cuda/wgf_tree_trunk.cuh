// wgf_tree_trunk.cuh - TrunkPlacer ports (trunkplacers/*.java). Records tp: [type, base_height, height_rand_a, height_rand_b, ...]
//   1 straight  2 forking  3 giant  4 mega_jungle  5 dark_oak  6 fancy
//   7 bending      [.., minHeightForLeaves, bendLengthNode]
//   8 upwards_branching [.., extraBranchStepsNode, placeBranchPerLogProbabilityBits, extraBranchLengthNode, canGrowThroughSet]
//   9 cherry       [.., branchCountNode, branchHorizontalLengthNode, startNode, secondStartNode, endNode]
//  10 poplar       [.., trunkHeightAboveBranchesNode, branchAmountNode]
#pragma once
#include "wgf_tree_core.cuh"

// TreeFeature record word indices
#define TF_G 1
#define TF_TRUNKP 2
#define TF_FOLP 3
#define TF_BELOWP 4
#define TF_IGNOREVINES 5
#define TF_TRUNKPL 6
#define TF_FOLPL 7
#define TF_ROOTPL 8
#define TF_SIZE 9
#define TF_NDECO 10
#define TF_DECO 11

#define TP_STRAIGHT 1
#define TP_FORKING 2
#define TP_GIANT 3
#define TP_MEGAJUNGLE 4
#define TP_DARKOAK 5
#define TP_FANCY 6
#define TP_BENDING 7
#define TP_UPWARDS 8
#define TP_CHERRY 9
#define TP_POPLAR 10

// TrunkPlacer.placeLog(level, setter, random, pos, tree, stateModifier): axis < 0 = identity, else trySetValue(AXIS, axis)
__device__ bool trPlaceLog(Tree& t, int x, int y, int z, int axis)
{
    if (!trTrunkValid(t, x, y, z)) return false;
    int st = evalStateProvider(*t.c, t.f[TF_TRUNKP], x, y, z);
    if (axis >= 0) st = trPropSet(t.g[TG_AXIS], st, axis);
    trSetTrunk(t, x, y, z, st);
    return true;
}
__device__ void trPlaceLogIfFree(Tree& t, int x, int y, int z)
{
    if (trIsFree(t, x, y, z)) trPlaceLog(t, x, y, z, -1);
}
// TrunkPlacer.placeBelowTrunkBlock
__device__ void trPlaceBelow(Tree& t, int x, int y, int z)
{
    int st = evalStateProviderOpt(*t.c, t.f[TF_BELOWP], x, y, z);
    if (st >= 0) trSetTrunk(t, x, y, z, st);
}

__device__ void trTrunkStraight(Tree& t, int th, int x, int y, int z)
{
    trPlaceBelow(t, x, y - 1, z);
    for (int i = 0; i < th; i++) trPlaceLog(t, x, y + i, z, -1);
    trAtt(t, x, y + th, z, 0, false);
}

__device__ void trTrunkForking(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    trPlaceBelow(t, ox, oy - 1, oz);
    int lean = rNextInt(c.r, 4);
    int a = rNextInt(c.r, 4);
    int leanHeight = th - a - 1;
    int b = rNextInt(c.r, 3);
    int leanSteps = 3 - b;
    int tx = ox, tz = oz;
    bool has = false;
    int ey = 0;
    for (int yo = 0; yo < th; yo++) {
        int yy = oy + yo;
        if (yo >= leanHeight && leanSteps > 0) {
            tx += trHx(lean);
            tz += trHz(lean);
            leanSteps--;
        }
        if (trPlaceLog(t, tx, yy, tz, -1)) { ey = yy + 1; has = true; }
    }
    if (has) trAtt(t, tx, ey, tz, 1, false);
    tx = ox;
    tz = oz;
    int branch = rNextInt(c.r, 4);
    if (branch != lean) {
        int r1 = rNextInt(c.r, 2);
        int branchPos = leanHeight - r1 - 1;
        int r2 = rNextInt(c.r, 3);
        int branchSteps = 1 + r2;
        has = false;
        for (int yo = branchPos; yo < th && branchSteps > 0; branchSteps--) {
            if (yo >= 1) {
                int yy = oy + yo;
                tx += trHx(branch);
                tz += trHz(branch);
                if (trPlaceLog(t, tx, yy, tz, -1)) { ey = yy + 1; has = true; }
            }
            yo++;
        }
        if (has) trAtt(t, tx, ey, tz, 0, false);
    }
}

__device__ void trTrunkGiant(Tree& t, int th, int ox, int oy, int oz)
{
    trPlaceBelow(t, ox, oy - 1, oz);
    trPlaceBelow(t, ox + 1, oy - 1, oz);
    trPlaceBelow(t, ox, oy - 1, oz + 1);
    trPlaceBelow(t, ox + 1, oy - 1, oz + 1);
    for (int hh = 0; hh < th; hh++) {
        trPlaceLogIfFree(t, ox, oy + hh, oz);
        if (hh < th - 1) {
            trPlaceLogIfFree(t, ox + 1, oy + hh, oz);
            trPlaceLogIfFree(t, ox + 1, oy + hh, oz + 1);
            trPlaceLogIfFree(t, ox, oy + hh, oz + 1);
        }
    }
    trAtt(t, ox, oy + th, oz, 0, true);
}

__device__ void trTrunkMegaJungle(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    trTrunkGiant(t, th, ox, oy, oz);
    int r0 = rNextInt(c.r, 4);
    for (int branchHeight = th - 2 - r0; branchHeight > th / 2;) {
        float angle = rNextFloat(c.r) * 6.2831855f;
        int bx = 0, bz = 0;
        for (int b = 0; b < 5; b++) {
            bx = (int)(1.5f + mthCos((double)angle) * (float)b);
            bz = (int)(1.5f + mthSin((double)angle) * (float)b);
            trPlaceLog(t, ox + bx, oy + branchHeight - 3 + b / 2, oz + bz, -1);
        }
        trAtt(t, ox + bx, oy + branchHeight, oz + bz, -2, false);
        int r1 = rNextInt(c.r, 4);
        branchHeight -= 2 + r1;
    }
}

__device__ void trTrunkDarkOak(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    trPlaceBelow(t, ox, oy - 1, oz);
    trPlaceBelow(t, ox + 1, oy - 1, oz);
    trPlaceBelow(t, ox, oy - 1, oz + 1);
    trPlaceBelow(t, ox + 1, oy - 1, oz + 1);
    int lean = rNextInt(c.r, 4);
    int a = rNextInt(c.r, 4);
    int leanHeight = th - a;
    int b = rNextInt(c.r, 3);
    int leanSteps = 2 - b;
    int tx = ox, tz = oz;
    int ey = oy + th - 1;
    for (int dy = 0; dy < th; dy++) {
        if (dy >= leanHeight && leanSteps > 0) {
            tx += trHx(lean);
            tz += trHz(lean);
            leanSteps--;
        }
        int yy = oy + dy;
        if (inSet(t.g[TG_AIRLEAVES], getBlock(tx, yy, tz))) {
            trPlaceLog(t, tx, yy, tz, -1);
            trPlaceLog(t, tx + 1, yy, tz, -1);
            trPlaceLog(t, tx, yy, tz + 1, -1);
            trPlaceLog(t, tx + 1, yy, tz + 1, -1);
        }
    }
    trAtt(t, tx, ey, tz, 0, true);
    for (int dx = -1; dx <= 2; dx++) {
        for (int dz = -1; dz <= 2; dz++) {
            if (dx < 0 || dx > 1 || dz < 0 || dz > 1) {
                if (rNextInt(c.r, 3) <= 0) {
                    int length = rNextInt(c.r, 3) + 2;
                    for (int by = 0; by < length; by++) trPlaceLog(t, ox + dx, ey - by - 1, oz + dz, -1);
                    trAtt(t, ox + dx, ey, oz + dz, 0, false);
                }
            }
        }
    }
}

// ---- fancy ----
__device__ float trFancyShape(int height, int y)
{
    if ((float)y < (float)height * 0.3f) return -1.0f;
    float radius = (float)height / 2.0f;
    float adjacent = radius - (float)y;
    float distance = trSqrtF(radius * radius - adjacent * adjacent);
    if (adjacent == 0.0f) distance = radius;
    else if (fabsf(adjacent) >= radius) return 0.0f;
    return distance * 0.5f;
}
__device__ __forceinline__ int trFancySteps(int dx, int dy, int dz)
{
    int ax = trIabs(dx), ay = trIabs(dy), az = trIabs(dz);
    return ax > (ay > az ? ay : az) ? ax : (ay > az ? ay : az);
}
__device__ int trFancyAxis(int sx, int sz, int bx, int bz)
{
    int axis = 1;   // Y
    int xdiff = trIabs(bx - sx), zdiff = trIabs(bz - sz);
    int maxdiff = xdiff > zdiff ? xdiff : zdiff;
    if (maxdiff > 0) axis = (xdiff == maxdiff) ? 0 : 2;
    return axis;
}
__device__ bool trFancyLimb(Tree& t, int sx, int sy, int sz, int ex, int ey, int ez, bool doPlace)
{
    if (!doPlace && sx == ex && sy == ey && sz == ez) return true;
    int ddx = ex - sx, ddy = ey - sy, ddz = ez - sz;
    int steps = trFancySteps(ddx, ddy, ddz);
    float dx = (float)ddx / (float)steps;
    float dy = (float)ddy / (float)steps;
    float dz = (float)ddz / (float)steps;
    for (int i = 0; i <= steps; i++) {
        int bx = sx + trFloorF(0.5f + (float)i * dx);
        int by = sy + trFloorF(0.5f + (float)i * dy);
        int bz = sz + trFloorF(0.5f + (float)i * dz);
        if (doPlace) trPlaceLog(t, bx, by, bz, trFancyAxis(sx, sz, bx, bz));
        else if (!trIsFree(t, bx, by, bz)) return false;
    }
    return true;
}
__device__ void trTrunkFancy(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    int height = th + 2;
    int trunkHeight = mthFloor((double)height * 0.618);
    trPlaceBelow(t, ox, oy - 1, oz);
    double hq = 1.0 * (double)height / 13.0;
    int cl = mthFloor(1.382 + hq * hq);      // Math.pow(x, 2.0) == x * x
    int clustersPerY = cl < 1 ? cl : 1;
    int trunkTop = oy + trunkHeight;
    int relativeY = height - 5;
    // FoliageCoords list lives in the attachment array: pos + extra = branchBase
    trAtt(t, ox, oy + relativeY, oz, 0, false, trunkTop - oy);
    for (; relativeY >= 0; relativeY--) {
        float treeShape = trFancyShape(height, relativeY);
        if (!(treeShape < 0.0f)) {
            for (int i = 0; i < clustersPerY; i++) {
                float rf = rNextFloat(c.r);
                double radius = 1.0 * (double)treeShape * ((double)rf + 0.328);
                float af = rNextFloat(c.r);
                double angle = (double)(af * 2.0f) * 3.141592653589793;
                double x = radius * sin(angle) + 0.5;
                double z = radius * cos(angle) + 0.5;
                int csx = ox + mthFloor(x), csy = oy + relativeY - 1, csz = oz + mthFloor(z);
                if (trFancyLimb(t, csx, csy, csz, csx, csy + 5, csz, false)) {
                    int dx = ox - csx, dz = oz - csz;
                    double branchHeight = (double)csy - sqrt((double)(dx * dx + dz * dz)) * 0.381;
                    int branchTop = branchHeight > (double)trunkTop ? trunkTop : (int)branchHeight;
                    if (trFancyLimb(t, ox, branchTop, oz, csx, csy, csz, false))
                        trAtt(t, csx, csy, csz, 0, false, branchTop - oy);
                }
            }
        }
    }
    trFancyLimb(t, ox, oy, oz, ox, oy + trunkHeight, oz, true);
    // makeBranches
    int nCoords = t.nA;
    for (int k = 0; k < nCoords; k++) {
        const unsigned int* a = TR_A(t) + k * 2;
        int branchBase = oy + trAttExtra(a);
        int ex = trUx(t, a[0]), ey = trUy(t, a[0]), ez = trUz(t, a[0]);
        bool same = (ox == ex && branchBase == ey && oz == ez);
        if (!same && (double)(branchBase - oy) >= (double)height * 0.2)
            trFancyLimb(t, ox, branchBase, oz, ex, ey, ez, true);
    }
    // attachments = coords passing trimBranches (compact in place)
    int w = 0;
    for (int k = 0; k < nCoords; k++) {
        unsigned int* a = TR_A(t) + k * 2;
        int branchBase = oy + trAttExtra(a);
        if ((double)(branchBase - oy) >= (double)height * 0.2) {
            unsigned int* d = TR_A(t) + w * 2;
            d[0] = a[0];
            d[1] = a[1];
            w++;
        }
    }
    t.nA = w;
}

// ---- bending (azalea) ----
__device__ void trTrunkBending(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    int dir = rNextInt(c.r, 4);
    int logHeight = th - 1;
    int px = ox, py = oy, pz = oz;
    trPlaceBelow(t, px, py - 1, pz);
    const int minH = t.tp[4];
    for (int i = 0; i <= logHeight; i++) {
        int r = rNextInt(c.r, 2);
        if (i + 1 >= logHeight + r) { px += trHx(dir); pz += trHz(dir); }
        if (trValidTreePos(t, px, py, pz)) trPlaceLog(t, px, py, pz, -1);
        if (i >= minH) trAtt(t, px, py, pz, 0, false);
        py++;
    }
    int dirLength = pvInt(gFT, t.tp[5], c.r);
    for (int i = 0; i <= dirLength; i++) {
        if (trValidTreePos(t, px, py, pz)) trPlaceLog(t, px, py, pz, -1);
        trAtt(t, px, py, pz, 0, false);
        px += trHx(dir);
        pz += trHz(dir);
    }
}

// ---- upwards branching (mangrove) ----
__device__ void trUpwardsBranch(Tree& t, int th, int curH, int dir, int branchPos, int branchSteps, int lx0, int lz0)
{
    int heightAlong = curH + branchPos;
    int lx = lx0, lz = lz0;
    int idx = branchPos;
    while (idx < th && branchSteps > 0) {
        if (idx >= 1) {
            int ph = curH + idx;
            lx += trHx(dir);
            lz += trHz(dir);
            heightAlong = ph;
            if (trPlaceLog(t, lx, ph, lz, -1)) heightAlong++;
            trAtt(t, lx, ph, lz, 0, false);
        }
        idx++;
        branchSteps--;
    }
    if (heightAlong - curH > 1) {
        trAtt(t, lx, heightAlong, lz, 0, false);
        trAtt(t, lx, heightAlong - 2, lz, 0, false);
    }
}
__device__ void trTrunkUpwards(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    const float prob = fbits(t.tp[5]);
    for (int hp = 0; hp < th; hp++) {
        int curH = oy + hp;
        bool placed = trPlaceLog(t, ox, curH, oz, -1);
        if (placed && hp < th - 1) {
            float f = rNextFloat(c.r);
            if (f < prob) {
                int dir = rNextInt(c.r, 4);
                int branchLen = pvInt(gFT, t.tp[6], c.r);
                int l2 = pvInt(gFT, t.tp[6], c.r);
                int bp = branchLen - l2 - 1;
                int branchPos = bp > 0 ? bp : 0;
                int branchSteps = pvInt(gFT, t.tp[4], c.r);
                trUpwardsBranch(t, th, curH, dir, branchPos, branchSteps, ox, oz);
            }
        }
        if (hp == th - 1) trAtt(t, ox, curH + 1, oz, 0, false);
    }
}

// ---- cherry ----
__device__ void trCherryBranch(Tree& t, int th, int ox, int oy, int oz, int axisSide, int dir, int offsetFromOrigin, bool middleContinuesUp, int& lx, int& ly, int& lz)
{
    FCtx& c = *t.c;
    lx = ox; ly = oy + offsetFromOrigin; lz = oz;
    int endOff = th - 1 + pvInt(gFT, t.tp[8], c.r);
    bool extend = middleContinuesUp || endOff < offsetFromOrigin;
    int dist = pvInt(gFT, t.tp[5], c.r) + (extend ? 1 : 0);
    int ex = ox + trHx(dir) * dist, ey = oy + endOff, ez = oz + trHz(dir) * dist;
    int steps = extend ? 2 : 1;
    for (int i = 0; i < steps; i++) {
        lx += trHx(dir);
        lz += trHz(dir);
        trPlaceLog(t, lx, ly, lz, axisSide);
    }
    bool up = ey > ly;      // verticalDirection = UP when branchEndPos.y > logPos.y
    for (;;) {
        int distance = trIabs(ex - lx) + trIabs(ey - ly) + trIabs(ez - lz);
        if (distance == 0) { trAtt(t, ex, ey + 1, ez, 0, false); return; }
        float chance = (float)trIabs(ey - ly) / (float)distance;
        float f = rNextFloat(c.r);
        bool growV = f < chance;
        if (growV) ly += up ? 1 : -1;
        else { lx += trHx(dir); lz += trHz(dir); }
        trPlaceLog(t, lx, ly, lz, growV ? -1 : axisSide);
    }
}
__device__ void trTrunkCherry(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    trPlaceBelow(t, ox, oy - 1, oz);
    int s1 = pvInt(gFT, t.tp[6], c.r);
    int first = th - 1 + s1; if (first < 0) first = 0;
    int s2 = pvInt(gFT, t.tp[7], c.r);
    int second = th - 1 + s2; if (second < 0) second = 0;
    if (second >= first) second++;
    int branchCount = pvInt(gFT, t.tp[4], c.r);
    bool hasMiddle = branchCount == 3;
    bool hasBoth = branchCount >= 2;
    int trunkHeight;
    if (hasMiddle) trunkHeight = th;
    else if (hasBoth) trunkHeight = (first > second ? first : second) + 1;
    else trunkHeight = first + 1;
    for (int y = 0; y < trunkHeight; y++) trPlaceLog(t, ox, oy + y, oz, -1);
    if (hasMiddle) trAtt(t, ox, oy + trunkHeight, oz, 0, false);
    int dir = rNextInt(c.r, 4);
    int axisSide = trHaxis(dir);
    int lx, ly, lz;
    trCherryBranch(t, th, ox, oy, oz, axisSide, dir, first, first < trunkHeight - 1, lx, ly, lz);
    if (hasBoth) trCherryBranch(t, th, ox, oy, oz, axisSide, (dir + 2) & 3, second, second < trunkHeight - 1, lx, ly, lz);
}

// ---- poplar ----
__device__ void trTrunkPoplar(Tree& t, int th, int ox, int oy, int oz)
{
    FCtx& c = *t.c;
    trPlaceBelow(t, ox, oy - 1, oz);
    int trunkUpTo = th - pvInt(gFT, t.tp[4], c.r);
    for (int y = 0; y < th; y++) {
        trPlaceLog(t, ox, oy + y, oz, -1);
        // Direction.allShuffled(random) (Util.shuffle of Direction.values()) filtered to the horizontal ones
        int dirs[6] = {0, 1, 2, 3, 4, 5};     // DOWN UP NORTH SOUTH WEST EAST
        for (int i = 6; i > 1; i--) {
            int swapTo = rNextInt(c.r, i);
            int tmp = dirs[i - 1]; dirs[i - 1] = dirs[swapTo]; dirs[swapTo] = tmp;
        }
        int hd[4], nh = 0;
        for (int i = 0; i < 6; i++) if (dirs[i] >= 2) hd[nh++] = dirs[i];
        if (trunkUpTo - 1 == y) {
            int branches = pvInt(gFT, t.tp[5], c.r);
            for (int x = 0; x < branches; x++) {
                int d = hd[x];
                int axis = (d == 4 || d == 5) ? 0 : 2;
                trPlaceLog(t, ox + tr6x(d), oy + y, oz + tr6z(d), axis);
            }
        }
    }
    trAtt(t, ox, oy + trunkUpTo, oz, 0, false);
}

__device__ int trTreeHeight(Tree& t)
{
    FCtx& c = *t.c;
    int a = rNextInt(c.r, t.tp[2] + 1);
    int b = rNextInt(c.r, t.tp[3] + 1);
    return t.tp[1] + a + b;
}

__device__ void trPlaceTrunk(Tree& t, int th, int ox, int oy, int oz)
{
    switch (t.tp[0]) {
    case TP_STRAIGHT: trTrunkStraight(t, th, ox, oy, oz); break;
    case TP_FORKING: trTrunkForking(t, th, ox, oy, oz); break;
    case TP_GIANT: trTrunkGiant(t, th, ox, oy, oz); break;
    case TP_MEGAJUNGLE: trTrunkMegaJungle(t, th, ox, oy, oz); break;
    case TP_DARKOAK: trTrunkDarkOak(t, th, ox, oy, oz); break;
    case TP_FANCY: trTrunkFancy(t, th, ox, oy, oz); break;
    case TP_BENDING: trTrunkBending(t, th, ox, oy, oz); break;
    case TP_UPWARDS: trTrunkUpwards(t, th, ox, oy, oz); break;
    case TP_CHERRY: trTrunkCherry(t, th, ox, oy, oz); break;
    case TP_POPLAR: trTrunkPoplar(t, th, ox, oy, oz); break;
    }
}
