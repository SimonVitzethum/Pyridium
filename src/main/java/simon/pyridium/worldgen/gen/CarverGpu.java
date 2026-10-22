package simon.pyridium.worldgen.gen;

import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.core.Holder;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.levelgen.NoiseGeneratorSettings;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.carver.CanyonWorldCarver;
import net.minecraft.world.level.levelgen.carver.CaveWorldCarver;
import net.minecraft.world.level.levelgen.carver.WorldCarver;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactBiomePipeline;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.exact.GpuCompute;

/**
 * Exact carvers on the GPU (wg_carve_exact.cu), driven entirely on the device. For a tile the source chunks are the dense grid
 * around it (tile + 8 chunks); the carver list of a source chunk follows from the biome at quart (4cx, 0, 4cz), which the biome
 * point pipeline computes on the GPU like Vanilla's getBiomeGenerationSettingsForCarver. The simulation runs once per (source chunk,
 * carver) and ORs its ellipsoids into the carving masks of all tile chunks within 8 chunks of the source; the masks are applied by
 * the aquifer kernel pass 4 ({@link ExactTerrainPipeline}). Host work per tile: a few config ints and the kernel launches.
 */
public final class CarverGpu {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/carver");
    public static final int MASK_WORDS = 12, RANGE = 8;

    public final List<String> unsupported = new ArrayList<>();
    private final CudaCompute vk;
    private final int minY, height, tileCap, mpb, srcCap;
    private final long seed;
    private final ExactBiomePipeline pointBiome;
    private final long[] bTable, bMask, bBTab, bSin, bCfg, bFlags, bRemap;
    private final GpuCompute.Kernel sim, zero, fill;

    public CarverGpu(CudaCompute vk, RandomState rs, BiomeSource source, NoiseGeneratorSettings settings, WorldGenerationContext ctx, long seed,
                     int minY, int height, int tileCap, int[] stateFlags, GpuCompute.BinarySource spv) throws Exception {
        this.vk = vk;
        this.minY = minY;
        this.height = height;
        this.tileCap = tileCap;
        this.seed = seed;
        ExactBiomePipeline.Model bm = ExactBiomePipeline.pointModel(rs, settings, source);
        if (!bm.unsupported().isEmpty()) throw new IllegalStateException("carver biomes: " + bm.unsupported());
        this.srcCap = 17 * tileCap + 272;                 // (w + 16) * (d + 16) <= 17 * w * d + 272 for w * d <= tileCap
        this.pointBiome = new ExactBiomePipeline(vk, bm, minY, height, srcCap, spv, true, 1, true);
        ProviderTable pt = new ProviderTable(ctx);
        Map<WorldCarver, Integer> ids = new IdentityHashMap<>();
        List<int[]> records = new ArrayList<>();
        List<Holder<Biome>> biomes = pointBiome.biomes.biomes;
        int[][] perBiome = new int[biomes.size()][];
        int maxPerBiome = 1;
        for (int bi = 0; bi < biomes.size(); bi++) {
            Holder<Biome> b = biomes.get(bi);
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
            perBiome[bi] = list.stream().mapToInt(Integer::intValue).toArray();
        }
        this.mpb = maxPerBiome;
        int[] flat = new int[records.size() * 16];
        for (int i = 0; i < records.size(); i++) System.arraycopy(records.get(i), 0, flat, i * 16, 16);
        int base = pt.appendWords(flat);
        pt.setWord(0, records.size());
        pt.setWord(1, base);
        bTable = vk.upload(pt.toArray());
        int[] tab = new int[biomes.size() * (1 + mpb)];
        for (int bi = 0; bi < biomes.size(); bi++) {
            tab[bi * (1 + mpb)] = perBiome[bi].length;
            for (int k = 0; k < mpb; k++) tab[bi * (1 + mpb) + 1 + k] = k < perBiome[bi].length ? perBiome[bi][k] : -1;
        }
        bBTab = vk.upload(tab);
        bMask = vk.deviceBuffer((long) tileCap * 256 * MASK_WORDS * 4);
        int[] sin = new int[65536];
        for (int i = 0; i < sin.length; i++) sin[i] = Float.floatToRawIntBits((float) Math.sin(i / 10430.378350470453));
        bSin = vk.upload(sin);
        bCfg = vk.buffer(128);
        bFlags = vk.upload(stateFlags);
        bRemap = vk.buffer((long) tileCap * 4);
        sim = vk.kernel(spv, "wg_carve_exact", 6, 64);
        sim.bind(bTable, pointBiome.outBuffer(), bMask, bBTab, bSin, bCfg);
        zero = vk.kernel(spv, "wg_full_zero", 1, 256);
        zero.bind(bMask);
        fill = vk.kernel(spv, "wg_grid_fill", 1, 256);
        fill.bind(pointBiome.chunkBuffer());
        if (!unsupported.isEmpty()) LOG.warn("Carver nicht unterstuetzt (werden uebersprungen): {}", unsupported);
        LOG.info("Exakte GPU-Carver: {} Carver-Typen, {} Biome, {} Slots je Biom", records.size(), biomes.size(), mpb);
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

    /** Mask buffer, indexed by tile chunk. */
    public long[] maskBuffer() {
        return bMask;
    }

    public long[] flagsBuffer() {
        return bFlags;
    }

    /** Remap buffer (terrain batch chunk -> tile chunk) read by the aquifer pass 4; host-written per terrain sub-batch. */
    public long[] remapBuffer() {
        return bRemap;
    }

    /** Sets the batch-chunk to tile-chunk mapping of the next terrain sub-batch. */
    public void setBatch(int[] tileIdx, int n) {
        ExactTerrainPipeline.ints(bRemap[1], tileCap).put(0, tileIdx, 0, n);
    }

    /** Dispatches that fill the carving masks of a w x d tile whose chunk (0,0) is chunk (x0, z0). */
    public List<GpuCompute.Dispatch> prepareTile(int x0, int z0, int w, int d) {
        int sw = w + 2 * RANGE, sd = d + 2 * RANGE, nSrc = sw * sd;
        IntBuffer cfg = ExactTerrainPipeline.ints(bCfg[1], 32);
        cfg.put(0, (int) seed).put(1, (int) (seed >>> 32)).put(2, minY).put(3, height).put(4, x0).put(5, minY + 1).put(6, minY + height - 1 - 7)
                .put(7, x0 * 16).put(8, z0 * 16).put(9, (x0 + w) * 16 - 1).put(10, (z0 + d) * 16 - 1)
                .put(11, Integer.getInteger("pyridium.carverTypes", 3)).put(12, z0).put(13, w).put(14, d).put(15, sw)
                .put(16, x0 - RANGE).put(17, z0 - RANGE).put(18, mpb);
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        int words = w * d * 256 * MASK_WORDS;
        list.add(new GpuCompute.Dispatch(zero, new int[]{words, 0, 0, 0, 0, 0, 0, 0}, Math.min(4096, (words + 255) / 256), 1));
        list.addAll(pointBiome.prepareGrid(x0 - RANGE, z0 - RANGE, sw, sd, fill));
        int threads = nSrc * mpb;
        list.add(new GpuCompute.Dispatch(sim, new int[]{0, threads, 0, 0, 0, 0, 0, 0}, (threads + 1) / 2, 1));   // warp per (source, carver)
        return list;
    }

    /** Test oracle support: runs the whole tile path for a w x d grid and returns the masks (tile chunk index = z * w + x). */
    public int[][] debugTile(int x0, int z0, int w, int d) {
        List<GpuCompute.Dispatch> list = prepareTile(x0, z0, w, d);
        long bytes = (long) w * d * 256 * MASK_WORDS * 4;
        long[] rb = vk.readbackBuffer(bytes);
        vk.run(list, List.<long[]>of(new long[]{bMask[0], rb[1], bytes}));
        int[][] out = new int[w * d][256 * MASK_WORDS];
        IntBuffer b = ExactTerrainPipeline.ints(rb[1], w * d * 256 * MASK_WORDS);
        for (int c = 0; c < w * d; c++) b.get(c * 256 * MASK_WORDS, out[c], 0, 256 * MASK_WORDS);
        return out;
    }

    public void close() {
        sim.close();
        zero.close();
        fill.close();
        pointBiome.close();
    }
}
