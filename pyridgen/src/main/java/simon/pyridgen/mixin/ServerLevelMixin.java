package simon.pyridgen.mixin;

import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import org.jspecify.annotations.Nullable;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridgen.Contents;
import simon.pyridgen.Held;
import simon.pyridgen.Source;

@Mixin(ServerLevel.class)
abstract class ServerLevelMixin implements Held.BySource {
	@Unique private @Nullable Source pyridgen$source;

	@Override
	public @Nullable Source pyridgen$source() {
		return pyridgen$source;
	}

	@Inject(method = "<init>", at = @At("TAIL"))
	private void pyridgen$attach(CallbackInfo c) {
		ServerLevel level = (ServerLevel)(Object)this;
		if (!(level.getChunkSource().getGenerator() instanceof NoiseBasedChunkGenerator g)) return;
		pyridgen$source = new Source(level, g);
		((Held.BySource)(Object)g).pyridgen$source(pyridgen$source);
	}

	@Inject(method = "close", at = @At("RETURN"))
	private void pyridgen$close(CallbackInfo c) {
		if (pyridgen$source != null) pyridgen$source.close();
	}

	/** nur Chunks in der Simulationsdistanz */
	@Inject(method = "tickChunk", at = @At("HEAD"))
	private void pyridgen$contents(LevelChunk chunk, int speed, CallbackInfo c) {
		Contents.tick((ServerLevel)(Object)this, chunk, pyridgen$source);
	}
}
