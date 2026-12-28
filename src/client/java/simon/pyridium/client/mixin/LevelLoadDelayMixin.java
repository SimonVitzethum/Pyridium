package simon.pyridium.client.mixin;

import net.minecraft.client.multiplayer.LevelLoadTracker;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.ModifyVariable;

/** Vanilla wartet bei neuen Welten noch eine halbe Sekunde auf die Umgebung; hier ist sie schon da */
@Mixin(LevelLoadTracker.class)
public class LevelLoadDelayMixin {
	@ModifyVariable(method = "<init>(J)V", at = @At("HEAD"), argsOnly = true)
	private static long pyridium$atOnce(long delay) {
		return 0;
	}
}
