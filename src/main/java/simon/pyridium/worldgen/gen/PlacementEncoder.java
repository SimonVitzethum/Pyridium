package simon.pyridium.worldgen.gen;

import java.util.List;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.levelgen.feature.CuboidPlacement;
import net.minecraft.world.level.levelgen.placement.BlockPredicateFilter;
import net.minecraft.world.level.levelgen.placement.CountOnEveryLayerPlacement;
import net.minecraft.world.level.levelgen.placement.EnvironmentScanPlacement;
import net.minecraft.world.level.levelgen.placement.FixedPlacement;
import net.minecraft.world.level.levelgen.placement.HeightmapPlacement;
import net.minecraft.world.level.levelgen.placement.NoiseBasedCountPlacement;
import net.minecraft.world.level.levelgen.placement.NoiseThresholdCountPlacement;
import net.minecraft.world.level.levelgen.placement.OffsetPlacement;
import net.minecraft.world.level.levelgen.placement.PlacementModifier;
import net.minecraft.world.level.levelgen.placement.RandomChancePlacement;
import net.minecraft.world.level.levelgen.placement.RandomlySelectedPlacement;
import net.minecraft.world.level.levelgen.placement.SurfaceRelativeThresholdFilter;
import net.minecraft.world.level.levelgen.placement.SurfaceWaterDepthFilter;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Placement modifiers beyond the core ones (BiomeFilter, Count, InSquare, HeightRange, RarityFilter live in FeatureCompiler).
 * Owner: infra. Register a {@link FeatureCompiler.ModifierEncoder}; record word 0 is the modifier type id (>= 16, see wgf_mods.cuh).
 * Covered: offset, heightmap, block_predicate_filter, random_chance, surface_relative_threshold_filter, surface_water_depth_filter,
 * noise_based_count, noise_threshold_count, count_on_every_layer, environment_scan, fixed_placement, randomly_selected, cuboid.
 */
final class PlacementEncoder {
    static final int OFFSET = 16, HEIGHTMAP = 17, PRED_FILTER = 18, RANDOM_CHANCE = 19, SURFACE_REL = 20, SURFACE_WATER = 21, NOISE_COUNT = 22,
            NOISE_THRESH = 23, EVERY_LAYER = 24, ENV_SCAN = 25, FIXED = 26, RANDOM_SEL = 27, CUBOID = 28;

    private PlacementEncoder() {
    }

    static void register(FeatureCompiler c) {
        c.addModifierEncoder(PlacementEncoder::encode);
    }

    private static int[] encode(FeatureCompiler c, PlacementModifier m) {
        try {
            return encode0(c, m);
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("placement:" + m.getClass().getSimpleName() + ":" + e);
        }
    }

    private static int[] encode0(FeatureCompiler c, PlacementModifier m) throws ReflectiveOperationException {
        if (m instanceof OffsetPlacement o)
            return new int[]{OFFSET, c.pt.intProvider(o.x()), c.pt.intProvider(o.y()), c.pt.intProvider(o.z())};
        if (m instanceof HeightmapPlacement h) return new int[]{HEIGHTMAP, h.heightmap().ordinal()};
        if (m instanceof BlockPredicateFilter f) return new int[]{PRED_FILTER, c.blockPredicate(f.predicate())};
        if (m instanceof RandomChancePlacement r) return new int[]{RANDOM_CHANCE, Float.floatToRawIntBits(r.chance())};
        if (m instanceof SurfaceRelativeThresholdFilter s)
            return new int[]{SURFACE_REL, s.heightmap().ordinal(), s.minInclusive(), s.maxInclusive()};
        if (m instanceof SurfaceWaterDepthFilter s) return new int[]{SURFACE_WATER, s.maxWaterDepth()};
        if (m instanceof NoiseBasedCountPlacement n) {
            int simplex = NoiseEncoder.simplex(c, Biome.BIOME_INFO_NOISE);
            return new int[]{NOISE_COUNT, n.noiseToCountRatio(), NoiseEncoder.lo(n.noiseFactor()), NoiseEncoder.hi(n.noiseFactor()),
                    NoiseEncoder.lo(n.noiseOffset()), NoiseEncoder.hi(n.noiseOffset()), simplex};
        }
        if (m instanceof NoiseThresholdCountPlacement n) {
            int simplex = NoiseEncoder.simplex(c, Biome.BIOME_INFO_NOISE);
            return new int[]{NOISE_THRESH, NoiseEncoder.lo(n.noiseLevel()), NoiseEncoder.hi(n.noiseLevel()), n.belowNoise(), n.aboveNoise(), simplex};
        }
        if (m instanceof CountOnEveryLayerPlacement n) {
            // CountOnEveryLayerPlacement.isEmpty / bedrock test, as state sets (these are the Vanilla algorithm's own constants)
            int empty = c.setOf(s -> s.isAir() || s.is(Blocks.WATER) || s.is(Blocks.LAVA));
            int bedrock = c.setOf(s -> s.is(Blocks.BEDROCK));
            return new int[]{EVERY_LAYER, c.pt.intProvider(n.count()), empty, bedrock};
        }
        if (m instanceof EnvironmentScanPlacement e)
            return new int[]{ENV_SCAN, e.directionOfSearch().ordinal(), c.blockPredicate(e.targetCondition()), c.blockPredicate(e.allowedSearchCondition()), e.maxSteps()};
        if (m instanceof FixedPlacement f) {
            List<BlockPos> ps = f.positions();
            int[] w = new int[2 + ps.size() * 3];
            w[0] = FIXED;
            w[1] = ps.size();
            for (int i = 0; i < ps.size(); i++) {
                w[2 + i * 3] = ps.get(i).getX();
                w[3 + i * 3] = ps.get(i).getY();
                w[4 + i * 3] = ps.get(i).getZ();
            }
            return w;
        }
        if (m instanceof RandomlySelectedPlacement r) {
            List<PlacementModifier> subs = r.placements();
            int[] w = new int[2 + subs.size()];
            w[0] = RANDOM_SEL;
            w[1] = subs.size();
            for (int i = 0; i < subs.size(); i++) w[2 + i] = c.pt.appendWords(c.encodeModifier(subs.get(i)));
            return w;
        }
        if (m instanceof CuboidPlacement q)
            return new int[]{CUBOID, c.pt.intProvider(q.xzSize()), c.pt.intProvider(q.ySize()), q.includeEdges() ? 1 : 0, q.includeInterior() ? 1 : 0};
        return null;
    }
}
