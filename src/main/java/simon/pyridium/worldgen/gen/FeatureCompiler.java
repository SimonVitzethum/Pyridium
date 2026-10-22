package simon.pyridium.worldgen.gen;

import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.Predicate;
import net.minecraft.core.Holder;
import net.minecraft.core.HolderSet;
import net.minecraft.core.registries.Registries;
import net.minecraft.tags.TagKey;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.biome.FeatureSorter;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.chunk.ChunkGenerator;
import net.minecraft.world.level.levelgen.WorldGenerationContext;
import net.minecraft.world.level.levelgen.feature.BlockReplacement;
import net.minecraft.world.level.levelgen.feature.OreFeature;
import net.minecraft.world.level.levelgen.placement.BiomeFilter;
import net.minecraft.world.level.levelgen.placement.CountPlacement;
import net.minecraft.world.level.levelgen.placement.HeightRangePlacement;
import net.minecraft.world.level.levelgen.placement.InSquarePlacement;
import net.minecraft.world.level.levelgen.placement.PlacedFeature;
import net.minecraft.world.level.levelgen.placement.PlacementModifier;
import net.minecraft.world.level.levelgen.placement.RarityFilter;
import net.minecraft.world.level.levelgen.structure.templatesystem.AlwaysTrueTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.BlockMatchTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.BlockStateMatchTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.RandomBlockMatchTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.RandomBlockStateMatchTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.RuleTest;
import net.minecraft.world.level.levelgen.structure.templatesystem.TagMatchTest;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * Compiles the decoration data of a generator (FeatureSorter step lists, per-biome feature sets, PlacedFeatures with their
 * placement modifiers and configured features) into the int table of the exact feature engine (wgf_core.cuh). The same
 * records feed a later NVRTC specialisation. Anything the engine cannot do bit-exactly yet marks the PlacedFeature as
 * unsupported (record [-1]); the list is logged so the porting work can be prioritised.
 */
public final class FeatureCompiler {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/feature-compiler");

    public static final int MOD_BIOME = 1, MOD_COUNT = 2, MOD_SQUARE = 3, MOD_HEIGHTRANGE = 4, MOD_RARITY = 5;
    public static final int FT_ORE = 1;

    /** Feature codecs the engine ports (extended by the family encoders). */
    public interface FeatureEncoder {
        /** Returns the record words or null if this encoder does not handle the feature. */
        int[] encode(FeatureCompiler c, Object feature);
    }

    /** Placement modifier encoders beyond the core ones (owner: infra, PlacementEncoder). Returns record words or null. */
    public interface ModifierEncoder {
        int[] encode(FeatureCompiler c, PlacementModifier m);
    }

    private final List<FeatureEncoder> encoders = new ArrayList<>();
    private final List<ModifierEncoder> modEncoders = new ArrayList<>();
    /** -Dpyridium.onlyFeatureClasses=A,B: test isolation, only PlacedFeatures whose top-level Feature class is listed (see FeaturePlacerFilterMixin). */
    private static final String ONLY = System.getProperty("pyridium.onlyFeatureClasses");
    private static final java.util.Set<String> ONLY_SET = ONLY == null ? null : java.util.Set.of(ONLY.split(","));
    public final ProviderTable pt;
    public final List<String> unsupported = new ArrayList<>();
    public final Map<String, Integer> unsupportedCount = new TreeMap<>();
    public final int nSteps, dirOff, biomeWords, setWords, nStates;
    /** Biome index space of the engine (index = bit in the per-biome feature masks). */
    public final List<Holder<Biome>> biomes;
    private final Map<PlacedFeature, Integer> pfOff = new IdentityHashMap<>();
    private final Map<String, Integer> setIds = new HashMap<>();
    private final List<int[]> sets = new ArrayList<>();
    public int placedTotal, placedSupported, parallelCounts, specCounts;
    /** Registered name per step and feature index (profiling). */
    public final String[][] names;

    public FeatureCompiler(ChunkGenerator gen, List<Holder<Biome>> biomes, WorldGenerationContext ctx) {
        this.pt = new ProviderTable(ctx);
        this.biomes = biomes;
        this.nStates = Block.BLOCK_STATE_REGISTRY.size();
        this.setWords = (nStates + 31) / 32;
        this.biomeWords = (biomes.size() + 31) / 32;
        encoders.add(this::encodeOre);
        VegEncoder.register(this);
        TreeEncoder.register(this);
        MiscEncoder.register(this);
        PlacementEncoder.register(this);
        List<FeatureSorter.StepFeatureData> steps;
        try {
            @SuppressWarnings("unchecked")
            java.util.function.Supplier<List<FeatureSorter.StepFeatureData>> sup =
                    (java.util.function.Supplier<List<FeatureSorter.StepFeatureData>>) ExactPlan.fieldIn(gen, "featuresPerStep");
            steps = sup.get();
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
        this.nSteps = steps.size();
        int[] dir = new int[nSteps];
        int[] stepOffs = new int[nSteps];
        this.names = new String[nSteps][];
        for (int s = 0; s < nSteps; s++) {
            FeatureSorter.StepFeatureData sd = steps.get(s);
            int nf = sd.features().size();
            names[s] = new String[nf];
            int mw = Math.max(1, (nf + 31) / 32);
            int[] words = new int[2 + nf + biomes.size() * mw];
            words[0] = nf;
            words[1] = mw;
            for (int i = 0; i < nf; i++) {
                PlacedFeature top = sd.features().get(i);
                // test isolation filter applies to top-level features only (nested ones go through FeaturePlacer.place in Vanilla)
                boolean filtered = ONLY_SET != null && !ONLY_SET.contains(top.feature().value().getClass().getSimpleName());
                words[2 + i] = filtered ? pt.appendWords(new int[]{-1, 0}) : placed(top);
            }
            for (int b = 0; b < biomes.size(); b++) {
                List<HolderSet<PlacedFeature>> perStep = gen.getBiomeGenerationSettings(biomes.get(b)).features();
                if (s >= perStep.size()) continue;
                for (Holder<PlacedFeature> h : perStep.get(s)) {
                    int idx = sd.indexMapping().applyAsInt(h.value());
                    names[s][idx] = h.getRegisteredName();
                    words[2 + nf + b * mw + (idx >> 5)] |= 1 << (idx & 31);
                }
            }
            stepOffs[s] = pt.appendWords(words);
        }
        this.dirOff = pt.appendWords(stepOffs);
        LOG.info("Feature-Tabelle: {} Schritte, {} PlacedFeatures, davon exakt portiert {}; {} count-Schleifen lane-parallel (statische Zufallsfolge), {} spekulativ (Praefix bis zum ersten Filter)",
                nSteps, placedTotal, placedSupported, parallelCounts, specCounts);
        if (!unsupportedCount.isEmpty()) LOG.info("Noch nicht portiert (Typ -> Anzahl PlacedFeatures): {}", unsupportedCount);
    }

    public int[] table() {
        return pt.toArray();
    }

    /** Concatenated state sets (setWords words each). */
    public int[] stateSets() {
        int[] out = new int[Math.max(1, sets.size()) * setWords];
        for (int i = 0; i < sets.size(); i++) System.arraycopy(sets.get(i), 0, out, i * setWords, setWords);
        return out;
    }

    /** State set of all block states accepted by the predicate (deduplicated); returns its index. */
    public int setOf(Predicate<BlockState> p) {
        BitSet bs = new BitSet(nStates);
        for (int id = 0; id < nStates; id++) {
            BlockState st = Block.BLOCK_STATE_REGISTRY.byId(id);
            if (st != null && p.test(st)) bs.set(id);
        }
        int[] words = new int[setWords];
        for (int i = 0; i < setWords; i++) {
            long w = i * 32 < bs.length() ? bs.toLongArray().length > i / 2 ? bs.toLongArray()[i / 2] : 0 : 0;
            words[i] = (int) (i % 2 == 0 ? w : w >>> 32);
        }
        String key = java.util.Arrays.toString(words);
        Integer id = setIds.get(key);
        if (id == null) {
            id = sets.size();
            sets.add(words);
            setIds.put(key, id);
        }
        return id;
    }

    public void addModifierEncoder(ModifierEncoder e) {
        modEncoders.add(e);
    }

    /** Word offset of a nested PlacedFeature record (selectors etc.); unsupported content makes the record [-1]. */
    public int placedRef(Holder<PlacedFeature> h) {
        return placed(h.value());
    }

    /** BlockPredicate -> record offset (gen/PredicateEncoder). */
    public int blockPredicate(net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate p) {
        return PredicateEncoder.encode(this, p);
    }

    /** BlockStateProvider -> record offset (gen/StateProviderEncoder). */
    public int stateProvider(net.minecraft.world.level.levelgen.feature.stateproviders.BlockStateProvider p) {
        return StateProviderEncoder.encode(this, p);
    }

    public int placed(PlacedFeature pf) {
        Integer o = pfOff.get(pf);
        if (o != null) return o;
        placedTotal++;
        int off;
        try {

            int[] feat = encodeFeature(pf.feature().value());
            int featOff = pt.appendWords(feat);
            int[] words = new int[2 + pf.placement().size()];
            words[0] = pf.placement().size();
            words[1] = featOff;
            Object featObj = pf.feature().value();
            for (int i = 0; i < pf.placement().size(); i++) {
                PlacementModifier m = pf.placement().get(i);
                if (m instanceof CountPlacement cp) {
                    // optimiser pass: static random steps per attempt of the chain tail -> lane-parallel count loop (DrawAnalysis)
                    int steps = DrawAnalysis.tailSteps(pf.placement(), i + 1, featObj);
                    int[] spec = steps < 0 ? DrawAnalysis.specPrefix(pf.placement(), i + 1) : null;
                    if (steps >= 0) parallelCounts++;
                    if (spec != null) specCounts++;
                    words[2 + i] = pt.appendWords(new int[]{MOD_COUNT, pt.intProvider(cp.count()), steps, spec != null ? spec[0] : 0, spec != null ? spec[1] : 0});
                } else words[2 + i] = pt.appendWords(encodeModifier(m));
            }
            off = pt.appendWords(words);
            placedSupported++;
        } catch (ProviderTable.Unsupported e) {
            if (!"filtered".equals(e.getMessage())) unsupportedCount.merge(e.getMessage(), 1, Integer::sum);
            off = pt.appendWords(new int[]{-1, 0});
        }
        pfOff.put(pf, off);
        return off;
    }

    public int[] encodeModifier(PlacementModifier m) {
        if (m instanceof BiomeFilter) return new int[]{MOD_BIOME};
        if (m instanceof CountPlacement c) return new int[]{MOD_COUNT, pt.intProvider(c.count()), -1, 0, 0};
        if (m instanceof InSquarePlacement) return new int[]{MOD_SQUARE};
        if (m instanceof HeightRangePlacement h) return new int[]{MOD_HEIGHTRANGE, pt.heightProvider(h.height())};
        if (m instanceof RarityFilter r) return new int[]{MOD_RARITY, r.chance()};
        for (ModifierEncoder e : modEncoders) {
            int[] r = e.encode(this, m);
            if (r != null) return r;
        }
        throw new ProviderTable.Unsupported("placement:" + m.getClass().getSimpleName());
    }

    private int[] encodeFeature(Object feature) {
        for (FeatureEncoder e : encoders) {
            int[] r = e.encode(this, feature);
            if (r != null) return r;
        }
        throw new ProviderTable.Unsupported("feature:" + feature.getClass().getSimpleName());
    }

    /** Registers a family encoder (tree, vegetation, ... ); first non-null result wins. */
    public void addEncoder(FeatureEncoder e) {
        encoders.add(0, e);
    }

    // ---------------------------------------------------------------- ore
    private int[] encodeOre(FeatureCompiler c, Object feature) {
        if (feature.getClass() != OreFeature.class) return null;
        OreFeature of = (OreFeature) feature;
        List<BlockReplacement> targets = of.targetStates();
        int[] w = new int[4 + targets.size() * 2];
        w[0] = FT_ORE;
        w[1] = of.size();
        w[2] = Float.floatToRawIntBits(of.discardChanceOnAirExposure());
        w[3] = targets.size();
        for (int i = 0; i < targets.size(); i++) {
            w[4 + i * 2] = ruleTest(targets.get(i).target());
            w[5 + i * 2] = Block.BLOCK_STATE_REGISTRY.getId(targets.get(i).state());
        }
        return w;
    }

    /** RuleTest tree -> word offset of its record (see ruleEval in wgf_core.cuh). */
    public int ruleTest(RuleTest rt) {
        try {
            if (rt instanceof AlwaysTrueTest) return pt.appendWords(new int[]{0});
            if (rt instanceof BlockMatchTest t) {
                Block b = (Block) ExactPlan.fieldIn(t, "block");
                return pt.appendWords(new int[]{1, setOf(s -> s.is(b))});
            }
            if (rt instanceof BlockStateMatchTest t) {
                BlockState b = (BlockState) ExactPlan.fieldIn(t, "blockState");
                return pt.appendWords(new int[]{1, setOf(s -> s == b)});
            }
            if (rt instanceof TagMatchTest t) {
                @SuppressWarnings("unchecked")
                TagKey<Block> tag = (TagKey<Block>) ExactPlan.fieldIn(t, "tag");
                return pt.appendWords(new int[]{1, setOf(s -> s.is(tag))});
            }
            if (rt instanceof RandomBlockMatchTest t) {
                Block b = (Block) ExactPlan.fieldIn(t, "block");
                float p = (float) ExactPlan.fieldIn(t, "probability");
                return pt.appendWords(new int[]{2, setOf(s -> s.is(b)), Float.floatToRawIntBits(p)});
            }
            if (rt instanceof RandomBlockStateMatchTest t) {
                BlockState b = (BlockState) ExactPlan.fieldIn(t, "blockState");
                float p = (float) ExactPlan.fieldIn(t, "probability");
                return pt.appendWords(new int[]{2, setOf(s -> s == b), Float.floatToRawIntBits(p)});
            }
            if (rt instanceof net.minecraft.world.level.levelgen.structure.templatesystem.HeightMatchTest t)
                return pt.appendWords(new int[]{3, (int) ExactPlan.fieldIn(t, "minInclusive"), (int) ExactPlan.fieldIn(t, "maxInclusive")});
            if (rt instanceof net.minecraft.world.level.levelgen.structure.templatesystem.AnyOfRuleTest
                    || rt instanceof net.minecraft.world.level.levelgen.structure.templatesystem.AllOfRuleTest) {
                @SuppressWarnings("unchecked")
                List<RuleTest> kids = (List<RuleTest>) ExactPlan.fieldIn(rt, "rules");
                int[] w = new int[2 + kids.size()];
                w[0] = rt instanceof net.minecraft.world.level.levelgen.structure.templatesystem.AnyOfRuleTest ? 4 : 5;
                w[1] = kids.size();
                for (int i = 0; i < kids.size(); i++) w[2 + i] = ruleTest(kids.get(i));
                return pt.appendWords(w);
            }
            if (rt instanceof net.minecraft.world.level.levelgen.structure.templatesystem.NotRuleTest)
                return pt.appendWords(new int[]{6, ruleTest((RuleTest) ExactPlan.fieldIn(rt, "rule"))});
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("rule:" + e);
        }
        throw new ProviderTable.Unsupported("rule:" + rt.getClass().getSimpleName());
    }
}
