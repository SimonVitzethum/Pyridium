package simon.pyridgen.mixin;

import java.util.List;
import java.util.function.Predicate;
import net.minecraft.world.level.StructureManager;
import net.minecraft.world.level.levelgen.structure.Structure;
import net.minecraft.world.level.levelgen.structure.StructureStart;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridgen.Recorder;

/** Katzen usw. fragen beim Erscheinen nach dem Bauwerk; bei der Aufnahme gibt es noch keine Welt darum */
@Mixin(StructureManager.class)
abstract class StructureManagerMixin {
	@Inject(method = "startsForStructure(IILjava/util/function/Predicate;)Ljava/util/List;", at = @At("HEAD"), cancellable = true)
	private void pyridgen$none(int x, int z, Predicate<Structure> matcher, CallbackInfoReturnable<List<StructureStart>> c) {
		if (Recorder.active()) c.setReturnValue(List.of());
	}
}
