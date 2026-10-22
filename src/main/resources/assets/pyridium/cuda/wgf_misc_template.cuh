// wgf_misc_template.cuh - StructureTemplate.placeInWorld as a device program for FossilFeature and TemplateFeature (records: gen/MiscTemplates.java).
//
// globals g: [fluidSourceSet, fluidWaterSet, simpleContainerSet, waterlogMapOff]  (map: [n, (state, waterloggedState)*n] sorted by state)
// template: [sx, sy, sz, nPalettes, paletteOff...]; palette: [n, (x, y, z, state, rotated[4], flags, 0)*n]  rotation index 0 NONE, 1 CW90, 2 CW180, 3 CCW90
// processor program: [nOps, ops...]  ROT [1, integrityBits, rottableSet|-1]  PROTECTED [2, set]  RULE [3, nRules, (inRule, locRule, out, outRot[4])*]
// Random use follows Vanilla: the feature random draws the palette index and the block_rot draws; rule processors use their own
// RandomSource.create(Mth.getSeed(pos)) (legacy LCG); loot containers draw random.nextLong() while placing.
#pragma once
#include "wgf_misc_util.cuh"

#define FT_FOSSIL 0x30c
#define FT_TEMPLATE 0x30d
#define TPL_MAXB 700

struct TplBB { bool has; int x0, y0, z0, x1, y1, z1; };
__device__ __forceinline__ bool tbbInside(const TplBB& b, int x, int y, int z) { return x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1 && z >= b.z0 && z <= b.z1; }

// StructureTemplate.transform with pivot (0,0)
__device__ __forceinline__ void tplRot(int rot, int x, int z, int& ox, int& oz)
{
    switch (rot) {
    case 0: ox = x; oz = z; break;
    case 1: ox = -z; oz = x; break;
    case 2: ox = -x; oz = -z; break;
    default: ox = z; oz = -x; break;
    }
}
// Mth.getSeed(x, y, z)
__device__ __forceinline__ jlong tplMthSeed(int x, int y, int z)
{
    jlong s = (jlong)jmul32(x, 3129871) ^ jmul64((jlong)z, 116129781LL) ^ (jlong)y;
    s = jadd64(jmul64(jmul64(s, s), 42317861LL), jmul64(s, 11LL));
    return s >> 16;
}
// RuleTest.test with an arbitrary random source (same record layout as ruleEval in wgf_core.cuh)
template <class R> __device__ bool tplRule(R& rnd, int off, int state, int x, int y, int z)
{
    const int* r = gFT + off;
    switch (r[0]) {
    case 0: return true;
    case 1: return inSet(r[1], state);
    case 2: {
        if (!inSet(r[1], state)) return false;
        float f = rNextFloat(rnd);
        return f < __int_as_float(r[2]);
    }
    case 3: return r[1] <= y && y <= r[2];
    case 4: { for (int i = 0; i < r[1]; i++) if (tplRule(rnd, r[2 + i], state, x, y, z)) return true; return false; }
    case 5: { for (int i = 0; i < r[1]; i++) if (!tplRule(rnd, r[2 + i], state, x, y, z)) return false; return true; }
    case 6: return !tplRule(rnd, r[1], state, x, y, z);
    }
    return false;
}
__device__ int tplWaterlogged(const int* g, int state)
{
    const int* m = gFT + g[3];
    int lo = 0, hi = m[0] - 1;
    while (lo <= hi) {
        int mid = (lo + hi) >> 1;
        int key = m[1 + mid * 2];
        if (key == state) return m[2 + mid * 2];
        if (key < state) lo = mid + 1; else hi = mid - 1;
    }
    return -1;
}

__device__ bool tplPlace(FCtx& c, const int* g, int tplOff, int procOff, int px, int py, int pz, int rot, const TplBB& bb)
{
    const int* t = gFT + tplOff;
    int pal = rNextInt(c.r, t[3]);                    // StructurePlaceSettings.getRandomPalette
    const int* p = gFT + t[4 + pal];
    const int n = p[0];
    if (n == 0 || t[0] < 1 || t[1] < 1 || t[2] < 1) return false;
    FGUARD(n <= TPL_MAXB, "template blocks > TPL_MAXB");
    ArenaScope as(c);
    int* pst = (int*)aAlloc(c, TPL_MAXB);
    const int* proc = gFT + procOff;
    const int nOps = proc[0];
    // processBlockInfos
    for (int i = 0; i < n; i++) {
        const int* blk = p + 1 + i * 10;
        int rx, rz;
        tplRot(rot, blk[0], blk[2], rx, rz);
        int wx = px + rx, wy = py + blk[1], wz = pz + rz;
        pst[i] = -1;
        if (bb.has && !tbbInside(bb, wx, wy, wz)) continue;
        int st = blk[3], rs = blk[4 + rot];
        bool removed = false;
        const int* op = proc + 1;
        for (int k = 0; k < nOps && !removed; k++) {
            if (op[0] == 1) {
                if (op[2] < 0 || inSet(op[2], st)) {
                    float fl = rNextFloat(c.r);
                    if (!(fl <= __int_as_float(op[1]))) removed = true;
                }
                op += 3;
            } else if (op[0] == 2) {
                if (inSet(op[1], getBlock(wx, wy, wz))) removed = true;
                op += 2;
            } else {
                int nr = op[1];
                LRand rr;
                lSeed(rr, tplMthSeed(wx, wy, wz));
                for (int j = 0; j < nr; j++) {
                    const int* r = op + 2 + j * 7;
                    if (tplRule(rr, r[0], st, wx, wy, wz) && tplRule(rr, r[1], getBlock(wx, wy, wz), wx, wy, wz)) { st = r[2]; rs = r[3 + rot]; break; }
                }
                op += 2 + nr * 7;
            }
        }
        if (!removed) pst[i] = rs;
    }
    // placement
    unsigned int* locked = aAlloc(c, (TPL_MAXB + 31) / 32);
    unsigned int* fill = aAlloc(c, (TPL_MAXB + 31) / 32);
    for (int i = 0; i < (TPL_MAXB + 31) / 32; i++) { locked[i] = 0; fill[i] = 0; }
    bool anyFill = false;
    for (int i = 0; i < n; i++) {
        if (pst[i] < 0) continue;
        const int* blk = p + 1 + i * 10;
        int rx, rz;
        tplRot(rot, blk[0], blk[2], rx, rz);
        int wx = px + rx, wy = py + blk[1], wz = pz + rz;
        int prev = getBlock(wx, wy, wz);
        bool prevSrc = inSet(g[0], prev), prevWater = inSet(g[1], prev);
        int state = pst[i];
        if (setBlock(c, wx, wy, wz, state)) {
            if ((blk[8] & 1) && (blk[8] & 2)) rNextLong(c.r);      // RandomizableContainer: LootTableSeed = random.nextLong()
            if (inSet(g[0], state)) locked[i >> 5] |= 1u << (i & 31);
            else if (inSet(g[2], state)) {
                int wl = tplWaterlogged(g, state);
                if (wl >= 0 && prevWater) setBlock(c, wx, wy, wz, wl);
                if (!prevSrc) { fill[i >> 5] |= 1u << (i & 31); anyFill = true; }
            }
        }
    }
    if (anyFill) {
        const int dirs[5] = {1, 2, 5, 3, 4};   // UP NORTH EAST SOUTH WEST
        bool filled = true;
        while (filled && anyFill) {
            filled = false;
            anyFill = false;
            for (int i = 0; i < n; i++) {
                if (!((fill[i >> 5] >> (i & 31)) & 1u)) continue;
                const int* blk = p + 1 + i * 10;
                int rx, rz;
                tplRot(rot, blk[0], blk[2], rx, rz);
                int wx = px + rx, wy = py + blk[1], wz = pz + rz;
                int cur = getBlock(wx, wy, wz);
                bool tSrc = inSet(g[0], cur), tWater = inSet(g[1], cur);
                for (int d = 0; d < 5 && !tSrc; d++) {
                    int nx = wx + MD_DX[dirs[d]], ny = wy + MD_DY[dirs[d]], nz = wz + MD_DZ[dirs[d]];
                    int nbs = getBlock(nx, ny, nz);
                    if (inSet(g[0], nbs)) {
                        bool isLocked = false;
                        for (int j = 0; j < n && !isLocked; j++) {
                            if (!((locked[j >> 5] >> (j & 31)) & 1u)) continue;
                            const int* bj = p + 1 + j * 10;
                            int jx, jz;
                            tplRot(rot, bj[0], bj[2], jx, jz);
                            if (px + jx == nx && py + bj[1] == ny && pz + jz == nz) isLocked = true;
                        }
                        if (!isLocked) { tSrc = true; tWater = inSet(g[1], nbs); }
                    }
                }
                if (tSrc) {
                    if (inSet(g[2], cur)) {
                        int wl = tplWaterlogged(g, cur);
                        if (wl >= 0 && tWater) setBlock(c, wx, wy, wz, wl);
                        filled = true;
                        fill[i >> 5] &= ~(1u << (i & 31));
                    }
                }
                if ((fill[i >> 5] >> (i & 31)) & 1u) anyFill = true;
            }
        }
    }
    return true;
}

// ---------------------------------------------------------------- FossilFeature
// [type, globals, maxEmptyCorners, fossilProc, overlayProc, emptyCornerSet, n, fossilTpl[n], overlayTpl[n]]
__device__ bool placeFossil(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int rot = rNextInt(c.r, 4);
    int n = f[6];
    int idx = rNextInt(c.r, n);
    const int* tb = gFT + f[7 + idx];
    int minY = gFC[FC_MINY], maxY = gFC[FC_MINY] + gFC[FC_H] - 1;
    int cx = ox >> 4, cz = oz >> 4;
    TplBB bb;
    bb.has = true;
    bb.x0 = cx * 16 - 16; bb.z0 = cz * 16 - 16; bb.x1 = cx * 16 + 15 + 16; bb.z1 = cz * 16 + 15 + 16; bb.y0 = minY; bb.y1 = maxY;
    int sx = tb[0], sy = tb[1], sz = tb[2];
    int rsx = (rot == 1 || rot == 3) ? sz : sx, rsz = (rot == 1 || rot == 3) ? sx : sz;
    int lowX = ox + (-rsx) / 2, lowZ = oz + (-rsz) / 2;
    int lowest = oy;
    for (int xs = 0; xs < rsx; xs++)
        for (int zs = 0; zs < rsz; zs++) {
            int h = getHeight(HM_OFWG, lowX + xs, lowZ + zs);
            if (h < lowest) lowest = h;
        }
    int r1 = rNextInt(c.r, 10);
    int targetY = lowest - 15 - r1;
    if (targetY < minY + 10) targetY = minY + 10;
    int tx = lowX, tz = lowZ;
    if (rot == 3) tz += sx - 1;
    else if (rot == 1) tx += sz - 1;
    else if (rot == 2) { tx += sx - 1; tz += sz - 1; }
    // template bounding box at targetPos (corners of the transformed 0..size-1 box)
    int ex, ez;
    tplRot(rot, sx - 1, sz - 1, ex, ez);
    int bx0 = (ex < 0 ? ex : 0) + tx, bx1 = (ex < 0 ? 0 : ex) + tx;
    int bz0 = (ez < 0 ? ez : 0) + tz, bz1 = (ez < 0 ? 0 : ez) + tz;
    int by0 = targetY, by1 = targetY + sy - 1;
    int empty = 0;
    for (int a = 0; a < 2; a++)
        for (int b = 0; b < 2; b++)
            for (int d = 0; d < 2; d++)
                if (inSet(f[5], getBlock(a ? bx1 : bx0, b ? by1 : by0, d ? bz1 : bz0))) empty++;
    if (empty > f[2]) return false;
    const int* g = gFT + f[1];
    tplPlace(c, g, f[7 + idx], f[3], tx, targetY, tz, rot, bb);
    tplPlace(c, g, f[7 + n + idx], f[4], tx, targetY, tz, rot, bb);
    return true;
}

// ---------------------------------------------------------------- TemplateFeature
// [type, globals, procOff, nEntries, totalWeight, entries (weight, tplOff, nRot, rot[4], dx[4], dz[4])*]
__device__ bool placeTemplateFeature(FCtx& c, const int* f, int ox, int oy, int oz)
{
    int sel = rNextInt(c.r, f[4]);
    const int* e = f + 5;
    int acc = 0;
    for (int i = 0; i < f[3]; i++, e += 15) {
        acc += e[0];
        if (sel < acc) break;
    }
    int rot = e[3 + rNextInt(c.r, e[2])];
    int px = ox + e[7 + rot], pz = oz + e[11 + rot];
    TplBB bb;
    bb.has = false; bb.x0 = bb.y0 = bb.z0 = bb.x1 = bb.y1 = bb.z1 = 0;
    return tplPlace(c, gFT + f[1], e[1], f[2], px, oy, pz, rot, bb);
}
