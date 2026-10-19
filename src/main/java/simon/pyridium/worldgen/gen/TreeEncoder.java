package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

/**
 * Feature family Tree (trees, placers, decorators): record word 0 is the feature type id in 0x200..0x2ff; device side wgf_fam_tree.cuh.
 * Add a {@link FeatureEncoder} per feature class: return the record words, or null if the feature is not yours.
 * Nested PlacedFeatures: c.placedRef(...); providers: c.pt.intProvider/floatProvider/heightProvider, c.stateProvider, c.blockPredicate.
 */
final class TreeEncoder {
    private TreeEncoder() {
    }

    static void register(FeatureCompiler c) {
        // c.addEncoder((comp, feature) -> feature instanceof XFeature ? new int[]{...} : null);
    }
}
