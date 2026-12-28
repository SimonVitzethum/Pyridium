package simon.pyridgen;

import io.netty.buffer.Unpooled;
import it.unimi.dsi.fastutil.shorts.ShortArrayList;
import java.io.IOException;
import java.lang.foreign.Arena;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.stream.Stream;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.SharedConstants;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Holder;
import net.minecraft.core.SectionPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.network.FriendlyByteBuf;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.util.Util;
import net.minecraft.world.entity.ai.village.poi.PoiTypes;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.level.chunk.LevelChunkSection;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import net.minecraft.world.level.levelgen.blending.Blender;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.level.levelgen.structure.StructurePiece;
import net.minecraft.world.level.levelgen.structure.StructureStart;
import net.minecraft.world.level.levelgen.structure.pieces.PiecesContainer;
import net.minecraft.world.level.levelgen.structure.pieces.StructurePieceSerializationContext;
import org.jspecify.annotations.Nullable;

/** Der Dienst in Zig für eine Dimension. Entsteht beim ersten Chunk; geht das nicht, erzeugt Minecraft die Welt selbst. */
public final class Source {
	private static final boolean OFF = Boolean.getBoolean("pyridgen.off");
	private static final int THREADS = Integer.getInteger("pyridgen.threads", 0);
	/** Platz für unfertige Kacheln, ein Viertel des Freien, höchstens so viel */
	private static final long MOST = Long.getLong("pyridgen.mib", 1300) << 20;
	/** Läuft in dieser Dimension eines Einzelspielers, damit der Client die Ferne daraus nehmen kann */
	/** Hoch, wenn aus den gleichen Daten andere Blöcke werden: verwirft, was Pyridium davon gespeichert hat */
	private static final int VERSION = 1;
	private static final Map<String, Source> ALL = new ConcurrentHashMap<>();

	private enum State { NEW, OPEN, OFF }

	final ServerLevel level;
	private final NoiseBasedChunkGenerator generator;
	private final Map<Long, CompletableFuture<Void>> waiting = new ConcurrentHashMap<>();
	private final Map<String, int[]> starts = new ConcurrentHashMap<>();
	private Map<String, ListTag> contents = Map.of();
	private volatile State state = State.NEW;
	private volatile long handle, mark;
	private final AtomicBoolean asked = new AtomicBoolean();
	private Thread listener;

	public Source(ServerLevel level, NoiseBasedChunkGenerator generator) {
		this.level = level;
		this.generator = generator;
		ALL.put(level.dimension().identifier().toString(), this);
	}

	/** Dienst dieser Dimension; 0: keiner oder noch nicht bereit, dann geht er im Hintergrund auf. Für Pyridium */
	public static long handle(String dimension) {
		Source s = ALL.get(dimension);
		if (s == null) return 0;
		return s.there() ? s.handle : 0;
	}

	/** Geht dieser Dienst noch auf? `starting`: der Server legt seine Dimensionen vielleicht erst an */
	public static boolean opening(String dimension, boolean starting) {
		Source s = ALL.get(dimension);
		return s == null ? starting : s.state == State.NEW;
	}

	/** Steht für alles, wovon die Blöcke dieser Dimension abhängen */
	public static long mark(String dimension) {
		Source s = ALL.get(dimension);
		return s == null ? 0 : s.mark;
	}

	/** Adresse der Funktion, die Blöcke liefert: pg_blocks in dienst.zig */
	public static long blocks() {
		return Zig.blocks();
	}

	/** Adresse der Funktion, die nur die Landform liefert: pg_land in dienst.zig */
	public static long land() {
		return Zig.land();
	}

	/** Ohne zu warten; geht im Hintergrund auf */
	boolean there() {
		if (state == State.NEW && asked.compareAndSet(false, true)) Thread.ofPlatform().daemon().name("Pyridgen öffnet " + level.dimension().identifier()).start(this::ready);
		return state == State.OPEN;
	}

	/** Wartet, bis es feststeht */
	public boolean ready() {
		if (state == State.NEW) open();
		return state == State.OPEN;
	}

	private synchronized void open() {
		if (state != State.NEW) return;
		State to = State.OFF;
		Path own = null;
		String dimension = level.dimension().identifier().toString();
		if (!OFF) try {
			long t = System.nanoTime();
			if (level.getMinY() != generator.getMinY() || level.getHeight() < generator.getGenDepth()) throw new IllegalStateException("Höhe der Dimension");
			Path cache = FabricLoader.getInstance().getGameDir().toAbsolutePath().normalize().resolve(".cache").resolve("pyridgen");
			Path pack = PackExport.run(level.getServer(), cache), recorded = pack.resolve(kind());
			contents = Recorder.run(level, generator, recorded);
			own = Files.createTempDirectory("pyridgen");
			WorldExport.run(level, generator, pack, own);
			Files.writeString(own.resolve("aufnahme.txt"), recorded.resolve("aufnahme.bin").toString());
			boolean structures = level.getServer().getWorldGenSettings().options().generateStructures();
			long free = freeMemory();
			handle = Zig.open(own, pack, level.getSeed(), structures, level.getSectionsCount(), THREADS, Math.min(MOST, Math.max(400L << 20, free / 4)));
			mark = UUID.nameUUIDFromBytes((pack.getFileName() + " " + recorded.getFileName() + " " + level.getSeed() + " " + structures + " " + Boolean.getBoolean("pyridgen.exact") + " " + VERSION).getBytes(StandardCharsets.UTF_8)).getMostSignificantBits();
			listener = new Thread(this::listen, "Pyridgen " + dimension);
			listener.setDaemon(true);
			listener.start();
			to = State.OPEN;
			Pyridgen.LOGGER.info("Pyridgen: {} kommt aus Zig, bereit nach {} ms", dimension, (System.nanoTime() - t) / 1_000_000);
		} catch (Exception | LinkageError e) {
			Pyridgen.LOGGER.warn("Pyridgen: {} erzeugt Minecraft selbst ({})", dimension, e.toString(), Boolean.getBoolean("pyridgen.debug") ? e : null);
		}
		if (own != null && !Boolean.getBoolean("pyridgen.debug")) delete(own);
		state = to;
	}

	/** Aufnahmen gelten für Grundgestein, Höhe, Meer und Biome dieser Dimension */
	private String kind() {
		var set = generator.generatorSettings().value();
		List<String> biomes = generator.getBiomeSource().possibleBiomes().stream().map(Holder::getRegisteredName).sorted().toList();
		return "bauwerke-" + Integer.toHexString(Arrays.hashCode(new Object[]{WorldExport.solid(set).toString(), set.defaultFluid().toString(), set.seaLevel(), set.noiseSettings().minY(), set.noiseSettings().height(),
			level.getHeight(), biomes}));
	}

	private static long freeMemory() {
		try (Stream<String> l = Files.lines(Path.of("/proc/meminfo"))) {
			return l.filter(x -> x.startsWith("MemAvailable:")).mapToLong(x -> Long.parseLong(x.replaceAll("\\D", "")) << 10).findFirst().orElse(4L << 30);
		} catch (IOException e) {
			return 4L << 30;
		}
	}

	private static void delete(Path dir) {
		try (Stream<Path> l = Files.list(dir)) {
			for (Path p : l.toList()) Files.deleteIfExists(p);
			Files.deleteIfExists(dir);
		} catch (IOException e) {
			Pyridgen.LOGGER.warn("Pyridgen: {} blieb liegen", dir);
		}
	}

	public synchronized void close() {
		ALL.remove(level.dimension().identifier().toString(), this);
		State was = state;
		state = State.OFF;
		if (was == State.OPEN) Zig.close(handle);
		for (CompletableFuture<Void> f : waiting.values()) f.cancel(false);
	}

	private static long key(int tx, int tz) {
		return (long)tx << 32 | tz & 0xffffffffL;
	}

	private void listen() {
		try (Arena a = Arena.ofConfined()) {
			MemorySegment o = a.allocate(8, 4);
			while (Zig.next(handle, o)) {
				CompletableFuture<Void> f = waiting.remove(key(o.get(ValueLayout.JAVA_INT, 0), o.get(ValueLayout.JAVA_INT, 4)));
				if (f != null) f.complete(null);
			}
		}
	}

	/** Der verpackte Chunk, sobald seine Kachel fertig ist */
	private CompletableFuture<byte[]> bytes(int cx, int cz) {
		byte[] now = Zig.take(handle, cx, cz);
		if (now != null) return CompletableFuture.completedFuture(now);
		if (state != State.OPEN) return CompletableFuture.failedFuture(new IllegalStateException("geschlossen"));
		int tx = Math.floorDiv(cx, Zig.TILE), tz = Math.floorDiv(cz, Zig.TILE);
		CompletableFuture<Void> f = waiting.computeIfAbsent(key(tx, tz), k -> new CompletableFuture<>());
		Zig.want(handle, tx, tz);
		if (state != State.OPEN) f.cancel(false);
		return f.thenCompose(v -> bytes(cx, cz));
	}

	/** Kommt dieser Chunk aus Zig? Übergänge zu altem Gelände kann nur Minecraft */
	public boolean takes(ChunkAccess chunk, Blender blender) {
		return blender == Blender.empty() && chunk instanceof Held.ByChunk && !chunk.isUpgrading() && !SharedConstants.debugVoidTerrain(chunk.getPos()) && ready();
	}

	/** Gelände samt allen Merkmalen und Bauwerken in den leeren Chunk schreiben */
	public CompletableFuture<ChunkAccess> fill(ChunkAccess chunk) {
		return bytes(chunk.getPos().x(), chunk.getPos().z()).thenApplyAsync(b -> {
			unpack(chunk, b);
			return chunk;
		}, Util.backgroundExecutor().forName("pyridgen"));
	}

	/** Wie `fill`, aber auf diesem Faden */
	void fillNow(ChunkAccess chunk) {
		unpack(chunk, bytes(chunk.getPos().x(), chunk.getPos().z()).join());
	}

	private void unpack(ChunkAccess chunk, byte[] b) {
		FriendlyByteBuf in = new FriendlyByteBuf(Unpooled.wrappedBuffer(b));
		LevelChunkSection[] sections = chunk.getSections();
		for (LevelChunkSection s : sections) {
			int end = in.readInt() + in.readerIndex();
			s.getStates().read(in);
			if (in.readerIndex() != end) throw new IllegalStateException("Abschnitt passt nicht");
			s.recalcBlockCounts();
		}
		DataLayer[][] light = new DataLayer[2][sections.length];
		for (int k = 0; k < 2; k++) for (int i = 0; i < sections.length; i++) light[k][i] = switch (in.readByte()) {
			case 0 -> new DataLayer();
			case 1 -> new DataLayer(15);
			default -> {
				byte[] d = new byte[DataLayer.SIZE];
				in.readBytes(d);
				yield new DataLayer(d);
			}
		};
		for (int i = 0; i < sections.length; i++) {
			int n = in.readUnsignedShort();
			if (n == 0) continue;
			ShortArrayList l = new ShortArrayList(n);
			for (int j = 0; j < n; j++) l.add(in.readShort());
			chunk.addPackedPostProcess(l, i);
		}
		if (!level.dimensionType().hasSkyLight()) Arrays.fill(light[0], null);
		Held.ByChunk h = (Held.ByChunk)chunk;
		h.pyridgen$light(light);
		h.pyridgen$made(true);
	}

	/** Was nach den Merkmalen noch offen ist: Blöcke mit Innenleben anlegen, Arbeitsplätze und Betten melden */
	public void decorate(ChunkAccess chunk) {
		if (!((Held.ByChunk)chunk).pyridgen$made()) fillNow(chunk); // Gelände kam von der Platte
		boolean bare = !chunk.getAllReferences().isEmpty() || Contents.spike(level, chunk.getPos()) != null;
		LevelChunkSection[] sections = chunk.getSections();
		BlockPos.MutableBlockPos p = new BlockPos.MutableBlockPos();
		for (int i = 0; i < sections.length; i++) {
			LevelChunkSection s = sections[i];
			if (s.hasOnlyAir() || !s.maybeHas(x -> x.hasBlockEntity() || PoiTypes.hasPoi(x))) continue;
			int y0 = SectionPos.sectionToBlockCoord(chunk.getSectionYFromSectionIndex(i));
			for (int y = 0; y < 16; y++) for (int z = 0; z < 16; z++) for (int x = 0; x < 16; x++) {
				BlockState state = s.getBlockState(x, y, z);
				boolean body = state.hasBlockEntity(), poi = PoiTypes.hasPoi(state);
				if (!body && !poi) continue;
				p.set(chunk.getPos().getBlockX(x), y0 + y, chunk.getPos().getBlockZ(z));
				if (poi) level.updatePOIOnBlockStateChange(p, Blocks.AIR.defaultBlockState(), state);
				if (!body) continue;
				bare = true;
				CompoundTag tag = new CompoundTag();
				tag.putInt("x", p.getX());
				tag.putInt("y", p.getY());
				tag.putInt("z", p.getZ());
				tag.putString("id", "DUMMY");
				chunk.setBlockEntityNbt(tag);
			}
		}
		if (bare) chunk.setAttached(Pyridgen.BARE, true);
	}

	// ------------------------------------------------------------ Bauwerke, deren Fassung Zig wählt

	/** Fassung und Höhen; null: keines */
	private int @Nullable [] pick(Structure s, ChunkPos at) {
		String name = name(s);
		int[] v = starts.computeIfAbsent(name + ' ' + at.x() + ' ' + at.z(), k -> {
			int[] o = Zig.start(handle, name, at.x(), at.z());
			return o == null ? new int[0] : o;
		});
		if (starts.size() > 4096) starts.clear();
		return v.length == 0 ? null : v;
	}

	private String name(Structure s) {
		return level.registryAccess().lookupOrThrow(Registries.STRUCTURE).getKey(s).toString();
	}

	private static int lift(int[] pick, int part) {
		return pick[Math.min(15, 1 + part)];
	}

	/** Anfang mit den Teilen der Fassung, die Zig hier baut */
	public @Nullable StructureStart start(Structure s, ChunkPos at, int references) {
		int[] pick = pick(s, at);
		if (pick == null) return null;
		CompoundTag tag = contents.get(name(s)).getCompoundOrEmpty(pick[0]).getCompoundOrEmpty("start");
		StructureStart from = StructureStart.load(StructurePieceSerializationContext.fromLevel(level), tag, level.getSeed(), s);
		if (from == null) return null;
		List<StructurePiece> pieces = from.getPieces();
		boolean each = Recorder.type(s).equals("OceanRuinStructure");
		for (int i = 0; i < pieces.size(); i++) pieces.get(i).move((at.x() - from.getChunkPos().x()) * 16, lift(pick, each ? i : 0), (at.z() - from.getChunkPos().z()) * 16);
		return new StructureStart(s, at, references, new PiecesContainer(pieces));
	}

	/** Truhen und Bewohner der Fassung, die hier steht */
	void contents(StructureStart start, Contents to) {
		int[] pick = pick(start.getStructure(), start.getChunkPos());
		ListTag all = contents.get(name(start.getStructure()));
		if (pick == null || all == null) return;
		CompoundTag tag = all.getCompoundOrEmpty(pick[0]);
		int x = start.getChunkPos().getMinBlockX(), z = start.getChunkPos().getMinBlockZ();
		for (int i = 0; i < tag.getListOrEmpty("blocks").size(); i++) {
			CompoundTag b = tag.getListOrEmpty("blocks").getCompoundOrEmpty(i);
			to.body(new BlockPos(x + b.getIntOr("x", 0), b.getIntOr("y", 0) + lift(pick, b.getIntOr("pyridgen:part", 0)), z + b.getIntOr("z", 0)), b);
		}
		for (int i = 0; i < tag.getListOrEmpty("entities").size(); i++) {
			CompoundTag e = tag.getListOrEmpty("entities").getCompoundOrEmpty(i);
			to.being(e.getCompoundOrEmpty("data"), x + e.getDoubleOr("x", 0), e.getDoubleOr("y", 0) + lift(pick, e.getIntOr("part", 0)), z + e.getDoubleOr("z", 0));
		}
	}
}
