package simon.pyridgen.probe;

import java.io.PrintStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Deque;
import java.util.List;
import java.util.Set;
import java.util.TreeMap;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.fabricmc.fabric.api.event.lifecycle.v1.ServerTickEvents;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.core.SectionPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.LevelSettings;
import net.minecraft.world.level.LightLayer;
import net.minecraft.world.level.WorldDataConfiguration;
import net.minecraft.world.level.block.entity.BlockEntity;
import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.levelgen.WorldOptions;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.phys.AABB;
import simon.pyridgen.Pyridgen;

/**
 * Neue Welt, zu jedem Bauwerk springen, Blöcke, Licht, Beute und Bewohner aufschreiben. Zwei Läufe, einer mit
 * -Dpyridgen.off=true, müssen das Gleiche ergeben. Nicht im Jar.
 */
public final class Probe implements ClientModInitializer {
	private static final int R = Integer.getInteger("probe.r", 3), REST = Integer.getInteger("probe.rest", 60);
	private static final String ONLY = System.getProperty("probe.only", "");
	private record Site(String name, ServerLevel level, BlockPos at) {
	}

	private boolean asked, listed;
	private final Deque<Site> todo = new ArrayDeque<>();
	private Site now;
	private int calm, waited;
	private long since, whole;
	private PrintStream out;
	private java.io.DataOutputStream raw, glow;

	@Override
	public void onInitializeClient() {
		ClientTickEvents.END_CLIENT_TICK.register(mc -> {
			if (asked && mc.gui.screen() instanceof net.minecraft.client.gui.screens.DisconnectedScreen) {
				Pyridgen.LOGGER.error("Probe: getrennt");
				mc.stop();
			}
			if (asked || mc.level != null || mc.gui.overlay() != null || mc.gui.screen() == null) return;
			asked = true;
			mc.createWorldOpenFlows().createFreshLevel("probe", new LevelSettings("probe", GameType.SPECTATOR, LevelSettings.DifficultySettings.DEFAULT, true, WorldDataConfiguration.DEFAULT),
				new WorldOptions(Long.getLong("probe.seed", 1234), true, false), WorldPresets::createNormalWorldDimensions, mc.gui.screen());
		});
		ServerTickEvents.END_SERVER_TICK.register(s -> {
			try {
				tick(s);
			} catch (Exception e) {
				Pyridgen.LOGGER.error("Probe", e);
				Minecraft.getInstance().stop();
			}
		});
	}

	private void tick(MinecraftServer s) throws Exception {
		if (s.getPlayerList().getPlayers().isEmpty() || System.getProperty("pyridium.testCommands") != null) return; // dann nur die neue Welt
		ServerPlayer p = s.getPlayerList().getPlayers().get(0);
		if (!listed) {
			listed = true;
			out = new PrintStream(Files.newOutputStream(Path.of(System.getProperty("probe.out"))), true);
			raw = new java.io.DataOutputStream(new java.io.BufferedOutputStream(Files.newOutputStream(Path.of(System.getProperty("probe.out") + ".bin"))));
			glow = new java.io.DataOutputStream(new java.io.BufferedOutputStream(Files.newOutputStream(Path.of(System.getProperty("probe.out") + ".light"))));
			try (PrintStream w = new PrintStream(Files.newOutputStream(Path.of(System.getProperty("probe.out") + ".states")))) {
				net.minecraft.world.level.block.Block.BLOCK_STATE_REGISTRY.forEach(b -> w.println(b.toString().replace("Block{minecraft:", "").replace("}", "")));
			}
			for (String c : new String[]{"gamerule random_tick_speed 0", "gamerule spawn_mobs false", "gamerule advance_time false", "gamerule fire_spread_radius_around_player 0", "tick sprint 1000000"})
				s.getCommands().performPrefixedCommand(s.createCommandSourceStack(), c);
			for (ServerLevel l : s.getAllLevels()) {
				for (Holder.Reference<Structure> h : l.registryAccess().lookupOrThrow(Registries.STRUCTURE).listElements().toList()) {
					String n = h.key().identifier().getPath();
					if (!n.matches(ONLY.isEmpty() ? ".*" : ONLY)) continue;
					long t = System.nanoTime();
					var f = l.getChunkSource().getGenerator().findNearestMapStructure(l, HolderSet.direct(h), new BlockPos(3000, 64, -2000), 40, false);
					Pyridgen.LOGGER.info("Probe: {} {} ({} ms)", n, f == null ? "-" : f.getFirst(), (System.nanoTime() - t) / 1_000_000);
					if (f != null) todo.add(new Site(n, l, f.getFirst()));
				}
				if (("spawn_" + l.dimension().identifier().getPath()).matches(ONLY.isEmpty() ? ".*" : ONLY)) todo.add(new Site("spawn_" + l.dimension().identifier().getPath(), l, new BlockPos(0, 64, 0)));
			}
			return;
		}
		if (now == null) {
			now = todo.poll();
			if (now == null) {
				out.close();
				raw.close();
				glow.close();
				Pyridgen.LOGGER.info("Probe: fertig");
				Minecraft.getInstance().execute(() -> Minecraft.getInstance().stop());
				// Beendet sich der Server selbst, bevor der Client ihn darum bittet, wartet der ewig
				Thread t = new Thread(() -> {
					try { Thread.sleep(15000); } catch (InterruptedException e) { return; }
					Runtime.getRuntime().halt(0);
				});
				t.setDaemon(true);
				t.start();
				now = new Site("ende", s.overworld(), BlockPos.ZERO);
				waited = Integer.MIN_VALUE;
				return;
			}
			p.teleportTo(now.level, now.at.getX() + 0.5, 150, now.at.getZ() + 0.5, Set.of(), 0, 60, true);
			calm = waited = 0;
			since = System.nanoTime();
			return;
		}
		if (waited < 0) return;
		int cx = now.at.getX() >> 4, cz = now.at.getZ() >> 4;
		List<LevelChunk> chunks = new ArrayList<>();
		int bare = 0;
		for (int z = -R; z <= R; z++) for (int x = -R; x <= R; x++) {
			LevelChunk c = now.level.getChunkSource().getChunkNow(cx + x, cz + z);
			if (c == null || !now.level.isPositionEntityTicking(c.getPos().getWorldPosition())) continue;
			chunks.add(c);
			if (c.hasAttached(Pyridgen.BARE)) bare++;
		}
		boolean full = chunks.size() == (2 * R + 1) * (2 * R + 1) && bare == 0;
		if (full && calm == 0) Pyridgen.LOGGER.info("Probe: {} da nach {} ms", now.name, (System.nanoTime() - since) / 1_000_000);
		if (calm == 0) whole = System.nanoTime();
		calm = full ? calm + 1 : 0;
		waited++;
		// Ticks laufen so schnell es geht; Licht rechnet ein anderer Faden und braucht echte Zeit
		if (System.nanoTime() - since > 30_000_000_000L) out.println(now.name + " nicht fertig " + chunks.size() + " bloß " + bare);
		else if (calm < REST || System.nanoTime() - whole < 500_000_000L) return;
		dump(chunks);
		now = null;
	}

	private void dump(List<LevelChunk> chunks) throws Exception {
		ServerLevel l = now.level;
		String n = now.name;
		out.println("== " + n + " " + l.dimension().identifier().getPath() + " " + now.at.getX() + " " + now.at.getZ());
		TreeMap<String, Integer> beings = new TreeMap<>();
		int far = 0, bare = 0;
		for (int z = -8; z <= 8; z++) for (int x = -8; x <= 8; x++) {
			LevelChunk c = l.getChunkSource().getChunkNow((now.at.getX() >> 4) + x, (now.at.getZ() >> 4) + z);
			if (c == null || l.isPositionEntityTicking(c.getPos().getWorldPosition())) continue;
			far++;
			if (c.hasAttached(Pyridgen.BARE)) bare++;
		}
		Pyridgen.LOGGER.info("Probe: {} außerhalb der Simulation {} Chunks, davon ohne Inhalt {}", n, far, bare);
		for (LevelChunk c : chunks) {
			String at = n + " " + c.getPos().x() + "," + c.getPos().z() + " ";
			for (int i = 0; i < c.getSectionsCount(); i++) {
				SectionPos p = SectionPos.of(c.getPos(), c.getSectionYFromSectionIndex(i));
				int h = 0;
				if (!c.getSection(i).hasOnlyAir()) {
					raw.writeUTF(at + p.y());
					for (int k = 0; k < 4096; k++) raw.writeShort(net.minecraft.world.level.block.Block.getId(c.getSection(i).getBlockState(k & 15, k >> 8, k >> 4 & 15)));
					DataLayer sky = l.getLightEngine().getLayerListener(LightLayer.SKY).getDataLayerData(p), lit = l.getLightEngine().getLayerListener(LightLayer.BLOCK).getDataLayerData(p);
					glow.writeUTF(at + p.y());
					for (int k = 0; k < 4096; k++) glow.writeShort((sky == null ? 0 : sky.get(k & 15, k >> 8, k >> 4 & 15) << 4) | (lit == null ? 0 : lit.get(k & 15, k >> 8, k >> 4 & 15)));
				}
				for (int k = 0; k < 4096; k++) h = h * 31 + net.minecraft.world.level.block.Block.getId(c.getSection(i).getBlockState(k & 15, k >> 8, k >> 4 & 15));
				if (c.getSection(i).hasOnlyAir()) continue;
				out.println(at + "S" + p.y() + " " + Integer.toHexString(h) + " himmel " + light(l, LightLayer.SKY, p) + " block " + light(l, LightLayer.BLOCK, p));
			}
			c.getBlockEntitiesPos().stream().sorted().forEach(b -> {
				BlockEntity e = c.getBlockEntity(b);
				if (e == null) return;
				CompoundTag t = e.saveWithoutMetadata(l.registryAccess());
				t.remove("LootTableSeed");
				t.remove("Delay");
				String x = t.toString();
				out.println(at + "B " + b.getX() + "," + b.getY() + "," + b.getZ() + " " + e.typeHolder().getRegisteredName() + " " + x.substring(0, Math.min(160, x.length())));
			});
			AABB box = new AABB(c.getPos().getMinBlockX(), l.getMinY(), c.getPos().getMinBlockZ(), c.getPos().getMaxBlockX() + 1, l.getMaxY() + 200, c.getPos().getMaxBlockZ() + 1);
			for (Entity e : l.getEntities((Entity)null, box, e -> !(e instanceof Player))) beings.merge(e.typeHolder().getRegisteredName(), 1, Integer::sum);
		}
		beings.forEach((k, v) -> out.println(n + " E " + k + " " + v));
	}

	private static String light(ServerLevel l, LightLayer layer, SectionPos p) {
		DataLayer d = l.getLightEngine().getLayerListener(layer).getDataLayerData(p);
		if (d == null) return "-";
		int h = 0;
		for (int k = 0; k < 4096; k++) h = h * 31 + d.get(k & 15, k >> 8, k >> 4 & 15);
		return Integer.toHexString(h);
	}
}
