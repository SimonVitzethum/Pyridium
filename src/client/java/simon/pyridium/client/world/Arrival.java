package simon.pyridium.client.world;

import com.mojang.logging.LogUtils;
import java.io.IOException;
import java.io.Reader;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Base64;
import java.util.Properties;
import java.util.UUID;
import net.minecraft.client.CloudStatus;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.screens.DisconnectedScreen;
import net.minecraft.client.gui.screens.LevelLoadingScreen;
import net.minecraft.client.gui.screens.TitleScreen;
import net.minecraft.client.gui.screens.worldselection.CreateWorldScreen;
import net.minecraft.client.gui.screens.worldselection.SelectWorldScreen;
import net.minecraft.client.gui.screens.multiplayer.JoinMultiplayerScreen;
import net.minecraft.client.server.IntegratedServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.attribute.EnvironmentAttributes;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.level.storage.LevelResource;
import net.minecraft.world.phys.Vec2;
import net.minecraft.world.phys.Vec3;
import org.slf4j.Logger;
import simon.pyridgen.Source;
import simon.pyridium.client.gpu.WorldNative;

/**
 * Welten betreten, ohne dass man sieht, wie sie entstehen. Während der Server startet oder die Verbindung
 * aufgebaut wird, hat die Grafik nichts zu tun: dann kommt schon die Ferne um den Ort ins Feld, an dem der
 * Spieler gleich steht. Der Ladebildschirm geht erst zu, wenn ringsum nichts mehr fehlt; die Chunks des
 * Spiels lösen die der Ferne danach unbemerkt ab.
 */
public final class Arrival {
	private static final Logger LOGGER = LogUtils.getLogger();
	private static final boolean REPORT = Boolean.getBoolean("pyridium.arrival");
	/** Länger hält die Umgebung den Spieler nicht auf, ms */
	private static final long PATIENCE = 8000;
	/** So weit muss alles da sein, was die Ferne liefern kann; und so weit, was nur das Spiel hat. Chunks */
	private static final int AROUND = 12, CLOSE = 3;

	/** Wo jemand steht und woher die Ferne dort kommt. haze: null unter freiem Himmel. view: der letzte Blick, null: unbekannt */
	record Stay(String dimension, Path regions, Path cache, boolean roof, int floor, long mark, double[] eye, float[] haze, byte[] view) {
		boolean near(Stay o) {
			return dimension.equals(o.dimension) && regions.equals(o.regions) && cache.equals(o.cache) && Math.hypot(eye[0] - o.eye[0], eye[2] - o.eye[2]) <= 128;
		}
	}

	private static volatile Stay offered; // vom eigenen Server: hier wird der Spieler stehen
	private static volatile String asked;
	private static volatile Stay plan, laid;
	private static volatile boolean stop, whole; // whole: um `laid` herum ist alles da
	private static Thread worker; // bereitet vor, solange es keine Welt gibt
	private static long menuSince;
	private static String current;
	private static volatile long since, first, nextReport;
	private static boolean landed, placed;
	private static long shown;
	private static IntegratedServer left; // in dieser Welt war der Spieler schon

	private Arrival() {
	}

	public static void connecting(Minecraft mc, String address) {
		click(mc, "server " + address);
	}

	/** Eine Dimension kommt gleich dran: was sie erzeugt, darf schon aufgehen */
	public static void starting(ServerLevel level) {
		if (level.getServer().isSingleplayer()) Source.handle(level.dimension().identifier().toString());
	}

	/** Auf dem Server, noch bevor der Spieler da ist. angle: Gier- und Nickwinkel, null: der Ort stimmt nur ungefähr */
	public static void expect(ServerLevel level, Vec3 at, Vec2 angle) {
		try {
			DimensionType type = level.dimensionType();
			ChunkStore.Places p = ChunkStore.own(level.getServer(), level.dimension());
			float[] haze = type.skybox() == DimensionType.Skybox.OVERWORLD ? null : new float[]{.1f, .06f, .06f};
			double[] eye = {at.x, at.y + 1.62, at.z};
			offered = new Stay(level.dimension().identifier().toString(), p.regions(), p.cache(), type.hasCeiling(), level.getMinY(), 0,
				eye, haze, angle == null ? null : view(level, eye, angle));
		} catch (RuntimeException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
	}

	/** So wird der Spieler gleich schauen; derselbe Aufbau wie in PyritWorld */
	private static byte[] view(ServerLevel level, double[] eye, Vec2 angle) {
		Vec3 f = Vec3.directionFromRotation(angle.y, angle.x), u = Vec3.directionFromRotation(angle.y - 90, angle.x);
		var options = Minecraft.getInstance().options;
		float sun = (float)Math.toRadians(level.environmentAttributes().getValue(EnvironmentAttributes.SUN_ANGLE, new Vec3(eye[0], eye[1], eye[2])));
		return PyritWorld.view(eye, f.toVector3f(), u.toVector3f(), (float)Math.toRadians(options.fov().get()), sun, level.getRainLevel(1),
			options.getCloudStatus() != CloudStatus.OFF);
	}

	private static String key(IntegratedServer server) {
		return key(server.getWorldPath(LevelResource.ROOT));
	}

	private static String key(Path world) {
		return "welt " + world.toAbsolutePath().normalize();
	}

	/** Spielstand oder Server ist gewählt: ab jetzt neben allem anderen her. Render-Thread; world: null, wenn noch unbekannt */
	public static void click(Minecraft mc, String key) {
		if (PyritWorld.broken() || PyritWorld.outdated(mc) || mc.level != null) return;
		forget(mc);
		if (mc.getSingleplayerServer() == null) left = null;
		asked = key;
		stop = false;
		since = System.nanoTime() / 1_000_000;
		var target = mc.gameRenderer.mainRenderTarget();
		int width = target.width, height = target.height;
		worker = new Thread(() -> work(mc, width, height), "Pyridium Ankunft");
		worker.setDaemon(true);
		worker.start();
	}

	public static void open(Minecraft mc, Path world) {
		click(mc, world == null ? null : key(world)); // null: wird gerade erst erstellt
	}

	private static void work(Minecraft mc, int width, int height) {
		PyritWorld.guard(() -> {
			while (!stop && mc.getModelManager().getBlockStateModelSet() == null) rest();
			if (!stop) PyritWorld.create(mc, width, height);
			String key = null;
			while (!stop && !PyritWorld.broken()) {
				IntegratedServer server = mc.getSingleplayerServer();
				if (asked == null && server != null && server != left) asked = key = key(server); // eine neue Welt: was hier früher lag, gilt nicht
				if (asked != null && !asked.equals(key)) {
					key = asked;
					plan = read(key);
				}
				Stay o = offered;
				if (o != null) {
					offered = null;
					// Der Server weiß es besser als die Erinnerung
					if (plan != null && plan.view == null && plan.near(o)) { // genauer als vorhin; das Feld liegt schon richtig
						if (laid == plan) laid = o;
						plan = o;
						whole = false;
					} else if (plan == null || !plan.near(o)) plan = o;
				}
				if (plan == null) {
					rest();
					continue;
				}
				if (plan != laid) {
					if (REPORT) LOGGER.info("Ankunft: vorbereitet wird {} bei {} {}", plan.dimension, (int)plan.eye[0], (int)plan.eye[2]);
					whole = false;
					PyritWorld.lay(mc, plan);
					laid = plan;
				}
				PyritWorld.far(mc, plan.dimension, plan.floor);
				if (!WorldNative.prepare(plan.eye, plan.view)) rest();
				if (!whole && WorldNative.land(AROUND, 0, false)) {
					whole = true;
					if (REPORT) LOGGER.info("Ankunft: Umgebung da, {} ms nach dem Klick", System.nanoTime() / 1_000_000 - since);
					if (plan.view != null) return; // weiter geht es im Bild
				}
			}
		});
	}

	private static void rest() {
		try {
			Thread.sleep(1);
		} catch (InterruptedException e) {
			stop = true;
		}
	}

	/** Danach gehört das Feld wieder dem Render-Thread */
	static void halt() {
		Thread t = worker;
		if (t == null || t == Thread.currentThread()) return;
		stop = true;
		try {
			t.join();
		} catch (InterruptedException e) {
			Thread.currentThread().interrupt();
		}
		worker = null;
	}

	/** Render-Thread, jedes Bild ohne Welt: kam die Verbindung nicht zustande? */
	public static void idle(Minecraft mc) {
		var screen = mc.gui.screen();
		if (worker == null && laid == null) return;
		boolean menu = mc.getSingleplayerServer() == null && (screen instanceof TitleScreen || screen instanceof JoinMultiplayerScreen || screen instanceof DisconnectedScreen
			|| screen instanceof SelectWorldScreen || screen instanceof CreateWorldScreen);
		long now = System.nanoTime() / 1_000_000;
		if (!menu) menuSince = now;
		else if (now - menuSince > 1000) forget(mc);
	}

	private static void forget(Minecraft mc) {
		halt();
		if (laid != null) PyritWorld.clear(mc);
		laid = plan = offered = null;
		asked = null;
		whole = false;
		shown = 0;
		menuSince = System.nanoTime() / 1_000_000;
	}

	/** Pyrit fängt von vorn an: im Feld liegt nichts mehr */
	static void lost() {
		laid = null;
		whole = false;
	}

	/** Nur solange der Faden dafür fertig ist */
	private static boolean mine() {
		if (worker != null && !worker.isAlive()) halt();
		return worker == null;
	}

	/** Statt des Ladebildschirms: der Blick, mit dem es gleich weitergeht. Vor der Oberfläche gezeichnet */
	public static boolean show(Minecraft mc) {
		if (!whole || !mine() || laid == null || laid.view == null) return false;
		PyritWorld.far(mc, laid.dimension, laid.floor);
		if (shown == 0) {
			shown = System.nanoTime() / 1_000_000;
			if (REPORT) LOGGER.info("Ankunft: Welt zu sehen");
			return false; // die Oberfläche dieses Bildes zeigt noch den Ladebalken
		}
		PyritWorld.show(mc, laid.view);
		return true;
	}

	/** Verdeckt die Welt den Ladebildschirm? Dauert es doch lange, soll er wieder sagen, was los ist */
	public static boolean covers() {
		return shown != 0 && System.nanoTime() / 1_000_000 - shown < PATIENCE;
	}

	/** Dauert es wohl nicht mehr lange? */
	public static boolean soon() {
		return !PyritWorld.broken() && System.nanoTime() / 1_000_000 - since < PATIENCE;
	}

	/** Der Server hat gesagt, wo der Spieler steht */
	public static void place() {
		placed = true;
	}

	static boolean placed() {
		return placed || System.nanoTime() / 1_000_000 - since > 2000;
	}

	/** Liegt diese Dimension schon im Feld? */
	static Stay taken(Minecraft mc, ChunkStore.Places places) {
		IntegratedServer own = mc.getSingleplayerServer();
		current = own != null ? key(own) : mc.getCurrentServer() != null ? "server " + mc.getCurrentServer().ip : null;
		Stay s = laid;
		left = own;
		laid = plan = offered = null;
		asked = null;
		whole = false;
		return s != null && s.regions.equals(places.regions()) && s.cache.equals(places.cache()) ? s : null;
	}

	/** Eine Welt beginnt */
	static void begin() {
		since = System.nanoTime() / 1_000_000;
		first = nextReport = 0;
		placed = false;
		landed = false;
	}

	/** Der Spieler wartet noch, aber nie ewig */
	public static boolean waiting() {
		return !PyritWorld.isReady() && System.nanoTime() / 1_000_000 - since < 2 * PATIENCE;
	}

	/** Nach jedem Bild, bis alles da ist */
	static boolean complete() {
		long now = System.nanoTime() / 1_000_000;
		if (first == 0) first = now;
		// Ist der Ladebildschirm schon weg, sieht man die Lücken: dann soll die Ferne nicht noch länger warten
		boolean open = !(Minecraft.getInstance().gui.screen() instanceof LevelLoadingScreen);
		return WorldNative.land(AROUND, CLOSE, now - first > (open ? 300 : PATIENCE));
	}

	static void report(Minecraft mc) {
		boolean in = !(mc.gui.screen() instanceof LevelLoadingScreen);
		if (in) shown = 0;
		if (!REPORT) return;
		long now = System.nanoTime() / 1_000_000 - since;
		if (in && !landed) LOGGER.info("Ankunft {} ms: Ladebildschirm zu", now);
		else if (now < nextReport || now > 15000) return;
		landed = in;
		nextReport = now + 100;
		long a = WorldNative.around(4), b = WorldNative.around(12), c = WorldNative.around(32);
		LOGGER.info("Ankunft {} ms: es fehlen {}+{} von 81, {}+{} von 625, {}+{} von 4225", now, (int)a, a >> 32, (int)b, b >> 32, (int)c, c >> 32);
		if (landed && c == 0) nextReport = Long.MAX_VALUE; // die Frage hält die Welt auf
	}

	// ------------------------------------------------------------ Erinnerung

	private static Path file(String key) {
		return ChunkStore.cache().resolveSibling("zuletzt").resolve(UUID.nameUUIDFromBytes(key.getBytes(StandardCharsets.UTF_8)) + ".txt");
	}

	/** Beim Verlassen: hier geht es das nächste Mal weiter */
	static void remember(Stay s) {
		if (current == null) return;
		Properties p = new Properties();
		p.setProperty("dimension", s.dimension);
		p.setProperty("regions", s.regions.toString());
		p.setProperty("cache", s.cache.toString());
		p.setProperty("roof", Boolean.toString(s.roof));
		p.setProperty("floor", Integer.toString(s.floor));
		p.setProperty("mark", Long.toHexString(s.mark));
		p.setProperty("eye", s.eye[0] + " " + s.eye[1] + " " + s.eye[2]);
		if (s.haze != null) p.setProperty("haze", s.haze[0] + " " + s.haze[1] + " " + s.haze[2]);
		p.setProperty("view", Base64.getEncoder().encodeToString(s.view));
		Path file = file(current);
		try {
			Files.createDirectories(file.getParent());
			try (Writer w = Files.newBufferedWriter(file)) {
				p.store(w, null);
			}
		} catch (IOException e) {
			LOGGER.warn("Pyridium: {}", e.toString());
		}
	}

	private static float[] floats(String s) {
		String[] v = s.split(" ");
		return new float[]{Float.parseFloat(v[0]), Float.parseFloat(v[1]), Float.parseFloat(v[2])};
	}

	private static Stay read(String key) {
		return read(file(key));
	}

	private static Stay read(Path file) {
		if (!Files.isRegularFile(file)) return null;
		Properties p = new Properties();
		try (Reader r = Files.newBufferedReader(file)) {
			p.load(r);
			String[] e = p.getProperty("eye").split(" ");
			String haze = p.getProperty("haze");
			return new Stay(p.getProperty("dimension"), Path.of(p.getProperty("regions")), Path.of(p.getProperty("cache")), Boolean.parseBoolean(p.getProperty("roof")),
				Integer.parseInt(p.getProperty("floor")), Long.parseUnsignedLong(p.getProperty("mark"), 16), new double[]{Double.parseDouble(e[0]), Double.parseDouble(e[1]), Double.parseDouble(e[2])},
				haze == null ? null : floats(haze), Base64.getDecoder().decode(p.getProperty("view")));
		} catch (IOException | RuntimeException e) {
			LOGGER.warn("Pyridium: {} unlesbar: {}", file, e.toString());
			return null;
		}
	}
}
