package simon.pyridium.client.mixin;

import net.minecraft.network.syncher.EntityDataAccessor;
import net.minecraft.world.entity.Entity;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Tracked;

@Mixin(Entity.class)
public class EntityMixin implements Tracked {
    @Unique private Object pyridium$track;
    @Unique private volatile boolean pyridium$changed;

    @Override public Object pyridium$track() { return pyridium$track; }
    @Override public void pyridium$track(Object t) { pyridium$track = t; }
    @Override public boolean pyridium$changed() {
        boolean was = pyridium$changed;
        if (was) pyridium$changed = false;
        return was;
    }
    @Inject(method = "onSyncedDataUpdated(Lnet/minecraft/network/syncher/EntityDataAccessor;)V", at = @At("HEAD"))
    private void pyridium$data(EntityDataAccessor<?> which, CallbackInfo ci) { pyridium$changed = true; }
    @Inject(method = "handleEntityEvent", at = @At("HEAD"))
    private void pyridium$event(byte which, CallbackInfo ci) { pyridium$changed = true; }
}
