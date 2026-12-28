package simon.pyridgen.mixin;

import net.minecraft.server.level.ServerChunkCache;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridgen.Recorder;

/** Die Aufnahme darf nicht auf Chunks warten, die selbst auf sie warten */
@Mixin(ServerChunkCache.class)
abstract class ServerChunkCacheMixin {
	@Inject(method = "getChunk(IILnet/minecraft/world/level/chunk/status/ChunkStatus;Z)Lnet/minecraft/world/level/chunk/ChunkAccess;", at = @At("HEAD"))
	private void pyridgen$never(int x, int z, ChunkStatus status, boolean load, CallbackInfoReturnable<ChunkAccess> c) {
		if (Recorder.active()) throw new IllegalStateException("Bauwerk braucht bei der Aufnahme die echte Welt");
	}
}
