package simon.pyridium.client.mixin;

import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.screens.ConnectScreen;
import net.minecraft.client.gui.screens.Screen;
import net.minecraft.client.multiplayer.ServerData;
import net.minecraft.client.multiplayer.TransferState;
import net.minecraft.client.multiplayer.resolver.ServerAddress;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Arrival;

/** Schon beim Verbinden steht fest, welcher Ort gleich gebraucht wird */
@Mixin(ConnectScreen.class)
public class ConnectScreenMixin {
	@Inject(method = "startConnecting", at = @At("HEAD"))
	private static void pyridium$connecting(Screen parent, Minecraft mc, ServerAddress address, ServerData data, boolean quick, TransferState transfer, CallbackInfo ci) {
		Arrival.connecting(mc, data.ip);
	}
}
