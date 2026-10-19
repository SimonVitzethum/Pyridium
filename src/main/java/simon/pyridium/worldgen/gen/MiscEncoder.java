package simon.pyridium.worldgen.gen;

import it.unimi.dsi.fastutil.ints.IntArrayList;
import java.util.List;
import net.minecraft.core.HolderSet;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.LiquidBlock;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.levelgen.feature.BlockBlobFeature;
import net.minecraft.world.level.levelgen.feature.BlueIceFeature;
import net.minecraft.world.level.levelgen.feature.DiskFeature;
import net.minecraft.world.level.levelgen.feature.IcebergFeature;
import net.minecraft.world.level.levelgen.feature.GeodeFeature;
import net.minecraft.world.level.levelgen.feature.LakeFeature;
import net.minecraft.world.level.levelgen.feature.LargeDripstoneFeature;
import net.minecraft.world.level.levelgen.feature.SpeleothemClusterFeature;
import net.minecraft.world.level.levelgen.feature.SpeleothemFeature;
import net.minecraft.util.valueproviders.ClampedNormalFloat;
import net.minecraft.util.valueproviders.FloatProvider;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.block.state.properties.SpeleothemThickness;
import net.minecraft.world.level.levelgen.feature.MonsterRoomFeature;
import net.minecraft.world.level.levelgen.feature.SpikeFeature;
import net.minecraft.world.level.levelgen.feature.SpringFeature;
import net.minecraft.world.level.levelgen.feature.UnderwaterMagmaFeature;
import net.minecraft.world.level.material.Fluids;
import net.minecraft.core.Direction;
import net.minecraft.world.level.block.HorizontalDirectionalBlock;
import net.minecraft.world.phys.shapes.Shapes;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Feature family Misc (disks, lakes, springs, ice, geodes, dripstone, fossils, mushrooms, corals): record word 0 is the feature type id in 0x300..0x3ff;
 * device side wgf_fam_misc.cuh (+ wgf_misc_*.cuh). Records are plain int tables (see the header comments of the device files for the layouts).
 * Block ids that Vanilla hard-codes inside a Feature class (e.g. cobblestone in the monster room) are passed through the record as well.
 */
public final class MiscEncoder {
    static final int FT_DISK = 0x300, FT_SPRING = 0x301, FT_LAKE = 0x302, FT_BLOCKBLOB = 0x303, FT_SPIKE = 0x304, FT_ICEBERG = 0x305, FT_BLUEICE = 0x306,
            FT_MAGMA = 0x307, FT_GEODE = 0x308, FT_SPELEOTHEM = 0x309, FT_SPELEOCLUSTER = 0x30a, FT_LARGEDRIP = 0x30b, FT_MONSTERROOM = 0x30e, FT_CORALTREE = 0x30f, FT_CORALCLAW = 0x310, FT_HUGEBROWN = 0x311, FT_HUGERED = 0x312,
            FT_SCATTERED_ORE = 0x315, FT_REPLACE_BLOBS = 0x316, FT_DELTA = 0x317, FT_STEPPED_COLUMN = 0x318, FT_FILL_LAYER = 0x319, FT_END_ISLAND = 0x31a, FT_VOID_PLATFORM = 0x31b, FT_END_PLATFORM = 0x31c, FT_CHORUS = 0x314, FT_END_SPIKE = 0x31d, FT_FUNGUS = 0x313;

    private final FeatureCompiler c;
    private final MiscTemplates tpl;
    private int biomeTable = -1;

    private MiscEncoder(FeatureCompiler c) {
        this.c = c;
        this.tpl = new MiscTemplates(c);
    }

    /** Binds the server whose StructureTemplateManager supplies template NBT (FossilFeature, TemplateFeature); call before the FeatureCompiler is built. */
    public static void bindServer(net.minecraft.server.MinecraftServer server) {
        MiscTemplates.bind(server);
    }

    static void register(FeatureCompiler c) {
        MiscEncoder e = new MiscEncoder(c);
        c.addEncoder((comp, feature) -> e.encode(feature));
    }

    private int[] encode(Object f) {
        if (f instanceof DiskFeature d) return disk(d);
        if (f instanceof SpringFeature s) return spring(s);
        if (f instanceof BlockBlobFeature b) return blockBlob(b);
        if (f instanceof SpikeFeature s) return spike(s);
        if (f instanceof BlueIceFeature) return blueIce();
        if (f instanceof UnderwaterMagmaFeature m) return magma(m);
        if (f instanceof IcebergFeature i) return iceberg(i);
        if (f instanceof MonsterRoomFeature) return monsterRoom();
        if (f instanceof LakeFeature l) return lake(l);
        if (f instanceof SpeleothemFeature sp) return speleothem(sp);
        if (f instanceof SpeleothemClusterFeature sc) return speleoCluster(sc);
        if (f instanceof LargeDripstoneFeature ld) return largeDripstone(ld);
        if (f instanceof GeodeFeature g) return geode(g);
        if (f instanceof net.minecraft.world.level.levelgen.feature.FossilFeature fo) return tpl.fossil(fo);
        if (f instanceof net.minecraft.world.level.levelgen.feature.TemplateFeature tf) return tpl.templateFeature(tf);
        if (f instanceof net.minecraft.world.level.levelgen.feature.ScatteredOreFeature o) return scatteredOre(o);
        if (f instanceof net.minecraft.world.level.levelgen.feature.ReplaceBlobsFeature r)
            return new int[]{FT_REPLACE_BLOBS, blockSet(r.targetState().getBlock()), id(r.replaceState()), c.pt.intProvider(r.radius())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.DeltaFeature d) return delta(d);
        if (f instanceof net.minecraft.world.level.levelgen.feature.SteppedColumnClusterFeature s) return steppedColumn(s);
        if (f instanceof net.minecraft.world.level.levelgen.feature.ChorusPlantFeature) return chorus();
        if (f instanceof net.minecraft.world.level.levelgen.feature.HugeFungusFeature hf) return hugeFungus(hf);
        if (f instanceof net.minecraft.world.level.levelgen.feature.EndSpikeFeature es) return endSpike(es);
        if (f instanceof net.minecraft.world.level.levelgen.feature.EndIslandFeature)
            return new int[]{FT_END_ISLAND, id(Blocks.END_STONE.defaultBlockState())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.VoidStartPlatformFeature)
            return new int[]{FT_VOID_PLATFORM, id(Blocks.COBBLESTONE.defaultBlockState()), id(Blocks.STONE.defaultBlockState())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.EndPlatformFeature)
            return new int[]{FT_END_PLATFORM, blockSet(Blocks.OBSIDIAN), blockSet(Blocks.AIR), id(Blocks.OBSIDIAN.defaultBlockState()), id(Blocks.AIR.defaultBlockState())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.FillLayerFeature fl) return new int[]{FT_FILL_LAYER, fl.height(), id(fl.state())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.CoralTreeFeature t) return new int[]{FT_CORALTREE, c.placedRef(t.feature())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.CoralClawFeature t) return new int[]{FT_CORALCLAW, c.placedRef(t.feature())};
        if (f instanceof net.minecraft.world.level.levelgen.feature.HugeBrownMushroomFeature m)
            return hugeMushroom(false, m.capProvider(), m.stemProvider(), m.foliageRadius(), m.canPlaceOn());
        if (f instanceof net.minecraft.world.level.levelgen.feature.HugeRedMushroomFeature m)
            return hugeMushroom(true, m.capProvider(), m.stemProvider(), m.foliageRadius(), m.canPlaceOn());
        return null;
    }

    // ------------------------------------------------------------------ helpers
    static int id(BlockState s) {
        return Block.BLOCK_STATE_REGISTRY.getId(s);
    }

    private int blockSet(Block b) {
        return c.setOf(s -> s.is(b));
    }

    // ------------------------------------------------------------------ ground features
    private int[] disk(DiskFeature d) {
        return new int[]{FT_DISK, c.stateProvider(d.stateProvider().value()), c.blockPredicate(d.target()), c.pt.intProvider(d.radius()), d.halfHeight()};
    }

    private int[] spring(SpringFeature s) {
        HolderSet<Block> valid = s.validBlocks();
        return new int[]{FT_SPRING, id(s.state().createLegacyBlock()), s.requiresBlockBelow() ? 1 : 0, s.rockCount(), s.holeCount(), c.setOf(st -> st.is(valid))};
    }

    private int[] blockBlob(BlockBlobFeature b) {
        return new int[]{FT_BLOCKBLOB, id(b.state()), c.blockPredicate(b.canPlaceOn())};
    }

    private int[] spike(SpikeFeature s) {
        return new int[]{FT_SPIKE, id(s.state()), c.blockPredicate(s.canPlaceOn()), c.blockPredicate(s.canReplace())};
    }

    private int[] blueIce() {
        return new int[]{FT_BLUEICE, blockSet(Blocks.WATER), blockSet(Blocks.PACKED_ICE), blockSet(Blocks.ICE), id(Blocks.BLUE_ICE.defaultBlockState())};
    }

    private int[] magma(UnderwaterMagmaFeature m) {
        int[] w = new int[12];
        w[0] = FT_MAGMA;
        w[1] = m.floorSearchRange();
        w[2] = m.placementRadiusAroundFloor();
        w[3] = Float.floatToRawIntBits(m.placementProbabilityPerValidPosition());
        w[4] = blockSet(Blocks.WATER);
        w[5] = id(Blocks.MAGMA_BLOCK.defaultBlockState());
        for (Direction d : Direction.values()) {
            final Direction dir = d;
            // UnderwaterMagmaFeature.isVisibleFromOutside: face occlusion shape is empty or not a full block
            w[6 + d.ordinal()] = c.setOf(s -> {
                var shape = s.getFaceOcclusionShape(dir);
                return shape == Shapes.empty() || !Block.isShapeFullBlock(shape);
            });
        }
        return w;
    }

    private int[] iceberg(IcebergFeature i) {
        return new int[]{FT_ICEBERG, id(i.state()), blockSet(Blocks.SNOW_BLOCK), blockSet(Blocks.ICE), blockSet(Blocks.WATER), blockSet(Blocks.PACKED_ICE),
                blockSet(Blocks.BLUE_ICE), blockSet(Blocks.SNOW), id(Blocks.AIR.defaultBlockState()), id(Blocks.WATER.defaultBlockState()),
                id(Blocks.SNOW_BLOCK.defaultBlockState())};
    }

    private int[] monsterRoom() {
        int[] w = new int[16];
        w[0] = FT_MONSTERROOM;
        w[1] = c.setOf(BlockState::isSolid);
        w[2] = c.setOf(s -> s.is(BlockTags.FEATURES_CANNOT_REPLACE));
        w[3] = blockSet(Blocks.CHEST);
        w[4] = blockSet(Blocks.SPAWNER);
        w[5] = id(Blocks.CAVE_AIR.defaultBlockState());
        w[6] = id(Blocks.MOSSY_COBBLESTONE.defaultBlockState());
        w[7] = id(Blocks.COBBLESTONE.defaultBlockState());
        BlockState chest = Blocks.CHEST.defaultBlockState();
        w[8] = id(chest);
        w[9] = id(Blocks.SPAWNER.defaultBlockState());
        w[10] = c.setOf(BlockState::isSolidRender);
        Direction[] horiz = {Direction.NORTH, Direction.EAST, Direction.SOUTH, Direction.WEST};
        for (int k = 0; k < 4; k++) w[11 + k] = id(chest.setValue(HorizontalDirectionalBlock.FACING, horiz[k]));
        Direction def = chest.getValue(HorizontalDirectionalBlock.FACING);
        for (int k = 0; k < 4; k++) if (horiz[k] == def) w[15] = k;
        return w;
    }

    // ------------------------------------------------------------------ nether style features
    private int[] scatteredOre(net.minecraft.world.level.levelgen.feature.ScatteredOreFeature of) {
        var targets = of.targetStates();
        int[] w = new int[4 + targets.size() * 2];
        w[0] = FT_SCATTERED_ORE;
        w[1] = of.size();
        w[2] = Float.floatToRawIntBits(of.discardChanceOnAirExposure());
        w[3] = targets.size();
        for (int i = 0; i < targets.size(); i++) {
            w[4 + i * 2] = c.ruleTest(targets.get(i).target());
            w[5 + i * 2] = id(targets.get(i).state());
        }
        return w;
    }

    private int[] delta(net.minecraft.world.level.levelgen.feature.DeltaFeature d) {
        try {
            @SuppressWarnings("unchecked")
            List<Block> cannot = (List<Block>) staticField(net.minecraft.world.level.levelgen.feature.DeltaFeature.class, "CANNOT_REPLACE");
            Block contents = d.contents().getBlock();
            return new int[]{FT_DELTA, blockSet(contents), id(d.contents()), id(d.rim()), c.pt.intProvider(d.size()), c.pt.intProvider(d.rimSize()),
                    c.setOf(s -> cannot.contains(s.getBlock()))};
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("delta feature: " + e);
        }
    }

    private int[] steppedColumn(net.minecraft.world.level.levelgen.feature.SteppedColumnClusterFeature s) {
        HolderSet<Block> cannot = s.cannotPlaceOn();
        return new int[]{FT_STEPPED_COLUMN, c.stateProvider(s.block().value()), c.blockPredicate(s.continueThrough()), c.blockPredicate(s.canReplace()),
                c.setOf(st -> st.is(cannot)), c.pt.intProvider(s.clusterReach()), c.pt.intProvider(s.columnCount()), c.pt.intProvider(s.columnReach()),
                c.pt.intProvider(s.height())};
    }

    private int[] endSpike(net.minecraft.world.level.levelgen.feature.EndSpikeFeature e) {
        var spikes = e.spikes();
        int[] w = new int[22 + spikes.size() * 5];
        w[0] = FT_END_SPIKE;
        w[1] = id(Blocks.OBSIDIAN.defaultBlockState());
        w[2] = id(Blocks.AIR.defaultBlockState());
        w[3] = id(Blocks.BEDROCK.defaultBlockState());
        w[4] = id(Blocks.FIRE.defaultBlockState());
        BlockState bars = Blocks.IRON_BARS.defaultBlockState();
        var B = net.minecraft.world.level.block.IronBarsBlock.class;
        for (int m = 0; m < 16; m++)
            w[5 + m] = id(bars.setValue(net.minecraft.world.level.block.IronBarsBlock.NORTH, (m & 1) != 0).setValue(net.minecraft.world.level.block.IronBarsBlock.SOUTH, (m & 2) != 0)
                    .setValue(net.minecraft.world.level.block.IronBarsBlock.WEST, (m & 4) != 0).setValue(net.minecraft.world.level.block.IronBarsBlock.EAST, (m & 8) != 0));
        w[21] = spikes.size();
        for (int i = 0; i < spikes.size(); i++) {
            var s = spikes.get(i);
            w[22 + i * 5] = s.getCenterX();
            w[23 + i * 5] = s.getCenterZ();
            w[24 + i * 5] = s.getRadius();
            w[25 + i * 5] = s.getHeight();
            w[26 + i * 5] = s.isGuarded() ? 1 : 0;
        }
        return w;
    }

    private int[] hugeFungus(net.minecraft.world.level.levelgen.feature.HugeFungusFeature f) {
        if (f.planted()) throw new ProviderTable.Unsupported("huge fungus planted (bonemeal variant, destroyBlock side effects)");
        int genDepth;
        try {
            var ctx = (net.minecraft.world.level.levelgen.WorldGenerationContext) ExactPlan.fieldIn(c.pt, "ctx");
            genDepth = ctx.getGenDepth();
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("huge fungus gen depth: " + e);
        }
        int[] w = new int[15];
        w[0] = FT_FUNGUS;
        Block base = f.validBaseState().getBlock();
        w[1] = blockSet(base);
        w[2] = id(f.stemState());
        w[3] = id(f.hatState());
        w[4] = id(f.decorState());
        w[5] = c.blockPredicate(f.replaceableBlocks());
        w[6] = c.setOf(BlockState::canBeReplaced);
        w[7] = blockSet(f.hatState().getBlock());
        w[8] = f.hatState().is(Blocks.NETHER_WART_BLOCK) ? 1 : 0;
        w[9] = genDepth;
        w[10] = id(Blocks.AIR.defaultBlockState());
        w[11] = id(Blocks.WEEPING_VINES_PLANT.defaultBlockState());
        for (int a = 0; a < 3; a++) w[12 + a] = id(Blocks.WEEPING_VINES.defaultBlockState().setValue(net.minecraft.world.level.block.GrowingPlantHeadBlock.AGE, 23 + a));
        return w;
    }

    private int[] chorus() {
        int[] w = new int[69];
        w[0] = FT_CHORUS;
        w[1] = c.setOf(s -> s.is(BlockTags.SUPPORTS_CHORUS_PLANT));
        w[2] = blockSet(Blocks.CHORUS_PLANT);
        w[3] = blockSet(Blocks.CHORUS_FLOWER);
        w[4] = id(Blocks.CHORUS_FLOWER.defaultBlockState().setValue(net.minecraft.world.level.block.ChorusFlowerBlock.AGE, 5));
        BlockState p = Blocks.CHORUS_PLANT.defaultBlockState();
        var P = net.minecraft.world.level.block.ChorusPlantBlock.class;
        for (int m = 0; m < 64; m++)
            w[5 + m] = id(p.trySetValue(net.minecraft.world.level.block.PipeBlock.DOWN, (m & 1) != 0).trySetValue(net.minecraft.world.level.block.PipeBlock.UP, (m & 2) != 0)
                    .trySetValue(net.minecraft.world.level.block.PipeBlock.NORTH, (m & 4) != 0).trySetValue(net.minecraft.world.level.block.PipeBlock.EAST, (m & 8) != 0)
                    .trySetValue(net.minecraft.world.level.block.PipeBlock.SOUTH, (m & 16) != 0).trySetValue(net.minecraft.world.level.block.PipeBlock.WEST, (m & 32) != 0));
        return w;
    }

    // ------------------------------------------------------------------ corals, huge mushrooms
    private int[] hugeMushroom(boolean red, net.minecraft.core.Holder<net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider> cap,
                               net.minecraft.core.Holder<net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider> stem, int radius,
                               net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate canPlaceOn) {
        if (!(cap.value() instanceof net.minecraft.world.level.levelgen.feature.stateproviders.SimpleStateProvider sp))
            throw new ProviderTable.Unsupported("huge mushroom cap provider " + cap.value().getClass().getSimpleName());
        BlockState s = sp.state();
        var W = net.minecraft.world.level.block.HugeMushroomBlock.WEST;
        var E = net.minecraft.world.level.block.HugeMushroomBlock.EAST;
        var N = net.minecraft.world.level.block.HugeMushroomBlock.NORTH;
        var S = net.minecraft.world.level.block.HugeMushroomBlock.SOUTH;
        var U = net.minecraft.world.level.block.HugeMushroomBlock.UP;
        int n = red ? 32 : 16;
        int[] w = new int[6 + n];
        w[0] = red ? FT_HUGERED : FT_HUGEBROWN;
        w[1] = c.stateProvider(stem.value());
        w[2] = radius;
        w[3] = c.blockPredicate(canPlaceOn);
        w[4] = c.setOf(st -> st.is(BlockTags.REPLACEABLE_BY_MUSHROOMS));
        w[5] = c.setOf(st -> st.is(BlockTags.LEAVES));
        for (int i = 0; i < n; i++) {
            BlockState v = s;
            boolean has = s.hasProperty(W) && s.hasProperty(E) && s.hasProperty(N) && s.hasProperty(S) && (!red || s.hasProperty(U));
            if (has) {
                if (red) v = s.setValue(U, (i & 1) != 0).setValue(W, (i & 2) != 0).setValue(E, (i & 4) != 0).setValue(N, (i & 8) != 0).setValue(S, (i & 16) != 0);
                else v = s.setValue(W, (i & 1) != 0).setValue(E, (i & 2) != 0).setValue(N, (i & 4) != 0).setValue(S, (i & 8) != 0);
            }
            w[6 + i] = id(v);
        }
        return w;
    }

    // ------------------------------------------------------------------ dripstone / speleothem
    private int emptyOrWaterSet() {
        return c.setOf(s -> s.isAir() || s.is(Blocks.WATER));
    }

    /** [dir(0 down, 1 up)][thickness TIP_MERGE,TIP,FRUSTUM,MIDDLE,BASE][waterlogged] -> state id (20 words). */
    private int pointedTable(Block pointed) {
        int[] t = new int[20];
        SpeleothemThickness[] th = {SpeleothemThickness.TIP_MERGE, SpeleothemThickness.TIP, SpeleothemThickness.FRUSTUM, SpeleothemThickness.MIDDLE,
                SpeleothemThickness.BASE};
        Direction[] dirs = {Direction.DOWN, Direction.UP};
        for (int d = 0; d < 2; d++)
            for (int k = 0; k < 5; k++)
                for (int wl = 0; wl < 2; wl++) {
                    BlockState st = pointed.defaultBlockState().setValue(BlockStateProperties.VERTICAL_DIRECTION, dirs[d])
                            .setValue(BlockStateProperties.SPELEOTHEM_THICKNESS, th[k]).setValue(BlockStateProperties.WATERLOGGED, wl == 1);
                    t[d * 10 + k * 2 + wl] = id(st);
                }
        return c.pt.appendWords(t);
    }

    /** [0, pvNode] or [1, mean, deviation, min, max] (ClampedNormalFloat); returns the word offset. */
    private int floatProv(FloatProvider p) {
        if (p instanceof ClampedNormalFloat n)
            return c.pt.appendWords(new int[]{1, Float.floatToRawIntBits(n.mean()), Float.floatToRawIntBits(n.deviation()), Float.floatToRawIntBits(n.min()),
                    Float.floatToRawIntBits(n.max())});
        return c.pt.appendWords(new int[]{0, c.pt.floatProvider(p)});
    }

    private int[] speleothem(SpeleothemFeature f) {
        Block base = f.baseBlock().getBlock();
        HolderSet<Block> rep = f.replaceableBlocks();
        return new int[]{FT_SPELEOTHEM, id(base.defaultBlockState()), c.setOf(s -> s.is(rep)), c.setOf(s -> s.is(base) || s.is(rep)),
                c.setOf(s -> s.getFluidState().is(FluidTags.WATER)), pointedTable(f.pointedBlock().getBlock()),
                Float.floatToRawIntBits(f.chanceOfTallerGeneration()), Float.floatToRawIntBits(f.chanceOfDirectionalSpread()),
                Float.floatToRawIntBits(f.chanceOfSpreadRadius2()), Float.floatToRawIntBits(f.chanceOfSpreadRadius3()), emptyOrWaterSet()};
    }

    private int[] speleoCluster(SpeleothemClusterFeature f) {
        Block base = f.baseBlock().getBlock();
        Block pointed = f.pointedBlock().getBlock();
        HolderSet<Block> rep = f.replaceableBlocks();
        int[] w = new int[27];
        w[0] = FT_SPELEOCLUSTER;
        w[1] = id(base.defaultBlockState());
        w[2] = c.setOf(s -> s.is(rep));
        w[3] = c.setOf(s -> s.is(base) || s.is(rep));
        w[4] = c.setOf(s -> s.getFluidState().is(FluidTags.WATER));
        w[5] = pointedTable(pointed);
        w[6] = f.floorToCeilingSearchRange();
        w[7] = c.pt.intProvider(f.height());
        w[8] = c.pt.intProvider(f.radius());
        w[9] = f.maxStalagmiteStalactiteHeightDiff();
        w[10] = f.heightDeviation();
        w[11] = c.pt.intProvider(f.speleothemBlockLayerThickness());
        w[12] = floatProv(f.density());
        w[13] = floatProv(f.wetness());
        w[14] = Float.floatToRawIntBits(f.chanceOfSpeleothemAtMaxDistanceFromCenter());
        w[15] = f.maxDistanceFromEdgeAffectingChanceOfSpeleothem();
        w[16] = f.maxDistanceFromCenterAffectingHeightBias();
        w[17] = emptyOrWaterSet();
        w[18] = c.setOf(s -> !s.isAir() && !s.is(Blocks.WATER));
        w[19] = c.setOf(s -> s.is(BlockTags.BASE_STONE_OVERWORLD));
        w[20] = c.setOf(s -> s.is(BlockTags.BASE_STONE_OVERWORLD) || s.getFluidState().is(FluidTags.WATER));
        w[21] = blockSet(Blocks.LAVA);
        w[22] = blockSet(Blocks.WATER);
        w[23] = blockSet(base);
        w[24] = blockSet(pointed);
        w[25] = c.setOf(s -> s.getFluidState().is(FluidTags.WATER));
        w[26] = id(Blocks.WATER.defaultBlockState());
        return w;
    }

    private int[] largeDripstone(LargeDripstoneFeature f) {
        HolderSet<Block> rep = f.replaceableBlocks();
        int[] w = new int[19];
        w[0] = FT_LARGEDRIP;
        w[1] = c.setOf(s -> s.is(rep));
        w[2] = c.setOf(s -> s.is(Blocks.DRIPSTONE_BLOCK) || s.is(rep) || s.is(Blocks.LAVA));
        w[3] = f.floorToCeilingSearchRange();
        w[4] = c.pt.intProvider(f.columnRadius());
        w[5] = f.columnRadius().minInclusive();
        w[6] = f.columnRadius().maxInclusive();
        w[7] = floatProv(f.heightScale());
        w[8] = Float.floatToRawIntBits(f.maxColumnRadiusToCaveHeightRatio());
        w[9] = floatProv(f.stalactiteBluntness());
        w[10] = floatProv(f.stalagmiteBluntness());
        w[11] = floatProv(f.windSpeed());
        w[12] = f.minRadiusForWind();
        w[13] = Float.floatToRawIntBits(f.minBluntnessForWind());
        w[14] = emptyOrWaterSet();
        w[15] = c.setOf(s -> s.isAir() || s.is(Blocks.WATER) || s.is(Blocks.LAVA));
        w[16] = id(Blocks.DRIPSTONE_BLOCK.defaultBlockState());
        w[17] = blockSet(Blocks.LAVA);
        w[18] = c.setOf(s -> s.is(BlockTags.BASE_STONE_OVERWORLD));
        return w;
    }

    // ------------------------------------------------------------------ geode
    private static void dbl(IntArrayList l, double d) {
        long b = Double.doubleToRawLongBits(d);
        l.add((int) b);
        l.add((int) (b >>> 32));
    }

    private int[] geode(GeodeFeature g) {
        var bs = g.blockSettings();
        var ls = g.layerSettings();
        var cs = g.crackSettings();
        int span = g.maxGenOffset() - g.minGenOffset() + 1;
        if (span > 36 || span < 1) throw new ProviderTable.Unsupported("geode gen offset span " + span);
        IntArrayList w = new IntArrayList();
        w.add(FT_GEODE);
        w.add(c.stateProvider(bs.fillingProvider().value()));
        w.add(c.stateProvider(bs.innerLayerProvider().value()));
        w.add(c.stateProvider(bs.alternateInnerLayerProvider().value()));
        w.add(c.stateProvider(bs.middleLayerProvider().value()));
        w.add(c.stateProvider(bs.outerLayerProvider().value()));
        List<BlockState> placements = bs.innerPlacements();
        w.add(placements.size());
        int[] pt = new int[placements.size() * 12];
        for (int p = 0; p < placements.size(); p++)
            for (int d = 0; d < 6; d++)
                for (int wl = 0; wl < 2; wl++) {
                    BlockState s = placements.get(p);
                    if (s.hasProperty(BlockStateProperties.FACING)) s = s.setValue(BlockStateProperties.FACING, Direction.values()[d]);
                    if (s.hasProperty(BlockStateProperties.WATERLOGGED)) s = s.setValue(BlockStateProperties.WATERLOGGED, wl == 1);
                    pt[p * 12 + d * 2 + wl] = id(s);
                }
        w.add(c.pt.appendWords(pt));
        HolderSet<Block> cannot = bs.cannotReplace();
        HolderSet<Block> invalid = bs.invalidBlocks();
        w.add(c.setOf(s -> s.is(cannot)));
        w.add(c.setOf(s -> s.is(invalid)));
        dbl(w, ls.filling);
        dbl(w, ls.innerLayer);
        dbl(w, ls.middleLayer);
        dbl(w, ls.outerLayer);
        dbl(w, cs.baseCrackSize);
        dbl(w, cs.generateCrackChance);
        w.add(cs.crackPointOffset);
        dbl(w, g.usePotentialPlacementsChance());
        dbl(w, g.useAlternateLayer0Chance());
        w.add(g.placementsRequireLayer0Alternate() ? 1 : 0);
        w.add(c.pt.intProvider(g.outerWallDistance()));
        w.add(g.outerWallDistance().maxInclusive());
        w.add(c.pt.intProvider(g.distributionPoints()));
        w.add(c.pt.intProvider(g.pointOffset()));
        w.add(g.minGenOffset());
        w.add(g.maxGenOffset());
        dbl(w, g.noiseMultiplier());
        w.add(g.invalidBlocksThreshold());
        try {
            Object nn = staticField(GeodeFeature.class, "NOISE_PARAMETERS");
            List<?> octaves = (List<?>) ExactPlan.fieldIn(nn, "octaves");
            double norm = (double) ExactPlan.fieldIn(nn, "normalizationFactor");
            if (octaves.size() > 2) throw new ProviderTable.Unsupported("geode noise octaves");
            w.add(octaves.size());
            for (Object o : octaves) {
                int idx = (int) ExactPlan.fieldIn(o, "octaveIndex");
                double fr = (double) ExactPlan.fieldIn(o, "frequency");
                double amp = (double) ExactPlan.fieldIn(o, "amplitude");
                dbl(w, fr);
                dbl(w, fr * 1.0181268882175227);
                w.add(Float.floatToRawIntBits((float) (norm * amp)));
                w.add(("octave_" + idx).hashCode());
            }
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("geode noise: " + e);
        }
        // BuddingAmethystBlock.canClusterGrowAtState: air or full water; isSource of the neighbour fluid; air state
        w.add(c.setOf(s -> s.isAir() || s.is(Blocks.WATER) && s.getFluidState().isFull()));
        w.add(c.setOf(s -> s.getFluidState().isSource()));
        w.add(id(Blocks.AIR.defaultBlockState()));
        return w.toIntArray();
    }

    // ------------------------------------------------------------------ lake (needs Biome.shouldFreeze temperature data)
    private int[] lake(LakeFeature l) {
        int[] w = new int[13];
        w[0] = FT_LAKE;
        w[1] = c.stateProvider(l.fluid().value());
        w[2] = c.stateProvider(l.barrier().value());
        w[3] = c.blockPredicate(l.canPlaceFeature());
        w[4] = c.blockPredicate(l.canReplaceWithAirOrFluid());
        w[5] = c.blockPredicate(l.canReplaceWithBarrier());
        w[6] = c.setOf(BlockState::isSolid);
        w[7] = c.setOf(BlockState::liquid);
        w[8] = c.setOf(s -> s.getFluidState().is(FluidTags.WATER));
        w[9] = id(Blocks.CAVE_AIR.defaultBlockState());
        w[10] = id(Blocks.ICE.defaultBlockState());
        w[11] = biomeTable();
        w[12] = c.setOf(s -> s.getFluidState().is(Fluids.WATER) && s.getBlock() instanceof LiquidBlock);
        return w;
    }

    /** Biome temperature table, see wgf_misc_biome.cuh. */
    int biomeTable() {
        if (biomeTable >= 0) return biomeTable;
        try {
            List<net.minecraft.core.Holder<Biome>> biomes = c.biomes;
            int n = biomes.size();
            IntArrayList noise = new IntArrayList();
            Object temp = staticField(Biome.class, "TEMPERATURE_NOISE");
            Object info = staticField(Biome.class, "BIOME_INFO_NOISE");
            Object frozen = staticField(Biome.class, "FROZEN_TEMPERATURE_NOISE");
            addPerms(noise, temp);
            addPerms(noise, info);
            Object[] layers = (Object[]) ExactPlan.fieldIn(frozen, "layers");
            if (layers.length != 3) throw new ProviderTable.Unsupported("frozen temperature noise layout");
            for (Object layer : layers) {
                Object nz = recordField(layer, "noise");
                addPerms(noise, nz);
                long fb = Double.doubleToRawLongBits((double) recordField(layer, "frequency"));
                noise.add((int) fb);
                noise.add((int) (fb >>> 32));
                noise.add(Float.floatToRawIntBits((float) recordField(layer, "amplitude")));
            }
            int noiseOff = c.pt.appendWords(noise.toIntArray());
            int[] t = new int[2 + 2 * n];
            t[0] = n;
            t[1] = noiseOff;
            for (int b = 0; b < n; b++) {
                Biome bi = biomes.get(b).value();
                Object cs = ExactPlan.fieldIn(bi, "climateSettings");
                Object mod = ExactPlan.fieldIn(cs, "temperatureModifier");
                String mn = ((Enum<?>) mod).name();
                int kind = switch (mn) {
                    case "NONE" -> 0;
                    case "FROZEN" -> 1;
                    default -> throw new ProviderTable.Unsupported("temperature modifier " + mn);
                };
                t[2 + b * 2] = Float.floatToRawIntBits(bi.getBaseTemperature());
                t[3 + b * 2] = kind;
            }
            biomeTable = c.pt.appendWords(t);
            return biomeTable;
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("biome temperature table: " + e);
        }
    }

    private static Object staticField(Class<?> cl, String name) throws ReflectiveOperationException {
        java.lang.reflect.Field f = cl.getDeclaredField(name);
        f.setAccessible(true);
        return f.get(null);
    }

    private static Object recordField(Object o, String name) throws ReflectiveOperationException {
        return ExactPlan.fieldIn(o, name);
    }

    private static void addPerms(IntArrayList out, Object simplex) throws ReflectiveOperationException {
        if (!simplex.getClass().getSimpleName().equals("SimplexNoise")) throw new ProviderTable.Unsupported("temperature noise " + simplex.getClass());
        byte[] perms = (byte[]) ExactPlan.fieldIn(simplex, "perms");
        double ox = (double) ExactPlan.fieldIn(simplex, "offsetX"), oy = (double) ExactPlan.fieldIn(simplex, "offsetY");
        if (ox != 0.0 || oy != 0.0) throw new ProviderTable.Unsupported("simplex noise offset");
        for (byte b : perms) out.add(b & 0xFF);
    }
}
