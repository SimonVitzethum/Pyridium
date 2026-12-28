package simon.pyridgen;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.BufferedOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.SharedConstants;
import net.minecraft.commands.arguments.blocks.BlockStateParser;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.core.Registry;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.core.registries.Registries;
import net.minecraft.resources.Identifier;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.packs.resources.Resource;
import net.minecraft.server.packs.resources.ResourceManager;
import net.minecraft.tags.BlockTags;
import net.minecraft.world.RandomizableContainer;
import net.minecraft.world.level.EmptyBlockGetter;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.EntityBlock;
import net.minecraft.world.level.block.FenceBlock;
import net.minecraft.world.level.block.FenceGateBlock;
import net.minecraft.world.level.block.IronBarsBlock;
import net.minecraft.world.level.block.JigsawBlock;
import net.minecraft.world.level.block.LiquidBlockContainer;
import net.minecraft.world.level.block.Mirror;
import net.minecraft.world.level.block.Rotation;
import net.minecraft.world.level.block.StairBlock;
import net.minecraft.world.level.block.WallBlock;
import net.minecraft.world.level.block.entity.JigsawBlockEntity;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureTemplate;
import net.minecraft.world.phys.shapes.BooleanOp;
import net.minecraft.world.phys.shapes.Shapes;
import net.minecraft.world.phys.shapes.VoxelShape;

/**
 * Was nur von den Datenpaketen und den Blöcken abhängt, für Zig ausgeschrieben: Merkmale, Biome, Bauwerke, Vorlagen.
 * Liegt danach unter seiner Prüfsumme auf der Platte und wird erst mit anderen Paketen neu geschrieben.
 */
final class PackExport {
	private static final List<String> DATA = List.of("biome", "block_state_provider", "carver", "feature", "placed_feature"),
		STRUCTURES = List.of("structure", "structure_set", "template_pool", "processor_list");

	private PackExport() {
	}

	static int id(BlockState s) {
		return Block.BLOCK_STATE_REGISTRY.getId(s);
	}

	/** Ordner mit den fertigen Dateien */
	static Path run(MinecraftServer server, Path cache) throws Exception {
		ResourceManager rm = server.getResourceManager();
		Map<String, Map<String, byte[]>> all = new TreeMap<>();
		for (String k : DATA) all.put(k, read(rm, "worldgen/" + k, ".json"));
		for (String k : STRUCTURES) all.put(k, read(rm, "worldgen/" + k, ".json"));
		all.put("noise_settings", read(rm, "worldgen/noise_settings", ".json"));
		all.put("nbt", read(rm, "structure", ".nbt"));
		JsonObject blocks = tags(server.registryAccess().lookupOrThrow(Registries.BLOCK), false), biomes = tags(server.registryAccess().lookupOrThrow(Registries.BIOME), false);
		MessageDigest sum = MessageDigest.getInstance("SHA-1");
		sum.update(("5 " + SharedConstants.getCurrentVersion().id()).getBytes(StandardCharsets.UTF_8));
		for (BlockState s : Block.BLOCK_STATE_REGISTRY) sum.update(s.toString().getBytes(StandardCharsets.UTF_8));
		for (var k : all.entrySet()) for (var e : k.getValue().entrySet()) {
			sum.update((k.getKey() + ' ' + e.getKey() + '\n').getBytes(StandardCharsets.UTF_8));
			sum.update(e.getValue());
		}
		JsonObject data = new JsonObject();
		for (String k : DATA) data.add(k, json(all.get(k)));
		runtimeBiomes(server.registryAccess().lookupOrThrow(Registries.BIOME), data.getAsJsonObject("biome"));
		sum.update(new Gson().toJson(data).getBytes(StandardCharsets.UTF_8));
		sorted(sum, blocks);
		sorted(sum, biomes);
		data.add("tags_block", blocks);
		data.add("tags_biome", biomes);
		byte[] text = new Gson().toJson(data).getBytes(StandardCharsets.UTF_8);
		Path dir = cache.resolve(HexFormat.of().formatHex(sum.digest(), 0, 8));
		if (Files.isRegularFile(dir.resolve("data.json"))) return dir;
		long t = System.nanoTime();
		Files.createDirectories(dir);
		turns(dir);
		shapes(dir);
		JsonObject build = new JsonObject();
		for (String k : STRUCTURES) build.add("worldgen/" + k, json(all.get(k)));
		build.add("tags/worldgen/structure", tags(server.registryAccess().lookupOrThrow(Registries.STRUCTURE), true));
		build.add("tags/worldgen/biome", tags(server.registryAccess().lookupOrThrow(Registries.BIOME), true));
		Files.writeString(dir.resolve("bau.json"), new Gson().toJson(build));
		templates(server, all.get("nbt"), dir);
		// zuletzt: erst damit gilt der Ordner als fertig
		write(dir.resolve("data.json"), text);
		Pyridgen.LOGGER.info("Pyridgen: Datenpakete ausgeschrieben in {} ms", (System.nanoTime() - t) / 1_000_000);
		return dir;
	}

	/** Wie sich die Blöcke verhalten; gilt, solange dieselben Mods in derselben Fassung laufen */
	static Path blocks(Path pack) throws Exception {
		MessageDigest sum = MessageDigest.getInstance("SHA-1");
		FabricLoader.getInstance().getAllMods().stream().map(m -> m.getMetadata().getId() + ' ' + m.getMetadata().getVersion().getFriendlyString() + '\n').sorted()
			.forEach(m -> sum.update(m.getBytes(StandardCharsets.UTF_8)));
		Path dir = pack.resolve("bloecke-" + HexFormat.of().formatHex(sum.digest(), 0, 8));
		if (Files.isDirectory(dir)) return dir;
		Path part = Files.createTempDirectory(pack, "bloecke");
		WorldExport.states(part);
		Files.move(part, dir);
		return dir;
	}

	static void write(Path to, byte[] bytes) throws IOException {
		Path part = to.resolveSibling(to.getFileName() + ".teil");
		Files.write(part, bytes);
		Files.move(part, to, StandardCopyOption.REPLACE_EXISTING);
	}

	private static Map<String, byte[]> read(ResourceManager rm, String folder, String end) throws IOException {
		Map<String, byte[]> out = new TreeMap<>();
		for (Map.Entry<Identifier, Resource> e : rm.listResources(folder, id -> id.getPath().endsWith(end)).entrySet()) {
			String p = e.getKey().getPath();
			try (InputStream in = e.getValue().open()) {
				out.put(e.getKey().getNamespace() + ":" + p.substring(folder.length() + 1, p.length() - end.length()), in.readAllBytes());
			}
		}
		return out;
	}

	private static JsonObject json(Map<String, byte[]> files) {
		JsonObject o = new JsonObject();
		files.forEach((k, v) -> o.add(k, JsonParser.parseString(new String(v, StandardCharsets.UTF_8))));
		return o;
	}

	/** Die Reihenfolge in den Listen wechselt bei jedem Start, für die Prüfsumme zählt nur der Inhalt */
	private static void sorted(MessageDigest sum, JsonObject tags) {
		for (var e : tags.entrySet()) {
			sum.update((e.getKey() + '\n').getBytes(StandardCharsets.UTF_8));
			e.getValue().getAsJsonArray().asList().stream().map(JsonElement::getAsString).sorted()
				.forEach(v -> sum.update((v + ' ').getBytes(StandardCharsets.UTF_8)));
		}
	}

	private static <T> JsonObject tags(Registry<T> registry, boolean nested) {
		Map<String, JsonElement> out = new TreeMap<>();
		registry.getTags().forEach(t -> {
			JsonArray l = new JsonArray();
			for (Holder<T> h : t) h.unwrapKey().ifPresent(k -> l.add(k.identifier().toString()));
			JsonObject o = new JsonObject();
			o.add("values", l);
			out.put(t.key().location().toString(), nested ? o : l);
		});
		JsonObject o = new JsonObject();
		out.forEach(o::add);
		return o;
	}

	/** Mods ändern die Merkmale der Biome erst im Speicher: es gilt, was dort steht */
	private static void runtimeBiomes(Registry<Biome> registry, JsonObject biomes) {
		registry.listElements().forEach(h -> {
			String name = h.key().identifier().toString();
			JsonObject o = biomes.has(name) ? biomes.getAsJsonObject(name) : new JsonObject();
			JsonArray steps = new JsonArray();
			for (HolderSet<?> s : h.value().getGenerationSettings().features()) {
				JsonArray l = new JsonArray();
				for (Holder<?> f : s) l.add(f.unwrapKey().map(k -> k.identifier().toString()).orElse("pyridgen:unbekannt"));
				steps.add(l);
			}
			o.add("features", steps);
			JsonArray carvers = new JsonArray();
			for (Holder<?> c : h.value().getGenerationSettings().getCarvers()) carvers.add(c.unwrapKey().map(k -> k.identifier().toString()).orElse("pyridgen:unbekannt"));
			o.add("carvers", carvers);
			biomes.add(name, o);
		});
	}

	/** drehung.bin: je Zustand drei Drehungen und zwei Spiegelungen */
	private static void turns(Path dir) throws IOException {
		ByteBuffer b = ByteBuffer.allocate(Block.BLOCK_STATE_REGISTRY.size() * 10).order(ByteOrder.LITTLE_ENDIAN);
		for (BlockState s : Block.BLOCK_STATE_REGISTRY) {
			for (Rotation r : new Rotation[]{Rotation.CLOCKWISE_90, Rotation.CLOCKWISE_180, Rotation.COUNTERCLOCKWISE_90}) b.putShort((short)id(s.rotate(r)));
			for (Mirror m : new Mirror[]{Mirror.LEFT_RIGHT, Mirror.FRONT_BACK}) b.putShort((short)id(s.mirror(m)));
		}
		Files.write(dir.resolve("drehung.bin"), b.array());
	}

	/** form.bin: womit sich Zäune, Scheiben, Mauern und Treppen verbinden */
	private static void shapes(Path dir) throws IOException {
		ByteBuffer b = ByteBuffer.allocate(Block.BLOCK_STATE_REGISTRY.size() * 4).order(ByteOrder.LITTLE_ENDIAN);
		EmptyBlockGetter none = EmptyBlockGetter.INSTANCE;
		Map<Direction, VoxelShape> sides = Shapes.rotateHorizontal(Block.boxZ(2.0, 16.0, 0.0, 9.0));
		VoxelShape post = Block.column(2.0, 0.0, 16.0);
		for (BlockState s : Block.BLOCK_STATE_REGISTRY) {
			int v = 0;
			Block block = s.getBlock();
			VoxelShape low = s.getCollisionShape(none, BlockPos.ZERO).getFaceShape(Direction.DOWN);
			for (Direction d : Direction.Plane.HORIZONTAL) if (!Shapes.joinIsNotEmpty(sides.get(d), low, BooleanOp.ONLY_FIRST)) v |= 1 << d.get3DDataValue() - 2;
			if (!Shapes.joinIsNotEmpty(post, low, BooleanOp.ONLY_FIRST) || s.is(BlockTags.WALL_POST_OVERRIDE)) v |= 16;
			int kind = block instanceof FenceBlock ? s.is(BlockTags.WOODEN_FENCES) ? 1 : 2 : block instanceof IronBarsBlock ? 3 : block instanceof WallBlock ? 4 : block instanceof StairBlock ? 5 : block instanceof FenceGateBlock ? 6 : 0;
			v |= kind << 5;
			if (Block.isExceptionForConnection(s)) v |= 256;
			if (block instanceof LiquidBlockContainer) v |= 512;
			if (Block.isShapeFullBlock(s.getShape(none, BlockPos.ZERO))) v |= 1024;
			if (container(s)) v |= 2048;
			b.putInt(v);
		}
		Files.write(dir.resolve("form.bin"), b.array());
	}

	private static boolean container(BlockState s) {
		try {
			return s.getBlock() instanceof EntityBlock e && e.newBlockEntity(BlockPos.ZERO, s) instanceof RandomizableContainer;
		} catch (RuntimeException e) {
			return false;
		}
	}

	/** bauten.bin: Blöcke der Vorlagen; bauten.json: Anschlüsse und Marken */
	private static void templates(MinecraftServer server, Map<String, byte[]> names, Path dir) throws Exception {
		JsonObject info = new JsonObject();
		try (DataOutputStream out = new DataOutputStream(new BufferedOutputStream(Files.newOutputStream(dir.resolve("bauten.bin"))))) {
			for (String name : names.keySet()) {
				StructureTemplate t = server.getStructureTemplateManager().get(Identifier.parse(name)).orElse(null);
				if (t == null) continue;
				@SuppressWarnings("unchecked") List<StructureTemplate.Palette> palettes = (List<StructureTemplate.Palette>)Reflect.get(t, StructureTemplate.class, "palettes");
				JsonArray joints = new JsonArray(), marks = new JsonArray();
				byte[] n = name.getBytes(StandardCharsets.UTF_8);
				out.writeShort(n.length);
				out.write(n);
				out.writeShort(t.getSize().getX());
				out.writeShort(t.getSize().getY());
				out.writeShort(t.getSize().getZ());
				out.writeShort(palettes.size());
				for (StructureTemplate.Palette p : palettes) {
					out.writeInt(p.blocks().size());
					for (StructureTemplate.StructureBlockInfo b : p.blocks()) {
						int kind = 0, at = 0;
						if (b.nbt() != null) {
							kind = 1;
							if (b.state().is(Blocks.JIGSAW)) {
								kind = 3;
								at = joints.size();
								joints.add(joint(b));
							} else if (b.state().is(Blocks.STRUCTURE_BLOCK)) {
								kind = 4;
								at = marks.size();
								marks.add(b.nbt().getStringOr("metadata", ""));
							} else if (container(b.state())) kind = 2;
						}
						out.writeByte(b.pos().getX());
						out.writeByte(b.pos().getY());
						out.writeByte(b.pos().getZ());
						out.writeByte(kind);
						out.writeShort(id(b.state()));
						out.writeShort(at);
					}
				}
				JsonObject o = new JsonObject();
				if (!joints.isEmpty()) o.add("jig", joints);
				if (!marks.isEmpty()) o.add("data", marks);
				info.add(name, o);
			}
		}
		Files.writeString(dir.resolve("bauten.json"), new Gson().toJson(info));
	}

	private static JsonObject joint(StructureTemplate.StructureBlockInfo b) {
		StructureTemplate.JigsawBlockInfo i = StructureTemplate.JigsawBlockInfo.parse(b);
		JsonObject o = new JsonObject();
		o.addProperty("name", i.name().toString());
		o.addProperty("target", i.target().toString());
		o.addProperty("pool", i.pool().identifier().toString());
		o.addProperty("roll", i.jointType() == JigsawBlockEntity.JointType.ROLLABLE);
		o.addProperty("place", i.placementPriority());
		o.addProperty("select", i.selectionPriority());
		int last;
		try {
			BlockState s = BlockStateParser.parseForBlock(BuiltInRegistries.BLOCK, b.nbt().getStringOr("final_state", "minecraft:air"), true).blockState();
			last = s.is(Blocks.STRUCTURE_VOID) ? -1 : id(s);
		} catch (Exception e) {
			last = -1;
		}
		o.addProperty("final", last);
		o.addProperty("front", JigsawBlock.getFrontFacing(b.state()).get3DDataValue());
		o.addProperty("top", JigsawBlock.getTopFacing(b.state()).get3DDataValue());
		return o;
	}
}
