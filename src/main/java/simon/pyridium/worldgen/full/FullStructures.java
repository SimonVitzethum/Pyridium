package simon.pyridium.worldgen.full;

import it.unimi.dsi.fastutil.longs.LongOpenHashSet;
import java.util.ArrayList;
import java.util.List;
import net.minecraft.server.MinecraftServer;
import net.minecraft.world.level.levelgen.NoiseGeneratorSettings;
import net.minecraft.world.level.levelgen.RandomState;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactBiomes;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.structures.StructureCompiler;
import simon.pyridium.worldgen.structures.StructureData;
import simon.pyridium.worldgen.structures.StructureEnv;
import simon.pyridium.worldgen.structures.StructureGpu;
import simon.pyridium.worldgen.structures.StructureTables;

/**
 * Strukturen fuer den Vollchunk-Generator (Nahwelt): dieselbe GPU-Strukturgenerierung wie im LOD ({@link StructureGpu},
 * {@link StructureEnv}), aber als echte Bloecke: die Stufe {@code wg_full_struct.cu} liest die Arena je Spalte und schreibt Zustaende
 * in den Chunk. Vor jedem Stapel erzeugt {@link #prepare} synchron die 2048-Block-Regionen (plus Reichweite), die die Chunks beruehren
 * koennen; Regionen bleiben in der Arena (Cache), laeuft sie voll, wird sie geleert und spaeter identisch neu erzeugt. Alles auf der GPU.
 */
public final class FullStructures implements AutoCloseable {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/full-gpu");
    static final int SBC = 128;     // Chunks je Regionskante (2048 Bloecke)

    public final StructureGpu sg;
    final StructureEnv env;
    final int reach;
    private final LongOpenHashSet done = new LongOpenHashSet();
    private boolean needReset;

    private FullStructures(StructureGpu sg, StructureEnv env, int reach, simon.pyridium.worldgen.exact.CudaCompute gpu) {
        this.gpuRef = gpu;
        this.sg = sg;
        this.env = env;
        this.reach = reach;
    }

    /** null, wenn nicht verfuegbar (Fehler geloggt) */
    public static FullStructures create(CudaCompute gpu, MinecraftServer server, RandomState rs, NoiseGeneratorSettings settings, ExactBiomes eb, long seed,
                                        int minY, int height, int sea) {
        if (Boolean.getBoolean("pyridium.fullNoStructures")) return null;
        try {
            List<String> ids = new ArrayList<>();
            for (var h : eb.biomes) ids.add(h.unwrapKey().map(k -> k.identifier().toString()).orElse("minecraft:plains"));
            StructureTables t = StructureCompiler.compile(StructureData.ofServer(server.getResourceManager()), ids, seed, minY, height, sea, 0);
            // Ring-Sets (Strongholds, Teile fehlen) und Sets ohne Biom der Welt abschalten
            for (int s = 0; s < t.numSets(); s++) {
                int b = s * StructureTables.SET_W;
                boolean any = false;
                {
                    int es = t.sets.getInt(b + StructureTables.SET_ENTRY_START), ec = t.sets.getInt(b + StructureTables.SET_ENTRY_COUNT);
                    for (int e = 0; e < ec && !any; e++) {
                        int sb = t.entries.getInt((es + e) * StructureTables.ENTRY_W) * StructureTables.STRUCT_W;
                        if ((t.structs.getInt(sb + StructureTables.ST_FLAGS) & 1) == 0) continue;
                        int mo = t.structs.getInt(sb + StructureTables.ST_BIOME_MASK);
                        for (int w = 0; w < t.biomeWords && mo >= 0; w++) if (t.biomeMasks.getInt(mo + w) != 0) { any = true; break; }
                    }
                }
                if (!any) {
                    t.sets.set(b + StructureTables.SET_ENTRY_COUNT, 0);
                    t.sets.set(b + StructureTables.SET_ENV_INTS, 0);
                }
            }
            // own CudaCompute (own non-blocking stream in the same context): structure regions are generated ahead, overlapping the tile work
            CudaCompute sgpu = Boolean.parseBoolean(System.getProperty("pyridium.structStream", "true")) ? CudaCompute.create() : null;
            StructureGpu sg = new StructureGpu(sgpu != null ? sgpu : gpu, t, ExactTerrainPipeline.JAR, "wg_struct_envfill", 1024, 1 << 14, 1 << 18,
                    Integer.getInteger("pyridium.structSlots", 1024), 1 << 19, Integer.getInteger("pyridium.structEnvInts", 40_000_000));
            StructureEnv env = new StructureEnv(sg, ExactTerrainPipeline.JAR, rs, settings, eb, 24L << 20);
            sg.solveRingsAsync(env);
            sg.sync();
            int reach = 0;
            for (int s = 0; s < t.numSets(); s++) {
                int b = s * StructureTables.SET_W;
                if (t.sets.getInt(b + StructureTables.SET_ENV_INTS) > 0) reach = Math.max(reach, t.sets.getInt(b + StructureTables.SET_ENV_R) + 16);
            }
            LOG.info("GPU-Vollchunk: Strukturen aktiv (Reichweite {} Bloecke)", reach);
            return new FullStructures(sg, env, reach, gpu);
        } catch (Throwable e) {
            LOG.error("GPU-Vollchunk: Strukturen nicht verfuegbar", e);
            return null;
        }
    }

    private static long key(int rx, int rz) {
        return ((long) rx << 32) ^ (rz & 0xffffffffL);
    }

    /** Region being generated ahead on the structure stream (Long.MIN_VALUE: none), see {@link #prefetch}. */
    private long pending = Long.MIN_VALUE;

    /** Waits for the region generated ahead and accounts for it (call before anything reads the arena). */
    private void finishPending() {
        if (pending == Long.MIN_VALUE) return;
        long k = pending;
        pending = Long.MIN_VALUE;
        sg.sync();
        if (env.overflow) {
            int cx0 = (int) (k >> 32) * SBC, cz0 = (int) k * SBC, h = SBC / 2;
            generateRect(cx0, cz0, h, h);
            generateRect(cx0 + h, cz0, SBC - h, h);
            generateRect(cx0, cz0 + h, h, SBC - h);
            generateRect(cx0 + h, cz0 + h, SBC - h, SBC - h);
        }
        done.add(k);
        checkArena();
    }

    /**
     * Starts generating, on the structure stream (own CudaCompute, same context), one not yet generated region the chunk rectangle
     * (cx0, cz0, w x d chunks, widened by its own size: the neighbouring tiles) will need. Call when nothing reads the arena until the next
     * {@link #prepare} (after the terrain of a tile: features and output do not read structures); the structure kernels then overlap with them.
     */
    public void prefetch(int cx0, int cz0, int w, int d) {
        try {
            finishPending();
            long span = SBC * 16L;
            int bx0 = (cx0 - w) * 16 - reach, bx1 = (cx0 + 2 * w) * 16 + reach, bz0 = (cz0 - d) * 16 - reach, bz1 = (cz0 + 2 * d) * 16 + reach;
            int cxm = cx0 + w / 2, czm = cz0 + d / 2;
            long best = Long.MIN_VALUE;
            long bestDist = Long.MAX_VALUE;
            for (int rz = (int) Math.floorDiv(bz0, span); rz <= (int) Math.floorDiv(bz1, span); rz++)
                for (int rx = (int) Math.floorDiv(bx0, span); rx <= (int) Math.floorDiv(bx1, span); rx++) {
                    long k = key(rx, rz);
                    if (done.contains(k)) continue;
                    long dx = (long) rx * SBC + SBC / 2 - cxm, dz = (long) rz * SBC + SBC / 2 - czm;
                    if (dx * dx + dz * dz < bestDist) {
                        bestDist = dx * dx + dz * dz;
                        best = k;
                    }
                }
            if (best == Long.MIN_VALUE || needReset) return;
            sg.generateAsync((int) (best >> 32) * SBC, (int) best * SBC, SBC, SBC, env);
            pending = best;
        } catch (Throwable e) {
            LOG.error("GPU-Vollchunk: Strukturregion vorausberechnen", e);
            pending = Long.MIN_VALUE;
        }
    }

    private void checkArena() {
        int[] st = sg.arenaState();
        if (st[2] != 0 || st[4] != 0 || st[0] >= sg.capStart || st[1] >= sg.capPieces) {
            LOG.warn("GPU-Vollchunk: Strukturarena voll, geleert");
            sg.reset();
            done.clear();
        } else if (st[1] > sg.capPieces * 0.8 || st[0] > sg.capStart * 0.8) {
            needReset = true;
        }
    }

    /** Regionen fuer die Chunks (Block-Minima chunkXZ, n Chunks) bereitstellen; synchron, im Stream der Pipeline */
    public void prepare(int n, int[] chunkXZ) {
        try {
            finishPending();
            LongOpenHashSet need = new LongOpenHashSet();
            long span = SBC * 16L;
            for (int c = 0; c < n; c++) {
                int rx0 = (int) Math.floorDiv(chunkXZ[c * 2] - reach, span), rx1 = (int) Math.floorDiv(chunkXZ[c * 2] + 15 + reach, span);
                int rz0 = (int) Math.floorDiv(chunkXZ[c * 2 + 1] - reach, span), rz1 = (int) Math.floorDiv(chunkXZ[c * 2 + 1] + 15 + reach, span);
                for (int rz = rz0; rz <= rz1; rz++) for (int rx = rx0; rx <= rx1; rx++) need.add(key(rx, rz));
            }
            if (needReset) {
                sg.reset();
                done.clear();
                needReset = false;
            }
            boolean any = false;
            for (long k : need) {
                if (done.contains(k)) continue;
                generateRect((int) (k >> 32) * SBC, (int) k * SBC, SBC, SBC);
                done.add(k);
                any = true;
            }
            if (any && Boolean.getBoolean("pyridium.structLog")) logStarts();
            if (any) checkArena();
        } catch (Throwable e) {
            LOG.error("GPU-Vollchunk: Strukturregionen", e);
        }
    }

    private simon.pyridium.worldgen.exact.GpuCompute.Kernel kBeard;
    private final simon.pyridium.worldgen.exact.CudaCompute gpuRef;

    /**
     * Terrain-Beardifier aus den Strukturstarts (Kernel wg_struct_beard): je Chunk des Terrain-Teilstapels die Daten im Format von
     * ExactBeard.encode in den Beard-Puffer des Terrains. Laeuft vor dem Terrain im selben Stream; die Strukturregionen stellt prepare bereit.
     */
    public java.util.function.IntFunction<simon.pyridium.worldgen.exact.GpuCompute.Dispatch> beardHook(long[] beardBuf, long[] chunkBuf, int bodyBase, int slotWords,
                                                                                                        simon.pyridium.worldgen.exact.GpuCompute.BinarySource src) {
        try {
            kBeard = gpuRef.kernel(n -> src.load("wg_struct_envfill.ptx"), "wg_struct_beard", 3, 64);
            kBeard.bind(sg.viewBuffer(), chunkBuf, beardBuf);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        return n -> new simon.pyridium.worldgen.exact.GpuCompute.Dispatch(kBeard, new int[]{n, bodyBase, slotWords, 0, 0, 0, 0, 0}, (n + 63) / 64, 1);
    }

    /** Entwicklung (-Dpyridium.structLog=true): alle Starts der Arena mit Struktur, Box und Teilezahl */
    private void logStarts() {
        StructureGpu.Result r = sg.download();
        for (int i = 0; i < r.starts; i++) {
            int[] s = r.start(i);
            LOG.info("Start {} chunk {},{} box [{},{},{} .. {},{},{}] Teile {}", sg.tables.structNames.get(s[StructureTables.SR_STRUCT]), s[StructureTables.SR_CX], s[StructureTables.SR_CZ],
                    s[StructureTables.SR_MINX], s[StructureTables.SR_MINY], s[StructureTables.SR_MINZ], s[StructureTables.SR_MAXX], s[StructureTables.SR_MAXY], s[StructureTables.SR_MAXZ], s[StructureTables.SR_PIECES]);
            String want = System.getProperty("pyridium.structLogPieces", "");
            if (!want.isEmpty() && sg.tables.structNames.get(s[StructureTables.SR_STRUCT]).contains(want) && s[StructureTables.SR_MAXX] >= -140 && s[StructureTables.SR_MINX] <= 140
                    && s[StructureTables.SR_MAXZ] >= -140 && s[StructureTables.SR_MINZ] <= 140)
                for (int j = 0; j < s[StructureTables.SR_PIECES]; j++) {
                    int[] p = r.piece(s[StructureTables.SR_PIECE0] + j);
                    int tpl = p[StructureTables.PC_TPL];
                    LOG.info("  Teil {} {} pos {},{},{} rot {} mirror {} box [{},{},{} .. {},{},{}]", j, tpl >= 0 ? sg.tables.templateNames.get(tpl) : "-", p[StructureTables.PC_X], p[StructureTables.PC_Y],
                            p[StructureTables.PC_Z], p[StructureTables.PC_ROT], p[StructureTables.PC_MIRROR], p[StructureTables.PC_MINX], p[StructureTables.PC_MINY], p[StructureTables.PC_MINZ],
                            p[StructureTables.PC_MAXX], p[StructureTables.PC_MAXY], p[StructureTables.PC_MAXZ]);
                }
        }
    }

    private int overflows;

    private void generateRect(int cx0, int cz0, int cw, int cd) {
        sg.generateAsync(cx0, cz0, cw, cd, env);
        sg.sync();
        if (env.overflow) {
            overflows++;
            if (overflows % 8 == 1) LOG.info("Strukturen: Umgebungspuffer-Ueberlauf bei {}x{} Chunks (bisher {}), teile auf", cw, cd, overflows);
            if (cw <= 4 && cd <= 4) {
                LOG.warn("GPU-Vollchunk: Umgebungspuffer der Strukturen zu klein bei {} {}", cx0, cz0);
                return;
            }
            int w1 = Math.max(1, cw / 2), d1 = Math.max(1, cd / 2);
            generateRect(cx0, cz0, w1, d1);
            generateRect(cx0 + w1, cz0, cw - w1, d1);
            generateRect(cx0, cz0 + d1, w1, cd - d1);
            generateRect(cx0 + w1, cz0 + d1, cw - w1, cd - d1);
        }
    }

    @Override
    public void close() {
        try {
            finishPending();
        } catch (Throwable ignored) {
        }
        env.close();
        sg.close();
    }
}
