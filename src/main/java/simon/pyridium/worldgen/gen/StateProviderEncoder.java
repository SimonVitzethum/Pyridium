package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

import net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider;

/** BlockStateProvider -> int record (device side: evalStateProvider in wgf_state.cuh). Owner: infra. */
final class StateProviderEncoder {
    private StateProviderEncoder() {
    }

    /** Returns the word offset of the record. Throws ProviderTable.Unsupported for unknown types. */
    static int encode(FeatureCompiler c, BlockStateProvider p) {
        throw new ProviderTable.Unsupported("stateprovider:" + p.getClass().getSimpleName());
    }
}
