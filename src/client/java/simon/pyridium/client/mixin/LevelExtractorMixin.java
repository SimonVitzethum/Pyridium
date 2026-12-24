package simon.pyridium.client.mixin;

import net.minecraft.client.renderer.extract.LevelExtractor;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Camera;
import net.minecraft.client.DeltaTracker;
import net.minecraft.util.Mth;
import net.minecraft.client.renderer.culling.Frustum;
import net.minecraft.client.renderer.state.level.LevelRenderState;
import net.minecraft.world.entity.Entity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.EntityScene;
import simon.pyridium.client.world.SectionSync;

/**
 * Jede geaenderte Sektion (Chunk geladen, Block gesetzt) geht an Pyrits
 * Sektionsspeicher. Vanillas Chunk-Mesher bekommt nichts mehr zu tun.
 */
@Mixin(LevelExtractor.class)
public class LevelExtractorMixin {
    /** Wesen und Blöcke mit eigenem Modell holt sich EntityScene selbst, im Takt des Spiels */
    @Inject(method = "extractVisibleEntities", at = @At("HEAD"), cancellable = true)
    private void pyridium$entities(Camera camera, Frustum frustum, DeltaTracker delta, LevelRenderState output, CallbackInfo ci) {
        Minecraft mc = Minecraft.getInstance();
        Entity.setViewScale(Mth.clamp(mc.options.getEffectiveRenderDistance() / 8.0, 1.0, 2.5) * mc.options.entityDistanceScaling().get());
        output.lastEntityRenderStateCount = EntityScene.shown();
        ci.cancel();
    }
    @Inject(method = "extractVisibleBlockEntities", at = @At("HEAD"), cancellable = true)
    private void pyridium$blockEntities(Camera camera, float partialTicks, LevelRenderState output, CallbackInfo ci) { ci.cancel(); }

	@Inject(method = "setSectionDirty(IIIZ)V", at = @At("HEAD"), cancellable = true)
	private void pyridium$dirty(int x, int y, int z, boolean playerChanged, CallbackInfo ci) {
		SectionSync.markDirty(x, y, z);
		ci.cancel();
	}
}
