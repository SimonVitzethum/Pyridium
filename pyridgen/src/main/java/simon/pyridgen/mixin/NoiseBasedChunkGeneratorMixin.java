package simon.pyridgen.mixin;

import java.util.Set;
import java.util.concurrent.CompletableFuture;
import net.minecraft.core.Holder;
import net.minecraft.server.level.WorldGenRegion;
import net.minecraft.world.level.StructureManager;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeManager;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.levelgen.NoiseBasedChunkGenerator;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.blending.Blender;
import org.jspecify.annotations.Nullable;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridgen.Held;
import simon.pyridgen.Source;

@Mixin(NoiseBasedChunkGenerator.class)
abstract class NoiseBasedChunkGeneratorMixin implements Held.BySource {
	@Unique private volatile @Nullable Source pyridgen$source;

	@Override
	public @Nullable Source pyridgen$source() {
		return pyridgen$source;
	}

	@Override
	public void pyridgen$source(@Nullable Source s) {
		pyridgen$source = s;
	}

	@Inject(method = "buildTerrain", at = @At("HEAD"), cancellable = true)
	private void pyridgen$terrain(ChunkAccess chunk, Blender blender, RandomState random, StructureManager structures, BiomeManager biomes, @Nullable WorldGenRegion region, Set<Holder<Biome>> possible, CallbackInfoReturnable<CompletableFuture<ChunkAccess>> c) {
		Source s = pyridgen$source;
		if (s != null && region != null && s.takes(chunk, blender)) c.setReturnValue(s.fill(chunk));
	}
}
