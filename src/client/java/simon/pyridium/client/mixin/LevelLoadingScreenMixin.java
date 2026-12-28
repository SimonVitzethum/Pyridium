package simon.pyridium.client.mixin;

import com.llamalad7.mixinextras.injector.v2.WrapWithCondition;
import net.minecraft.client.gui.GuiGraphicsExtractor;
import net.minecraft.client.gui.screens.LevelLoadingScreen;
import net.minecraft.server.level.progress.ChunkLoadStatusView;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Arrival;

/** Ist die Welt schon zu sehen, steht nichts mehr davor */
@Mixin(LevelLoadingScreen.class)
public class LevelLoadingScreenMixin {
	@Inject(method = {"extractBackground", "extractRenderState"}, at = @At("HEAD"), cancellable = true)
	private void pyridium$clear(GuiGraphicsExtractor graphics, int x, int y, float a, CallbackInfo ci) {
		if (Arrival.covers()) ci.cancel();
	}

	/** Die Karte der Chunks hält das Laden mehr auf, als sie nützt: erst wenn es doch länger dauert */
	@WrapWithCondition(method = "extractRenderState", at = @At(value = "INVOKE", target = "Lnet/minecraft/client/gui/screens/LevelLoadingScreen;extractChunksForRendering(Lnet/minecraft/client/gui/GuiGraphicsExtractor;IIIILnet/minecraft/server/level/progress/ChunkLoadStatusView;)V"))
	private boolean pyridium$map(GuiGraphicsExtractor graphics, int x, int y, int size, int gap, ChunkLoadStatusView view) {
		return !Arrival.soon();
	}
}
