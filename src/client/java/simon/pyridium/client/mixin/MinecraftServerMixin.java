package simon.pyridium.client.mixin;

import com.llamalad7.mixinextras.sugar.Local;
import net.minecraft.core.BlockPos;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.phys.Vec3;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.Arrival;

/** Eine neue Welt: ungefähr steht der Ort fest, lange bevor der Server den genauen gefunden hat */
@Mixin(MinecraftServer.class)
public class MinecraftServerMixin {
	@Inject(method = "setInitialSpawn", at = @At("HEAD"))
	private static void pyridium$starting(CallbackInfo ci, @Local(argsOnly = true) ServerLevel level) {
		Arrival.starting(level);
	}

	@Inject(method = "setInitialSpawn", at = @At(value = "INVOKE", target = "Lnet/minecraft/server/level/progress/LevelLoadListener;updateFocus(Lnet/minecraft/resources/ResourceKey;Lnet/minecraft/world/level/ChunkPos;)V"))
	private static void pyridium$expect(CallbackInfo ci, @Local(argsOnly = true) ServerLevel level, @Local ChunkPos chunk) {
		BlockPos at = chunk.getWorldPosition();
		if (level.getServer().isSingleplayer()) Arrival.expect(level, new Vec3(at.getX() + 8, level.getSeaLevel() + 8, at.getZ() + 8), null);
	}
}
