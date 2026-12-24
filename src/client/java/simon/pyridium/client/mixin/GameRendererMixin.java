package simon.pyridium.client.mixin;

import com.mojang.blaze3d.vertex.PoseStack;
import net.minecraft.client.renderer.FirstPersonHandsAndItemsRenderer;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.SubmitNodeCollector;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import net.minecraft.client.renderer.state.level.FirstPersonHandsAndItemsRenderState;
import net.minecraft.client.renderer.state.level.PlayerRenderState;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Invoker;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Redirect;
import simon.pyridium.client.world.HandBob;

/** Die Hand steht als Körper in Pyrits Szene (EntityScene), nicht als flaches Bild darüber */
@Mixin(GameRenderer.class)
public abstract class GameRendererMixin implements HandBob {
	@Invoker("bobHurt") public abstract void pyridium$bobHurt(CameraRenderState camera, PoseStack poses);
	@Invoker("bobView") public abstract void pyridium$bobView(CameraRenderState camera, PoseStack poses);

	@Redirect(method = "renderItemInHand", at = @At(value = "INVOKE",
		target = "Lnet/minecraft/client/renderer/FirstPersonHandsAndItemsRenderer;submitHandsWithItems(FLcom/mojang/blaze3d/vertex/PoseStack;Lnet/minecraft/client/renderer/SubmitNodeCollector;Lnet/minecraft/client/renderer/state/level/PlayerRenderState;Lnet/minecraft/client/renderer/state/level/FirstPersonHandsAndItemsRenderState;)V"))
	private void pyridium$hand(FirstPersonHandsAndItemsRenderer renderer, float partial, PoseStack poses, SubmitNodeCollector collector,
		PlayerRenderState player, FirstPersonHandsAndItemsRenderState hands) {}
}
