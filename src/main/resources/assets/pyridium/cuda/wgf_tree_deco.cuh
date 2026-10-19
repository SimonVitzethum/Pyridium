// wgf_tree_deco.cuh - root placers (rootplacers/*.java) and tree decorators (treedecorators/*.java).
//
// Root placer record rp: [1 mangrove, trunkOffsetYNode, rootProvider, hasAbove, aboveProvider, aboveChanceBits, canGrowThroughSet,
//                         muddyRootsInSet, muddyProvider, maxRootWidth, maxRootLength, randomSkewChanceBits]
// Decorator records d: [type, ...]
//   1 beehive [probBits, nestState]      2 cocoa [probBits, states[age*4+h]]       3 leave_vine [probBits, vE, vW, vN, vS]
//   4 trunk_vine [vE, vW, vN, vS]        5 alter_ground [provider]
//   6 attached_to_leaves [probBits, exclXZ, exclY, provider, requiredEmpty, nDirs, dirs...]
//   7 attached_to_logs [probBits, provider, nDirs, dirs...]
//   8 place_on_ground [tries, radius, height, provider, solidRenderSet]
//   9 shelf_mushroom [probBits, states[age*4+h], replaceableSet, waterBlockSet, shelfSet]
//  10 creaking_heart [probBits, heartState]    11 pale_moss [leavesP, trunkP, groundP, tipFalse, tipTrue]
// (dirs use Direction.get3DDataValue: 0 DOWN 1 UP 2 NORTH 3 SOUTH 4 WEST 5 EAST; vE = vine state with EAST=true ...)
#pragma once
#include "wgf_tree_foliage.cuh"

#define TD_BEEHIVE 1
#define TD_COCOA 2
#define TD_LEAVEVINE 3
#define TD_TRUNKVINE 4
#define TD_ALTERGROUND 5
#define TD_ATTLEAVES 6
#define TD_ATTLOGS 7
#define TD_PLACEONGROUND 8
#define TD_SHELF 9
#define TD_CREAKING 10
#define TD_PALEMOSS 11

// ---------------------------------------------------------------- mangrove root placer
__device__ bool trCanPlaceRoot(const Tree& t, int x, int y, int z)
{
    int s = getBlock(x, y, z);
    if (inSet(t.g[TG_VALID], s)) return true;
    return inSet(t.rp[6], s);
}
__device__ __forceinline__ int trWlAny(const Tree& t, int st, int x, int y, int z)
{
    int wl = trPropOrd(t.g[TG_WL], st);
    if (wl < 0) return st;
    return trPropSet(t.g[TG_WL], st, inSet(t.g[TG_WATERANY], getBlock(x, y, z)) ? 1 : 0);
}
__device__ void trPlaceRoot(Tree& t, int x, int y, int z)
{
    FCtx& c = *t.c;
    const int* rp = t.rp;
    int cur = getBlock(x, y, z);
    if (inSet(rp[7], cur)) {
        int st = evalStateProvider(c, rp[8], x, y, z);
        st = trWlAny(t, st, x, y, z);
        trSetRoot(t, x, y, z, st);
    } else if (trCanPlaceRoot(t, x, y, z)) {
        int st = evalStateProvider(c, rp[2], x, y, z);
        st = trWlAny(t, st, x, y, z);
        trSetRoot(t, x, y, z, st);
        if (rp[3]) {
            float f = rNextFloat(c.r);
            if (f < fbits(rp[5]) && trAirAt(x, y + 1, z)) {
                int s2 = evalStateProvider(c, rp[4], x, y + 1, z);
                s2 = trWlAny(t, s2, x, y + 1, z);
                trSetRoot(t, x, y + 1, z, s2);
            }
        }
    }
}
// positions list entries are packed relative positions in lists (att region: all roots, scratch: current direction)
__device__ bool trSimRoots(Tree& t, int px, int py, int pz, int dir, int rx, int ry, int rz, int& n, int layer)
{
    FCtx& c = *t.c;
    const int* rp = t.rp;
    int maxLen = rp[10];
    if (layer != maxLen && n <= maxLen) {
        int cand[2][3], nc = 0;
        int bx = px, by = py - 1, bz = pz;                    // below
        int nx = px + trHx(dir), nz = pz + trHz(dir);         // nextTo = pos.relative(dir)
        int width = trIabs(px - rx) + trIabs(py - ry) + trIabs(pz - rz);
        int maxW = rp[9];
        float skew = fbits(rp[11]);
        if (width > maxW - 3 && width <= maxW) {
            float f = rNextFloat(c.r);
            cand[0][0] = bx; cand[0][1] = by; cand[0][2] = bz; nc = 1;
            if (f < skew) { cand[1][0] = nx; cand[1][1] = py - 1; cand[1][2] = nz; nc = 2; }
        } else if (width > maxW) {
            cand[0][0] = bx; cand[0][1] = by; cand[0][2] = bz; nc = 1;
        } else {
            float f = rNextFloat(c.r);
            if (f < skew) { cand[0][0] = bx; cand[0][1] = by; cand[0][2] = bz; nc = 1; }
            else if (rNextBool(c.r)) { cand[0][0] = nx; cand[0][1] = py; cand[0][2] = nz; nc = 1; }
            else { cand[0][0] = bx; cand[0][1] = by; cand[0][2] = bz; nc = 1; }
        }
        for (int i = 0; i < nc; i++) {
            if (trCanPlaceRoot(t, cand[i][0], cand[i][1], cand[i][2])) {
                if (n < TR_NS) TR_S(t)[n] = trPack(t, cand[i][0], cand[i][1], cand[i][2]);
                n++;
                if (!trSimRoots(t, cand[i][0], cand[i][1], cand[i][2], dir, rx, ry, rz, n, layer + 1)) return false;
            }
        }
        return true;
    }
    return false;
}
__device__ bool trPlaceRoots(Tree& t, int ox, int oy, int oz, int tx, int ty, int tz)
{
    unsigned int* all = TR_A(t);
    int na = 0;
    for (int y = oy; y < ty; y++)
        if (!trCanPlaceRoot(t, ox, y, oz)) return false;
    all[na++] = trPack(t, tx, ty - 1, tz);
    for (int h = 0; h < 4; h++) {
        int n = 0;
        if (!trSimRoots(t, tx + trHx(h), ty, tz + trHz(h), h, tx, ty, tz, n, 0)) return false;
        int m = n < TR_NS ? n : TR_NS;
        for (int i = 0; i < m && na < TR_NA * 2; i++) all[na++] = TR_S(t)[i];
        if (na < TR_NA * 2) all[na++] = trPack(t, tx + trHx(h), ty, tz + trHz(h));
    }
    for (int i = 0; i < na; i++) {
        unsigned int u = all[i];
        trPlaceRoot(t, trUx(t, u), trUy(t, u), trUz(t, u));
    }
    return true;
}

// ---------------------------------------------------------------- decorators
// TreeFeature.getLowestTrunkOrRootOfTree as a virtual list: element i
__device__ __forceinline__ int trLowestN(const Tree& t, bool& useLogs, bool& useRoots)
{
    bool rootsEmpty = t.nR == 0;
    useLogs = false; useRoots = false;
    if (rootsEmpty) { useLogs = true; return t.nT; }
    if (t.nT > 0 && trUy(t, TR_R(t)[0]) == trUy(t, TR_T(t)[0])) { useLogs = true; useRoots = true; return t.nT + t.nR; }
    useRoots = true;
    return t.nR;
}
__device__ __forceinline__ unsigned int trLowestAt(const Tree& t, bool useLogs, int i)
{
    if (useLogs) return i < t.nT ? t.mem[i] : t.mem[TR_NT + (i - t.nT)];
    return t.mem[TR_NT + i];
}

__device__ void trShuffle(Tree& t, unsigned int* a, int n, unsigned short* j)
{
    FCtx& c = *t.c;
    for (int i = n; i > 1; i--) {
        int swapTo = rNextInt(c.r, i);
        j[i - 1] = (unsigned short)swapTo;
        unsigned int tmp = a[i - 1]; a[i - 1] = a[swapTo]; a[swapTo] = tmp;
    }
}
__device__ void trUnshuffle(unsigned int* a, int n, const unsigned short* j)
{
    for (int i = 2; i <= n; i++) {
        int swapTo = j[i - 1];
        unsigned int tmp = a[i - 1]; a[i - 1] = a[swapTo]; a[swapTo] = tmp;
    }
}

__device__ void trVineChain(Tree& t, int x, int y, int z, int vine)
{
    trSetDeco(t, x, y, z, vine);
    int maxDir = 4;
    int yy = y - 1;
    while (trAirAt(x, yy, z) && maxDir > 0) {
        trSetDeco(t, x, yy, z, vine);
        yy--;
        maxDir--;
    }
}

__device__ void trDecoBeehive(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    if (t.nT == 0) return;
    float f = rNextFloat(c.r);
    if (f >= fbits(d[1])) return;
    const unsigned int* logs = TR_T(t);
    int firstLogY = trUy(t, logs[0]);
    int hiveY;
    if (t.nF > 0) {
        int a = trUy(t, TR_F(t)[0]) - 1, b = firstLogY + 1;
        hiveY = a > b ? a : b;
    } else {
        int r = rNextInt(c.r, 3);
        int a = firstLogY + 1 + r, b = trUy(t, logs[t.nT - 1]);
        hiveY = a < b ? a : b;
    }
    unsigned int* s = TR_S(t);
    int np = 0;
    for (int i = 0; i < t.nT; i++) {
        if (trUy(t, logs[i]) != hiveY) continue;
        int x = trUx(t, logs[i]), z = trUz(t, logs[i]);
        for (int h = 1; h < 4; h++)                    // EAST, SOUTH, WEST (SPAWN_DIRECTIONS: all but NORTH)
            if (np < TR_NS) s[np++] = trPack(t, x + trHx(h), hiveY, z + trHz(h));
    }
    if (np == 0) return;
    for (int i = np; i > 1; i--) {
        int swapTo = rNextInt(c.r, i);
        unsigned int tmp = s[i - 1]; s[i - 1] = s[swapTo]; s[swapTo] = tmp;
    }
    for (int i = 0; i < np; i++) {
        int x = trUx(t, s[i]), y = trUy(t, s[i]), z = trUz(t, s[i]);
        if (trAirAt(x, y, z) && trAirAt(x, y, z + 1)) {
            if (trSetDeco(t, x, y, z, d[2])) {
                // WorldGenRegion.getBlockEntity creates the nest; BeehiveDecorator stores 2-3 bees with random.nextInt(599)
                int numBees = 2 + rNextInt(c.r, 2);
                for (int k = 0; k < numBees; k++) rNextInt(c.r, 599);
            }
            break;
        }
    }
}

__device__ void trDecoCocoa(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    float f = rNextFloat(c.r);
    if (f >= fbits(d[1])) return;
    if (t.nT == 0) return;
    const unsigned int* logs = TR_T(t);
    int treeY = trUy(t, logs[0]);
    for (int i = 0; i < t.nT; i++) {
        int y = trUy(t, logs[i]);
        if (y - treeY > 2) continue;
        int x = trUx(t, logs[i]), z = trUz(t, logs[i]);
        for (int h = 0; h < 4; h++) {
            float g = rNextFloat(c.r);
            if (g <= 0.25f) {
                int opp = (h + 2) & 3;
                int cx = x + trHx(opp), cz = z + trHz(opp);
                if (trAirAt(cx, y, cz)) {
                    int age = rNextInt(c.r, 3);
                    trSetDeco(t, cx, y, cz, d[2 + age * 4 + h]);
                }
            }
        }
    }
}

__device__ void trDecoLeaveVine(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    const float p = fbits(d[1]);
    const unsigned int* lv = TR_F(t);
    for (int i = 0; i < t.nF; i++) {
        int x = trUx(t, lv[i]), y = trUy(t, lv[i]), z = trUz(t, lv[i]);
        float f = rNextFloat(c.r);
        if (f < p) { if (trAirAt(x - 1, y, z)) trVineChain(t, x - 1, y, z, d[2]); }
        f = rNextFloat(c.r);
        if (f < p) { if (trAirAt(x + 1, y, z)) trVineChain(t, x + 1, y, z, d[3]); }
        f = rNextFloat(c.r);
        if (f < p) { if (trAirAt(x, y, z - 1)) trVineChain(t, x, y, z - 1, d[4]); }
        f = rNextFloat(c.r);
        if (f < p) { if (trAirAt(x, y, z + 1)) trVineChain(t, x, y, z + 1, d[5]); }
    }
}

__device__ void trDecoTrunkVine(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    const unsigned int* lg = TR_T(t);
    for (int i = 0; i < t.nT; i++) {
        int x = trUx(t, lg[i]), y = trUy(t, lg[i]), z = trUz(t, lg[i]);
        int r = rNextInt(c.r, 3);
        if (r > 0 && trAirAt(x - 1, y, z)) trSetDeco(t, x - 1, y, z, d[1]);
        r = rNextInt(c.r, 3);
        if (r > 0 && trAirAt(x + 1, y, z)) trSetDeco(t, x + 1, y, z, d[2]);
        r = rNextInt(c.r, 3);
        if (r > 0 && trAirAt(x, y, z - 1)) trSetDeco(t, x, y, z - 1, d[3]);
        r = rNextInt(c.r, 3);
        if (r > 0 && trAirAt(x, y, z + 1)) trSetDeco(t, x, y, z + 1, d[4]);
    }
}

__device__ void trAlterPlaceBlockAt(Tree& t, const int* d, int x, int y, int z)
{
    FCtx& c = *t.c;
    for (int dy = 2; dy >= -3; dy--) {
        int cy = y + dy;
        int rep = evalStateProviderOpt(c, d[1], x, cy, z);
        if (rep >= 0) { trSetDeco(t, x, cy, z, rep); break; }
        if (!trAirAt(x, cy, z) && dy < 0) break;
    }
}
__device__ void trAlterCircle(Tree& t, const int* d, int x, int y, int z)
{
    for (int xx = -2; xx <= 2; xx++)
        for (int zz = -2; zz <= 2; zz++)
            if (trIabs(xx) != 2 || trIabs(zz) != 2) trAlterPlaceBlockAt(t, d, x + xx, y, z + zz);
}
__device__ void trDecoAlterGround(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    bool ul, ur;
    int n = trLowestN(t, ul, ur);
    if (n == 0) return;
    int minY = trUy(t, trLowestAt(t, ul, 0));
    for (int i = 0; i < n; i++) {
        unsigned int u = trLowestAt(t, ul, i);
        if (trUy(t, u) != minY) continue;
        int x = trUx(t, u), y = trUy(t, u), z = trUz(t, u);
        trAlterCircle(t, d, x - 1, y, z - 1);
        trAlterCircle(t, d, x + 2, y, z - 1);
        trAlterCircle(t, d, x - 1, y, z + 2);
        trAlterCircle(t, d, x + 2, y, z + 2);
        for (int k = 0; k < 5; k++) {
            int placement = rNextInt(c.r, 64);
            int xx = placement % 8, zz = placement / 8;
            if (xx == 0 || xx == 7 || zz == 0 || zz == 7) trAlterCircle(t, d, x - 3 + xx, y, z - 3 + zz);
        }
    }
}

__device__ void trDecoAttLeaves(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    const float prob = fbits(d[1]);
    const int exXZ = d[2], exY = d[3], reqEmpty = d[5], nDirs = d[6];
    unsigned int* lv = TR_F(t);
    unsigned short* J = (unsigned short*)TR_A(t);
    unsigned int* black = TR_S(t);
    int nBlack = 0;
    trShuffle(t, lv, t.nF, J);
    for (int i = 0; i < t.nF; i++) {
        int x = trUx(t, lv[i]), y = trUy(t, lv[i]), z = trUz(t, lv[i]);
        int dir = d[7 + rNextInt(c.r, nDirs)];
        int px = x + tr6x(dir), py = y + tr6y(dir), pz = z + tr6z(dir);
        bool blk = false;
        for (int k = 0; k < nBlack; k++) {
            int bx = trUx(t, black[k]), by = trUy(t, black[k]), bz = trUz(t, black[k]);
            if (px >= bx - exXZ && px <= bx + exXZ && py >= by - exY && py <= by + exY && pz >= bz - exXZ && pz <= bz + exXZ) { blk = true; break; }
        }
        if (blk) continue;
        float f = rNextFloat(c.r);
        if (!(f < prob)) continue;
        bool ok = true;
        for (int k = 1; k <= reqEmpty; k++)
            if (!trAirAt(x + tr6x(dir) * k, y + tr6y(dir) * k, z + tr6z(dir) * k)) { ok = false; break; }
        if (!ok) continue;
        if (nBlack < TR_NS) black[nBlack++] = trPack(t, px, py, pz);
        int st = evalStateProvider(c, d[4], px, py, pz);
        trSetDeco(t, px, py, pz, st);
    }
    trUnshuffle(lv, t.nF, J);
}

__device__ void trDecoAttLogs(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    const float prob = fbits(d[1]);
    const int nDirs = d[3];
    unsigned int* lg = TR_T(t);
    unsigned short* J = (unsigned short*)TR_A(t);
    trShuffle(t, lg, t.nT, J);
    for (int i = 0; i < t.nT; i++) {
        int x = trUx(t, lg[i]), y = trUy(t, lg[i]), z = trUz(t, lg[i]);
        int dir = d[4 + rNextInt(c.r, nDirs)];
        int px = x + tr6x(dir), py = y + tr6y(dir), pz = z + tr6z(dir);
        float f = rNextFloat(c.r);
        if (f <= prob && trAirAt(px, py, pz)) {
            int st = evalStateProvider(c, d[2], px, py, pz);
            trSetDeco(t, px, py, pz, st);
        }
    }
    trUnshuffle(lg, t.nT, J);
}

__device__ void trDecoPlaceOnGround(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    bool ul, ur;
    int n = trLowestN(t, ul, ur);
    if (n == 0) return;
    unsigned int u0 = trLowestAt(t, ul, 0);
    int minY = trUy(t, u0), minX = trUx(t, u0), maxX = minX, minZ = trUz(t, u0), maxZ = minZ;
    for (int i = 0; i < n; i++) {
        unsigned int u = trLowestAt(t, ul, i);
        if (trUy(t, u) == minY) {
            int x = trUx(t, u), z = trUz(t, u);
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (z < minZ) minZ = z;
            if (z > maxZ) maxZ = z;
        }
    }
    const int tries = d[1], radius = d[2], height = d[3];
    int bx0 = minX - radius, bx1 = maxX + radius, by0 = minY - height, by1 = minY + height, bz0 = minZ - radius, bz1 = maxZ + radius;
    for (int i = 0; i < tries; i++) {
        int x = rNextInt(c.r, bx1 - bx0 + 1) + bx0;
        int y = rNextInt(c.r, by1 - by0 + 1) + by0;
        int z = rNextInt(c.r, bz1 - bz0 + 1) + bz0;
        int above = getBlock(x, y + 1, z);
        if (inSet(t.g[TG_AIR_OR_VINE], above) && inSet(d[5], getBlock(x, y, z)) && getHeight(HM_NL, x, z) <= y + 1) {
            int st = evalStateProvider(c, d[4], x, y + 1, z);
            trSetDeco(t, x, y + 1, z, st);
        }
    }
}

// ---- shelf mushroom
__device__ bool trShelfReplaceable(const Tree& t, const int* d, int x, int y, int z)
{
    if (!inSet(d[10], getBlock(x, y, z))) return false;
    int ws = d[11];
    return !(inSet(ws, getBlock(x, y, z)) || inSet(ws, getBlock(x + 1, y, z)) || inSet(ws, getBlock(x - 1, y, z))
             || inSet(ws, getBlock(x, y, z - 1)) || inSet(ws, getBlock(x, y, z + 1)));
}
__device__ bool trShelfAt(const int* d, int x, int y, int z) { return inSet(d[12], getBlock(x, y, z)); }
__device__ bool trShelfHorizAdj(const int* d, int x, int y, int z)
{
    for (int h = 0; h < 4; h++) if (trShelfAt(d, x + trHx(h), y, z + trHz(h))) return true;
    return false;
}
__device__ void trShelfPlace(Tree& t, const int* d, int x, int y, int z, int facing)
{
    int age = rNextInt(t.c->r, 2);
    trSetDeco(t, x, y, z, d[2 + age * 4 + facing]);
}
__device__ void trDecoShelf(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    float f = rNextFloat(c.r);
    if (f >= fbits(d[1])) return;
    if (t.nT == 0) return;
    const unsigned int* lg = TR_T(t);
    int firstY = trUy(t, lg[0]), lastY = trUy(t, lg[t.nT - 1]);
    if (firstY == lastY) {
        // fallen log: perpendicular directions
        bool alongX = trUx(t, lg[0]) != trUx(t, lg[t.nT - 1]);
        int dirs[2];
        if (alongX) { dirs[0] = 0; dirs[1] = 2; } else { dirs[0] = 1; dirs[1] = 3; }       // N,S or E,W
        for (int i = 0; i < t.nT; i++) {
            int x = trUx(t, lg[i]), y = trUy(t, lg[i]), z = trUz(t, lg[i]);
            for (int k = 0; k < 2; k++) {
                float g = rNextFloat(c.r);
                if (!(g > 0.25f)) {
                    int fc = dirs[k];
                    int mx = x + trHx(fc), mz = z + trHz(fc);
                    if (trShelfReplaceable(t, d, mx, y, mz)) {
                        if (!trShelfHorizAdj(d, mx, y, mz) && !trShelfHorizAdj(d, x, y, z)) trShelfPlace(t, d, mx, y, mz, fc);
                    }
                }
            }
        }
    } else {
        int first = rNextInt(c.r, 4);
        int dirs[2] = {first, (first + 1) & 3};
        for (int i = 0; i < t.nT; i++) {
            int x = trUx(t, lg[i]), y = trUy(t, lg[i]), z = trUz(t, lg[i]);
            int dy = y - firstY;
            if (dy < 1 || dy > 4) continue;
            for (int k = 0; k < 2; k++) {
                float g = rNextFloat(c.r);
                if (!(g > 0.25f)) {
                    int fc = dirs[k];
                    int mx = x + trHx(fc), mz = z + trHz(fc);
                    if (!trShelfReplaceable(t, d, mx, y, mz)) continue;
                    if (trShelfAt(d, mx, y - 1, mz)) continue;
                    trShelfPlace(t, d, mx, y, mz, fc);
                    break;
                }
            }
        }
    }
}

__device__ void trDecoCreaking(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    if (t.nT == 0) return;
    float f = rNextFloat(c.r);
    if (f >= fbits(d[1])) return;
    unsigned int* lg = TR_T(t);
    unsigned short* J = (unsigned short*)TR_A(t);
    trShuffle(t, lg, t.nT, J);
    int fx = 0, fy = 0, fz = 0;
    bool found = false;
    for (int i = 0; i < t.nT && !found; i++) {
        int x = trUx(t, lg[i]), y = trUy(t, lg[i]), z = trUz(t, lg[i]);
        bool all = true;
        for (int dr = 0; dr < 6 && all; dr++)
            if (!inSet(t.g[TG_LOGS], getBlock(x + tr6x(dr), y + tr6y(dr), z + tr6z(dr)))) all = false;
        if (all) { found = true; fx = x; fy = y; fz = z; }
    }
    trUnshuffle(lg, t.nT, J);
    if (found) trSetDeco(t, fx, fy, fz, d[2]);
}

__device__ void trMossHanger(Tree& t, const int* d, int x, int y, int z)
{
    FCtx& c = *t.c;
    for (;;) {
        if (!trAirAt(x, y - 1, z)) break;
        float f = rNextFloat(c.r);
        if (f < 0.5f) break;
        trSetDeco(t, x, y, z, d[4]);
        y--;
    }
    trSetDeco(t, x, y, z, d[5]);
}
__device__ void trDecoPaleMoss(Tree& t, const int* d)
{
    FCtx& c = *t.c;
    unsigned int* lg = TR_T(t);
    unsigned short* J = (unsigned short*)TR_A(t);
    trShuffle(t, lg, t.nT, J);
    if (t.nT > 0) {
        // ground patch (PALE_MOSS_PATCH): rejected by the encoder unless ground_probability == 0
        if (d[3] != 0) { float f = rNextFloat(c.r); (void)f; }
    }
    trUnshuffle(lg, t.nT, J);
    if (t.nT == 0) return;
    for (int i = 0; i < t.nT; i++) {
        float f = rNextFloat(c.r);
        if (f < fbits(d[2])) {
            int x = trUx(t, lg[i]), y = trUy(t, lg[i]) - 1, z = trUz(t, lg[i]);
            if (trAirAt(x, y, z)) trMossHanger(t, d, x, y, z);
        }
    }
    const unsigned int* lv = TR_F(t);
    for (int i = 0; i < t.nF; i++) {
        float f = rNextFloat(c.r);
        if (f < fbits(d[1])) {
            int x = trUx(t, lv[i]), y = trUy(t, lv[i]) - 1, z = trUz(t, lv[i]);
            if (trAirAt(x, y, z)) trMossHanger(t, d, x, y, z);
        }
    }
}

__device__ void trRunDecorator(Tree& t, const int* d)
{
    switch (d[0]) {
    case TD_BEEHIVE: trDecoBeehive(t, d); break;
    case TD_COCOA: trDecoCocoa(t, d); break;
    case TD_LEAVEVINE: trDecoLeaveVine(t, d); break;
    case TD_TRUNKVINE: trDecoTrunkVine(t, d); break;
    case TD_ALTERGROUND: trDecoAlterGround(t, d); break;
    case TD_ATTLEAVES: trDecoAttLeaves(t, d); break;
    case TD_ATTLOGS: trDecoAttLogs(t, d); break;
    case TD_PLACEONGROUND: trDecoPlaceOnGround(t, d); break;
    case TD_SHELF: trDecoShelf(t, d); break;
    case TD_CREAKING: trDecoCreaking(t, d); break;
    case TD_PALEMOSS: trDecoPaleMoss(t, d); break;
    }
}
