package simon.pyridium.client.mixin;

import java.util.Arrays;
import java.util.Locale;
import net.minecraft.client.OptionInstance;
import net.minecraft.client.Options;
import net.minecraft.client.gui.screens.options.VideoSettingsScreen;
import net.minecraft.network.chat.CommonComponents;
import net.minecraft.network.chat.Component;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;
import simon.pyridium.client.Settings;

/** Regler für die Fernsicht, gleich hinter der Sichtweite */
@Mixin(VideoSettingsScreen.class)
public class VideoSettingsScreenMixin {
	@Inject(method = "qualityOptions", at = @At("RETURN"), cancellable = true)
	private static void pyridium$far(Options options, CallbackInfoReturnable<OptionInstance<?>[]> ci) {
		OptionInstance<?>[] old = ci.getReturnValue();
		int at = Arrays.asList(old).indexOf(options.renderDistance()) + 1;
		OptionInstance<?>[] all = new OptionInstance<?>[old.length + 1];
		System.arraycopy(old, 0, all, 0, at);
		System.arraycopy(old, at, all, at + 1, old.length - at);
		// Erst wenn der Regler ruht: jeder Schritt kostet Arbeit
		all[at] = new OptionInstance<>("pyridium.options.farView",
			OptionInstance.cachedConstantTooltip(Component.translatable("pyridium.options.farView.tooltip")),
			(caption, n) -> Options.genericValueLabel(caption, n == 0 ? CommonComponents.OPTION_OFF
				: Component.translatable("options.chunks", String.format(Locale.getDefault(), "%,d", Settings.FAR_STEPS[n]))),
			new OptionInstance.IntRange(0, Settings.FAR_STEPS.length - 1, false),
			Settings.farStep(), n -> Settings.far(Settings.FAR_STEPS[n]));
		ci.setReturnValue(all);
	}
}
