package simon.pyridium.worldgen.gen;

import java.util.List;
import net.minecraft.util.valueproviders.BiasedToBottomInt;
import net.minecraft.util.valueproviders.ClampedInt;
import net.minecraft.util.valueproviders.ConstantInt;
import net.minecraft.util.valueproviders.IntProvider;
import net.minecraft.util.valueproviders.UniformInt;
import net.minecraft.util.valueproviders.VeryBiasedToBottomInt;
import net.minecraft.world.level.levelgen.feature.SimpleBlockFeature;
import net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.SimpleStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.WeightedStateProvider;
import net.minecraft.world.level.levelgen.heightproviders.ConstantHeight;
import net.minecraft.world.level.levelgen.heightproviders.HeightProvider;
import net.minecraft.world.level.levelgen.heightproviders.UniformHeight;
import net.minecraft.world.level.levelgen.placement.BiomeFilter;
import net.minecraft.world.level.levelgen.placement.BlockPredicateFilter;
import net.minecraft.world.level.levelgen.placement.CountPlacement;
import net.minecraft.world.level.levelgen.placement.EnvironmentScanPlacement;
import net.minecraft.world.level.levelgen.placement.HeightRangePlacement;
import net.minecraft.world.level.levelgen.placement.HeightmapPlacement;
import net.minecraft.world.level.levelgen.placement.InSquarePlacement;
import net.minecraft.world.level.levelgen.placement.PlacementModifier;
import net.minecraft.world.level.levelgen.placement.RandomChancePlacement;
import net.minecraft.world.level.levelgen.placement.RarityFilter;
import net.minecraft.world.level.levelgen.placement.OffsetPlacement;
import net.minecraft.world.level.levelgen.placement.SurfaceRelativeThresholdFilter;
import net.minecraft.world.level.levelgen.placement.SurfaceWaterDepthFilter;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Datapack optimiser pass: proves for the tail of a placement chain (the modifiers after a count modifier plus the feature) that every
 * attempt consumes the same number of random steps, independent of the world. Then the attempts of the count loop are independent
 * random streams at known offsets and run in parallel on the lanes of the decorating warp (Xoroshiro jump-ahead, see wgf_core.cuh).
 *
 * <p>Rule: draws are counted per modifier; a world-dependent filter (biome, block predicate, heightmap floor, environment scan, surface
 * thresholds) may only be followed by draw-free steps, otherwise the draw count depends on the filter outcome. The feature must be
 * lane-safe (no cooperative warp code, no arena use) with a static draw count. "Steps" are Xoroshiro nextLong calls; nextInt(bound) with a
 * non-power-of-two bound counts as one step (its rejection loop repeats with probability ~bound / 2^31, accepted as a tiny error).
 */
public final class DrawAnalysis {
    private DrawAnalysis() {
    }

    /** Static random steps of every attempt of the chain tail (modifiers from index `from` and the feature), or -1. */
    public static int tailSteps(List<PlacementModifier> mods, int from, Object feature) {
        int steps = 0;
        boolean filtered = false;
        for (int i = from; i < mods.size(); i++) {
            PlacementModifier m = mods.get(i);
            int s;
            boolean filter = false;
            if (m instanceof InSquarePlacement) s = 2;
            else if (m instanceof OffsetPlacement o) s = sum(intSteps(o.x()), intSteps(o.y()), intSteps(o.z()));
            else if (m instanceof HeightRangePlacement h) s = heightSteps(h.height());
            else if (m instanceof CountPlacement c) {
                int inner = tailSteps(mods, i + 1, feature);
                if (!(c.count() instanceof ConstantInt k) || inner < 0) return -1;
                if (filtered && k.minInclusive() * inner > 0) return -1;
                return steps + k.minInclusive() * inner;
            } else if (m instanceof BiomeFilter || m instanceof BlockPredicateFilter || m instanceof HeightmapPlacement || m instanceof EnvironmentScanPlacement
                    || m instanceof SurfaceRelativeThresholdFilter || m instanceof SurfaceWaterDepthFilter) {
                s = 0;
                filter = true;
            } else return -1;
            if (s < 0) return -1;
            if (filtered && s > 0) return -1;
            steps += s;
            filtered |= filter;
        }
        int f = featureSteps(feature);
        if (f < 0 || (filtered && f > 0)) return -1;
        return steps + f;
    }

    /**
     * Speculation prefix of a count tail: the modifiers from `from` up to and including the first filter, all single-output with static
     * random steps. An attempt that fails at that filter consumed exactly `steps` steps, so the lanes can test 32 attempts at once
     * assuming every earlier one failed; the first passing attempt is then run normally (exact). Returns {modifier count, steps} or null.
     */
    public static int[] specPrefix(List<PlacementModifier> mods, int from) {
        int steps = 0;
        for (int i = from; i < mods.size(); i++) {
            PlacementModifier m = mods.get(i);
            int s;
            boolean filter = false;
            if (m instanceof InSquarePlacement) s = 2;
            else if (m instanceof OffsetPlacement o) s = sum(intSteps(o.x()), intSteps(o.y()), intSteps(o.z()));
            else if (m instanceof HeightRangePlacement h) s = heightSteps(h.height());
            else if (m instanceof RarityFilter || m instanceof RandomChancePlacement) {
                s = 1;
                filter = true;
            } else if (m instanceof BiomeFilter || m instanceof BlockPredicateFilter || m instanceof HeightmapPlacement || m instanceof EnvironmentScanPlacement
                    || m instanceof SurfaceRelativeThresholdFilter || m instanceof SurfaceWaterDepthFilter) {
                s = 0;
                filter = true;
            } else return null;
            if (s < 0) return null;
            steps += s;
            if (filter) return new int[]{i - from + 1, steps};
        }
        return null;
    }

    private static int sum(int... v) {
        int s = 0;
        for (int x : v) {
            if (x < 0) return -1;
            s += x;
        }
        return s;
    }

    static int intSteps(IntProvider p) {
        if (p == null) return -1;
        if (p instanceof ConstantInt) return 0;
        if (p instanceof UniformInt) return 1;
        if (p instanceof BiasedToBottomInt) return 2;
        if (p instanceof VeryBiasedToBottomInt) return 3;
        if (p instanceof ClampedInt c) {
            try {
                return intSteps((IntProvider) ExactPlan.fieldIn(c, "source"));
            } catch (ReflectiveOperationException e) {
                return -1;
            }
        }
        return -1;
    }

    static int heightSteps(HeightProvider h) {
        if (h instanceof ConstantHeight) return 0;
        if (h instanceof UniformHeight) return 1;      // min > max (no draw) is resolved per dimension; treated as dynamic by the device check
        return -1;
    }

    /** Lane-safe features and their static random steps (else -1). */
    static int featureSteps(Object feature) {
        if (feature instanceof SimpleBlockFeature sb) {
            BlockStateProvider p = sb.toPlace().value();
            if (p instanceof SimpleStateProvider) return 0;
            if (p instanceof WeightedStateProvider) return 1;
        }
        return -1;
    }
}
