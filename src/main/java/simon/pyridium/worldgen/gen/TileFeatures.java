package simon.pyridium.worldgen.gen;

import com.google.common.hash.Hashing;
import it.unimi.dsi.fastutil.longs.Long2IntOpenHashMap;
import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.List;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.exact.GpuCompute;

/**
 * Tile world of the exact feature engine: the chunks of one launch (requested chunks + 2-chunk terrain ring), their block
 * states, biome quarts and heightmaps stay in one device buffer so that decoration can read and write across chunk borders.
 * Features run for the requested chunks + 1-chunk ring (their spill reaches the requested chunks) in 9 waves; chunks of one wave
 * are 3 apart and never overlap. See wgf_core.cuh.
 */
public final class TileFeatures implements AutoCloseable {
    public final int minY, height, qh, quarts, tileCap, biomeWords, nBiomes;
    private final CudaCompute vk;
    private final FeatureCompiler fc;
    private final long[] bTS, bHM, bTB, bBSet, bFT, bFlags, bCfg, bWave, bSets, bSin, bMap, bBioOut, bRemap, bProf, rbProf;
    /** Per placed feature clock64 profile (-Dpyridium.featProfile=true): cycles and calls, [step][PROF_IDX]. */
    public static final boolean PROFILE = Boolean.getBoolean("pyridium.featProfile");
    private static final int PROF_IDX = 512;
    private final GpuCompute.Kernel kPut, kHm, kFeat, kGet, kZero;
    private final int waveCap;
    private final long zoomSeed;
    private final long worldSeed;
    private final int airId, sea;

    /** Layout of the current tile. */
    public static final class Layout {
        public int x0, z0, w, d, n, nRt, nFeat;
        public int[] rt;            // tile indices of the terrain chunks (R + 2 ring), cx/cz in rtXZ
        public int[] rtXZ;          // block minima of the terrain chunks
        public int[] reqTile;       // tile index per requested chunk
        public int[] waveStart = new int[10];
        public int[] waveList;
    }

    public TileFeatures(CudaCompute vk, FeatureCompiler fc, int[] flags, int[] sin, int minY, int height, int tileCap, int nBiomes, long seed,
                        int airId, int sea, GpuCompute.BinarySource spv) throws Exception {
        this.vk = vk;
        this.fc = fc;
        this.minY = minY;
        this.height = height;
        this.qh = height >> 2;
        this.quarts = 16 * qh;
        this.tileCap = tileCap;
        this.nBiomes = nBiomes;
        this.biomeWords = fc.biomeWords;
        this.worldSeed = seed;
        this.airId = airId;
        this.sea = sea;
        this.zoomSeed = Hashing.sha256().hashLong(seed).asLong();
        this.waveCap = tileCap * 2;
        bTS = vk.deviceBuffer((long) tileCap * height * 256 * 4);
        bHM = vk.deviceBuffer((long) tileCap * 6 * 256 * 2);
        bTB = vk.deviceBuffer((long) tileCap * quarts * 4);
        bBSet = vk.deviceBuffer((long) tileCap * biomeWords * 4);
        int[] ftab = fc.table(), fsets = fc.stateSets();
        org.slf4j.LoggerFactory.getLogger("pyridium/full-gpu").info("Feature-Tabellen: {} MiB Records, {} MiB Zustandsmengen ({} Mengen)", ftab.length >> 18, fsets.length >> 18, fsets.length / Math.max(1, fc.setWords));
        bFT = vk.upload(ftab);
        bFlags = vk.upload(flags);
        bCfg = vk.buffer(256);
        bWave = vk.buffer((long) waveCap * 4);
        bSets = vk.upload(fsets);
        bSin = vk.upload(sin);
        bMap = vk.buffer((long) tileCap * 8);
        bRemap = vk.buffer((long) tileCap * 4);
        bBioOut = vk.deviceBuffer((long) tileCap * quarts * 4);
        bProf = vk.deviceBuffer((long) fc.nSteps * PROF_IDX * 16);
        rbProf = vk.readbackBuffer((long) fc.nSteps * PROF_IDX * 16);
        long[] none = {0, 0, 0};
        kPut = vk.kernel(spv, "wg_tile_put", 13, 256);
        kHm = vk.kernel(spv, "wg_tile_hm", 8, 256);
        kFeat = vk.kernel(spv, "wg_feat", 11, 64);
        kGet = vk.kernel(spv, "wg_tile_get", 13, 256);
        kZero = vk.kernel(spv, "wg_full_zero", 1, 256);
        kZero.bind(bBSet);
        kHm.bind(bTS, bHM, bTB, bBSet, none, bFlags, bCfg, bWave);
        kFeat.bind(bTS, bHM, bTB, bBSet, bFT, bFlags, bCfg, bWave, bSets, bSin, bProf);
        kGet.bind(none, none, bTB, none, none, none, none, none, none, none, bBioOut, none, bMap);
    }

    public long[] stateBuffer() {
        return bTS;
    }

    public long[] biomeOutBuffer() {
        return bBioOut;
    }

    public long[] remapBuffer() {
        return bRemap;
    }

    /** Computes the tile for the requested chunks (block minima); n may shrink so that the tile fits. */
    public Layout layout(int n, int[] reqXZ) {
        for (; ; ) {
            Layout l = tryLayout(n, reqXZ);
            if (l != null) return l;
            if (n <= 1) throw new IllegalStateException("tile too small");
            n = Math.max(1, n / 2);
        }
    }

    private Layout tryLayout(int n, int[] reqXZ) {
        int x0 = Integer.MAX_VALUE, z0 = Integer.MAX_VALUE, x1 = Integer.MIN_VALUE, z1 = Integer.MIN_VALUE;
        for (int c = 0; c < n; c++) {
            int cx = reqXZ[c * 2] >> 4, cz = reqXZ[c * 2 + 1] >> 4;
            x0 = Math.min(x0, cx - 2); z0 = Math.min(z0, cz - 2);
            x1 = Math.max(x1, cx + 2); z1 = Math.max(z1, cz + 2);
        }
        int w = x1 - x0 + 1, d = z1 - z0 + 1;
        if ((long) w * d > tileCap) return null;
        Layout l = new Layout();
        l.n = n; l.x0 = x0; l.z0 = z0; l.w = w; l.d = d;
        boolean[] need = new boolean[w * d];
        boolean[] feat = new boolean[w * d];
        l.reqTile = new int[n];
        for (int c = 0; c < n; c++) {
            int cx = (reqXZ[c * 2] >> 4) - x0, cz = (reqXZ[c * 2 + 1] >> 4) - z0;
            l.reqTile[c] = cz * w + cx;
            for (int dz = -2; dz <= 2; dz++)
                for (int dx = -2; dx <= 2; dx++) {
                    need[(cz + dz) * w + cx + dx] = true;
                    if (Math.abs(dx) <= 1 && Math.abs(dz) <= 1) feat[(cz + dz) * w + cx + dx] = true;
                }
        }
        int m = 0;
        for (boolean b : need) if (b) m++;
        l.nRt = m;
        l.rt = new int[m];
        l.rtXZ = new int[m * 2];
        int k = 0;
        for (int t = 0; t < w * d; t++)
            if (need[t]) {
                l.rt[k] = t;
                l.rtXZ[k * 2] = (x0 + t % w) * 16;
                l.rtXZ[k * 2 + 1] = (z0 + t / w) * 16;
                k++;
            }
        // waves: chunk colour (cx mod 3, cz mod 3)
        int[][] byWave = new int[9][];
        int[] cnt = new int[9];
        for (int t = 0; t < w * d; t++) if (feat[t]) cnt[wave(x0 + t % w, z0 + t / w)]++;
        for (int i = 0; i < 9; i++) byWave[i] = new int[cnt[i]];
        int[] fill = new int[9];
        for (int t = 0; t < w * d; t++) if (feat[t]) {
            int wv = wave(x0 + t % w, z0 + t / w);
            byWave[wv][fill[wv]++] = t;
            l.nFeat++;
        }
        l.waveList = new int[l.nFeat];
        int p = 0;
        for (int i = 0; i < 9; i++) {
            l.waveStart[i] = p;
            System.arraycopy(byWave[i], 0, l.waveList, p, byWave[i].length);
            p += byWave[i].length;
        }
        l.waveStart[9] = p;
        return l;
    }

    private static int wave(int cx, int cz) {
        return Math.floorMod(cx, 3) + 3 * Math.floorMod(cz, 3);
    }

    /** Writes the config for a layout (host-visible, uploaded with the next run). */
    public void configure(Layout l) {
        IntBuffer c = ExactTerrainPipeline.ints(bCfg[1], 64);
        c.put(0, minY).put(1, height).put(2, l.x0).put(3, l.z0).put(4, l.w).put(5, l.d)
                .put(6, (int) worldSeed).put(7, (int) (worldSeed >>> 32)).put(8, qh).put(9, nBiomes).put(10, biomeWords).put(11, fc.nSteps)
                .put(12, fc.dirOff).put(13, (int) zoomSeed).put(14, (int) (zoomSeed >>> 32)).put(15, fc.setWords).put(16, airId).put(17, sea).put(18, PROFILE ? 1 : 0);
    }

    /** Dispatches for one terrain sub-batch: copy states + biomes into the tile. src* = pipeline buffers of the sub-batch. */
    public GpuCompute.Dispatch put(Layout l, int[] subTile, int[] biomeSlot, int n, long[] srcStates, long[] biomeOut) {
        IntBuffer m = ExactTerrainPipeline.ints(bMap[1], tileCap * 2);
        for (int j = 0; j < n; j++) {
            m.put(j * 2, subTile[j]);
            m.put(j * 2 + 1, biomeSlot[j]);
        }
        kPut.bind(bTS, none, bTB, none, none, none, none, none, none, none, srcStates, biomeOut, bMap);
        return new GpuCompute.Dispatch(kPut, new int[]{0, n, height, quarts, 0, 0, 0, 0}, n, 1);
    }

    private static final long[] none = {0, 0, 0};

    /** Dispatches of the feature phase: heightmaps + biome sets of all terrain chunks, then the 9 waves. */
    public List<GpuCompute.Dispatch> featurePhase(Layout l) {
        IntBuffer wv = ExactTerrainPipeline.ints(bWave[1], waveCap);
        wv.put(0, l.rt, 0, l.nRt);                      // list 0: terrain chunks (heightmaps)
        wv.put(l.nRt, l.waveList, 0, l.nFeat);          // lists 1..: waves
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        int words = l.w * l.d * biomeWords;
        list.add(new GpuCompute.Dispatch(kZero, new int[]{words, 0, 0, 0, 0, 0, 0, 0}, Math.min(4096, (words + 255) / 256), 1));
        list.add(new GpuCompute.Dispatch(kHm, new int[]{0, l.nRt, 0, 0, 0, 0, 0, 0}, l.nRt, 1));
        for (int wave = 0; wave < 9; wave++) {
            int cnt = l.waveStart[wave + 1] - l.waveStart[wave];
            if (cnt == 0) continue;
            list.add(new GpuCompute.Dispatch(kFeat, new int[]{0, cnt, l.nRt + l.waveStart[wave], 0, 0, 0, 0, 0}, (cnt + 63) / 64, 1));
        }
        return list;
    }

    /** Output chunks: tile index per requested chunk for pack/height kernels, and the dense biome array. */
    public List<GpuCompute.Dispatch> output(Layout l) {
        IntBuffer r = ExactTerrainPipeline.ints(bRemap[1], tileCap);
        r.put(0, l.reqTile, 0, l.n);
        IntBuffer m = ExactTerrainPipeline.ints(bMap[1], tileCap * 2);
        for (int j = 0; j < l.n; j++) m.put(j, l.reqTile[j]);
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        kGet.bind(none, none, bTB, none, none, none, none, none, none, none, bBioOut, none, bMap);
        list.add(new GpuCompute.Dispatch(kGet, new int[]{0, l.n, quarts, 0, 0, 0, 0, 0}, l.n, 1));
        return list;
    }

    /** Copy descriptor of the profile counters (added to the batch downloads when profiling). */
    public long[] profileCopy() {
        return new long[]{bProf[0], rbProf[0], (long) fc.nSteps * PROF_IDX * 16};
    }

    /** Logs the placed features by accumulated GPU cycles (after a run that included {@link #profileCopy()}). */
    public void logProfile(org.slf4j.Logger log, int chunks) {
        var seg = ExactTerrainPipeline.mem(rbProf[1], (long) fc.nSteps * PROF_IDX * 16);
        List<long[]> rows = new ArrayList<>();
        long total = 0;
        for (int s = 0; s < fc.nSteps; s++)
            for (int i = 0; i < PROF_IDX; i++) {
                long cyc = seg.get(java.lang.foreign.ValueLayout.JAVA_LONG, ((long) s * PROF_IDX + i) * 16);
                long calls = seg.get(java.lang.foreign.ValueLayout.JAVA_LONG, ((long) s * PROF_IDX + i) * 16 + 8);
                if (calls == 0) continue;
                rows.add(new long[]{s, i, cyc, calls});
                total += cyc;
            }
        rows.sort((a, b) -> Long.compare(b[2], a[2]));
        log.info("Feature-Profil ({} Chunks dekoriert, {} Mcyc gesamt = {} Mcyc/Chunk):", chunks, total / 1_000_000, String.format("%.2f", total / 1e6 / Math.max(1, chunks)));
        for (int r = 0; r < Math.min(40, rows.size()); r++) {
            long[] row = rows.get(r);
            String nm = row[1] < fc.names[(int) row[0]].length ? fc.names[(int) row[0]][(int) row[1]] : "?";
            log.info(String.format("  %5.1f%% %8.2f Mcyc %7d Aufrufe %8.0f kcyc/Aufruf  s%d #%d %s", 100.0 * row[2] / Math.max(1, total), row[2] / 1e6, row[3],
                    row[2] / 1e3 / row[3], row[0], row[1], nm));
        }
    }

    @Override
    public void close() {
        kPut.close();
        kHm.close();
        kFeat.close();
        kGet.close();
        kZero.close();
    }
}
