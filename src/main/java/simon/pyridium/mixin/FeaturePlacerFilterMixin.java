package simon.pyridium.mixin;

import net.minecraft.util.RandomSource;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.levelgen.placement.FeaturePlacer;
import net.minecraft.world.level.levelgen.placement.PlacedFeature;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * Test isolation for the exact feature engine (-Dpyridium.onlyFeatureClasses=OreFeature,TreeFeature,...): Vanilla then places only
 * the listed Feature classes, so Vanilla and GPU can be compared family by family. Off unless the property is set.
 */
@Mixin(FeaturePlacer.class)
public abstract class FeaturePlacerFilterMixin {
    private static final String ONLY = System.getProperty("pyridium.onlyFeatureClasses");
    private static final java.util.Set<String> ALLOWED = ONLY == null ? null : java.util.Set.of(ONLY.split(","));

    @Inject(method = "placeWithBiomeCheck", at = @At("HEAD"), cancellable = true)
    private void pyridium$filter(PlacedFeature feature, RandomSource random, BlockPos origin, CallbackInfoReturnable<Boolean> cir) {
        if (ALLOWED == null) return;
        if (!ALLOWED.contains(feature.feature().value().getClass().getSimpleName())) cir.setReturnValue(false);
    }
}
