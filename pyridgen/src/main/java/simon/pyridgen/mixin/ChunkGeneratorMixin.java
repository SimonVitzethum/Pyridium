package simon.pyridgen.mixin;

import net.minecraft.server.level.WorldGenRegion;
import net.minecraft.world.level.StructureManager;
import net.minecraft.world.level.WorldGenLevel;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.ChunkGenerator;
import net.minecraft.world.level.levelgen.blending.Blender;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridgen.Held;
import simon.pyridgen.Source;

@Mixin(ChunkGenerator.class)
abstract class ChunkGeneratorMixin {
	/** Merkmale und Bauwerke sind schon drin */
	@Inject(method = "applyBiomeDecoration", at = @At("HEAD"), cancellable = true)
	private void pyridgen$decorate(WorldGenLevel level, ChunkAccess chunk, StructureManager structures, CallbackInfo c) {
		Source s = this instanceof Held.BySource b ? b.pyridgen$source() : null;
		if (s == null || !(level instanceof WorldGenRegion region) || !(chunk instanceof Held.ByChunk h)) return;
		if (!h.pyridgen$made() && !s.takes(chunk, Blender.of(region))) return;
		s.decorate(chunk);
		c.cancel();
	}
}
