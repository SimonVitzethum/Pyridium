package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

/**
 * Feature family Misc (disks, lakes, springs, ice, geodes, dripstone, fossils, mushrooms, corals): record word 0 is the feature type id in 0x300..0x3ff; device side wgf_fam_misc.cuh.
 * Add a {@link FeatureEncoder} per feature class: return the record words, or null if the feature is not yours.
 * Nested PlacedFeatures: c.placedRef(...); providers: c.pt.intProvider/floatProvider/heightProvider, c.stateProvider, c.blockPredicate.
 */
final class MiscEncoder {
    private MiscEncoder() {
    }

    static void register(FeatureCompiler c) {
        // c.addEncoder((comp, feature) -> feature instanceof XFeature ? new int[]{...} : null);
    }
}
