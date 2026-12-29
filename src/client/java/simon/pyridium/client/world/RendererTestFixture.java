package simon.pyridium.client.world;

import com.mojang.logging.LogUtils;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import net.minecraft.client.Minecraft;
import org.slf4j.Logger;

/**
 * Fensterlose Tests an einer Wegwerfkopie: -Dpyridium.testCommands=DATEI mit Zeilen `Sekunde Befehl`,
 * gezählt ab dem ersten Bild der Welt. Geht nur zusammen mit -Dpyridium.headless=true.
 */
public final class RendererTestFixture {
	private static final Logger LOGGER = LogUtils.getLogger();

	private record Step(double at, String command) {
	}

	private static List<Step> steps;
	private static long start;

	private RendererTestFixture() {
	}

	private static double[] flight;
	private static long titleSince, worldSince;
	private static int opened;

	/** -Dpyridium.testOpen=Spielstand,Sekunden im Menü,Sekunden in der Welt,wie oft: öffnen und verlassen wie ein Spieler */
	private static void open(Minecraft mc) {
		String[] o = System.getProperty("pyridium.testOpen", "").split(",");
		if (o.length != 4 || !Boolean.getBoolean("pyridium.headless") || mc.gui.overlay() != null) return;
		long now = System.currentTimeMillis();
		if (mc.level == null && mc.getSingleplayerServer() == null && mc.gui.screen() instanceof net.minecraft.client.gui.screens.TitleScreen) {
			worldSince = 0;
			if (titleSince == 0) titleSince = now;
			if (now - titleSince < Long.parseLong(o[1]) * 1000) return;
			titleSince = 0;
			if (opened++ == Integer.parseInt(o[3])) {
				mc.stop();
				return;
			}
			LOGGER.info("Pyridium: Test: Klick auf {}", o[0]);
			mc.createWorldOpenFlows().openWorld(o[0], () -> { });
		} else if (mc.level != null && PyritWorld.isReady() && !(mc.gui.screen() instanceof net.minecraft.client.gui.screens.LevelLoadingScreen)) {
			if (worldSince == 0) worldSince = now;
			if (now - worldSince < Long.parseLong(o[2]) * 1000) return;
			worldSince = now;
			LOGGER.info("Pyridium: Test: Verlassen");
			mc.disconnectFromWorld(net.minecraft.client.multiplayer.ClientLevel.DEFAULT_QUIT_MESSAGE);
		}
	}

	public static void tick(Minecraft mc) {
		open(mc);
		String file = System.getProperty("pyridium.testCommands");
		if (file == null || !Boolean.getBoolean("pyridium.headless") || mc.player == null || mc.getSingleplayerServer() == null || !PyritWorld.isReady()) return;
		if (steps == null) {
			steps = new ArrayList<>();
			start = System.currentTimeMillis();
			try {
				for (String line : Files.readAllLines(Path.of(file))) {
					String[] part = line.strip().split("\\s+", 2);
					if (part.length == 2 && !line.startsWith("#")) steps.add(new Step(Double.parseDouble(part[0]), part[1]));
				}
			} catch (IOException e) {
				LOGGER.error("Pyridium: {}", e.toString());
			}
		}
		double now = (System.currentTimeMillis() - start) * 1e-3;
		if (flight != null) {
			var me = mc.player;
			me.setPos(me.getX() + flight[0] / 20, me.getY() + Math.clamp(flight[1] - me.getY(), -2, 2), me.getZ());
			me.setYRot(me.getYRot() + (float) flight[2] / 20);
			me.setXRot((float) flight[3]);
		}
		var server = mc.getSingleplayerServer();
		while (!steps.isEmpty() && steps.getFirst().at <= now) {
			String command = steps.removeFirst().command;
			LOGGER.info("Pyridium: Test: {}", command);
			if (command.startsWith("sicht ")) {
				mc.options.setCameraType(net.minecraft.client.CameraType.valueOf(command.substring(6)));
				continue;
			}
			if (command.startsWith("lan ")) { // für einen zweiten Client auf diesem Rechner, ohne Anmeldung
				server.setUsesAuthentication(false);
				LOGGER.info("Pyridium: Test: offen {}", server.publishServer(net.minecraft.server.MinecraftServer.MultiplayerScope.LAN, true, Integer.parseInt(command.substring(4))));
				continue;
			}
			if (command.startsWith("flug ")) { // gleichmäßig nach Osten: Blöcke/s, Höhe, Drehung in Grad/s, Neigung
				flight = java.util.Arrays.stream(command.substring(5).split(" ")).mapToDouble(Double::parseDouble).toArray();
				continue;
			}
			if (command.startsWith("fern ")) { // Fernsicht in Chunks
				simon.pyridium.client.Settings.far(Integer.parseInt(command.substring(5)));
				continue;
			}
			if (command.equals("grafik")) { // Grafikeinstellungen auf und wieder zu
				boolean open = mc.gui.screen() != null;
				mc.gui.setScreen(open ? null : new net.minecraft.client.gui.screens.options.VideoSettingsScreen(null, mc, mc.options));
				continue;
			}
			if (command.startsWith("rollen ")) { // in der Mitte des offenen Bildschirms
				if (mc.gui.screen() != null) mc.gui.screen().mouseScrolled(mc.gui.screen().width / 2.0, mc.gui.screen().height / 2.0, 0, Double.parseDouble(command.substring(7)));
				continue;
			}
			if (command.startsWith("klick ")) { // Anteil der Breite und Höhe des offenen Bildschirms
				String[] at = command.split(" ");
				var screen = mc.gui.screen();
				if (screen == null) continue;
				var e = new net.minecraft.client.input.MouseButtonEvent(Double.parseDouble(at[1]) * screen.width, Double.parseDouble(at[2]) * screen.height,
					new net.minecraft.client.input.MouseButtonInfo(com.mojang.blaze3d.platform.InputConstants.MOUSE_BUTTON_LEFT, 0));
				mc.setLastInputType(net.minecraft.client.InputType.MOUSE);
				screen.mouseClicked(e, false);
				screen.mouseReleased(e);
				continue;
			}
			if (command.startsWith("taste ")) { // Taste nach (einem Teil) ihres Namens drücken
				for (var k : mc.options.keyMappings) {
					if (k.getName().contains(command.substring(6))) {
						LOGGER.info("Pyridium: Test: Taste {}", k.getName());
						mc.gui.setScreen(null);
						press(mc, com.mojang.blaze3d.platform.InputConstants.getKey(k.saveString()).getValue());
						break;
					}
				}
				continue;
			}
			if (command.startsWith("maus ")) { // Anteil der Breite und Höhe
				String[] at = command.split(" ");
				try {
					for (int i = 0; i < 2; i++) {
						var pos = net.minecraft.client.MouseHandler.class.getDeclaredField(i == 0 ? "xpos" : "ypos");
						pos.setAccessible(true);
						pos.setDouble(mc.mouseHandler, Double.parseDouble(at[1 + i]) * (i == 0 ? mc.getWindow().getWidth() : mc.getWindow().getHeight()));
					}
				} catch (ReflectiveOperationException e) {
					LOGGER.error("Pyridium: Test: Maus", e);
				}
				continue;
			}
			if (command.equals("tasten")) {
				for (var k : mc.options.keyMappings) LOGGER.info("Pyridium: Test: Taste {} {}", k.getName(), k.saveString());
				continue;
			}
			server.execute(() -> server.getCommands().performPrefixedCommand(server.createCommandSourceStack(), command));
		}
	}

	private static void press(Minecraft mc, int key) {
		try {
			var on = net.minecraft.client.KeyboardHandler.class.getDeclaredMethod("keyPress", long.class, int.class, net.minecraft.client.input.KeyEvent.class);
			on.setAccessible(true);
			for (int action = 1; action >= 0; action--) on.invoke(mc.keyboardHandler, mc.getWindow().handle(), action, new net.minecraft.client.input.KeyEvent(key, 0, 0, false));
		} catch (ReflectiveOperationException e) {
			LOGGER.error("Pyridium: Test: Taste", e);
		}
	}
}
