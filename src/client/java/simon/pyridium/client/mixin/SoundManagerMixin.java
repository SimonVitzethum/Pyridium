package simon.pyridium.client.mixin;

import net.minecraft.client.resources.sounds.SoundInstance;
import net.minecraft.client.resources.sounds.TickableSoundInstance;
import net.minecraft.client.sounds.SoundEngine;
import net.minecraft.client.sounds.SoundManager;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridium.client.world.Crowd;

@Mixin(SoundManager.class)
public class SoundManagerMixin {
    private SoundManager pyridium$me() { return (SoundManager)(Object)this; }

    @Inject(method = "play", at = @At("HEAD"), cancellable = true)
    private void pyridium$play(SoundInstance sound, CallbackInfoReturnable<SoundEngine.PlayResult> cir) {
        if (!Crowd.aside()) return;
        Crowd.later(() -> pyridium$me().play(sound));
        cir.setReturnValue(SoundEngine.PlayResult.STARTED);
    }
    @Inject(method = "playDelayed", at = @At("HEAD"), cancellable = true)
    private void pyridium$playDelayed(SoundInstance sound, int delay, CallbackInfo ci) {
        if (!Crowd.aside()) return;
        Crowd.later(() -> pyridium$me().playDelayed(sound, delay));
        ci.cancel();
    }
    @Inject(method = "queueTickingSound", at = @At("HEAD"), cancellable = true)
    private void pyridium$queue(TickableSoundInstance sound, CallbackInfo ci) {
        if (!Crowd.aside()) return;
        Crowd.later(() -> pyridium$me().queueTickingSound(sound));
        ci.cancel();
    }
}
