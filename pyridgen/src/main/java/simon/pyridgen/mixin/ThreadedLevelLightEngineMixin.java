package simon.pyridgen.mixin;

import net.minecraft.core.SectionPos;
import net.minecraft.server.level.ThreadedLevelLightEngine;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.LightLayer;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.level.chunk.LevelChunkSection;
import org.jspecify.annotations.Nullable;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.ModifyVariable;
import simon.pyridgen.Held;

/** Licht aus Zig wie gespeichertes Licht behandeln */
@Mixin(ThreadedLevelLightEngine.class)
abstract class ThreadedLevelLightEngineMixin {
	@Shadow
	public abstract void queueSectionData(LightLayer layer, SectionPos pos, @Nullable DataLayer data);

	@Shadow
	public abstract void retainData(ChunkPos pos, boolean retain);

	@ModifyVariable(method = "initializeLight", at = @At("HEAD"), argsOnly = true)
	private boolean pyridgen$give(boolean lighted, ChunkAccess chunk) {
		DataLayer[][] light = lighted || !(chunk instanceof Held.ByChunk h) ? null : h.pyridgen$light();
		if (light == null) return lighted;
		ChunkPos at = chunk.getPos();
		LevelChunkSection[] s = chunk.getSections();
		retainData(at, true);
		for (int i = 0; i < s.length; i++) {
			SectionPos p = SectionPos.of(at, chunk.getSectionYFromSectionIndex(i));
			// Weit über dem Boden hält das Spiel gar kein Licht, und Angebotenes bliebe liegen
			boolean near = !s[i].hasOnlyAir() || i > 0 && !s[i - 1].hasOnlyAir() || i + 1 < s.length && !s[i + 1].hasOnlyAir();
			if (light[0][i] != null && (near || !light[0][i].isDefinitelyHomogenous())) queueSectionData(LightLayer.SKY, p, light[0][i]);
			if (near || !light[1][i].isDefinitelyHomogenous()) queueSectionData(LightLayer.BLOCK, p, light[1][i]);
			light[0][i] = light[1][i] = null;
		}
		return true;
	}

	@ModifyVariable(method = "lightChunk", at = @At("HEAD"), argsOnly = true)
	private boolean pyridgen$lit(boolean lighted, ChunkAccess chunk) {
		if (lighted || !(chunk instanceof Held.ByChunk h) || h.pyridgen$light() == null) return lighted;
		h.pyridgen$light(null);
		return true;
	}
}
