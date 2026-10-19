package simon.pyridium.worldgen.full;

import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import net.minecraft.core.BlockPos;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Measurement tool for GPU-vs-Vanilla fidelity (-Dpyridium.cmpDump=file, -Dpyridium.cmpAt=cx,cz, -Dpyridium.cmpR=r).
 * Generates the FULL chunks of the square and writes every block state id (y, z, x order, 16-bit) so that two runs
 * (GPU on / -Dpyridium.gpuWorldgen=false) can be diffed by tools/cmp_chunks.py. The state-id to name table goes to
 * the same file name + ".names". The server halts afterwards.
 */
public final class ChunkCompare {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/cmp");

    private ChunkCompare() {
    }

    public static void serverStarted(MinecraftServer server) {
        String file = System.getProperty("pyridium.cmpDump");
        if (file == null) return;
        String[] at = System.getProperty("pyridium.cmpAt", "0,0").split(",");
        int cx = Integer.parseInt(at[0].trim()), cz = Integer.parseInt(at[1].trim());
        int r = Integer.getInteger("pyridium.cmpR", 8);
        ChunkStatus status = switch (System.getProperty("pyridium.cmpStatus", "FULL")) {
            case "TERRAIN" -> ChunkStatus.TERRAIN;
            case "FEATURES" -> ChunkStatus.FEATURES;
            default -> ChunkStatus.FULL;
        };
        ServerLevel level = server.overworld();
        Thread.ofPlatform().name("pyridium-cmp").start(() -> {
            try {
                List<ChunkPos> pos = new ArrayList<>();
                for (int dz = -r; dz <= r; dz++) for (int dx = -r; dx <= r; dx++) pos.add(new ChunkPos(cx + dx, cz + dz));
                int lvl = net.minecraft.server.level.ChunkLevel.byStatus(status);
                server.submit(() -> {
                    for (var p : pos)
                        level.getChunkSource().addTicket(new net.minecraft.server.level.Ticket(net.minecraft.server.level.TicketType.FORCED, lvl), p);
                }).join();
                long t0 = System.nanoTime();
                List<CompletableFuture<?>> fs = new ArrayList<>();
                for (var p : pos) fs.add(level.getChunkSource().getChunkFuture(p.x(), p.z(), status, true));
                CompletableFuture.allOf(fs.toArray(CompletableFuture[]::new)).join();
                double s = (System.nanoTime() - t0) / 1e9;
                LOG.info("cmp: {} chunks in {} s = {} chunks/s", pos.size(), String.format("%.2f", s), String.format("%.1f", pos.size() / s));
                server.submit(() -> write(level, pos, cx, cz, r, Path.of(file), status)).join();
            } catch (Throwable t) {
                LOG.error("cmp failed", t);
            } finally {
                server.halt(false);
                System.exit(0);
            }
        });
    }

    private static void write(ServerLevel level, List<ChunkPos> pos, int cx, int cz, int r, Path file, ChunkStatus status) {
        try {
            int minY = level.getMinY(), h = level.getHeight();
            try (var out = new DataOutputStream(new java.io.BufferedOutputStream(Files.newOutputStream(file), 1 << 20))) {
                out.writeInt(0x50434d50);
                out.writeInt(cx); out.writeInt(cz); out.writeInt(r); out.writeInt(minY); out.writeInt(h);
                BlockPos.MutableBlockPos m = new BlockPos.MutableBlockPos();
                for (ChunkPos p : pos) {
                    ChunkAccess ch = level.getChunk(p.x(), p.z(), status, false);
                    for (int y = 0; y < h; y++)
                        for (int z = 0; z < 16; z++)
                            for (int x = 0; x < 16; x++) {
                                BlockState st = ch == null ? null : ch.getBlockState(m.set(p.getMinBlockX() + x, minY + y, p.getMinBlockZ() + z));
                                out.writeShort(st == null ? 0xFFFF : Block.BLOCK_STATE_REGISTRY.getId(st));
                            }
                }
            }
            StringBuilder names = new StringBuilder();
            for (BlockState st : Block.BLOCK_STATE_REGISTRY) names.append(Block.BLOCK_STATE_REGISTRY.getId(st)).append(' ').append(st).append('\n');
            Files.writeString(Path.of(file + ".names"), names);
            LOG.info("cmp: written {}", file);
        } catch (IOException e) {
            LOG.error("cmp write failed", e);
        }
    }
}
