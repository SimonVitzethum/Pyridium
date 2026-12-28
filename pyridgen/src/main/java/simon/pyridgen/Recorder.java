package simon.pyridgen;

import com.mojang.serialization.MapCodec;
import it.unimi.dsi.fastutil.longs.Long2ObjectOpenHashMap;
import it.unimi.dsi.fastutil.longs.LongOpenHashSet;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Proxy;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.Predicate;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderLookup;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.nbt.NbtAccounter;
import net.minecraft.nbt.NbtIo;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.server.level.WorldGenRegion;
import net.minecraft.util.ProblemReporter;
import net.minecraft.util.RandomSource;
import net.minecraft.world.Difficulty;
import net.minecraft.world.DifficultyInstance;
import net.minecraft.world.attribute.EnvironmentAttributeReader;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.flag.FeatureFlags;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.LevelHeightAccessor;
import net.minecraft.world.level.NoiseColumn;
import net.minecraft.world.level.StructureManager;
import net.minecraft.world.level.WorldGenLevel;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeManager;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.biome.Biomes;
import net.minecraft.world.level.biome.Climate;
import net.minecraft.world.level.biome.FixedBiomeSource;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.EntityBlock;
import net.minecraft.world.level.block.entity.BlockEntity;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.ChunkGenerator;
import net.minecraft.world.level.chunk.ProtoChunk;
import net.minecraft.world.level.chunk.UpgradeData;
import net.minecraft.world.level.levelgen.WorldgenRandom;
import net.minecraft.world.level.levelgen.LegacyRandomSource;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import net.minecraft.world.level.levelgen.NoiseGeneratorSettings;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.blending.Blender;
import net.minecraft.world.level.levelgen.densityfunction.SamplerContext;
import net.minecraft.world.level.levelgen.structure.BoundingBox;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.level.levelgen.structure.StructurePiece;
import net.minecraft.world.level.levelgen.structure.StructureStart;
import net.minecraft.world.level.levelgen.structure.pieces.PiecesContainer;
import net.minecraft.world.level.levelgen.structure.pieces.StructurePieceSerializationContext;
import net.minecraft.world.level.levelgen.structure.structures.JigsawStructure;
import net.minecraft.world.level.material.FluidState;
import net.minecraft.world.level.storage.TagValueOutput;

/**
 * Bauwerke, die Minecraft nur als Code kennt (Minen, Festungen, Tempel …): von jedem werden einige Fassungen gebaut,
 * jeweils in festem Grund, in Luft und in Flüssigkeit, und die Blöcke aufgeschrieben (aufnahme.bin für Zig).
 * Truhen, Spawner und Bewohner jeder Fassung kommen nach inhalt.nbt, zusammen mit ihren Teilen.
 */
public final class Recorder {
	private static final int FLAT = 90; // Bodenhöhe bei der Aufnahme
	private static final long SEED = 20261227L;
	private final ServerLevel level;
	private final NoiseGeneratorSettings set;
	private final BlockState solid, wet;
	private final Climate.Sampler climate;
	private final StructurePieceSerializationContext context;
	private final Set<Block> shaped;
	private final Map<List<Integer>, Integer> tuples = new LinkedHashMap<>();

	@SuppressWarnings("unchecked")
	private Recorder(ServerLevel level, NoiseBasedChunkGenerator generator) throws ReflectiveOperationException {
		this.level = level;
		set = generator.generatorSettings().value();
		solid = set.defaultBlock();
		wet = set.defaultFluid().isAir() ? Blocks.WATER.defaultBlockState() : set.defaultFluid();
		climate = level.getChunkSource().randomState().createClimateSampler(SamplerContext.EMPTY_UNCACHED);
		context = StructurePieceSerializationContext.fromLevel(level);
		shaped = (Set<Block>)Reflect.get(null, StructurePiece.class, "SHAPE_CHECK_BLOCKS");
	}

	/** Fäden der Aufnahme: die echte Welt gibt es für sie noch nicht */
	private static final class Worker extends Thread {
		Worker(Runnable r) {
			super(r, "Pyridgen Aufnahme");
			setDaemon(true);
		}
	}

	public static boolean active() {
		return Thread.currentThread() instanceof Worker;
	}

	public static String type(Structure s) {
		return s.getClass().getSimpleName();
	}

	/** Bauwerke, deren Fassung Zig wählt */
	public static boolean recorded(Structure s) {
		return count(type(s)) > 0;
	}

	private static int count(String type) {
		return switch (type) {
			case "MineshaftStructure", "NetherFortressStructure", "EndCityStructure", "StrongholdStructure" -> 32;
			case "WoodlandMansionStructure", "OceanMonumentStructure", "DesertPyramidStructure", "IglooStructure", "JungleTempleStructure" -> 16;
			case "ShipwreckStructure" -> 96;
			case "OceanRuinStructure", "NetherFossilStructure", "RuinedPortalStructure" -> 64;
			case "SwampHutStructure" -> 8;
			default -> 0;
		};
	}

	/** Name -> Fassungen; schreibt beides, wenn es noch nicht da ist */
	static Map<String, ListTag> run(ServerLevel level, NoiseBasedChunkGenerator generator, Path dir) throws Exception {
		Path contents = dir.resolve("inhalt.nbt");
		if (!Files.isRegularFile(contents)) new Recorder(level, generator).record(generator, dir);
		CompoundTag all = NbtIo.readCompressed(contents, NbtAccounter.unlimitedHeap());
		Map<String, ListTag> out = new LinkedHashMap<>();
		for (String k : all.keySet()) out.put(k, all.getListOrEmpty(k));
		return out;
	}

	private record Made(byte[] blocks, List<CompoundTag> contents) {
	}

	private void record(NoiseBasedChunkGenerator generator, Path dir) throws Exception {
		long t = System.nanoTime();
		Pyridgen.LOGGER.info("Pyridgen: nehme Bauwerke auf, das geschieht nur einmal je Datenpaket");
		Files.createDirectories(dir);
		Set<Holder<Biome>> here = generator.getBiomeSource().possibleBiomes();
		ExecutorService pool = Executors.newFixedThreadPool(Math.max(1, Runtime.getRuntime().availableProcessors() - 2), Worker::new);
		CompoundTag contents = new CompoundTag();
		ByteArrayOutputStream body = new ByteArrayOutputStream();
		DataOutputStream o = new DataOutputStream(body);
		int amount = 0;
		try {
			Map<Holder.Reference<Structure>, List<Future<Made>>> work = new LinkedHashMap<>();
			for (Holder.Reference<Structure> s : level.registryAccess().lookupOrThrow(Registries.STRUCTURE).listElements().toList()) {
				int n = count(type(s.value()));
				if (n == 0 || s.value() instanceof JigsawStructure || here.stream().noneMatch(s.value().biomes()::contains)) continue;
				List<Future<Made>> l = new ArrayList<>();
				for (int k = 0; k < n; k++) {
					int seed = k;
					l.add(pool.submit(() -> take(s, seed)));
				}
				work.put(s, l);
			}
			for (var e : work.entrySet()) {
				ByteArrayOutputStream b = new ByteArrayOutputStream();
				ListTag tags = new ListTag();
				for (Future<Made> f : e.getValue()) {
					Made m = f.get();
					if (m == null) continue;
					b.write(m.blocks);
					tags.addAll(m.contents);
				}
				String name = e.getKey().key().identifier().toString();
				if (tags.isEmpty()) throw new IllegalStateException("keine Fassung von " + name);
				byte[] n = name.getBytes(StandardCharsets.UTF_8), ty = type(e.getKey().value()).getBytes(StandardCharsets.UTF_8);
				o.writeByte(n.length);
				o.write(n);
				o.writeByte(ty.length);
				o.write(ty);
				o.writeShort(tags.size());
				o.writeInt(b.size());
				b.writeTo(o);
				contents.put(name, tags);
				amount++;
			}
		} finally {
			pool.shutdownNow();
		}
		try (DataOutputStream f = new DataOutputStream(new BufferedOutputStream(Files.newOutputStream(dir.resolve("aufnahme.bin"))))) {
			f.writeInt(tuples.size());
			for (List<Integer> v : tuples.keySet()) for (int x : v) f.writeShort(x);
			f.writeInt(amount);
			body.writeTo(f);
		}
		Path part = dir.resolve("inhalt.teil");
		NbtIo.writeCompressed(contents, part);
		Files.move(part, dir.resolve("inhalt.nbt"));
		Pyridgen.LOGGER.info("Pyridgen: {} Arten von Bauwerken aufgenommen in {} s", amount, (System.nanoTime() - t) / 1_000_000_000);
	}

	private int tuple(int a, int b, int c) {
		synchronized (tuples) {
			return tuples.computeIfAbsent(List.of(a, b, c), k -> tuples.size());
		}
	}

	/** Eine Fassung; bei Portalen zwei: warm und kalt. null: hier kam keines zustande */
	private Made take(Holder<Structure> s, int k) throws Exception {
		ByteArrayOutputStream bytes = new ByteArrayOutputStream();
		DataOutputStream w = new DataOutputStream(bytes);
		List<CompoundTag> contents = new ArrayList<>();
		String type = type(s.value());
		HolderLookup<Biome> biomes = level.registryAccess().lookupOrThrow(Registries.BIOME);
		Holder<Biome> warm = biomes.getOrThrow(type.equals("OceanMonumentStructure") ? Biomes.DEEP_OCEAN : Biomes.PLAINS);
		if (!new Take(s, type, k, warm).run(w, contents)) return null;
		if (type.equals("RuinedPortalStructure") && !new Take(s, type, k, biomes.getOrThrow(Biomes.SNOWY_PLAINS)).run(w, contents)) return null;
		return new Made(bytes.toByteArray(), contents);
	}

	private record Part(List<int[]> asked, Long2ObjectOpenHashMap<BlockState>[] blocks, Map<Long, BlockState> down) {
	}

	/** Die gedachte Welt einer Aufnahme */
	private final class Take {
		final Holder<Structure> structure;
		final String type;
		final ChunkPos at;
		final int seed, high;
		final Holder<Biome> biome;
		final RandomSource random = RandomSource.create(1);
		final ProtoChunk chunk;
		final Generator generator;
		final WorldGenLevel world;
		final CompoundTag tag = new CompoundTag();
		final Map<BlockPos, BlockEntity> bodies = new LinkedHashMap<>();
		final List<Entity> beings = new ArrayList<>();
		List<int[]> asked = new ArrayList<>();
		Long2ObjectOpenHashMap<BlockState> map = new Long2ObjectOpenHashMap<>();
		int background, floor;

		Take(Holder<Structure> structure, String type, int k, Holder<Biome> biome) {
			this.structure = structure;
			this.type = type;
			this.biome = biome;
			seed = k;
			at = new ChunkPos(k * 97 - 3000, k * 61 + 500);
			high = Set.of("MineshaftStructure", "StrongholdStructure", "NetherFortressStructure").contains(type) ? level.getMaxY() : FLAT;
			generator = new Generator(this, new FixedBiomeSource(biome));
			chunk = new ProtoChunk(new ChunkPos(0, 0), UpgradeData.EMPTY, level, level.palettedContainerFactory(), null) {
				@Override
				public void markPosForPostProcessing(BlockPos p) {
				}
			};
			world = (WorldGenLevel)Proxy.newProxyInstance(Recorder.class.getClassLoader(), new Class<?>[]{WorldGenLevel.class}, handler());
		}

		BlockState at(BlockPos p) {
			BlockState s = map.get(p.asLong());
			return s != null ? s : background == 0 || p.getY() < floor ? solid : background == 1 ? Blocks.AIR.defaultBlockState() : wet;
		}

		boolean put(BlockPos p, BlockState s) {
			BlockPos at = p.immutable();
			map.put(at.asLong(), s);
			bodies.remove(at);
			if (s.hasBlockEntity()) {
				BlockEntity e = ((EntityBlock)s.getBlock()).newBlockEntity(at, s);
				if (e != null) bodies.put(at, e);
			}
			return true;
		}

		@SuppressWarnings("unchecked")
		InvocationHandler handler() {
			return (p, m, a) -> {
				switch (m.getName()) {
					case "getBlockState": return at((BlockPos)a[0]);
					case "getFluidState": return at((BlockPos)a[0]).getFluidState();
					case "isStateAtPosition": return ((Predicate<BlockState>)a[1]).test(at((BlockPos)a[0]));
					case "isFluidAtPosition": return ((Predicate<FluidState>)a[1]).test(at((BlockPos)a[0]).getFluidState());
					case "setBlock", "setBlockAndUpdate": return put((BlockPos)a[0], (BlockState)a[1]);
					case "removeBlock": return put((BlockPos)a[0], Blocks.AIR.defaultBlockState());
					case "getBlockEntity":
						BlockEntity e = bodies.get((BlockPos)a[0]);
						return a.length == 1 ? e : e != null && e.getType() == a[1] ? Optional.of(e) : Optional.empty();
					case "addFreshEntity":
						beings.add((Entity)a[0]);
						return true;
					case "getHeight":
						if (a == null) return level.getHeight();
						asked.add(new int[]{(int)a[1], (int)a[2]});
						return high;
					case "getHeightmapPos":
						BlockPos q = (BlockPos)a[1];
						asked.add(new int[]{q.getX(), q.getZ()});
						return new BlockPos(q.getX(), high, q.getZ());
					case "getMinY": return level.getMinY();
					case "getMaxY": return level.getMaxY();
					case "getSeed": return 1L;
					case "getSeaLevel": return set.seaLevel();
					case "getRandom": return random;
					case "getBiome": return biome;
					case "getChunk": return chunk;
					case "hasChunk", "ensureCanWrite", "isUnobstructed": return true;
					case "isClientSide": return false;
					case "environmentAttributes": return EnvironmentAttributeReader.EMPTY;
					case "enabledFeatures": return FeatureFlags.DEFAULT_FLAGS;
					case "getBrightness", "getRawBrightness", "getMaxLocalRawBrightness": return 0;
					case "getEntities": return List.of();
					case "registryAccess": return level.registryAccess();
					case "getLevel": return level;
					case "getServer": return level.getServer();
					case "getDifficulty": return Difficulty.NORMAL;
					case "getCurrentDifficultyAt": return new DifficultyInstance(Difficulty.NORMAL, 0, 0, 0);
					case "scheduleTick", "blockUpdated", "updateNeighborsAt", "neighborShapeChanged", "setCurrentlyGenerating", "levelEvent", "gameEvent", "playSound": return m.getReturnType() == boolean.class ? false : null;
					case "toString": return "Aufnahme";
					case "hashCode": return System.identityHashCode(p);
					case "equals": return p == a[0];
				}
				if (m.isDefault()) return InvocationHandler.invokeDefault(p, m, a);
				throw new IllegalStateException("fehlt " + m);
			};
		}

		@SuppressWarnings("unchecked")
		boolean run(DataOutputStream w, List<CompoundTag> contents) throws Exception {
			boolean each = type.equals("OceanRuinStructure"), portal = type.equals("RuinedPortalStructure"), mansion = type.equals("WoodlandMansionStructure");
			List<Part> parts = new ArrayList<>();
			List<int[]> boxes = new ArrayList<>();
			int[] whole = null;
			int site = 0, pocket = 0;
			StructureManager manager = level.structureManager();
			for (background = 0; background < 3; background++) {
				asked.clear();
				floor = Integer.MIN_VALUE;
				StructureStart start;
				synchronized (type(structure.value()).equals("StrongholdStructure") ? Recorder.class : this) { // würfelt über statische Felder
					start = structure.value().generate(structure, Level.OVERWORLD, level.registryAccess(), generator, generator.getBiomeSource(), climate, level.getChunkSource().randomState(),
						level.getServer().getStructureTemplateManager(), SEED, at, 0, level, b -> true);
				}
				if (!start.isValid()) return false;
				List<int[]> before = new ArrayList<>(asked);
				asked.clear();
				List<StructurePiece> pieces = start.getPieces();
				BoundingBox first = pieces.get(0).getBoundingBox();
				BlockPos ref = new BlockPos(first.getCenter().getX(), first.minY(), first.getCenter().getZ());
				BoundingBox all = start.getBoundingBox().inflatedBy(24), huge = new BoundingBox(all.minX(), level.getMinY() + 1, all.minZ(), all.maxX(), level.getMaxY(), all.maxZ());
				RandomSource r = RandomSource.create(seed * 7919L + 5);
				map = new Long2ObjectOpenHashMap<>();
				int depth = type.equals("MineshaftStructure") ? 10 : 24;
				for (int i = 0; i < pieces.size(); i++) {
					StructurePiece piece = pieces.get(i);
					if (each && i > 0) {
						map = new Long2ObjectOpenHashMap<>();
						asked.clear();
					}
					int low = piece.getBoundingBox().minY();
					floor = background == 0 ? Integer.MIN_VALUE : low - depth;
					piece.postProcess(world, manager, generator, r, huge, at, ref);
					low = piece.getBoundingBox().minY(); // die Höhe kann sich erst beim Setzen ergeben
					if (background > 0) drop(parts.get(each ? i : 0), low);
					if (!each && i < pieces.size() - 1) continue;
					if (!each) {
						low = BoundingBox.encapsulatingBoxes(pieces.stream().map(StructurePiece::getBoundingBox).toList()).orElseThrow().minY();
						if (mansion) floor = background == 0 ? Integer.MIN_VALUE : low - depth;
						structure.value().afterPlace(world, manager, generator, r, huge, at, new PiecesContainer(pieces));
						if (background > 0) drop(parts.get(0), mansion ? low : piece.getBoundingBox().minY());
					}
					if (background == 0) {
						parts.add(new Part(asked.isEmpty() ? before : new ArrayList<>(asked), new Long2ObjectOpenHashMap[3], new LinkedHashMap<>()));
						keep(each ? i : 0);
					}
					// Zäune usw. nach den Nachbarn formen
					BlockPos.MutableBlockPos q = new BlockPos.MutableBlockPos();
					for (long x : map.keySet().toLongArray()) {
						BlockState v = map.get(x);
						if (shaped.contains(v.getBlock())) map.put(x, Block.updateFromNeighbourShapes(v, world, q.set(x)));
					}
					parts.get(each ? i : 0).blocks[background] = map;
				}
				if (background == 0) {
					whole = box(BoundingBox.encapsulatingBoxes(pieces.stream().map(StructurePiece::getBoundingBox).toList()).orElseThrow());
					for (StructurePiece p : pieces) boxes.add(box(p.getBoundingBox()));
					tag.put("start", start.createTag(context, at));
					if (portal) {
						StructurePiece p = pieces.get(0);
						Object properties = Reflect.get(p, p.getClass(), "properties");
						site = List.of("ON_LAND_SURFACE", "PARTLY_BURIED", "ON_OCEAN_FLOOR", "IN_MOUNTAIN", "UNDERGROUND", "IN_NETHER").indexOf(((Enum<?>)Reflect.get(p, p.getClass(), "verticalPlacement")).name());
						pocket = (Boolean)Reflect.get(properties, properties.getClass(), "airPocket") ? 1 : 0;
					}
				}
			}
			for (int v : whole) w.writeShort(v);
			w.writeByte(site);
			w.writeByte(pocket);
			// Das Erste, was fast jedes Bauwerk würfelt, ist seine Drehung; Zig sucht eine Fassung mit gleichem ersten Wurf
			WorldgenRandom first = new WorldgenRandom(new LegacyRandomSource(0));
			first.setLargeFeatureSeed(SEED, at.x(), at.z());
			w.writeByte(first.nextInt(4));
			w.writeShort(boxes.size());
			for (int[] b : boxes) for (int v : b) w.writeShort(v);
			w.writeShort(parts.size());
			for (Part p : parts) write(p, w);
			contents.add(tag);
			return true;
		}

		/** Inhalt dieses Teils aufheben */
		void keep(int part) {
			ListTag blocks = tag.getListOrEmpty("blocks"), entities = tag.getListOrEmpty("entities");
			for (var e : bodies.entrySet()) {
				CompoundTag t = e.getValue().saveWithFullMetadata(level.registryAccess());
				t.putInt("x", e.getKey().getX() - at.getMinBlockX());
				t.putInt("y", e.getKey().getY());
				t.putInt("z", e.getKey().getZ() - at.getMinBlockZ());
				t.putInt("pyridgen:part", part);
				blocks.add(t);
			}
			for (Entity e : beings) {
				if (e.isPassenger()) continue;
				try (ProblemReporter.ScopedCollector reporter = new ProblemReporter.ScopedCollector(e.problemPath(), Pyridgen.LOGGER)) {
					TagValueOutput out = TagValueOutput.createWithContext(reporter, level.registryAccess());
					if (!e.save(out)) continue;
					CompoundTag t = new CompoundTag();
					t.put("data", out.buildResult());
					t.putDouble("x", e.getX() - at.getMinBlockX());
					t.putDouble("y", e.getY());
					t.putDouble("z", e.getZ() - at.getMinBlockZ());
					t.putInt("part", part);
					entities.add(t);
				}
			}
			bodies.clear();
			beings.clear();
			tag.put("blocks", blocks);
			tag.put("entities", entities);
		}

		int[] box(BoundingBox b) {
			int x = at.getMinBlockX(), z = at.getMinBlockZ();
			return new int[]{b.minX() - x, b.minY(), b.minZ() - z, b.maxX() - x, b.maxY(), b.maxZ() - z};
		}

		/** Säulen, die bis zum gedachten Grund reichen, nur als Anfang merken */
		void drop(Part part, int low) {
			for (long x : map.keySet().toLongArray()) {
				if (BlockPos.getY(x) != floor) continue;
				BlockState v = map.get(x);
				int bx = BlockPos.getX(x), bz = BlockPos.getZ(x);
				long top = 0;
				boolean any = false;
				for (int y = floor; y < low; y++) {
					long p = BlockPos.asLong(bx, y, bz);
					if (map.get(p) != v || part.blocks[0].containsKey(p)) break;
					map.remove(p);
					top = p;
					any = true;
				}
				if (any && background == 1 && !v.isAir()) part.down.put(top, v);
			}
		}

		void write(Part p, DataOutputStream w) throws IOException {
			int n = Math.min(9, p.asked.size()), bx = at.getMinBlockX(), bz = at.getMinBlockZ();
			w.writeByte(n);
			for (int i = 0; i < n; i++) {
				int[] a = p.asked.get(n == p.asked.size() ? i : (int)((long)i * (p.asked.size() - 1) / (n - 1)));
				w.writeShort(a[0] - bx);
				w.writeShort(a[1] - bz);
			}
			TreeMap<Integer, TreeMap<Integer, Integer>> chunks = new TreeMap<>();
			TreeMap<Integer, List<int[]>> downs = new TreeMap<>();
			LongOpenHashSet keys = new LongOpenHashSet();
			for (var m : p.blocks) keys.addAll(m.keySet());
			int low = 9999;
			for (long x : keys) low = Math.min(low, BlockPos.getY(x));
			for (long x : p.down.keySet()) low = Math.min(low, BlockPos.getY(x));
			for (long x : keys) {
				int[] v = new int[3];
				boolean any = false;
				for (int b = 0; b < 3; b++) {
					BlockState z = p.blocks[b].get(x);
					boolean same = z == null || (b == 0 ? z == solid : b == 1 ? z.isAir() : z == wet);
					v[b] = same ? 65535 : PackExport.id(z);
					any |= !same;
				}
				if (!any) continue;
				int rx = BlockPos.getX(x) - bx, rz = BlockPos.getZ(x) - bz, y = BlockPos.getY(x) - low, t = tuple(v[0], v[1], v[2]);
				if (y > 511 || t > 32767) throw new IllegalStateException("zu groß: " + type);
				chunks.computeIfAbsent((rz >> 4) + 128 << 8 | (rx >> 4) + 128, z -> new TreeMap<>()).put(y << 8 | (rz & 15) << 4 | rx & 15, t);
			}
			for (var e : p.down.entrySet()) {
				long x = e.getKey();
				int rx = BlockPos.getX(x) - bx, rz = BlockPos.getZ(x) - bz, key = (rz >> 4) + 128 << 8 | (rx >> 4) + 128;
				chunks.computeIfAbsent(key, z -> new TreeMap<>());
				downs.computeIfAbsent(key, z -> new ArrayList<>()).add(new int[]{BlockPos.getY(x) - low << 8 | (rz & 15) << 4 | rx & 15, PackExport.id(e.getValue())});
			}
			w.writeShort(low);
			w.writeShort(chunks.size());
			for (var e : chunks.entrySet()) {
				w.writeByte((e.getKey() & 255) - 128);
				w.writeByte((e.getKey() >> 8) - 128);
				List<int[]> d = downs.getOrDefault(e.getKey(), List.of());
				w.writeShort(d.size());
				w.writeInt(e.getValue().size());
				for (int[] x : d) {
					w.writeInt(x[0]);
					w.writeInt(x[1]);
				}
				for (var x : e.getValue().entrySet()) w.writeInt(x.getKey() << 15 | x.getValue());
			}
		}
	}

	/** Ein flacher Boden; merkt sich, wo nach der Höhe gefragt wurde */
	private final class Generator extends ChunkGenerator {
		private final Take take;

		Generator(Take take, BiomeSource source) {
			super(source);
			this.take = take;
		}

		@Override
		protected MapCodec<? extends ChunkGenerator> codec() {
			throw new IllegalStateException();
		}

		@Override
		public CompletableFuture<ChunkAccess> buildTerrain(ChunkAccess c, Blender b, RandomState r, StructureManager s, BiomeManager m, WorldGenRegion w, Set<Holder<Biome>> q) {
			throw new IllegalStateException();
		}

		@Override
		public void spawnOriginalMobs(WorldGenRegion r) {
		}

		@Override
		public int getGenDepth() {
			return set.noiseSettings().height();
		}

		@Override
		public int getSeaLevel() {
			return set.seaLevel();
		}

		@Override
		public int getMinY() {
			return set.noiseSettings().minY();
		}

		@Override
		public int getBaseHeight(int x, int z, Heightmap.Types t, LevelHeightAccessor h, RandomState r) {
			take.asked.add(new int[]{x, z});
			return FLAT;
		}

		@Override
		public NoiseColumn getBaseColumn(int x, int z, LevelHeightAccessor h, RandomState r) {
			take.asked.add(new int[]{x, z});
			BlockState[] c = new BlockState[level.getHeight()];
			Arrays.setAll(c, i -> i + level.getMinY() < FLAT ? solid : Blocks.AIR.defaultBlockState());
			return new NoiseColumn(level.getMinY(), c);
		}

		@Override
		public void addDebugScreenInfo(List<String> l, RandomState r, BlockPos p, SamplerContext s) {
		}
	}
}
