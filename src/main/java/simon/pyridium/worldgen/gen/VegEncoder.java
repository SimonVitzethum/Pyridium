package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

/**
 * Feature family Veg (vegetation, selectors, patches, columns, vines): record word 0 is the feature type id in 0x100..0x1ff; device side wgf_fam_veg.cuh.
 * Add a {@link FeatureEncoder} per feature class: return the record words, or null if the feature is not yours.
 * Nested PlacedFeatures: c.placedRef(...); providers: c.pt.intProvider/floatProvider/heightProvider, c.stateProvider, c.blockPredicate.
 */
final class VegEncoder {
    private VegEncoder() {
    }

    static void register(FeatureCompiler c) {
        // c.addEncoder((comp, feature) -> feature instanceof XFeature ? new int[]{...} : null);
    }
}
