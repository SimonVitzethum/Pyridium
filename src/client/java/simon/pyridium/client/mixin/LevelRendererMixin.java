package simon.pyridium.client.mixin;

import com.mojang.blaze3d.resource.GraphicsResourceAllocator;
import com.mojang.renderpearl.api.buffers.GpuBufferSlice;
import net.minecraft.client.renderer.LevelRenderer;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.ModifyArg;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import simon.pyridium.client.world.PyritWorld;

/** Pyrit zeichnet Welt und Modell-Entities; Vanillas Grafik-Draws entfallen. */
@Mixin(LevelRenderer.class)
public class LevelRendererMixin {
	@Inject(method = "render", at = @At("HEAD"), cancellable = true)
	private void pyridium$render(GraphicsResourceAllocator alloc, boolean renderOutline, CameraRenderState camera, GpuBufferSlice fog,
		boolean consistentDepthRequired, CallbackInfo ci) {
		PyritWorld.render(camera, camera.fogData.color);
		ci.cancel();
	}

	/** Vanillas Abschnitte füllt niemand: statt Zehntausender beim Beitritt nur die um die Kamera */
	@ModifyArg(method = "invalidateCompiledGeometry", at = @At(value = "INVOKE",
		target = "Lnet/minecraft/client/renderer/ViewArea;<init>(Lnet/minecraft/client/renderer/chunk/SectionRenderDispatcher;IIIIILnet/minecraft/client/renderer/SectionOcclusionGraph;)V"), index = 5)
	private int pyridium$area(int distance) {
		return Math.min(distance, 2);
	}
}
