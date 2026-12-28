package simon.pyridgen;

import com.mojang.logging.LogUtils;
import com.mojang.serialization.Codec;
import net.fabricmc.api.ModInitializer;
import net.fabricmc.fabric.api.attachment.v1.AttachmentRegistry;
import net.fabricmc.fabric.api.attachment.v1.AttachmentType;
import net.minecraft.resources.Identifier;
import org.slf4j.Logger;

public final class Pyridgen implements ModInitializer {
	public static final Logger LOGGER = LogUtils.getLogger();
	/** Chunk aus Zig, dem Beute, Spawner und Bewohner noch fehlen; wird mit ihm gespeichert */
	public static final AttachmentType<Boolean> BARE = AttachmentRegistry.create(Identifier.fromNamespaceAndPath("pyridgen", "bare"), b -> b.persistent(Codec.BOOL));

	@Override
	public void onInitialize() {
	}
}
