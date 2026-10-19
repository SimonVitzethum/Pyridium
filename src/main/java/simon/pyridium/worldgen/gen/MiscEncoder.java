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
final class MiscEncoder {
    static final int FT_DISK = 0x300, FT_SPRING = 0x301, FT_LAKE = 0x302, FT_BLOCKBLOB = 0x303, FT_SPIKE = 0x304, FT_ICEBERG = 0x305, FT_BLUEICE = 0x306,
            FT_MAGMA = 0x307, FT_GEODE = 0x308, FT_SPELEOTHEM = 0x309, FT_SPELEOCLUSTER = 0x30a, FT_LARGEDRIP = 0x30b, FT_MONSTERROOM = 0x30e;

    private final FeatureCompiler c;
    private int biomeTable = -1;

    private MiscEncoder(FeatureCompiler c) {
        this.c = c;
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
