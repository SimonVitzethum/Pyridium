package simon.pyridium.client.world;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;

/**
 * Lädt die Klassen, die ein Beitritt braucht, neben dem Titelbild: Aus dem Jar holen, Mixins anwenden und binden
 * kostet sonst den Bildfaden in den ersten Sekunden der Welt einige Hundert Millisekunden. Ausgeführt wird davon
 * nichts. Welche es sind, steht in classes.txt; fehlt eine, lädt das Spiel sie wie sonst auch.
 */
public final class Classes {
	private static boolean started;

	private Classes() {}

	public static void warm() {
		if (started) return;
		started = true;
		Thread t = new Thread(Classes::load, "Pyridium-Klassen");
		t.setDaemon(true);
		t.setPriority(Thread.MIN_PRIORITY);
		t.start();
	}

	private static void load() {
		ClassLoader from = Classes.class.getClassLoader();
		try (var in = from.getResourceAsStream("assets/pyridium/classes.txt")) {
			if (in == null) return;
			var lines = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
			for (String name; (name = lines.readLine()) != null; ) {
				try {
					Class.forName(name, false, from).getDeclaredMethods(); // bindet sie auch, ohne sie zu starten
				} catch (ClassNotFoundException | LinkageError e) {
					// andere Fassung oder ein Mod, der nicht da ist
				}
			}
		} catch (IOException e) {
			// dann eben später
		}
	}
}
