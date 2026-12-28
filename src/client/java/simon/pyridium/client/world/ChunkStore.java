package simon.pyridium.client.world;

import com.google.common.net.PercentEscaper;
import com.mojang.logging.LogUtils;
import com.mojang.serialization.Codec;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.SharedConstants;
import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.client.multiplayer.ServerData;
import net.minecraft.client.server.IntegratedServer;
import net.minecraft.core.Holder;
import net.minecraft.core.SectionPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.nbt.LongArrayTag;
import net.minecraft.nbt.NbtOps;
import net.minecraft.util.datafix.DataFixTypes;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.MinecraftServer;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.LightLayer;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.Biomes;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.chunk.LevelChunkSection;
import net.minecraft.world.level.chunk.PalettedContainer;
import net.minecraft.world.level.chunk.PalettedContainerRO;
import net.minecraft.world.level.chunk.Strategy;
import net.minecraft.world.level.chunk.storage.RegionStorageInfo;
import net.minecraft.world.level.chunk.storage.SimpleRegionStorage;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.storage.LevelResource;
import org.slf4j.Logger;
import simon.pyridium.client.mixin.BiomeManagerAccessor;

/**
 * Woher die Ferne kommt. Einzelspieler: aus den Regionsdateien der Welt, die nur gelesen werden.
 * Mehrspieler: aus dem Ordner von Bobby (.bobby), im selben Format. Ist Bobby selbst da, schreibt es;
 * sonst legen wir dort ab, was der Server geschickt hat, sobald ein Chunk entladen wird.
 */
public final class ChunkStore {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static final PercentEscaper ESCAPER = new PercentEscaper(".-_ ", false);
	private static final Codec<PalettedContainer<BlockState>> BLOCKS = PalettedContainer.codecRW(BlockState.CODEC, Strategy.createForBlockStates(Block.BLOCK_STATE_REGISTRY),
		Blocks.AIR.defaultBlockState());
	private static final ExecutorService WRITER = Executors.newSingleThreadExecutor(r -> {
		Thread t = new Thread(r, "Pyridium Chunks speichern");
		t.setDaemon(true);
		return t;
	});

	/** regions: leer = keine Ferne. cache: hier liegt das fertige Feld */
	record Places(Path regions, Path cache) {
	}

	private static ClientLevel current;
	private static Path folder; // hierhin wird geschrieben; null: nirgendhin
	private static SimpleRegionStorage storage; // nur auf WRITER
	private static Path open;

	private ChunkStore() {
	}

	static {
		// Beim Beenden fertig schreiben
		Runtime.getRuntime().addShutdownHook(new Thread(() -> {
			WRITER.execute(ChunkStore::close);
			WRITER.shutdown();
			try {
				if (!WRITER.awaitTermination(10, TimeUnit.SECONDS)) LOGGER.warn("Pyridium: nicht alle Chunks gespeichert");
			} catch (InterruptedException e) {
				Thread.currentThread().interrupt();
			}
		}, "Pyridium Chunks fertig"));
	}

	/** Ordner für das fertige Feld aller Welten; leer, wenn er sich nicht anlegen lässt */
	static Path cache() {
		Path cache = Minecraft.getInstance().gameDirectory.toPath().toAbsolutePath().normalize().resolve("pyridium-cache").resolve("feld");
		try {
			return Files.createDirectories(cache);
		} catch (IOException e) {
			LOGGER.warn("Pyridium: kein Ordner für das Feld: {}", e.toString());
			return Path.of("");
		}
	}

	/** Dimension betreten */
	static Places enter(ClientLevel level) {
		Minecraft mc = Minecraft.getInstance();
		Path game = mc.gameDirectory.toPath().toAbsolutePath().normalize(), cache = cache();
		IntegratedServer server = mc.getSingleplayerServer();
		current = level;
		folder = null;
		Path regions;
		if (server != null && !Boolean.getBoolean("pyridium.testBobby")) { // im Test gilt auch die eigene Welt als Server
			Places own = own(server, level.dimension());
			LOGGER.info("Pyridium: Ferne aus {}, Feld in {}", own.regions, own.cache);
			return own;
		} else {
			Path base = bobby(game.resolve(".bobby"), level);
			regions = base;
			if (!FabricLoader.getInstance().isModLoaded("bobby")) folder = base;
			cache = cache.resolve("server").resolve(ESCAPER.escape(base.subpath(game.getNameCount() + 1, base.getNameCount()).toString()));
		}
		LOGGER.info("Pyridium: Ferne aus {}{}", regions, folder != null ? " (wird fortgeschrieben)" : "");
		return new Places(regions, made(cache, level.dimension()));
	}

	/** Einzelspieler; auch auf dem Server-Thread */
	static Places own(MinecraftServer server, ResourceKey<Level> dimension) {
		Path root = server.getWorldPath(LevelResource.ROOT).toAbsolutePath().normalize();
		return new Places(DimensionType.getStorageFolder(dimension, root).resolve("region"), made(cache().resolve("welt").resolve(ESCAPER.escape(root.getFileName().toString())), dimension));
	}

	private static Path made(Path cache, ResourceKey<Level> dimension) {
		cache = child(child(cache, dimension.identifier().getNamespace()), dimension.identifier().getPath());
		try {
			Files.createDirectories(cache);
		} catch (IOException e) {
			LOGGER.warn("Pyridium: kein Ordner für das Feld: {}", e.toString());
			cache = Path.of("");
		}
		return cache;
	}

	/** Welt verlassen: was noch geladen ist, sichern */
	static void left(ClientLevel level) {
		if (folder != null && level == current) for (LevelChunk chunk : SectionSync.loadedChunks()) save(level, chunk);
		folder = null;
		current = null;
		WRITER.execute(ChunkStore::close);
	}

	static void unloaded(ClientLevel level, LevelChunk chunk) {
		if (folder != null && level == current) save(level, chunk);
	}

	// ------------------------------------------------------------ Bobbys Ordner und Format

	/** .bobby/<Server>/<Samen der Biome>/<Namensraum>/<Dimension>; neuere Fassungen schreiben 0 statt des Samens */
	private static Path bobby(Path base, ClientLevel level) {
		ServerData data = Minecraft.getInstance().getConnection() == null ? null : Minecraft.getInstance().getConnection().getServerData();
		String name = data == null ? "unknown" : data.isRealm() ? "realms" : data.ip.replace(':', '_');
		if (name.isEmpty()) name = "<empty>";
		Path server = null;
		try {
			Path plain = base.resolve(name);
			if (Files.isDirectory(plain) || !name.contains("%") && plain.getParent().equals(base) && plain.normalize().equals(plain) && usable(plain)) server = plain;
		} catch (InvalidPathException e) {
			// anders benannt
		}
		if (server == null) server = base.resolve(ESCAPER.escape(name));
		Path seed = server.resolve(Long.toString(((BiomeManagerAccessor)level.getBiomeManager()).pyridium$biomeZoomSeed()));
		if (!Files.isDirectory(seed) && Files.isDirectory(server.resolve("0"))) seed = server.resolve("0");
		return child(child(seed, level.dimension().identifier().getNamespace()), level.dimension().identifier().getPath());
	}

	private static boolean usable(Path dir) {
		try {
			Files.createDirectories(dir.getParent());
			Files.createDirectory(dir);
			Files.delete(dir);
			return true;
		} catch (IOException e) {
			return false;
		}
	}

	private static Path child(Path parent, String name) {
		Path p = parent.resolve(name);
		return p.normalize().startsWith(parent.normalize()) ? p : parent.resolve(ESCAPER.escape(name));
	}

	private static void save(ClientLevel level, LevelChunk chunk) {
		if (chunk.isEmpty()) return;
		// Das Licht verschwindet gleich nach dem Entladen: jetzt kopieren. Der Rest ändert sich nicht mehr
		var light = level.getLightEngine();
		int low = light.getMinLightSection(), high = light.getMaxLightSection();
		byte[][] lit = new byte[2 * (high - low)][];
		for (int y = low; y < high; y++) for (int k = 0; k < 2; k++) {
			var d = light.getLayerListener(k == 0 ? LightLayer.BLOCK : LightLayer.SKY).getDataLayerData(SectionPos.of(chunk.getPos(), y));
			if (d != null && !d.isEmpty()) lit[2 * (y - low) + k] = d.getData().clone();
		}
		Path to = folder;
		WRITER.execute(() -> {
			try {
				CompoundTag tag = write(level, chunk, low, lit);
				if (!to.equals(open)) {
					close();
					Files.createDirectories(to);
					storage = new SimpleRegionStorage(new RegionStorageInfo("pyridium", Level.OVERWORLD, "bobby"), to, Minecraft.getInstance().getFixerUpper(), false, DataFixTypes.CHUNK);
					open = to;
				}
				storage.write(chunk.getPos(), tag);
			} catch (Exception e) {
				LOGGER.warn("Pyridium: Chunk {} nicht gespeichert: {}", chunk.getPos(), e.toString());
			}
		});
	}

	private static void close() {
		if (storage != null) try {
			storage.synchronize(true).join();
			storage.close();
		} catch (Exception e) {
			LOGGER.warn("Pyridium: Chunkspeicher: {}", e.toString());
		}
		storage = null;
		open = null;
	}

	/** Derselbe Aufbau wie bei Bobby: ein Chunk des Spiels, nur mit dem, was der Client weiß */
	private static CompoundTag write(ClientLevel level, LevelChunk chunk, int low, byte[][] lit) {
		var biomes = level.registryAccess().lookupOrThrow(Registries.BIOME);
		Codec<PalettedContainerRO<Holder<Biome>>> codec = PalettedContainer.codecRO(biomes.holderByNameCodec(), Strategy.createForBiomes(biomes.asHolderIdMap()),
			biomes.get(Biomes.PLAINS.identifier()).orElseThrow());
		CompoundTag tag = new CompoundTag();
		tag.putInt("DataVersion", SharedConstants.getCurrentVersion().dataVersion().version());
		ChunkPos pos = chunk.getPos();
		tag.putInt("xPos", pos.x());
		tag.putInt("yPos", chunk.getMinSectionY());
		tag.putInt("zPos", pos.z());
		tag.putBoolean("isLightOn", true);
		tag.putString("Status", "full");
		LevelChunkSection[] sections = chunk.getSections();
		ListTag list = new ListTag();
		for (int k = 0; k < lit.length / 2; k++) {
			CompoundTag s = new CompoundTag();
			s.putByte("Y", (byte)(low + k));
			int i = chunk.getSectionIndexFromSectionY(low + k);
			if (i >= 0 && i < sections.length) {
				s.put("block_states", BLOCKS.encodeStart(NbtOps.INSTANCE, sections[i].getStates()).getOrThrow());
				s.put("biomes", codec.encodeStart(NbtOps.INSTANCE, sections[i].getBiomes()).getOrThrow());
			} else if (lit[2 * k] == null && lit[2 * k + 1] == null) continue;
			if (lit[2 * k] != null) s.putByteArray("BlockLight", lit[2 * k]);
			if (lit[2 * k + 1] != null) s.putByteArray("SkyLight", lit[2 * k + 1]);
			list.add(s);
		}
		tag.put("sections", list);
		ListTag entities = new ListTag();
		for (var at : chunk.getBlockEntitiesPos()) {
			CompoundTag e = chunk.getBlockEntityNbtForSaving(at, level.registryAccess());
			if (e != null) entities.add(e);
		}
		tag.put("block_entities", entities);
		CompoundTag heights = new CompoundTag();
		for (Map.Entry<Heightmap.Types, Heightmap> e : chunk.getHeightmaps())
			if (chunk.getPersistedStatus().heightmapsAfter().contains(e.getKey())) heights.put(e.getKey().getSerializationKey(), new LongArrayTag(e.getValue().getRawData()));
		tag.put("Heightmaps", heights);
		return tag;
	}
}
