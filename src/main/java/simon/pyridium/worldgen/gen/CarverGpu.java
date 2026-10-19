package simon.pyridium.worldgen.gen;

import it.unimi.dsi.fastutil.longs.LongOpenHashSet;
import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.core.Holder;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeResolver;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.carver.CanyonWorldCarver;
import net.minecraft.world.level.levelgen.carver.CaveWorldCarver;
import net.minecraft.world.level.levelgen.carver.WorldCarver;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.exact.GpuCompute;

/**
 * Exact carvers on the GPU (wg_carve_exact.cu). The simulation runs once per (source chunk, carver) and ORs its
 * ellipsoids into the carving masks of the batch chunks; the masks are applied by the aquifer kernel pass 4 (in
 * {@link ExactTerrainPipeline}). The carver list of a source chunk comes from the biome at quart (4cx, 0, 4cz),
 * like NoiseBasedChunkGenerator.getBiomeGenerationSettingsForCarver.
 */
public final class CarverGpu {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/carver");
    public static final int MASK_WORDS = 12, RANGE = 8;

    public final List<String> unsupported = new ArrayList<>();
    private final CudaCompute vk;
    private final int minY, height, capacity, mapSize;
    private final long seed;
    private final BiomeResolver resolver;
    private final Map<Biome, int[]> biomeCarvers = new IdentityHashMap<>();
    private final Map<Long, int[]> sourceCache = new HashMap<>();
    private final long[] bTable, bPairs, bMask, bMap, bSin, bCfg, bFlags;
    private final GpuCompute.Kernel sim, zero;
    private final int maxPairs;
    private final int[] carverIds;     // per Biome carver slot resolved lazily

    public CarverGpu(CudaCompute vk, RandomState rs, BiomeSource source, WorldGenerationContext ctx, long seed, int minY, int height, int capacity,
                     int[] stateFlags, GpuCompute.BinarySource spv) throws Exception {
        this.vk = vk;
        this.minY = minY;
        this.height = height;
        this.capacity = capacity;
        this.seed = seed;
        this.resolver = source.createUncachedResolver(rs);
        ProviderTable pt = new ProviderTable(ctx);
        Map<WorldCarver, Integer> ids = new IdentityHashMap<>();
        List<int[]> records = new ArrayList<>();
        int maxPerBiome = 1;
        for (Holder<Biome> b : source.possibleBiomes()) {
            List<Integer> list = new ArrayList<>();
            for (Holder<WorldCarver> h : b.value().getGenerationSettings().getCarvers()) {
                WorldCarver c = h.value();
                Integer id = ids.get(c);
                if (id == null) {
                    int[] rec = null;
                    try {
                        rec = encode(pt, c);
                    } catch (ProviderTable.Unsupported e) {
                        unsupported.add(h.getRegisteredName() + ": " + e.getMessage());
                    }
                    id = rec == null ? -1 : records.size();
                    if (rec != null) records.add(rec);
                    ids.put(c, id);
                }
                list.add(id);
            }
            maxPerBiome = Math.max(maxPerBiome, list.size());
            biomeCarvers.put(b.value(), list.stream().mapToInt(Integer::intValue).toArray());
        }
        int[] flat = new int[records.size() * 16];
        for (int i = 0; i < records.size(); i++) System.arraycopy(records.get(i), 0, flat, i * 16, 16);
        int base = pt.appendWords(flat);
        pt.setWord(0, records.size());
        pt.setWord(1, base);
        this.carverIds = null;
        bTable = vk.upload(pt.toArray());
        maxPairs = capacity * (2 * RANGE + 1) * (2 * RANGE + 1) * maxPerBiome;
        bPairs = vk.buffer(maxPairs * 16L);
        bMask = vk.deviceBuffer((long) capacity * 256 * MASK_WORDS * 4);
        int ms = 16;
        while (ms < capacity * 4) ms <<= 1;
        mapSize = ms;
        bMap = vk.buffer(ms * 12L);
        int[] sin = new int[65536];
        for (int i = 0; i < sin.length; i++) sin[i] = Float.floatToRawIntBits((float) Math.sin(i / 10430.378350470453));
        bSin = vk.upload(sin);
        bCfg = vk.buffer(64);
        bFlags = vk.upload(stateFlags);
        sim = vk.kernel(spv, "wg_carve_exact", 6, 64);
        sim.bind(bTable, bPairs, bMask, bMap, bSin, bCfg);
        zero = vk.kernel(spv, "wg_full_zero", 1, 256);
        zero.bind(bMask);
        if (!unsupported.isEmpty()) LOG.warn("Carver nicht unterstuetzt (werden uebersprungen): {}", unsupported);
        LOG.info("Exakte GPU-Carver: {} Carver-Typen, {} Biome", records.size(), biomeCarvers.size());
    }

    private static int fb(float f) {
        return Float.floatToRawIntBits(f);
    }

    private static int[] encode(ProviderTable pt, WorldCarver c) {
        int[] r = new int[16];
        if (c instanceof CaveWorldCarver cc) {
            r[0] = 0;
            r[1] = fb(cc.probability());
            r[2] = pt.heightProvider(cc.y());
            r[3] = pt.intProvider(cc.count());
            r[4] = pt.floatProvider(cc.thickness());
            r[5] = cc.weirdThicknessBias() ? 1 : 0;
            r[6] = pt.floatProvider(cc.roomVerticalRadiusMultiplier());
            r[7] = pt.floatProvider(cc.horizontalRadiusMultiplier());
            r[8] = pt.floatProvider(cc.verticalRadiusMultiplier());
            r[9] = pt.floatProvider(cc.startVerticalRadiusMultiplier());
            r[10] = pt.floatProvider(cc.floorLevel());
        } else if (c instanceof CanyonWorldCarver cy) {
            var sh = cy.shape();
            r[0] = 1;
            r[1] = fb(cy.probability());
            r[2] = pt.heightProvider(cy.y());
            r[3] = pt.floatProvider(cy.verticalRotation());
            r[4] = pt.floatProvider(sh.distanceFactor());
            r[5] = pt.floatProvider(sh.thickness());
            r[6] = sh.widthSmoothness();
            r[7] = pt.floatProvider(sh.horizontalRadiusFactor());
            r[8] = fb(sh.verticalRadiusDefaultFactor());
            r[9] = fb(sh.verticalRadiusCenterFactor());
            r[10] = pt.floatProvider(sh.yScale());
        } else {
            throw new ProviderTable.Unsupported("carver " + c.getClass().getSimpleName());
        }
        return r;
    }

    /** Carver ids of the source chunk (index = position in the biome's list, -1 = unsupported). */
    private int[] carversOf(int cx, int cz) {
        long key = ((long) cx << 32) | (cz & 0xffffffffL);
        int[] v = sourceCache.get(key);
        if (v == null) {
            Holder<Biome> b = resolver.getNoiseBiome(cx * 4, 0, cz * 4);
            v = biomeCarvers.getOrDefault(b.value(), new int[0]);
            if (sourceCache.size() > 400_000) sourceCache.clear();
            sourceCache.put(key, v);
        }
        return v;
    }

    public long[] maskBuffer() {
        return bMask;
    }

    public long[] flagsBuffer() {
        return bFlags;
    }

    /** Dispatches that fill the carving masks of the n chunks (block minima in chunkXZ). */
    public List<GpuCompute.Dispatch> prepare(int n, int[] chunkXZ) {
        // chunk map
        IntBuffer map = ExactTerrainPipeline.ints(bMap[1], mapSize * 3);
        for (int i = 0; i < mapSize; i++) map.put(i * 3 + 2, -1);
        int x0 = Integer.MAX_VALUE, z0 = Integer.MAX_VALUE, x1 = Integer.MIN_VALUE, z1 = Integer.MIN_VALUE;
        for (int c = 0; c < n; c++) {
            int cx = chunkXZ[c * 2] >> 4, cz = chunkXZ[c * 2 + 1] >> 4;
            int h = (cx * 73856093) ^ (cz * 19349663);
            for (int i = 0; ; i++) {
                int slot = (h + i) & (mapSize - 1);
                if (map.get(slot * 3 + 2) < 0) {
                    map.put(slot * 3, cx);
                    map.put(slot * 3 + 1, cz);
                    map.put(slot * 3 + 2, c);
                    break;
                }
            }
            x0 = Math.min(x0, cx * 16);
            z0 = Math.min(z0, cz * 16);
            x1 = Math.max(x1, cx * 16 + 15);
            z1 = Math.max(z1, cz * 16 + 15);
        }
        // source pairs
        IntBuffer pairs = ExactTerrainPipeline.ints(bPairs[1], maxPairs * 4);
        LongOpenHashSet seen = new LongOpenHashSet();
        int np = 0;
        for (int c = 0; c < n; c++) {
            int cx = chunkXZ[c * 2] >> 4, cz = chunkXZ[c * 2 + 1] >> 4;
            for (int dz = -RANGE; dz <= RANGE; dz++)
                for (int dx = -RANGE; dx <= RANGE; dx++) {
                    int sx = cx + dx, sz = cz + dz;
                    if (!seen.add(((long) sx << 32) | (sz & 0xffffffffL))) continue;
                    int[] ids = carversOf(sx, sz);
                    for (int k = 0; k < ids.length; k++) {
                        if (ids[k] < 0) continue;
                        if (np >= maxPairs) throw new IllegalStateException("Carver-Paare: " + np);
                        pairs.put(np * 4, sx).put(np * 4 + 1, sz).put(np * 4 + 2, ids[k]).put(np * 4 + 3, k);
                        np++;
                    }
                }
        }
        IntBuffer cfg = ExactTerrainPipeline.ints(bCfg[1], 16);
        cfg.put(0, (int) seed).put(1, (int) (seed >>> 32)).put(2, minY).put(3, height).put(4, mapSize)
                .put(5, minY + 1).put(6, minY + height - 1 - 7).put(7, x0).put(8, z0).put(9, x1).put(10, z1).put(11, Integer.getInteger("pyridium.carverTypes", 3));
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        int words = n * 256 * MASK_WORDS;
        list.add(new GpuCompute.Dispatch(zero, new int[]{words, 0, 0, 0, 0, 0, 0, 0}, Math.min(4096, (words + 255) / 256), 1));
        if (np > 0) list.add(new GpuCompute.Dispatch(sim, new int[]{0, np, 0, 0, 0, 0, 0, 0}, (np + 63) / 64, 1));
        lastPairs = np;
        return list;
    }

    public int lastPairs;

    /** Biome carver list for tests: ids per position (see carversOf). */
    public int[] debugCarvers(int cx, int cz) {
        return carversOf(cx, cz);
    }

    /**
     * Test oracle support: simulates exactly one source chunk (all its carvers) and returns the carving masks of the given
     * chunks (chunk coordinates, at most capacity) as {chunk -> words (256 columns x MASK_WORDS)}.
     */
    /** Test oracle support: the real batch path (prepare) for the given chunks; returns their masks. */
    public int[][] debugBatch(int[] chunkXZ) {
        int n = chunkXZ.length / 2;
        int[] blockXZ = new int[n * 2];
        for (int i = 0; i < n * 2; i++) blockXZ[i] = chunkXZ[i] * 16;
        List<GpuCompute.Dispatch> list = prepare(n, blockXZ);
        long bytes = (long) n * 256 * MASK_WORDS * 4;
        long[] rb = vk.readbackBuffer(bytes);
        vk.run(list, List.<long[]>of(new long[]{bMask[0], rb[1], bytes}));
        int[][] out = new int[n][256 * MASK_WORDS];
        IntBuffer b = ExactTerrainPipeline.ints(rb[1], n * 256 * MASK_WORDS);
        for (int c = 0; c < n; c++) b.get(c * 256 * MASK_WORDS, out[c], 0, 256 * MASK_WORDS);
        return out;
    }

    public int[][] debugRun(int[] chunkXZ, int sx, int sz) {
        int n = chunkXZ.length / 2;
        int[] blockXZ = new int[n * 2];
        for (int i = 0; i < n * 2; i++) blockXZ[i] = chunkXZ[i] * 16;
        List<GpuCompute.Dispatch> list = prepare(n, blockXZ);
        // replace the pair list by the single source
        IntBuffer pairs = ExactTerrainPipeline.ints(bPairs[1], 4 * 64);
        int[] ids = carversOf(sx, sz);
        int np = 0;
        for (int k = 0; k < ids.length; k++) {
            if (ids[k] < 0) continue;
            pairs.put(np * 4, sx).put(np * 4 + 1, sz).put(np * 4 + 2, ids[k]).put(np * 4 + 3, k);
            np++;
        }
        List<GpuCompute.Dispatch> l2 = new ArrayList<>();
        l2.add(list.get(0));
        if (np > 0) l2.add(new GpuCompute.Dispatch(sim, new int[]{0, np, 0, 0, 0, 0, 0, 0}, (np + 63) / 64, 1));
        long bytes = (long) n * 256 * MASK_WORDS * 4;
        long[] rb = vk.readbackBuffer(bytes);
        vk.run(l2, List.<long[]>of(new long[]{bMask[0], rb[1], bytes}));
        int[][] out = new int[n][256 * MASK_WORDS];
        IntBuffer b = ExactTerrainPipeline.ints(rb[1], n * 256 * MASK_WORDS);
        for (int c = 0; c < n; c++) b.get(c * 256 * MASK_WORDS, out[c], 0, 256 * MASK_WORDS);
        return out;
    }

    public void close() {
        sim.close();
        zero.close();
    }
}
