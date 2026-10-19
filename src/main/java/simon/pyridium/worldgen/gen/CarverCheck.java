package simon.pyridium.worldgen.gen;

import net.minecraft.core.Holder;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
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
 * Oracle test (-Dpyridium.carverCheckAt=cx,cz): the GPU tile path (8x8 chunks from (cx,cz)) against Vanilla's own carvers (Java)
 * run for every target chunk over its 17x17 source window; carving masks are compared bit by bit.
 */
public final class CarverCheck {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/carver-check");

    private CarverCheck() {
    }

    public static void serverStarted(MinecraftServer server) {
        if (System.getProperty("pyridium.carverCheckAt") == null) return;
        Thread.ofPlatform().start(() -> {
            try {
                run(server);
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

    private static void run(MinecraftServer server) throws Exception {
        ServerLevel level = server.overworld();
        var gen = (NoiseBasedChunkGenerator) level.getChunkSource().getGenerator();
        var rs = level.getChunkSource().randomState();
        int minY = -64, height = 384;
        var ctx = new WorldGenerationContext(gen, level);
        CudaCompute vk = CudaCompute.create();
        CarverGpu g = new CarverGpu(vk, rs, gen.getBiomeSource(), gen.generatorSettings().value(), ctx, rs.seed(), minY, height, 64, FullTables.buildFlags(),
                ExactTerrainPipeline.JAR);
        var resolver = gen.getBiomeSource().createUncachedResolver(rs);
        String[] a = System.getProperty("pyridium.carverCheckAt").split(",");
        int bx = Integer.parseInt(a[0].trim()), bz = Integer.parseInt(a[1].trim());
        int[][] gpu = g.debugTile(bx, bz, 8, 8);
        long bits = 0, bad = 0;
        for (int i = 0; i < 64; i++) {
            Rec rec = new Rec(minY + 1, minY + height - 1 - 7);
            ChunkPos tp = new ChunkPos(bx + i % 8, bz + i / 8);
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
            if (cbad > 0) LOG.info("tile chunk ({},{}): vanilla bits {} mismatches {}", tp.x(), tp.z(), cb, cbad);
        }
        LOG.info("tile check at {},{}: {} vanilla bits, {} mismatches", bx, bz, bits, bad);
    }
}
