package simon.pyridgen.mixin;

import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.level.chunk.ProtoChunk;
import org.jspecify.annotations.Nullable;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Unique;
import simon.pyridgen.Held;

@Mixin(ProtoChunk.class)
abstract class ProtoChunkMixin implements Held.ByChunk {
	@Unique private volatile boolean pyridgen$made;
	@Unique private volatile DataLayer @Nullable [][] pyridgen$light;

	@Override
	public boolean pyridgen$made() {
		return pyridgen$made;
	}

	@Override
	public void pyridgen$made(boolean made) {
		pyridgen$made = made;
	}

	@Override
	public DataLayer @Nullable [][] pyridgen$light() {
		return pyridgen$light;
	}

	@Override
	public void pyridgen$light(DataLayer @Nullable [][] light) {
		pyridgen$light = light;
	}
}
