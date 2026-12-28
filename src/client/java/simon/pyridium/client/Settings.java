package simon.pyridium.client;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Properties;
import net.fabricmc.loader.api.FabricLoader;
import net.fabricmc.loader.api.entrypoint.PreLaunchEntrypoint;
import simon.pyridium.client.world.PyritWorld;

/** Einstellungen aus config/pyridium.properties; was als -Dpyridium.… angegeben ist, geht vor */
public final class Settings implements PreLaunchEntrypoint {
	private static final String FRESH = """
		# Einstellungen von Pyridium, gelesen beim Start.
		#
		# Strahlen je Bildkante, 0.25 bis 1. 0: so viele, wie schnell genug gehen (1, 0.7 oder 0.5).
		# Das Bild hat immer die volle Auflösung.
		scale=0
		""";
	private static final String FAR = "farView";
	private static final String FAR_NOTE = """

		# Fernsicht in Chunks, 512 bis 32768; auch im Spiel unter Grafikeinstellungen.
		""";
	/** Kleinste Fernsicht und Schritt des Reglers: so weit reicht das genaue Gelände */
	public static final int FAR_STEP = 512, FAR_MOST = 32768;
	private static final int FAR_USUAL = 16384;

	private static Path file() {
		return FabricLoader.getInstance().getConfigDir().resolve("pyridium.properties");
	}

	/** So weit reicht die Ferne, in Chunks */
	public static int far() {
		try {
			return Math.clamp(Integer.parseInt(System.getProperty("pyridium." + FAR, "" + FAR_USUAL).trim()), FAR_STEP, FAR_MOST);
		} catch (NumberFormatException e) {
			return FAR_USUAL;
		}
	}

	/** Gilt sofort und bleibt; alles andere in der Datei bleibt, wie es ist */
	public static void far(int chunks) {
		System.setProperty("pyridium." + FAR, "" + chunks);
		PyritWorld.reach();
		Path file = file();
		try {
			String old = Files.exists(file) ? Files.readString(file) : FRESH, line = FAR + "=" + chunks;
			String now = old.replaceAll("(?m)^[ \\t]*" + FAR + "[ \\t]*[=:].*$", line);
			if (now.equals(old) && !old.contains(line)) now = old + (old.endsWith("\n") ? "" : "\n") + FAR_NOTE + line + "\n";
			if (!now.equals(old)) Files.writeString(file, now);
		} catch (IOException e) {
			System.err.println("Pyridium: " + file + ": " + e);
		}
	}

	@Override
	public void onPreLaunch() {
		Path file = file();
		try {
			if (!Files.exists(file)) Files.writeString(file, FRESH + FAR_NOTE + FAR + "=" + FAR_USUAL + "\n");
			Properties p = new Properties();
			try (var in = Files.newBufferedReader(file)) {
				p.load(in);
			}
			for (String key : p.stringPropertyNames()) {
				if (System.getProperty("pyridium." + key) == null) System.setProperty("pyridium." + key, p.getProperty(key).trim());
			}
		} catch (IOException | IllegalArgumentException e) {
			System.err.println("Pyridium: " + file + ": " + e);
		}
	}
}
