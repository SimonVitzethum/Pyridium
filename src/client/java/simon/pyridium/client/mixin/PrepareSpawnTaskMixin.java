package simon.pyridium.client.mixin;

import com.llamalad7.mixinextras.sugar.Local;
import java.util.concurrent.CompletableFuture;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.phys.Vec2;
import net.minecraft.world.phys.Vec3;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Arrival;

/** Der eigene Server weiß schon vor dem Spieler, wo dieser stehen und wohin er schauen wird */
@Mixin(targets = "net.minecraft.server.network.config.PrepareSpawnTask$Preparing")
public class PrepareSpawnTaskMixin {
	@Inject(method = "<init>", at = @At("TAIL"))
	private void pyridium$expect(CallbackInfo ci, @Local(argsOnly = true) ServerLevel level, @Local(argsOnly = true) CompletableFuture<Vec3> at, @Local(argsOnly = true) Vec2 angle) {
		if (level.getServer().isSingleplayer()) at.thenAccept(p -> Arrival.expect(level, p, angle));
	}
}
