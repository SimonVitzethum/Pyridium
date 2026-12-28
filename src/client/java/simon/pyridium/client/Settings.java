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

		# Fernsicht in Chunks, bis 32768; 0: nur, was das Spiel selbst lädt. Auch im Spiel unter Grafikeinstellungen.
		""";
	private static final int FAR_USUAL = 16384;
	/** Stellungen des Reglers; in der Datei geht jeder Wert dazwischen */
	public static final int[] FAR_STEPS = {0, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, FAR_USUAL, 24576, 32768};

	private static Path file() {
		return FabricLoader.getInstance().getConfigDir().resolve("pyridium.properties");
	}

	/** So weit reicht die Ferne, in Chunks */
	public static int far() {
		try {
			return Math.clamp(Integer.parseInt(System.getProperty("pyridium." + FAR, "" + FAR_USUAL).trim()), 0, FAR_STEPS[FAR_STEPS.length - 1]);
		} catch (NumberFormatException e) {
			return FAR_USUAL;
		}
	}

	/** Die Stellung des Reglers, die dem eingestellten Wert am nächsten kommt */
	public static int farStep() {
		int far = far(), best = 0;
		for (int i = 0; i < FAR_STEPS.length; i++) if (Math.abs(FAR_STEPS[i] - far) < Math.abs(FAR_STEPS[best] - far)) best = i;
		return best;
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
