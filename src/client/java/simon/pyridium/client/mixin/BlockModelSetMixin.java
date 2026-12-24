package simon.pyridium.client.mixin;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import net.minecraft.client.color.block.BlockColors;
import net.minecraft.client.renderer.block.BlockModelSet;
import net.minecraft.client.renderer.block.BlockStateModelSet;
import net.minecraft.client.renderer.block.model.BlockModel;
import net.minecraft.world.level.block.state.BlockState;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Mutable;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/** Mehrere Fäden fragen hier zugleich nach Modellen, und die Antwort entsteht oft erst dabei */
@Mixin(BlockModelSet.class)
public class BlockModelSetMixin {
    @Shadow @Final @Mutable private Map<BlockState, BlockModel> blockModelByStateCache;

    @Inject(method = "<init>", at = @At("TAIL"))
    private void pyridium$shared(BlockStateModelSet fallback, Map<BlockState, BlockModel> given, BlockColors colors, CallbackInfo ci) {
        blockModelByStateCache = new ConcurrentHashMap<>(blockModelByStateCache);
    }
}
