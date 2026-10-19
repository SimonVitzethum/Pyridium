package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

import net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate;

/** BlockPredicate -> int record (device side: evalBlockPredicate in wgf_pred.cuh). Owner: infra. */
final class PredicateEncoder {
    private PredicateEncoder() {
    }

    /** Returns the word offset of the record (use c.pt.appendWords / c.setOf). Throws ProviderTable.Unsupported for unknown types. */
    static int encode(FeatureCompiler c, BlockPredicate p) {
        throw new ProviderTable.Unsupported("predicate:" + p.getClass().getSimpleName());
    }
}
