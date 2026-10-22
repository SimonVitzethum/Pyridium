package simon.pyridium.worldgen.exact;

import java.io.IOException;
import java.io.InputStream;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import java.nio.ByteOrder;
import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.core.Holder;
import net.minecraft.resources.ResourceKey;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.levelgen.NoiseGeneratorSettings;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.densityfunction.DensitySampler;
import net.minecraft.world.level.levelgen.material.rule.OreVeinRule;

/**
 * Exakte Terrainstufe auf der GPU (NoiseBasedChunkGenerator.buildTerrain ohne Carver): Dichte,
 * Aquifer (doFill) und MaterialSystem.buildSurface, bitgleich zu Vanilla. Einmal je Generator
 * aufgebaut (Plan, Tabellen, Pipelines, Puffer fuer {@code capacity} Chunks); {@link #run} rechnet
 * einen Stapel. Biome kommen als Fenster (6 x 6 Quarts x Hoehe, x/z -1..4) vom Aufrufer, wie
 * Vanillas BiomeManager sie aus der Region liest. Nicht threadsicher (ein GPU-Thread).
 */
public final class ExactTerrainPipeline implements simon.pyridium.worldgen.full.TerrainSource {
    /** Binaerdateien aus dem Mod-Jar: PTX (build/cuda, Gradle-Task compileCuda) unter assets/pyridium/shaders/ptx. */
    public static final GpuCompute.BinarySource JAR = name -> {
        try (InputStream in = ExactTerrainPipeline.class.getResourceAsStream("/assets/pyridium/shaders/ptx/" + name)) {
            if (in == null) throw new IOException("Kernel fehlt im Jar: " + name);
            return in.readAllBytes();
        }
    };

    public final int minY, height, capacity, qh;
    public final ExactPlan plan;
    public final ExactBiomes biomes;
    private final Map<ResourceKey<Biome>, Integer> biomeByKey = new HashMap<>();
    private final GpuCompute vk;
    private final int cells, stateWords;
    private final long[] bChunk, bWin, bSurfIdx, bSurfPos, bReadback;
    private final long[] bState;
    /** Beardifier je Chunk (Binding 10 der Aufgaben-Shader): Kopf capacity*4, danach Daten. */
    private final long[] bBeard;
    private final int beardWords;
    private int beardFill;
    /** Punktprogramm liest den Beardifier: Chunks mit Strukturen dann nicht exakt rechenbar. */
    public final boolean pointsUseBeardifier;
    private final GpuCompute.Kernel coords, taskPipe, taskPt, aqPipe, sfPipe;
    private final List<GpuCompute.Kernel> groupPipes;
    private final simon.pyridium.worldgen.gen.CarverGpu carver;
    private long[] bRect;
    /** -Dpyridium.sfProfile=true: clock64 counters of the surface rule pass (rules, biome lookups, rule calls, whole column). */
    public static final boolean SF_PROFILE = Boolean.getBoolean("pyridium.sfProfile");
    private long[] bSfProf, rbSfProf;

    /** Copy of the surface profile counters (add to a run's downloads), null without profiling. */
    public long[] sfProfileCopy() {
        return SF_PROFILE ? new long[]{bSfProf[0], rbSfProf[0], 32} : null;
    }

    public String sfProfileReport() {
        if (!SF_PROFILE) return "";
        var m = mem(rbSfProf[1], 32);
        long rules = m.get(java.lang.foreign.ValueLayout.JAVA_LONG, 0), bio = m.get(java.lang.foreign.ValueLayout.JAVA_LONG, 8),
                calls = m.get(java.lang.foreign.ValueLayout.JAVA_LONG, 16), col = m.get(java.lang.foreign.ValueLayout.JAVA_LONG, 24);
        return String.format("Surface-Profil: Spalte %.0f Mcyc, Regeln %.0f Mcyc (%.1f %%), davon Biom %.0f Mcyc, %d Regelaufrufe (%.0f cyc/Aufruf)",
                col / 1e6, rules / 1e6, 100.0 * rules / Math.max(1, col), bio / 1e6, calls, (double) rules / Math.max(1, calls));
    }
    private GpuCompute.Kernel fillKernel;
    private final List<GpuCompute.Kernel> pipes = new ArrayList<>();
    /** GPU-Wandzeit des letzten Stapels (ms). */
    public double lastMs;

    /** Warum der Generator nicht unterstuetzt wird (leer = ok); vor {@link #create} pruefbar. */
    public record Model(ExactPlan plan, ExactAquifer aquifer, ExactBiomes biomes, ExactMaterials materials, List<String> unsupported) {
    }

    /** Plan und Tabellen (nur CPU); unsupported leer, wenn die GPU exakt rechnen kann. */
    public static Model model(RandomState rs, NoiseGeneratorSettings settings, BiomeSource biomeSource, WorldGenerationContext genCtx,
                              int minY, int height) {
        var router = settings.noiseRouter();
        List<OreVeinRule> ores = ExactMaterials.oreVeins(settings.materialRule().value());
        List<DensitySampler> roots = new ArrayList<>();
        List<ExactPlan.Vol> vols = new ArrayList<>();
        roots.add(rs.getSampler(router.finalDensity()));
        vols.add(ExactPlan.chunkVol(minY, height));
        roots.add(rs.getSampler(rs.surfaceSystem().preliminarySurfaceFunction()));
        vols.add(new ExactPlan.Vol(16, 1, 16, 0, 0, 0, 1, 1, 1, 0));
        for (OreVeinRule o : ores) {
            roots.add(rs.getSampler(o.density()));
            vols.add(ExactPlan.chunkVol(minY, height));
            roots.add(rs.getSampler(o.richness()));
            vols.add(ExactPlan.chunkVol(minY, height));
        }
        ExactPlan plan = ExactPlan.forRoots(roots, vols, false);
        ExactAquifer aq = new ExactAquifer(rs, settings, plan.points, minY, height);
        ExactBiomes eb = new ExactBiomes(biomeSource);
        ExactMaterials mats = new ExactMaterials(rs, settings, genCtx, eb, plan, plan.points);
        mats.prepareSimplex();
        mats.preliminarySurfaceTask = plan.tasks.get(plan.roots.getInt(1)).offset;
        for (int k = 0; k < ores.size(); k++)
            mats.setOreTasks(k, plan.tasks.get(plan.roots.getInt(2 + 2 * k)).offset, plan.tasks.get(plan.roots.getInt(3 + 2 * k)).offset);
        List<String> unsup = new ArrayList<>();
        unsup.addAll(plan.unsupported);
        unsup.addAll(plan.points.unsupported);
        unsup.addAll(aq.unsupported);
        unsup.addAll(eb.unsupported);
        unsup.addAll(mats.unsupported);
        if (plan.points.regCount > 384) unsup.add("Punktprogramm braucht " + plan.points.regCount + " Register");
        return new Model(plan, aq, eb, mats, unsup);
    }

    /**
     * Baut Puffer und Kernel. codegen: grosse Gruppen per NVRTC spezialisieren (fehlt NVRTC,
     * rechnet der Interpreter).
     */
    public ExactTerrainPipeline(GpuCompute vk, Model m, int minY, int height, int maxY, long seed, int capacity, GpuCompute.BinarySource spv,
                                boolean codegen) throws Exception {
        this(vk, m, minY, height, maxY, seed, capacity, spv, codegen, null);
    }

    /** carver != null: the exact carving masks (simon.pyridium.worldgen.gen.CarverGpu) are applied after the surface (aquifer pass 4). */
    public ExactTerrainPipeline(GpuCompute vk, Model m, int minY, int height, int maxY, long seed, int capacity, GpuCompute.BinarySource spv,
                                boolean codegen, simon.pyridium.worldgen.gen.CarverGpu carver) throws Exception {
        this.carver = carver;
        if (!m.unsupported().isEmpty()) throw new IllegalArgumentException("nicht unterstuetzt: " + m.unsupported());
        this.vk = vk;
        this.minY = minY;
        this.height = height;
        this.capacity = capacity;
        this.qh = height >> 2;
        this.plan = m.plan();
        this.biomes = m.biomes();
        for (int i = 0; i < biomes.biomes.size(); i++) {
            int idx = i;
            biomes.biomes.get(i).unwrapKey().ifPresent(k -> biomeByKey.put(k, idx));
        }
        if (Boolean.getBoolean("pyridium.planDump")) {
            var log = org.slf4j.LoggerFactory.getLogger("pyridium/plan");
            for (int[] g : plan.groups) {
                StringBuilder b = new StringBuilder();
                java.util.Map<String, Integer> ops = new java.util.TreeMap<>();
                for (int k = 0; k < g[1]; k++) ops.merge(plan.tasks.get(g[0] + k).what.replaceAll("[0-9.,-]+", "#"), 1, Integer::sum);
                ops.forEach((w, n) -> b.append(' ').append(n).append('x').append(w));
                log.info("Gruppe {}x{} n={}:{}", g[0], g[1], plan.groupSize(g), b);
            }
        }
        cells = ExactAquifer.cells(minY, height);
        stateWords = ExactAquifer.stateWords(minY, height);
        int[] tasks = plan.encodeTasks(); // setzt Stapel-Offsets (vor Materialien)
        long blocks = 256L * height;
        long[] bTask = vk.upload(tasks), bParam = vk.upload(plan.params.toIntArray());
        long[] bLayer = vk.upload(plan.encodeLayers()), bStack = vk.upload(plan.encodeStacks());
        long[] bSeg = vk.upload(plan.encodeSegs());
        bChunk = vk.buffer(capacity * 8L);
        long[] bCoord = vk.deviceBuffer((long) capacity * Math.max(1, plan.coordEntries) * 12L);
        long[] bScratch = vk.deviceBuffer((long) capacity * plan.scratchFloats * 4L);
        long[] bCode = vk.upload(plan.points.encodeCode()), bPParam = vk.upload(plan.points.params.toIntArray());
        int[] aqp = java.util.Arrays.copyOf(m.aquifer().encode(), 24);
        aqp[16] = net.minecraft.world.level.block.Block.BLOCK_STATE_REGISTRY.getId(net.minecraft.world.level.block.Blocks.AIR.defaultBlockState());
        aqp[17] = net.minecraft.world.level.block.Block.BLOCK_STATE_REGISTRY.getId(net.minecraft.world.level.block.Blocks.WATER.defaultBlockState());
        aqp[18] = net.minecraft.world.level.block.Block.BLOCK_STATE_REGISTRY.getId(net.minecraft.world.level.block.Blocks.LAVA.defaultBlockState());
        aqp[14] = plan.tasks.get(plan.root).offset;
        aqp[15] = stateWords;
        long[] bAq = vk.upload(aqp), bAqState = vk.deviceBuffer((long) capacity * stateWords * 4L);
        long[] bSubst = vk.deviceBuffer(capacity * blocks * 4L);
        bSurfIdx = vk.buffer(capacity * 35L * 4L);
        bSurfPos = vk.buffer(capacity * 35L * 8L);
        long[] bSurfVal = vk.deviceBuffer(capacity * 35L * 16L * 4L);
        long[] bSf = vk.upload(m.materials().encode(minY, height, maxY, seed));
        bWin = vk.buffer((long) capacity * 36 * qh * 4L);
        bState = vk.deviceBuffer(capacity * blocks * 4L);
        long[] bStateTmp = vk.deviceBuffer(capacity * blocks * 4L);
        long[] bCol = vk.deviceBuffer(capacity * 256L * 4 * 4L);
        bReadback = vk.readbackBuffer(capacity * blocks * 4L);
        beardWords = capacity * 4 + capacity * 2048;
        bBeard = vk.buffer(beardWords * 4L);
        beardFill = capacity * 4;
        pointsUseBeardifier = plan.points.usesBeardifier;

        coords = pipe(spv, "wg_exact_coords", 10, 64);
        taskPipe = pipe(spv, "wg_exact_task", 11, 128);
        taskPt = pipe(spv, "wg_exact_task_pt", 11, 128);
        aqPipe = pipe(spv, "wg_exact_aquifer", 21, 64);
        fillKernel = pipe(spv, "wg_grid_fill", 1, 256);
        fillKernel.bind(bChunk);
        bRect = vk.buffer(64);
        sfPipe = pipe(spv, "wg_exact_surface", 17, 64);
        long[][] base = {bTask, bParam, bLayer, bStack, bSeg, bChunk, bCoord, bScratch, bCode, bPParam, bBeard};
        coords.bind(java.util.Arrays.copyOf(base, 10));
        taskPipe.bind(base);
        taskPt.bind(base);
        aqPipe.bind(bTask, bParam, bLayer, bStack, bSeg, bChunk, bCoord, bScratch, bCode, bPParam, bAq, bAqState, bSubst,
                bSurfIdx, bSurfVal, bSurfPos, carver != null ? carver.maskBuffer() : bAq, bState, carver != null ? carver.flagsBuffer() : bAq,
                bAq, bRect);
        if (SF_PROFILE) {
            bSfProf = vk.deviceBuffer(64);
            rbSfProf = vk.readbackBuffer(64);
        }
        sfPipe.bind(bTask, bParam, bLayer, bStack, bSeg, bChunk, bCoord, bScratch, bCode, bPParam, bSf, bSubst, bWin, bState,
                bStateTmp, bCol, SF_PROFILE ? bSfProf : new long[]{0, 0, 0});
        groupPipes = codegen ? vk.groupKernels(plan, Boolean.parseBoolean(System.getProperty("pyridium.codegenAll", "true")), 11)
                : new ArrayList<>(java.util.Collections.nCopies(plan.groups.size(), null));
        for (GpuCompute.Kernel p : groupPipes) {
            if (p != null) {
                p.bind(base);
                pipes.add(p);
            }
        }
    }

    private GpuCompute.Kernel pipe(GpuCompute.BinarySource spv, String name, int bindings, int block) throws Exception {
        GpuCompute.Kernel p = vk.kernel(spv, name, bindings, block);
        pipes.add(p);
        return p;
    }

    /** Biom-Index fuer Fenster (-1: unbekannt, Stapel dann nicht exakt rechenbar). */
    public int biomeIndex(Holder<Biome> b) {
        int i = biomes.indexOf(b);
        if (i >= 0) return i;
        Integer k = b.unwrapKey().map(biomeByKey::get).orElse(null);
        return k == null ? -1 : k;
    }

    /** Fenster-Index eines Quarts: x/z 0..5 (= Quart -1..4 relativ zum Chunk), y 0..qh-1. */
    public int windowIndex(int chunk, int ix, int y, int iz) {
        return chunk * 36 * qh + y + (ix + iz * 6) * qh;
    }

    /** Beardifier-Puffer (Kopf 4 ints je Chunk, danach {@link #beardSlotWords} ints je Chunk ab {@link #beardBodyBase}); die GPU-Strukturstufe befuellt ihn (FullStructures). */
    public long[] beardBuffer() {
        return bBeard;
    }

    public int beardBodyBase() {
        return capacity * 4;
    }

    public static final int beardSlotWords = 2048;

    /** Vor dem Befuellen eines Stapels: Beardifier-Daten aller Chunks leeren. */
    public void clearBeard() {
        mem(bBeard[1], capacity * 16L).fill((byte) 0);
        beardFill = capacity * 4;
    }

    /**
     * Beardifier-Daten (ExactBeard.encode) fuer Chunk c des naechsten Stapels; false, wenn der
     * Puffer voll ist (Chunk dann ueber Vanilla).
     */
    public boolean setBeard(int c, int @org.jspecify.annotations.Nullable [] data) {
        long head = bBeard[1] + c * 16L;
        if (data == null) {
            putInt(head + 12, 0);
            return true;
        }
        int body = data.length - 2; // ohne die beiden Zaehler
        if (beardFill + body > beardWords) return false;
        long at = bBeard[1] + beardFill * 4L;
        for (int i = 0; i < 6; i++) putInt(at + i * 4L, data[i]);
        for (int i = 8; i < data.length; i++) putInt(at + (i - 2) * 4L, data[i]);
        putInt(head, beardFill);
        putInt(head + 4, data[6]);
        putInt(head + 8, data[7]);
        putInt(head + 12, 1);
        beardFill += body;
        return true;
    }

    /** Fenster-Puffer (n * 36 * qh Biom-Indizes) zum Befuellen vor {@link #run}. */
    public IntBuffer windows() {
        return ints(bWin[1], capacity * 36 * qh);
    }

    /**
     * Rechnet n Chunks (Blockminima in chunkXZ, Fenster vorher in {@link #windows()}); danach liefert
     * {@link #state} die Zustands-IDs (Bit 31: Post-Processing aus doFill, Bit 30: aus MaterialSystem).
     */
    public void run(int n, int[] chunkXZ) {
        List<GpuCompute.Dispatch> list = prepare(n, chunkXZ);
        long bytes = (long) n * 256 * height * 4;
        lastList = list;
        lastMs = vk.run(list, List.<long[]>of(new long[]{bState[0], bReadback[0], bytes}));
    }

    /**
     * Pyridium (Vollchunk-Pfad): schreibt die Host-Eingaben fuer n Chunks und liefert die Dispatches, ohne zu
     * rechnen. Das Fenster-Puffer-Binding {@link #windowBuffer()} kann auch vom Geraet befuellt werden
     * (dann vor diesen Dispatches); das Ergebnis liegt danach in {@link #stateBuffer()}.
     */
    public List<GpuCompute.Dispatch> prepare(int n, int[] chunkXZ) {
        if (n <= 0 || n > capacity) throw new IllegalArgumentException("Stapel " + n + " / " + capacity);
        ints(bRect[1], 16).put(9, 0);                       // legacy mode: CPU surface tables (partial-GPU server path)
        ints(bChunk[1], n * 2).put(0, chunkXZ, 0, n * 2);
        ExactAquifer.SurfTable st = ExactAquifer.surfaceTable(chunkXZ, n);
        ints(bSurfIdx[1], n * 35).put(0, st.idx(), 0, n * 35);
        ints(bSurfPos[1], st.count() * 2).put(0, st.pos(), 0, st.count() * 2);
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        int[] push = {0, n, plan.scratchFloats, plan.coordEntries, plan.coordSegs.size(), 0, 0, 0};
        if (plan.coordEntries > 0) list.add(new GpuCompute.Dispatch(coords, push.clone(), (plan.coordEntries + 63) / 64, n));
        GpuCompute.addGroups(list, plan, groupPipes, taskPipe, taskPt, push, n);
        int[] a0 = push.clone();
        a0[0] = 0;
        a0[7] = st.count();
        list.add(new GpuCompute.Dispatch(aqPipe, a0, (st.count() * 16 + 63) / 64, 1));
        int[] a1 = push.clone();
        a1[0] = 1;
        list.add(new GpuCompute.Dispatch(aqPipe, a1, (cells + 64) / 64, n));
        int[] a2 = push.clone();
        a2[0] = 2;
        list.add(new GpuCompute.Dispatch(aqPipe, a2, (256 * height + 63) / 64, n));
        for (int pass : new int[]{2, 0, 1, 3}) {
            int[] p = push.clone();
            p[0] = pass;
            list.add(new GpuCompute.Dispatch(sfPipe, p, 4, n));
        }
        if (carver != null) {
            int[] a4 = push.clone();
            a4[0] = 4;
            list.add(new GpuCompute.Dispatch(aqPipe, a4, 4, n));
        }
        lastList = list;
        return list;
    }

    /**
     * Grid mode (nothing is computed on the CPU): the batch is the chunk rectangle (rx0, rz0, sw x sd); chunk minima and the
     * surface-level block grid come from index arithmetic on the GPU. (tx0, tz0, tw) = tile origin/width for the carving masks.
     */
    public List<GpuCompute.Dispatch> prepareRect(int rx0, int rz0, int sw, int sd, int tx0, int tz0, int tw) {
        int n = sw * sd;
        if (n <= 0 || n > capacity) throw new IllegalArgumentException("Rechteck " + n + " / " + capacity);
        IntBuffer r = ints(bRect[1], 16);
        r.put(0, rx0 - 4).put(1, rz0 - 2).put(2, sw + 6).put(3, rx0).put(4, rz0).put(5, sw).put(6, tx0).put(7, tz0).put(8, tw).put(9, 1);
        int nu = (sw + 6) * (sd + 4);
        List<GpuCompute.Dispatch> list = new ArrayList<>();
        list.add(new GpuCompute.Dispatch(fillKernel, new int[]{n, sw, rx0, rz0, 0, 0, 0, 0}, (n + 255) / 256, 1));
        int[] push = {0, n, plan.scratchFloats, plan.coordEntries, plan.coordSegs.size(), 0, 0, 0};
        if (plan.coordEntries > 0) list.add(new GpuCompute.Dispatch(coords, push.clone(), (plan.coordEntries + 63) / 64, n));
        GpuCompute.addGroups(list, plan, groupPipes, taskPipe, taskPt, push, n);
        int[] a0 = push.clone();
        a0[0] = 0;
        a0[7] = nu;
        list.add(new GpuCompute.Dispatch(aqPipe, a0, (nu * 16 + 63) / 64, 1));
        int[] a1 = push.clone();
        a1[0] = 1;
        list.add(new GpuCompute.Dispatch(aqPipe, a1, (cells + 64) / 64, n));
        int[] a2 = push.clone();
        a2[0] = 2;
        list.add(new GpuCompute.Dispatch(aqPipe, a2, (256 * height + 63) / 64, n));
        for (int pass : new int[]{2, 0, 1, 3}) {
            int[] p = push.clone();
            p[0] = pass;
            list.add(new GpuCompute.Dispatch(sfPipe, p, 4, n));
        }
        if (carver != null) {
            int[] a4 = push.clone();
            a4[0] = 4;
            list.add(new GpuCompute.Dispatch(aqPipe, a4, 4, n));
        }
        lastList = list;
        return list;
    }

    @Override
    public int minY() {
        return minY;
    }

    @Override
    public int height() {
        return height;
    }

    @Override
    public int qh() {
        return qh;
    }

    /** Geraetepuffer mit den Zustands-IDs aller Chunks des Stapels (Index (c * height + yi) * 256 + z + x * 16). */
    public long[] stateBuffer() {
        return bState;
    }

    /** Chunk-Minima (x, z je Chunk, host-beschreibbar, von {@link #prepare} befuellt). */
    public long[] chunkBuffer() {
        return bChunk;
    }

    /** Biomfenster (host-beschreibbar, wird je Lauf hochgeladen; das Geraet darf es danach ueberschreiben). */
    public long[] windowBuffer() {
        return bWin;
    }

    private List<GpuCompute.Dispatch> lastList = List.of();

    /** Diagnose: letzten Stapel erneut mit Zeitstempeln je Dispatch (ms) und Namen. */
    public List<String> profileLast() {
        double[] t = vk.runTimed(lastList);
        List<String> out = new ArrayList<>();
        int groups = plan.groups.size(), gi = 0;
        for (int i = 0; i < t.length; i++) {
            GpuCompute.Dispatch d = lastList.get(i);
            String name;
            if (d.kernel() == coords) name = "coords";
            else if (d.kernel() == aqPipe) name = "aquifer" + d.push()[0];
            else if (d.kernel() == sfPipe) name = "surface" + d.push()[0];
            else if (gi >= groups || (carver != null && (i == 0 || i == 1) && gi == 0)) name = i == 0 ? "carve-mask-clear" : "carve-sim";
            else {
                int[] g = plan.groups.get(Math.min(gi++, groups - 1));
                name = "grp#" + g[0] + "x" + g[1] + " n=" + plan.groupSize(g) + (groupPipes.get(gi - 1) != null ? " (codegen)" : "");
            }
            out.add(String.format("%8.3f ms  %s", t[i], name));
        }
        return out;
    }

    /** Ergebnis des letzten Stapels: Zustands-ID von Block (x, minY + yi, z) in Chunk c (Bits 30/31 = Post-Processing-Marken). */
    public int state(int c, int yi, int x, int z) {
        return mem(bReadback[1] + (((long) c * height + yi) * 256 + z + x * 16) * 4, 4).get(ValueLayout.JAVA_INT, 0);
    }

    /** Kopie des Ergebnisses von Chunk c (height * 256 Werte, Index yi * 256 + z + x * 16). */
    public int[] copyChunk(int c) {
        int[] out = new int[height * 256];
        ints(bReadback[1] + (long) c * height * 256 * 4, out.length).get(out);
        return out;
    }

    /** Schicht yi von Chunk c: 256 Werte, Index z + x * 16. */
    public IntBuffer layer(int c, int yi) {
        return ints(bReadback[1] + ((long) c * height + yi) * 256 * 4, 256);
    }

    // Host-Speicher der Puffer (gepinnt, Adresse aus GpuCompute) ueber FFM statt LWJGL-MemoryUtil:
    // auf dem dedizierten Server gibt es kein LWJGL.
    public static MemorySegment mem(long address, long bytes) {
        return MemorySegment.ofAddress(address).reinterpret(bytes);
    }

    public static IntBuffer ints(long address, int count) {
        return mem(address, count * 4L).asByteBuffer().order(ByteOrder.nativeOrder()).asIntBuffer();
    }

    private static void putInt(long address, int value) {
        mem(address, 4).set(ValueLayout.JAVA_INT, 0, value);
    }

    @Override
    public void close() {
        for (GpuCompute.Kernel p : pipes) p.close();
        pipes.clear();
    }
}
