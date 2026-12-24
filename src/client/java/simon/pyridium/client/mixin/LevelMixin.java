package simon.pyridium.client.mixin;

import net.minecraft.util.RandomSource;
import net.minecraft.world.level.Level;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridium.client.world.Crowd;

@Mixin(Level.class)
public class LevelMixin {
    @Inject(method = "getRandom", at = @At("HEAD"), cancellable = true)
    private void pyridium$random(CallbackInfoReturnable<RandomSource> cir) {
        RandomSource own = Crowd.random();
        if (own != null) cir.setReturnValue(own);
    }
}
