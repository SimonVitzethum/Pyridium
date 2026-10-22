package simon.pyridium.worldgen.full;

import it.unimi.dsi.fastutil.longs.Long2IntOpenHashMap;
import java.lang.foreign.MemorySegment;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicInteger;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactBiomePipeline;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.exact.GpuCompute;

/**
 * Device-resident full-chunk generator (batched, stateless per chunk): GPU biomes (own chunk + 8 neighbours
 * deduplicated over the batch) -> biome window gather -> exact terrain/aquifer/surface -> carver worms and
 * canyons -> ore blobs -> [hook: decoration/structure stages] -> heightmaps + sky light -> palette packing.
 * One stream submission and one download per batch. The result is Minecraft's own container format:
 * per 16^3 section a palette (state ids) plus SimpleBitStorage longs, per chunk four packed heightmaps and the
 * biome quarts. CPU only copies them into chunk containers ({@link FullChunkService}).
 *
 * <p>Further stages plug in through {@link #addStage}: any kernel that works on the shared state buffer
 * (binding 1 of the wg_full_* kernels) between the ore stage and the heightmaps, e.g. the structure agent's
 * {@code structureAt(x,y,z)} pass (see docs/FULL_CHUNK_GEN.md).
 */
public final class FullChunkPipeline implements AutoCloseable {
    public static final int SEC_STRIDE = 1288, HSTRIDE = 64;
    private static final int RING = 3;
    private static final long[] NONE = {0, 0, 0};

    public final int minY, height, sections, capacity, bcap, qh, quarts, ys, qhb;
    /** Output chunks per run (pack/heightmap/light/readback buffers): the terrain batch capacity, or a whole tile's requests in tile mode. */
    public final int outCap;
    private final CudaCompute vk;
    private final TerrainSource terrain;
    private final ExactBiomePipeline biome;
    private final GpuCompute.Kernel kWin, kWing, kBioFill, kCarve, kOre, kPack, kHeight, kZero, kDecor;
    private final long[] bFlags, bCarve, bOre, bCfg, bSlots, bMap, bPack, bHeight, bLight;
    private final long[][] rbPack = new long[RING][], rbHeight = new long[RING][], rbBio = new long[RING][], rbLight = new long[RING][];
    private final Semaphore[] free = new Semaphore[RING];
    private int ring;
    private final boolean light;
    private final List<GpuCompute.Dispatch> extraStages = new ArrayList<>();
    private final List<GpuCompute.Kernel> kernels = new ArrayList<>();
    /** Accumulated per-stage GPU ms (only with profile) and batches. */
    public final double[] stageMs = new double[8];
    public static final String[] STAGES = {"biomes", "window", "terrain", "carve", "ore", "stages", "height+light", "pack"};
    public boolean profile;
    private simon.pyridium.worldgen.gen.TileFeatures tile;
    private simon.pyridium.worldgen.gen.CarverGpu carver;

    public void setCarver(simon.pyridium.worldgen.gen.CarverGpu c) {
        this.carver = c;
    }
    /** The terrain pipeline already applies the exact Vanilla carvers (CarverGpu): the approximate carve stage is skipped. */
    public boolean exactCarvers;
    /** bit 0 carvers, bit 1 ores, bit 2 extra stages, bit 3 decoration (-Dpyridium.fullStages, tests). */
    public int stageMask = Integer.getInteger("pyridium.fullStages", 255);
    private int profLogged;
    public double lastMs;
    public int lastUnique;

    /** One finished batch in a ring slot; call {@link #done()} once per chunk when its data was consumed. */
    public final class Out {
        public final int n, set;
        public final int[] chunkXZ;      // block minima
        public final int[] ownSlot;      // biome slot of each chunk
        public final long pack, heights, bio, lights;
        private final AtomicInteger users;

        Out(int n, int set, int[] chunkXZ, int[] ownSlot) {
            this.n = n;
            this.set = set;
            this.chunkXZ = chunkXZ;
            this.ownSlot = ownSlot;
            this.pack = rbPack[set][1];
            this.heights = rbHeight[set][1];
            this.bio = rbBio[set][1];
            this.lights = light ? rbLight[set][1] : 0;
            this.users = new AtomicInteger(n);
        }

        public void done() {
            if (users.decrementAndGet() == 0) free[set].release();
        }

        /** Section record (ints) of chunk c, section s. */
        public MemorySegment section(int c, int s) {
            return ExactTerrainPipeline.mem(pack + ((long) c * sections + s) * SEC_STRIDE * 4L, SEC_STRIDE * 4L);
        }

        /** Packed heightmap longs (as ints, 2 per long) of chunk c, map m (0 SURFACE, 1 OCEAN_FLOOR, 2 MOTION_BLOCKING, 3 NO_LEAVES). */
        public MemorySegment heightmap(int c, int m) {
            return ExactTerrainPipeline.mem(heights + ((long) c * 4 + m) * HSTRIDE * 8L, HSTRIDE * 8L);
        }

        /** Biome quart indices (biome pipe order) of chunk c: qy / ys + (qx + qz * 4) * qhb. */
        public MemorySegment biomes(int c) {
            return ExactTerrainPipeline.mem(bio + (long) ownSlot[c] * quarts * 4L, (long) quarts * 4L);
        }

        /** Sky light of chunk c (height * 128 bytes, section-major nibbles). */
        public MemorySegment skyLight(int c) {
            return ExactTerrainPipeline.mem(lights + (long) c * height * 128L, (long) height * 128L);
        }
    }

    public FullChunkPipeline(CudaCompute vk, TerrainSource terrain, ExactBiomePipeline biome, FullTables tables, int[] bitsTable,
                             int[] bioMap, int[] decorTable, long seed, int capacity, int outCapacity, int biomeCapacity, int seaLevel, int airId, int waterId, int lavaId, int bedrockId,
                             GpuCompute.BinarySource src, boolean light) throws Exception {
        this.vk = vk;
        this.terrain = terrain;
        this.biome = biome;
        this.minY = terrain.minY();
        this.height = terrain.height();
        this.sections = height >> 4;
        this.capacity = capacity;
        this.outCap = Math.max(capacity, outCapacity);
        this.bcap = biomeCapacity;
        this.qh = terrain.qh();
        this.qhb = biome.qh;
        this.ys = biome.ys;
        this.quarts = 16 * qhb;
        this.light = light;
        int hbits = 32 - Integer.numberOfLeadingZeros(height);          // ceil(log2(height + 1))
        int[] cfg = new int[FullTables.CFG_DECOR + 64];
        cfg[0] = minY;
        cfg[1] = height;
        cfg[2] = seaLevel;
        cfg[3] = minY + 10;
        cfg[4] = airId;
        cfg[5] = waterId;
        cfg[6] = lavaId;
        cfg[7] = bedrockId;
        cfg[8] = hbits;
        cfg[9] = tables.flags.length;
        cfg[10] = (int) seed;
        cfg[11] = (int) (seed >>> 32);
        cfg[12] = qhb;
        cfg[14] = ys;
        cfg[13] = quarts;
        System.arraycopy(bitsTable, 0, cfg, FullTables.CFG_BITS_TABLE, 257);
        bCfg = vk.upload(cfg);
        bFlags = vk.upload(tables.flags);
        bCarve = vk.upload(toInts(tables.carve));
        bOre = vk.upload(toInts(tables.ore));
        bSlots = vk.buffer(capacity * 9L * 4);
        bMap = vk.upload(bioMap);
        bPack = vk.deviceBuffer((long) outCap * sections * SEC_STRIDE * 4);
        bHeight = vk.deviceBuffer((long) outCap * 4 * HSTRIDE * 8);
        bLight = light ? vk.deviceBuffer((long) outCap * height * 128) : vk.deviceBuffer(16);
        for (int i = 0; i < RING; i++) {
            rbPack[i] = vk.readbackBuffer((long) outCap * sections * SEC_STRIDE * 4);
            rbHeight[i] = vk.readbackBuffer((long) outCap * 4 * HSTRIDE * 8);
            rbBio[i] = vk.readbackBuffer((long) biomeCapacity * quarts * 4);
            rbLight[i] = vk.readbackBuffer(light ? (long) outCap * height * 128 : 16);
            free[i] = new Semaphore(1);
        }
        kWin = kernel(src, "wg_full_win", 4, 128);
        kWing = kernel(src, "wg_full_wing", 4, 128);
        kBioFill = kernel(src, "wg_grid_fill", 1, 256);
        kCarve = kernel(src, "wg_full_carve", 6, 256);
        kOre = kernel(src, "wg_full_ore", 6, 256);
        kPack = kernel(src, "wg_full_pack", 7, 256);
        kHeight = kernel(src, "wg_full_height", 7, 256);
        kZero = kernel(src, "wg_full_zero", 1, 256);
        kDecor = kernel(src, "wg_full_decor", 7, 256);
        long[] bDecor = vk.upload(decorTable);
        long[] st = terrain.stateBuffer(), ch = terrain.chunkBuffer();
        kWin.bind(biome.outBuffer(), bSlots, bMap, terrain.windowBuffer());
        kWing.bind(biome.outBuffer(), NONE, bMap, terrain.windowBuffer());
        kBioFill.bind(biome.chunkBuffer());
        kCarve.bind(ch, st, bFlags, bCarve, bOre, bCfg);
        kOre.bind(ch, st, bFlags, bCarve, bOre, bCfg);
        kPack.bind(ch, st, bPack, bFlags, bOre, bCfg, NONE);
        kHeight.bind(ch, st, bFlags, bHeight, bLight, bCfg, NONE);
        kZero.bind(bLight);
        kDecor.bind(ch, st, bFlags, bDecor, biome.outBuffer(), bCfg, bSlots);
    }

    private GpuCompute.Kernel kernel(GpuCompute.BinarySource src, String name, int bindings, int block) throws Exception {
        GpuCompute.Kernel k = vk.kernel(src, name, bindings, block);
        kernels.add(k);
        return k;
    }

    private static int[] toInts(byte[] b) {
        int[] r = new int[(b.length + 3) / 4];
        ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer().get(r, 0, b.length / 4);
        return r;
    }

    /** Extra stage between ores and heightmaps: a dispatch built by the caller against {@link #stateBuffer()}. */
    public void addStage(GpuCompute.Dispatch d) {
        extraStages.add(d);
    }

    /** Beardifier-Daten der Strukturen auf der GPU: liefert den Dispatch (vor dem Terrain eines Teilstapels von n Chunks), siehe FullStructures.beardDispatch */
    public java.util.function.IntFunction<GpuCompute.Dispatch> beardHook;

    /** Hook vor jedem Stapel (Strukturregionen bereitstellen), siehe FullStructures */
    public java.util.function.BiConsumer<Integer, int[]> beforeRun;

    /** Tile mode: after the terrain of a tile ({x0, z0, w, d} in chunks), when nothing reads the structure arena until the next tile. */
    public java.util.function.Consumer<int[]> afterTerrain;

    /**
     * Strukturen als Stufe (wg_full_struct.cu): Bloecke aus der Arena von FullStructures.
     * @param dirtId Zustands-Id von Erde (Fundament unter Gras/Schnee)
     */
    public void enableStructures(FullStructures fs, int dirtId, GpuCompute.BinarySource src) throws Exception {
        GpuCompute.Kernel k = kernel(src, "wg_full_struct", 7, 256);
        k.bind(terrain.chunkBuffer(), terrain.stateBuffer(), bFlags, bCarve, bOre, bCfg, fs.sg.viewBuffer());
        addStage(new GpuCompute.Dispatch(k, new int[]{0, dirtId, 0, 0, 0, 0, 0, 0}, 1, 0));
        beforeRun = (n, xz) -> fs.prepare(n, xz);
        afterTerrain = r -> fs.prefetch(r[0], r[1], r[2], r[3]);
        if (terrain instanceof ExactTerrainPipeline etp && Boolean.parseBoolean(System.getProperty("pyridium.structBeard", "true")))
            beardHook = fs.beardHook(etp.beardBuffer(), terrain.chunkBuffer(), etp.beardBodyBase(), ExactTerrainPipeline.beardSlotWords, src);
    }

    public long[] stateBuffer() {
        return terrain.stateBuffer();
    }

    public long[] chunkBuffer() {
        return terrain.chunkBuffer();
    }

    /**
     * Generates up to n chunks (block minima in chunkXZ); returns the batch (possibly fewer chunks than asked, when the
     * biome neighbourhood exceeds the biome capacity: the caller re-queues the rest) or null for n == 0.
     */
    /** Terrain part of one batch (biomes, window gather, terrain with carvers) prepared for a chunk list. */
    private final class Sub {
        int n, u;
        int[] own, cxz;
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        List<Integer> stage = new ArrayList<>();
    }

    /** Builds the biome slots and the terrain dispatches for up to n chunks (fewer if the biome neighbourhood exceeds its capacity). */
    private Sub prepareTerrain(int n, int[] chunkXZ) {
        n = Math.min(n, capacity);
        // unique biome chunks: own + 8 neighbours, dedup over the batch
        Long2IntOpenHashMap slot = new Long2IntOpenHashMap();
        slot.defaultReturnValue(-1);
        int[] slotXZ = new int[bcap * 2];
        int[] winSlots = new int[n * 9];
        int[] own = new int[n];
        int u = 0, done = 0;
        for (int c = 0; c < n; c++) {
            int cx = chunkXZ[c * 2] >> 4, cz = chunkXZ[c * 2 + 1] >> 4;
            int before = u;
            boolean ok = true;
            for (int dz = -1; dz <= 1 && ok; dz++)
                for (int dx = -1; dx <= 1; dx++) {
                    long key = ((long) (cx + dx) << 32) | ((cz + dz) & 0xffffffffL);
                    int s = slot.get(key);
                    if (s < 0) {
                        if (u >= bcap) {
                            ok = false;
                            break;
                        }
                        s = u++;
                        slot.put(key, s);
                        slotXZ[s * 2] = (cx + dx) * 16;
                        slotXZ[s * 2 + 1] = (cz + dz) * 16;
                    }
                    winSlots[c * 9 + (dz + 1) * 3 + dx + 1] = s;
                }
            if (!ok) {
                u = Math.max(u, before);
                break;
            }
            own[c] = winSlots[c * 9 + 4];
            done = c + 1;
        }
        n = done;
        if (n == 0) return null;
        Sub sb = new Sub();
        sb.n = n;
        sb.u = u;
        sb.own = own;
        lastUnique = u;
        ExactTerrainPipeline.ints(bSlots[1], n * 9).put(0, winSlots, 0, n * 9);
        var bl = biome.prepare(u, slotXZ);
        sb.list.addAll(bl);
        sb.stage.addAll(java.util.Collections.nCopies(bl.size(), 0));
        sb.list.add(new GpuCompute.Dispatch(kWin, new int[]{n, qh, quarts, ys, qhb, 0, 0, 0}, (36 * qh + 127) / 128, n));
        sb.stage.add(1);
        sb.cxz = java.util.Arrays.copyOf(chunkXZ, n * 2);
        if (beardHook != null) {
            sb.list.add(beardHook.apply(n));
            sb.stage.add(2);
        }
        var tl = terrain.prepare(n, sb.cxz);
        sb.list.addAll(tl);
        sb.stage.addAll(java.util.Collections.nCopies(tl.size(), 2));
        return sb;
    }

    public Out run(int n, int[] chunkXZ) throws InterruptedException {
        if (n <= 0) return null;
        if (tile != null) return runTiled(n, chunkXZ);
        if (beforeRun != null && (stageMask & 4) != 0) beforeRun.accept(Math.min(n, capacity), chunkXZ);
        Sub sb = prepareTerrain(n, chunkXZ);
        if (sb == null) return null;
        n = sb.n;
        int[] own = sb.own, cxz = sb.cxz;
        int set = ring;
        ring = (ring + 1) % RING;
        free[set].acquire();
        List<GpuCompute.Dispatch> list = sb.list;
        List<Integer> stage = sb.stage;
        int u = sb.u;
        if ((stageMask & 1) != 0 && !exactCarvers) {
            list.add(new GpuCompute.Dispatch(kCarve, new int[]{n, 0, 0, 0, 0, 0, 0, 0}, n, 1));
            stage.add(3);
        }
        if ((stageMask & 2) != 0) {
            list.add(new GpuCompute.Dispatch(kOre, new int[]{n, 0, 0, 0, 0, 0, 0, 0}, n, 1));
            stage.add(4);
        }
        if ((stageMask & 8) != 0) {
            list.add(new GpuCompute.Dispatch(kDecor, new int[]{n, 0, 0, 0, 0, 0, 0, 0}, n, 1));
            stage.add(5);
        }
        if ((stageMask & 4) != 0) for (GpuCompute.Dispatch d : extraStages) {
            int[] p = d.push().clone();
            p[0] = n;
            list.add(new GpuCompute.Dispatch(d.kernel(), p, d.gx(), n));
            stage.add(5);
        }
        if (light) {
            list.add(new GpuCompute.Dispatch(kZero, new int[]{n * height * 32, 0, 0, 0, 0, 0, 0, 0}, (n * height * 32 + 255) / 256 > 4096 ? 4096 : (n * height * 32 + 255) / 256, 1));
            stage.add(6);
        }
        list.add(new GpuCompute.Dispatch(kHeight, new int[]{n, 0, light ? 1 : 0, 0, 0, 0, 0, 0}, n, 1));
        stage.add(6);
        list.add(new GpuCompute.Dispatch(kPack, new int[]{n, sections, 0, 0, 0, 0, 0, 0}, sections, n));
        stage.add(7);
        List<long[]> copies = new ArrayList<>();
        copies.add(new long[]{bPack[0], rbPack[set][0], (long) n * sections * SEC_STRIDE * 4});
        copies.add(new long[]{bHeight[0], rbHeight[set][0], (long) n * 4 * HSTRIDE * 8});
        copies.add(new long[]{biome.outBuffer()[0], rbBio[set][0], (long) u * quarts * 4});
        if (light) copies.add(new long[]{bLight[0], rbLight[set][0], (long) n * height * 128});
        lastMs = vk.run(list, copies);
        if (profile && n >= 64 && profLogged++ < 2) {
            org.slf4j.LoggerFactory.getLogger("pyridium/full-gpu").info("Terrain-Profil Stapel {} Chunks (ms je Stapel):", n);
            for (String l : terrain.profileLast()) org.slf4j.LoggerFactory.getLogger("pyridium/full-gpu").info("  {}", l);
        }
        if (profile) {
            double[] t = vk.runTimed(list);
            for (int i = 0; i < t.length; i++) stageMs[stage.get(i)] += t[i];
        }
        return new Out(n, set, cxz, own);
    }

    /**
     * Tile mode (exact features), driven on the GPU: terrain for the requested chunks + 2-chunk ring as chunk rectangles, decoration
     * across borders, output of the requested chunks. All chunk indices and tables are computed on the device from the rectangle
     * description; the CPU only issues the kernel chain.
     */
    private Out runTiled(int nReq, int[] reqXZ) throws InterruptedException {
        simon.pyridium.worldgen.gen.TileFeatures.Layout l = tile.layout(nReq, reqXZ);
        int n = l.n;
        tile.configure(l);
        double ms = 0;
        long w0 = System.nanoTime();
        if (carver != null) ms += vk.run(carver.prepareTile(l.x0, l.z0, l.w, l.d));
        long w1 = System.nanoTime();
        // biome grid: the tile plus a 1-chunk ring (the terrain windows read the neighbours)
        int gx0 = l.x0 - 1, gz0 = l.z0 - 1, gw = l.w + 2, gd = l.d + 2;
        if (gw * gd > biome.capacity) throw new IllegalStateException("biome grid " + gw * gd + " > " + biome.capacity);
        ms += vk.run(biome.prepareGrid(gx0, gz0, gw, gd, kBioFill));
        long w2 = System.nanoTime();
        long wStruct = 0, wTerrain = 0;
        tile.bindSources(terrain.stateBuffer(), biome.outBuffer());
        // terrain rectangles of up to `capacity` chunks (8 columns wide)
        int rwMax = Math.min(l.w, 8), rdMax = Math.max(1, capacity / rwMax);
        ExactTerrainPipeline et = (ExactTerrainPipeline) terrain;
        for (int sz = 0; sz < l.d; sz += rdMax)
            for (int sx = 0; sx < l.w; sx += rwMax) {
                int rw = Math.min(rwMax, l.w - sx), rd = Math.min(rdMax, l.d - sz);
                int rx = l.x0 + sx, rz = l.z0 + sz, k = rw * rd;
                if (beforeRun != null && (stageMask & 4) != 0) {
                    int[] xz = new int[k * 2];
                    for (int j = 0; j < k; j++) {
                        xz[j * 2] = (rx + j % rw) * 16;
                        xz[j * 2 + 1] = (rz + j / rw) * 16;
                    }
                    long ws = System.nanoTime();
                    beforeRun.accept(k, xz);
                    wStruct += System.nanoTime() - ws;
                }
                List<GpuCompute.Dispatch> list = new ArrayList<>();
                list.add(new GpuCompute.Dispatch(kWing, new int[]{k, qh, quarts, ys, qhb, rw, gw, ((rz - gz0) << 16) | (rx - gx0)}, (36 * qh + 127) / 128, k));
                if (beardHook != null) list.add(beardHook.apply(k));
                list.addAll(et.prepareRect(rx, rz, rw, rd, l.x0, l.z0, l.w));
                if ((stageMask & 4) != 0) for (GpuCompute.Dispatch d : extraStages) {
                    int[] p = d.push().clone();
                    p[0] = k;
                    list.add(new GpuCompute.Dispatch(d.kernel(), p, d.gx(), k));
                }
                list.add(tile.put(l, rx, rz, rw, rd, gx0, gz0, gw));
                long wt = System.nanoTime();
                ms += vk.run(list);
                wTerrain += System.nanoTime() - wt;
                if (profile && k >= 32 && profLogged < 2) {
                    var log = org.slf4j.LoggerFactory.getLogger("pyridium/full-gpu");
                    double[] t = vk.runTimed(list);
                    double tot = 0;
                    for (double v : t) tot += v;
                    log.info("Tile-Profil Terrain-Rechteck {}x{} Chunks: {} ms gesamt", rw, rd, String.format("%.2f", tot));
                    for (String line : terrain.profileLast()) log.info("  {}", line);
                }
            }
        if (afterTerrain != null && (stageMask & 4) != 0) afterTerrain.accept(new int[]{l.x0, l.z0, l.w, l.d});
        int set = ring;
        ring = (ring + 1) % RING;
        free[set].acquire();
        List<GpuCompute.Dispatch> list = new ArrayList<>(tile.featurePhase(l));
        list.addAll(tile.output(l));
        if (light) list.add(new GpuCompute.Dispatch(kZero, new int[]{n * height * 32, 0, 0, 0, 0, 0, 0, 0}, (n * height * 32 + 255) / 256 > 4096 ? 4096 : (n * height * 32 + 255) / 256, 1));
        list.add(new GpuCompute.Dispatch(kHeight, new int[]{n, 0, light ? 1 : 0, 0, 0, 0, 0, 0}, n, 1));
        list.add(new GpuCompute.Dispatch(kPack, new int[]{n, sections, 0, 0, 0, 0, 0, 0}, sections, n));
        List<long[]> copies = new ArrayList<>();
        copies.add(new long[]{bPack[0], rbPack[set][0], (long) n * sections * SEC_STRIDE * 4});
        copies.add(new long[]{bHeight[0], rbHeight[set][0], (long) n * 4 * HSTRIDE * 8});
        copies.add(new long[]{tile.biomeOutBuffer()[0], rbBio[set][0], (long) n * quarts * 4});
        if (light) copies.add(new long[]{bLight[0], rbLight[set][0], (long) n * height * 128});
        if (simon.pyridium.worldgen.gen.TileFeatures.PROFILE) copies.add(tile.profileCopy());
        if (terrain instanceof ExactTerrainPipeline etp && etp.sfProfileCopy() != null) copies.add(etp.sfProfileCopy());
        featChunks += (long) (l.w - 2) * (l.d - 2);
        long w3 = System.nanoTime();
        ms += vk.run(list, copies);
        long w4 = System.nanoTime();
        wallMs[0] += (w1 - w0) / 1e6; wallMs[1] += (w2 - w1) / 1e6; wallMs[2] += wStruct / 1e6; wallMs[3] += wTerrain / 1e6;
        wallMs[4] += (w3 - w2 - wStruct - wTerrain) / 1e6; wallMs[5] += (w4 - w3) / 1e6; wallTiles++;
        if (profile && n >= 16 && profLogged++ < 2) {
            var log = org.slf4j.LoggerFactory.getLogger("pyridium/full-gpu");
            double[] t = vk.runTimed(list);
            double tot = 0;
            StringBuilder sb2 = new StringBuilder();
            for (int i = 0; i < t.length; i++) {
                tot += t[i];
                sb2.append(String.format(" [%d]%.2f", i, t[i]));
            }
            log.info("Tile-Profil Feature-Phase {} Chunks (Region {}x{}): {} ms gesamt;{}", n, l.w, l.d, String.format("%.2f", tot), sb2);
        }
        lastMs = ms;
        int[] own = new int[n];
        for (int i = 0; i < n; i++) own[i] = i;
        return new Out(n, set, java.util.Arrays.copyOf(reqXZ, n * 2), own);
    }

    /** Switches to tile mode: exact feature decoration on a tile (approximate ore/decor stages are skipped). */
    /** Wall ms per tile section (carver, biome grid, structure prep (CPU), terrain runs, other host work, features + output + download). */
    public final double[] wallMs = new double[6];
    public int wallTiles;

    public String wallReport() {
        String[] names = {"carver", "biomgrid", "strukturCPU", "terrain", "hostRest", "features+out"};
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < names.length; i++) b.append(String.format(" %s=%.1f", names[i], wallMs[i] / Math.max(1, wallTiles)));
        return "Wand ms je Tile:" + b;
    }

    /** Chunks decorated so far (tile mode, including the 1-chunk ring of each tile). */
    public long featChunks;

    public simon.pyridium.worldgen.gen.TileFeatures tile() {
        return tile;
    }

    public void enableTile(simon.pyridium.worldgen.gen.TileFeatures t) {
        this.tile = t;
        kPack.bind(terrainTileBuffers(t, true));
        kHeight.bind(terrainTileBuffers(t, false));
        stageMask &= ~(2 | 8);
    }

    private long[][] terrainTileBuffers(simon.pyridium.worldgen.gen.TileFeatures t, boolean pack) {
        long[] ch = terrain.chunkBuffer();
        return pack ? new long[][]{ch, t.stateBuffer(), bPack, bFlags, bOre, bCfg, t.remapBuffer()}
                : new long[][]{ch, t.stateBuffer(), bFlags, bHeight, bLight, bCfg, t.remapBuffer()};
    }

    /** Waits until all ring slots were consumed (before closing/rebuilding). */
    public void drain() throws InterruptedException {
        for (Semaphore s : free) s.acquire();
    }

    @Override
    public void close() {
        for (GpuCompute.Kernel k : kernels) k.close();
        kernels.clear();
    }
}
