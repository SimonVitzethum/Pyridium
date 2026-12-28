package simon.pyridgen;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.mojang.datafixers.util.Pair;
import com.mojang.serialization.JsonOps;
import java.io.IOException;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Supplier;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.core.Holder;
import net.minecraft.core.Registry;
import net.minecraft.core.registries.Registries;
import net.minecraft.resources.Identifier;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.util.CubicSpline;
import net.minecraft.world.level.EmptyBlockGetter;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeManager;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.biome.Climate;
import net.minecraft.world.level.biome.FeatureSorter;
import net.minecraft.world.level.biome.MultiNoiseBiomeSource;
import net.minecraft.world.level.biome.TheEndBiomeSource;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.SupportType;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.ChunkGenerator;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.levelgen.LegacyRandomSource;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import net.minecraft.world.level.levelgen.NoiseGeneratorSettings;
import net.minecraft.world.level.levelgen.NoiseRouter;
import net.minecraft.world.level.levelgen.Noises;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.VerticalAnchor;
import net.minecraft.world.level.levelgen.WorldgenRandom;
import net.minecraft.world.level.levelgen.densityfunction.DensityFunction;
import net.minecraft.world.level.levelgen.densityfunction.DensitySampler;
import net.minecraft.world.level.levelgen.densityfunction.op.upscale.UpscaleFunction;
import net.minecraft.world.level.levelgen.material.MaterialSystem;
import net.minecraft.world.level.levelgen.material.condition.*;
import net.minecraft.world.level.levelgen.material.rule.*;
import net.minecraft.world.level.levelgen.placement.PlacedFeature;
import net.minecraft.world.level.levelgen.synth.GradientNoise;
import net.minecraft.world.level.levelgen.synth.Noise;
import net.minecraft.world.level.levelgen.synth.NoiseStack;
import net.minecraft.world.level.levelgen.synth.NormalNoise;
import net.minecraft.world.level.material.FluidState;

/**
 * Was von Startwert und Einstellungen einer Dimension abhängt: die Dichteformeln als Graph, Klimapunkte,
 * Oberflächenregeln, Rauschen und Zustände. Unbekanntes führt zu einer Ausnahme; dann erzeugt Minecraft die Welt selbst.
 */
final class WorldExport {
	private final IdentityHashMap<Object, Integer> ids = new IdentityHashMap<>();
	private final StringBuilder out = new StringBuilder();
	private final Set<String> noises = new HashSet<>(), randoms = new HashSet<>();
	private final ServerLevel level;
	private final NoiseGeneratorSettings set;
	private final RandomState state;
	private final VerticalAnchor.Context context;
	private final List<Holder.Reference<Biome>> biomes;
	private int next;

	private WorldExport(ServerLevel level, NoiseBasedChunkGenerator generator) {
		this.level = level;
		set = generator.generatorSettings().value();
		state = level.getChunkSource().randomState();
		context = VerticalAnchor.Context.from(generator, level);
		biomes = level.registryAccess().lookupOrThrow(Registries.BIOME).listElements().toList();
		if (biomes.size() > 127) throw new IllegalStateException(biomes.size() + " Biome sind zu viele");
	}

	static void run(ServerLevel level, NoiseBasedChunkGenerator generator, Path pack, Path dir) throws Exception {
		WorldExport e = new WorldExport(level, generator);
		e.graph(generator);
		Files.writeString(dir.resolve("export.txt"), e.out);
		Path blocks = PackExport.blocks(pack);
		for (String n : List.of("states.txt", "states2.txt", "licht.txt")) Files.copy(blocks.resolve(n), dir.resolve(n));
		e.out.setLength(0);
		e.featureNoises(pack);
		Files.writeString(dir.resolve("rauschen.txt"), e.out);
		Files.writeString(dir.resolve("reihe.txt"), e.order(generator));
	}

	// ------------------------------------------------------------ Formeln

	private String val(Object v) throws Exception {
		if (v == null) return "null";
		if (v instanceof Float f) return "f" + Integer.toHexString(Float.floatToRawIntBits(f));
		if (v instanceof Double d) return "d" + Long.toHexString(Double.doubleToRawLongBits(d));
		if (v instanceof Integer i) return "i" + i;
		if (v instanceof Noise n) return "n" + noise(n);
		if (v instanceof DensitySampler s) return "s" + node(s);
		if (v instanceof Enum<?> e) return "e" + e.name();
		if (v instanceof Boolean b) return "i" + (b ? 1 : 0);
		if (v instanceof float[] a) {
			StringBuilder b = new StringBuilder("F" + a.length);
			for (float x : a) b.append(',').append(Integer.toHexString(Float.floatToRawIntBits(x)));
			return b.toString();
		}
		if (v instanceof DensitySampler[] a) {
			StringBuilder b = new StringBuilder("S" + a.length);
			for (DensitySampler x : a) b.append(',').append(node(x));
			return b.toString();
		}
		return "?" + v.getClass().getName().replace(' ', '_');
	}

	private int line(CharSequence text) {
		int id = next++;
		out.append(id).append(' ').append(text).append('\n');
		return id;
	}

	private int noise(Noise n) throws Exception {
		Integer known = ids.get(n);
		if (known != null) return known;
		StringBuilder b = new StringBuilder();
		if (n instanceof NoiseStack) {
			Object[] layers = (Object[])Reflect.get(n, NoiseStack.class, "layers");
			b.append("stack ").append(layers.length);
			for (Object l : layers) {
				Class<?> c = l.getClass();
				b.append(' ').append(noise((Noise)Reflect.get(l, c, "noise"))).append(' ').append(val(Reflect.get(l, c, "frequency"))).append(' ').append(val(Reflect.get(l, c, "amplitude")));
			}
		} else {
			String type = n.getClass().getSimpleName();
			boolean smeared = type.equals("SmearedPerlinNoise");
			b.append(smeared ? "smeared" : switch (type) {
				case "PerlinNoise" -> "perlin";
				case "SimplexNoise" -> "simplex";
				default -> throw new IllegalStateException("Rauschen " + n.getClass());
			});
			for (String k : List.of("offsetX", "offsetY", "offsetZ")) b.append(' ').append(val(Reflect.get(n, GradientNoise.class, k)));
			b.append(' ').append(smeared ? val(Reflect.get(n, n.getClass(), "fudgeYScale")) : "d0").append(' ');
			for (byte p : (byte[])Reflect.get(n, GradientNoise.class, "perms")) b.append(String.format("%02x", p & 255));
		}
		int id = line(b);
		ids.put(n, id);
		return id;
	}

	private int spline(Object s) throws Exception {
		StringBuilder b = new StringBuilder();
		if (s instanceof CubicSpline.Constant<?> c) b.append("sconst ").append(val(c.value()));
		else {
			CubicSpline.Multipoint<?> m = (CubicSpline.Multipoint<?>)s;
			b.append("spline ").append(val(Reflect.get(m.coordinate(), m.coordinate().getClass(), "sampler"))).append(' ').append(val(m.locations())).append(' ').append(val(m.derivatives()));
			for (Object v : m.values()) b.append(' ').append(spline(v));
		}
		return line(b);
	}

	private int node(DensitySampler s) throws Exception {
		Integer known = ids.get(s);
		if (known != null) return known;
		Class<?> c = s.getClass();
		String name = c.getName().substring(c.getName().lastIndexOf('.') + 1);
		StringBuilder b = new StringBuilder(name);
		if (name.equals("SplineFunction$Sampler")) b.append(' ').append(spline(Reflect.get(s, c, "spline")));
		else if (name.equals("UpscaleFunction$Sampler")) {
			UpscaleFunction.Axis x = (UpscaleFunction.Axis)Reflect.get(s, c, "x"), y = (UpscaleFunction.Axis)Reflect.get(s, c, "y"), z = (UpscaleFunction.Axis)Reflect.get(s, c, "z");
			if (!x.equals(z) || x.mode() != UpscaleFunction.Mode.INTERPOLATE_LINEAR || y.mode() != UpscaleFunction.Mode.INTERPOLATE_LINEAR) throw new IllegalStateException("Vergrößerung " + s);
			b = new StringBuilder("InterpolatedFunction$Sampler input=").append(val(Reflect.get(s, c, "input"))).append(" cellSizeXz=i").append(x.cellSize()).append(" cellSizeY=i").append(y.cellSize());
		} else for (Field f : c.getDeclaredFields()) if (!Modifier.isStatic(f.getModifiers())) {
			f.setAccessible(true);
			b.append(' ').append(f.getName()).append('=').append(val(f.get(s)));
		}
		int id = line(b);
		ids.put(s, id);
		return id;
	}

	private int node(DensityFunction f) throws Exception {
		return node(state.getSampler(f));
	}

	private static String factory(Object f) throws Exception {
		StringBuilder b = new StringBuilder(f.getClass().getSimpleName());
		for (Field x : f.getClass().getDeclaredFields()) if (!Modifier.isStatic(x.getModifiers())) {
			x.setAccessible(true);
			b.append(' ').append(Long.toHexString((Long)x.get(f)));
		}
		return b.toString();
	}

	private String random(String id) throws Exception {
		if (randoms.add(id)) out.append("rand ").append(id).append(' ').append(factory(state.getOrCreateRandomFactory(Identifier.parse(id)))).append('\n');
		return id;
	}

	private String noise(ResourceKey<NormalNoise> k) throws Exception {
		String id = k.identifier().toString();
		if (noises.add(id)) {
			int n = noise(state.getOrCreateNoise(k));
			out.append("noise ").append(id).append(' ').append(n).append('\n');
		}
		return id;
	}

	// ------------------------------------------------------------ Oberfläche

	private String rule(MaterialRule r) throws Exception {
		return switch (r) {
			case MaterialRule.HolderHolder h -> rule(h.holder().value());
			case BlockRule b -> "B " + PackExport.id(b.resultState());
			case SequenceRule q -> {
				StringBuilder b = new StringBuilder("S " + q.sequence().size());
				for (MaterialRule x : q.sequence()) b.append(' ').append(rule(x));
				yield b.toString();
			}
			case ConditionRule c -> "C " + condition(c.ifTrue()) + " " + rule(c.thenRun());
			case BandlandsRule l -> "L";
			case OreVeinRule v -> "V " + PackExport.id(v.oreBlock()) + " " + PackExport.id(v.rawOreBlock()) + " " + PackExport.id(v.fillerBlock()) + " " + val(v.rawOreChance()) + " "
				+ node(v.density()) + " " + node(v.richness()) + " " + node(v.fillerGap());
			default -> throw new IllegalStateException("Regel " + r.getClass());
		};
	}

	/** Woraus Gestein besteht, wo keine andere Regel greift: das letzte, bedingungslose Glied der Regeln */
	static BlockState solid(NoiseGeneratorSettings set) {
		MaterialRule r = set.materialRule().value();
		while (true) switch (r) {
			case MaterialRule.HolderHolder h -> r = h.holder().value();
			case SequenceRule q when !q.sequence().isEmpty() -> r = q.sequence().getLast();
			case BlockRule b -> {
				return b.resultState();
			}
			default -> throw new IllegalStateException("Grundgestein " + r.getClass());
		}
	}

	private static int bit(boolean b) {
		return b ? 1 : 0;
	}

	private String condition(MaterialCondition c) throws Exception {
		return switch (c) {
			case MaterialCondition.HolderHolder h -> condition(h.holder().value());
			case NotCondition n -> "not " + condition(n.target());
			case BiomeCondition b -> {
				StringBuilder q = new StringBuilder("bio " + b.biomes().size());
				for (Holder<Biome> x : b.biomes()) q.append(' ').append(biomes.indexOf(x));
				yield q.toString();
			}
			case NoiseThresholdCondition n -> "noise " + noise(n.noise()) + " " + val(n.minThreshold()) + " " + val(n.maxThreshold()) + " " + bit(n.is3d());
			case VerticalGradientCondition v -> "vg " + random(v.randomName().toString()) + " " + v.trueAtAndBelow().resolveY(context) + " " + v.falseAtAndAbove().resolveY(context);
			case WaterCondition w -> "water " + w.offset() + " " + w.surfaceDepthMultiplier() + " " + bit(w.addStoneDepth());
			case YCondition y -> "y " + y.anchor().resolveY(context) + " " + y.surfaceDepthMultiplier() + " " + bit(y.addStoneDepth());
			case StoneDepthCondition d -> "depth " + d.offset() + " " + bit(d.addSurfaceDepth()) + " " + d.secondaryDepthRange() + " " + bit(d.surfaceType().name().equals("CEILING"));
			case HoleCondition h -> "hole";
			case SteepCondition h -> "steep";
			case AbovePreliminarySurfaceCondition h -> "above";
			case TemperatureCondition h -> "temp";
			default -> throw new IllegalStateException("Bedingung " + c.getClass());
		};
	}

	// ------------------------------------------------------------ export.txt

	@SuppressWarnings("unchecked")
	private void graph(NoiseBasedChunkGenerator generator) throws Exception {
		long seed = level.getSeed();
		BiomeSource source = generator.getBiomeSource();
		if (!(source instanceof MultiNoiseBiomeSource) && !(source instanceof TheEndBiomeSource)) throw new IllegalStateException("Biomquelle " + source.getClass());
		out.append("set ").append(set.noiseSettings().minY()).append(' ').append(set.noiseSettings().height()).append(' ').append(set.seaLevel()).append(' ').append(PackExport.id(solid(set))).append(' ')
			.append(PackExport.id(set.defaultFluid())).append(' ').append(Long.toHexString(seed)).append(' ').append(Long.toHexString(BiomeManager.obfuscateSeed(seed))).append(' ')
			.append(PackExport.id(Blocks.LAVA.defaultBlockState())).append('\n');
		NoiseRouter r = set.noiseRouter();
		Map<String, DensityFunction> roots = new LinkedHashMap<>();
		roots.put("final", r.finalDensity());
		roots.put("temperature", r.temperature());
		roots.put("vegetation", r.vegetation());
		roots.put("continents", r.continents());
		roots.put("erosion", r.erosion());
		roots.put("depth", r.depth());
		roots.put("ridges", r.ridges());
		roots.put("chunk_surface", r.chunkSurfaceLevel());
		if (set.aquifers().isPresent()) {
			var q = set.aquifers().get();
			roots.put("barrier", q.barrierNoise());
			roots.put("floodedness", q.fluidLevelFloodednessNoise());
			roots.put("spread", q.fluidLevelSpreadNoise());
			roots.put("lava", q.lavaNoise());
			roots.put("exclusion", q.exclusion());
			roots.put("surface_level", q.surfaceLevel());
			random("minecraft:aquifer");
		}
		for (var e : roots.entrySet()) {
			int n = node(e.getValue());
			out.append("root ").append(e.getKey()).append(' ').append(n).append('\n');
		}
		random("minecraft:ore");
		Object surface = state.materialSystem();
		out.append("rand system ").append(factory(Reflect.get(surface, MaterialSystem.class, "noiseRandom"))).append('\n');
		for (var k : List.of(Noises.CLAY_BANDS_OFFSET, Noises.SURFACE, Noises.SURFACE_SECONDARY, Noises.BADLANDS_PILLAR, Noises.BADLANDS_PILLAR_ROOF, Noises.BADLANDS_SURFACE, Noises.ICEBERG_PILLAR,
			Noises.ICEBERG_PILLAR_ROOF, Noises.ICEBERG_SURFACE)) noise(k);
		out.append("bands");
		for (BlockState x : (BlockState[])Reflect.get(surface, MaterialSystem.class, "clayBands")) out.append(' ').append(PackExport.id(x));
		out.append('\n');
		for (int k = 0; k < biomes.size(); k++) {
			Biome b = biomes.get(k).value();
			Object climate = Reflect.get(b, Biome.class, "climateSettings");
			out.append("biome ").append(k).append(' ').append(biomes.get(k).key().identifier()).append(' ').append(val(b.getBaseTemperature())).append(' ').append(bit(b.hasPrecipitation())).append(' ')
				.append(Reflect.get(climate, climate.getClass(), "temperatureModifier")).append('\n');
		}
		if (source instanceof MultiNoiseBiomeSource) {
			var list = (Climate.ParameterList<Holder<Biome>>)Reflect.call(source, MultiNoiseBiomeSource.class, "parameters");
			for (Pair<Climate.ParameterPoint, Holder<Biome>> p : list.values()) {
				Climate.ParameterPoint q = p.getFirst();
				out.append("clim");
				for (Climate.Parameter x : List.of(q.temperature(), q.humidity(), q.continentalness(), q.erosion(), q.depth(), q.weirdness())) out.append(' ').append(x.min()).append(' ').append(x.max());
				out.append(' ').append(q.offset()).append(' ').append(biomes.indexOf(p.getSecond())).append('\n');
			}
		}
		String text = rule(set.materialRule().value());
		out.append("rule ").append(text).append('\n');
	}

	// ------------------------------------------------------------ Zustände

	/** Gilt für alle Welten mit denselben Blöcken */
	static void states(Path dir) throws IOException {
		StringBuilder a = new StringBuilder(), b = new StringBuilder(), l = new StringBuilder();
		EmptyBlockGetter none = EmptyBlockGetter.INSTANCE;
		BlockPos o = BlockPos.ZERO;
		for (BlockState x : Block.BLOCK_STATE_REGISTRY) {
			FluidState f = x.getFluidState();
			a.append(x.toString().replace("Block{", "").replace("}", "")).append(' ').append(x.isAir() ? 'a' : !f.isEmpty() ? 'f' : 's').append(x.is(BlockTags.UNCARVABLE) ? 'u' : '-')
				.append(Heightmap.Types.OCEAN_FLOOR_WG.isOpaque().test(x) ? 'm' : '-').append(x == x.getBlock().defaultBlockState() ? 'd' : '-').append(x.canBeReplaced() ? 'r' : '-')
				.append(x.isFaceSturdy(none, o, Direction.UP) ? 'U' : '-').append(x.isFaceSturdy(none, o, Direction.DOWN) ? 'D' : '-').append(x.isSolidRender() ? 'o' : '-')
				.append(f.is(net.minecraft.world.level.material.Fluids.WATER) ? 'w' : '-').append(x.useShapeForLightOcclusion() ? 'h' : '-').append(' ').append(x.getLightEmission()).append(' ')
				.append(x.getLightDampening()).append('\n');
			b.append(x.isSolid() ? 's' : '-').append(Heightmap.Types.MOTION_BLOCKING.isOpaque().test(x) ? 'b' : '-').append(Heightmap.Types.MOTION_BLOCKING_NO_LEAVES.isOpaque().test(x) ? 'n' : '-');
			for (Direction d : new Direction[]{Direction.NORTH, Direction.SOUTH, Direction.WEST, Direction.EAST}) b.append(x.isFaceSturdy(none, o, d) ? 'x' : '-');
			b.append(f.isEmpty() ? '-' : f.is(FluidTags.WATER) ? (f.isSource() ? 'w' : 'W') : f.is(FluidTags.LAVA) ? (f.isSource() ? 'l' : 'L') : '?').append(x.isCollisionShapeFullBlock(none, o) ? 'c' : '-')
				.append(Block.isFaceFull(x.getCollisionShape(none, o), Direction.UP) ? 'k' : '-').append(x.isFaceSturdy(none, o, Direction.UP, SupportType.CENTER) ? 'U' : '-')
				.append(x.isFaceSturdy(none, o, Direction.DOWN, SupportType.CENTER) ? 'D' : '-').append(x.liquid() ? 'q' : o.above().equals(x.getPostProcessPos(none, o)) ? 'a' : '-').append(' ');
			for (Class<?> c = x.getBlock().getClass(); c != Block.class; c = c.getSuperclass()) b.append(c.getSimpleName()).append('<');
			b.append('\n');
			l.append(x.getLightDampening()).append(' ').append(x.getLightEmission()).append(' ').append(bit(x.useShapeForLightOcclusion())).append('\n');
		}
		Files.writeString(dir.resolve("states.txt"), a);
		Files.writeString(dir.resolve("states2.txt"), b);
		Files.writeString(dir.resolve("licht.txt"), l);
	}

	// ------------------------------------------------------------ Merkmale

	/** Rauschen, das Merkmale mit festem Startwert benutzen */
	private void featureNoises(Path pack) throws Exception {
		ids.clear();
		StringBuilder names = new StringBuilder();
		Set<String> had = new HashSet<>();
		ArrayDeque<JsonElement> stack = new ArrayDeque<>();
		stack.add(JsonParser.parseString(Files.readString(pack.resolve("data.json"))));
		while (!stack.isEmpty()) {
			JsonElement e = stack.pop();
			if (e.isJsonArray()) e.getAsJsonArray().forEach(stack::add);
			if (!e.isJsonObject()) continue;
			JsonObject o = e.getAsJsonObject();
			o.entrySet().forEach(x -> stack.add(x.getValue()));
			if (!o.has("seed") || !o.get("seed").isJsonPrimitive()) continue;
			for (String k : List.of("noise", "slow_noise")) if (o.has(k)) {
				JsonObject n = o.getAsJsonObject(k);
				if (n.size() != 2) throw new IllegalStateException("Rauschen " + n);
				long seed = o.get("seed").getAsLong();
				String key = seed + ":" + n.get("base_octave").getAsInt();
				if (!had.add(key)) continue;
				NormalNoise made = NormalNoise.DIRECT_CODEC.parse(JsonOps.INSTANCE, n).getOrThrow();
				names.append("noise ").append(key).append(' ').append(noise(made.create(new WorldgenRandom(new LegacyRandomSource(seed))))).append('\n');
			}
		}
		names.append("noise geode ").append(noise(NormalNoise.createParity(-4, 1.0).create(new WorldgenRandom(new LegacyRandomSource(level.getSeed()))))).append('\n');
		out.append(names);
	}

	@SuppressWarnings("unchecked")
	private String order(ChunkGenerator generator) throws Exception {
		var list = ((Supplier<List<FeatureSorter.StepFeatureData>>)Reflect.get(generator, ChunkGenerator.class, "featuresPerStep")).get();
		Registry<PlacedFeature> registry = level.registryAccess().lookupOrThrow(Registries.PLACED_FEATURE);
		StringBuilder o = new StringBuilder();
		for (int s = 0; s < list.size(); s++) {
			List<PlacedFeature> l = list.get(s).features();
			for (int i = 0; i < l.size(); i++) {
				Identifier name = registry.getKey(l.get(i));
				if (name == null) throw new IllegalStateException("Merkmal ohne Namen");
				o.append(s).append(' ').append(i).append(' ').append(name).append('\n');
			}
		}
		return o.toString();
	}
}
