package simon.pyridgen.mixin;

import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureTemplate;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Mutable;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/** Vorlagen lesen hier mehrere Fäden zugleich */
@Mixin(StructureTemplate.Palette.class)
abstract class StructureTemplatePaletteMixin {
	@Shadow @Final @Mutable
	private Map<Block, List<StructureTemplate.StructureBlockInfo>> cache;

	@Inject(method = "<init>", at = @At("RETURN"))
	private void pyridgen$shared(List<StructureTemplate.StructureBlockInfo> blocks, CallbackInfo c) {
		cache = new ConcurrentHashMap<>();
	}
}
