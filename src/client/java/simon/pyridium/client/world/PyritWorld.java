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
import simon.pyridium.client.gpu.WorldNative;

/** Die Welt durch Pyrit: Kamera, Sonne und Chunks des Spiels hinein, das Bild ins Hauptziel. */
public final class PyritWorld {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static final long VIEW = MemoryUtil.nmemCalloc(1, 136), STATS = MemoryUtil.nmemCalloc(1, 48);
	private static final long START = System.nanoTime();
	/** Höchstens so viel eines Bilds für geladene Chunks */
	private static final long SYNC_NANOS = Long.getLong("pyridium.sectionNanos", 1_500_000L);
	/** Strahlen je Bildkante, .25 bis 1; 0 = so viele, wie schnell genug gehen */
	static final float SHARE = Float.parseFloat(System.getProperty("pyridium.scale", "0"));
	private static final float BUDGET_MS = Float.parseFloat(System.getProperty("pyridium.budgetMs", "8"));

	private static boolean created, entered, failed;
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
		if (level != null) ChunkStore.left(level);
		level = next;
		SectionSync.reset();
		Weather.reset();
		entered = ready = failed = false;
		if (next == null && created) try {
			far(Minecraft.getInstance(), true);
			WorldNative.enter("", "", false, null);
		} catch (RuntimeException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
	}

	private static float[] haze;
	private static long source;

	/** Was noch niemand betreten hat, kommt in der Ferne direkt aus der Weltgenerierung */
	private static void far(Minecraft mc, boolean leave) {
		String name = leave || !mc.hasSingleplayerServer() ? null : mc.level.dimension().identifier().toString();
		long now = name == null ? 0 : Source.handle(name);
		if (now == source) return;
		if (now == 0) WorldNative.source(0, 0, 0, 0);
		else {
			WorldNative.source(Source.blocks(), now, Source.mark(name), mc.level.getMinY() + 64);
			LOGGER.info("Pyridium: Fernsicht aus Pyridgen");
		}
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

	private static void prepare(Minecraft mc, int width, int height, Vector4f fog) {
		if (created && models != mc.getModelManager().getBlockStateModelSet()) {
			LOGGER.info("Pyridium: neue Ressourcen, alles wird neu gebaut");
			EntityScene.reset();
			ParticleScene.reset();
			created = entered = false;
			source = 0;
			WorldNative.destroy();
			SectionSync.again(mc.level);
		}
		if (!created) {
			BlockLook.create(width, height, ChunkStore.cache());
			models = mc.getModelManager().getBlockStateModelSet();
			created = true;
		}
		if (!entered) {
			far(mc, true);
			ChunkStore.Places places = ChunkStore.enter(mc.level);
			DimensionType type = mc.level.dimensionType();
			haze = type.skybox() != DimensionType.Skybox.OVERWORLD ? haze(fog) : null;
			WorldNative.enter(places.regions().toString(), places.cache().toString(), type.hasCeiling(), haze);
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
		far(mc, false);
		WorldNative.resize(width, height);
	}

	public static void render(CameraRenderState camera, Vector4f fog) {
		Minecraft mc = Minecraft.getInstance();
		if (failed || !camera.initialized || mc.level == null) return;
		try {
			if (level != mc.level) levelChanged(mc.level);
			PydTexture target = (PydTexture)mc.gameRenderer.mainRenderTarget().getColorTexture();
			int width = target.getWidth(0), height = target.getHeight(0);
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
			Vector3f sun = new Vector3f((float)-Math.sin(angle), (float)Math.cos(angle), .35f).normalize();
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
			WorldNative.frame(VIEW);
			WorldNative.order(Native.stream());
			Native.worldImage(WorldNative.image(), target.ptr, width, height);
			ready = true;
			report((t1 - t0) * 1e-6, (t2 - t1) * 1e-6);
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
