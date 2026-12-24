package simon.pyridium.client.world;

import com.mojang.blaze3d.vertex.PoseStack;
import net.minecraft.client.renderer.state.level.CameraRenderState;

/** Zugang zum Wippen der Hand im GameRenderer */
public interface HandBob {
	void pyridium$bobHurt(CameraRenderState camera, PoseStack poses);
	void pyridium$bobView(CameraRenderState camera, PoseStack poses);
}
