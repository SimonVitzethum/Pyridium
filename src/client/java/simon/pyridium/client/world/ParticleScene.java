package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.VertexConsumer;
import java.util.HashMap;
import java.util.Map;
import net.minecraft.client.Minecraft;
import net.minecraft.client.particle.SingleQuadParticle;
import net.minecraft.client.renderer.state.level.QuadParticleRenderState;
import net.minecraft.client.renderer.state.level.WeatherRenderState;
import net.minecraft.util.LightCoordsUtil;
import net.minecraft.world.phys.Vec3;
import org.lwjgl.system.MemoryUtil;
import simon.pyridium.client.backend.PydTexture;
import simon.pyridium.client.gpu.Native;
import simon.pyridium.client.gpu.WorldNative;

/** Die Teilchen des Spiels und das Wetter, als Teilchen von Pyrit: beleuchtet, mit Schatten und Spiegelbild. */
final class ParticleScene {
	private static final int SIZE = 64, MOST = 262144, IMAGES = 1023;
	private static long list;
	private static int count, room;

	private record Key(PydTexture texture, int x, int y, int w, int h) {
	}

	/** Bild -> Nummer bei Pyrit; sind alle vergeben, fällt das älteste weg */
	private static final Map<Key, Integer> SPRITES = new HashMap<>();
	private static final Key[] TAKEN = new Key[IMAGES + 1];
	private static int next = 1;

	private ParticleScene() {
	}

	/** Die Welt ist neu: Pyrit kennt keines der Bilder mehr */
	static void reset() {
		SPRITES.clear();
		java.util.Arrays.fill(TAKEN, null);
		next = 1;
	}

	static void begin() {
		count = 0;
	}

	static void show(long origin) {
		WorldNative.particles(list, count, origin);
	}

	private static long add() {
		if (count == MOST) return 0;
		if (count == room) list = MemoryUtil.nmemRealloc(list, (long)SIZE * (room = Math.max(1024, 2 * room)));
		long at = list + (long)SIZE * count++;
		MemoryUtil.memSet(at, 0, SIZE);
		MemoryUtil.memPutInt(at + 60, count); // Kennung
		return at;
	}

	static void add(QuadParticleRenderState state) {
		var textures = Minecraft.getInstance().getTextureManager();
		for (SingleQuadParticle.Layer layer : state.layers())
			if (textures.getTexture(layer.textureAtlasLocation()).getTexture() instanceof PydTexture t && !t.isClosed())
				state.buildLayer(layer, new Quads(t, layer.textureAtlasLocation().equals(net.minecraft.client.renderer.texture.TextureAtlas.LOCATION_PARTICLES)));
	}

	/** Aus vier Ecken wieder Mitte, Größe und Bild */
	private static final class Quads implements VertexConsumer {
		private final PydTexture texture;
		private final boolean whole;
		private final float[] p = new float[12], uv = new float[8];
		private int corner, color;

		Quads(PydTexture texture, boolean whole) {
			this.texture = texture;
			this.whole = whole;
		}

		@Override public VertexConsumer addVertex(float x, float y, float z) {
			p[3 * corner] = x;
			p[3 * corner + 1] = y;
			p[3 * corner + 2] = z;
			return this;
		}

		@Override public VertexConsumer setUv(float u, float v) {
			uv[2 * corner] = u;
			uv[2 * corner + 1] = v;
			return this;
		}

		@Override public VertexConsumer setColor(int argb) {
			color = argb;
			return this;
		}

		@Override public VertexConsumer setColor(int r, int g, int b, int a) {
			return setColor(a << 24 | r << 16 | g << 8 | b);
		}

		@Override public VertexConsumer setLight(int light) {
			if (++corner == 4) {
				corner = 0;
				finish(light);
			}
			return this;
		}

		private void finish(int light) {
			float dx = p[3] - p[0], dy = p[4] - p[1], dz = p[5] - p[2], size = (float)Math.sqrt(dx * dx + dy * dy + dz * dz);
			if (!(size > 1e-4f && size < 1e4f)) return; // manche entstehen oder vergehen mit Größe 0
			// Schwebstoffe im Wasser: im Spiel kaum ein Bildpunkt, hier dürfen sie keine lila Scheiben sein
			if ((color & 0xFFFFFF) == 0x6666B2 || (color & 0xFFFFFF) == 0x6666B3) {
				size *= .22f;
				color = 0x808F9C94;
			}
			long o = add();
			if (o == 0) return;
			for (int k = 0; k < 3; k++) {
				MemoryUtil.memPutFloat(o + 4L * k, .5f * (p[k] + p[6 + k]));
				MemoryUtil.memPutFloat(o + 32 + 4L * k, Shapes.LINEAR[color >> 16 - 8 * k & 255]);
			}
			MemoryUtil.memPutFloat(o + 12, size);
			MemoryUtil.memPutFloat(o + 28, 0);
			MemoryUtil.memPutFloat(o + 44, (color >>> 24) / 255f);
			MemoryUtil.memPutFloat(o + 48, light == LightCoordsUtil.FULL_BRIGHT ? 2 : 0);
			MemoryUtil.memPutInt(o + 56, sprite(texture, whole, uv[4], uv[5], uv[0], uv[1]));
		}

		@Override public VertexConsumer setUv1(int u, int v) { return this; }
		@Override public VertexConsumer setUv2(int u, int v) { return this; }
		@Override public VertexConsumer setUv3(float u, float v) { return this; }
		@Override public VertexConsumer setNormal(float x, float y, float z) { return this; }
		@Override public VertexConsumer setLineWidth(float width) { return this; }
	}

	private static int sprite(PydTexture t, boolean whole, float u0, float v0, float u1, float v1) {
		int tw = t.getWidth(0), th = t.getHeight(0);
		int w = Math.max(1, Math.round(Math.abs(u1 - u0) * tw)), h = Math.max(1, Math.round(Math.abs(v1 - v0) * th));
		int x = Math.round(Math.min(u0, u1) * tw), y = Math.round(Math.min(v0, v1) * th);
		if (!whole) { // Krümel: irgendein Stück der Blocktextur; auf ein Raster, damit es wenige verschiedene bleiben
			x = x / w * w;
			y = y / h * h;
		}
		x = Math.clamp(x, 0, tw - 1);
		y = Math.clamp(y, 0, th - 1);
		Key key = new Key(t, x, y, Math.min(w, tw - x), Math.min(h, th - y));
		Integer have = SPRITES.get(key);
		if (have != null) return have;
		int at = next;
		next = next % IMAGES + 1;
		if (TAKEN[at] != null) SPRITES.remove(TAKEN[at]);
		TAKEN[at] = key;
		SPRITES.put(key, at);
		upload(key, at);
		return at;
	}

	private static void upload(Key k, int index) {
		int size = Math.clamp(Integer.highestOneBit(Math.max(k.w, k.h) * 2 - 1), 4, 256);
		while (size < 32) size *= 2; // damit die Kanten der Texel scharf bleiben
		long in = MemoryUtil.nmemAlloc(4L * k.w * k.h), out = MemoryUtil.nmemAlloc(4L * size * size);
		try {
			Native.download2d(in, 4L * k.w, k.texture.ptr + 4L * ((long)k.y * k.texture.getWidth(0) + k.x), 4L * k.texture.getWidth(0), 4L * k.w, k.h);
			// Unter Durchsichtigem soll die Farbe weitergehen
			long r = 0, g = 0, b = 0, n = 0;
			for (int i = 0; i < k.w * k.h; i++) {
				int c = MemoryUtil.memGetInt(in + 4L * i);
				if (c >>> 24 < 26) continue;
				r += c & 255;
				g += c >> 8 & 255;
				b += c >> 16 & 255;
				n++;
			}
			int mean = n == 0 ? 0 : (int)(r / n | g / n << 8 | b / n << 16);
			for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
				int c = MemoryUtil.memGetInt(in + 4L * ((long)(y * k.h / size) * k.w + x * k.w / size));
				MemoryUtil.memPutInt(out + 4L * (y * size + x), c >>> 24 < 26 ? mean : c);
			}
			WorldNative.sprite(index, size, out);
		} finally {
			MemoryUtil.nmemFree(in);
			MemoryUtil.nmemFree(out);
		}
	}

	/** Regen und Schnee in denselben Säulen wie im Spiel, aber als einzelne Tropfen und Flocken */
	static void weather(WeatherRenderState w, Vec3 camera, float time) {
		if (w.intensity <= 0) return;
		int drops = Math.max(1, Math.round(8 * w.intensity)), flakes = Math.max(1, Math.round(10 * w.intensity));
		for (var c : w.rainColumns) for (int i = 0; i < drops; i++) fall(c.x(), c.z(), c.bottomY(), c.topY(), i, camera, time, 1.1f, true);
		for (var c : w.snowColumns) for (int i = 0; i < flakes; i++) fall(c.x(), c.z(), c.bottomY(), c.topY(), i, camera, time, .07f, false);
	}

	private static void fall(int x, int z, int low, int high, int i, Vec3 camera, float time, float speed, boolean rain) {
		int h = x * 73856093 ^ z * 19349663 ^ i * 83492791;
		h = (h ^ h >>> 15) * 0x2c1b3c6d;
		h ^= h >>> 12;
		float a = (h & 1023) / 1024f, b = (h >> 10 & 1023) / 1024f, c = (h >>> 20 & 1023) / 1024f;
		int span = 32; // Tropfen kehren nach so viel Weg wieder, unabhängig von der Höhe der Säule
		double y = -((time * speed * (.85 + .3 * c)) + c * span * 7) % span;
		y = Math.floor((high - y) / span) * span + y; // der höchste Durchgang unter der Decke
		if (y < low || y > high) return;
		float sway = rain ? 0 : .25f * (float)Math.sin(time * .05f + 6.28f * a);
		long o = add();
		if (o == 0) return;
		MemoryUtil.memPutFloat(o, (float)(x + a + sway - camera.x));
		MemoryUtil.memPutFloat(o + 4, (float)(y - camera.y));
		MemoryUtil.memPutFloat(o + 8, (float)(z + b + sway - camera.z));
		MemoryUtil.memPutFloat(o + 12, rain ? .018f : .045f);
		if (rain) MemoryUtil.memPutFloat(o + 20, -.45f);
		for (int k = 0; k < 3; k++) MemoryUtil.memPutFloat(o + 32 + 4L * k, rain ? .55f + .1f * k : .9f);
		MemoryUtil.memPutFloat(o + 44, rain ? .35f : .9f);
		MemoryUtil.memPutFloat(o + 52, rain ? .6f : .3f);
		MemoryUtil.memPutInt(o + 60, (h & 0x7fffff) | 0x800000);
	}
}
