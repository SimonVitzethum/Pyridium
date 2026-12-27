package simon.pyridium.client.mixin;

import com.mojang.blaze3d.platform.Window;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/** Tests ohne Fenster: beim Zeigen schrumpfte es auf den gedachten Bildschirm von SDL */
@Mixin(Window.class)
public class WindowMixin {
	@Inject(method = "show", at = @At("HEAD"), cancellable = true)
	private void pyridium$hidden(CallbackInfo ci) {
		if (Boolean.getBoolean("pyridium.headless")) ci.cancel();
	}
}
