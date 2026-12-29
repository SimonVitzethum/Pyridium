package simon.pyridium.client.world;

import com.mojang.logging.LogUtils;
import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.client.renderer.block.BlockStateModelSet;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import net.minecraft.world.attribute.EnvironmentAttributes;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.phys.Vec3;
import org.joml.Vector3f;
import org.joml.Vector4f;
import org.lwjgl.system.MemoryUtil;
import org.slf4j.Logger;
import simon.pyridgen.Source;
import simon.pyridium.client.backend.PydTexture;
import simon.pyridium.client.gpu.Native;
import simon.pyridium.client.Settings;
import simon.pyridium.client.gpu.WorldNative;

/** Die Welt durch Pyrit: Kamera, Sonne und Chunks des Spiels hinein, das Bild ins Hauptziel. */
public final class PyritWorld {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static final int VIEW_BYTES = 136;
	private static final long VIEW = MemoryUtil.nmemCalloc(1, VIEW_BYTES), STATS = MemoryUtil.nmemCalloc(1, 48);
	private static final long START = System.nanoTime();
	/** Höchstens so viel eines Bilds für geladene Chunks */
	private static final long SYNC_NANOS = Long.getLong("pyridium.sectionNanos", 1_500_000L);
	/** Strahlen je Bildkante, .25 bis 1; 0 = so viele, wie schnell genug gehen */
	static final float SHARE = Float.parseFloat(System.getProperty("pyridium.scale", "0"));
	private static final float BUDGET_MS = Float.parseFloat(System.getProperty("pyridium.budgetMs", "8"));

	private static volatile boolean created, entered, failed;
	private static BlockStateModelSet models; // nach neuen Ressourcen ein anderes Objekt
	private static ClientLevel level;
	private static volatile boolean ready;
	private static long nextLog, camStart, worldFrames;
	private static int frames;
	private static double sumTrace, sumFilter, sumCpu, sumSync, sumBodies;

	private PyritWorld() {
	}

	/** Diagnose: Bilder seit Start der festen Testkamera */
	public static long worldFrames() {
		return worldFrames;
	}

	public static boolean isReady() {
		return ready || failed;
	}

	/** Weltwechsel oder Verlassen. Das Aussehen der Blöcke bleibt, das Feld wird geleert */
	public static void levelChanged(ClientLevel next) {
		if (next == level) return;
		if (level != null) {
			if (entered && ready && !failed) remember();
			ChunkStore.left(level);
		}
		level = next;
		SectionSync.reset();
		Weather.reset();
		entered = ready = failed = false;
		Arrival.begin();
		if (next == null) clear(Minecraft.getInstance());
	}

	/** Feld leeren */
	static void clear(Minecraft mc) {
		Arrival.halt();
		if (!created) return;
		try {
			far(mc, null, 0);
			WorldNative.enter("", "", false, null);
		} catch (RuntimeException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
	}

	private static ChunkStore.Places places;

	private static void remember() {
		DimensionType type = level.dimensionType();
		double[] eye = {MemoryUtil.memGetDouble(VIEW), MemoryUtil.memGetDouble(VIEW + 8), MemoryUtil.memGetDouble(VIEW + 16)};
		byte[] view = new byte[VIEW_BYTES];
		for (int i = 0; i < VIEW_BYTES; i++) view[i] = MemoryUtil.memGetByte(VIEW + i);
		Arrival.remember(new Arrival.Stay(level.dimension().identifier().toString(), places.regions(), places.cache(), type.hasCeiling(), level.getMinY(), mark,
			eye, haze, view));
	}

	/** Noch ohne Welt: anlegen, was jede braucht. false: war schon da */
	static void create(Minecraft mc, int width, int height) {
		if (!failed) guard(() -> fresh(mc, width, height));
	}

	/** Neue Ressourcen: das räumt der Render-Thread */
	static boolean outdated(Minecraft mc) {
		return created && models != mc.getModelManager().getBlockStateModelSet();
	}

	static boolean broken() {
		return failed;
	}

	static void guard(Runnable r) {
		try {
			r.run();
		} catch (RuntimeException e) {
			failed = true;
			LOGGER.error("Pyridium: Welt abgeschaltet", e);
		}
	}

	private static Vector3f sun(float angle) {
		return new Vector3f((float)-Math.sin(angle), (float)Math.cos(angle), .35f).normalize();
	}

	/** Ein Blick, den es noch nicht gab */
	static byte[] view(double[] eye, Vector3f f, Vector3f u, float fov, float angle, float rain, boolean clouds) {
		var b = java.nio.ByteBuffer.allocate((int)VIEW_BYTES).order(java.nio.ByteOrder.nativeOrder());
		Vector3f s = sun(angle);
		b.putDouble(eye[0]).putDouble(eye[1]).putDouble(eye[2]);
		b.putFloat(f.x).putFloat(f.y).putFloat(f.z).putFloat(u.x).putFloat(u.y).putFloat(u.z).putFloat(fov).putFloat(0);
		b.putFloat(s.x).putFloat(s.y).putFloat(s.z).putFloat(0).putFloat(BUDGET_MS).putFloat(rain);
		b.putFloat(92, clouds ? 1 : 0);
		return b.array();
	}

	/** Noch ohne Welt: der Blick, mit dem es gleich weitergeht */
	static void show(Minecraft mc, byte[] view) {
		if (failed) return;
		PydTexture target = (PydTexture)mc.gameRenderer.mainRenderTarget().getColorTexture();
		int width = target.getWidth(0), height = target.getHeight(0);
		try {
			for (int i = 0; i < VIEW_BYTES; i++) MemoryUtil.memPutByte(VIEW + i, view[i]);
			MemoryUtil.memPutFloat(VIEW + 52, (float)((System.nanoTime() - START) * 1e-9));
			MemoryUtil.memPutFloat(VIEW + 96, 0); // kein Blitz, keine Ringe
			MemoryUtil.memPutInt(VIEW + 100, 0);
			MemoryUtil.memPutLong(VIEW + 128, 0);
			WorldNative.resize(width, height);
			Native.mark();
			WorldNative.frame(VIEW);
			WorldNative.order(Native.stream());
			Native.worldImage(WorldNative.image(), target.ptr, width, height);
		} catch (RuntimeException e) {
			failed = true;
			LOGGER.error("Pyridium: Welt abgeschaltet", e);
		}
	}

	/** Noch ohne Welt: das Feld für diesen Ort */
	static void lay(Minecraft mc, Arrival.Stay s) {
		far(mc, null, 0);
		haze = s.haze();
		if (s.mark() != 0) WorldNative.source(0, 0, 0, mark = s.mark(), s.floor() + 64);
		WorldNative.enter(s.regions().toString(), s.cache().toString(), s.roof(), haze);
	}

	/** Die Fernsicht wurde umgestellt */
	public static void reach() {
		if (created) WorldNative.reach(Settings.far());
	}

	private static float[] haze;
	private static long source, mark;

	/** Was noch niemand betreten hat, kommt in der Ferne direkt aus der Weltgenerierung */
	static void far(Minecraft mc, String name, int floor) {
		if (!mc.hasSingleplayerServer()) {
			if (name != null && mc.level == null) return; // der eigene Server entsteht erst noch
			name = null;
		}
		var server = mc.getSingleplayerServer();
		if (name != null && (server == null || !server.isRunning())) return; // geht gerade zu oder kommt erst
		long now = name == null ? 0 : Source.handle(name);
		// Solange sie noch aufgeht, gilt, was beim letzten Mal hier erzeugt wurde
		if (now == source && (now != 0 || mark == 0 || name != null && Source.opening(name, mc.level == null))) return;
		mark = now == 0 ? 0 : Source.mark(name);
		WorldNative.source(now == 0 ? 0 : Source.blocks(), now == 0 ? 0 : Source.land(), now, mark, floor + 64);
		if (now != 0) LOGGER.info("Pyridium: Fernsicht aus Pyridgen");
		source = now;
	}

	/** Kein Himmel: Licht in der Farbe des Nebels von überall */
	private static float[] haze(Vector4f fog) {
		float[] h = {fog.x, fog.y, fog.z};
		// Unter einem Dach erreicht nur der Dunst selbst die Flächen, er muss also kräftiger leuchten
		boolean roof = level.dimensionType().hasCeiling();
		for (int k = 0; k < 3; k++) h[k] = roof ? .22f + 1.8f * (float)Math.pow(h[k], 1.6) : .02f + .9f * h[k];
		return h;
	}

	private static void fresh(Minecraft mc, int width, int height) {
		// Ob die Annahmen stimmten, zeigt sich erst mit den Tags des Servers
		boolean other = created && !entered && mc.level != null && !Groups.fit();
		if (created && (other || models != mc.getModelManager().getBlockStateModelSet())) {
			LOGGER.info("Pyridium: neue {}, alles wird neu gebaut", other ? "Tags" : "Ressourcen");
			EntityScene.reset();
			ParticleScene.reset();
			created = entered = false;
			Arrival.lost();
			source = mark = 0;
			WorldNative.destroy();
			if (mc.level != null) SectionSync.again(mc.level);
		}
		if (!created) {
			BlockLook.create(width, height, ChunkStore.cache());
			models = mc.getModelManager().getBlockStateModelSet();
			created = true;
		}
	}

	private static void prepare(Minecraft mc, int width, int height, Vector4f fog) {
		fresh(mc, width, height);
		if (!entered) {
			places = ChunkStore.enter(mc.level);
			// Liegt um den Spieler schon alles bereit?
			if (Arrival.taken(mc, places) == null) {
				far(mc, null, 0);
				DimensionType type = mc.level.dimensionType();
				haze = type.skybox() != DimensionType.Skybox.OVERWORLD ? haze(fog) : null;
				WorldNative.enter(places.regions().toString(), places.cache().toString(), type.hasCeiling(), haze);
			}
			entered = true;
		} else if (haze != null) {
			// Die Nebelfarbe kommt verzögert und wandert zwischen den Biomen
			float[] now = haze(fog);
			float off = 0;
			for (int k = 0; k < 3; k++) off = Math.max(off, Math.abs(now[k] - haze[k]) / haze[k]);
			if (off > .03f) {
				haze = now;
				WorldNative.haze(now[0], now[1], now[2]);
			}
		}
		far(mc, mc.level.dimension().identifier().toString(), mc.level.getMinY());
		WorldNative.resize(width, height);
	}

	public static void render(CameraRenderState camera, Vector4f fog) {
		Minecraft mc = Minecraft.getInstance();
		Arrival.halt();
		if (failed || !camera.initialized || mc.level == null) return;
		try {
			if (level != mc.level) levelChanged(mc.level);
			PydTexture target = (PydTexture)mc.gameRenderer.mainRenderTarget().getColorTexture();
			int width = target.getWidth(0), height = target.getHeight(0);
			if (!Arrival.placed()) { // noch steht der Spieler irgendwo
				Arrival.show(mc);
				return;
			}
			prepare(mc, width, height, fog);
			long t0 = System.nanoTime();
			BlockLook.animate(System.nanoTime() / 50_000_000L);
			SectionSync.tick(ready ? SYNC_NANOS : 50_000_000L);
			long t1 = System.nanoTime();
			Vec3 p = camera.pos;
			Vector3f f = camera.orientation.transform(new Vector3f(0, 0, -1)), u = camera.orientation.transform(new Vector3f(0, 1, 0));
			// Diagnose: feste Kamera -Dpyridium.cam=x,y,z,yaw,pitch (Grad, Minecraft-Konvention)
			String fixed = System.getProperty("pyridium.cam");
			if (fixed != null) {
				// mehrere Posen mit ';' getrennt: Wechsel alle pyridium.camEvery ms (Standard wie Aufnahmen)
				String[] poses = fixed.split(";");
				long every = Long.getLong("pyridium.camEvery", Long.getLong("pyridium.shotEvery", 10000L));
				int pi = (int)(((System.currentTimeMillis() - START / 1000000L) / Math.max(every, 1L)) % poses.length);
				if (camStart == 0L) {
					camStart = System.currentTimeMillis();
				}
				pi = (int)(((System.currentTimeMillis() - camStart) / Math.max(every, 1L)) % poses.length);
				String[] v = poses[pi].split(",");
				p = new Vec3(Double.parseDouble(v[0]), Double.parseDouble(v[1]), Double.parseDouble(v[2]));
				// Diagnose: -Dpyridium.camYawRate=Grad/s und -Dpyridium.camSpeed=Bloecke/s lassen die feste Pose wandern
				// -Dpyridium.camFrameDt=<s>: Pose haengt vom Frameindex ab (reproduzierbar, fuer Rauschvergleiche)
				double frameDt = Double.parseDouble(System.getProperty("pyridium.camFrameDt", "0"));
				double secs = frameDt > 0 ? worldFrames * frameDt : (System.currentTimeMillis() - camStart) * 1e-3;
				worldFrames++;
				float yawRate = Float.parseFloat(System.getProperty("pyridium.camYawRate", "0"));
				double speed = Double.parseDouble(System.getProperty("pyridium.camSpeed", "0"));
				float yaw = (float)Math.toRadians(Float.parseFloat(v[3]) + yawRate * secs), pitch = (float)Math.toRadians(Float.parseFloat(v[4]));
				f = new Vector3f((float)(-Math.sin(yaw) * Math.cos(pitch)), (float)-Math.sin(pitch), (float)(Math.cos(yaw) * Math.cos(pitch)));
				if (speed != 0) {
					p = p.add(f.x * speed * secs, 0, f.z * speed * secs);
				}
				u = new Vector3f(0, 1, 0);
			}
			EntityScene.render(camera, p);
			long t2 = System.nanoTime();
			float m11 = camera.projectionMatrix.m11();
			float fov = m11 != 0 ? (float)(2 * Math.atan(1 / Math.abs(m11))) : 1.2f;
			if (!(fov > .05f && fov < 3)) fov = 1.2f;
			// Die Bahn der Sonne ist etwas geneigt, damit Schatten nicht genau an den Blöcken entlang fallen
			// Vanillas Himmelszustand bleibt leer, weil dessen SkyRenderer hier nie entsteht
			float angle = sunAngle = (float)Math.toRadians(mc.gameRenderer.mainCamera().attributeProbe()
				.getValue(EnvironmentAttributes.SUN_ANGLE, camera.cameraEntityPartialTicks));
			Vector3f sun = sun(angle);
			MemoryUtil.memPutDouble(VIEW, p.x);
			MemoryUtil.memPutDouble(VIEW + 8, p.y);
			MemoryUtil.memPutDouble(VIEW + 16, p.z);
			f.getToAddress(VIEW + 24);
			u.getToAddress(VIEW + 36);
			MemoryUtil.memPutFloat(VIEW + 48, fov);
			MemoryUtil.memPutFloat(VIEW + 52, (float)((System.nanoTime() - START) * 1e-9));
			sun.getToAddress(VIEW + 56);
			MemoryUtil.memPutFloat(VIEW + 72, BUDGET_MS);
			float rain = mc.level.getRainLevel(camera.cameraEntityPartialTicks);
			var at = net.minecraft.core.BlockPos.containing(p);
			var kind = mc.level.getBiome(at).value().getPrecipitationAt(at, mc.level.getSeaLevel());
			boolean falls = kind == net.minecraft.world.level.biome.Biome.Precipitation.RAIN, snows = kind == net.minecraft.world.level.biome.Biome.Precipitation.SNOW;
			MemoryUtil.memPutFloat(VIEW + 76, rain);
			MemoryUtil.memPutFloat(VIEW + 80, falls ? rain : 0);
			MemoryUtil.memPutFloat(VIEW + 84, snows ? rain : 0);
			MemoryUtil.memPutFloat(VIEW + 88, snows ? 1 : 0);
			MemoryUtil.memPutFloat(VIEW + 92, mc.options.getCloudStatus() == net.minecraft.client.CloudStatus.OFF ? 0 : 1);
			Weather.show(VIEW, p, mc.options.hideLightningFlash().get());
			Native.mark();
			WorldNative.frame(VIEW);
			WorldNative.order(Native.stream());
			Native.worldImage(WorldNative.image(), target.ptr, width, height);
			if (!ready) ready = Arrival.complete();
			Arrival.report(mc);
			report((t1 - t0) * 1e-6, (t2 - t1) * 1e-6);
			WorldNative.aside();
		} catch (RuntimeException e) {
			failed = true;
			LOGGER.error("Pyridium: Welt abgeschaltet", e);
		}
	}

	private static float sunAngle;

	private static void report(double sync, double bodies) {
		WorldNative.stats(STATS);
		frames++;
		sumTrace += MemoryUtil.memGetFloat(STATS);
		sumFilter += MemoryUtil.memGetFloat(STATS + 4);
		sumCpu += MemoryUtil.memGetFloat(STATS + 8);
		sumSync += sync;
		sumBodies += bodies;
		long now = System.currentTimeMillis();
		if (now < nextLog) return;
		Native.guiTime(STATS + 40);
		if (nextLog != 0) LOGGER.info(String.format(java.util.Locale.ROOT,
			"Pyridium: Strahlen %.2f ms (Maßstab %.2f, Sonne %.0f°), Bild %.2f ms, GUI %.2f ms (%d Aufrufe), CPU: Feld %.2f ms, Chunks %.2f ms, Wesen %.2f ms; %d Abschnitte, %d warten; %d Regionen offen, %d vom Feld auf der Platte; %d Körper, %d MiB frei",
			sumTrace / frames, MemoryUtil.memGetFloat(STATS + 36), Math.toDegrees(sunAngle), sumFilter / frames, MemoryUtil.memGetFloat(STATS + 40), (int)MemoryUtil.memGetFloat(STATS + 44), sumCpu / frames, sumSync / frames, sumBodies / frames, MemoryUtil.memGetInt(STATS + 12), MemoryUtil.memGetInt(STATS + 16),
			MemoryUtil.memGetInt(STATS + 20), MemoryUtil.memGetInt(STATS + 32), MemoryUtil.memGetInt(STATS + 28), MemoryUtil.memGetInt(STATS + 24)));
		nextLog = now + 5000;
		frames = 0;
		sumTrace = sumFilter = sumCpu = sumSync = sumBodies = 0;
	}
}
