package simon.pyridium.worldgen.gen;

import java.util.List;
import net.minecraft.core.Direction;
import net.minecraft.tags.BlockTags;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.MultifaceBlock;
import net.minecraft.world.level.block.MultifaceSpreadeableBlock;
import net.minecraft.world.level.block.MultifaceSpreader;
import net.minecraft.world.level.block.VineBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.levelgen.feature.BambooFeature;
import net.minecraft.world.level.levelgen.feature.BlockReplacement;
import net.minecraft.world.level.levelgen.feature.MultifaceGrowthFeature;
import net.minecraft.world.level.levelgen.feature.RandomNeighborSpreadFeature;
import net.minecraft.world.level.levelgen.feature.ReplaceBlobsFeature;
import net.minecraft.world.level.levelgen.feature.ReplaceBlockFeature;
import net.minecraft.world.level.levelgen.feature.SingleBlockPillarFeature;
import net.minecraft.world.level.levelgen.feature.VegetationPatchFeature;
import net.minecraft.world.level.levelgen.feature.VinesFeature;
import net.minecraft.world.level.levelgen.feature.WaterloggedVegetationPatchFeature;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.util.random.Weighted;
import net.minecraft.world.level.levelgen.feature.BlockColumnFeature;
import net.minecraft.world.level.levelgen.feature.OverlayFeature;
import net.minecraft.world.level.levelgen.feature.RandomBooleanSelectorFeature;
import net.minecraft.world.level.levelgen.feature.RandomSelectorFeature;
import net.minecraft.world.level.levelgen.feature.SequenceFeature;
import net.minecraft.world.level.levelgen.feature.SimpleBlockFeature;
import net.minecraft.world.level.levelgen.feature.SimpleRandomSelectorFeature;
import net.minecraft.world.level.levelgen.feature.WeightedPlacedFeature;
import net.minecraft.world.level.levelgen.feature.WeightedRandomSelectorFeature;
import net.minecraft.world.level.levelgen.placement.PlacedFeature;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Feature family Veg (vegetation, selectors, patches, columns, vines): record word 0 is the feature type id in 0x100..0x1ff; device side
 * wgf_fam_veg.cuh. Ids are mirrored by the FT_* defines there.
 */
final class VegEncoder {
    static final int FT_RANDOM_SELECTOR = 0x101, FT_SIMPLE_RANDOM = 0x102, FT_WEIGHTED_RANDOM = 0x103, FT_RANDOM_BOOLEAN = 0x104,
            FT_SEQUENCE = 0x105, FT_OVERLAY = 0x106, FT_SIMPLE_BLOCK = 0x110, FT_BLOCK_COLUMN = 0x111, FT_VINES = 0x112, FT_MULTIFACE = 0x113, FT_BAMBOO = 0x114,
            FT_PILLAR = 0x115, FT_REPLACE_BLOCK = 0x116, FT_REPLACE_BLOBS = 0x117, FT_NEIGHBOR_SPREAD = 0x118, FT_VEG_PATCH = 0x119, FT_SNOW = 0x120;

    private final FeatureCompiler c;
    private final VegBlocks blocks;

    private VegEncoder(FeatureCompiler c) {
        this.c = c;
        this.blocks = new VegBlocks(c);
    }

    static void register(FeatureCompiler c) {
        VegEncoder v = new VegEncoder(c);
        c.addEncoder((comp, feature) -> v.encode(feature));
    }

    private int[] encode(Object f) {
        if (f instanceof RandomSelectorFeature r) return randomSelector(r);
        if (f instanceof SimpleRandomSelectorFeature r) return refs(FT_SIMPLE_RANDOM, r.features());
        if (f instanceof WeightedRandomSelectorFeature r) return weightedSelector(r);
        if (f instanceof RandomBooleanSelectorFeature r) return new int[]{FT_RANDOM_BOOLEAN, nested(r.featureTrue(), f), nested(r.featureFalse(), f)};
        if (f instanceof SequenceFeature r) return refs(FT_SEQUENCE, r.features());
        if (f instanceof OverlayFeature r) return refs(FT_OVERLAY, r.features());
        if (f instanceof SimpleBlockFeature r) return simpleBlock(r);
        if (f instanceof BlockColumnFeature r) return blockColumn(r);
        if (f instanceof VinesFeature) return vines();
        if (f instanceof MultifaceGrowthFeature r) return multiface(r);
        if (f instanceof BambooFeature r) return bamboo(r);
        if (f instanceof SingleBlockPillarFeature r) return pillar(r);
        if (f instanceof ReplaceBlockFeature r) return replaceBlock(r);
        if (f instanceof ReplaceBlobsFeature r) return replaceBlobs(r);
        if (f instanceof RandomNeighborSpreadFeature r) return neighborSpread(r);
        if (f instanceof VegetationPatchFeature r) return vegPatch(r);
        if (f instanceof net.minecraft.world.level.levelgen.feature.SnowAndFreezeFeature) return snowAndFreeze();
        return null;
    }

    // ------------------------------------------------------------------ helpers
    /** Offset of a nested PlacedFeature record; an unsupported nested feature makes the parent unsupported (never a silent gap). */
    private int nested(Holder<PlacedFeature> h, Object parent) {
        int off = c.placedRef(h);
        if (wordAt(off) < 0) throw new ProviderTable.Unsupported("nested feature unsupported in " + parent.getClass().getSimpleName());
        return off;
    }

    private int wordAt(int off) {
        try {
            return ((it.unimi.dsi.fastutil.ints.IntList) ExactPlan.fieldIn(c.pt, "t")).getInt(off);
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
    }

    private int[] refs(int type, HolderSet<PlacedFeature> hs) {
        int n = hs.size();
        int[] w = new int[2 + n];
        w[0] = type;
        w[1] = n;
        for (int i = 0; i < n; i++) w[2 + i] = nested(hs.get(i), hs);
        return w;
    }

    // ------------------------------------------------------------------ selectors
    private int[] randomSelector(RandomSelectorFeature r) {
        List<WeightedPlacedFeature> l = r.features();
        int[] w = new int[3 + l.size() * 2];
        w[0] = FT_RANDOM_SELECTOR;
        w[1] = l.size();
        for (int i = 0; i < l.size(); i++) {
            w[2 + i * 2] = nested(l.get(i).feature(), r);
            w[3 + i * 2] = Float.floatToRawIntBits(l.get(i).chance());
        }
        w[2 + l.size() * 2] = nested(r.defaultFeature(), r);
        return w;
    }

    private int[] weightedSelector(WeightedRandomSelectorFeature r) {
        List<Weighted<Holder<PlacedFeature>>> items = r.features().unwrap();
        int total = 0;
        int[] w = new int[3 + items.size() * 2];
        w[0] = FT_WEIGHTED_RANDOM;
        w[1] = items.size();
        for (int i = 0; i < items.size(); i++) {
            w[3 + i * 2] = nested(items.get(i).value(), r);
            w[4 + i * 2] = items.get(i).weight();
            total += items.get(i).weight();
        }
        w[2] = total;
        return w;
    }

    // ------------------------------------------------------------------ simple block
    private int[] simpleBlock(SimpleBlockFeature r) {
        var provider = r.toPlace().value();
        blocks.enumerate(blocks.statesOf(provider));
        return new int[]{FT_SIMPLE_BLOCK, c.stateProvider(provider), blocks.siOffset(), blocks.fluidClassOffset(), blocks.waterSet(),
                blocks.replaceableSet()};
    }

    // ------------------------------------------------------------------ block column
    private int[] blockColumn(BlockColumnFeature r) {
        List<BlockColumnFeature.Layer> l = r.layers();
        if (l.size() > 8) throw new ProviderTable.Unsupported("block_column with more than 8 layers");
        Direction d = r.direction();
        int[] w = new int[7 + l.size() * 2];
        w[0] = FT_BLOCK_COLUMN;
        w[1] = l.size();
        w[2] = d.getStepX();
        w[3] = d.getStepY();
        w[4] = d.getStepZ();
        w[5] = r.prioritizeTip() ? 1 : 0;
        w[6] = c.blockPredicate(r.allowedPlacement());
        for (int i = 0; i < l.size(); i++) {
            w[7 + i * 2] = c.pt.intProvider(l.get(i).height());
            w[8 + i * 2] = c.stateProvider(l.get(i).state().value());
        }
        return w;
    }

    // ------------------------------------------------------------------ vines
    private int[] vines() {
        int[] w = new int[13];
        w[0] = FT_VINES;
        for (Direction d : Direction.values()) {
            // direction != DOWN: Blocks.VINE with the face property of the direction
            w[1 + d.ordinal()] = d == Direction.DOWN ? -1 : id(Blocks.VINE.defaultBlockState().setValue(VineBlock.getPropertyForFace(d), true));
            w[7 + d.ordinal()] = d == Direction.DOWN ? -1 : blocks.attachSet(d);
        }
        return w;
    }

    // ------------------------------------------------------------------ multiface growth (glow lichen, ...)
    private int[] multiface(MultifaceGrowthFeature r) {
        Block pb = r.placeBlock();
        if (!(pb instanceof MultifaceSpreadeableBlock sb)) throw new ProviderTable.Unsupported("multiface: not spreadeable");
        MultifaceSpreader sp = sb.getSpreader();
        Object config;
        try {
            config = ExactPlan.fieldIn(sp, "config");
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("multiface spreader " + e);
        }
        if (config.getClass() != MultifaceSpreader.DefaultSpreaderConfig.class)
            throw new ProviderTable.Unsupported("multiface spreader config " + config.getClass().getSimpleName());
        List<BlockState> states = pb.getStateDefinition().getPossibleStates();
        int first = Block.BLOCK_STATE_REGISTRY.getId(states.get(0));
        int[] enc = new int[128];
        java.util.Arrays.fill(enc, -1);
        int[] dec = new int[states.size()];
        for (BlockState st : states) {
            int id = id(st);
            if (id < first || id >= first + states.size()) throw new ProviderTable.Unsupported("multiface: non contiguous state ids");
            int mask = 0;
            for (Direction d : Direction.values()) if (MultifaceBlock.hasFace(st, d)) mask |= 1 << d.ordinal();
            int code = mask * 2 + (st.getValueOrElse(BlockStateProperties.WATERLOGGED, false) ? 1 : 0);
            dec[id - first] = code;
            enc[code] = id;
        }
        int supported = 0;
        for (Direction d : Direction.values()) if (pb.defaultBlockState().hasProperty(MultifaceBlock.getFaceProperty(d))) supported |= 1 << d.ordinal();
        // validDirections(): ceiling (UP), floor (DOWN), walls (Plane.HORIZONTAL)
        int[] dirs = new int[6];
        int nd = 0;
        if (r.canPlaceOnCeiling()) dirs[nd++] = Direction.UP.ordinal();
        if (r.canPlaceOnFloor()) dirs[nd++] = Direction.DOWN.ordinal();
        if (r.canPlaceOnWall()) for (Direction d : Direction.Plane.HORIZONTAL) dirs[nd++] = d.ordinal();
        int[] w = new int[48];
        int k = 0;
        w[k++] = FT_MULTIFACE;
        w[k++] = r.searchRange();
        w[k++] = nd;
        w[k++] = Float.floatToRawIntBits(r.chanceOfSpreading());
        w[k++] = c.setOf(st -> st.is(r.canBePlacedOn()));
        w[k++] = blocks.blockSet(Blocks.WATER);
        w[k++] = blocks.blockSet(pb);
        w[k++] = c.setOf(st -> st.getFluidState().isSourceOfType(net.minecraft.world.level.material.Fluids.WATER));
        w[k++] = c.setOf(st -> st.is(Blocks.WATER) && st.getFluidState().isSource());
        w[k++] = supported;
        w[k++] = first;
        w[k++] = c.pt.appendWords(dec);
        w[k++] = c.pt.appendWords(enc);
        for (int i = 0; i < 6; i++) w[k++] = i < nd ? dirs[i] : -1;
        for (Direction d : Direction.values()) w[k++] = blocks.attachSet(d);
        return java.util.Arrays.copyOf(w, k);
    }

    // ------------------------------------------------------------------ bamboo
    private int[] bamboo(BambooFeature r) {
        try {
            BlockState trunk = (BlockState) ExactPlan.fieldIn(r, "BAMBOO_TRUNK");
            BlockState finalLarge = (BlockState) ExactPlan.fieldIn(r, "BAMBOO_FINAL_LARGE");
            BlockState topLarge = (BlockState) ExactPlan.fieldIn(r, "BAMBOO_TOP_LARGE");
            BlockState topSmall = (BlockState) ExactPlan.fieldIn(r, "BAMBOO_TOP_SMALL");
            int[] surv = blocks.surviveOf(Blocks.BAMBOO.defaultBlockState());
            return new int[]{FT_BAMBOO, Float.floatToRawIntBits(r.probability()), surv[0], surv[1], surv[2], blocks.waterSet(), id(trunk), id(finalLarge),
                    id(topLarge), id(topSmall), id(Blocks.PODZOL.defaultBlockState()),
                    c.setOf(st -> st.is(BlockTags.BENEATH_BAMBOO_PODZOL_REPLACEABLE))};
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("bamboo " + e);
        }
    }

    private static int id(BlockState s) {
        return Block.BLOCK_STATE_REGISTRY.getId(s);
    }

    // ------------------------------------------------------------------ single block pillar
    private int[] pillar(SingleBlockPillarFeature r) {
        Direction d = r.direction();
        int cap = r.capFeature().isPresent() ? nested(r.capFeature().get(), r) : -1;
        return new int[]{FT_PILLAR, c.stateProvider(r.block().value()), c.blockPredicate(r.canReplace()), d.getStepX(), d.getStepY(), d.getStepZ(),
                Float.floatToRawIntBits(r.chanceToContinue()), cap};
    }

    // ------------------------------------------------------------------ replace block / blobs
    private int[] replaceBlock(ReplaceBlockFeature r) {
        List<BlockReplacement> l = r.replacements();
        int[] w = new int[2 + l.size() * 2];
        w[0] = FT_REPLACE_BLOCK;
        w[1] = l.size();
        for (int i = 0; i < l.size(); i++) {
            w[2 + i * 2] = c.ruleTest(l.get(i).target());
            w[3 + i * 2] = id(l.get(i).state());
        }
        return w;
    }

    private int[] replaceBlobs(ReplaceBlobsFeature r) {
        return new int[]{FT_REPLACE_BLOBS, blocks.blockSet(r.targetState().getBlock()), id(r.replaceState()), c.pt.intProvider(r.radius())};
    }

    // ------------------------------------------------------------------ random neighbor spread
    private int[] neighborSpread(RandomNeighborSpreadFeature r) {
        return new int[]{FT_NEIGHBOR_SPREAD, c.stateProvider(r.block().value()), c.setOf(st -> st.is(r.acceptedNeighbors())),
                c.blockPredicate(r.canReplace()), c.pt.intProvider(r.attempts()), c.pt.intProvider(r.xzOffset()), c.pt.intProvider(r.yOffset())};
    }

    // ------------------------------------------------------------------ snow and freeze (freeze_top_layer)
    /**
     * Biome temperature tables come from the biome registry (base temperature, TemperatureModifier, precipitation); the SimplexNoise objects of
     * Biome (TEMPERATURE_NOISE, FROZEN_TEMPERATURE_NOISE, BIOME_INFO_NOISE) are serialised from the live Vanilla instances.
     */
    @SuppressWarnings("deprecation")
    private int[] snowAndFreeze() {
        try {
            List<Holder<net.minecraft.world.level.biome.Biome>> biomes = c.biomes;
            int[] bt = new int[Math.max(1, biomes.size()) * 3];
            for (int i = 0; i < biomes.size(); i++) {
                net.minecraft.world.level.biome.Biome b = biomes.get(i).value();
                Object cs = ExactPlan.fieldIn(b, "climateSettings");
                Object mod = ExactPlan.fieldIn(cs, "temperatureModifier");
                int m;
                if (mod == net.minecraft.world.level.biome.Biome.TemperatureModifier.NONE) m = 0;
                else if (mod == net.minecraft.world.level.biome.Biome.TemperatureModifier.FROZEN) m = 1;
                else throw new ProviderTable.Unsupported("temperature modifier " + mod);
                bt[i * 3] = Float.floatToRawIntBits(b.getBaseTemperature());
                bt[i * 3 + 1] = m;
                bt[i * 3 + 2] = b.hasPrecipitation() ? 1 : 0;
            }
            java.lang.reflect.Field tf = net.minecraft.world.level.biome.Biome.class.getDeclaredField("TEMPERATURE_NOISE");
            tf.setAccessible(true);
            int tempRec = NoiseEncoder.simplex(c, tf.get(null));
            int infoRec = NoiseEncoder.simplex(c, net.minecraft.world.level.biome.Biome.BIOME_INFO_NOISE);
            Object stack = net.minecraft.world.level.biome.Biome.FROZEN_TEMPERATURE_NOISE;
            Object[] layers = (Object[]) ExactPlan.fieldIn(stack, "layers");
            if (layers.length > 4) throw new ProviderTable.Unsupported("frozen temperature noise layers");
            int[] w = new int[32];
            w[0] = FT_SNOW;
            w[1] = c.pt.appendWords(bt);
            w[2] = tempRec;
            w[3] = infoRec;
            w[4] = layers.length;
            for (int i = 0; i < layers.length; i++) {
                Object noise = ExactPlan.fieldIn(layers[i], "noise");
                double freq = (double) ExactPlan.fieldIn(layers[i], "frequency");
                w[5 + i * 4] = NoiseEncoder.lo(freq);
                w[6 + i * 4] = NoiseEncoder.hi(freq);
                w[7 + i * 4] = Float.floatToRawIntBits((float) ExactPlan.fieldIn(layers[i], "amplitude"));
                w[8 + i * 4] = NoiseEncoder.simplex(c, noise);
            }
            BlockState snow = Blocks.SNOW.defaultBlockState();
            int[] surv = blocks.surviveOf(snow);
            w[21] = id(Blocks.ICE.defaultBlockState());
            w[22] = id(snow);
            w[23] = surv[0];
            w[24] = surv[1];
            w[25] = surv[2];
            w[26] = blocks.waterSet();
            w[27] = c.setOf(st -> st.getFluidState().is(net.minecraft.world.level.material.Fluids.WATER)
                    && st.getBlock() instanceof net.minecraft.world.level.block.LiquidBlock);
            w[28] = blocks.blockSet(Blocks.SNOW);
            w[29] = blocks.boolTrueTable(net.minecraft.world.level.block.SnowyBlock.SNOWY);
            return w;
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("snow_and_freeze " + e);
        }
    }

    // ------------------------------------------------------------------ vegetation patch (+ waterlogged)
    static final int PATCH_CAP = 512;

    private int[] vegPatch(VegetationPatchFeature r) {
        boolean wl = r instanceof WaterloggedVegetationPatchFeature;
        if (!wl && r.getClass() != VegetationPatchFeature.class) throw new ProviderTable.Unsupported("vegetation patch subclass " + r.getClass().getSimpleName());
        try {
            @SuppressWarnings("unchecked")
            net.minecraft.core.HolderSet<Block> replaceable = (net.minecraft.core.HolderSet<Block>) ExactPlan.fieldIn(r, "replaceable");
            @SuppressWarnings("unchecked")
            Holder<net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider> ground =
                    (Holder<net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider>) ExactPlan.fieldIn(r, "groundState");
            @SuppressWarnings("unchecked")
            Holder<PlacedFeature> veg = (Holder<PlacedFeature>) ExactPlan.fieldIn(r, "vegetationFeature");
            net.minecraft.world.level.levelgen.placement.CaveSurface surface =
                    (net.minecraft.world.level.levelgen.placement.CaveSurface) ExactPlan.fieldIn(r, "surface");
            net.minecraft.util.valueproviders.IntProvider depth = (net.minecraft.util.valueproviders.IntProvider) ExactPlan.fieldIn(r, "depth");
            net.minecraft.util.valueproviders.IntProvider xz = (net.minecraft.util.valueproviders.IntProvider) ExactPlan.fieldIn(r, "xzRadius");
            float extraBottom = (float) ExactPlan.fieldIn(r, "extraBottomBlockChance");
            int vrange = (int) ExactPlan.fieldIn(r, "verticalRange");
            float vchance = (float) ExactPlan.fieldIn(r, "vegetationChance");
            float extraEdge = (float) ExactPlan.fieldIn(r, "extraEdgeColumnChance");
            int maxR = xz.maxInclusive() + 1;
            int cap = (2 * maxR + 1) * (2 * maxR + 1) - 4;
            if (cap > PATCH_CAP) throw new ProviderTable.Unsupported("vegetation patch radius " + maxR);
            blocks.enumerate(blocks.statesOf(ground.value()));
            int[] w = new int[24];
            int k = 0;
            w[k++] = FT_VEG_PATCH;
            w[k++] = wl ? 1 : 0;
            w[k++] = c.setOf(st -> st.is(replaceable));
            w[k++] = c.stateProvider(ground.value());
            w[k++] = nested(veg, r);
            w[k++] = surface.getDirection().getStepY();
            w[k++] = c.pt.intProvider(depth);
            w[k++] = Float.floatToRawIntBits(extraBottom);
            w[k++] = vrange;
            w[k++] = Float.floatToRawIntBits(vchance);
            w[k++] = c.pt.intProvider(xz);
            w[k++] = Float.floatToRawIntBits(extraEdge);
            w[k++] = blocks.blockIdTable();
            w[k++] = blocks.boolTrueTable(BlockStateProperties.WATERLOGGED);
            w[k++] = id(Blocks.WATER.defaultBlockState());
            for (Direction d : Direction.values()) w[k++] = blocks.sturdySet(d);
            return java.util.Arrays.copyOf(w, k);
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("vegetation patch " + e);
        }
    }
}
