package simon.pyridium.worldgen.gen;

import java.lang.reflect.Method;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.WeakHashMap;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.core.HolderSet;
import net.minecraft.core.Vec3i;
import net.minecraft.world.level.EmptyBlockGetter;
import net.minecraft.world.level.biome.Biome;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.levelgen.VerticalAnchor;
import net.minecraft.world.level.levelgen.blockpredicates.AllOfPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.AnyOfPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.BlockPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.HasSturdyFacePredicate;
import net.minecraft.world.level.levelgen.blockpredicates.HeightRangePredicate;
import net.minecraft.world.level.levelgen.blockpredicates.InsideWorldBoundsPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.MatchingBiomesPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.NotPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.StateTestingPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.TrueBlockPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.UnobstructedPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.VolumeMatchPredicate;
import net.minecraft.world.level.levelgen.blockpredicates.WouldSurvivePredicate;
import net.minecraft.world.level.levelgen.heightproviders.ConstantHeight;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import simon.pyridium.worldgen.exact.ExactPlan;

/**
 * BlockPredicate -> int record (device side: evalBlockPredicate in wgf_pred.cuh). Owner: infra.
 *
 * Every predicate that is a pure function of the block state at pos+offset (StateTestingPredicate subclasses - matching_blocks,
 * matching_block_tag, matching_fluids, replaceable, solid, also modded ones - and has_sturdy_face) is evaluated on the host for all
 * block states and shipped as a state set. Position dependent ones are compiled generically: would_survive via {@link SurviveCompiler}
 * (a decision tree obtained by probing BlockState.canSurvive), unobstructed = true (WorldGenRegion has no entities).
 */
final class PredicateEncoder {
    private static final Logger LOG = LoggerFactory.getLogger("pyridium/feature-compiler");

    static final int BP_TRUE = 0, BP_SET = 1, BP_ALL = 2, BP_ANY = 3, BP_NOT = 4, BP_INSIDE = 5, BP_HEIGHT = 6, BP_VOLUME = 7, BP_BIOMES = 8, BP_TREE = 9;

    private PredicateEncoder() {
    }

    private static final Map<FeatureCompiler, Map<BlockState, Integer>> SURVIVE = new WeakHashMap<>();
    private static boolean warnedDynamic;

    /** Returns the word offset of the record (use c.pt.appendWords / c.setOf). Throws ProviderTable.Unsupported for unknown types. */
    static int encode(FeatureCompiler c, BlockPredicate p) {
        try {
            return encode0(c, p);
        } catch (ReflectiveOperationException e) {
            throw new ProviderTable.Unsupported("predicate:" + p.getClass().getSimpleName() + ":" + e);
        }
    }

    private static int[] off(Object o) throws ReflectiveOperationException {
        Vec3i v = (Vec3i) ExactPlan.fieldIn(o, "offset");
        return new int[]{v.getX(), v.getY(), v.getZ()};
    }

    private static int encode0(FeatureCompiler c, BlockPredicate p) throws ReflectiveOperationException {
        if (p instanceof TrueBlockPredicate) return c.pt.appendWords(new int[]{BP_TRUE});
        if (p instanceof UnobstructedPredicate) return c.pt.appendWords(new int[]{BP_TRUE});   // WorldGenRegion.getEntities is empty
        if (p instanceof AllOfPredicate || p instanceof AnyOfPredicate) {
            @SuppressWarnings("unchecked")
            List<BlockPredicate> kids = (List<BlockPredicate>) ExactPlan.fieldIn(p, "predicates");
            int[] w = new int[2 + kids.size()];
            w[0] = p instanceof AllOfPredicate ? BP_ALL : BP_ANY;
            w[1] = kids.size();
            for (int i = 0; i < kids.size(); i++) w[2 + i] = encode(c, kids.get(i));
            return c.pt.appendWords(w);
        }
        if (p instanceof NotPredicate) return c.pt.appendWords(new int[]{BP_NOT, encode(c, (BlockPredicate) ExactPlan.fieldIn(p, "predicate"))});
        if (p instanceof StateTestingPredicate s) {
            Method m = StateTestingPredicate.class.getDeclaredMethod("test", BlockState.class);
            m.setAccessible(true);
            int set = c.setOf(st -> {
                try {
                    return (Boolean) m.invoke(s, st);
                } catch (ReflectiveOperationException e) {
                    throw new ProviderTable.Unsupported("predicate:" + p.getClass().getSimpleName() + ":" + e);
                }
            });
            int[] o = off(p);
            return c.pt.appendWords(new int[]{BP_SET, o[0], o[1], o[2], set});
        }
        if (p instanceof HasSturdyFacePredicate) {
            Direction dir = (Direction) ExactPlan.fieldIn(p, "direction");
            int[] o = off(p);
            // BlockState.isFaceSturdy: Vanilla caches it per state against EmptyBlockGetter/BlockPos.ZERO; do the same for every state
            int[] dyn = {0};
            int set = c.setOf(st -> {
                if (st.getBlock().hasDynamicShape()) dyn[0]++;
                return st.isFaceSturdy(EmptyBlockGetter.INSTANCE, BlockPos.ZERO, dir);
            });
            if (dyn[0] > 0 && !warnedDynamic) {
                warnedDynamic = true;
                LOG.info("has_sturdy_face: {} dynamic-shape block states evaluated with empty surroundings (Vanilla reads the level for those)", dyn[0]);
            }
            return c.pt.appendWords(new int[]{BP_SET, o[0], o[1], o[2], set});
        }
        if (p instanceof InsideWorldBoundsPredicate) {
            int[] o = off(p);
            return c.pt.appendWords(new int[]{BP_INSIDE, o[0], o[1], o[2]});
        }
        if (p instanceof HeightRangePredicate h) {
            // anchors are resolved by the provider table (constant height nodes draw no random numbers)
            int mn = c.pt.heightProvider(ConstantHeight.of(h.minInclusive()));
            int mx = c.pt.heightProvider(ConstantHeight.of(h.maxInclusive()));
            return c.pt.appendWords(new int[]{BP_HEIGHT, mn, mx});
        }
        if (p instanceof VolumeMatchPredicate v) {
            int child = encode(c, v.match());
            return c.pt.appendWords(new int[]{BP_VOLUME, v.min().getX(), v.min().getY(), v.min().getZ(), v.max().getX(), v.max().getY(), v.max().getZ(), child});
        }
        if (p instanceof WouldSurvivePredicate) {
            BlockState st = (BlockState) ExactPlan.fieldIn(p, "state");
            int[] o = off(p);
            int root;
            synchronized (SURVIVE) {
                Map<BlockState, Integer> m = SURVIVE.computeIfAbsent(c, k -> new IdentityHashMap<>());
                Integer r = m.get(st);
                if (r == null) {
                    r = new SurviveCompiler(c, st).compile();
                    m.put(st, r);
                }
                root = r;
            }
            return c.pt.appendWords(new int[]{BP_TREE, o[0], o[1], o[2], root});
        }
        if (p instanceof MatchingBiomesPredicate b) {
            @SuppressWarnings("unchecked")
            HolderSet<Biome> set = (HolderSet<Biome>) ExactPlan.fieldIn(b, "biomes");
            int[] words = new int[c.biomeWords];
            for (int i = 0; i < c.biomes.size(); i++)
                if (set.contains(c.biomes.get(i))) words[i >> 5] |= 1 << (i & 31);
            int off = c.pt.appendWords(words);
            return c.pt.appendWords(new int[]{BP_BIOMES, off});
        }
        throw new ProviderTable.Unsupported("predicate:" + p.getClass().getSimpleName());
    }
}
