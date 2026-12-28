package simon.pyridgen;

import com.google.common.collect.ImmutableList;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Proxy;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.Predicate;
import java.util.stream.Collectors;
import net.minecraft.tags.BlockTags;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.DoubleTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.resources.Identifier;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.util.Mth;
import net.minecraft.util.ProblemReporter;
import net.minecraft.util.RandomSource;
import net.minecraft.world.RandomizableContainer;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntitySpawnReason;
import net.minecraft.world.entity.EntitySpawnRequest;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.EntityTypes;
import net.minecraft.world.entity.Mob;
import net.minecraft.world.entity.boss.enderdragon.EndCrystal;
import net.minecraft.world.entity.monster.Shulker;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.WorldGenLevel;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.EntityBlock;
import net.minecraft.world.level.block.entity.BeehiveBlockEntity;
import net.minecraft.world.level.block.entity.BlockEntity;
import net.minecraft.world.level.block.entity.BrushableBlockEntity;
import net.minecraft.world.level.block.entity.SpawnerBlockEntity;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.levelgen.RandomSupport;
import net.minecraft.world.level.levelgen.WorldgenRandom;
import net.minecraft.world.level.levelgen.XoroshiroRandomSource;
import net.minecraft.world.level.levelgen.feature.EndSpikeFeature;
import net.minecraft.world.level.levelgen.structure.BoundingBox;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.level.levelgen.structure.StructureStart;
import net.minecraft.world.level.levelgen.structure.structures.BuriedTreasureStructure;
import net.minecraft.world.level.levelgen.structure.structures.JigsawStructure;
import net.minecraft.world.level.material.FluidState;
import net.minecraft.world.level.storage.TagValueInput;
import net.minecraft.world.level.storage.loot.BuiltInLootTables;
import org.jspecify.annotations.Nullable;

/**
 * Beute, Spawner und Bewohner eines Chunks aus Zig. Erst, wenn er in die Simulationsdistanz kommt:
 * vorher sieht man nur Blöcke, und mehr braucht es nicht. Läuft auf dem Faden des Servers.
 */
public final class Contents {
	/** Höchstens so viel eines Ticks */
	private static final long MOST = 5_000_000;
	private static long tick, spent;
	private final ServerLevel level;
	private final LevelChunk chunk;
	private final Set<BlockPos> done = new HashSet<>();

	private Contents(ServerLevel level, LevelChunk chunk) {
		this.level = level;
		this.chunk = chunk;
	}

	/** Jeden Tick für jeden Chunk in der Simulationsdistanz */
	public static void tick(ServerLevel level, LevelChunk chunk, @Nullable Source source) {
		if (source == null || !chunk.hasAttached(Pyridgen.BARE)) return;
		long now = level.getServer().getTickCount();
		if (now != tick) {
			tick = now;
			spent = 0;
		}
		if (spent > MOST || !source.ready()) return;
		long t = System.nanoTime();
		chunk.removeAttached(Pyridgen.BARE); // zuerst: scheitert etwas, soll es nicht jeden Tick wieder scheitern
		chunk.markUnsaved();
		new Contents(level, chunk).run(source);
		spent += System.nanoTime() - t;
	}

	private void run(Source source) {
		ChunkPos at = chunk.getPos();
		WorldgenRandom random = new WorldgenRandom(new XoroshiroRandomSource(RandomSupport.generateUniqueSeed()));
		long seed = random.setDecorationSeed(level.getSeed(), at.getMinBlockX(), at.getMinBlockZ());
		boolean treasure = false;
		if (!chunk.getAllReferences().isEmpty()) {
			var registry = level.registryAccess().lookupOrThrow(Registries.STRUCTURE);
			Map<Integer, List<Structure>> steps = registry.stream().collect(Collectors.groupingBy(s -> s.step().ordinal()));
			BoundingBox area = new BoundingBox(at.getMinBlockX(), level.getMinY() + 1, at.getMinBlockZ(), at.getMaxBlockX(), level.getMaxY(), at.getMaxBlockZ());
			WorldGenLevel ghost = null;
			for (var step : steps.entrySet()) {
				int index = 0;
				for (Structure s : step.getValue()) {
					random.setFeatureSeed(seed, index++, step.getKey());
					if (!chunk.getAllReferences().containsKey(s)) continue;
					for (StructureStart start : level.structureManager().startsForStructure(at.x(), at.z(), s)) try {
						if (s instanceof JigsawStructure) {
							if (ghost == null) ghost = (WorldGenLevel)Proxy.newProxyInstance(Contents.class.getClassLoader(), new Class<?>[]{WorldGenLevel.class}, ghost());
							start.placeInChunk(ghost, level.structureManager(), level.getChunkSource().getGenerator(), random, area, at);
						} else if (s instanceof BuriedTreasureStructure) treasure = true;
						else if (Recorder.recorded(s)) source.contents(start, this);
					} catch (RuntimeException e) {
						Pyridgen.LOGGER.warn("Pyridgen: Inhalt von {} in {} unvollständig", registry.getKey(s), at, e);
					}
				}
			}
		}
		for (BlockPos p : ImmutableList.copyOf(chunk.getBlockEntitiesPos())) if (!done.contains(p)) rest(p, treasure);
		for (BlockPos p : done) {
			BlockEntity e = chunk.getBlockEntity(p);
			if (e != null) e.setChanged();
			level.getChunkSource().blockChanged(p);
		}
		EndSpikeFeature.EndSpike spike = spike(level, at);
		if (spike != null) crystal(spike);
	}

	// ------------------------------------------------------------ Merkmale

	/** Was zu keinem Bauwerk gehört, haben Merkmale gesetzt: Verliese, Bienennester, Wüstenbrunnen */
	private void rest(BlockPos p, boolean treasure) {
		RandomSource r = RandomSource.create(p.asLong() ^ level.getSeed());
		BlockEntity e = chunk.getBlockEntity(p);
		if (e instanceof RandomizableContainer c && chunk.getBlockState(p).is(Blocks.CHEST) && c.getLootTable() == null) c.setLootTable(treasure ? BuiltInLootTables.BURIED_TREASURE : BuiltInLootTables.SIMPLE_DUNGEON, r.nextLong());
		else if (e instanceof SpawnerBlockEntity s) s.setEntityId(List.<EntityType<?>>of(EntityTypes.SKELETON, EntityTypes.ZOMBIE, EntityTypes.ZOMBIE, EntityTypes.SPIDER).get(r.nextInt(4)), r);
		else if (e instanceof BeehiveBlockEntity b && b.isEmpty()) for (int n = 2 + r.nextInt(2); n > 0; n--) b.storeBee(BeehiveBlockEntity.Occupant.create(r.nextInt(599)));
		else if (e instanceof BrushableBlockEntity b) b.setLootTable(BuiltInLootTables.DESERT_WELL_ARCHAEOLOGY, r.nextLong());
		else return;
		done.add(p);
	}

	/** Säule des Endes, deren Mitte in diesem Chunk steht */
	static EndSpikeFeature.@Nullable EndSpike spike(ServerLevel level, ChunkPos at) {
		if (level.dimension() != Level.END || Math.abs(at.x()) > 8 || Math.abs(at.z()) > 8) return null;
		for (EndSpikeFeature.EndSpike s : EndSpikeFeature.getSpikesForLevel(level)) if (s.isCenterWithinChunk(at.getWorldPosition())) return s;
		return null;
	}

	private void crystal(EndSpikeFeature.EndSpike s) {
		if (!chunk.getBlockState(new BlockPos(s.getCenterX(), s.getHeight(), s.getCenterZ())).is(Blocks.BEDROCK)) return;
		EndCrystal c = EntityTypes.END_CRYSTAL.create(level, EntitySpawnReason.STRUCTURE);
		if (c == null) return;
		c.snapTo(s.getCenterX() + 0.5, s.getHeight() + 1, s.getCenterZ() + 0.5, level.getRandom().nextFloat() * 360, 0);
		level.addFreshEntity(c);
	}

	// ------------------------------------------------------------ aufgenommene Fassungen

	private boolean inside(BlockPos p) {
		return p.getX() >> 4 == chunk.getPos().x() && p.getZ() >> 4 == chunk.getPos().z();
	}

	private @Nullable BlockEntity entity(BlockPos p) {
		BlockEntity e = chunk.getBlockEntity(p);
		BlockState s = chunk.getBlockState(p);
		if (e != null || !(s.getBlock() instanceof EntityBlock b)) return e;
		e = b.newBlockEntity(p, s);
		if (e != null) level.setBlockEntity(e);
		return e;
	}

	void body(BlockPos p, CompoundTag tag) {
		if (!inside(p)) return;
		BlockEntity e = entity(p);
		if (e == null || !e.typeHolder().is(Identifier.parse(tag.getStringOr("id", "minecraft:air")))) return;
		CompoundTag t = tag.copy();
		if (t.contains("LootTable")) t.putLong("LootTableSeed", RandomSource.create(p.asLong() ^ level.getSeed()).nextLong());
		load(e, t);
		done.add(p);
	}

	private void load(BlockEntity e, CompoundTag t) {
		try (ProblemReporter.ScopedCollector reporter = new ProblemReporter.ScopedCollector(e.problemPath(), Pyridgen.LOGGER)) {
			e.loadWithComponents(TagValueInput.create(reporter, level.registryAccess(), t));
		}
	}

	void being(CompoundTag tag, double x, double y, double z) {
		if (!inside(BlockPos.containing(x, y, z))) return;
		CompoundTag t = tag.copy();
		ListTag from = t.getListOrEmpty("Pos"), pos = new ListTag();
		double dx = x - from.getDoubleOr(0, 0), dy = y - from.getDoubleOr(1, 0), dz = z - from.getDoubleOr(2, 0);
		for (double v : new double[]{x, y, z}) pos.add(DoubleTag.valueOf(v));
		t.put("Pos", pos);
		t.getIntArray("block_pos").ifPresent(b -> t.putIntArray("block_pos", new int[]{b[0] + (int)Math.round(dx), b[1] + (int)Math.round(dy), b[2] + (int)Math.round(dz)}));
		if (t.contains("LootTable")) t.putLong("LootTableSeed", level.getRandom().nextLong());
		Entity e = EntityType.loadEntityRecursive(t, level, new EntitySpawnRequest(EntitySpawnReason.STRUCTURE, false), q -> {
			q.setUUID(Mth.createInsecureUUID(level.getRandom()));
			return q;
		});
		if (e == null) return;
		// Ausrüstung, Fell usw. jedes Mal neu würfeln
		if (e instanceof Mob m && !(e instanceof Shulker)) m.finalizeSpawn(level, level.getCurrentDifficultyAt(m.blockPosition()), EntitySpawnReason.STRUCTURE, null);
		level.addFreshEntityWithPassengers(e);
	}

	// ------------------------------------------------------------ Bauteile aus Vorlagen

	/**
	 * Eine Welt, in die Minecraft das Bauwerk noch einmal setzt, ohne dass sich ein Block ändert. Wo schon der gleiche Block
	 * steht, bekommt es dessen Innenleben und füllt es; Wesen kommen in die echte Welt.
	 */
	private InvocationHandler ghost() {
		Map<BlockPos, BlockState> over = new HashMap<>();
		return (p, m, a) -> {
			switch (m.getName()) {
				case "getBlockState": return look(over, (BlockPos)a[0]);
				case "getFluidState": return look(over, (BlockPos)a[0]).getFluidState();
				case "isStateAtPosition": {
					@SuppressWarnings("unchecked") Predicate<BlockState> q = (Predicate<BlockState>)a[1];
					return q.test(look(over, (BlockPos)a[0]));
				}
				case "isFluidAtPosition": {
					@SuppressWarnings("unchecked") Predicate<FluidState> q = (Predicate<FluidState>)a[1];
					return q.test(look(over, (BlockPos)a[0]).getFluidState());
				}
				case "setBlock", "setBlockAndUpdate", "removeBlock": {
					BlockPos at = ((BlockPos)a[0]).immutable();
					BlockState s = m.getName().equals("removeBlock") ? Blocks.AIR.defaultBlockState() : (BlockState)a[1];
					over.put(at, s);
					if (s.hasBlockEntity() && inside(at) && chunk.getBlockState(at).is(s.getBlock()) && entity(at) != null) done.add(at);
					return true;
				}
				case "getBlockEntity": {
					BlockPos at = (BlockPos)a[0];
					BlockEntity e = done.contains(at) ? chunk.getBlockEntity(at) : null;
					return a.length == 1 ? e : e != null && e.getType() == a[1] ? Optional.of(e) : Optional.empty();
				}
				case "getHeight":
					if (a == null || a.length != 3) break;
					return near((int)a[1] >> 4, (int)a[2] >> 4) == null ? level.getMinY() : level.getHeight(live((Heightmap.Types)a[0]), (int)a[1], (int)a[2]);
				case "getHeightmapPos":
					if (near(((BlockPos)a[1]).getX() >> 4, ((BlockPos)a[1]).getZ() >> 4) == null) return ((BlockPos)a[1]).atY(level.getMinY());
					return level.getHeightmapPos(live((Heightmap.Types)a[0]), (BlockPos)a[1]);
				case "ensureCanWrite": return inside((BlockPos)a[0]);
				case "scheduleTick", "blockUpdated", "updateNeighborsAt", "neighborShapeChanged", "setCurrentlyGenerating", "levelEvent", "gameEvent", "playSound": return m.getReturnType() == boolean.class ? false : null;
				case "toString": return "Pyridgen Inhalt";
				case "hashCode": return System.identityHashCode(p);
				case "equals": return p == a[0];
			}
			if (m.isDefault()) return InvocationHandler.invokeDefault(p, m, a);
			try {
				return m.invoke(level, a);
			} catch (InvocationTargetException e) {
				throw e.getCause();
			}
		};
	}

	/** Höhenkarten der Erzeugung führt ein fertiger Chunk nicht */
	private static Heightmap.Types live(Heightmap.Types t) {
		return switch (t) {
			case WORLD_SURFACE_WG -> Heightmap.Types.WORLD_SURFACE;
			case OCEAN_FLOOR_WG -> Heightmap.Types.OCEAN_FLOOR;
			default -> t;
		};
	}

	private @Nullable LevelChunk near(int cx, int cz) {
		return cx == chunk.getPos().x() && cz == chunk.getPos().z() ? chunk : level.getChunkSource().getChunkNow(cx, cz);
	}

	private BlockState look(Map<BlockPos, BlockState> over, BlockPos p) {
		BlockState s = over.get(p);
		if (s != null) return s;
		LevelChunk c = near(p.getX() >> 4, p.getZ() >> 4);
		if (c == null) return Blocks.AIR.defaultBlockState();
		s = c.getBlockState(p);
		// Geschützte Blöcke (Truhen, Spawner) überspringt manche Vorlage; hier stehen sie nur, weil sie schon einmal gesetzt wurde
		return s.hasBlockEntity() && s.is(BlockTags.FEATURES_CANNOT_REPLACE) ? Blocks.AIR.defaultBlockState() : s;
	}
}
