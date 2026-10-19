package simon.pyridium.worldgen.gen;

import simon.pyridium.worldgen.gen.FeatureCompiler.FeatureEncoder;

/**
 * Placement modifiers beyond the core ones (BiomeFilter, Count, InSquare, HeightRange, RarityFilter live in FeatureCompiler).
 * Owner: infra. Register a {@link FeatureCompiler.ModifierEncoder}; record word 0 is the modifier type id (>= 16, see wgf_mods.cuh).
 */
final class PlacementEncoder {
    private PlacementEncoder() {
    }

    static void register(FeatureCompiler c) {
        // c.addModifierEncoder((comp, m) -> ...);
    }
}
