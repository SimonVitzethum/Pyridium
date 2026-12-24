package simon.pyridium.client.mixin;

import java.util.List;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Holder;
import net.minecraft.core.particles.ParticleOptions;
import net.minecraft.sounds.SoundEvent;
import net.minecraft.sounds.SoundSource;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.item.component.FireworkExplosion;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.entity.EntityTickList;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Crowd;

/** Viele Wesen rechnen auf mehreren Fäden; Geräusche und Partikel, die sie dabei auslösen, warten auf den Hauptfaden. */
@Mixin(ClientLevel.class)
public class ClientLevelMixin {
    @Shadow @Final private EntityTickList tickingEntities;

    private ClientLevel pyridium$me() { return (ClientLevel)(Object)this; }

    @Inject(method = "tickEntities", at = @At("HEAD"), cancellable = true)
    private void pyridium$tick(CallbackInfo ci) {
        Crowd.ticked();
        if (Crowd.tick(pyridium$me(), tickingEntities)) ci.cancel();
    }
    @Inject(method = "playSeededSound(Lnet/minecraft/world/entity/Entity;DDDLnet/minecraft/core/Holder;Lnet/minecraft/sounds/SoundSource;FFJ)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside0(Entity except, double x, double y, double z, Holder<SoundEvent> sound, SoundSource source, float volume, float pitch, long seed, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().playSeededSound(except, x, y, z, sound, source, volume, pitch, seed));
            ci.cancel();
        }
    }
    @Inject(method = "playSeededSound(Lnet/minecraft/world/entity/Entity;Lnet/minecraft/world/entity/Entity;Lnet/minecraft/core/Holder;Lnet/minecraft/sounds/SoundSource;FFJ)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside1(Entity except, Entity at, Holder<SoundEvent> sound, SoundSource source, float volume, float pitch, long seed, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().playSeededSound(except, at, sound, source, volume, pitch, seed));
            ci.cancel();
        }
    }
    @Inject(method = "playLocalSound(Lnet/minecraft/world/entity/Entity;Lnet/minecraft/sounds/SoundEvent;Lnet/minecraft/sounds/SoundSource;FF)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside2(Entity at, SoundEvent sound, SoundSource source, float volume, float pitch, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().playLocalSound(at, sound, source, volume, pitch));
            ci.cancel();
        }
    }
    @Inject(method = "playLocalSound(DDDLnet/minecraft/sounds/SoundEvent;Lnet/minecraft/sounds/SoundSource;FFZ)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside3(double x, double y, double z, SoundEvent sound, SoundSource source, float volume, float pitch, boolean delay, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().playLocalSound(x, y, z, sound, source, volume, pitch, delay));
            ci.cancel();
        }
    }
    @Inject(method = "playPlayerSound(Lnet/minecraft/sounds/SoundEvent;Lnet/minecraft/sounds/SoundSource;FF)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside4(SoundEvent sound, SoundSource source, float volume, float pitch, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().playPlayerSound(sound, source, volume, pitch));
            ci.cancel();
        }
    }
    @Inject(method = "createFireworks(DDDDDDLjava/util/List;Z)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside5(double x, double y, double z, double dx, double dy, double dz, List<FireworkExplosion> parts, boolean flash, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().createFireworks(x, y, z, dx, dy, dz, parts, flash));
            ci.cancel();
        }
    }
    @Inject(method = "globalLevelEvent(ILnet/minecraft/core/BlockPos;I)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside6(int type, BlockPos at, int data, CallbackInfo ci) {
        if (Crowd.aside()) {
            BlockPos spot = at.immutable();
            Crowd.later(() -> pyridium$me().globalLevelEvent(type, spot, data));
            ci.cancel();
        }
    }
    @Inject(method = "levelEvent(Lnet/minecraft/world/entity/Entity;ILnet/minecraft/core/BlockPos;I)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside7(Entity except, int type, BlockPos at, int data, CallbackInfo ci) {
        if (Crowd.aside()) {
            BlockPos spot = at.immutable();
            Crowd.later(() -> pyridium$me().levelEvent(except, type, spot, data));
            ci.cancel();
        }
    }
    @Inject(method = "addParticle(Lnet/minecraft/core/particles/ParticleOptions;DDDDDD)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside8(ParticleOptions kind, double x, double y, double z, double dx, double dy, double dz, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().addParticle(kind, x, y, z, dx, dy, dz));
            ci.cancel();
        }
    }
    @Inject(method = "addParticle(Lnet/minecraft/core/particles/ParticleOptions;ZZDDDDDD)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside9(ParticleOptions kind, boolean far, boolean always, double x, double y, double z, double dx, double dy, double dz, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().addParticle(kind, far, always, x, y, z, dx, dy, dz));
            ci.cancel();
        }
    }
    @Inject(method = "addAlwaysVisibleParticle(Lnet/minecraft/core/particles/ParticleOptions;DDDDDD)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside10(ParticleOptions kind, double x, double y, double z, double dx, double dy, double dz, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().addAlwaysVisibleParticle(kind, x, y, z, dx, dy, dz));
            ci.cancel();
        }
    }
    @Inject(method = "addAlwaysVisibleParticle(Lnet/minecraft/core/particles/ParticleOptions;ZDDDDDD)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside11(ParticleOptions kind, boolean far, double x, double y, double z, double dx, double dy, double dz, CallbackInfo ci) {
        if (Crowd.aside()) {
            Crowd.later(() -> pyridium$me().addAlwaysVisibleParticle(kind, far, x, y, z, dx, dy, dz));
            ci.cancel();
        }
    }
    @Inject(method = "addDestroyBlockEffect(Lnet/minecraft/core/BlockPos;Lnet/minecraft/world/level/block/state/BlockState;)V", at = @At("HEAD"), cancellable = true)
    private void pyridium$aside12(BlockPos at, BlockState state, CallbackInfo ci) {
        if (Crowd.aside()) {
            BlockPos spot = at.immutable();
            Crowd.later(() -> pyridium$me().addDestroyBlockEffect(spot, state));
            ci.cancel();
        }
    }
}
