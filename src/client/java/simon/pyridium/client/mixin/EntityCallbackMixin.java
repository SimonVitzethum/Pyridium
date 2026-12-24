package simon.pyridium.client.mixin;

import net.minecraft.core.SectionPos;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.level.entity.EntityAccess;
import net.minecraft.world.level.entity.EntityInLevelCallback;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Crowd;

/** Solange andere Fäden in den Abschnitten suchen, wechselt niemand den seinen */
@Mixin(targets = "net.minecraft.world.level.entity.TransientEntitySectionManager$Callback")
public class EntityCallbackMixin {
    @Shadow @Final private EntityAccess entity;
    @Shadow private long currentSectionKey;

    @Inject(method = "onMove", at = @At("HEAD"), cancellable = true)
    private void pyridium$move(CallbackInfo ci) {
        if (!Crowd.running()) return;
        if (SectionPos.asLong(entity.blockPosition()) != currentSectionKey) Crowd.later(() -> ((EntityInLevelCallback)this).onMove());
        ci.cancel();
    }
    @Inject(method = "onRemove", at = @At("HEAD"), cancellable = true)
    private void pyridium$remove(Entity.RemovalReason reason, CallbackInfo ci) {
        if (!Crowd.running()) return;
        Crowd.later(() -> ((EntityInLevelCallback)this).onRemove(reason));
        ci.cancel();
    }
}
