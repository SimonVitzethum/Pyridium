package simon.pyridium.worldgen.gen;

/**
 * Jump-ahead tables of Xoroshiro128++ (the state update is linear over GF(2)): for every power T^(2^b), b < BITS, 32 nibble tables of
 * 16 entries {lo, hi} such that T^(2^b) s = XOR over q of table[b][q][nibble q of s]. Used by the lane-parallel count loops of the feature
 * engine (wgf_core.cuh xoJump): lane L starts at attempt offset L * steps without stepping through the attempts before it.
 */
public final class XoroJump {
    public static final int BITS = 24;

    private XoroJump() {
    }

    /** One Xoroshiro128PlusPlus.nextLong state update. */
    private static long[] step(long lo, long hi) {
        long m = hi ^ lo;
        return new long[]{Long.rotateLeft(lo, 49) ^ m ^ (m << 21), Long.rotateLeft(m, 28)};
    }

    /** Matrix as 128 columns {lo, hi}: column j = image of basis vector j (bits 0..63 = lo, 64..127 = hi). */
    private static long[][] identityStep() {
        long[][] c = new long[128][];
        for (int j = 0; j < 128; j++) c[j] = j < 64 ? step(1L << j, 0) : step(0, 1L << (j - 64));
        return c;
    }

    private static long[] apply(long[][] cols, long lo, long hi) {
        long rlo = 0, rhi = 0;
        for (int j = 0; j < 128; j++) {
            boolean bit = j < 64 ? ((lo >>> j) & 1) != 0 : ((hi >>> (j - 64)) & 1) != 0;
            if (bit) {
                rlo ^= cols[j][0];
                rhi ^= cols[j][1];
            }
        }
        return new long[]{rlo, rhi};
    }

    /** Device table as ints (little endian longs): [b][q][v] -> {lo, hi}. */
    public static int[] table() {
        int[] out = new int[BITS * 32 * 16 * 4];
        long[][] m = identityStep();
        for (int b = 0; b < BITS; b++) {
            for (int q = 0; q < 32; q++)
                for (int v = 0; v < 16; v++) {
                    long lo = 0, hi = 0;
                    for (int k = 0; k < 4; k++) {
                        if (((v >> k) & 1) == 0) continue;
                        int j = q * 4 + k;
                        lo ^= m[j][0];
                        hi ^= m[j][1];
                    }
                    int at = ((b * 32 + q) * 16 + v) * 4;
                    out[at] = (int) lo;
                    out[at + 1] = (int) (lo >>> 32);
                    out[at + 2] = (int) hi;
                    out[at + 3] = (int) (hi >>> 32);
                }
            // square: M^(2^(b+1)) = M^(2^b) o M^(2^b)
            long[][] sq = new long[128][];
            for (int j = 0; j < 128; j++) sq[j] = apply(m, m[j][0], m[j][1]);
            m = sq;
        }
        return out;
    }

    /** Self test against stepping (run once at table build). */
    public static boolean check() {
        long lo = 0x9E3779B97F4A7C15L, hi = 0x6A09E667F3BCC909L;
        int[] t = table();
        long[] s = {lo, hi};
        int n = 12345;
        for (int i = 0; i < n; i++) s = step(s[0], s[1]);
        long jl = lo, jh = hi;
        for (int b = 0; b < BITS; b++) {
            if (((n >> b) & 1) == 0) continue;
            long nl = 0, nh = 0;
            for (int q = 0; q < 32; q++) {
                int v = (int) ((q < 16 ? jl >>> (q * 4) : jh >>> ((q - 16) * 4)) & 15);
                int at = ((b * 32 + q) * 16 + v) * 4;
                nl ^= (t[at] & 0xffffffffL) | ((long) t[at + 1] << 32);
                nh ^= (t[at + 2] & 0xffffffffL) | ((long) t[at + 3] << 32);
            }
            jl = nl;
            jh = nh;
        }
        return jl == s[0] && jh == s[1];
    }
}
