package simon.pyridium.worldgen.gen;

import java.util.ArrayList;
import java.util.List;
import net.minecraft.core.Holder;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.util.RandomSource;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.chunk.CarverOutput;
import net.minecraft.world.level.levelgen.LegacyRandomSource;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.WorldgenRandom;
import net.minecraft.world.level.levelgen.carver.WorldCarver;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.CudaCompute;
import simon.pyridium.worldgen.exact.ExactTerrainPipeline;
import simon.pyridium.worldgen.full.FullTables;

/**
 * Oracle test (-Dpyridium.carverCheck=N): for N source chunks, runs Vanilla's own carvers (Java) into per-target-chunk masks
 * and the GPU simulation for the same source, and compares the masks bit by bit.
 */
public final class CarverCheck {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/carver-check");

    private CarverCheck() {
    }

    public static void serverStarted(MinecraftServer server) {
        int n = Integer.getInteger("pyridium.carverCheck", 0);
        if (n <= 0 && System.getProperty("pyridium.carverCheckAt") == null) return;
        Thread.ofPlatform().start(() -> {
            try {
                run(server, n);
            } catch (Throwable t) {
                LOG.error("carver check failed", t);
            } finally {
                server.halt(false);
                System.exit(0);
            }
        });
    }

    private static final class Rec implements CarverOutput {
        final boolean[] bits = new boolean[256 * 384];
        final int minY, maxY;

        Rec(int minY, int maxY) {
            this.minY = minY;
            this.maxY = maxY;
        }

        @Override
        public void carve(int x, int y, int z) {
            bits[((x << 4) + z) * 384 + (y + 64)] = true;
        }

        @Override
        public int minY() {
            return minY;
        }

        @Override
        public int maxY() {
            return maxY;
        }
    }

    private static void run(MinecraftServer server, int n) throws Exception {
        ServerLevel level = server.overworld();
        var gen = (NoiseBasedChunkGenerator) level.getChunkSource().getGenerator();
        var rs = level.getChunkSource().randomState();
        int minY = -64, height = 384;
        var ctx = new WorldGenerationContext(gen, level);
        CudaCompute vk = CudaCompute.create();
        CarverGpu g = new CarverGpu(vk, rs, gen.getBiomeSource(), ctx, rs.seed(), minY, height, 64, FullTables.buildFlags(), ExactTerrainPipeline.JAR);
        var resolver = gen.getBiomeSource().createUncachedResolver(rs);
        String at = System.getProperty("pyridium.carverCheckAt");
        if (at != null) {
            String[] a = at.split(",");
            int bx = Integer.parseInt(a[0].trim()), bz = Integer.parseInt(a[1].trim());
            int[] xz = new int[128];
            for (int i = 0; i < 64; i++) {
                xz[i * 2] = bx + i % 8;
                xz[i * 2 + 1] = bz + i / 8;
            }
            int[][] gpu = g.debugBatch(xz);
            String dump = System.getProperty("pyridium.carverDump");
            if (dump != null) try (var o = new java.io.DataOutputStream(new java.io.BufferedOutputStream(java.nio.file.Files.newOutputStream(java.nio.file.Path.of(dump))))) {
                for (int[] m : gpu) for (int w : m) o.writeInt(w);
            }
            long bits = 0, bad = 0;
            for (int i = 0; i < 64; i++) {
                Rec rec = new Rec(minY + 1, minY + height - 1 - 7);
                ChunkPos tp = new ChunkPos(xz[i * 2], xz[i * 2 + 1]);
                WorldgenRandom random = new WorldgenRandom(new LegacyRandomSource(0L));
                for (int dz = -8; dz <= 8; dz++)
                    for (int dx = -8; dx <= 8; dx++) {
                        int sx = tp.x() + dx, sz = tp.z() + dz;
                        Holder<Biome> b = resolver.getNoiseBiome(sx * 4, 0, sz * 4);
                        int k = 0;
                        for (Holder<WorldCarver> h : b.value().getGenerationSettings().getCarvers()) {
                            random.setLargeFeatureSeed(rs.seed() + k, sx, sz);
                            if (h.value().isStartChunk(random)) h.value().carve(ctx, random, tp, new ChunkPos(sx, sz), rec);
                            k++;
                        }
                    }
                long cb = 0, cbad = 0;
                for (int col = 0; col < 256; col++)
                    for (int y = 0; y < 384; y++) {
                        boolean v = rec.bits[col * 384 + y];
                        boolean w = ((gpu[i][col * 12 + (y >> 5)] >>> (y & 31)) & 1) != 0;
                        if (v) cb++;
                        if (v != w) cbad++;
                    }
                bits += cb;
                bad += cbad;
                if (cbad > 0) LOG.info("batch chunk ({},{}): vanilla bits {} mismatches {}", tp.x(), tp.z(), cb, cbad);
            }
            LOG.info("batch check at {},{}: {} vanilla bits, {} mismatches", bx, bz, bits, bad);
            return;
        }
        java.util.Random pick = new java.util.Random(12345);
        long totalBad = 0, totalBits = 0;
        int badSources = 0;
        for (int iter = 0; iter < n; iter++) {
            int sx = pick.nextInt(2000) - 1000, sz = pick.nextInt(2000) - 1000;
            Holder<Biome> b = resolver.getNoiseBiome(sx * 4, 0, sz * 4);
            List<Holder<WorldCarver>> carvers = new ArrayList<>();
            b.value().getGenerationSettings().getCarvers().forEach(carvers::add);
            // targets: the 17x17 window in 5 runs of <= 64 chunks
            List<int[]> targets = new ArrayList<>();
            for (int dz = -8; dz <= 8; dz++) for (int dx = -8; dx <= 8; dx++) targets.add(new int[]{sx + dx, sz + dz});
            long bad = 0, bits = 0;
            for (int off = 0; off < targets.size(); off += 64) {
                int m = Math.min(64, targets.size() - off);
                int[] xz = new int[m * 2];
                for (int i = 0; i < m; i++) {
                    xz[i * 2] = targets.get(off + i)[0];
                    xz[i * 2 + 1] = targets.get(off + i)[1];
                }
                int[][] gpu = g.debugRun(xz, sx, sz);
                for (int i = 0; i < m; i++) {
                    // vanilla for target chunk i
                    Rec rec = new Rec(minY + 1, minY + height - 1 - 7);
                    ChunkPos tp = new ChunkPos(xz[i * 2], xz[i * 2 + 1]);
                    WorldgenRandom random = new WorldgenRandom(new LegacyRandomSource(0L));
                    for (int k = 0; k < carvers.size(); k++) {
                        WorldCarver c = carvers.get(k).value();
                        random.setLargeFeatureSeed(rs.seed() + k, sx, sz);
                        if (c.isStartChunk(random)) c.carve(ctx, random, tp, new ChunkPos(sx, sz), rec);
                    }
                    for (int col = 0; col < 256; col++)
                        for (int y = 0; y < 384; y++) {
                            boolean v = rec.bits[col * 384 + y];
                            boolean w = ((gpu[i][col * 12 + (y >> 5)] >>> (y & 31)) & 1) != 0;
                            if (v) bits++;
                            if (v != w) bad++;
                        }
                }
            }
            totalBad += bad;
            totalBits += bits;
            if (bad > 0) {
                badSources++;
                LOG.info("source ({},{}) biome {} carvers {}: vanilla bits {} mismatches {}", sx, sz, b.getRegisteredName(), carvers.size(), bits, bad);
            }
        }
        LOG.info("carver check: {} sources, {} vanilla bits, {} mismatching bits, {} sources with mismatch", n, totalBits, totalBad, badSources);
    }
}
