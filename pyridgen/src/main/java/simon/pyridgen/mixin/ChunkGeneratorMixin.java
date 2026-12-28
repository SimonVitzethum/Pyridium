package simon.pyridgen.mixin;

import com.llamalad7.mixinextras.injector.wrapoperation.Operation;
import com.llamalad7.mixinextras.injector.wrapoperation.WrapOperation;
import java.util.function.Predicate;
import net.minecraft.core.Holder;
import net.minecraft.core.RegistryAccess;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.level.WorldGenRegion;
import net.minecraft.world.level.ChunkPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.LevelHeightAccessor;
import net.minecraft.world.level.StructureManager;
import net.minecraft.world.level.WorldGenLevel;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.BiomeSource;
import net.minecraft.world.level.biome.Climate;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.ChunkGenerator;
import net.minecraft.world.level.levelgen.RandomState;
import net.minecraft.world.level.levelgen.blending.Blender;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.level.levelgen.structure.StructureStart;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureTemplateManager;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridgen.Held;
import simon.pyridgen.Recorder;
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

	/** Bei aufgenommenen Bauwerken bestimmt Zig die Fassung */
	@WrapOperation(method = "tryGenerateStructure", at = @At(value = "INVOKE", target = "Lnet/minecraft/world/level/levelgen/structure/Structure;generate(Lnet/minecraft/core/Holder;Lnet/minecraft/resources/ResourceKey;Lnet/minecraft/core/RegistryAccess;Lnet/minecraft/world/level/chunk/ChunkGenerator;Lnet/minecraft/world/level/biome/BiomeSource;Lnet/minecraft/world/level/biome/Climate$Sampler;Lnet/minecraft/world/level/levelgen/RandomState;Lnet/minecraft/world/level/levelgen/structure/templatesystem/StructureTemplateManager;JLnet/minecraft/world/level/ChunkPos;ILnet/minecraft/world/level/LevelHeightAccessor;Ljava/util/function/Predicate;)Lnet/minecraft/world/level/levelgen/structure/StructureStart;"))
	private StructureStart pyridgen$start(Structure structure, Holder<Structure> selected, ResourceKey<Level> level, RegistryAccess registries, ChunkGenerator generator, BiomeSource biomes, Climate.Sampler climate, RandomState random, StructureTemplateManager templates, long seed, ChunkPos at, int references, LevelHeightAccessor heights, Predicate<Holder<Biome>> valid, Operation<StructureStart> vanilla) {
		Source s = this instanceof Held.BySource b ? b.pyridgen$source() : null;
		if (s != null && Recorder.recorded(structure) && s.ready()) return s.start(structure, at, references);
		return vanilla.call(structure, selected, level, registries, generator, biomes, climate, random, templates, seed, at, references, heights, valid);
	}
}
