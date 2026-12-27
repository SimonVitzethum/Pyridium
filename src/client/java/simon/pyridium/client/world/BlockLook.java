package simon.pyridium.client.world;

import com.mojang.blaze3d.platform.NativeImage;
import com.mojang.logging.LogUtils;
import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandles;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.stream.IntStream;
import net.minecraft.client.Minecraft;
import net.minecraft.client.model.geom.builders.UVPair;
import net.minecraft.client.renderer.block.BlockStateModelSet;
import net.minecraft.client.renderer.block.dispatch.BlockStateModelPart;
import net.minecraft.client.renderer.texture.TextureAtlasSprite;
import net.minecraft.client.resources.metadata.animation.AnimationMetadataSection;
import net.minecraft.client.resources.model.geometry.BakedQuad;
import net.minecraft.core.Direction;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.resources.Identifier;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.util.RandomSource;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.DoublePlantBlock;
import net.minecraft.world.level.block.FlowerBedBlock;
import net.minecraft.world.level.block.HangingRootsBlock;
import net.minecraft.world.level.block.LanternBlock;
import net.minecraft.world.level.block.LilyPadBlock;
import net.minecraft.world.level.block.LiquidBlock;
import net.minecraft.world.level.block.MushroomBlock;
import net.minecraft.world.level.block.RenderShape;
import net.minecraft.world.level.block.SaplingBlock;
import net.minecraft.world.level.block.SweetBerryBushBlock;
import net.minecraft.world.level.block.VegetationBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.DoubleBlockHalf;
import net.minecraft.world.level.block.state.properties.Property;
import net.minecraft.world.level.material.FluidState;
import org.slf4j.Logger;
import simon.pyridium.client.gpu.WorldNative;
import simon.pyridium.client.mixin.SpriteContentsAccessor;

/**
 * Wie jeder Blockzustand aussieht, für native/world: 16³ Voxel aus dem Blockmodell und je Voxel ein
 * Stoff aus drei Kacheln (Seite, oben, unten). Eine Kachel ist ein Block groß und liegt fest im
 * Raum; Farbe und LabPBR-Karten kommen aus den aktiven Ressourcenpaketen.
 */
final class BlockLook {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static final int MAX_MATERIALS = 65535;
	private static final int OPAQUE = 0, WATER = 1, GLASS = 3;
	private static final float HOLE = 0.1f;

	/** Bildpunkte ARGB, erstes Bild einer Animation */
	private record Image(int[] argb, int w, int h) {
		int at(float u, float v) {
			return this.argb[Math.clamp((int)Math.floor(v * this.h), 0, this.h - 1) * this.w + Math.clamp((int)Math.floor(u * this.w), 0, this.w - 1)];
		}
	}

	private record Maps(Image color, Image normal, Image specular) {
	}

	/** Ein Stück Textur auf einer Kachel. (u, v) = m · (i, j, 1), in 1/4096; box: Bereich in 1/256, null = ganz */
	private record Layer(TextureAtlasSprite sprite, int tint, List<Integer> m, List<Integer> box) {
	}

	/** glass: im vierten Kanal steht, wie viel die Textur verdeckt, statt der Höhe */
	private record Tile(List<Layer> layers, boolean glass) {
	}

	private record Stuff(Tile side, Tile top, Tile bottom, int kind, float glow, List<Float> clear, float ior, Trait trait) {
	}

	/** Was ein Stoff über seine Farbe hinaus tut: wie PyrTrait. stain: was vom durchscheinenden Licht bleibt */
	private record Trait(float through, float depth, boolean loose, float film, float flicker, List<Float> stain) {
		static final Trait NONE = new Trait(0, 0, false, 0, 0, List.of(1f, 1f, 1f));
	}

	/** Offenes Feuer flackert, Lava glüht unruhig */
	private static float flicker(BlockState s) {
		if (s.getLightEmission() == 0) return 0;
		String name = BuiltInRegistries.BLOCK.getKey(s.getBlock()).getPath();
		if (name.contains("redstone") || name.contains("copper_bulb")) return 0;
		if (name.contains("fire") || name.contains("torch") || name.contains("candle")) return 1;
		if (name.endsWith("lantern") && !name.equals("sea_lantern")) return name.equals("jack_o_lantern") ? 1 : .6f;
		if (name.endsWith("furnace") || name.equals("smoker")) return .8f;
		return name.equals("lava") || name.equals("magma_block") || name.equals("lava_cauldron") ? .3f : 0;
	}

	private static Trait trait(BlockState s) {
		String name = BuiltInRegistries.BLOCK.getKey(s.getBlock()).getPath();
		if (s.is(BlockTags.LEAVES)) return new Trait(.55f, .9f, true, 0, 0, name.startsWith("cherry") || name.startsWith("flowering") || name.startsWith("pale") ? List.of(1.2f, 1.1f, 1f) : List.of(1.25f, 1.3f, .5f));
		if (sway(s) != null && !(s.getBlock() instanceof LanternBlock) || name.equals("vine") || name.equals("sugar_cane") || name.equals("glow_lichen") || s.getBlock() instanceof LilyPadBlock)
			return new Trait(.45f, .6f, true, 0, 0, List.of(1.2f, 1.25f, .6f));
		if (name.equals("packed_ice") || name.equals("blue_ice")) return new Trait(.5f, .3f, false, 0, 0, List.of(.75f, 1f, 1.2f));
		if (name.equals("snow") || name.equals("snow_block") || name.equals("powder_snow")) return new Trait(.3f, .12f, false, 0, 0, List.of(.9f, 1f, 1.1f));
		if (name.endsWith("candle") || name.endsWith("candle_cake")) return new Trait(.6f, .15f, false, 0, flicker(s), List.of(1.3f, .9f, .6f));
		if (name.equals("honeycomb_block") || name.endsWith("mushroom_block")) return new Trait(.35f, .12f, false, 0, 0, List.of(1.2f, .95f, .7f));
		if (name.contains("amethyst")) return new Trait(0, 0, false, .45f, 0, List.of(1f, 1f, 1f));
		if (name.equals("pearlescent_froglight")) return new Trait(0, 0, false, .35f, 0, List.of(1f, 1f, 1f));
		float f = flicker(s);
		return f == 0 ? Trait.NONE : new Trait(0, 0, false, 0, f, List.of(1f, 1f, 1f));
	}

	/** Voxel: Stoff + 1 (Platz in `stuffs`), x + 16 (y + 16 z) */
	private record Shape(short[] voxels, List<Stuff> stuffs, float[] light) {
	}

	private record Source(BlockState state, List<BakedQuad> quads, int[] tints, TextureAtlasSprite fluid, int fluidTint) {
	}

	/** Dieselben Flächen (nicht nur gleiche) mit denselben Farben, demselben Licht und derselben Flüssigkeit */
	private record SameLook(BakedQuad[] quads, List<Object> rest, int hash) {
		static SameLook of(Source s) {
			FluidState f = s.state.getFluidState();
			List<Object> rest = new ArrayList<>(List.of(Arrays.hashCode(s.tints), s.state.getLightEmission(), s.fluidTint, f.isEmpty() ? 0f : f.isSource() ? 1f : f.getOwnHeight()));
			for (int t : s.tints) rest.add(t);
			// Namen statt der Dinge selbst: die Prüfsumme soll beim nächsten Start dieselbe sein
			rest.add(s.fluid == null ? "" : s.fluid.contents().name().toString());
			rest.add(bends(s.state) != 0 ? BuiltInRegistries.BLOCK.getKey(s.state.getBlock()).toString() : "");
			rest.add(Arrays.hashCode(sway(s.state)));
			rest.add(trait(s.state));
			BakedQuad[] q = s.quads.toArray(BakedQuad[]::new);
			int h = rest.hashCode();
			for (BakedQuad x : q) h = h * 31 + System.identityHashCode(x);
			return new SameLook(q, rest, h);
		}

		@Override public int hashCode() {
			return this.hash;
		}

		@Override public boolean equals(Object o) {
			if (!(o instanceof SameLook k) || k.hash != this.hash || k.quads.length != this.quads.length || !k.rest.equals(this.rest)) return false;
			for (int i = 0; i < this.quads.length; i++) if (k.quads[i] != this.quads[i]) return false;
			return true;
		}
	}

	private final Map<TextureAtlasSprite, Maps> maps = new ConcurrentHashMap<>();

	/** Jedes Aussehen einmal; Form 2 i + 1 ist der Zustand, 2 i + 2 derselbe mit Flüssigkeit bis oben */
	private final List<Source> looks = new ArrayList<>();
	private final Map<Tile, Integer> tiles = new HashMap<>();
	private final Map<Stuff, Integer> stuffs = new HashMap<>();
	private final Map<TextureAtlasSprite, Integer> like = new HashMap<>();
	private final List<Tile> tileList = new ArrayList<>();
	private final List<Stuff> stuffList = new ArrayList<>();
	private int size;
	private Source water, lava;

	// ------------------------------------------------------------ Fragen von native/world

	private static volatile BlockLook current;
	private static final MemorySegment SHAPE = WorldNative.callback(MethodHandles.lookup(), BlockLook.class, "giveShape", FunctionDescriptor.ofVoid(ValueLayout.JAVA_INT, ValueLayout.ADDRESS));
	private static final MemorySegment FLUID = WorldNative.callback(MethodHandles.lookup(), BlockLook.class, "giveFluid", FunctionDescriptor.ofVoid(ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.ADDRESS));
	private static final MemorySegment MESH = WorldNative.callback(MethodHandles.lookup(), BlockLook.class, "giveMesh", FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.ADDRESS));
	private static final MemorySegment STUFF = WorldNative.callback(MethodHandles.lookup(), BlockLook.class, "giveStuff", FunctionDescriptor.ofVoid(ValueLayout.JAVA_INT, ValueLayout.ADDRESS));
	private static final MemorySegment BAKE = WorldNative.callback(MethodHandles.lookup(), BlockLook.class, "giveTiles", FunctionDescriptor.ofVoid(ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.ADDRESS));

	/** Voxel einer Form, aus jedem Faden */
	private static void giveShape(int form, MemorySegment to) {
		BlockLook look = current;
		Source src = look.looks.get(form - 1 >> 1);
		boolean full = (form - 1 & 1) != 0;
		byte[] high = null;
		if (src.fluid != null) Arrays.fill(high = new byte[256], (byte)(full ? 16 : Math.clamp(Math.round(src.state.getFluidState().getOwnHeight() * 16), 1, 16)));
		give(look, src, high, full, to);
	}

	/** Flüssigkeit allein mit einer Höhe je Säule x + 16 z */
	private static void giveFluid(int lava, MemorySegment heights, MemorySegment to) {
		BlockLook look = current;
		give(look, lava != 0 ? look.lava : look.water, heights.reinterpret(256).toArray(ValueLayout.JAVA_BYTE), false, to);
	}

	private static void give(BlockLook look, Source src, byte[] high, boolean full, MemorySegment to) {
		MemorySegment out = to.reinterpret(8232);
		out.fill((byte)0);
		try {
			FluidState f = src.state.getFluidState();
			Shape s = look.shape(src, high);
			short[] map = new short[s.stuffs.size() + 1];
			for (int i = 0; i < s.stuffs.size(); i++) map[i + 1] = (short)look.number(s.stuffs.get(i));
			int parts = 0;
			boolean solid = true;
			for (int i = 0; i < 4096; i++) {
				int m = s.voxels[i];
				if (m == 0) {
					solid = false;
					continue;
				}
				boolean clear = s.stuffs.get(m - 1).kind != OPAQUE;
				parts |= clear ? 2 : 1;
				solid &= !clear;
				out.set(SHORT, 2L * i, map[m]);
			}
			if (s.light != null) for (int k = 0; k < 4; k++) out.set(FLOAT, 8192 + 4 * k, s.light[k]);
			out.set(INT, 8208, parts);
			out.set(INT, 8212, solid ? 1 : 0);
			out.set(FLOAT, 8228, flicker(src.state));
			float[] sway = sway(src.state);
			if (sway != null) for (int k = 0; k < 2; k++) out.set(FLOAT, 8220 + 4 * k, sway[k]);
			// Aufbau wie Liquid in native/world/kinds.zig
			if (src.fluid != null) out.set(INT, 8216, (full ? 9 : f.getAmount()) | (f.is(FluidTags.LAVA) ? 16 : 0) | (src.quads.isEmpty() ? 0 : 32));
		} catch (Throwable e) { // eine Ausnahme darf nicht durch den nativen Aufrufer
			LOGGER.error("Pyridium: {} nicht gebaut", src.state, e);
		}
	}

	private static final int MOST_FACETS = 8192, FACET = 40;

	/** Dreiecke einer Form, die schräg steht oder neben dem Raster der Voxel liegt; sonst 0 */
	private static int giveMesh(int form, MemorySegment to) {
		BlockLook look = current;
		Source src = look.looks.get(form - 1 >> 1);
		try {
			return look.mesh(src, (form - 1 & 1) != 0, to.reinterpret((long)MOST_FACETS * FACET));
		} catch (Throwable e) {
			LOGGER.error("Pyridium: Netz von {} nicht gebaut", src.state, e);
			return 0;
		}
	}

	private static List<Face> faces(Source src) {
		List<Face> faces = new ArrayList<>();
		for (BakedQuad q : src.quads) {
			// Dünne Flächen haben zwei Seiten am selben Ort: eine genügt
			Direction back = q.direction().getOpposite();
			if (back.getAxisDirection() == Direction.AxisDirection.POSITIVE && src.quads.stream().anyMatch(o -> o.direction() == back && sameSpot(o, q))) continue;
			faces.add(face(q, src.tints));
		}
		return faces;
	}

	/** Liegt nicht alles achsparallel auf dem Raster der Voxel? */
	private static boolean slanted(Source src) {
		if (bends(src.state) != 0) return false;
		for (BakedQuad q : src.quads) {
			int flat = 0;
			for (int k = 0; k < 3; k++) {
				float lo = Float.POSITIVE_INFINITY, hi = Float.NEGATIVE_INFINITY;
				for (int c = 0; c < 4; c++) {
					var v = q.position(c);
					float x = 16 * (k == 0 ? v.x() : k == 1 ? v.y() : v.z());
					lo = Math.min(lo, x);
					hi = Math.max(hi, x);
				}
				if (hi - lo < .02f) flat++;
			}
			if (flat == 0) return true;
		}
		return false;
	}

	private int mesh(Source src, boolean full, MemorySegment out) {
		if (!slanted(src)) return 0;
		int emission = src.state.getLightEmission(), count = 0;
		List<Face> faces = faces(src);
		float[] bright = emission > 0 ? this.bright(faces) : null;
		for (Group g : groups(faces, false)) for (Face f : g.faces) {
			Image img = this.maps(f.sprite).color;
			int n = texels(f, 1, img), m = texels(f, 3, img);
			byte[] kind = new byte[n * m];
			for (int j = 0; j < m; j++) for (int i = 0; i < n; i++) {
				int p = f.sample(img, (i + .5f) / n, (j + .5f) / m);
				if ((p >>> 24) / 255f >= HOLE) kind[j * n + i] = (byte)(bright != null && luminance(p) > bright[0] ? 2 : 1);
			}
			int[] stuff = new int[3];
			for (int j = 0; j < m; j++) for (int i = 0; i < n; i++) {
				byte k = kind[j * n + i];
				if (k == 0) continue;
				int w = 1, h = 1;
				while (i + w < n && kind[j * n + i + w] == k) w++;
				grow: while (j + h < m) {
					for (int x = 0; x < w; x++) if (kind[(j + h) * n + i + x] != k) break grow;
					h++;
				}
				for (int y = 0; y < h; y++) Arrays.fill(kind, (j + y) * n + i, (j + y) * n + i + w, (byte)0);
				if (stuff[k] == 0) stuff[k] = this.number(new Stuff(g.tile, g.tile, g.tile, OPAQUE, k == 2 ? 3 : 0, List.of(0f, 0f, 0f), 0, trait(src.state)));
				float[][] c = new float[4][];
				for (int q = 0; q < 4; q++) c[q] = f.spot((float)(i + (q == 1 || q == 2 ? w : 0)) / n, (float)(j + (q >= 2 ? h : 0)) / m);
				count = put(out, count, c, stuff[k]);
			}
		}
		if (src.fluid != null) {
			// Wasser darum herum
			boolean water = src.state.getFluidState().is(FluidTags.WATER);
			int stuff = this.number(liquid(src, water));
			float h = full ? 1 : 14 / 16f;
			for (Direction d : Direction.values()) {
				// Ringsum steht so gut wie immer dasselbe Wasser: dorthin ist keine Grenze, an der sich Licht bräche
				if (d != Direction.UP || full) continue;
				float[][] c = new float[4][];
				int axis = d.getAxis().ordinal(), u = (axis + 1) % 3, v = (axis + 2) % 3, side = d.getAxisDirection() == Direction.AxisDirection.POSITIVE ? 1 : 0;
				for (int q = 0; q < 4; q++) {
					float[] p = new float[3];
					int e = side == 1 ? q : 3 - q; // von außen gegen den Uhrzeiger
					p[axis] = side;
					p[u] = e == 1 || e == 2 ? 1 : 0;
					p[v] = e >= 2 ? 1 : 0;
					p[1] *= h;
					c[q] = p;
				}
				count = put(out, count, c, stuff);
			}
		}
		return count;
	}

	/** Viereck als zwei Dreiecke; was aus dem Block ragt, endet an seinem Rand */
	private static int put(MemorySegment out, int count, float[][] c, int stuff) {
		if (count + 2 > MOST_FACETS) return count;
		for (int k = 0; k < 3; k++) if (c[0][k] + c[1][k] + c[2][k] + c[3][k] < -1e-3f || c[0][k] + c[1][k] + c[2][k] + c[3][k] > 4.001f) return count;
		for (int t = 0; t < 2; t++) {
			long o = (long)count++ * FACET;
			for (int q = 0; q < 3; q++) for (int k = 0; k < 3; k++) out.set(FLOAT, o + 12 * q + 4 * k, Math.clamp(c[q == 0 ? 0 : q + t][k], 0f, 1f));
			out.set(INT, o + 36, stuff);
		}
		return count;
	}

	/** Bildpunkte entlang der Kante von Ecke 0 zu `to`; mehr als 32 je Block lohnen nicht */
	private static int texels(Face f, int to, Image img) {
		float t = Math.max(Math.abs(f.uv[2 * to] - f.uv[0]) * img.w, Math.abs(f.uv[2 * to + 1] - f.uv[1]) * img.h);
		double l = Math.sqrt(Math.pow(f.p[3 * to] - f.p[0], 2) + Math.pow(f.p[3 * to + 1] - f.p[1], 2) + Math.pow(f.p[3 * to + 2] - f.p[2], 2));
		return Math.clamp(Math.min(Math.round(t), (int)Math.ceil(l * 32)), 1, 48);
	}

	/** Ab welcher Helligkeit ein Bildpunkt leuchtet */
	private float[] bright(List<Face> faces) {
		float bright = 0, mean = 0;
		int count = 0;
		for (Face f : faces) for (int p : this.maps(f.sprite).color.argb) if (p >>> 24 > 25) {
			float l = luminance(p);
			bright = Math.max(bright, l);
			mean += l;
			count++;
		}
		return new float[]{count != 0 && mean / count > .4f * bright ? -1 : .5f * bright};
	}

	private static Stuff liquid(Source src, boolean water) {
		Tile t = plain(src.fluid, water ? 0xFFFFFF : src.fluidTint, false);
		return new Stuff(t, t, t, water ? WATER : OPAQUE, water ? 0 : 6, water ? List.of(.012f, .05f, .07f) : List.of(0f, 0f, 0f), 0, water ? Trait.NONE : trait(Blocks.LAVA.defaultBlockState()));
	}

	private synchronized int number(Stuff q) {
		Integer have = this.stuffs.get(q);
		if (have != null) return have;
		if (this.stuffList.size() == MAX_MATERIALS) {
			have = this.like.getOrDefault(q.side.layers.getFirst().sprite, 1);
		} else {
			for (Tile t : List.of(q.side, q.top, q.bottom)) if (this.tiles.putIfAbsent(t, this.tileList.size()) == null) this.tileList.add(t);
			this.stuffList.add(q);
			have = this.stuffList.size();
			this.like.putIfAbsent(q.side.layers.getFirst().sprite, have);
		}
		this.stuffs.put(q, have);
		return have;
	}

	private static void giveStuff(int index, MemorySegment to) {
		MemorySegment out = to.reinterpret(72);
		BlockLook look = current;
		synchronized (look) {
			Stuff q = look.stuffList.get(index);
			out.set(INT, 0, look.tiles.get(q.side));
			out.set(INT, 4, look.tiles.get(q.top));
			out.set(INT, 8, look.tiles.get(q.bottom));
			out.set(INT, 12, q.kind);
			out.set(FLOAT, 16, q.glow);
			for (int k = 0; k < 3; k++) out.set(FLOAT, 20 + 4 * k, q.clear.get(k));
			out.set(FLOAT, 32, q.ior);
			out.set(FLOAT, 36, q.trait.through);
			out.set(FLOAT, 40, q.trait.depth);
			out.set(INT, 44, q.trait.loose ? 1 : 0);
			out.set(FLOAT, 48, q.trait.film);
			out.set(FLOAT, 52, 0f);
			out.set(FLOAT, 56, q.trait.flicker);
			for (int k = 0; k < 3; k++) out.set(FLOAT, 60 + 4 * k, q.trait.stain.get(k));
		}
	}

	private static void giveTiles(int count, MemorySegment which, MemorySegment color, MemorySegment surface) {
		try {
			BlockLook look = current;
			long pixels = (long)look.size * look.size * 4;
			Tile[] list = new Tile[count];
			synchronized (look) {
				for (int i = 0; i < count; i++) list[i] = look.tileList.get(which.reinterpret(4L * count).getAtIndex(INT, i));
			}
			MemorySegment c = color.reinterpret(pixels * count), s = surface.reinterpret(pixels * count);
			IntStream.range(0, count).parallel().forEach(i -> look.bake(list[i], look.size, c.asSlice(i * pixels, pixels), s.asSlice(i * pixels, pixels), null, 0));
			for (int i = 0; i < count; i++) look.start(which.reinterpret(4L * count).getAtIndex(INT, i), list[i]);
		} catch (Throwable e) {
			LOGGER.error("Pyridium: Kacheln nicht gemalt", e);
		}
	}

	// ------------------------------------------------------------ bewegte Texturen

	private record Step(int picture, int ticks) {
	}

	/** Eine Kachel, deren Textur sich bewegt; pictures: Bild der Textur -> Nummer bei Pyrit */
	private static final class Motion {
		final int tile;
		final TextureAtlasSprite sprite;
		final List<Step> steps;
		final int length;
		final Map<Integer, Integer> pictures = new HashMap<>();
		int shown;

		Motion(int tile, TextureAtlasSprite sprite, List<Step> steps) {
			this.tile = tile;
			this.sprite = sprite;
			this.steps = steps;
			this.length = Math.max(1, steps.stream().mapToInt(Step::ticks).sum());
		}
	}

	private record Pressed(Motion of, int picture, MemorySegment data) {
	}

	private static final java.util.concurrent.ExecutorService PAINTER = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
		Thread t = new Thread(r, "Pyridium bewegte Texturen");
		t.setDaemon(true);
		t.setPriority(Thread.MIN_PRIORITY);
		return t;
	});
	/** So viele Bilder dürfen alle Bewegungen zusammen auf der Grafikkarte belegen */
	private static final long MOST_PICTURES = 256L << 20;
	private final java.util.Queue<Pressed> pressed = new java.util.concurrent.ConcurrentLinkedQueue<>();
	private final java.util.concurrent.atomic.AtomicLong pictureBytes = new java.util.concurrent.atomic.AtomicLong();
	private final List<Motion> motions = new ArrayList<>();
	private final Map<TextureAtlasSprite, List<Step>> steps = new ConcurrentHashMap<>();

	/** Der Ablauf einer Textur, leer: sie steht */
	private List<Step> steps(TextureAtlasSprite sprite) {
		return this.steps.computeIfAbsent(sprite, s -> {
			var c = s.contents();
			NativeImage all = ((SpriteContentsAccessor)c).pyridium$originalImage();
			int count = (all.getWidth() / c.width()) * (all.getHeight() / c.height());
			if (count < 2) return List.of();
			Identifier name = c.name();
			var file = Minecraft.getInstance().getResourceManager().getResource(Identifier.fromNamespaceAndPath(name.getNamespace(), "textures/" + name.getPath() + ".png"));
			if (file.isEmpty()) return List.of();
			try {
				var info = file.get().metadata().getSection(AnimationMetadataSection.TYPE).orElse(null);
				if (info == null) return List.of();
				List<Step> out = new ArrayList<>();
				if (info.frames().isEmpty()) for (int i = 0; i < count; i++) out.add(new Step(i, info.defaultFrameTime()));
				else for (var f : info.frames().get()) if (f.index() >= 0 && f.index() < count) out.add(new Step(f.index(), f.timeOr(info.defaultFrameTime())));
				return out.stream().mapToInt(Step::picture).distinct().count() > 1 ? List.copyOf(out) : List.of();
			} catch (java.io.IOException e) {
				return List.of();
			}
		});
	}

	/** Eine Kachel ist zum ersten Mal zu sehen: bewegt sie sich, entstehen ihre Bilder nebenher */
	private void start(int index, Tile tile) {
		Layer moving = tile.layers.stream().filter(l -> !this.steps(l.sprite).isEmpty()).findFirst().orElse(null);
		if (moving == null) return;
		Motion m = new Motion(index, moving.sprite, this.steps(moving.sprite));
		this.motions.add(m);
		long bytes = WorldNative.pictureBytes(this.size), pixels = (long)this.size * this.size * 4;
		for (int picture : m.steps.stream().map(Step::picture).distinct().toList()) PAINTER.execute(() -> {
			if (current != this || this.pictureBytes.addAndGet(bytes) > MOST_PICTURES) return;
			try (Arena a = Arena.ofConfined()) {
				MemorySegment color = a.allocate(pixels, 8), surface = a.allocate(pixels, 8), out = Arena.ofAuto().allocate(bytes, 8);
				this.bake(tile, this.size, color, surface, m.sprite, picture);
				if (WorldNative.press(this.size, color.address(), surface.address(), out.address())) this.pressed.add(new Pressed(m, picture, out));
			} catch (Throwable e) {
				LOGGER.error("Pyridium: bewegte Textur {} nicht gemalt", m.sprite.contents().name(), e);
			}
		});
	}

	/** Je Bild einmal auf dem Render-Thread */
	static void animate(long tick) {
		BlockLook look = current;
		if (look == null) return;
		for (int i = 0; i < 2; i++) {
			Pressed p = look.pressed.poll();
			if (p == null) break;
			int id = WorldNative.addPicture(p.data.address(), p.data.byteSize());
			if (id != 0) p.of.pictures.put(p.picture, id);
		}
		for (Motion m : look.motions) {
			int at = (int)Math.floorMod(tick, (long)m.length), k = 0;
			while (k < m.steps.size() - 1 && at >= m.steps.get(k).ticks) at -= m.steps.get(k++).ticks;
			Integer id = m.pictures.get(m.steps.get(k).picture);
			if (id == null || id == m.shown) continue;
			WorldNative.showPicture(m.tile, id);
			m.shown = id;
		}
	}

	private BlockLook() {
	}

	/** Sammelt das Aussehen aller Zustände und legt damit die Welt an. Render-Thread */
	static void create(int width, int height, Path table) {
		new BlockLook().run(width, height, table);
	}

	private void run(int width, int height, Path table) {
		long start = System.nanoTime();
		Minecraft mc = Minecraft.getInstance();
		BlockStateModelSet models = mc.getModelManager().getBlockStateModelSet();
		int n = Block.BLOCK_STATE_REGISTRY.size(), stone = 0, widest = 128;
		// Viele Zustände sehen gleich aus (Abstand der Blätter, Töne, Redstone)
		Map<SameLook, Integer> firsts = new HashMap<>();
		Map<BakedQuad, Long> quads = new IdentityHashMap<>();
		Map<TextureAtlasSprite, Long> sprites = new HashMap<>();
		int[] states = new int[3 * n];
		long hash = 1;
		StringBuilder names = new StringBuilder();
		for (int id = 0; id < n; id++) {
			BlockState s = Block.BLOCK_STATE_REGISTRY.byId(id);
			if (s != null) {
				name(names, s);
				Source src = source(mc, models, s);
				if (src != null) {
					SameLook key = SameLook.of(src);
					Integer have = firsts.putIfAbsent(key, this.looks.size());
					if (have == null) {
						have = this.looks.size();
						this.looks.add(src);
						hash = hash * 0x9E3779B97F4A7C15L + key.rest.hashCode();
						for (BakedQuad q : src.quads) {
							hash = hash * 0x9E3779B97F4A7C15L + quads.computeIfAbsent(q, x -> trace(x, sprites));
						}
					}
					states[3 * id] = 2 * have + 1;
					states[3 * id + 1] = src.fluid != null ? 2 * have + 2 : 2 * have + 1;
					states[3 * id + 2] = src.fluid != null ? 1 : 0;
					if (s == Blocks.WATER.defaultBlockState()) this.water = src;
					if (s == Blocks.LAVA.defaultBlockState()) this.lava = src;
					if (s == Blocks.STONE.defaultBlockState()) stone = 2 * have + 1;
				}
			}
			names.append('\n');
		}
		for (TextureAtlasSprite s : sprites.keySet()) widest = Math.max(widest, s.contents().width());
		this.size = Math.min(Integer.highestOneBit(widest), Integer.getInteger("pyridium.maxTextureSize", 256));
		current = this;
		try (Arena a = Arena.ofConfined()) {
			byte[] text = names.toString().getBytes(StandardCharsets.UTF_8), folder = table.toString().getBytes(StandardCharsets.UTF_8);
			MemorySegment look = a.allocate(96, 8);
			look.set(INT, 0, this.size);
			look.set(INT, 4, 2 * this.looks.size());
			int at = 8;
			for (MemorySegment f : new MemorySegment[]{SHAPE, FLUID, MESH, STUFF, BAKE}) {
				look.set(LONG, at, f.address());
				at += 8;
			}
			look.set(LONG, 48, hash);
			look.set(LONG, 56, a.allocateFrom(INT, states).address());
			look.set(LONG, 64, a.allocateFrom(ValueLayout.JAVA_BYTE, text).address());
			look.set(LONG, 72, a.allocateFrom(ValueLayout.JAVA_BYTE, folder).address());
			look.set(INT, 80, n);
			look.set(INT, 84, text.length);
			look.set(INT, 88, folder.length);
			look.set(INT, 92, stone);
			long sent = System.nanoTime();
			WorldNative.create(width, height, look.address());
			WorldNative.scale(PyritWorld.SHARE);
			LOGGER.info("Pyridium: {} Zustände, {} verschieden, Kacheln zu {}² ({} ms Modelle, {} ms Pyrit)", n, this.looks.size(), this.size, (sent - start) / 1000000,
				(System.nanoTime() - sent) / 1000000);
		}
	}

	/** Prüfsumme über alles, was die Voxel einer Fläche bestimmt */
	private static long trace(BakedQuad q, Map<TextureAtlasSprite, Long> sprites) {
		long h = q.direction().ordinal();
		for (int c = 0; c < 4; c++) {
			var v = q.position(c);
			h = h * 0x9E3779B97F4A7C15L + Float.floatToIntBits(v.x());
			h = h * 0x9E3779B97F4A7C15L + Float.floatToIntBits(v.y());
			h = h * 0x9E3779B97F4A7C15L + Float.floatToIntBits(v.z());
			TextureAtlasSprite s = q.materialInfo().sprite();
			h = h * 0x9E3779B97F4A7C15L + Math.round((UVPair.unpackU(q.packedUV(c)) - s.getU0()) / (s.getU1() - s.getU0()) * 256);
			h = h * 0x9E3779B97F4A7C15L + Math.round((UVPair.unpackV(q.packedUV(c)) - s.getV0()) / (s.getV1() - s.getV0()) * 256);
		}
		return h ^ sprites.computeIfAbsent(q.materialInfo().sprite(), s -> {
			var c = s.contents();
			NativeImage img = ((SpriteContentsAccessor)c).pyridium$originalImage();
			long k = c.name().hashCode();
			for (int y = 0; y < 32; y++) for (int x = 0; x < 32; x++) k = k * 31 + (img.getPixel(x * c.width() / 32, y * c.height() / 32) >>> 24);
			return k * 0x9E3779B97F4A7C15L;
		});
	}

	private static final ValueLayout.OfInt INT = ValueLayout.JAVA_INT;
	private static final ValueLayout.OfLong LONG = ValueLayout.JAVA_LONG;
	private static final ValueLayout.OfShort SHORT = ValueLayout.JAVA_SHORT.withOrder(ByteOrder.nativeOrder());
	private static final ValueLayout.OfFloat FLOAT = ValueLayout.JAVA_FLOAT;

	/** `[*]mod:block|a=1|b=2`, Eigenschaften nach Namen; `*`: der Grundzustand */
	private static void name(StringBuilder out, BlockState s) {
		if (s == s.getBlock().defaultBlockState()) out.append('*');
		out.append(BuiltInRegistries.BLOCK.getKey(s.getBlock()));
		s.getProperties().stream().sorted(Comparator.comparing(Property::getName)).forEach(p -> out.append('|').append(p.getName()).append('=').append(value(s, p)));
	}

	private static <T extends Comparable<T>> String value(BlockState s, Property<T> p) {
		return p.getName(s.getValue(p));
	}

	// ------------------------------------------------------------ Quellen (Render-Thread)

	private static Source source(Minecraft mc, BlockStateModelSet models, BlockState s) {
		if (s.isAir()) return null;
		List<BakedQuad> quads = new ArrayList<>();
		if (s.getRenderShape() != RenderShape.INVISIBLE && !(s.getBlock() instanceof LiquidBlock)) {
			List<BlockStateModelPart> parts = new ArrayList<>();
			models.get(s).collectParts(RandomSource.create(42L), parts);
			for (BlockStateModelPart part : parts) {
				for (Direction d : Direction.values()) quads.addAll(part.getQuads(d));
				quads.addAll(part.getQuads(null));
			}
		}
		FluidState f = s.getFluidState();
		TextureAtlasSprite fluid = null;
		int fluidTint = 0xFFFFFF;
		if (!f.isEmpty()) {
			var model = mc.getModelManager().getFluidStateModelSet().get(f);
			fluid = model.stillMaterial().sprite();
			if (model.tintSource() != null) fluidTint = model.tintSource().color(s) & 0xFFFFFF;
		}
		if (quads.isEmpty() && fluid == null) return null;
		var sources = mc.getBlockColors().getTintSources(s);
		int[] tints = new int[sources.size()];
		for (int i = 0; i < tints.length; i++) tints[i] = sources.get(i).color(s) & 0xFFFFFF;
		return new Source(s, quads, tints, fluid, fluidTint);
	}

	private Maps maps(TextureAtlasSprite sprite) {
		return this.maps.computeIfAbsent(sprite, s -> {
			var c = s.contents();
			return new Maps(copy(((SpriteContentsAccessor)c).pyridium$originalImage(), c.width(), c.height()), file(c.name(), "_n"), file(c.name(), "_s"));
		});
	}

	private static Image file(Identifier sprite, String suffix) {
		var resources = Minecraft.getInstance().getResourceManager();
		var found = resources.getResource(Identifier.fromNamespaceAndPath(sprite.getNamespace(), "textures/" + sprite.getPath() + suffix + ".png"));
		// Die Karten gelten nur zu der Farbe aus demselben Paket
		var color = resources.getResource(Identifier.fromNamespaceAndPath(sprite.getNamespace(), "textures/" + sprite.getPath() + ".png"));
		if (found.isEmpty() || color.isPresent() && !color.get().sourcePackId().equals(found.get().sourcePackId())) return null;
		try (var in = found.get().open(); var img = NativeImage.read(in)) {
			return copy(img, img.getWidth(), Math.min(img.getWidth(), img.getHeight()));
		} catch (java.io.IOException e) {
			LOGGER.warn("Pyridium: Karte {}{} nicht lesbar: {}", sprite, suffix, e.toString());
			return null;
		}
	}

	private Image picture(TextureAtlasSprite s, int index) {
		var c = s.contents();
		NativeImage all = ((SpriteContentsAccessor)c).pyridium$originalImage();
		int w = c.width(), h = c.height(), row = all.getWidth() / w, x0 = index % row * w, y0 = index / row * h;
		int[] argb = new int[w * h];
		for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) argb[y * w + x] = all.getPixel(x0 + x, y0 + y);
		return new Image(argb, w, h);
	}

	private static Image copy(NativeImage from, int w, int h) {
		int[] argb = new int[w * h];
		for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) argb[y * w + x] = from.getPixel(x, y);
		return new Image(argb, w, h);
	}

	// ------------------------------------------------------------ Formen

	/** Eine Fläche des Modells, auf ihre Kachel bezogen */
	private record Face(Direction dir, float[] p, float[] uv, Layer whole, Layer part, TextureAtlasSprite sprite, int tint) {
		/** s von Ecke 0 nach 1, t von 0 nach 3 */
		float[] spot(float s, float t) {
			float[] o = new float[3];
			for (int k = 0; k < 3; k++) o[k] = p[k] + (p[3 + k] - p[k]) * s + (p[9 + k] - p[k]) * t;
			return o;
		}

		int sample(Image img, float s, float t) {
			return img.at(uv[0] + (uv[2] - uv[0]) * s + (uv[6] - uv[0]) * t, uv[1] + (uv[3] - uv[1]) * s + (uv[7] - uv[1]) * t);
		}
	}

	private static float[] place(Direction d, float x, float y, float z) {
		return switch (d.getAxis()) {
			case X -> new float[]{z, 1 - y};
			case Y -> new float[]{x, z};
			case Z -> new float[]{x, 1 - y};
		};
	}

	private static Face face(BakedQuad q, int[] tints) {
		var info = q.materialInfo();
		TextureAtlasSprite s = info.sprite();
		int index = info.tintIndex();
		int tint = index >= 0 && index < tints.length ? tints[index] : 0xFFFFFF;
		float[] p = new float[12], uv = new float[8], st = new float[8];
		for (int c = 0; c < 4; c++) {
			var v = q.position(c);
			p[3 * c] = v.x();
			p[3 * c + 1] = v.y();
			p[3 * c + 2] = v.z();
			long packed = q.packedUV(c);
			uv[2 * c] = (UVPair.unpackU(packed) - s.getU0()) / (s.getU1() - s.getU0());
			uv[2 * c + 1] = (UVPair.unpackV(packed) - s.getV0()) / (s.getV1() - s.getV0());
		}
		Direction dir = facing(q.direction(), p);
		for (int c = 0; c < 4; c++) {
			float[] at = place(dir, p[3 * c], p[3 * c + 1], p[3 * c + 2]);
			st[2 * c] = at[0];
			st[2 * c + 1] = at[1];
		}
		float ax = st[2] - st[0], ay = st[3] - st[1], bx = st[6] - st[0], by = st[7] - st[1], det = ax * by - ay * bx;
		if (Math.abs(det) < 1e-6f) return new Face(dir, p, uv, null, null, s, tint);
		List<Integer> m = new ArrayList<>(6);
		for (int k = 0; k < 2; k++) {
			float da = uv[2 + k] - uv[k], db = uv[6 + k] - uv[k];
			float i = (da * by - db * ay) / det, j = (db * ax - da * bx) / det, o = uv[k] - i * st[0] - j * st[1];
			// Vielfache eines Achtels Texel: Rundung der Modelle soll keine eigenen Kacheln ergeben
			m.add(Math.round(i * 128) * 32);
			m.add(Math.round(j * 128) * 32);
			m.add(Math.round(o * 128) * 32);
		}
		float x0 = Math.min(Math.min(st[0], st[2]), Math.min(st[4], st[6])), x1 = Math.max(Math.max(st[0], st[2]), Math.max(st[4], st[6]));
		float y0 = Math.min(Math.min(st[1], st[3]), Math.min(st[5], st[7])), y1 = Math.max(Math.max(st[1], st[3]), Math.max(st[5], st[7]));
		List<Integer> box = List.of(Math.round(x0 * 256), Math.round(y0 * 256), Math.round(x1 * 256), Math.round(y1 * 256));
		return new Face(dir, p, uv, new Layer(s, tint, List.copyOf(m), null), new Layer(s, tint, List.copyOf(m), box), s, tint);
	}

	/** Die Seite, deren Textur Pyrit auf einer schrägen Fläche nimmt; genau zwischen zweien steht p danach ein wenig schief */
	private static Direction facing(Direction d, float[] p) {
		float[] a = new float[3], b = new float[3], n = new float[3];
		for (int k = 0; k < 3; k++) {
			a[k] = p[3 + k] - p[k];
			b[k] = p[9 + k] - p[k];
		}
		for (int k = 0; k < 3; k++) n[k] = a[(k + 1) % 3] * b[(k + 2) % 3] - a[(k + 2) % 3] * b[(k + 1) % 3];
		float l = (float)Math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
		if (l < 1e-9f) return d;
		if (Math.abs(n[1]) > .5f * l) return n[1] > 0 ? Direction.UP : Direction.DOWN;
		float x = Math.abs(n[0]), z = Math.abs(n[2]);
		if (Math.abs(x - z) < 1e-3f * l) {
			float mid = (p[0] + p[3] + p[6] + p[9]) / 4;
			for (int c = 0; c < 4; c++) p[3 * c] = mid + (p[3 * c] - mid) * 1.003f;
			z = 2 * x;
		}
		return x > z ? n[0] > 0 ? Direction.EAST : Direction.WEST : n[2] > 0 ? Direction.SOUTH : Direction.NORTH;
	}

	/** Flächen, die genau aufeinanderliegen (Überzug beim Gras), ergeben eine Kachel; plane wächst nach außen */
	private record Group(Direction dir, float plane, float area, List<Integer> box, List<Face> faces, Tile tile) {
	}

	private static float outward(Face f) {
		int axis = f.dir.getAxis().ordinal();
		return (f.p[axis] + f.p[3 + axis] + f.p[6 + axis] + f.p[9 + axis]) / 4 * f.dir.getAxisDirection().getStep();
	}

	private static List<Group> groups(List<Face> faces, boolean glass) {
		List<Group> out = new ArrayList<>();
		boolean[] used = new boolean[faces.size()];
		for (int i = 0; i < used.length; i++) {
			if (used[i]) continue;
			Face f = faces.get(i);
			if (f.whole == null) {
				out.add(new Group(f.dir, outward(f), 0, null, List.of(f), plain(f.sprite, f.tint, glass)));
				continue;
			}
			List<Face> same = new ArrayList<>();
			for (int j = i; j < used.length; j++) {
				Face g = faces.get(j);
				if (used[j] || g.dir != f.dir || g.whole == null || !g.part.box.equals(f.part.box) || !sameSpot(f.p, g.p)) continue;
				used[j] = true;
				same.add(g);
			}
			List<Integer> b = f.part.box;
			out.add(new Group(f.dir, outward(f), (float)(b.get(2) - b.get(0)) * (b.get(3) - b.get(1)), b, same, new Tile(same.stream().map(Face::whole).distinct().toList(), glass)));
		}
		return out;
	}

	private static Tile plain(TextureAtlasSprite s, int tint, boolean glass) {
		return new Tile(List.of(new Layer(s, tint, List.of(4096, 0, 0, 0, 4096, 0), null)), glass);
	}

	/** Brechungsindex; 0 = nicht durchsichtig */
	/** So weit (in Blöcken) trägt der Wind Fuß und Spitze; null: steht fest */
	private static float[] sway(BlockState s) {
		Block b = s.getBlock();
		if (s.is(BlockTags.LEAVES)) return new float[] {.045f, .045f};
		// Im Wasser wiegt eine Strömung sie; was aufeinandersteht, hängt zusammen
		if (b == Blocks.KELP || b == Blocks.KELP_PLANT) return new float[] {.13f, .13f};
		if (b == Blocks.SEAGRASS) return new float[] {0, .2f};
		if (b == Blocks.TALL_SEAGRASS) return s.getValue(DoublePlantBlock.HALF) == DoubleBlockHalf.LOWER ? new float[] {0, .16f} : new float[] {.16f, .3f};
		if (!s.getFluidState().isEmpty()) return null;
		// frei hängende Ranken
		if (b == Blocks.CAVE_VINES || b == Blocks.CAVE_VINES_PLANT || b == Blocks.WEEPING_VINES || b == Blocks.WEEPING_VINES_PLANT || b == Blocks.TWISTING_VINES
			|| b == Blocks.TWISTING_VINES_PLANT || b == Blocks.PALE_HANGING_MOSS) return new float[] {.05f, .05f};
		if (b instanceof LanternBlock) return s.getValue(LanternBlock.HANGING) ? new float[] {.05f, 0} : null;
		if (b instanceof HangingRootsBlock) return new float[] {.1f, 0};
		// die obere Hälfte setzt fort, was die untere anfängt
		if (b instanceof DoublePlantBlock) return s.getValue(DoublePlantBlock.HALF) == DoubleBlockHalf.LOWER ? new float[] {0, .11f} : new float[] {.11f, .22f};
		if (b instanceof MushroomBlock || b instanceof LilyPadBlock || b instanceof FlowerBedBlock) return null;
		if (b instanceof SaplingBlock || b instanceof SweetBerryBushBlock) return new float[] {0, .08f};
		return b instanceof VegetationBlock ? new float[] {0, .16f} : null;
	}

	private static float bends(BlockState s) {
		String name = BuiltInRegistries.BLOCK.getKey(s.getBlock()).getPath();
		if (name.equals("ice") || name.equals("frosted_ice")) return 1.31f;
		if (name.equals("slime_block")) return 1.4f;
		if (name.equals("nether_portal")) return 1; // ein Schleier, der nichts bricht
		if (name.equals("honey_block")) return 1.5f;
		return s.is(BlockTags.IMPERMEABLE) && !name.equals("barrier") || name.endsWith("glass") || name.endsWith("glass_pane") ? 1.5f : 0;
	}

	private static float linear(int c8) {
		return (float)Math.pow(c8 / 255.0, 2.2);
	}

	/** Was von weißem Licht nach einem Block übrig ist, aus Farbe und Deckung der Textur */
	private List<Float> clear(BlockState s, TextureAtlasSprite sprite, float ior) {
		String name = BuiltInRegistries.BLOCK.getKey(s.getBlock()).getPath();
		if (name.equals("glass") || name.equals("glass_pane")) return List.of(.95f, .98f, .97f);
		double[] c = new double[3];
		double sum = 0;
		for (int p : this.maps(sprite).color.argb) {
			double a = (p >>> 24) / 255.0;
			sum += a;
			for (int k = 0; k < 3; k++) c[k] += a * (p >> 16 - 8 * k & 255) / 255.0;
		}
		double most = 1e-4;
		for (int k = 0; k < 3; k++) most = Math.max(most, c[k] = Math.pow(c[k] / Math.max(sum, 1e-6), 2.2));
		List<Float> out = new ArrayList<>();
		for (int k = 0; k < 3; k++) {
			double q = .97 * Math.pow(c[k] / most, ior == 1.31f ? .35 : .7) * Math.min(most * 6, 1);
			if (name.endsWith("pane")) q = Math.pow(q, 4); // 2/16 dick und doch sichtlich gefärbt
			out.add((float)Math.max(q, 1e-4));
		}
		return List.copyOf(out);
	}

	private static float luminance(int argb) {
		return .2126f * linear(argb >> 16 & 255) + .7152f * linear(argb >> 8 & 255) + .0722f * linear(argb & 255);
	}

	private Shape shape(Source src, byte[] fluidHigh) {
		short[] v = new short[4096];
		List<Stuff> stuffs = new ArrayList<>();
		BlockState state = src.state;
		int emission = state.getLightEmission();
		float[] light = null;
		if (!src.quads.isEmpty()) {
			List<Face> faces = faces(src);
			boolean slanted = slanted(src);
			float ior = bends(state);
			List<Group> groups = groups(faces, ior != 0);
			List<Float> clear = ior == 0 ? List.of(0f, 0f, 0f) : this.clear(state, faces.getFirst().sprite, ior);

			// Leuchtet nur ein Teil (Fackel, Ofen), dann seine hellen Stellen
			float bright = emission > 0 ? this.bright(faces)[0] : 0;
			float[] sum = new float[4];

			short[][] sides = new short[6][4096]; // Gruppe + 1, die äußerste zählt
			boolean[] glows = new boolean[4096], full = new boolean[4096];
			for (int g = 0; g < groups.size(); g++) for (Face f : groups.get(g).faces) {
				short[] here = sides[f.dir.ordinal()];
				float[] a = new float[3], b = new float[3];
				float la = 0, lb = 0;
				for (int k = 0; k < 3; k++) {
					a[k] = f.p[3 + k] - f.p[k];
					b[k] = f.p[9 + k] - f.p[k];
					la += a[k] * a[k];
					lb += b[k] * b[k];
				}
				int na = Math.clamp((int)Math.ceil(Math.sqrt(la) * 16 - .01), 1, 64), nb = Math.clamp((int)Math.ceil(Math.sqrt(lb) * 16 - .01), 1, 64);
				float[] in = {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
				float len = (float)Math.sqrt(in[0] * in[0] + in[1] * in[1] + in[2] * in[2]);
				if (len < 1e-9f) continue;
				float turn = in[0] * f.dir.getStepX() + in[1] * f.dir.getStepY() + in[2] * f.dir.getStepZ() > 0 ? -.03f / len : .03f / len;
				Image img = this.maps(f.sprite).color;
				for (int j = 0; j < nb; j++) for (int i = 0; i < na; i++) {
					float s = (i + .5f) / na, t = (j + .5f) / nb;
					int x = (int)Math.floor((f.p[0] + a[0] * s + b[0] * t) * 16 + in[0] * turn);
					int y = (int)Math.floor((f.p[1] + a[1] * s + b[1] * t) * 16 + in[1] * turn);
					int z = (int)Math.floor((f.p[2] + a[2] * s + b[2] * t) * 16 + in[2] * turn);
					if (((x | y | z) & ~15) != 0) continue;
					int p = img.at(f.uv[0] + (f.uv[2] - f.uv[0]) * s + (f.uv[6] - f.uv[0]) * t, f.uv[1] + (f.uv[3] - f.uv[1]) * s + (f.uv[7] - f.uv[1]) * t);
					if (ior == 0 && (p >>> 24) / 255f < HOLE) continue;
					int at = x + 16 * (y + 16 * z);
					full[at] = true;
					if (here[at] == 0 || groups.get(here[at] - 1).plane < groups.get(g).plane) here[at] = (short)(g + 1);
					if (emission > 0 && luminance(p) > bright) {
						glows[at] = true;
						for (int k = 0; k < 3; k++) sum[k] += linear(p >> 16 - 8 * k & 255);
						sum[3]++;
					}
				}
			}
			if (sum[3] > 0) {
				float most = Math.max(sum[0], Math.max(sum[1], sum[2])) + 1e-6f;
				light = new float[]{emission / 4f, sum[0] / most, sum[1] / most, sum[2] / most};
			}
			Map<Long, Short> made = new HashMap<>();
			for (int at = 0; at < 4096; at++) {
				if (!full[at]) continue;
				int q = 0;
				for (int d = 2; d < 6 && q == 0; d++) q = sides[d][at];
				if (slanted && q == 0) q = sides[1][at] != 0 ? sides[1][at] : sides[0][at];
				int s = q, up = slanted ? q : sides[1][at], down = slanted ? q : sides[0][at];
				boolean glow = glows[at];
				v[at] = made.computeIfAbsent(s | (long)up << 16 | (long)down << 32 | (glow ? 1L << 48 : 0), k -> {
					Tile t = groups.get((s != 0 ? s : up != 0 ? up : down) - 1).tile;
					Tile a = up != 0 ? groups.get(up - 1).tile : t;
					Tile b = down != 0 ? groups.get(down - 1).tile : t;
					Stuff q2 = new Stuff(t, a, b, ior != 0 ? GLASS : OPAQUE, glow ? 3 : 0, clear, ior, ior != 0 ? Trait.NONE : trait(state));
					int have = stuffs.indexOf(q2);
					if (have < 0) {
						have = stuffs.size();
						stuffs.add(q2);
					}
					return (short)(have + 1);
				});
			}
			fill(v);
		}
		if (src.fluid != null) {
			boolean water = state.getFluidState().is(FluidTags.WATER);
			stuffs.add(liquid(src, water));
			short m = (short)stuffs.size();
			for (int at = 0; at < 4096; at++) if (v[at] == 0 && (at >> 4 & 15) < fluidHigh[at & 15 | at >> 4 & 240]) v[at] = m;
			if (light == null && emission > 0) light = new float[]{emission / 4f, 1, .5f, .2f};
		}
		return new Shape(v, stuffs, light);
	}

	private static boolean sameSpot(BakedQuad a, BakedQuad b) {
		float[] p = new float[12], q = new float[12];
		for (int c = 0; c < 4; c++) {
			var v = a.position(c);
			var w = b.position(c);
			p[3 * c] = v.x();
			p[3 * c + 1] = v.y();
			p[3 * c + 2] = v.z();
			q[3 * c] = w.x();
			q[3 * c + 1] = w.y();
			q[3 * c + 2] = w.z();
		}
		return sameSpot(p, q);
	}

	/** Dieselben vier Ecken, gleich in welcher Reihenfolge */
	private static boolean sameSpot(float[] a, float[] b) {
		for (int i = 0; i < 4; i++) {
			boolean found = false;
			for (int j = 0; j < 4 && !found; j++) found = Math.abs(a[3 * i] - b[3 * j]) + Math.abs(a[3 * i + 1] - b[3 * j + 1]) + Math.abs(a[3 * i + 2] - b[3 * j + 2]) < .02f;
			if (!found) return false;
		}
		return true;
	}

	/** Was von außen nicht erreichbar ist, ist voll */
	private static void fill(short[] v) {
		final int n = 18;
		byte[] open = new byte[n * n * n];
		int[] queue = new int[n * n * n];
		int head = 0, tail = 0;
		queue[tail++] = 0;
		open[0] = 1;
		int[] step = {1, -1, n, -n, n * n, -n * n};
		while (head < tail) {
			int at = queue[head++], x = at % n, y = at / n % n, z = at / n / n;
			for (int k = 0; k < 6; k++) {
				int c = k < 2 ? x : k < 4 ? y : z;
				if ((k & 1) == 0 ? c == n - 1 : c == 0) continue;
				int to = at + step[k], a = to % n - 1, b = to / n % n - 1, e = to / n / n - 1;
				if (open[to] != 0 || ((a | b | e) & ~15) == 0 && v[a + 16 * (b + 16 * e)] != 0) continue;
				open[to] = 1;
				queue[tail++] = to;
			}
		}
		for (int z = 0; z < 16; z++) for (int y = 0; y < 16; y++) for (int x = 0; x < 16; x++) {
			int at = x + 16 * (y + 16 * z);
			if (v[at] == 0 && open[x + 1 + n * (y + 1 + n * (z + 1))] == 0) v[at] = x > 0 && v[at - 1] != 0 ? v[at - 1] : 1;
		}
	}

	// ------------------------------------------------------------ Kacheln

	/** Farbe RGB + Höhe und Normale x y, Rauheit, F0 */
	private void bake(Tile tile, int size, MemorySegment color, MemorySegment surface, TextureAtlasSprite moving, int picture) {
		int n = size * size;
		float[] c = new float[4 * n], f = new float[5 * n];
		for (int i = 0; i < n; i++) {
			f[5 * i] = f[5 * i + 1] = .5f;
			f[5 * i + 2] = .85f;
			f[5 * i + 3] = .04f;
			f[5 * i + 4] = 1;
		}
		for (Layer l : tile.layers) {
			Maps maps = this.maps(l.sprite);
			if (l.sprite == moving) maps = new Maps(this.picture(l.sprite, picture), maps.normal, maps.specular);
			float[] m = new float[6];
			for (int k = 0; k < 6; k++) m[k] = l.m.get(k) / 4096f;
			float si = Math.max((float)Math.hypot(m[0], m[3]), 1e-6f), sj = Math.max((float)Math.hypot(m[1], m[4]), 1e-6f);
			float tr = (l.tint >> 16 & 255) / 255f, tg = (l.tint >> 8 & 255) / 255f, tb = (l.tint & 255) / 255f;
			for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
				float i = (x + .5f) / size, j = (y + .5f) / size;
				if (l.box != null && (i * 256 < l.box.get(0) || j * 256 < l.box.get(1) || i * 256 >= l.box.get(2) || j * 256 >= l.box.get(3))) continue;
				float u = m[0] * i + m[1] * j + m[2], w = m[3] * i + m[4] * j + m[5];
				if (l.box == null) { // das Muster geht über die Fläche hinaus weiter
					u -= (float)Math.floor(u);
					w -= (float)Math.floor(w);
				}
				int p = maps.color.at(u, w), at = y * size + x;
				float a = (p >>> 24) / 255f;
				if (a < HOLE) continue;
				float shade = 1;
				if (maps.normal != null) {
					int q = maps.normal.at(u, w);
					float nu = (q >> 16 & 255) / 127.5f - 1, nv = (q >> 8 & 255) / 127.5f - 1;
					shade = .4f + .6f * (q & 255) / 255f;
					f[5 * at] = mix(f[5 * at], .5f + .5f * (nu * m[0] + nv * m[3]) / si, a);
					f[5 * at + 1] = mix(f[5 * at + 1], .5f + .5f * (nu * m[1] + nv * m[4]) / sj, a);
					f[5 * at + 4] = mix(f[5 * at + 4], Math.clamp(1 - (1 - (q >>> 24) / 255f) * 3, 0f, 1f), a);
				}
				if (maps.specular != null) {
					int q = maps.specular.at(u, w);
					f[5 * at + 2] = mix(f[5 * at + 2], 1 - (q >> 16 & 255) / 255f, a);
					f[5 * at + 3] = a > .5f ? Math.max((q >> 8 & 255) / 255f, .02f) : f[5 * at + 3];
				}
				c[4 * at] = mix(c[4 * at], (p >> 16 & 255) / 255f * tr * shade, a);
				c[4 * at + 1] = mix(c[4 * at + 1], (p >> 8 & 255) / 255f * tg * shade, a);
				c[4 * at + 2] = mix(c[4 * at + 2], (p & 255) / 255f * tb * shade, a);
				c[4 * at + 3] += a * (1 - c[4 * at + 3]);
			}
		}
		float[] mean = new float[4];
		for (int i = 0; i < n; i++) if (c[4 * i + 3] > 0) {
			for (int k = 0; k < 3; k++) mean[k] += c[4 * i + k] /= c[4 * i + 3];
			mean[3]++;
		}
		for (int i = 0; i < n; i++) {
			// Löcher sind in den Voxeln schon Luft; ihr Rand soll nicht dunkel werden
			boolean hole = c[4 * i + 3] == 0;
			for (int k = 0; k < 3; k++) color.set(ValueLayout.JAVA_BYTE, 4L * i + k, unit(hole ? mean[k] / Math.max(mean[3], 1) : c[4 * i + k]));
			color.set(ValueLayout.JAVA_BYTE, 4L * i + 3, unit(tile.glass ? c[4 * i + 3] : f[5 * i + 4]));
			for (int k = 0; k < 4; k++) surface.set(ValueLayout.JAVA_BYTE, 4L * i + k, unit(f[5 * i + k]));
		}
	}

	private static float mix(float a, float b, float t) {
		return a + (b - a) * t;
	}

	private static byte unit(float x) {
		return (byte)Math.clamp(Math.round(x * 255), 0, 255);
	}
}
