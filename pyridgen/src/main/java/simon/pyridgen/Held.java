package simon.pyridgen;

import net.minecraft.world.level.chunk.DataLayer;
import org.jspecify.annotations.Nullable;

/** Was die Mixins an Objekten des Spiels ablegen */
public final class Held {
	private Held() {
	}

	/** an ServerLevel und NoiseBasedChunkGenerator */
	public interface BySource {
		@Nullable Source pyridgen$source();

		default void pyridgen$source(@Nullable Source s) {
		}
	}

	/** an ProtoChunk */
	public interface ByChunk {
		boolean pyridgen$made();

		void pyridgen$made(boolean made);

		/** Himmels-, dann Blocklicht je Abschnitt; einmal */
		DataLayer @Nullable [][] pyridgen$light();

		void pyridgen$light(DataLayer @Nullable [][] light);
	}
}
