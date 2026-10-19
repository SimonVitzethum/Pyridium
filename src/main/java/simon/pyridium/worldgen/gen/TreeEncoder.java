package simon.pyridium.worldgen.gen;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.WeakHashMap;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.util.random.Weighted;
import net.minecraft.util.random.WeightedList;
import net.minecraft.util.valueproviders.IntProvider;
import net.minecraft.util.valueproviders.UniformInt;
import net.minecraft.world.level.EmptyBlockGetter;
import net.minecraft.world.level.block.BeehiveBlock;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.CocoaBlock;
import net.minecraft.world.level.block.CreakingHeartBlock;
import net.minecraft.world.level.block.HangingMossBlock;
import net.minecraft.world.level.block.HangingRootsBlock;
import net.minecraft.world.level.block.LeavesBlock;
import net.minecraft.world.level.block.RotatedPillarBlock;
import net.minecraft.world.level.block.ShelfMushroomBlock;
import net.minecraft.world.level.block.VineBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.block.state.properties.CreakingHeartState;
import net.minecraft.world.level.block.state.properties.Property;
import net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate;
import net.minecraft.world.level.levelgen.feature.FallenTreeFeature;
import net.minecraft.world.level.levelgen.feature.HugeFungusFeature;
import net.minecraft.world.level.levelgen.feature.RootSystemFeature;
import net.minecraft.world.level.levelgen.feature.TreeFeature;
import net.minecraft.world.level.levelgen.feature.featuresize.FeatureSize;
import net.minecraft.world.level.levelgen.feature.featuresize.ThreeLayersFeatureSize;
import net.minecraft.world.level.levelgen.feature.featuresize.TwoLayersFeatureSize;
import net.minecraft.world.level.levelgen.feature.foliageplacers.AcaciaFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.BlobFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.BushFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.CherryFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.DarkOakFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.FancyFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.FoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.MegaJungleFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.MegaPineFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.PineFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.PoplarFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.RandomSpreadFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.foliageplacers.SpruceFoliagePlacer;
import net.minecraft.world.level.levelgen.feature.rootplacers.AboveRootPlacement;
import net.minecraft.world.level.levelgen.feature.rootplacers.MangroveRootPlacement;
import net.minecraft.world.level.levelgen.feature.rootplacers.MangroveRootPlacer;
import net.minecraft.world.level.levelgen.feature.rootplacers.RootPlacer;
import net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.SimpleStateProvider;
import net.minecraft.world.level.levelgen.feature.stateproviders.WeightedStateProvider;
import net.minecraft.world.level.levelgen.feature.treedecorators.AlterGroundDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.AttachedToLeavesDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.AttachedToLogsDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.BeehiveDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.CocoaDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.CreakingHeartDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.LeaveVineDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.PaleMossDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.PlaceOnGroundDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.ShelfMushroomDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.TreeDecorator;
import net.minecraft.world.level.levelgen.feature.treedecorators.TrunkVineDecorator;
import net.minecraft.world.level.levelgen.feature.trunkplacers.BendingTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.CherryTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.DarkOakTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.FancyTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.ForkingTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.GiantTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.MegaJungleTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.PoplarTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.StraightTrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.TrunkPlacer;
import net.minecraft.world.level.levelgen.feature.trunkplacers.UpwardsBranchingTrunkPlacer;
import net.minecraft.world.level.material.Fluids;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Feature family Tree (device side: wgf_fam_tree.cuh and wgf_tree_*.cuh): TreeFeature with all trunk placers, foliage placers, the
 * mangrove root placer and all tree decorators, FallenTreeFeature, RootSystemFeature, HugeFungusFeature.
 * Everything (placer parameters, block states, tag sets) is read from the feature objects / registries; nothing about a specific tree
 * is hard-coded. Block states that a decorator type puts by definition (bee nest, vine, cocoa, ...) are resolved from the Blocks registry here.
 * Record layouts are documented at the top of the device headers.
 */
final class TreeEncoder {
    static final int FT_TREE = 0x201, FT_FALLEN = 0x202, FT_ROOTSYSTEM = 0x203, FT_FUNGUS = 0x204;

    private TreeEncoder() {
    }

    private static final Map<FeatureCompiler, Integer> GLOBAL = new WeakHashMap<>();

    static void register(FeatureCompiler c) {
        c.addEncoder((comp, feature) -> {
            try {
                if (feature instanceof TreeFeature t) return encodeTree(comp, t);
                if (feature instanceof FallenTreeFeature f) return encodeFallen(comp, f);
                if (feature instanceof RootSystemFeature r) return encodeRootSystem(comp, r);
                if (feature instanceof HugeFungusFeature h) return encodeFungus(comp, h);
            } catch (ReflectiveOperationException e) {
                throw new ProviderTable.Unsupported("tree:" + e);
            }
            return null;
        });
    }

    private static Object f(Object o, String name) throws ReflectiveOperationException {
        return ExactPlan.fieldIn(o, name);
    }

    private static int fi(Object o, String name) throws ReflectiveOperationException {
        return (int) ExactPlan.fieldIn(o, name);
    }

    private static int fb(Object o, String name) throws ReflectiveOperationException {
        return Float.floatToRawIntBits((float) ExactPlan.fieldIn(o, name));
    }

    private static int id(BlockState s) {
        return Block.BLOCK_STATE_REGISTRY.getId(s);
    }

    // ------------------------------------------------------------------------------------------ global record

    /** Property table record: [nStates, 8, info[nStates], states[k*8 + ordinal]], info = -1 or k*16 + ordinal (see trPropOrd/trPropSet). */
    private static <T extends Comparable<T>> int propTable(FeatureCompiler c, Property<T> prop, List<T> order) {
        int n = c.nStates;
        int[] info = new int[n];
        Map<BlockState, Integer> base = new java.util.HashMap<>();
        List<int[]> rows = new ArrayList<>();
        for (int i = 0; i < n; i++) {
            BlockState st = Block.BLOCK_STATE_REGISTRY.byId(i);
            if (st == null || !st.hasProperty(prop)) {
                info[i] = -1;
                continue;
            }
            BlockState canon = st.setValue(prop, order.get(0));
            Integer k = base.get(canon);
            if (k == null) {
                k = rows.size();
                base.put(canon, k);
                int[] row = new int[8];
                for (int o = 0; o < order.size(); o++) row[o] = id(canon.setValue(prop, order.get(o)));
                rows.add(row);
            }
            info[i] = k * 16 + order.indexOf(st.getValue(prop));
        }
        int[] w = new int[2 + n + rows.size() * 8];
        w[0] = n;
        w[1] = 8;
        System.arraycopy(info, 0, w, 2, n);
        for (int k = 0; k < rows.size(); k++) System.arraycopy(rows.get(k), 0, w, 2 + n + k * 8, 8);
        return c.pt.appendWords(w);
    }

    /** Global record G (TG_* in wgf_tree_core.cuh); one per compiler. */
    static int global(FeatureCompiler c) {
        Integer cached = GLOBAL.get(c);
        if (cached != null) return cached;
        int[] g = new int[14];
        g[0] = c.setOf(s -> s.isAir() || s.is(BlockTags.REPLACEABLE_BY_TREES));
        g[1] = c.setOf(s -> s.is(BlockTags.LOGS));
        g[2] = c.setOf(s -> s.isAir() || s.is(BlockTags.LEAVES));
        g[3] = c.setOf(s -> s.is(Blocks.VINE));
        g[4] = c.setOf(s -> s.getValueOrElse(BlockStateProperties.PERSISTENT, false));
        g[5] = c.setOf(s -> s.getFluidState().isSourceOfType(Fluids.WATER));
        g[6] = c.setOf(s -> s.getFluidState().is(FluidTags.WATER));
        g[7] = propTable(c, RotatedPillarBlock.AXIS, List.of(net.minecraft.core.Direction.Axis.X, net.minecraft.core.Direction.Axis.Y, net.minecraft.core.Direction.Axis.Z));
        g[8] = propTable(c, BlockStateProperties.WATERLOGGED, List.of(false, true));
        g[9] = propTable(c, LeavesBlock.DISTANCE, List.of(1, 2, 3, 4, 5, 6, 7));
        int n = c.nStates;
        int[] di = new int[1 + n];
        di[0] = n;
        for (int i = 0; i < n; i++) {
            BlockState st = Block.BLOCK_STATE_REGISTRY.byId(i);
            OptionalInt d = st == null ? OptionalInt.empty() : LeavesBlock.getOptionalDistanceAt(st);
            di[1 + i] = d.isPresent() ? d.getAsInt() : -1;
        }
        g[10] = c.pt.appendWords(di);
        g[11] = c.setOf(BlockState::canBeReplaced);
        g[12] = c.setOf(s -> s.is(Blocks.WATER));
        g[13] = c.setOf(s -> s.isAir() || s.is(Blocks.VINE));
        int off = c.pt.appendWords(g);
        GLOBAL.put(c, off);
        return off;
    }

    // ------------------------------------------------------------------------------------------ TreeFeature

    private static int[] encodeTree(FeatureCompiler c, TreeFeature t) throws ReflectiveOperationException {
        int g = global(c);
        int trunkP = c.stateProvider(t.trunkProvider().value());
        int foliageP = c.stateProvider(t.foliageProvider().value());
        int belowP = c.stateProvider(t.belowTrunkProvider().value());
        int trunkPl = encodeTrunk(c, t.trunkPlacer());
        int foliagePl = encodeFoliage(c, t.foliagePlacer());
        int rootPl = t.rootPlacer().isPresent() ? encodeRoot(c, t.rootPlacer().get()) : -1;
        int size = encodeSize(c, t.minimumSize());
        List<TreeDecorator> decos = t.decorators();
        int[] w = new int[11 + decos.size()];
        w[0] = FT_TREE;
        w[1] = g;
        w[2] = trunkP;
        w[3] = foliageP;
        w[4] = belowP;
        w[5] = t.ignoreVines() ? 1 : 0;
        w[6] = trunkPl;
        w[7] = foliagePl;
        w[8] = rootPl;
        w[9] = size;
        w[10] = decos.size();
        for (int i = 0; i < decos.size(); i++) w[11 + i] = encodeDecorator(c, decos.get(i));
        return w;
    }

    private static int encodeSize(FeatureCompiler c, FeatureSize s) throws ReflectiveOperationException {
        OptionalInt mc = s.minClippedHeight();
        int[] w = new int[8];
        w[1] = mc.isPresent() ? mc.getAsInt() : -1;
        if (s instanceof TwoLayersFeatureSize) {
            w[0] = 0;
            w[2] = fi(s, "limit");
            w[3] = fi(s, "lowerSize");
            w[4] = fi(s, "upperSize");
        } else if (s instanceof ThreeLayersFeatureSize) {
            w[0] = 1;
            w[2] = fi(s, "limit");
            w[3] = fi(s, "lowerSize");
            w[4] = fi(s, "upperSize");
            w[5] = fi(s, "middleSize");
            w[6] = fi(s, "upperLimit");
        } else {
            throw new ProviderTable.Unsupported("feature_size:" + s.getClass().getSimpleName());
        }
        return c.pt.appendWords(w);
    }

    private static int encodeTrunk(FeatureCompiler c, TrunkPlacer p) throws ReflectiveOperationException {
        int base = fi(p, "baseHeight"), a = fi(p, "heightRandA"), b = fi(p, "heightRandB");
        int[] w;
        if (p instanceof StraightTrunkPlacer) w = new int[]{1, base, a, b};
        else if (p instanceof ForkingTrunkPlacer) w = new int[]{2, base, a, b};
        else if (p instanceof MegaJungleTrunkPlacer) w = new int[]{4, base, a, b};
        else if (p instanceof GiantTrunkPlacer) w = new int[]{3, base, a, b};
        else if (p instanceof DarkOakTrunkPlacer) w = new int[]{5, base, a, b};
        else if (p instanceof FancyTrunkPlacer) w = new int[]{6, base, a, b};
        else if (p instanceof BendingTrunkPlacer)
            w = new int[]{7, base, a, b, fi(p, "minHeightForLeaves"), c.pt.intProvider((IntProvider) f(p, "bendLength"))};
        else if (p instanceof UpwardsBranchingTrunkPlacer) {
            HolderSet<Block> grow = castSet(f(p, "canGrowThrough"));
            w = new int[]{8, base, a, b, c.pt.intProvider((IntProvider) f(p, "extraBranchSteps")), fb(p, "placeBranchPerLogProbability"),
                    c.pt.intProvider((IntProvider) f(p, "extraBranchLength")), c.setOf(s -> s.is(grow))};
        } else if (p instanceof CherryTrunkPlacer) {
            UniformInt start = (UniformInt) f(p, "branchStartOffsetFromTop");
            UniformInt second = (UniformInt) f(p, "secondBranchStartOffsetFromTop");
            w = new int[]{9, base, a, b, c.pt.intProvider((IntProvider) f(p, "branchCount")), c.pt.intProvider((IntProvider) f(p, "branchHorizontalLength")),
                    c.pt.intProvider(start), c.pt.intProvider(second), c.pt.intProvider((IntProvider) f(p, "branchEndOffsetFromTop"))};
        } else if (p instanceof PoplarTrunkPlacer)
            w = new int[]{10, base, a, b, c.pt.intProvider((IntProvider) f(p, "trunkHeightAboveBranches")), c.pt.intProvider((IntProvider) f(p, "branchAmount"))};
        else throw new ProviderTable.Unsupported("trunk_placer:" + p.getClass().getSimpleName());
        return c.pt.appendWords(w);
    }

    @SuppressWarnings("unchecked")
    private static HolderSet<Block> castSet(Object o) {
        return (HolderSet<Block>) o;
    }

    private static int encodeFoliage(FeatureCompiler c, FoliagePlacer p) throws ReflectiveOperationException {
        int radius = c.pt.intProvider((IntProvider) f(p, "radius"));
        int offset = c.pt.intProvider((IntProvider) f(p, "offset"));
        int[] w;
        if (p instanceof BushFoliagePlacer) w = new int[]{2, radius, offset, fi(p, "height")};
        else if (p instanceof FancyFoliagePlacer) w = new int[]{3, radius, offset, fi(p, "height")};
        else if (p instanceof BlobFoliagePlacer) w = new int[]{1, radius, offset, fi(p, "height")};
        else if (p instanceof AcaciaFoliagePlacer) w = new int[]{4, radius, offset};
        else if (p instanceof PineFoliagePlacer) w = new int[]{5, radius, offset, c.pt.intProvider((IntProvider) f(p, "height"))};
        else if (p instanceof SpruceFoliagePlacer) w = new int[]{6, radius, offset, c.pt.intProvider((IntProvider) f(p, "trunkHeight"))};
        else if (p instanceof MegaPineFoliagePlacer) w = new int[]{7, radius, offset, c.pt.intProvider((IntProvider) f(p, "crownHeight"))};
        else if (p instanceof MegaJungleFoliagePlacer) w = new int[]{8, radius, offset, fi(p, "height")};
        else if (p instanceof DarkOakFoliagePlacer) w = new int[]{9, radius, offset};
        else if (p instanceof RandomSpreadFoliagePlacer)
            w = new int[]{10, radius, offset, c.pt.intProvider((IntProvider) f(p, "foliageHeight")), fi(p, "leafPlacementAttempts")};
        else if (p instanceof CherryFoliagePlacer)
            w = new int[]{11, radius, offset, c.pt.intProvider((IntProvider) f(p, "height")), fb(p, "wideBottomLayerHoleChance"), fb(p, "cornerHoleChance"),
                    fb(p, "hangingLeavesChance"), fb(p, "hangingLeavesExtensionChance")};
        else if (p instanceof PoplarFoliagePlacer)
            w = new int[]{12, radius, offset, c.pt.intProvider((IntProvider) f(p, "height")), fb(p, "sideHoleChance")};
        else throw new ProviderTable.Unsupported("foliage_placer:" + p.getClass().getSimpleName());
        return c.pt.appendWords(w);
    }

    private static int encodeRoot(FeatureCompiler c, RootPlacer p) throws ReflectiveOperationException {
        if (!(p instanceof MangroveRootPlacer)) throw new ProviderTable.Unsupported("root_placer:" + p.getClass().getSimpleName());
        MangroveRootPlacement mp = (MangroveRootPlacement) f(p, "mangroveRootPlacement");
        @SuppressWarnings("unchecked")
        Optional<AboveRootPlacement> above = (Optional<AboveRootPlacement>) f(p, "aboveRootPlacement");
        @SuppressWarnings("unchecked")
        Holder<BlockStateProvider> rootProvider = (Holder<BlockStateProvider>) f(p, "rootProvider");
        HolderSet<Block> grow = mp.canGrowThrough(), muddyIn = mp.muddyRootsIn();
        int[] w = new int[12];
        w[0] = 1;
        w[1] = c.pt.intProvider((IntProvider) f(p, "trunkOffsetY"));
        w[2] = c.stateProvider(rootProvider.value());
        w[3] = above.isPresent() ? 1 : 0;
        if (above.isPresent()) {
            w[4] = c.stateProvider(above.get().aboveRootProvider().value());
            w[5] = Float.floatToRawIntBits(above.get().aboveRootPlacementChance());
        }
        w[6] = c.setOf(s -> s.is(grow));
        w[7] = c.setOf(s -> s.is(muddyIn));
        w[8] = c.stateProvider(mp.muddyRootsProvider().value());
        w[9] = mp.maxRootWidth();
        w[10] = mp.maxRootLength();
        w[11] = Float.floatToRawIntBits(mp.randomSkewChance());
        return c.pt.appendWords(w);
    }

    // ------------------------------------------------------------------------------------------ decorators

    private static final Direction[] H = {Direction.NORTH, Direction.EAST, Direction.SOUTH, Direction.WEST};

    private static int vine(net.minecraft.world.level.block.state.properties.BooleanProperty p) {
        return id(Blocks.VINE.defaultBlockState().setValue(p, true));
    }

    private static int[] dirs(List<Direction> l) {
        int[] r = new int[l.size()];
        for (int i = 0; i < r.length; i++) r[i] = l.get(i).get3DDataValue();
        return r;
    }

    private static int encodeDecorator(FeatureCompiler c, TreeDecorator d) throws ReflectiveOperationException {
        int[] w;
        if (d instanceof BeehiveDecorator) {
            w = new int[]{1, fb(d, "probability"), id(Blocks.BEE_NEST.defaultBlockState().setValue(BeehiveBlock.FACING, Direction.SOUTH))};
        } else if (d instanceof CocoaDecorator) {
            w = new int[14];
            w[0] = 2;
            w[1] = fb(d, "probability");
            for (int age = 0; age < 3; age++)
                for (int h = 0; h < 4; h++)
                    w[2 + age * 4 + h] = id(Blocks.COCOA.defaultBlockState().setValue(CocoaBlock.AGE, age).setValue(CocoaBlock.FACING, H[h]));
        } else if (d instanceof LeaveVineDecorator) {
            w = new int[]{3, fb(d, "probability"), vine(VineBlock.EAST), vine(VineBlock.WEST), vine(VineBlock.SOUTH), vine(VineBlock.NORTH)};
        } else if (d instanceof TrunkVineDecorator) {
            w = new int[]{4, vine(VineBlock.EAST), vine(VineBlock.WEST), vine(VineBlock.SOUTH), vine(VineBlock.NORTH)};
        } else if (d instanceof AlterGroundDecorator) {
            @SuppressWarnings("unchecked")
            Holder<BlockStateProvider> pr = (Holder<BlockStateProvider>) f(d, "provider");
            w = new int[]{5, c.stateProvider(pr.value())};
        } else if (d instanceof AttachedToLeavesDecorator) {
            @SuppressWarnings("unchecked")
            Holder<BlockStateProvider> pr = (Holder<BlockStateProvider>) f(d, "blockProvider");
            @SuppressWarnings("unchecked")
            int[] dr = dirs((List<Direction>) f(d, "directions"));
            w = new int[7 + dr.length];
            w[0] = 6;
            w[1] = fb(d, "probability");
            w[2] = fi(d, "exclusionRadiusXZ");
            w[3] = fi(d, "exclusionRadiusY");
            w[4] = c.stateProvider(pr.value());
            w[5] = fi(d, "requiredEmptyBlocks");
            w[6] = dr.length;
            System.arraycopy(dr, 0, w, 7, dr.length);
        } else if (d instanceof AttachedToLogsDecorator) {
            @SuppressWarnings("unchecked")
            Holder<BlockStateProvider> pr = (Holder<BlockStateProvider>) f(d, "blockProvider");
            @SuppressWarnings("unchecked")
            int[] dr = dirs((List<Direction>) f(d, "directions"));
            w = new int[4 + dr.length];
            w[0] = 7;
            w[1] = fb(d, "probability");
            w[2] = c.stateProvider(pr.value());
            w[3] = dr.length;
            System.arraycopy(dr, 0, w, 4, dr.length);
        } else if (d instanceof PlaceOnGroundDecorator) {
            @SuppressWarnings("unchecked")
            Holder<BlockStateProvider> pr = (Holder<BlockStateProvider>) f(d, "blockStateProvider");
            w = new int[]{8, fi(d, "tries"), fi(d, "radius"), fi(d, "height"), c.stateProvider(pr.value()), c.setOf(BlockState::isSolidRender)};
        } else if (d instanceof ShelfMushroomDecorator) {
            w = new int[13];
            w[0] = 9;
            w[1] = fb(d, "placementProbability");
            for (int age = 0; age < 2; age++)
                for (int h = 0; h < 4; h++)
                    w[2 + age * 4 + h] = id(Blocks.SHELF_MUSHROOM.defaultBlockState().setValue(ShelfMushroomBlock.AGE, age).setValue(ShelfMushroomBlock.FACING, H[h]));
            w[10] = c.setOf(BlockState::canBeReplaced);
            w[11] = c.setOf(s -> s.is(Blocks.WATER));
            w[12] = c.setOf(s -> s.is(Blocks.SHELF_MUSHROOM));
        } else if (d instanceof CreakingHeartDecorator) {
            w = new int[]{10, fb(d, "probability"),
                    id(Blocks.CREAKING_HEART.defaultBlockState().setValue(CreakingHeartBlock.STATE, CreakingHeartState.DORMANT).setValue(CreakingHeartBlock.NATURAL, true))};
        } else if (d instanceof PaleMossDecorator) {
            if ((float) f(d, "groundProbability") > 0.0f) throw new ProviderTable.Unsupported("treedecorator:pale_moss ground patch");
            w = new int[]{11, fb(d, "leavesProbability"), fb(d, "trunkProbability"), fb(d, "groundProbability"),
                    id(Blocks.PALE_HANGING_MOSS.defaultBlockState().setValue(HangingMossBlock.TIP, false)),
                    id(Blocks.PALE_HANGING_MOSS.defaultBlockState().setValue(HangingMossBlock.TIP, true))};
        } else {
            throw new ProviderTable.Unsupported("treedecorator:" + d.getClass().getSimpleName());
        }
        return c.pt.appendWords(w);
    }

    // ------------------------------------------------------------------------------------------ other features

    private static int[] encodeFallen(FeatureCompiler c, FallenTreeFeature ft) throws ReflectiveOperationException {
        int g = global(c);
        int sturdy = c.setOf(s -> s.isFaceSturdy(EmptyBlockGetter.INSTANCE, BlockPos.ZERO, Direction.UP));
        List<TreeDecorator> stump = ft.stumpDecorators(), log = ft.logDecorators();
        int[] w = new int[7 + stump.size() + log.size()];
        w[0] = FT_FALLEN;
        w[1] = g;
        w[2] = c.stateProvider(ft.trunkProvider().value());
        w[3] = c.pt.intProvider(ft.logLength());
        w[4] = sturdy;
        w[5] = stump.size();
        w[6] = log.size();
        for (int i = 0; i < stump.size(); i++) w[7 + i] = encodeDecorator(c, stump.get(i));
        for (int i = 0; i < log.size(); i++) w[7 + stump.size() + i] = encodeDecorator(c, log.get(i));
        return w;
    }

    /** All block states a (simple or weighted) provider can return, or null for other provider types. */
    private static List<BlockState> statesOf(BlockStateProvider p) {
        if (p instanceof SimpleStateProvider s) return List.of(s.state());
        if (p instanceof WeightedStateProvider w) {
            List<BlockState> r = new ArrayList<>();
            for (Weighted<BlockState> e : w.weightedList().unwrap()) r.add(e.value());
            return r;
        }
        return null;
    }

    private static int[] encodeRootSystem(FeatureCompiler c, RootSystemFeature r) {
        List<BlockState> hanging = statesOf(r.hangingRootStateProvider().value());
        if (hanging == null) throw new ProviderTable.Unsupported("root_system:hanging_root provider");
        for (BlockState s : hanging)
            if (!(s.getBlock() instanceof HangingRootsBlock)) throw new ProviderTable.Unsupported("root_system:hanging_root block");
        HolderSet<Block> replaceable = r.rootReplaceable();
        int[] w = new int[21];
        w[0] = FT_ROOTSYSTEM;
        w[1] = c.placedRef(r.treeFeature());
        w[2] = r.requiredVerticalSpaceForTree();
        w[3] = r.levelTestDistance();
        w[4] = r.maxLevelDeviation();
        w[5] = r.rootRadius();
        w[6] = c.setOf(s -> s.is(replaceable));
        w[7] = c.stateProvider(r.rootStateProvider().value());
        w[8] = r.rootPlacementAttempts();
        w[9] = r.rootColumnMaxHeight();
        w[10] = r.hangingRootRadius();
        w[11] = r.hangingRootsVerticalSpan();
        w[12] = c.stateProvider(r.hangingRootStateProvider().value());
        w[13] = r.hangingRootPlacementAttempts();
        w[14] = r.allowedVerticalWaterForTree();
        w[15] = c.blockPredicate(r.allowedTreePosition());
        w[16] = global(c);
        w[17] = c.setOf(BlockState::isSolid);
        w[18] = c.setOf(s -> s.getFluidState().is(FluidTags.LAVA));
        w[19] = c.setOf(s -> s.getBlock() instanceof HangingRootsBlock);
        w[20] = c.setOf(s -> s.isFaceSturdy(EmptyBlockGetter.INSTANCE, BlockPos.ZERO, Direction.DOWN));
        return w;
    }

    private static int[] encodeFungus(FeatureCompiler c, HugeFungusFeature h) {
        if (h.planted()) throw new ProviderTable.Unsupported("huge_fungus:planted");
        Block base = h.validBaseState().getBlock();
        Block hatBlock = h.hatState().getBlock();
        BlockPredicate rep = h.replaceableBlocks();
        int[] w = new int[14];
        w[0] = FT_FUNGUS;
        w[1] = c.setOf(s -> s.is(base));
        w[2] = id(h.stemState());
        w[3] = id(h.hatState());
        w[4] = id(h.decorState());
        w[5] = c.blockPredicate(rep);
        w[6] = 0;
        w[7] = h.hatState().is(Blocks.NETHER_WART_BLOCK) ? 1 : 0;
        w[8] = c.setOf(BlockState::canBeReplaced);
        for (int age = 23; age <= 25; age++)
            w[9 + age - 23] = id(Blocks.WEEPING_VINES.defaultBlockState().setValue(net.minecraft.world.level.block.GrowingPlantHeadBlock.AGE, age));
        w[12] = id(Blocks.WEEPING_VINES_PLANT.defaultBlockState());
        w[13] = c.setOf(s -> s.is(hatBlock));
        return w;
    }
}
