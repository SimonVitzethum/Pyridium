package simon.pyridium.client.mixin;

import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.screens.worldselection.WorldOpenFlows;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Arrival;

/** Der Klick auf eine Welt oder auf "Neue Welt erstellen": ab hier zählt jede Millisekunde */
@Mixin(WorldOpenFlows.class)
public class WorldOpenFlowsMixin {
	@Shadow @Final private Minecraft minecraft;

	@Inject(method = "openWorld", at = @At("HEAD"))
	private void pyridium$open(String id, Runnable cancel, CallbackInfo ci) {
		Arrival.open(this.minecraft, this.minecraft.getLevelSource().getLevelPath(id));
	}

	@Inject(method = {"createFreshLevel", "createLevelFromExistingSettings"}, at = @At("HEAD"))
	private void pyridium$create(CallbackInfo ci) {
		Arrival.open(this.minecraft, null);
	}
}
