package simon.pyridium.client;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Properties;
import net.fabricmc.loader.api.FabricLoader;
import net.fabricmc.loader.api.entrypoint.PreLaunchEntrypoint;

/** Einstellungen aus config/pyridium.properties; was als -Dpyridium.… angegeben ist, geht vor */
public final class Settings implements PreLaunchEntrypoint {
	private static final String FRESH = """
		# Einstellungen von Pyridium, gelesen beim Start.
		#
		# Strahlen je Bildkante, 0.25 bis 1. 0: so viele, wie schnell genug gehen (1, 0.7 oder 0.5).
		# Das Bild hat immer die volle Auflösung.
		scale=0
		""";

	@Override
	public void onPreLaunch() {
		Path file = FabricLoader.getInstance().getConfigDir().resolve("pyridium.properties");
		try {
			if (!Files.exists(file)) Files.writeString(file, FRESH);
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
