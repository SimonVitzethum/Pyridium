package simon.pyridium.client;

import com.mojang.logging.LogUtils;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientChunkEvents;
import simon.pyridium.client.world.SectionSync;
import org.slf4j.Logger;

public class PyridiumClient implements ClientModInitializer {
	private static final Logger LOGGER = LogUtils.getLogger();

	@Override
	public void onInitializeClient() {
		ClientChunkEvents.CHUNK_LOAD.register(SectionSync::chunkLoaded);
		ClientChunkEvents.CHUNK_UNLOAD.register(SectionSync::chunkUnloaded);
		if (Boolean.getBoolean("pyridium.testAutoConfirm")) {
			// headless test worlds (datapack worlds trigger the experimental/backup confirmation): answer "load" automatically
			// every dialog is answered once (it stays open for a few ticks; answering again opens the world twice -> session lock lost)
			java.util.Set<Object> answered = java.util.Collections.newSetFromMap(new java.util.WeakHashMap<>());
			net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents.END_CLIENT_TICK.register(mc -> {
				var screen = mc.gui.screen();
				if (screen == null || !answered.add(screen)) return;
				try {
					if (screen instanceof net.minecraft.client.gui.screens.BackupConfirmScreen b) {
						var f = net.minecraft.client.gui.screens.BackupConfirmScreen.class.getDeclaredField("onProceed");
						f.setAccessible(true);
						((net.minecraft.client.gui.screens.BackupConfirmScreen.Listener) f.get(b)).proceed(false, false);
					} else if (screen instanceof net.minecraft.client.gui.screens.ConfirmScreen c) {
						for (var f : net.minecraft.client.gui.screens.ConfirmScreen.class.getDeclaredFields())
							if (it.unimi.dsi.fastutil.booleans.BooleanConsumer.class.isAssignableFrom(f.getType())) {
								f.setAccessible(true);
								((it.unimi.dsi.fastutil.booleans.BooleanConsumer) f.get(c)).accept(true);
								break;
							}
					}
				} catch (ReflectiveOperationException e) {
					LOGGER.warn("testAutoConfirm: {}", e.toString());
				}
			});
		}
		LOGGER.info("Pyridium: Renderer = Pyrit (OptiX und CUDA), Ausgabe über Wayland");
	}
}
